import Foundation

extension Session {
    func canRemoveSpace(_ id: UUID) -> Bool {
        if spaces.contains(where: { $0.id == id }) { return spaces.count > 1 }
        return stored?.contains(where: { $0.id == id }) == true
    }

    @discardableResult
    mutating func removeSpace(_ id: UUID, now: Date) -> Space? {
        guard canRemoveSpace(id) else { return nil }
        if let position = spaces.firstIndex(where: { $0.id == id }) {
            let active = current.id
            let removed = spaces.remove(at: position)
            // 表示中のスペースが残っているときは、先頭を消しても同じスペースを表示する。
            if let remaining = spaces.firstIndex(where: { $0.id == active }) {
                index = remaining
            } else {
                index = min(position, spaces.count - 1)
                current.select(current.selected, now: now)
            }
            return removed
        }
        guard let position = stored?.firstIndex(where: { $0.id == id }) else { return nil }
        return stored?.remove(at: position)
    }
}

extension SessionStore {
    private var removalRoot: URL { directory.appendingPathComponent("PendingRemoval", isDirectory: true) }

    func profile(_ id: UUID) -> URL {
        profiles.appendingPathComponent(id.uuidString, isDirectory: true)
    }

    private func package(for space: Space) -> URL {
        var name = String(space.name.prefix(32)).components(
            separatedBy: CharacterSet(charactersIn: "/:").union(.controlCharacters)
        ).joined(separator: "-")
        // 絵文字を含む名前でもファイルシステムの 1 項目の上限を超えないようにする。
        while name.utf8.count > 128 { name.removeLast() }
        return removalRoot.appendingPathComponent("Nagi - \(name) - \(space.id.uuidString)", isDirectory: true)
    }

    // プロファイルや待機先が別のフォルダへのリンクなら、リンク先を操作しない。
    private func directoryExists(_ url: URL) throws -> Bool {
        do {
            let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
            guard attributes[.type] as? FileAttributeType == .typeDirectory else {
                throw CocoaError(.fileReadInvalidFileName)
            }
            return true
        } catch CocoaError.fileReadNoSuchFile {
            return false
        }
    }

    // Finder の「戻す」は元の場所に同じフォルダを作る。移動の依頼だけはフォルダの外に置く。
    private func request(for folder: URL) -> URL {
        removalRoot.appendingPathComponent("." + folder.lastPathComponent + ".pending")
    }

    private func removedSpace(in folder: URL) throws -> Space {
        let fm = FileManager.default
        let record = folder.appendingPathComponent("Space.json")
        let attrs = try fm.attributesOfItem(atPath: record.path)
        guard attrs[.type] as? FileAttributeType == .typeRegular else { throw CocoaError(.fileReadCorruptFile) }
        let removed = try JSONDecoder().decode(Space.self, from: Data(contentsOf: record))
        guard package(for: removed).path == folder.path else { throw CocoaError(.fileReadInvalidFileName) }
        return removed
    }

    // Chromium がまだ使用中の可能性があるため、ここでは Space.json とセッションだけを確定する。
    func stageRemoval(_ id: UUID, from session: Session, now: Date) throws -> (Session, URL) {
        try session.validate()
        var next = session
        guard let removed = next.removeSpace(id, now: now) else { throw CocoaError(.fileWriteNoPermission) }
        try next.validate()
        let fm = FileManager.default
        let attributes: [FileAttributeKey: Any] = [.posixPermissions: 0o700]
        if try directoryExists(profiles) { _ = try directoryExists(profile(id)) }
        if try !directoryExists(removalRoot) {
            try fm.createDirectory(at: removalRoot, withIntermediateDirectories: false, attributes: attributes)
        }
        let folder = package(for: removed)
        let ticket = request(for: folder)
        let record = folder.appendingPathComponent("Space.json")
        let exists = try directoryExists(folder)
        if exists {
            // 前回の終了が確定前だった場合は、同じ ID の未確定の控えだけを更新できる。
            let contents = try fm.contentsOfDirectory(atPath: folder.path)
            if !contents.isEmpty {
                guard fm.fileExists(atPath: ticket.path), contents == ["Space.json"],
                    try removedSpace(in: folder).id == id
                else {
                    throw CocoaError(.fileWriteFileExists)
                }
            }
        } else {
            try fm.createDirectory(at: folder, withIntermediateDirectories: false, attributes: attributes)
        }
        let candidate = directory.appendingPathComponent(".Session-\(UUID().uuidString).tmp")
        do {
            try JSONEncoder().encode(removed).write(to: record, options: .atomic)
            try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: record.path)
            try Data().write(to: ticket, options: .atomic)
            // 権限の設定と復元用コピーの作成まで成功してから、主ファイルを原子的に置き換える。
            try write(next, to: candidate)
            try write(next, backup: true)
            guard rename(candidate.path, file.path) == 0 else {
                let failure = NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
                try? write(session, backup: true)
                throw failure
            }
        } catch {
            try? fm.removeItem(at: candidate)
            if !exists {
                unlink(ticket.path)
                try? fm.removeItem(at: record)
                rmdir(folder.path)
            }
            throw error
        }
        return (next, folder)
    }

    private static func moveToTrash(_ folder: URL) throws {
        try FileManager.default.trashItem(at: folder, resultingItemURL: nil)
    }

    /// 対象の Chromium コンテキストが未作成か、CEF の終了が完了してから呼び出す。
    func finishRemoval(
        _ folder: URL, keeping session: Session,
        trash: (URL) throws -> Void = SessionStore.moveToTrash
    ) throws {
        let fm = FileManager.default
        guard try directoryExists(removalRoot), try directoryExists(folder) else { return }
        guard folder.deletingLastPathComponent().path == removalRoot.path else {
            throw CocoaError(.fileReadInvalidFileName)
        }
        let ticket = request(for: folder)
        guard fm.fileExists(atPath: ticket.path) else { return }
        let attributes = try fm.attributesOfItem(atPath: ticket.path)
        guard attributes[.type] as? FileAttributeType == .typeRegular else {
            throw CocoaError(.fileReadInvalidFileName)
        }
        let removed = try removedSpace(in: folder)
        guard !(session.spaces + (session.stored ?? [])).contains(where: { $0.id == removed.id })
        else { throw CocoaError(.fileWriteNoPermission) }
        let original = profile(removed.id)
        let destination = folder.appendingPathComponent("Profile", isDirectory: true)
        let alreadyMoved = try directoryExists(destination)
        if try directoryExists(profiles) && directoryExists(original) {
            guard !alreadyMoved else { throw CocoaError(.fileWriteFileExists) }
            try fm.moveItem(at: original, to: destination)
        }
        // 失敗時はまとめたデータをそのまま残し、次回の終了時または起動時に再試行できるようにする。
        try trash(folder)
        guard unlink(ticket.path) == 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
    }

    func retryRemovals(trash: (URL) throws -> Void = SessionStore.moveToTrash) -> Bool {
        do {
            guard try directoryExists(removalRoot) else { return true }
            // 列挙時に /var と /private/var が混在しないよう、保存時と同じ基点から組み立てる。
            let names = Set(try FileManager.default.contentsOfDirectory(atPath: removalRoot.path))
            let pending = names.compactMap { name -> URL? in
                guard name.hasPrefix("Nagi - ") else { return nil }
                let folder = removalRoot.appendingPathComponent(name, isDirectory: true)
                return names.contains(request(for: folder).lastPathComponent) ? folder : nil
            }
            guard !pending.isEmpty else { return true }
            let saved = try decode(file)
            var complete = true
            for folder in pending {
                do { try finishRemoval(folder, keeping: saved, trash: trash) } catch { complete = false }
            }
            return complete
        } catch { return false }
    }
}

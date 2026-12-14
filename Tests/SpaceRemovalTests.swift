import Foundation

func checkSpaceRemoval(_ check: (Bool, String) -> Void) throws {
    let now = Date()
    var session = Session()
    let keep = session.spaces[1].id
    let normal = Tab(address: "https://example.test/")
    let pin = Tab(address: "https://pinned.test/", pinned: true)
    session.current.name = "A/B: C"
    session.current.tabs = [pin, normal]
    session.current.selected = normal.id
    session.current.archive = [Archived(tab: Tab(address: "https://old.test/"), time: now, automatic: false)]
    session.current.bookmarks = [Bookmark(address: "https://saved.test/", title: "保存済み", folder: "資料")]
    let other = Tab(address: "https://stay.test/")
    session.spaces[1].open(other, now: now.addingTimeInterval(-30))
    let target = session.current.id
    let stored = Space(name: "保管用", palette: .pine)
    session.stored = [stored]
    try session.validate()
    var changes = session
    check(changes.removeSpace(UUID(), now: now) == nil && changes.spaces.count == 2, "存在しないスペースは変更しない")
    check(changes.removeSpace(target, now: now)?.tabs == [pin, normal], "表示中のスペースを削除")
    check(
        changes.current.id == keep && changes.active?.id == other.id && changes.active?.viewed == now,
        "次のスペースと選択中のタブを表示")
    check(!changes.canRemoveSpace(keep) && changes.removeSpace(keep, now: now) == nil, "最後の表示スペースを残す")
    check(
        changes.removeSpace(stored.id, now: now)?.id == stored.id && changes.stored?.isEmpty == true,
        "しまったスペースは最後の一つも削除できる")
    try changes.validate()
    var shifted = session
    shifted.switchTo(1, now: now)
    shifted.removeSpace(target, now: now)
    check(shifted.index == 0 && shifted.current.id == keep && shifted.active?.id == other.id, "先頭を消した後も選択状態を保つ")
    shifted = session
    shifted.switchTo(1, now: now)
    shifted.removeSpace(keep, now: now)
    check(shifted.index == 0 && shifted.active?.id == normal.id, "最後尾を削除すれば前のスペースへ切り替える")

    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    defer { try? fm.removeItem(at: root) }
    let store = SessionStore(directory: root.appendingPathComponent("Stable", isDirectory: true))
    try store.prepare()
    try store.write(session)
    try store.write(session, backup: true)
    let profile = store.profile(target)
    let sibling = store.profile(keep)
    let shared = store.profiles.appendingPathComponent("NativeMessagingHosts", isDirectory: true)
    let marker = Data("sample".utf8)
    for dir in [profile, sibling, shared] {
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        try marker.write(to: dir.appendingPathComponent("marker"))
    }
    func exists(_ url: URL) -> Bool { fm.fileExists(atPath: url.path) }
    func rejected(_ operation: () throws -> Void) -> Bool {
        do {
            try operation()
            return false
        } catch { return true }
    }
    let pending = store.directory.appendingPathComponent("PendingRemoval", isDirectory: true)
    let mockTrash = root.appendingPathComponent("Trash", isDirectory: true)
    try fm.createDirectory(at: mockTrash, withIntermediateDirectories: false)
    func trash(_ folder: URL) throws {
        try fm.moveItem(
            at: folder, to: mockTrash.appendingPathComponent(folder.lastPathComponent, isDirectory: true))
    }
    let (next, folder) = try store.stageRemoval(target, from: session, now: now)
    let record = folder.appendingPathComponent("Space.json")
    let snapshot = try JSONDecoder().decode(Space.self, from: Data(contentsOf: record))
    check(
        folder.deletingLastPathComponent().path == pending.path && !folder.lastPathComponent.contains(":"),
        "スペース名を安全なフォルダ名にする")
    check(
        snapshot.id == target && snapshot.tabs == [pin, normal]
            && snapshot.savedLinks == session.current.savedLinks
            && snapshot.archive.first?.id == session.current.archive.first?.id, "タブ・ピン・ブックマーク・履歴をまとめて保護")
    check(exists(profile) && !exists(folder.appendingPathComponent("Profile")), "使用中のプロファイルはまだ動かさない")
    let attrs = try fm.attributesOfItem(atPath: record.path)
    check((attrs[.posixPermissions] as? NSNumber)?.intValue == 0o600, "削除待ちのデータは所有者だけが読める")
    for path in [store.file, store.previous] {
        let saved = try store.decode(path)
        check(
            saved.current.id == keep && !saved.canRemoveSpace(target) && saved.stored?.first?.id == stored.id,
            "保存先と復旧コピーに意図しないスペースを残さない")
    }
    check(
        rejected { try store.finishRemoval(folder, keeping: session, trash: trash) } && exists(profile),
        "対象がまだセッションにある時は移さない")
    check(
        rejected { _ = try store.stageRemoval(keep, from: next, now: now) } && exists(sibling),
        "最後のスペースは永続化の段階でも保護する")
    check(
        rejected {
            try store.finishRemoval(folder, keeping: next) { _ in throw CocoaError(.fileWriteNoPermission) }
        }, "ゴミ箱への移動が拒否された状態を検知")
    check(
        !exists(profile) && exists(folder.appendingPathComponent("Profile/marker")) && exists(record),
        "移動失敗後も画像やプロファイルを残す")
    try store.finishRemoval(folder, keeping: next, trash: trash)
    let dest = mockTrash.appendingPathComponent(folder.lastPathComponent)
    check(
        !exists(folder) && exists(dest.appendingPathComponent("Profile/marker"))
            && exists(dest.appendingPathComponent("Space.json")), "再試行では一つのフォルダにまとめて移す")
    try store.finishRemoval(folder, keeping: next, trash: trash)
    check(
        exists(shared.appendingPathComponent("marker")) && exists(sibling.appendingPathComponent("marker")),
        "他スペースと共有の拡張連携設定を保護")
    let (one, hidden) = try store.stageRemoval(stored.id, from: next, now: now)
    try store.finishRemoval(hidden, keeping: one, trash: trash)
    check(!exists(hidden) && !exists(store.profile(stored.id)) && one.current.id == keep, "未訪問のスペースにはプロファイルを作成しない")

    let link = store.profile(stored.id)
    try fm.createSymbolicLink(at: link, withDestinationURL: sibling)
    try store.write(next)
    check(
        rejected { _ = try store.stageRemoval(stored.id, from: next, now: now) } && exists(sibling),
        "プロファイルがリンクなら削除しない")
    try fm.removeItem(at: link)
    let disk = try store.decode(store.file)
    check(disk.stored?.first?.id == stored.id, "準備失敗なら保存先のスペースも残る")
    try fm.removeItem(at: pending)
    try fm.createSymbolicLink(at: pending, withDestinationURL: shared)
    check(
        rejected { _ = try store.stageRemoval(stored.id, from: next, now: now) }
            && exists(shared.appendingPathComponent("marker")), "移動先がリンクでも操作しない")
    try fm.removeItem(at: pending)
    try fm.removeItem(at: store.previous)
    try fm.createDirectory(at: store.previous, withIntermediateDirectories: false)
    check(rejected { _ = try store.stageRemoval(stored.id, from: next, now: now) }, "バックアップが書けないときは削除しない")
    let protected = try store.decode(store.file)
    check(protected.stored?.first?.id == stored.id && exists(sibling), "書き込み失敗時にプロファイルを残す")
    try fm.removeItem(at: store.previous)
    try fm.removeItem(at: store.file)
    try fm.createDirectory(at: store.file, withIntermediateDirectories: false)
    check(rejected { _ = try store.stageRemoval(stored.id, from: next, now: now) }, "主ファイルを置き換えられないときは中止")
    let restored = try store.decode(store.previous)
    check(restored.stored?.first?.id == stored.id, "確定できない場合は復元用コピーも元に戻す")
    try fm.removeItem(at: store.file)
    var longName = next
    longName.stored?[0].name = String(repeating: "👩‍👩‍👧‍👦", count: 60)
    try store.write(longName)
    let (_, queued) = try store.stageRemoval(stored.id, from: longName, now: now)
    check(queued.lastPathComponent.utf8.count <= 255, "長い絵文字のスペース名でも削除用フォルダを作れる")
    try store.write(longName)
    check(!store.retryRemovals(trash: trash) && exists(queued), "起動時にまだ存在するスペースは移動しない")
    let (_, retried) = try store.stageRemoval(stored.id, from: longName, now: now)
    check(queued.path == retried.path, "確定前に中断した削除のやり直し")
    let copied = queued.appendingPathComponent("Profile", isDirectory: true)
    try fm.createDirectory(at: copied, withIntermediateDirectories: false)
    try fm.createDirectory(at: link, withIntermediateDirectories: false)
    check(!store.retryRemovals(trash: trash) && exists(copied) && exists(link), "移動元と移動先が同時にある場合に上書きしない")
    try fm.removeItem(at: copied)
    try Data([0]).write(to: store.file)
    check(!store.retryRemovals(trash: trash) && exists(link), "保存先が読めないときは保留する")
    try store.write(one)
    check(store.retryRemovals(trash: trash) && !exists(link) && !exists(queued), "再起動時に保存先と照合してから再試行")
    check(store.retryRemovals(trash: trash) && exists(sibling) && exists(shared), "再度終了しても他のデータは残る")

    // Finder から元の場所に戻ったデータは、移動失敗とは異なる。再度ゴミ箱へ送らない。
    let waiting = try fm.contentsOfDirectory(atPath: pending.path)
    check(waiting.isEmpty, "成功時に保留中の依頼を取り除く")
    try fm.moveItem(at: dest, to: folder)
    try fm.moveItem(at: mockTrash.appendingPathComponent(hidden.lastPathComponent), to: hidden)
    var moves = 0
    func track(_: URL) throws { moves += 1 }
    check(store.retryRemovals(trash: track) && moves == 0, "Finder で戻したフォルダを再移動しない")
    try store.finishRemoval(folder, keeping: one, trash: track)
    try store.finishRemoval(hidden, keeping: one, trash: track)
    check(
        moves == 0 && exists(folder.appendingPathComponent("Profile/marker")) && exists(hidden),
        "使用済み・未使用どちらのデータも保持")
    check(rejected { _ = try store.stageRemoval(stored.id, from: next, now: now) }, "戻した控えを新しい削除操作で上書きしない")
}

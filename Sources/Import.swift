import Foundation

struct ImportGroup: Identifiable {
    let id = UUID()
    var name: String
    var tabs: [Tab] = []
    var bookmarks = [Bookmark]()
    var count: Int { tabs.count + bookmarks.count }
    mutating func addBookmark(_ raw: String, title: String, path: [String], icon: Data? = nil) {
        guard raw.utf8.count <= 65536, let url = Address.web(raw) else { return }
        let folder = path.filter { !$0.isEmpty }.joined(separator: " / ")
        bookmarks.append(
            Bookmark(
                address: url.absoluteString, title: String(title.prefix(512)),
                folder: folder.isEmpty ? nil : String(folder.prefix(512)), icon: icon))
    }
    func filteredBookmarks(excluding existing: [Bookmark]) -> [Bookmark] {
        var seen = Set(existing.map(\.address))
        return bookmarks.filter { seen.insert($0.address).inserted }
    }
    var warnings: [String] = []

    mutating func add(_ raw: String, title: String, path: [String] = [], pinned: Bool = true, icon: Data? = nil) {
        guard raw.utf8.count <= 65536, let url = Address.web(raw) else { return }
        let folder = path.filter { !$0.isEmpty }.joined(separator: " / ")
        var item = Tab(
            address: url.absoluteString, title: String(title.prefix(512)), pinned: pinned,
            folder: folder.isEmpty ? nil : String(folder.prefix(512)))
        item.pin?.closed = true
        if pinned { item.pin?.icon = icon } else { item.pageIcon = icon }
        tabs.append(item)
    }

    func filtered(pins: Bool, regular: Bool, excluding existing: [Tab]) -> [Tab] {
        var seen = Set(existing.flatMap { [$0.address, $0.pin?.address ?? ""] })
        return tabs.filter { ($0.pinned ? pins : regular) && seen.insert($0.address).inserted }
    }
}

enum ImportSource: String, CaseIterable {
    case arc = "Arc"
    case aside = "Aside"
    case chrome = "Chrome"
    case file = "ファイル"
    var directory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(self == .chrome ? "Google/Chrome" : rawValue)
    }
}

enum BrowserImport {
    typealias Object = [String: Any]
    static func read(_ url: URL) throws -> Data {
        let info = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey, .isSymbolicLinkKey])
        guard info.isRegularFile == true, info.isSymbolicLink != true, (info.fileSize ?? 0) <= 134_217_728
        else { throw CocoaError(.fileReadTooLarge) }
        return try Data(contentsOf: url)
    }

    static func load(_ source: ImportSource, from url: URL) throws -> [ImportGroup] {
        if source == .file || source == .arc {
            let data = try read(source == .arc ? url.appendingPathComponent("StorableSidebar.json") : url)
            if ["htm", "html"].contains(url.pathExtension.lowercased()) {
                return [try html(data)]
            }
            let object = try JSONSerialization.jsonObject(with: data) as? Object ?? [:]
            if object["sidebar"] != nil {
                // ファイル単体を選んだときは、その隣のフォルダを読まない。
                let images =
                    source == .arc
                    ? url.appendingPathComponent("SidebarItemsFaviconCache", isDirectory: true) : nil
                return arc(object, images: images)
            }
            return [try bookmarks(object, name: "ブックマーク")]
        }
        let fm = FileManager.default
        let children = try fm.contentsOfDirectory(at: url, includingPropertiesForKeys: nil)
        let single = children.contains { ["Bookmarks", "Sessions"].contains($0.lastPathComponent) }
        let profiles =
            single
            ? [url]
            : children.filter {
                $0.lastPathComponent == "Default" || $0.lastPathComponent.hasPrefix("Profile ")
            }.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
        let state =
            try? JSONSerialization.jsonObject(with: read(url.appendingPathComponent("Local State"))) as? Object
        let cache = (state?["profile"] as? Object)?["info_cache"] as? Object
        return profiles.compactMap { profile in
            guard (try? profile.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) != true else {
                return nil
            }
            let key = profile.lastPathComponent
            let name = (cache?[key] as? Object)?["name"] as? String ?? ""
            var group = ImportGroup(name: source.rawValue + " · " + (name.isEmpty ? key : name + "（" + key + "）"))
            let book = profile.appendingPathComponent("Bookmarks")
            if fm.fileExists(atPath: book.path) {
                do {
                    let obj = try JSONSerialization.jsonObject(with: read(book)) as? Object ?? [:]
                    group = try bookmarks(obj, name: group.name)
                } catch { group.warnings.append("ブックマークを読み込めません") }
            }
            let dir = profile.appendingPathComponent("Sessions")
            if fm.fileExists(atPath: dir.path) {
                do {
                    guard try dir.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink != true else {
                        throw CocoaError(.fileReadUnknown)
                    }
                    let files = try fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
                    if let latest = files.filter({ $0.lastPathComponent.hasPrefix("Session_") }).max(by: {
                        $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending
                    }) {
                        group.tabs += try SavedTabs.parse(read(latest))
                    }
                } catch { group.warnings.append("保存タブを読み込めません") }
            }
            return group
        }
    }

    static func bookmarks(_ object: Object, name: String) throws -> ImportGroup {
        guard let roots = object["roots"] as? Object else { throw CocoaError(.fileReadCorruptFile) }
        var result = ImportGroup(name: name)
        func walk(_ root: Object, _ path: [String]) {
            guard path.count < 64 else { return }
            for entry in root["children"] as? [Object] ?? [] {
                let title = entry["name"] as? String ?? ""
                if let url = entry["url"] as? String {
                    result.addBookmark(url, title: title, path: path)
                } else {
                    walk(entry, path + [title])
                }
            }
        }
        for key in ["bookmark_bar", "other", "synced"] {
            if let root = roots[key] as? Object { walk(root, []) }
        }
        return result
    }

    static func arc(_ object: Object, images: URL? = nil) -> [ImportGroup] {
        func pairs(_ value: Any?) -> [(Any, Any)] {
            guard let a = value as? [Any] else { return [] }
            return stride(from: 0, to: a.count - 1, by: 2).map { (a[$0], a[$0 + 1]) }
        }
        var result = [ImportGroup]()
        for (_, value) in pairs((object["sidebar"] as? Object)?["containers"]) {
            guard let c = value as? Object else { continue }
            var items = [String: Object]()
            for (key, node) in pairs(c["items"]) {
                if let id = key as? String { items[id] = node as? Object }
            }
            for (_, space) in pairs(c["spaces"]) {
                guard let s = space as? Object else { continue }
                var group = ImportGroup(name: "Arc · " + (s["title"] as? String ?? "スペース \(result.count+1)"))
                var seen = Set<String>()
                func visit(_ key: Any, _ pin: Bool, _ path: [String], depth: Int = 0) {
                    guard depth < 64, let id = key as? String, seen.insert(id).inserted,
                        let item = items[id], let data = item["data"] as? Object
                    else { return }
                    let name = item["title"] as? String ?? ""
                    if let tab = data["tab"] as? Object, let url = tab["savedURL"] as? String {
                        let title = name.isEmpty ? tab["savedTitle"] as? String ?? "" : name
                        let icon = images.flatMap { Favicons.arcImage(itemID: id, directory: $0) }
                        if pin && !path.isEmpty {
                            group.addBookmark(url, title: title, path: path, icon: icon)
                        } else {
                            group.add(url, title: title, pinned: pin, icon: icon)
                        }
                    }
                    let next = pin && data["list"] != nil ? path + [name] : path
                    for child in item["childrenIds"] as? [String] ?? [] {
                        visit(child, pin, next, depth: depth + 1)
                    }
                }
                if let profile = s["profile"] as? NSDictionary {
                    for (key, id) in pairs(c["topAppsContainerIDs"]) where profile.isEqual(key) {
                        visit(id, true, [])
                    }
                }
                for (key, id) in pairs(s["newContainerIDs"] ?? s["containerIDs"]) {
                    let type = (key as? Object)?.keys.first ?? key as? String
                    if type == "pinned" || type == "unpinned" { visit(id, type == "pinned", []) }
                }
                result.append(group)
            }
        }
        return result
    }

    static func html(_ data: Data) throws -> ImportGroup {
        guard let text = String(data: data, encoding: .utf8) else { throw CocoaError(.fileReadCorruptFile) }
        let tags = try NSRegularExpression(
            pattern:
                #"(?is)<h3\b[^>]*>([^<]*)</h3>|<(/?)dl\b[^>]*>|<a\b[^>]*?\sHREF\s*=\s*["']([^"']+)["'][^>]*>([^<]*)</a>"#
        )
        var group = ImportGroup(name: "ブックマーク")
        var path = [String]()
        var title = ""
        tags.enumerateMatches(in: text, range: NSRange(text.startIndex..., in: text)) { match, _, _ in
            guard let match else { return }
            func get(_ i: Int) -> String? {
                guard let range = Range(match.range(at: i), in: text) else { return nil }
                return String(text[range]).replacingOccurrences(of: "&lt;", with: "<").replacingOccurrences(
                    of: "&gt;", with: ">"
                ).replacingOccurrences(of: "&quot;", with: "\"").replacingOccurrences(of: "&#39;", with: "'")
                    .replacingOccurrences(of: "&amp;", with: "&")
            }
            if let name = get(1) {
                title = name
            } else if let close = get(2) {
                if close.isEmpty {
                    path.append(title)
                    title = ""
                } else {
                    _ = path.popLast()
                }
            } else if let url = get(3), path.count < 64 {
                group.addBookmark(url, title: get(4) ?? "", path: path)
            }
        }
        return group
    }
}

extension Session {
    func importPlan(_ groups: [ImportGroup], pins: Bool, regular: Bool, currentSpace: Bool, bookmarks: Bool = true)
        -> [ImportGroup]
    {
        if currentSpace && groups.count != 1 { return [] }
        return groups.compactMap { group in
            var copy = group
            copy.tabs = group.filtered(pins: pins, regular: regular, excluding: currentSpace ? current.tabs : [])
            copy.bookmarks =
                bookmarks ? group.filteredBookmarks(excluding: currentSpace ? current.savedLinks : []) : []
            return copy.count == 0 ? nil : copy
        }
    }

    mutating func applyGroups(_ groups: [ImportGroup], currentSpace: Bool, now: Date) throws {
        guard !groups.isEmpty, !currentSpace || groups.count == 1 else { throw CocoaError(.fileReadCorruptFile) }
        var names = Set((spaces + (stored ?? [])).map(\.name))
        for group in groups {
            var tabs = group.tabs
            for i in tabs.indices {
                tabs[i].viewed = now
                tabs[i].id = UUID()
            }
            var links = group.bookmarks
            for i in links.indices { links[i].id = UUID() }
            if currentSpace {
                current.tabs += tabs
                current.bookmarks = current.savedLinks + links
            } else {
                let base = String(group.name.prefix(60))
                var name = base
                var n = 1
                while names.contains(name) {
                    n += 1
                    name = "\(base) (\(n))"
                }
                names.insert(name)
                spaces.append(
                    Space(
                        name: name, palette: Palette.allCases[spaces.count % Palette.allCases.count], tabs: tabs,
                        bookmarks: links)
                )
            }
        }
        try validate()
    }
}

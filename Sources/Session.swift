import Foundation

enum SearchProvider: String, Codable, CaseIterable, Sendable {
    case google = "Google"
    case duck = "DuckDuckGo"
    case bing = "Bing"

    var searchURL: String {
        switch self {
        case .google: return "https://www.google.com/search"
        case .duck: return "https://duckduckgo.com/"
        case .bing: return "https://www.bing.com/search"
        }
    }
}

enum Address {
    static func web(_ raw: String) -> URL? {
        guard !raw.contains("\\"), raw.rangeOfCharacter(from: .controlCharacters) == nil,
            let u = URL(string: raw), let scheme = u.scheme?.lowercased(),
            ["http", "https"].contains(scheme), let host = u.host, !host.isEmpty,
            u.user == nil, u.password == nil, (0...65535).contains(u.port ?? 0),
            !host.contains("%"), !host.contains(where: { $0.isWhitespace })
        else { return nil }
        return u
    }

    static func origin(_ raw: String) -> String? {
        guard let url = web(raw), var parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
            let scheme = parts.scheme?.lowercased(), let host = parts.host?.lowercased()
        else { return nil }
        parts.scheme = scheme
        parts.host = host
        if parts.port == (scheme == "https" ? 443 : 80) { parts.port = nil }
        parts.path = "/"
        parts.query = nil
        parts.fragment = nil
        return parts.string
    }

    static func sameOrigin(_ a: String, _ b: String) -> Bool {
        guard let first = origin(a) else { return false }
        return first == origin(b)
    }

    // Chromium が補う末尾の / や標準ポートだけで別のページと判定しない。
    static func samePage(_ a: String, _ b: String) -> Bool {
        if a == b { return true }
        guard let lhs = URLComponents(string: a), let rhs = URLComponents(string: b),
            let scheme = lhs.scheme?.lowercased(), scheme == rhs.scheme?.lowercased(),
            let host = lhs.host?.lowercased(), host == rhs.host?.lowercased()
        else { return false }
        let port = scheme == "https" ? 443 : 80
        return (lhs.port ?? port) == (rhs.port ?? port)
            && (lhs.percentEncodedPath.isEmpty ? "/" : lhs.percentEncodedPath)
                == (rhs.percentEncodedPath.isEmpty ? "/" : rhs.percentEncodedPath)
            && lhs.percentEncodedQuery == rhs.percentEncodedQuery
            && lhs.percentEncodedFragment == rhs.percentEncodedFragment
    }

    static func resolve(_ input: String, using provider: SearchProvider = .google) -> URL? {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        if let web = web(text) { return web }
        let authority = String(text.prefix { !"/?#".contains($0) }).lowercased()
        let local =
            authority.range(
                of: #"^(localhost|127(?:\.[0-9]{1,3}){3}|\[::1\])(?::[0-9]+)?$"#, options: .regularExpression
            ) != nil
        guard !text.contains("://"), !text.hasPrefix("//"), !text.contains("\\"),
            !authority.contains("@"), text.rangeOfCharacter(from: .controlCharacters) == nil
        else { return nil }
        if !authority.contains(where: { $0.isWhitespace }), local || authority.contains("."),
            let url = web((local ? "http://" : "https://") + text)
        {
            return url
        }
        // 不正な URL や認証情報付き URL を検索サイトに送らない。
        guard text.range(of: #"^[a-zA-Z][\w+.-]*:"#, options: .regularExpression) == nil
        else { return nil }
        var parts = URLComponents(string: provider.searchURL)!
        parts.queryItems = [URLQueryItem(name: "q", value: text)]
        parts.percentEncodedQuery = parts.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        return parts.url
    }
}

// 設定や拡張機能の操作にだけ Chromium のツールバーを使う。
enum WindowDestination: Equatable {
    case page(URL)
    case tool(String)

    init?(_ address: String) {
        switch address {
        case "chrome://extensions/", "chrome://settings/", "chrome://settings/clearBrowserData",
            "chrome://downloads/", "chrome://history/":
            self = .tool(address)
        default:
            guard let url = Address.web(address) else { return nil }
            if url.scheme?.lowercased() == "https", url.host?.lowercased() == "chromewebstore.google.com",
                url.port == nil || url.port == 443
            {
                self = .tool(address)
            } else {
                self = .page(url)
            }
        }
    }
}

struct PinnedPage: Codable, Equatable, Sendable {
    let address: String
    var title: String
    var icon: Data?
    var closed = false
}

struct Tab: Codable, Identifiable, Equatable, Sendable {
    var id = UUID()
    var address: String {
        didSet {
            if pageIcon != nil, !Address.sameOrigin(address, oldValue) { pageIcon = nil }
        }
    }
    var pageIcon: Data?
    var title: String = ""
    var nickname: String?
    var pin: PinnedPage?
    var pinned: Bool { pin != nil }
    var bookmarkID: UUID?
    var regular: Bool { !pinned && bookmarkID == nil }
    var folder: String?
    var viewed = Date()
    var isClosed: Bool { pin?.closed == true }
    var awayFromPin: Bool { pin.map { !Address.samePage($0.address, address) } ?? false }
    var displayIcon: Data? {
        guard let pin else { return pageIcon }
        guard pin.icon == nil, let pageIcon else { return pin.icon }
        return Address.sameOrigin(pin.address, address) ? pageIcon : nil
    }

    mutating func receiveIcon(_ data: Data, from page: String) {
        guard !data.isEmpty, data.count <= 131072, Address.sameOrigin(page, address) else { return }
        if let pin, Address.sameOrigin(pin.address, page), !awayFromPin || pin.icon == nil {
            self.pin?.icon = data
        }
        pageIcon = pinned && !awayFromPin ? nil : data
    }

    var pinHost: String {
        guard let pin, let name = URL(string: pin.address)?.host else { return host }
        return name.hasPrefix("www.") ? String(name.dropFirst(4)) : name
    }
    var pinLabel: String {
        if let nickname, !nickname.isEmpty { return nickname }
        guard let pin else { return label }
        return pin.title.isEmpty || pin.title == pin.address ? pinHost : pin.title
    }

    init(
        address: String, title: String = "", nickname: String? = nil, pinned: Bool = false,
        folder: String? = nil, viewed: Date = Date()
    ) {
        self.address = address
        self.title = title
        self.nickname = nickname
        self.folder = folder
        self.viewed = viewed
        if pinned { pin = PinnedPage(address: address, title: title) }
    }

    // 1.0 の保存データにはピン留めの有無だけがある。初回の移動より前に固定先を確定する。
    private enum CodingKeys: String, CodingKey {
        case id, address, title, nickname, pinned, pin, folder, viewed, bookmarkID, pageIcon
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(UUID.self, forKey: .id)
        address = try values.decode(String.self, forKey: .address)
        title = try values.decode(String.self, forKey: .title)
        nickname = try values.decodeIfPresent(String.self, forKey: .nickname)
        folder = try values.decodeIfPresent(String.self, forKey: .folder)
        viewed = try values.decode(Date.self, forKey: .viewed)
        bookmarkID = try values.decodeIfPresent(UUID.self, forKey: .bookmarkID)
        pageIcon = try values.decodeIfPresent(Data.self, forKey: .pageIcon)
        pin = try values.decodeIfPresent(PinnedPage.self, forKey: .pin)
        if try values.decode(Bool.self, forKey: .pinned) {
            if pin == nil { pin = PinnedPage(address: address, title: title) }
        } else if pin != nil {
            throw CocoaError(.fileReadCorruptFile)
        }
    }

    func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(id, forKey: .id)
        try values.encode(address, forKey: .address)
        try values.encode(title, forKey: .title)
        try values.encodeIfPresent(nickname, forKey: .nickname)
        try values.encodeIfPresent(bookmarkID, forKey: .bookmarkID)
        try values.encode(pinned, forKey: .pinned)
        try values.encodeIfPresent(pageIcon, forKey: .pageIcon)
        try values.encodeIfPresent(pin, forKey: .pin)
        try values.encodeIfPresent(folder, forKey: .folder)
        try values.encode(viewed, forKey: .viewed)
    }

    mutating func setPin(_ enabled: Bool, folder: String?, icon: Data?, now: Date) -> Bool {
        if enabled && !pinned {
            guard Address.web(address) != nil else { return false }
            bookmarkID = nil
            pin = PinnedPage(address: address, title: title, icon: icon ?? pageIcon)
            pageIcon = nil
        }
        if !enabled {
            if pageIcon == nil, let pin, Address.sameOrigin(pin.address, address) { pageIcon = pin.icon }
            pin = nil
        }
        self.folder = enabled ? folder : nil
        viewed = now
        return true
    }

    mutating func updatePin(icon: Data? = nil) -> Bool {
        guard pinned, !isClosed, Address.web(address) != nil else { return false }
        pin = PinnedPage(address: address, title: title, icon: icon ?? pageIcon ?? (awayFromPin ? nil : pin?.icon))
        pageIcon = nil
        return true
    }
    var host: String {
        guard let url = URL(string: address), let name = url.host else { return address }
        return name + (url.port.map { ":" + String($0) } ?? "")
    }
    var label: String {
        if let nickname, !nickname.isEmpty { return nickname }
        if address == "about:blank" { return "空白のタブ" }
        return title.isEmpty || title == address ? host : title
    }

    func matches(_ request: URL) -> Bool {
        guard let url = Address.web(address), url.scheme == request.scheme, url.host == request.host,
            url.port == request.port
        else { return false }
        return url.path == request.path || url.path.hasPrefix(request.path + "/")
    }
}

struct Archived: Codable, Identifiable, Sendable {
    var tab: Tab
    var time: Date
    var automatic: Bool
    var id: UUID { tab.id }
}

enum Palette: Int, Codable, CaseIterable, Sendable {
    case bay, dusk, dawn, pine
    var symbol: String { ["water.waves", "moon.stars", "sun.horizon", "mountain.2"][rawValue] }
    var name: String { ["凪", "薄暮", "朝焼け", "深緑"][rawValue] }
}

struct Bookmark: Codable, Identifiable, Equatable, Sendable {
    var id = UUID()
    var address: String
    var title: String
    var folder: String?
    var icon: Data?
    var label: String { title.isEmpty ? (URL(string: address)?.host ?? address) : title }
    func matches(_ text: String) -> Bool {
        text.isEmpty || [label, address, folder ?? ""].contains { $0.localizedCaseInsensitiveContains(text) }
    }
}

struct Space: Codable, Identifiable, Sendable {
    static let archiveIconRetention = 20
    var id = UUID()
    var name: String
    var palette: Palette
    var hours = 24
    var github = false
    var repository = ""
    var search: SearchProvider?
    var pinList: Bool?
    var tabs: [Tab] = []
    var selected: UUID?
    var archive: [Archived] = []
    // キーが存在しない旧版と、移行後に全件削除した状態を区別する。
    var bookmarks: [Bookmark]? = []
    var openBookmarkFolders: Set<String>?
    var savedLinks: [Bookmark] { bookmarks ?? [] }

    func bookmark(at address: String) -> Bookmark? {
        savedLinks.first { $0.address == address }
    }

    mutating func receiveBookmarkIcon(_ data: Data, from page: String) {
        guard !data.isEmpty, data.count <= 131072 else { return }
        for (i, link) in savedLinks.enumerated() where link.icon != data && Address.samePage(link.address, page) {
            bookmarks?[i].icon = data
        }
    }

    mutating func saveBookmark(_ item: Bookmark) -> Bool {
        guard Address.web(item.address) != nil else { return false }
        var links = savedLinks
        var item = item
        item.icon = links.first { $0.id == item.id && $0.address == item.address }?.icon
        if item.icon == nil {
            for tab in tabs {
                if let pin = tab.pin, Address.samePage(pin.address, item.address) { item.icon = pin.icon }
                if item.icon == nil && Address.samePage(tab.address, item.address) { item.icon = tab.pageIcon }
                if item.icon != nil { break }
            }
        }
        if let i = links.firstIndex(where: { $0.id == item.id }) {
            if links[i].address != item.address && bookmark(at: item.address) != nil { return false }
            if links[i].address != item.address { detachBookmark(item.id) }
            links[i] = item
        } else {
            guard bookmark(at: item.address) == nil else { return false }
            links.insert(item, at: 0)
        }
        bookmarks = links
        return true
    }

    mutating func removeBookmark(_ id: UUID) {
        detachBookmark(id)
        bookmarks?.removeAll { $0.id == id }
    }

    // 保存先を変更・削除しても閲覧中のページと入力内容を残す。
    private mutating func detachBookmark(_ id: UUID) {
        for i in tabs.indices where tabs[i].bookmarkID == id { tabs[i].bookmarkID = nil }
    }

    mutating func selectBookmark(_ id: UUID, now: Date) {
        guard let link = savedLinks.first(where: { $0.id == id }) else { return }
        if let page = tabs.first(where: { $0.bookmarkID == id }) {
            select(page.id, now: now)
        } else {
            var page = Tab(address: link.address, title: link.title, viewed: now)
            page.bookmarkID = id
            open(page, now: now)
        }
    }

    enum BookmarkTarget {
        case original
        case folder(String?)
    }

    // 固定先を他の場所へ移しても、開いているページは同じ WebSurface で引き継ぐ。
    fileprivate mutating func releasePin(at index: Int, now: Date) {
        if tabs[index].isClosed {
            tabs.remove(at: index)
        } else {
            _ = tabs[index].setPin(false, folder: nil, icon: nil, now: now)
        }
    }

    mutating func movePinToBookmarks(_ id: UUID, target: BookmarkTarget = .original, now: Date) -> UUID? {
        guard let i = tabs.firstIndex(where: { $0.id == id }), let pin = tabs[i].pin,
            Address.web(pin.address) != nil
        else { return nil }
        let existing = bookmark(at: pin.address)
        var entry = existing ?? Bookmark(address: pin.address, title: tabs[i].pinLabel, folder: tabs[i].folder)
        switch target {
        case .original:
            if existing == nil && !saveBookmark(entry) { return nil }
        case .folder(let path):
            if existing == nil, let same = savedLinks.first(where: { Address.samePage($0.address, pin.address) }) {
                entry = same
            }
            entry.folder = path
            guard saveBookmark(entry) else { return nil }
            if let path {
                var expanded = openBookmarkFolders ?? []
                var parent = ""
                for name in BookmarkRow.components(path) {
                    parent = parent.isEmpty ? name : parent + " / " + name
                    expanded.insert(parent)
                }
                openBookmarkFolders = expanded
            }
            // 固定先を表示中なら、タブ欄に増やさずブックマークの行へ選択を引き継ぐ。
            if !pin.closed, !tabs[i].awayFromPin, !tabs.contains(where: { $0.bookmarkID == entry.id }) {
                tabs[i].bookmarkID = entry.id
            }
        }
        releasePin(at: i, now: now)
        return entry.id
    }

    mutating func separateFolderPins(now: Date) {
        guard bookmarks == nil else { return }
        var links = [Bookmark]()
        var remaining = [Tab]()
        for var tab in tabs {
            if let folder = tab.folder, let pin = tab.pin, Address.web(pin.address) != nil {
                links.append(Bookmark(address: pin.address, title: tab.pinLabel, folder: folder, icon: pin.icon))
                if pin.closed { continue }
                _ = tab.setPin(false, folder: nil, icon: nil, now: now)
            }
            remaining.append(tab)
        }
        bookmarks = links
        tabs = remaining
    }
    var active: Tab? { tabs.first { $0.id == selected } }
    var lastOpen: Tab? { tabs.filter { !$0.isClosed }.max { $0.viewed < $1.viewed } }
    var pins: [Tab] { tabs.filter { $0.pinned && $0.folder == nil } }
    var folders: [String] { Array(Set(tabs.compactMap(\.folder))).sorted() }
    var ordered: [Tab] {
        pins
            + folders.flatMap { folder in tabs.filter { $0.folder == folder } }
            + tabs.filter(\.regular)
    }

    mutating func select(_ id: UUID?, now: Date) {
        for i in tabs.indices where tabs[i].id == selected || tabs[i].id == id {
            tabs[i].viewed = now
            if tabs[i].id == id && tabs[i].isClosed { tabs[i].pin?.closed = false }
        }
        selected = id
    }

    mutating func open(_ tab: Tab, foreground: Bool = true, now: Date) {
        tabs.append(tab)
        if foreground { select(tab.id, now: now) }
    }

    mutating func close(_ id: UUID, automatic: Bool, now: Date, remember: Bool = true) {
        guard let index = tabs.firstIndex(where: { $0.id == id }) else { return }
        let tab = tabs[index]
        if let pin = tab.pin {
            guard !automatic, !pin.closed else { return }
            // ページは終了しても、ピンの位置と名前、固定した URL は維持する。
            tabs[index].address = pin.address
            tabs[index].title = pin.title
            tabs[index].pageIcon = nil
            tabs[index].pin?.closed = true
        } else {
            tabs.remove(at: index)
        }
        if remember && tab.bookmarkID == nil && tab.address != "about:blank" && (!tab.pinned || tab.awayFromPin) {
            // ピンの移動先は通常タブとして復元できる。ピンそのものは複製しない。
            var entry = tab.pinned ? Tab(address: tab.address, title: tab.title, viewed: tab.viewed) : tab
            if tab.pinned { entry.pageIcon = tab.pageIcon }
            archive.insert(Archived(tab: entry, time: now, automatic: automatic), at: 0)
            if archive.count > 500 { archive.removeLast(archive.count - 500) }
            pruneArchiveIcons()
        }
        if selected == id {
            selected = nil
            if !automatic { select(lastOpen?.id, now: now) }
        }
    }

    mutating func pruneArchiveIcons() {
        guard archive.count > Self.archiveIconRetention else { return }
        for i in Self.archiveIconRetention..<archive.count {
            if archive[i].tab.pageIcon != nil { archive[i].tab.pageIcon = nil }
            if archive[i].tab.pin?.icon != nil { archive[i].tab.pin?.icon = nil }
        }
    }

    mutating func restore(_ id: UUID, now: Date) {
        guard let index = archive.firstIndex(where: { $0.id == id }) else { return }
        open(archive.remove(at: index).tab, now: now)
    }

    mutating func assign(_ id: UUID, pinned: Bool, folder: String? = nil, icon: Data? = nil, now: Date) -> Bool {
        guard let i = tabs.firstIndex(where: { $0.id == id }) else { return false }
        let changedGroup = tabs[i].pinned != pinned || tabs[i].folder != folder
        guard tabs[i].setPin(pinned, folder: folder, icon: icon, now: now) else { return false }
        if changedGroup {
            let item = tabs.remove(at: i)
            tabs.append(item)
        }
        return true
    }

    mutating func drop(_ id: UUID, on destination: UUID, icon: Data? = nil, now: Date) -> Bool {
        guard id != destination, let from = tabs.firstIndex(where: { $0.id == id }),
            let to = tabs.firstIndex(where: { $0.id == destination })
        else { return false }
        let target = tabs[to]
        guard tabs[from].setPin(target.pinned, folder: target.folder, icon: icon, now: now) else { return false }
        let item = tabs.remove(at: from)
        tabs.insert(item, at: to)
        return true
    }

    func expired(now: Date, protected: Set<UUID>) -> [UUID] {
        guard hours > 0 else { return [] }
        return tabs.filter {
            !$0.pinned && !protected.contains($0.id) && now.timeIntervalSince($0.viewed) >= Double(hours) * 3600
        }.map(\.id)
    }

    func matches(_ requestURL: String) -> UUID? {
        guard let request = Address.web(requestURL) else { return nil }
        return tabs.first { $0.matches(request) }?.id
    }
}

struct Session: Codable, Sendable {
    var spaces = [Space(name: "Work", palette: .bay, github: true), Space(name: "Personal", palette: .dusk)]
    var index = 0
    var stored: [Space]?
    var hasImported: Bool?
    var current: Space {
        get { spaces[index] }
        set { spaces[index] = newValue }
    }
    var active: Tab? { current.active }

    mutating func switchTo(_ target: Int, now: Date) {
        guard spaces.indices.contains(target), target != index else { return }
        current.select(current.selected, now: now)
        index = target
        current.select(current.selected, now: now)
    }

    mutating func sweep(now: Date, playing: Set<UUID>, startup: Bool = false) -> [UUID] {
        var protected = playing
        if !startup, let id = current.selected { protected.insert(id) }
        var closed: [UUID] = []
        for i in spaces.indices {
            let ids = spaces[i].expired(now: now, protected: protected)
            for id in ids { spaces[i].close(id, automatic: true, now: now) }
            closed += ids
        }
        return closed
    }

    enum PinMove: Equatable {
        case moved, duplicate, unavailable
    }

    mutating func movePin(_ id: UUID, to destination: UUID, now: Date) -> PinMove {
        guard let target = spaces.firstIndex(where: { $0.id == destination }), target != index,
            let source = current.tabs.firstIndex(where: { $0.id == id }),
            let pin = current.tabs[source].pin, Address.web(pin.address) != nil
        else { return .unavailable }
        guard
            !spaces[target].tabs.contains(where: {
                $0.pin.map { Address.samePage($0.address, pin.address) } ?? false
            })
        else { return .duplicate }

        // 新しい ID で休止したピンを作る。閲覧先・履歴・アイコンやプロファイルは引き継がない。
        let name = current.tabs[source].pinLabel
        var item = Tab(
            address: pin.address, title: name, nickname: current.tabs[source].nickname,
            pinned: true, viewed: now)
        item.pin?.closed = true
        spaces[target].open(item, foreground: false, now: now)
        current.releasePin(at: source, now: now)
        return .moved
    }

    mutating func reorder(_ id: UUID, by distance: Int) {
        guard let from = spaces.firstIndex(where: { $0.id == id }), spaces.indices.contains(from + distance) else {
            return
        }
        let selected = current.id
        spaces.swapAt(from, from + distance)
        index = spaces.firstIndex { $0.id == selected } ?? 0
    }

    mutating func shelve(now: Date) {
        guard spaces.count > 1 else { return }
        current.select(current.selected, now: now)
        var list = stored ?? []
        list.insert(spaces.remove(at: index), at: 0)
        stored = list
        index = min(index, spaces.count - 1)
        current.select(current.selected, now: now)
    }

    mutating func unshelve(_ id: UUID, now: Date) {
        guard let i = stored?.firstIndex(where: { $0.id == id }),
            var item = stored?.remove(at: i)
        else { return }
        for j in item.tabs.indices { item.tabs[j].viewed = now }
        spaces.append(item)
        switchTo(spaces.count - 1, now: now)
    }

    mutating func importTabs(_ previous: Session, now: Date) throws {
        guard hasImported != true else { return }
        try previous.validate()
        let first = spaces.count
        for original in previous.spaces {
            var space = original
            space.id = UUID()
            if spaces.contains(where: { $0.name == space.name }) {
                space.name = String(space.name.prefix(34)) + "（移行）"
            }
            for i in space.tabs.indices {
                let id = UUID()
                if space.tabs[i].id == original.selected { space.selected = id }
                space.tabs[i].id = id
                space.tabs[i].viewed = now
            }
            for i in space.archive.indices { space.archive[i].tab.id = UUID() }
            spaces.append(space)
        }
        hasImported = true
        switchTo(first + previous.index, now: now)
    }

    mutating func pruneArchiveIcons() {
        for i in spaces.indices { spaces[i].pruneArchiveIcons() }
        if var hidden = stored {
            for i in hidden.indices { hidden[i].pruneArchiveIcons() }
            stored = hidden
        }
    }

    mutating func separateFolderPins(now: Date) {
        for i in spaces.indices { spaces[i].separateFolderPins(now: now) }
        if var hidden = stored {
            for i in hidden.indices { hidden[i].separateFolderPins(now: now) }
            stored = hidden
        }
    }

    func validate() throws {
        let all = spaces + (stored ?? [])
        guard spaces.indices.contains(index), Set(all.map(\.id)).count == all.count else {
            throw CocoaError(.fileReadCorruptFile)
        }
        var ids = Set<UUID>()
        for space in all {
            if ![0, 12, 24, 48, 168, 720].contains(space.hours) || space.name.isEmpty || space.archive.count > 500
                || (space.github && (try? GitHub.scope(space.repository)) == nil)
            {
                throw CocoaError(.fileReadCorruptFile)
            }
            if space.selected != nil && (space.active == nil || space.active?.isClosed == true) {
                throw CocoaError(.fileReadCorruptFile)
            }
            for link in space.savedLinks {
                guard (link.icon?.count ?? 0) <= 131072, Address.web(link.address) != nil,
                    ids.insert(link.id).inserted
                else {
                    throw CocoaError(.fileReadCorruptFile)
                }
            }
            var available = Set(space.savedLinks.map(\.id))
            for item in space.tabs + space.archive.map(\.tab) {
                if let id = item.bookmarkID {
                    guard !item.pinned, available.remove(id) != nil else { throw CocoaError(.fileReadCorruptFile) }
                }
                if let pin = item.pin {
                    guard pin.address == "about:blank" || Address.web(pin.address) != nil,
                        (pin.icon?.count ?? 0) <= 131072, !pin.closed || !item.awayFromPin
                    else { throw CocoaError(.fileReadCorruptFile) }
                }
                guard item.address == "about:blank" || Address.web(item.address) != nil,
                    (item.pageIcon?.count ?? 0) <= 131072,
                    item.pinned || item.folder == nil, ids.insert(item.id).inserted
                else {
                    throw CocoaError(.fileReadCorruptFile)
                }
            }
        }
    }
}

struct SessionStore: Sendable {
    let directory: URL
    var file: URL { directory.appendingPathComponent("Session.json") }
    var previous: URL { directory.appendingPathComponent("Session.previous.json") }
    var legacy: URL { directory.deletingLastPathComponent().appendingPathComponent("Session.json") }
    var profiles: URL { directory.appendingPathComponent("Profiles", isDirectory: true) }

    func prepare() throws {
        try FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700])
    }

    func read() throws -> Session {
        do { return try decode(file) } catch CocoaError.fileReadNoSuchFile {
            if FileManager.default.fileExists(atPath: previous.path) { return try decode(previous) }
            return Session()
        }
    }

    func decode(_ url: URL) throws -> Session {
        let value = try JSONDecoder().decode(Session.self, from: Data(contentsOf: url))
        try value.validate()
        return value
    }

    func upgradeBookmarks(_ original: Session, now: Date) throws -> Session {
        guard (original.spaces + (original.stored ?? [])).contains(where: { $0.bookmarks == nil }) else {
            return original
        }
        var next = original
        next.separateFolderPins(now: now)
        try next.validate()
        let source = FileManager.default.fileExists(atPath: file.path) ? file : previous
        if FileManager.default.fileExists(atPath: source.path) {
            let snapshot = directory.appendingPathComponent("Session.before-bookmarks-\(UUID().uuidString).json")
            try FileManager.default.copyItem(at: source, to: snapshot)
        }
        try write(next)
        return next
    }

    func keepDamagedFile() throws {
        let copy = directory.appendingPathComponent("Session.damaged-\(UUID().uuidString).json")
        try FileManager.default.copyItem(at: file, to: copy)
    }

    func write(_ session: Session, backup: Bool = false) throws {
        try write(session, to: backup ? previous : file)
    }

    func write(_ session: Session, to target: URL) throws {
        let data = try JSONEncoder().encode(session)
        try data.write(to: target, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: target.path)
    }
}

final class SessionPersistence: @unchecked Sendable {
    private let store: SessionStore
    private let queue = DispatchQueue(label: "local.nagi.session.save", qos: .utility)
    private let lock = NSLock()
    private var latestGeneration: UInt64 = 0

    init(store: SessionStore) {
        self.store = store
    }

    func isLatest(_ generation: UInt64) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return generation == latestGeneration
    }

    @discardableResult
    func enqueue(_ session: Session, completion: @escaping @Sendable (UInt64, Error?) -> Void) -> UInt64 {
        lock.lock()
        latestGeneration &+= 1
        let generation = latestGeneration
        lock.unlock()
        queue.async { [store] in
            if !self.isLatest(generation) { return }
            do {
                try store.write(session)
                completion(generation, nil)
            } catch {
                completion(generation, error)
            }
        }
        return generation
    }

    func flushAndWrite(_ session: Session, backup: Bool = false) throws {
        if !backup {
            lock.lock()
            latestGeneration &+= 1
            lock.unlock()
        }
        try queue.sync {
            try store.write(session, backup: backup)
        }
    }

    func flush<T>(_ operation: () throws -> T) throws -> T {
        lock.lock()
        latestGeneration &+= 1
        lock.unlock()
        return try queue.sync {
            try operation()
        }
    }
}

// Chromium は離脱確認の後、非同期でタブの終了を通知する。
// その間に届いた復元操作は、要求したスペースの直近のタブに結び付ける。
struct CloseSequence {
    private var requests = [(space: UUID, tab: UUID, undo: Bool)]()

    mutating func begin(_ tab: UUID, in space: UUID) {
        guard !requests.contains(where: { $0.tab == tab }) else { return }
        requests.append((space, tab, false))
    }

    mutating func requestUndo(in space: UUID) -> Bool {
        guard let index = requests.lastIndex(where: { $0.space == space && !$0.undo }) else { return false }
        requests[index].undo = true
        return true
    }

    @discardableResult mutating func finish(_ tab: UUID) -> Bool {
        guard let i = requests.firstIndex(where: { $0.tab == tab }) else { return false }
        return requests.remove(at: i).undo
    }
}
struct BookmarkRow: Identifiable {
    enum Key: Hashable {
        case folder(String)
        case link(UUID)
    }
    let id: Key
    let depth: Int
    let name: String
    let link: Bookmark?

    static func components(_ folder: String) -> [String] {
        let parts = folder.components(separatedBy: " / ")
        return parts.count > 32 || parts.contains("") ? [folder] : parts
    }

    static func visible(_ links: [Bookmark], expanded: Set<String>) -> [Self] {
        var children = [String: [Self]]()
        var seen = Set<String>()
        for link in links {
            var parent = ""
            var depth = 0
            if let folder = link.folder, !folder.isEmpty {
                for name in components(folder) {
                    let path = parent.isEmpty ? name : parent + " / " + name
                    if seen.insert(path).inserted {
                        children[parent, default: []].append(
                            Self(id: .folder(path), depth: depth, name: name, link: nil))
                    }
                    parent = path
                    depth += 1
                }
            }
            children[parent, default: []].append(
                Self(id: .link(link.id), depth: depth, name: link.label, link: link))
        }
        var rows = [Self]()
        func append(_ parent: String) {
            for row in children[parent] ?? [] {
                rows.append(row)
                if case .folder(let path) = row.id, expanded.contains(path) { append(path) }
            }
        }
        append("")
        return rows
    }
}

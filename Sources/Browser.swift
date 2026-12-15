import SwiftUI

struct NavigationState {
    var loading = false
    var back = false
    var forward = false
    var media = false
    var error = ""
    var matches = ""
    var muted = false
    var link = ""

    mutating func updateLoading(_ value: String) {
        let flags = value.map { $0 == "1" }
        guard flags.count == 3 else { return }
        loading = flags[0]
        back = flags[1]
        forward = flags[2]
    }
}

enum Panel: Identifiable {
    case archive, newSpace, editSpace, newPin
    case bookmarks
    case bookmarkEditor(Bookmark)
    case folder(UUID)
    case rename(UUID)
    case about, extensions, downloads, spaces, browserImport
    var id: String { String(describing: self) }
}

struct Download: Identifiable {
    enum Phase: String, Decodable { case running, done, canceled, failed }
    struct Progress: Decodable {
        let number: UInt
        let path: String
        let received: Int64
        let total: Int64
        let state: Phase
    }
    var id = UUID()
    let spaceID: UUID
    let tabID: UUID
    var progress: Progress
    var name: String { URL(fileURLWithPath: progress.path).lastPathComponent }
    var active: Bool { progress.state == .running }
}

@MainActor final class Browser: ObservableObject {
    let store: SessionStore
    let defaultBrowser = DefaultBrowser()
    let updater: AppUpdater
    let isDevelopmentBuild = Bundle.main.bundleIdentifier?.hasSuffix(".development") == true
    @Published private(set) var session: Session {
        didSet {
            if session.current.id != oldValue.current.id {
                hiddenSidebarSections.removeAll()
                expandedPullGroups.removeAll()
            }
            scheduleSave()
        }
    }
    @Published private(set) var navigation: [UUID: NavigationState] = [:]
    @Published private(set) var feed = Feed()
    @Published private(set) var lastFetch: Date?
    @Published private(set) var fetching = false
    @Published private(set) var githubError: String?
    @Published var panel: Panel? {
        didSet {
            if case .about = oldValue {
                if case .about = panel { return }
                updater.deferAutomaticRestart()
            }
        }
    }
    @Published var sidebar = UserDefaults.standard.object(forKey: "showSidebar") as? Bool ?? true {
        didSet {
            guard sidebar != oldValue else { return }
            UserDefaults.standard.set(sidebar, forKey: "showSidebar")
            if sidebar { isSidebarPeeking = false }
            onSidebarDockedChanged?(sidebar)
        }
    }
    @Published private(set) var isSidebarPeeking = false
    @Published private(set) var animateSidebarTransition = true
    @Published var hiddenSidebarSections = Set<String>()
    @Published var expandedPullGroups = Set<String>()
    @Published var locationRequest = 0
    @Published var homeRequest = 0
    @Published private(set) var movedBookmark: (id: UUID, request: UUID)?
    @Published private(set) var movedTab: (id: UUID, request: UUID)?
    @Published var showFind = false
    @Published var findText = ""
    @Published var message = ""
    @Published private(set) var checking = false
    @Published private(set) var updateError = false
    @Published private(set) var latestEngine = UserDefaults.standard.string(forKey: "lastEngine").flatMap(
        Engine.init)
    @Published private(set) var checkedAt = UserDefaults.standard.object(forKey: "lastEngineCheck") as? Date
    @Published var automaticCheck =
        UserDefaults.standard.object(forKey: "checkEngine") as? Bool
        ?? (Bundle.main.bundleIdentifier?.hasSuffix(".development") == true)
    {
        didSet {
            UserDefaults.standard.set(automaticCheck, forKey: "checkEngine")
            if automaticCheck { checkEngine() }
        }
    }
    private var lastCheckAttempt = Date.distantPast
    var available: Engine? {
        guard let latestEngine, let current = Engine.current, latestEngine > current else { return nil }
        return latestEngine
    }
    @Published var failure = ""
    @Published var now = Date()
    private var generation = UUID()
    private var feedCache: [UUID: (String, Feed, Date)] = [:]
    private var pageWindows: [UUID: PageWindow] = [:]
    private var pages: [UUID: WebSurface] = [:]
    private var tokens: [UUID: UUID] = [:]
    private var pendingSave: DispatchWorkItem?
    private var clearMessage: DispatchWorkItem?
    private var refreshTimer: Timer?
    private var iconTask: Task<Void, Never>?
    private var lastAttempt = Date.distantPast
    private var stopped = false
    private var closeQueue: [UUID] = []
    private var batchIDs = Set<UUID>()
    private var interruptedTransferTabs = Set<UUID>()
    private var waitingForClose: UUID?
    private var pendingRemoval: UUID?
    private var finish: (() -> Void)?
    private var closing = Set<UUID>()
    private var closeSequence = CloseSequence()
    @Published private(set) var busy = false
    @Published private(set) var downloads: [Download] = []
    @Published private(set) var fullScreenID: UUID?
    private var enteredFullScreen = false
    weak var window: NSWindow?
    var onBeforeRestartShutdown: (() throws -> Void)?
    var onBatchCancelled: (() -> Void)?
    var onStopped: ((PreparedUpdate?) -> Void)?
    var onSidebarDockedChanged: ((Bool) -> Void)?
    var onSidebarDismissRequest: (() -> Void)?
    private var restartAfterShutdown = false
    private var pendingUpdateRestart = false
    var currentDownloads: [Download] { downloads.filter { $0.spaceID == space.id } }
    var fullScreen: Bool { fullScreenID != nil }
    var canImport: Bool {
        session.hasImported != true && FileManager.default.fileExists(atPath: store.legacy.path)
    }
    var profilePath: String { store.profiles.appendingPathComponent(space.id.uuidString).path }
    private var transferring: Set<UUID> { Set(downloads.filter(\.active).map(\.tabID)) }

    var space: Space { session.current }
    var tab: Tab? { session.active }
    var page: WebSurface? { tab.flatMap { pages[$0.id] } }
    var state: NavigationState { tab.flatMap { navigation[$0.id] } ?? NavigationState() }
    var chrome: URL? { NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.google.Chrome") }

    init(store: SessionStore, session: Session) {
        self.store = store
        self.session = session
        self.updater = AppUpdater(storeDirectory: store.directory)
        self.updater.onAutomaticUpdateAvailable = { [weak self] release in
            self?.toast("Nagi \(release.version.raw) を利用できます。「Nagi について」からアップデートできます")
        }
        self.updater.onUpdateReadyForManualRestart = { [weak self] release in
            self?.toast("Nagi \(release.version.raw) の準備が完了しました。「Nagi について」から再起動して適用できます")
        }
        self.updater.onReadyToRestart = { [weak self] in
            self?.restartForUpdate()
        }
    }

    func begin() {
        do { try store.write(session, backup: true) } catch { toast("復元用のコピーを保存できません") }
        updater.begin()
        checkEngine()
        sweep(startup: true)
        restoreIcons()
        display()
        refresh()
        refreshTimer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
    }

    private func restoreIcons() {
        iconTask?.cancel()
        let snapshots = session.spaces.map { space in
            let missing = space.savedLinks.filter { $0.icon == nil }.map { link in
                var candidate = Tab(address: link.address)
                candidate.id = link.id
                return candidate
            }
            return (space.id, space.tabs + missing, store.profile(space.id))
        }
        iconTask = Task { [weak self] in
            for (id, tabs, profile) in snapshots {
                guard !Task.isCancelled else { return }
                let worker = Task.detached(priority: .utility) { Favicons.lookup(tabs, profile: profile) }
                let matches = await withTaskCancellationHandler {
                    await worker.value
                } onCancel: {
                    worker.cancel()
                }
                guard !Task.isCancelled, let self, !self.stopped else { return }
                guard !matches.isEmpty, let s = self.session.spaces.firstIndex(where: { $0.id == id }) else {
                    continue
                }
                var entries = self.session.spaces[s].tabs
                let positions = Dictionary(uniqueKeysWithValues: entries.indices.map { (entries[$0].id, $0) })
                var links = self.session.spaces[s].savedLinks
                let linkPositions = Dictionary(uniqueKeysWithValues: links.indices.map { (links[$0].id, $0) })
                for match in matches {
                    if let i = linkPositions[match.id], links[i].address == match.address, links[i].icon == nil {
                        links[i].icon = match.image
                    }
                    if let i = positions[match.id] { match.apply(to: &entries[i]) }
                }
                if links != self.session.spaces[s].savedLinks { self.session.spaces[s].bookmarks = links }
                if entries != self.session.spaces[s].tabs { self.session.spaces[s].tabs = entries }
            }
        }
    }

    func tick() {
        guard !stopped, !busy else { return }
        now = Date()
        updater.check()
        checkEngine()
        sweep()
        if now.timeIntervalSince(lastAttempt) >= 295 { refresh() }
    }

    func checkAppUpdate(manual: Bool = false) {
        guard !stopped else { return }
        updater.check(manual: manual)
    }

    private func restartForUpdate() {
        guard !stopped else {
            updater.cancelPendingRestart()
            return
        }
        pendingUpdateRestart = true
        if panel != nil {
            panel = nil
        }
        DispatchQueue.main.async { [weak self] in
            self?.continueUpdateRestart()
        }
    }

    func continueUpdateRestart() {
        guard pendingUpdateRestart, window?.attachedSheet == nil else { return }
        pendingUpdateRestart = false
        shutdown(forUpdate: true)
    }

    func makeDefaultBrowser() {
        guard !busy, !stopped, defaultBrowser.canRequest else { return }
        Task {
            await defaultBrowser.request()
            guard !stopped, !busy, panel == nil else { return }
            switch defaultBrowser.phase {
            case .ready: toast("Nagi をデフォルトブラウザに設定しました")
            case .cancelled: toast("デフォルトブラウザの変更をキャンセルしました")
            case .unconfirmed: panel = .about
            case .requesting: break
            }
        }
    }

    func checkEngine(manual: Bool = false) {
        let time = Date()
        guard !checking, !stopped,
            manual
                || (automaticCheck && time.timeIntervalSince(checkedAt ?? .distantPast) >= 86400
                    && time.timeIntervalSince(lastCheckAttempt) > 3600)
        else { return }
        checking = true
        updateError = false
        lastCheckAttempt = time
        Task {
            defer { checking = false }
            do {
                let release = try await EngineRelease.fetch()
                guard !stopped else { return }
                checkedAt = Date()
                latestEngine = release.engine
                UserDefaults.standard.set(release.engine.name, forKey: "lastEngine")
                UserDefaults.standard.set(checkedAt, forKey: "lastEngineCheck")
                if available != nil && !manual { toast("新しい Chromium を利用できます。「Nagi について」を確認してください") }
            } catch { updateError = true }
        }
    }

    func refresh() {
        guard !fetching, space.github, !stopped, !busy else { return }
        let repo = space.repository
        let token = generation
        fetching = true
        lastAttempt = Date()
        Task {
            let result = await Task.detached(priority: .utility) { Result { try GitHub.fetch(repo) } }.value
            guard !self.stopped, token == self.generation else { return }
            self.fetching = false
            switch result {
            case .success(let feed):
                self.feed = feed
                let timestamp = Date()
                self.lastFetch = timestamp
                self.feedCache[self.space.id] = (repo, feed, timestamp)
                self.githubError = feed.partial ? "一部の情報を取得できませんでした。" : nil
            case .failure(let error):
                self.githubError = error.localizedDescription
            }
        }
    }

    private func resetFeed() {
        generation = UUID()
        fetching = false
        githubError = nil
        if space.github, let cached = feedCache[space.id], cached.0 == space.repository {
            feed = cached.1
            lastFetch = cached.2
            lastAttempt = cached.2
            if cached.1.partial { githubError = "一部の情報を取得できませんでした。" }
            if Date().timeIntervalSince(cached.2) < 295 { return }
        } else {
            feedCache.removeValue(forKey: space.id)
            feed = Feed()
            lastFetch = nil
        }
        refresh()
    }

    private func scheduleSave() {
        pendingSave?.cancel()
        let item = DispatchWorkItem { [weak self] in self?.save() }
        pendingSave = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: item)
    }

    private func save() {
        do {
            try store.write(session)
            failure = ""
        } catch { failure = "タブを保存できません。空き容量とアクセス権を確認してください。" }
    }

    private func showActiveTransfer(for tabID: UUID? = nil) {
        let transfer =
            tabID.flatMap { id in downloads.first(where: { $0.active && $0.tabID == id }) }
            ?? downloads.first(where: \.active)
        guard let transfer,
            let position = session.spaces.firstIndex(where: { $0.id == transfer.spaceID })
        else { return }
        switchSpace(position)
        panel = .downloads
        toast("ダウンロードの完了を待つか、キャンセルしてください")
    }

    private func showTransferBlocked(interrupted: Set<UUID>) {
        if let download = downloads.first(where: { interrupted.contains($0.tabID) }),
            let position = session.spaces.firstIndex(where: { $0.id == download.spaceID })
        {
            switchSpace(position)
            panel = .downloads
            toast("終了処理中に開始されたダウンロードが中断されたため、処理を中止しました")
            return
        }
        if let transfer = downloads.first(where: \.active),
            let position = session.spaces.firstIndex(where: { $0.id == transfer.spaceID })
        {
            switchSpace(position)
            panel = .downloads
            toast("ダウンロードの完了を待つか、キャンセルしてください")
            return
        }
        toast("終了処理中に開始されたダウンロードが中断されたため、処理を中止しました")
    }

    func shutdown(forUpdate: Bool = false) {
        guard !stopped, !busy else {
            if forUpdate { updater.cancelPendingRestart() }
            return
        }
        if let blockedWindow = pageWindows.values.first(where: { $0.window.attachedSheet != nil }) {
            if forUpdate { updater.cancelPendingRestart() }
            blockedWindow.window.makeKeyAndOrderFront(nil)
            toast("別ウインドウの確認を完了してからやり直してください")
            return
        }
        guard transferring.isEmpty else {
            if forUpdate { updater.cancelPendingRestart() }
            showActiveTransfer()
            return
        }
        guard closing.isEmpty else {
            if forUpdate { updater.cancelPendingRestart() }
            toast("タブを閉じています")
            return
        }
        if !forUpdate {
            pendingUpdateRestart = false
            updater.cancelPendingRestart()
        }
        restartAfterShutdown = forUpdate
        interruptedTransferTabs.removeAll()
        exitVideo()
        busy = true
        CloseBrowserTools { [weak self] allowed in
            guard let self else { return }
            guard allowed, self.transferring.isEmpty, self.interruptedTransferTabs.isEmpty else {
                let hasActive = !self.transferring.isEmpty
                let interrupted = self.interruptedTransferTabs
                self.cancelBatch()
                if hasActive {
                    self.showActiveTransfer()
                } else if !interrupted.isEmpty {
                    self.showTransferBlocked(interrupted: interrupted)
                }
                return
            }
            self.closeAll(Set(self.pages.keys)) { [weak self] in
                guard let self else { return }
                guard self.transferring.isEmpty, self.interruptedTransferTabs.isEmpty else {
                    let hasActive = !self.transferring.isEmpty
                    let interrupted = self.interruptedTransferTabs
                    self.cancelBatch()
                    if hasActive {
                        self.showActiveTransfer()
                    } else {
                        self.showTransferBlocked(interrupted: interrupted)
                    }
                    return
                }
                self.batchIDs.removeAll()
                self.interruptedTransferTabs.removeAll()
                self.session.current.select(self.space.selected, now: Date())
                self.pendingSave?.cancel()
                self.save()
                guard self.failure.isEmpty else {
                    self.cancelBatch()
                    return
                }
                if self.restartAfterShutdown, let prepareRestart = self.onBeforeRestartShutdown {
                    do {
                        try prepareRestart()
                    } catch {
                        let reason =
                            (error as? LocalizedError)?.errorDescription
                            ?? "外部リンクを保存できなかったため再起動を中止しました。"
                        self.cancelBatch()
                        self.toast(reason)
                        return
                    }
                }
                self.stopped = true
                let prepared = self.restartAfterShutdown ? self.updater.consumePendingInstall() : nil
                self.restartAfterShutdown = false
                self.updater.stop()
                self.iconTask?.cancel()
                self.refreshTimer?.invalidate()
                self.onStopped?(prepared)
                StopChromium()
            }
        }
    }

    private func closeAll(_ ids: Set<UUID>, completion: @escaping () -> Void) {
        if !busy { interruptedTransferTabs.removeAll() }
        busy = true
        batchIDs = ids
        finish = completion
        closeQueue = ids.filter { $0 != tab?.id }
        if let active = tab?.id, ids.contains(active) { closeQueue.append(active) }
        closeNext()
    }

    private func closeNext() {
        if !interruptedTransferTabs.isDisjoint(with: batchIDs) {
            let interrupted = interruptedTransferTabs.intersection(batchIDs)
            cancelBatch()
            showTransferBlocked(interrupted: interrupted)
            return
        }
        while let id = closeQueue.first {
            closeQueue.removeFirst()
            if transferring.contains(id) {
                cancelBatch()
                showActiveTransfer(for: id)
                return
            }
            guard let page = pages[id] else { continue }
            waitingForClose = id
            page.requestClose(false)
            return
        }
        waitingForClose = nil
        let action = finish
        finish = nil
        action?()
    }

    private func cancelBatch() {
        waitingForClose = nil
        finish = nil
        closeQueue = []
        batchIDs.removeAll()
        interruptedTransferTabs.removeAll()
        busy = false
        if restartAfterShutdown {
            restartAfterShutdown = false
            updater.cancelPendingRestart()
        }
        display()
        onBatchCancelled?()
    }

    func toast(_ text: String) {
        clearMessage?.cancel()
        message = text
        let item = DispatchWorkItem { [weak self] in self?.message = "" }
        clearMessage = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.6, execute: item)
    }

    func sweep(startup: Bool = false) {
        let playing = Set(navigation.compactMap { $0.value.media ? $0.key : nil })
        var next = session
        let time = Date()
        var protected = playing.union(transferring).union(closing)
        if let selected = tab?.id { protected.insert(selected) }
        for space in session.spaces {
            for id in space.expired(now: time, protected: protected) {
                if let page = pages[id] {
                    closing.insert(id)
                    page.requestClose(true)
                }
            }
        }
        let ids = next.sweep(now: time, playing: playing.union(pages.keys), startup: startup)
        if !ids.isEmpty {
            session = next
            ids.forEach(dispose)
            toast("\(ids.count) 件のタブをアーカイブしました")
        }
    }

    private func dispose(_ id: UUID) {
        closing.remove(id)
        closeSequence.finish(id)
        for index in downloads.indices where downloads[index].tabID == id && downloads[index].active {
            if busy { interruptedTransferTabs.insert(id) }
            let previous = downloads[index].progress
            downloads[index].progress = .init(
                number: previous.number, path: previous.path, received: previous.received,
                total: previous.total, state: .failed)
        }
        tokens.removeValue(forKey: id)
        pages.removeValue(forKey: id)?.closePage()
        navigation.removeValue(forKey: id)
        pageWindows.removeValue(forKey: id)?.finish()
    }

    private func display() {
        guard !busy, let tab, pages[tab.id] == nil else { return }
        makePage(tab.id).navigate(tab.address)
    }

    private func makePage(_ id: UUID, in source: Space? = nil) -> WebSurface {
        let profile = source ?? space
        let path = store.profiles.appendingPathComponent(profile.id.uuidString).path
        let token = UUID()
        tokens[id] = token
        let surface = WebSurface(profile: path) { [weak self] key, value in
            DispatchQueue.main.async {
                guard let self, self.tokens[id] == token else { return }
                self.receive(id, key, value)
            }
        }
        surface.spaceName = profile.name
        surface.popupHandler = { [weak self] url, background, separate in
            guard let self, !self.busy, !self.closing.contains(id),
                url == "about:blank" || Address.web(url) != nil
            else { return nil }
            let item = Tab(address: url)
            let index: Int
            if let child = self.pageWindows[id] {
                guard let origin = self.session.spaces.firstIndex(where: { $0.id == child.spaceID }) else {
                    return nil
                }
                index = origin
            } else {
                guard self.tab?.id == id, self.panel == nil else { return nil }
                index = self.session.index
            }
            let origin = self.session.spaces[index]
            // Chromium が子ページを生成する。ここで再読み込みすると window.opener が失われる。
            if separate { return self.makeWindow(item, in: origin) }
            if !background {
                if let child = self.pageWindows[id] {
                    guard self.window?.attachedSheet == nil else { return nil }
                    self.switchSpace(index)
                    self.window?.makeKeyAndOrderFront(nil)
                    child.endFind()
                }
                self.endFind()
                self.exitVideo()
            }
            self.session.spaces[index].open(item, foreground: !background, now: Date())
            return self.makePage(item.id, in: origin)
        }
        pages[id] = surface
        navigation[id] = NavigationState(loading: true)
        return surface
    }

    private func receiveDownload(_ id: UUID, _ value: String, owner: UUID) {
        guard let change = try? JSONDecoder().decode(Download.Progress.self, from: Data(value.utf8)) else {
            return
        }
        if let index = downloads.firstIndex(where: { $0.tabID == id && $0.progress.number == change.number }) {
            downloads[index].progress = change
        } else {
            downloads.insert(Download(spaceID: owner, tabID: id, progress: change), at: 0)
        }
        if owner == space.id {
            if change.state == .done { toast("保存しました　" + URL(fileURLWithPath: change.path).lastPathComponent) }
            if change.state == .failed { toast("ダウンロードが中断されました") }
        }
    }

    func showDownloads(in spaceID: UUID) {
        guard !busy, let i = session.spaces.firstIndex(where: { $0.id == spaceID }) else { return }
        switchSpace(i)
        window?.makeKeyAndOrderFront(nil)
        panel = .downloads
    }

    private func openWindow(_ url: URL, in source: Space) {
        makeWindow(Tab(address: url.absoluteString), in: source).navigate(url.absoluteString)
    }

    private func makeWindow(_ item: Tab, in source: Space) -> WebSurface {
        let surface = makePage(item.id, in: source)
        let child = PageWindow(owner: self, spaceID: source.id, tab: item, surface: surface)
        pageWindows[item.id] = child
        child.window.makeKeyAndOrderFront(nil)
        return surface
    }

    private func receiveWindow(_ child: PageWindow, _ key: String, _ value: String) {
        let id = child.item.id
        switch key {
        case "transfer": receiveDownload(id, value, owner: child.spaceID)
        case "window":
            guard !busy, let origin = child.space, let url = Address.web(value) else { return }
            openWindow(url, in: origin)
        case "open", "background":
            guard !busy, let url = Address.web(value),
                let i = session.spaces.firstIndex(where: { $0.id == child.spaceID })
            else { return }
            if key == "open" {
                child.openTab(url)
            } else {
                session.spaces[i].open(Tab(address: url.absoluteString), foreground: false, now: Date())
            }
        case "keep", "cancelClose":
            closing.remove(id)
            if waitingForClose == id { cancelBatch() }
            child.window.makeKeyAndOrderFront(nil)
        case "closed", "aborted":
            dispose(id)
            if waitingForClose == id {
                waitingForClose = nil
                closeNext()
            }
        default: child.receive(key, value)
        }
    }

    private func receive(_ id: UUID, _ key: String, _ value: String) {
        guard !stopped else { return }
        if let child = pageWindows[id] {
            receiveWindow(child, key, value)
            return
        }
        guard let s = session.spaces.firstIndex(where: { $0.tabs.contains(where: { $0.id == id }) }),
            let t = session.spaces[s].tabs.firstIndex(where: { $0.id == id })
        else { return }
        switch key {
        case "title":
            let clean = value.components(separatedBy: .controlCharacters).joined(separator: " ")
            let title = String(clean.prefix(512))
            session.spaces[s].tabs[t].title = title
            let item = session.spaces[s].tabs[t]
            if let pin = item.pin, !item.awayFromPin, pin.title.isEmpty || pin.title == pin.address {
                session.spaces[s].tabs[t].pin?.title = title
            }
        case "url":
            guard Address.web(value) != nil || value == "about:blank" else { return }
            session.spaces[s].tabs[t].address = value
        case "icon":
            guard let page = pages[id], page.iconPage == value, let png = page.faviconPNG else { return }
            var item = session.spaces[s].tabs[t]
            item.receiveIcon(png, from: value)
            if Address.samePage(item.address, value) { session.spaces[s].receiveBookmarkIcon(png, from: value) }
            if item != session.spaces[s].tabs[t] { session.spaces[s].tabs[t] = item }
        case "link":
            if navigation[id]?.link != value { navigation[id]?.link = value }
        case "transfer": receiveDownload(id, value, owner: session.spaces[s].id)
        case "fullscreen":
            if value == "1", id == tab?.id, let window {
                fullScreenID = id
                enteredFullScreen = !window.styleMask.contains(.fullScreen)
                if enteredFullScreen { window.toggleFullScreen(nil) }
            } else if id == fullScreenID {
                exitVideo(notify: false)
            } else if value == "1" {
                pages[id]?.exitFullscreen()
            }
        case "state": navigation[id]?.updateLoading(value)
        case "error": navigation[id]?.error = value
        case "media": navigation[id]?.media = value == "1"
        case "found": navigation[id]?.matches = value
        case "window":
            guard !busy, id == tab?.id, panel == nil, let url = Address.web(value) else { return }
            openWindow(url, in: space)
        case "open", "background":
            guard !busy, let url = Address.web(value) else { return }
            if key == "open" && tab?.id == id {
                open(url)
            } else {
                session.spaces[s].open(Tab(address: url.absoluteString), foreground: false, now: Date())
                if session.index == s { toast("バックグラウンドで開きました") }
            }
        case "keep", "cancelClose":
            closing.remove(id)
            closeSequence.finish(id)
            if id == waitingForClose {
                cancelBatch()
                if s != session.index {
                    session.switchTo(s, now: Date())
                    resetFeed()
                }
                select(id)
            }
            if key == "keep" {
                session.spaces[s].tabs[t].viewed = Date()
                toast("保存確認が必要なタブを残しました")
            }
        case "closed", "aborted":
            if tab?.id == id {
                endFind()
                exitVideo(notify: false)
            }
            if id == waitingForClose {
                dispose(id)
                waitingForClose = nil
                closeNext()
                return
            }
            let auto = value == "auto"
            if closeSequence.finish(id) && key == "closed" {
                session.spaces[s].select(id, now: Date())
            } else if !auto || (tab?.id != id && !session.spaces[s].tabs[t].pinned) {
                session.spaces[s].close(id, automatic: auto, now: Date(), remember: key != "aborted")
            }
            dispose(id)
            display()
            if key == "aborted" { toast("新しいタブを開けませんでした") }
        default: break
        }
    }

    func switchSpace(_ position: Int) {
        guard !busy, session.spaces.indices.contains(position), session.index != position else { return }
        exitVideo()
        endFind()
        sweep()
        session.switchTo(position, now: Date())
        display()
        resetFeed()
    }

    func saveSpace(
        name: String, palette: Palette, hours: Int, github: Bool, repo: String, new: Bool, search: SearchProvider
    ) {
        var target = new ? Space(name: name, palette: palette) : space
        target.name = name
        target.palette = palette
        target.hours = hours
        target.github = github
        target.repository = github ? repo : ((try? GitHub.scope(repo)) == nil ? "" : repo)
        target.search = search
        panel = nil
        if new {
            session.spaces.append(target)
            switchSpace(session.spaces.count - 1)
        } else {
            session.current = target
            for item in target.tabs { pages[item.id]?.spaceName = name }
            for child in pageWindows.values where child.spaceID == target.id { child.surface.spaceName = name }
            resetFeed()
            sweep()
        }
    }

    func select(_ id: UUID?) {
        guard !busy, id == nil || space.tabs.contains(where: { $0.id == id }) else { return }
        exitVideo()
        endFind()
        session.current.select(id, now: Date())
        display()
    }

    func newTab() {
        select(nil)
        homeRequest += 1
    }

    func cycle(_ delta: Int) {
        let tabs = space.ordered
        guard !tabs.isEmpty else { return }
        let i = tabs.firstIndex { $0.id == space.selected } ?? (delta > 0 ? -1 : 0)
        select(tabs[(i + delta + tabs.count) % tabs.count].id)
    }

    @discardableResult func navigate(_ input: String) -> Bool {
        guard !busy, let url = Address.resolve(input, using: space.search ?? .google) else {
            toast("Web の URL または検索語を入力してください")
            return false
        }
        if let page, let id = tab?.id {
            endFind()
            navigation[id]?.error = ""
            page.navigate(url.absoluteString)
        } else {
            open(url)
        }
        return true
    }

    func open(_ url: URL) {
        guard !busy, Address.web(url.absoluteString) != nil else { return }
        exitVideo()
        endFind()
        session.current.open(Tab(address: url.absoluteString), now: Date())
        display()
    }

    func openPull(_ pull: Pull, section: String? = nil) {
        guard let url = Address.web(pull.url), url.host == "github.com", url.scheme == "https" else { return }
        let destination = section.map { url.appendingPathComponent($0) } ?? url
        if let existing = space.matches(destination.absoluteString) { select(existing) } else { open(destination) }
    }

    func close(_ id: UUID) {
        guard !busy, !closing.contains(id) else { return }
        guard !transferring.contains(id) else {
            if let child = pageWindows[id] { showDownloads(in: child.spaceID) } else { panel = .downloads }
            return
        }
        if let surface = pages[id] {
            closing.insert(id)
            if pageWindows[id] == nil { closeSequence.begin(id, in: space.id) }
            surface.requestClose(false)
        } else {
            session.current.close(id, automatic: false, now: Date())
            display()
        }
    }

    func closeActive() {
        if let id = tab?.id {
            close(id)
        } else if let last = space.lastOpen {
            select(last.id)
        } else {
            NSApp.keyWindow?.performClose(nil)
        }
    }

    func restoreLatest() {
        if closeSequence.requestUndo(in: space.id) { return }
        if let first = space.archive.first { restore(first.id) }
    }

    func restore(_ id: UUID) {
        exitVideo()
        endFind()
        session.current.restore(id, now: Date())
        display()
        panel = nil
    }

    @discardableResult func assign(_ id: UUID, pinned: Bool, folder: String? = nil) -> Bool {
        guard !busy, !closing.contains(id), space.tabs.contains(where: { $0.id == id }) else { return false }
        guard session.current.assign(id, pinned: pinned, folder: folder, now: Date())
        else {
            toast("Web ページを開いてからピン留めしてください")
            return false
        }
        movedTab = (id, UUID())
        return true
    }

    func editBookmark(_ item: Tab?) {
        guard let item else {
            panel = .bookmarks
            return
        }
        guard Address.web(item.address) != nil else {
            toast("Web ページを開いてください")
            return
        }
        panel = .bookmarkEditor(
            space.bookmark(at: item.address) ?? Bookmark(address: item.address, title: item.label))
    }

    func saveBookmark(_ bookmark: Bookmark) -> Bool {
        guard !busy, session.current.saveBookmark(bookmark) else { return false }
        save()
        return true
    }

    func toggleBookmarkFolder(_ path: String) {
        var paths = space.openBookmarkFolders ?? []
        if !paths.insert(path).inserted { paths.remove(path) }
        session.current.openBookmarkFolders = paths
    }

    func deleteBookmark(_ id: UUID) {
        session.current.removeBookmark(id)
        save()
    }

    func selectBookmark(_ link: Bookmark) {
        guard !busy, !space.tabs.contains(where: { $0.bookmarkID == link.id && closing.contains($0.id) }) else {
            return
        }
        exitVideo()
        endFind()
        session.current.selectBookmark(link.id, now: Date())
        display()
    }

    func openBookmark(_ link: Bookmark) {
        guard !busy, let url = Address.web(link.address) else { return }
        panel = nil
        if let item = space.tabs.first(where: {
            $0.bookmarkID == nil && !$0.isClosed && !closing.contains($0.id)
                && Address.samePage($0.address, link.address)
        }) {
            select(item.id)
        } else {
            open(url)
        }
    }

    func movePinToBookmarks(_ id: UUID, target: Space.BookmarkTarget = .original) {
        guard !busy, !closing.contains(id),
            let bookmark = session.current.movePinToBookmarks(id, target: target, now: Date())
        else { return }
        if case .folder = target {
            movedBookmark = (bookmark, UUID())
            if tab?.id == id, tab?.regular == true { movedTab = (id, UUID()) }
        }
        save()
        toast("ブックマークに移しました")
    }

    func movePin(_ id: UUID, to destination: UUID) {
        guard !busy, !closing.contains(id),
            let name = session.spaces.first(where: { $0.id == destination })?.name
        else { return }
        switch session.movePin(id, to: destination, now: Date()) {
        case .moved:
            if tab?.id == id { movedTab = (id, UUID()) }
            save()
            restoreIcons()
            toast(name + " にピンを移しました")
        case .duplicate:
            toast(name + " には同じピンがあるため、移動しませんでした")
        case .unavailable: break
        }
    }

    func openPinWindow(_ id: UUID) {
        guard !closing.contains(id), let pin = space.tabs.first(where: { $0.id == id })?.pin else { return }
        manage(pin.address)
    }

    func addPin() {
        if let tab, !tab.pinned, Address.web(tab.address) != nil {
            assign(tab.id, pinned: true)
        } else {
            panel = .newPin
        }
    }

    @discardableResult func pinURL(_ address: String, name: String = "") -> Bool {
        guard !busy, let url = Address.web(address) else { return false }
        let value = url.absoluteString
        if let pin = space.tabs.first(where: { $0.pin.map { Address.samePage($0.address, value) } ?? false }) {
            movedTab = (pin.id, UUID())
            toast("このページはすでにピン留めされています")
        } else if let item = space.tabs.first(where: { $0.regular && Address.samePage($0.address, value) }) {
            guard assign(item.id, pinned: true) else { return false }
            if !name.isEmpty { rename(item.id, to: name) }
        } else {
            let title = (feed.mine + feed.requested).first { $0.url == value }?.title ?? ""
            var item = Tab(address: value, title: title, nickname: name.isEmpty ? nil : name, pinned: true)
            item.pin?.closed = true
            session.current.open(item, foreground: false, now: Date())
            restoreIcons()
            movedTab = (item.id, UUID())
        }
        return true
    }

    func toggleSidebar() {
        let wasPeeking = isSidebarPeeking
        animateSidebarTransition = !wasPeeking
        if !sidebar { isSidebarPeeking = false }
        sidebar.toggle()
    }

    func setSidebarPeeking(_ value: Bool) {
        let target = value && !sidebar && !fullScreen && !busy && panel == nil
        guard isSidebarPeeking != target else { return }
        isSidebarPeeking = target
    }

    func dismissSidebarPeek() {
        if let handler = onSidebarDismissRequest {
            handler()
        } else if isSidebarPeeking {
            isSidebarPeeking = false
        }
    }

    func togglePin() {
        guard let tab else {
            panel = .newPin
            return
        }
        if assign(tab.id, pinned: !tab.pinned), !sidebar, !isSidebarPeeking {
            toast(tab.pinned ? "ピン留めを解除しました" : "このスペースにピン留めしました")
        }
    }

    func togglePinLayout() {
        let useList = !(space.pinList ?? false)
        session.current.pinList = useList
    }

    func returnToPin(_ id: UUID) {
        guard !busy, !closing.contains(id), let index = space.tabs.firstIndex(where: { $0.id == id }),
            let pin = space.tabs[index].pin
        else { return }
        let item = space.tabs[index]
        let loaded = pages[id] != nil
        // 未読み込みのピンは、移動先を経由せずに固定した URL から開く。
        if !loaded, item.awayFromPin {
            session.current.tabs[index].address = pin.address
            session.current.tabs[index].title = pin.title
        }
        select(id)
        if loaded, item.awayFromPin {
            navigation[id]?.error = ""
            page?.navigate(pin.address)
        }
    }

    func updatePin(_ id: UUID) {
        guard !busy, !closing.contains(id), let i = space.tabs.firstIndex(where: { $0.id == id }),
            session.current.tabs[i].updatePin()
        else { return }
        toast("ピン留め先を更新しました")
    }

    func move(_ id: UUID, by amount: Int) {
        guard let tab = space.tabs.first(where: { $0.id == id }) else { return }
        let siblings = space.ordered.filter { item in
            return item.pinned == tab.pinned && item.folder == tab.folder
        }
        guard let i = siblings.firstIndex(where: { $0.id == id }), siblings.indices.contains(i + amount),
            let from = space.tabs.firstIndex(where: { $0.id == id }),
            let to = space.tabs.firstIndex(where: { $0.id == siblings[i + amount].id })
        else { return }
        session.current.tabs.swapAt(from, to)
        movedTab = (id, UUID())
    }

    @discardableResult func drop(_ id: UUID, on destination: UUID) -> Bool {
        guard !busy, !closing.contains(id), !closing.contains(destination)
        else { return false }
        guard session.current.drop(id, on: destination, now: Date()) else {
            return false
        }
        movedTab = (id, UUID())
        return true
    }

    func endFind() {
        guard showFind else { return }
        page?.findText("", forward: true, next: false)
        showFind = false
        findText = ""
    }

    func openInChrome(_ address: String) {
        guard let url = Address.web(address), let chrome else {
            toast("Google Chrome が見つかりません")
            return
        }
        NSWorkspace.shared.open([url], withApplicationAt: chrome, configuration: .init()) { [weak self] _, error in
            if error != nil { Task { @MainActor in self?.toast("Chrome で開けませんでした") } }
        }
    }

    func copyAddress(_ address: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(address, forType: .string)
        toast("URL をコピーしました")
    }
}

extension Browser {
    func exitVideoFromWindow() {
        enteredFullScreen = false
        exitVideo()
    }

    func exitVideo(notify: Bool = true) {
        guard let id = fullScreenID else { return }
        fullScreenID = nil
        if notify { pages[id]?.exitFullscreen() }
        if enteredFullScreen && window?.styleMask.contains(.fullScreen) == true { window?.toggleFullScreen(nil) }
        enteredFullScreen = false
    }

    func manage(_ address: String) {
        guard !busy, let target = WindowDestination(address) else { return }
        let id = space.id
        let path = profilePath
        panel = nil
        DispatchQueue.main.async { [weak self] in
            guard let self, !self.busy, !self.stopped,
                let origin = self.session.spaces.first(where: { $0.id == id })
            else { return }
            switch target {
            case .page(let url):
                self.openWindow(url, in: origin)
            case .tool(let location):
                if !OpenBrowserTool(path, location) { self.toast("Chromium のウインドウを開けませんでした") }
            }
        }
    }

    func mute(_ id: UUID) {
        guard let page = pages[id] else { return }
        let newValue = !(navigation[id]?.muted ?? false)
        page.muteAudio(newValue)
        navigation[id]?.muted = newValue
    }

    func cancel(_ item: Download) { pages[item.tabID]?.cancelDownload(item.progress.number) }

    func clearDownloads() {
        let id = space.id
        downloads.removeAll { $0.spaceID == id && !$0.active }
    }

    func rename(_ id: UUID, to name: String) {
        guard let index = space.tabs.firstIndex(where: { $0.id == id }) else { return }
        session.current.tabs[index].nickname = name.isEmpty ? nil : name
        panel = nil
    }

    func forget(_ id: UUID?) {
        session.current.archive.removeAll { id == nil || id == $0.id }
        pendingSave?.cancel()
        save()
        do { try store.write(session, backup: true) } catch { toast("復元用のコピーを更新できません") }
    }

    func copyTab(_ item: Tab, to destination: UUID) {
        guard let i = session.spaces.firstIndex(where: { $0.id == destination }), destination != space.id,
            Address.web(item.address) != nil
        else { return }
        let copy = Tab(address: item.address, title: item.title, nickname: item.nickname)
        session.spaces[i].open(copy, foreground: false, now: Date())
        toast(session.spaces[i].name + " にタブをコピーしました")
    }

    func reorder(_ id: UUID, by distance: Int) { session.reorder(id, by: distance) }

    func shelve() {
        guard !busy, session.spaces.count > 1 else { return }
        panel = nil
        let ids = Set(space.tabs.map(\.id))
        guard ids.isDisjoint(with: transferring), ids.isDisjoint(with: closing),
            !pageWindows.values.contains(where: { $0.spaceID == space.id }), !IsProfileOpen(profilePath)
        else {
            toast("このスペースの別ウインドウとダウンロードを終了してください")
            return
        }
        exitVideo()
        endFind()
        closeAll(ids) { [weak self] in
            guard let self else { return }
            self.batchIDs.removeAll()
            self.interruptedTransferTabs.removeAll()
            self.feedCache.removeValue(forKey: self.space.id)
            self.session.shelve(now: Date())
            self.busy = false
            self.display()
            self.resetFeed()
            self.toast("スペースをしまいました。スペースの管理から戻せます")
        }
    }

    func removeSpace(_ id: UUID) {
        guard !busy, !stopped, pendingRemoval == nil, session.canRemoveSpace(id) else { return }
        pendingRemoval = id
        panel = nil
        // 管理画面を閉じてから Chromium のページ離脱確認を表示する。
        continueSpaceRemoval()
    }

    func continueSpaceRemoval() {
        guard let id = pendingRemoval, window?.attachedSheet == nil else { return }
        pendingRemoval = nil
        guard !busy, !stopped, session.canRemoveSpace(id),
            let target = (session.spaces + (session.stored ?? [])).first(where: { $0.id == id })
        else { return }
        let ids = Set(target.tabs.map(\.id))
        guard canCloseSpace(id) else { return }
        if id == space.id {
            exitVideo()
            endFind()
        }
        closeAll(ids) { [weak self] in
            guard let self else { return }
            self.batchIDs.removeAll()
            self.interruptedTransferTabs.removeAll()
            self.busy = false
            defer { self.display() }
            guard self.canCloseSpace(id) else { return }
            self.commitSpaceRemoval(id)
        }
    }

    private func canCloseSpace(_ id: UUID) -> Bool {
        guard closing.isEmpty else {
            toast("タブを閉じています。完了してから削除してください")
            return false
        }
        guard !downloads.contains(where: { $0.active && $0.spaceID == id }),
            !pageWindows.values.contains(where: { $0.spaceID == id }), !IsProfileOpen(store.profile(id).path)
        else {
            toast("このスペースの別ウインドウやダウンロードを終了してから削除してください")
            return false
        }
        return true
    }

    private func commitSpaceRemoval(_ id: UUID) {
        let wasCurrent = space.id == id
        let folder: URL
        do {
            let result = try store.stageRemoval(id, from: session, now: Date())
            folder = result.1
            pendingSave?.cancel()
            session = result.0
        } catch {
            toast("スペースを削除できませんでした。保存先の空き容量とアクセス権を確認してください")
            return
        }
        downloads.removeAll { $0.spaceID == id }
        feedCache.removeValue(forKey: id)
        if wasCurrent { resetFeed() }
        if HasProfileContext(store.profile(id).path) {
            toast("スペースを削除しました。Nagi の終了時にデータをゴミ箱へ移します")
        } else {
            do {
                try store.finishRemoval(folder, keeping: session)
                toast("スペースをゴミ箱に移しました")
            } catch {
                toast("ゴミ箱に移せなかったため、Nagi の終了時に再試行します")
            }
        }
    }

    func unshelve(_ id: UUID) {
        endFind()
        session.unshelve(id, now: Date())
        restoreIcons()
        panel = nil
        display()
        resetFeed()
    }

    func applyImport(_ plan: [ImportGroup], currentSpace: Bool) -> Bool {
        guard !busy else { return false }
        do {
            var next = session
            try next.applyGroups(plan, currentSpace: currentSpace, now: Date())
            try store.write(next)
            session = next
            restoreIcons()
            panel = nil
            toast(currentSpace ? "\(plan[0].count) 件を追加しました" : "\(plan.count) 個のスペースを追加しました")
            return true
        } catch { return false }
    }

    func importTabs() {
        guard canImport else { return }
        do {
            let previous = try store.decode(store.legacy)
            try session.importTabs(previous, now: Date())
            restoreIcons()
            panel = nil
            endFind()
            display()
            resetFeed()
            toast("試作版から \(previous.spaces.count) 個のスペースを取り込みました")
        } catch {
            panel = nil
            toast("試作版のタブを読み込めませんでした")
        }
    }
}

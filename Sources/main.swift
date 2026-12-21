import SwiftUI

@MainActor
final class Controller: NSObject, NSApplicationDelegate, NSWindowDelegate, NSMenuItemValidation {
    private let store: SessionStore
    private var browser: Browser?
    private var window: NSWindow?
    private var sidebarHover: SidebarHoverController?
    private var actions: [() -> Void] = []
    private var keyMonitor: Any?
    private var pendingLinks = [URL]()
    private(set) var pendingUpdate: PreparedUpdate?

    init(store: SessionStore) {
        self.store = store
    }

    func ready() {
        NSApp.delegate = self
        NSApp.setActivationPolicy(.regular)
        let session: Session
        do {
            session = try store.read()
        } catch {
            let alert = NSAlert()
            alert.messageText = "前回のタブを読み込めません"
            let backup = try? store.decode(store.previous)
            alert.informativeText =
                backup == nil
                ? "タブの情報を保護するため起動を中止します。\n" + error.localizedDescription + "\n" + store.file.path
                : "復元用のコピーから再開できます。読み取れないファイルは別の名前で残します。"
            alert.addButton(withTitle: "終了")
            if backup != nil { alert.addButton(withTitle: "コピーから復元") }
            guard alert.runModal() == .alertSecondButtonReturn, let backup else {
                StopChromium()
                return
            }
            do {
                try store.keepDamagedFile()
                try store.write(backup)
                session = backup
            } catch {
                NSAlert(error: error).runModal()
                StopChromium()
                return
            }
        }
        let upgraded: Session
        do { upgraded = try store.upgradeBookmarks(session, now: Date()) } catch {
            NSAlert(error: error).runModal()
            StopChromium()
            return
        }
        let model = Browser(store: store, session: upgraded)
        browser = model
        let frame = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1300, height: 830)
        let rect = NSRect(x: 0, y: 0, width: min(1320, frame.width - 64), height: min(860, frame.height - 48))
        let window = NSWindow(
            contentRect: rect, styleMask: [.titled, .fullSizeContentView, .closable, .miniaturizable, .resizable],
            backing: .buffered, defer: false)
        self.window = window
        model.window = window
        model.onBeforeRestartShutdown = { [weak self] in
            try self?.persistPendingLinks()
        }
        model.onBatchCancelled = { [weak self] in
            self?.openPendingLinks()
        }
        model.onStopped = { [weak self] prepared in
            self?.pendingUpdate = prepared
            self?.finish()
        }
        SetBrowserWindow(window)
        window.title = "Nagi"
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.isMovableByWindowBackground = false
        window.isReleasedWhenClosed = false
        window.tabbingMode = .disallowed
        window.minSize = NSSize(width: 845, height: 550)
        window.center()
        window.setFrameAutosaveName("NagiWindow")
        window.delegate = self
        let content = NSHostingView(rootView: BrowserWindow(browser: model))
        content.sizingOptions = []
        let overlay = OverlayHostingView(rootView: FloatingSidebarView(browser: model, peek: model.sidebarPeek))
        overlay.sizingOptions = []
        overlay.wantsLayer = true
        overlay.layer?.backgroundColor = .clear
        overlay.isInteractive = { [weak model] in
            guard let model else { return false }
            return model.isSidebarPeeking && !model.sidebar && !model.fullScreen
        }
        let hostView = BrowserHostView(mainView: content, overlayView: overlay)
        window.contentView = hostView
        sidebarHover = SidebarHoverController(window: window, hostView: hostView, browser: model)
        menu(model)
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
        let complete = store.retryRemovals()
        model.begin()
        if !complete { model.toast("ゴミ箱に移せなかったスペースがあります。終了時に再試行します") }
        while true {
            do {
                let carriedLinks = try UpdateInstaller.consumePendingLinks(in: store.directory)
                if !carriedLinks.isEmpty { pendingLinks.insert(contentsOf: carriedLinks, at: 0) }
                break
            } catch {
                let pendingError = error as? PendingLinksError
                let detail =
                    (error as? LocalizedError)?.errorDescription
                    ?? "引き継いだ外部リンクを読み込めませんでした。"
                let path = UpdateInstaller.pendingLinksURL(in: store.directory).path
                let alert = NSAlert()
                alert.alertStyle = .warning
                if case .damaged(_, let expectedIdentity) = pendingError {
                    alert.messageText = "引き継いだ外部リンクを読み込めませんでした"
                    alert.informativeText =
                        detail
                        + "\nファイルは削除せずに保持しています。「別名で保全して続行」を選ぶと元のファイルを残したまま今後のアップデートを再開できます。\n"
                        + path
                    alert.addButton(withTitle: "再試行")
                    alert.addButton(withTitle: "別名で保全して続行")
                    alert.addButton(withTitle: "後で確認")
                    let response = alert.runModal()
                    if response == .alertFirstButtonReturn { continue }
                    if response == .alertSecondButtonReturn {
                        do {
                            guard
                                let backup = try UpdateInstaller.quarantineDamagedPendingLinks(
                                    in: store.directory, expecting: expectedIdentity)
                            else {
                                // 警告表示中にファイルが置き換わっていたため保全せず読み込みをやり直す。
                                continue
                            }
                            let info = NSAlert()
                            info.alertStyle = .informational
                            info.messageText = "破損したファイルを別名で保全しました"
                            info.informativeText = "元のファイルは次の場所に残しています。\n" + backup.path
                            info.addButton(withTitle: "閉じる")
                            info.runModal()
                            break
                        } catch {
                            let moveError = NSAlert()
                            moveError.alertStyle = .warning
                            moveError.messageText = "別名で保全できませんでした"
                            moveError.informativeText =
                                (error as? LocalizedError)?.errorDescription
                                ?? "ファイルを移動できませんでした。権限を確認して再試行してください。"
                            moveError.addButton(withTitle: "閉じる")
                            moveError.runModal()
                            continue
                        }
                    }
                    break
                } else {
                    alert.messageText =
                        pendingError.map {
                            if case .removalFailed = $0 { return "引き継いだ外部リンクファイルを削除できませんでした" }
                            return "引き継いだ外部リンクを読み込めませんでした"
                        } ?? "引き継いだ外部リンクを読み込めませんでした"
                    let guidance =
                        pendingError.map {
                            if case .removalFailed = $0 {
                                return "URL は正常に読み取れましたが、重複して開くのを防ぐため元ファイルを削除できませんでした。保存先のアクセス権を確認して「再試行」してください。"
                            }
                            return "ファイルは削除せずに保持しています。アクセス権を確認して「再試行」してください。"
                        } ?? "ファイルは削除せずに保持しています。"
                    alert.informativeText = detail + "\n" + guidance + "\n" + path
                    alert.addButton(withTitle: "再試行")
                    alert.addButton(withTitle: "後で確認")
                    if alert.runModal() == .alertFirstButtonReturn { continue }
                    break
                }
            }
        }
        openPendingLinks()
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(wake),
            name: NSWorkspace.didWakeNotification, object: nil)
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, let keyWindow = NSApp.keyWindow, keyWindow.attachedSheet == nil,
                !model.busy
            else { return event }
            let extra = keyWindow.delegate as? PageWindow
            guard extra != nil || (keyWindow == self.window && model.panel == nil) else { return event }
            let mods = event.modifierFlags.intersection([.control, .option, .command, .shift])
            if event.keyCode == 53 && (extra?.video ?? model.fullScreen) {
                if let extra { extra.exitVideo() } else { model.exitVideo() }
                return nil
            }
            if mods == .command || mods == [.command, .shift] || mods == [.command, .option, .shift] {
                let key = event.charactersIgnoringModifiers?.lowercased() ?? ""
                let edit =
                    mods == .command
                    ? Self.editKeys[key]
                    : (key == "z" && !mods.contains(.option)
                        ? "redo:" : (key == "v" && mods.contains(.option) ? "pasteAsPlainText:" : nil))
                if let edit, self.editPage(edit) { return nil }
            }
            if let extra {
                if event.keyCode == 53 && extra.showFind {
                    extra.endFind()
                    return nil
                }
                return event
            }
            if event.keyCode == 48 && (mods == .control || mods == [.control, .shift]) {
                model.cycle(mods.contains(.shift) ? -1 : 1)
                return nil
            }
            if event.keyCode == 53 && model.showFind {
                model.endFind()
                return nil
            }
            if event.keyCode == 53 && model.isSidebarPeeking {
                if let field = keyWindow.firstResponder as? NSTextView, field.isFieldEditor {
                    return event
                }
                model.dismissSidebarPeek()
                return nil
            }
            return event
        }
    }

    private static let editKeys = ["c": "copy:", "v": "paste:", "a": "selectAll:", "x": "cut:", "z": "undo:"]

    private func editPage(_ command: String) -> Bool {
        guard let keyWindow = NSApp.keyWindow, keyWindow.attachedSheet == nil else { return false }
        let surface = keyWindow == window ? browser?.page : (keyWindow.delegate as? PageWindow)?.surface
        guard let page = surface, let responder = keyWindow.firstResponder as? NSView,
            responder.isDescendant(of: page), !(responder is NSTextView)
        else { return false }
        return page.edit(command)
    }

    @objc private func edit(_ sender: NSMenuItem) {
        guard let name = sender.representedObject as? String else { return }
        if editPage(name) { return }
        if NSApp.sendAction(NSSelectorFromString(name), to: nil, from: sender) { return }
        if window?.isKeyWindow == false { _ = EditTool(name) }
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        pendingLinks.append(contentsOf: urls.compactMap { Address.web($0.absoluteString) })
        openPendingLinks()
    }

    private func openPendingLinks() {
        guard let browser, !browser.busy, window?.attachedSheet == nil, !pendingLinks.isEmpty else { return }
        let urls = pendingLinks
        pendingLinks.removeAll()
        window?.makeKeyAndOrderFront(nil)
        for url in urls { browser.open(url) }
    }

    func windowDidEndSheet(_ notification: Notification) {
        DispatchQueue.main.async { [weak self] in
            self?.sidebarHover?.refreshState()
            self?.browser?.continueSpaceRemoval()
            self?.openPendingLinks()
            self?.browser?.continueUpdateRestart()
        }
    }

    func windowWillExitFullScreen(_ notification: Notification) { browser?.exitVideoFromWindow() }

    func windowDidDeminiaturize(_ notification: Notification) {
        browser?.clock.update()
    }

    func windowDidChangeOcclusionState(_ notification: Notification) {
        if window?.occlusionState.contains(.visible) == true {
            browser?.clock.update()
        }
    }

    @objc private func wake() { browser?.tick() }

    func applicationDidBecomeActive(_ notification: Notification) {
        browser?.clock.update()
        browser?.defaultBrowser.refresh()
        browser?.updater.refreshEligibility()
    }

    @objc private func makeDefaultBrowser(_ sender: NSMenuItem) {
        browser?.makeDefaultBrowser()
    }

    @objc private func showAbout(_ sender: NSMenuItem) {
        openAppPanel(checkUpdate: false, checkEngine: false)
    }

    @objc private func checkForUpdates(_ sender: NSMenuItem) {
        openAppPanel(checkUpdate: true, checkEngine: false)
    }

    @objc private func checkEngineUpdates(_ sender: NSMenuItem) {
        openAppPanel(checkUpdate: false, checkEngine: true)
    }

    private func openAppPanel(checkUpdate: Bool, checkEngine: Bool) {
        guard let browser, !browser.busy else { return }
        if window?.attachedSheet != nil {
            guard case .about = browser.panel else { return }
        }
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate()
        if case .about = browser.panel {
            // すでに About が開いているときはそのまま更新確認を実行する。
        } else {
            browser.panel = .about
        }
        if checkUpdate { browser.checkAppUpdate(manual: true) }
        if checkEngine { browser.checkEngine(manual: true) }
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        guard let browser else { return true }
        if menuItem.action == #selector(makeDefaultBrowser(_:)) {
            menuItem.title = browser.defaultBrowser.menuTitle
            return browser.defaultBrowser.canRequest && !browser.busy && browser.panel == nil
        }
        if menuItem.action == #selector(showAbout(_:))
            || menuItem.action == #selector(checkForUpdates(_:))
            || menuItem.action == #selector(checkEngineUpdates(_:))
        {
            if browser.busy { return false }
            if window?.attachedSheet != nil {
                if case .about = browser.panel { return true }
                return false
            }
            return true
        }
        return true
    }

    var hasRemainingLinks: Bool { !pendingLinks.isEmpty }
    var remainingLinks: [URL] { pendingLinks }

    func persistPendingLinks() throws {
        guard !pendingLinks.isEmpty else { return }
        try UpdateInstaller.savePendingLinks(pendingLinks, in: store.directory)
        pendingLinks.removeAll()
    }

    func discardAbortedUpdate(_ prepared: PreparedUpdate) {
        guard let updater = browser?.updater else { return }
        updater.discardAbortedInstall(prepared)
        for stagingRoot in updater.pendingCleanupStagingRoots() {
            _ = UpdateInstaller.launchCleanupHelper(stagingRoot: stagingRoot)
        }
    }

    func waitForUpdaterCleanup() {
        guard let updater = browser?.updater else { return }
        let completed = updater.waitForBackgroundCleanup()
        if !completed {
            for stagingRoot in updater.pendingCleanupStagingRoots() {
                _ = UpdateInstaller.launchCleanupHelper(stagingRoot: stagingRoot)
            }
        }
    }

    private func menu(_ b: Browser) {
        let bar = NSMenu()
        func group(_ name: String) -> NSMenu {
            let parent = NSMenuItem()
            let menu = NSMenu(title: name)
            parent.submenu = menu
            bar.addItem(parent)
            return menu
        }
        func add(
            _ menu: NSMenu, _ name: String, _ key: String, _ flags: NSEvent.ModifierFlags = [.command],
            action: @escaping () -> Void
        ) {
            let item = menu.addItem(withTitle: name, action: #selector(command(_:)), keyEquivalent: key)
            item.keyEquivalentModifierMask = flags
            item.tag = actions.count
            item.target = self
            actions.append(action)
        }
        let app = group("Nagi")
        app.addItem(withTitle: "Nagi について", action: #selector(showAbout(_:)), keyEquivalent: "").target = self
        app.addItem(withTitle: "アップデートを確認…", action: #selector(checkForUpdates(_:)), keyEquivalent: "")
            .target = self
        if b.isDevelopmentBuild {
            app.addItem(
                withTitle: "Chromium の更新を確認…", action: #selector(checkEngineUpdates(_:)), keyEquivalent: ""
            ).target = self
        }
        app.addItem(
            withTitle: b.defaultBrowser.menuTitle, action: #selector(makeDefaultBrowser(_:)), keyEquivalent: ""
        )
        .target = self
        add(app, "スペースの設定…", ",") { b.panel = .editSpace }
        add(app, "1Password と拡張機能…", "") { b.panel = .extensions }
        add(app, "Chromium の設定…", "") { b.manage("chrome://settings/") }
        app.addItem(.separator())
        app.addItem(withTitle: "Nagi を隠す", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        app.addItem(withTitle: "Nagi を終了", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        let tabs = group("タブ")
        add(tabs, "新しいタブ", "t") { b.newTab() }
        add(tabs, "タブを閉じる", "w") { b.closeActive() }
        add(tabs, "閉じたタブを復元", "t", [.command, .shift]) {
            b.restoreLatest()
        }
        for position in 1...9 {
            add(tabs, position == 9 ? "最後のタブに移動" : "タブ \(position) に移動", String(position)) {
                let rows = b.space.ordered
                let index = position == 9 ? rows.count - 1 : position - 1
                if rows.indices.contains(index) { b.select(rows[index].id) }
            }
        }
        add(tabs, "ピン留めを切り替える", "b", [.command, .shift]) { b.togglePin() }
        add(tabs, "URL をピン留め…", "") { b.panel = .newPin }
        add(tabs, "ピン留めしたページに戻る", "") { if let t = b.tab, t.pinned { b.returnToPin(t.id) } }
        add(tabs, "アーカイブ", "a", [.command, .shift]) { b.panel = .archive }
        tabs.addItem(.separator())
        add(tabs, "Google Chrome で開く", "o", [.command, .shift]) { if let t = b.tab { b.openInChrome(t.address) } }
        add(tabs, "URL をコピー", "c", [.command, .shift]) { if let t = b.tab { b.copyAddress(t.address) } }

        add(tabs, "複製", "d", [.command, .shift]) { if let url = Address.web(b.tab?.address ?? "") { b.open(url) } }
        add(tabs, "プリント…", "p") { b.page?.printPage() }
        let bookmarks = group("ブックマーク")
        add(bookmarks, "このページをブックマーク…", "d") { b.editBookmark(b.tab) }
        add(bookmarks, "ブックマークを表示…", "b", [.command, .option]) { b.panel = .bookmarks }
        let edit = group("編集")
        for (name, selector, key) in [
            ("取り消す", "undo:", "z"), ("やり直す", "redo:", "z"), ("ペーストしてスタイルを合わせる", "pasteAsPlainText:", "v"),
            ("カット", "cut:", "x"), ("コピー", "copy:", "c"), ("ペースト", "paste:", "v"), ("すべてを選択", "selectAll:", "a"),
        ] {
            let entry = edit.addItem(withTitle: name, action: #selector(self.edit(_:)), keyEquivalent: key)
            entry.representedObject = selector
            entry.target = self
            if selector == "redo:" { entry.keyEquivalentModifierMask = [.command, .shift] }
            if selector == "pasteAsPlainText:" { entry.keyEquivalentModifierMask = [.command, .option, .shift] }
        }
        add(edit, "ページ内を検索", "f") { if b.tab != nil { b.showFind = true } }
        let view = group("表示")
        add(view, "アドレスバー", "l") { b.locationRequest += 1 }
        add(view, "戻る", "[") { b.page?.goBack() }
        add(view, "進む", "]") { b.page?.goForward() }
        add(view, "再読み込み", "r") { b.page?.reload() }
        add(view, "キャッシュを無視して再読み込み", "r", [.command, .shift]) { b.page?.reloadFromOrigin() }
        add(view, "ダウンロード", "j", [.command, .shift]) { b.panel = .downloads }
        add(view, "履歴", "y") { b.manage("chrome://history/") }
        add(view, "閲覧データを削除…", "") { b.manage("chrome://settings/clearBrowserData") }
        add(view, "開発者ツール", "i", [.command, .option]) { b.page?.showInspector() }
        add(view, "サイドバーを切り替える", "s") { b.toggleSidebar() }
        view.addItem(.separator())
        add(view, "拡大", "+") { b.page?.zoom(1) }
        add(view, "縮小", "-") { b.page?.zoom(-1) }
        add(view, "実際のサイズ", "0") { b.page?.zoom(0) }
        let spaces = group("スペース")
        add(spaces, "ブラウザから取り込む…", "") { b.panel = .browserImport }
        add(spaces, "スペースを追加…", "n", [.command, .shift]) { b.panel = .newSpace }
        add(spaces, "スペースの管理…", "") { b.panel = .spaces }
        for i in 1...9 {
            add(spaces, "スペース \(i) に切り替える", String(i), .control) { b.switchSpace(i - 1) }
        }
        let windows = group("ウインドウ")
        windows.addItem(withTitle: "しまう", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        windows.addItem(withTitle: "拡大／縮小", action: #selector(NSWindow.performZoom(_:)), keyEquivalent: "")
        NSApp.windowsMenu = windows
        NSApp.mainMenu = bar
    }

    @objc private func command(_ sender: NSMenuItem) {
        guard window?.isKeyWindow == true else {
            if let key = NSApp.keyWindow, key.sheetParent == nil {
                if let extra = key.delegate as? PageWindow {
                    extra.command(sender)
                    return
                }
                let names = [
                    "l": "IDC_FOCUS_LOCATION", "t": "IDC_NEW_TAB", "w": "IDC_CLOSE_TAB",
                    "f": "IDC_FIND", "r": "IDC_RELOAD", "p": "IDC_PRINT",
                ]
                if let name = names[sender.keyEquivalent], RunToolCommand(name) { return }
                if sender.keyEquivalent == "w" { key.performClose(nil) }
            }
            return
        }
        if browser?.panel == nil, browser?.busy == false, window?.attachedSheet == nil,
            actions.indices.contains(sender.tag)
        {
            actions[sender.tag]()
        }
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        quit()
        return false
    }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        window?.makeKeyAndOrderFront(nil)
        return true
    }
    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool { true }

    func quit() {
        guard let browser else {
            StopChromium()
            return
        }
        guard window?.attachedSheet == nil else {
            if browser.panel != nil { browser.panel = nil } else { NSSound.beep() }
            return
        }
        browser.shutdown()
    }

    func finish() {
        sidebarHover?.stop()
        sidebarHover = nil
        if let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
            self.keyMonitor = nil
        }
        window?.orderOut(nil)
    }
}

if let status = UpdateInstaller.handleHelperInvocationIfNeeded() {
    exit(status)
}

let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
    .appendingPathComponent("Nagi", isDirectory: true)
let development = Bundle.main.bundleIdentifier?.hasSuffix(".development") == true
let store = SessionStore(
    directory: base.appendingPathComponent(development ? "Development" : "Stable", isDirectory: true))
do { try store.prepare() } catch {
    fputs("Nagi の保存先を作成できません。\n", stderr)
    exit(1)
}
@MainActor
private func makeUnsavedLinksAccessory(_ text: String) -> NSScrollView {
    let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 420, height: 140))
    scroll.hasVerticalScroller = true
    scroll.borderType = .bezelBorder
    let width = scroll.contentSize.width
    let view = NSTextView(frame: NSRect(x: 0, y: 0, width: width, height: 140))
    view.isEditable = false
    view.isSelectable = true
    view.isVerticallyResizable = true
    view.isHorizontallyResizable = false
    view.autoresizingMask = [.width]
    view.minSize = NSSize(width: 0, height: 140)
    view.maxSize = NSSize(
        width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
    view.textContainer?.containerSize = NSSize(
        width: width, height: CGFloat.greatestFiniteMagnitude)
    view.textContainer?.widthTracksTextView = true
    view.font = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
    view.string = text
    scroll.documentView = view
    return scroll
}

MainActor.assumeIsolated {
    let controller = Controller(store: store)
    if StartChromium(store.profiles.path, { controller.ready() }, { controller.quit() }) {
        NSApp.delegate = controller
        RunChromium()
        // RunChromium が戻るまで Chromium は各プロファイルへ書き込むことがある。
        _ = store.retryRemovals()
        controller.waitForUpdaterCleanup()
        if let prepared = controller.pendingUpdate {
            var linksSaved = true
            var copiedState: (changeCount: Int, urls: [URL])?
            while controller.hasRemainingLinks {
                do {
                    try controller.persistPendingLinks()
                    break
                } catch {
                    let detail =
                        (error as? LocalizedError)?.errorDescription
                        ?? "外部リンクを保存できませんでした。"
                    let urls = controller.remainingLinks
                    let allURLsText = urls.map(\.absoluteString).joined(separator: "\n")
                    let previewText =
                        allURLsText.count > 200_000
                        ? String(allURLsText.prefix(200_000)) + "\n…（以下省略。「URL をコピー」で全件コピーできます）"
                        : allURLsText
                    let stillCopied =
                        copiedState.map {
                            $0.urls == urls && NSPasteboard.general.changeCount == $0.changeCount
                        } ?? false
                    NSApp.activate()
                    let alert = NSAlert()
                    alert.alertStyle = .warning
                    alert.messageText = "外部リンク \(urls.count) 件を保存できないため再起動を続行できません"
                    alert.informativeText =
                        detail
                        + (stillCopied
                            ? "\n未保存の URL をクリップボードにコピーしました。再試行するか、不要であれば破棄して中止できます。"
                            : copiedState != nil
                                ? "\nクリップボードまたは未保存 URL の内容が変更されました。必要なら「URL をコピー」で再コピーするか、空き容量や権限を確認して再試行してください。"
                                : "\n下の未保存 URL をコピーして控えるか、空き容量や権限を確認して再試行してください。")
                    alert.accessoryView = makeUnsavedLinksAccessory(previewText)
                    alert.addButton(withTitle: "再試行")
                    alert.addButton(withTitle: "URL をコピー")
                    alert.addButton(withTitle: "破棄して中止")
                    let response = alert.runModal()
                    if response == .alertSecondButtonReturn {
                        let count = NSPasteboard.general.clearContents()
                        if NSPasteboard.general.setString(allURLsText, forType: .string),
                            NSPasteboard.general.changeCount == count
                        {
                            copiedState = (count, urls)
                        } else {
                            copiedState = nil
                        }
                    } else if response == .alertThirdButtonReturn {
                        if controller.remainingLinks != urls {
                            // 一覧表示中に新しい外部 URL が届いた場合は確認せず最新の一覧へ戻す。
                            continue
                        }
                        let stillCopiedAtConfirm =
                            copiedState.map {
                                $0.urls == urls && NSPasteboard.general.changeCount == $0.changeCount
                            } ?? false
                        let confirm = NSAlert()
                        confirm.alertStyle = .critical
                        confirm.messageText = "未保存の URL \(urls.count) 件を破棄しますか？"
                        confirm.informativeText =
                            stillCopiedAtConfirm
                            ? "URL はクリップボードにコピー済みです。破棄してアップデートを中止し、元の Nagi を起動しますか？"
                            : copiedState != nil
                                ? "クリップボードまたは未保存 URL の内容が変更されています。必要なら戻って「URL をコピー」をやり直してください。このまま破棄すると復元できません。本当にアップデートを中止しますか？"
                                : "これらの URL はまだコピーされていません。破棄すると復元できなくなります。本当にアップデートを中止しますか？"
                        confirm.addButton(withTitle: "キャンセル")
                        confirm.addButton(withTitle: "破棄して中止")
                        if confirm.runModal() == .alertSecondButtonReturn {
                            if controller.remainingLinks != urls {
                                // 確認ダイアログ表示中に新しい URL が届いた場合は破棄せず一覧へ戻す。
                                continue
                            }
                            if stillCopiedAtConfirm,
                                copiedState?.changeCount != NSPasteboard.general.changeCount
                            {
                                // 確認ダイアログ表示中にクリップボードが上書きされた場合は破棄せず一覧へ戻す。
                                continue
                            }
                            linksSaved = false
                            UpdateInstaller.recordFailure(
                                detail,
                                to: UpdateInstaller.lastFailureURL(in: store.directory))
                            break
                        }
                    }
                }
            }
            if !linksSaved {
                controller.discardAbortedUpdate(prepared)
                if !UpdateInstaller.relaunchApplication(at: Bundle.main.bundleURL, newInstance: true) {
                    NSApp.activate()
                    let alert = NSAlert()
                    alert.alertStyle = .warning
                    alert.messageText = "アップデートを中止しました"
                    alert.informativeText = "Nagi を自動で再起動できなかったため、手動で Nagi を開き直してください。"
                    alert.addButton(withTitle: "閉じる")
                    alert.runModal()
                }
            } else if !UpdateInstaller.launchHelper(prepared: prepared, storeDirectory: store.directory) {
                controller.discardAbortedUpdate(prepared)
                let message = "アップデート用のプロセスを起動できませんでした。"
                UpdateInstaller.recordFailure(
                    message,
                    to: UpdateInstaller.lastFailureURL(in: store.directory))
                if !UpdateInstaller.relaunchApplication(at: Bundle.main.bundleURL, newInstance: true) {
                    NSApp.activate()
                    let alert = NSAlert()
                    alert.alertStyle = .warning
                    alert.messageText = "アップデートを適用できませんでした"
                    alert.informativeText =
                        message + "\nNagi を自動で再起動できなかったため、手動で Nagi を開き直してください。"
                    alert.addButton(withTitle: "閉じる")
                    alert.runModal()
                }
            }
        }
    }
}

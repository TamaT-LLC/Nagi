import SwiftUI

// Web ページ用。通常のタブと同じ WebSurface を使うが、タブ一覧や復元データには加えない。
@MainActor
final class PageWindow: NSObject, PageNavigation, NSWindowDelegate {
    let window: NSWindow
    let spaceID: UUID
    let surface: WebSurface
    let hoverLink = HoverLinkStore()
    @Published private(set) var item: Tab
    @Published private(set) var state = NavigationState(loading: true)
    @Published private(set) var locationRequest = 0
    @Published var showFind = false
    @Published var findText = ""
    @Published private(set) var video = false
    private var enteredFullScreen = false
    private weak var owner: Browser?

    var tab: Tab? { item }
    var page: WebSurface? { surface }
    var space: Space? { owner?.session.spaces.first { $0.id == spaceID } }

    init(owner: Browser, spaceID: UUID, tab: Tab, surface: WebSurface) {
        self.owner = owner
        self.spaceID = spaceID
        self.surface = surface
        item = tab
        hoverLink.setActiveTab(tab.id)
        let parent = NSApp.keyWindow ?? owner.window
        let screen =
            parent?.screen?.visibleFrame ?? NSScreen.main?.visibleFrame
            ?? NSRect(x: 0, y: 0, width: 1200, height: 800)
        let size = NSSize(width: min(1040, screen.width - 64), height: min(740, screen.height - 64))
        window = NSWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.titled, .fullSizeContentView, .resizable, .closable, .miniaturizable], backing: .buffered,
            defer: false)
        super.init()
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.isMovableByWindowBackground = false
        window.tabbingMode = .disallowed
        window.isReleasedWhenClosed = false
        window.minSize = NSSize(width: 530, height: 320)
        window.title = item.host + " — Nagi"
        window.delegate = self
        window.center()
        if let parent {
            let rect = parent.frame
            window.setFrameTopLeftPoint(
                NSPoint(
                    x: min(screen.maxX - size.width, max(screen.minX, rect.minX + 28)),
                    y: max(screen.minY + size.height, min(screen.maxY, rect.maxY - 28))))
        }
        let content = NSHostingView(rootView: PageWindowView(model: self, browser: owner))
        content.sizingOptions = []
        window.contentView = content
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        if sender.attachedSheet == nil { owner?.close(item.id) }
        return false
    }

    func finish() {
        window.delegate = nil
        window.close()
        window.contentView = nil
    }

    func windowWillExitFullScreen(_ notification: Notification) {
        enteredFullScreen = false
        if video { exitVideo() }
    }

    func exitVideo() {
        surface.exitFullscreen()
        setVideo(false)
    }

    private func setVideo(_ enabled: Bool) {
        guard video != enabled else { return }
        video = enabled
        if enabled {
            enteredFullScreen = !window.styleMask.contains(.fullScreen)
            if enteredFullScreen { window.toggleFullScreen(nil) }
        } else {
            if enteredFullScreen && window.styleMask.contains(.fullScreen) { window.toggleFullScreen(nil) }
            enteredFullScreen = false
        }
    }

    func receive(_ key: String, _ value: String) {
        switch key {
        case "url":
            guard value == "about:blank" || Address.web(value) != nil else { return }
            if item.address != value {
                item.address = value
                window.title = item.host + " — Nagi"
            }
        case "title":
            let clean = String(
                value.components(separatedBy: .controlCharacters).joined(separator: " ").prefix(512))
            if item.title != clean {
                item.title = clean
                window.title = item.label + " — Nagi"
            }
        case "state":
            var next = state
            next.updateLoading(value)
            if next != state { state = next }
        case "error":
            if state.error != value { state.error = value }
        case "link":
            hoverLink.update(tabID: item.id, link: value)
        case "found":
            if state.matches != value { state.matches = value }
        case "fullscreen": setVideo(value == "1")
        default: break
        }
    }

    func navigate(_ input: String) -> Bool {
        guard let space, let url = Address.resolve(input, using: space.search ?? .google) else {
            NSSound.beep()
            return false
        }
        endFind()
        state.error = ""
        surface.navigate(url.absoluteString)
        return true
    }

    func endFind() {
        guard showFind else { return }
        surface.findText("", forward: true, next: false)
        showFind = false
        findText = ""
    }

    func openTab(_ url: URL?) {
        guard let owner, !owner.busy, owner.window?.attachedSheet == nil,
            let index = owner.session.spaces.firstIndex(where: { $0.id == spaceID })
        else { return }
        owner.switchSpace(index)
        owner.window?.makeKeyAndOrderFront(nil)
        if let url { owner.open(url) } else { owner.newTab() }
    }

    func command(_ menu: NSMenuItem) {
        guard let owner, !owner.busy, window.attachedSheet == nil else { return }
        let shift = menu.keyEquivalentModifierMask.contains(.shift)
        switch menu.keyEquivalent {
        case "w": window.performClose(nil)
        case "t" where !shift: openTab(nil)
        case "l": locationRequest += 1
        case "r" where shift: surface.reloadFromOrigin()
        case "r": surface.reload()
        case "[": surface.goBack()
        case "]": surface.goForward()
        case "f": showFind = true
        case "p": surface.printPage()
        case "+": surface.zoom(1)
        case "-": surface.zoom(-1)
        case "0": surface.zoom(0)
        case "c" where shift: owner.copyAddress(item.address)
        case "o" where shift: owner.openInChrome(item.address)
        case "i": surface.showInspector()
        case "j" where shift: owner.showDownloads(in: spaceID)
        default: break
        }
    }
}

private struct TabDownloadIndicator: View {
    @ObservedObject var store: DownloadStore
    let tabID: UUID
    let action: () -> Void

    var body: some View {
        if store.hasActiveDownload(for: tabID) {
            IconButton("arrow.down.circle.fill", "ダウンロード中  ⇧⌘J", action: action)
        }
    }
}

private struct PageWindowView: View {
    @ObservedObject var model: PageWindow
    @ObservedObject var browser: Browser

    var body: some View {
        VStack(spacing: 0) {
            if !model.video {
                HStack(spacing: 4) {
                    Color.clear.frame(width: 72, height: 44).background(DragRegion())
                    PageControls(browser: model, spaceID: model.spaceID) {
                        if let space = model.space {
                            Image(systemName: space.palette.symbol).font(.system(size: 13, weight: .medium))
                                .foregroundStyle(.secondary).help(space.name).accessibilityLabel(space.name)
                        }
                    }
                    TabDownloadIndicator(store: browser.downloadStore, tabID: model.item.id) {
                        browser.showDownloads(in: model.spaceID)
                    }
                    IconButton("doc.on.doc", "URL をコピー  ⇧⌘C") { browser.copyAddress(model.item.address) }
                    IconButton("plus.square.on.square", "元のスペースの新しいタブで開く") {
                        if let url = Address.web(model.item.address) { model.openTab(url) }
                    }.disabled(Address.web(model.item.address) == nil)
                }.font(.system(size: 13)).padding(.horizontal, 12).frame(height: 49).background(.background)
                if model.showFind { FindBar(browser: model) }
            }
            Divider().overlay {
                if model.state.loading { ProgressView().progressViewStyle(.linear).frame(height: 2) }
            }
            PageContent(browser: model, fullScreen: model.video) { model.exitVideo() }
        }.ignoresSafeArea().disabled(browser.busy)
    }
}

import SwiftUI

private struct WebDeck: NSViewRepresentable {
    let surface: WebSurface
    final class Container: NSView {
        override func layout() {
            super.layout()
            for child in subviews where child.frame != bounds { child.frame = bounds }
        }
    }
    func makeNSView(context: Context) -> Container {
        let view = Container()
        view.wantsLayer = true
        return view
    }
    func updateNSView(_ view: Container, context: Context) {
        if surface.superview !== view {
            for child in view.subviews { child.removeFromSuperview() }
            surface.frame = view.bounds
            view.addSubview(surface)
            view.needsLayout = true
            if IsAccessibilityActive() {
                NSAccessibility.post(element: view, notification: .layoutChanged)
            }
        }
    }
    static func dismantleNSView(_ nsView: Container, coordinator: ()) {
        for child in nsView.subviews { child.removeFromSuperview() }
    }
}

struct DragRegion: NSViewRepresentable {
    final class Region: NSView {
        override func mouseDown(with event: NSEvent) { window?.performDrag(with: event) }
    }
    func makeNSView(context: Context) -> NSView { Region() }
    func updateNSView(_ nsView: NSView, context: Context) {}
}

@MainActor protocol PageNavigation: ObservableObject {
    var tab: Tab? { get }
    var page: WebSurface? { get }
    var state: NavigationState { get }
    var hoverLink: HoverLinkStore { get }
    var locationRequest: Int { get }
    var showFind: Bool { get set }
    var findText: String { get set }
    func navigate(_ input: String) -> Bool
    func endFind()
}

extension Browser: PageNavigation {}

struct PageControls<Model: PageNavigation, Accessories: View>: View {
    @ObservedObject var browser: Model
    var homeRequest = 0
    let spaceID: UUID
    @ViewBuilder var accessories: () -> Accessories
    @State private var input = ""
    @State private var editing = false
    @FocusState private var focused: Bool
    var address: String { browser.tab?.address ?? "" }

    var body: some View {
        Group {
            IconButton("chevron.left", "戻る  ⌘[") { browser.page?.goBack() }.disabled(!browser.state.back)
            IconButton("chevron.right", "進む  ⌘]") { browser.page?.goForward() }.disabled(!browser.state.forward)
            if browser.state.loading {
                IconButton("xmark", "停止") { browser.page?.stop() }
            } else {
                IconButton("arrow.clockwise", "再読み込み  ⌘R") { browser.page?.reload() }.disabled(browser.tab == nil)
            }
            Spacer(minLength: 4).frame(height: 44).background(DragRegion())
            HStack(spacing: 9) {
                Image(
                    systemName: address.isEmpty
                        ? "magnifyingglass"
                        : address.hasPrefix("https://") && browser.state.error.isEmpty
                            ? "globe" : "exclamationmark.triangle"
                )
                .font(.system(size: 12)).foregroundStyle(.secondary)
                if editing {
                    TextField("検索、または URL を入力", text: $input)
                        .textFieldStyle(.plain).focused($focused)
                        .onAppear { focusField() }
                        .onChange(of: focused) { if !focused { editing = false } }
                        .onSubmit { if browser.navigate(input) { editing = false } }
                        .onExitCommand {
                            editing = false
                            browser.page?.focusPage()
                        }
                        .accessibilityLabel("アドレスバー")
                } else {
                    Button {
                        focus()
                    } label: {
                        Text(browser.tab?.host ?? "検索、または URL を入力")
                            .lineLimit(1).truncationMode(.middle)
                            .foregroundStyle(.primary.opacity(address.isEmpty ? 0.6 : 0.93))
                            .frame(maxWidth: .infinity, alignment: .leading).frame(height: 30).contentShape(
                                Rectangle())
                    }.buttonStyle(.plain).help(address.isEmpty ? "アドレスバー  ⌘L" : address)
                }
                if !editing { accessories() }
            }
            .padding(.horizontal, 10).frame(maxWidth: 630).frame(height: 32).layoutPriority(1)
            .background {
                RoundedRectangle(cornerRadius: 10).fill(.primary.opacity(0.055))
                    .onTapGesture { if !editing { focus() } }
            }
            .overlay(
                RoundedRectangle(cornerRadius: 10).strokeBorder(.tint.opacity(editing ? 0.8 : 0), lineWidth: 1.5)
            )
            .onChange(of: browser.locationRequest) { focus() }
            .onChange(of: homeRequest) { editing = false }
            .onChange(of: browser.tab?.id) { editing = false }
            .onChange(of: spaceID) { editing = false }
            Spacer(minLength: 4).frame(height: 44).background(DragRegion())
        }
    }

    private func focus() {
        input = address
        if editing { focusField() } else { editing = true }
    }

    private func focusField() {
        focused = true
        DispatchQueue.main.async {
            if focused, let field = NSApp.keyWindow?.firstResponder as? NSTextView, field.isFieldEditor {
                field.selectAll(nil)
            }
        }
    }
}

private struct SpaceDownloadIndicator: View {
    @ObservedObject var store: DownloadStore
    let spaceID: UUID
    let action: () -> Void

    var body: some View {
        if store.hasActiveDownload(in: spaceID) {
            IconButton("arrow.down.circle.fill", "ダウンロード中  ⇧⌘J", action: action)
                .foregroundStyle(.tint)
        }
    }
}

private struct NavigationBar: View {
    @ObservedObject var browser: Browser
    @ObservedObject var defaultBrowser: DefaultBrowser
    @ObservedObject var updater: AppUpdater
    var address: String { browser.tab?.address ?? "" }
    private var showUpdateDot: Bool {
        updater.hasUpdate || (browser.isDevelopmentBuild && browser.available != nil)
    }
    private var aboutMenuTitle: String {
        if case .readyToInstall = updater.phase { return "Nagi について ・ 再起動して適用" }
        if updater.hasUpdate { return "Nagi について ・ アップデートあり" }
        if browser.isDevelopmentBuild && browser.available != nil { return "Nagi について ・ Chromium 更新あり" }
        return "Nagi について"
    }
    var body: some View {
        HStack(spacing: 4) {
            if !browser.sidebar {
                Color.clear.frame(width: 72, height: 45).background(DragRegion())
                IconButton("sidebar.left", "サイドバーを表示  ⌘S") { browser.toggleSidebar() }
            }
            PageControls(browser: browser, homeRequest: browser.homeRequest, spaceID: browser.space.id) {
                if let item = browser.tab {
                    let saved = browser.space.bookmark(at: item.address) != nil
                    IconButton(
                        saved ? "bookmark.fill" : "bookmark", saved ? "ブックマークを編集  ⌘D" : "ブックマークに追加  ⌘D", size: 23
                    ) {
                        browser.editBookmark(item)
                    }.foregroundStyle(saved ? Color.accentColor : Color.primary)
                    IconButton(
                        item.pinned ? "pin.fill" : "pin", item.pinned ? "ピン留めを解除  ⇧⌘B" : "このスペースにピン留め  ⇧⌘B",
                        size: 23
                    ) {
                        browser.togglePin()
                    }.foregroundStyle(item.pinned ? Color.accentColor : Color.primary)
                }
            }
            SpaceDownloadIndicator(store: browser.downloadStore, spaceID: browser.space.id) {
                browser.panel = .downloads
            }
            IconButton("puzzlepiece.extension", "1Password と拡張機能") { browser.panel = .extensions }
            IconButton("doc.on.doc", "URL をコピー  ⇧⌘C") { browser.copyAddress(address) }.disabled(address.isEmpty)
            IconButton("arrow.up.right.square", "Google Chrome で開く  ⇧⌘O") { browser.openInChrome(address) }
                .disabled(address.isEmpty)
            Menu {
                Button("新しいタブ") { browser.newTab() }
                Button("ページ内を検索") { browser.showFind = true }.disabled(browser.tab == nil)
                Button("アーカイブを表示") { browser.panel = .archive }
                Button("ダウンロード") { browser.panel = .downloads }
                Button("閲覧履歴") { browser.manage("chrome://history/") }
                Button("プリント…") { browser.page?.printPage() }.disabled(browser.tab == nil)
                Divider()
                Button("1Password と拡張機能") { browser.panel = .extensions }
                Button("Chromium の設定") { browser.manage("chrome://settings/") }
                Button("このページを別ウインドウで開く") { browser.manage(address) }.disabled(Address.web(address) == nil)
                Button("開発者ツール") { browser.page?.showInspector() }.disabled(browser.tab == nil)
                Divider()
                Button("スペースを追加") { browser.panel = .newSpace }
                Button("スペースの管理") { browser.panel = .spaces }
                Button("スペースの設定") { browser.panel = .editSpace }
                Button(defaultBrowser.menuTitle) { browser.makeDefaultBrowser() }.disabled(
                    !defaultBrowser.canRequest)
                Button(aboutMenuTitle) { browser.panel = .about }
            } label: {
                Image(systemName: "ellipsis").frame(width: 26, height: 26).contentShape(Rectangle())
                    .overlay(alignment: .topTrailing) {
                        if showUpdateDot { Circle().fill(.orange).frame(width: 7, height: 7) }
                    }
            }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().help("その他")
        }.font(.system(size: 13)).padding(.horizontal, 12).frame(height: 49)
            .background(.background)
    }
}

struct FindBar<Model: PageNavigation>: View {
    @ObservedObject var browser: Model
    @FocusState private var focused: Bool
    var body: some View {
        HStack(spacing: 7) {
            Spacer()
            TextField("ページ内を検索", text: $browser.findText).frame(width: 230).focused($focused)
                .onSubmit { step(true) }
                .onExitCommand { browser.endFind() }
                .onChange(of: browser.findText) {
                    browser.page?.findText(browser.findText, forward: true, next: false)
                }
            Text(browser.findText.isEmpty ? "" : browser.state.matches).foregroundStyle(.secondary)
                .monospacedDigit()
            IconButton("chevron.up", "前へ") { step(false) }
            IconButton("chevron.down", "次へ") { step(true) }
            IconButton("xmark", "検索を終了") { browser.endFind() }
        }.padding(.horizontal, 12).padding(.bottom, 7).onAppear { focused = true }
    }
    func step(_ forward: Bool) { browser.page?.findText(browser.findText, forward: forward, next: true) }
}

private struct UpdateFailureBanner: View {
    @ObservedObject var updater: AppUpdater
    let openAbout: () -> Void

    var body: some View {
        if let message = updater.previousInstallError {
            HStack(spacing: 10) {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                Text("前回のアップデートを適用できませんでした：\(message)")
                    .font(.callout).lineLimit(2)
                Spacer(minLength: 0)
                Button("詳細") { openAbout() }.controlSize(.small)
                IconButton("xmark", "通知を閉じる", size: 22) { updater.dismissPreviousInstallError() }
            }
            .padding(.horizontal, 12).padding(.vertical, 6)
            .background(.orange.opacity(0.2))
        }
    }
}

private struct UpdateReadyBanner: View {
    @ObservedObject var updater: AppUpdater
    let openAbout: () -> Void

    var body: some View {
        if !updater.readyBannerDismissed, case .readyToInstall(let prepared) = updater.phase {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 10) {
                    Image(systemName: "arrow.down.circle.fill").foregroundStyle(.tint)
                    Text("Nagi \(prepared.release.version.raw) の準備が完了しました")
                        .font(.callout).lineLimit(1)
                    Spacer(minLength: 0)
                    Button("再起動して適用") { updater.startUpdate() }.controlSize(.small)
                    Button("詳細") { openAbout() }.controlSize(.small)
                    IconButton("xmark", "通知を閉じる", size: 22) { updater.dismissReadyBanner() }
                }
                if let blocked = updater.installBlockedReason {
                    Text(blocked).font(.caption).foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.horizontal, 12).padding(.vertical, 6)
            .background(Color.accentColor.opacity(0.14))
        }
    }
}

struct BrowserWindow: View {
    @ObservedObject var browser: Browser
    var body: some View {
        HStack(spacing: 0) {
            if browser.sidebar && !browser.fullScreen {
                Sidebar(browser: browser)
                    .transition(.move(edge: .leading))
                    .zIndex(1)
            }
            VStack(spacing: 0) {
                if !browser.fullScreen {
                    NavigationBar(
                        browser: browser, defaultBrowser: browser.defaultBrowser, updater: browser.updater)
                    if browser.showFind { FindBar(browser: browser) }
                }
                UpdateFailureBanner(updater: browser.updater) { browser.panel = .about }
                UpdateReadyBanner(updater: browser.updater) { browser.panel = .about }
                if !browser.failure.isEmpty || !browser.message.isEmpty {
                    Text(browser.failure.isEmpty ? browser.message : browser.failure)
                        .font(.callout).frame(maxWidth: .infinity).padding(.vertical, 7)
                        .background(
                            browser.failure.isEmpty ? Color.accentColor.opacity(0.11) : .orange.opacity(0.25))
                }
                Divider().overlay {
                    if browser.state.loading { ProgressView().progressViewStyle(.linear).frame(height: 2) }
                }
                if browser.page != nil, browser.tab != nil {
                    PageContent(browser: browser, fullScreen: browser.fullScreen) { browser.exitVideo() }
                } else {
                    StartPage(browser: browser)
                }
            }
        }
        .animation(browser.animateSidebarTransition ? .easeOut(duration: 0.2) : nil, value: browser.sidebar)
        .ignoresSafeArea().disabled(browser.busy)
        .sheet(item: $browser.panel) { panel in
            switch panel {
            case .bookmarks: BookmarkPanel(browser: browser)
            case .bookmarkEditor(let link): BookmarkPanel(browser: browser, link: link)
            case .archive: ArchivePanel(browser: browser)
            case .newSpace: SpacePanel(browser: browser, new: true)
            case .editSpace: SpacePanel(browser: browser, new: false)
            case .browserImport: ImportPanel(browser: browser)
            case .newPin: NewPinPanel(browser: browser)
            case .folder(let id): FolderPanel(browser: browser, id: id)
            case .rename(let id): RenamePanel(browser: browser, id: id)
            case .about: AboutPanel(browser: browser)
            case .extensions: ExtensionsPanel(browser: browser)
            case .downloads: DownloadsPanel(browser: browser, downloadStore: browser.downloadStore)
            case .spaces: SpacesPanel(browser: browser)
            }
        }
    }
}

private struct LinkStatusOverlay: View {
    @ObservedObject var store: HoverLinkStore
    let hidden: Bool

    var body: some View {
        if !store.link.isEmpty && !hidden {
            Text(store.link).lineLimit(1).truncationMode(.middle)
                .font(.caption).padding(.horizontal, 9).padding(.vertical, 5)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 7))
                .padding(4).allowsHitTesting(false)
        }
    }
}

struct PageContent<Model: PageNavigation>: View {
    @ObservedObject var browser: Model
    let fullScreen: Bool
    let exitVideo: () -> Void
    var body: some View {
        if let page = browser.page, let tab = browser.tab {
            if browser.state.error.isEmpty {
                WebDeck(surface: page).frame(maxWidth: .infinity, maxHeight: .infinity)
                    .overlay(alignment: .bottomLeading) {
                        LinkStatusOverlay(store: browser.hoverLink, hidden: fullScreen)
                    }
                    .overlay(alignment: .top) {
                        if fullScreen {
                            Button("\(tab.host)　全画面を終了  ⎋") { exitVideo() }
                                .buttonStyle(.bordered).padding(.top, 18)
                        }
                    }
            } else {
                ContentUnavailableView {
                    Label("ページを開けません", systemImage: "network.slash")
                } description: {
                    Text(tab.host + "\n" + browser.state.error).textSelection(.enabled)
                } actions: {
                    Button("再試行") { _ = browser.navigate(tab.address) }
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }
}

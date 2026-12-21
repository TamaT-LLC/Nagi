import SwiftUI

struct IconButton: View {
    let symbol: String
    let hint: String
    let size: CGFloat
    let action: () -> Void
    @State private var hovered = false

    init(_ symbol: String, _ hint: String, size: CGFloat = 26, action: @escaping () -> Void) {
        self.symbol = symbol
        self.hint = hint
        self.size = size
        self.action = action
    }
    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: size * 0.51, weight: .medium))
                .frame(width: size, height: size)
                .background(.primary.opacity(hovered ? 0.1 : 0), in: RoundedRectangle(cornerRadius: 7))
                .contentShape(Rectangle())
        }.buttonStyle(.plain).onHover { hovered = $0 }.help(hint).accessibilityLabel(hint)
    }
}

struct Sidebar: View {
    @ObservedObject var browser: Browser
    var floating = false
    @State private var height: CGFloat = 720
    private var current: Space { browser.space }
    private var theme: Palette { current.palette }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 4) {
                Color.clear.frame(width: 72, height: 45).background(DragRegion())
                IconButton("sidebar.left", floating ? "サイドバーを固定表示  ⌘S" : "サイドバーを隠す  ⌘S") {
                    browser.toggleSidebar()
                }
                Spacer().frame(height: 45).background(DragRegion())
                if current.github {
                    if browser.fetching {
                        ProgressView().controlSize(.small).frame(width: 26)
                    } else {
                        IconButton(
                            "arrow.triangle.2.circlepath",
                            "PR を更新"
                                + (browser.lastFetch.map { " ・ " + $0.formatted(date: .omitted, time: .shortened) }
                                    ?? "")
                        ) { browser.refresh() }
                    }
                }
                IconButton("slider.horizontal.3", "スペースの設定  ⌘,") { browser.panel = .editSpace }
            }.padding(.horizontal, 12).frame(height: 49)
            Button {
                browser.panel = .spaces
            } label: {
                HStack(spacing: 11) {
                    Image(systemName: theme.symbol).font(.system(size: 19, weight: .semibold)).foregroundStyle(
                        theme.accent
                    )
                    .frame(width: 38, height: 38).background(
                        theme.accent.opacity(0.15), in: RoundedRectangle(cornerRadius: 12))
                    VStack(alignment: .leading, spacing: 3) {
                        Text(current.name).font(.system(size: 18, weight: .semibold)).lineLimit(1)
                        Text(subtitle).font(.system(size: 11)).foregroundStyle(.white.opacity(0.64)).lineLimit(1)
                    }
                    Spacer()
                    Image(systemName: "chevron.down").font(.system(size: 11, weight: .medium)).foregroundStyle(
                        .white.opacity(0.7))
                }.padding(.horizontal, 7).contentShape(Rectangle())
            }.buttonStyle(.plain).padding(.top, 4).padding(.bottom, 10).padding(.horizontal, 9)
            PinnedTabs(browser: browser, sidebarHeight: height).sidebarItem(.pins).id(current.id).padding(
                .horizontal, 12
            ).padding(
                .bottom, 10)
            BookmarkTree(browser: browser, height: height).id(current.id)
                .padding(.horizontal, 12).padding(.bottom, 8)
            Rectangle().fill(.white.opacity(0.11)).frame(height: 1).padding(.horizontal, 14)
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        if current.github { pulls }
                        let normal = current.tabs.filter(\.regular)
                        tabSection(normal.count)
                        if !browser.hiddenSidebarSections.contains("タブ") {
                            tabs(normal)
                            if normal.isEmpty {
                                Text(current.tabs.isEmpty ? "開いているタブはありません" : "通常タブはありません").font(.system(size: 12))
                                    .foregroundStyle(.white.opacity(0.56)).padding(.leading, 11)
                                    .frame(maxWidth: .infinity, alignment: .leading).frame(height: 32)
                                    .sidebarItem(.tabHeading)
                            }
                        }
                    }.padding(.horizontal, 10).padding(.bottom, 14)
                }
                .sidebarItem(.feed)
                .id(current.id)
                .onChange(of: current.selected, initial: true) { oldValue, newValue in
                    reveal(newValue, with: proxy, expand: oldValue != newValue)
                }
                .onChange(of: browser.movedTab?.request) {
                    reveal(browser.movedTab?.id, with: proxy, expand: true)
                }
            }
            footer
        }
        .frame(width: SidebarReveal.sidebarWidth)
        .onGeometryChange(for: CGFloat.self) {
            $0.size.height
        } action: {
            height = $0
        }
        .sidebarItem(.rail)
        .modifier(SidebarDrag(browser: browser))
        .background(
            LinearGradient(
                colors: [theme.rail, theme.rail.mixDark], startPoint: .topLeading, endPoint: .bottomTrailing)
        )
        .foregroundStyle(.white.opacity(0.94))
        .environment(\.colorScheme, .dark)
    }

    private func reveal(_ id: UUID?, with proxy: ScrollViewProxy, expand: Bool) {
        guard let id, current.tabs.contains(where: { $0.id == id && $0.regular }) else { return }
        if expand {
            browser.hiddenSidebarSections.remove("タブ")
        } else if browser.hiddenSidebarSections.contains("タブ") {
            return
        }
        DispatchQueue.main.async { proxy.scrollTo(id) }
    }

    private var subtitle: String {
        if current.github { return current.repository.isEmpty ? "GitHub ・ すべてのリポジトリ" : current.repository }
        return "\(current.tabs.filter { $0.bookmarkID == nil }.count) 個のタブ"
    }

    private func toggle(_ key: String) {
        if browser.hiddenSidebarSections.contains(key) {
            browser.hiddenSidebarSections.remove(key)
        } else {
            browser.hiddenSidebarSections.insert(key)
        }
    }

    private func chevron(_ key: String) -> some View {
        Image(systemName: browser.hiddenSidebarSections.contains(key) ? "chevron.right" : "chevron.down")
            .font(.system(size: 9, weight: .semibold)).frame(width: 12)
    }

    private func tabSection(_ count: Int) -> some View {
        HStack(spacing: 3) {
            Button {
                toggle("タブ")
            } label: {
                HStack(spacing: 7) {
                    Image(systemName: "square.on.square").frame(width: 14)
                    Text("タブ")
                    Text(String(count)).monospacedDigit().padding(.horizontal, 6).padding(.vertical, 2)
                        .background(.white.opacity(0.09), in: Capsule())
                    chevron("タブ")
                    Spacer(minLength: 0)
                }.padding(.leading, 9).frame(height: 29).contentShape(Rectangle())
            }.buttonStyle(.plain).sidebarItem(.tabHeading)
            IconButton("plus", "新しいタブ  ⌘T", size: 23) {
                browser.hiddenSidebarSections.remove("タブ")
                browser.newTab()
            }.sidebarItem(.newTabButton)
        }
        .font(.system(size: 11, weight: .semibold)).foregroundStyle(.white.opacity(0.78))
        .padding(.trailing, 2).padding(.top, 9)
    }

    private func section(_ label: String, _ icon: String, _ count: Int) -> some View {
        Button {
            toggle(label)
        } label: {
            HStack(spacing: 7) {
                Image(systemName: icon).frame(width: 14)
                Text(label)
                Text(String(count)).monospacedDigit().padding(.horizontal, 6).padding(.vertical, 2)
                    .background(.white.opacity(0.09), in: Capsule())
                Spacer()
                chevron(label)
            }.font(.system(size: 11, weight: .semibold)).foregroundStyle(.white.opacity(0.73))
                .padding(.horizontal, 10).frame(height: 29).contentShape(Rectangle())
        }.buttonStyle(.plain).padding(.top, 9)
    }

    @ViewBuilder private func tabs(_ entries: [Tab]) -> some View {
        ForEach(entries) { item in
            TabLine(browser: browser, item: item).id(item.id)
        }
    }

    @ViewBuilder private var pulls: some View {
        if let error = browser.githubError {
            Text(error).font(.caption).foregroundStyle(.orange).padding(.horizontal, 10).padding(.top, 6)
                .fixedSize(horizontal: false, vertical: true)
        }
        pullGroup("自分の PR", "arrow.triangle.branch", browser.feed.mine)
        pullGroup("レビュー依頼", "person.crop.circle.badge.checkmark", browser.feed.requested)
        Rectangle().fill(.white.opacity(0.11)).frame(height: 1).padding(.horizontal, 8).padding(.top, 11)
    }

    @ViewBuilder private func pullGroup(_ label: String, _ symbol: String, _ items: [Pull]) -> some View {
        section(label, symbol, items.count)
        if !browser.hiddenSidebarSections.contains(label) {
            if items.isEmpty && browser.githubError == nil {
                Text(browser.fetching ? "読み込み中…" : "該当する PR はありません")
                    .foregroundStyle(.white.opacity(0.54)).font(.caption).padding(.leading, 10).padding(
                        .vertical, 5)
            }
            let limit = label == "自分の PR" ? 3 : 2
            let activeTab = current.active
            ForEach(items.prefix(browser.expandedPullGroups.contains(label) ? items.count : limit)) { pull in
                let isSelected: Bool = {
                    guard let activeTab, let pullURL = Address.web(pull.url), activeTab.matches(pullURL) else {
                        return false
                    }
                    return current.matches(pull.url) == activeTab.id
                }()
                PullLine(
                    pull: pull, selected: isSelected,
                    accent: theme.accent
                ) { browser.openPull(pull) }
                .sidebarItem(.pull(pull.url))
                .contextMenu {
                    Button("このスペースにピン留め") { browser.pinURL(pull.url) }
                    Button("変更ファイル") { browser.openPull(pull, section: "files") }
                    Button("チェック") { browser.openPull(pull, section: "checks") }
                    Divider()
                    Button("URL をコピー") { browser.copyAddress(pull.url) }
                    Button("Google Chrome で開く") { browser.openInChrome(pull.url) }
                }
            }
            if items.count > limit {
                Button(browser.expandedPullGroups.contains(label) ? "折りたたむ" : "ほか \(items.count-limit) 件を表示") {
                    if browser.expandedPullGroups.contains(label) {
                        browser.expandedPullGroups.remove(label)
                    } else {
                        browser.expandedPullGroups.insert(label)
                    }
                }.font(.system(size: 11, weight: .medium)).buttonStyle(.plain).foregroundStyle(theme.accent)
                    .padding(.leading, 33).padding(.vertical, 4)
            }
        }
    }

    private var footer: some View {
        VStack(spacing: 9) {
            Rectangle().fill(.white.opacity(0.11)).frame(height: 1)
            Button {
                browser.panel = .archive
            } label: {
                HStack(spacing: 9) {
                    Image(systemName: "archivebox")
                    Text("アーカイブ")
                    Spacer()
                    if current.hours > 0 {
                        Label("\(current.hours)時間", systemImage: "clock").font(.system(size: 11))
                    }
                }.font(.system(size: 12)).padding(.horizontal, 7).frame(height: 27).contentShape(Rectangle())
            }.buttonStyle(.plain).foregroundStyle(.white.opacity(0.76))
            HStack(spacing: 6) {
                ScrollViewReader { proxy in
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 7) {
                            ForEach(Array(browser.session.spaces.enumerated()), id: \.element.id) { i, space in
                                Button {
                                    browser.switchSpace(i)
                                } label: {
                                    Image(systemName: space.palette.symbol)
                                        .font(.system(size: 15, weight: .semibold))
                                        .foregroundStyle(
                                            current.id == space.id ? space.palette.rail : space.palette.accent
                                        )
                                        .frame(width: 36, height: 33)
                                        .background(
                                            current.id == space.id ? space.palette.accent : .white.opacity(0.1),
                                            in: RoundedRectangle(cornerRadius: 10))
                                }.buttonStyle(.plain).id(space.id).help(space.name + (i < 9 ? "  ⌃\(i+1)" : ""))
                                    .accessibilityLabel(space.name)
                                    .sidebarItem(.space(space.id))
                            }
                        }
                    }.sidebarItem(.spaceStrip).onChange(of: current.id) { proxy.scrollTo(current.id) }
                }
                IconButton("plus", "スペースを追加", size: 30) { browser.panel = .newSpace }
            }.frame(height: 35)
        }.padding(.horizontal, 14).padding(.bottom, 14)
    }
}

extension Color {
    var mixDark: Color { Color(nsColor: NSColor(self).blended(withFraction: 0.42, of: .black) ?? .black) }
}

private struct PullLine: View {
    let pull: Pull
    let selected: Bool
    let accent: Color
    let action: () -> Void
    @State private var hover = false
    var statusColor: Color {
        switch pull.ci {
        case "SUCCESS": return Color(hex: 0x76dfb4)
        case "PENDING", "EXPECTED": return Color(hex: 0xffcd7e)
        case "FAILURE", "ERROR": return Color(hex: 0xff8d8d)
        default: return .white.opacity(0.56)
        }
    }
    var body: some View {
        Button(action: action) {
            HStack(alignment: .top, spacing: 9) {
                Image(systemName: pull.status.0).font(.system(size: 12)).foregroundStyle(statusColor).frame(
                    width: 14, height: 17
                )
                .accessibilityLabel(pull.status.1)
                VStack(alignment: .leading, spacing: 3) {
                    Text(pull.title).lineLimit(1).font(.system(size: 12.5, weight: .medium))
                    HStack(spacing: 4) {
                        Text(String(pull.repo.split(separator: "/").last ?? "")).truncationMode(.middle)
                        Text("#" + String(pull.number)).fixedSize()
                        if pull.isDraft {
                            Text("・下書き").fixedSize()
                        } else if let review = pull.review {
                            Text("・" + review).fixedSize()
                        }
                    }.lineLimit(1).font(.system(size: 10.5)).foregroundStyle(.white.opacity(0.64))
                }
                Spacer(minLength: 0)
            }.padding(.horizontal, 10).frame(height: 43)
                .background(
                    selected ? accent.opacity(0.13) : .white.opacity(hover ? 0.08 : 0),
                    in: RoundedRectangle(cornerRadius: 8)
                )
                .contentShape(Rectangle())
        }.buttonStyle(.plain).onHover { hover = $0 }
            .help("\(pull.repo) #\(pull.number)\n\(pull.title)\n\(pull.status.1)")
    }
}

struct TabLine: View {
    @ObservedObject var browser: Browser
    let item: Tab
    @State private var hover = false
    var selected: Bool { browser.tab?.id == item.id }
    var info: NavigationState? { browser.navigation[item.id] }
    var indicator: String {
        if info?.muted == true { return "speaker.slash.fill" }
        if info?.media == true { return "speaker.wave.2.fill" }
        if info?.loading == true { return "ellipsis" }
        if item.host == "github.com" { return "chevron.left.forwardslash.chevron.right" }
        if ["localhost", "127.0.0.1"].contains(URL(string: item.address)?.host ?? "") { return "terminal" }
        return "globe"
    }
    var body: some View {
        HStack(spacing: 4) {
            Button {
                browser.select(item.id)
            } label: {
                HStack(spacing: 9) {
                    if item.pinned || item.displayIcon != nil {
                        SiteIconView(item: item, size: 16, theme: browser.space.palette)
                    } else {
                        Image(systemName: indicator).font(.system(size: 12))
                            .foregroundStyle(browser.space.palette.accent).frame(width: 16)
                    }
                    Text(item.pinLabel).lineLimit(1).font(.system(size: 13, weight: selected ? .medium : .regular))
                        .foregroundStyle(.white.opacity(item.isClosed ? 0.72 : 0.95))
                    Spacer(minLength: 0)
                }.padding(.leading, 10).frame(height: 34).contentShape(Rectangle())
            }.buttonStyle(.plain).help(item.pinHelp)
            if (item.pinned || item.displayIcon != nil) && (info?.media == true || info?.muted == true) {
                Image(systemName: indicator).font(.system(size: 11))
                    .foregroundStyle(browser.space.palette.accent).frame(width: 16)
            }
            if item.awayFromPin {
                IconButton("arrow.uturn.backward", "ピン留めしたページに戻る", size: 23) {
                    browser.returnToPin(item.id)
                }.foregroundStyle(browser.space.palette.accent)
            }
            if hover || selected {
                if !item.pinned {
                    IconButton("pin", "このスペースにピン留め", size: 21) { browser.assign(item.id, pinned: true) }
                }
                if !item.isClosed {
                    IconButton(item.pinned ? "minus" : "xmark", item.pinned ? "ページを閉じてピンを残す" : "タブを閉じる", size: 21)
                    {
                        browser.close(item.id)
                    }.padding(.trailing, 6)
                } else {
                    IconButton("pin.slash", "ピン留めを解除", size: 21) { browser.assign(item.id, pinned: false) }
                        .padding(.trailing, 6)
                }
            } else if !item.pinned, browser.space.hours > 0 {
                TabCountdownView(clock: browser.clock, viewed: item.viewed, hours: browser.space.hours)
            }
        }
        .background(.white.opacity(selected ? 0.16 : hover ? 0.08 : 0), in: RoundedRectangle(cornerRadius: 9))
        .onHover { hover = $0 }
        .modifier(TabActions(browser: browser, item: item))
    }
}

private struct TabCountdownView: View {
    @ObservedObject var clock: ClockStore
    let viewed: Date
    let hours: Int

    var body: some View {
        let left = Double(hours) * 3600 - clock.now.timeIntervalSince(viewed)
        if left < 7200 {
            Text("\(max(1, Int(ceil(left / 60))))分").font(.caption2).opacity(0.6).padding(.trailing, 8)
        }
    }
}

struct TabActions: ViewModifier {
    @ObservedObject var browser: Browser
    let item: Tab
    func body(content: Content) -> some View {
        content
            .sidebarItem(.tab(item.id, pinned: item.pinned))
            .contextMenu {
                Button(item.pinned ? "ピン留めを解除" : "ピン留め") { browser.assign(item.id, pinned: !item.pinned) }
                Button(browser.space.bookmark(at: item.address) == nil ? "ブックマークに追加…" : "ブックマークを編集…") {
                    browser.editBookmark(item)
                }.disabled(Address.web(item.address) == nil)
                if let pin = item.pin {
                    Button("ピンをブックマークに移す") { browser.movePinToBookmarks(item.id) }
                        .disabled(Address.web(pin.address) == nil)
                    if item.awayFromPin {
                        Button("ピン留めしたページに戻る") { browser.returnToPin(item.id) }
                        Button("今のページにピン留め先を変更") { browser.updatePin(item.id) }
                            .disabled(Address.web(item.address) == nil)
                    }
                    Button("固定した URL をコピー") { browser.copyAddress(pin.address) }
                }
                Button("名前を変更…") { browser.panel = .rename(item.id) }
                Button("複製") { if let url = Address.web(item.address) { browser.open(url) } }
                if let info = browser.navigation[item.id] {
                    Button(info.muted ? "ミュートを解除" : "ミュート") { browser.mute(item.id) }
                }
                Menu("フォルダに移動") {
                    Button("新規フォルダ…") { browser.panel = .folder(item.id) }
                    if item.folder != nil { Button("フォルダから出す") { browser.assign(item.id, pinned: true) } }
                    ForEach(browser.space.folders, id: \.self) { name in
                        Button(name) { browser.assign(item.id, pinned: true, folder: name) }
                    }
                }
                if browser.session.spaces.count > 1 {
                    Menu("別のスペースにコピー") {
                        ForEach(browser.session.spaces.filter { $0.id != browser.space.id }) { other in
                            Button(other.name) { browser.copyTab(item, to: other.id) }
                        }
                    }
                }
                Button("上へ移動") { browser.move(item.id, by: -1) }
                Button("下へ移動") { browser.move(item.id, by: 1) }
                Divider()
                Button("URL をコピー") { browser.copyAddress(item.address) }
                Button("Google Chrome で開く") { browser.openInChrome(item.address) }
                Divider()
                if !item.isClosed {
                    Button(item.pinned ? "ページを閉じてピンを残す" : "閉じる") { browser.close(item.id) }
                }
            }
    }
}

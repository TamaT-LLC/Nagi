import SwiftUI

extension Tab {
    var pinHelp: String {
        guard let pin else { return label + "\n" + address }
        let detail = awayFromPin ? "\n表示中　" + address : ""
        return pinLabel + "\n" + pin.address + detail
    }
}

struct SiteIconView: View {
    let item: Tab
    let size: CGFloat
    let theme: Palette
    @State private var icon: NSImage?

    var body: some View {
        Group {
            if let icon {
                Image(nsImage: icon).resizable().scaledToFit()
            } else {
                let name =
                    item.nickname
                    ?? (item.pin?.title.isEmpty == false && item.pin?.title != item.pin?.address
                        ? item.pinLabel : item.pinHost)
                Text(String(name.prefix(1)).uppercased())
                    .font(.system(size: size * 0.68, weight: .bold, design: .rounded))
                    .foregroundStyle(theme.rail).frame(width: size, height: size)
                    .background(theme.accent, in: RoundedRectangle(cornerRadius: size * 0.27))
            }
        }.frame(width: size, height: size).accessibilityHidden(true)
            .onChange(of: item.displayIcon, initial: true) {
                icon = item.displayIcon.flatMap(NSImage.init(data:))
            }
    }
}

private struct PinTile: View {
    @ObservedObject var browser: Browser
    let item: Tab
    @State private var hovered = false
    private var selected: Bool { browser.space.selected == item.id }
    private var theme: Palette { browser.space.palette }
    private var info: NavigationState? { browser.navigation[item.id] }
    private var reset: Bool { selected && item.awayFromPin }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 11, style: .continuous)
        ZStack {
            Button {
                if reset { browser.returnToPin(item.id) } else { browser.select(item.id) }
            } label: {
                SiteIconView(item: item, size: 22, theme: theme)
                    .frame(maxWidth: .infinity).frame(height: 42)
                    .background(.white.opacity(selected ? 0.24 : hovered ? 0.17 : 0.095), in: shape)
                    .overlay {
                        shape.strokeBorder(
                            selected ? theme.accent.opacity(0.84) : .white.opacity(0.09),
                            lineWidth: selected ? 1.4 : 1)
                    }
                    .contentShape(Rectangle())
            }.buttonStyle(.plain)
                .help(item.pinHelp + (reset ? "\nもう一度クリックで固定したページに戻ります" : ""))
                .accessibilityLabel(item.pinLabel)
                .accessibilityValue(reset ? "ピン留めしたページに戻る" : item.isClosed ? "ピン留め" : "開いています")
            if item.awayFromPin {
                Image(systemName: "arrow.uturn.backward").font(.system(size: 9, weight: .bold))
                    .foregroundStyle(theme.accent).padding(5)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .allowsHitTesting(false).accessibilityHidden(true)
            }
            if hovered && !item.isClosed {
                IconButton("minus", "ページを閉じてピンを残す", size: 17) { browser.close(item.id) }
                    .background(theme.rail.opacity(0.93), in: Circle()).padding(2)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
            } else if info?.media == true || info?.muted == true {
                Image(systemName: info?.muted == true ? "speaker.slash.fill" : "speaker.wave.2.fill")
                    .font(.system(size: 9, weight: .semibold)).foregroundStyle(theme.accent).padding(4)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                    .allowsHitTesting(false).accessibilityHidden(true)
            }
            if !item.isClosed {
                Capsule().fill(selected ? theme.accent : .white.opacity(0.55)).frame(
                    width: selected ? 13 : 4, height: 3
                )
                .padding(.bottom, 4).frame(maxHeight: .infinity, alignment: .bottom)
                .allowsHitTesting(false).accessibilityHidden(true)
            }
        }.frame(height: 42)
            .onHover { hovered = $0 }
            .modifier(TabActions(browser: browser, item: item))
    }
}

struct PinnedTabs: View {
    @ObservedObject var browser: Browser
    let sidebarHeight: CGFloat
    @State private var collapsed = false
    @State private var folded = Set<String>()
    private var space: Space { browser.space }
    private var list: Bool { space.pinList ?? false }
    private var count: Int { space.tabs.filter(\.pinned).count }
    private var addHint: String {
        if let tab = browser.tab, !tab.pinned, Address.web(tab.address) != nil { return "このページをピン留め  ⇧⌘B" }
        return "URL をピン留め…"
    }

    var body: some View {
        if count == 0 {
            Button {
                browser.addPin()
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "pin").font(.system(size: 12, weight: .semibold)).foregroundStyle(
                        space.palette.accent)
                    Text("ここにドラッグしてピン留め").font(.system(size: 11.5, weight: .medium))
                    Spacer(minLength: 0)
                    Text("⇧⌘ B").font(.system(size: 11)).opacity(0.74)
                }.foregroundStyle(.white.opacity(0.83)).padding(.horizontal, 12).frame(height: 37)
                    .background(.white.opacity(0.04), in: RoundedRectangle(cornerRadius: 10))
                    .overlay {
                        RoundedRectangle(cornerRadius: 10).strokeBorder(
                            .white.opacity(0.27),
                            style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                    }.contentShape(Rectangle())
            }.buttonStyle(.plain).help(addHint).accessibilityLabel(addHint)
        } else {
            VStack(spacing: 4) {
                HStack(spacing: 3) {
                    Button {
                        collapsed.toggle()
                    } label: {
                        HStack(spacing: 7) {
                            Image(systemName: "pin.fill").foregroundStyle(space.palette.accent)
                            Text("ピン留め")
                            Text(String(count)).monospacedDigit().padding(.horizontal, 6).padding(.vertical, 2)
                                .background(.white.opacity(0.09), in: Capsule())
                            Image(systemName: collapsed ? "chevron.right" : "chevron.down")
                                .font(.system(size: 9, weight: .semibold))
                            Spacer(minLength: 0)
                        }.padding(.leading, 7).frame(height: 25).contentShape(Rectangle())
                    }.buttonStyle(.plain)
                    IconButton(list ? "square.grid.2x2" : "list.bullet", list ? "アイコンで表示" : "名前で表示", size: 23) {
                        browser.togglePinLayout()
                        collapsed = false
                    }
                    IconButton("plus", addHint, size: 23) { browser.addPin() }
                }
                .font(.system(size: 11, weight: .semibold)).foregroundStyle(.white.opacity(0.78))
                ScrollViewReader { proxy in
                    if !collapsed {
                        ScrollView {
                            pinRows
                        }.frame(height: min(contentHeight, maximumHeight)).sidebarItem(.pinRows)
                    }
                    Color.clear.frame(height: 0)
                        .onChange(of: space.selected, initial: true) { reveal(space.selected, proxy) }
                        .onChange(of: browser.movedTab?.request) { reveal(browser.movedTab?.id, proxy) }
                        .onChange(of: list) { reveal(space.selected, proxy) }
                }
            }
        }
    }

    private func reveal(_ id: UUID?, _ proxy: ScrollViewProxy) {
        guard let id, let tab = space.tabs.first(where: { $0.id == id }), tab.pinned else { return }
        collapsed = false
        if let folder = tab.folder { folded.remove(folder) }
        DispatchQueue.main.async { proxy.scrollTo(id) }
    }

    private var maximumHeight: CGFloat {
        let available = min(246, max(100, (sidebarHeight - 370) * 0.5))
        let stride: CGFloat = list ? 36 : 48
        return floor(available / stride) * stride - (list ? 2 : 6)
    }

    private var contentHeight: CGFloat {
        let pins = space.pins.count
        let rows = (pins + 3) / 4
        var height = list ? pins * 36 : max(0, rows * 48 - 4)
        for folder in space.folders {
            height += 30
            if !folded.contains(folder) { height += space.tabs.filter { $0.folder == folder }.count * 36 }
        }
        return CGFloat(max(0, height - 2))
    }

    private var pinRows: some View {
        VStack(alignment: .leading, spacing: 2) {
            let pins = space.pins
            if list {
                ForEach(pins) { item in TabLine(browser: browser, item: item).id(item.id) }
            } else if !pins.isEmpty {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 4), spacing: 6) {
                    ForEach(pins) { item in PinTile(browser: browser, item: item).id(item.id) }
                }
            }
            ForEach(space.folders, id: \.self) { folder in
                Button {
                    if folded.contains(folder) { folded.remove(folder) } else { folded.insert(folder) }
                } label: {
                    HStack(spacing: 9) {
                        Image(systemName: folded.contains(folder) ? "folder" : "folder.fill")
                            .foregroundStyle(space.palette.accent)
                        Text(folder).lineLimit(1)
                        Spacer()
                        Image(systemName: folded.contains(folder) ? "chevron.right" : "chevron.down")
                            .font(.system(size: 9, weight: .semibold))
                    }.padding(.horizontal, 10).frame(height: 28).contentShape(Rectangle())
                }.buttonStyle(.plain)
                    .sidebarItem(.folder(folder))
                if !folded.contains(folder) {
                    ForEach(space.tabs.filter { $0.folder == folder }) { item in
                        TabLine(browser: browser, item: item).padding(.leading, 11).id(item.id)
                    }
                }
            }
        }
    }
}

struct NewPinPanel: View {
    @ObservedObject var browser: Browser
    @State private var input = ""
    @State private var name = ""
    @FocusState private var focused: Bool
    private var address: String { input.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var valid: Bool { Address.web(address) != nil && name.count <= 100 }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label("URL をピン留め", systemImage: "pin.fill").font(.headline)
                Spacer()
                Text(browser.space.name).lineLimit(1).foregroundStyle(.secondary)
            }
            TextField("https://example.com", text: $input).textFieldStyle(.roundedBorder)
                .focused($focused).accessibilityLabel("固定する URL")
            if !address.isEmpty && Address.web(address) == nil {
                Text("http:// または https:// で始まる URL を入力してください。").font(.caption).foregroundStyle(.secondary)
            }
            TextField("名前（任意）", text: $name).textFieldStyle(.roundedBorder)
            HStack {
                Spacer()
                Button("キャンセル") { browser.panel = nil }.keyboardShortcut(.cancelAction)
                Button("ピン留め") {
                    if browser.pinURL(address, name: name.trimmingCharacters(in: .whitespacesAndNewlines)) {
                        browser.panel = nil
                    }
                }.keyboardShortcut(.defaultAction).disabled(!valid)
            }
        }.padding(22).frame(width: 400).onAppear { focused = true }
    }
}

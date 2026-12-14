import SwiftUI

struct BookmarkIcon: View {
    let data: Data?
    var fallback = "bookmark"
    @State private var image: NSImage?

    var body: some View {
        Group {
            if let image {
                Image(nsImage: image).resizable().scaledToFit()
            } else {
                Image(systemName: fallback)
            }
        }.frame(width: 16, height: 16).accessibilityHidden(true)
            .onChange(of: data, initial: true) { image = data.flatMap(NSImage.init(data:)) }
    }
}

struct BookmarkPanel: View {
    @ObservedObject var browser: Browser
    @State private var search = ""
    @State private var folder = ""
    @State private var draft: Bookmark?
    @State private var removing: Bookmark?
    @State private var conflict = false
    @FocusState private var focused: Bool
    private let direct: Bool

    init(browser: Browser, link: Bookmark? = nil) {
        self.browser = browser
        direct = link != nil
        _draft = State(initialValue: link)
    }

    private var links: [Bookmark] { browser.space.savedLinks }
    private var folders: [String] {
        Array(Set(links.compactMap(\.folder))).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }
    private var results: [Bookmark] {
        let term = search.trimmingCharacters(in: .whitespacesAndNewlines)
        return links.filter { (folder.isEmpty || $0.folder == folder) && $0.matches(term) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let link = draft {
                editor(link)
            } else {
                library
            }
        }.padding(22).frame(width: 530)
            .alert(
                "ブックマークを削除しますか？",
                isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
                presenting: removing
            ) { link in
                Button("キャンセル", role: .cancel) {}
                Button("削除", role: .destructive) {
                    browser.deleteBookmark(link.id)
                    if direct { browser.panel = nil }
                    draft = nil
                }
            } message: { link in
                Text("「\(link.label)」を一覧から削除します。タブやピンは残ります。")
            }
            .onChange(of: folders) { if !folders.contains(folder) { folder = "" } }
    }

    private var library: some View {
        let items = results
        return VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label("ブックマーク", systemImage: "bookmark.fill").font(.title2.bold())
                Text(browser.space.name).foregroundStyle(.secondary).lineLimit(1)
                Spacer()
                Button("完了") { browser.panel = nil }.keyboardShortcut(.cancelAction)
            }
            HStack {
                TextField("名前・URL・フォルダを検索", text: $search).textFieldStyle(.roundedBorder).focused($focused)
                    .onSubmit { if let first = items.first { browser.openBookmark(first) } }
                Picker("フォルダ", selection: $folder) {
                    Text("すべてのフォルダ").tag("")
                    ForEach(folders, id: \.self) { Text($0).tag($0) }
                }.labelsHidden().frame(width: 155)
            }
            if items.isEmpty {
                ContentUnavailableView(
                    links.isEmpty ? "まだブックマークがありません" : "一致するページがありません", systemImage: "bookmark",
                    description: Text(links.isEmpty ? "ページを開いて ⌘D で保存できます。" : "検索語やフォルダを変更してください。"))
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(items) { link in
                            HStack(spacing: 6) {
                                Button {
                                    browser.openBookmark(link)
                                } label: {
                                    HStack(spacing: 11) {
                                        BookmarkIcon(data: link.icon).foregroundStyle(Color.accentColor)
                                        VStack(alignment: .leading, spacing: 3) {
                                            Text(link.label).lineLimit(1).font(.body.weight(.medium))
                                            Text(
                                                [link.folder, URL(string: link.address)?.host].compactMap { $0 }
                                                    .joined(separator: "  ·  ")
                                            ).lineLimit(1).font(.caption).foregroundStyle(.secondary)
                                        }
                                        Spacer()
                                    }.frame(height: 48).contentShape(Rectangle())
                                }.buttonStyle(.plain).help(link.address)
                                IconButton("pin", "このスペースにピン留め") {
                                    if browser.pinURL(link.address, name: link.title) { browser.panel = nil }
                                }
                                IconButton("pencil", "ブックマークを編集") { draft = link }
                                IconButton("trash", "ブックマークを削除") { removing = link }
                            }.padding(.horizontal, 8)
                            Divider()
                        }
                    }
                }
            }
            HStack {
                Text("\(items.count) 件").foregroundStyle(.secondary)
                Spacer()
                Button("URL を追加…") {
                    draft = Bookmark(address: "", title: "", folder: folder.isEmpty ? nil : folder)
                }
            }
        }.frame(height: 392).onAppear { focused = true }
    }

    private func editor(_ link: Bookmark) -> some View {
        let missingChild = link.folder?.trimmingCharacters(in: .whitespacesAndNewlines).hasSuffix(" /") == true
        let exists = links.contains { $0.id == link.id }
        let address = link.address.trimmingCharacters(in: .whitespacesAndNewlines)
        return VStack(alignment: .leading, spacing: 14) {
            Label(exists ? "ブックマークを編集" : "ブックマークに追加", systemImage: "bookmark").font(.title2.bold())
            Text(browser.space.name).foregroundStyle(.secondary).lineLimit(1)
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 10) {
                GridRow {
                    Text("名前")
                    TextField("名前（任意）", text: Binding(get: { draft?.title ?? "" }, set: { draft?.title = $0 }))
                        .focused($focused)
                }
                GridRow {
                    Text("URL")
                    TextField(
                        "https://example.com",
                        text: Binding(
                            get: { draft?.address ?? "" },
                            set: {
                                draft?.address = $0
                                conflict = false
                            }))
                }
                GridRow {
                    Text("フォルダ")
                    HStack {
                        TextField(
                            "フォルダ名（例：仕事 / 資料）",
                            text: Binding(get: { draft?.folder ?? "" }, set: { draft?.folder = $0 }))
                        if !folders.isEmpty {
                            Menu("選択") {
                                Button("フォルダなし") { draft?.folder = nil }
                                ForEach(folders, id: \.self) { name in Button(name) { draft?.folder = name } }
                            }.fixedSize()
                        }
                    }
                }
            }.textFieldStyle(.roundedBorder)
            if missingChild {
                Text("「 / 」の後に子フォルダ名を入力してください。").foregroundStyle(.secondary)
            } else if conflict {
                Text("この URL はすでに保存されています。").foregroundStyle(.orange)
            } else if !address.isEmpty && Address.web(address) == nil {
                Text("http:// または https:// で始まる URL を入力してください。").foregroundStyle(.orange)
            }
            HStack {
                if exists { Button("削除…", role: .destructive) { removing = link } }
                Spacer()
                Button("キャンセル") { finish() }.keyboardShortcut(.cancelAction)
                Button("保存") {
                    var value = link
                    value.address = address
                    value.title = link.title.trimmingCharacters(in: .whitespacesAndNewlines)
                    let name = link.folder?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    value.folder = name.isEmpty ? nil : name
                    if browser.saveBookmark(value) {
                        folder = ""
                        search = ""
                        finish()
                    } else {
                        conflict = true
                    }
                }.keyboardShortcut(.defaultAction).disabled(missingChild || Address.web(address) == nil)
            }
        }.onAppear { focused = true }
    }
    private func finish() {
        conflict = false
        if direct { browser.panel = nil } else { draft = nil }
    }
}

struct BookmarkTree: View {
    @ObservedObject var browser: Browser
    let height: CGFloat
    @State private var collapsed = false
    @State private var hovered: BookmarkRow.Key?
    private var space: Space { browser.space }
    private var expanded: Set<String> { space.openBookmarkFolders ?? [] }

    var body: some View {
        ScrollViewReader { proxy in
            tree.onChange(of: browser.movedBookmark?.request) {
                guard let id = browser.movedBookmark?.id, space.savedLinks.contains(where: { $0.id == id })
                else { return }
                collapsed = false
                DispatchQueue.main.async { proxy.scrollTo(BookmarkRow.Key.link(id)) }
            }
        }
    }

    private var tree: some View {
        VStack(spacing: 3) {
            HStack(spacing: 3) {
                Button {
                    collapsed.toggle()
                } label: {
                    HStack(spacing: 7) {
                        Image(systemName: "bookmark.fill").foregroundStyle(space.palette.accent)
                        Text("ブックマーク")
                        Text(String(space.savedLinks.count)).monospacedDigit().padding(.horizontal, 6).padding(
                            .vertical, 2
                        ).background(.white.opacity(0.09), in: Capsule())
                        Image(systemName: collapsed ? "chevron.right" : "chevron.down").font(
                            .system(size: 9, weight: .semibold))
                        Spacer(minLength: 0)
                    }.padding(.leading, 7).frame(height: 25).contentShape(Rectangle())
                }.buttonStyle(.plain)
                IconButton("magnifyingglass", "ブックマークを表示  ⌥⌘B", size: 23) { browser.panel = .bookmarks }
                IconButton("plus", "ブックマークに追加  ⌘D", size: 23) {
                    if browser.tab == nil { add(nil) } else { browser.editBookmark(browser.tab) }
                }
            }.font(.system(size: 11, weight: .semibold)).foregroundStyle(.white.opacity(0.78))
                .sidebarItem(.bookmarkFolder(nil))
            if !collapsed && !space.savedLinks.isEmpty {
                let rows = BookmarkRow.visible(space.savedLinks, expanded: expanded)
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(rows) { row in
                            entry(row)
                                .padding(.leading, CGFloat(min(row.depth, 7)) * 13)
                                .frame(height: 31)
                                .sidebarItem(dropItem(row))
                                .background(
                                    .white.opacity(hovered == row.id ? 0.11 : 0),
                                    in: RoundedRectangle(cornerRadius: 8)
                                )
                                .onHover { over in
                                    if over { hovered = row.id } else if hovered == row.id { hovered = nil }
                                }
                        }
                    }
                }.frame(height: min(CGFloat(rows.count) * 31, max(62, min(217, (height - 440) * 0.45))))
                    .sidebarItem(.bookmarkRows)
            }
        }
    }

    private func dropItem(_ row: BookmarkRow) -> SidebarFrame.Item {
        switch row.id {
        case .folder(let path): return .bookmarkFolder(path)
        case .link(let id): return .bookmark(id, folder: row.link?.folder)
        }
    }

    private func add(_ path: String?) {
        browser.panel = .bookmarkEditor(Bookmark(address: "", title: "", folder: path))
    }

    @ViewBuilder private func entry(_ row: BookmarkRow) -> some View {
        if case .folder(let path) = row.id {
            let open = expanded.contains(path)
            Button {
                browser.toggleBookmarkFolder(path)
            } label: {
                HStack(spacing: 7) {
                    Image(systemName: open ? "chevron.down" : "chevron.right").font(
                        .system(size: 9, weight: .semibold)
                    ).frame(width: 10)
                    Image(systemName: open ? "folder.fill" : "folder").foregroundStyle(space.palette.accent)
                    Text(row.name).lineLimit(1)
                    Spacer(minLength: 0)
                }.padding(.horizontal, 7).frame(height: 31).contentShape(Rectangle())
            }.buttonStyle(.plain).font(.system(size: 13, weight: .medium)).help(path)
                .accessibilityValue(open ? "展開中" : "折りたたみ")
                .contextMenu {
                    Button("ここにブックマークを追加…") { add(path) }
                    Button("子フォルダに追加…") { add(path + " / ") }
                }
        } else if let link = row.link {
            let selected = browser.tab?.bookmarkID == link.id
            Button {
                browser.selectBookmark(link)
            } label: {
                HStack(spacing: 9) {
                    BookmarkIcon(data: link.icon, fallback: selected ? "bookmark.fill" : "bookmark").font(
                        .system(size: 12)
                    )
                    .foregroundStyle(space.palette.accent)
                    Text(link.label).lineLimit(1)
                    Spacer(minLength: 0)
                }.font(.system(size: 13)).padding(.horizontal, 11).frame(height: 31).contentShape(Rectangle())
            }.buttonStyle(.plain).help(link.label + "\n" + link.address)
                .accessibilityValue(selected ? "選択中" : "")
                .background(.white.opacity(selected ? 0.18 : 0), in: RoundedRectangle(cornerRadius: 8))
                .contextMenu {
                    Button("新しいタブで開く") { if let url = Address.web(link.address) { browser.open(url) } }
                    if let page = space.tabs.first(where: { $0.bookmarkID == link.id }) {
                        Button("ページを閉じる") { browser.close(page.id) }
                    }
                    Button("ブックマークを編集…") { browser.panel = .bookmarkEditor(link) }
                    Button("このスペースにピン留め") { _ = browser.pinURL(link.address, name: link.title) }
                    Button("URL をコピー") { browser.copyAddress(link.address) }
                }
        }
    }
}

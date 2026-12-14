import SwiftUI

struct ImportPanel: View {
    @ObservedObject var browser: Browser
    @State private var source = ImportSource.arc
    @State private var groups = [ImportGroup]()
    @State private var selected = Set<UUID>()
    @State private var bookmarks = true
    @State private var pins = true
    @State private var regular = true
    @State private var current = false
    @State private var error = ""
    @State private var loading = false

    var body: some View {
        let plan = browser.session.importPlan(
            groups.filter { selected.contains($0.id) }, pins: pins, regular: regular, currentSpace: current,
            bookmarks: bookmarks)
        let total = plan.reduce(0) { $0 + $1.count }
        VStack(alignment: .leading, spacing: 14) {
            Label("ブラウザから取り込む", systemImage: "square.and.arrow.down").font(.title2.bold())
            Picker("移行元", selection: $source) {
                ForEach(ImportSource.allCases, id: \.self) { Text($0.rawValue) }
            }.labelsHidden().pickerStyle(.segmented).disabled(loading)
                .onChange(of: source) {
                    groups = []
                    selected = []
                    error = ""
                }
            HStack {
                if source == .file {
                    Button("ファイルを選択…") { choose() }
                    Text("ブックマーク HTML・Bookmarks・StorableSidebar.json").font(.caption)
                } else {
                    Button(groups.isEmpty ? "この Mac から読み込む" : "再読み込み") { load(source.directory) }
                    Button("フォルダを選択…") { choose() }
                    if loading { ProgressView().controlSize(.small) }
                }
            }.disabled(loading)
            if groups.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "folder.badge.plus").font(.system(size: 32)).foregroundStyle(.secondary)
                    Text(loading ? "読み込み中…" : hint).multilineTextAlignment(.center).foregroundStyle(.secondary)
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                HStack {
                    Button("すべて選択") { selected = Set(groups.map(\.id)) }.disabled(current)
                    Button("選択を解除") { selected = [] }
                    Spacer()
                    Toggle("ブックマーク", isOn: $bookmarks)
                    Toggle("ピン", isOn: $pins)
                    Toggle("通常タブ", isOn: $regular)
                }
                List(groups) { group in
                    let subset = group.filtered(
                        pins: pins, regular: regular, excluding: current ? browser.space.tabs : [])
                    let links =
                        bookmarks
                        ? group.filteredBookmarks(excluding: current ? browser.space.savedLinks : []) : []
                    DisclosureGroup {
                        ForEach(links) { link in
                            HStack {
                                Label(link.label, systemImage: "bookmark").lineLimit(1).help(link.address)
                                Spacer()
                                Text(link.folder ?? URL(string: link.address)?.host ?? "").font(.caption)
                                    .foregroundStyle(.secondary).lineLimit(1)
                            }
                        }
                        ForEach(subset) { tab in
                            HStack {
                                Label(tab.label, systemImage: tab.pinned ? "pin" : "square.on.square").lineLimit(1)
                                    .help(tab.address)
                                Spacer()
                                Text(tab.host).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            }
                        }
                    } label: {
                        HStack {
                            Toggle(
                                isOn: Binding(
                                    get: { selected.contains(group.id) },
                                    set: { value in
                                        if value {
                                            if current { selected = [] }
                                            selected.insert(group.id)
                                        } else {
                                            selected.remove(group.id)
                                        }
                                    })
                            ) { Text(group.name).lineLimit(1) }
                            Spacer()
                            Text("\(subset.count + links.count) 件").foregroundStyle(.secondary)
                        }
                    }
                    if !group.warnings.isEmpty {
                        Text(group.warnings.joined(separator: "、")).font(.caption).foregroundStyle(.orange)
                    }
                }.listStyle(.inset).border(.quaternary)
                Picker("取り込み先", selection: $current) {
                    Text("それぞれ新しいスペースに追加").tag(false)
                    Text("現在の「\(browser.space.name)」に追加（移行元は 1 件）").tag(true)
                }.onChange(of: current) { if current && selected.count > 1 { selected = [] } }
            }
            if !error.isEmpty { Text(error).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true) }
            Text("Web ページの URL と名前をコピーします。ブックマークとタブは別々に重複を省きます。\nCookie・ログイン状態・パスワード・拡張機能は移しません。").font(.caption)
                .foregroundStyle(.secondary)
            Divider()
            HStack {
                Text("合計 \(total) 件").monospacedDigit()
                Spacer()
                Button("キャンセル") { browser.panel = nil }.keyboardShortcut(.cancelAction)
                Button("取り込む") {
                    if !browser.applyImport(plan, currentSpace: current) { error = "保存できませんでした。空き容量を確認してください。" }
                }.keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent).disabled(
                    total == 0 || loading || browser.busy)
            }
        }.padding(24).frame(width: 560, height: 490)
    }

    private var hint: String {
        switch source {
        case .arc: return "フォルダ内のピンはブックマークに、それ以外のピンは固定欄に追加します。"
        case .aside, .chrome: return "プロファイル別にブックマークと最後に保存されたタブを表示します。\n読み込めない場合は「ファイル」でブックマーク HTML を選べます。"
        case .file: return "書き出したブックマークやサイドバーを選んでください。"
        }
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = source == .file
        panel.canChooseDirectories = source != .file
        if source != .file {
            panel.directoryURL = source.directory
            panel.message =
                source == .arc
                ? "StorableSidebar.json のある Arc フォルダを選択" : "ブラウザのデータフォルダ、または Default や Profile 1 などを選択"
        }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        load(url)
    }

    private func load(_ url: URL) {
        let origin = source
        loading = true
        groups = []
        selected = []
        error = ""
        Task {
            defer { loading = false }
            do {
                let result = try await Task.detached(priority: .userInitiated) {
                    try BrowserImport.load(origin, from: url)
                }.value
                groups = result
                if result.count == 1, let first = result.first { selected.insert(first.id) }
                if result.allSatisfy({ $0.count == 0 }) {
                    error = "取り込める Web ページがありません。別のフォルダか書き出した HTML を試してください。"
                }
            } catch { self.error = "読み込めませんでした。選択した場所、形式、アクセス権を確認してください。" }
        }
    }
}

import SwiftUI

struct SpacePanel: View {
    @ObservedObject var browser: Browser
    let new: Bool
    @State private var name: String
    @State private var palette: Palette
    @State private var hours: Int
    @State private var github: Bool
    @State private var repo: String
    @State private var search: SearchProvider

    init(browser: Browser, new: Bool) {
        self.browser = browser
        self.new = new
        let space = browser.space
        _name = State(initialValue: new ? "" : space.name)
        _palette = State(
            initialValue: new
                ? Palette.allCases[browser.session.spaces.count % Palette.allCases.count] : space.palette)
        _hours = State(initialValue: new ? 24 : space.hours)
        _github = State(initialValue: !new && space.github)
        _repo = State(initialValue: new ? "" : space.repository)
        _search = State(initialValue: new ? .google : (space.search ?? .google))
    }

    var clean: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }
    var target: String { repo.trimmingCharacters(in: .whitespacesAndNewlines) }
    var valid: Bool { !github || (try? GitHub.scope(target)) != nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 17) {
            Text(new ? "スペースを追加" : "スペースの設定").font(.title2.bold())
            TextField("スペース名", text: $name).textFieldStyle(.roundedBorder)
            HStack(spacing: 10) {
                ForEach(Palette.allCases, id: \.self) { theme in
                    Button {
                        palette = theme
                    } label: {
                        VStack(spacing: 6) {
                            Landscape(palette: theme).frame(height: 62)
                                .clipShape(RoundedRectangle(cornerRadius: 9))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 9).strokeBorder(
                                        palette == theme ? .accentColor : Color.clear, lineWidth: 3))
                            Text(theme.name).font(.caption)
                        }
                    }.buttonStyle(.plain)
                }
            }
            Divider()
            Picker("検索エンジン", selection: $search) {
                ForEach(SearchProvider.allCases, id: \.self) { provider in
                    Text(provider.rawValue).tag(provider)
                }
            }
            Picker("タブの自動アーカイブ", selection: $hours) {
                ForEach([12, 24, 48, 168, 720, 0], id: \.self) { h in
                    Text(h == 0 ? "しない" : h >= 168 ? "\(h/24) 日後" : "\(h) 時間後").tag(h)
                }
            }
            Text("最後に見てからの時間で整理します。表示中、ピン留め中、再生を検知したタブは残ります。")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Divider()
            Toggle("GitHub の PR を表示", isOn: $github)
            if github {
                TextField("組織名 または owner/repo（空欄ですべて）", text: $repo).textFieldStyle(.roundedBorder)
                Text(
                    valid
                        ? "この Mac の gh アカウントで読み取ります。サイトへのログイン状態はスペースごとに独立しています。" : "組織名 または owner/repo を入力してください。"
                )
                .font(.callout).foregroundStyle(valid ? Color.secondary : Color.red).fixedSize(
                    horizontal: false, vertical: true)
            }
            HStack {
                Spacer()
                Button("キャンセル") { browser.panel = nil }.keyboardShortcut(.cancelAction)
                Button(new ? "追加" : "保存") {
                    browser.saveSpace(
                        name: clean, palette: palette, hours: hours, github: github, repo: target, new: new,
                        search: search)
                }.keyboardShortcut(.defaultAction).disabled(clean.isEmpty || clean.count > 40 || !valid)
            }
        }.padding(25).frame(width: 455)
    }
}

struct ArchivePanel: View {
    @ObservedObject var browser: Browser
    @State private var filter = ""
    @State private var confirmClear = false
    var entries: [Archived] {
        browser.space.archive.filter {
            filter.isEmpty || $0.tab.label.localizedCaseInsensitiveContains(filter)
                || $0.tab.address.localizedCaseInsensitiveContains(filter)
        }
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("アーカイブ").font(.title2.bold())
                Text(browser.space.name).foregroundStyle(.secondary).lineLimit(1)
                Spacer()
                Button("完了") { browser.panel = nil }.keyboardShortcut(.cancelAction)
            }
            TextField("タイトルまたは URL を検索", text: $filter).textFieldStyle(.roundedBorder)
            if entries.isEmpty {
                ContentUnavailableView(filter.isEmpty ? "アーカイブは空です" : "一致するタブがありません", systemImage: "archivebox")
            } else {
                ScrollView {
                    LazyVStack(spacing: 9) {
                        ForEach(entries) { item in
                            HStack {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(item.tab.label).lineLimit(1).fontWeight(.medium)
                                    Text(item.tab.host).lineLimit(1).foregroundStyle(.secondary)
                                    HStack(spacing: 6) {
                                        Text(item.automatic ? "自動" : "手動")
                                        Text(item.time, style: .relative)
                                        Text("前")
                                    }.font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                Button("復元") { browser.restore(item.id) }
                                IconButton("trash", "アーカイブから削除") { browser.forget(item.id) }
                            }.padding(.horizontal, 3).help(item.tab.address)
                            Divider()
                        }
                    }
                }
            }
            HStack {
                Text("各スペースで直近 500 件を保存します。").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("すべて削除…") { confirmClear = true }.disabled(browser.space.archive.isEmpty)
            }.alert("このスペースのアーカイブをすべて削除しますか？", isPresented: $confirmClear) {
                Button("キャンセル", role: .cancel) {}
                Button("すべて削除", role: .destructive) { browser.forget(nil) }
            } message: {
                Text("削除したタブはアーカイブから復元できなくなります。")
            }
        }.padding(24).frame(width: 530, height: 490)
    }
}

struct FolderPanel: View {
    @ObservedObject var browser: Browser
    let id: UUID
    @State private var name = ""
    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            Text("フォルダにピン留め").font(.headline)
            TextField("フォルダ名", text: $name).textFieldStyle(.roundedBorder)
            HStack {
                Spacer()
                Button("キャンセル") { browser.panel = nil }.keyboardShortcut(.cancelAction)
                Button("追加") {
                    browser.assign(id, pinned: true, folder: name.trimmingCharacters(in: .whitespacesAndNewlines))
                    browser.panel = nil
                }.keyboardShortcut(.defaultAction).disabled(
                    name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }.padding(22).frame(width: 330)
    }
}

private struct DefaultBrowserRow: View {
    @ObservedObject var model: DefaultBrowser
    let request: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 10) {
                Image(systemName: "globe").font(.title2).foregroundStyle(.tint)
                VStack(alignment: .leading, spacing: 3) {
                    Text("デフォルトブラウザ").font(.headline)
                    Text(model.currentName).font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                if model.phase == .requesting {
                    ProgressView().controlSize(.small)
                    Text("確認中…").foregroundStyle(.secondary)
                } else if model.isDefault {
                    Label("設定済み", systemImage: "checkmark.circle.fill").foregroundStyle(.tint)
                } else {
                    Button("デフォルトブラウザに設定", action: request)
                }
            }
            if model.phase == .unconfirmed {
                Text("変更を確認できませんでした。「システム設定」→「デスクトップとDock」→「デフォルトのWebブラウザ」を確認してください。")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            } else if model.phase == .cancelled {
                Text("変更をキャンセルしました。").font(.callout).foregroundStyle(.secondary)
            }
        }.onAppear { model.refresh() }
    }
}

struct AboutPanel: View {
    @ObservedObject var browser: Browser
    private var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "—"
    }
    private var status: String {
        if browser.checking { return "公式の配布一覧を確認中…" }
        if browser.updateError { return "更新を確認できません。通信状態をご確認ください。" }
        if let available = browser.available { return "Chromium \(available.chromium) を利用できます。" }
        if let date = browser.checkedAt {
            return "前回の確認時点で最新の安定版です（\(date.formatted(date: .abbreviated, time: .shortened))）"
        }
        return "まだ更新を確認していません。"
    }
    var body: some View {
        VStack(spacing: 14) {
            Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 72, height: 72)
            Text("Nagi").font(.title.bold())
            Text("バージョン \(version) ・ Chromium \(Engine.current?.chromium ?? "—")")
                .foregroundStyle(.secondary).textSelection(.enabled)
            Divider()
            DefaultBrowserRow(model: browser.defaultBrowser, request: browser.makeDefaultBrowser)
            Divider()
            VStack(alignment: .leading, spacing: 10) {
                Text(status).font(.callout).fixedSize(horizontal: false, vertical: true)
                Toggle("1 日に 1 回、CEF の安定版を確認", isOn: $browser.automaticCheck)
                Text("更新の適用は手動です。ソースに含まれる update-engine.sh で新版をビルドできます。")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                HStack {
                    Button("今すぐ確認") { browser.checkEngine(manual: true) }.disabled(browser.checking)
                    Button("CEF 公式サイト") { browser.manage("https://cef-builds.spotifycdn.com/index.html") }
                    Spacer()
                    Button("ライセンス") {
                        if let url = Bundle.main.url(forResource: "LICENSE", withExtension: "txt") {
                            NSWorkspace.shared.activateFileViewerSelecting([url])
                        }
                    }.buttonStyle(.link)
                }
            }
            Divider()
            Button("閉じる") { browser.panel = nil }.keyboardShortcut(.defaultAction)
        }.padding(25).frame(width: 436)
    }
}

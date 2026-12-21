import SwiftUI

struct ExtensionsPanel: View {
    @ObservedObject var browser: Browser
    static let store =
        "https://chromewebstore.google.com/detail/1password-%E2%80%93-password-manager/aeblfdkhhhdcdjpifhhbdiojplfjncoa"
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Label("拡張機能", systemImage: "puzzlepiece.extension").font(.title2.bold())
                Spacer()
                Label(browser.space.name, systemImage: browser.space.palette.symbol).lineLimit(1).foregroundStyle(
                    .secondary)
            }
            Text("このスペースと同じプロファイルの Chromium ウインドウで管理します。別のスペースには追加されません。")
                .fixedSize(horizontal: false, vertical: true)
            GroupBox {
                VStack(alignment: .leading, spacing: 10) {
                    Label("1Password", systemImage: "key.fill").font(.headline)
                    Text("公式ストアで「Chrome に追加」を選び、表示される権限を確認してください。Chrome への切り替え案内が出た場合は閉じて進めます。")
                    Button("1Password のストアページを開く") { browser.manage(Self.store) }
                    Divider()
                    Text("Mac アプリとの接続は任意です。署名済みの Nagi を「アプリケーション」に置き、1Password の「設定」→「ブラウザ」から、信頼できる場合に限り追加してください。")
                    Text("接続すると、ロック解除中は保管庫の情報にアクセスできます。Nagi は 1Password の標準対応ブラウザではありません。")
                        .font(.callout).foregroundStyle(.secondary)
                    Button("公式の接続ガイドを読む") {
                        browser.manage("https://support.1password.com/additional-browsers/")
                    }.buttonStyle(.link)
                }.fixedSize(horizontal: false, vertical: true).padding(10)
            }
            HStack {
                Button("インストール済み") { browser.manage("chrome://extensions/") }
                Button("ウェブストア") { browser.manage("https://chromewebstore.google.com/") }
                Spacer()
                Button("完了") { browser.panel = nil }.keyboardShortcut(.cancelAction)
            }
        }.padding(24).frame(width: 494)
    }
}

struct DownloadsPanel: View {
    @ObservedObject var browser: Browser
    @ObservedObject var downloadStore: DownloadStore
    private func size(_ n: Int64) -> String { ByteCountFormatter.string(fromByteCount: n, countStyle: .file) }

    private func details(_ record: Download.Progress) -> String {
        switch record.state {
        case .done: return "完了 ・ " + size(record.received)
        case .running:
            return record.total > 0 ? size(record.received) + " / " + size(record.total) : size(record.received)
        case .canceled: return "キャンセル済み"
        case .failed: return "中断されました"
        }
    }

    var body: some View {
        let rows = downloadStore.downloads(in: browser.space.id)
        VStack(alignment: .leading, spacing: 15) {
            HStack {
                Text("ダウンロード").font(.title2.bold())
                Text(browser.space.name).lineLimit(1).foregroundStyle(.secondary)
                Spacer()
                Button("完了") { browser.panel = nil }.keyboardShortcut(.cancelAction)
            }
            if rows.isEmpty {
                ContentUnavailableView("今回のダウンロードはありません", systemImage: "arrow.down.circle")
            } else {
                ScrollView {
                    LazyVStack(spacing: 10) {
                        ForEach(rows) { row in
                            HStack(spacing: 12) {
                                Image(systemName: row.active ? "arrow.down.circle" : "doc").font(.title2)
                                    .foregroundStyle(.secondary)
                                VStack(alignment: .leading, spacing: 5) {
                                    Text(row.name).lineLimit(1).truncationMode(.middle).fontWeight(.medium)
                                    if row.active {
                                        let value = row.progress
                                        ProgressView(
                                            value: value.total > 0
                                                ? min(1, Double(value.received) / Double(value.total)) : nil
                                        )
                                        .progressViewStyle(.linear)
                                    }
                                    Text(details(row.progress)).font(.caption).foregroundStyle(.secondary)
                                }.frame(maxWidth: .infinity, alignment: .leading)
                                if row.active {
                                    Button("キャンセル") { browser.cancel(row) }
                                } else if row.progress.state == .done {
                                    Button("Finder に表示") {
                                        NSWorkspace.shared.activateFileViewerSelecting([
                                            URL(fileURLWithPath: row.progress.path)
                                        ])
                                    }
                                }
                            }.padding(.horizontal, 4)
                            Divider()
                        }
                    }
                }
            }
            HStack {
                Button("Chromium の履歴を表示") { browser.manage("chrome://downloads/") }
                Spacer()
                Button("終了した項目を隠す") { browser.clearDownloads() }.disabled(!rows.contains { !$0.active })
            }
        }.padding(24).frame(width: 520, height: 388)
    }
}

struct RenamePanel: View {
    @ObservedObject var browser: Browser
    let id: UUID
    @State private var name = ""
    var body: some View {
        let item = browser.space.tabs.first { $0.id == id }
        VStack(alignment: .leading, spacing: 13) {
            Text("タブの名前を変更").font(.headline)
            TextField(item?.pin?.title ?? item?.title ?? "", text: $name).textFieldStyle(.roundedBorder)
            Text("空欄にするとページのタイトルを使います。").font(.caption).foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("キャンセル") { browser.panel = nil }.keyboardShortcut(.cancelAction)
                Button("保存") { browser.rename(id, to: name.trimmingCharacters(in: .whitespacesAndNewlines)) }
                    .keyboardShortcut(.defaultAction).disabled(name.count > 100)
            }
        }.padding(22).frame(width: 360).onAppear { name = item?.nickname ?? "" }
    }
}

struct SpacesPanel: View {
    @ObservedObject var browser: Browser
    @State private var confirm = false
    @State private var confirmImport = false
    @State private var removing: Space?

    private func removeButton(_ item: Space) -> some View {
        let enabled = browser.session.canRemoveSpace(item.id)
        return IconButton("trash", enabled ? "「\(item.name)」を削除…" : "最後のスペースは削除できません") {
            removing = item
        }
        .disabled(!enabled || browser.busy)
    }
    var body: some View {
        let spaces = browser.session.spaces
        let stored = browser.session.stored ?? []
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("スペースの管理").font(.title2.bold())
                Button("ブラウザから取り込む…") { browser.panel = .browserImport }
                Spacer()
                Button("完了") { browser.panel = nil }.keyboardShortcut(.cancelAction)
            }
            Text("タブや拡張機能、Cookie はスペースごとに分かれています。").foregroundStyle(.secondary)
            ScrollView {
                VStack(alignment: .leading, spacing: 5) {
                    ForEach(Array(spaces.enumerated()), id: \.element.id) { i, item in
                        HStack(spacing: 8) {
                            Button {
                                browser.panel = nil
                                browser.switchSpace(i)
                            } label: {
                                Label(item.name, systemImage: item.palette.symbol)
                                    .lineLimit(1)
                                    .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                            }.buttonStyle(.plain)
                            if item.id == browser.space.id {
                                Text("表示中").font(.caption).foregroundStyle(.secondary)
                            }
                            Text("\(item.tabs.count) タブ").foregroundStyle(.secondary)
                            IconButton("chevron.up", "前に移動") { browser.reorder(item.id, by: -1) }.disabled(i == 0)
                            IconButton("chevron.down", "後ろに移動") { browser.reorder(item.id, by: 1) }.disabled(
                                i == spaces.count - 1)
                            removeButton(item)
                        }.padding(8).background(
                            .primary.opacity(item.id == browser.space.id ? 0.08 : 0.035),
                            in: RoundedRectangle(cornerRadius: 9))
                    }
                    if !stored.isEmpty {
                        Text("しまったスペース").font(.headline).padding(.top, 12)
                        ForEach(stored) { item in
                            HStack {
                                Label(item.name, systemImage: item.palette.symbol).lineLimit(1)
                                Spacer()
                                Text("\(item.tabs.count) タブ").foregroundStyle(.secondary)
                                Button("戻す") { browser.unshelve(item.id) }
                                removeButton(item)
                            }.padding(8)
                        }
                    }
                }
            }
            Divider()
            HStack {
                Button("表示中のスペースをしまう…") { confirm = true }.disabled(spaces.count < 2)
                    .alert("「\(browser.space.name)」をしまいますか？", isPresented: $confirm) {
                        Button("キャンセル", role: .cancel) {}
                        Button("しまう") { browser.shelve() }
                    } message: {
                        Text("タブの URL とプロファイルを残して閉じます。編集中の内容は先に保存してください。")
                    }
                Spacer()
                if browser.canImport {
                    Button("試作版から取り込む…") { confirmImport = true }
                        .alert("試作版のタブを取り込みますか？", isPresented: $confirmImport) {
                            Button("キャンセル", role: .cancel) {}
                            Button("取り込む") { browser.importTabs() }
                        } message: {
                            Text("試作版のスペース・タブ・アーカイブを追加します。既存のデータを変更せず、Cookie やログイン状態は引き継ぎません。")
                        }
                }
            }
        }.padding(24).frame(width: 510, height: 440)
            .alert(
                "「\(removing?.name ?? "")」を削除しますか？",
                isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
                presenting: removing
            ) { item in
                Button("キャンセル", role: .cancel) {}
                Button("削除", role: .destructive) { browser.removeSpace(item.id) }
            } message: { item in
                let count = item.tabs.filter(\.regular).count
                let pins = item.tabs.filter(\.pinned).count
                Text(
                    "通常タブ \(count) 件、ピン \(pins) 件、ブックマーク \(item.savedLinks.count) 件、アーカイブ \(item.archive.count) 件と、Cookie・ログイン状態・拡張機能を含む専用プロファイルをまとめてゴミ箱へ移します。使用中のデータは Nagi 終了時に移します。\n\nあとで戻す場合は「しまう」を使ってください。"
                )
            }
    }
}

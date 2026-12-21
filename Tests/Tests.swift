import CoreGraphics
import Foundation

@main
struct Checks {
    @MainActor static func main() async throws {
        var checks = 0
        func check(_ condition: Bool, _ message: String) {
            guard condition else { fatalError("失敗 " + message) }
            checks += 1
        }
        await checkDefaultBrowser(check)
        try await checkUpdater(check)
        try checkFavicons(check)
        try checkSpaceRemoval(check)
        checkSidebarReveal(check)
        try checkMemoryOptimizations(check)
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let day = now.addingTimeInterval(-86400)
        func tab(_ n: Int, _ time: Date = Date(), pin: Bool = false) -> Tab {
            Tab(address: "https://example.org/\(n)", title: "ページ \(n)", pinned: pin, viewed: time)
        }

        var state = Session()
        let old = tab(1, day)
        let recent = tab(2, day.addingTimeInterval(1))
        let pinned = tab(3, day, pin: true)
        let current = tab(4, day)
        let playing = tab(5, day)
        let other = tab(6, day)
        state.current.tabs = [old, recent, pinned, current, playing]
        state.current.selected = current.id
        state.spaces[1].tabs = [other]
        state.spaces[1].selected = other.id

        let removed = state.sweep(now: now, playing: [playing.id])
        check(removed == [old.id, other.id], "24 時間の境界と非表示スペース")
        check(state.active == current, "表示中のタブを保護")
        check(state.current.tabs == [recent, pinned, current, playing], "再生中とピン留めを保護")
        check(state.current.archive.first?.automatic == true, "自動アーカイブの記録")
        check(state.spaces[1].selected == nil, "非表示スペースの選択状態")
        state.current.restore(old.id, now: now)
        check(state.active?.viewed == now, "復元で期限をリセット")
        check(state.current.archive.isEmpty, "復元後の重複を防ぐ")
        state.current.close(old.id, automatic: false, now: now)
        check(state.current.archive.first?.automatic == false, "手動で閉じた履歴")
        check(state.active?.id == current.id, "直前のタブを再選択")
        state.switchTo(1, now: now.addingTimeInterval(120))
        check(state.current.name == "Personal", "スペース移動")
        check(state.spaces[0].active?.viewed == now.addingTimeInterval(120), "退出時を最終閲覧とする")
        state.switchTo(0, now: now.addingTimeInterval(240))
        check(state.active?.id == current.id, "スペース選択を復元")
        state.current.hours = 0
        check(state.sweep(now: now.addingTimeInterval(1_000_000), playing: []).isEmpty, "無期限")
        state.current.hours = 48
        check(state.current.expired(now: now, protected: []).isEmpty, "48 時間設定")
        state.current.hours = 24
        check(
            state.sweep(now: now.addingTimeInterval(1_000_000), playing: [], startup: true).count == 3, "再起動時の整理")
        check(state.current.tabs == [pinned], "再起動後のピン")
        var space = Space(name: "開発", palette: .pine)
        let pr = Tab(address: "https://github.com/example/code/pull/100/files#diff-1")
        space.open(pr, now: now)
        check(space.matches("https://github.com/example/code/pull/100") == pr.id, "PR の配下のページへ戻る")
        check(space.matches("https://github.com/example/code/pull/10") == nil, "似た番号の PR を区別する")
        check(space.matches("https://example.org/example/code/pull/100") == nil, "ホストを区別する")
        for i in 0...510 {
            let temp = tab(i, now)
            space.open(temp, now: now)
            space.close(temp.id, automatic: false, now: now)
        }
        check(space.archive.count == 500 && space.archive.first?.tab.title == "ページ 510", "履歴の上限")
        check(Address.resolve("localhost:3000/path")?.absoluteString == "http://localhost:3000/path", "ローカル開発")
        check(Address.resolve("127.0.0.1:3010")?.port == 3010, "ポート")
        check(Address.resolve(" github.com/a/b ")?.scheme == "https", "HTTPS を既定にする")
        check(
            Address.resolve("https://example.org/a%20b")?.absoluteString == "https://example.org/a%20b", "URL の保持")
        check(Address.resolve("C++ テスト")?.absoluteString.contains("C%2B%2B") == true, "検索語をエンコード")
        for invalid in [
            "", "javascript:alert(1)", "file:///tmp/a", "data:text/html,hi", "https://user:password@example.org",
        ] {
            check(Address.resolve(invalid) == nil, "危険な入力を URL や検索語にしない")
        }
        check(try GitHub.scope("example") == " org:example", "組織フィルタ")
        check(try GitHub.scope("repo/foo-bar") == " repo:repo/foo-bar", "リポジトリフィルタ")
        check((try? GitHub.scope("example is:closed")) == nil, "検索条件の混入を防ぐ")
        var sortable = Space(name: "整列", palette: .dusk)
        let folder = Tab(address: "https://example.org/folder", pinned: true, folder: "開発")
        sortable.tabs = [pinned, folder, recent]
        check(sortable.drop(recent.id, on: folder.id, now: now), "フォルダへのドロップ")
        check(sortable.tabs[1].folder == "開発" && sortable.tabs[1].pinned, "移動先の設定を継承")
        check(!sortable.drop(other.id, on: folder.id, now: now), "別スペースからのドロップを拒否")
        check(!sortable.drop(recent.id, on: recent.id, now: now), "同じタブへのドロップを無視")
        check(Tab(address: "http://localhost:3000/").host == "localhost:3000", "ポート番号をアドレスバーに表示")
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = SessionStore(directory: dir)
        try store.prepare()
        check(try store.read().current.name == "Work", "初回起動")
        try Data("broken".utf8).write(to: store.file)
        check((try? store.read()) == nil, "読み取れないファイルを新規起動として扱わない")
        check(try Data(contentsOf: store.file) == Data("broken".utf8), "読み取り失敗時のデータを保持")
        try store.write(state)
        let saved = try store.read()
        check(saved.current.tabs == state.current.tabs, "起動時の復元")
        check(saved.current.archive.map(\.id) == state.current.archive.map(\.id), "アーカイブを保存")
        state.index = 100
        try store.write(state)
        check((try? store.read()) == nil, "不正なスペース選択を拒否")
        state.index = 0
        state.spaces[1].tabs = [pinned]
        check((try? state.validate()) == nil, "別スペースとの識別子重複を拒否")
        var sequence = CloseSequence()
        let w = UUID()
        let p = UUID()
        sequence.begin(old.id, in: w)
        sequence.begin(current.id, in: w)
        sequence.begin(recent.id, in: p)
        check(sequence.requestUndo(in: w), "終了中の最新のタブを復元対象にする")
        check(!sequence.finish(old.id), "先に閉じたタブには復元を適用しない")
        check(!sequence.finish(recent.id), "別のスペースの終了処理は独立")
        check(sequence.finish(current.id), "非同期の終了完了後に対象を復元")
        check(!sequence.finish(current.id), "終了の二重通知に対応")
        check(!sequence.requestUndo(in: w), "待機中でなければ通常のアーカイブへ")
        sequence.begin(playing.id, in: p)
        sequence.begin(playing.id, in: p)
        check(!sequence.requestUndo(in: w), "他のスペースのタブを戻さない")
        check(sequence.requestUndo(in: p) && !sequence.requestUndo(in: p), "同じタブへの二重要求を防ぐ")

        var spaces = Session()
        let workID = spaces.current.id
        spaces.current.open(old, now: now)
        spaces.reorder(workID, by: 1)
        check(spaces.index == 1 && spaces.active?.id == old.id && spaces.active?.viewed == now, "並べ替え後も選択を維持")
        spaces.reorder(workID, by: 1)
        check(spaces.current.id == workID, "末尾から先への移動を無視")
        spaces.shelve(now: now)
        check(spaces.stored?.first?.id == workID && spaces.spaces.count == 1, "スペースを退避")
        spaces.shelve(now: now)
        check(spaces.spaces.count == 1, "最後のスペースをしまわない")
        check(spaces.sweep(now: now.addingTimeInterval(200000), playing: []).isEmpty, "退避中のタブを整理しない")
        spaces.unshelve(workID, now: now.addingTimeInterval(200000))
        check(spaces.current.id == workID && spaces.active?.id == old.id, "復元時のプロファイルとタブの識別子")
        check(spaces.active?.viewed == now.addingTimeInterval(200000), "退避したタブの期限を更新")
        try spaces.validate()
        var invalid = spaces
        invalid.stored = [spaces.current]
        check((try? invalid.validate()) == nil, "退避中を含むスペースの重複を拒否")
        invalid = spaces
        invalid.current.hours = -100
        check((try? invalid.validate()) == nil, "想定外のアーカイブ期間を拒否")
        invalid = spaces
        invalid.current.tabs[0].folder = "不整合"
        check((try? invalid.validate()) == nil, "未ピン留めのフォルダ登録を拒否")

        let blank = Tab(address: "about:blank")
        spaces.current.open(blank, now: now)
        try spaces.validate()
        spaces.current.close(blank.id, automatic: false, now: now)
        check(spaces.current.archive.isEmpty && spaces.active?.id == old.id, "空白のポップアップを履歴に残さない")
        spaces.current.open(other, now: now)
        spaces.current.close(other.id, automatic: false, now: now, remember: false)
        check(spaces.current.archive.isEmpty, "作成中止のポップアップを履歴に残さない")
        spaces.current.open(folder, now: now)
        spaces.current.close(folder.id, automatic: false, now: now)
        check(
            spaces.current.tabs.last?.id == folder.id && spaces.current.tabs.last?.isClosed == true,
            "閉じてもフォルダのピンを維持")
        check(spaces.current.archive.isEmpty, "固定先でページを閉じてもピンを重複登録しない")
        // 1.0 では閉じたピンがアーカイブに入っていた。
        var archivedPin = folder
        archivedPin.id = UUID()
        spaces.current.archive = [Archived(tab: archivedPin, time: now, automatic: false)]
        spaces.current.tabs[0].nickname = "作業用"
        spaces.current.search = .duck
        var destination = Session()
        let originalIDs = destination.spaces.map(\.id)
        try destination.importTabs(spaces, now: now)
        check(destination.spaces.count == 4, "試作版を追加で取り込む")
        check(Array(destination.spaces.prefix(2)).map(\.id) == originalIDs, "既存スペースを維持")
        check(destination.current.id != workID && destination.active?.id != old.id, "移行先で識別子を発行")
        check(destination.active?.address == old.address && destination.active?.label == "作業用", "URL と名前を引き継ぐ")
        check(
            destination.current.archive.first?.tab.id != archivedPin.id
                && destination.current.archive.first?.tab.folder == "開発", "移行したフォルダ")
        try destination.importTabs(spaces, now: now)
        check(destination.spaces.count == 4, "試作版の二重取り込みを防ぐ")
        try destination.validate()
        try store.write(destination, backup: true)
        try store.write(spaces)
        check(try store.read().current.search == .duck, "検索エンジンを保存")
        check(try store.decode(store.previous).current.id == destination.current.id, "復元用のコピーを独立して保持")
        let attrs = try FileManager.default.attributesOfItem(atPath: store.file.path)
        check((attrs[.posixPermissions] as? NSNumber)?.intValue == 0o600, "セッションを所有者だけに制限")
        try Data("damaged".utf8).write(to: store.file)
        try store.keepDamagedFile()
        let copies = try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.hasPrefix("Session.damaged-") }
        check(copies.count == 1, "壊れた保存ファイルを保護")
        check(try Data(contentsOf: copies[0]) == Data("damaged".utf8), "壊れた保存ファイルの内容を維持")
        try FileManager.default.removeItem(at: store.file)
        check(try store.read().spaces.count == 4, "元ファイル欠落時にコピーから再開")
        let oldJSON = Data(
            #"{"spaces":[{"id":"5992850A-7429-4D26-A299-B8AC38B18F68","name":"旧版","palette":0,"hours":24,"github":false,"repository":"","tabs":[],"archive":[]}],"index":0}"#
                .utf8)
        try oldJSON.write(to: store.file)
        check(try store.read().current.name == "旧版", "旧形式のセッションを読み込める")
        check(Address.resolve("海と山", using: .duck)?.host == "duckduckgo.com", "DuckDuckGo")
        check(Address.resolve("海と山", using: .bing)?.host == "www.bing.com", "Bing")
        check(Address.resolve("[::1]:3000")?.scheme == "http", "IPv6 ループバック")
        check(Address.resolve("localhost.example.org:443")?.scheme == "https", "公開ホストの HTTPS を維持")
        check(Address.resolve("127.example.org")?.scheme == "https", "127 で始まる公開ドメイン")
        check(Address.resolve("example.org:8080")?.port == 8080, "明示ポート")
        check(Address.resolve("例え.テスト/検索")?.scheme == "https", "国際化ドメイン")
        for text in [
            "https://example.org:70000", "https://example.org\\@other.test", "file:/etc/passwd", "about:blank",
            "chrome://settings", "https://user@example.org", "https://127.0.0.1/a\nb",
        ] {
            check(Address.resolve(text) == nil, "不正な入力を外部に送らない")
        }
        for filter in ["org/repo\n", "org/foo?bar", "org/..", "org/repo/sub", "org name"] {
            check((try? GitHub.scope(filter)) == nil, "GitHub の条件を制限")
        }
        let pull = Pull(
            number: 12, title: "変更", url: "https://github.com/example/code/pull/12", isDraft: false,
            reviewDecision: "CHANGES_REQUESTED", repo: "example/code", ci: "FAILURE")
        check(pull.review == "修正依頼" && pull.status.1 == "チェック失敗", "CI とレビュー結果を独立表示")
        check(!GitHub.query.contains("mutation"), "GitHub の取得は読み取りのみ")

        // 固定したページと閲覧中のページを分け、以前の保存データも保持する。
        var pinSpace = Space(name: "よく使うページ", palette: .pine)
        let firstPin = tab(40, day)
        let secondPin = tab(41, day)
        let sampleIcon = Data([10, 20, 30])
        pinSpace.open(firstPin, now: day)
        pinSpace.open(secondPin, now: day)
        check(pinSpace.assign(secondPin.id, pinned: true, icon: sampleIcon, now: now), "最初のピンを空の欄に追加")
        check(pinSpace.assign(firstPin.id, pinned: true, now: now), "もう 1 件を固定")
        check(pinSpace.pins.map(\.id) == [secondPin.id, firstPin.id], "追加順に並ぶ")
        check(pinSpace.selected == secondPin.id, "非表示タブを固定しても現在のページは変えない")
        check(pinSpace.active?.pin?.icon == sampleIcon, "ピンのサイトアイコンを保存")
        pinSpace.tabs[0].address = "https://example.org/41/info?type=x#new"
        pinSpace.tabs[0].title = "リンク先"
        check(pinSpace.active?.awayFromPin == true && pinSpace.active?.pinLabel == secondPin.label, "移動後も元の名前を表示")
        check(pinSpace.assign(secondPin.id, pinned: true, folder: "開発", now: now), "固定後のフォルダ移動")
        check(
            pinSpace.active?.pin?.address == secondPin.address && pinSpace.active?.pin?.icon == sampleIcon,
            "移動時は固定先を上書きしない")
        pinSpace.close(secondPin.id, automatic: true, now: now)
        check(pinSpace.active?.awayFromPin == true, "古い自動クローズの通知でピンを失わない")
        pinSpace.close(secondPin.id, automatic: false, now: now)
        check(pinSpace.active?.id == firstPin.id, "閉じたピンを続けて開き直さない")
        check(
            pinSpace.tabs.last?.isClosed == true && pinSpace.tabs.last?.address == secondPin.address,
            "閉じたピンの固定先を復元")
        check(pinSpace.tabs.last?.folder == "開発" && pinSpace.tabs.last?.title == secondPin.title, "閉じても名前とフォルダを保持")
        let archivedLink = pinSpace.archive.first!
        check(
            !archivedLink.tab.pinned && archivedLink.tab.folder == nil && archivedLink.id != secondPin.id,
            "移動先は独立した通常タブ")
        check(
            archivedLink.tab.title == "リンク先" && archivedLink.tab.address.hasSuffix("?type=x#new"),
            "移動先のタイトルとクエリを保持")
        pinSpace.close(firstPin.id, automatic: false, now: now)
        check(pinSpace.selected == nil && pinSpace.lastOpen == nil && pinSpace.tabs.count == 2, "最後のピンを閉じるとホームへ")
        pinSpace.close(secondPin.id, automatic: false, now: now)
        check(pinSpace.archive.count == 1, "同じピンを二度閉じてもアーカイブが増えない")
        check(
            pinSpace.expired(now: now.addingTimeInterval(86400 * 365), protected: []).isEmpty, "休止中のピンをアーカイブ対象から除外"
        )
        pinSpace.pinList = true
        var pinState = Session()
        pinState.current = pinSpace
        try pinState.validate()
        try store.write(pinState)
        let reopened = try store.read()
        check(
            reopened.current.tabs == pinSpace.tabs && reopened.current.pinList == true,
            "ピンの順序、アイコン、開閉状態、表示方法を再起動後も保持")
        check(reopened.spaces[1].pins.isEmpty && reopened.spaces[1].pinList == nil, "ピンと表示方法はスペースごと")
        pinSpace.select(secondPin.id, now: now)
        check(pinSpace.active?.isClosed == false && pinSpace.active?.label == secondPin.label, "再選択でピンを開く")
        pinSpace.restore(archivedLink.id, now: now)
        check(
            pinSpace.active?.id == archivedLink.id && pinSpace.tabs.count == 3
                && pinSpace.tabs.filter(\.pinned).count == 2, "リンクの復元でピンを複製しない")
        check(pinSpace.drop(archivedLink.id, on: firstPin.id, icon: sampleIcon, now: now), "通常タブをピンに重ねて固定")
        check(
            pinSpace.active?.pin?.address == archivedLink.tab.address && pinSpace.active?.pin?.icon == sampleIcon,
            "ドロップで自分の URL を固定")
        check(
            pinSpace.drop(firstPin.id, on: archivedLink.id, now: now) && pinSpace.tabs.first?.id == firstPin.id,
            "ピン同士の並べ替え")
        check(pinSpace.tabs.first?.isClosed == true, "休止中のピンを移動しても開かない")
        check(pinSpace.assign(secondPin.id, pinned: false, now: now), "ピン留めを解除")
        check(pinSpace.tabs.last?.pin == nil && pinSpace.tabs.last?.folder == nil, "解除時に固定先とフォルダを消去")
        check(
            pinSpace.expired(now: now.addingTimeInterval(86400), protected: []) == [secondPin.id],
            "解除から 24 時間を数え直す")
        var redirected = firstPin
        check(redirected.setPin(true, folder: nil, icon: sampleIcon, now: now), "移動するタブを固定")
        redirected.address = "https://example.org/42"
        redirected.title = "新しい固定先"
        redirected.nickname = "仕事"
        check(
            redirected.updatePin(icon: nil) && !redirected.awayFromPin && redirected.pin?.icon == nil,
            "明示したときだけ固定先を変える")
        check(redirected.pinLabel == "仕事" && redirected.pin?.title == "新しい固定先", "名前の上書き設定を維持")
        var unsafePin = Tab(address: "about:blank")
        check(!unsafePin.setPin(true, folder: nil, icon: nil, now: now) && !unsafePin.pinned, "一時的な空白ウインドウを固定しない")

        var legacy = try JSONSerialization.jsonObject(with: JSONEncoder().encode(pinState)) as! [String: Any]
        var allSpaces = legacy["spaces"] as! [[String: Any]]
        var legacyTabs = allSpaces[0]["tabs"] as! [[String: Any]]
        for i in legacyTabs.indices { legacyTabs[i].removeValue(forKey: "pin") }
        allSpaces[0]["tabs"] = legacyTabs
        allSpaces[0].removeValue(forKey: "pinList")
        legacy["spaces"] = allSpaces
        try JSONSerialization.data(withJSONObject: legacy).write(to: store.file)
        let savedPins = try store.read()
        check(
            savedPins.current.tabs.last?.pin?.address == secondPin.address
                && savedPins.current.tabs.last?.folder == "開発", "1.0 のピンに固定先を設定")
        check(savedPins.current.tabs.allSatisfy { !$0.isClosed }, "旧形式のタブを閉じた状態にしない")
        var damagedPin = reopened
        damagedPin.current.tabs[0].pin = PinnedPage(address: "file:///private/test", title: "")
        check((try? damagedPin.validate()) == nil, "固定先への不正な URL を拒否")
        damagedPin = reopened
        damagedPin.current.tabs[0].pin?.icon = Data(repeating: 0, count: 131073)
        check((try? damagedPin.validate()) == nil, "想定外のアイコン容量を拒否")
        damagedPin = reopened
        damagedPin.current.selected = firstPin.id
        check((try? damagedPin.validate()) == nil, "選択中のタブが休止している矛盾を拒否")
        check(Address.samePage("https://EXAMPLE.org", "https://example.org:443/"), "自動補完された末尾のスラッシュは同じ固定先")
        for value in [
            "http://example.org/", "https://example.org:444/", "https://example.org/?search=a",
            "https://example.org/#item", "https://example.org/%2F",
        ] {
            check(!Address.samePage("https://example.org", value), "別のページでは固定先に戻れる")
        }

        let row = SidebarFrame.Item.tab(old.id, pinned: false)
        let tile = SidebarFrame.Item.tab(firstPin.id, pinned: true)
        let regions = [
            SidebarFrame(item: .pins, rect: CGRect(x: 12, y: 100, width: 244, height: 110)),
            SidebarFrame(item: .pinRows, rect: CGRect(x: 12, y: 130, width: 244, height: 80)),
            SidebarFrame(item: .feed, rect: CGRect(x: 0, y: 270, width: 268, height: 400)),
            SidebarFrame(item: tile, rect: CGRect(x: 12, y: 110, width: 50, height: 42)),
            SidebarFrame(item: row, rect: CGRect(x: 12, y: 140, width: 244, height: 34)),
        ]
        check(SidebarFrame.hit(CGPoint(x: 40, y: 140), in: regions)?.item == tile, "非表示の通常タブと重なる場合はピンを優先")
        check(SidebarFrame.hit(CGPoint(x: 40, y: 117), in: regions)?.item == .pins, "スクロールで見出しの裏に隠れたピンを移動先にしない")
        check(SidebarFrame.hit(CGPoint(x: 100, y: 250), in: regions) == nil, "新規タブボタンへのドロップを無視")
        check(
            TabPlacement(source: row, target: .pins) == .assign(old.id, pinned: true, folder: nil),
            "空のピン欄をドロップ先にできる")
        check(
            TabPlacement(source: tile, target: .tabHeading) == .assign(firstPin.id, pinned: false, folder: nil),
            "通常タブ欄に戻して解除")
        check(
            TabPlacement(source: tile, target: .folder("仕事")) == .assign(firstPin.id, pinned: true, folder: "仕事"),
            "フォルダ見出しにドロップ")
        check(TabPlacement(source: row, target: tile) == .move(old.id, to: firstPin.id), "ピン位置を指定して追加")
        check(TabPlacement(source: row, target: row) == nil, "同じ場所のままなら移動しない")
        check(TabPlacement(source: .pull(pr.address), target: .pins) == .pinPull(pr.address), "PR を直接固定")
        check(TabPlacement(source: .pull(pr.address), target: row) == nil, "通常タブとの入れ替えで PR を開かない")

        do {
            let rail = SidebarFrame(item: .rail, rect: CGRect(x: 0, y: 0, width: 268, height: 770))
            let strip = SidebarFrame(item: .spaceStrip, rect: CGRect(x: 14, y: 710, width: 204, height: 33))
            let destination = UUID()
            let link = UUID()
            let targets =
                regions + [
                    rail, strip,
                    SidebarFrame(item: .space(destination), rect: CGRect(x: 190, y: 710, width: 36, height: 33)),
                    SidebarFrame(item: .bookmarkRows, rect: CGRect(x: 12, y: 233, width: 244, height: 31)),
                    SidebarFrame(item: .bookmarkFolder(nil), rect: CGRect(x: 12, y: 210, width: 244, height: 22)),
                    SidebarFrame(item: .bookmarkFolder("資料"), rect: CGRect(x: 12, y: 233, width: 244, height: 31)),
                    SidebarFrame(
                        item: .bookmark(link, folder: "資料"), rect: CGRect(x: 12, y: 264, width: 244, height: 31)),
                    SidebarFrame(item: .tabHeading, rect: CGRect(x: 10, y: 300, width: 248, height: 25)),
                ]
            func at(_ x: CGFloat, _ y: CGFloat) -> SidebarFrame.Item? {
                SidebarFrame.hit(CGPoint(x: x, y: y), in: targets)?.item
            }
            check(at(280, 145) == .outside && at(-1, 140) == .outside && at(50, 780) == .outside, "サイドバーの外を判定")
            check(at(261, 140) == nil, "サイドバーの縁を別ウインドウとして扱わない")
            check(at(210, 720) == .space(destination) && at(221, 720) == nil, "表示されているスペースアイコンの範囲だけを使う")
            check(at(46, 221) == .bookmarkFolder(nil) && at(40, 255) == .bookmarkFolder("資料"), "ブックマーク見出しとフォルダを区別")
            check(at(30, 280) == nil && at(30, 600) == .tabHeading, "隠れたブックマークと PR 部分を除いて通常タブ欄の余白を使う")
            check(TabPlacement(source: tile, target: .outside) == .openWindow(firstPin.id), "ピンを残して別ウインドウで開く")
            check(
                TabPlacement(source: tile, target: .space(destination))
                    == .movePin(firstPin.id, toSpace: destination), "別スペースのアイコンに移動")
            check(
                TabPlacement(source: tile, target: .bookmarkFolder(nil)) == .bookmarkPin(firstPin.id, nil),
                "ブックマークの直下に移動")
            check(
                TabPlacement(source: tile, target: .bookmarkFolder("資料 / 開発"))
                    == .bookmarkPin(firstPin.id, "資料 / 開発"), "子フォルダの見出しへ移動")
            let nested = SidebarFrame.Item.bookmark(link, folder: "資料 / 開発")
            check(
                TabPlacement(source: tile, target: nested) == .bookmarkPin(firstPin.id, "資料 / 開発"),
                "ブックマーク行へのドロップは同じフォルダへ")
            check(
                TabPlacement(source: nested, target: .bookmarkFolder(nil)) == .fileBookmark(link, nil),
                "ブックマークのフォルダ移動も維持")
            for source in [row, nested, .pull(pr.address)] {
                check(
                    TabPlacement(source: source, target: .outside) == nil
                        && TabPlacement(source: source, target: .space(destination)) == nil,
                    "ピン以外のドラッグは別ウインドウや他のスペースを操作しない")
            }
            check(
                TabPlacement(source: tile, target: .tab(secondPin.id, pinned: true))
                    == .move(firstPin.id, to: secondPin.id), "ピン同士で並べ替える")
            check(TabPlacement(source: tile, target: row) == .move(firstPin.id, to: old.id), "通常タブの位置で解除")
        }

        do {
            let pins = (1...4).map { tab($0 + 90, now, pin: true) }
            var list = Space(name: "名前で表示", palette: .bay, pinList: true, tabs: pins, selected: pins[2].id)
            let frames =
                [
                    SidebarFrame(item: .rail, rect: CGRect(x: 0, y: 0, width: 268, height: 860)),
                    SidebarFrame(item: .pins, rect: CGRect(x: 12, y: 101, width: 244, height: 171)),
                    SidebarFrame(item: .pinRows, rect: CGRect(x: 12, y: 130, width: 244, height: 142)),
                    SidebarFrame(item: .bookmarkRows, rect: CGRect(x: 12, y: 318, width: 244, height: 186)),
                    SidebarFrame(
                        item: .bookmark(UUID(), folder: "資料 / 開発"),
                        rect: CGRect(x: 12, y: 411, width: 244, height: 31)),
                ]
                + pins.enumerated().map { index, pin in
                    SidebarFrame(
                        item: .tab(pin.id, pinned: true),
                        rect: CGRect(x: 12, y: 130 + 36 * index, width: 244, height: 34))
                }
            for (index, pin) in pins.enumerated() {
                let hit = SidebarFrame.hit(CGPoint(x: 65, y: 147 + index * 36), in: frames)
                check(hit?.item == .tab(pin.id, pinned: true), "名前表示で行とピンの ID が一致")
            }
            let start = SidebarFrame.hit(CGPoint(x: 67, y: 254), in: frames)!.item
            let end = SidebarFrame.hit(CGPoint(x: 65, y: 149), in: frames)!.item
            check(TabPlacement(source: start, target: end) == .move(pins[3].id, to: pins[0].id), "名前表示の末尾から先頭へ")
            check(
                list.drop(pins[3].id, on: pins[0].id, now: now)
                    && list.pins.map(\.id) == [pins[3], pins[0], pins[1], pins[2]].map(\.id)
                    && list.selected == pins[2].id, "選択を変えずにリストの先頭へ移動")
            let bookmark = SidebarFrame.hit(CGPoint(x: 85, y: 428), in: frames)!.item
            check(
                TabPlacement(source: start, target: bookmark) == .bookmarkPin(pins[3].id, "資料 / 開発"),
                "リストのピンをブックマークの項目と同じ階層へ")
        }

        do {
            var state = Session()
            var source = Tab(
                address: "https://example.org", title: "元のタイトル", nickname: "固定名", pinned: true, folder: "元のフォルダ",
                viewed: day)
            source.pin?.icon = sampleIcon
            source.address = "https://example.org/other"
            source.title = "表示中のタイトル"
            state.current.open(source, now: now)
            state.spaces[1].open(other, now: now)
            let dest = state.spaces[1].id
            check(state.movePin(source.id, to: state.current.id, now: now) == .unavailable, "自分のスペースでは移さない")
            check(state.movePin(source.id, to: UUID(), now: now) == .unavailable, "存在しないスペースでは移さない")
            check(state.movePin(source.id, to: dest, now: now) == .moved, "閲覧中の固定先を移動")
            check(
                state.index == 0 && state.active?.id == source.id && state.active?.regular == true
                    && state.active?.address == source.address, "元のページと選択状態を維持")
            let moved = state.spaces[1].pins[0]
            check(
                moved.id != source.id && moved.isClosed && moved.address == source.pin?.address
                    && moved.pinLabel == source.nickname, "移動先では固定 URL と名前から新しい休止ピンを作る")
            check(
                moved.pin?.icon == nil && moved.folder == nil && moved.title == source.nickname
                    && state.spaces[1].selected == other.id, "移動先の選択を変えず元の表示内容や画像を持ち込まない")
            check(state.movePin(source.id, to: dest, now: now) == .unavailable, "移動済みのタブを二重に移さない")
            var repeated = Tab(address: "https://EXAMPLE.ORG:443/", pinned: true, viewed: now)
            repeated.pin?.closed = true
            state.current.open(repeated, foreground: false, now: now)
            check(
                state.movePin(repeated.id, to: dest, now: now) == .duplicate && state.current.pins == [repeated]
                    && state.spaces[1].pins == [moved], "重複時は両側のピンを変更しない")
            var closed = tab(98, day, pin: true)
            closed.pin?.closed = true
            state.current.open(closed, foreground: false, now: now)
            check(
                state.movePin(closed.id, to: dest, now: now) == .moved && state.current.tabs.count == 2
                    && state.spaces[1].pins.count == 2, "休止したピンから不要な通常タブを作らない")
            let restored = try JSONDecoder().decode(Session.self, from: JSONEncoder().encode(state))
            try restored.validate()
            check(
                restored.spaces[1].pins == state.spaces[1].pins && restored.active == state.active, "移動後のセッションを復元")
        }

        do {
            var state = Session()
            let pin = tab(71, day, pin: true)
            state.current.open(pin, now: now)
            check(
                state.current.movePinToBookmarks(pin.id, target: .folder("資料 / 開発"), now: now) != nil,
                "ピンを子フォルダに入れる")
            let link = state.current.savedLinks[0]
            check(
                link.folder == "資料 / 開発" && state.current.openBookmarkFolders == ["資料", "資料 / 開発"], "親フォルダも展開する")
            check(
                state.active?.id == pin.id && state.active?.bookmarkID == link.id && state.current.ordered.isEmpty,
                "開いていた固定先をブックマーク欄で選択する")
            var same = Tab(address: pin.address, title: "もう一つ", pinned: true, folder: "古いフォルダ")
            state.current.open(same, now: now)
            check(
                state.current.movePinToBookmarks(same.id, target: .folder(nil), now: now) != nil, "見出しへの移動でフォルダを外す"
            )
            check(
                state.current.savedLinks.count == 1 && state.current.savedLinks[0].id == link.id
                    && state.current.savedLinks[0].folder == nil
                    && state.current.savedLinks[0].title == link.title, "登録済みの名前と ID を維持して重複させない")
            check(
                state.active?.regular == true && state.current.tabs.first?.bookmarkID == link.id,
                "別々に開いたページを閉じず、同じブックマークに二重で紐づけない")
            same = tab(72, day, pin: true)
            same.address = "https://example.org/other"
            state.current.open(same, now: now)
            check(
                state.current.movePinToBookmarks(same.id, target: .folder("資料"), now: now) != nil
                    && state.active?.address == same.address && state.active?.regular == true
                    && state.current.savedLinks[0].address == same.pin?.address, "別ページを閲覧中なら通常タブとして残し、固定した URL を保存"
            )
            var closed = tab(73, day, pin: true)
            closed.pin?.closed = true
            state.current.open(closed, foreground: false, now: now)
            check(
                state.current.movePinToBookmarks(closed.id, target: .folder(nil), now: now) != nil
                    && state.current.tabs.count == 3 && state.current.savedLinks.count == 3, "閉じたピンはブックマークだけを残す")
            check(state.current.movePinToBookmarks(closed.id, target: .folder(nil), now: now) == nil, "古いドラッグを無視")
            let restored = try JSONDecoder().decode(Session.self, from: JSONEncoder().encode(state))
            try restored.validate()
            check(
                restored.current.savedLinks == state.current.savedLinks
                    && restored.current.tabs == state.current.tabs, "移動後のブックマークと閲覧状態を復元")
        }

        do {
            for location in [
                "https://example.org/path", "http://127.0.0.1:9000/",
                "https://chromewebstore.google.com.example.org/", "http://chromewebstore.google.com/",
                "https://chromewebstore.google.com:444/",
            ] {
                check(WindowDestination(location) == .page(URL(string: location)!), "Web ページは Nagi の別ウインドウへ")
            }
            for location in [
                "chrome://extensions/", "chrome://settings/", "chrome://settings/clearBrowserData",
                "chrome://history/", "chrome://downloads/", "https://chromewebstore.google.com/detail/example",
            ] {
                check(WindowDestination(location) == .tool(location), "管理画面は Chromium のツールバーを維持")
            }
            for location in [
                "chrome://flags/", "javascript:void(0)", "file:///tmp/test", "https://user@example.org",
                "about:blank",
            ] {
                check(WindowDestination(location) == nil, "未対応の別ウインドウ URL を拒否")
            }
        }

        let older = "156.0.34+g69a489b+chromium-156.0.8078.129"
        let newer = "158.0.7+g8900448+chromium-158.0.8127.108"
        let patch = "158.0.8+gab12345+chromium-158.0.8127.109"
        func entry(_ version: String, channel: String = "stable", file: String? = nil) -> [String: Any] {
            [
                "channel": channel, "cef_version": version,
                "chromium_version": String(version.split(separator: "-").last ?? ""),
                "files": [
                    [
                        "name": file ?? "cef_binary_\(version)_macosarm64.tar.bz2", "type": "standard",
                        "sha1": String(repeating: "a", count: 40), "size": 200_000_000,
                    ]
                ],
            ]
        }
        func catalogue(_ rows: [[String: Any]]) throws -> Data {
            try JSONSerialization.data(withJSONObject: ["macosarm64": ["versions": rows]])
        }
        let mixed = try catalogue([entry(older), entry(patch, channel: "beta"), entry(newer)])
        check(try EngineRelease.latest(in: mixed).engine.name == newer, "公開順に関係なく最新の安定版を選択")
        let increment = try catalogue([entry(newer), entry(patch)])
        check(try EngineRelease.latest(in: increment).engine.name == patch, "パッチの大小を判定")
        let badFile = try catalogue([entry(patch, file: "../test"), entry(older)])
        check(try EngineRelease.latest(in: badFile).engine.name == older, "無関係なファイル名を拒否")
        check(Engine(newer + "\n") == nil && Engine("../../test") == nil, "バージョン文字列を検証")
        check((try? EngineRelease.latest(in: catalogue([]))) == nil, "更新一覧が空なら最新版と誤表示しない")
        let htmlData = Data(
            #"<DL><H3>本 &amp; 資料</H3><DL><A HREF="https://example.org/?a=1&amp;b=2">A &amp; B</A><A HREF="javascript:void(0)">危険</A></DL></DL>"#
                .utf8)
        let html = try BrowserImport.html(htmlData)
        check(html.bookmarks.count == 1 && html.bookmarks.first?.folder == "本 & 資料", "HTML の階層と URL の検証")
        check(
            html.bookmarks.first?.title == "A & B"
                && html.bookmarks.first?.address == "https://example.org/?a=1&b=2", "文字参照"
        )
        let arcData = Data(
            #"{"sidebar":{"containers":[{},{"spaces":["s",{"title":"仕事","profile":{"default":{}},"newContainerIDs":[{"pinned":{}},"folder",{"unpinned":{}},"u"]}],"topAppsContainerIDs":[{"default":{}},"fav"],"items":["folder",{"data":{"list":{}},"title":"資料","childrenIds":["folder","p"]},"p",{"data":{"tab":{"savedURL":"https://example.org/p"}}},"u",{"data":{"tab":{"savedURL":"https://example.org/u"}}},"fav",{"data":{"tab":{"savedURL":"https://example.org/f"}}}]}]}}"#
                .utf8)
        let arcRoot = try JSONSerialization.jsonObject(with: arcData) as? BrowserImport.Object ?? [:]
        let arcGroups = BrowserImport.arc(arcRoot)
        check(arcGroups.count == 1 && arcGroups[0].count == 3, "Arc の循環参照とお気に入り")
        check(
            arcGroups[0].tabs.map(\.pinned) == [true, false] && arcGroups[0].bookmarks.first?.folder == "資料",
            "Arc の通常タブとフォルダ")
        let fixture = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: fixture) }
        let profile = fixture.appendingPathComponent("Default")
        let sessions = profile.appendingPathComponent("Sessions")
        try FileManager.default.createDirectory(at: sessions, withIntermediateDirectories: true)
        let books = Data(
            #"{"roots":{"bookmark_bar":{"children":[{"name":"例","url":"https://example.org/p"},{"name":"重複","url":"https://example.org/p"},{"url":"file:///tmp/a"}]}}}"#
                .utf8)
        try books.write(to: profile.appendingPathComponent("Bookmarks"))
        var binary = Data([83, 78, 83, 83, 3, 0, 0, 0])
        func command(_ kind: UInt8, _ words: [Int32], _ tail: [UInt8] = []) {
            var body = Data([kind])
            for word in words { body.append(contentsOf: withUnsafeBytes(of: word.littleEndian) { Array($0) }) }
            body.append(contentsOf: tail)
            binary.append(contentsOf: [UInt8(body.count), 0])
            binary.append(body)
        }
        command(0, [1, 2])
        command(0, [1, 3])
        let example = Array("https://example.org/".utf8)
        command(6, [36, 2, 1, 20], example + [0, 0, 0, 0])
        command(6, [36, 3, 0, 20], example + [0, 0, 0, 0])
        command(7, [2, 1])
        command(16, [3])
        let savedPages = try SavedTabs.parse(binary)
        check(savedPages.count == 1 && savedPages.first?.address == "https://example.org/", "保存タブの選択と終了")
        command(12, [2, 1])
        let fixed = try SavedTabs.parse(binary)
        check(fixed.first?.isClosed == true, "Chromium のピン")
        command(17, [1])
        let noTabs = try SavedTabs.parse(binary)
        check(noTabs.isEmpty, "閉じたウインドウを除外")
        check((try? SavedTabs.parse(binary.dropLast())) == nil, "途中までしかないデータを拒否")
        try binary.dropLast(7).write(to: sessions.appendingPathComponent("Session_1"))
        for origin in [ImportSource.chrome, .aside] {
            let parsed = try BrowserImport.load(origin, from: fixture)
            var copy = Session()
            let plan = copy.importPlan(parsed, pins: true, regular: true, currentSpace: false)
            check(plan.count == 1 && plan[0].bookmarks.count == 1 && plan[0].tabs.count == 1, "プロファイルと重複排除")
            try copy.applyGroups(plan, currentSpace: false, now: now)
            check(copy.spaces.count == 3 && copy.index == 0 && copy.spaces[2].selected == nil, "新規スペースに追加")
            try copy.applyGroups(plan, currentSpace: true, now: now)
            check(copy.importPlan(parsed, pins: true, regular: true, currentSpace: true).isEmpty, "繰り返し取り込み")
            check(copy.current.tabs.allSatisfy { $0.isClosed && $0.viewed == now }, "取り込み時にページを開かない")
        }
        let regularPlan = state.importPlan(arcGroups, pins: false, regular: true, currentSpace: false)
        check(regularPlan.first?.tabs.count == 1, "通常タブだけを選択")
        check(
            state.importPlan(arcGroups + arcGroups, pins: true, regular: true, currentSpace: true).isEmpty,
            "複数の移行元を現在の環境に混在させない")
        var legacyLinks = Session()
        var activePin = Tab(
            address: "https://example.org/start", title: "固定", nickname: "仕事", pinned: true, folder: "開発")
        activePin.address = "https://example.org/deep"
        var idlePin = Tab(address: "https://example.org/closed", title: "閉じたページ", pinned: true, folder: "開発")
        idlePin.pin?.closed = true
        let keepPin = Tab(address: "https://example.org/keep", pinned: true)
        legacyLinks.current.tabs = [activePin, idlePin, keepPin]
        legacyLinks.current.selected = activePin.id
        let childLink = Bookmark(address: "https://example.org/a", title: "子", folder: "資料 / 開発")
        let rootLink = Bookmark(address: "https://example.org/b", title: "直下")
        var barSpace = Space(
            name: "確認", palette: .bay,
            tabs: [Tab(address: childLink.address), Tab(address: rootLink.address, pinned: true)],
            bookmarks: [childLink, rootLink])
        let existingIDs = barSpace.ordered.map(\.id)
        barSpace.selectBookmark(childLink.id, now: now)
        let firstPage = barSpace.active!
        check(
            firstPage.bookmarkID == childLink.id && barSpace.ordered.map(\.id) == existingIDs, "同じ URL でも通常タブと独立")
        barSpace.selectBookmark(rootLink.id, now: now)
        check(barSpace.active?.bookmarkID == rootLink.id && barSpace.ordered.map(\.id) == existingIDs, "ピンと独立")
        barSpace.selectBookmark(childLink.id, now: now)
        check(barSpace.selected == firstPage.id && barSpace.tabs.count == 4, "同じページを再選択")
        let barCopy = try JSONDecoder().decode(Space.self, from: JSONEncoder().encode(barSpace))
        check(barCopy.active?.bookmarkID == childLink.id && barCopy.ordered.count == 2, "再起動してもタブに出さない")
        barSpace.close(firstPage.id, automatic: false, now: now)
        check(barSpace.archive.isEmpty && barSpace.savedLinks.count == 2, "閉じても保存先は残し、アーカイブに追加しない")
        barSpace.removeBookmark(rootLink.id)
        check(barSpace.ordered.count == 3, "削除時はページを残す")
        let treeLinks = [
            childLink, rootLink, Bookmark(address: "https://example.org/c", title: "親", folder: "資料"),
        ]
        check(BookmarkRow.visible(treeLinks, expanded: []).map(\.name) == ["資料", "直下"], "閉じた親を重複表示しない")
        check(BookmarkRow.visible(treeLinks, expanded: ["資料"]).map(\.name) == ["資料", "開発", "親", "直下"], "一段だけ開く")
        check(
            BookmarkRow.visible(treeLinks, expanded: ["資料", "資料 / 開発"]).map(\.depth) == [0, 1, 2, 1, 0], "入れ子の深さ")
        check(BookmarkRow.visible(treeLinks, expanded: ["資料 / 開発"]).count == 2, "親を閉じると子も隠す")
        legacyLinks.current.bookmarks = nil
        legacyLinks.stored = [
            Space(
                name: "倉庫", palette: .bay,
                tabs: [Tab(address: "https://example.org/old", pinned: true, folder: "記録")], bookmarks: nil)
        ]
        try store.write(legacyLinks)
        let beforeMigration = try Data(contentsOf: store.file)
        var upgraded = try store.upgradeBookmarks(store.read(), now: now)
        let snapshots = try FileManager.default.contentsOfDirectory(
            at: store.directory, includingPropertiesForKeys: nil
        ).filter { $0.lastPathComponent.hasPrefix("Session.before-bookmarks-") }
        check(snapshots.count == 1, "移行前のセッションを保存")
        check(try Data(contentsOf: snapshots[0]) == beforeMigration, "移行前のファイルを保持")
        check(
            upgraded.current.savedLinks.map(\.address) == [
                "https://example.org/start", "https://example.org/closed",
            ], "固定先の順序と URL を保持")
        check(
            upgraded.current.savedLinks[0].title == "仕事" && upgraded.current.savedLinks[0].folder == "開発",
            "名前とフォルダを保持")
        check(upgraded.current.pins == [keepPin] && upgraded.current.tabs.count == 2, "フォルダ外のピンを保持")
        check(
            upgraded.active?.address == activePin.address && upgraded.active?.pinned == false, "閲覧中のページを通常タブとして維持")
        check(upgraded.stored?.first?.savedLinks.count == 1, "しまったスペースも移行")
        check(upgraded.spaces[1].savedLinks.isEmpty, "スペース間で混在しない")
        let again = try store.upgradeBookmarks(store.read(), now: now)
        check(again.current.savedLinks == upgraded.current.savedLinks, "再起動時の再移行を防止")
        var savedLink = Bookmark(address: keepPin.address, title: "仕事用", folder: "チーム")
        check(upgraded.current.saveBookmark(savedLink), "ピンと同じ URL を独立して保存")
        check(!upgraded.current.saveBookmark(Bookmark(address: keepPin.address, title: "重複")), "二重登録を防止")
        check(!upgraded.current.saveBookmark(Bookmark(address: "javascript:void(0)", title: "拒否")), "不正 URL を拒否")
        savedLink.title = "最新版"
        check(
            upgraded.current.saveBookmark(savedLink) && upgraded.current.savedLinks[0].title == "最新版", "ブックマークの編集")
        check(savedLink.matches("チーム") && savedLink.matches("EXAMPLE") && savedLink.matches("新版"), "名前・URL・フォルダ検索")
        upgraded.current.removeBookmark(savedLink.id)
        check(upgraded.current.pins == [keepPin], "ブックマーク削除はピンに影響しない")
        check(upgraded.current.movePinToBookmarks(keepPin.id, now: now) != nil, "既存ピンを移す")
        check(upgraded.current.pins.isEmpty && upgraded.current.savedLinks.count == 3, "ピンとブックマークを分離")
        let moved = upgraded.current.savedLinks
        _ = upgraded.sweep(now: now.addingTimeInterval(999999), playing: [], startup: true)
        check(upgraded.current.savedLinks == moved, "自動整理から除外")
        let linksOnly = state.importPlan(
            arcGroups, pins: false, regular: false, currentSpace: false, bookmarks: true)
        check(
            linksOnly.count == 1 && linksOnly[0].bookmarks.count == 1 && linksOnly[0].tabs.isEmpty, "ブックマークのみ取り込み")
        let pinsOnly = state.importPlan(
            arcGroups, pins: true, regular: false, currentSpace: false, bookmarks: false)
        check(pinsOnly.count == 1 && pinsOnly[0].bookmarks.isEmpty && pinsOnly[0].tabs.count == 1, "ピンのみ取り込み")
        print("\(checks) 項目の確認に成功しました。")
    }
}

import AppKit
import Foundation

@MainActor
func checkMemoryOptimizations(_ check: (Bool, String) -> Void) throws {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let policy = TabSleepPolicy()

    // 1. アイドル時間による休止判定（アクティブスペース 60 分、非アクティブスペース 20 分）
    let activeRecent = TabSleepPolicy.Candidate(
        id: UUID(), viewed: now.addingTimeInterval(-40 * 60), inActiveSpace: true)
    let activeStale = TabSleepPolicy.Candidate(
        id: UUID(), viewed: now.addingTimeInterval(-61 * 60), inActiveSpace: true)
    let inactiveRecent = TabSleepPolicy.Candidate(
        id: UUID(), viewed: now.addingTimeInterval(-15 * 60), inActiveSpace: false)
    let inactiveStale = TabSleepPolicy.Candidate(
        id: UUID(), viewed: now.addingTimeInterval(-21 * 60), inActiveSpace: false)
    let protectedStale = TabSleepPolicy.Candidate(
        id: UUID(), viewed: now.addingTimeInterval(-120 * 60), inActiveSpace: false)

    let normalResult = policy.tabsToSleep(
        loaded: [activeRecent, activeStale, inactiveRecent, inactiveStale, protectedStale],
        protected: [protectedStale.id],
        keptUntil: [:],
        now: now,
        pressure: .normal)
    check(
        normalResult == [activeStale.id, inactiveStale.id],
        "アクティブ60分・非アクティブ20分超過の未保護タブのみを古い順に休止する")

    // 2. ユーザー入力のあるタブは通常・warning・critical いずれでも保護する
    let editedTab = TabSleepPolicy.Candidate(
        id: UUID(), viewed: now.addingTimeInterval(-180 * 60), inActiveSpace: false, hasInput: true)
    check(
        policy.tabsToSleep(
            loaded: [editedTab, activeStale], protected: [], keptUntil: [:], now: now, pressure: .normal)
            == [activeStale.id],
        "通常時に入力済みタブを休止しない")
    check(
        policy.tabsToSleep(
            loaded: [editedTab, activeStale], protected: [], keptUntil: [:], now: now, pressure: .warning)
            == [activeStale.id],
        "warning 時に入力済みタブを休止しない")
    check(
        policy.tabsToSleep(
            loaded: [editedTab, activeRecent], protected: [], keptUntil: [:], now: now, pressure: .critical)
            == [activeRecent.id],
        "critical 時でも入力済みタブを保護する")

    // 3. 戻る／進む履歴のあるタブは通常時のタイムアウト・猶予を 2 倍にし、LRU でも履歴なしを優先休止する
    let historyModerate = TabSleepPolicy.Candidate(
        id: UUID(), viewed: now.addingTimeInterval(-90 * 60), inActiveSpace: true, hasHistory: true)
    let historyVeryOld = TabSleepPolicy.Candidate(
        id: UUID(), viewed: now.addingTimeInterval(-125 * 60), inActiveSpace: true, hasHistory: true)
    check(
        policy.tabsToSleep(
            loaded: [historyModerate, historyVeryOld], protected: [], keptUntil: [:], now: now, pressure: .normal)
            == [historyVeryOld.id],
        "履歴ありタブはアクティブスペースで120分まで保護する")

    // 4. 同時読み込み上限（16）超過時の LRU 休止（履歴なし優先 & 直近10分の猶予保護）
    var many = [TabSleepPolicy.Candidate]()
    for i in 0..<19 {
        // 0 は履歴あり（30分前）、1..15 は履歴なし（25〜11分前）、16..18 は直近5分以内（猶予内）
        let age: TimeInterval
        if i == 0 {
            age = 30 * 60
        } else if i < 16 {
            age = Double(26 - i) * 60
        } else {
            age = Double(19 - i) * 60
        }
        many.append(
            TabSleepPolicy.Candidate(
                id: UUID(), viewed: now.addingTimeInterval(-age), inActiveSpace: true, hasHistory: i == 0))
    }
    let lruResult = policy.tabsToSleep(
        loaded: many,
        protected: [many[18].id],
        keptUntil: [:],
        now: now,
        pressure: .normal)
    check(
        lruResult == [many[1].id, many[2].id, many[3].id],
        "同時読み込み上限16を超えた分は履歴なしタブを優先して古い順に休止する")

    // すべて猶予期間内（10分未満）なら上限超過でも通常時は休止しない
    let allFresh = (0..<19).map { i in
        TabSleepPolicy.Candidate(id: UUID(), viewed: now.addingTimeInterval(-Double(i * 15)), inActiveSpace: true)
    }
    check(
        policy.tabsToSleep(loaded: allFresh, protected: [], keptUntil: [:], now: now, pressure: .normal).isEmpty,
        "直近10分以内に開いたタブは通常時は休止しない")

    // 5. beforeunload による keep クールダウン保護
    let cooled = policy.tabsToSleep(
        loaded: [activeStale, inactiveStale],
        protected: [],
        keptUntil: [activeStale.id: now.addingTimeInterval(600)],
        now: now,
        pressure: .normal)
    check(cooled == [inactiveStale.id], "保存確認で保護されたタブはクールダウン中に再試行しない")

    // 6. メモリプレッシャー（warning / critical）
    let warningLoaded = (0..<8).map { i in
        TabSleepPolicy.Candidate(
            id: UUID(), viewed: now.addingTimeInterval(-Double(240 + i * 30)), inActiveSpace: true)
    }
    let warningResult = policy.tabsToSleep(
        loaded: warningLoaded,
        protected: [warningLoaded[0].id],
        keptUntil: [:],
        now: now,
        pressure: .warning)
    check(
        warningResult == [warningLoaded[7].id, warningLoaded[6].id],
        "warning 時は上限6・猶予3分で古いタブから休止する")

    let criticalResult = policy.tabsToSleep(
        loaded: [activeRecent, activeStale, protectedStale],
        protected: [protectedStale.id],
        keptUntil: [activeStale.id: now.addingTimeInterval(600)],
        now: now,
        pressure: .critical)
    check(
        criticalResult == [activeStale.id, activeRecent.id],
        "critical 時は保護対象以外の全読み込みタブを古い順に休止対象にする")

    // 7. 古いアーカイブのファビコン削除（先頭20件は保持）
    let samplePNG = Data(
        base64Encoded:
            "iVBORw0KGgoAAAANSUhEUgAAACAAAAAgCAIAAAD8GO2jAAAAO0lEQVR4nGMQXdhKU8QwasGItOA/BWDUgqFpAc1T0dC3gNRAH7VgCFpA81Q0asGoBWRYQF00asEIsAAAKrt33Wdl/VUAAAAASUVORK5CYII="
    )!
    var space = Space(name: "整理", palette: .bay)
    for i in 0..<25 {
        var tab = Tab(address: "https://example.org/\(i)", title: "P\(i)", viewed: now)
        tab.pageIcon = samplePNG
        space.open(tab, now: now)
        space.close(tab.id, automatic: false, now: now)
    }
    check(space.archive.count == 25, "アーカイブ件数を維持")
    check(
        space.archive.prefix(Space.archiveIconRetention).allSatisfy { $0.tab.pageIcon == samplePNG },
        "直近20件のアーカイブはファビコンを保持する")
    check(
        space.archive.dropFirst(Space.archiveIconRetention).allSatisfy { $0.tab.pageIcon == nil },
        "21件目以降の古いアーカイブはファビコンを解放する")

    // 8. SessionPersistence の非同期保存・coalesce・同期フラッシュ
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let store = SessionStore(directory: dir)
    try store.prepare()
    let persistence = SessionPersistence(store: store)
    var s1 = Session()
    s1.current.name = "First"
    var s2 = Session()
    s2.current.name = "Second"
    var s3 = Session()
    s3.current.name = "Final"
    let gen1 = persistence.enqueue(s1) { _, _ in }
    let gen2 = persistence.enqueue(s2) { _, _ in }
    check(!persistence.isLatest(gen1) && persistence.isLatest(gen2), "新しい非同期保存で古い世代が無効化される")
    try persistence.flushAndWrite(s1, backup: true)
    check(
        try store.read().current.name == "Second" && store.decode(store.previous).current.name == "First",
        "バックアップだけの同期書き込みで待機中の本体保存を破棄しない")
    try persistence.flushAndWrite(s3)
    check(!persistence.isLatest(gen2), "本体の同期フラッシュ後は以前の非同期世代が古い扱いになる")
    check(try store.read().current.name == "Final", "非同期保存と同期フラッシュで最新セッションが上書きされない")

    // 9. FaviconImageCache のインスタンス共有と解放
    let cache = FaviconImageCache(countLimit: 16, totalCostLimit: 1024 * 1024)
    let img1 = cache.image(for: samplePNG)
    let img2 = cache.image(for: Data(samplePNG))
    check(img1 != nil && img1 === img2, "同一 PNG データに対してデコード済み NSImage を共有する")
    check(cache.image(for: nil) == nil && cache.image(for: Data([1, 2, 3])) == nil, "無効データでは nil を返す")
    cache.clear()
    let img3 = cache.image(for: samplePNG)
    check(img3 != nil && img3 !== img1, "clear 後は新しい画像インスタンスを生成する")

    // 10. HoverLinkStore のアクティブタブ切替と状態分離
    let hover = HoverLinkStore()
    let tabA = UUID()
    let tabB = UUID()
    hover.setActiveTab(tabA)
    hover.update(tabID: tabA, link: "https://example.org/a")
    hover.update(tabID: tabB, link: "https://example.org/b")
    check(hover.link == "https://example.org/a", "表示中タブのホバーリンクだけを公開する")
    hover.setActiveTab(tabB)
    check(hover.link == "https://example.org/b", "タブ切替時にホバーリンクを切り替える")
    hover.remove(tabID: tabB)
    check(hover.link.isEmpty, "タブ破棄時にホバーリンクを消去する")

    // 11. DownloadStore のアクティブ追跡と完了履歴上限
    let downloads = DownloadStore()
    let spaceID = UUID()
    for i in 0..<210 {
        downloads.upsert(
            spaceID: spaceID,
            tabID: tabA,
            progress: .init(number: UInt(i), path: "/tmp/f\(i)", received: 10, total: 10, state: .done))
    }
    check(downloads.items.count == DownloadStore.maxCompletedEntries, "完了済みダウンロード履歴を上限内に抑える")
    downloads.upsert(
        spaceID: spaceID,
        tabID: tabB,
        progress: .init(number: 999, path: "/tmp/active", received: 1, total: 100, state: .running))
    check(
        downloads.hasActiveDownload(in: spaceID) && downloads.hasActiveDownload(for: tabB),
        "進行中のダウンロードをスペース・タブ単位で追跡する")
    check(downloads.markTabFailed(tabB) && !downloads.hasActiveDownload(in: spaceID), "タブ終了時に中断扱いへ遷移する")
}

import Foundation
import SQLite3

func checkFavicons(_ check: (Bool, String) -> Void) throws {
    let fm = FileManager.default
    // SQLITE_OPEN_NOFOLLOW は一時フォルダの /var リンクも拒否する。
    guard let resolved = realpath(fm.temporaryDirectory.path, nil) else { throw CocoaError(.fileReadUnknown) }
    defer { free(resolved) }
    let base = URL(fileURLWithPath: String(cString: resolved), isDirectory: true).appendingPathComponent(
        UUID().uuidString, isDirectory: true)
    try fm.createDirectory(at: base, withIntermediateDirectories: false)
    defer { try? fm.removeItem(at: base) }
    // 検証用に作成した 32 × 32 の PNG 2 枚。
    let green = Data(
        base64Encoded:
            "iVBORw0KGgoAAAANSUhEUgAAACAAAAAgCAIAAAD8GO2jAAAAO0lEQVR4nGMQXdhKU8QwasGItOA/BWDUgqFpAc1T0dC3gNRAH7VgCFpA81Q0asGoBWRYQF00asEIsAAAKrt33Wdl/VUAAAAASUVORK5CYII="
    )!
    let red = Data(
        base64Encoded:
            "iVBORw0KGgoAAAANSUhEUgAAACAAAAAgCAIAAAD8GO2jAAAAWElEQVR4nGN4Y+JEU8QwasGItOA/BWDUgqFpAa7kQaSykWABkWDUggGzAJe5ZKYimltAhh3k5AOS7CAzoxFvB9VyMi6V5FtApB0UWUCMHcOyVTFqAZ0tAAAaxGBsWoeMLgAAAABJRU5ErkJggg=="
    )!
    let huge = green + Data(repeating: 0, count: 131073)
    check(Favicons.validPNG(green) && Favicons.validPNG(red), "小さい PNG を読み込める")
    check(!Favicons.validPNG(huge) && !Favicons.validPNG(Data([0, 1])), "大きすぎる画像と壊れた画像を使わない")
    let home = "https://example.test"
    let other = "https://second.test/"
    let now = Date()
    check(Address.origin("HTTPS://EXAMPLE.TEST:443/a?q=2#hash") == home + "/", "ホストと既定ポートを正規化")
    check(Address.sameOrigin("http://[::1]:80/a", "http://[::1]/b"), "IPv6 での同一オリジン")
    for url in [
        "http://example.test", "https://example.test:444", "https://example.test.net", "https://a@example.test",
        "about:blank", "file:///tmp/no",
    ] {
        check(!Address.sameOrigin(home, url), "別のオリジンや非 Web URL を除外")
    }
    var tab = Tab(address: home)
    tab.receiveIcon(green, from: home + "/")
    check(tab.displayIcon == green, "通常タブの画像")
    tab.receiveIcon(huge, from: home)
    check(tab.displayIcon == green, "上限超過時は取得済みの画像を表示")
    let restored = try JSONDecoder().decode(Tab.self, from: JSONEncoder().encode(tab))
    check(restored == tab, "再起動後も通常タブの画像を保持")
    check(
        tab.setPin(true, folder: nil, icon: nil, now: now) && tab.pin?.icon == green && tab.pageIcon == nil,
        "ピンに画像を引き継ぐ")
    tab.address = other
    check(tab.displayIcon == green, "別サイトへ移動しても固定先の画像を表示")
    var unpinned = tab
    check(
        unpinned.setPin(false, folder: nil, icon: nil, now: now) && unpinned.displayIcon == nil,
        "取得前にピンを外しても別サイトの画像が残らない")
    tab.receiveIcon(red, from: other)
    check(tab.displayIcon == green && tab.pageIcon == red, "固定先と表示先の画像を区別")
    var updated = tab
    check(updated.updatePin() && updated.displayIcon == red && updated.pageIcon == nil, "固定先を更新すると移動先の画像を使う")
    check(tab.setPin(false, folder: nil, icon: nil, now: now) && tab.displayIcon == red, "ピン解除は表示中の画像を使う")
    tab.address = home
    tab.receiveIcon(red, from: other)
    check(tab.displayIcon == nil, "別サイトから遅れて届いた画像を破棄")
    var redirect = Tab(address: home, pinned: true)
    redirect.address += "/redirect"
    redirect.receiveIcon(green, from: redirect.address)
    check(redirect.displayIcon == green, "同じサイトのリダイレクト先から保存")
    redirect.address = home + "/different"
    redirect.receiveIcon(red, from: redirect.address)
    check(redirect.displayIcon == green && redirect.pageIcon == red, "固定先の画像は同一サイト内の移動でも保持")
    var shelf = Space(name: "確認", palette: .bay)
    shelf.tabs = [restored]
    var link = Bookmark(address: home, title: "例")
    check(shelf.saveBookmark(link) && shelf.savedLinks.first?.icon == green, "保存時にタブの画像を継承")
    shelf.receiveBookmarkIcon(red, from: other)
    check(shelf.savedLinks.first?.icon == green, "移動先の画像で上書きしない")
    shelf.receiveBookmarkIcon(red, from: home)
    link.folder = "本"
    check(shelf.saveBookmark(link) && shelf.savedLinks.first?.icon == red, "フォルダ変更後も最新の画像を保持")
    link = shelf.savedLinks[0]
    link.address = other
    check(shelf.saveBookmark(link) && shelf.savedLinks.first?.icon == nil, "URL 変更時に画像を解除")
    var space = Space(name: "確認", palette: .bay)
    space.open(redirect, now: now)
    space.close(redirect.id, automatic: false, now: now)
    check(
        space.pins.first?.displayIcon == green && space.pins.first?.pageIcon == nil
            && space.archive.first?.tab.displayIcon == red, "閉じたピンと移動先の履歴を分離")
    var largeSession = Session()
    tab.pageIcon = huge
    largeSession.current.tabs = [tab]
    check((try? largeSession.validate()) == nil, "大きすぎる通常タブの画像を保存しない")

    let profile = base.appendingPathComponent("One", isDirectory: true)
    try fm.createDirectory(at: profile, withIntermediateDirectories: false)
    let file = profile.appendingPathComponent("Favicons")
    var db: OpaquePointer?
    guard sqlite3_open(file.path, &db) == SQLITE_OK else { throw CocoaError(.fileWriteUnknown) }
    let sql = """
        CREATE TABLE icon_mapping (page_url TEXT,icon_id INTEGER);
        CREATE TABLE favicon_bitmaps (icon_id INTEGER,image_data BLOB,width INTEGER,height INTEGER,last_updated INTEGER);
        INSERT INTO icon_mapping VALUES ('https://example.test/',1), ('https://example.test/path',2), ('https://second.test/',3), ('https://other.test.net/',1);
        INSERT INTO favicon_bitmaps VALUES (1,x'\(green.map{String(format:"%02x",$0)}.joined())',32,32,2), (2,x'\(red.map{String(format:"%02x",$0)}.joined())',32,32,1),(3,x'0123',16,16,3);
        """
    let result = sqlite3_exec(db, sql, nil, nil, nil)
    sqlite3_close(db)
    guard result == SQLITE_OK else { throw CocoaError(.fileWriteUnknown) }
    var normal = Tab(address: home + "/path")
    var pin = Tab(address: home, pinned: true)
    pin.address = other
    var existing = normal
    existing.pageIcon = green
    var bookmark = Tab(address: home)
    bookmark.bookmarkID = UUID()
    let samples = [
        normal, pin, existing, bookmark, Tab(address: other), Tab(address: "https://other.test/"),
        Tab(address: "https://example.test:8042/"),
    ]
    let fragment = Favicons.lookup([Tab(address: home + "/path#heading")], profile: profile)
    check(fragment.first?.image == red, "ページ内のリンクは元ページの画像を優先する")
    let matches = Favicons.lookup(samples, profile: profile)
    check(matches.count == 2, "キャッシュは有効な未取得のタブとピンのみ")
    check(matches.first?.image == red && matches.last?.image == green, "完全一致を優先し、固定 URL はルート補完")
    matches[0].apply(to: &existing)
    check(existing.displayIcon == green, "新しい画像を上書きしない")
    var moved = normal
    moved.address = other
    matches[0].apply(to: &moved)
    check(moved.displayIcon == nil, "検索中に移動したタブは対象外")
    var copy = Tab(address: normal.address)
    matches[0].apply(to: &copy)
    check(copy.displayIcon == nil, "同じ URL でも別タブに適用しない")
    matches[0].apply(to: &normal)
    matches[1].apply(to: &pin)
    check(normal.displayIcon == red && pin.displayIcon == green, "通常タブとピンにそれぞれ反映")
    let missing = base.appendingPathComponent("Two", isDirectory: true)
    check(
        Favicons.lookup(samples, profile: missing).isEmpty && !fm.fileExists(atPath: missing.path),
        "他スペースのキャッシュを使わず、新規作成もしない")
    try fm.createSymbolicLink(at: missing, withDestinationURL: profile)
    check(Favicons.lookup(samples, profile: missing).isEmpty, "別プロファイルへのリンクをたどらない")

    let arc = base.appendingPathComponent("StorableSidebar.json")
    let images = base.appendingPathComponent("SidebarItemsFaviconCache", isDirectory: true)
    try fm.createDirectory(at: images, withIntermediateDirectories: false)
    let sidebar = """
        {"sidebar":{"containers":["c",{"items":["pinned",{"data":{"tab":{"savedURL":"https://example.test/"}}},"regular",{"data":{"tab":{"savedURL":"https://second.test/"}}}],"spaces":["s",{"title":"テスト","newContainerIDs":["pinned","pinned","unpinned","regular"]}]}]}}
        """
    try Data(sidebar.utf8).write(to: arc)
    let image = images.appendingPathComponent("8a4f12ef77f9e30413cabd15cf16c913")
    try green.write(to: image)
    try red.write(to: images.appendingPathComponent("af37d08ae228a87dc6b265fd1019c97d"))
    let groups = try BrowserImport.load(.arc, from: base)
    check(
        groups.first?.tabs.first?.pin?.icon == green && groups.first?.tabs.last?.pageIcon == red,
        "Arc の項目 ID と対応する画像を取り込む")
    let plain = try BrowserImport.load(.file, from: arc)
    check(
        plain.first?.tabs.count == 2 && plain.first?.tabs.compactMap(\.displayIcon).isEmpty == true,
        "ファイル選択では周辺の画像を検索しない")
    try Data([1, 2, 3]).write(to: image)
    let malformed = try BrowserImport.load(.arc, from: base)
    check(
        malformed.first?.tabs.count == 2 && malformed.first?.tabs.first?.displayIcon == nil, "壊れた画像があっても取り込みを続ける")
    try fm.removeItem(at: image)
    try fm.createSymbolicLink(
        at: image, withDestinationURL: images.appendingPathComponent("af37d08ae228a87dc6b265fd1019c97d"))
    check(Favicons.arcImage(itemID: "pinned", directory: images) == nil, "画像のリンク先を開かない")
}

import AppKit
import CryptoKit
import Foundation
import ImageIO
import SQLite3

@MainActor
final class FaviconImageCache {
    static let shared = FaviconImageCache()
    private let cache = NSCache<NSData, NSImage>()

    init(countLimit: Int = 256, totalCostLimit: Int = 8 * 1024 * 1024) {
        cache.countLimit = countLimit
        cache.totalCostLimit = totalCostLimit
    }

    func image(for data: Data?) -> NSImage? {
        guard let data, !data.isEmpty else { return nil }
        let key = data as NSData
        if let cached = cache.object(forKey: key) { return cached }
        guard let decoded = NSImage(data: data) else { return nil }
        let pixelBytes = max(1, Int(decoded.size.width * decoded.size.height * 4))
        cache.setObject(decoded, forKey: key, cost: data.count + pixelBytes)
        return decoded
    }

    func clear() {
        cache.removeAllObjects()
    }
}

enum Favicons {
    static func validPNG(_ data: Data) -> Bool {
        autoreleasepool {
            guard data.count <= 131072, data.starts(with: [137, 80, 78, 71, 13, 10, 26, 10]),
                let source = CGImageSourceCreateWithData(data as CFData, nil),
                CGImageSourceGetCount(source) == 1,
                let info = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
                let width = info[kCGImagePropertyPixelWidth] as? Int,
                let height = info[kCGImagePropertyPixelHeight] as? Int,
                (1...128).contains(width), (1...128).contains(height)
            else { return false }
            return CGImageSourceCreateImageAtIndex(source, 0, nil) != nil
        }
    }

    // Arc の既存キャッシュのファイル名は、URL ではなくサイドバー項目 ID の MD5。
    static func arcImage(itemID: String, directory: URL) -> Data? {
        guard !itemID.isEmpty, itemID.utf8.count <= 512,
            let dir = try? directory.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
            dir.isDirectory == true, dir.isSymbolicLink == false
        else { return nil }
        let name = Insecure.MD5.hash(data: Data(itemID.utf8)).map { String(format: "%02x", $0) }.joined()
        let file = directory.appendingPathComponent(name)
        guard let info = try? file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]),
            info.isRegularFile == true, info.isSymbolicLink == false, let size = info.fileSize,
            (1...131072).contains(size), let data = try? Data(contentsOf: file), validPNG(data)
        else { return nil }
        return data
    }

    struct Match: Sendable {
        let id: UUID
        let address: String
        let image: Data

        func apply(to tab: inout Tab) {
            // 読み取りの間にタブが移動したときや、新しい画像が届いたときは上書きしない。
            guard tab.id == id, (tab.pin?.address ?? tab.address) == address, tab.displayIcon == nil else {
                return
            }
            if tab.pinned {
                tab.pin?.icon = image
            } else {
                tab.pageIcon = image
            }
        }
    }

    static func lookup(_ tabs: [Tab], profile: URL) -> [Match] {
        let candidates = tabs.filter { $0.bookmarkID == nil && $0.displayIcon == nil }
        let path = profile.appendingPathComponent("Favicons")
        guard !candidates.isEmpty,
            (try? profile.resourceValues(forKeys: [.isSymbolicLinkKey]))?.isSymbolicLink == false,
            let info = try? path.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
            info.isRegularFile == true, info.isSymbolicLink == false
        else { return [] }

        // Nagi の対象スペースだけを読み取る。ロック中・形式の違うキャッシュは使わない。
        var db: OpaquePointer?
        let status = sqlite3_open_v2(
            path.path, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_PRIVATECACHE | SQLITE_OPEN_NOFOLLOW, nil)
        defer { sqlite3_close(db) }
        guard status == SQLITE_OK else { return [] }
        let query = """
            SELECT b.image_data FROM icon_mapping m JOIN favicon_bitmaps b ON b.icon_id=m.icon_id
            WHERE m.page_url IN (?1, ?2, ?3)
              AND length(b.image_data) BETWEEN 1 AND 131072
              AND b.width BETWEEN 1 AND 128 AND b.height BETWEEN 1 AND 128
            ORDER BY m.page_url=?1 DESC, m.page_url=?2 DESC, abs(b.width-32), b.last_updated DESC LIMIT 6
            """
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, query, -1, &statement, nil) == SQLITE_OK else { return [] }
        defer { sqlite3_finalize(statement) }
        var found = [String: Data]()
        return candidates.compactMap { tab in
            guard !Task.isCancelled else { return nil }
            let address = tab.pin?.address ?? tab.address
            if let image = found[address] { return Match(id: tab.id, address: address, image: image) }
            guard let root = Address.origin(address) else { return nil }
            // 完全一致、ページ内リンクを除いた URL、同じサイトのルートの順で探す。
            let page = String(address.prefix { $0 != "#" })
            sqlite3_reset(statement)
            let copy = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
            guard sqlite3_bind_text(statement, 1, address, -1, copy) == SQLITE_OK,
                sqlite3_bind_text(statement, 2, page, -1, copy) == SQLITE_OK,
                sqlite3_bind_text(statement, 3, root, -1, copy) == SQLITE_OK
            else { return nil }
            while sqlite3_step(statement) == SQLITE_ROW {
                guard let bytes = sqlite3_column_blob(statement, 0) else { continue }
                let size = Int(sqlite3_column_bytes(statement, 0))
                guard (1...131072).contains(size) else { continue }
                let data = Data(bytes: bytes, count: size)
                if validPNG(data) {
                    found[address] = data
                    return Match(id: tab.id, address: address, image: data)
                }
            }
            return nil
        }
    }
}

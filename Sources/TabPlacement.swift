import CoreGraphics
import Foundation

// スクロール領域の外に残った行を、別の領域のドロップ先として扱わない。
struct SidebarFrame: Equatable {
    enum Item: Equatable {
        case rail, outside, spaceStrip
        case space(UUID)
        case pins, pinRows, feed, tabHeading, newTabButton
        case folder(String)
        case bookmarkRows
        case bookmarkFolder(String?)
        case bookmark(UUID, folder: String?)
        case tab(UUID, pinned: Bool)
        case pull(String)
    }
    let item: Item
    let rect: CGRect

    static func hit(_ point: CGPoint, in frames: [Self]) -> Self? {
        if let rail = frames.first(where: { $0.item == .rail }), !rail.rect.contains(point) {
            return Self(item: .outside, rect: .zero)
        }
        let hits = frames.filter { $0.rect.contains(point) }
        if hits.contains(where: { $0.item == .spaceStrip }) {
            return hits.first {
                if case .space = $0.item { return true }
                return false
            }
        }
        if let area = hits.first(where: { $0.item == .pins }) {
            guard hits.contains(where: { $0.item == .pinRows }) else { return area }
            return hits.first { candidate in
                switch candidate.item {
                case .tab(_, true), .folder: return true
                default: return false
                }
            } ?? area
        }
        let inTree = hits.contains { $0.item == .bookmarkRows }
        if let frame = hits.first(where: {
            switch $0.item {
            case .bookmarkFolder(nil): return true
            case .bookmark, .bookmarkFolder: return inTree
            default: return false
            }
        }) {
            return frame
        }
        guard let feed = hits.first(where: { $0.item == .feed }) else { return nil }
        if hits.contains(where: { $0.item == .newTabButton }) { return nil }
        if let row = hits.first(where: {
            switch $0.item {
            case .tab(_, false), .pull, .tabHeading: return true
            default: return false
            }
        }) {
            return row
        }
        // 通常タブの下の余白にも落とせる。上にある PR 欄は含めない。
        let top = frames.compactMap { frame -> CGFloat? in
            guard frame.rect.intersects(feed.rect) else { return nil }
            switch frame.item {
            case .tabHeading, .tab(_, false): return frame.rect.minY
            default: return nil
            }
        }.min()
        guard let top, point.y >= top else { return nil }
        let area = CGRect(x: feed.rect.minX, y: top, width: feed.rect.width, height: feed.rect.maxY - top)
        return Self(item: .tabHeading, rect: feed.rect.intersection(area))
    }
}

enum TabPlacement: Equatable {
    case assign(UUID, pinned: Bool, folder: String?)
    case move(UUID, to: UUID)
    case pinPull(String)
    case fileBookmark(UUID, String?)
    case bookmarkPin(UUID, String?)
    case movePin(UUID, toSpace: UUID)
    case openWindow(UUID)

    init?(source: SidebarFrame.Item, target: SidebarFrame.Item) {
        switch (source, target) {
        case (.tab(let id, true), .bookmarkFolder(let path)), (.tab(let id, true), .bookmark(_, let path)):
            self = .bookmarkPin(id, path)
        case (.tab(let id, true), .space(let space)):
            self = .movePin(id, toSpace: space)
        case (.tab(let id, true), .outside):
            self = .openWindow(id)
        case (.bookmark(let id, _), .bookmarkFolder(let path)):
            self = .fileBookmark(id, path)
        case (.tab(let id, _), .tab(let other, _)) where id != other:
            self = .move(id, to: other)
        case (.tab(let id, _), .pins):
            self = .assign(id, pinned: true, folder: nil)
        case (.tab(let id, _), .folder(let folder)):
            self = .assign(id, pinned: true, folder: folder)
        case (.tab(let id, true), .tabHeading):
            self = .assign(id, pinned: false, folder: nil)
        case (.pull(let url), .pins), (.pull(let url), .tab(_, true)):
            self = .pinPull(url)
        default:
            return nil
        }
    }
}

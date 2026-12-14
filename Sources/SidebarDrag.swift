import SwiftUI

private struct FramePreference: PreferenceKey {
    static let defaultValue: [SidebarFrame] = []
    static func reduce(value: inout [SidebarFrame], nextValue: () -> [SidebarFrame]) {
        value.append(contentsOf: nextValue())
    }
}

extension View {
    func sidebarItem(_ item: SidebarFrame.Item) -> some View {
        background {
            GeometryReader { proxy in
                Color.clear.preference(
                    key: FramePreference.self,
                    value: [SidebarFrame(item: item, rect: proxy.frame(in: .named("sidebar")))])
            }.allowsHitTesting(false)
        }
    }
}

struct SidebarDrag: ViewModifier {
    @ObservedObject var browser: Browser
    @GestureState private var pointer: DragGesture.Value?
    @State private var frames: [SidebarFrame] = []
    @State private var start: (space: UUID, item: SidebarFrame.Item?)?

    func body(content: Content) -> some View {
        content
            .coordinateSpace(.named("sidebar"))
            .onPreferenceChange(FramePreference.self) { frames = $0 }
            .simultaneousGesture(
                DragGesture(minimumDistance: 5, coordinateSpace: .named("sidebar"))
                    .updating($pointer) { value, state, _ in state = value }
                    .onChanged { value in
                        if start == nil {
                            start = (browser.space.id, SidebarFrame.hit(value.startLocation, in: frames)?.item)
                        }
                    }
                    .onEnded { value in
                        defer { start = nil }
                        guard let (placement, _) = destination(value) else { return }
                        switch placement {
                        case .assign(let id, let pinned, let folder):
                            browser.assign(id, pinned: pinned, folder: folder)
                        case .move(let id, let target):
                            browser.drop(id, on: target)
                        case .bookmarkPin(let id, let path):
                            browser.movePinToBookmarks(id, target: .folder(path))
                        case .movePin(let id, let space):
                            browser.movePin(id, to: space)
                        case .openWindow(let id):
                            browser.openPinWindow(id)
                        case .fileBookmark(let id, let path):
                            if var link = browser.space.savedLinks.first(where: { $0.id == id }) {
                                link.folder = path
                                _ = browser.saveBookmark(link)
                            }
                        case .pinPull(let url):
                            browser.pinURL(url)
                        }
                    }
            )
            .onChange(of: pointer == nil) {
                if pointer == nil { start = nil }
            }
            .overlay {
                if let pointer, let source = start?.item {
                    feedback(pointer, source: source)
                        .allowsHitTesting(false).accessibilityHidden(true)
                }
            }
    }

    private func destination(_ value: DragGesture.Value) -> (TabPlacement, CGRect)? {
        // ドラッグ中に PR の更新で並びが変わっても、つかんだ項目だけを動かす。
        guard let start, start.space == browser.space.id, let source = start.item,
            let target = SidebarFrame.hit(value.location, in: frames),
            let placement = TabPlacement(source: source, target: target.item)
        else { return nil }
        if case .movePin(_, let space) = placement, space == start.space { return nil }
        return (placement, target.rect)
    }

    @ViewBuilder private func feedback(_ value: DragGesture.Value, source: SidebarFrame.Item) -> some View {
        let theme = browser.space.palette
        let drop = destination(value)
        if let (_, rect) = drop, !rect.isEmpty {
            RoundedRectangle(cornerRadius: 10)
                .fill(theme.accent.opacity(0.16))
                .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(theme.accent, lineWidth: 1.5))
                .frame(width: rect.width, height: rect.height).position(x: rect.midX, y: rect.midY)
        }
        if let (name, icon) = label(source, drop?.0) {
            let bottom = frames.first { $0.item == .rail }?.rect.maxY ?? .infinity
            let offset: CGFloat = value.location.y + 48 > bottom ? -32 : 26
            Label(name, systemImage: icon).lineLimit(1).font(.system(size: 12, weight: .medium))
                .foregroundStyle(theme.rail).padding(.horizontal, 12).frame(maxWidth: 182).frame(height: 30)
                .background(theme.accent, in: RoundedRectangle(cornerRadius: 9))
                .shadow(color: .black.opacity(0.18), radius: 5, y: 3)
                .position(
                    x: min(172, max(96, value.location.x)), y: min(bottom - 18, max(18, value.location.y + offset))
                )
        }
    }

    private func label(_ source: SidebarFrame.Item, _ placement: TabPlacement?) -> (String, String)? {
        if case .tab(_, true) = source {
            switch placement {
            case .openWindow:
                return ("別ウインドウで開く", "arrow.up.right.square")
            case .movePin(_, let id):
                if let space = browser.session.spaces.first(where: { $0.id == id }) {
                    return (space.name + " に移動", space.palette.symbol)
                }
            case .bookmarkPin(_, let path):
                if let path { return (path + " に移動", "folder.fill") }
                return ("ブックマークに移動", "bookmark.fill")
            case .assign(_, false, _):
                return ("ピン留めを解除", "pin.slash")
            case .move(_, let target):
                if browser.space.tabs.first(where: { $0.id == target })?.regular == true {
                    return ("ピン留めを解除", "pin.slash")
                }
            default: break
            }
        }
        guard let name = title(source) else { return nil }
        if case .bookmark = source { return (name, "bookmark.fill") }
        return (name, "pin.fill")
    }

    private func title(_ item: SidebarFrame.Item) -> String? {
        switch item {
        case .bookmark(let id, _): return browser.space.savedLinks.first(where: { $0.id == id })?.label
        case .tab(let id, _): return browser.space.tabs.first(where: { $0.id == id })?.pinLabel
        case .pull(let url):
            return (browser.feed.mine + browser.feed.requested).first(where: { $0.url == url })?.title
        default: return nil
        }
    }
}

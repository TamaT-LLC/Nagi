import Combine
import Foundation

struct Download: Identifiable {
    enum Phase: String, Decodable { case running, done, canceled, failed }
    struct Progress: Decodable {
        let number: UInt
        let path: String
        let received: Int64
        let total: Int64
        let state: Phase
    }
    var id = UUID()
    let spaceID: UUID
    let tabID: UUID
    var progress: Progress
    var name: String { URL(fileURLWithPath: progress.path).lastPathComponent }
    var active: Bool { progress.state == .running }
}

@MainActor
final class HoverLinkStore: ObservableObject {
    @Published private(set) var link = ""
    private var links: [UUID: String] = [:]
    private var activeTabID: UUID?

    func setActiveTab(_ id: UUID?) {
        activeTabID = id
        let next = id.flatMap { links[$0] } ?? ""
        if link != next { link = next }
    }

    func update(tabID: UUID, link value: String) {
        if value.isEmpty {
            links.removeValue(forKey: tabID)
        } else {
            links[tabID] = value
        }
        if tabID == activeTabID && link != value {
            link = value
        }
    }

    func remove(tabID: UUID) {
        links.removeValue(forKey: tabID)
        if tabID == activeTabID && !link.isEmpty {
            link = ""
        }
    }
}

@MainActor
final class ClockStore: ObservableObject {
    @Published private(set) var now = Date()

    func update(_ date: Date = Date()) {
        now = date
    }
}

@MainActor
final class DownloadStore: ObservableObject {
    static let maxCompletedEntries = 200

    @Published private(set) var items: [Download] = []
    @Published private(set) var activeSpaceIDs: Set<UUID> = []
    @Published private(set) var activeTabIDs: Set<UUID> = []

    var hasActiveDownloads: Bool { !activeTabIDs.isEmpty }
    var activeTabs: Set<UUID> { activeTabIDs }

    func downloads(in spaceID: UUID) -> [Download] {
        items.filter { $0.spaceID == spaceID }
    }

    func hasActiveDownload(in spaceID: UUID) -> Bool {
        activeSpaceIDs.contains(spaceID)
    }

    func hasActiveDownload(for tabID: UUID) -> Bool {
        activeTabIDs.contains(tabID)
    }

    func firstActive(for tabID: UUID? = nil) -> Download? {
        tabID.flatMap { id in items.first(where: { $0.active && $0.tabID == id }) }
            ?? items.first(where: \.active)
    }

    func first(in tabs: Set<UUID>) -> Download? {
        items.first { tabs.contains($0.tabID) }
    }

    func upsert(spaceID: UUID, tabID: UUID, progress: Download.Progress) {
        if let index = items.firstIndex(where: { $0.tabID == tabID && $0.progress.number == progress.number }) {
            items[index].progress = progress
        } else {
            items.insert(Download(spaceID: spaceID, tabID: tabID, progress: progress), at: 0)
        }
        trimCompleted()
        syncActiveSets()
    }

    @discardableResult
    func markTabFailed(_ tabID: UUID) -> Bool {
        var changed = false
        for index in items.indices where items[index].tabID == tabID && items[index].active {
            let previous = items[index].progress
            items[index].progress = .init(
                number: previous.number, path: previous.path, received: previous.received,
                total: previous.total, state: .failed)
            changed = true
        }
        if changed {
            trimCompleted()
            syncActiveSets()
        }
        return changed
    }

    func clearFinished(in spaceID: UUID) {
        items.removeAll { $0.spaceID == spaceID && !$0.active }
    }

    func removeAll(in spaceID: UUID) {
        items.removeAll { $0.spaceID == spaceID }
        syncActiveSets()
    }

    private func trimCompleted() {
        var finishedCount = 0
        var keep = [Download]()
        keep.reserveCapacity(items.count)
        for item in items {
            if item.active {
                keep.append(item)
            } else if finishedCount < Self.maxCompletedEntries {
                keep.append(item)
                finishedCount += 1
            }
        }
        if keep.count != items.count {
            items = keep
        }
    }

    private func syncActiveSets() {
        var spaces = Set<UUID>()
        var tabs = Set<UUID>()
        for item in items where item.active {
            spaces.insert(item.spaceID)
            tabs.insert(item.tabID)
        }
        if activeSpaceIDs != spaces { activeSpaceIDs = spaces }
        if activeTabIDs != tabs { activeTabIDs = tabs }
    }
}

@MainActor
final class SidebarPeekState: ObservableObject {
    @Published var isPeeking = false
    @Published var isDocked: Bool
    @Published var isFullScreen = false
    @Published var isBusy = false

    init(docked: Bool) {
        self.isDocked = docked
    }

    var isVisible: Bool { isPeeking && !isDocked && !isFullScreen }
}

import Foundation

// Chromium の Session_* のうち、ウインドウ・タブと選択中のナビゲーションだけを復元する。
enum SavedTabs {
    private struct State {
        var window: Int?
        var position = Int.max
        var selected = 0
        var pinned = false
        var pages: [Int: (String, String)] = [:]
    }

    static func parse(_ data: Data) throws -> [Tab] {
        var states = [Int: State]()
        var offset = 8
        var end = data.count
        func int(_ i: Int) -> Int {
            guard i + 4 <= end else { return -1 }
            return data.withUnsafeBytes {
                Int(Int32(littleEndian: $0.loadUnaligned(fromByteOffset: i, as: Int32.self)))
            }
        }
        guard data.starts(with: "SNSS".utf8), [1, 3].contains(int(4)) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        while offset < data.count {
            guard offset + 3 <= data.count else { throw CocoaError(.fileReadCorruptFile) }
            let length = Int(data[offset]) + Int(data[offset + 1]) * 256
            let kind = data[offset + 2]
            let start = offset + 3
            end = offset + 2 + length
            guard length > 0, end <= data.count else { throw CocoaError(.fileReadCorruptFile) }
            offset = end
            let a = int(start)
            let b = int(start + 4)
            guard a >= 0 else { continue }
            switch kind {
            case 0 where b >= 0: states[b, default: State()].window = a
            case 2: states[a, default: State()].position = b
            case 6 where b >= 0:
                let index = int(start + 8)
                let size = int(start + 12)
                let first = start + 16
                guard index >= 0, size >= 0, first + size <= end else { continue }
                let url = String(decoding: data[first..<(first + size)], as: UTF8.self)
                let titleOffset = first + (size + 3) / 4 * 4
                let count = int(titleOffset)
                var title = ""
                if count > 0, titleOffset + 4 + 2 * count <= end {
                    title =
                        String(
                            data: data[(titleOffset + 4)..<(titleOffset + 4 + 2 * count)],
                            encoding: .utf16LittleEndian) ?? ""
                }
                states[b, default: State()].pages[index] = (url, title)
            case 7: states[a, default: State()].selected = b
            case 12 where start + 4 < end: states[a, default: State()].pinned = data[start + 4] != 0
            case 16: states[a] = nil
            case 17: states = states.filter { $0.value.window != a }
            case 5, 11, 24:
                guard var tab = states[a], b >= 0 else { continue }
                let lower = kind == 11 ? 0 : b
                let count = kind == 24 ? int(start + 8) : (kind == 11 ? b : Int(Int32.max))
                guard count > 0 else { continue }
                let upper = lower + count
                var pages = [Int: (String, String)]()
                for (i, page) in tab.pages {
                    if i < lower { pages[i] = page } else if i >= upper { pages[i - count] = page }
                }
                tab.pages = pages
                if tab.selected >= upper {
                    tab.selected -= count
                } else if tab.selected >= lower {
                    tab.selected = max(0, lower - 1)
                }
                states[a] = tab
            default: break
            }
        }
        var group = ImportGroup(name: "")
        for (_, tab) in states.sorted(by: {
            ($0.value.window ?? 0, $0.value.position, $0.key) < ($1.value.window ?? 0, $1.value.position, $1.key)
        }) {
            guard tab.window != nil, let page = tab.pages[tab.selected] else { continue }
            group.add(page.0, title: page.1, pinned: tab.pinned)
        }
        return group.tabs
    }
}

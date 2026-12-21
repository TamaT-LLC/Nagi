import SwiftUI

struct QuickOpen: View {
    @ObservedObject var browser: Browser
    @State private var input = ""
    @State private var selection: Int?
    @FocusState private var focused: Bool

    private struct Entry: Identifiable {
        var id: String
        var title: String
        var detail: String
        var icon: String
        var bookmarkIcon: Data?
        var action: () -> Void
    }

    private var entries: [Entry] {
        let term = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return [] }
        var matches = [Entry]()
        let tabs = browser.space.tabs.filter { $0.bookmarkID == nil }.sorted { $0.viewed > $1.viewed }
        for tab in tabs
        where [tab.label, tab.address, tab.pinLabel, tab.pin?.address ?? ""].contains(where: {
            $0.localizedCaseInsensitiveContains(term)
        }) {
            matches.append(
                Entry(
                    id: tab.id.uuidString, title: tab.pinLabel, detail: tab.host,
                    icon: tab.pinned ? "pin.fill" : "square.on.square"
                ) {
                    browser.select(tab.id)
                })
            if matches.count == 4 { break }
        }
        if matches.count < 4 {
            for link in browser.space.savedLinks where link.matches(term) {
                guard
                    !matches.contains(where: { entry in
                        tabs.contains { $0.id.uuidString == entry.id && $0.address == link.address }
                    })
                else { continue }
                matches.append(
                    Entry(
                        id: link.id.uuidString, title: link.label, detail: link.folder ?? "ブックマーク",
                        icon: "bookmark", bookmarkIcon: link.icon
                    ) {
                        browser.openBookmark(link)
                    })
                if matches.count == 4 { break }
            }
        }
        var seen = Set<String>()
        for pr in browser.feed.mine + browser.feed.requested {
            let detail = pr.repo + " #" + String(pr.number)
            guard matches.count < 4, seen.insert(pr.url).inserted,
                (pr.title + " " + detail).localizedCaseInsensitiveContains(term),
                !matches.contains(where: { $0.id == browser.space.matches(pr.url)?.uuidString })
            else { continue }
            matches.append(
                Entry(id: pr.url, title: pr.title, detail: detail, icon: "arrow.triangle.branch") {
                    browser.openPull(pr)
                })
        }
        return matches
    }

    var body: some View {
        let theme = browser.space.palette
        let options = entries
        HStack(spacing: 12) {
            Image(systemName: "magnifyingglass").font(.system(size: 17, weight: .medium))
            TextField("", text: $input, prompt: Text("検索、または URL を入力").foregroundColor(theme.ink.opacity(0.64)))
                .textFieldStyle(.plain).font(.system(size: 15)).focused($focused)
                .onSubmit { submit(options) }
                .onChange(of: input) { selection = nil }
                .onKeyPress(.downArrow) {
                    guard !options.isEmpty else { return .ignored }
                    selection = min(options.count - 1, (selection ?? -1) + 1)
                    return .handled
                }
                .onKeyPress(.upArrow) {
                    guard let s = selection else { return .ignored }
                    selection = s > 0 ? s - 1 : nil
                    return .handled
                }
                .onExitCommand {
                    if !input.isEmpty {
                        input = ""
                    } else {
                        focused = false
                        if let last = browser.space.lastOpen {
                            browser.select(last.id)
                        }
                    }
                }
                .accessibilityLabel("新しいタブの検索")
            if input.isEmpty {
                Text("⌘ T").font(.system(size: 12, weight: .medium)).padding(.horizontal, 7).padding(.vertical, 4)
                    .background(theme.ink.opacity(0.07), in: RoundedRectangle(cornerRadius: 6))
            } else {
                Button {
                    submit(options)
                } label: {
                    Image(systemName: "arrow.right.circle.fill").font(.title2)
                }
                .buttonStyle(.plain).accessibilityLabel("開く")
            }
        }
        .padding(.horizontal, 18).frame(height: 54)
        .background(.white.opacity(focused ? 0.98 : 0.79), in: RoundedRectangle(cornerRadius: 17))
        .overlay(RoundedRectangle(cornerRadius: 17).stroke(.white.opacity(0.87), lineWidth: 1))
        .contentShape(Rectangle()).onTapGesture { focused = true }
        .overlay(alignment: .top) {
            if !options.isEmpty {
                VStack(spacing: 2) {
                    ForEach(Array(options.enumerated()), id: \.element.id) { i, item in
                        Button(action: item.action) {
                            HStack(spacing: 10) {
                                if let data = item.bookmarkIcon {
                                    BookmarkIcon(data: data).frame(width: 18)
                                } else {
                                    Image(systemName: item.icon).frame(width: 18)
                                }
                                Text(item.title).lineLimit(1)
                                Spacer(minLength: 6)
                                Text(item.detail).font(.caption).lineLimit(1).truncationMode(.middle)
                                    .foregroundStyle(theme.ink.opacity(0.72)).frame(
                                        maxWidth: 160, alignment: .trailing)
                            }.padding(.horizontal, 10).frame(height: 38).contentShape(Rectangle())
                                .background(
                                    theme.ink.opacity(selection == i ? 0.11 : 0),
                                    in: RoundedRectangle(cornerRadius: 9))
                        }.buttonStyle(.plain).onHover { over in
                            if over { selection = i } else if selection == i { selection = nil }
                        }
                    }
                }.padding(6).background(.white.opacity(0.96), in: RoundedRectangle(cornerRadius: 15))
                    .offset(y: 62)
            }
        }
        .environment(\.colorScheme, .light)
        .shadow(color: theme.ink.opacity(0.13), radius: 18, y: 6)
        .onAppear { if browser.homeRequest != 0 { focused = true } }
        .onChange(of: browser.homeRequest) {
            input = ""
            focused = true
        }
        .onChange(of: browser.space.id) {
            input = ""
            focused = false
        }
    }

    private func submit(_ options: [Entry]) {
        if let selection, options.indices.contains(selection) {
            options[selection].action()
        } else {
            _ = browser.navigate(input)
        }
    }
}

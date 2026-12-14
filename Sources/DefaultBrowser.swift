import AppKit
import Combine

@MainActor
final class DefaultBrowser: ObservableObject {
    enum Phase { case ready, requesting, cancelled, unconfirmed }

    private static let schemes = ["http", "https"]
    private let application: URL
    private let handler: (String) -> URL?
    private let assign: @MainActor (URL, String) async throws -> Void
    @Published private var handlers: [String: URL] = [:]
    @Published private(set) var phase = Phase.ready

    init(
        application: URL = Bundle.main.bundleURL,
        handler: @escaping (String) -> URL? = { scheme in
            guard let url = URL(string: "\(scheme)://example.invalid/") else { return nil }
            return NSWorkspace.shared.urlForApplication(toOpen: url)
        },
        assign: @escaping @MainActor (URL, String) async throws -> Void = { app, scheme in
            try await NSWorkspace.shared.setDefaultApplication(at: app, toOpenURLsWithScheme: scheme)
        }
    ) {
        self.application = Self.bundleURL(application)
        self.handler = handler
        self.assign = assign
        refresh()
    }

    private static func bundleURL(_ url: URL) -> URL {
        URL(fileURLWithPath: url.resolvingSymlinksInPath().path, isDirectory: true)
    }

    var isDefault: Bool { Self.schemes.allSatisfy { handlers[$0] == application } }
    var canRequest: Bool { !isDefault && phase != .requesting }
    var menuTitle: String {
        if phase == .requesting { return "デフォルトブラウザを確認中…" }
        return isDefault ? "デフォルトブラウザに設定済み" : "デフォルトブラウザに設定…"
    }

    var currentName: String {
        func name(_ scheme: String) -> String {
            guard let url = handlers[scheme] else { return "不明" }
            return url.deletingPathExtension().lastPathComponent
        }
        if handlers["http"] == handlers["https"] { return name("http") }
        return "HTTP は \(name("http"))、HTTPS は \(name("https"))"
    }

    func refresh() {
        var current = [String: URL]()
        for scheme in Self.schemes { current[scheme] = handler(scheme).map(Self.bundleURL) }
        guard current != handlers else { return }
        handlers = current
        if phase != .requesting { phase = .ready }
    }

    func request() async {
        guard phase != .requesting else { return }
        refresh()
        guard !isDefault else { return }
        phase = .requesting
        do {
            // macOS が両方をまとめて変更した場合や、最初の確認が通らなかった場合は再度求めない。
            for scheme in Self.schemes where handlers[scheme] != application {
                try await assign(application, scheme)
                refresh()
                guard handlers[scheme] == application else { break }
            }
            phase = isDefault ? .ready : .unconfirmed
        } catch {
            refresh()
            let error = error as NSError
            let cancelled =
                (error.domain == NSCocoaErrorDomain && error.code == NSUserCancelledError)
                || (error.domain == NSOSStatusErrorDomain && error.code == userCanceledErr)
            phase = isDefault ? .ready : (cancelled ? .cancelled : .unconfirmed)
        }
    }
}

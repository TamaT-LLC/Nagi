import Foundation

struct Engine: Equatable, Comparable {
    let name: String
    let chromium: String
    private let revision: [Int]

    init?(_ string: String) {
        let pattern =
            #"^[0-9]{1,8}\.[0-9]{1,8}\.[0-9]{1,8}\+g[0-9a-f]{7,40}\+chromium-[0-9]{1,8}\.[0-9]{1,8}\.[0-9]{1,8}\.[0-9]{1,8}$"#
        guard string.utf8.count < 128, !string.contains(where: { $0.isWhitespace }),
            string.range(of: pattern, options: .regularExpression) != nil
        else { return nil }
        let cef = string.prefix { $0 != "+" }.split(separator: ".").compactMap { Int($0) }
        let chrome = String(string.split(separator: "-").last ?? "")
        let numbers = chrome.split(separator: ".").compactMap { Int($0) }
        guard cef.count == 3, numbers.count == 4, cef.first == numbers.first else { return nil }
        self.name = string
        self.chromium = chrome
        self.revision = numbers + cef
    }

    static func < (lhs: Self, rhs: Self) -> Bool { lhs.revision.lexicographicallyPrecedes(rhs.revision) }

    static var current: Engine? {
        (Bundle.main.object(forInfoDictionaryKey: "NagiCEFVersion") as? String).flatMap(Engine.init)
    }
}

struct EngineRelease {
    let engine: Engine
    let file: String
    let sha1: String
    let bytes: Int

    private struct Catalogue: Decodable {
        struct Binary: Decodable {
            var name: String
            var type: String
            var sha1: String
            var size: Int
        }
        struct Entry: Decodable {
            var channel: String
            var cefVersion: String
            var chromiumVersion: String
            var files: [Binary]
        }
        struct Platform: Decodable { var versions: [Entry] }
        var macosarm64: Platform
    }

    static func latest(in data: Data) throws -> EngineRelease {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let entries = try decoder.decode(Catalogue.self, from: data).macosarm64.versions
        var best: EngineRelease?
        // 公開日順の先頭が旧系列の保守版になることがあるため、数値で比較する。
        for entry in entries where entry.channel == "stable" {
            guard let version = Engine(entry.cefVersion), version.chromium == entry.chromiumVersion,
                best.map({ version > $0.engine }) ?? true
            else { continue }
            let expected = "cef_binary_\(version.name)_macosarm64.tar.bz2"
            guard let file = entry.files.first(where: { $0.type == "standard" && $0.name == expected }),
                file.size > 0, file.sha1.count == 40, file.sha1.allSatisfy({ $0.isASCII && $0.isHexDigit })
            else { continue }
            best = EngineRelease(engine: version, file: expected, sha1: file.sha1.lowercased(), bytes: file.size)
        }
        guard let best else { throw URLError(.cannotParseResponse) }
        return best
    }

    static func fetch() async throws -> EngineRelease {
        let address = URL(string: "https://cef-builds.spotifycdn.com/index.json")!
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 18
        configuration.timeoutIntervalForResource = 45
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        let client = URLSession(configuration: configuration)
        defer { client.finishTasksAndInvalidate() }
        let (data, response) = try await client.data(from: address)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200, http.url == address,
            data.count <= 64 * 1024 * 1024
        else { throw URLError(.badServerResponse) }
        return try latest(in: data)
    }
}

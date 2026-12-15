import Combine
import CryptoKit
import Foundation

struct AppRelease: Equatable, Sendable {
    static let repository = "TamaT-LLC/Nagi"
    static let latestAPIURL = URL(string: "https://api.github.com/repos/TamaT-LLC/Nagi/releases/latest")!
    static let releasesPageURL = URL(string: "https://github.com/TamaT-LLC/Nagi/releases")!
    static let maxAPISize = 1_048_576
    static let maxChecksumSize = 65_536
    static let maxDMGSize: Int64 = 1_073_741_824

    let version: AppVersion
    let tag: String
    let pageURL: URL
    let dmgName: String
    let dmgURL: URL
    let dmgSize: Int64
    let dmgDigest: String?
    let checksumURL: URL?
    let checksumSize: Int64?
    let notes: String

    private struct Payload: Decodable {
        struct Asset: Decodable {
            var name: String
            var size: Int64
            var browserDownloadUrl: String
            var digest: String?
        }
        var tagName: String
        var htmlUrl: String
        var draft: Bool
        var prerelease: Bool
        var body: String?
        var assets: [Asset]
    }

    static func isAllowedAPIURL(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https",
            url.host?.lowercased() == "api.github.com",
            url.port == nil || url.port == 443,
            url.user == nil, url.password == nil
        else { return false }
        return true
    }

    static func isAllowedDownloadURL(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https",
            let host = url.host?.lowercased(), !host.isEmpty,
            url.port == nil || url.port == 443,
            url.user == nil, url.password == nil,
            !host.contains("..")
        else { return false }
        if host == "github.com" { return true }
        let suffix = ".githubusercontent.com"
        guard host.hasSuffix(suffix) else { return false }
        let prefix = host.dropLast(suffix.count)
        return !prefix.isEmpty && !prefix.hasPrefix(".") && !prefix.hasSuffix(".")
    }

    static func isAllowedReleasePageURL(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https",
            url.host?.lowercased() == "github.com",
            url.port == nil || url.port == 443,
            url.user == nil, url.password == nil
        else { return false }
        return url.path.hasPrefix("/\(repository)/releases/")
    }

    static func isAllowedReleaseAssetURL(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https",
            url.host?.lowercased() == "github.com",
            url.port == nil || url.port == 443,
            url.user == nil, url.password == nil
        else { return false }
        return url.path.hasPrefix("/\(repository)/releases/download/")
    }

    static func isValidSHA256Hex(_ value: String) -> Bool {
        value.count == 64 && value.allSatisfy { $0.isASCII && $0.isHexDigit }
    }

    static func parseSHA256Digest(_ raw: String?) -> String? {
        guard let raw else { return nil }
        guard raw.lowercased().hasPrefix("sha256:") else { return nil }
        let hex = String(raw.dropFirst("sha256:".count))
        guard isValidSHA256Hex(hex) else { return nil }
        return hex.lowercased()
    }

    static func parseSHA256Sums(_ text: String, for fileName: String) -> String? {
        var matched: String?
        for rawLine in text.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: CharacterSet(charactersIn: "\r"))
            if line.isEmpty { continue }
            guard line.count >= 67 else { continue }
            let hashEnd = line.index(line.startIndex, offsetBy: 64)
            let hash = String(line[..<hashEnd])
            guard isValidSHA256Hex(hash) else { continue }
            let sepEnd = line.index(hashEnd, offsetBy: 2)
            let separator = String(line[hashEnd..<sepEnd])
            guard separator == "  " || separator == " *" else { continue }
            let name = String(line[sepEnd...])
            guard name == fileName else { continue }
            let normalized = hash.lowercased()
            if let existing = matched, existing != normalized { return nil }
            matched = normalized
        }
        return matched
    }

    static func parse(data: Data) throws -> AppRelease {
        guard data.count <= maxAPISize else { throw UpdateError.invalidRelease }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let payload: Payload
        do { payload = try decoder.decode(Payload.self, from: data) } catch {
            throw UpdateError.invalidRelease
        }
        guard !payload.draft, !payload.prerelease,
            let version = AppVersion(payload.tagName, requirePrefixV: true),
            let pageURL = URL(string: payload.htmlUrl), isAllowedReleasePageURL(pageURL)
        else { throw UpdateError.invalidRelease }

        let dmgName = "Nagi-\(version.raw)-macos-arm64.dmg"
        guard let dmg = payload.assets.first(where: { $0.name == dmgName }),
            dmg.size > 0, dmg.size <= maxDMGSize,
            let dmgURL = URL(string: dmg.browserDownloadUrl), isAllowedReleaseAssetURL(dmgURL)
        else { throw UpdateError.invalidRelease }

        let dmgDigest: String?
        if let rawDigest = dmg.digest, !rawDigest.isEmpty {
            guard let parsed = parseSHA256Digest(rawDigest) else { throw UpdateError.invalidRelease }
            dmgDigest = parsed
        } else {
            dmgDigest = nil
        }

        var checksumURL: URL?
        var checksumSize: Int64?
        if let sums = payload.assets.first(where: { $0.name == "SHA256SUMS" }) {
            guard sums.size > 0, sums.size <= maxChecksumSize,
                let url = URL(string: sums.browserDownloadUrl), isAllowedReleaseAssetURL(url)
            else { throw UpdateError.invalidRelease }
            checksumURL = url
            checksumSize = sums.size
        }

        guard dmgDigest != nil || checksumURL != nil else { throw UpdateError.missingChecksum }

        let rawNotes = payload.body ?? ""
        let sanitized = rawNotes.unicodeScalars.filter { scalar in
            !CharacterSet.controlCharacters.contains(scalar) || scalar == "\n" || scalar == "\t"
        }
        let notes = String(String.UnicodeScalarView(sanitized).prefix(4000))
            .trimmingCharacters(in: .whitespacesAndNewlines)

        return AppRelease(
            version: version,
            tag: payload.tagName,
            pageURL: pageURL,
            dmgName: dmgName,
            dmgURL: dmgURL,
            dmgSize: dmg.size,
            dmgDigest: dmgDigest,
            checksumURL: checksumURL,
            checksumSize: checksumSize,
            notes: notes)
    }
}

private final class RedirectGuard: NSObject, URLSessionTaskDelegate, Sendable {
    let allow: @Sendable (URL) -> Bool

    init(allow: @escaping @Sendable (URL) -> Bool) {
        self.allow = allow
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        guard let url = request.url, allow(url) else {
            completionHandler(nil)
            return
        }
        completionHandler(request)
    }
}

private final class StreamingDownloader: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let destination: URL
    private let expectedSize: Int64
    private let onProgress: @Sendable (Int64, Int64) -> Void
    private var handle: FileHandle?
    private var hasher = SHA256()
    private var received: Int64 = 0
    private var lastReported = Date.distantPast
    private var failure: Error?
    private var continuation: CheckedContinuation<String, Error>?
    private var started = false
    private var cancelled = false
    private var finished = false

    init(
        destination: URL,
        expectedSize: Int64,
        onProgress: @escaping @Sendable (Int64, Int64) -> Void
    ) {
        self.destination = destination
        self.expectedSize = expectedSize
        self.onProgress = onProgress
    }

    func start(url: URL, userAgent: String) async throws -> String {
        try Task.checkCancellation()
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        let configuration = UpdateNetwork.ephemeralConfiguration(requestTimeout: 30, resourceTimeout: 900)
        let session = URLSession(configuration: configuration, delegate: self, delegateQueue: queue)
        var request = URLRequest(url: url)
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        let task = session.dataTask(with: request)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                queue.addOperation {
                    if self.cancelled {
                        self.finished = true
                        session.invalidateAndCancel()
                        continuation.resume(throwing: UpdateError.cancelled)
                        return
                    }
                    self.continuation = continuation
                    self.started = true
                    task.resume()
                }
            }
        } onCancel: {
            queue.addOperation {
                self.cancelled = true
                if self.started {
                    session.invalidateAndCancel()
                }
            }
        }
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        guard let url = request.url, AppRelease.isAllowedDownloadURL(url) else {
            failure = UpdateError.network
            completionHandler(nil)
            task.cancel()
            return
        }
        completionHandler(request)
    }

    func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        guard let http = response as? HTTPURLResponse,
            http.statusCode == 200,
            let url = http.url, AppRelease.isAllowedDownloadURL(url)
        else {
            failure = UpdateError.network
            completionHandler(.cancel)
            return
        }
        if http.expectedContentLength > 0 && http.expectedContentLength != expectedSize {
            failure = UpdateError.sizeMismatch
            completionHandler(.cancel)
            return
        }
        let fm = FileManager.default
        if fm.fileExists(atPath: destination.path) { try? fm.removeItem(at: destination) }
        guard
            fm.createFile(
                atPath: destination.path, contents: nil, attributes: [.posixPermissions: 0o600]),
            let fileHandle = try? FileHandle(forWritingTo: destination)
        else {
            failure = UpdateError.installFailed("ダウンロード先のファイルを作成できません。")
            completionHandler(.cancel)
            return
        }
        handle = fileHandle
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard failure == nil, let handle else { return }
        received += Int64(data.count)
        if received > expectedSize || received > AppRelease.maxDMGSize {
            failure = UpdateError.sizeMismatch
            dataTask.cancel()
            return
        }
        do {
            try handle.write(contentsOf: data)
        } catch {
            failure = UpdateError.installFailed("空き容量不足のためダウンロードを完了できませんでした。")
            dataTask.cancel()
            return
        }
        hasher.update(data: data)
        let now = Date()
        if received == expectedSize || now.timeIntervalSince(lastReported) >= 0.08 {
            lastReported = now
            onProgress(received, expectedSize)
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        defer { session.finishTasksAndInvalidate() }
        try? handle?.close()
        handle = nil
        guard !finished else { return }
        finished = true
        if let failure {
            try? FileManager.default.removeItem(at: destination)
            continuation?.resume(throwing: failure)
            continuation = nil
            return
        }
        if let error {
            try? FileManager.default.removeItem(at: destination)
            let nsError = error as NSError
            if nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled {
                continuation?.resume(throwing: UpdateError.cancelled)
            } else {
                continuation?.resume(throwing: UpdateError.network)
            }
            continuation = nil
            return
        }
        guard received == expectedSize else {
            try? FileManager.default.removeItem(at: destination)
            continuation?.resume(throwing: UpdateError.sizeMismatch)
            continuation = nil
            return
        }
        let digest = hasher.finalize().map { String(format: "%02x", $0) }.joined()
        onProgress(received, expectedSize)
        continuation?.resume(returning: digest)
        continuation = nil
    }
}

enum UpdateNetwork {
    static var userAgent: String {
        "Nagi/\(AppVersion.current?.raw ?? "0")"
    }

    static func ephemeralConfiguration(
        requestTimeout: TimeInterval, resourceTimeout: TimeInterval
    ) -> URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = requestTimeout
        configuration.timeoutIntervalForResource = resourceTimeout
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        return configuration
    }

    static func fetchLatestRelease() async throws -> AppRelease {
        let guardDelegate = RedirectGuard { AppRelease.isAllowedAPIURL($0) }
        let session = URLSession(
            configuration: ephemeralConfiguration(requestTimeout: 18, resourceTimeout: 45),
            delegate: guardDelegate, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        var request = URLRequest(url: AppRelease.latestAPIURL)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw UpdateError.network
        }
        guard let http = response as? HTTPURLResponse,
            http.statusCode == 200,
            let url = http.url, AppRelease.isAllowedAPIURL(url),
            data.count <= AppRelease.maxAPISize
        else { throw UpdateError.network }
        return try AppRelease.parse(data: data)
    }

    static func fetchExpectedSHA256(for release: AppRelease) async throws -> String {
        var fromSums: String?
        if let checksumURL = release.checksumURL {
            let guardDelegate = RedirectGuard { AppRelease.isAllowedDownloadURL($0) }
            let session = URLSession(
                configuration: ephemeralConfiguration(requestTimeout: 18, resourceTimeout: 45),
                delegate: guardDelegate, delegateQueue: nil)
            defer { session.finishTasksAndInvalidate() }
            var request = URLRequest(url: checksumURL)
            request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
            let data: Data
            let response: URLResponse
            do {
                (data, response) = try await session.data(for: request)
            } catch {
                let nsError = error as NSError
                if nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled {
                    throw UpdateError.cancelled
                }
                throw UpdateError.network
            }
            guard let http = response as? HTTPURLResponse,
                http.statusCode == 200,
                let url = http.url, AppRelease.isAllowedDownloadURL(url),
                data.count <= AppRelease.maxChecksumSize,
                let text = String(data: data, encoding: .utf8),
                let parsed = AppRelease.parseSHA256Sums(text, for: release.dmgName)
            else { throw UpdateError.missingChecksum }
            fromSums = parsed
        }
        if let fromSums, let fromDigest = release.dmgDigest, fromSums != fromDigest {
            throw UpdateError.checksumMismatch
        }
        guard let resolved = fromSums ?? release.dmgDigest else {
            throw UpdateError.missingChecksum
        }
        return resolved
    }

    static func downloadAndPrepare(
        release: AppRelease,
        stagingRoot: URL,
        bundleURL: URL = Bundle.main.bundleURL,
        currentVersion: AppVersion,
        cancelToken: CancelToken = CancelToken(),
        onProgress: @Sendable @escaping (Int64, Int64) -> Void,
        onVerifying: @Sendable @escaping () -> Void
    ) async throws -> PreparedUpdate {
        guard let expectedIdentity = CodeSignatureInspector.signingIdentity(at: bundleURL) else {
            throw UpdateError.notEligible(InstallEligibility.unsigned.reason ?? "署名を確認できません。")
        }
        let expectedSHA256 = try await fetchExpectedSHA256(for: release)
        try Task.checkCancellation()
        let dmgURL = stagingRoot.appendingPathComponent(release.dmgName)
        let downloader = StreamingDownloader(
            destination: dmgURL, expectedSize: release.dmgSize, onProgress: onProgress)
        let actualSHA256 = try await downloader.start(url: release.dmgURL, userAgent: userAgent)
        try Task.checkCancellation()
        onVerifying()
        guard actualSHA256 == expectedSHA256 else {
            try? FileManager.default.removeItem(at: dmgURL)
            throw UpdateError.checksumMismatch
        }
        // DMG のマウント・展開と解除の所有権をワーカーに持たせ、キャンセル時も解除完了まで待機する。
        let worker = Task.detached(priority: .userInitiated) {
            try UpdateInstaller.extractAndVerifyDMG(
                dmgURL,
                release: release,
                expectedIdentity: expectedIdentity,
                currentVersion: currentVersion,
                stagingRoot: stagingRoot,
                cancelToken: cancelToken)
        }
        let stagedApp = try await withTaskCancellationHandler {
            try await worker.value
        } onCancel: {
            cancelToken.cancel()
        }
        try Task.checkCancellation()
        return PreparedUpdate(release: release, stagedApp: stagedApp, stagingRoot: stagingRoot)
    }
}

final class StagingHandoff: @unchecked Sendable {
    private enum State {
        case active
        case delivered(URL, FileLock)
        case claimed
        case cancelled
    }

    private let lock = NSLock()
    private let cleanupGroup: DispatchGroup
    private let tracker: InFlightStagingTracker?
    private var state: State = .active

    init(cleanupGroup: DispatchGroup = DispatchGroup(), tracker: InFlightStagingTracker? = nil) {
        self.cleanupGroup = cleanupGroup
        self.tracker = tracker
    }

    /// ワーカー成功時に所有権を保留状態へ移す。すでにキャンセル済みなら false を返し、ワーカー側で即時削除させる。
    func deliver(stagingRoot: URL, ownerLock: FileLock) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard case .active = state else { return false }
        state = .delivered(stagingRoot, ownerLock)
        return true
    }

    /// MainActor 側で成功結果を引き取る。すでにキャンセルまたは破棄済みなら nil を返す。
    func claim() -> FileLock? {
        lock.lock()
        defer { lock.unlock() }
        guard case .delivered(_, let ownerLock) = state else { return nil }
        state = .claimed
        return ownerLock
    }

    /// キャンセルや終了時に未引き取りの候補を同期的に削除し、所有ロックを解放する。
    func cancelAndDiscardIfUnclaimed() {
        let unclaimed: (URL, FileLock)?
        lock.lock()
        switch state {
        case .active:
            state = .cancelled
            unclaimed = nil
        case .delivered(let root, let ownerLock):
            state = .cancelled
            cleanupGroup.enter()
            unclaimed = (root, ownerLock)
        case .claimed, .cancelled:
            unclaimed = nil
        }
        lock.unlock()
        if let (root, ownerLock) = unclaimed {
            defer { cleanupGroup.leave() }
            let removed = UpdateInstaller.removeOwnedStagingIfUnmounted(root, detachIfNeeded: false)
            if removed {
                tracker?.remove(root)
            } else {
                tracker?.insert(root)
            }
            ownerLock.release()
        }
    }
}

final class InFlightStagingTracker: @unchecked Sendable {
    private let lock = NSLock()
    private var roots: [URL] = []

    func insert(_ url: URL) {
        lock.lock()
        if !roots.contains(where: { $0.path == url.path }) {
            roots.append(url)
        }
        lock.unlock()
    }

    func remove(_ url: URL) {
        lock.lock()
        roots.removeAll { $0.path == url.path }
        lock.unlock()
    }

    func all() -> [URL] {
        lock.lock()
        defer { lock.unlock() }
        return roots
    }
}

@MainActor
final class AppUpdater: ObservableObject {
    enum Phase: Equatable {
        case idle
        case checking
        case upToDate
        case available(AppRelease)
        case downloading(AppRelease, received: Int64, total: Int64)
        case verifying(AppRelease)
        case readyToInstall(PreparedUpdate)
        case installing(AppRelease)
        case failed(String, AppRelease?)
    }

    typealias ReleaseFetcher = @Sendable () async throws -> AppRelease
    typealias UpdatePreparer =
        @Sendable (
            AppRelease, URL, @Sendable @escaping (Int64, Int64) -> Void, @Sendable @escaping () -> Void
        ) async throws -> PreparedUpdate

    private static let autoCheckKey = "checkAppUpdate"
    private static let lastCheckKey = "lastAppUpdateCheck"

    private let storeDirectory: URL
    private let currentVersion: AppVersion?
    private let defaults: UserDefaults
    private let now: () -> Date
    private let fetchRelease: ReleaseFetcher
    private let prepareUpdate: UpdatePreparer
    private let eligibilityProvider: () -> InstallEligibility

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var checkedAt: Date?
    @Published private(set) var eligibility: InstallEligibility
    @Published private(set) var previousInstallError: String?
    @Published private(set) var installBlockedReason: String?
    @Published private(set) var readyBannerDismissed = false
    @Published var automaticCheck: Bool {
        didSet {
            defaults.set(automaticCheck, forKey: Self.autoCheckKey)
            if automaticCheck { check() }
        }
    }

    var onAutomaticUpdateAvailable: ((AppRelease) -> Void)?
    var onUpdateReadyForManualRestart: ((AppRelease) -> Void)?
    var onReadyToRestart: (() -> Void)?

    private var lastAttempt = Date.distantPast
    private var notifiedVersion: AppVersion?
    private var operationID = UUID()
    private var activeTask: Task<Void, Never>?
    private var activeWorker: Task<Result<PreparedUpdate, Error>, Never>?
    private var activeCancelToken: CancelToken?
    private var activeHandoff: StagingHandoff?
    private var activeStagingRoot: URL?
    private var preparedForInstall: PreparedUpdate?
    private var preparedOwnerLock: FileLock?
    private var autoRestartWhenReady = false
    private let workerCleanupGroup = DispatchGroup()
    private let inFlightStaging = InFlightStagingTracker()

    init(
        storeDirectory: URL,
        currentVersion: AppVersion? = AppVersion.current,
        eligibilityProvider: @escaping () -> InstallEligibility = { InstallEligibility.evaluate() },
        defaults: UserDefaults = .standard,
        now: @escaping () -> Date = Date.init,
        fetchRelease: @escaping ReleaseFetcher = { try await UpdateNetwork.fetchLatestRelease() },
        prepareUpdate: UpdatePreparer? = nil
    ) {
        self.storeDirectory = storeDirectory
        self.currentVersion = currentVersion
        self.eligibilityProvider = eligibilityProvider
        self.defaults = defaults
        self.now = now
        self.fetchRelease = fetchRelease
        self.prepareUpdate =
            prepareUpdate
            ?? { release, stagingRoot, onProgress, onVerifying in
                guard let current = currentVersion else { throw UpdateError.versionMismatch }
                return try await UpdateNetwork.downloadAndPrepare(
                    release: release,
                    stagingRoot: stagingRoot,
                    currentVersion: current,
                    onProgress: onProgress,
                    onVerifying: onVerifying)
            }
        self.eligibility = eligibilityProvider()
        self.checkedAt = defaults.object(forKey: Self.lastCheckKey) as? Date
        self.automaticCheck = defaults.object(forKey: Self.autoCheckKey) as? Bool ?? true
    }

    var isBusy: Bool {
        switch phase {
        case .checking, .downloading, .verifying, .installing:
            return true
        default:
            return false
        }
    }

    var hasUpdate: Bool { availableRelease != nil }

    var availableRelease: AppRelease? {
        switch phase {
        case .available(let release), .downloading(let release, _, _),
            .verifying(let release), .installing(let release):
            return release
        case .readyToInstall(let prepared):
            return prepared.release
        case .failed(_, let release):
            return release
        case .idle, .checking, .upToDate:
            return nil
        }
    }

    var pendingPreparedUpdate: PreparedUpdate? {
        if case .installing = phase { return preparedForInstall }
        return nil
    }

    private func scheduleOldStagingCleanup(keeping active: URL? = nil) {
        let store = storeDirectory
        let cleanupGroup = workerCleanupGroup
        cleanupGroup.enter()
        Task.detached(priority: .utility) {
            defer { cleanupGroup.leave() }
            UpdateInstaller.cleanupOldStaging(in: store, keeping: active)
        }
    }

    func begin() {
        scheduleOldStagingCleanup(keeping: activeStagingRoot ?? preparedForInstall?.stagingRoot)
        if let failure = UpdateInstaller.consumeLastFailure(in: storeDirectory) {
            previousInstallError = failure
        }
        check()
    }

    func dismissPreviousInstallError() {
        previousInstallError = nil
    }

    func dismissReadyBanner() {
        readyBannerDismissed = true
    }

    func deferAutomaticRestart() {
        switch phase {
        case .downloading, .verifying:
            autoRestartWhenReady = false
        default:
            break
        }
    }

    func refreshEligibility() {
        eligibility = eligibilityProvider()
        if eligibility.isEligible {
            installBlockedReason = nil
        } else if installBlockedReason != nil {
            installBlockedReason = eligibility.reason ?? "自動アップデートできません。"
        }
    }

    func check(manual: Bool = false) {
        let time = now()
        switch phase {
        case .checking, .downloading, .verifying, .readyToInstall, .installing:
            return
        default:
            break
        }
        guard
            manual
                || (automaticCheck && time.timeIntervalSince(checkedAt ?? .distantPast) >= 86400
                    && time.timeIntervalSince(lastAttempt) > 3600)
        else { return }
        refreshEligibility()
        if manual { previousInstallError = nil }
        let previousPhase = phase
        let knownRelease = availableRelease
        let token = UUID()
        operationID = token
        phase = .checking
        lastAttempt = time
        let fetcher = fetchRelease
        activeTask = Task { [weak self] in
            defer {
                if let self, self.operationID == token { self.activeTask = nil }
            }
            do {
                let release = try await fetcher()
                guard let self, self.operationID == token, !Task.isCancelled else { return }
                let finishedAt = self.now()
                self.checkedAt = finishedAt
                self.defaults.set(finishedAt, forKey: Self.lastCheckKey)
                if let current = self.currentVersion, release.version > current {
                    self.phase = .available(release)
                    if !manual && self.notifiedVersion != release.version {
                        self.notifiedVersion = release.version
                        self.onAutomaticUpdateAvailable?(release)
                    }
                } else {
                    self.phase = .upToDate
                }
            } catch {
                guard let self, self.operationID == token, !Task.isCancelled else { return }
                if manual {
                    let message =
                        (error as? LocalizedError)?.errorDescription
                        ?? UpdateError.network.localizedDescription
                    self.phase = .failed(message, knownRelease)
                } else {
                    self.phase = previousPhase
                }
            }
        }
    }

    func startUpdate() {
        refreshEligibility()
        previousInstallError = nil
        if case .readyToInstall(let prepared) = phase {
            guard eligibility.isEligible else {
                // 一時的な権限不足などで準備済みの候補を失わないよう readyToInstall を維持する。
                installBlockedReason = eligibility.reason ?? "自動アップデートできません。"
                return
            }
            installBlockedReason = nil
            readyBannerDismissed = false
            autoRestartWhenReady = false
            preparedForInstall = prepared
            phase = .installing(prepared.release)
            onReadyToRestart?()
            return
        }
        guard let release = availableRelease, !isBusy else { return }
        guard eligibility.isEligible else {
            phase = .failed(eligibility.reason ?? "自動アップデートできません。", release)
            return
        }
        installBlockedReason = nil
        readyBannerDismissed = false
        let token = UUID()
        let cancelToken = CancelToken()
        let cleanupGroup = workerCleanupGroup
        let tracker = inFlightStaging
        let handoff = StagingHandoff(cleanupGroup: cleanupGroup, tracker: tracker)
        let store = storeDirectory
        operationID = token
        activeCancelToken = cancelToken
        activeHandoff = handoff
        activeStagingRoot = nil
        autoRestartWhenReady = true
        phase = .downloading(release, received: 0, total: release.dmgSize)
        let preparer = prepareUpdate
        let reportStagingRoot: @Sendable (URL) -> Void = { [weak self] root in
            Task { @MainActor in
                guard let self, self.operationID == token, !cancelToken.isCancelled else { return }
                self.activeStagingRoot = root
            }
        }
        let reportProgress: @Sendable (Int64, Int64) -> Void = { [weak self] received, total in
            Task { @MainActor in
                guard let self, self.operationID == token,
                    case .downloading(let current, _, _) = self.phase, current == release
                else { return }
                self.phase = .downloading(release, received: received, total: total)
            }
        }
        let reportVerifying: @Sendable () -> Void = { [weak self] in
            Task { @MainActor in
                guard let self, self.operationID == token,
                    case .downloading(let current, _, _) = self.phase, current == release
                else { return }
                self.phase = .verifying(release)
            }
        }
        // ステージング作成・マウント解除・失敗/キャンセル時削除をすべて MainActor の外で完結させる。
        cleanupGroup.enter()
        let worker = Task.detached(priority: .userInitiated) { () -> Result<PreparedUpdate, Error> in
            var stagingRoot: URL?
            var ownerLock: FileLock?
            var handedOff = false
            defer {
                if !handedOff {
                    var removed = true
                    if let root = stagingRoot {
                        removed = UpdateInstaller.removeOwnedStagingIfUnmounted(root)
                    }
                    ownerLock?.release()
                    if let root = stagingRoot, removed {
                        tracker.remove(root)
                    }
                } else if let root = stagingRoot {
                    tracker.remove(root)
                }
                cleanupGroup.leave()
            }
            do {
                if cancelToken.isCancelled || Task.isCancelled {
                    return .failure(UpdateError.cancelled)
                }
                let owned = try UpdateInstaller.makeOwnedStagingRoot(in: store)
                stagingRoot = owned.root
                ownerLock = owned.lock
                tracker.insert(owned.root)
                if cancelToken.isCancelled || Task.isCancelled {
                    return .failure(UpdateError.cancelled)
                }
                reportStagingRoot(owned.root)
                cleanupGroup.enter()
                Task.detached(priority: .utility) {
                    defer { cleanupGroup.leave() }
                    UpdateInstaller.cleanupOldStaging(in: store, keeping: owned.root)
                }
                let prepared = try await preparer(release, owned.root, reportProgress, reportVerifying)
                if cancelToken.isCancelled || Task.isCancelled {
                    return .failure(UpdateError.cancelled)
                }
                guard handoff.deliver(stagingRoot: owned.root, ownerLock: owned.lock) else {
                    return .failure(UpdateError.cancelled)
                }
                handedOff = true
                return .success(prepared)
            } catch {
                return .failure(error)
            }
        }
        activeWorker = worker
        activeTask = Task { [weak self] in
            defer {
                if let self, self.operationID == token {
                    self.activeTask = nil
                    self.activeWorker = nil
                    self.activeCancelToken = nil
                    self.activeHandoff = nil
                }
            }
            let result = await withTaskCancellationHandler {
                await worker.value
            } onCancel: {
                cancelToken.cancel()
                handoff.cancelAndDiscardIfUnclaimed()
                worker.cancel()
            }
            switch result {
            case .success(let prepared):
                guard let self, self.operationID == token, !cancelToken.isCancelled, !Task.isCancelled,
                    let claimedLock = handoff.claim()
                else {
                    handoff.cancelAndDiscardIfUnclaimed()
                    return
                }
                self.preparedOwnerLock?.release()
                self.preparedOwnerLock = claimedLock
                self.activeStagingRoot = nil
                self.preparedForInstall = prepared
                self.installBlockedReason = nil
                self.readyBannerDismissed = false
                if self.autoRestartWhenReady {
                    self.autoRestartWhenReady = false
                    self.refreshEligibility()
                    if self.eligibility.isEligible {
                        self.phase = .installing(release)
                        self.onReadyToRestart?()
                    } else {
                        self.installBlockedReason = self.eligibility.reason ?? "自動アップデートできません。"
                        self.phase = .readyToInstall(prepared)
                        self.onUpdateReadyForManualRestart?(release)
                    }
                } else {
                    self.phase = .readyToInstall(prepared)
                    self.onUpdateReadyForManualRestart?(release)
                }
            case .failure(let error):
                handoff.cancelAndDiscardIfUnclaimed()
                guard let self, self.operationID == token else { return }
                self.activeStagingRoot = nil
                self.autoRestartWhenReady = false
                if (error as? UpdateError) == .cancelled || error is CancellationError {
                    self.phase = .available(release)
                } else {
                    let message =
                        (error as? LocalizedError)?.errorDescription
                        ?? "アップデートを準備できませんでした。"
                    self.phase = .failed(message, release)
                }
            }
        }
    }

    func cancelDownload() {
        guard case .downloading(let release, _, _) = phase else { return }
        operationID = UUID()
        autoRestartWhenReady = false
        activeCancelToken?.cancel()
        activeCancelToken = nil
        activeHandoff?.cancelAndDiscardIfUnclaimed()
        activeHandoff = nil
        activeWorker?.cancel()
        activeWorker = nil
        activeTask?.cancel()
        activeTask = nil
        activeStagingRoot = nil
        phase = .available(release)
    }

    func discardPreparedUpdate() {
        if case .readyToInstall(let prepared) = phase {
            preparedOwnerLock?.release()
            preparedOwnerLock = nil
            let root = prepared.stagingRoot
            let removed = UpdateInstaller.detachAndRemoveUnownedStaging(root, detachIfNeeded: false)
            if removed {
                inFlightStaging.remove(root)
            } else {
                let tracker = inFlightStaging
                let cleanupGroup = workerCleanupGroup
                tracker.insert(root)
                cleanupGroup.enter()
                Task.detached(priority: .utility) {
                    defer { cleanupGroup.leave() }
                    if UpdateInstaller.detachAndRemoveUnownedStaging(root)
                        || UpdateInstaller.isStagingInUse(root)
                    {
                        tracker.remove(root)
                    }
                }
            }
            preparedForInstall = nil
            installBlockedReason = nil
            readyBannerDismissed = false
            phase = .available(prepared.release)
        }
    }

    func discardAbortedInstall(_ prepared: PreparedUpdate) {
        preparedOwnerLock?.release()
        preparedOwnerLock = nil
        let root = prepared.stagingRoot
        // ヘルパーがすでに .helper.lock を保持している場合は所有権を尊重して削除しない。
        if UpdateInstaller.detachAndRemoveUnownedStaging(root) {
            inFlightStaging.remove(root)
        } else if !UpdateInstaller.isStagingInUse(root) {
            inFlightStaging.insert(root)
        }
    }

    func cancelPendingRestart() {
        guard case .installing = phase, let prepared = preparedForInstall else { return }
        installBlockedReason = nil
        readyBannerDismissed = false
        phase = .readyToInstall(prepared)
    }

    func consumePendingInstall() -> PreparedUpdate? {
        guard case .installing = phase, let prepared = preparedForInstall else { return nil }
        preparedForInstall = nil
        // preparedOwnerLock はヘルパーへ引き渡して親プロセスが終了するまで保持し続ける。
        return prepared
    }

    func stop() {
        operationID = UUID()
        activeCancelToken?.cancel()
        activeCancelToken = nil
        activeHandoff?.cancelAndDiscardIfUnclaimed()
        activeHandoff = nil
        activeWorker?.cancel()
        activeWorker = nil
        activeTask?.cancel()
        activeTask = nil
        activeStagingRoot = nil
    }

    nonisolated static let backgroundCleanupTimeout: TimeInterval = 55

    @discardableResult
    nonisolated func waitForBackgroundCleanup(timeout: TimeInterval = backgroundCleanupTimeout) -> Bool {
        let waited = workerCleanupGroup.wait(timeout: .now() + timeout) == .success
        return waited && pendingCleanupStagingRoots().isEmpty
    }

    nonisolated func pendingCleanupStagingRoots() -> [URL] {
        var roots = inFlightStaging.all()
        for mounted in ActiveCleanupRegistry.shared.activeStagingRoots(in: storeDirectory) {
            if !roots.contains(where: { $0.path == mounted.path }) {
                roots.append(mounted)
            }
        }
        return roots
    }
}

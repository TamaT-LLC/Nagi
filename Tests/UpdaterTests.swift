import Foundation

private final class LockedState<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Value

    init(_ value: Value) {
        self.value = value
    }

    func withLock<Result>(_ body: (inout Value) -> Result) -> Result {
        lock.lock()
        defer { lock.unlock() }
        return body(&value)
    }
}

private final class PrepareGate: @unchecked Sendable {
    private let lock = NSLock()
    private var started = false
    private var timedOut = false
    private var startedContinuation: CheckedContinuation<Bool, Never>?
    private var released = false
    private var cancelled = false
    private var releaseContinuation: CheckedContinuation<Void, Error>?

    func markStarted() {
        let cont: CheckedContinuation<Bool, Never>? = withLock {
            started = true
            let current = startedContinuation
            startedContinuation = nil
            return current
        }
        cont?.resume(returning: true)
    }

    func waitUntilStarted(timeoutSeconds: Double = 5) async -> Bool {
        let timer = Task.detached { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(timeoutSeconds * 1_000_000_000))
            self?.timeoutStartWait()
        }
        defer { timer.cancel() }
        return await withCheckedContinuation { continuation in
            enum StartState { case started, timedOut, waiting }
            let state: StartState = withLock {
                if started { return .started }
                if timedOut { return .timedOut }
                startedContinuation = continuation
                return .waiting
            }
            switch state {
            case .started: continuation.resume(returning: true)
            case .timedOut: continuation.resume(returning: false)
            case .waiting: break
            }
        }
    }

    private func timeoutStartWait() {
        let cont: CheckedContinuation<Bool, Never>? = withLock {
            if !started { timedOut = true }
            let current = startedContinuation
            startedContinuation = nil
            return current
        }
        cont?.resume(returning: false)
    }

    func waitForReleaseOrCancel() async throws {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
                enum Action { case wait, release, cancel }
                let action: Action = withLock {
                    if cancelled { return .cancel }
                    if released { return .release }
                    releaseContinuation = cont
                    return .wait
                }
                switch action {
                case .wait: break
                case .release: cont.resume()
                case .cancel: cont.resume(throwing: CancellationError())
                }
            }
        } onCancel: {
            let cont: CheckedContinuation<Void, Error>? = withLock {
                cancelled = true
                let current = releaseContinuation
                releaseContinuation = nil
                return current
            }
            cont?.resume(throwing: CancellationError())
        }
    }

    func release() {
        let cont: CheckedContinuation<Void, Error>? = withLock {
            released = true
            let current = releaseContinuation
            releaseContinuation = nil
            return current
        }
        cont?.resume()
    }

    private func withLock<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }
}

private func portableSwapDirectories(_ first: URL, _ second: URL) -> Bool {
    let fm = FileManager.default
    let temp = first.deletingLastPathComponent().appendingPathComponent(
        ".swap-\(UUID().uuidString)", isDirectory: true)
    do {
        try fm.moveItem(at: first, to: temp)
        do {
            try fm.moveItem(at: second, to: first)
            try fm.moveItem(at: temp, to: second)
            return true
        } catch {
            try? fm.moveItem(at: temp, to: first)
            return false
        }
    } catch {
        return false
    }
}

private func makeMockApp(
    at appURL: URL,
    bundleID: String = "local.nagi.desktop",
    version: String = "0.2.0",
    minOS: String? = "14.0",
    executable: String = "Nagi",
    machOHeader: Data? = nil,
    marker: String = "new"
) throws {
    let fm = FileManager.default
    let contents = appURL.appendingPathComponent("Contents", isDirectory: true)
    let macOS = contents.appendingPathComponent("MacOS", isDirectory: true)
    try fm.createDirectory(at: macOS, withIntermediateDirectories: true)
    var plist: [String: Any] = [
        "CFBundleIdentifier": bundleID,
        "CFBundleShortVersionString": version,
        "CFBundleExecutable": executable,
    ]
    if let minOS { plist["LSMinimumSystemVersion"] = minOS }
    let plistData = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
    try plistData.write(to: contents.appendingPathComponent("Info.plist"))
    let defaultArm64 = Data([0xCF, 0xFA, 0xED, 0xFE, 0x0C, 0x00, 0x00, 0x01])
    try (machOHeader ?? defaultArm64).write(to: macOS.appendingPathComponent(executable))
    try Data(marker.utf8).write(to: contents.appendingPathComponent("marker.txt"))
}

private func makeSampleReleaseJSON(
    tag: String = "v0.2.0",
    draft: Bool = false,
    prerelease: Bool = false,
    htmlURL: String = "https://github.com/TamaT-LLC/Nagi/releases/tag/v0.2.0",
    dmgName: String = "Nagi-0.2.0-macos-arm64.dmg",
    dmgSize: Int64 = 160_000_000,
    dmgURL: String = "https://github.com/TamaT-LLC/Nagi/releases/download/v0.2.0/Nagi-0.2.0-macos-arm64.dmg",
    dmgDigest: String? = "sha256:" + String(repeating: "a", count: 64),
    includeSums: Bool = true,
    sumsURL: String = "https://github.com/TamaT-LLC/Nagi/releases/download/v0.2.0/SHA256SUMS",
    sumsSize: Int64 = 93,
    body: String = "改善しました\u{0007}\n・自動アップデート"
) -> Data {
    var assets: [[String: Any]] = [
        [
            "name": dmgName,
            "size": dmgSize,
            "browser_download_url": dmgURL,
        ]
    ]
    if let dmgDigest { assets[0]["digest"] = dmgDigest }
    if includeSums {
        assets.append([
            "name": "SHA256SUMS",
            "size": sumsSize,
            "browser_download_url": sumsURL,
        ])
    }
    let payload: [String: Any] = [
        "tag_name": tag,
        "html_url": htmlURL,
        "draft": draft,
        "prerelease": prerelease,
        "body": body,
        "assets": assets,
    ]
    return try! JSONSerialization.data(withJSONObject: payload)
}

@MainActor
func checkUpdater(_ check: @escaping (Bool, String) -> Void) async throws {
    // 1. AppVersion の解析と比較
    let v010 = AppVersion("0.1.0", requirePrefixV: false)
    let v020 = AppVersion("v0.2.0", requirePrefixV: true)
    let v0100 = AppVersion("0.10.0")
    let v100 = AppVersion("v1.0.0", requirePrefixV: true)
    check(v010?.raw == "0.1.0", "標準バージョンを解析")
    check(v020?.raw == "0.2.0", "先頭 v 付きタグを解析")
    check(AppVersion("v0.1.0", requirePrefixV: false) == nil, "plist 形式では先頭 v を拒否")
    check(AppVersion("0.2.0", requirePrefixV: true) == nil, "タグ形式では先頭 v を必須にする")
    check(AppVersion("V0.2.0", requirePrefixV: true) == nil, "大文字 V のタグを拒否")
    check(v010! < v020! && v020! < v0100! && v0100! < v100!, "バージョンの数値比較")
    for invalid in [
        "", "0.1", "0.1.0.0", "01.0.0", "0.01.0", "0.1.0-beta.1", "vv0.1.0",
        " 0.1.0", "0.1.0\n", "123456789.0.0",
    ] {
        check(AppVersion(invalid) == nil, "不正バージョンを拒否: \(invalid)")
        check(AppVersion(invalid, requirePrefixV: true) == nil, "不正タグを拒否: \(invalid)")
    }

    // 2. MinimumOSVersion の比較
    let macOS14 = OperatingSystemVersion(majorVersion: 14, minorVersion: 2, patchVersion: 1)
    check(MinimumOSVersion.isSatisfied("14", by: macOS14), "メジャー指定の OS 要件")
    check(MinimumOSVersion.isSatisfied("14.0", by: macOS14), "旧マイナーの OS 要件")
    check(MinimumOSVersion.isSatisfied("14.2.1", by: macOS14), "一致する OS 要件")
    check(!MinimumOSVersion.isSatisfied("14.2.2", by: macOS14), "パッチ不足を拒否")
    check(!MinimumOSVersion.isSatisfied("15.0", by: macOS14), "メジャー不足を拒否")
    check(!MinimumOSVersion.isSatisfied("014.0", by: macOS14), "不正な OS 文字列を拒否")

    // 3. URL とチェックサム検証
    check(
        AppRelease.isAllowedAPIURL(URL(string: "https://api.github.com/repos/TamaT-LLC/Nagi/releases/latest")!),
        "GitHub API の正規 URL を許可")
    check(
        !AppRelease.isAllowedAPIURL(URL(string: "http://api.github.com/repos/TamaT-LLC/Nagi/releases/latest")!),
        "HTTP の API URL を拒否")
    check(
        !AppRelease.isAllowedAPIURL(
            URL(string: "https://api.github.com:8443/repos/TamaT-LLC/Nagi/releases/latest")!),
        "非標準ポートの API URL を拒否")
    check(
        AppRelease.isAllowedDownloadURL(URL(string: "https://objects.githubusercontent.com/path/file.dmg")!),
        "GitHub リダイレクト先を許可")
    check(
        !AppRelease.isAllowedDownloadURL(URL(string: "https://evilgithubusercontent.com/file.dmg")!),
        "類似ドメインへのリダイレクトを拒否")
    check(
        !AppRelease.isAllowedDownloadURL(URL(string: "https://.githubusercontent.com/file.dmg")!),
        "先頭ドット付きドメインを拒否")
    check(
        !AppRelease.isAllowedDownloadURL(URL(string: "https://user:pass@github.com/file.dmg")!),
        "認証情報付きダウンロード URL を拒否")

    let hashA = String(repeating: "a", count: 64)
    let hashB = String(repeating: "b", count: 64)
    check(AppRelease.parseSHA256Digest("sha256:" + hashA.uppercased()) == hashA, "digest を小文字で抽出")
    check(AppRelease.parseSHA256Digest("sha1:" + hashA) == nil, "SHA-256 以外の digest を拒否")
    let sumsText = "\(hashB)  other.dmg\r\n\(hashA.uppercased())  Nagi-0.2.0-macos-arm64.dmg\r\n"
    check(
        AppRelease.parseSHA256Sums(sumsText, for: "Nagi-0.2.0-macos-arm64.dmg") == hashA,
        "SHA256SUMS から対象ファイルのハッシュを抽出")
    check(
        AppRelease.parseSHA256Sums("\(hashA) *Nagi-0.2.0-macos-arm64.dmg\n", for: "Nagi-0.2.0-macos-arm64.dmg")
            == hashA,
        "バイナリ形式の SHA256SUMS を解析")
    check(
        AppRelease.parseSHA256Sums(
            "\(hashA)  Nagi-0.2.0-macos-arm64.dmg\n\(hashB)  Nagi-0.2.0-macos-arm64.dmg\n",
            for: "Nagi-0.2.0-macos-arm64.dmg") == nil,
        "矛盾する重複ハッシュを拒否")

    // 4. AppRelease.parse
    let parsed = try AppRelease.parse(data: makeSampleReleaseJSON())
    check(parsed.version == v020 && parsed.dmgDigest == hashA && parsed.checksumURL != nil, "正常リリースを解析")
    check(parsed.notes == "改善しました\n・自動アップデート", "リリースノートから制御文字を除去")
    check(
        (try? AppRelease.parse(data: makeSampleReleaseJSON(dmgDigest: nil, includeSums: true)))?.checksumURL
            != nil,
        "SHA256SUMS のみでも解析可能")
    check(
        (try? AppRelease.parse(data: makeSampleReleaseJSON(dmgDigest: "sha256:" + hashA, includeSums: false)))?
            .dmgDigest == hashA,
        "API digest のみでも解析可能")
    do {
        _ = try AppRelease.parse(data: makeSampleReleaseJSON(dmgDigest: nil, includeSums: false))
        check(false, "チェックサム欠落は失敗する")
    } catch let error as UpdateError {
        check(error == .missingChecksum, "チェックサム欠落を検出")
    }
    check((try? AppRelease.parse(data: makeSampleReleaseJSON(draft: true))) == nil, "ドラフトを拒否")
    check((try? AppRelease.parse(data: makeSampleReleaseJSON(prerelease: true))) == nil, "プレリリースを拒否")
    check((try? AppRelease.parse(data: makeSampleReleaseJSON(tag: "v0.2.0-rc.1"))) == nil, "RC タグを拒否")
    check((try? AppRelease.parse(data: makeSampleReleaseJSON(tag: "0.2.0"))) == nil, "先頭 v のないリリースタグを拒否")
    check((try? AppRelease.parse(data: makeSampleReleaseJSON(tag: "V0.2.0"))) == nil, "大文字 V のリリースタグを拒否")
    check(
        (try? AppRelease.parse(
            data: makeSampleReleaseJSON(htmlURL: "https://github.com/other/Nagi/releases/tag/v0.2.0"))) == nil,
        "別リポジトリのリリースページ URL を拒否")
    check(
        (try? AppRelease.parse(
            data: makeSampleReleaseJSON(
                dmgURL: "https://github.com/other/Nagi/releases/download/v0.2.0/Nagi-0.2.0-macos-arm64.dmg")))
            == nil,
        "別リポジトリの DMG URL を拒否")
    check(
        (try? AppRelease.parse(data: makeSampleReleaseJSON(dmgSize: AppRelease.maxDMGSize + 1))) == nil,
        "サイズ上限超過の DMG を拒否")
    check(
        (try? AppRelease.parse(data: makeSampleReleaseJSON(dmgDigest: "sha256:broken"))) == nil,
        "不正な digest 文字列を拒否")

    // 5. MachOInspector
    let arm64Thin = Data([0xCF, 0xFA, 0xED, 0xFE, 0x0C, 0x00, 0x00, 0x01])
    let x86Thin = Data([0xCF, 0xFA, 0xED, 0xFE, 0x07, 0x00, 0x00, 0x01])
    var fatWithArm64 = Data([0xCA, 0xFE, 0xBA, 0xBE, 0x00, 0x00, 0x00, 0x02])
    fatWithArm64.append(contentsOf: [0x01, 0x00, 0x00, 0x07] + Array(repeating: UInt8(0), count: 16))
    fatWithArm64.append(contentsOf: [0x01, 0x00, 0x00, 0x0C] + Array(repeating: UInt8(0), count: 16))
    var fatX86Only = Data([0xCA, 0xFE, 0xBA, 0xBE, 0x00, 0x00, 0x00, 0x01])
    fatX86Only.append(contentsOf: [0x01, 0x00, 0x00, 0x07] + Array(repeating: UInt8(0), count: 16))
    var fat64Arm64 = Data([0xCA, 0xFE, 0xBA, 0xBF, 0x00, 0x00, 0x00, 0x01])
    fat64Arm64.append(contentsOf: [0x01, 0x00, 0x00, 0x0C] + Array(repeating: UInt8(0), count: 28))
    check(MachOInspector.supportsArm64(header: arm64Thin), "arm64 単体バイナリを認識")
    check(!MachOInspector.supportsArm64(header: x86Thin), "x86_64 単体バイナリを拒否")
    check(MachOInspector.supportsArm64(header: fatWithArm64), "arm64 を含む Universal バイナリを認識")
    check(!MachOInspector.supportsArm64(header: fatX86Only), "arm64 を含まない Universal バイナリを拒否")
    check(MachOInspector.supportsArm64(header: fat64Arm64), "64bit Fat の arm64 を認識")
    check(!MachOInspector.supportsArm64(header: Data([0x00, 0x01, 0x02])), "破損ヘッダを拒否")

    // 6. CodeSignatureInspector と候補アプリ検証
    check(CodeSignatureInspector.isValidTeamID("294R8V79PS"), "正規 Team ID を許可")
    check(!CodeSignatureInspector.isValidTeamID("294r8v79ps"), "小文字 Team ID を拒否")
    check(!CodeSignatureInspector.isValidTeamID("294R8V79P"), "9 文字 Team ID を拒否")
    check(
        CodeSignatureInspector.developerIDRequirement(bundleID: "local.nagi.desktop", teamID: "294R8V79PS")
            == "anchor apple generic and identifier \"local.nagi.desktop\" "
            + "and certificate 1[field.1.2.840.113635.100.6.2.6] /* exists */ "
            + "and certificate leaf[field.1.2.840.113635.100.6.1.13] /* exists */ "
            + "and certificate leaf[subject.OU] = \"294R8V79PS\"",
        "Developer ID の署名要件文字列を生成")
    check(
        CodeSignatureInspector.developerIDRequirement(bundleID: "bad\"id", teamID: "294R8V79PS") == nil,
        "引用符を含む不正 Bundle ID を拒否")
    check(
        CodeSignatureInspector.parseSyspolicyDistributionOutput(Data(#"{"output": []}"#.utf8)),
        "空の syspolicy_check 出力を公証合格として受理")
    check(
        !CodeSignatureInspector.parseSyspolicyDistributionOutput(
            Data(#"{"output": [{"SyspolicyCheckShortError": "Notary Ticket Missing"}]}"#.utf8)),
        "Notary Ticket Missing を含む syspolicy_check 出力を拒否")
    check(
        !CodeSignatureInspector.parseSyspolicyDistributionOutput(Data("{}".utf8)),
        "output キーのない syspolicy_check 出力を拒否")

    let fm = FileManager.default
    let work = fm.temporaryDirectory.appendingPathComponent(
        "nagi-updater-test-\(UUID().uuidString)", isDirectory: true)
    try fm.createDirectory(at: work, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: work) }

    let candidateApp = work.appendingPathComponent("Candidate.app", isDirectory: true)
    try makeMockApp(at: candidateApp, version: "0.2.0", minOS: "14.0")
    let identity = CodeSignatureInspector.Identity(bundleID: "local.nagi.desktop", teamID: "294R8V79PS")
    var capturedRequirement = ""
    try CodeSignatureInspector.verifyCandidateApp(
        at: candidateApp,
        matching: identity,
        expectedVersion: v020!,
        currentVersion: v010!,
        osVersion: macOS14,
        codeValidityCheck: { _, req in
            capturedRequirement = req
            return true
        },
        notarizationCheck: { _ in true })
    check(capturedRequirement.contains("294R8V79PS"), "同一 Team ID の要件でコード署名を検証")

    do {
        try CodeSignatureInspector.verifyCandidateApp(
            at: candidateApp,
            matching: identity,
            expectedVersion: v020!,
            currentVersion: v020!,
            osVersion: macOS14,
            codeValidityCheck: { _, _ in true },
            notarizationCheck: { _ in true })
        check(false, "同一バージョンへの更新は拒否")
    } catch let error as UpdateError {
        check(error == .versionMismatch, "ダウングレードおよび同一バージョンを拒否")
    }
    do {
        try CodeSignatureInspector.verifyCandidateApp(
            at: candidateApp,
            matching: identity,
            expectedVersion: v020!,
            currentVersion: v010!,
            osVersion: macOS14,
            codeValidityCheck: { _, _ in false },
            notarizationCheck: { _ in true })
        check(false, "署名不一致は失敗")
    } catch let error as UpdateError {
        check(error == .invalidSignature, "コード署名不一致を拒否")
    }
    do {
        try CodeSignatureInspector.verifyCandidateApp(
            at: candidateApp,
            matching: identity,
            expectedVersion: v020!,
            currentVersion: v010!,
            osVersion: macOS14,
            codeValidityCheck: { _, _ in true },
            notarizationCheck: { _ in false })
        check(false, "未公証アプリは失敗")
    } catch let error as UpdateError {
        check(error == .notNotarized, "Apple 公証失敗を拒否")
    }

    let newerOSApp = work.appendingPathComponent("NewerOS.app", isDirectory: true)
    try makeMockApp(at: newerOSApp, version: "0.2.0", minOS: "16.0")
    do {
        try CodeSignatureInspector.verifyCandidateApp(
            at: newerOSApp,
            matching: identity,
            expectedVersion: v020!,
            currentVersion: v010!,
            osVersion: macOS14,
            codeValidityCheck: { _, _ in true },
            notarizationCheck: { _ in true })
        check(false, "非対応 macOS 向けアプリは失敗")
    } catch let error as UpdateError {
        check(error == .unsupportedOS("16.0"), "LSMinimumSystemVersion 未達を拒否")
    }

    let x86App = work.appendingPathComponent("Intel.app", isDirectory: true)
    try makeMockApp(at: x86App, version: "0.2.0", machOHeader: x86Thin)
    do {
        try CodeSignatureInspector.verifyCandidateApp(
            at: x86App,
            matching: identity,
            expectedVersion: v020!,
            currentVersion: v010!,
            osVersion: macOS14,
            codeValidityCheck: { _, _ in true },
            notarizationCheck: { _ in true })
        check(false, "Intel 専用アプリは失敗")
    } catch let error as UpdateError {
        check(error == .unsupportedArchitecture, "arm64 非対応バイナリを拒否")
    }

    // 7. InstallEligibility 判定
    let appLink = work.appendingPathComponent("Link.app", isDirectory: true)
    try fm.createSymbolicLink(at: appLink, withDestinationURL: candidateApp)
    check(
        InstallEligibility.evaluate(bundleURL: candidateApp, bundleIdentifier: "local.nagi.desktop.development")
            == .developmentBuild,
        "開発ビルドは自動適用不可")
    check(
        InstallEligibility.evaluate(
            bundleURL: URL(fileURLWithPath: "/private/var/folders/xx/AppTranslocation/abc/d/Nagi.app"),
            bundleIdentifier: "local.nagi.desktop") == .translocated,
        "App Translocation 環境を検出")
    check(
        InstallEligibility.evaluate(bundleURL: appLink, bundleIdentifier: "local.nagi.desktop") == .symlinkBundle,
        "シンボリックリンクのバンドルを拒否")
    check(
        InstallEligibility.evaluate(
            bundleURL: candidateApp, bundleIdentifier: "local.nagi.desktop",
            hasValidTeamID: { true }, isReadOnlyVolume: { _ in true }, supportsSwapRenaming: { _ in true },
            isWritable: { _ in true }) == .readOnlyVolume,
        "読み取り専用ボリュームを検出")
    check(
        InstallEligibility.evaluate(
            bundleURL: candidateApp, bundleIdentifier: "local.nagi.desktop",
            hasValidTeamID: { true }, isReadOnlyVolume: { _ in false }, supportsSwapRenaming: { _ in false },
            isWritable: { _ in true }) == .unsupportedVolume,
        "原子交換非対応ボリュームを検出")
    check(
        InstallEligibility.evaluate(
            bundleURL: candidateApp, bundleIdentifier: "local.nagi.desktop",
            hasValidTeamID: { true }, isReadOnlyVolume: { _ in false }, supportsSwapRenaming: { _ in true },
            isWritable: { _ in false }) == .notWritable,
        "書き込み権限不足を検出")
    check(
        InstallEligibility.evaluate(
            bundleURL: candidateApp, bundleIdentifier: "local.nagi.desktop",
            hasValidTeamID: { false }, isReadOnlyVolume: { _ in false }, supportsSwapRenaming: { _ in true },
            isWritable: { _ in true }) == .unsigned,
        "Team ID なしの署名を検出")
    check(
        InstallEligibility.evaluate(
            bundleURL: candidateApp, bundleIdentifier: "local.nagi.desktop",
            hasValidTeamID: { true }, isReadOnlyVolume: { _ in false }, supportsSwapRenaming: { _ in true },
            isWritable: { _ in true }) == .eligible,
        "条件を満たす配布版は自動適用可能")

    // 8. UpdateInstaller: 掃除、失敗記録、プロセス終了監視、原子交換・ロールバック、ヘルパー引数検証
    check(UpdateInstaller.waitForProcessExit(pid: 0, timeout: 0.05) == .failed, "不正な PID の監視は失敗を返す")
    let shortProc = Process()
    shortProc.executableURL = URL(fileURLWithPath: "/bin/sleep")
    shortProc.arguments = ["0.05"]
    try shortProc.run()
    let shortPID = shortProc.processIdentifier
    check(UpdateInstaller.waitForProcessExit(pid: shortPID, timeout: 5) == .exited, "終了した親プロセスを検出")
    shortProc.waitUntilExit()
    check(UpdateInstaller.waitForProcessExit(pid: shortPID, timeout: 0.05) == .exited, "終了済み PID は即 exited")

    let longProc = Process()
    longProc.executableURL = URL(fileURLWithPath: "/bin/sleep")
    longProc.arguments = ["10"]
    try longProc.run()
    defer {
        if longProc.isRunning { longProc.terminate() }
        longProc.waitUntilExit()
    }
    check(
        UpdateInstaller.waitForProcessExit(pid: longProc.processIdentifier, timeout: 0.05) == .timedOut,
        "期限内に終了しない親プロセスでタイムアウトを返す")
    longProc.terminate()
    longProc.waitUntilExit()

    let storeDir = work.appendingPathComponent("Store", isDirectory: true)
    try fm.createDirectory(at: storeDir, withIntermediateDirectories: true)
    let (staleStaging, staleLock) = try UpdateInstaller.makeOwnedStagingRoot(in: storeDir)
    staleLock.release()
    let orphanCreating = UpdateInstaller.updatesDirectory(in: storeDir)
        .appendingPathComponent(".creating-orphan", isDirectory: true)
    try fm.createDirectory(at: orphanCreating, withIntermediateDirectories: false)
    let (mountedStale, mountedStaleLock) = try UpdateInstaller.makeOwnedStagingRoot(in: storeDir)
    mountedStaleLock.release()
    let emptyMount = mountedStale.appendingPathComponent("mount", isDirectory: true)
    try fm.createDirectory(at: emptyMount, withIntermediateDirectories: false)
    let (lockedStaging, ownerLease) = try UpdateInstaller.makeOwnedStagingRoot(in: storeDir)
    let (keepStaging, keepLock) = try UpdateInstaller.makeOwnedStagingRoot(in: storeDir)
    // keeping: のパス保護を所有ロックと独立して検証するため、最初の清掃前に keepLock を解放する。
    keepLock.release()
    check(
        lockedStaging.lastPathComponent.hasPrefix("staging-")
            && UpdateInstaller.isStagingInUse(lockedStaging)
            && !UpdateInstaller.isStagingInUse(keepStaging),
        "makeOwnedStagingRoot は公開時点で親ロックを保持し、解放済み領域はロックなしになる")
    UpdateInstaller.cleanupOldStaging(in: storeDir, keeping: keepStaging)
    check(
        !fm.fileExists(atPath: staleStaging.path) && !fm.fileExists(atPath: orphanCreating.path)
            && !fm.fileExists(atPath: mountedStale.path)
            && fm.fileExists(atPath: keepStaging.path) && fm.fileExists(atPath: lockedStaging.path),
        "古い領域・.creating-*・空の mount を削除し、keeping パス指定とリース保護をそれぞれ維持")
    let helperLease = FileLock.acquireExclusiveNonBlocking(at: UpdateInstaller.helperLockURL(in: lockedStaging))
    check(helperLease != nil, "ヘルパーへのオーバーラップリースを取得")
    ownerLease.release()
    check(UpdateInstaller.isStagingInUse(lockedStaging), "親ロック解放後もヘルパーロック中は保護を継続")
    UpdateInstaller.cleanupOldStaging(in: storeDir, keeping: keepStaging)
    check(fm.fileExists(atPath: lockedStaging.path), "ヘルパーロック中は別起動の清掃でも削除されない")
    helperLease?.release()
    check(!UpdateInstaller.isStagingInUse(lockedStaging), "両方のリース解放後は使用中ではない")
    UpdateInstaller.cleanupOldStaging(in: storeDir, keeping: keepStaging)
    check(!fm.fileExists(atPath: lockedStaging.path), "リース解放後は古いステージングを削除")

    // StagingHandoff: キャンセルと結果受け渡しの直列化を検証
    let (handoffRoot1, handoffLock1) = try UpdateInstaller.makeOwnedStagingRoot(in: storeDir)
    let handoff1 = StagingHandoff()
    handoff1.cancelAndDiscardIfUnclaimed()
    check(!handoff1.deliver(stagingRoot: handoffRoot1, ownerLock: handoffLock1), "キャンセル後の deliver は失敗する")
    handoffLock1.release()
    try? fm.removeItem(at: handoffRoot1)

    let (handoffRoot2, handoffLock2) = try UpdateInstaller.makeOwnedStagingRoot(in: storeDir)
    let handoff2 = StagingHandoff()
    check(handoff2.deliver(stagingRoot: handoffRoot2, ownerLock: handoffLock2), "未キャンセル時は deliver に成功")
    handoff2.cancelAndDiscardIfUnclaimed()
    check(
        !fm.fileExists(atPath: handoffRoot2.path) && handoff2.claim() == nil,
        "deliver 後に未引き取りのままキャンセルされた候補は同期的に削除され claim も失敗する")

    let (handoffRoot3, handoffLock3) = try UpdateInstaller.makeOwnedStagingRoot(in: storeDir)
    let handoff3 = StagingHandoff()
    check(handoff3.deliver(stagingRoot: handoffRoot3, ownerLock: handoffLock3), "引き取り用の deliver に成功")
    let claimed3 = handoff3.claim()
    check(claimed3 != nil, "未キャンセルの候補を claim で引き取れる")
    handoff3.cancelAndDiscardIfUnclaimed()
    check(
        fm.fileExists(atPath: handoffRoot3.path) && UpdateInstaller.isStagingInUse(handoffRoot3),
        "claim 済みの候補は cancelAndDiscardIfUnclaimed で削除されない")
    claimed3?.release()
    try? fm.removeItem(at: handoffRoot3)

    // 上限付き O_NOFOLLOW 読み取りの検証（Info.plist / TargetSnapshot）
    let symlinkPlistApp = work.appendingPathComponent("SymlinkPlist.app", isDirectory: true)
    try makeMockApp(at: symlinkPlistApp, version: "0.1.0")
    let targetPlist = symlinkPlistApp.appendingPathComponent("Contents/Info.plist")
    let externalPlist = work.appendingPathComponent("ExternalInfo.plist")
    try fm.moveItem(at: targetPlist, to: externalPlist)
    try fm.createSymbolicLink(at: targetPlist, withDestinationURL: externalPlist)
    check(TargetSnapshot.capture(at: symlinkPlistApp) == nil, "シンボリックリンクの Info.plist はスナップショット取得を拒否")
    let sizedPlistApp = work.appendingPathComponent("SizedPlist.app", isDirectory: true)
    try makeMockApp(at: sizedPlistApp, version: "0.1.0")
    let sizedPlistURL = sizedPlistApp.appendingPathComponent("Contents/Info.plist")
    let validUnderLimit = try PropertyListSerialization.data(
        fromPropertyList: [
            "CFBundleIdentifier": "jp.tamat.nagi",
            "CFBundleShortVersionString": "0.1.0",
            "CFBundleExecutable": "Nagi",
            "Padding": String(repeating: "a", count: 900_000),
        ], format: .xml, options: 0)
    check(validUnderLimit.count <= 1_048_576, "上限内の有効な plist テストデータを生成")
    try validUnderLimit.write(to: sizedPlistURL)
    check(TargetSnapshot.capture(at: sizedPlistApp) != nil, "1 MiB 以内の有効な Info.plist はスナップショット取得を受理")
    let validOverLimit = try PropertyListSerialization.data(
        fromPropertyList: [
            "CFBundleIdentifier": "jp.tamat.nagi",
            "CFBundleShortVersionString": "0.1.0",
            "CFBundleExecutable": "Nagi",
            "Padding": String(repeating: "a", count: 1_100_000),
        ], format: .xml, options: 0)
    check(validOverLimit.count > 1_048_576, "上限超えの有効な plist テストデータを生成")
    try validOverLimit.write(to: sizedPlistURL)
    check(TargetSnapshot.capture(at: sizedPlistApp) == nil, "1 MiB を超える有効な Info.plist はサイズ制限で拒否")

    let errorFile = UpdateInstaller.lastFailureURL(in: storeDir)
    UpdateInstaller.recordFailure("署名を確認できませんでした。", to: errorFile)
    check(UpdateInstaller.consumeLastFailure(in: storeDir) == "署名を確認できませんでした。", "前回の適用失敗を読み取り")
    check(UpdateInstaller.consumeLastFailure(in: storeDir) == nil, "読み取り後は失敗記録を削除")
    let longFailure =
        "復元失敗（退避先: .Nagi.update-12345678.app、配置先: /"
        + String(repeating: "very-long-folder/", count: 40) + "Nagi.app）"
    UpdateInstaller.recordFailure(longFailure, to: errorFile)
    let consumedLongFailure = UpdateInstaller.consumeLastFailure(in: storeDir)
    check(
        consumedLongFailure == longFailure && consumedLongFailure?.contains(".Nagi.update-12345678.app") == true,
        "長い配置先パスでも退避先名を含めて失敗記録を欠落せず保持")

    // 再起動をまたぐ外部 URL の引き継ぎ（マージ・サイズ上限・不正ファイル拒否・破損時保持）
    let linkA = URL(string: "https://example.org/a")!
    let linkB = URL(string: "https://example.org/b?x=1")!
    let linkC = URL(string: "https://example.org/c")!
    let badLink = URL(string: "file:///etc/passwd")!
    try UpdateInstaller.savePendingLinks([linkA, badLink, linkB], in: storeDir)
    try UpdateInstaller.savePendingLinks([linkC], in: storeDir)
    check((try UpdateInstaller.consumePendingLinks(in: storeDir)) == [linkA, linkB, linkC], "安全な外部 URL をマージ保存・復元")
    check((try UpdateInstaller.consumePendingLinks(in: storeDir)).isEmpty, "復元後は引き継ぎファイルを削除")

    // 破損した pending-links.json は damaged エラーと同一性を返し、同じファイルだけ別名で保全する
    let pendingFile = UpdateInstaller.pendingLinksURL(in: storeDir)
    try Data("{broken json".utf8).write(to: pendingFile)
    var damagedIdentity: FileIdentity?
    do {
        _ = try UpdateInstaller.consumePendingLinks(in: storeDir)
        check(false, "破損した保留 URL ファイルは読み取りに失敗する")
    } catch let error as PendingLinksError {
        if case .damaged(_, let identity) = error {
            damagedIdentity = identity
            check(identity != nil && fm.fileExists(atPath: pendingFile.path), "復号失敗時は damaged と同一性を返しファイルを保持")
        } else {
            check(false, "破損 JSON は damaged エラーとして区別する")
        }
    }
    // 警告表示中に正常ファイルへ差し替わった場合は保全せず読み込みをやり直せる
    try fm.removeItem(at: pendingFile)
    try UpdateInstaller.savePendingLinks([linkB], in: storeDir)
    check(
        (try UpdateInstaller.quarantineDamagedPendingLinks(in: storeDir, expecting: damagedIdentity)) == nil,
        "正常ファイルへ置き換わっていた場合は別名保全をスキップして nil を返す")
    check((try UpdateInstaller.consumePendingLinks(in: storeDir)) == [linkB], "差し替わった正常ファイルから URL を復元できる")

    // 同じ破損ファイルのままなら別名で保全して今後の保存を再開できる
    try Data("{broken json".utf8).write(to: pendingFile)
    var secondDamagedIdentity: FileIdentity?
    do {
        _ = try UpdateInstaller.consumePendingLinks(in: storeDir)
        check(false, "再度破損した保留 URL ファイルは失敗する")
    } catch let error as PendingLinksError {
        if case .damaged(_, let identity) = error { secondDamagedIdentity = identity }
    }
    if let quarantinedPending = try UpdateInstaller.quarantineDamagedPendingLinks(
        in: storeDir, expecting: secondDamagedIdentity)
    {
        let quarantinedContent = try String(contentsOf: quarantinedPending, encoding: .utf8)
        check(
            !fm.fileExists(atPath: pendingFile.path) && fm.fileExists(atPath: quarantinedPending.path)
                && quarantinedContent == "{broken json",
            "同じ破損ファイルだけ別名で保全して元の内容を維持")
        try UpdateInstaller.savePendingLinks([linkA], in: storeDir)
        check((try UpdateInstaller.consumePendingLinks(in: storeDir)) == [linkA], "破損ファイル保全後は新規保存と復元を再開できる")
        try fm.removeItem(at: quarantinedPending)
    } else {
        check(false, "同じ破損ファイルの別名保全に成功する")
    }

    // 引き継ぎファイルを読めても削除できなければ removalFailed エラーを返し、破損扱いせず再試行可能にする
    let roPendingStore = work.appendingPathComponent("ReadOnlyPendingStore", isDirectory: true)
    try fm.createDirectory(at: roPendingStore, withIntermediateDirectories: true)
    try UpdateInstaller.savePendingLinks([linkA], in: roPendingStore)
    let roUpdatesDir = UpdateInstaller.updatesDirectory(in: roPendingStore)
    try fm.setAttributes([.posixPermissions: 0o500], ofItemAtPath: roUpdatesDir.path)
    defer { try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: roUpdatesDir.path) }
    do {
        _ = try UpdateInstaller.consumePendingLinks(in: roPendingStore)
        check(false, "引き継ぎファイルを削除できない場合は失敗する")
    } catch let error as PendingLinksError {
        if case .removalFailed = error {
            check(
                fm.fileExists(atPath: UpdateInstaller.pendingLinksURL(in: roPendingStore).path),
                "削除失敗時は removalFailed を返し、破損扱いせずファイルを保持して再試行可能にする")
        } else {
            check(false, "削除失敗は damaged ではなく removalFailed として区別する")
        }
    }
    try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: roUpdatesDir.path)
    check((try UpdateInstaller.consumePendingLinks(in: roPendingStore)) == [linkA], "権限回復後の再試行で復元・削除に成功")

    // ActiveCleanupRegistry: 後続の回収で削除に成功したらレジストリから除外し、残存 mount がある場合は維持する
    let (regStaging, regLock) = try UpdateInstaller.makeOwnedStagingRoot(in: storeDir)
    regLock.release()
    _ = ActiveCleanupRegistry.shared.register(stagingRoot: regStaging)
    check(
        ActiveCleanupRegistry.shared.activeStagingRoots(in: storeDir).contains(where: {
            $0.path == regStaging.path
        }),
        "清掃レジストリに登録されたステージングを取得")
    let nonEmptyMount = regStaging.appendingPathComponent("mount", isDirectory: true)
    try fm.createDirectory(at: nonEmptyMount, withIntermediateDirectories: false)
    let mountMarker = nonEmptyMount.appendingPathComponent("still-mounted")
    try Data("busy".utf8).write(to: mountMarker)
    check(
        !UpdateInstaller.detachAndRemoveUnownedStaging(regStaging, detachIfNeeded: false)
            && fm.fileExists(atPath: regStaging.path)
            && ActiveCleanupRegistry.shared.activeStagingRoots(in: storeDir).contains(where: {
                $0.path == regStaging.path
            }),
        "mount が残っている場合はステージングを削除せずレジストリ登録も維持")
    try fm.removeItem(at: mountMarker)
    check(
        UpdateInstaller.detachAndRemoveUnownedStaging(regStaging, detachIfNeeded: false)
            && !fm.fileExists(atPath: regStaging.path)
            && !ActiveCleanupRegistry.shared.activeStagingRoots(in: storeDir).contains(where: {
                $0.path == regStaging.path
            }),
        "回収に成功したステージングはレジストリからも除外する")

    let oversizedLinks = Array(repeating: linkA, count: 15_000)
    do {
        try UpdateInstaller.savePendingLinks(oversizedLinks, in: storeDir)
        check(false, "サイズ上限超過の URL キューは保存に失敗する")
    } catch {
        check(true, "保存側で復元上限を超える URL キューを拒否")
    }
    try fm.createSymbolicLink(at: pendingFile, withDestinationURL: errorFile)
    do {
        try UpdateInstaller.savePendingLinks([linkA], in: storeDir)
        check(false, "シンボリックリンクへの URL 保存は失敗する")
    } catch {
        check(true, "通常ファイル以外の保存先を拒否")
    }
    do {
        _ = try UpdateInstaller.consumePendingLinks(in: storeDir)
        check(false, "シンボリックリンクの保留 URL ファイルは読み取りに失敗する")
    } catch {
        check(
            (try? fm.attributesOfItem(atPath: pendingFile.path)) != nil,
            "通常ファイル以外の保留 URL ファイルも削除せず保持")
    }
    try fm.removeItem(at: pendingFile)

    let installDir = work.appendingPathComponent("Apps", isDirectory: true)
    try fm.createDirectory(at: installDir, withIntermediateDirectories: true)
    let targetApp = installDir.appendingPathComponent("Nagi.app", isDirectory: true)
    try makeMockApp(at: targetApp, version: "0.1.0", marker: "old-version")
    let stagedNewApp = keepStaging.appendingPathComponent("Nagi.app", isDirectory: true)
    try makeMockApp(at: stagedNewApp, version: "0.2.0", marker: "new-version")

    // 対象欠落と候補欠落を区別する
    let missingTarget = installDir.appendingPathComponent("Missing.app", isDirectory: true)
    do {
        try UpdateInstaller.replaceBundleAndRelaunch(
            stagedApp: stagedNewApp,
            targetApp: missingTarget,
            stagingRoot: keepStaging,
            expectedVersion: v020!,
            supportsSwapRenaming: { _ in true },
            copyBundle: { src, dst in try fm.copyItem(at: src, to: dst) },
            verifyIncoming: { _, _, _ in },
            swapBundles: portableSwapDirectories,
            relaunch: { _ in true })
        check(false, "対象欠落は失敗する")
    } catch let error as UpdateInstaller.ReplaceFailure {
        check(!error.oldAppAvailable, "対象アプリ欠落時は oldAppAvailable = false")
    }
    let missingCandidate = keepStaging.appendingPathComponent("MissingCandidate.app", isDirectory: true)
    do {
        try UpdateInstaller.replaceBundleAndRelaunch(
            stagedApp: missingCandidate,
            targetApp: targetApp,
            stagingRoot: keepStaging,
            expectedVersion: v020!,
            supportsSwapRenaming: { _ in true },
            copyBundle: { src, dst in try fm.copyItem(at: src, to: dst) },
            verifyIncoming: { _, _, _ in },
            swapBundles: portableSwapDirectories,
            relaunch: { _ in true })
        check(false, "候補欠落は失敗する")
    } catch let error as UpdateInstaller.ReplaceFailure {
        check(error.oldAppAvailable, "対象が有効で候補のみ欠落時は旧版を再起動可能にする")
    }

    // 排他ロック取得中は別の更新処理を拒否する
    let lockURL = UpdateInstaller.installLockURL(in: storeDir)
    let activeInstallLock = FileLock.acquireExclusiveNonBlocking(at: lockURL)
    check(activeInstallLock != nil, "インストール排他ロックを取得")
    do {
        try UpdateInstaller.replaceBundleAndRelaunch(
            stagedApp: stagedNewApp,
            targetApp: targetApp,
            stagingRoot: keepStaging,
            expectedVersion: v020!,
            installLockURL: lockURL,
            supportsSwapRenaming: { _ in true },
            copyBundle: { src, dst in try fm.copyItem(at: src, to: dst) },
            verifyIncoming: { _, _, _ in },
            swapBundles: portableSwapDirectories,
            relaunch: { _ in true })
        check(false, "排他ロック中は同時置換を拒否")
    } catch let error as UpdateInstaller.ReplaceFailure {
        check(error.oldAppAvailable, "排他ロック競合時は旧版を保持して中止")
    }
    activeInstallLock?.release()

    // 交換非対応ボリュームでは現行版を触らずに拒否
    do {
        try UpdateInstaller.replaceBundleAndRelaunch(
            stagedApp: stagedNewApp,
            targetApp: targetApp,
            stagingRoot: keepStaging,
            expectedVersion: v020!,
            supportsSwapRenaming: { _ in false },
            copyBundle: { src, dst in try fm.copyItem(at: src, to: dst) },
            verifyIncoming: { _, _, _ in },
            swapBundles: portableSwapDirectories,
            relaunch: { _ in true })
        check(false, "交換非対応ボリュームでは置換を中止")
    } catch let error as UpdateInstaller.ReplaceFailure {
        check(error.oldAppAvailable, "交換非対応ボリュームでは旧版が利用可能のまま中止")
    }

    // 検証失敗時は元のアプリを保持し、残骸を残さない（FS 非依存の注入で検証）
    do {
        try UpdateInstaller.replaceBundleAndRelaunch(
            stagedApp: stagedNewApp,
            targetApp: targetApp,
            stagingRoot: keepStaging,
            expectedVersion: v020!,
            supportsSwapRenaming: { _ in true },
            copyBundle: { src, dst in try fm.copyItem(at: src, to: dst) },
            verifyIncoming: { _, _, _ in throw UpdateError.invalidSignature },
            swapBundles: portableSwapDirectories,
            relaunch: { _ in true })
        check(false, "置換直前の再検証失敗で中止")
    } catch let error as UpdateError {
        check(error == .invalidSignature, "TOCTOU 対策の再検証エラーを返す")
    }
    let stillOld = try String(contentsOf: targetApp.appendingPathComponent("Contents/marker.txt"), encoding: .utf8)
    let leftovers = try fm.contentsOfDirectory(atPath: installDir.path).filter { $0.hasPrefix(".Nagi.") }
    check(stillOld == "old-version" && leftovers.isEmpty, "失敗時は旧アプリ無傷で一時ファイルも残さない")

    // 再検証後に外部処理が対象を別版 (0.3.0) に差し替えた場合は検知して復元し、削除しない
    let externalApp = work.appendingPathComponent("External030.app", isDirectory: true)
    try makeMockApp(at: externalApp, version: "0.3.0", marker: "external-0.3.0")
    var injectedExternal = false
    var relaunchCalledAfterMismatch = false
    do {
        try UpdateInstaller.replaceBundleAndRelaunch(
            stagedApp: stagedNewApp,
            targetApp: targetApp,
            stagingRoot: keepStaging,
            expectedVersion: v020!,
            supportsSwapRenaming: { _ in true },
            copyBundle: { src, dst in try fm.copyItem(at: src, to: dst) },
            verifyIncoming: { _, _, _ in },
            swapBundles: { first, second in
                if !injectedExternal {
                    injectedExternal = true
                    try? fm.removeItem(at: second)
                    try? fm.copyItem(at: externalApp, to: second)
                }
                return portableSwapDirectories(first, second)
            },
            relaunch: { _ in
                relaunchCalledAfterMismatch = true
                return true
            })
        check(false, "外部置換を検知して中止")
    } catch let error as UpdateInstaller.ReplaceFailure {
        check(
            error.oldAppAvailable && !relaunchCalledAfterMismatch && error.message.contains(".Nagi.update-"),
            "外部変更時は起動せず自動復元し退避ファイル名を報告")
    }
    let preservedExternal = try String(
        contentsOf: targetApp.appendingPathComponent("Contents/marker.txt"), encoding: .utf8)
    let leftoversAfterExternal = try fm.contentsOfDirectory(atPath: installDir.path).filter {
        $0.hasPrefix(".Nagi.")
    }
    check(
        preservedExternal == "external-0.3.0" && leftoversAfterExternal.count == 1,
        "外部が配置した 0.3.0 を維持しロールバック時は退避候補を削除せず残す")
    for leftover in leftoversAfterExternal {
        try fm.removeItem(at: installDir.appendingPathComponent(leftover))
    }
    // 次テストのために targetApp を 0.1.0 に戻す
    try fm.removeItem(at: targetApp)
    try makeMockApp(at: targetApp, version: "0.1.0", marker: "old-version")

    // 新版の起動失敗時は旧版へ復元し、退避候補は削除せず報告する
    do {
        try UpdateInstaller.replaceBundleAndRelaunch(
            stagedApp: stagedNewApp,
            targetApp: targetApp,
            stagingRoot: keepStaging,
            expectedVersion: v020!,
            supportsSwapRenaming: { _ in true },
            copyBundle: { src, dst in try fm.copyItem(at: src, to: dst) },
            verifyIncoming: { _, _, _ in },
            swapBundles: portableSwapDirectories,
            relaunch: { _ in false })
        check(false, "新版起動失敗時はロールバックして失敗を返す")
    } catch let error as UpdateInstaller.ReplaceFailure {
        check(
            error.oldAppAvailable && error.message.contains(".Nagi.update-"),
            "起動失敗後のロールバック成功で旧版を復元し退避ファイル名を報告")
    }
    let restoredMarker = try String(
        contentsOf: targetApp.appendingPathComponent("Contents/marker.txt"), encoding: .utf8)
    let leftoversAfterRollback = try fm.contentsOfDirectory(atPath: installDir.path).filter {
        $0.hasPrefix(".Nagi.")
    }
    check(
        restoredMarker == "old-version" && leftoversAfterRollback.count == 1,
        "起動失敗後に旧版へ復元し、安全のためロールバック時は退避候補を削除せず残す")
    for leftover in leftoversAfterRollback {
        try fm.removeItem(at: installDir.appendingPathComponent(leftover))
    }

    // 起動失敗を待つ間に外部処理が targetApp を別版 (0.3.0) に差し替えた場合は C を上書き・削除しない
    do {
        try UpdateInstaller.replaceBundleAndRelaunch(
            stagedApp: stagedNewApp,
            targetApp: targetApp,
            stagingRoot: keepStaging,
            expectedVersion: v020!,
            supportsSwapRenaming: { _ in true },
            copyBundle: { src, dst in try fm.copyItem(at: src, to: dst) },
            verifyIncoming: { _, _, _ in },
            swapBundles: portableSwapDirectories,
            relaunch: { launchedURL in
                try? fm.removeItem(at: launchedURL)
                try? fm.copyItem(at: externalApp, to: launchedURL)
                return false
            })
        check(false, "起動失敗時の外部変更はエラーを返す")
    } catch let error as UpdateInstaller.ReplaceFailure {
        check(!error.oldAppAvailable, "起動中に外部配置された版がある場合は自動復元を行わない")
    }
    let keptExternalAfterFailedLaunch = try String(
        contentsOf: targetApp.appendingPathComponent("Contents/marker.txt"), encoding: .utf8)
    check(keptExternalAfterFailedLaunch == "external-0.3.0", "起動失敗時の復元で外部配置の 0.3.0 を削除しない")
    for leftover in try fm.contentsOfDirectory(atPath: installDir.path) where leftover.hasPrefix(".Nagi.") {
        try fm.removeItem(at: installDir.appendingPathComponent(leftover))
    }
    try fm.removeItem(at: targetApp)
    try makeMockApp(at: targetApp, version: "0.1.0", marker: "old-version")

    // 起動失敗を待つ間に退避先 incoming が別版 (0.3.0) に差し替えられていた場合、targetApp の復元成功扱いにしない
    do {
        try UpdateInstaller.replaceBundleAndRelaunch(
            stagedApp: stagedNewApp,
            targetApp: targetApp,
            stagingRoot: keepStaging,
            expectedVersion: v020!,
            supportsSwapRenaming: { _ in true },
            copyBundle: { src, dst in try fm.copyItem(at: src, to: dst) },
            verifyIncoming: { _, _, _ in },
            swapBundles: portableSwapDirectories,
            relaunch: { _ in
                if let backup = (try? fm.contentsOfDirectory(atPath: installDir.path))?
                    .first(where: { $0.hasPrefix(".Nagi.update-") })
                {
                    let backupPath = installDir.appendingPathComponent(backup, isDirectory: true)
                    try? fm.removeItem(at: backupPath)
                    try? fm.copyItem(at: externalApp, to: backupPath)
                }
                return false
            })
        check(false, "退避先差し替え時はロールバック成功にしない")
    } catch let error as UpdateInstaller.ReplaceFailure {
        check(
            !error.oldAppAvailable && error.message.contains(targetApp.path)
                && error.message.contains(".Nagi.update-"),
            "退避先が別版に差し替えられていた場合は oldAppAvailable = false と両方の配置先を報告")
    }
    let backupsAfterTamperedIncoming = try fm.contentsOfDirectory(atPath: installDir.path).filter {
        $0.hasPrefix(".Nagi.update-")
    }
    check(backupsAfterTamperedIncoming.count == 1, "退避先差し替え時は外部配置アプリを削除せず両方保持")
    let tamperedTargetMarker = try String(
        contentsOf: targetApp.appendingPathComponent("Contents/marker.txt"), encoding: .utf8)
    let tamperedBackupMarker = try String(
        contentsOf: installDir.appendingPathComponent(backupsAfterTamperedIncoming[0])
            .appendingPathComponent("Contents/marker.txt"), encoding: .utf8)
    check(
        tamperedTargetMarker == "new-version" && tamperedBackupMarker == "external-0.3.0",
        "退避先差し替え後は配置先と退避先の両方のアプリ内容を損なわずに保持")
    for leftover in backupsAfterTamperedIncoming {
        try fm.removeItem(at: installDir.appendingPathComponent(leftover))
    }
    try fm.removeItem(at: targetApp)
    try makeMockApp(at: targetApp, version: "0.1.0", marker: "old-version")

    // 初回交換で退避した対象がスナップショットを取れない不正ディレクトリだった場合、新版も削除せず両方を保持して報告
    let brokenExternal = work.appendingPathComponent("BrokenExternal.app", isDirectory: true)
    try fm.createDirectory(at: brokenExternal, withIntermediateDirectories: true)
    try Data("broken-external".utf8).write(to: brokenExternal.appendingPathComponent("broken-marker.txt"))
    var injectedBrokenExternal = false
    do {
        try UpdateInstaller.replaceBundleAndRelaunch(
            stagedApp: stagedNewApp,
            targetApp: targetApp,
            stagingRoot: keepStaging,
            expectedVersion: v020!,
            supportsSwapRenaming: { _ in true },
            copyBundle: { src, dst in try fm.copyItem(at: src, to: dst) },
            verifyIncoming: { _, _, _ in },
            swapBundles: { first, second in
                if !injectedBrokenExternal {
                    injectedBrokenExternal = true
                    try? fm.removeItem(at: second)
                    try? fm.copyItem(at: brokenExternal, to: second)
                }
                return portableSwapDirectories(first, second)
            },
            relaunch: { _ in true })
        check(false, "復元先スナップショット取得不可時はエラーを返す")
    } catch let error as UpdateInstaller.ReplaceFailure {
        check(
            !error.oldAppAvailable && error.message.contains(targetApp.path)
                && error.message.contains(".Nagi.update-"),
            "復元先を確認できない場合は oldAppAvailable = false と両方の配置先を報告")
    }
    let backupsAfterUnverifiableRestore = try fm.contentsOfDirectory(atPath: installDir.path).filter {
        $0.hasPrefix(".Nagi.update-")
    }
    check(backupsAfterUnverifiableRestore.count == 1, "復元先を確認できない場合は新版を削除せず両方を保持")
    let brokenRestoredMarker = try String(
        contentsOf: targetApp.appendingPathComponent("broken-marker.txt"), encoding: .utf8)
    let keptNewCandidateMarker = try String(
        contentsOf: installDir.appendingPathComponent(backupsAfterUnverifiableRestore[0])
            .appendingPathComponent("Contents/marker.txt"), encoding: .utf8)
    check(
        brokenRestoredMarker == "broken-external" && keptNewCandidateMarker == "new-version",
        "復元先スナップショット取得不可時は配置先の復元内容と退避先の新版を両方保持")
    for leftover in backupsAfterUnverifiableRestore {
        try fm.removeItem(at: installDir.appendingPathComponent(leftover))
    }
    try fm.removeItem(at: targetApp)
    try makeMockApp(at: targetApp, version: "0.1.0", marker: "old-version")

    // 復元交換後に退避先が新版でない不一致を検出しても、由来を確定できないため追加の再交換は行わず両方を保持して報告する
    let mismatchSwapAttempts = LockedState(0)
    do {
        try UpdateInstaller.replaceBundleAndRelaunch(
            stagedApp: stagedNewApp,
            targetApp: targetApp,
            stagingRoot: keepStaging,
            expectedVersion: v020!,
            supportsSwapRenaming: { _ in true },
            copyBundle: { src, dst in try fm.copyItem(at: src, to: dst) },
            verifyIncoming: { _, _, _ in },
            swapBundles: { first, second in
                let count = mismatchSwapAttempts.withLock { c -> Int in
                    c += 1
                    return c
                }
                if count == 1 { return portableSwapDirectories(first, second) }
                if count == 2 {
                    // 復元交換の直後に退避先だけが別版 (0.3.0) に差し替わった状況を模擬する
                    let ok = portableSwapDirectories(first, second)
                    try? fm.removeItem(at: first)
                    try? fm.copyItem(at: externalApp, to: first)
                    return ok
                }
                return false
            },
            relaunch: { _ in false })
        check(false, "復元交換後の退避先不一致はエラーを返す")
    } catch let error as UpdateInstaller.ReplaceFailure {
        check(
            !error.oldAppAvailable && error.message.contains(targetApp.path)
                && error.message.contains(".Nagi.update-"),
            "復元交換後の退避先不一致時は oldAppAvailable = false と両方の配置先を報告")
    }
    check(mismatchSwapAttempts.withLock { $0 } == 2, "復元交換後の退避先不一致では 3 回目の再交換を行わない")
    let backupsAfterMismatch = try fm.contentsOfDirectory(atPath: installDir.path).filter {
        $0.hasPrefix(".Nagi.update-")
    }
    check(backupsAfterMismatch.count == 1, "退避先不一致時も両方のアプリを削除せず保持")
    let mismatchTargetMarker = try String(
        contentsOf: targetApp.appendingPathComponent("Contents/marker.txt"), encoding: .utf8)
    let mismatchBackupMarker = try String(
        contentsOf: installDir.appendingPathComponent(backupsAfterMismatch[0])
            .appendingPathComponent("Contents/marker.txt"), encoding: .utf8)
    check(
        mismatchTargetMarker == "old-version" && mismatchBackupMarker == "external-0.3.0",
        "退避先不一致時は復元済みの旧版を正規パスに残し、退避先の別版も移動せず保持")
    for leftover in backupsAfterMismatch {
        try fm.removeItem(at: installDir.appendingPathComponent(leftover))
    }
    try fm.removeItem(at: targetApp)
    try makeMockApp(at: targetApp, version: "0.1.0", marker: "old-version")

    // 復元交換の後に別処理が targetApp を別版 (0.3.0) へ置き換えた場合、3 回目の交換で戻さず C を正規パスに維持する
    let postRollbackReplaceAttempts = LockedState(0)
    do {
        try UpdateInstaller.replaceBundleAndRelaunch(
            stagedApp: stagedNewApp,
            targetApp: targetApp,
            stagingRoot: keepStaging,
            expectedVersion: v020!,
            supportsSwapRenaming: { _ in true },
            copyBundle: { src, dst in try fm.copyItem(at: src, to: dst) },
            verifyIncoming: { _, _, _ in },
            swapBundles: { first, second in
                let count = postRollbackReplaceAttempts.withLock { c -> Int in
                    c += 1
                    return c
                }
                let ok = portableSwapDirectories(first, second)
                if count == 2 {
                    // 復元交換の直後に別処理が正規パスへ 0.3.0 を配置した状況を模擬する
                    try? fm.removeItem(at: second)
                    try? fm.copyItem(at: externalApp, to: second)
                }
                return ok
            },
            relaunch: { _ in false })
        check(false, "復元交換後の外部配置はエラーを返す")
    } catch let error as UpdateInstaller.ReplaceFailure {
        check(
            !error.oldAppAvailable && error.message.contains(targetApp.path)
                && error.message.contains(".Nagi.update-"),
            "復元交換後に正規パスへ別版が置かれた場合は oldAppAvailable = false と両方の配置先を報告")
    }
    check(postRollbackReplaceAttempts.withLock { $0 } == 2, "復元交換後に正規パスへ別版が置かれた場合は 3 回目の交換を行わない")
    let backupsAfterPostRollbackReplace = try fm.contentsOfDirectory(atPath: installDir.path).filter {
        $0.hasPrefix(".Nagi.update-")
    }
    check(backupsAfterPostRollbackReplace.count == 1, "復元交換後の外部配置時も両方のアプリを保持")
    let postRollbackTargetMarker = try String(
        contentsOf: targetApp.appendingPathComponent("Contents/marker.txt"), encoding: .utf8)
    let postRollbackBackupMarker = try String(
        contentsOf: installDir.appendingPathComponent(backupsAfterPostRollbackReplace[0])
            .appendingPathComponent("Contents/marker.txt"), encoding: .utf8)
    check(
        postRollbackTargetMarker == "external-0.3.0" && postRollbackBackupMarker == "new-version",
        "復元交換後に置かれた 0.3.0 を正規パスに残し、起動できなかった新版は退避先に残す")
    for leftover in backupsAfterPostRollbackReplace {
        try fm.removeItem(at: installDir.appendingPathComponent(leftover))
    }
    try fm.removeItem(at: targetApp)
    try makeMockApp(at: targetApp, version: "0.1.0", marker: "old-version")

    // 新版の起動成功中に退避先 incoming が別アプリへ差し替わっていた場合は削除しない
    let (tamperedSuccessStaging, tamperedSuccessLock) = try UpdateInstaller.makeOwnedStagingRoot(in: storeDir)
    let tamperedSuccessStagedApp = tamperedSuccessStaging.appendingPathComponent("Nagi.app", isDirectory: true)
    try makeMockApp(at: tamperedSuccessStagedApp, version: "0.2.0", marker: "new-version")
    tamperedSuccessLock.release()
    try UpdateInstaller.replaceBundleAndRelaunch(
        stagedApp: tamperedSuccessStagedApp,
        targetApp: targetApp,
        stagingRoot: tamperedSuccessStaging,
        expectedVersion: v020!,
        installLockURL: lockURL,
        supportsSwapRenaming: { _ in true },
        copyBundle: { src, dst in try fm.copyItem(at: src, to: dst) },
        verifyIncoming: { _, _, _ in },
        swapBundles: portableSwapDirectories,
        relaunch: { _ in
            if let backup = (try? fm.contentsOfDirectory(atPath: installDir.path))?
                .first(where: { $0.hasPrefix(".Nagi.update-") })
            {
                let backupPath = installDir.appendingPathComponent(backup, isDirectory: true)
                try? fm.removeItem(at: backupPath)
                try? fm.copyItem(at: externalApp, to: backupPath)
            }
            return true
        })
    let keptAfterTamperedSuccess = try fm.contentsOfDirectory(atPath: installDir.path).filter {
        $0.hasPrefix(".Nagi.update-")
    }
    check(keptAfterTamperedSuccess.count == 1, "起動成功後に退避先が別アプリへ差し替わっていた場合は削除しない")
    let keptTamperedSuccessMarker = try String(
        contentsOf: installDir.appendingPathComponent(keptAfterTamperedSuccess[0])
            .appendingPathComponent("Contents/marker.txt"), encoding: .utf8)
    check(keptTamperedSuccessMarker == "external-0.3.0", "起動成功後に差し替わった外部アプリを損なわず保持")
    for leftover in keptAfterTamperedSuccess {
        try fm.removeItem(at: installDir.appendingPathComponent(leftover))
    }
    try fm.removeItem(at: targetApp)
    try makeMockApp(at: targetApp, version: "0.1.0", marker: "old-version")

    // 新版の起動失敗かつ復元 swap も失敗した場合は旧版バックアップを消さずに保持する
    let swapAttempts = LockedState(0)
    do {
        try UpdateInstaller.replaceBundleAndRelaunch(
            stagedApp: stagedNewApp,
            targetApp: targetApp,
            stagingRoot: keepStaging,
            expectedVersion: v020!,
            supportsSwapRenaming: { _ in true },
            copyBundle: { src, dst in try fm.copyItem(at: src, to: dst) },
            verifyIncoming: { _, _, _ in },
            swapBundles: { first, second in
                let count = swapAttempts.withLock { c -> Int in
                    c += 1
                    return c
                }
                if count == 1 { return portableSwapDirectories(first, second) }
                return false
            },
            relaunch: { _ in false })
        check(false, "ロールバック失敗時はエラーを返す")
    } catch let error as UpdateInstaller.ReplaceFailure {
        check(!error.oldAppAvailable, "ロールバック失敗時は oldAppAvailable = false")
    }
    let preservedBackups = try fm.contentsOfDirectory(atPath: installDir.path).filter {
        $0.hasPrefix(".Nagi.update-")
    }
    check(preservedBackups.count == 1, "ロールバック失敗時は旧版バックアップを消さずに残す")
    let backupURL = installDir.appendingPathComponent(preservedBackups[0], isDirectory: true)
    check(portableSwapDirectories(backupURL, targetApp), "テスト環境を旧版へ戻す")
    try fm.removeItem(at: backupURL)

    // 正常置換（FS 非依存注入）: 起動確認までは旧版バックアップが保持され、成功後に削除される
    var backupExistedDuringRelaunch = false
    try UpdateInstaller.replaceBundleAndRelaunch(
        stagedApp: stagedNewApp,
        targetApp: targetApp,
        stagingRoot: keepStaging,
        expectedVersion: v020!,
        installLockURL: lockURL,
        supportsSwapRenaming: { _ in true },
        copyBundle: { src, dst in try fm.copyItem(at: src, to: dst) },
        verifyIncoming: { _, _, _ in },
        swapBundles: portableSwapDirectories,
        relaunch: { launchedURL in
            let during = (try? fm.contentsOfDirectory(atPath: installDir.path)) ?? []
            backupExistedDuringRelaunch =
                launchedURL == targetApp && during.contains(where: { $0.hasPrefix(".Nagi.update-") })
            return true
        })
    let nowNew = try String(contentsOf: targetApp.appendingPathComponent("Contents/marker.txt"), encoding: .utf8)
    let afterLeftovers = try fm.contentsOfDirectory(atPath: installDir.path).filter { $0.hasPrefix(".Nagi.") }
    check(backupExistedDuringRelaunch, "新版の起動確認が完了するまで旧版を保持")
    check(nowNew == "new-version" && afterLeftovers.isEmpty, "置換し起動成功後に旧版を削除")
    check(!fm.fileExists(atPath: keepStaging.path), "置換成功後にステージングを削除")

    // 実ボリュームが RENAME_SWAP 対応の場合のみ実際の renamex_np 動作を確認する
    if UpdateInstaller.defaultSupportsSwapRenaming(at: targetApp) {
        let (realStaging, realOwnerLock) = try UpdateInstaller.makeOwnedStagingRoot(in: storeDir)
        let realStagedApp = realStaging.appendingPathComponent("Nagi.app", isDirectory: true)
        try makeMockApp(at: realStagedApp, version: "0.3.0", marker: "real-swap-0.3.0")
        let realLease = FileLock.acquireExclusiveNonBlocking(at: UpdateInstaller.helperLockURL(in: realStaging))
        realOwnerLock.release()
        defer { realLease?.release() }
        try UpdateInstaller.replaceBundleAndRelaunch(
            stagedApp: realStagedApp,
            targetApp: targetApp,
            stagingRoot: realStaging,
            expectedVersion: AppVersion("0.3.0")!,
            installLockURL: lockURL,
            copyBundle: { src, dst in try fm.copyItem(at: src, to: dst) },
            verifyIncoming: { _, _, _ in },
            relaunch: { _ in true })
        let realSwapped = try String(
            contentsOf: targetApp.appendingPathComponent("Contents/marker.txt"), encoding: .utf8)
        check(
            realSwapped == "real-swap-0.3.0" && !fm.fileExists(atPath: realStaging.path), "実ボリュームで RENAME_SWAP が動作"
        )
    }

    // ヘルパー起動ハンドシェイクと引数検証
    let (helperStaging, helperOwnerLock) = try UpdateInstaller.makeOwnedStagingRoot(in: storeDir)
    let helperPrepared = PreparedUpdate(
        release: parsed,
        stagedApp: helperStaging.appendingPathComponent("Nagi.app", isDirectory: true),
        stagingRoot: helperStaging)
    let okHelper = work.appendingPathComponent("ok-helper.sh")
    try Data("#!/bin/sh\nprintf 'OK\\n'\n".utf8).write(to: okHelper)
    try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: okHelper.path)
    check(
        UpdateInstaller.launchHelper(
            prepared: helperPrepared, targetApp: targetApp, storeDirectory: storeDir, executableURL: okHelper),
        "ヘルパーの OK 応答で起動ハンドシェイクが成功")
    check(
        !UpdateInstaller.launchHelper(
            prepared: helperPrepared, targetApp: targetApp, storeDirectory: storeDir,
            executableURL: URL(fileURLWithPath: "/usr/bin/false")),
        "ヘルパーが OK を返さない場合は起動失敗と判定")
    helperOwnerLock.release()
    try? fm.removeItem(at: helperStaging)

    // 終了後のクリーンアップヘルパーの引数検証と動作検証
    check(
        UpdateInstaller.handleHelperInvocationIfNeeded(
            arguments: ["Nagi", UpdateInstaller.cleanupFlag, String(shortPID), "Updates/staging-relative"])
            == 2,
        "相対パスのクリーンアップ引数を URL 変換前に拒否")
    check(
        UpdateInstaller.handleHelperInvocationIfNeeded(
            arguments: ["Nagi", UpdateInstaller.cleanupFlag, String(shortPID), "/tmp/not-updates/staging-bad"])
            == 2,
        "Updates 配下以外のクリーンアップ対象パスを拒否")
    let (cleanupTarget, cleanupLock) = try UpdateInstaller.makeOwnedStagingRoot(in: storeDir)
    check(
        UpdateInstaller.handleHelperInvocationIfNeeded(
            arguments: ["Nagi", UpdateInstaller.cleanupFlag, String(shortPID), cleanupTarget.path]) == 0
            && fm.fileExists(atPath: cleanupTarget.path),
        "親ロック保持中のステージングはクリーンアップヘルパーでも削除しない")
    cleanupLock.release()
    check(
        UpdateInstaller.handleHelperInvocationIfNeeded(
            arguments: ["Nagi", UpdateInstaller.cleanupFlag, String(shortPID), cleanupTarget.path]) == 0
            && !fm.fileExists(atPath: cleanupTarget.path),
        "ロック解放後のステージングはクリーンアップヘルパーが削除する")

    check(UpdateInstaller.handleHelperInvocationIfNeeded(arguments: ["Nagi"]) == nil, "通常起動はヘルパー扱いしない")
    check(
        UpdateInstaller.handleHelperInvocationIfNeeded(
            arguments: [
                "Nagi", UpdateInstaller.helperFlag, "99999", "relative/a.app", "/tmp/b.app",
                "/tmp/Updates/staging-1", "/tmp/Updates/last-install-error.txt", "0.2.0",
            ])
            == 2,
        "相対パスのヘルパー引数を URL 変換前に拒否")
    check(
        UpdateInstaller.handleHelperInvocationIfNeeded(
            arguments: [
                "Nagi", UpdateInstaller.helperFlag, "99999", "/tmp/a.app", "/tmp/b.app", "/tmp/bad", "/tmp/err",
                "0.2.0",
            ])
            == 2,
        "不正なパスのヘルパー引数を拒否")

    // 9. AppUpdater 状態マシン（非同期・DI・試行ごとの分離ゲート）
    let suiteName = "local.nagi.updater.test.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suiteName)!
    defer { defaults.removePersistentDomain(forName: suiteName) }

    var clock = Date(timeIntervalSince1970: 1_800_000_000)
    struct MockControl {
        var fetchCount = 0
        var fetchResult: Result<AppRelease, Error>
        var prepareCount = 0
        var prepareShouldFail = false
        var eligibility: InstallEligibility = .eligible
        var nextGate: PrepareGate?
    }
    let mock = LockedState(MockControl(fetchResult: .success(parsed)))

    var autoNotified = [AppVersion]()
    var manualReadyNotified = [AppVersion]()
    var restartRequests = 0

    let updaterStore = work.appendingPathComponent("UpdaterStore", isDirectory: true)
    try fm.createDirectory(at: updaterStore, withIntermediateDirectories: true)
    _ = try UpdateInstaller.prepareUpdatesRoot(in: updaterStore)
    UpdateInstaller.recordFailure("前回の置換に失敗しました。", to: UpdateInstaller.lastFailureURL(in: updaterStore))

    let updater = AppUpdater(
        storeDirectory: updaterStore,
        currentVersion: v010!,
        eligibilityProvider: { mock.withLock { $0.eligibility } },
        defaults: defaults,
        now: { clock },
        fetchRelease: {
            try mock.withLock { state in
                state.fetchCount += 1
                return state.fetchResult
            }.get()
        },
        prepareUpdate: { release, stagingRoot, onProgress, onVerifying in
            let (gate, shouldFail) = mock.withLock { state -> (PrepareGate?, Bool) in
                state.prepareCount += 1
                let currentGate = state.nextGate
                state.nextGate = nil
                return (currentGate, state.prepareShouldFail)
            }
            onProgress(50, release.dmgSize)
            gate?.markStarted()
            if let gate {
                try await gate.waitForReleaseOrCancel()
            }
            try Task.checkCancellation()
            onVerifying()
            if shouldFail { throw UpdateError.checksumMismatch }
            let app = stagingRoot.appendingPathComponent("Nagi.app", isDirectory: true)
            try makeMockApp(at: app, version: release.version.raw)
            return PreparedUpdate(release: release, stagedApp: app, stagingRoot: stagingRoot)
        })
    updater.onAutomaticUpdateAvailable = { autoNotified.append($0.version) }
    updater.onUpdateReadyForManualRestart = { manualReadyNotified.append($0.version) }
    updater.onReadyToRestart = { restartRequests += 1 }

    updater.begin()
    check(updater.previousInstallError == "前回の置換に失敗しました。", "前回の更新失敗を通常トーストとは別に保持")
    updater.dismissPreviousInstallError()
    check(updater.previousInstallError == nil, "明示的に閉じるまで保持し、閉じたら消去")
    for _ in 0..<50 where updater.phase == .checking { try await Task.sleep(nanoseconds: 10_000_000) }
    check(updater.phase == .available(parsed) && updater.hasUpdate, "自動確認で新バージョンを検出")
    check(autoNotified == [v020!], "自動確認で更新通知コールバックを発火")
    check(mock.withLock { $0.fetchCount } == 1, "初回自動確認は 1 回だけ実行")

    // 24 時間制限を 1 時間の再試行制限とは独立に検証（86399 秒後は 1 時間制限を超えるが 24 時間制限でスキップ）
    clock = clock.addingTimeInterval(86399)
    updater.check()
    check(updater.phase != .checking, "86399 秒後は 24 時間制限で即座に確認中へ遷移しない")
    try await Task.sleep(nanoseconds: 50_000_000)
    check(mock.withLock { $0.fetchCount } == 1, "86399 秒後の自動確認は 24 時間制限でスキップ")

    // ちょうど 24 時間（86400 秒）経過後に再自動チェックしても同バージョンは重複通知しない
    clock = clock.addingTimeInterval(1)
    updater.check()
    for _ in 0..<50 where updater.phase == .checking { try await Task.sleep(nanoseconds: 10_000_000) }
    check(mock.withLock { $0.fetchCount } == 2 && autoNotified == [v020!], "86400 秒後に再確認し同バージョンの通知は重複させない")

    // 開始通知が来ない場合は期限切れで待機を終了することを確認（期限切れ先行でも停止しない）
    let neverStarted = PrepareGate()
    check(await !neverStarted.waitUntilStarted(timeoutSeconds: 0.02), "準備が始まらない待機は期限切れで false を返す")
    check(await !neverStarted.waitUntilStarted(timeoutSeconds: 0.02), "すでに期限切れのゲートでも停止せず false を返す")

    // 進行中ワーカーが終わる前にタイムアウトした場合は false と未掃除ルートを返し、完了後は true になる
    let timeoutGate = PrepareGate()
    mock.withLock { $0.nextGate = timeoutGate }
    updater.startUpdate()
    check(await timeoutGate.waitUntilStarted(timeoutSeconds: 5), "クリーンアップ待機タイムアウト検証の準備処理が開始された")
    check(
        !updater.waitForBackgroundCleanup(timeout: 0.02) && !updater.pendingCleanupStagingRoots().isEmpty,
        "ワーカー進行中の待機タイムアウト時は false と未掃除ステージングを返す")
    updater.cancelDownload()
    check(updater.phase == .available(parsed), "ダウンロードキャンセル後に available へ戻る")
    check(updater.waitForBackgroundCleanup(timeout: 5), "キャンセル後のワーカー掃除完了で true を返す")
    let afterCancel = try fm.contentsOfDirectory(atPath: UpdateInstaller.updatesDirectory(in: updaterStore).path)
    check(!afterCancel.contains(where: { $0.hasPrefix("staging-") }), "キャンセル時にワーカー完了後の一時フォルダを削除")

    // ダウンロード開始後に書き込み権限を失った場合、自動再起動経路でも資格を再確認して候補を保持する
    let lostPermGate = PrepareGate()
    mock.withLock { $0.nextGate = lostPermGate }
    updater.startUpdate()
    check(await lostPermGate.waitUntilStarted(timeoutSeconds: 5), "権限変化検証の準備処理が開始された")
    mock.withLock { $0.eligibility = .notWritable }
    lostPermGate.release()
    for _ in 0..<50 where updater.isBusy { try await Task.sleep(nanoseconds: 10_000_000) }
    if case .readyToInstall(let keptAuto) = updater.phase {
        check(
            keptAuto.release == parsed && restartRequests == 0 && updater.installBlockedReason != nil
                && fm.fileExists(atPath: keptAuto.stagingRoot.path),
            "自動再起動直前の資格再確認で不適格なら終了せず readyToInstall に候補を保持")
    } else {
        check(false, "自動経路の不適格検出で readyToInstall へ保持")
    }
    updater.discardPreparedUpdate()
    mock.withLock { $0.eligibility = .eligible }
    manualReadyNotified.removeAll()

    // ダウンロード中に About を閉じた場合は、別試行のゲートで完了しても自動再起動せず readyToInstall で待つ
    let manualGate = PrepareGate()
    mock.withLock { $0.nextGate = manualGate }
    updater.startUpdate()
    check(await manualGate.waitUntilStarted(timeoutSeconds: 5), "手動待機検証の準備処理が開始された")
    updater.deferAutomaticRestart()
    manualGate.release()
    for _ in 0..<50 where updater.isBusy { try await Task.sleep(nanoseconds: 10_000_000) }
    if case .readyToInstall(let prepared) = updater.phase {
        check(
            prepared.release == parsed && restartRequests == 0 && manualReadyNotified == [v020!]
                && !updater.readyBannerDismissed,
            "About を閉じた後は準備完了しても自動再起動せずバナー表示状態で待つ")
    } else {
        check(false, "About を閉じた後の準備完了で readyToInstall へ遷移")
    }
    updater.dismissReadyBanner()
    check(updater.readyBannerDismissed, "準備完了バナーを閉じられる")

    // 一時的な権限不足で「再起動して適用」しても準備済み候補とステージングを失わない
    let countBeforeBlocked = mock.withLock { $0.prepareCount }
    mock.withLock { $0.eligibility = .notWritable }
    updater.startUpdate()
    if case .readyToInstall(let kept) = updater.phase {
        check(
            kept.release == parsed && updater.installBlockedReason == InstallEligibility.notWritable.reason
                && fm.fileExists(atPath: kept.stagingRoot.path) && restartRequests == 0,
            "一時的な権限不足でも readyToInstall とステージングを保持して理由を表示")
    } else {
        check(false, "一時的な権限不足で failed へ遷移して候補を失わない")
    }
    // 別の不適格状態へ変わったら refreshEligibility で拒否理由を最新化する
    mock.withLock { $0.eligibility = .readOnlyVolume }
    updater.refreshEligibility()
    check(
        updater.installBlockedReason == InstallEligibility.readOnlyVolume.reason,
        "適格性の再確認で不適格理由が別の状態へ変わった場合も拒否理由を同期")
    // 適格に戻ったら refreshEligibility で拒否理由を消す
    mock.withLock { $0.eligibility = .eligible }
    updater.refreshEligibility()
    check(updater.installBlockedReason == nil, "適格回復後の再確認で拒否理由を消去")
    // 権限回復後は再ダウンロードせずそのまま適用へ進める
    updater.startUpdate()
    check(
        updater.phase == .installing(parsed) && updater.installBlockedReason == nil
            && mock.withLock { $0.prepareCount } == countBeforeBlocked && restartRequests == 1,
        "権限回復後は再ダウンロードせず準備済み候補で再起動を要求")
    updater.cancelPendingRestart()

    // 権限不足のままでも破棄できる
    mock.withLock { $0.eligibility = .notWritable }
    updater.startUpdate()
    check(updater.installBlockedReason != nil, "再度権限不足を検出")
    updater.discardPreparedUpdate()
    check(
        updater.phase == .available(parsed) && updater.installBlockedReason == nil,
        "権限不足の拒否表示中でも準備済み候補を破棄できる")
    mock.withLock { $0.eligibility = .eligible }

    // 準備失敗時はステージングを削除して failed へ遷移
    mock.withLock { $0.prepareShouldFail = true }
    updater.startUpdate()
    for _ in 0..<50 where updater.isBusy { try await Task.sleep(nanoseconds: 10_000_000) }
    if case .failed(_, let failedRelease) = updater.phase {
        check(failedRelease == parsed, "失敗後も対象リリース情報を保持して再試行可能")
    } else {
        check(false, "検証失敗時は failed 状態へ遷移")
    }
    check(updater.waitForBackgroundCleanup(timeout: 5), "準備失敗時のステージング回収が完了する")
    let remainingAfterFail = try fm.contentsOfDirectory(
        atPath: UpdateInstaller.updatesDirectory(in: updaterStore).path)
    check(!remainingAfterFail.contains(where: { $0.hasPrefix("staging-") }), "準備失敗時に一時フォルダを削除")

    // リトライ成功 → 再起動要求 → 終了キャンセル → readyToInstall で再ダウンロードなしに再実行
    mock.withLock { $0.prepareShouldFail = false }
    updater.startUpdate()
    for _ in 0..<50 where updater.phase != .installing(parsed) { try await Task.sleep(nanoseconds: 10_000_000) }
    check(restartRequests == 2 && updater.phase == .installing(parsed), "About を開いたまま完了すれば自動で再起動を要求")
    updater.cancelPendingRestart()
    if case .readyToInstall(let prepared) = updater.phase {
        check(prepared.release == parsed && updater.consumePendingInstall() == nil, "キャンセル時は終了時適用を解除")
    } else {
        check(false, "終了キャンセル後は readyToInstall へ戻る")
    }
    // 破棄操作の検証（readyToInstall 状態から破棄して再取得できること）
    let countBeforeReuse = mock.withLock { $0.prepareCount }
    updater.startUpdate()
    check(mock.withLock { $0.prepareCount } == countBeforeReuse && restartRequests == 3, "準備済みから再ダウンロードなしで再起動を要求")
    updater.cancelPendingRestart()
    updater.discardPreparedUpdate()
    check(updater.phase == .available(parsed), "準備済みの破棄で available へ戻る")
    check(updater.waitForBackgroundCleanup(timeout: 5), "破棄に伴うステージングの物理削除が完了する")
    let afterDiscard = try fm.contentsOfDirectory(
        atPath: UpdateInstaller.updatesDirectory(in: updaterStore).path)
    check(!afterDiscard.contains(where: { $0.hasPrefix("staging-") }), "破棄時に一時フォルダを削除")

    // 破棄後は再度準備でき、consumePendingInstall は 1 度だけ取り出せる
    updater.startUpdate()
    for _ in 0..<50 where updater.phase != .installing(parsed) { try await Task.sleep(nanoseconds: 10_000_000) }
    check(mock.withLock { $0.prepareCount } == countBeforeReuse + 1, "破棄後の再開始では再準備を実行")
    let consumed = updater.consumePendingInstall()
    check(consumed?.release == parsed && updater.consumePendingInstall() == nil, "適用予約を 1 度だけ取り出す")
    if let consumed {
        // ヘルパーが .helper.lock を保持している間は discardAbortedInstall でも削除せず、未回収追跡にも入れない
        let helperHolding = FileLock.acquireExclusiveNonBlocking(
            at: UpdateInstaller.helperLockURL(in: consumed.stagingRoot))
        check(helperHolding != nil, "中止時のヘルパーロック検証用リースを取得")
        updater.discardAbortedInstall(consumed)
        check(
            fm.fileExists(atPath: consumed.stagingRoot.path)
                && updater.pendingCleanupStagingRoots().isEmpty,
            "ヘルパーが .helper.lock を保持している間は所有権を維持して削除も回収予約もしない")
        helperHolding?.release()
        // 非空の mount があると削除に失敗し、回収対象として追跡に残る
        let stuckMount = consumed.stagingRoot.appendingPathComponent("mount", isDirectory: true)
        try fm.createDirectory(at: stuckMount, withIntermediateDirectories: false)
        let stuckFile = stuckMount.appendingPathComponent("busy")
        try Data("busy".utf8).write(to: stuckFile)
        updater.discardAbortedInstall(consumed)
        check(
            fm.fileExists(atPath: consumed.stagingRoot.path)
                && updater.pendingCleanupStagingRoots().contains(where: { $0.path == consumed.stagingRoot.path }),
            "削除できなかった未所有ステージングは回収対象として追跡に残す")
        try fm.removeItem(at: stuckFile)
        updater.discardAbortedInstall(consumed)
        check(
            !fm.fileExists(atPath: consumed.stagingRoot.path)
                && updater.pendingCleanupStagingRoots().isEmpty,
            "削除成功後は追跡からも解除する")
    }

    // 最新版チェックと手動エラー
    let upToDateUpdater = AppUpdater(
        storeDirectory: updaterStore,
        currentVersion: v020!,
        eligibilityProvider: { .developmentBuild },
        defaults: defaults,
        now: { clock },
        fetchRelease: { parsed })
    upToDateUpdater.check(manual: true)
    for _ in 0..<50 where upToDateUpdater.phase == .checking { try await Task.sleep(nanoseconds: 10_000_000) }
    check(upToDateUpdater.phase == .upToDate && !upToDateUpdater.hasUpdate, "現在版と同じなら最新と判定")

    let failingUpdater = AppUpdater(
        storeDirectory: updaterStore,
        currentVersion: v010!,
        eligibilityProvider: { .eligible },
        defaults: defaults,
        now: { clock },
        fetchRelease: { throw UpdateError.network })
    failingUpdater.check(manual: true)
    for _ in 0..<50 where failingUpdater.phase == .checking { try await Task.sleep(nanoseconds: 10_000_000) }
    if case .failed = failingUpdater.phase {
        check(true, "手動確認の通信失敗をエラー表示")
    } else {
        check(false, "手動確認の通信失敗を検出")
    }

    // 開発ビルドなど非対象環境ではダウンロードを開始しない
    let blockedPrepare = LockedState(false)
    let devUpdater = AppUpdater(
        storeDirectory: updaterStore,
        currentVersion: v010!,
        eligibilityProvider: { .developmentBuild },
        defaults: defaults,
        now: { clock },
        fetchRelease: { parsed },
        prepareUpdate: { _, _, _, _ in
            blockedPrepare.withLock { $0 = true }
            throw UpdateError.cancelled
        })
    devUpdater.check(manual: true)
    for _ in 0..<50 where devUpdater.phase == .checking { try await Task.sleep(nanoseconds: 10_000_000) }
    devUpdater.startUpdate()
    check(!blockedPrepare.withLock { $0 }, "開発ビルドではダウンロードを実行しない")
    if case .failed = devUpdater.phase {
        check(true, "非対象環境での開始要求を安全に拒否")
    } else {
        check(false, "非対象環境での開始要求を拒否")
    }
}

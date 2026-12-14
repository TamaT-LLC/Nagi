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
    let v010 = AppVersion("0.1.0", allowPrefixV: false)
    let v020 = AppVersion("v0.2.0")
    let v0100 = AppVersion("0.10.0")
    let v100 = AppVersion("v1.0.0")
    check(v010?.raw == "0.1.0", "標準バージョンを解析")
    check(v020?.raw == "0.2.0", "先頭 v 付きタグを解析")
    check(AppVersion("v0.1.0", allowPrefixV: false) == nil, "plist 形式では先頭 v を拒否")
    check(v010! < v020! && v020! < v0100! && v0100! < v100!, "バージョンの数値比較")
    for invalid in [
        "", "0.1", "0.1.0.0", "01.0.0", "0.01.0", "0.1.0-beta.1", "vv0.1.0",
        " 0.1.0", "0.1.0\n", "123456789.0.0",
    ] {
        check(AppVersion(invalid) == nil, "不正バージョンを拒否: \(invalid)")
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
        gatekeeperCheck: { _ in true })
    check(capturedRequirement.contains("294R8V79PS"), "同一 Team ID の要件でコード署名を検証")

    do {
        try CodeSignatureInspector.verifyCandidateApp(
            at: candidateApp,
            matching: identity,
            expectedVersion: v020!,
            currentVersion: v020!,
            osVersion: macOS14,
            codeValidityCheck: { _, _ in true },
            gatekeeperCheck: { _ in true })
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
            gatekeeperCheck: { _ in true })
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
            gatekeeperCheck: { _ in false })
        check(false, "未公証アプリは失敗")
    } catch let error as UpdateError {
        check(error == .notNotarized, "Gatekeeper / 公証失敗を拒否")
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
            gatekeeperCheck: { _ in true })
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
            gatekeeperCheck: { _ in true })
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
            hasValidTeamID: { true }, isReadOnlyVolume: { _ in true }, isWritable: { _ in true })
            == .readOnlyVolume,
        "読み取り専用ボリュームを検出")
    check(
        InstallEligibility.evaluate(
            bundleURL: candidateApp, bundleIdentifier: "local.nagi.desktop",
            hasValidTeamID: { true }, isReadOnlyVolume: { _ in false }, isWritable: { _ in false })
            == .notWritable,
        "書き込み権限不足を検出")
    check(
        InstallEligibility.evaluate(
            bundleURL: candidateApp, bundleIdentifier: "local.nagi.desktop",
            hasValidTeamID: { false }, isReadOnlyVolume: { _ in false }, isWritable: { _ in true }) == .unsigned,
        "Team ID なしの署名を検出")
    check(
        InstallEligibility.evaluate(
            bundleURL: candidateApp, bundleIdentifier: "local.nagi.desktop",
            hasValidTeamID: { true }, isReadOnlyVolume: { _ in false }, isWritable: { _ in true }) == .eligible,
        "条件を満たす配布版は自動適用可能")

    // 8. UpdateInstaller: 掃除、失敗記録、アトミック置換・ロールバック、ヘルパー引数検証
    let storeDir = work.appendingPathComponent("Store", isDirectory: true)
    try fm.createDirectory(at: storeDir, withIntermediateDirectories: true)
    let staleStaging = try UpdateInstaller.makeStagingRoot(in: storeDir)
    let keepStaging = try UpdateInstaller.makeStagingRoot(in: storeDir)
    UpdateInstaller.cleanupOldStaging(in: storeDir, keeping: keepStaging)
    check(!fm.fileExists(atPath: staleStaging.path) && fm.fileExists(atPath: keepStaging.path), "古い一時領域のみ削除")

    let errorFile = UpdateInstaller.lastFailureURL(in: storeDir)
    UpdateInstaller.recordFailure("署名を確認できませんでした。", to: errorFile)
    check(UpdateInstaller.consumeLastFailure(in: storeDir) == "署名を確認できませんでした。", "前回の適用失敗を読み取り")
    check(UpdateInstaller.consumeLastFailure(in: storeDir) == nil, "読み取り後は失敗記録を削除")

    let installDir = work.appendingPathComponent("Apps", isDirectory: true)
    try fm.createDirectory(at: installDir, withIntermediateDirectories: true)
    let targetApp = installDir.appendingPathComponent("Nagi.app", isDirectory: true)
    try makeMockApp(at: targetApp, version: "0.1.0", marker: "old-version")
    let stagedNewApp = keepStaging.appendingPathComponent("Nagi.app", isDirectory: true)
    try makeMockApp(at: stagedNewApp, version: "0.2.0", marker: "new-version")

    // 検証失敗時は元のアプリを保持し、残骸を残さない
    do {
        try UpdateInstaller.replaceBundle(
            stagedApp: stagedNewApp,
            targetApp: targetApp,
            stagingRoot: keepStaging,
            expectedVersion: v020!,
            copyBundle: { src, dst in try fm.copyItem(at: src, to: dst) },
            verifyIncoming: { _, _, _ in throw UpdateError.invalidSignature })
        check(false, "置換直前の再検証失敗で中止")
    } catch let error as UpdateError {
        check(error == .invalidSignature, "TOCTOU 対策の再検証エラーを返す")
    }
    let stillOld = try String(contentsOf: targetApp.appendingPathComponent("Contents/marker.txt"), encoding: .utf8)
    let leftovers = try fm.contentsOfDirectory(atPath: installDir.path).filter { $0.hasPrefix(".Nagi.") }
    check(stillOld == "old-version" && leftovers.isEmpty, "失敗時は旧アプリ無傷で一時ファイルも残さない")

    // 正常置換
    try UpdateInstaller.replaceBundle(
        stagedApp: stagedNewApp,
        targetApp: targetApp,
        stagingRoot: keepStaging,
        expectedVersion: v020!,
        copyBundle: { src, dst in try fm.copyItem(at: src, to: dst) },
        verifyIncoming: { _, _, _ in })
    let nowNew = try String(contentsOf: targetApp.appendingPathComponent("Contents/marker.txt"), encoding: .utf8)
    let afterLeftovers = try fm.contentsOfDirectory(atPath: installDir.path).filter { $0.hasPrefix(".Nagi.") }
    check(nowNew == "new-version" && afterLeftovers.isEmpty, "アトミックに新アプリへ置換してバックアップを削除")
    check(!fm.fileExists(atPath: keepStaging.path), "置換成功後にステージングを削除")

    // ヘルパー引数検証
    check(UpdateInstaller.handleHelperInvocationIfNeeded(arguments: ["Nagi"]) == nil, "通常起動はヘルパー扱いしない")
    check(
        UpdateInstaller.handleHelperInvocationIfNeeded(
            arguments: [
                "Nagi", UpdateInstaller.helperFlag, "99999", "/tmp/a.app", "/tmp/b.app", "/tmp/bad", "/tmp/err",
                "0.2.0",
            ])
            == 2,
        "不正なパスのヘルパー引数を拒否")

    // 9. AppUpdater 状態マシン（非同期・DI）
    let suiteName = "local.nagi.updater.test.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suiteName)!
    defer { defaults.removePersistentDomain(forName: suiteName) }

    var clock = Date(timeIntervalSince1970: 1_800_000_000)
    struct MockControl {
        var fetchCount = 0
        var fetchResult: Result<AppRelease, Error>
        var prepareCount = 0
        var prepareShouldFail = false
        var prepareDelayNanos: UInt64 = 10_000_000
    }
    let mock = LockedState(MockControl(fetchResult: .success(parsed)))
    var autoNotified = [AppVersion]()
    var restartRequests = 0
    var previousErrors = [String]()

    let updaterStore = work.appendingPathComponent("UpdaterStore", isDirectory: true)
    try fm.createDirectory(at: updaterStore, withIntermediateDirectories: true)
    _ = try UpdateInstaller.prepareUpdatesRoot(in: updaterStore)
    UpdateInstaller.recordFailure("前回の置換に失敗しました。", to: UpdateInstaller.lastFailureURL(in: updaterStore))

    let updater = AppUpdater(
        storeDirectory: updaterStore,
        currentVersion: v010!,
        eligibilityProvider: { .eligible },
        defaults: defaults,
        now: { clock },
        fetchRelease: {
            try mock.withLock { state in
                state.fetchCount += 1
                return state.fetchResult
            }.get()
        },
        prepareUpdate: { release, stagingRoot, onProgress, onVerifying in
            let (delay, shouldFail) = mock.withLock { state -> (UInt64, Bool) in
                state.prepareCount += 1
                return (state.prepareDelayNanos, state.prepareShouldFail)
            }
            onProgress(50, release.dmgSize)
            try await Task.sleep(nanoseconds: delay)
            try Task.checkCancellation()
            onVerifying()
            if shouldFail { throw UpdateError.checksumMismatch }
            let app = stagingRoot.appendingPathComponent("Nagi.app", isDirectory: true)
            try makeMockApp(at: app, version: release.version.raw)
            return PreparedUpdate(release: release, stagedApp: app, stagingRoot: stagingRoot)
        })
    updater.onAutomaticUpdateAvailable = { autoNotified.append($0.version) }
    updater.onPreviousInstallError = { previousErrors.append($0) }
    updater.onReadyToRestart = { restartRequests += 1 }

    updater.begin()
    check(previousErrors == ["前回の置換に失敗しました。"], "起動時に前回の適用失敗を通知")
    for _ in 0..<50 where updater.phase == .checking { try await Task.sleep(nanoseconds: 10_000_000) }
    check(updater.phase == .available(parsed) && updater.hasUpdate, "自動確認で新バージョンを検出")
    check(autoNotified == [v020!], "自動確認で更新通知コールバックを発火")
    check(mock.withLock { $0.fetchCount } == 1, "初回自動確認は 1 回だけ実行")

    // 24 時間以内の自動チェックはスキップ
    clock = clock.addingTimeInterval(3600)
    updater.check()
    check(mock.withLock { $0.fetchCount } == 1, "24 時間以内の自動確認はスキップ")

    // 24 時間経過後に再自動チェックしても同バージョンは重複通知しない
    clock = clock.addingTimeInterval(86400)
    updater.check()
    for _ in 0..<50 where updater.phase == .checking { try await Task.sleep(nanoseconds: 10_000_000) }
    check(mock.withLock { $0.fetchCount } == 2 && autoNotified == [v020!], "同バージョンの自動通知は重複させない")

    // ダウンロード中のキャンセルで一時領域を削除して available に復帰
    mock.withLock { $0.prepareDelayNanos = 500_000_000 }
    updater.startUpdate()
    try await Task.sleep(nanoseconds: 20_000_000)
    updater.cancelDownload()
    check(updater.phase == .available(parsed), "ダウンロードキャンセル後に available へ戻る")
    let afterCancel =
        (try? fm.contentsOfDirectory(atPath: UpdateInstaller.updatesDirectory(in: updaterStore).path))
        ?? []
    check(!afterCancel.contains(where: { $0.hasPrefix("staging-") }), "キャンセル時に一時フォルダを削除")
    mock.withLock { $0.prepareDelayNanos = 10_000_000 }

    // 準備失敗時はステージングを削除して failed へ遷移
    mock.withLock { $0.prepareShouldFail = true }
    updater.startUpdate()
    for _ in 0..<50 where updater.isBusy { try await Task.sleep(nanoseconds: 10_000_000) }
    if case .failed(_, let failedRelease) = updater.phase {
        check(failedRelease == parsed, "失敗後も対象リリース情報を保持して再試行可能")
    } else {
        check(false, "検証失敗時は failed 状態へ遷移")
    }
    let remainingAfterFail =
        (try? fm.contentsOfDirectory(atPath: UpdateInstaller.updatesDirectory(in: updaterStore).path))
        ?? []
    check(!remainingAfterFail.contains(where: { $0.hasPrefix("staging-") }), "準備失敗時に一時フォルダを削除")

    // リトライ成功 → 再起動要求 → 終了キャンセル → readyToInstall で再ダウンロードなしに再実行
    mock.withLock { $0.prepareShouldFail = false }
    updater.startUpdate()
    for _ in 0..<50 where updater.phase != .installing(parsed) { try await Task.sleep(nanoseconds: 10_000_000) }
    check(restartRequests == 1 && updater.phase == .installing(parsed), "準備完了後に再起動を要求")
    updater.cancelPendingRestart()
    if case .readyToInstall(let prepared) = updater.phase {
        check(prepared.release == parsed && updater.consumePendingInstall() == nil, "キャンセル時は終了時適用を解除")
    } else {
        check(false, "終了キャンセル後は readyToInstall へ戻る")
    }
    // 破棄操作の検証（readyToInstall 状態から破棄して再取得できること）
    let countBeforeReuse = mock.withLock { $0.prepareCount }
    updater.startUpdate()
    check(mock.withLock { $0.prepareCount } == countBeforeReuse && restartRequests == 2, "準備済みから再ダウンロードなしで再起動を要求")
    updater.cancelPendingRestart()
    updater.discardPreparedUpdate()
    check(updater.phase == .available(parsed), "準備済みの破棄で available へ戻る")
    let afterDiscard =
        (try? fm.contentsOfDirectory(atPath: UpdateInstaller.updatesDirectory(in: updaterStore).path))
        ?? []
    check(!afterDiscard.contains(where: { $0.hasPrefix("staging-") }), "破棄時に一時フォルダを削除")

    // 破棄後は再度準備でき、consumePendingInstall は 1 度だけ取り出せる
    updater.startUpdate()
    for _ in 0..<50 where updater.phase != .installing(parsed) { try await Task.sleep(nanoseconds: 10_000_000) }
    check(mock.withLock { $0.prepareCount } == countBeforeReuse + 1, "破棄後の再開始では再準備を実行")
    let consumed = updater.consumePendingInstall()
    check(consumed?.release == parsed && updater.consumePendingInstall() == nil, "適用予約を 1 度だけ取り出す")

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

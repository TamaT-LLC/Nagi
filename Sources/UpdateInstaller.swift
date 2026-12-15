import CryptoKit
import Darwin
import Foundation
import Security

struct AppVersion: Equatable, Comparable, Sendable, CustomStringConvertible {
    let major: Int
    let minor: Int
    let patch: Int

    var raw: String { "\(major).\(minor).\(patch)" }
    var description: String { raw }

    init?(_ string: String, requirePrefixV: Bool = false) {
        guard !string.isEmpty, string.utf8.count < 64, !string.contains(where: { $0.isWhitespace }) else {
            return nil
        }
        let body: Substring
        if requirePrefixV {
            guard string.hasPrefix("v") else { return nil }
            body = string.dropFirst()
        } else {
            body = string[...]
        }
        let parts = body.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3 else { return nil }
        var values = [Int]()
        values.reserveCapacity(3)
        for part in parts {
            guard (1...8).contains(part.count),
                part.allSatisfy({ $0.isASCII && $0.isNumber }),
                part.count == 1 || part.first != "0",
                let number = Int(part)
            else { return nil }
            values.append(number)
        }
        major = values[0]
        minor = values[1]
        patch = values[2]
    }

    static func < (lhs: Self, rhs: Self) -> Bool {
        (lhs.major, lhs.minor, lhs.patch) < (rhs.major, rhs.minor, rhs.patch)
    }

    static var current: AppVersion? {
        (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String).flatMap {
            AppVersion($0, requirePrefixV: false)
        }
    }
}

enum MinimumOSVersion {
    static func parse(_ string: String) -> OperatingSystemVersion? {
        guard !string.isEmpty, string.utf8.count < 32, !string.contains(where: { $0.isWhitespace }) else {
            return nil
        }
        let parts = string.split(separator: ".", omittingEmptySubsequences: false)
        guard (1...3).contains(parts.count) else { return nil }
        var values = [Int]()
        for part in parts {
            guard (1...6).contains(part.count),
                part.allSatisfy({ $0.isASCII && $0.isNumber }),
                part.count == 1 || part.first != "0",
                let number = Int(part)
            else { return nil }
            values.append(number)
        }
        return OperatingSystemVersion(
            majorVersion: values[0],
            minorVersion: values.count > 1 ? values[1] : 0,
            patchVersion: values.count > 2 ? values[2] : 0)
    }

    static func isSatisfied(
        _ minimum: String,
        by current: OperatingSystemVersion = ProcessInfo.processInfo.operatingSystemVersion
    ) -> Bool {
        guard let required = parse(minimum) else { return false }
        let lhs = (current.majorVersion, current.minorVersion, current.patchVersion)
        let rhs = (required.majorVersion, required.minorVersion, required.patchVersion)
        return lhs >= rhs
    }
}

enum UpdateError: LocalizedError, Equatable, Sendable {
    case network
    case invalidRelease
    case missingChecksum
    case checksumMismatch
    case sizeMismatch
    case invalidArchive
    case invalidSignature
    case notNotarized
    case unsupportedOS(String)
    case unsupportedArchitecture
    case versionMismatch
    case notEligible(String)
    case cancelled
    case installFailed(String)

    var errorDescription: String? {
        switch self {
        case .network:
            return "アップデートを確認またはダウンロードできません。通信状態をご確認ください。"
        case .invalidRelease:
            return "配布情報の形式が正しくないため、アップデートを中止しました。"
        case .missingChecksum:
            return "配布ファイルの検証情報が見つからないため、アップデートを中止しました。"
        case .checksumMismatch:
            return "ダウンロードしたファイルの照合に失敗しました。やり直してください。"
        case .sizeMismatch:
            return "ダウンロードしたファイルのサイズが一致しません。"
        case .invalidArchive:
            return "ディスクイメージを展開できませんでした。"
        case .invalidSignature:
            return "アプリの署名を確認できなかったため、アップデートを中止しました。"
        case .notNotarized:
            return "Apple の公証を確認できなかったため、アップデートを中止しました。"
        case .unsupportedOS(let version):
            return "このアップデートには macOS \(version) 以降が必要です。"
        case .unsupportedArchitecture:
            return "このアップデートは Apple Silicon に対応していません。"
        case .versionMismatch:
            return "配布ファイル内のバージョンが一致しないため、アップデートを中止しました。"
        case .notEligible(let message):
            return message
        case .cancelled:
            return "アップデートをキャンセルしました。"
        case .installFailed(let message):
            return message
        }
    }
}

enum InstallEligibility: Equatable, Sendable {
    case eligible
    case developmentBuild
    case translocated
    case readOnlyVolume
    case unsupportedVolume
    case symlinkBundle
    case notWritable
    case unsigned

    var isEligible: Bool { self == .eligible }

    var reason: String? {
        switch self {
        case .eligible:
            return nil
        case .developmentBuild:
            return "開発ビルドは自動アップデートできません。GitHub Releases から配布版を取得するか、ソースからビルドしてください。"
        case .translocated:
            return "Nagi.app を「アプリケーション」フォルダへ移動してからアップデートしてください。"
        case .readOnlyVolume:
            return "読み取り専用の場所から起動しているため自動アップデートできません。「アプリケーション」フォルダへコピーしてからやり直してください。"
        case .unsupportedVolume:
            return "現在の保存先のボリュームは安全な自動置き換えに対応していません。「アプリケーション」フォルダへ移動するか、GitHub Releases から手動で更新してください。"
        case .symlinkBundle:
            return "シンボリックリンク経由で起動しているため自動アップデートできません。"
        case .notWritable:
            return "現在の保存先を書き換える権限がありません。GitHub Releases から DMG を取得して手動で置き換えてください。"
        case .unsigned:
            return "Developer ID 署名を確認できないため自動アップデートできません。GitHub Releases から配布版を取得してください。"
        }
    }

    static func evaluate(
        bundleURL: URL = Bundle.main.bundleURL,
        bundleIdentifier: String? = Bundle.main.bundleIdentifier,
        hasValidTeamID: (() -> Bool)? = nil,
        isReadOnlyVolume: ((URL) -> Bool)? = nil,
        supportsSwapRenaming: ((URL) -> Bool)? = nil,
        isWritable: ((String) -> Bool)? = nil
    ) -> InstallEligibility {
        guard let identifier = bundleIdentifier, !identifier.hasSuffix(".development") else {
            return .developmentBuild
        }
        if bundleURL.path.contains("/AppTranslocation/") { return .translocated }
        if isSymbolicLink(bundleURL) { return .symlinkBundle }
        let readOnly =
            isReadOnlyVolume?(bundleURL)
            ?? ((try? bundleURL.resourceValues(forKeys: [.volumeIsReadOnlyKey]).volumeIsReadOnly) == true)
        if readOnly { return .readOnlyVolume }
        let supportsSwap =
            supportsSwapRenaming?(bundleURL)
            ?? UpdateInstaller.defaultSupportsSwapRenaming(at: bundleURL)
        if !supportsSwap { return .unsupportedVolume }
        let writableCheck = isWritable ?? { FileManager.default.isWritableFile(atPath: $0) }
        let parent = bundleURL.deletingLastPathComponent()
        if isSymbolicLink(parent) || !writableCheck(parent.path) || !writableCheck(bundleURL.path) {
            return .notWritable
        }
        let signed = hasValidTeamID?() ?? (CodeSignatureInspector.signingIdentity(at: bundleURL) != nil)
        if !signed { return .unsigned }
        return .eligible
    }

    static func isSymbolicLink(_ url: URL) -> Bool {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path) else { return false }
        return attributes[.type] as? FileAttributeType == .typeSymbolicLink
    }
}

enum MachOInspector {
    private static let magic64: UInt32 = 0xFEED_FACF
    private static let fatMagic: UInt32 = 0xCAFE_BABE
    private static let fatMagic64: UInt32 = 0xCAFE_BABF
    private static let cpuTypeArm64: UInt32 = 0x0100_000C

    static func supportsArm64(at executableURL: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: executableURL) else { return false }
        defer { try? handle.close() }
        guard let header = try? handle.read(upToCount: 4096), header.count >= 8 else { return false }
        return supportsArm64(header: header)
    }

    static func supportsArm64(header data: Data) -> Bool {
        guard data.count >= 8 else { return false }
        let magicLE = readUInt32LE(data, at: 0)
        if magicLE == magic64 {
            return readUInt32LE(data, at: 4) == cpuTypeArm64
        }
        let magicBE = readUInt32BE(data, at: 0)
        if magicBE == fatMagic {
            let count = Int(readUInt32BE(data, at: 4))
            guard (1...32).contains(count), data.count >= 8 + count * 20 else { return false }
            for i in 0..<count {
                if readUInt32BE(data, at: 8 + i * 20) == cpuTypeArm64 { return true }
            }
            return false
        }
        if magicBE == fatMagic64 {
            let count = Int(readUInt32BE(data, at: 4))
            guard (1...32).contains(count), data.count >= 8 + count * 32 else { return false }
            for i in 0..<count {
                if readUInt32BE(data, at: 8 + i * 32) == cpuTypeArm64 { return true }
            }
            return false
        }
        return false
    }

    private static func readUInt32LE(_ data: Data, at offset: Int) -> UInt32 {
        UInt32(data[offset])
            | (UInt32(data[offset + 1]) << 8)
            | (UInt32(data[offset + 2]) << 16)
            | (UInt32(data[offset + 3]) << 24)
    }

    private static func readUInt32BE(_ data: Data, at offset: Int) -> UInt32 {
        (UInt32(data[offset]) << 24)
            | (UInt32(data[offset + 1]) << 16)
            | (UInt32(data[offset + 2]) << 8)
            | UInt32(data[offset + 3])
    }
}

enum CodeSignatureInspector {
    struct Identity: Equatable, Sendable {
        let bundleID: String
        let teamID: String
    }

    static func isValidTeamID(_ value: String) -> Bool {
        value.count == 10 && value.allSatisfy { $0.isASCII && ($0.isUppercase || $0.isNumber) }
    }

    static func isValidBundleID(_ value: String) -> Bool {
        guard (1...128).contains(value.count), !value.contains("..") else { return false }
        return value.range(of: #"^[A-Za-z0-9][A-Za-z0-9._-]*$"#, options: .regularExpression) != nil
    }

    static func developerIDRequirement(bundleID: String, teamID: String) -> String? {
        guard isValidBundleID(bundleID), isValidTeamID(teamID) else { return nil }
        return "anchor apple generic and identifier \"\(bundleID)\" "
            + "and certificate 1[field.1.2.840.113635.100.6.2.6] /* exists */ "
            + "and certificate leaf[field.1.2.840.113635.100.6.1.13] /* exists */ "
            + "and certificate leaf[subject.OU] = \"\(teamID)\""
    }

    static func signingIdentity(at bundleURL: URL) -> Identity? {
        var staticCode: SecStaticCode?
        guard SecStaticCodeCreateWithPath(bundleURL as CFURL, [], &staticCode) == errSecSuccess,
            let staticCode
        else { return nil }
        var rawInfo: CFDictionary?
        let flags = SecCSFlags(rawValue: kSecCSSigningInformation)
        guard SecCodeCopySigningInformation(staticCode, flags, &rawInfo) == errSecSuccess,
            let info = rawInfo as? [String: Any],
            let bundleID = info[kSecCodeInfoIdentifier as String] as? String,
            let teamID = info[kSecCodeInfoTeamIdentifier as String] as? String,
            isValidBundleID(bundleID), isValidTeamID(teamID)
        else { return nil }
        return Identity(bundleID: bundleID, teamID: teamID)
    }

    static func defaultCodeValidityCheck(at appURL: URL, requirementString: String) -> Bool {
        var requirement: SecRequirement?
        guard
            SecRequirementCreateWithString(requirementString as CFString, [], &requirement) == errSecSuccess,
            let requirement
        else { return false }
        var staticCode: SecStaticCode?
        guard SecStaticCodeCreateWithPath(appURL as CFURL, [], &staticCode) == errSecSuccess,
            let staticCode
        else { return false }
        let flags = SecCSFlags(
            rawValue: kSecCSCheckNestedCode | kSecCSCheckAllArchitectures | kSecCSStrictValidate)
        var errors: Unmanaged<CFError>?
        let status = SecStaticCodeCheckValidityWithErrors(staticCode, flags, requirement, &errors)
        errors?.release()
        return status == errSecSuccess
    }

    private struct SyspolicyReport: Decodable {
        struct Issue: Decodable {}
        var output: [Issue]
    }

    static func parseSyspolicyDistributionOutput(_ data: Data) -> Bool {
        guard let report = try? JSONDecoder().decode(SyspolicyReport.self, from: data) else {
            return false
        }
        return report.output.isEmpty
    }

    // ローカルの Gatekeeper 緩和設定に依存せず、Apple の公証チケットと配布要件を検証する。
    static func defaultNotarizationCheck(at appURL: URL) -> Bool {
        let result = ProcessRunner.run(
            executable: "/usr/bin/syspolicy_check",
            arguments: ["distribution", appURL.path, "--json"],
            timeout: 60)
        return result.exitCode == 0 && parseSyspolicyDistributionOutput(result.stdout)
    }

    enum FileReadResult {
        case success(Data, FileIdentity)
        case notFound
        case notRegularFile(FileIdentity?)
        case tooLarge(FileIdentity?)
        case readFailed
    }

    static func readRegularFile(at url: URL, maxBytes: Int) -> FileReadResult {
        for attempt in 0..<2 {
            let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
            if fd < 0 {
                if errno == ENOENT { return .notFound }
                if errno == ELOOP {
                    let identity = FileIdentity.capture(at: url)
                    if attempt == 0, let identity, (identity.mode & S_IFMT) == S_IFREG {
                        continue
                    }
                    let nonRegularIdentity = identity.flatMap { ($0.mode & S_IFMT) == S_IFREG ? nil : $0 }
                    return .notRegularFile(nonRegularIdentity)
                }
                return .readFailed
            }
            defer { close(fd) }
            var st = stat()
            guard fstat(fd, &st) == 0 else { return .readFailed }
            let identity = FileIdentity(st)
            guard (st.st_mode & S_IFMT) == S_IFREG else { return .notRegularFile(identity) }
            guard st.st_size >= 0, st.st_size <= Int64(maxBytes) else { return .tooLarge(identity) }
            var data = Data()
            data.reserveCapacity(min(Int(st.st_size), maxBytes))
            var buffer = [UInt8](repeating: 0, count: 16_384)
            while true {
                let count = read(fd, &buffer, buffer.count)
                if count > 0 {
                    if data.count + count > maxBytes { return .tooLarge(identity) }
                    data.append(contentsOf: buffer[..<count])
                } else if count == 0 {
                    return .success(data, identity)
                } else if errno == EINTR {
                    continue
                } else {
                    return .readFailed
                }
            }
        }
        return .readFailed
    }

    struct BundleInfo {
        let bundleID: String
        let version: AppVersion
        let minOS: String?
        let executable: String
        let plistData: Data
    }

    static func readBundleInfoWithData(at appURL: URL) -> BundleInfo? {
        guard isRealDirectory(appURL) else { return nil }
        let plistURL = appURL.appendingPathComponent("Contents/Info.plist")
        guard case .success(let data, _) = readRegularFile(at: plistURL, maxBytes: 1_048_576),
            !data.isEmpty,
            let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
            let bundleID = plist["CFBundleIdentifier"] as? String,
            let versionString = plist["CFBundleShortVersionString"] as? String,
            let version = AppVersion(versionString, requirePrefixV: false),
            let executable = plist["CFBundleExecutable"] as? String,
            !executable.isEmpty, !executable.contains("/"), executable != ".", executable != ".."
        else { return nil }
        let minOS = plist["LSMinimumSystemVersion"] as? String
        return BundleInfo(
            bundleID: bundleID, version: version, minOS: minOS, executable: executable, plistData: data)
    }

    static func readBundleInfo(
        at appURL: URL
    ) -> (bundleID: String, version: AppVersion, minOS: String?, executable: String)? {
        guard let info = readBundleInfoWithData(at: appURL) else { return nil }
        return (info.bundleID, info.version, info.minOS, info.executable)
    }

    static func verifyCandidateApp(
        at appURL: URL,
        matching expected: Identity,
        expectedVersion: AppVersion,
        currentVersion: AppVersion,
        osVersion: OperatingSystemVersion = ProcessInfo.processInfo.operatingSystemVersion,
        codeValidityCheck: (URL, String) -> Bool = defaultCodeValidityCheck,
        notarizationCheck: (URL) -> Bool = defaultNotarizationCheck
    ) throws {
        guard let info = readBundleInfo(at: appURL) else { throw UpdateError.invalidArchive }
        guard info.bundleID == expected.bundleID else { throw UpdateError.invalidSignature }
        guard info.version == expectedVersion, info.version > currentVersion else {
            throw UpdateError.versionMismatch
        }
        if let minOS = info.minOS, !MinimumOSVersion.isSatisfied(minOS, by: osVersion) {
            throw UpdateError.unsupportedOS(minOS)
        }
        let executableURL = appURL.appendingPathComponent("Contents/MacOS/\(info.executable)")
        guard isRealRegularFile(executableURL), MachOInspector.supportsArm64(at: executableURL) else {
            throw UpdateError.unsupportedArchitecture
        }
        guard let requirement = developerIDRequirement(bundleID: expected.bundleID, teamID: expected.teamID) else {
            throw UpdateError.invalidSignature
        }
        guard codeValidityCheck(appURL, requirement) else { throw UpdateError.invalidSignature }
        guard notarizationCheck(appURL) else { throw UpdateError.notNotarized }
    }

    static func isRealDirectory(_ url: URL) -> Bool {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path) else { return false }
        return attrs[.type] as? FileAttributeType == .typeDirectory
    }

    static func isRealRegularFile(_ url: URL) -> Bool {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path) else { return false }
        return attrs[.type] as? FileAttributeType == .typeRegular
    }
}

final class DataBox: @unchecked Sendable {
    private let lock = NSLock()
    private var value = Data()

    func set(_ data: Data) {
        lock.lock()
        value = data
        lock.unlock()
    }

    func get() -> Data {
        lock.lock()
        defer { lock.unlock() }
        return value
    }
}

final class CancelToken: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    private var activeProcess: Process?

    var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancelled
    }

    func attach(_ process: Process) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if cancelled { return false }
        activeProcess = process
        return true
    }

    func detach(_ process: Process) {
        lock.lock()
        if activeProcess === process { activeProcess = nil }
        lock.unlock()
    }

    func cancel() {
        lock.lock()
        cancelled = true
        let current = activeProcess
        activeProcess = nil
        lock.unlock()
        if let current, current.isRunning { current.terminate() }
    }
}

enum ProcessRunner {
    struct Output {
        let exitCode: Int32
        let stdout: Data
        let stderr: Data
    }

    static func run(
        executable: String, arguments: [String], timeout: TimeInterval, cancelToken: CancelToken? = nil
    ) -> Output {
        if cancelToken?.isCancelled == true {
            return Output(exitCode: -1, stdout: Data(), stderr: Data())
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.currentDirectoryURL = URL(fileURLWithPath: "/")
        process.environment = ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "LC_ALL": "C"]
        let outPipe = Pipe()
        let errPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = errPipe
        process.standardInput = FileHandle.nullDevice
        if let cancelToken, !cancelToken.attach(process) {
            return Output(exitCode: -1, stdout: Data(), stderr: Data())
        }
        defer { cancelToken?.detach(process) }
        do { try process.run() } catch { return Output(exitCode: -1, stdout: Data(), stderr: Data()) }
        if cancelToken?.isCancelled == true, process.isRunning {
            process.terminate()
        }
        let watchdog = DispatchWorkItem { if process.isRunning { process.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: watchdog)
        defer { watchdog.cancel() }
        // 大量出力時のパイプデッドロックを防ぐため stderr を並行で読み切る。
        let stderrBox = DataBox()
        let group = DispatchGroup()
        group.enter()
        DispatchQueue.global().async {
            stderrBox.set(errPipe.fileHandleForReading.readDataToEndOfFile())
            group.leave()
        }
        let outData = outPipe.fileHandleForReading.readDataToEndOfFile()
        group.wait()
        process.waitUntilExit()
        guard process.terminationReason == .exit else {
            return Output(exitCode: -1, stdout: outData, stderr: stderrBox.get())
        }
        return Output(exitCode: process.terminationStatus, stdout: outData, stderr: stderrBox.get())
    }
}

enum QuarantineCleaner {
    static func remove(from rootURL: URL) {
        removexattr(rootURL.path, "com.apple.quarantine", XATTR_NOFOLLOW)
        guard
            let enumerator = FileManager.default.enumerator(
                at: rootURL, includingPropertiesForKeys: nil, options: [])
        else { return }
        for case let item as URL in enumerator {
            removexattr(item.path, "com.apple.quarantine", XATTR_NOFOLLOW)
        }
    }
}

struct PreparedUpdate: Equatable, Sendable {
    let release: AppRelease
    let stagedApp: URL
    let stagingRoot: URL
}

final class FileLock: @unchecked Sendable {
    private let lock = NSLock()
    private var fd: Int32

    private init(fd: Int32) {
        self.fd = fd
    }

    static func acquireExclusiveNonBlocking(at url: URL) -> FileLock? {
        let parent = url.deletingLastPathComponent()
        guard CodeSignatureInspector.isRealDirectory(parent) else { return nil }
        let fd = open(url.path, O_CREAT | O_RDWR | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { return nil }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
            close(fd)
            return nil
        }
        return FileLock(fd: fd)
    }

    static func acquireExclusive(at url: URL) -> FileLock? {
        let parent = url.deletingLastPathComponent()
        guard CodeSignatureInspector.isRealDirectory(parent) else { return nil }
        let fd = open(url.path, O_CREAT | O_RDWR | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { return nil }
        while flock(fd, LOCK_EX) != 0 {
            if errno == EINTR { continue }
            close(fd)
            return nil
        }
        return FileLock(fd: fd)
    }

    func release() {
        lock.lock()
        let current = fd
        fd = -1
        lock.unlock()
        if current >= 0 { close(current) }
    }

    deinit {
        release()
    }
}

struct TargetSnapshot: Equatable {
    let device: dev_t
    let inode: ino_t
    let executableDevice: dev_t
    let executableInode: ino_t
    let bundleID: String
    let version: AppVersion
    let plistDigest: Data

    static func capture(at appURL: URL) -> TargetSnapshot? {
        var dirStat = stat()
        guard lstat(appURL.path, &dirStat) == 0,
            (dirStat.st_mode & S_IFMT) == S_IFDIR,
            let info = CodeSignatureInspector.readBundleInfoWithData(at: appURL)
        else { return nil }
        let execURL = appURL.appendingPathComponent("Contents/MacOS/\(info.executable)")
        var execStat = stat()
        guard lstat(execURL.path, &execStat) == 0,
            (execStat.st_mode & S_IFMT) == S_IFREG
        else { return nil }
        let digest = Data(SHA256.hash(data: info.plistData))
        return TargetSnapshot(
            device: dirStat.st_dev,
            inode: dirStat.st_ino,
            executableDevice: execStat.st_dev,
            executableInode: execStat.st_ino,
            bundleID: info.bundleID,
            version: info.version,
            plistDigest: digest)
    }
}

struct FileIdentity: Equatable, Sendable {
    let device: dev_t
    let inode: ino_t
    let size: off_t
    let modifiedSec: Int
    let modifiedNsec: Int
    let mode: mode_t

    init(_ st: stat) {
        self.device = st.st_dev
        self.inode = st.st_ino
        self.size = st.st_size
        self.modifiedSec = st.st_mtimespec.tv_sec
        self.modifiedNsec = st.st_mtimespec.tv_nsec
        self.mode = st.st_mode
    }

    static func capture(at url: URL) -> FileIdentity? {
        var st = stat()
        guard lstat(url.path, &st) == 0 else { return nil }
        return FileIdentity(st)
    }
}

struct DirectoryIdentity: Equatable {
    let device: dev_t
    let inode: ino_t

    static func capture(at url: URL) -> DirectoryIdentity? {
        var st = stat()
        guard lstat(url.path, &st) == 0, (st.st_mode & S_IFMT) == S_IFDIR else { return nil }
        return DirectoryIdentity(device: st.st_dev, inode: st.st_ino)
    }
}

enum PendingLinksError: LocalizedError, Equatable {
    case unreadable(String)
    case damaged(String, expectedIdentity: FileIdentity?)
    case removalFailed(String)

    var errorDescription: String? {
        switch self {
        case .unreadable(let message), .damaged(let message, _), .removalFailed(let message):
            return message
        }
    }
}

final class ActiveCleanupRegistry: @unchecked Sendable {
    static let shared = ActiveCleanupRegistry()
    private let lock = NSLock()
    private var entries: [UUID: URL] = [:]

    func register(stagingRoot: URL) -> UUID {
        let id = UUID()
        lock.lock()
        entries[id] = stagingRoot
        lock.unlock()
        return id
    }

    func unregister(_ id: UUID) {
        lock.lock()
        entries.removeValue(forKey: id)
        lock.unlock()
    }

    func unregister(stagingRoot: URL) {
        let target = stagingRoot.standardizedFileURL.path
        lock.lock()
        entries = entries.filter { $0.value.standardizedFileURL.path != target }
        lock.unlock()
    }

    func activeStagingRoots(in storeDirectory: URL) -> [URL] {
        let updatesPath = UpdateInstaller.updatesDirectory(in: storeDirectory).standardizedFileURL.path
        lock.lock()
        let values = Array(entries.values)
        lock.unlock()
        return values.filter { $0.deletingLastPathComponent().standardizedFileURL.path == updatesPath }
    }
}

enum UpdateInstaller {
    static let helperFlag = "--apply-update"
    static let cleanupFlag = "--cleanup-staging"

    static func updatesDirectory(in storeDirectory: URL) -> URL {
        storeDirectory.appendingPathComponent("Updates", isDirectory: true)
    }

    static func installLockURL(in storeDirectory: URL) -> URL {
        updatesDirectory(in: storeDirectory).appendingPathComponent(".install.lock")
    }

    static func stagingCatalogLockURL(in storeDirectory: URL) -> URL {
        updatesDirectory(in: storeDirectory).appendingPathComponent(".staging.lock")
    }

    static func ownerLockURL(in stagingRoot: URL) -> URL {
        stagingRoot.appendingPathComponent(".owner.lock")
    }

    static func helperLockURL(in stagingRoot: URL) -> URL {
        stagingRoot.appendingPathComponent(".helper.lock")
    }

    private static func isLockFileHeld(at lockURL: URL) -> Bool {
        guard FileManager.default.fileExists(atPath: lockURL.path) else { return false }
        let fd = open(lockURL.path, O_RDWR | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { return true }
        defer { close(fd) }
        return flock(fd, LOCK_EX | LOCK_NB) != 0
    }

    static func isStagingInUse(_ stagingRoot: URL) -> Bool {
        isLockFileHeld(at: ownerLockURL(in: stagingRoot))
            || isLockFileHeld(at: helperLockURL(in: stagingRoot))
    }

    static func lastFailureURL(in storeDirectory: URL) -> URL {
        updatesDirectory(in: storeDirectory).appendingPathComponent("last-install-error.txt")
    }

    static let maxPendingLinksBytes = 262_144

    static func pendingLinksURL(in storeDirectory: URL) -> URL {
        updatesDirectory(in: storeDirectory).appendingPathComponent("pending-links.json")
    }

    static func savePendingLinks(_ urls: [URL], in storeDirectory: URL) throws {
        let sanitized = urls.compactMap { Address.web($0.absoluteString)?.absoluteString }
        guard !sanitized.isEmpty else { return }
        _ = try prepareUpdatesRoot(in: storeDirectory)
        let file = pendingLinksURL(in: storeDirectory)
        var merged = [String]()
        switch CodeSignatureInspector.readRegularFile(at: file, maxBytes: maxPendingLinksBytes) {
        case .notFound:
            break
        case .notRegularFile:
            throw UpdateError.installFailed("保留中の URL を保存するファイルが不正です。")
        case .tooLarge:
            throw UpdateError.installFailed("保留中の URL の保存サイズが上限を超えています。")
        case .readFailed:
            throw UpdateError.installFailed("保留中の URL ファイルを読み取れませんでした。")
        case .success(let existingData, _):
            let existing = try JSONDecoder().decode([String].self, from: existingData)
            merged.append(contentsOf: existing.compactMap { Address.web($0)?.absoluteString })
        }
        merged.append(contentsOf: sanitized)
        let data = try JSONEncoder().encode(merged)
        guard data.count <= maxPendingLinksBytes else {
            throw UpdateError.installFailed("保留中の URL の保存サイズが上限を超えました。")
        }
        let updatesDir = file.deletingLastPathComponent()
        let candidate = updatesDir.appendingPathComponent(".pending-links-\(UUID().uuidString).tmp")
        do {
            try data.write(to: candidate, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: candidate.path)
            guard rename(candidate.path, file.path) == 0 else {
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
            }
        } catch {
            try? FileManager.default.removeItem(at: candidate)
            throw error
        }
    }

    static func consumePendingLinks(in storeDirectory: URL) throws -> [URL] {
        let file = pendingLinksURL(in: storeDirectory)
        switch CodeSignatureInspector.readRegularFile(at: file, maxBytes: maxPendingLinksBytes) {
        case .notFound:
            return []
        case .notRegularFile(let identity):
            throw PendingLinksError.damaged("保留中の URL ファイルが不正なため読み込めませんでした。", expectedIdentity: identity)
        case .tooLarge(let identity):
            throw PendingLinksError.damaged(
                "保留中の URL ファイルが上限サイズを超えているため読み込めませんでした。", expectedIdentity: identity)
        case .readFailed:
            throw PendingLinksError.unreadable("保留中の URL ファイルを読み取れませんでした。")
        case .success(let data, let identity):
            let strings: [String]
            do {
                strings = try JSONDecoder().decode([String].self, from: data)
            } catch {
                throw PendingLinksError.damaged(
                    "保留中の URL ファイルの形式が正しくないため読み込めませんでした。", expectedIdentity: identity)
            }
            let urls = strings.compactMap { Address.web($0) }
            // 正常に削除できた場合だけ URL を返し、削除失敗時は重複起動を防ぐためエラーとする。
            do {
                try FileManager.default.removeItem(at: file)
            } catch {
                throw PendingLinksError.removalFailed("保留中の URL ファイルを削除できなかったため読み込めませんでした。")
            }
            return urls
        }
    }

    /// 破損と判定したファイルがそのまま残っている場合だけ別名へ退避し、差し替わっていた場合は nil を返す。
    static func quarantineDamagedPendingLinks(
        in storeDirectory: URL, expecting expectedIdentity: FileIdentity?
    ) throws -> URL? {
        let source = pendingLinksURL(in: storeDirectory)
        let dir = source.deletingLastPathComponent()
        guard CodeSignatureInspector.isRealDirectory(dir) else {
            throw UpdateError.installFailed("アップデート用フォルダが見つかりません。")
        }
        guard let expectedIdentity, FileIdentity.capture(at: source) == expectedIdentity else {
            return nil
        }
        let stamp = Int(Date().timeIntervalSince1970)
        let token = String(UUID().uuidString.prefix(8))
        let backup = dir.appendingPathComponent("pending-links-damaged-\(stamp)-\(token).json")
        guard rename(source.path, backup.path) == 0 else {
            throw UpdateError.installFailed("破損した保留 URL ファイルを別名で保全できませんでした。")
        }
        return backup
    }

    static func prepareUpdatesRoot(in storeDirectory: URL) throws -> URL {
        let root = updatesDirectory(in: storeDirectory)
        let fm = FileManager.default
        if let attrs = try? fm.attributesOfItem(atPath: root.path) {
            guard attrs[.type] as? FileAttributeType == .typeDirectory else {
                throw UpdateError.installFailed("アップデート用フォルダを作成できません。")
            }
        } else {
            try fm.createDirectory(
                at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        }
        return root
    }

    /// 掃除対象の `staging-*` として公開する前に `.owner.lock` を取得し、共通ロックで `.creating-*` の回収と直列化する。
    static func makeOwnedStagingRoot(in storeDirectory: URL) throws -> (root: URL, lock: FileLock) {
        let root = try prepareUpdatesRoot(in: storeDirectory)
        guard let catalogLock = FileLock.acquireExclusive(at: stagingCatalogLockURL(in: storeDirectory)) else {
            throw UpdateError.installFailed("アップデート用の一時フォルダを確保できませんでした。")
        }
        defer { catalogLock.release() }
        let id = UUID().uuidString
        let pending = root.appendingPathComponent(".creating-\(id)", isDirectory: true)
        let staging = root.appendingPathComponent("staging-\(id)", isDirectory: true)
        let fm = FileManager.default
        try fm.createDirectory(
            at: pending, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        guard let lock = FileLock.acquireExclusiveNonBlocking(at: ownerLockURL(in: pending)) else {
            try? fm.removeItem(at: pending)
            throw UpdateError.installFailed("アップデート用の一時フォルダを確保できませんでした。")
        }
        guard rename(pending.path, staging.path) == 0 else {
            let err = NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
            lock.release()
            try? fm.removeItem(at: pending)
            throw err
        }
        return (staging, lock)
    }

    /// 所有ロックまたはヘルパーロックを保持した状態で、mount が未解除でないことを確認してからステージングを削除する。
    @discardableResult
    static func removeOwnedStagingIfUnmounted(_ stagingRoot: URL, detachIfNeeded: Bool = true) -> Bool {
        let fm = FileManager.default
        guard CodeSignatureInspector.isRealDirectory(stagingRoot) else {
            ActiveCleanupRegistry.shared.unregister(stagingRoot: stagingRoot)
            return true
        }
        let mountPoint = stagingRoot.appendingPathComponent("mount", isDirectory: true)
        if CodeSignatureInspector.isRealDirectory(mountPoint) {
            if rmdir(mountPoint.path) != 0, detachIfNeeded {
                let detach = ProcessRunner.run(
                    executable: "/usr/bin/hdiutil",
                    arguments: ["detach", mountPoint.path],
                    timeout: 30)
                if detach.exitCode != 0 {
                    _ = ProcessRunner.run(
                        executable: "/usr/bin/hdiutil",
                        arguments: ["detach", mountPoint.path, "-force"],
                        timeout: 15)
                }
                _ = rmdir(mountPoint.path)
            }
        }
        // mount ディレクトリが残っている場合は未解除の可能性があるためステージングを保持する。
        guard !CodeSignatureInspector.isRealDirectory(mountPoint) else { return false }
        do {
            try fm.removeItem(at: stagingRoot)
            ActiveCleanupRegistry.shared.unregister(stagingRoot: stagingRoot)
            return true
        } catch {
            return false
        }
    }

    @discardableResult
    static func detachAndRemoveUnownedStaging(_ stagingRoot: URL, detachIfNeeded: Bool = true) -> Bool {
        guard CodeSignatureInspector.isRealDirectory(stagingRoot) else {
            ActiveCleanupRegistry.shared.unregister(stagingRoot: stagingRoot)
            return true
        }
        guard let helperLock = FileLock.acquireExclusiveNonBlocking(at: helperLockURL(in: stagingRoot)) else {
            return false
        }
        defer { helperLock.release() }
        guard !isLockFileHeld(at: ownerLockURL(in: stagingRoot)) else { return false }
        return removeOwnedStagingIfUnmounted(stagingRoot, detachIfNeeded: detachIfNeeded)
    }

    static func cleanupOldStaging(in storeDirectory: URL, keeping active: URL? = nil) {
        let root = updatesDirectory(in: storeDirectory)
        guard CodeSignatureInspector.isRealDirectory(root) else { return }
        let fm = FileManager.default
        var stagingNames = [String]()
        if let catalogLock = FileLock.acquireExclusive(at: stagingCatalogLockURL(in: storeDirectory)) {
            defer { catalogLock.release() }
            guard let items = try? fm.contentsOfDirectory(atPath: root.path) else { return }
            for name in items {
                if name.hasPrefix(".creating-") {
                    let item = root.appendingPathComponent(name, isDirectory: true)
                    if !isStagingInUse(item) {
                        try? fm.removeItem(at: item)
                    }
                } else if name.hasPrefix("staging-") {
                    stagingNames.append(name)
                }
            }
        } else if let items = try? fm.contentsOfDirectory(atPath: root.path) {
            stagingNames = items.filter { $0.hasPrefix("staging-") }
        }
        for name in stagingNames {
            let item = root.appendingPathComponent(name, isDirectory: true)
            if item.path == active?.path || isStagingInUse(item) { continue }
            _ = detachAndRemoveUnownedStaging(item)
        }
    }

    static func consumeLastFailure(in storeDirectory: URL) -> String? {
        let file = lastFailureURL(in: storeDirectory)
        guard case .success(let data, _) = CodeSignatureInspector.readRegularFile(at: file, maxBytes: 4096) else {
            return nil
        }
        try? FileManager.default.removeItem(at: file)
        guard
            let text = String(data: data, encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines),
            !text.isEmpty
        else { return nil }
        return text
    }

    static func recordFailure(_ message: String, to errorFile: URL) {
        let parent = errorFile.deletingLastPathComponent()
        guard CodeSignatureInspector.isRealDirectory(parent) else { return }
        if (try? FileManager.default.attributesOfItem(atPath: errorFile.path)) != nil {
            guard CodeSignatureInspector.isRealRegularFile(errorFile) else { return }
        }
        var text = String(message.prefix(2000))
        while text.utf8.count > 4000, !text.isEmpty {
            text = String(text.dropLast(min(text.count, 32)))
        }
        let data = Data(text.utf8)
        try? data.write(to: errorFile, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: errorFile.path)
    }

    static func extractAndVerifyDMG(
        _ dmgURL: URL,
        release: AppRelease,
        expectedIdentity: CodeSignatureInspector.Identity,
        currentVersion: AppVersion,
        stagingRoot: URL,
        cancelToken: CancelToken? = nil
    ) throws -> URL {
        if cancelToken?.isCancelled == true { throw UpdateError.cancelled }
        let fm = FileManager.default
        let mountPoint = stagingRoot.appendingPathComponent("mount", isDirectory: true)
        try fm.createDirectory(
            at: mountPoint, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let cleanupID = ActiveCleanupRegistry.shared.register(stagingRoot: stagingRoot)
        let attach = ProcessRunner.run(
            executable: "/usr/bin/hdiutil",
            arguments: [
                "attach", dmgURL.path, "-nobrowse", "-readonly", "-noautoopen",
                "-mountpoint", mountPoint.path,
            ],
            timeout: 60,
            cancelToken: cancelToken)
        guard attach.exitCode == 0 else {
            // キャンセルで attach が中断された直後にマウントが成立している可能性に備えて念のため解除を試みる。
            if rmdir(mountPoint.path) != 0 {
                _ = ProcessRunner.run(
                    executable: "/usr/bin/hdiutil",
                    arguments: ["detach", mountPoint.path, "-force"],
                    timeout: 15)
                _ = rmdir(mountPoint.path)
            }
            if !CodeSignatureInspector.isRealDirectory(mountPoint) {
                ActiveCleanupRegistry.shared.unregister(cleanupID)
            }
            if cancelToken?.isCancelled == true { throw UpdateError.cancelled }
            throw UpdateError.invalidArchive
        }
        let stagedApp = stagingRoot.appendingPathComponent("Nagi.app", isDirectory: true)
        do {
            defer {
                let detach = ProcessRunner.run(
                    executable: "/usr/bin/hdiutil",
                    arguments: ["detach", mountPoint.path],
                    timeout: 30)
                if detach.exitCode != 0 {
                    _ = ProcessRunner.run(
                        executable: "/usr/bin/hdiutil",
                        arguments: ["detach", mountPoint.path, "-force"],
                        timeout: 15)
                }
                _ = rmdir(mountPoint.path)
                if !CodeSignatureInspector.isRealDirectory(mountPoint) {
                    ActiveCleanupRegistry.shared.unregister(cleanupID)
                }
            }
            if cancelToken?.isCancelled == true { throw UpdateError.cancelled }
            let mountedApp = mountPoint.appendingPathComponent("Nagi.app", isDirectory: true)
            guard CodeSignatureInspector.isRealDirectory(mountedApp) else {
                throw UpdateError.invalidArchive
            }
            let copy = ProcessRunner.run(
                executable: "/usr/bin/ditto",
                arguments: [mountedApp.path, stagedApp.path],
                timeout: 120,
                cancelToken: cancelToken)
            if cancelToken?.isCancelled == true { throw UpdateError.cancelled }
            guard copy.exitCode == 0 else { throw UpdateError.invalidArchive }
        } catch {
            try? fm.removeItem(at: stagedApp)
            throw error
        }
        try? fm.removeItem(at: dmgURL)
        if cancelToken?.isCancelled == true {
            try? fm.removeItem(at: stagedApp)
            throw UpdateError.cancelled
        }
        do {
            try CodeSignatureInspector.verifyCandidateApp(
                at: stagedApp,
                matching: expectedIdentity,
                expectedVersion: release.version,
                currentVersion: currentVersion,
                notarizationCheck: { appURL in
                    let result = ProcessRunner.run(
                        executable: "/usr/bin/syspolicy_check",
                        arguments: ["distribution", appURL.path, "--json"],
                        timeout: 60,
                        cancelToken: cancelToken)
                    return result.exitCode == 0
                        && CodeSignatureInspector.parseSyspolicyDistributionOutput(result.stdout)
                })
        } catch {
            try? fm.removeItem(at: stagedApp)
            if cancelToken?.isCancelled == true { throw UpdateError.cancelled }
            throw error
        }
        if cancelToken?.isCancelled == true {
            try? fm.removeItem(at: stagedApp)
            throw UpdateError.cancelled
        }
        QuarantineCleaner.remove(from: stagedApp)
        return stagedApp
    }

    static func launchHelper(
        prepared: PreparedUpdate,
        targetApp: URL = Bundle.main.bundleURL,
        storeDirectory: URL,
        executableURL: URL? = Bundle.main.executableURL
    ) -> Bool {
        guard let executableURL else { return false }
        let process = Process()
        process.executableURL = executableURL
        process.arguments = [
            helperFlag,
            String(ProcessInfo.processInfo.processIdentifier),
            prepared.stagedApp.path,
            targetApp.path,
            prepared.stagingRoot.path,
            lastFailureURL(in: storeDirectory).path,
            prepared.release.version.raw,
        ]
        process.currentDirectoryURL = URL(fileURLWithPath: "/")
        let readyPipe = Pipe()
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = readyPipe
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            try? readyPipe.fileHandleForWriting.close()
            try? readyPipe.fileHandleForReading.close()
            return false
        }
        try? readyPipe.fileHandleForWriting.close()
        // ヘルパーがステージング領域の排他リースを取得したことを親の終了前に確認する。
        let reader = readyPipe.fileHandleForReading
        let semaphore = DispatchSemaphore(value: 0)
        let ackBox = DataBox()
        DispatchQueue.global().async {
            defer {
                try? reader.close()
                semaphore.signal()
            }
            ackBox.set(reader.readDataToEndOfFile())
        }
        if semaphore.wait(timeout: .now() + 5) == .timedOut {
            if process.isRunning { process.terminate() }
            return false
        }
        return String(data: ackBox.get(), encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines) == "OK"
    }

    enum ProcessWaitResult: Equatable, Sendable {
        case exited
        case timedOut
        case failed
    }

    struct ReplaceFailure: Error, Equatable {
        let message: String
        let oldAppAvailable: Bool
    }

    private static func signalHelperReady() {
        let bytes = Array("OK\n".utf8)
        _ = bytes.withUnsafeBytes { ptr in
            write(STDOUT_FILENO, ptr.baseAddress, ptr.count)
        }
        close(STDOUT_FILENO)
    }

    @discardableResult
    static func launchCleanupHelper(
        stagingRoot: URL,
        executableURL: URL? = Bundle.main.executableURL
    ) -> Bool {
        if let executableURL {
            let process = Process()
            process.executableURL = executableURL
            process.arguments = [
                cleanupFlag,
                String(ProcessInfo.processInfo.processIdentifier),
                stagingRoot.path,
            ]
            process.currentDirectoryURL = URL(fileURLWithPath: "/")
            process.standardInput = FileHandle.nullDevice
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            if (try? process.run()) != nil { return true }
        }
        let mountPoint = stagingRoot.appendingPathComponent("mount", isDirectory: true)
        if CodeSignatureInspector.isRealDirectory(mountPoint) {
            let detach = Process()
            detach.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
            detach.arguments = ["detach", mountPoint.path, "-force"]
            detach.currentDirectoryURL = URL(fileURLWithPath: "/")
            detach.standardInput = FileHandle.nullDevice
            detach.standardOutput = FileHandle.nullDevice
            detach.standardError = FileHandle.nullDevice
            if (try? detach.run()) != nil { return true }
        }
        return false
    }

    private static func handleCleanupInvocation(arguments: [String]) -> Int32 {
        guard arguments.count == 4,
            let parentPID = pid_t(arguments[2]), parentPID > 1,
            arguments[3].hasPrefix("/"),
            !arguments[3].split(separator: "/").contains("..")
        else { return 2 }
        let stagingRoot = URL(fileURLWithPath: arguments[3], isDirectory: true)
        guard stagingRoot.lastPathComponent.hasPrefix("staging-"),
            stagingRoot.deletingLastPathComponent().lastPathComponent == "Updates"
        else { return 2 }

        switch waitForProcessExit(pid: parentPID, timeout: 30) {
        case .exited:
            break
        case .timedOut:
            return 1
        case .failed:
            guard isProcessGone(parentPID) else { return 1 }
        }
        _ = detachAndRemoveUnownedStaging(stagingRoot)
        return 0
    }

    @discardableResult
    static func handleHelperInvocationIfNeeded(arguments: [String] = CommandLine.arguments) -> Int32? {
        guard arguments.count >= 2 else { return nil }
        if arguments[1] == cleanupFlag {
            return handleCleanupInvocation(arguments: arguments)
        }
        guard arguments[1] == helperFlag else { return nil }
        guard arguments.count == 8,
            let parentPID = pid_t(arguments[2]), parentPID > 1,
            arguments[3].hasPrefix("/"), arguments[4].hasPrefix("/"),
            arguments[5].hasPrefix("/"), arguments[6].hasPrefix("/"),
            !arguments[3].split(separator: "/").contains(".."),
            !arguments[4].split(separator: "/").contains(".."),
            !arguments[5].split(separator: "/").contains(".."),
            !arguments[6].split(separator: "/").contains(".."),
            let expectedVersion = AppVersion(arguments[7], requirePrefixV: false)
        else { return 2 }
        let stagedApp = URL(fileURLWithPath: arguments[3], isDirectory: true)
        let targetApp = URL(fileURLWithPath: arguments[4], isDirectory: true)
        let stagingRoot = URL(fileURLWithPath: arguments[5], isDirectory: true)
        let errorFile = URL(fileURLWithPath: arguments[6])
        guard targetApp.pathExtension == "app",
            stagingRoot.lastPathComponent.hasPrefix("staging-"),
            stagingRoot.deletingLastPathComponent().lastPathComponent == "Updates",
            errorFile.lastPathComponent == "last-install-error.txt",
            errorFile.deletingLastPathComponent().lastPathComponent == "Updates"
        else { return 2 }

        guard let helperLock = FileLock.acquireExclusiveNonBlocking(at: helperLockURL(in: stagingRoot)) else {
            recordFailure("アップデート用の一時領域を確保できなかったため中止しました。", to: errorFile)
            return 1
        }
        defer { helperLock.release() }
        signalHelperReady()

        switch waitForProcessExit(pid: parentPID, timeout: 30) {
        case .exited:
            break
        case .timedOut:
            recordFailure("Nagi の終了を確認できなかったため、アップデートを中止しました。", to: errorFile)
            return 1
        case .failed:
            recordFailure("Nagi の終了を監視できなかったため、アップデートを中止しました。", to: errorFile)
            if isProcessGone(parentPID), CodeSignatureInspector.isRealDirectory(targetApp) {
                _ = relaunchApplication(at: targetApp)
            }
            return 1
        }
        // Chromium 補助プロセスやファイル記述子の解放を少し待つ。
        Thread.sleep(forTimeInterval: 0.25)
        try? FileManager.default.removeItem(at: errorFile)

        let lockURL = errorFile.deletingLastPathComponent().appendingPathComponent(".install.lock")
        do {
            try replaceBundleAndRelaunch(
                stagedApp: stagedApp,
                targetApp: targetApp,
                stagingRoot: stagingRoot,
                expectedVersion: expectedVersion,
                installLockURL: lockURL)
            return 0
        } catch let failure as ReplaceFailure {
            recordFailure(failure.message, to: errorFile)
            if failure.oldAppAvailable, CodeSignatureInspector.isRealDirectory(targetApp) {
                _ = relaunchApplication(at: targetApp)
            }
            return 1
        } catch {
            let reason =
                (error as? LocalizedError)?.errorDescription
                ?? "アップデートを適用できませんでした。"
            recordFailure(reason, to: errorFile)
            if CodeSignatureInspector.isRealDirectory(targetApp) {
                _ = relaunchApplication(at: targetApp)
            }
            return 1
        }
    }

    static func defaultSupportsSwapRenaming(at url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.volumeSupportsSwapRenamingKey]).volumeSupportsSwapRenaming) == true
    }

    static func defaultSwapBundles(_ first: URL, _ second: URL) -> Bool {
        renamex_np(first.path, second.path, UInt32(RENAME_SWAP)) == 0
    }

    static func replaceBundleAndRelaunch(
        stagedApp: URL,
        targetApp: URL,
        stagingRoot: URL,
        expectedVersion: AppVersion,
        installLockURL: URL? = nil,
        supportsSwapRenaming: (URL) -> Bool = defaultSupportsSwapRenaming,
        copyBundle: (URL, URL) throws -> Void = defaultCopyBundle,
        verifyIncoming: (URL, URL, AppVersion) throws -> Void = defaultVerifyIncoming,
        swapBundles: (URL, URL) -> Bool = defaultSwapBundles,
        relaunch: (URL) -> Bool = { relaunchApplication(at: $0) }
    ) throws {
        var installLock: FileLock?
        if let installLockURL {
            guard let lock = FileLock.acquireExclusiveNonBlocking(at: installLockURL) else {
                throw ReplaceFailure(
                    message: "別のアップデート処理が進行中のため、アップデートを中止しました。",
                    oldAppAvailable: true)
            }
            installLock = lock
        }
        defer { installLock?.release() }

        let fm = FileManager.default
        guard CodeSignatureInspector.isRealDirectory(targetApp) else {
            throw ReplaceFailure(message: "置き換え対象のアプリが見つかりません。", oldAppAvailable: false)
        }
        guard CodeSignatureInspector.isRealDirectory(stagedApp),
            stagedApp.standardizedFileURL.path != targetApp.standardizedFileURL.path
        else {
            throw ReplaceFailure(message: "アップデート用のファイルが見つかりません。", oldAppAvailable: true)
        }
        let parentDir = targetApp.deletingLastPathComponent()
        guard CodeSignatureInspector.isRealDirectory(parentDir),
            fm.isWritableFile(atPath: parentDir.path),
            fm.isWritableFile(atPath: targetApp.path)
        else {
            throw ReplaceFailure(message: "アプリの保存先を書き換える権限がありません。", oldAppAvailable: true)
        }
        guard supportsSwapRenaming(targetApp) else {
            throw ReplaceFailure(
                message: "現在の保存先のボリュームは安全な自動置き換えに対応していません。GitHub Releases から手動で更新してください。",
                oldAppAvailable: true)
        }
        guard let expectedTarget = TargetSnapshot.capture(at: targetApp) else {
            throw ReplaceFailure(message: "現在のアプリ情報を確認できませんでした。", oldAppAvailable: true)
        }
        let token = UUID().uuidString
        let incoming = parentDir.appendingPathComponent(".Nagi.update-\(token).app", isDirectory: true)
        let expectedCandidate: TargetSnapshot
        do {
            try copyBundle(stagedApp, incoming)
            try verifyIncoming(incoming, targetApp, expectedVersion)
            QuarantineCleaner.remove(from: incoming)
            guard let candidateSnapshot = TargetSnapshot.capture(at: incoming) else {
                throw UpdateError.invalidArchive
            }
            expectedCandidate = candidateSnapshot
        } catch {
            try? fm.removeItem(at: incoming)
            throw error
        }
        // 正規のアプリパスを空けずに 1 回の原子交換で新版と旧版を入れ替える。
        guard swapBundles(incoming, targetApp) else {
            try? fm.removeItem(at: incoming)
            throw ReplaceFailure(message: "新しいアプリと現在のアプリを置き換えられませんでした。", oldAppAvailable: true)
        }

        // targetApp と退避先が想定どおりのままの場合だけ復元交換を行う。
        // 交換後に外部変更を検出した場合は追加の再交換や削除を行わず、両方の配置を報告して中止する。
        func safeRollback(
            expectedRestored: TargetSnapshot?,
            expectedRestoredIdentity: DirectoryIdentity?,
            restoredMessage: String,
            changedExternallyMessage: String,
            failedMessage: String
        ) -> ReplaceFailure {
            let recoveryDetail = "（退避先: \(incoming.lastPathComponent)、配置先: \(targetApp.path)）"
            guard TargetSnapshot.capture(at: targetApp) == expectedCandidate,
                let expectedRestoredIdentity,
                DirectoryIdentity.capture(at: incoming) == expectedRestoredIdentity
            else {
                return ReplaceFailure(message: changedExternallyMessage + recoveryDetail, oldAppAvailable: false)
            }
            if let expectedRestored, TargetSnapshot.capture(at: incoming) != expectedRestored {
                return ReplaceFailure(message: changedExternallyMessage + recoveryDetail, oldAppAvailable: false)
            }
            guard swapBundles(incoming, targetApp) else {
                return ReplaceFailure(message: failedMessage + recoveryDetail, oldAppAvailable: false)
            }
            let afterIncoming = TargetSnapshot.capture(at: incoming)
            let afterTarget = TargetSnapshot.capture(at: targetApp)
            if afterIncoming == expectedCandidate,
                let expectedRestored, afterTarget == expectedRestored
            {
                return ReplaceFailure(
                    message: restoredMessage + "（退避ファイル: \(incoming.lastPathComponent)）",
                    oldAppAvailable: true)
            }
            if afterIncoming == expectedCandidate, expectedRestored == nil {
                return ReplaceFailure(message: failedMessage + recoveryDetail, oldAppAvailable: false)
            }
            return ReplaceFailure(message: changedExternallyMessage + recoveryDetail, oldAppAvailable: false)
        }

        // 交換直後に、実際に取り出された対象が検証前と同一か確認する。
        let swappedOutIdentity = DirectoryIdentity.capture(at: incoming)
        let swappedOut = TargetSnapshot.capture(at: incoming)
        guard swappedOut == expectedTarget else {
            throw safeRollback(
                expectedRestored: swappedOut,
                expectedRestoredIdentity: swappedOutIdentity,
                restoredMessage: "更新前に対象のアプリが変更されたため、アップデートを中止しました。",
                changedExternallyMessage: "更新中に別の処理がアプリを変更したため、上書きせずに中止しました。",
                failedMessage: "更新前に対象のアプリが変更され、元の状態への復元にも失敗しました。")
        }
        // 交換後、incoming が旧版になる。新版の起動依頼が成功してから旧版を削除する。
        guard relaunch(targetApp) else {
            throw safeRollback(
                expectedRestored: expectedTarget,
                expectedRestoredIdentity: DirectoryIdentity(
                    device: expectedTarget.device, inode: expectedTarget.inode),
                restoredMessage: "新しい Nagi を起動できなかったため、元のバージョンに戻しました。",
                changedExternallyMessage: "新しい Nagi を起動できませんでしたが、別の処理がアプリを変更していたため現在のアプリを保持しました。",
                failedMessage: "新しい Nagi を起動できず、元のバージョンへの自動復元にも失敗しました。")
        }
        if DirectoryIdentity.capture(at: incoming) == swappedOutIdentity,
            TargetSnapshot.capture(at: incoming) == expectedTarget
        {
            try? fm.removeItem(at: incoming)
        } else if CodeSignatureInspector.isRealDirectory(incoming) {
            fputs("退避先が変更されていたため削除をスキップしました: \(incoming.path)\n", stderr)
        }
        if stagingRoot.lastPathComponent.hasPrefix("staging-"),
            stagingRoot.deletingLastPathComponent().lastPathComponent == "Updates"
        {
            _ = removeOwnedStagingIfUnmounted(stagingRoot)
        }
    }

    static func defaultCopyBundle(from source: URL, to destination: URL) throws {
        let result = ProcessRunner.run(
            executable: "/usr/bin/ditto",
            arguments: [source.path, destination.path],
            timeout: 120)
        guard result.exitCode == 0 else {
            throw UpdateError.installFailed("新しいアプリを配置先へコピーできませんでした。")
        }
    }

    static func defaultVerifyIncoming(_ incoming: URL, against targetApp: URL, expectedVersion: AppVersion) throws
    {
        guard let targetIdentity = CodeSignatureInspector.signingIdentity(at: targetApp),
            let targetInfo = CodeSignatureInspector.readBundleInfo(at: targetApp)
        else {
            throw UpdateError.invalidSignature
        }
        try CodeSignatureInspector.verifyCandidateApp(
            at: incoming,
            matching: targetIdentity,
            expectedVersion: expectedVersion,
            currentVersion: targetInfo.version)
    }

    static func isProcessGone(_ pid: pid_t) -> Bool {
        kill(pid, 0) != 0 && errno == ESRCH
    }

    static func waitForProcessExit(pid: pid_t, timeout: TimeInterval) -> ProcessWaitResult {
        guard pid > 1 else { return .failed }
        let kq = kqueue()
        guard kq >= 0 else { return .failed }
        defer { close(kq) }
        var change = kevent(
            ident: UInt(pid),
            filter: Int16(EVFILT_PROC),
            flags: UInt16(EV_ADD | EV_ONESHOT),
            fflags: UInt32(NOTE_EXIT),
            data: 0,
            udata: nil)
        while true {
            let registered = kevent(kq, &change, 1, nil, 0, nil)
            if registered == 0 { break }
            if errno == EINTR { continue }
            if errno == ESRCH { return .exited }
            return .failed
        }
        let deadline = Date().addingTimeInterval(max(0, timeout))
        while true {
            let remaining = deadline.timeIntervalSinceNow
            if remaining <= 0 {
                return isProcessGone(pid) ? .exited : .timedOut
            }
            let seconds = Int(remaining)
            let nanos = Int((remaining - Double(seconds)) * 1_000_000_000)
            var spec = timespec(tv_sec: seconds, tv_nsec: max(0, min(nanos, 999_999_999)))
            var event = kevent()
            let count = kevent(kq, nil, 0, &event, 1, &spec)
            if count < 0 {
                if errno == EINTR { continue }
                return .failed
            }
            if count == 0 {
                return isProcessGone(pid) ? .exited : .timedOut
            }
            if (event.flags & UInt16(EV_ERROR)) != 0 {
                return event.data == Int(ESRCH) ? .exited : .failed
            }
            if event.filter == Int16(EVFILT_PROC), (event.fflags & UInt32(NOTE_EXIT)) != 0 {
                return .exited
            }
        }
    }

    @discardableResult
    static func relaunchApplication(at appURL: URL, newInstance: Bool = false) -> Bool {
        let arguments = newInstance ? ["-n", appURL.path] : [appURL.path]
        let result = ProcessRunner.run(
            executable: "/usr/bin/open",
            arguments: arguments,
            timeout: 30)
        return result.exitCode == 0
    }
}

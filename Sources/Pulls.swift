import Foundation

struct Pull: Identifiable, Decodable, Equatable {
    let number: Int
    let title: String
    let url: String
    let isDraft: Bool
    let reviewDecision: String?
    let repo: String
    let ci: String?
    var id: String { url }
    var status: (String, String) {
        switch ci {
        case "FAILURE", "ERROR": return ("xmark.circle.fill", "チェック失敗")
        case "PENDING", "EXPECTED": return ("clock.fill", "チェック待ち")
        case "SUCCESS": return ("checkmark.circle.fill", "チェック成功")
        default: return isDraft ? ("circle.dashed", "下書き") : ("arrow.triangle.branch", "チェック情報なし")
        }
    }
    var review: String? {
        switch reviewDecision {
        case "APPROVED": return "承認済み"
        case "CHANGES_REQUESTED": return "修正依頼"
        case "REVIEW_REQUIRED": return "レビュー待ち"
        default: return nil
        }
    }
}

struct Feed: Decodable {
    var mine: [Pull] = []
    var requested: [Pull] = []
    var partial = false
}

enum GitHubError: LocalizedError {
    case missing, invalid, unavailable, timeout
    var errorDescription: String? {
        switch self {
        case .missing: return "GitHub CLI（gh）が見つかりません。"
        case .invalid: return "対象は組織名か owner/repo で指定してください。"
        case .unavailable: return "取得できません。接続と gh auth status を確認してください。"
        case .timeout: return "GitHub の応答がありません。"
        }
    }
}

enum GitHub {
    static func scope(_ input: String) throws -> String {
        if input.isEmpty { return "" }
        guard input.count <= 180, !input.contains(where: { $0.isWhitespace }),
            !input.hasSuffix("/."), !input.hasSuffix("/.."),
            input.range(
                of: #"^[A-Za-z0-9][A-Za-z0-9-]*(/[A-Za-z0-9._-]+)?$"#,
                options: .regularExpression) != nil
        else { throw GitHubError.invalid }
        return (input.contains("/") ? " repo:" : " org:") + input
    }

    // 1 回の読み取りで両方の一覧と、各 PR の最新コミットのチェックをまとめて取得する。
    static let query = """
        query($mine:String!, $requested:String!) {
          mine:search(type:ISSUE, query:$mine, first:30) { nodes { ...Details } }
          requested:search(type:ISSUE, query:$requested, first:30) { nodes { ...Details } }
        }
        fragment Details on PullRequest {
          number title url isDraft reviewDecision repository { nameWithOwner }
          commits(last:1) { nodes { commit { statusCheckRollup { state } } } }
        }
        """
    static let filter = """
        def items: [.nodes[]? | select(.url != null) |
          {number,title,url,isDraft,reviewDecision,repo:.repository.nameWithOwner,ci:.commits.nodes[0].commit.statusCheckRollup.state}];
        {mine:(.data.mine|items),requested:(.data.requested|items),partial:((.errors|length)>0)}
        """

    static func fetch(_ repository: String) throws -> Feed {
        let suffix = try scope(repository)
        let command = Process()
        guard
            let path = ["/opt/homebrew/bin/gh", "/usr/local/bin/gh"].first(where: {
                FileManager.default.isExecutableFile(atPath: $0)
            })
        else { throw GitHubError.missing }
        command.executableURL = URL(fileURLWithPath: path)
        command.arguments = [
            "api", "graphql", "--hostname", "github.com", "-f", "query=" + query,
            "-f", "mine=is:pr is:open author:@me sort:updated-desc" + suffix,
            "-f", "requested=is:pr is:open review-requested:@me sort:updated-desc" + suffix,
            "--jq", filter,
        ]
        command.currentDirectoryURL = URL(fileURLWithPath: "/")
        command.environment = [
            "HOME": NSHomeDirectory(), "PATH": "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin",
            "GH_PROMPT_DISABLED": "1", "GH_NO_UPDATE_NOTIFIER": "1",
        ]
        let pipe = Pipe()
        command.standardOutput = pipe
        command.standardError = FileHandle.nullDevice
        command.standardInput = FileHandle.nullDevice
        try command.run()
        let watchdog = DispatchWorkItem { if command.isRunning { command.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + 25, execute: watchdog)
        defer { watchdog.cancel() }
        let bytes = pipe.fileHandleForReading.readDataToEndOfFile()
        command.waitUntilExit()
        guard command.terminationReason == .exit else { throw GitHubError.timeout }
        guard let feed = try? JSONDecoder().decode(Feed.self, from: bytes),
            command.terminationStatus == 0 || !feed.mine.isEmpty || !feed.requested.isEmpty
        else {
            throw GitHubError.unavailable
        }
        return feed
    }
}

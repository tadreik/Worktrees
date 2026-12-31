import Foundation

/// Parses `git worktree list --porcelain`.
nonisolated enum WorktreeListParser {
    /// Returns one entry per worktree, with the first marked as the main worktree.
    static func parse(_ output: String) -> [WorktreeEntry] {
        var entries: [WorktreeEntry] = []
        var current: WorktreeEntry?

        for rawLine in output.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = String(rawLine)
            if line.isEmpty {
                if let finished = current { entries.append(finished) }
                current = nil
                continue
            }
            let (key, value) = splitFirstSpace(line)
            switch key {
            case "worktree":
                if let finished = current { entries.append(finished) }
                current = WorktreeEntry(path: standardize(value), head: "")
            case "HEAD":
                current?.head = value
            case "branch":
                current?.branch = value.hasPrefix("refs/heads/") ? String(value.dropFirst("refs/heads/".count)) : value
            case "locked":
                current?.isLocked = true
            case "prunable":
                current?.prunableReason = value.isEmpty ? "folder missing" : value
            default:
                break
            }
        }
        if let finished = current { entries.append(finished) }
        if !entries.isEmpty { entries[0].isMain = true }
        return entries
    }

    /// Splits `"key value with spaces"` into `("key", "value with spaces")`.
    private static func splitFirstSpace(_ line: String) -> (String, String) {
        guard let space = line.firstIndex(of: " ") else { return (line, "") }
        return (String(line[..<space]), String(line[line.index(after: space)...]))
    }

    /// Normalizes a path so it can be compared with other paths.
    static func standardize(_ path: String) -> String {
        URL(fileURLWithPath: path).standardizedFileURL.path
    }
}

/// Parses small git outputs.
nonisolated enum GitOutputParser {
    /// Counts changed and untracked paths in `git status --porcelain` output.
    static func changedFileCount(_ porcelain: String) -> Int {
        porcelain.split(separator: "\n").filter { !$0.isEmpty }.count
    }

    /// Paths from `git status --porcelain`, with renames shown as `old -> new`.
    static func changedPaths(_ porcelain: String) -> [String] {
        porcelain.split(separator: "\n").compactMap { line in
            guard line.count > 3 else { return nil }
            return String(line.dropFirst(3))
        }
    }

    /// Parses `git rev-list --left-right --count A...B` into (left-only, right-only).
    static func leftRightCounts(_ output: String) -> (left: Int, right: Int)? {
        let parts = output.split(whereSeparator: { $0 == "\t" || $0 == " " || $0 == "\n" })
        guard parts.count >= 2, let left = Int(parts[0]), let right = Int(parts[1]) else { return nil }
        return (left, right)
    }
}

/// A branch that can be checked out into a new worktree.
nonisolated struct BranchChoice: Hashable, Identifiable, Sendable {
    /// Branch name without `refs/heads/` or the remote prefix.
    let name: String
    /// `true` if a local branch exists.
    var isLocal: Bool
    /// `true` if the remote has a branch of this name, as of the last fetch.
    var isRemote: Bool

    var id: String { name }
}

/// Parses `git for-each-ref --format=%(refname)` over `refs/heads` and `refs/remotes/<remote>`.
nonisolated enum BranchListParser {
    /// One choice per branch name, in the order first seen, merging local and remote refs.
    static func parse(_ output: String, remote: String) -> [BranchChoice] {
        let remotePrefix = "refs/remotes/\(remote)/"
        var order: [String] = []
        var choices: [String: BranchChoice] = [:]
        for line in output.split(separator: "\n") {
            let ref = line.trimmingCharacters(in: .whitespaces)
            let name: String
            let isLocal: Bool
            if ref.hasPrefix("refs/heads/") {
                name = String(ref.dropFirst("refs/heads/".count))
                isLocal = true
            } else if ref.hasPrefix(remotePrefix) {
                name = String(ref.dropFirst(remotePrefix.count))
                isLocal = false
            } else {
                continue
            }
            guard !name.isEmpty, name != "HEAD" else { continue }
            if choices[name] == nil {
                order.append(name)
                choices[name] = BranchChoice(name: name, isLocal: false, isRemote: false)
            }
            if isLocal { choices[name]?.isLocal = true } else { choices[name]?.isRemote = true }
        }
        return order.compactMap { choices[$0] }
    }
}

/// Decodes `gh pr list --json ...` output.
nonisolated enum PullRequestParser {
    /// Fields for closed and merged PRs. No CI checks: they're the expensive part of the query and don't matter once a PR is done.
    static let closedFields = "number,title,url,headRefName,baseRefName,state,isDraft,reviewDecision"
    /// Fields for open PRs, including every CI check.
    static let openFields = closedFields + ",statusCheckRollup"

    /// Raw `gh` record.
    private struct RawPR: Decodable {
        var number: Int
        var title: String
        var url: String?
        var headRefName: String
        var baseRefName: String
        var state: String
        var isDraft: Bool?
        var reviewDecision: String?
        var statusCheckRollup: [RawCheck]?
    }

    /// A CheckRun or StatusContext from the rollup.
    private struct RawCheck: Decodable {
        var status: String?
        var conclusion: String?
        var state: String?
    }

    /// Returns one PR per head branch, preferring open PRs, then the newest.
    static func parse(_ data: Data) throws -> [String: PullRequestInfo] {
        try parse(batches: [data])
    }

    /// Like `parse(_:)`, combining the output of several `gh pr list` calls.
    static func parse(batches: [Data]) throws -> [String: PullRequestInfo] {
        var byBranch: [String: PullRequestInfo] = [:]
        for data in batches {
            for info in try decode(data) {
                if let existing = byBranch[info.headRefName], !shouldReplace(existing, with: info) { continue }
                byBranch[info.headRefName] = info
            }
        }
        return byBranch
    }

    /// Decodes one `gh pr list` result, skipping PRs in unknown states.
    private static func decode(_ data: Data) throws -> [PullRequestInfo] {
        try JSONDecoder().decode([RawPR].self, from: data).compactMap { pr in
            guard let state = PullRequestInfo.State(rawValue: pr.state) else { return nil }
            return PullRequestInfo(
                number: pr.number,
                title: pr.title,
                url: pr.url.flatMap(URL.init(string:)),
                headRefName: pr.headRefName,
                baseRefName: pr.baseRefName,
                state: state,
                isDraft: pr.isDraft ?? false,
                reviewDecision: (pr.reviewDecision?.isEmpty ?? true) ? nil : pr.reviewDecision,
                ci: rollup(pr.statusCheckRollup ?? [])
            )
        }
    }

    /// Open beats closed or merged; otherwise the higher PR number wins.
    private static func shouldReplace(_ existing: PullRequestInfo, with candidate: PullRequestInfo) -> Bool {
        let existingOpen = existing.state == .open
        let candidateOpen = candidate.state == .open
        if existingOpen != candidateOpen { return candidateOpen }
        return candidate.number > existing.number
    }

    /// Rolls individual checks up into one CI state: any failure wins, then any pending.
    private static func rollup(_ checks: [RawCheck]) -> PullRequestInfo.CI {
        guard !checks.isEmpty else { return .none }
        let failing: Set = ["FAILURE", "ERROR", "TIMED_OUT", "CANCELLED", "ACTION_REQUIRED", "STARTUP_FAILURE"]
        var pending = false
        for check in checks {
            if let conclusion = check.conclusion, failing.contains(conclusion) { return .failing }
            if let state = check.state, failing.contains(state) { return .failing }
            if let status = check.status, status != "COMPLETED" { pending = true }
            if let state = check.state, state == "PENDING" || state == "EXPECTED" { pending = true }
        }
        return pending ? .pending : .passing
    }
}

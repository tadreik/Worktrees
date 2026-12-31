import Foundation

/// One entry from `git worktree list --porcelain`.
nonisolated struct WorktreeEntry: Hashable, Sendable {
    /// Absolute, standardized path of the worktree folder.
    var path: String
    /// Full SHA of the checked-out commit.
    var head: String
    /// Short branch name (`me/foo`), or `nil` when detached.
    var branch: String?
    /// `true` for the repository's main worktree (the one that owns `.git`).
    var isMain: Bool = false
    /// `true` when git reports the worktree as locked.
    var isLocked: Bool = false
    /// Why git considers the worktree prunable (its folder is gone), if it does.
    var prunableReason: String?

    /// `true` when the folder no longer exists and `git worktree prune` would remove the entry.
    var isStale: Bool { prunableReason != nil }
}

/// Where a worktree lives relative to the managed root folder.
nonisolated enum WorktreeLocation: Hashable, Sendable {
    /// The dedicated `<root>/develop` worktree.
    case develop
    /// Inside `<root>/projects/<name>/`.
    case project(String)
    /// Anywhere else on disk.
    case unfiled
}

/// Local git state for a worktree.
nonisolated struct GitStatus: Hashable, Sendable {
    /// Number of changed or untracked paths reported by `git status --porcelain`.
    var changedFiles: Int
    /// Remote ref `ahead`/`behind` count against: the branch's PR base (or recorded base), else `origin/develop`.
    var comparedTo: String
    /// Commits on the branch that aren't on `comparedTo`.
    var ahead: Int
    /// Commits on `comparedTo` that aren't on the branch.
    var behind: Int
}

/// What can safely happen to a branch when its worktree is removed.
nonisolated enum BranchCleanup: Hashable, Sendable {
    /// Every commit is on `origin/develop`.
    case merged
    /// Not merged, but every commit is on the remote's branch of the same name.
    case pushed
    /// Has commits that exist only in this repository.
    case localOnly

    /// Merged wins over pushed: a merged branch is the stronger reason to delete.
    static func classify(isMerged: Bool, isPushed: Bool) -> BranchCleanup {
        if isMerged { return .merged }
        return isPushed ? .pushed : .localOnly
    }
}

/// A live (non-stale) worktree as shown in the app.
nonisolated struct WorktreeNode: Identifiable, Hashable, Sendable {
    /// Raw git information.
    var entry: WorktreeEntry
    /// Which project folder (if any) it lives in.
    var location: WorktreeLocation
    /// Local git status, once loaded.
    var status: GitStatus?

    /// Stable identity: the worktree path.
    var id: String { entry.path }
    /// Folder URL of the worktree.
    var url: URL { URL(fileURLWithPath: entry.path) }
    /// Branch name, or a description of the detached HEAD.
    var displayName: String { entry.branch ?? "detached @ \(entry.head.prefix(7))" }
    /// The project folder name, if the worktree is in one.
    var projectName: String? {
        if case .project(let name) = location { name } else { nil }
    }
    /// Created by Claude Code under `.claude/worktrees/`.
    var isClaudeManaged: Bool {
        entry.path.contains("/.claude/worktrees/")
    }
    /// Worktrees the app must never move: the main checkout, and Claude-managed ones because Claude tracks their paths.
    var isProtected: Bool {
        entry.isMain || isClaudeManaged
    }
    /// Every worktree but the main checkout can be removed or have its changes discarded.
    var isRemovable: Bool {
        !entry.isMain
    }
}

/// A project: a folder under `<root>/projects/`.
nonisolated struct ProjectFolder: Identifiable, Hashable, Sendable {
    /// Folder name, which is also the project's display name.
    var name: String
    /// Folder URL.
    var url: URL
    /// Identity is the name, since folder names are unique.
    var id: String { name }
}

/// A pull request for one branch, from `gh pr list`.
nonisolated struct PullRequestInfo: Hashable, Sendable {
    /// PR lifecycle state.
    enum State: String, Sendable { case open = "OPEN", closed = "CLOSED", merged = "MERGED" }
    /// Rolled-up CI state across all checks.
    enum CI: Sendable { case none, pending, passing, failing }

    /// PR number.
    var number: Int
    /// PR title.
    var title: String
    /// Web URL.
    var url: URL?
    /// The PR's head branch.
    var headRefName: String
    /// The branch the PR targets, used as the stack parent.
    var baseRefName: String
    /// Open, closed or merged.
    var state: State
    /// `true` for draft PRs.
    var isDraft: Bool
    /// `APPROVED`, `CHANGES_REQUESTED`, `REVIEW_REQUIRED` or `nil`.
    var reviewDecision: String?
    /// Rolled-up CI state.
    var ci: CI
}

/// What the develop worktree is doing.
nonisolated enum DevelopState: Equatable, Sendable {
    /// Not checked yet.
    case unknown
    /// `<root>/develop` doesn't exist.
    case missing
    /// `develop` is checked out in another worktree, so it can't get its own.
    case checkedOutElsewhere(String)
    /// Fetching or fast-forwarding right now.
    case syncing
    /// Matches `origin/develop` as of the last fetch.
    case upToDate
    /// Clean, but this many commits behind `origin/develop` after a fetch-only sync. The next pull catches up.
    case behind(Int)
    /// Left alone on purpose (dirty, or can't fast-forward).
    case blocked(String)
    /// The last sync failed (offline, auth, ...).
    case failed(String)
}

/// The develop card's data.
nonisolated struct DevelopStatus: Equatable, Sendable {
    /// Current state.
    var state: DevelopState = .unknown
    /// Short SHA of the develop worktree's HEAD.
    var headSHA: String?
    /// When the last successful sync finished.
    var lastPulled: Date?
}

/// A folder inside Xcode's DerivedData directory.
nonisolated struct DerivedDataFolder: Identifiable, Hashable, Sendable {
    /// Folder URL.
    var url: URL
    /// The workspace or project it was built for, from its `info.plist`.
    var workspacePath: String?
    /// Allocated size on disk, in bytes.
    var size: Int64

    /// Identity is the folder path.
    var id: String { url.path }
    /// `true` when the workspace it belongs to no longer exists.
    var isOrphaned: Bool {
        guard let workspacePath else { return false }
        return !FileManager.default.fileExists(atPath: workspacePath)
    }
}

/// What a push of a branch would do, from `GitService.pushPlan`.
nonisolated struct PushPlan: Hashable, Sendable {
    /// Remote name, such as `origin`.
    var remote: String
    /// The branch, pushed to the remote branch of the same name.
    var branch: String
    /// `false` when the push will create the remote branch.
    var remoteExists: Bool
    /// Local commits the remote branch doesn't have.
    var ahead: Int
    /// Remote commits the local branch doesn't have.
    var behind: Int

    /// `remote/branch`.
    var destination: String { "\(remote)/\(branch)" }
    /// The histories split, usually after a rebase, so only a force push can update the remote.
    var hasDiverged: Bool { remoteExists && ahead > 0 && behind > 0 }
    /// The remote is ahead and the local branch has nothing new: pushing would lose remote commits.
    var isBehindOnly: Bool { remoteExists && ahead == 0 && behind > 0 }
    /// Nothing to push.
    var isUpToDate: Bool { remoteExists && ahead == 0 && behind == 0 }
}

import Foundation

/// Git operations against the configured repository. Never uses `--force`; pushes use `--force-with-lease` only when the user asks.
nonisolated struct GitService: Sendable {
    /// The main checkout that owns `.git`.
    var repo: URL
    /// Settings that name the develop branch and remote.
    var settings: AppSettings

    /// Creates a service for the repository in `settings`.
    init(settings: AppSettings) {
        self.settings = settings
        self.repo = URL(fileURLWithPath: settings.repoPath)
    }

    /// Runs git in `directory` (default: the main checkout).
    @discardableResult
    private func git(_ arguments: [String], in directory: URL? = nil, onLine: (@Sendable (String) -> Void)? = nil) async throws -> String {
        try await Shell.run("git", arguments, in: directory ?? repo, onLine: onLine).stdout
    }

    // MARK: Reading

    /// All worktrees, including stale ones.
    func worktrees() async throws -> [WorktreeEntry] {
        WorktreeListParser.parse(try await git(["worktree", "list", "--porcelain"]))
    }

    /// Changed files plus ahead/behind counts against `<remote>/<base>`, or `origin/develop` if that ref doesn't exist
    /// (e.g. the base branch of a merged stacked PR was deleted).
    func status(of entry: WorktreeEntry, base: String) async throws -> GitStatus {
        let url = URL(fileURLWithPath: entry.path)
        let porcelain = try await git(["status", "--porcelain"], in: url)
        var ref = "\(settings.remote)/\(base)"
        if ref != settings.remoteDevelopRef,
           (try? await git(["rev-parse", "--verify", "--quiet", "refs/remotes/\(ref)"], in: url)) == nil {
            ref = settings.remoteDevelopRef
        }
        let counts = try await git(["rev-list", "--left-right", "--count", "\(ref)...HEAD"], in: url)
        let parsed = GitOutputParser.leftRightCounts(counts) ?? (0, 0)
        return GitStatus(
            changedFiles: GitOutputParser.changedFileCount(porcelain),
            comparedTo: ref,
            ahead: parsed.right,
            behind: parsed.left
        )
    }

    /// Number of changed or untracked paths in a worktree.
    func changedFileCount(at path: String) async throws -> Int {
        GitOutputParser.changedFileCount(try await git(["status", "--porcelain"], in: URL(fileURLWithPath: path)))
    }

    /// `git status --porcelain` listing every untracked file individually, so it names everything a discard would delete.
    func detailedStatus(at path: String) async throws -> String {
        try await git(["status", "--porcelain", "--untracked-files=all"], in: URL(fileURLWithPath: path))
    }

    /// Short SHA of HEAD in a worktree.
    func shortHead(at path: String) async throws -> String {
        try await git(["rev-parse", "--short", "HEAD"], in: URL(fileURLWithPath: path))
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// `true` if a local branch with this name exists.
    func localBranchExists(_ branch: String) async throws -> Bool {
        let result = try await Shell.runAllowingFailure("git", ["rev-parse", "--verify", "--quiet", "refs/heads/\(branch)"], in: repo)
        return result.status == 0
    }

    /// Throws if git rejects the branch name.
    func validateBranchName(_ name: String) async throws {
        let result = try await Shell.runAllowingFailure("git", ["check-ref-format", "--branch", name], in: repo)
        guard result.status == 0 else {
            throw ShellError(command: "git check-ref-format", status: result.status, output: "“\(name)” isn't a valid branch name.")
        }
    }

    /// `true` if every commit on `branch` is already on `origin/develop`.
    func isMergedIntoDevelop(_ branch: String) async throws -> Bool {
        let result = try await Shell.runAllowingFailure(
            "git", ["merge-base", "--is-ancestor", "refs/heads/\(branch)", settings.remoteDevelopRef], in: repo
        )
        return result.status == 0
    }

    /// `true` if every commit on `branch` is on the remote's branch of the same name, as of the last fetch.
    ///
    /// Fast but can be stale (the remote branch may have been deleted since); `deleteBranch` checks the remote itself.
    func isPushed(_ branch: String) async throws -> Bool {
        try await isAncestor(of: "refs/remotes/\(settings.remote)/\(branch)", branch: branch)
    }

    /// Whether `branch` is merged, pushed, or local-only, from local refs.
    func branchCleanup(_ branch: String) async throws -> BranchCleanup {
        let merged = try await isMergedIntoDevelop(branch)
        let pushed = try await isPushed(branch)
        return BranchCleanup.classify(isMerged: merged, isPushed: pushed)
    }

    /// `true` if every commit on `branch` is on the remote's branch right now, asking the remote.
    private func isPushedToLiveRemote(_ branch: String) async throws -> Bool {
        let output = try await git(["ls-remote", "--heads", settings.remote, "refs/heads/\(branch)"])
        guard let sha = output.split(whereSeparator: \.isWhitespace).first else { return false }
        // A remote SHA that isn't in the local object store fails the check, which keeps the branch.
        return try await isAncestor(of: String(sha), branch: branch)
    }

    /// `true` if the local branch's tip is contained in `ref`. `false` if `ref` doesn't exist.
    private func isAncestor(of ref: String, branch: String) async throws -> Bool {
        let result = try await Shell.runAllowingFailure(
            "git", ["merge-base", "--is-ancestor", "refs/heads/\(branch)", ref], in: repo
        )
        return result.status == 0
    }

    // MARK: Develop

    /// Updates `origin/develop` from the remote.
    func fetchDevelop(onLine: (@Sendable (String) -> Void)? = nil) async throws {
        try await git(["fetch", settings.remote, settings.developBranch], onLine: onLine)
    }

    /// Commits on `origin/develop` that the develop worktree's HEAD doesn't have, as of the last fetch.
    func developBehindCount() async throws -> Int {
        let output = try await git(
            ["rev-list", "--count", "HEAD..\(settings.remoteDevelopRef)"],
            in: URL(fileURLWithPath: settings.developWorktreePath)
        )
        return Int(output.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
    }

    /// Fast-forwards the develop worktree to `origin/develop`. Fails rather than merging or resetting.
    func fastForwardDevelop(onLine: (@Sendable (String) -> Void)? = nil) async throws {
        try await git(
            ["merge", "--ff-only", settings.remoteDevelopRef],
            in: URL(fileURLWithPath: settings.developWorktreePath),
            onLine: onLine
        )
    }

    /// Creates `<root>/develop`, reusing the local `develop` branch if there is one.
    func addDevelopWorktree() async throws {
        let path = settings.developWorktreePath
        if try await localBranchExists(settings.developBranch) {
            try await git(["worktree", "add", path, settings.developBranch])
        } else {
            try await git(["worktree", "add", "--track", "-b", settings.developBranch, path, settings.remoteDevelopRef])
        }
    }

    // MARK: Updating branches

    /// Updates `<remote>/<branch>` from the remote.
    func fetch(branch: String, onLine: (@Sendable (String) -> Void)? = nil) async throws {
        try await git(["fetch", settings.remote, branch], onLine: onLine)
    }

    /// `true` if `<remote>/<branch>` exists locally, as of the last fetch.
    func remoteBranchExists(_ branch: String) async throws -> Bool {
        let result = try await Shell.runAllowingFailure(
            "git", ["rev-parse", "--verify", "--quiet", "refs/remotes/\(settings.remote)/\(branch)"], in: repo
        )
        return result.status == 0
    }

    /// Fetches `<remote>/<branch>`, throwing a readable error if the remote has no such branch.
    func fetchOwnBranch(_ branch: String, onLine: (@Sendable (String) -> Void)? = nil) async throws {
        let heads = try await git(["ls-remote", "--heads", settings.remote, "refs/heads/\(branch)"])
        guard !heads.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw ShellError(command: "git fetch", status: 1, output: "\(settings.remote) has no branch named \(branch). Push it first.")
        }
        try await git(
            ["fetch", "--progress", settings.remote, "refs/heads/\(branch):refs/remotes/\(settings.remote)/\(branch)"],
            onLine: onLine
        )
    }

    /// Fast-forwards the worktree's branch to `<remote>/<branch>`. Never merges, rebases, or resets:
    /// fails if the branch has local commits the remote doesn't have, or if uncommitted changes would be overwritten.
    func fastForwardToRemote(branch: String, at path: String, onLine: (@Sendable (String) -> Void)? = nil) async throws {
        let url = URL(fileURLWithPath: path)
        let remoteRef = "\(settings.remote)/\(branch)"
        let counts = try await git(["rev-list", "--left-right", "--count", "\(remoteRef)...HEAD"], in: url)
        let (behind, ahead) = GitOutputParser.leftRightCounts(counts) ?? (0, 0)
        guard behind > 0 else { return }
        guard ahead == 0 else {
            throw ShellError(
                command: "git merge --ff-only",
                status: 1,
                output: "\(branch) has \(ahead) local \(ahead == 1 ? "commit" : "commits") that \(remoteRef) doesn't, and \(remoteRef) has \(behind) that aren't here, so it can't be fast-forwarded."
            )
        }
        try await git(["merge", "--ff-only", remoteRef], in: url, onLine: onLine)
    }

    /// `true` while a rebase is stopped partway in the worktree.
    func isRebaseInProgress(at path: String) async throws -> Bool {
        let url = URL(fileURLWithPath: path)
        for name in ["rebase-merge", "rebase-apply"] {
            let gitPath = try await git(["rev-parse", "--path-format=absolute", "--git-path", name], in: url)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if FileManager.default.fileExists(atPath: gitPath) { return true }
        }
        return false
    }

    /// Rebases the worktree's branch onto `base`, carrying uncommitted changes (staged, unstaged and untracked) across.
    ///
    /// Works with or without commits on the branch: with none, it just moves the branch to `base` and re-applies the changes.
    /// With `upstream`, only commits after `upstream` are moved (`git rebase --onto base upstream`), which is how a branch changes base.
    /// If the rebase stops (conflicts, or the task is cancelled), it's aborted and the changes are restored, so the worktree is left as it was.
    ///
    /// - Returns: The number of uncommitted paths that were stashed and re-applied.
    @discardableResult
    func rebase(
        at path: String,
        onto base: String,
        upstream: String? = nil,
        onLine: (@Sendable (String) -> Void)? = nil
    ) async throws -> Int {
        let url = URL(fileURLWithPath: path)
        guard try await !isRebaseInProgress(at: path) else {
            throw ShellError(command: "git rebase", status: 1, output: "A rebase is already in progress in this worktree. Finish or abort it first.")
        }
        let changed = try await changedFileCount(at: path)
        let stash = changed > 0 ? try await stashAll(at: path, message: "Worktrees: before rebasing onto \(base)") : nil

        let arguments = upstream.map { ["rebase", "--onto", base, $0] } ?? ["rebase", base]
        let result: ShellResult
        do {
            result = try await Shell.runAllowingFailure("git", arguments, in: url, onLine: onLine)
        } catch {
            await abortRebaseIfStopped(at: path, restoring: stash)
            throw error
        }
        guard result.status == 0 else {
            let stopped = (try? await isRebaseInProgress(at: path)) ?? false
            await abortRebaseIfStopped(at: path, restoring: stash)
            if stopped {
                throw ShellError(
                    command: "git rebase",
                    status: result.status,
                    output: "Rebasing onto \(base) hit conflicts, so it was undone. Resolve them in Terminal or Claude."
                )
            }
            throw ShellError(command: "git rebase \(base)", status: result.status, output: result.stderr.isEmpty ? result.stdout : result.stderr)
        }
        if let stash {
            try await restore(stash, at: path, after: "Rebased onto \(base)")
        }
        return changed
    }

    /// Stashes every uncommitted change, untracked files included, and returns the stash commit's SHA.
    private func stashAll(at path: String, message: String) async throws -> String {
        let url = URL(fileURLWithPath: path)
        try await git(["stash", "push", "--include-untracked", "--quiet", "--message", message], in: url)
        return try await git(["rev-parse", "refs/stash"], in: url).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Re-applies a stash made by `stashAll` and drops it. On conflicts the stash is kept and the error says where it is.
    ///
    /// `context` describes what already happened, for the error message.
    private func restore(_ stash: String, at path: String, after context: String) async throws {
        let url = URL(fileURLWithPath: path)
        // `--index` keeps what was staged staged; it fails when the index can't be rebuilt, so fall back to a plain apply.
        var result = try await Shell.runAllowingFailure("git", ["stash", "apply", "--index", "--quiet", stash], in: url)
        if result.status != 0, try await changedFileCount(at: path) == 0 {
            result = try await Shell.runAllowingFailure("git", ["stash", "apply", "--quiet", stash], in: url)
        }
        guard result.status == 0 else {
            let reference = (try? await stashReference(for: stash, at: path)) ?? stash
            throw ShellError(
                command: "git stash apply",
                status: result.status,
                output: "\(context), but re-applying your uncommitted changes hit conflicts. The conflicts are marked in the files, "
                    + "and your original changes are still saved as \(reference)."
            )
        }
        if let reference = try await stashReference(for: stash, at: path) {
            try await git(["stash", "drop", "--quiet", reference], in: url)
        }
    }

    /// The `stash@{n}` name of a stash commit, or `nil` if it's no longer in the stash list.
    private func stashReference(for sha: String, at path: String) async throws -> String? {
        let list = try await git(["stash", "list", "--format=%H"], in: URL(fileURLWithPath: path))
        let shas = list.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
        return shas.firstIndex(of: sha).map { "stash@{\($0)}" }
    }

    /// Aborts a stopped rebase, restoring the branch, then re-applies the stashed changes, if any.
    ///
    /// Runs in an unstructured task so it still completes when the caller was cancelled.
    private func abortRebaseIfStopped(at path: String, restoring stash: String?) async {
        await Task {
            if (try? await isRebaseInProgress(at: path)) == true {
                _ = try? await git(["rebase", "--abort"], in: URL(fileURLWithPath: path))
            }
            if let stash {
                try? await restore(stash, at: path, after: "The rebase was undone")
            }
        }.value
    }

    // MARK: Pushing

    /// How a branch compares with the remote's branch of the same name, asking the remote.
    ///
    /// Fetches the remote branch when it exists so the counts are current.
    func pushPlan(for branch: String, at path: String) async throws -> PushPlan {
        let url = URL(fileURLWithPath: path)
        let output = try await git(["ls-remote", "--heads", settings.remote, "refs/heads/\(branch)"])
        guard !output.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            let count = try await git(["rev-list", "--count", "HEAD", "--not", "--remotes=\(settings.remote)"], in: url)
            return PushPlan(remote: settings.remote, branch: branch, remoteExists: false, ahead: Int(count.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0, behind: 0)
        }
        try await git(["fetch", "--quiet", settings.remote, "refs/heads/\(branch):refs/remotes/\(settings.remote)/\(branch)"])
        let counts = try await git(["rev-list", "--left-right", "--count", "\(settings.remote)/\(branch)...HEAD"], in: url)
        let parsed = GitOutputParser.leftRightCounts(counts) ?? (0, 0)
        return PushPlan(remote: settings.remote, branch: branch, remoteExists: true, ahead: parsed.right, behind: parsed.left)
    }

    /// Pushes the worktree's branch to the remote's branch of the same name, creating it if needed, and tracks it.
    ///
    /// `forceWithLease` replaces the remote branch only if it's still where the last fetch saw it.
    func push(branch: String, at path: String, forceWithLease: Bool, onLine: (@Sendable (String) -> Void)? = nil) async throws {
        var arguments = ["push", "--set-upstream", "--progress"]
        if forceWithLease { arguments.append("--force-with-lease") }
        arguments += [settings.remote, "refs/heads/\(branch):refs/heads/\(branch)"]
        try await git(arguments, in: URL(fileURLWithPath: path), onLine: onLine)
    }

    // MARK: Pull request details

    /// Commit subjects on HEAD that aren't on `base`, newest first, as `(short SHA, subject)`.
    func commits(at path: String, since base: String) async throws -> [(sha: String, subject: String)] {
        let output = try await git(["log", "--format=%h%x09%s", "\(base)..HEAD"], in: URL(fileURLWithPath: path))
        return output.split(separator: "\n").compactMap { line in
            let parts = line.split(separator: "\t", maxSplits: 1)
            guard parts.count == 2 else { return nil }
            return (String(parts[0]), String(parts[1]))
        }
    }

    /// `git diff --shortstat` between `base` and HEAD, such as "3 files changed, 10 insertions(+)".
    func diffSummary(at path: String, since base: String) async throws -> String {
        try await git(["diff", "--shortstat", "\(base)...HEAD"], in: URL(fileURLWithPath: path))
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: Changing worktrees

    /// Creates a new branch at `base` checked out in a new worktree at `path`.
    ///
    /// `--no-track` keeps `git push` from ever targeting the base branch.
    func addWorktree(newBranch: String, at path: String, base: String, onLine: (@Sendable (String) -> Void)? = nil) async throws {
        try await git(["worktree", "add", "--no-track", "-b", newBranch, path, base], onLine: onLine)
    }

    /// Checks out an existing branch in a new worktree at `path`.
    ///
    /// Uses the local branch if there is one; otherwise creates it from `<remote>/<branch>`, tracking it.
    /// Git refuses if the branch is already checked out in another worktree.
    func addWorktree(existingBranch branch: String, at path: String, onLine: (@Sendable (String) -> Void)? = nil) async throws {
        if try await localBranchExists(branch) {
            try await git(["worktree", "add", path, branch], onLine: onLine)
        } else {
            try await git(["worktree", "add", "--track", "-b", branch, path, "\(settings.remote)/\(branch)"], onLine: onLine)
        }
    }

    /// Local and remote branches, most recently committed first.
    func branchChoices() async throws -> [BranchChoice] {
        let output = try await git([
            "for-each-ref", "--sort=-committerdate", "--format=%(refname)",
            "refs/heads", "refs/remotes/\(settings.remote)",
        ])
        return BranchListParser.parse(output, remote: settings.remote)
    }

    /// Updates every branch from the remote, without pruning.
    func fetchAll(onLine: (@Sendable (String) -> Void)? = nil) async throws {
        try await git(["fetch", settings.remote], onLine: onLine)
    }

    /// Moves a worktree folder.
    func moveWorktree(from source: String, to destination: String) async throws {
        try await git(["worktree", "move", source, destination])
    }

    /// Removes a worktree. Git refuses if it has changes or untracked files.
    func removeWorktree(at path: String) async throws {
        try await git(["worktree", "remove", path])
    }

    /// Throws away every uncommitted change in a worktree: staged and unstaged edits, and untracked files.
    ///
    /// Ignored files (build products, `.build`) are kept. Commits are untouched.
    func discardChanges(at path: String) async throws {
        let url = URL(fileURLWithPath: path)
        try await git(["reset", "--hard", "--quiet", "HEAD"], in: url)
        // `-f` is required by git's clean.requireForce; `-d` includes untracked folders, and without `-x` ignored files stay.
        try await git(["clean", "-f", "-d", "--quiet"], in: url)
    }

    /// Deletes a local branch, but only if its commits are merged into `origin/develop` or on the remote's branch.
    func deleteBranch(_ branch: String) async throws {
        var isSafe = try await isMergedIntoDevelop(branch)
        if !isSafe {
            isSafe = try await isPushedToLiveRemote(branch)
        }
        guard isSafe else {
            throw ShellError(
                command: "git branch",
                status: 1,
                output: "\(branch) has commits that aren't on \(settings.remoteDevelopRef) or \(settings.remote)/\(branch), so it was kept."
            )
        }
        // `-d` would compare against the main checkout's HEAD, so use `-D` after the checks above.
        try await git(["branch", "-D", branch])
    }

    /// Removes records of worktrees whose folders are gone.
    func prune() async throws {
        try await git(["worktree", "prune"])
    }

    /// Re-links worktrees after their folders were moved by something other than git.
    func repair(paths: [String]) async throws {
        guard !paths.isEmpty else { return }
        try await git(["worktree", "repair"] + paths)
    }
}

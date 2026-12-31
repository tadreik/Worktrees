import Foundation

/// What the pull request window shows before creating: the commits, the diff size, and prefilled text.
struct PullRequestDraft: Equatable {
    /// Commits that would be in the PR, newest first.
    var commits: [Commit]
    /// `git diff --shortstat` against the base.
    var diffSummary: String
    /// Uncommitted paths, which won't be in the PR.
    var uncommittedFiles: Int
    /// What a push before creating would do.
    var push: PushPlan
    /// The repository's PR template, if it has one.
    var template: String?

    /// One commit.
    struct Commit: Equatable, Identifiable {
        /// Short SHA.
        var sha: String
        /// Subject line.
        var subject: String
        /// Identity.
        var id: String { sha }
    }
}

extension WorkspaceStore {
    // MARK: Bases

    /// Branches offered as a base for `branch`: develop, then other worktrees' branches, with its current base first.
    func baseCandidates(for branch: String?) -> [String] {
        var result: [String] = []
        if let branch, let current = baseBranch(of: branch) { result.append(current) }
        result.append(settings.developBranch)
        result += nodes.compactMap(\.entry.branch).sorted()
        var seen: Set<String> = []
        return result.filter { $0 != branch && seen.insert($0).inserted }
    }

    /// Moves a branch onto a new base: fetches it, moves the branch's own commits across (carrying uncommitted changes),
    /// retargets its open PR, and records the new base.
    func changeBase(of node: WorktreeNode, to newBase: String, moveCommits: Bool) {
        guard let branch = node.entry.branch else { return }
        let newBase = newBase.trimmingCharacters(in: .whitespaces)
        let oldBase = baseBranch(of: branch) ?? settings.developBranch
        let (newRef, isLocal) = baseRef(for: newBase)
        let oldRef = baseRef(for: oldBase).ref
        let openPR = pullRequest(for: node).flatMap { $0.state == .open ? $0 : nil }

        var steps: [String] = []
        if !isLocal { steps.append("Fetch latest \(newBase)") }
        if moveCommits { steps.append("Move commits from \(oldBase) onto \(newRef)") }
        if let openPR { steps.append("Change PR #\(openPR.number) base to \(newBase)") }
        steps.append("Record \(newBase) as the base")

        let run = TaskRun(title: "Change base: \(node.displayName)", steps: steps)
        currentTask = run
        run.work = Task {
            let git = git
            let repo = URL(fileURLWithPath: settings.repoPath)
            var index = 0
            do {
                guard newBase != branch else { throw StoreError("A branch can't be its own base.") }
                if !isLocal {
                    try await run.step(index) { try await git.fetch(branch: newBase, onLine: run.lineSink) }
                    index += 1
                }
                if moveCommits {
                    _ = try await run.step(index, detail: { (carried: Int) in
                        Self.rebaseDetail(moved: true, carried: carried, pushedNote: nil)
                    }) {
                        try await git.rebase(at: node.entry.path, onto: newRef, upstream: oldRef, onLine: run.lineSink)
                    }
                    index += 1
                }
                if let openPR {
                    try await run.step(index) { try await GitHubService.setBase(of: openPR.number, to: newBase, in: repo) }
                    index += 1
                }
                try await run.step(index) { updatePersistent { $0.recordedBases[branch] = newBase } }
                run.finish()
                await refresh()
                await refreshGitHub()
                dismissSoon(run)
            } catch is CancellationError {
                run.finish(failure: "Cancelled.")
                await refresh()
            } catch {
                run.finish(failure: error.localizedDescription)
                await refresh()
            }
        }
    }

    // MARK: Pushing

    /// What pushing the worktree's branch would do, asking the remote.
    func pushPlan(for node: WorktreeNode) async throws -> PushPlan {
        guard let branch = node.entry.branch else { throw StoreError("A detached worktree has no branch to push.") }
        return try await git.pushPlan(for: branch, at: node.entry.path)
    }

    /// Pushes the worktree's branch, creating the remote branch if needed, showing progress in the task panel.
    func push(_ node: WorktreeNode, plan: PushPlan, forceWithLease: Bool) {
        let step = plan.remoteExists
            ? (forceWithLease ? "Force-push (with lease) to \(plan.destination)" : "Push to \(plan.destination)")
            : "Create \(plan.destination) and push"
        let run = TaskRun(title: "Push: \(plan.branch)", steps: [step])
        currentTask = run
        run.work = Task {
            let git = git
            do {
                try await run.step(0, detail: { _ in
                    "\(plan.ahead) \(plan.ahead == 1 ? "commit" : "commits") pushed."
                }) {
                    try await git.push(branch: plan.branch, at: node.entry.path, forceWithLease: forceWithLease, onLine: run.lineSink)
                }
                run.finish()
                await refresh()
                await refreshGitHub()
                dismissSoon(run)
            } catch is CancellationError {
                run.finish(failure: "Cancelled.")
            } catch {
                run.finish(failure: error.localizedDescription)
            }
        }
    }

    // MARK: Pull requests

    /// The worktree for a path, used by windows that only store the path.
    func node(atPath path: String) -> WorktreeNode? {
        nodes.first { $0.id == path }
    }

    /// Loads what the pull request window shows for a branch against `base`.
    func pullRequestDraft(for node: WorktreeNode, base: String) async throws -> PullRequestDraft {
        guard let branch = node.entry.branch else { throw StoreError("A detached worktree can't have a pull request.") }
        let git = git
        let (ref, isLocal) = baseRef(for: base)
        if !isLocal { try await git.fetch(branch: base) }
        let commits = try await git.commits(at: node.entry.path, since: ref)
        let summary = try await git.diffSummary(at: node.entry.path, since: ref)
        let uncommitted = try await git.changedFileCount(at: node.entry.path)
        let push = try await git.pushPlan(for: branch, at: node.entry.path)
        return PullRequestDraft(
            commits: commits.map { PullRequestDraft.Commit(sha: $0.sha, subject: $0.subject) },
            diffSummary: summary,
            uncommittedFiles: uncommitted,
            push: push,
            template: Self.pullRequestTemplate(in: node.url)
        )
    }

    /// Pushes the branch if the remote is missing commits, then opens the pull request and returns its URL.
    ///
    /// Refuses when the branch has diverged from its remote branch, since only a force push fixes that.
    func createPullRequest(
        for node: WorktreeNode,
        base: String,
        title: String,
        body: String,
        isDraft: Bool,
        reviewers: [String],
        onLine: @escaping @Sendable (String) -> Void
    ) async throws -> URL? {
        guard let branch = node.entry.branch else { throw StoreError("A detached worktree can't have a pull request.") }
        let git = git
        let plan = try await git.pushPlan(for: branch, at: node.entry.path)
        if plan.hasDiverged {
            throw StoreError("\(branch) has diverged from \(plan.destination). Push it with force-with-lease from Git › Push… first.")
        }
        if !plan.remoteExists || plan.ahead > 0 {
            onLine(plan.remoteExists ? "Pushing to \(plan.destination)…" : "Creating \(plan.destination)…")
            try await git.push(branch: branch, at: node.entry.path, forceWithLease: false, onLine: onLine)
        }
        onLine("Creating the pull request…")
        let url = try await GitHubService.createPullRequest(
            in: node.url,
            head: branch,
            base: base,
            title: title,
            body: body,
            isDraft: isDraft,
            reviewers: reviewers
        )
        updatePersistent { $0.recordedBases[branch] = base }
        await refreshGitHub()
        return url
    }

    /// The first PR template found in the worktree.
    nonisolated private static func pullRequestTemplate(in worktree: URL) -> String? {
        for path in PullRequestRules.templatePaths {
            if let text = try? String(contentsOf: worktree.appending(path: path), encoding: .utf8) { return text }
        }
        return nil
    }
}

import Foundation

extension WorkspaceStore {
    /// The branch a worktree pulls from: its stacked parent or PR base, else develop. `nil` for detached HEADs and develop itself.
    func pullBase(for node: WorktreeNode) -> String? {
        guard let branch = node.entry.branch, branch != settings.developBranch else { return nil }
        return baseBranch(of: branch) ?? settings.developBranch
    }

    /// The ref to compare or rebase against for a base branch: a stacked parent checked out here as is, anything else (develop included)
    /// as its remote-tracking ref. `isLocal` is `true` for the former, which needs no fetch.
    func baseRef(for base: String) -> (ref: String, isLocal: Bool) {
        let isLocal = base != settings.developBranch && nodes.contains { $0.entry.branch == base }
        return isLocal ? (base, true) : ("\(settings.remote)/\(base)", false)
    }

    /// Fetches the base and rebases the worktree's branch onto it, showing progress in the task panel.
    ///
    /// A stacked parent checked out here is used as is; any other base (develop included) is fetched and its remote ref used.
    func pullLatest(_ node: WorktreeNode) {
        guard let branch = node.entry.branch, let base = pullBase(for: node) else { return }
        let (target, isLocalParent) = baseRef(for: base)
        let steps = isLocalParent ? ["Rebase onto \(target)"] : ["Fetch latest \(base)", "Rebase onto \(target)"]
        let run = TaskRun(title: "Pull latest: \(node.displayName)", steps: steps)
        currentTask = run
        run.work = Task {
            await performPullLatest(run, path: node.entry.path, branch: branch, base: base, target: target, fetch: !isLocalParent)
        }
    }

    /// The body of `pullLatest`.
    private func performPullLatest(_ run: TaskRun, path: String, branch: String, base: String, target: String, fetch: Bool) async {
        let git = git
        do {
            if fetch {
                try await run.step(0) { try await git.fetch(branch: base, onLine: run.lineSink) }
            }
            let wasPushed = try await git.remoteBranchExists(branch)
            let before = try await git.shortHead(at: path)
            let (after, _) = try await run.step(run.steps.count - 1, detail: { (result: (head: String, carried: Int)) in
                Self.rebaseDetail(
                    moved: result.head != before,
                    carried: result.carried,
                    pushedNote: wasPushed ? "\(branch) was already pushed; use Git › Push… with force-with-lease." : nil
                )
            }) {
                let carried = try await git.rebase(at: path, onto: target, onLine: run.lineSink)
                return (try await git.shortHead(at: path), carried)
            }
            run.finish()
            await refresh()
            // Keep the force-push reminder on screen.
            if !(wasPushed && after != before) { dismissSoon(run) }
        } catch is CancellationError {
            run.finish(failure: "Cancelled.")
            await refresh()
        } catch {
            run.finish(failure: error.localizedDescription)
            await refresh()
        }
    }

    /// Fetches the worktree's own branch from the remote and fast-forwards to it. Never rebases, merges, or resets.
    func pullBranch(_ node: WorktreeNode) {
        guard let branch = node.entry.branch else { return }
        let remoteRef = "\(settings.remote)/\(branch)"
        let run = TaskRun(title: "Pull \(remoteRef): \(node.displayName)", steps: ["Fetch \(remoteRef)", "Fast-forward to \(remoteRef)"])
        currentTask = run
        let path = node.entry.path
        run.work = Task {
            let git = git
            do {
                try await run.step(0) { try await git.fetchOwnBranch(branch, onLine: run.lineSink) }
                let before = try await git.shortHead(at: path)
                _ = try await run.step(1, detail: { (after: String) in after == before ? "Already up to date." : nil }) {
                    try await git.fastForwardToRemote(branch: branch, at: path, onLine: run.lineSink)
                    return try await git.shortHead(at: path)
                }
                run.finish()
                await refresh()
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

    /// The finished rebase step's note: whether anything moved, uncommitted files carried across, and a force-push reminder.
    nonisolated static func rebaseDetail(moved: Bool, carried: Int, pushedNote: String?) -> String? {
        var parts: [String] = []
        if !moved { parts.append("Already up to date.") }
        if carried > 0 { parts.append("Re-applied \(carried) uncommitted \(carried == 1 ? "file" : "files").") }
        if moved, let pushedNote { parts.append(pushedNote) }
        return parts.isEmpty ? nil : parts.joined(separator: " ")
    }
}

import Foundation

extension WorkspaceStore {
    /// Minimum time between automatic fetches of `origin/develop`.
    static let autoFetchInterval: TimeInterval = 2 * 60
    /// Minimum time between automatic pulls (fetch + fast-forward) of the develop worktree.
    static let autoPullInterval: TimeInterval = 30 * 60

    /// Background/focus sync: pulls at most every 30 minutes, otherwise just fetches at most every 2 minutes.
    func autoSyncDevelop() async {
        guard settings.isConfigured else { return }
        if develop.state == .syncing { return }
        let now = Date.now
        if lastDevelopPullAttempt.map({ now.timeIntervalSince($0) >= Self.autoPullInterval }) ?? true {
            await syncDevelop()
            return
        }
        guard lastDevelopFetch.map({ now.timeIntervalSince($0) >= Self.autoFetchInterval }) ?? true else { return }
        lastDevelopFetch = now
        // Best effort: failures surface on the next pull, so a blip doesn't overwrite the develop card's state.
        guard (try? await git.fetchDevelop()) != nil else { return }
        await updateBehindCount()
    }

    /// After a fetch-only sync, flips a clean develop card between "Up to date" and "N behind".
    /// Leaves blocked, failed and other states alone, since they say more than the count would.
    private func updateBehindCount() async {
        switch develop.state {
        case .upToDate, .behind: break
        default: return
        }
        guard let count = try? await git.developBehindCount() else { return }
        // A pull may have started while counting; don't overwrite it.
        switch develop.state {
        case .upToDate, .behind: develop.state = count > 0 ? .behind(count) : .upToDate
        default: break
        }
    }

    /// Fetches `origin/develop` and fast-forwards the develop worktree. Never forces anything.
    func syncDevelop() async {
        guard settings.isConfigured else { return }
        if develop.state == .syncing { return }
        guard let node = developNode else {
            if let elsewhere = nodes.first(where: { $0.entry.branch == settings.developBranch }) {
                develop.state = .checkedOutElsewhere(elsewhere.entry.path)
            } else {
                develop.state = .missing
            }
            return
        }
        guard node.entry.branch == settings.developBranch else {
            develop.state = .blocked("It's on \(node.displayName), not \(settings.developBranch).")
            return
        }

        develop.state = .syncing
        lastDevelopPullAttempt = .now
        lastDevelopFetch = .now
        do {
            try await git.fetchDevelop()
        } catch {
            develop.state = .failed("Couldn't fetch: \(error.localizedDescription)")
            return
        }
        develop.state = await fastForwardDevelopIfClean(at: node.entry.path)
        await refresh()
    }

    /// Fast-forwards when the worktree is clean; returns the resulting state.
    private func fastForwardDevelopIfClean(at path: String) async -> DevelopState {
        do {
            let changed = try await git.changedFileCount(at: path)
            guard changed == 0 else {
                return .blocked("\(changed) uncommitted \(changed == 1 ? "file" : "files")")
            }
            try await git.fastForwardDevelop()
            develop.headSHA = try await git.shortHead(at: path)
            develop.lastPulled = .now
            return .upToDate
        } catch {
            return .blocked("Can't fast-forward. \(settings.developBranch) may have local commits.")
        }
    }

    /// Creates `<root>/develop` on the develop branch, then syncs it.
    func createDevelopWorktree() {
        Task {
            do {
                try await git.addDevelopWorktree()
            } catch {
                report(error, doing: "Couldn't create the \(settings.developBranch) worktree")
                return
            }
            await refresh()
            await syncDevelop()
        }
    }
}

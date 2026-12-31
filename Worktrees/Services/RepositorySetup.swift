import Foundation

/// Works out settings for a repository the user picked.
nonisolated enum RepositorySetup {
    /// Settings for the repository containing `folder`, detected from git.
    ///
    /// The remote is `origin` if there is one, the base branch is the remote's default branch,
    /// and worktrees go in a `<repo>-worktrees` folder next to the checkout.
    /// The branch prefix is kept; Xcode settings are cleared so they're detected per worktree.
    static func settings(forRepositoryAt folder: URL, keeping current: AppSettings) async throws -> AppSettings {
        let top = try await Shell.run("git", ["rev-parse", "--show-toplevel"], in: folder).stdout
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let repo = URL(fileURLWithPath: top)

        let remotes = try await Shell.run("git", ["remote"], in: repo).stdout.split(separator: "\n").map(String.init)
        let remote = remotes.contains("origin") ? "origin" : remotes.first ?? "origin"

        var settings = AppSettings()
        settings.repoPath = repo.path
        settings.rootPath = repo.deletingLastPathComponent().appending(path: repo.lastPathComponent + "-worktrees").path
        settings.remote = remote
        settings.developBranch = await baseBranch(in: repo, remote: remote)
        settings.branchPrefix = current.branchPrefix
        return settings
    }

    /// The remote's default branch, else the branch checked out now, else `main`.
    private static func baseBranch(in repo: URL, remote: String) async -> String {
        let prefix = "\(remote)/"
        if let head = try? await Shell.run("git", ["symbolic-ref", "--short", "refs/remotes/\(remote)/HEAD"], in: repo).stdout
            .trimmingCharacters(in: .whitespacesAndNewlines), head.hasPrefix(prefix), head.count > prefix.count {
            return String(head.dropFirst(prefix.count))
        }
        if let current = try? await Shell.run("git", ["branch", "--show-current"], in: repo).stdout
            .trimmingCharacters(in: .whitespacesAndNewlines), !current.isEmpty {
            return current
        }
        return "main"
    }
}

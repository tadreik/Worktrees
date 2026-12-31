import Foundation
import Testing
@testable import Worktrees

/// When removing a worktree may also delete its branch, against a real throwaway repo and remote.
@Suite(.timeLimit(.minutes(1)))
struct BranchCleanupTests {
    /// A bare `origin` and a clone with `develop` pushed and fetched.
    private struct Fixture {
        /// Temporary folder holding both repos.
        let root: URL
        /// The local repo.
        let url: URL
        /// Service under test.
        let git: GitService

        /// Creates the repos.
        static func make() async throws -> Fixture {
            let root = FileManager.default.temporaryDirectory.appending(path: "cleanup-\(UUID().uuidString)")
            let remote = root.appending(path: "remote.git")
            let url = root.appending(path: "local")
            try FileManager.default.createDirectory(at: remote, withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            try await Shell.run("git", ["init", "-q", "--bare", "-b", "develop"], in: remote)
            let fixture = Fixture(root: root, url: url, git: GitService(settings: {
                var settings = AppSettings()
                settings.developBranch = "develop"
                settings.repoPath = url.path
                return settings
            }()))
            try await fixture.run(["init", "-q", "-b", "develop"])
            try await fixture.commit("init")
            try await fixture.run(["remote", "add", "origin", remote.path])
            try await fixture.run(["push", "-q", "origin", "develop"])
            try await fixture.run(["fetch", "-q", "origin"])
            return fixture
        }

        /// Runs git in the local repo.
        func run(_ arguments: [String]) async throws {
            try await Shell.run("git", arguments, in: url)
        }

        /// Commits an empty change on the current branch.
        func commit(_ message: String) async throws {
            try await run(["-c", "user.name=t", "-c", "user.email=t@t", "commit", "-q", "--allow-empty", "-m", message])
        }

        /// Creates `branch` from develop with one commit, then returns to develop.
        func makeBranch(_ branch: String) async throws {
            try await run(["switch", "-q", "-c", branch, "develop"])
            try await commit("work on \(branch)")
            try await run(["switch", "-q", "develop"])
        }
    }

    @Test func mergedWinsOverPushed() {
        #expect(BranchCleanup.classify(isMerged: true, isPushed: true) == .merged)
        #expect(BranchCleanup.classify(isMerged: true, isPushed: false) == .merged)
        #expect(BranchCleanup.classify(isMerged: false, isPushed: true) == .pushed)
        #expect(BranchCleanup.classify(isMerged: false, isPushed: false) == .localOnly)
    }

    @Test func unmergedButPushedBranchIsDeleted() async throws {
        let repo = try await Fixture.make()
        defer { try? FileManager.default.removeItem(at: repo.root) }
        try await repo.makeBranch("me/closed-pr")
        try await repo.run(["push", "-q", "origin", "me/closed-pr"])

        #expect(try await repo.git.branchCleanup("me/closed-pr") == .pushed)
        try await repo.git.deleteBranch("me/closed-pr")
        #expect(try await !repo.git.localBranchExists("me/closed-pr"))
    }

    @Test func commitsNotOnTheRemoteKeepTheBranch() async throws {
        let repo = try await Fixture.make()
        defer { try? FileManager.default.removeItem(at: repo.root) }
        try await repo.makeBranch("me/wip")
        try await repo.run(["push", "-q", "origin", "me/wip"])
        try await repo.run(["switch", "-q", "me/wip"])
        try await repo.commit("not pushed")
        try await repo.run(["switch", "-q", "develop"])

        #expect(try await repo.git.branchCleanup("me/wip") == .localOnly)
        await #expect(throws: ShellError.self) { try await repo.git.deleteBranch("me/wip") }
        #expect(try await repo.git.localBranchExists("me/wip"))
    }

    @Test func staleRemoteTrackingRefDoesNotAllowDeletion() async throws {
        let repo = try await Fixture.make()
        defer { try? FileManager.default.removeItem(at: repo.root) }
        try await repo.makeBranch("me/gone")
        try await repo.run(["push", "-q", "origin", "me/gone"])
        // Delete it on the remote only, leaving the local `origin/me/gone` ref behind.
        try await Shell.run("git", ["branch", "-q", "-D", "me/gone"], in: repo.root.appending(path: "remote.git"))

        #expect(try await repo.git.branchCleanup("me/gone") == .pushed)
        await #expect(throws: ShellError.self) { try await repo.git.deleteBranch("me/gone") }
        #expect(try await repo.git.localBranchExists("me/gone"))
    }

    @Test func mergedBranchIsDeleted() async throws {
        let repo = try await Fixture.make()
        defer { try? FileManager.default.removeItem(at: repo.root) }
        try await repo.makeBranch("me/done")
        try await repo.run(["push", "-q", "origin", "me/done:develop"])
        try await repo.run(["fetch", "-q", "origin"])

        #expect(try await repo.git.branchCleanup("me/done") == .merged)
        try await repo.git.deleteBranch("me/done")
        #expect(try await !repo.git.localBranchExists("me/done"))
    }

    @Test func claudeManagedWorktreesCanBeRemovedButNotMoved() {
        func node(_ path: String, isMain: Bool = false) -> WorktreeNode {
            WorktreeNode(entry: WorktreeEntry(path: path, head: "abc", branch: "b", isMain: isMain), location: .unfiled, status: nil)
        }
        let claude = node("/repo/.claude/worktrees/abc-1")
        #expect(claude.isRemovable)
        #expect(claude.isProtected)

        let main = node("/repo", isMain: true)
        #expect(!main.isRemovable)
    }
}

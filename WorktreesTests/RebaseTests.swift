import Foundation
import Testing
@testable import Worktrees

/// `GitService.rebase` against a real throwaway repository.
@Suite(.timeLimit(.minutes(1)))
struct RebaseTests {
    /// A repo where `main` and `feature` each have a commit on top of a shared one.
    private struct Fixture {
        /// Repo folder, checked out on `feature`.
        let url: URL
        /// Service under test.
        let git: GitService

        /// Creates the repo. `mainEdit` is what `main` writes to `shared.txt`; `feature` writes "feature".
        static func make(mainEdit: (path: String, text: String)) async throws -> Fixture {
            let url = FileManager.default.temporaryDirectory.appending(path: "rebase-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            let fixture = Fixture(url: url, git: { var s = AppSettings(); s.developBranch = "develop"; s.repoPath = url.path; return GitService(settings: s) }())
            try await fixture.run(["init", "-q", "-b", "main"])
            try await fixture.run(["config", "user.name", "t"])
            try await fixture.run(["config", "user.email", "t@t"])
            try fixture.write("base\n", to: "shared.txt")
            try await fixture.commit("init")
            try await fixture.run(["checkout", "-q", "-b", "feature"])
            try fixture.write("feature\n", to: "shared.txt")
            try await fixture.commit("feature")
            try await fixture.run(["checkout", "-q", "main"])
            try fixture.write(mainEdit.text, to: mainEdit.path)
            try await fixture.commit("main")
            try await fixture.run(["checkout", "-q", "feature"])
            return fixture
        }

        /// Runs git in the repo.
        @discardableResult
        func run(_ args: [String]) async throws -> String {
            try await Shell.run("git", args, in: url).stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        /// Stages everything and commits.
        func commit(_ message: String) async throws {
            try await run(["add", "-A"])
            try await run(["commit", "-qm", message])
        }

        /// Writes a file.
        func write(_ text: String, to path: String) throws {
            try text.write(to: url.appending(path: path), atomically: true, encoding: .utf8)
        }

        /// Reads a file.
        func read(_ path: String) throws -> String {
            try String(contentsOf: url.appending(path: path), encoding: .utf8)
        }
    }

    @Test func rebasesOntoBaseAndKeepsUncommittedChanges() async throws {
        let repo = try await Fixture.make(mainEdit: ("other.txt", "main\n"))
        defer { try? FileManager.default.removeItem(at: repo.url) }
        try repo.write("wip\n", to: "scratch.txt")

        try await repo.git.rebase(at: repo.url.path, onto: "main")

        #expect(try await repo.run(["merge-base", "--is-ancestor", "main", "HEAD"]).isEmpty)
        #expect(try repo.read("other.txt") == "main\n")
        #expect(try repo.read("shared.txt") == "feature\n")
        #expect(try repo.read("scratch.txt") == "wip\n")
        #expect(try await !repo.git.isRebaseInProgress(at: repo.url.path))
    }

    @Test func conflictAbortsAndLeavesWorktreeAsItWas() async throws {
        let repo = try await Fixture.make(mainEdit: ("shared.txt", "main\n"))
        defer { try? FileManager.default.removeItem(at: repo.url) }
        try repo.write("wip\n", to: "scratch.txt")
        let head = try await repo.git.shortHead(at: repo.url.path)

        await #expect(throws: ShellError.self) {
            try await repo.git.rebase(at: repo.url.path, onto: "main")
        }

        #expect(try await !repo.git.isRebaseInProgress(at: repo.url.path))
        #expect(try await repo.git.shortHead(at: repo.url.path) == head)
        #expect(try await repo.run(["branch", "--show-current"]) == "feature")
        #expect(try repo.read("shared.txt") == "feature\n")
        #expect(try repo.read("scratch.txt") == "wip\n")
    }

    @Test func carriesStagedAndUntrackedChangesWithoutCommits() async throws {
        let repo = try await Fixture.make(mainEdit: ("other.txt", "main\n"))
        defer { try? FileManager.default.removeItem(at: repo.url) }
        // A branch with no commits of its own, only uncommitted work.
        try await repo.run(["checkout", "-q", "-b", "wip", "main~1"])
        try repo.write("staged\n", to: "staged.txt")
        try await repo.run(["add", "staged.txt"])
        try repo.write("untracked\n", to: "untracked.txt")
        try repo.write("edited\n", to: "shared.txt")

        let carried = try await repo.git.rebase(at: repo.url.path, onto: "main")

        #expect(carried == 3)
        #expect(try await repo.run(["rev-parse", "HEAD"]) == repo.run(["rev-parse", "main"]))
        #expect(try repo.read("other.txt") == "main\n")
        #expect(try repo.read("shared.txt") == "edited\n")
        #expect(try repo.read("untracked.txt") == "untracked\n")
        #expect(try await repo.run(["diff", "--cached", "--name-only"]) == "staged.txt")
        #expect(try await repo.run(["stash", "list"]).isEmpty)
    }

    @Test func conflictingUncommittedChangesStayInTheStash() async throws {
        let repo = try await Fixture.make(mainEdit: ("other.txt", "main\n"))
        defer { try? FileManager.default.removeItem(at: repo.url) }
        try repo.write("mine\n", to: "other.txt")

        await #expect(throws: ShellError.self) {
            try await repo.git.rebase(at: repo.url.path, onto: "main")
        }

        // The commits moved, and the uncommitted file is still saved.
        #expect(try await repo.run(["merge-base", "--is-ancestor", "main", "HEAD"]).isEmpty)
        #expect(try await !repo.run(["stash", "list"]).isEmpty)
        #expect(try await !repo.git.isRebaseInProgress(at: repo.url.path))
    }

    @Test func upstreamMovesOnlyCommitsAfterIt() async throws {
        let repo = try await Fixture.make(mainEdit: ("other.txt", "main\n"))
        defer { try? FileManager.default.removeItem(at: repo.url) }
        try await repo.run(["checkout", "-q", "-b", "child"])
        try repo.write("child\n", to: "child.txt")
        try await repo.commit("child")

        try await repo.git.rebase(at: repo.url.path, onto: "main", upstream: "feature")

        #expect(try await repo.run(["log", "--format=%s", "main..HEAD"]) == "child")
        #expect(try repo.read("shared.txt") == "base\n")
    }

    @Test func pushCreatesAndTracksTheRemoteBranch() async throws {
        let repo = try await Fixture.make(mainEdit: ("other.txt", "main\n"))
        let remote = FileManager.default.temporaryDirectory.appending(path: "remote-\(UUID().uuidString).git")
        defer {
            try? FileManager.default.removeItem(at: repo.url)
            try? FileManager.default.removeItem(at: remote)
        }
        try await Shell.run("git", ["init", "-q", "--bare", remote.path])
        try await repo.run(["remote", "add", "origin", remote.path])

        let before = try await repo.git.pushPlan(for: "feature", at: repo.url.path)
        #expect(!before.remoteExists)
        #expect(before.ahead == 2)

        try await repo.git.push(branch: "feature", at: repo.url.path, forceWithLease: false)

        let after = try await repo.git.pushPlan(for: "feature", at: repo.url.path)
        #expect(after.isUpToDate)
        #expect(try await repo.run(["rev-parse", "--abbrev-ref", "@{upstream}"]) == "origin/feature")
    }

    @Test func rebasedBranchHasDivergedFromItsRemote() async throws {
        let repo = try await Fixture.make(mainEdit: ("other.txt", "main\n"))
        let remote = FileManager.default.temporaryDirectory.appending(path: "remote-\(UUID().uuidString).git")
        defer {
            try? FileManager.default.removeItem(at: repo.url)
            try? FileManager.default.removeItem(at: remote)
        }
        try await Shell.run("git", ["init", "-q", "--bare", remote.path])
        try await repo.run(["remote", "add", "origin", remote.path])
        try await repo.git.push(branch: "feature", at: repo.url.path, forceWithLease: false)
        try await repo.git.rebase(at: repo.url.path, onto: "main")

        let plan = try await repo.git.pushPlan(for: "feature", at: repo.url.path)
        #expect(plan.hasDiverged)

        try await repo.git.push(branch: "feature", at: repo.url.path, forceWithLease: true)
        #expect(try await repo.git.pushPlan(for: "feature", at: repo.url.path).isUpToDate)
    }

    @Test func refusesWhenARebaseIsAlreadyStopped() async throws {
        let repo = try await Fixture.make(mainEdit: ("shared.txt", "main\n"))
        defer { try? FileManager.default.removeItem(at: repo.url) }
        _ = try await Shell.runAllowingFailure("git", ["rebase", "main"], in: repo.url)
        #expect(try await repo.git.isRebaseInProgress(at: repo.url.path))

        await #expect(throws: ShellError.self) {
            try await repo.git.rebase(at: repo.url.path, onto: "main")
        }

        // The user's stopped rebase is left alone.
        #expect(try await repo.git.isRebaseInProgress(at: repo.url.path))
    }
}

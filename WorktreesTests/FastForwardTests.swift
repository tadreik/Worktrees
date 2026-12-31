import Foundation
import Testing
@testable import Worktrees

/// `GitService.fetchOwnBranch` and `fastForwardToRemote` against a real bare remote and two clones.
@Suite(.timeLimit(.minutes(1)))
struct FastForwardTests {
    /// A bare remote with `feature` pushed, a local clone under test, and a second clone that pushes new commits.
    private struct Fixture {
        /// Temporary folder holding everything.
        let root: URL
        /// The clone under test, checked out on `feature`.
        let local: URL
        /// Another clone, checked out on `feature`, standing in for a teammate or CI.
        let other: URL
        /// Service under test, pointed at `local`.
        let git: GitService

        static func make() async throws -> Fixture {
            let root = FileManager.default.temporaryDirectory.appending(path: "ff-\(UUID().uuidString)")
            let remote = root.appending(path: "remote.git")
            let local = root.appending(path: "local")
            let other = root.appending(path: "other")
            try FileManager.default.createDirectory(at: local, withIntermediateDirectories: true)
            var settings = AppSettings()
            settings.developBranch = "develop"
            settings.repoPath = local.path
            let fixture = Fixture(root: root, local: local, other: other, git: GitService(settings: settings))

            try await Shell.run("git", ["init", "-q", "--bare", "-b", "main", remote.path])
            try await fixture.run(["init", "-q", "-b", "main"], in: local)
            try await fixture.configure(local)
            try fixture.write("base\n", to: "shared.txt", in: local)
            try await fixture.commit("init", in: local)
            try await fixture.run(["checkout", "-q", "-b", "feature"], in: local)
            try await fixture.run(["remote", "add", "origin", remote.path], in: local)
            try await fixture.run(["push", "-q", "-u", "origin", "feature"], in: local)

            try await Shell.run("git", ["clone", "-q", "-b", "feature", remote.path, other.path])
            try await fixture.configure(other)
            return fixture
        }

        /// Sets a committer identity.
        func configure(_ repo: URL) async throws {
            try await run(["config", "user.name", "t"], in: repo)
            try await run(["config", "user.email", "t@t"], in: repo)
        }

        /// Runs git in `repo`.
        @discardableResult
        func run(_ args: [String], in repo: URL) async throws -> String {
            try await Shell.run("git", args, in: repo).stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        /// Stages everything and commits.
        func commit(_ message: String, in repo: URL) async throws {
            try await run(["add", "-A"], in: repo)
            try await run(["commit", "-qm", message], in: repo)
        }

        /// Writes a file.
        func write(_ text: String, to path: String, in repo: URL) throws {
            try text.write(to: repo.appending(path: path), atomically: true, encoding: .utf8)
        }

        /// Reads a file in the local clone.
        func read(_ path: String) throws -> String {
            try String(contentsOf: local.appending(path: path), encoding: .utf8)
        }

        /// Commits `text` to `path` in the other clone and pushes it.
        func pushFromOther(_ text: String, to path: String) async throws {
            try write(text, to: path, in: other)
            try await commit("other: \(path)", in: other)
            try await run(["push", "-q", "origin", "feature"], in: other)
        }

        /// Fetches then fast-forwards the local clone, as the menu item does.
        func pull() async throws {
            try await git.fetchOwnBranch("feature")
            try await git.fastForwardToRemote(branch: "feature", at: local.path)
        }

        /// Local HEAD's full SHA.
        func head() async throws -> String {
            try await run(["rev-parse", "HEAD"], in: local)
        }
    }

    @Test func fastForwardsToRemoteAndKeepsUncommittedChanges() async throws {
        let repo = try await Fixture.make()
        defer { try? FileManager.default.removeItem(at: repo.root) }
        try await repo.pushFromOther("remote\n", to: "remote.txt")
        try repo.write("wip\n", to: "scratch.txt", in: repo.local)
        try repo.write("edited\n", to: "shared.txt", in: repo.local)

        try await repo.pull()

        #expect(try await repo.head() == repo.run(["rev-parse", "HEAD"], in: repo.other))
        #expect(try repo.read("remote.txt") == "remote\n")
        #expect(try repo.read("scratch.txt") == "wip\n")
        #expect(try repo.read("shared.txt") == "edited\n")
        // No merge commit was made.
        #expect(try await repo.run(["rev-list", "--merges", "--count", "HEAD"], in: repo.local) == "0")
    }

    @Test func upToDateBranchIsLeftAlone() async throws {
        let repo = try await Fixture.make()
        defer { try? FileManager.default.removeItem(at: repo.root) }
        let before = try await repo.head()

        try await repo.pull()

        #expect(try await repo.head() == before)
    }

    @Test func branchAheadOfRemoteIsLeftAlone() async throws {
        let repo = try await Fixture.make()
        defer { try? FileManager.default.removeItem(at: repo.root) }
        try repo.write("local\n", to: "local.txt", in: repo.local)
        try await repo.commit("local", in: repo.local)
        let before = try await repo.head()

        try await repo.pull()

        #expect(try await repo.head() == before)
    }

    @Test func divergedBranchThrowsAndIsLeftAlone() async throws {
        let repo = try await Fixture.make()
        defer { try? FileManager.default.removeItem(at: repo.root) }
        try await repo.pushFromOther("remote\n", to: "remote.txt")
        try repo.write("local\n", to: "local.txt", in: repo.local)
        try await repo.commit("local", in: repo.local)
        let before = try await repo.head()

        let error = await #expect(throws: ShellError.self) { try await repo.pull() }

        #expect(error?.output.contains("can't be fast-forwarded") == true)
        #expect(try await repo.head() == before)
        #expect(!FileManager.default.fileExists(atPath: repo.local.appending(path: "remote.txt").path))
    }

    @Test func conflictingUncommittedChangeThrowsAndIsKept() async throws {
        let repo = try await Fixture.make()
        defer { try? FileManager.default.removeItem(at: repo.root) }
        try await repo.pushFromOther("remote\n", to: "shared.txt")
        try repo.write("mine\n", to: "shared.txt", in: repo.local)
        let before = try await repo.head()

        await #expect(throws: ShellError.self) { try await repo.pull() }

        #expect(try await repo.head() == before)
        #expect(try repo.read("shared.txt") == "mine\n")
    }

    @Test func missingRemoteBranchThrowsReadableError() async throws {
        let repo = try await Fixture.make()
        defer { try? FileManager.default.removeItem(at: repo.root) }
        try await repo.run(["checkout", "-q", "-b", "unpushed"], in: repo.local)

        let error = await #expect(throws: ShellError.self) { try await repo.git.fetchOwnBranch("unpushed") }

        #expect(error?.output == "origin has no branch named unpushed. Push it first.")
    }
}

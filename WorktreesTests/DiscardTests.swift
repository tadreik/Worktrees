import Foundation
import Testing
@testable import Worktrees

/// `GitService.discardChanges` against a real throwaway repository.
@Suite(.timeLimit(.minutes(1)))
struct DiscardTests {
    /// A temporary repo with one commit, a `.gitignore`, and a git service pointed at it.
    private struct Fixture {
        /// Repo folder.
        let url: URL
        /// Service under test.
        let git: GitService

        /// Creates the repo.
        static func make() async throws -> Fixture {
            let url = FileManager.default.temporaryDirectory.appending(path: "discard-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            try "a\n".write(to: url.appending(path: "tracked.txt"), atomically: true, encoding: .utf8)
            try "build/\n".write(to: url.appending(path: ".gitignore"), atomically: true, encoding: .utf8)
            for args in [["init", "-q", "-b", "main"], ["add", "."],
                         ["-c", "user.name=t", "-c", "user.email=t@t", "commit", "-q", "-m", "init"]] {
                try await Shell.run("git", args, in: url)
            }
            var settings = AppSettings()
            settings.developBranch = "develop"
            settings.repoPath = url.path
            return Fixture(url: url, git: GitService(settings: settings))
        }

        /// Writes a file, creating folders as needed.
        func write(_ text: String, to path: String) throws {
            let file = url.appending(path: path)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try text.write(to: file, atomically: true, encoding: .utf8)
        }

        /// `true` if the path exists.
        func exists(_ path: String) -> Bool {
            FileManager.default.fileExists(atPath: url.appending(path: path).path)
        }
    }

    @Test func revertsEditsAndStagedChangesAndDeletesUntrackedFiles() async throws {
        let repo = try await Fixture.make()
        defer { try? FileManager.default.removeItem(at: repo.url) }
        try repo.write("changed\n", to: "tracked.txt")
        try repo.write("new\n", to: "staged.txt")
        try await Shell.run("git", ["add", "staged.txt"], in: repo.url)
        try repo.write("scratch\n", to: "untracked/deep/file.txt")

        let before = try await repo.git.detailedStatus(at: repo.url.path)
        #expect(GitOutputParser.changedPaths(before).count == 3)

        try await repo.git.discardChanges(at: repo.url.path)

        #expect(try await repo.git.detailedStatus(at: repo.url.path).isEmpty)
        #expect(try String(contentsOf: repo.url.appending(path: "tracked.txt"), encoding: .utf8) == "a\n")
        #expect(!repo.exists("staged.txt"))
        #expect(!repo.exists("untracked"))
    }

    @Test func keepsIgnoredFilesAndCommits() async throws {
        let repo = try await Fixture.make()
        defer { try? FileManager.default.removeItem(at: repo.url) }
        try repo.write("second\n", to: "tracked.txt")
        try await Shell.run("git", ["-c", "user.name=t", "-c", "user.email=t@t", "commit", "-qam", "second"], in: repo.url)
        let head = try await repo.git.shortHead(at: repo.url.path)
        try repo.write("cache\n", to: "build/output.o")
        try repo.write("dirty\n", to: "tracked.txt")

        try await repo.git.discardChanges(at: repo.url.path)

        #expect(try await repo.git.shortHead(at: repo.url.path) == head)
        #expect(try String(contentsOf: repo.url.appending(path: "tracked.txt"), encoding: .utf8) == "second\n")
        #expect(repo.exists("build/output.o"))
    }
}

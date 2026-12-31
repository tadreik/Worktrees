import Foundation
import Testing
@testable import Worktrees

/// Parsing git and gh output.
struct ParserTests {
    /// Real-shaped `git worktree list --porcelain` output: main, live, detached, stale.
    private let porcelain = """
    worktree /Users/me/Developer/repo
    HEAD 88efb9b70718fca369d10a967953401eb2262f45
    branch refs/heads/me/newrdc-balance-display-settings

    worktree /Users/me/Developer/repo-worktrees/projects/Sign in/me-login-form
    HEAD 184d576dd88aaaaaaaaaaaaaaaaaaaaaaaaaaaaa
    branch refs/heads/me/login-form

    worktree /Users/me/Developer/repo-pr/.claude/worktrees/pr-123
    HEAD ad0e22764fdaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
    detached

    worktree /Users/me/Developer/repo-search-index
    HEAD 32242a74e5faaaaaaaaaaaaaaaaaaaaaaaaaaaaa
    branch refs/heads/me/search-index
    prunable gitdir file points to non-existent location

    """

    @Test func parsesEveryWorktreeAndMarksTheFirstAsMain() {
        let entries = WorktreeListParser.parse(porcelain)
        #expect(entries.count == 4)
        #expect(entries[0].isMain)
        #expect(entries.dropFirst().allSatisfy { !$0.isMain })
    }

    @Test func stripsRefsHeadsAndKeepsSpacesInPaths() {
        let entries = WorktreeListParser.parse(porcelain)
        #expect(entries[1].branch == "me/login-form")
        #expect(entries[1].path.hasSuffix("projects/Sign in/me-login-form"))
    }

    @Test func detachedWorktreesHaveNoBranch() {
        let entry = WorktreeListParser.parse(porcelain)[2]
        #expect(entry.branch == nil)
        #expect(!entry.isStale)
    }

    @Test func prunableWorktreesAreStale() {
        let entry = WorktreeListParser.parse(porcelain)[3]
        #expect(entry.isStale)
        #expect(entry.prunableReason == "gitdir file points to non-existent location")
    }

    @Test func handlesOutputWithoutTrailingBlankLine() {
        let entries = WorktreeListParser.parse("worktree /a\nHEAD 1\nbranch refs/heads/x")
        #expect(entries.count == 1)
        #expect(entries[0].branch == "x")
    }

    @Test func countsChangedFiles() {
        #expect(GitOutputParser.changedFileCount(" M a.swift\n?? b.swift\n") == 2)
        #expect(GitOutputParser.changedFileCount("") == 0)
    }

    @Test func listsChangedPathsIncludingRenames() {
        let porcelain = " M Sources/A.swift\n?? notes/todo.txt\nR  Old.swift -> New.swift\n"
        #expect(GitOutputParser.changedPaths(porcelain) == ["Sources/A.swift", "notes/todo.txt", "Old.swift -> New.swift"])
        #expect(GitOutputParser.changedPaths("").isEmpty)
    }

    @Test func parsesLeftRightCounts() throws {
        let counts = try #require(GitOutputParser.leftRightCounts("31\t4\n"))
        #expect(counts.left == 31)
        #expect(counts.right == 4)
        #expect(GitOutputParser.leftRightCounts("garbage") == nil)
    }
}

/// Rolling up gh PR data.
struct PullRequestParserTests {
    /// Builds a gh-style JSON array.
    private func json(_ prs: [String]) -> Data {
        Data("[\(prs.joined(separator: ","))]".utf8)
    }

    /// One PR record.
    private func pr(_ number: Int, branch: String = "feature", state: String = "OPEN", checks: String = "[]") -> String {
        """
        {"number":\(number),"title":"T","url":"https://github.com/o/r/pull/\(number)","headRefName":"\(branch)",
         "baseRefName":"develop","state":"\(state)","isDraft":false,"reviewDecision":"","statusCheckRollup":\(checks)}
        """
    }

    @Test func anyFailingCheckMeansFailing() throws {
        let checks = #"[{"__typename":"CheckRun","status":"COMPLETED","conclusion":"SUCCESS"},{"__typename":"StatusContext","state":"FAILURE"}]"#
        let result = try PullRequestParser.parse(json([pr(1, checks: checks)]))
        #expect(result["feature"]?.ci == .failing)
    }

    @Test func incompleteChecksMeanPending() throws {
        let checks = #"[{"__typename":"CheckRun","status":"IN_PROGRESS","conclusion":""}]"#
        #expect(try PullRequestParser.parse(json([pr(1, checks: checks)]))["feature"]?.ci == .pending)
    }

    @Test func allSuccessfulChecksMeanPassing() throws {
        let checks = #"[{"__typename":"CheckRun","status":"COMPLETED","conclusion":"SUCCESS"},{"__typename":"StatusContext","state":"SUCCESS"}]"#
        #expect(try PullRequestParser.parse(json([pr(1, checks: checks)]))["feature"]?.ci == .passing)
    }

    @Test func noChecksMeansNone() throws {
        #expect(try PullRequestParser.parse(json([pr(1)]))["feature"]?.ci == PullRequestInfo.CI.none)
    }

    @Test func openPRWinsOverNewerClosedPRForSameBranch() throws {
        let result = try PullRequestParser.parse(json([pr(5, state: "OPEN"), pr(9, state: "CLOSED")]))
        #expect(result["feature"]?.number == 5)
    }

    @Test func emptyReviewDecisionBecomesNil() throws {
        #expect(try PullRequestParser.parse(json([pr(1)]))["feature"]?.reviewDecision == nil)
    }

    @Test func combinesBatchesPreferringTheOpenPR() throws {
        let closed = json([pr(9, state: "MERGED")])
        let open = json([pr(5, state: "OPEN")])
        #expect(try PullRequestParser.parse(batches: [closed, open])["feature"]?.number == 5)
        #expect(try PullRequestParser.parse(batches: [open, closed])["feature"]?.number == 5)
    }

    @Test func recognizesGitHubServerErrors() {
        let badGateway = ShellError(command: "gh", status: 1, output: "HTTP 502: 502 Bad Gateway (https://api.github.com/graphql)")
        let notFound = ShellError(command: "gh", status: 1, output: "HTTP 404: Not Found")
        #expect(GitHubService.isServerError(badGateway))
        #expect(!GitHubService.isServerError(notFound))
        #expect(!GitHubService.isServerError(CancellationError()))
    }
}

/// Parsing `git for-each-ref` branch lists.
struct BranchListParserTests {
    @Test func branchListMergesLocalAndRemoteInFirstSeenOrder() {
        let output = """
        refs/heads/me/login-form
        refs/remotes/origin/HEAD
        refs/remotes/origin/someone/feature
        refs/remotes/origin/me/login-form
        refs/remotes/upstream/other
        refs/heads/develop
        """
        let choices = BranchListParser.parse(output, remote: "origin")
        #expect(choices.map(\.name) == ["me/login-form", "someone/feature", "develop"])
        #expect(choices[0].isLocal && choices[0].isRemote)
        #expect(!choices[1].isLocal && choices[1].isRemote)
        #expect(choices[2].isLocal && !choices[2].isRemote)
    }
}

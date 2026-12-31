import CoreGraphics
import Foundation
import Testing
@testable import Worktrees

/// A card taller than the default, such as a note node.
private let tallCardSize = CGSize(width: 280, height: 100)

/// Mapping worktree paths to projects.
struct LocatorTests {
    /// Settings rooted at a fixed folder.
    private var settings: AppSettings {
        var settings = AppSettings()
        settings.developBranch = "develop"
        settings.rootPath = "/Users/me/Developer/repo-worktrees"
        return settings
    }

    @Test func developFolderIsDevelop() {
        #expect(WorktreeLocator.location(of: "/Users/me/Developer/repo-worktrees/develop", settings: settings) == .develop)
    }

    @Test func worktreeInsideProjectFolderBelongsToIt() {
        let path = "/Users/me/Developer/repo-worktrees/projects/Sign in/me-login-form"
        #expect(WorktreeLocator.location(of: path, settings: settings) == .project("Sign in"))
    }

    @Test func projectFolderItselfIsNotAWorktreeOfIt() {
        let path = "/Users/me/Developer/repo-worktrees/projects/Sign in"
        #expect(WorktreeLocator.location(of: path, settings: settings) == .unfiled)
    }

    @Test func pathsOutsideTheRootAreUnfiled() {
        #expect(WorktreeLocator.location(of: "/Users/me/Developer/other-checkout", settings: settings) == .unfiled)
        // A sibling folder that merely shares the prefix must not match.
        #expect(WorktreeLocator.location(of: "/Users/me/Developer/repo-worktrees/projects-old/A/b", settings: settings) == .unfiled)
    }

    @Test func folderNamesReplaceSlashes() {
        #expect(WorktreeLocator.folderName(forBranch: "me/abc-123") == "me-abc-123")
    }
}

/// Validating names.
struct NameRuleTests {
    @Test(arguments: ["Sign in", "Web_2", "v1.2"])
    func acceptsSafeProjectNames(_ name: String) {
        #expect(NameRules.projectNameProblem(name) == nil)
    }

    @Test(arguments: ["", "  ", ".hidden", "a/b", "bad:name"])
    func rejectsUnsafeProjectNames(_ name: String) {
        #expect(NameRules.projectNameProblem(name) != nil)
    }

    @Test(arguments: ["", "has space", "-flag", "me/"])
    func rejectsObviouslyBadBranchNames(_ name: String) {
        #expect(NameRules.branchNameProblem(name) != nil)
    }
}

/// Deciding stack parents within a project.
struct StackResolverTests {
    /// Builds members from branch names; ids are "id-<branch>".
    private func members(_ branches: [String]) -> [StackResolver.Member] {
        branches.map { StackResolver.Member(id: "id-\($0)", branch: $0) }
    }

    @Test func branchBasedOnDevelopAttachesToRoot() {
        let parents = StackResolver.parents(of: members(["a"]), base: { _ in "develop" })
        #expect(parents["id-a"] == .some(nil))
    }

    @Test func branchStackedOnSameProjectMemberChainsOffIt() {
        let bases = ["b": "a", "a": "develop"]
        let parents = StackResolver.parents(of: members(["a", "b"]), base: { bases[$0] })
        #expect(parents["id-b"] == "id-a")
        #expect(parents["id-a"] == .some(nil))
    }

    @Test func parentInAnotherProjectFallsBackToRoot() {
        let parents = StackResolver.parents(of: members(["b"]), base: { _ in "a-elsewhere" })
        #expect(parents["id-b"] == .some(nil))
    }

    @Test func cyclesFallBackToRoot() {
        let bases = ["a": "b", "b": "a"]
        let parents = StackResolver.parents(of: members(["a", "b"]), base: { bases[$0] })
        #expect(parents["id-a"] == .some(nil))
        #expect(parents["id-b"] == .some(nil))
    }
}

/// Island layout.
struct TreeLayoutTests {
    @Test func stackedChildSitsOneColumnRightOnSameRow() throws {
        let island = TreeLayout.Island(key: "project:A", roots: ["a"], children: ["a": ["b"]])
        let result = TreeLayout.layout([island])
        let a = try #require(result.frames["a"])
        let b = try #require(result.frames["b"])
        #expect(b.minY == a.minY)
        #expect(b.minX == a.maxX + TreeLayout.columnGap)
    }

    @Test func siblingsGetSeparateRows() throws {
        let island = TreeLayout.Island(key: "project:A", roots: ["a", "b"], children: [:])
        let result = TreeLayout.layout([island])
        let a = try #require(result.frames["a"])
        let b = try #require(result.frames["b"])
        #expect(b.minY - a.minY == TreeLayout.rowHeight)
    }

    @Test func cardWithNoteGetsTallerRowWithoutOverlap() throws {
        let island = TreeLayout.Island(
            key: "project:A", roots: ["a", "b"], children: [:], sizes: ["a": tallCardSize]
        )
        let result = TreeLayout.layout([island])
        let a = try #require(result.frames["a"])
        let b = try #require(result.frames["b"])
        #expect(a.height == tallCardSize.height)
        #expect(b.minY == a.maxY + TreeLayout.rowGap)
    }

    @Test func tallParentPushesItsNextSiblingDown() throws {
        let island = TreeLayout.Island(
            key: "project:A", roots: ["a", "c"], children: ["a": ["b"]], sizes: ["a": tallCardSize]
        )
        let result = TreeLayout.layout([island])
        let a = try #require(result.frames["a"])
        let c = try #require(result.frames["c"])
        #expect(c.minY >= a.maxY + TreeLayout.rowGap)
    }

    @Test func islandsDoNotOverlap() throws {
        let first = TreeLayout.Island(key: "project:A", roots: ["a", "b", "c"], children: [:])
        let second = TreeLayout.Island(key: "project:B", roots: ["d"], children: [:])
        let result = TreeLayout.layout([first, second])
        let top = try #require(result.islands["project:A"])
        let bottom = try #require(result.islands["project:B"])
        #expect(bottom.minY >= top.maxY)
        #expect(!top.intersects(bottom))
    }

    @Test func emptyProjectStillGetsAnIsland() {
        let result = TreeLayout.layout([TreeLayout.Island(key: "project:Empty", roots: [], children: [:])])
        #expect(result.frames["project:Empty"] != nil)
        #expect(result.islands["project:Empty"] != nil)
    }

    @Test func outlineFollowsDraggedCard() throws {
        let island = TreeLayout.Island(key: "project:A", roots: ["a", "b"], children: [:])
        let result = TreeLayout.layout([island], offsets: ["b": CGSize(width: 400, height: 300)])
        let outline = try #require(result.islands["project:A"])
        for key in ["project:A", "a", "b"] {
            #expect(outline.contains(try #require(result.frames[key])))
        }
    }

    @Test func draggedCardPushesOtherIslandsAway() throws {
        let islands = [
            TreeLayout.Island(key: "project:A", roots: ["a"], children: [:]),
            TreeLayout.Island(key: "project:B", roots: ["b"], children: [:]),
            TreeLayout.Island(key: "project:C", roots: ["c"], children: [:]),
        ]
        let result = TreeLayout.layout(islands, offsets: ["a": CGSize(width: 300, height: 500)])
        let outlines = try islands.map { try #require(result.islands[$0.key]) }
        for (i, first) in outlines.enumerated() {
            for second in outlines[(i + 1)...] {
                #expect(!first.intersects(second))
            }
        }
    }

    @Test func attachmentMovesWithItsOwner() throws {
        let island = TreeLayout.Island(
            key: "project:A", roots: ["a"], children: ["a": ["note:a"]], owners: ["note:a": "a"]
        )
        let before = TreeLayout.layout([island])
        let after = TreeLayout.layout([island], offsets: ["a": CGSize(width: 50, height: 70)])
        let note = try #require(before.frames["note:a"])
        let moved = try #require(after.frames["note:a"])
        let owner = try #require(before.frames["a"])
        let movedOwner = try #require(after.frames["a"])
        #expect(moved.minX - note.minX == movedOwner.minX - owner.minX)
        #expect(moved.minY - note.minY == movedOwner.minY - owner.minY)
    }

    @Test func tallProjectNodeKeepsItsSize() throws {
        let size = CGSize(width: TreeLayout.projectSize.width, height: 120)
        let island = TreeLayout.Island(key: "project:A", roots: ["a"], children: [:], projectSize: size)
        let frame = try #require(TreeLayout.layout([island]).frames["project:A"])
        #expect(frame.size == size)
    }
}

/// Note files edited in TextEdit.
struct NoteFilesTests {
    @Test func branchNamesRoundTripThroughFileNames() {
        for branch in ["me/login-form", "plain", "a/b/c"] {
            let url = NoteFiles.url(for: .branch(branch))
            #expect(!url.lastPathComponent.contains("/"))
            #expect(NoteFiles.owner(for: url) == .branch(branch))
        }
    }

    @Test func projectNamesRoundTripWithoutCollidingWithBranches() {
        for project in ["Payments", "Dark Mode", "a/b"] {
            let url = NoteFiles.url(for: .project(project))
            #expect(!url.lastPathComponent.contains("/"))
            #expect(NoteFiles.owner(for: url) == .project(project))
        }
        #expect(NoteFiles.url(for: .project("x")) != NoteFiles.url(for: .branch("x")))
    }

    @Test func nonTextFilesAreIgnored() {
        #expect(NoteFiles.owner(for: NoteFiles.directory.appending(path: ".DS_Store")) == nil)
    }
}

/// Saved state survives schema changes.
struct PersistentStateTests {
    @Test func missingKeysDecodeToDefaults() throws {
        let data = Data(#"{"notes":{"me/a":"hello"}}"#.utf8)
        let state = try JSONDecoder().decode(PersistentState.self, from: data)
        #expect(state.notes["me/a"] == "hello")
        #expect(state.settings == AppSettings())
        #expect(state.hiddenBranches.isEmpty)
    }
}

/// Pull request defaults.
struct PullRequestRuleTests {
    @Test func singleCommitSubjectIsTheTitle() {
        #expect(PullRequestRules.defaultTitle(branch: "me/abc-1-x", commitSubjects: ["Fix the login button"]) == "Fix the login button")
    }

    @Test func branchWithTicketBecomesTicketAndWords() {
        let title = PullRequestRules.defaultTitle(branch: "me/abc-12345-fix-login_flow", commitSubjects: ["a", "b"])
        #expect(title == "ABC-12345 Fix login flow")
    }

    @Test func branchWithoutTicketIsCapitalizedWords() {
        #expect(PullRequestRules.defaultTitle(branch: "me/sign-in", commitSubjects: []) == "Sign in")
    }

    @Test func bodyListsCommitsOldestFirst() {
        #expect(PullRequestRules.defaultBody(commitSubjects: ["newer", "older"]) == "- older\n- newer")
    }

    @Test func reviewersAcceptCommasSpacesAndAtSigns() {
        #expect(PullRequestRules.reviewers(from: "@alice, bob  org/team") == ["alice", "bob", "org/team"])
    }
}

/// Parsing typed link addresses.
struct LinkRuleTests {
    @Test func addsHTTPSWhenSchemeIsMissing() {
        #expect(LinkItem.url(from: " github.com/org/repo ")?.absoluteString == "https://github.com/org/repo")
    }

    @Test func keepsHTTPAndHTTPS() {
        #expect(LinkItem.url(from: "http://example.com")?.absoluteString == "http://example.com")
        #expect(LinkItem.url(from: "https://example.com/a?b=1")?.absoluteString == "https://example.com/a?b=1")
    }

    @Test(arguments: ["", "   ", "not a url", "file:///etc/hosts", "javascript:alert(1)"])
    func rejectsNonWebInput(input: String) {
        #expect(LinkItem.url(from: input) == nil)
    }

    @Test func displayTitleFallsBackToHost() throws {
        let url = try #require(URL(string: "https://jira.example.com/browse/X-1"))
        #expect(LinkItem(title: "  ", url: url).displayTitle == "jira.example.com")
        #expect(LinkItem(title: "Ticket", url: url).displayTitle == "Ticket")
    }
}

/// Flagging stacked branches whose parent is finished.
struct StaleStackRuleTests {
    /// A PR for `head` in `state`.
    private func pr(_ head: String, _ state: PullRequestInfo.State, number: Int = 7) -> PullRequestInfo {
        PullRequestInfo(
            number: number, title: head, url: nil, headRefName: head, baseRefName: "develop",
            state: state, isDraft: false, reviewDecision: nil, ci: .none
        )
    }

    /// Runs the rule for `child` stacked on `parent`.
    private func check(ownPR: PullRequestInfo? = nil, base: String? = "parent", parentPR: PullRequestInfo?) -> StaleStack? {
        StaleStackRule.check(branch: "child", ownPR: ownPR, base: base, parentPR: parentPR, developBranch: "develop")
    }

    @Test func mergedParentIsStale() {
        #expect(check(parentPR: pr("parent", .merged, number: 42)) == .parentMerged(parent: "parent", number: 42))
    }

    @Test func closedParentIsStale() {
        #expect(check(parentPR: pr("parent", .closed)) == .parentClosed(parent: "parent", number: 7))
    }

    @Test func openParentIsFine() {
        #expect(check(parentPR: pr("parent", .open)) == nil)
    }

    @Test func parentWithoutPRIsFine() {
        #expect(check(parentPR: nil) == nil)
    }

    @Test func branchOnDevelopIsNeverStale() {
        #expect(check(base: "develop", parentPR: pr("develop", .merged)) == nil)
    }

    @Test func unknownBaseIsFine() {
        #expect(check(base: nil, parentPR: nil) == nil)
    }

    @Test func finishedChildIsNotFlagged() {
        #expect(check(ownPR: pr("child", .merged), parentPR: pr("parent", .merged)) == nil)
        #expect(check(ownPR: pr("child", .closed), parentPR: pr("parent", .merged)) == nil)
    }

    @Test func openChildWithMergedParentIsStale() {
        #expect(check(ownPR: pr("child", .open), parentPR: pr("parent", .merged)) != nil)
    }
}

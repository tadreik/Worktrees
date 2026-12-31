import Foundation
import Testing
@testable import Worktrees

/// `DerivedDataService.orphan(_:belongsTo:)`: which DerivedData folders a removed worktree left behind.
struct DerivedDataOrphanTests {
    /// A worktree path that doesn't exist on disk, so workspaces inside it count as gone.
    private let worktree = FileManager.default.temporaryDirectory
        .appending(path: "gone-\(UUID().uuidString)/feature").path

    private func folder(_ workspacePath: String?) -> DerivedDataFolder {
        DerivedDataFolder(url: URL(fileURLWithPath: "/dd/App-abc"), workspacePath: workspacePath, size: 0)
    }

    @Test func matchesWorkspaceInsideRemovedWorktree() {
        #expect(DerivedDataService.orphan(folder(worktree + "/App.xcworkspace"), belongsTo: worktree))
        #expect(DerivedDataService.orphan(folder(worktree + "/Sub/Pkg"), belongsTo: worktree))
        #expect(DerivedDataService.orphan(folder(worktree), belongsTo: worktree + "/"))
    }

    @Test func ignoresSiblingWithSharedPrefix() {
        #expect(!DerivedDataService.orphan(folder(worktree + "-2/App.xcworkspace"), belongsTo: worktree))
    }

    @Test func keepsWorkspaceThatStillExists() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "live-\(UUID().uuidString)")
        let workspace = dir.appending(path: "App.xcworkspace")
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        #expect(!DerivedDataService.orphan(folder(workspace.path), belongsTo: dir.path))
    }

    @Test func keepsFolderWithoutWorkspacePath() {
        #expect(!DerivedDataService.orphan(folder(nil), belongsTo: worktree))
    }
}

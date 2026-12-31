import Foundation

/// A pending "discard all changes", holding exactly what the user was shown.
struct DiscardRequest {
    /// What happens after a successful discard.
    enum Followup: Hashable {
        /// Nothing more.
        case none
        /// Remove the worktree, optionally deleting its merged branch.
        case removeWorktree(deleteBranch: Bool)
    }

    /// The worktree.
    var node: WorktreeNode
    /// `git status` output the confirmation was built from. The discard only runs if it still matches.
    var snapshot: String
    /// What happens afterwards.
    var followup: Followup

    /// The changed paths shown to the user.
    var paths: [String] { GitOutputParser.changedPaths(snapshot) }
}

extension WorkspaceStore {
    /// `true` if the worktree may have its changes discarded from the app.
    func canDiscardChanges(in node: WorktreeNode) -> Bool {
        node.isRemovable
    }

    /// Lists the worktree's changes and asks for confirmation before discarding them.
    func requestDiscard(_ node: WorktreeNode, then followup: DiscardRequest.Followup = .none) {
        guard canDiscardChanges(in: node) else {
            errorMessage = "Changes in the main checkout can't be discarded here."
            return
        }
        Task {
            do {
                let snapshot = try await git.detailedStatus(at: node.entry.path)
                guard !GitOutputParser.changedPaths(snapshot).isEmpty else {
                    await refresh()
                    if case .removeWorktree(let deleteBranch) = followup {
                        remove(node, deleteBranch: deleteBranch)
                    } else {
                        errorMessage = "\(node.displayName) has no uncommitted changes."
                    }
                    return
                }
                confirmation = .discardChanges(DiscardRequest(node: node, snapshot: snapshot, followup: followup))
            } catch {
                report(error, doing: "Couldn't read changes in \(node.displayName)")
            }
        }
    }

    /// Discards the changes the user confirmed. If anything changed since, asks again with the new list.
    func discard(_ request: DiscardRequest) {
        let node = request.node
        Task {
            do {
                let current = try await git.detailedStatus(at: node.entry.path)
                guard current == request.snapshot else {
                    // New edits appeared after the dialog was shown (for example from a running Claude session).
                    requestDiscard(node, then: request.followup)
                    return
                }
                try await git.discardChanges(at: node.entry.path)
            } catch {
                report(error, doing: "Couldn't discard changes in \(node.displayName)")
                await refresh()
                return
            }
            await refresh()
            switch request.followup {
            case .none:
                break
            case .removeWorktree(let deleteBranch):
                remove(node, deleteBranch: deleteBranch)
                return
            }
            if node.location == .develop {
                await syncDevelop()
            }
        }
    }
}

import AppKit
import SwiftUI

/// The main window: sidebar, map, inspector, and every sheet and dialog.
struct RootScreen: View {
    /// App state.
    @Bindable var store: WorkspaceStore

    var body: some View {
        Group {
            if store.settings.isConfigured {
                workspace
            } else {
                ContentUnavailableView {
                    Label("Choose a repository", systemImage: "arrow.triangle.branch")
                } description: {
                    Text("Pick a git checkout to manage its worktrees. The remote, base branch and worktrees folder are detected, and you can change them in Settings.")
                } actions: {
                    Button("Choose repository…") { store.chooseRepository() }
                        .buttonStyle(.borderedProminent)
                }
            }
        }
        .alert(
            "Something went wrong",
            isPresented: Binding(get: { store.errorMessage != nil }, set: { if !$0 { store.errorMessage = nil } })
        ) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(store.errorMessage ?? "")
        }
    }

    /// Sidebar, map and inspector for the configured repository.
    private var workspace: some View {
        NavigationSplitView {
            Sidebar(store: store)
                .navigationSplitViewColumnWidth(min: 230, ideal: 250, max: 320)
        } detail: {
            MapScreen(store: store)
                .overlay(alignment: .bottomTrailing) {
                    if let run = store.currentTask {
                        TaskPanel(run: run) { store.currentTask = nil }
                            .padding(16)
                            .transition(.move(edge: .bottom).combined(with: .opacity))
                    }
                }
                .animation(.snappy, value: store.currentTask?.id)
        }
        .navigationTitle("Worktrees")
        .navigationSubtitle((store.settings.repoPath as NSString).lastPathComponent)
        .inspector(isPresented: $store.isInspectorPresented) {
            Inspector(store: store)
                .inspectorColumnWidth(min: 240, ideal: 280, max: 360)
        }
        .toolbar { toolbar }
        .sheet(item: $store.sheet) { sheet in
            SheetContent(store: store, sheet: sheet)
        }
        .confirmationDialog(
            confirmationTitle,
            isPresented: Binding(get: { store.confirmation != nil }, set: { if !$0 { store.confirmation = nil } }),
            presenting: store.confirmation
        ) { confirmation in
            confirmationActions(confirmation)
        } message: { confirmation in
            Text(confirmationMessage(confirmation))
        }
        .task { await store.runBackgroundLoop() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            store.appDidBecomeActive()
        }
    }

    /// Window toolbar.
    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItemGroup {
            if let error = store.gitHubError {
                Button("GitHub unavailable", systemImage: "exclamationmark.icloud") {
                    store.errorMessage = "Couldn't load pull requests: \(error)"
                }
                .foregroundStyle(.orange)
                .help(error)
            }
            Button("Refresh", systemImage: "arrow.clockwise") {
                Task {
                    await store.refresh()
                    await store.refreshGitHub()
                }
            }
            .help("Refresh worktrees and pull requests")
            Button("New project", systemImage: "folder.badge.plus") { store.sheet = .newProject }
                .help("Create a project folder")
            mapControls
            Button("Inspector", systemImage: "sidebar.trailing") { store.isInspectorPresented.toggle() }
        }
    }

    /// Zoom and layout controls.
    @ViewBuilder
    private var mapControls: some View {
        ControlGroup {
            Button("Zoom out", systemImage: "minus.magnifyingglass") { store.zoom = max(0.4, store.zoom - 0.15) }
            Button("Actual size", systemImage: "1.magnifyingglass") { store.zoom = 1 }
            Button("Zoom in", systemImage: "plus.magnifyingglass") { store.zoom = min(2, store.zoom + 0.15) }
        }
        Menu("Layout", systemImage: "rectangle.3.group") {
            Button("Reset positions") { store.resetLayout() }
        }
    }

    /// Title for the confirmation dialog.
    private var confirmationTitle: String {
        switch store.confirmation {
        case .removeWorktree(let node, _): "Remove \(node.displayName)?"
        case .prune: "Prune \(store.staleEntries.count) stale worktrees?"
        case .deleteProject(let name): "Delete “\(name)”?"
        case .discardChanges(let request):
            switch request.followup {
            case .none: "Discard all changes in \(request.node.displayName)?"
            case .removeWorktree: "\(request.node.displayName) has uncommitted changes"
            }
        case nil: ""
        }
    }

    /// Message for the confirmation dialog.
    private func confirmationMessage(_ confirmation: Confirmation) -> String {
        switch confirmation {
        case .removeWorktree(let node, let cleanup):
            "Closes it in Xcode, then deletes the folder \(node.entry.path) and its derived data. If it has uncommitted changes, you'll be asked whether to discard them first."
                + branchMessage(node.entry.branch, cleanup)
                + (node.isClaudeManaged ? " A Claude session using this worktree will lose its folder." : "")
        case .prune:
            "Removes git's records of worktrees whose folders no longer exist. No files are deleted."
        case .deleteProject:
            "Deletes the empty project folder."
        case .discardChanges(let request):
            discardMessage(request)
        }
    }

    /// Explains what happens to the branch, matching the buttons offered.
    private func branchMessage(_ branch: String?, _ cleanup: BranchCleanup?) -> String {
        guard let branch, let cleanup else { return "" }
        let settings = store.settings
        return switch cleanup {
        case .merged:
            " \(branch) is merged into \(settings.remoteDevelopRef), so it can be deleted too."
        case .pushed:
            " \(branch) isn't merged into \(settings.remoteDevelopRef), but every commit is on \(settings.remote)/\(branch), so the local branch can be deleted too."
        case .localOnly:
            " \(branch) has commits that aren't on \(settings.remoteDevelopRef) or \(settings.remote), so the branch will be kept."
        }
    }

    /// Lists the paths that will be lost, capped so the dialog stays readable.
    private func discardMessage(_ request: DiscardRequest) -> String {
        let paths = request.paths
        let limit = 12
        var lines = paths.prefix(limit).map { "• \($0)" }
        if paths.count > limit { lines.append("…and \(paths.count - limit) more") }
        let intro = switch request.followup {
        case .none: "\(paths.count) \(paths.count == 1 ? "path" : "paths") will be reset to the last commit:"
        case .removeWorktree: "To remove it, these \(paths.count) \(paths.count == 1 ? "path" : "paths") must be discarded first:"
        }
        return intro + "\n\n" + lines.joined(separator: "\n")
            + "\n\nEdits are reverted and untracked files are deleted. This can't be undone. Commits and ignored files are kept."
    }

    /// Buttons for the confirmation dialog.
    @ViewBuilder
    private func confirmationActions(_ confirmation: Confirmation) -> some View {
        switch confirmation {
        case .removeWorktree(let node, let cleanup):
            Button("Remove worktree", role: .destructive) { store.remove(node, deleteBranch: false) }
            switch cleanup {
            case .merged:
                Button("Remove worktree and merged branch", role: .destructive) { store.remove(node, deleteBranch: true) }
            case .pushed:
                Button("Remove worktree and local branch", role: .destructive) { store.remove(node, deleteBranch: true) }
            case .localOnly, nil:
                EmptyView()
            }
        case .prune:
            Button("Prune", role: .destructive) { store.pruneStale() }
        case .deleteProject(let name):
            Button("Delete", role: .destructive) { store.deleteProject(name) }
        case .discardChanges(let request):
            switch request.followup {
            case .none:
                Button("Discard all changes", role: .destructive) { store.discard(request) }
            case .removeWorktree:
                Button("Discard changes and remove", role: .destructive) { store.discard(request) }
                Button("Reveal in Finder") { Launcher.reveal(request.node.entry.path) }
                Button("Open Terminal") { store.openTerminal(at: request.node.entry.path) }
            }
        }
        Button("Cancel", role: .cancel) {}
    }
}

/// Routes a sheet case to its view.
private struct SheetContent: View {
    /// App state.
    let store: WorkspaceStore
    /// Which sheet.
    let sheet: ActiveSheet

    var body: some View {
        switch sheet {
        case .newProject: NewProjectSheet(store: store)
        case .newBranch(let origin): NewBranchSheet(store: store, origin: origin)
        case .renameProject(let name): RenameProjectSheet(store: store, name: name)
        case .moveWorktree(let node): MoveWorktreeSheet(store: store, node: node)
        case .push(let node): PushSheet(store: store, node: node)
        case .changeBase(let node): ChangeBaseSheet(store: store, node: node)
        case .unfiled: WorktreeListSheet(store: store, kind: .unfiled)
        case .merged: WorktreeListSheet(store: store, kind: .merged)
        case .derivedData: DerivedDataSheet(store: store)
        case .editLink(let owner, let link): LinkSheet(store: store, owner: owner, link: link)
        case .editNote(let owner): NoteSheet(store: store, owner: owner)
        }
    }
}

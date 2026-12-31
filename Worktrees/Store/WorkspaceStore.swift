import Foundation
import Observation
import SwiftUI

/// Where a new branch starts.
enum BranchOrigin: Hashable {
    /// From freshly pulled `origin/develop`, into a project folder.
    case develop(project: String)
    /// Stacked on another worktree's branch, in that worktree's project.
    case stacked(on: WorktreeNode)
}

/// Sheets presented from the main window.
enum ActiveSheet: Identifiable {
    case newProject
    case newBranch(BranchOrigin)
    case renameProject(String)
    case moveWorktree(WorktreeNode)
    case push(WorktreeNode)
    case changeBase(WorktreeNode)
    case unfiled
    case merged
    case derivedData
    /// Adds a link, or edits the given one.
    case editLink(AttachmentOwner, LinkItem?)
    /// Adds or edits a project's or branch's note.
    case editNote(AttachmentOwner)

    /// Identity for `sheet(item:)`.
    var id: String {
        switch self {
        case .newProject: "newProject"
        case .newBranch(let origin): "newBranch-\(origin.hashValue)"
        case .renameProject(let name): "rename-\(name)"
        case .moveWorktree(let node): "move-\(node.id)"
        case .push(let node): "push-\(node.id)"
        case .changeBase(let node): "changeBase-\(node.id)"
        case .unfiled: "unfiled"
        case .merged: "merged"
        case .derivedData: "derivedData"
        case .editLink(let owner, let link): "link-\(owner.hashValue)-\(link?.id.uuidString ?? "new")"
        case .editNote(let owner): "note-\(owner.hashValue)"
        }
    }
}

/// Destructive actions that need a confirmation dialog.
enum Confirmation: Identifiable {
    /// The cleanup is `nil` for a detached worktree.
    case removeWorktree(WorktreeNode, BranchCleanup?)
    case prune
    case deleteProject(String)
    case discardChanges(DiscardRequest)

    /// Identity for presentation.
    var id: String {
        switch self {
        case .removeWorktree(let node, _): "remove-\(node.id)"
        case .prune: "prune"
        case .deleteProject(let name): "deleteProject-\(name)"
        case .discardChanges(let request): "discard-\(request.node.id)-\(request.snapshot.hashValue)"
        }
    }
}

/// The app's single source of UI state. Git and the filesystem are the truth; this mirrors them.
@MainActor
@Observable
final class WorkspaceStore {
    /// Cosmetic state saved to disk.
    private(set) var persistent: PersistentState
    /// Project folders in sidebar order.
    var projects: [ProjectFolder] = []
    /// Live worktrees.
    private(set) var nodes: [WorktreeNode] = []
    /// Worktrees whose folders are gone.
    private(set) var staleEntries: [WorktreeEntry] = []
    /// PRs keyed by head branch.
    private(set) var pullRequests: [String: PullRequestInfo] = [:]
    /// Develop worktree status.
    var develop = DevelopStatus()
    /// DerivedData folders from the last scan.
    private(set) var derivedData: [DerivedDataFolder] = []
    /// `true` while DerivedData is being scanned.
    private(set) var isScanningDerivedData = false
    /// `true` once the first DerivedData scan has finished.
    private(set) var hasScannedDerivedData = false
    /// Last GitHub error, shown quietly in the toolbar.
    private(set) var gitHubError: String?
    /// When git state was last refreshed.
    private(set) var lastRefresh: Date?

    /// The task panel's current run.
    var currentTask: TaskRun?
    /// Presented sheet.
    var sheet: ActiveSheet?
    /// Pending confirmation dialog.
    var confirmation: Confirmation?
    /// Error alert message.
    var errorMessage: String?
    /// Selected worktree (shown in the inspector).
    var selectedNodeID: String?
    /// Worktree whose action popover is open.
    var popoverNodeID: String?
    /// Project the map should scroll to.
    var focusedProject: String?
    /// Inspector visibility.
    var isInspectorPresented = false
    /// Map zoom factor.
    var zoom: Double = 1
    /// Watches note files edited in TextEdit.
    @ObservationIgnored var noteWatcher: (any DispatchSourceFileSystemObject)?

    /// GitHub refreshes that failed in a row. One failure is usually a blip, so it isn't shown.
    private var gitHubFailureStreak = 0
    /// `true` once PRs have loaded at least once.
    private var hasLoadedPullRequests = false

    /// `true` while a git refresh is running.
    private var isRefreshing = false
    /// `true` when a refresh was requested during the running one.
    private var refreshPending = false
    /// Last time window focus triggered a GitHub refresh, for throttling.
    private var lastFocusSync: Date?
    /// Last time `origin/develop` was fetched, for throttling automatic fetches.
    var lastDevelopFetch: Date?
    /// Last time a develop pull was attempted (even if blocked), for throttling automatic pulls.
    var lastDevelopPullAttempt: Date?

    /// Loads saved state.
    init() {
        persistent = PersistentStateFile.load()
    }

    // MARK: Derived values

    /// Current settings.
    var settings: AppSettings { persistent.settings }
    /// Git access for the configured repo.
    var git: GitService { GitService(settings: settings) }
    /// Project folder access.
    var projectStore: ProjectStore { ProjectStore(settings: settings) }

    /// Worktrees in a project.
    func nodes(in project: String) -> [WorktreeNode] {
        nodes.filter { $0.projectName == project }
    }
    /// Worktrees outside the managed root.
    var unfiledNodes: [WorktreeNode] { nodes.filter { $0.location == .unfiled } }
    /// Worktrees whose PR is merged.
    var mergedNodes: [WorktreeNode] { nodes.filter { pullRequest(for: $0)?.state == .merged } }
    /// The selected worktree.
    var selectedNode: WorktreeNode? { nodes.first { $0.id == selectedNodeID } }
    /// The develop worktree, if it exists.
    var developNode: WorktreeNode? { nodes.first { $0.location == .develop } }
    /// Total DerivedData size.
    var derivedDataTotal: Int64 { derivedData.reduce(0) { $0 + $1.size } }
    /// Size of DerivedData folders whose workspace is gone.
    var derivedDataOrphaned: Int64 { derivedData.filter(\.isOrphaned).reduce(0) { $0 + $1.size } }

    /// The PR for a worktree's branch.
    func pullRequest(for node: WorktreeNode) -> PullRequestInfo? {
        node.entry.branch.flatMap { pullRequests[$0] }
    }

    /// The branch a branch is based on: its PR base, else the base recorded at creation.
    func baseBranch(of branch: String) -> String? {
        pullRequests[branch]?.baseRefName ?? persistent.recordedBases[branch]
    }

    /// Why a worktree's stack base is stale, or `nil`.
    func staleStack(for node: WorktreeNode) -> StaleStack? {
        guard let branch = node.entry.branch else { return nil }
        let base = baseBranch(of: branch)
        return StaleStackRule.check(
            branch: branch,
            ownPR: pullRequests[branch],
            base: base,
            parentPR: base.flatMap { pullRequests[$0] },
            developBranch: settings.developBranch
        )
    }

    /// A project's color, falling back to a stable color derived from its name.
    func color(for project: String) -> ProjectColor {
        if let color = persistent.projectColors[project] { return color }
        let sum = project.unicodeScalars.reduce(0) { $0 + Int($1.value) }
        return ProjectColor.allCases[sum % ProjectColor.allCases.count]
    }

    /// `true` if the branch is hidden from the map.
    func isHidden(_ node: WorktreeNode) -> Bool {
        node.entry.branch.map { persistent.hiddenBranches.contains($0) } ?? false
    }

    // MARK: Persistence

    /// Mutates and saves persistent state.
    func updatePersistent(_ change: (inout PersistentState) -> Void) {
        change(&persistent)
        do {
            try PersistentStateFile.save(persistent)
        } catch {
            errorMessage = "Couldn't save settings: \(error.localizedDescription)"
        }
    }

    /// Applies new settings and reloads everything.
    func apply(settings newSettings: AppSettings) {
        updatePersistent { $0.settings = newSettings }
        develop = DevelopStatus()
        Task {
            await refresh()
            await syncDevelop()
            await refreshGitHub()
        }
    }

    // MARK: Refreshing

    /// Runs forever while the window is open: initial load, then periodic refreshes.
    func runBackgroundLoop() async {
        importNoteFiles()
        startWatchingNoteFiles()
        await refresh()
        await syncDevelop()
        Task { await refreshGitHub() }
        Task { await refreshDerivedData() }

        var tick = 0
        while !Task.isCancelled {
            do {
                try await Task.sleep(for: .seconds(60))
            } catch {
                return
            }
            tick += 1
            await autoSyncDevelop()
            await refresh()
            if tick.isMultiple(of: 3) { await refreshGitHub() }
        }
    }

    /// Window focus: refresh, auto-sync develop (throttled), and refresh GitHub at most every two minutes.
    func appDidBecomeActive() {
        importNoteFiles()
        Task {
            await autoSyncDevelop()
            await refresh()
            if let last = lastFocusSync, Date.now.timeIntervalSince(last) < 120 { return }
            lastFocusSync = .now
            await refreshGitHub()
        }
    }

    /// Reloads worktrees, project folders and git status.
    ///
    /// Requests made while a refresh is running are coalesced into one more pass,
    /// and their callers wait for it, so callers always see state that reflects their change.
    func refresh() async {
        guard settings.isConfigured else { return }
        if isRefreshing {
            refreshPending = true
            while isRefreshing {
                do {
                    try await Task.sleep(for: .milliseconds(50))
                } catch {
                    return
                }
            }
            return
        }
        isRefreshing = true
        defer { isRefreshing = false }
        repeat {
            refreshPending = false
            await reload()
        } while refreshPending
    }

    /// One refresh pass.
    private func reload() async {
        let entries: [WorktreeEntry]
        do {
            entries = try await git.worktrees()
        } catch {
            errorMessage = "Couldn't read worktrees from \(settings.repoPath): \(error.localizedDescription)"
            return
        }

        let previousStatus = Dictionary(uniqueKeysWithValues: nodes.map { ($0.id, $0.status) })
        let settings = settings
        staleEntries = entries.filter(\.isStale)
        let live = entries.filter { !$0.isStale }
        nodes = live.map { entry in
            WorktreeNode(
                entry: entry,
                location: WorktreeLocator.location(of: entry.path, settings: settings),
                status: previousStatus[entry.path] ?? nil
            )
        }
        projects = ordered(projectStore.list())

        let statuses = await loadStatuses(for: live)
        for index in nodes.indices {
            nodes[index].status = statuses[nodes[index].id] ?? nodes[index].status
        }
        lastRefresh = .now
        if let selectedNodeID, !nodes.contains(where: { $0.id == selectedNodeID }) {
            self.selectedNodeID = nil
        }
    }

    /// The branch a worktree's ahead/behind counts compare against: its PR base, else its recorded base, else develop.
    private func comparisonBase(for entry: WorktreeEntry) -> String {
        entry.branch.flatMap(baseBranch(of:)) ?? settings.developBranch
    }

    /// Loads git status for every worktree in parallel.
    private func loadStatuses(for entries: [WorktreeEntry]) async -> [String: GitStatus] {
        let git = git
        let bases = entries.map(comparisonBase(for:))
        // Unstructured tasks, not a task group: with optimization on, a task group here crashes the
        // concurrency runtime in `TaskGroup::offer` shortly after launch.
        let tasks = zip(entries, bases).map { entry, base in
            (entry.path, Task { @concurrent in try? await git.status(of: entry, base: base) })
        }
        var result: [String: GitStatus] = [:]
        for (path, task) in tasks {
            if let status = await task.value { result[path] = status }
        }
        return result
    }

    /// Recounts ahead/behind for worktrees whose comparison base changed, e.g. once PRs load after the first git refresh.
    private func reloadStatusesWithChangedBase() async {
        // A base whose remote ref is missing falls back to develop, so those few get recounted each time; that's cheap.
        let stale = nodes.filter { node in
            guard let status = node.status else { return false }
            return status.comparedTo != "\(settings.remote)/\(comparisonBase(for: node.entry))"
        }.map(\.entry)
        guard !stale.isEmpty else { return }
        let statuses = await loadStatuses(for: stale)
        for index in nodes.indices {
            if let status = statuses[nodes[index].id] { nodes[index].status = status }
        }
    }

    /// Applies the saved project order, appending new folders alphabetically.
    private func ordered(_ folders: [ProjectFolder]) -> [ProjectFolder] {
        let byName = Dictionary(uniqueKeysWithValues: folders.map { ($0.name, $0) })
        var result = persistent.projectOrder.compactMap { byName[$0] }
        let known = Set(result.map(\.name))
        result += folders.filter { !known.contains($0.name) }
        return result
    }

    /// Reloads PRs from GitHub.
    func refreshGitHub() async {
        guard settings.isConfigured else { return }
        do {
            var branches = Set(nodes.compactMap(\.entry.branch))
            branches.remove(settings.developBranch)
            pullRequests = try await GitHubService.pullRequests(repo: URL(fileURLWithPath: settings.repoPath), branches: branches)
            hasLoadedPullRequests = true
            await reloadStatusesWithChangedBase()
            gitHubFailureStreak = 0
            gitHubError = nil
        } catch is CancellationError {
            return
        } catch {
            gitHubFailureStreak += 1
            // The last good PR data stays on screen, so only warn when it's going stale or never loaded.
            if gitHubFailureStreak >= 2 || !hasLoadedPullRequests {
                gitHubError = error.localizedDescription
            }
        }
    }

    /// Rescans DerivedData sizes.
    func refreshDerivedData() async {
        guard !isScanningDerivedData else { return }
        isScanningDerivedData = true
        derivedData = await DerivedDataService.scan(includeSizes: true)
        isScanningDerivedData = false
        hasScannedDerivedData = true
    }

    /// Records an error for the alert.
    func report(_ error: any Error, doing action: String) {
        errorMessage = "\(action): \(error.localizedDescription)"
    }
}

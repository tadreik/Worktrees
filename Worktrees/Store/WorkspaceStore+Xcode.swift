import Foundation

extension WorkspaceStore {
    /// Opens a worktree in Xcode from a clean state: close it, clear its build data, resolve packages, open.
    func openInXcode(at path: String) {
        guard let workspace = XcodeControl.container(inWorktree: path, named: settings.workspaceFileName) else {
            let wanted = settings.workspaceFileName.isEmpty ? "Xcode workspace or project" : settings.workspaceFileName
            errorMessage = "There's no \(wanted) in \(path)."
            return
        }
        let run = TaskRun(
            title: "Opening \((path as NSString).lastPathComponent) in Xcode",
            steps: ["Close the workspace in Xcode", "Clear build data", "Resolve packages", "Open \((workspace as NSString).lastPathComponent)"]
        )
        run.fallback = ("Open anyway", { [weak self] in
            Task {
                do { try await Launcher.xcode(workspace: workspace) } catch { self?.report(error, doing: "Couldn't open Xcode") }
            }
        })
        currentTask = run
        run.work = Task { await performFreshOpen(run, workspace: workspace) }
    }

    /// The body of `openInXcode`. A failing step stops the run so the user can choose "Open anyway".
    private func performFreshOpen(_ run: TaskRun, workspace: String) async {
        let scheme = settings.scheme
        do {
            if XcodeControl.isRunning {
                try await run.step(0) { try await XcodeControl.closeWorkspace(at: workspace) }
                // Give Xcode a moment to let go of the build folder.
                try await Task.sleep(for: .seconds(1))
            } else {
                run.skip(0, reason: "Xcode isn't running.")
            }
            _ = try await run.step(1, detail: { (freed: Int64) in
                freed > 0 ? "Freed \(freed.formatted(.byteCount(style: .file)))" : "Nothing to clear"
            }) {
                let folders = await DerivedDataService.folders(forWorkspace: workspace)
                try await DerivedDataService.delete(folders)
                return folders.reduce(Int64(0)) { $0 + $1.size }
            }
            if XcodeControl.canResolvePackages(container: workspace, scheme: scheme) {
                try await run.step(2) {
                    try await XcodeControl.resolvePackages(workspace: workspace, scheme: scheme, onLine: run.lineSink)
                }
            } else {
                run.skip(2, reason: "No scheme is set in Settings.")
            }
            try await run.step(3) { try await Launcher.xcode(workspace: workspace) }
            run.finish()
            dismissSoon(run)
        } catch is CancellationError {
            run.finish(failure: "Cancelled.")
        } catch {
            run.finish(failure: error.localizedDescription)
        }
        await refreshDerivedData()
    }

    /// Closes the worktree's workspace in Xcode so it stops writing build data for it.
    ///
    /// A failure is reported but doesn't stop the caller; Xcode may then recreate some derived data.
    func closeInXcode(worktree path: String) async {
        guard XcodeControl.isRunning,
              let workspace = XcodeControl.container(inWorktree: path, named: settings.workspaceFileName)
        else { return }
        do {
            try await XcodeControl.closeWorkspace(at: workspace)
            // Give Xcode a moment to let go of the build folder.
            try await Task.sleep(for: .seconds(1))
        } catch {
            report(error, doing: "Couldn't close \((workspace as NSString).lastPathComponent) in Xcode")
        }
    }

    /// Deletes the DerivedData a removed worktree left behind, then rescans.
    func deleteOrphanedDerivedData(ofWorktree path: String) async {
        let folders = await DerivedDataService.orphans(ofWorktree: path)
        guard !folders.isEmpty else { return }
        do {
            try await DerivedDataService.delete(folders)
        } catch {
            report(error, doing: "Removed the worktree, but couldn't delete its derived data")
        }
        await refreshDerivedData()
    }

    /// Permanently deletes DerivedData folders: only orphaned ones, or all of them.
    func deleteDerivedData(onlyOrphaned: Bool) {
        if !onlyOrphaned, XcodeControl.isRunning {
            errorMessage = "Quit Xcode before deleting all derived data."
            return
        }
        let targets = onlyOrphaned ? derivedData.filter(\.isOrphaned) : derivedData
        Task {
            do {
                try await DerivedDataService.delete(targets)
            } catch {
                report(error, doing: "Couldn't delete derived data")
            }
            await refreshDerivedData()
        }
    }
}

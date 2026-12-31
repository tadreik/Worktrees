import Foundation
import SwiftUI

extension WorkspaceStore {
    // MARK: Projects

    /// Creates a project folder, optionally with its first worktree from fresh develop.
    func createProject(name: String, color: ProjectColor, firstBranch: String?) {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        let folder: ProjectFolder
        do {
            folder = try projectStore.create(trimmed)
        } catch {
            report(error, doing: "Couldn't create the project")
            return
        }
        updatePersistent {
            $0.projectColors[trimmed] = color
            $0.projectOrder = projects.map(\.name) + [trimmed]
        }
        projects.append(folder)
        focusedProject = trimmed
        Task { await refresh() }
        if let firstBranch {
            createWorktree(branch: firstBranch, origin: .develop(project: trimmed))
        }
    }

    /// Renames a project folder and re-links its worktrees.
    func renameProject(_ name: String, to newName: String) {
        let trimmed = newName.trimmingCharacters(in: .whitespaces)
        guard trimmed != name else { return }
        Task {
            do {
                let moved = try projectStore.rename(name, to: trimmed)
                try await git.repair(paths: moved)
            } catch {
                report(error, doing: "Couldn't rename “\(name)”")
            }
            updatePersistent { state in
                if let color = state.projectColors.removeValue(forKey: name) { state.projectColors[trimmed] = color }
                state.projectOrder = state.projectOrder.map { $0 == name ? trimmed : $0 }
                state.moveOffsets(from: MapModel.projectKey(name), to: MapModel.projectKey(trimmed))
                if let links = state.projectLinks.removeValue(forKey: name) { state.projectLinks[trimmed] = links }
                if let note = state.projectNotes.removeValue(forKey: name) { state.projectNotes[trimmed] = note }
                state.moveOffsets(from: MapModel.projectNoteKey(name), to: MapModel.projectNoteKey(trimmed))
            }
            NoteFiles.move(from: .project(name), to: .project(trimmed))
            if focusedProject == name { focusedProject = trimmed }
            await refresh()
        }
    }

    /// Sets a project's color.
    func setColor(_ color: ProjectColor, for project: String) {
        updatePersistent { $0.projectColors[project] = color }
    }

    /// Reorders projects in the sidebar and on the map.
    func moveProjects(fromOffsets source: IndexSet, toOffset destination: Int) {
        projects.move(fromOffsets: source, toOffset: destination)
        let order = projects.map(\.name)
        updatePersistent { $0.projectOrder = order }
    }

    /// Deletes an empty project folder.
    func deleteProject(_ name: String) {
        do {
            try projectStore.deleteIfEmpty(name)
        } catch {
            report(error, doing: "Couldn't delete “\(name)”")
            return
        }
        updatePersistent {
            $0.projectColors[name] = nil
            $0.projectOrder.removeAll { $0 == name }
            $0.moveOffsets(from: MapModel.projectKey(name), to: nil)
            for link in $0.projectLinks.removeValue(forKey: name) ?? [] {
                $0.moveOffsets(from: MapModel.linkKey(link.id), to: nil)
            }
            $0.projectNotes[name] = nil
            $0.moveOffsets(from: MapModel.projectNoteKey(name), to: nil)
        }
        NoteFiles.remove(for: .project(name))
        Task { await refresh() }
    }

    // MARK: Worktrees

    /// Creates a branch and worktree in the background, showing progress in the task panel.
    func createWorktree(branch: String, origin: BranchOrigin) {
        let branch = branch.trimmingCharacters(in: .whitespaces)
        let steps: [String] = switch origin {
        case .develop: ["Fetch latest \(settings.developBranch)", "Fast-forward the \(settings.developBranch) worktree", "Create worktree"]
        case .stacked: ["Create worktree"]
        }
        let run = TaskRun(title: "New worktree: \(branch)", steps: steps)
        currentTask = run
        run.work = Task { await performCreateWorktree(run, branch: branch, origin: origin) }
    }

    /// The body of `createWorktree`.
    private func performCreateWorktree(_ run: TaskRun, branch: String, origin: BranchOrigin) async {
        let git = git
        let settings = settings
        do {
            try await git.validateBranchName(branch)
            guard try await !git.localBranchExists(branch) else {
                throw StoreError("A branch named \(branch) already exists.")
            }
            let project: String
            let base: String
            let recordedBase: String
            switch origin {
            case .develop(let name):
                project = name
                try await run.step(0) { try await git.fetchDevelop(onLine: run.lineSink) }
                await fastForwardDevelopStep(run, index: 1)
                base = settings.remoteDevelopRef
                recordedBase = settings.developBranch
            case .stacked(let parent):
                guard let parentBranch = parent.entry.branch, let name = parent.projectName else {
                    throw StoreError("Stacking needs a branch inside a project.")
                }
                project = name
                base = parentBranch
                recordedBase = parentBranch
            }
            let path = projectStore.url(for: project)
                .appending(path: WorktreeLocator.folderName(forBranch: branch)).path
            guard !FileManager.default.fileExists(atPath: path) else {
                throw StoreError("\(path) already exists.")
            }
            try await run.step(run.steps.count - 1) {
                try await git.addWorktree(newBranch: branch, at: path, base: base, onLine: run.lineSink)
            }
            updatePersistent { $0.recordedBases[branch] = recordedBase }
            run.finish()
            await refresh()
            selectedNodeID = WorktreeListParser.standardize(path)
            focusedProject = project
            dismissSoon(run)
        } catch is CancellationError {
            run.finish(failure: "Cancelled.")
        } catch {
            run.finish(failure: error.localizedDescription)
        }
    }

    /// Branches that could be checked out into a new worktree: everything not already in one.
    func availableBranches() async throws -> [BranchChoice] {
        let checkedOut = Set(nodes.compactMap(\.entry.branch))
        return try await git.branchChoices().filter { !checkedOut.contains($0.name) }
    }

    /// Fetches the remote so `availableBranches` sees new remote branches.
    func fetchRemoteBranches() async throws {
        try await git.fetchAll()
    }

    /// Checks out an existing branch in a new worktree in a project, showing progress in the task panel.
    func createWorktree(existingBranch branch: BranchChoice, project: String) {
        let steps = branch.isRemote ? ["Fetch \(branch.name)", "Create worktree"] : ["Create worktree"]
        let run = TaskRun(title: "New worktree: \(branch.name)", steps: steps)
        currentTask = run
        run.work = Task { await performCreateWorktree(run, existingBranch: branch, project: project) }
    }

    /// The body of `createWorktree(existingBranch:project:)`.
    private func performCreateWorktree(_ run: TaskRun, existingBranch branch: BranchChoice, project: String) async {
        let git = git
        do {
            let path = projectStore.url(for: project)
                .appending(path: WorktreeLocator.folderName(forBranch: branch.name)).path
            guard !FileManager.default.fileExists(atPath: path) else {
                throw StoreError("\(path) already exists.")
            }
            if branch.isRemote {
                if branch.isLocal {
                    // Only updates the remote-tracking ref; the local branch is checked out as it is.
                    do {
                        try await run.step(0) { try await git.fetch(branch: branch.name, onLine: run.lineSink) }
                    } catch is CancellationError {
                        throw CancellationError()
                    } catch {
                        run.skip(0, reason: "Couldn't fetch. Using the local branch as it is.")
                    }
                } else {
                    try await run.step(0) { try await git.fetch(branch: branch.name, onLine: run.lineSink) }
                }
            }
            try await run.step(run.steps.count - 1) {
                try await git.addWorktree(existingBranch: branch.name, at: path, onLine: run.lineSink)
            }
            run.finish()
            await refresh()
            selectedNodeID = WorktreeListParser.standardize(path)
            focusedProject = project
            dismissSoon(run)
        } catch is CancellationError {
            run.finish(failure: "Cancelled.")
        } catch {
            run.finish(failure: error.localizedDescription)
        }
    }

    /// Fast-forwards the develop worktree as a non-fatal step: new branches use `origin/develop` regardless.
    private func fastForwardDevelopStep(_ run: TaskRun, index: Int) async {
        guard let node = developNode, node.entry.branch == settings.developBranch else {
            run.skip(index, reason: "No \(settings.developBranch) worktree yet.")
            return
        }
        do {
            let changed = try await git.changedFileCount(at: node.entry.path)
            guard changed == 0 else {
                run.skip(index, reason: "\(settings.developBranch) has uncommitted changes, so it was left alone.")
                develop.state = .blocked("\(changed) uncommitted \(changed == 1 ? "file" : "files")")
                return
            }
            try await run.step(index) { try await git.fastForwardDevelop(onLine: run.lineSink) }
            develop.state = .upToDate
            develop.lastPulled = .now
            develop.headSHA = try? await git.shortHead(at: node.entry.path)
        } catch {
            run.skip(index, reason: "Couldn't fast-forward. Branching from \(settings.remoteDevelopRef) anyway.")
        }
    }

    /// Hides a successful run's panel after a few seconds, unless something replaced it.
    func dismissSoon(_ run: TaskRun) {
        Task {
            try? await Task.sleep(for: .seconds(4))
            if currentTask?.id == run.id, run.failure == nil { currentTask = nil }
        }
    }

    /// Moves a worktree into a project folder.
    func move(_ node: WorktreeNode, toProject project: String) {
        guard !node.isProtected else {
            errorMessage = "The main checkout and Claude-managed worktrees can't be moved."
            return
        }
        let folder = node.entry.branch.map(WorktreeLocator.folderName(forBranch:)) ?? node.url.lastPathComponent
        let destination = projectStore.url(for: project).appending(path: folder).path
        Task {
            do {
                guard !FileManager.default.fileExists(atPath: destination) else {
                    throw StoreError("\(destination) already exists.")
                }
                try await git.moveWorktree(from: node.entry.path, to: destination)
                updatePersistent { $0.moveOffsets(from: node.id, to: nil) }
                await refresh()
                selectedNodeID = WorktreeListParser.standardize(destination)
                focusedProject = project
            } catch {
                report(error, doing: "Couldn't move \(node.displayName)")
            }
        }
    }

    /// Checks whether the branch can be deleted too, then asks to confirm the removal.
    func requestRemove(_ node: WorktreeNode) {
        guard node.isRemovable else {
            errorMessage = "The main checkout can't be removed."
            return
        }
        Task {
            var cleanup: BranchCleanup?
            if let branch = node.entry.branch {
                // If the check fails, only offer removing the worktree.
                cleanup = (try? await git.branchCleanup(branch)) ?? .localOnly
            }
            confirmation = .removeWorktree(node, cleanup)
        }
    }

    /// Removes a worktree, optionally deleting its branch if that loses no commits.
    ///
    /// If it has uncommitted changes, asks whether to discard them first instead.
    func remove(_ node: WorktreeNode, deleteBranch: Bool) {
        guard node.isRemovable else {
            errorMessage = "The main checkout can't be removed."
            return
        }
        Task {
            do {
                let changed = try await git.changedFileCount(at: node.entry.path)
                guard changed == 0 else {
                    requestDiscard(node, then: .removeWorktree(deleteBranch: deleteBranch))
                    return
                }
                await closeInXcode(worktree: node.entry.path)
                try await git.removeWorktree(at: node.entry.path)
                updatePersistent { $0.moveOffsets(from: node.id, to: nil) }
            } catch {
                report(error, doing: "Couldn't remove \(node.displayName)")
                await refresh()
                return
            }
            await deleteOrphanedDerivedData(ofWorktree: node.entry.path)
            if deleteBranch, let branch = node.entry.branch {
                do {
                    try await git.deleteBranch(branch)
                    updatePersistent {
                        $0.recordedBases[branch] = nil
                        $0.notes[branch] = nil
                        $0.hiddenBranches.remove(branch)
                        $0.moveOffsets(from: MapModel.noteKey(branch), to: nil)
                        for link in $0.branchLinks.removeValue(forKey: branch) ?? [] {
                            $0.moveOffsets(from: MapModel.linkKey(link.id), to: nil)
                        }
                    }
                    NoteFiles.remove(for: .branch(branch))
                } catch {
                    report(error, doing: "Removed the worktree, but kept its branch")
                }
            }
            await refresh()
        }
    }

    /// Removes git's records of worktrees whose folders are gone.
    func pruneStale() {
        Task {
            do {
                try await git.prune()
            } catch {
                report(error, doing: "Couldn't prune")
            }
            await refresh()
            await refreshDerivedData()
        }
    }

    /// Hides or shows a branch on the map.
    func setHidden(_ hidden: Bool, _ node: WorktreeNode) {
        guard let branch = node.entry.branch else { return }
        updatePersistent {
            if hidden { $0.hiddenBranches.insert(branch) } else { $0.hiddenBranches.remove(branch) }
        }
    }

    /// Saves a project's or branch's note, and mirrors it to the note's text file if one was opened in TextEdit.
    func setNote(_ note: String, for owner: AttachmentOwner) {
        guard (persistent.note(for: owner) ?? "") != note else { return }
        updatePersistent { $0.setNote(note, for: owner) }
        NoteFiles.mirror(note, for: owner)
    }

    /// A project's or branch's note, or `nil` if it has none or only whitespace.
    func note(for owner: AttachmentOwner) -> String? {
        guard let note = persistent.note(for: owner) else { return nil }
        return note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : note
    }

    /// A worktree's note, or `nil` if it has none or only whitespace.
    func note(for node: WorktreeNode) -> String? {
        node.entry.branch.flatMap { note(for: .branch($0)) }
    }

    // MARK: Links

    /// Links attached to a project or worktree, in the order they were added.
    func links(for owner: AttachmentOwner) -> [LinkItem] {
        switch owner {
        case .project(let name): persistent.projectLinks[name] ?? []
        case .branch(let branch): persistent.branchLinks[branch] ?? []
        }
    }

    /// Adds a link, or replaces the one with the same id.
    func saveLink(_ link: LinkItem, for owner: AttachmentOwner) {
        updatePersistent { state in
            let path: WritableKeyPath<PersistentState, [String: [LinkItem]]>
            let key: String
            switch owner {
            case .project(let name): (path, key) = (\.projectLinks, name)
            case .branch(let branch): (path, key) = (\.branchLinks, branch)
            }
            var links = state[keyPath: path][key] ?? []
            if let index = links.firstIndex(where: { $0.id == link.id }) {
                links[index] = link
            } else {
                links.append(link)
            }
            state[keyPath: path][key] = links
        }
    }

    /// Removes a link.
    func removeLink(_ link: LinkItem, from owner: AttachmentOwner) {
        updatePersistent { state in
            switch owner {
            case .project(let name):
                state.projectLinks[name]?.removeAll { $0.id == link.id }
                if state.projectLinks[name]?.isEmpty == true { state.projectLinks[name] = nil }
            case .branch(let branch):
                state.branchLinks[branch]?.removeAll { $0.id == link.id }
                if state.branchLinks[branch]?.isEmpty == true { state.branchLinks[branch] = nil }
            }
            state.moveOffsets(from: MapModel.linkKey(link.id), to: nil)
        }
    }

    /// Writes a project's or branch's note to a text file and opens it in TextEdit. Saving there updates the app.
    func openNoteInTextEdit(for owner: AttachmentOwner) {
        do {
            let url = try NoteFiles.write(persistent.note(for: owner) ?? "", for: owner)
            startWatchingNoteFiles()
            Task {
                do { try await Launcher.textEdit(url) } catch { report(error, doing: "Couldn't open TextEdit") }
            }
        } catch {
            report(error, doing: "Couldn't create the note file")
        }
    }

    /// Imports edits made to note files outside the app.
    func importNoteFiles() {
        for (owner, text) in NoteFiles.readAll() where (persistent.note(for: owner) ?? "") != text {
            updatePersistent { $0.setNote(text, for: owner) }
        }
    }

    /// Watches the notes folder so saves in TextEdit show up immediately.
    func startWatchingNoteFiles() {
        guard noteWatcher == nil else { return }
        noteWatcher = NoteFiles.watch { [weak self] in self?.importNoteFiles() }
    }

    /// Saved drag offsets on the map.
    var layoutOffsets: [String: Offset] { persistent.offsets }

    /// Saves a dragged node or island position.
    func setOffset(_ offset: Offset, for key: String) {
        updatePersistent { $0.offsets[key] = offset }
    }

    /// Clears manual positions.
    func resetLayout() {
        updatePersistent { $0.offsets = [:] }
    }

    // MARK: Launching

    /// Opens Claude in a new Terminal window at the path.
    func openClaudeInTerminal(at path: String) {
        Task {
            do { try await Launcher.claudeInTerminal(at: path) } catch { report(error, doing: "Couldn't open Terminal") }
        }
    }

    /// Opens a plain Terminal window at the path.
    func openTerminal(at path: String) {
        Task {
            do { try await Launcher.terminal(at: path) } catch { report(error, doing: "Couldn't open Terminal") }
        }
    }
}

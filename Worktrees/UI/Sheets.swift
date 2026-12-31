import SwiftUI

/// Creates a project folder, optionally with its first worktree.
struct NewProjectSheet: View {
    /// App state.
    let store: WorkspaceStore
    /// Dismisses the sheet.
    @Environment(\.dismiss) private var dismiss
    /// Project name.
    @State private var name = ""
    /// Project color.
    @State private var color: ProjectColor = .purple
    /// Whether to create a worktree right away.
    @State private var createWorktree = true
    /// Branch for the first worktree.
    @State private var branch = ""
    /// Validation message shown after Create.
    @State private var problem: String?

    var body: some View {
        Form {
            Section {
                TextField("Name", text: $name, prompt: Text("Sign in"))
                Picker("Color", selection: $color) {
                    ForEach(ProjectColor.allCases, id: \.self) { color in
                        Label(color.title, systemImage: "circle.fill")
                            .foregroundStyle(color.color)
                            .tag(color)
                    }
                }
            }
            Section {
                Toggle("Create first worktree", isOn: $createWorktree)
                if createWorktree {
                    TextField("Branch", text: $branch, prompt: Text("\(store.settings.branchPrefix)my-feature"))
                        .font(.body.monospaced())
                }
            } footer: {
                if createWorktree {
                    Text("Pulls the latest \(store.settings.developBranch) first, then branches from it.")
                        .foregroundStyle(.secondary)
                }
            }
            if let problem {
                Text(problem).foregroundStyle(.red)
            }
        }
        .formStyle(.grouped)
        .frame(width: 420)
        .onAppear {
            branch = store.settings.branchPrefix
            color = nextColor
        }
        .onChange(of: name) { problem = nil }
        .onChange(of: branch) { problem = nil }
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) { Button("Create") { submit() } }
        }
    }

    /// The first color not already used by a project.
    private var nextColor: ProjectColor {
        let used = Set(store.projects.map { store.color(for: $0.name) })
        return ProjectColor.allCases.first { !used.contains($0) } ?? .purple
    }

    /// Validates, then creates.
    private func submit() {
        if let message = NameRules.projectNameProblem(name) {
            problem = message
            return
        }
        if createWorktree, let message = NameRules.branchNameProblem(branch) {
            problem = message
            return
        }
        store.createProject(name: name, color: color, firstBranch: createWorktree ? branch : nil)
        dismiss()
    }
}

/// Creates a worktree for a new branch (from fresh develop or stacked on another branch), or for an existing branch.
struct NewBranchSheet: View {
    /// Whether the sheet makes a new branch or checks out one that exists.
    private enum Mode: Hashable {
        case newBranch
        case existingBranch
    }

    /// App state.
    let store: WorkspaceStore
    /// Where the branch starts.
    let origin: BranchOrigin
    /// Dismisses the sheet.
    @Environment(\.dismiss) private var dismiss
    /// New or existing branch.
    @State private var mode: Mode = .newBranch
    /// Branch name.
    @State private var branch = ""
    /// Validation message.
    @State private var problem: String?
    /// Filter text for existing branches.
    @State private var query = ""
    /// Branches not already in a worktree, or `nil` before the first load.
    @State private var choices: [BranchChoice]?
    /// Chosen existing branch.
    @State private var selection: BranchChoice.ID?
    /// `true` while the remote is being fetched.
    @State private var isFetching = false

    var body: some View {
        Form {
            if case .develop = origin {
                Picker("Branch", selection: $mode) {
                    Text("New branch").tag(Mode.newBranch)
                    Text("Existing branch").tag(Mode.existingBranch)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
            }
            switch mode {
            case .newBranch: newBranchSection
            case .existingBranch: existingBranchSection
            }
            if let problem {
                Text(problem).foregroundStyle(.red)
            }
        }
        .formStyle(.grouped)
        .frame(width: 460)
        .onAppear { branch = store.settings.branchPrefix }
        .onChange(of: branch) { problem = nil }
        .onChange(of: selection) { problem = nil }
        .onChange(of: mode) { problem = nil }
        .task(id: mode) {
            guard mode == .existingBranch, choices == nil else { return }
            await loadBranches()
        }
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) { Button("Create") { submit() } }
        }
    }

    /// Name field for a new branch.
    private var newBranchSection: some View {
        Section {
            TextField("Branch", text: $branch)
                .font(.body.monospaced())
        } header: {
            Text(title)
        } footer: {
            Text(footer).foregroundStyle(.secondary)
        }
    }

    /// Filterable list of existing branches.
    private var existingBranchSection: some View {
        Section {
            TextField("Filter", text: $query, prompt: Text(store.settings.branchPrefix.isEmpty ? "Branch name" : store.settings.branchPrefix))
                .font(.body.monospaced())
            Group {
                if let choices {
                    let matches = filtered(choices)
                    if matches.isEmpty {
                        Text(choices.isEmpty ? "Every branch is already in a worktree." : "No matching branches.")
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        List(matches, selection: $selection) { choice in
                            HStack {
                                Text(choice.name).font(.body.monospaced()).lineLimit(1).truncationMode(.middle)
                                Spacer()
                                Text(choice.isLocal ? "local" : store.settings.remote)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            .tag(choice.id)
                        }
                        .listStyle(.bordered)
                    }
                } else {
                    ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .frame(height: 220)
        } header: {
            HStack {
                Text(title)
                Spacer()
                if isFetching {
                    ProgressView().controlSize(.mini)
                    Text("Fetching \(store.settings.remote)…").foregroundStyle(.secondary)
                }
            }
        } footer: {
            Text("Checks out the branch as it is. A branch only on \(store.settings.remote) gets a local branch that tracks it.")
                .foregroundStyle(.secondary)
        }
    }

    /// Branches whose names contain every word of the filter, at most 300.
    private func filtered(_ choices: [BranchChoice]) -> [BranchChoice] {
        let words = query.lowercased().split(whereSeparator: \.isWhitespace)
        guard !words.isEmpty else { return Array(choices.prefix(300)) }
        return Array(choices.lazy.filter { choice in
            let name = choice.name.lowercased()
            return words.allSatisfy { name.contains($0) }
        }.prefix(300))
    }

    /// Lists branches from local refs right away, then again after fetching the remote.
    private func loadBranches() async {
        do {
            choices = try await store.availableBranches()
        } catch {
            choices = []
            problem = error.localizedDescription
        }
        isFetching = true
        defer { isFetching = false }
        do {
            try await store.fetchRemoteBranches()
            choices = try await store.availableBranches()
        } catch is CancellationError {
        } catch {
            // Keep the local list; a failed fetch only hides brand-new remote branches.
        }
    }

    /// Header naming the destination project.
    private var title: String {
        switch origin {
        case .develop(let project): "New worktree in \(project)"
        case .stacked(let node): "New worktree in \(node.projectName ?? "project")"
        }
    }

    /// Explains the base.
    private var footer: String {
        switch origin {
        case .develop: "Pulls the latest \(store.settings.developBranch) first, then branches from \(store.settings.remoteDevelopRef)."
        case .stacked(let node): "Stacked on \(node.displayName)."
        }
    }

    /// Validates, then creates.
    private func submit() {
        switch mode {
        case .newBranch:
            if let message = NameRules.branchNameProblem(branch) {
                problem = message
                return
            }
            store.createWorktree(branch: branch, origin: origin)
        case .existingBranch:
            guard case .develop(let project) = origin else { return }
            guard let choice = choices?.first(where: { $0.id == selection }) else {
                problem = "Choose a branch."
                return
            }
            store.createWorktree(existingBranch: choice, project: project)
        }
        dismiss()
    }
}

/// Renames a project folder.
struct RenameProjectSheet: View {
    /// App state.
    let store: WorkspaceStore
    /// Current name.
    let name: String
    /// Dismisses the sheet.
    @Environment(\.dismiss) private var dismiss
    /// New name.
    @State private var newName = ""
    /// Validation message.
    @State private var problem: String?

    var body: some View {
        Form {
            TextField("Name", text: $newName)
            if let problem { Text(problem).foregroundStyle(.red) }
        }
        .formStyle(.grouped)
        .frame(width: 380)
        .onAppear { newName = name }
        .onChange(of: newName) { problem = nil }
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) {
                Button("Rename") {
                    if let message = NameRules.projectNameProblem(newName) {
                        problem = message
                        return
                    }
                    store.renameProject(name, to: newName)
                    dismiss()
                }
            }
        }
    }
}

/// Moves a worktree into a project folder.
struct MoveWorktreeSheet: View {
    /// App state.
    let store: WorkspaceStore
    /// The worktree to move.
    let node: WorktreeNode
    /// Dismisses the sheet.
    @Environment(\.dismiss) private var dismiss
    /// Destination project.
    @State private var project: String?

    var body: some View {
        Form {
            Section {
                Picker("Project", selection: $project) {
                    Text("Choose…").tag(String?.none)
                    ForEach(store.projects.filter { $0.name != node.projectName }) { folder in
                        Text(folder.name).tag(Optional(folder.name))
                    }
                }
            } header: {
                Text("Move \(node.displayName)")
            } footer: {
                Text("Moves the folder with git worktree move. Xcode's build data for the old path is cleared on the next fresh open.")
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .frame(width: 420)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) {
                Button("Move") {
                    guard let project else { return }
                    store.move(node, toProject: project)
                    dismiss()
                }
            }
        }
    }
}

/// Lists worktrees outside projects, or merged ones, with quick actions.
struct WorktreeListSheet: View {
    /// Which list.
    enum Kind { case unfiled, merged }

    /// App state.
    let store: WorkspaceStore
    /// Which list.
    let kind: Kind
    /// Dismisses the sheet.
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                ForEach(items) { node in
                    row(node)
                }
            }
            .overlay {
                if items.isEmpty {
                    ContentUnavailableView(kind == .unfiled ? "Everything is filed" : "No merged worktrees", systemImage: "checkmark.circle")
                }
            }
            .navigationTitle(kind == .unfiled ? "Unfiled worktrees" : "Merged worktrees")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
        .frame(width: 620, height: 440)
    }

    /// Worktrees in this list.
    private var items: [WorktreeNode] {
        kind == .unfiled ? store.unfiledNodes : store.mergedNodes
    }

    /// One row with its actions.
    private func row(_ node: WorktreeNode) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(node.displayName).font(.body.monospaced())
                Text(node.entry.path).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                if node.isProtected {
                    Text(node.entry.isMain ? "Main checkout" : "Claude-managed")
                        .font(.caption2)
                        .foregroundStyle(.orange)
                }
            }
            Spacer()
            if !node.isProtected, !store.projects.isEmpty {
                Menu("Move into") {
                    ForEach(store.projects.filter { $0.name != node.projectName }) { project in
                        Button(project.name) { store.move(node, toProject: project.name) }
                    }
                }
                .fixedSize()
            }
            Menu("Actions") {
                // Clear the sheet synchronously (not `dismiss()`), so an action that presents
                // another sheet or a confirmation isn't overwritten when this one closes.
                WorktreeMenu(store: store, node: node, willPerform: { store.sheet = nil })
            }
            .fixedSize()
        }
        .padding(.vertical, 2)
    }
}

/// Deletes DerivedData folders: orphaned ones or all.
struct DerivedDataSheet: View {
    /// App state.
    let store: WorkspaceStore
    /// Dismisses the sheet.
    @Environment(\.dismiss) private var dismiss
    /// Shown when "Delete all" is chosen while Xcode is running.
    @State private var needsQuit = false

    var body: some View {
        NavigationStack {
            List {
                Section {
                    LabeledContent("Total", value: store.derivedDataTotal.formatted(.byteCount(style: .file)))
                    LabeledContent("Orphaned", value: store.derivedDataOrphaned.formatted(.byteCount(style: .file)))
                } footer: {
                    Text("Orphaned folders belong to workspaces that no longer exist. Deleting is permanent; Xcode rebuilds what it needs on the next build.")
                }
                Section("Largest folders") {
                    ForEach(store.derivedData.sorted { $0.size > $1.size }.prefix(12)) { folder in
                        HStack {
                            VStack(alignment: .leading) {
                                Text(folder.url.lastPathComponent).lineLimit(1).truncationMode(.middle)
                                Text(folder.workspacePath ?? "Unknown workspace")
                                    .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.head)
                            }
                            Spacer()
                            if folder.isOrphaned {
                                Text("Orphaned").font(.caption).foregroundStyle(.orange)
                            }
                            Text(folder.size.formatted(.byteCount(style: .file))).monospacedDigit()
                        }
                    }
                }
                if needsQuit {
                    Section {
                        HStack {
                            Text("Quit Xcode before deleting all derived data.")
                            Spacer()
                            Button("Quit Xcode") {
                                XcodeControl.quit()
                                needsQuit = false
                            }
                        }
                    }
                }
            }
            .overlay {
                if store.isScanningDerivedData && store.derivedData.isEmpty { ProgressView("Measuring…") }
            }
            .navigationTitle("Delete derived data")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .destructiveAction) {
                    Button("Delete all", role: .destructive) {
                        if XcodeControl.isRunning {
                            needsQuit = true
                        } else {
                            store.deleteDerivedData(onlyOrphaned: false)
                            dismiss()
                        }
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Delete orphaned") {
                        store.deleteDerivedData(onlyOrphaned: true)
                        dismiss()
                    }
                }
            }
            .task { await store.refreshDerivedData() }
        }
        .frame(width: 560, height: 480)
    }
}

/// Adds or edits a web link on a project or worktree.
struct LinkSheet: View {
    /// App state.
    let store: WorkspaceStore
    /// What the link is attached to.
    let owner: AttachmentOwner
    /// The link being edited, or `nil` to add one.
    let link: LinkItem?
    /// Dismisses the sheet.
    @Environment(\.dismiss) private var dismiss
    /// URL text.
    @State private var address = ""
    /// Optional title.
    @State private var title = ""
    /// Validation message.
    @State private var problem: String?

    var body: some View {
        Form {
            Section {
                TextField("URL", text: $address, prompt: Text("https://…"))
                TextField("Title", text: $title, prompt: Text("Optional"))
            } header: {
                Text(header)
            }
            if let problem { Text(problem).foregroundStyle(.red) }
        }
        .formStyle(.grouped)
        .frame(width: 440)
        .onAppear {
            address = link?.url.absoluteString ?? ""
            title = link?.title ?? ""
        }
        .onChange(of: address) { problem = nil }
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) {
                Button(link == nil ? "Add" : "Save") {
                    guard let url = LinkItem.url(from: address) else {
                        problem = "Enter a web address, like https://example.com."
                        return
                    }
                    var saved = link ?? LinkItem(title: "", url: url)
                    saved.url = url
                    saved.title = title.trimmingCharacters(in: .whitespacesAndNewlines)
                    store.saveLink(saved, for: owner)
                    dismiss()
                }
            }
        }
    }

    /// "Link for <owner>".
    private var header: String {
        switch owner {
        case .project(let name): "Link for project \(name)"
        case .branch(let branch): "Link for \(branch)"
        }
    }
}

/// Adds or edits a project's or branch's note. Clearing it removes the note from the map.
struct NoteSheet: View {
    /// App state.
    let store: WorkspaceStore
    /// The project or branch.
    let owner: AttachmentOwner
    /// Dismisses the sheet.
    @Environment(\.dismiss) private var dismiss
    /// Edited text.
    @State private var text = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(header)
                .font(.headline)
            TextEditor(text: $text)
                .font(.body)
                .frame(minHeight: 220)
                .scrollContentBackground(.hidden)
                .padding(6)
                .background(.background, in: .rect(cornerRadius: 6))
                .overlay { RoundedRectangle(cornerRadius: 6).strokeBorder(.separator) }
        }
        .padding()
        .frame(width: 480)
        .onAppear { text = store.persistent.note(for: owner) ?? "" }
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) {
                Button("Save") {
                    store.setNote(text, for: owner)
                    dismiss()
                }
            }
        }
    }

    /// "Note for <owner>".
    private var header: String {
        switch owner {
        case .project(let name): "Note for project \(name)"
        case .branch(let branch): "Note for \(branch)"
        }
    }
}

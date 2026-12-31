import SwiftUI

/// Progress for a multi-step task, pinned to the bottom-right of the map.
struct TaskPanel: View {
    /// The run being shown.
    let run: TaskRun
    /// Closes the panel.
    let onClose: () -> Void
    /// Whether the log is expanded.
    @State private var showsLog = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(run.title).font(.headline).lineLimit(1)
            ForEach(run.steps) { step in
                StepRow(step: step)
            }
            if let failure = run.failure {
                Text(failure)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .lineLimit(4)
                    .textSelection(.enabled)
            }
            if showsLog { logView }
            buttons
        }
        .padding(14)
        .frame(width: 340)
        .background(.regularMaterial, in: .rect(cornerRadius: 12))
        .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(.separator) }
        .shadow(color: .black.opacity(0.15), radius: 12, y: 4)
    }

    /// The last lines of command output.
    private var logView: some View {
        ScrollViewReader { proxy in
            ScrollView {
                Text(run.log.suffix(300).joined(separator: "\n"))
                    .font(.caption2.monospaced())
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
                    .id("end")
            }
            .frame(height: 160)
            .background(.background.secondary, in: .rect(cornerRadius: 6))
            .onChange(of: run.log.count) { proxy.scrollTo("end", anchor: .bottom) }
        }
    }

    /// Log toggle, fallback, and Cancel or Close.
    private var buttons: some View {
        HStack {
            Button(showsLog ? "Hide log" : "Show log") { showsLog.toggle() }
                .buttonStyle(.link)
            Spacer()
            if run.isFinished, run.failure != nil, let fallback = run.fallback {
                Button(fallback.title) {
                    fallback.action()
                    onClose()
                }
            }
            if run.isRunning {
                Button("Cancel") { run.cancel() }
            } else {
                Button("Close", action: onClose)
            }
        }
        .controlSize(.small)
    }
}

/// One step with its state icon and detail.
private struct StepRow: View {
    /// The step.
    let step: TaskRun.Step

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            icon.frame(width: 16)
            VStack(alignment: .leading, spacing: 1) {
                HStack {
                    Text(step.title)
                    if step.state == .running, let started = step.startedAt {
                        TimelineView(.periodic(from: started, by: 1)) { context in
                            Text(Duration.seconds(context.date.timeIntervalSince(started)).formatted(.time(pattern: .minuteSecond)))
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                if let detail { Text(detail).font(.caption).foregroundStyle(.secondary) }
            }
        }
        .font(.callout)
        .foregroundStyle(step.state == .pending ? .secondary : .primary)
    }

    /// State icon.
    @ViewBuilder
    private var icon: some View {
        switch step.state {
        case .pending: Image(systemName: "circle").foregroundStyle(.tertiary)
        case .running: ProgressView().controlSize(.mini)
        case .done: Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
        case .skipped: Image(systemName: "minus.circle").foregroundStyle(.secondary)
        case .failed: Image(systemName: "xmark.circle.fill").foregroundStyle(.red)
        }
    }

    /// Extra text under the title.
    private var detail: String? {
        switch step.state {
        case .done(let detail): detail
        case .skipped(let reason): reason
        case .pending, .running, .failed: nil
        }
    }
}

/// Details for the selected worktree.
struct Inspector: View {
    /// App state.
    @Bindable var store: WorkspaceStore

    var body: some View {
        if let node = store.selectedNode {
            Form {
                Section("Worktree") {
                    LabeledContent("Branch") { Text(node.displayName).font(.body.monospaced()).textSelection(.enabled) }
                    LabeledContent("Folder") { Text(node.entry.path).textSelection(.enabled).lineLimit(3) }
                    LabeledContent("Project", value: locationText(node))
                    if let branch = node.entry.branch {
                        LabeledContent("Base", value: store.baseBranch(of: branch) ?? "Unknown")
                        if let stale = store.staleStack(for: node) {
                            HStack(alignment: .firstTextBaseline) {
                                Label(stale.message, systemImage: "exclamationmark.triangle.fill")
                                    .foregroundStyle(.orange)
                                Spacer()
                                Button("Change base…") { store.sheet = .changeBase(node) }
                                    .controlSize(.small)
                            }
                        }
                    }
                    if let status = node.status {
                        LabeledContent("Changes") {
                            HStack {
                                Text("\(status.changedFiles)")
                                if status.changedFiles > 0, store.canDiscardChanges(in: node) {
                                    Button("Discard…", role: .destructive) { store.requestDiscard(node) }
                                        .controlSize(.small)
                                }
                            }
                        }
                        LabeledContent("vs \(status.comparedTo)", value: "↑\(status.ahead) ↓\(status.behind)")
                    }
                }
                if let pr = store.pullRequest(for: node) {
                    Section("Pull request") {
                        LabeledContent("Number", value: "#\(pr.number)")
                        Text(pr.title)
                        LabeledContent("State", value: pr.isDraft && pr.state == .open ? "Draft" : pr.state.rawValue.capitalized)
                        if let review = pr.reviewDecision {
                            LabeledContent("Review", value: review.replacingOccurrences(of: "_", with: " ").capitalized)
                        }
                        LabeledContent("CI", value: ciText(pr.ci))
                        if let url = pr.url {
                            Button("Open on GitHub") { Launcher.open(url) }
                        }
                    }
                }
                if let branch = node.entry.branch {
                    Section("Notes") {
                        TextEditor(text: Binding(
                            get: { store.persistent.notes[branch] ?? "" },
                            set: { store.setNote($0, for: .branch(branch)) }
                        ))
                        .frame(minHeight: 100)
                    }
                    Section("Links") {
                        ForEach(store.links(for: .branch(branch))) { link in
                            HStack {
                                Button(link.displayTitle) { Launcher.open(link.url) }
                                    .buttonStyle(.link)
                                    .help(link.url.absoluteString)
                                Spacer()
                                Button("Edit", systemImage: "pencil") { store.sheet = .editLink(.branch(branch), link) }
                                    .labelStyle(.iconOnly)
                                    .buttonStyle(.borderless)
                                Button("Remove", systemImage: "xmark.circle.fill") { store.removeLink(link, from: .branch(branch)) }
                                    .labelStyle(.iconOnly)
                                    .buttonStyle(.borderless)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        Button("Add link…", systemImage: "link.badge.plus") { store.sheet = .editLink(.branch(branch), nil) }
                    }
                }
            }
            .formStyle(.grouped)
        } else {
            ContentUnavailableView("Select a worktree", systemImage: "cursorarrow.click", description: Text("Click a card on the map to see its details."))
        }
    }

    /// Readable location.
    private func locationText(_ node: WorktreeNode) -> String {
        switch node.location {
        case .develop: store.settings.developBranch
        case .project(let name): name
        case .unfiled: "Unfiled"
        }
    }

    /// Readable CI state.
    private func ciText(_ ci: PullRequestInfo.CI) -> String {
        switch ci {
        case .none: "No checks"
        case .pending: "Running"
        case .passing: "Passing"
        case .failing: "Failing"
        }
    }
}

/// App settings.
struct SettingsScreen: View {
    /// App state.
    let store: WorkspaceStore
    /// Edited copy of the settings.
    @State private var draft = AppSettings()

    var body: some View {
        Form {
            Section("Repository") {
                TextField("Main checkout", text: $draft.repoPath)
                TextField("Worktrees root", text: $draft.rootPath)
                TextField("Remote", text: $draft.remote)
                TextField("Base branch", text: $draft.developBranch)
                Button("Choose repository…") {
                    Task {
                        guard let detected = await store.detectSettingsForChosenRepository() else { return }
                        draft = detected
                    }
                }
                .help("Pick a checkout and fill these in from its git setup")
            }
            Section("Xcode") {
                TextField("Workspace or project file", text: $draft.workspaceFileName, prompt: Text("Detected in each worktree"))
                TextField("Scheme for package resolution", text: $draft.scheme, prompt: Text("None"))
            }
            Section("Branches") {
                TextField("New branch prefix", text: $draft.branchPrefix)
            }
            HStack {
                Spacer()
                Button("Revert") { draft = store.settings }
                Button("Apply") { store.apply(settings: draft) }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .formStyle(.grouped)
        .frame(width: 520)
        .onAppear { draft = store.settings }
    }
}

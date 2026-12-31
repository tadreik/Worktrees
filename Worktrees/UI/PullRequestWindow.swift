import SwiftUI

/// The window for creating a pull request from a worktree's branch. Opened with the worktree's path.
struct PullRequestWindow: View {
    /// The window group's identifier.
    static let id = "newPullRequest"

    /// App state.
    let store: WorkspaceStore
    /// The worktree's path.
    let path: String

    var body: some View {
        if let node = store.node(atPath: path), let branch = node.entry.branch {
            if let pr = store.pullRequest(for: node), pr.state == .open {
                ExistingPullRequestView(pr: pr)
            } else {
                PullRequestForm(store: store, node: node, branch: branch)
            }
        } else {
            ContentUnavailableView("Worktree not found", systemImage: "questionmark.folder", description: Text(path))
                .frame(minWidth: 480, minHeight: 320)
        }
    }
}

/// Shown when the branch already has an open PR.
private struct ExistingPullRequestView: View {
    /// The PR.
    let pr: PullRequestInfo
    /// Closes the window.
    @Environment(\.dismissWindow) private var dismissWindow

    var body: some View {
        ContentUnavailableView {
            Label("PR #\(pr.number) is already open", systemImage: "arrow.triangle.pull")
        } description: {
            Text(pr.title)
        } actions: {
            if let url = pr.url {
                Button("Open in browser") {
                    Launcher.open(url)
                    dismissWindow()
                }
                .buttonStyle(.borderedProminent)
            }
        }
    }
}

/// Title, body, base, reviewers and draft, with the commits that will be included.
private struct PullRequestForm: View {
    /// App state.
    let store: WorkspaceStore
    /// The worktree.
    let node: WorktreeNode
    /// Its branch.
    let branch: String
    /// Closes the window.
    @Environment(\.dismissWindow) private var dismissWindow

    /// Branch to merge into.
    @State private var base = ""
    /// PR title.
    @State private var title = ""
    /// PR description.
    @State private var prBody = ""
    /// Comma-separated reviewers.
    @State private var reviewers = ""
    /// Open as a draft.
    @State private var isDraft = true
    /// Open the PR in the browser once created.
    @State private var openAfterCreating = true

    /// Commits, diff size and push state for the current base.
    @State private var draft: PullRequestDraft?
    /// Why loading the draft failed.
    @State private var loadError: String?
    /// `true` once the title and body were prefilled, so later base changes don't overwrite edits.
    @State private var didPrefill = false
    /// `true` while creating.
    @State private var isCreating = false
    /// Progress lines while creating.
    @State private var progress: [String] = []
    /// Why creating failed.
    @State private var createError: String?
    /// The form as first prefilled, so an untouched form isn't saved. `nil` when restored from a saved draft.
    @State private var pristine: SavedPullRequestForm?
    /// `true` when the fields came from a saved draft.
    @State private var isRestored = false
    /// `true` once the PR exists, so closing the window doesn't save the form again.
    @State private var didCreate = false

    /// The fields as they'd be saved.
    private var currentForm: SavedPullRequestForm {
        SavedPullRequestForm(
            base: base, title: title, body: prBody, reviewers: reviewers,
            isDraft: isDraft, openAfterCreating: openAfterCreating
        )
    }

    var body: some View {
        HSplitView {
            form
                .frame(minWidth: 440, idealWidth: 520, maxWidth: .infinity, maxHeight: .infinity)
            CommitsPane(draft: draft, loadError: loadError, base: base)
                .frame(minWidth: 240, idealWidth: 300, maxWidth: 420, maxHeight: .infinity)
        }
        .frame(minWidth: 720, maxWidth: .infinity, minHeight: 520, maxHeight: .infinity)
        .navigationTitle("New Pull Request")
        .navigationSubtitle(branch)
        .onAppear {
            guard base.isEmpty else { return }
            if let saved = PullRequestDraftFiles.load(for: branch) {
                restore(saved)
            } else {
                base = store.pullBase(for: node) ?? store.settings.developBranch
            }
        }
        .task(id: base) { await loadDraft() }
        .task(id: currentForm) {
            // Debounced; closing the window saves immediately below.
            try? await Task.sleep(for: .milliseconds(500))
            if !Task.isCancelled { saveForm() }
        }
        .onDisappear { saveForm() }
    }

    /// The editable fields and the buttons.
    private var form: some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    LabeledContent("From") {
                        Text(branch).font(.body.monospaced())
                    }
                    Picker("Into", selection: $base) {
                        ForEach(store.baseCandidates(for: branch), id: \.self) { candidate in
                            Text(candidate).font(.body.monospaced()).tag(candidate)
                        }
                    }
                }
                Section {
                    TextField("Title", text: $title, prompt: Text("Describe the change"))
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Description")
                        TextEditor(text: $prBody)
                            .font(.body.monospaced())
                            .frame(minHeight: 180)
                            .scrollContentBackground(.hidden)
                            .padding(4)
                            .background(.background.secondary, in: .rect(cornerRadius: 6))
                    }
                }
                Section {
                    TextField("Reviewers", text: $reviewers, prompt: Text("login, org/team"))
                    Toggle("Create as draft", isOn: $isDraft)
                    Toggle("Open in browser after creating", isOn: $openAfterCreating)
                } footer: {
                    notes.foregroundStyle(.secondary)
                }
            }
            .formStyle(.grouped)
            .disabled(isCreating)

            Divider()
            footerBar
        }
    }

    /// Push and uncommitted-changes notes.
    @ViewBuilder
    private var notes: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let push = draft?.push {
                if !push.remoteExists {
                    Text("\(push.destination) will be created and pushed first.")
                } else if push.hasDiverged {
                    Text("\(branch) has diverged from \(push.destination). Push it with force-with-lease from Git › Push… first.")
                        .foregroundStyle(.orange)
                } else if push.ahead > 0 {
                    Text("\(push.ahead) unpushed \(push.ahead == 1 ? "commit" : "commits") will be pushed first.")
                }
            }
            if let uncommitted = draft?.uncommittedFiles, uncommitted > 0 {
                Text("\(uncommitted) uncommitted \(uncommitted == 1 ? "file isn't" : "files aren't") included.")
                    .foregroundStyle(.orange)
            }
        }
    }

    /// Progress or error, then Cancel and Create.
    private var footerBar: some View {
        HStack(alignment: .center, spacing: 10) {
            if isCreating {
                ProgressView().controlSize(.small)
                Text(progress.last ?? "Working…").lineLimit(1).foregroundStyle(.secondary)
            } else if let createError {
                Label(createError, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.red)
                    .lineLimit(3)
                    .textSelection(.enabled)
            }
            Spacer()
            if isRestored || pristine.map({ $0 != currentForm }) == true {
                Button("Start Over", action: startOver)
                    .help("Discard the saved title and description and refill them from the commits")
            }
            Button("Cancel") { dismissWindow() }
                .keyboardShortcut(.cancelAction)
            Button(isDraft ? "Create Draft" : "Create Pull Request") { create() }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
                .disabled(!canCreate)
        }
        .padding(12)
    }

    /// Needs a title, a loaded draft with commits, and a branch that hasn't diverged from its remote.
    private var canCreate: Bool {
        guard !isCreating, let draft, !title.trimmingCharacters(in: .whitespaces).isEmpty else { return false }
        return !draft.commits.isEmpty && !draft.push.hasDiverged
    }

    /// Loads commits for the base and prefills the title and body once.
    private func loadDraft() async {
        guard !base.isEmpty else { return }
        loadError = nil
        do {
            let loaded = try await store.pullRequestDraft(for: node, base: base)
            draft = loaded
            if !didPrefill { prefill(from: loaded) }
        } catch is CancellationError {
            return
        } catch {
            draft = nil
            loadError = error.localizedDescription
        }
    }

    /// Fills the title and body from the commits and the repo's PR template.
    private func prefill(from loaded: PullRequestDraft) {
        let subjects = loaded.commits.map(\.subject)
        title = PullRequestRules.defaultTitle(branch: branch, commitSubjects: subjects)
        prBody = loaded.template ?? PullRequestRules.defaultBody(commitSubjects: subjects)
        didPrefill = true
        pristine = currentForm
    }

    /// Puts a saved form back into the fields.
    private func restore(_ saved: SavedPullRequestForm) {
        let candidates = store.baseCandidates(for: branch)
        base = candidates.contains(saved.base) ? saved.base : (store.pullBase(for: node) ?? store.settings.developBranch)
        title = saved.title
        prBody = saved.body
        reviewers = saved.reviewers
        isDraft = saved.isDraft
        openAfterCreating = saved.openAfterCreating
        didPrefill = true
        isRestored = true
    }

    /// Saves the form to disk once it differs from the untouched prefill; deletes the save if it's back to that.
    private func saveForm() {
        guard didPrefill, !didCreate else { return }
        if let pristine, pristine == currentForm {
            PullRequestDraftFiles.remove(for: branch)
        } else {
            PullRequestDraftFiles.save(currentForm, for: branch)
        }
    }

    /// Discards the saved form and refills from the commits.
    private func startOver() {
        PullRequestDraftFiles.remove(for: branch)
        isRestored = false
        reviewers = ""
        isDraft = true
        openAfterCreating = true
        if let draft { prefill(from: draft) } else { didPrefill = false; pristine = nil }
    }

    /// Pushes if needed, creates the PR, then opens it and closes the window.
    private func create() {
        isCreating = true
        createError = nil
        progress = []
        let lines = AsyncStream<String>.makeStream()
        Task { for await line in lines.stream { progress.append(line) } }
        Task {
            defer {
                isCreating = false
                lines.continuation.finish()
            }
            do {
                let url = try await store.createPullRequest(
                    for: node,
                    base: base,
                    title: title.trimmingCharacters(in: .whitespaces),
                    body: prBody,
                    isDraft: isDraft,
                    reviewers: PullRequestRules.reviewers(from: reviewers),
                    onLine: { lines.continuation.yield($0) }
                )
                didCreate = true
                PullRequestDraftFiles.remove(for: branch)
                if openAfterCreating, let url { Launcher.open(url) }
                dismissWindow()
            } catch {
                createError = error.localizedDescription
            }
        }
    }
}

/// The commits and diff size the PR will contain.
private struct CommitsPane: View {
    /// Loaded details, if any.
    let draft: PullRequestDraft?
    /// Why loading failed.
    let loadError: String?
    /// The base being compared against.
    let base: String

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 2) {
                Text(header).font(.headline)
                if let summary = draft?.diffSummary, !summary.isEmpty {
                    Text(summary).font(.caption).foregroundStyle(.secondary)
                }
            }
            .padding(12)
            Divider()
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(.background.secondary)
    }

    /// "3 commits" or a placeholder.
    private var header: String {
        guard let draft else { return "Commits" }
        return "\(draft.commits.count) \(draft.commits.count == 1 ? "commit" : "commits")"
    }

    /// The list, a spinner, or an explanation.
    @ViewBuilder
    private var content: some View {
        if let loadError {
            ContentUnavailableView("Couldn't compare with \(base)", systemImage: "exclamationmark.triangle", description: Text(loadError))
        } else if let draft {
            if draft.commits.isEmpty {
                ContentUnavailableView(
                    "No commits",
                    systemImage: "tray",
                    description: Text("This branch has nothing that isn't on \(base). Commit first.")
                )
            } else {
                List(draft.commits) { commit in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(commit.subject).lineLimit(2)
                        Text(commit.sha).font(.caption.monospaced()).foregroundStyle(.secondary)
                    }
                }
                .scrollContentBackground(.hidden)
            }
        } else {
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

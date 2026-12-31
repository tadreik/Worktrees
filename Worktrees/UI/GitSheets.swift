import SwiftUI

/// Pushes a branch, like Xcode's Push sheet: shows the destination (marked when it will be created) and what will go up.
struct PushSheet: View {
    /// App state.
    let store: WorkspaceStore
    /// The worktree whose branch is pushed.
    let node: WorktreeNode
    /// Dismisses the sheet.
    @Environment(\.dismiss) private var dismiss
    /// The remote comparison, once loaded.
    @State private var plan: PushPlan?
    /// Why loading failed.
    @State private var loadError: String?
    /// Replace the remote branch, for a branch that was rebased after pushing.
    @State private var forceWithLease = false

    var body: some View {
        Form {
            Section {
                LabeledContent("Push local changes to") {
                    if let plan {
                        HStack(spacing: 6) {
                            Text(plan.destination).font(.body.monospaced())
                            if !plan.remoteExists {
                                Text("Create")
                                    .font(.caption.weight(.semibold))
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 1)
                                    .background(.tint.opacity(0.15), in: .capsule)
                                    .foregroundStyle(.tint)
                            }
                        }
                    } else if loadError == nil {
                        ProgressView().controlSize(.small)
                    }
                }
                if let plan { summary(plan) }
                if plan?.hasDiverged == true {
                    Toggle("Force push (with lease)", isOn: $forceWithLease)
                }
            } header: {
                Text("Push \(node.displayName)")
            } footer: {
                footer
            }
            if let loadError {
                Text(loadError).foregroundStyle(.red)
            }
        }
        .formStyle(.grouped)
        .frame(width: 460)
        .task { await load() }
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) {
                Button("Push") {
                    guard let plan else { return }
                    store.push(node, plan: plan, forceWithLease: forceWithLease)
                    dismiss()
                }
                .disabled(!canPush)
            }
        }
    }

    /// One line on what will be pushed.
    @ViewBuilder
    private func summary(_ plan: PushPlan) -> some View {
        let commits = "\(plan.ahead) \(plan.ahead == 1 ? "commit" : "commits")"
        if !plan.remoteExists {
            Text("\(commits) not on \(plan.remote) yet. The remote branch will be created and tracked.")
        } else if plan.isUpToDate {
            Text("Everything is already pushed.")
        } else if plan.isBehindOnly {
            Text("\(plan.destination) has \(plan.behind) newer \(plan.behind == 1 ? "commit" : "commits") and nothing here is new. Pull first.")
                .foregroundStyle(.orange)
        } else if plan.hasDiverged {
            Text("\(commits) to push, but \(plan.destination) has \(plan.behind) \(plan.behind == 1 ? "commit" : "commits") that aren't here, usually because the branch was rebased.")
                .foregroundStyle(.orange)
        } else {
            Text("\(commits) to push.")
        }
    }

    /// Notes on uncommitted changes and force pushing.
    @ViewBuilder
    private var footer: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let changed = node.status?.changedFiles, changed > 0 {
                Text("\(changed) uncommitted \(changed == 1 ? "file stays" : "files stay") local.")
            }
            if forceWithLease {
                Text("Replaces \(plan?.destination ?? "the remote branch"), but only if nobody pushed to it since it was fetched just now.")
            }
        }
        .foregroundStyle(.secondary)
    }

    /// Push is allowed when there's something new and it won't drop remote commits without the force option.
    private var canPush: Bool {
        guard let plan else { return false }
        if !plan.remoteExists { return true }
        if plan.hasDiverged { return forceWithLease }
        return plan.ahead > 0
    }

    /// Loads the plan from the remote.
    private func load() async {
        do {
            plan = try await store.pushPlan(for: node)
        } catch {
            loadError = "Couldn't reach \(store.settings.remote): \(error.localizedDescription)"
        }
    }
}

/// Moves a branch onto a different base branch and retargets its pull request.
struct ChangeBaseSheet: View {
    /// App state.
    let store: WorkspaceStore
    /// The worktree whose branch changes base.
    let node: WorktreeNode
    /// Dismisses the sheet.
    @Environment(\.dismiss) private var dismiss
    /// The new base.
    @State private var newBase = ""
    /// Rebase the branch's own commits onto the new base.
    @State private var moveCommits = true

    var body: some View {
        Form {
            Section {
                LabeledContent("Current base", value: currentBase)
                HStack {
                    TextField("New base", text: $newBase, prompt: Text(store.settings.developBranch))
                        .font(.body.monospaced())
                    Menu {
                        ForEach(candidates, id: \.self) { branch in
                            Button(branch) { newBase = branch }
                        }
                    } label: {
                        Image(systemName: "chevron.up.chevron.down")
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                }
                Toggle("Move this branch's commits onto the new base", isOn: $moveCommits)
            } header: {
                Text("Change base of \(node.displayName)")
            } footer: {
                Text(footer).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .frame(width: 480)
        .onAppear {
            // A merged parent's work is already in develop, so suggest it.
            if case .parentMerged = store.staleStack(for: node) { newBase = store.settings.developBranch }
        }
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) {
                Button("Change base") {
                    store.changeBase(of: node, to: trimmed, moveCommits: moveCommits)
                    dismiss()
                }
                .disabled(trimmed.isEmpty || trimmed == currentBase || trimmed == node.entry.branch)
            }
        }
    }

    /// The new base without surrounding spaces.
    private var trimmed: String { newBase.trimmingCharacters(in: .whitespaces) }

    /// The base the branch has now.
    private var currentBase: String {
        node.entry.branch.flatMap(store.baseBranch(of:)) ?? store.settings.developBranch
    }

    /// Suggestions, without the current base.
    private var candidates: [String] {
        store.baseCandidates(for: node.entry.branch).filter { $0 != currentBase }
    }

    /// Explains what will happen.
    private var footer: String {
        var parts: [String] = []
        if moveCommits {
            parts.append("Rebases only the commits made after \(currentBase) onto the new base. Uncommitted changes are stashed and re-applied; on conflicts, everything is put back as it was.")
        } else {
            parts.append("Only records the new base; commits stay where they are.")
        }
        if let pr = store.pullRequest(for: node), pr.state == .open {
            parts.append("PR #\(pr.number) will be retargeted.")
        }
        return parts.joined(separator: " ")
    }
}

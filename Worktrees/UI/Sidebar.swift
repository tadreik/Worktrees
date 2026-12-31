import SwiftUI

/// Develop card, projects, outside-project lists, and derived data.
struct Sidebar: View {
    /// App state.
    @Bindable var store: WorkspaceStore

    var body: some View {
        List(selection: $store.focusedProject) {
            Section {
                DevelopCard(store: store)
                    .selectionDisabled()
            }

            Section("Projects") {
                ForEach(store.projects) { project in
                    ProjectRow(store: store, project: project)
                        .tag(project.name)
                }
                .onMove { store.moveProjects(fromOffsets: $0, toOffset: $1) }
                Button {
                    store.sheet = .newProject
                } label: {
                    Label("New project", systemImage: "folder.badge.plus")
                }
                .buttonStyle(.borderless)
                .foregroundStyle(.secondary)
                .selectionDisabled()
            }

            Section("Outside projects") {
                outsideRow("Unfiled", systemImage: "tray", count: store.unfiledNodes.count, tint: .secondary) {
                    store.sheet = .unfiled
                }
                outsideRow("Stale", systemImage: "questionmark.folder", count: store.staleEntries.count, tint: .orange) {
                    if !store.staleEntries.isEmpty { store.confirmation = .prune }
                }
                .help(store.staleEntries.map(\.path).joined(separator: "\n"))
                outsideRow("Merged", systemImage: "arrow.triangle.merge", count: store.mergedNodes.count, tint: .purple) {
                    store.sheet = .merged
                }
            }
        }
        .listStyle(.sidebar)
        .safeAreaInset(edge: .bottom) {
            DerivedDataBox(store: store)
                .padding(10)
        }
    }

    /// A tappable row with a count.
    private func outsideRow(_ title: String, systemImage: String, count: Int, tint: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                Label(title, systemImage: systemImage)
                    .foregroundStyle(.primary)
                Spacer()
                Text(count, format: .number)
                    .monospacedDigit()
                    .foregroundStyle(count > 0 ? tint : .secondary)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .selectionDisabled()
    }
}

/// One project folder in the sidebar.
private struct ProjectRow: View {
    /// App state.
    let store: WorkspaceStore
    /// The project.
    let project: ProjectFolder

    var body: some View {
        HStack {
            Label {
                Text(project.name)
            } icon: {
                Image(systemName: "folder.fill")
                    .foregroundStyle(store.color(for: project.name).color)
            }
            Spacer()
            Text(store.nodes(in: project.name).count, format: .number)
                .monospacedDigit()
                .foregroundStyle(.secondary)
        }
        .contextMenu { ProjectMenu(store: store, project: project.name) }
    }
}

/// Actions for a project, shared by the sidebar row and the map node.
struct ProjectMenu: View {
    /// App state.
    let store: WorkspaceStore
    /// Project name.
    let project: String

    var body: some View {
        Button("New worktree…", systemImage: "arrow.triangle.branch") {
            store.sheet = .newBranch(.develop(project: project))
        }
        Button(store.note(for: .project(project)) == nil ? "Add note…" : "Edit note…", systemImage: "note.text.badge.plus") {
            store.sheet = .editNote(.project(project))
        }
        Button("Open note in TextEdit", systemImage: "note.text") { store.openNoteInTextEdit(for: .project(project)) }
        Button("Add link…", systemImage: "link.badge.plus") { store.sheet = .editLink(.project(project), nil) }
        Divider()
        Button("Rename…", systemImage: "pencil") { store.sheet = .renameProject(project) }
        Menu("Color") {
            ForEach(ProjectColor.allCases, id: \.self) { color in
                Button {
                    store.setColor(color, for: project)
                } label: {
                    if store.color(for: project) == color {
                        Label(color.title, systemImage: "checkmark")
                    } else {
                        Text(color.title)
                    }
                }
            }
        }
        Button("Reveal in Finder", systemImage: "folder") {
            Launcher.reveal(store.projectStore.url(for: project).path)
        }
        Divider()
        Button("Delete empty project…", systemImage: "trash", role: .destructive) {
            store.confirmation = .deleteProject(project)
        }
        .disabled(!store.nodes(in: project).isEmpty)
    }
}

/// The pinned develop worktree card.
private struct DevelopCard: View {
    /// App state.
    let store: WorkspaceStore

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label {
                Text(store.settings.developBranch).font(.body.monospaced()).fontWeight(.medium)
            } icon: {
                Image(systemName: "arrow.triangle.branch")
            }
            stateLine
            if let pulled = store.develop.lastPulled {
                Text("Pulled \(pulled, style: .relative) ago · \(store.develop.headSHA ?? "")")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            actions
        }
        .padding(.vertical, 4)
    }

    /// Icon and text for the current state.
    @ViewBuilder
    private var stateLine: some View {
        switch store.develop.state {
        case .unknown:
            Text("Checking…").font(.caption).foregroundStyle(.secondary)
        case .syncing:
            HStack(spacing: 6) {
                ProgressView().controlSize(.mini)
                Text("Pulling…").font(.caption).foregroundStyle(.secondary)
            }
        case .upToDate:
            Label("Up to date", systemImage: "checkmark.circle").font(.caption).foregroundStyle(.green)
        case .behind(let count):
            Label("\(count) \(count == 1 ? "commit" : "commits") behind \(store.settings.remoteDevelopRef)", systemImage: "arrow.down.circle")
                .font(.caption)
                .foregroundStyle(.blue)
                .help("Fetched but not pulled yet. Pulls automatically every 30 minutes, or use Pull now.")
        case .blocked(let reason):
            Label(reason, systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.orange)
        case .failed(let reason):
            Label(reason, systemImage: "xmark.octagon").font(.caption).foregroundStyle(.red).lineLimit(3)
        case .missing:
            Text("No dedicated \(store.settings.developBranch) worktree yet. It'll live at \(store.settings.developWorktreePath).")
                .font(.caption)
                .foregroundStyle(.secondary)
        case .checkedOutElsewhere(let path):
            Text("\(store.settings.developBranch) is checked out at \(path). Switch that worktree to another branch to give \(store.settings.developBranch) its own worktree.")
                .font(.caption)
                .foregroundStyle(.orange)
        }
    }

    /// Buttons for the current state.
    @ViewBuilder
    private var actions: some View {
        if store.develop.state == .missing {
            Button("Create \(store.settings.developBranch) worktree") { store.createDevelopWorktree() }
                .controlSize(.small)
        } else if let node = store.developNode {
            HStack(spacing: 10) {
                iconButton("Pull now", "arrow.down.circle") { Task { await store.syncDevelop() } }
                iconButton("Open in Xcode (fresh)", "hammer") { store.openInXcode(at: node.entry.path) }
                iconButton("Claude in Terminal", "terminal") { store.openClaudeInTerminal(at: node.entry.path) }
                iconButton("Reveal in Finder", "folder") { Launcher.reveal(node.entry.path) }
            }
            if (node.status?.changedFiles ?? 0) > 0 {
                Button("Discard changes…", role: .destructive) { store.requestDiscard(node) }
                    .controlSize(.small)
            }
        }
    }

    /// A compact icon button with a tooltip.
    private func iconButton(_ title: String, _ systemImage: String, action: @escaping () -> Void) -> some View {
        Button(title, systemImage: systemImage, action: action)
            .labelStyle(.iconOnly)
            .buttonStyle(.borderless)
            .help(title)
    }
}

/// DerivedData size and the delete entry point.
private struct DerivedDataBox: View {
    /// App state.
    let store: WorkspaceStore

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Label("Derived data", systemImage: "internaldrive")
                Spacer()
                if !store.hasScannedDerivedData {
                    ProgressView().controlSize(.mini)
                } else {
                    Text(store.derivedDataTotal.formatted(.byteCount(style: .file)))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
            }
            if store.derivedDataOrphaned > 0 {
                Text("\(store.derivedDataOrphaned.formatted(.byteCount(style: .file))) orphaned")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Button("Delete derived data…", systemImage: "trash", role: .destructive) {
                store.sheet = .derivedData
            }
            .buttonStyle(.borderless)
            .foregroundStyle(.red)
            .font(.callout)
        }
        .padding(10)
        .background(.background.secondary, in: .rect(cornerRadius: 10))
    }
}

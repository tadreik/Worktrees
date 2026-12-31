import AppKit
import SwiftUI

/// Node sizes that depend on their text, measured at 1x so the layout can make room before drawing.
enum MapNodeMetrics {
    /// Project node: horizontal padding.
    static let projectPadding: CGFloat = 14
    /// Project node: folder icon column width.
    static let projectIconWidth: CGFloat = 20
    /// Project node: gap between icon and name.
    static let projectIconSpacing: CGFloat = 6
    /// Project node: name font size.
    static let projectNameSize: CGFloat = 15
    /// Project node: worktree count font size.
    static let projectCountSize: CGFloat = 12
    /// Project node: gap between name and count.
    static let projectLineSpacing: CGFloat = 3

    /// Note node width.
    static let noteWidth: CGFloat = 260
    /// Note node padding.
    static let notePadding = CGSize(width: 12, height: 10)
    /// Note node: header font size.
    static let noteHeaderSize: CGFloat = 11
    /// Note node: body font size.
    static let noteBodySize: CGFloat = 11.5
    /// Note node: gap between header and body.
    static let noteSpacing: CGFloat = 4
    /// Longest note shown on the map, in lines; the rest is in the tooltip and the editor.
    static let noteMaxLines = 12

    /// Link node size.
    static let linkSize = CGSize(width: 240, height: 48)

    /// Extra height so small differences between AppKit and SwiftUI text layout never clip a line.
    private static let slack: CGFloat = 4

    /// Project node size, taller when the name wraps.
    static func projectSize(for name: String) -> CGSize {
        let base = TreeLayout.projectSize
        let textWidth = base.width - 2 * projectPadding - projectIconWidth - projectIconSpacing
        let nameHeight = height(of: name, font: .systemFont(ofSize: projectNameSize, weight: .semibold), width: textWidth)
        let countHeight = height(of: "0", font: .systemFont(ofSize: projectCountSize), width: .greatestFiniteMagnitude)
        let content = nameHeight + projectLineSpacing + countHeight + 2 * 12 + slack
        return CGSize(width: base.width, height: max(base.height, content.rounded(.up)))
    }

    /// Note node size for its text, capped at `noteMaxLines`.
    static func noteSize(for text: String) -> CGSize {
        let bodyFont = NSFont.systemFont(ofSize: noteBodySize)
        let textWidth = noteWidth - 2 * notePadding.width
        let cap = height(of: Array(repeating: "X", count: noteMaxLines).joined(separator: "\n"), font: bodyFont, width: textWidth)
        let body = min(height(of: text, font: bodyFont, width: textWidth), cap)
        let header = height(of: "Note", font: .systemFont(ofSize: noteHeaderSize, weight: .semibold), width: .greatestFiniteMagnitude)
        let content = header + noteSpacing + body + 2 * notePadding.height + slack
        return CGSize(width: noteWidth, height: content.rounded(.up))
    }

    /// Height of wrapped text.
    private static func height(of text: String, font: NSFont, width: CGFloat) -> CGFloat {
        let rect = (text.isEmpty ? " " : text as NSString).boundingRect(
            with: CGSize(width: width, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: [.font: font]
        )
        return rect.height.rounded(.up)
    }
}

/// A project's root node on the map. Long names wrap.
struct ProjectNode: View {
    /// Project name.
    let name: String
    /// Number of worktrees.
    let count: Int
    /// Project color.
    let color: Color
    /// Map zoom. Sizes are set in points at 1x and multiplied by this, so text is rendered, not stretched.
    var scale: Double = 1

    var body: some View {
        VStack(alignment: .leading, spacing: MapNodeMetrics.projectLineSpacing * scale) {
            HStack(alignment: .firstTextBaseline, spacing: MapNodeMetrics.projectIconSpacing * scale) {
                Image(systemName: "folder.fill")
                    .frame(width: MapNodeMetrics.projectIconWidth * scale, alignment: .leading)
                Text(name)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .font(.system(size: MapNodeMetrics.projectNameSize * scale, weight: .semibold))
            Text(count == 1 ? "1 worktree" : "\(count) worktrees")
                .font(.system(size: MapNodeMetrics.projectCountSize * scale))
                .opacity(0.8)
        }
        .foregroundStyle(color)
        .padding(.horizontal, MapNodeMetrics.projectPadding * scale)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .background(color.opacity(0.12), in: .rect(cornerRadius: 12 * scale))
        .overlay { RoundedRectangle(cornerRadius: 12 * scale).strokeBorder(color.opacity(0.5), lineWidth: 1) }
        .contentShape(.rect(cornerRadius: 12 * scale))
        .help(name)
    }
}

/// A project's or worktree's note, attached to its node.
struct NoteNode: View {
    /// The note text.
    let text: String
    /// Map zoom.
    var scale: Double = 1

    /// Sticky-note tint.
    private static let tint = Color(red: 0.95, green: 0.75, blue: 0.2)

    var body: some View {
        VStack(alignment: .leading, spacing: MapNodeMetrics.noteSpacing * scale) {
            Label("Note", systemImage: "note.text")
                .font(.system(size: MapNodeMetrics.noteHeaderSize * scale, weight: .semibold))
                .foregroundStyle(.secondary)
            Text(text)
                .font(.system(size: MapNodeMetrics.noteBodySize * scale))
                .foregroundStyle(.primary.opacity(0.9))
                .lineLimit(MapNodeMetrics.noteMaxLines)
                .truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, MapNodeMetrics.notePadding.width * scale)
        .padding(.vertical, MapNodeMetrics.notePadding.height * scale)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background {
            RoundedRectangle(cornerRadius: 8 * scale)
                .fill(.background)
                .overlay { RoundedRectangle(cornerRadius: 8 * scale).fill(Self.tint.opacity(0.14)) }
        }
        .overlay { RoundedRectangle(cornerRadius: 8 * scale).strokeBorder(Self.tint.opacity(0.55), lineWidth: 0.75) }
        .shadow(color: .black.opacity(0.05), radius: 2, y: 1)
        .contentShape(.rect(cornerRadius: 8 * scale))
        .help(text)
    }
}

/// A web link attached to a project or worktree. Clicking opens it in Chrome.
struct LinkNode: View {
    /// The link.
    let link: LinkItem
    /// Project color.
    let color: Color
    /// Map zoom.
    var scale: Double = 1

    var body: some View {
        HStack(spacing: 8 * scale) {
            Image(systemName: "link")
                .font(.system(size: 13 * scale, weight: .semibold))
                .foregroundStyle(color)
                .frame(width: 18 * scale)
            VStack(alignment: .leading, spacing: 1 * scale) {
                Text(link.displayTitle)
                    .font(.system(size: 12.5 * scale, weight: .medium))
                    .lineLimit(1)
                Text(subtitle)
                    .font(.system(size: 11 * scale))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10 * scale)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .background(.background, in: .rect(cornerRadius: 8 * scale))
        .overlay { RoundedRectangle(cornerRadius: 8 * scale).strokeBorder(color.opacity(0.45), lineWidth: 0.75) }
        .shadow(color: .black.opacity(0.05), radius: 2, y: 1)
        .contentShape(.rect(cornerRadius: 8 * scale))
        .pointerStyle(.link)
        .help(link.url.absoluteString)
    }

    /// The URL without its scheme.
    private var subtitle: String {
        let string = link.url.absoluteString
        guard let range = string.range(of: "://") else { return string }
        return String(string[range.upperBound...])
    }
}

/// Actions for a link node.
struct LinkMenu: View {
    /// App state.
    let store: WorkspaceStore
    /// The link.
    let link: LinkItem
    /// What it's attached to.
    let owner: AttachmentOwner

    var body: some View {
        Button("Open in Chrome", systemImage: "arrow.up.right.square") { Launcher.open(link.url) }
        Button("Copy URL", systemImage: "doc.on.doc") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(link.url.absoluteString, forType: .string)
        }
        Button("Edit…", systemImage: "pencil") { store.sheet = .editLink(owner, link) }
        Divider()
        Button("Remove link", systemImage: "trash", role: .destructive) { store.removeLink(link, from: owner) }
    }
}

/// Actions for a note node.
struct NoteMenu: View {
    /// App state.
    let store: WorkspaceStore
    /// The note's project or branch.
    let owner: AttachmentOwner

    var body: some View {
        Button("Edit note…", systemImage: "pencil") { store.sheet = .editNote(owner) }
        Button("Open note in TextEdit", systemImage: "note.text") { store.openNoteInTextEdit(for: owner) }
    }
}

/// A worktree card: branch name and a one-line status. Its note and links are separate nodes.
struct WorktreeCard: View {
    /// The worktree.
    let node: WorktreeNode
    /// Its PR, if any.
    let pullRequest: PullRequestInfo?
    /// Set when its stack parent is merged or closed.
    var staleStack: StaleStack? = nil
    /// Whether it's selected.
    let isSelected: Bool
    /// Map zoom. Sizes are set in points at 1x and multiplied by this, so text is rendered, not stretched.
    var scale: Double = 1

    var body: some View {
        VStack(alignment: .leading, spacing: 4 * scale) {
            Text(node.displayName)
                .font(.system(size: 13 * scale, weight: .medium, design: .monospaced))
                .lineLimit(1)
                .truncationMode(.middle)
            HStack(spacing: 7 * scale) {
                staleBadge
                prBadge
                ciIcon
                dirtyBadge
                aheadBehind
                Spacer(minLength: 0)
            }
            .font(.system(size: 11.5 * scale))
            .foregroundStyle(.secondary)
            .lineLimit(1)
        }
        .padding(.horizontal, 12 * scale)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .background(.background, in: .rect(cornerRadius: 10 * scale))
        .overlay {
            RoundedRectangle(cornerRadius: 10 * scale)
                .strokeBorder(isSelected ? Color.accentColor : Color.secondary.opacity(0.35), lineWidth: isSelected ? 2 : 0.75)
        }
        .shadow(color: .black.opacity(0.06), radius: 2, y: 1)
        .contentShape(.rect(cornerRadius: 10 * scale))
        .help(node.entry.path)
    }

    /// PR number colored by state.
    @ViewBuilder
    private var prBadge: some View {
        if let pr = pullRequest {
            Text(pr.isDraft && pr.state == .open ? "#\(pr.number) draft" : "#\(pr.number)")
                .foregroundStyle(prColor(pr))
        } else if node.entry.branch != nil {
            Text("no PR")
        }
    }

    /// Warning that the stack parent is finished.
    @ViewBuilder
    private var staleBadge: some View {
        if let staleStack {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
                .help(staleStack.message)
                .accessibilityLabel(staleStack.message)
        }
    }

    /// CI result icon.
    @ViewBuilder
    private var ciIcon: some View {
        switch pullRequest?.ci ?? PullRequestInfo.CI.none {
        case .passing: Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
        case .failing: Image(systemName: "xmark.circle.fill").foregroundStyle(.red)
        case .pending: Image(systemName: "clock").foregroundStyle(.orange)
        case .none: EmptyView()
        }
    }

    /// Uncommitted change count.
    @ViewBuilder
    private var dirtyBadge: some View {
        if let changed = node.status?.changedFiles, changed > 0 {
            HStack(spacing: 3) {
                Circle().fill(.orange).frame(width: 6 * scale, height: 6 * scale)
                Text("\(changed) changed")
            }
        }
    }

    /// Ahead/behind the PR base (see `GitStatus.comparedTo`).
    @ViewBuilder
    private var aheadBehind: some View {
        if let status = node.status {
            if status.ahead > 0 { Text("↑\(status.ahead)") }
            if status.behind > 0 { Text("↓\(status.behind)") }
        }
    }

    /// Color for a PR state.
    private func prColor(_ pr: PullRequestInfo) -> Color {
        switch pr.state {
        case .merged: .purple
        case .closed: .red
        case .open: pr.isDraft ? .secondary : .green
        }
    }
}

/// Actions for a worktree, used in the context menu, the popover, and list sheets.
struct WorktreeMenu: View {
    /// App state.
    let store: WorkspaceStore
    /// The worktree.
    let node: WorktreeNode
    /// Runs before every action, for example to dismiss the sheet hosting the menu.
    var willPerform: () -> Void = {}

    var body: some View {
        Button("Claude in Terminal", systemImage: "terminal", action: perform { store.openClaudeInTerminal(at: node.entry.path) })
        Button("Open in Xcode (fresh)", systemImage: "hammer", action: perform { store.openInXcode(at: node.entry.path) })
        Button("Open Terminal", systemImage: "apple.terminal", action: perform { store.openTerminal(at: node.entry.path) })
        Button("Reveal in Finder", systemImage: "folder", action: perform { Launcher.reveal(node.entry.path) })
        if let branch = node.entry.branch {
            Button(store.note(for: node) == nil ? "Add note…" : "Edit note…", systemImage: "note.text.badge.plus", action: perform {
                store.sheet = .editNote(.branch(branch))
            })
            Button("Open note in TextEdit", systemImage: "note.text", action: perform { store.openNoteInTextEdit(for: .branch(branch)) })
            Button("Add link…", systemImage: "link.badge.plus", action: perform { store.sheet = .editLink(.branch(branch), nil) })
        }
        Divider()
        if let stale = store.staleStack(for: node) {
            Button("Move off \(stale.parent)…", systemImage: "exclamationmark.triangle", action: perform {
                store.sheet = .changeBase(node)
            })
        }
        if let branch = node.entry.branch {
            Menu("Git", systemImage: "arrow.triangle.pull") {
                GitMenu(store: store, node: node, branch: branch, perform: perform)
            }
        }
        if node.entry.branch != nil, node.projectName != nil {
            Button("New branch from here…", systemImage: "arrow.triangle.branch", action: perform {
                store.sheet = .newBranch(.stacked(on: node))
            })
        }
        if !node.isProtected {
            Button("Move to project…", systemImage: "folder.badge.gearshape", action: perform { store.sheet = .moveWorktree(node) })
        }
        if node.entry.branch != nil {
            if store.isHidden(node) {
                Button("Show on map", systemImage: "eye", action: perform { store.setHidden(false, node) })
            } else {
                Button("Hide from map", systemImage: "eye.slash", action: perform { store.setHidden(true, node) })
            }
        }
        if node.isRemovable {
            Divider()
            if (node.status?.changedFiles ?? 0) > 0 {
                Button("Discard all changes…", systemImage: "arrow.uturn.backward", role: .destructive, action: perform {
                    store.requestDiscard(node)
                })
            }
            Button("Remove worktree…", systemImage: "trash", role: .destructive, action: perform {
                store.requestRemove(node)
            })
        }
    }

    /// Wraps an action so `willPerform` runs first.
    private func perform(_ action: @escaping () -> Void) -> () -> Void {
        { willPerform(); action() }
    }
}

/// The Git submenu: pull, push, change base, and the pull request.
private struct GitMenu: View {
    /// App state.
    let store: WorkspaceStore
    /// The worktree.
    let node: WorktreeNode
    /// Its branch.
    let branch: String
    /// Wraps actions so the host's `willPerform` runs first.
    let perform: (@escaping () -> Void) -> () -> Void
    /// Opens the pull request window.
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        if let base = store.pullBase(for: node) {
            Button("Pull latest \(base) (rebase)", systemImage: "arrow.down.circle", action: perform { store.pullLatest(node) })
        }
        Button("Pull \(store.settings.remote)/\(branch)", systemImage: "arrow.down.to.line.circle", action: perform { store.pullBranch(node) })
        Button("Push…", systemImage: "arrow.up.circle", action: perform { store.sheet = .push(node) })
        if branch != store.settings.developBranch {
            Button("Change base branch…", systemImage: "arrow.triangle.swap", action: perform { store.sheet = .changeBase(node) })
        }
        Divider()
        let pr = store.pullRequest(for: node)
        if let pr, pr.state == .open, let url = pr.url {
            Button("Open pull request #\(pr.number)", systemImage: "arrow.up.right.square", action: perform { Launcher.open(url) })
        } else if branch != store.settings.developBranch {
            Button("Create pull request…", systemImage: "arrow.triangle.pull", action: perform {
                openWindow(id: PullRequestWindow.id, value: node.entry.path)
            })
            if let pr, let url = pr.url {
                Button("Open \(pr.state == .merged ? "merged" : "closed") pull request #\(pr.number)", systemImage: "arrow.up.right.square", action: perform {
                    Launcher.open(url)
                })
            }
        }
    }
}

/// The click popover: a header with the stack parent, then the actions as rows.
struct WorktreeActionsPopover: View {
    /// App state.
    let store: WorkspaceStore
    /// The worktree.
    let node: WorktreeNode

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(header)
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 8)
                .padding(.bottom, 4)
            if let stale = store.staleStack(for: node) {
                Label(stale.message, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 8)
                    .padding(.bottom, 4)
            }
            Divider().padding(.bottom, 2)
            WorktreeMenu(store: store, node: node)
                .buttonStyle(PopoverRowStyle())
                .labelStyle(PopoverLabelStyle())
        }
        .padding(6)
        .frame(width: 270)
        .simultaneousGesture(TapGesture().onEnded { store.popoverNodeID = nil })
    }

    /// "Stacked on …" or "Based on develop".
    private var header: String {
        guard let branch = node.entry.branch else { return node.entry.path }
        guard let base = store.baseBranch(of: branch) else { return "Base unknown" }
        return base == store.settings.developBranch ? "Based on \(base)" : "Stacked on \(base)"
    }
}

/// Menu-like rows for the popover.
private struct PopoverRowStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        PopoverRow(configuration: configuration)
    }

    /// The row with hover highlight.
    private struct PopoverRow: View {
        /// Button configuration.
        let configuration: ButtonStyleConfiguration
        /// Hover state.
        @State private var isHovered = false

        var body: some View {
            configuration.label
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .foregroundStyle(configuration.role == .destructive ? AnyShapeStyle(.red) : AnyShapeStyle(.primary))
                .background(isHovered ? AnyShapeStyle(.fill.tertiary) : AnyShapeStyle(.clear), in: .rect(cornerRadius: 6))
                .contentShape(.rect)
                .onHover { isHovered = $0 }
        }
    }
}

/// Icon and title with a fixed icon column.
private struct PopoverLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 8) {
            configuration.icon.frame(width: 18)
            configuration.title
        }
    }
}

import CoreGraphics
import SwiftUI

/// Everything the map needs to draw: frames, islands and edges, with saved offsets applied.
struct MapModel {
    /// A connection between two nodes.
    struct Edge: Identifiable {
        /// Parent key.
        var from: String
        /// Child key.
        var to: String
        /// Project color.
        var color: Color
        /// `true` when the child is stacked on another branch (drawn dashed).
        var isStacked: Bool
        /// `true` when the child is a note or link (drawn lighter).
        var isAttachment = false
        /// Identity.
        var id: String { "\(from)->\(to)" }
    }

    /// A link node and what it's attached to.
    struct LinkAttachment {
        /// The link.
        var link: LinkItem
        /// Its project or worktree.
        var owner: AttachmentOwner
        /// The project's color.
        var color: Color
    }

    /// A note node.
    struct NoteAttachment {
        /// The project or branch the note belongs to.
        var owner: AttachmentOwner
        /// The note text.
        var text: String
    }

    /// Node frames by key (project, worktree, note and link keys).
    var frames: [String: CGRect] = [:]
    /// Island outlines by project key.
    var islands: [String: CGRect] = [:]
    /// Member keys of each island, used to move the whole island when dragging its project node.
    var islandMembers: [String: Set<String>] = [:]
    /// Note and link keys attached to each worktree key, which move with it when it's dragged.
    var followers: [String: [String]] = [:]
    /// Edges to draw.
    var edges: [Edge] = []
    /// Project shown at each project key.
    var projects: [String: ProjectFolder] = [:]
    /// Worktree shown at each worktree key.
    var worktrees: [String: WorktreeNode] = [:]
    /// Link shown at each link key.
    var links: [String: LinkAttachment] = [:]
    /// Note shown at each note key.
    var notes: [String: NoteAttachment] = [:]
    /// Canvas size.
    var size: CGSize = .zero

    /// Layout key for a project node.
    static func projectKey(_ name: String) -> String { "project:\(name)" }
    /// Layout key for a link node.
    static func linkKey(_ id: UUID) -> String { "link:\(id.uuidString)" }
    /// Layout key for a branch's note node.
    static func noteKey(_ branch: String) -> String { "note:\(branch)" }
    /// Layout key for a project's note node.
    static func projectNoteKey(_ name: String) -> String { "projectNote:\(name)" }
}

extension WorkspaceStore {
    /// Builds the map from current state.
    var mapModel: MapModel {
        var model = MapModel()
        var islands: [TreeLayout.Island] = []

        for project in projects {
            let key = MapModel.projectKey(project.name)
            let color = color(for: project.name).color
            let members = nodes(in: project.name)
                .filter { !isHidden($0) }
                .sorted { $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending }
            let parents = StackResolver.parents(
                of: members.map { StackResolver.Member(id: $0.id, branch: $0.entry.branch) },
                base: { baseBranch(of: $0) }
            )

            var roots: [String] = []
            var stacked: [String: [String]] = [:]
            var attachments: [String: [String]] = [:]
            var owners: [String: String] = [:]
            var sizes: [String: CGSize] = [:]

            if let note = note(for: .project(project.name)) {
                let noteKey = MapModel.projectNoteKey(project.name)
                model.notes[noteKey] = .init(owner: .project(project.name), text: note)
                sizes[noteKey] = MapNodeMetrics.noteSize(for: note)
                roots.append(noteKey)
                model.edges.append(.init(from: key, to: noteKey, color: color, isStacked: false, isAttachment: true))
            }

            for link in links(for: .project(project.name)) {
                let linkKey = MapModel.linkKey(link.id)
                model.links[linkKey] = .init(link: link, owner: .project(project.name), color: color)
                sizes[linkKey] = MapNodeMetrics.linkSize
                roots.append(linkKey)
                model.edges.append(.init(from: key, to: linkKey, color: color, isStacked: false, isAttachment: true))
            }

            for member in members {
                model.worktrees[member.id] = member
                if let branch = member.entry.branch {
                    var attached: [String] = []
                    if let note = note(for: member) {
                        let noteKey = MapModel.noteKey(branch)
                        model.notes[noteKey] = .init(owner: .branch(branch), text: note)
                        sizes[noteKey] = MapNodeMetrics.noteSize(for: note)
                        attached.append(noteKey)
                    }
                    for link in links(for: .branch(branch)) {
                        let linkKey = MapModel.linkKey(link.id)
                        model.links[linkKey] = .init(link: link, owner: .branch(branch), color: color)
                        sizes[linkKey] = MapNodeMetrics.linkSize
                        attached.append(linkKey)
                    }
                    for child in attached {
                        owners[child] = member.id
                        model.edges.append(.init(from: member.id, to: child, color: color, isStacked: false, isAttachment: true))
                    }
                    if !attached.isEmpty {
                        attachments[member.id] = attached
                        model.followers[member.id] = attached
                    }
                }
                if let parent = parents[member.id] ?? nil {
                    stacked[parent, default: []].append(member.id)
                    model.edges.append(.init(from: parent, to: member.id, color: color, isStacked: true))
                } else {
                    roots.append(member.id)
                    model.edges.append(.init(from: key, to: member.id, color: color, isStacked: false))
                }
            }

            // Notes and links come before stacked branches so they sit next to their worktree.
            let children = attachments.merging(stacked) { $0 + $1 }
            model.projects[key] = project
            islands.append(TreeLayout.Island(
                key: key,
                roots: roots,
                children: children,
                sizes: sizes,
                projectSize: MapNodeMetrics.projectSize(for: project.name),
                owners: owners
            ))
        }

        let offsets = layoutOffsets.mapValues { CGSize(width: $0.x, height: $0.y) }
        let layout = TreeLayout.layout(islands, offsets: offsets)
        for island in islands {
            model.islandMembers[island.key] = TreeLayout.memberKeys(of: island).union([island.key])
        }
        model.frames = layout.frames
        model.islands = layout.islands
        model.size = layout.size
        return model
    }
}

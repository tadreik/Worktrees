import SwiftUI

/// The zoomable, scrollable map of project islands.
struct MapScreen: View {
    /// App state.
    @Bindable var store: WorkspaceStore
    /// Live drag translation per key, in unzoomed map points (a project key moves its whole island).
    @State private var dragging: [String: CGSize] = [:]
    /// Zoom at the start of a pinch.
    @State private var pinchStartZoom: Double?

    var body: some View {
        let map = store.mapModel
        let frames = liveFrames(map)
        let zoom = store.zoom

        ScrollViewReader { proxy in
            ScrollView([.horizontal, .vertical]) {
                // Drawn at the zoomed size rather than scaled afterwards, so text stays sharp at every zoom.
                ZStack(alignment: .topLeading) {
                    scrollAnchors(map, zoom: zoom)
                    canvas(map, frames: frames, zoom: zoom)
                        .frame(width: map.size.width * zoom, height: map.size.height * zoom, alignment: .topLeading)
                }
                .frame(width: map.size.width * zoom, height: map.size.height * zoom, alignment: .topLeading)
            }
            .onChange(of: store.focusedProject) { _, name in
                guard let name else { return }
                withAnimation(.snappy) { proxy.scrollTo(MapModel.projectKey(name), anchor: .topLeading) }
            }
            .onAppear {
                // Coming from the overview with a project picked: the value may not change, so scroll here too.
                guard let name = store.focusedProject else { return }
                DispatchQueue.main.async { proxy.scrollTo(MapModel.projectKey(name), anchor: .topLeading) }
            }
        }
        .background { DotGrid() }
        .gesture(magnify)
        .overlay {
            if store.projects.isEmpty {
                ContentUnavailableView {
                    Label("Create your first project", systemImage: "folder.badge.plus")
                } description: {
                    Text("A project is a folder for related worktrees. Each new worktree starts from the latest \(store.settings.developBranch).")
                } actions: {
                    Button("New project") { store.sheet = .newProject }
                }
            }
        }
        .onTapGesture { store.selectedNodeID = nil }
    }

    /// Pinch to zoom.
    private var magnify: some Gesture {
        MagnifyGesture()
            .onChanged { value in
                let start = pinchStartZoom ?? store.zoom
                pinchStartZoom = start
                store.zoom = min(2, max(0.4, start * value.magnification))
            }
            .onEnded { _ in pinchStartZoom = nil }
    }

    /// Invisible views at each island's scaled origin so `scrollTo` lands correctly at any zoom.
    private func scrollAnchors(_ map: MapModel, zoom: Double) -> some View {
        ForEach(Array(map.islands.keys), id: \.self) { key in
            if let rect = map.islands[key] {
                Color.clear
                    .frame(width: 1, height: 1)
                    .id(key)
                    .position(x: rect.minX * zoom, y: rect.minY * zoom)
            }
        }
    }

    /// Islands, edges and nodes, with map frames scaled by `zoom`.
    private func canvas(_ map: MapModel, frames unscaled: [String: CGRect], zoom: Double) -> some View {
        let frames = unscaled.mapValues { $0.scaled(by: zoom) }
        return ZStack(alignment: .topLeading) {
            ForEach(Array(map.islands.keys), id: \.self) { key in
                let rect = liveOutline(map, island: key, frames: unscaled).scaled(by: zoom)
                RoundedRectangle(cornerRadius: 16 * zoom)
                    .strokeBorder(.tertiary, style: StrokeStyle(lineWidth: 1, dash: [5 * zoom, 4 * zoom]))
                    .frame(width: rect.width, height: rect.height)
                    .position(x: rect.midX, y: rect.midY)
            }

            EdgeLayer(edges: map.edges, frames: frames, zoom: zoom)
                .frame(width: map.size.width * zoom, height: map.size.height * zoom)
                .allowsHitTesting(false)

            ForEach(Array(map.projects.keys), id: \.self) { key in
                if let project = map.projects[key], let frame = frames[key] {
                    ProjectNode(
                        name: project.name,
                        count: store.nodes(in: project.name).count,
                        color: store.color(for: project.name).color,
                        scale: zoom
                    )
                    .frame(width: frame.width, height: frame.height)
                    .contextMenu { ProjectMenu(store: store, project: project.name) }
                    .position(x: frame.midX, y: frame.midY)
                    .gesture(dragGesture(for: key, zoom: zoom))
                }
            }

            ForEach(Array(map.worktrees.keys), id: \.self) { key in
                if let node = map.worktrees[key], let frame = frames[key] {
                    WorktreeCard(
                        node: node,
                        pullRequest: store.pullRequest(for: node),
                        staleStack: store.staleStack(for: node),
                        isSelected: store.selectedNodeID == node.id,
                        scale: zoom
                    )
                    .frame(width: frame.width, height: frame.height)
                    .onTapGesture {
                        store.selectedNodeID = node.id
                        store.popoverNodeID = node.id
                    }
                    .popover(isPresented: popoverBinding(for: node.id), arrowEdge: .bottom) {
                        WorktreeActionsPopover(store: store, node: node)
                    }
                    .contextMenu { WorktreeMenu(store: store, node: node) }
                    .position(x: frame.midX, y: frame.midY)
                    .gesture(dragGesture(for: key, zoom: zoom))
                }
            }

            ForEach(Array(map.notes.keys), id: \.self) { key in
                if let note = map.notes[key], let frame = frames[key] {
                    NoteNode(text: note.text, scale: zoom)
                        .frame(width: frame.width, height: frame.height)
                        .onTapGesture { store.sheet = .editNote(note.owner) }
                        .contextMenu { NoteMenu(store: store, owner: note.owner) }
                        .position(x: frame.midX, y: frame.midY)
                        .gesture(dragGesture(for: key, zoom: zoom))
                }
            }

            ForEach(Array(map.links.keys), id: \.self) { key in
                if let attachment = map.links[key], let frame = frames[key] {
                    LinkNode(link: attachment.link, color: attachment.color, scale: zoom)
                        .frame(width: frame.width, height: frame.height)
                        .onTapGesture { Launcher.open(attachment.link.url) }
                        .contextMenu { LinkMenu(store: store, link: attachment.link, owner: attachment.owner) }
                        .position(x: frame.midX, y: frame.midY)
                        .gesture(dragGesture(for: key, zoom: zoom))
                }
            }
        }
    }

    /// Popover visibility for one node.
    private func popoverBinding(for id: String) -> Binding<Bool> {
        Binding(
            get: { store.popoverNodeID == id },
            set: { if !$0, store.popoverNodeID == id { store.popoverNodeID = nil } }
        )
    }

    /// Dragging a node (or a project's island) and saving its offset on release.
    /// Translations arrive in zoomed points and are stored in map points.
    private func dragGesture(for key: String, zoom: Double) -> some Gesture {
        DragGesture(minimumDistance: 4)
            .onChanged { value in dragging[key] = value.translation.scaled(by: 1 / zoom) }
            .onEnded { value in
                let translation = value.translation.scaled(by: 1 / zoom)
                let saved = store.layoutOffsets[key] ?? Offset(x: 0, y: 0)
                store.setOffset(
                    Offset(x: saved.x + translation.width, y: saved.y + translation.height),
                    for: key
                )
                dragging[key] = nil
            }
    }

    /// An island's outline, following its nodes while one is being dragged.
    private func liveOutline(_ map: MapModel, island key: String, frames: [String: CGRect]) -> CGRect {
        let saved = map.islands[key] ?? .zero
        guard !dragging.isEmpty, let members = map.islandMembers[key] else { return saved }
        return TreeLayout.outline(of: members, in: frames)
    }

    /// Frames with in-progress drags applied.
    private func liveFrames(_ map: MapModel) -> [String: CGRect] {
        guard !dragging.isEmpty else { return map.frames }
        var frames = map.frames
        for (key, translation) in dragging {
            let affected = map.islandMembers[key] ?? Set([key] + (map.followers[key] ?? []))
            for member in affected {
                frames[member] = frames[member]?.offsetBy(dx: translation.width, dy: translation.height)
            }
        }
        return frames
    }
}

/// Curved connectors between nodes.
private struct EdgeLayer: View {
    /// Edges to draw.
    let edges: [MapModel.Edge]
    /// Current frames.
    let frames: [String: CGRect]
    /// Map zoom, which scales line widths.
    let zoom: Double

    var body: some View {
        Canvas { context, _ in
            for edge in edges {
                guard let from = frames[edge.from], let to = frames[edge.to] else { continue }
                context.stroke(
                    path(from: from, to: to),
                    with: .color(edge.color.opacity(edge.isAttachment ? 0.45 : 0.85)),
                    style: StrokeStyle(
                        lineWidth: (edge.isStacked ? 1.6 : edge.isAttachment ? 1 : 1.3) * max(zoom, 0.75),
                        lineCap: .round,
                        dash: edge.isStacked ? [4 * zoom, 3 * zoom] : []
                    )
                )
            }
        }
    }

    /// An S-curve from the right side of one frame to the left side of the other.
    private func path(from: CGRect, to: CGRect) -> Path {
        let start = CGPoint(x: from.maxX, y: from.midY)
        let end = CGPoint(x: to.minX, y: to.midY)
        let bend = max(abs(end.x - start.x) / 2, 12 * zoom)
        var path = Path()
        path.move(to: start)
        path.addCurve(
            to: end,
            control1: CGPoint(x: start.x + bend, y: start.y),
            control2: CGPoint(x: end.x - bend, y: end.y)
        )
        return path
    }
}

/// Subtle dotted background.
private struct DotGrid: View {
    var body: some View {
        Canvas { context, size in
            let spacing: CGFloat = 18
            var y: CGFloat = spacing / 2
            while y < size.height {
                var x: CGFloat = spacing / 2
                while x < size.width {
                    context.fill(Path(ellipseIn: CGRect(x: x, y: y, width: 1.6, height: 1.6)), with: .color(.secondary.opacity(0.25)))
                    x += spacing
                }
                y += spacing
            }
        }
        .background(.background)
    }
}

private extension CGRect {
    /// The rect with its origin and size multiplied by `factor`.
    func scaled(by factor: Double) -> CGRect {
        CGRect(x: minX * factor, y: minY * factor, width: width * factor, height: height * factor)
    }
}

private extension CGSize {
    /// The size multiplied by `factor`.
    func scaled(by factor: Double) -> CGSize {
        CGSize(width: width * factor, height: height * factor)
    }
}

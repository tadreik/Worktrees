import CoreGraphics
import Foundation

/// Lays out project islands, applies saved offsets, and fits each island's outline to its nodes.
nonisolated enum TreeLayout {
    /// One project's tree.
    struct Island: Sendable {
        /// Layout key of the project node.
        var key: String
        /// Worktree keys attached directly to the project node, in order.
        var roots: [String]
        /// Child keys per worktree key, in order.
        var children: [String: [String]]
        /// Card sizes that differ from `nodeSize`, such as note and link nodes.
        var sizes: [String: CGSize] = [:]
        /// Project node size, which grows when its name wraps.
        var projectSize: CGSize = TreeLayout.projectSize
        /// Owner key of each attachment (note or link) whose owner is a worktree. Attachments move with their owner.
        var owners: [String: String] = [:]

        /// The card size for a worktree key.
        func size(of key: String) -> CGSize { sizes[key] ?? TreeLayout.nodeSize }
    }

    /// Computed frames.
    struct Result: Sendable {
        /// Frame of every project and worktree node.
        var frames: [String: CGRect] = [:]
        /// Outline of each island, keyed by project key.
        var islands: [String: CGRect] = [:]
        /// Size of the whole canvas.
        var size: CGSize = .zero
    }

    /// Project node size.
    static let projectSize = CGSize(width: 200, height: 64)
    /// Worktree card size.
    static let nodeSize = CGSize(width: 280, height: 62)
    /// Vertical gap between cards in neighbouring rows.
    static let rowGap: CGFloat = 14
    /// Vertical distance between rows of plain cards.
    static let rowHeight: CGFloat = nodeSize.height + rowGap
    /// Horizontal gap between columns.
    static let columnGap: CGFloat = 44
    /// Padding inside an island outline.
    static let islandPadding: CGFloat = 16
    /// Gap between islands and around the canvas.
    static let margin: CGFloat = 24

    /// Lays out the islands in the given order, stacked vertically.
    ///
    /// - Parameters:
    ///   - offsets: Saved drags. A worktree key moves that card; a project key moves its whole island.
    ///     Card offsets grow the island's outline, and islands are packed by those outlines so they never overlap.
    static func layout(
        _ islands: [Island],
        offsets: [String: CGSize] = [:]
    ) -> Result {
        var result = Result()
        var nextY = margin
        var canvas = CGRect(x: 0, y: 0, width: 600, height: 400)

        for island in islands {
            var frames = treeFrames(island)
            for (key, frame) in frames where key != island.key {
                var offset = offsets[key] ?? .zero
                if let owner = island.owners[key], let ownerOffset = offsets[owner] {
                    offset.width += ownerOffset.width
                    offset.height += ownerOffset.height
                }
                if offset != .zero { frames[key] = frame.offsetBy(dx: offset.width, dy: offset.height) }
            }
            let natural = outline(of: frames.keys, in: frames)

            let islandOffset = offsets[island.key] ?? .zero
            let dx = margin - natural.minX + islandOffset.width
            let dy = nextY - natural.minY + islandOffset.height
            for (key, frame) in frames { result.frames[key] = frame.offsetBy(dx: dx, dy: dy) }
            let placed = natural.offsetBy(dx: dx, dy: dy)
            result.islands[island.key] = placed
            canvas = canvas.union(placed.insetBy(dx: -margin, dy: -margin))

            nextY += natural.height + margin
        }

        result.size = CGSize(width: canvas.maxX, height: canvas.maxY)
        return result
    }

    /// The padded outline around the given nodes.
    static func outline(of keys: some Sequence<String>, in frames: [String: CGRect]) -> CGRect {
        let content = keys.compactMap { frames[$0] }.reduce(CGRect.null) { $0.union($1) }
        guard !content.isNull else { return .zero }
        return content.insetBy(dx: -islandPadding, dy: -islandPadding)
    }

    /// Every key that belongs to an island (its roots and all descendants).
    static func memberKeys(of island: Island) -> Set<String> {
        var keys: Set<String> = []
        var stack = island.roots
        while let key = stack.popLast() {
            guard keys.insert(key).inserted else { continue }
            stack.append(contentsOf: island.children[key] ?? [])
        }
        return keys
    }

    // MARK: Frames

    /// Left-to-right tree, with the project node vertically centered on its roots.
    /// A parent shares its first child's top edge; rows grow to fit taller cards.
    private static func treeFrames(_ island: Island) -> [String: CGRect] {
        var frames: [String: CGRect] = [:]
        var nextY: CGFloat = 0

        func columnX(_ depth: Int) -> CGFloat {
            island.projectSize.width + columnGap + CGFloat(depth - 1) * (nodeSize.width + columnGap)
        }

        @discardableResult
        func place(_ key: String, depth: Int, visiting: Set<String>) -> CGFloat {
            let size = island.size(of: key)
            let kids = (island.children[key] ?? []).filter { !visiting.contains($0) }
            let y: CGFloat
            if kids.isEmpty {
                y = nextY
            } else {
                y = kids.map { place($0, depth: depth + 1, visiting: visiting.union([key])) }[0]
            }
            nextY = max(nextY, y + size.height + rowGap)
            frames[key] = CGRect(origin: CGPoint(x: columnX(depth), y: y), size: size)
            return y
        }

        island.roots.forEach { place($0, depth: 1, visiting: []) }
        let roots = island.roots.compactMap { frames[$0] }
        let centerY = roots.isEmpty ? nodeSize.height / 2 : ((roots.first?.minY ?? 0) + (roots.last?.maxY ?? 0)) / 2
        frames[island.key] = CGRect(
            x: 0,
            y: centerY - island.projectSize.height / 2,
            width: island.projectSize.width,
            height: island.projectSize.height
        )
        return frames
    }
}

import Foundation

/// UI-free rectangle used by `SquarifiedTreemapLayout`.
public struct TreemapRect: Hashable, Sendable {
    public let x: Double
    public let y: Double
    public let width: Double
    public let height: Double

    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }

    public var maxX: Double { x + width }
    public var maxY: Double { y + height }
    public var area: Double { width * height }

    public var isValid: Bool {
        x.isFinite && y.isFinite && width.isFinite && height.isFinite && width > 0 && height > 0
    }
}

/// A positioned treemap tile.
public struct TreemapTile: Identifiable, Hashable, Sendable {
    public let node: DiskTreeNode
    public let rect: TreemapRect
    /// Share of the laid-out total (0...1).
    public let fraction: Double

    public var id: String { node.id }

    public init(node: DiskTreeNode, rect: TreemapRect, fraction: Double) {
        self.node = node
        self.rect = rect
        self.fraction = fraction
    }
}

/// Squarified treemap (Bruls, Huizing & van Wijk) with tail grouping so tiles stay legible.
public struct SquarifiedTreemapLayout: Sendable {
    /// Maximum number of tiles, including the "Other" tile.
    public let maxTileCount: Int
    /// Items below this share of the total are grouped into "Other".
    public let minimumFraction: Double

    public init(maxTileCount: Int = 28, minimumFraction: Double = 0.006) {
        self.maxTileCount = max(2, maxTileCount)
        self.minimumFraction = min(0.5, max(0, minimumFraction))
    }

    /// Groups `nodes` (dropping zero-byte entries) and lays them out inside `bounds`.
    public func layout(nodes: [DiskTreeNode], in bounds: TreemapRect, parentPath: String) -> [TreemapTile] {
        let grouped = group(nodes, parentPath: parentPath)
        let total = grouped.reduce(0.0) { $0 + Double($1.bytes) }
        guard total > 0 else { return [] }
        let rects = Self.squarify(weights: grouped.map { Double($0.bytes) }, in: bounds)
        return zip(grouped, rects).map { node, rect in
            TreemapTile(node: node, rect: rect, fraction: Double(node.bytes) / total)
        }
    }

    /// Keeps the largest items and folds the small tail into one `otherGroup` node.
    /// Returns nodes sorted largest first; the tail is only folded when it has at least two items.
    public func group(_ nodes: [DiskTreeNode], parentPath: String) -> [DiskTreeNode] {
        let sorted = nodes.filter { $0.bytes > 0 }.sorted(by: DiskTreeNode.largestFirst)
        let total = sorted.reduce(0.0) { $0 + Double($1.bytes) }
        guard total > 0 else { return [] }

        var split = sorted.count
        for index in 1..<max(1, sorted.count) {
            if index >= maxTileCount - 1 || Double(sorted[index].bytes) / total < minimumFraction {
                split = index
                break
            }
        }
        // Folding a single item would hide its name for no gain, unless it pushes us past the cap.
        if sorted.count - split < 2 && sorted.count <= maxTileCount {
            return sorted
        }

        let tail = sorted[split...]
        let other = DiskTreeNode(
            id: "other::\(parentPath)",
            name: "Other (\(tail.count) items)",
            path: parentPath,
            bytes: tail.reduce(0) { $0 + $1.bytes },
            itemCount: tail.reduce(0) { $0 + $1.itemCount },
            kind: .otherGroup,
            children: Array(tail)
        )
        return (sorted[..<split] + [other]).sorted(by: DiskTreeNode.largestFirst)
    }

    /// Pure squarified layout. Returns one rect per weight, in input order.
    ///
    /// Rects tile `bounds` exactly (no overlap, no gaps) with areas proportional to the weights.
    /// Non-positive or non-finite weights get a zero-size rect at `bounds`' origin; an invalid
    /// `bounds` yields zero-size rects for everything.
    public static func squarify(weights: [Double], in bounds: TreemapRect) -> [TreemapRect] {
        let empty = TreemapRect(x: bounds.isValid ? bounds.x : 0, y: bounds.isValid ? bounds.y : 0, width: 0, height: 0)
        var result = Array(repeating: empty, count: weights.count)
        guard bounds.isValid else { return result }

        // Lay out largest first for good aspect ratios, then map back to input order.
        let order = weights.indices
            .filter { weights[$0].isFinite && weights[$0] > 0 }
            .sorted { weights[$0] != weights[$1] ? weights[$0] > weights[$1] : $0 < $1 }
        let total = order.reduce(0.0) { $0 + weights[$1] }
        guard total > 0 else { return result }
        let scale = bounds.area / total
        let areas = order.map { weights[$0] * scale }

        var free = bounds
        var start = 0
        while start < order.count {
            let side = min(free.width, free.height)
            var end = start + 1
            var rowArea = areas[start]
            while end < order.count {
                let candidateArea = rowArea + areas[end]
                if worst(areas[start], areas[end], sum: candidateArea, side: side)
                    > worst(areas[start], areas[end - 1], sum: rowArea, side: side) {
                    break
                }
                rowArea = candidateArea
                end += 1
            }

            let isLastRow = end == order.count
            if free.width >= free.height {
                // Column along the left edge, items stacked top to bottom.
                let columnWidth = isLastRow ? free.width : min(free.width, rowArea / free.height)
                var y = free.y
                for k in start..<end {
                    let height = k == end - 1 ? free.maxY - y : free.height * areas[k] / rowArea
                    result[order[k]] = TreemapRect(x: free.x, y: y, width: columnWidth, height: max(0, height))
                    y += height
                }
                free = TreemapRect(x: free.x + columnWidth, y: free.y, width: free.width - columnWidth, height: free.height)
            } else {
                // Row along the top edge, items left to right.
                let rowHeight = isLastRow ? free.height : min(free.height, rowArea / free.width)
                var x = free.x
                for k in start..<end {
                    let width = k == end - 1 ? free.maxX - x : free.width * areas[k] / rowArea
                    result[order[k]] = TreemapRect(x: x, y: free.y, width: max(0, width), height: rowHeight)
                    x += width
                }
                free = TreemapRect(x: free.x, y: free.y + rowHeight, width: free.width, height: free.height - rowHeight)
            }
            start = end
        }
        return result
    }

    /// Worst aspect ratio in a row whose largest area is `largest`, smallest `smallest`, total `sum`.
    private static func worst(_ largest: Double, _ smallest: Double, sum: Double, side: Double) -> Double {
        let sideSquared = side * side
        let sumSquared = sum * sum
        return max(sideSquared * largest / sumSquared, sumSquared / (sideSquared * smallest))
    }
}

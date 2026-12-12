import Foundation

/// The items behind an "N smaller items" tile. They stay the parent's children.
/// Zooming in filters that list; it does not copy the tree.
public enum AggregateActions {
    /// Reveal and Trash apply to a real item. The aggregate tile has no URL.
    public static func path(store: NodeStore, id: UInt32, displayRoot: String) -> String? {
        if TileFold.isRemainder(id) || TileFold.isFiles(id) || id == 0 { return nil }
        guard store.rootID != 0 else { return nil }
        return store.path(of: id, displayRoot: displayRoot)
    }

    public static func canRevealOrTrash(id: UInt32) -> Bool {
        !TileFold.isRemainder(id) && !TileFold.isFiles(id) && id != 0
    }

    /// Bar and hover copy for an aggregate. The path is the parent folder, and the kind is a group.
    public static func statusCopy(store: NodeStore, id: UInt32, count: Int, displayRoot: String) -> (title: String, kind: String, parentPath: String)? {
        guard TileFold.isRemainder(id) || TileFold.isFiles(id) else { return nil }
        let parent = TileFold.isFiles(id) ? TileFold.filesParent(id) : TileFold.remainderParent(id)
        let shown = max(count, 1)
        let noun = TileFold.isFiles(id) ? "files" : "smaller items"
        return (
            title: "\(shown) \(noun)",
            kind: "Group of \(shown) items",
            parentPath: store.path(of: parent, displayRoot: displayRoot)
        )
    }
}

public enum AggregateTreemap {
    public static func members(
        store: NodeStore,
        parent: UInt32,
        excluded: Set<UInt32>,
        metric: SizeMetric,
        skipLooseFiles: Bool
    ) -> [UInt32] {
        var ranked: [(id: UInt32, bytes: UInt64, name: String)] = []
        store.forEachChild(parent) { child in
            if excluded.contains(child) { return }
            let flags = store.flags(child)
            if flags.contains(.trashed) { return }
            if skipLooseFiles, !flags.contains(.directory), !flags.contains(.foldedAggregate) { return }
            let bytes = store.bytes(child, metric)
            if bytes == 0 { return }
            ranked.append((child, bytes, store.name(of: child)))
        }
        ranked.sort { lhs, rhs in
            if lhs.bytes != rhs.bytes { return lhs.bytes > rhs.bytes }
            if lhs.name != rhs.name { return lhs.name < rhs.name }
            return lhs.id < rhs.id
        }
        return ranked.map(\.id)
    }

    /// Direct children of `parent` that a visible tile already represents.
    public static func representedChildren(
        store: NodeStore,
        parent: UInt32,
        visibleIDs: [UInt32]
    ) -> [UInt32] {
        let visible = Set(visibleIDs.filter { !TileFold.isRemainder($0) && !TileFold.isFiles($0) })
        var matched: [UInt32] = []
        store.forEachChild(parent) { child in
            if visible.contains(child) {
                matched.append(child)
                return
            }
            for id in visible where store.isDescendant(id, of: child) {
                matched.append(child)
                break
            }
        }
        return matched.sorted()
    }

    public static func breadcrumb(
        store: NodeStore,
        stack: [UInt32],
        counts: [UInt32: Int]
    ) -> [String] {
        guard let first = stack.first else { return [] }
        var names: [String]
        if TileFold.isRemainder(first) {
            names = store.chain(to: TileFold.remainderParent(first)).map { store.name(of: $0) }
            names.append(title(first, counts: counts))
        } else {
            names = store.chain(to: first).map { store.name(of: $0) }
        }
        for id in stack.dropFirst() {
            if TileFold.isRemainder(id) {
                names.append(title(id, counts: counts))
            } else if !TileFold.isFiles(id) {
                names.append(store.name(of: id))
            }
        }
        return names
    }

    public static func title(_ id: UInt32, counts: [UInt32: Int]) -> String {
        let count = counts[id] ?? 0
        return "\(max(count, 1)) smaller items"
    }

    /// Lay the grouped items out. Anything that does not fit is one nested aggregate.
    public static func build(
        store: NodeStore,
        parent: UInt32,
        generation: Int,
        excluded: Set<UInt32>,
        skipLooseFiles: Bool,
        width: Double,
        height: Double,
        metric: SizeMetric
    ) -> TreemapLayout {
        let ids = members(
            store: store, parent: parent, excluded: excluded,
            metric: metric, skipLooseFiles: skipLooseFiles
        )
        let options = TreemapOptions.browsing(metric: metric, zoomed: true)
        let rootID = TileFold.aggregateID(parent: parent, generation: generation)
        guard width > 1, height > 1, !ids.isEmpty else {
            return TreemapLayout(nodes: [], childIndex: [], root: 0, options: options)
        }
        let total = ids.reduce(UInt64(0)) { $0 + store.bytes($1, metric) }
        let minArea = options.minTileWidth * options.minTileHeight
        let capacity = max(1, Int(floor((width * height) / max(minArea, 1))))
        let limit = max(1, min(options.maxTiles - 1, capacity - 1, ids.count))
        let shown: [UInt32]
        let folded: [UInt32]
        if ids.count > limit {
            shown = Array(ids.prefix(limit))
            folded = Array(ids.dropFirst(limit))
        } else {
            shown = ids
            folded = []
        }
        var items = shown.map { Squarify.Item(id: $0, weight: Double(store.bytes($0, metric))) }
        let nestedID = TileFold.aggregateID(parent: parent, generation: generation + 1)
        let foldedBytes = folded.reduce(UInt64(0)) { $0 + store.bytes($1, metric) }
        if !folded.isEmpty, foldedBytes > 0 {
            items.append(Squarify.Item(id: nestedID, weight: Double(foldedBytes)))
        }
        let boxes = Squarify.layout(items: items, x: 0, y: 0, width: width, height: height, gap: options.gap)
        var nodes: [TreemapNode] = []
        let rootLabel = "\(ids.count) smaller items"
        nodes.append(TreemapNode(
            id: rootID, x: 0, y: 0, width: width, height: height,
            header: 0, childStart: 0, childCount: boxes.count, showsLabel: false, depth: 0,
            isRemainder: true, isDepthCapped: false, foldedCount: ids.count,
            headerTitle: "", sizeBytes: total, label: rootLabel
        ))
        var childIndex: [Int] = []
        childIndex.reserveCapacity(boxes.count)
        for box in boxes {
            let nested = box.id == nestedID
            let bytes = nested ? foldedBytes : store.bytes(box.id, metric)
            let label = nested ? "\(folded.count) smaller items" : store.name(of: box.id)
            let shows = LabelFit.fits(
                name: label, sizeText: ByteFormat.bytes(bytes),
                tileWidth: box.width, tileHeight: box.height, header: 0
            )
            let index = nodes.count
            nodes.append(TreemapNode(
                id: box.id, x: box.x, y: box.y, width: box.width, height: box.height,
                header: 0, childStart: 0, childCount: 0, showsLabel: shows, depth: 1,
                isRemainder: nested, isDepthCapped: !nested && store.isDirectory(box.id),
                foldedCount: nested ? folded.count : 0,
                headerTitle: "", sizeBytes: bytes, label: label
            ))
            childIndex.append(index)
        }
        var layout = TreemapLayout(nodes: nodes, childIndex: childIndex, root: 0, options: options)
        layout.index = TileGrid.build(nodes: layout.nodes, root: 0)
        return layout
    }
}

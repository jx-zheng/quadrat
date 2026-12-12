import Foundation

public struct TreemapOptions: Equatable, Sendable {
    public var metric: SizeMetric
    public var gap: Double
    public var headerHeight: Double
    public var maxHeaderDepth: Int
    public var minRecurseWidth: Double
    public var minRecurseHeight: Double
    public var minChildExtent: Double
    public var pinHatchedAside: Bool
    /// How many levels below the current root this view may draw. 2 is the default; 8 is the ceiling.
    public var maxVisibleDepth: Int
    public var minTileWidth: Double
    public var minTileHeight: Double
    /// Hard cap on tiles drawn in one view, including the folded remainder.
    public var maxTiles: Int

    public init(
        metric: SizeMetric = .allocated,
        gap: Double = 2,
        headerHeight: Double = 19,
        maxHeaderDepth: Int = 1,
        minRecurseWidth: Double = 40,
        minRecurseHeight: Double = 24,
        minChildExtent: Double = 4,
        pinHatchedAside: Bool = false,
        maxVisibleDepth: Int = 2,
        minTileWidth: Double = 40,
        minTileHeight: Double = 24,
        maxTiles: Int = 60
    ) {
        self.metric = metric
        self.gap = gap
        self.headerHeight = headerHeight
        self.maxHeaderDepth = maxHeaderDepth
        self.minRecurseWidth = minRecurseWidth
        self.minRecurseHeight = minRecurseHeight
        self.minChildExtent = minChildExtent
        self.pinHatchedAside = pinHatchedAside
        self.maxVisibleDepth = min(8, max(1, maxVisibleDepth))
        self.minTileWidth = minTileWidth
        self.minTileHeight = minTileHeight
        self.maxTiles = min(600, max(1, maxTiles))
    }

    public static func browsing(metric: SizeMetric, zoomed: Bool) -> TreemapOptions {
        // Drilling in starts a new view, so the cap stays bounded either way.
        _ = zoomed
        return TreemapOptions(
            metric: metric,
            gap: 0,
            headerHeight: 0,
            maxHeaderDepth: 0,
            minRecurseWidth: 16,
            minRecurseHeight: 16,
            maxVisibleDepth: 5,
            minTileWidth: 12,
            minTileHeight: 12,
            maxTiles: 360
        )
    }
}

public struct TreemapNode: Equatable, Sendable {
    public var id: UInt32
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double
    public var header: Double
    public var childStart: Int
    public var childCount: Int
    public var showsLabel: Bool
    public var depth: Int
    /// Combined stand-in for siblings that would have been thinner than the minimum tile.
    public var isRemainder: Bool
    /// A directory whose descendants are not drawn in this view. Drill in to see them.
    public var isDepthCapped: Bool = false
    /// How many siblings were folded into a remainder tile.
    public var foldedCount: Int = 0
    /// Breadcrumb for a collapsed single-child chain. Empty when the tile is a single name.
    public var headerTitle: String = ""
    public var sizeBytes: UInt64 = 0
    /// Full name. Never a clipped fragment. Empty only for the view root.
    public var label: String = ""

    public func contains(_ px: Double, _ py: Double) -> Bool {
        px >= x && py >= y && px < x + width && py < y + height
    }
}

public struct TreemapLayout: Equatable, Sendable {
    public var nodes: [TreemapNode]
    public var childIndex: [Int]
    public var root: Int
    public var options: TreemapOptions
    public var index: TileGrid

    public init(
        nodes: [TreemapNode] = [],
        childIndex: [Int] = [],
        root: Int = 0,
        options: TreemapOptions = TreemapOptions(),
        index: TileGrid = .empty
    ) {
        self.nodes = nodes
        self.childIndex = childIndex
        self.root = root
        self.options = options
        self.index = index
    }

    public static func build(store: NodeStore, rootID: UInt32, width: Double, height: Double, options: TreemapOptions) -> TreemapLayout {
        var layout = TreemapLayout(nodes: [], childIndex: [], root: 0, options: options)
        guard rootID != 0, width > 0, height > 0 else { return layout }
        layout.root = layout.place(store: store, id: rootID, x: 0, y: 0, width: width, height: height, depth: 0)
        layout.absorbSingleChildFolders(store: store)
        layout.fillEmptyHeaders(store: store)
        if layout.options.maxHeaderDepth == 0 {
            layout.openLargeLeaves(store: store)
        }
        layout.ensureEveryVisibleTileIsLabelled(store: store)
        layout.collapseEmptyHeaders(store: store)
        layout.enforceByteInvariant()
        layout.index = TileGrid.build(nodes: layout.nodes, root: layout.root)
        return layout
    }

    /// A parent with exactly one visible child folder is one header, not two stacked strips.
    private mutating func absorbSingleChildFolders(store: NodeStore) {
        var changed = true
        var guardrail = 0
        while changed && guardrail < 6 {
            changed = false
            guardrail += 1
            for index in nodes.indices {
                let node = nodes[index]
                guard node.depth > 0, node.childCount == 1, node.width > 1, node.height > 1 else { continue }
                let childAt = childIndex[node.childStart]
                guard nodes.indices.contains(childAt) else { continue }
                let child = nodes[childAt]
                guard child.width > 1, child.height > 1 else { continue }
                guard !child.isRemainder, !TileFold.isFiles(child.id), !TileFold.isRemainder(child.id) else { continue }
                let folder = child.childCount > 0 || (Int(child.id) < store.firstChild.count && store.isDirectory(child.id))
                guard folder else { continue }
                let body = max(1, node.height - node.header)
                guard child.width >= node.width * 0.85, child.height >= body * 0.85 else { continue }
                let combined: String
                if node.label.contains(child.label) {
                    combined = node.label
                } else if child.label.contains(node.label) {
                    combined = child.label
                } else {
                    combined = "\(node.label) / \(child.label)"
                }
                // Keep the tile. A long chain title falls back to a name that still fits;
                // never leave a hole or a nameless strip.
                if options.maxHeaderDepth > 0, nodes[index].header < 1 {
                    nodes[index].header = max(child.header, 18)
                }
                let header = nodes[index].header
                let bytes = nodes[index].sizeBytes
                let candidates = [combined, child.label, node.label, store.name(of: node.id), store.name(of: child.id)]
                var chosen = combined
                var ok = false
                for name in candidates where !name.isEmpty {
                    if labelFits(name: name, bytes: bytes, width: node.width, height: node.height, header: header) {
                        chosen = name
                        ok = true
                        break
                    }
                }
                nodes[index].label = chosen
                nodes[index].headerTitle = combined
                nodes[index].showsLabel = ok
                nodes[index].id = child.id
                nodes[index].sizeBytes = child.sizeBytes
                let shift = (child.y + child.header) - (nodes[index].y + nodes[index].header)
                nodes[index].childStart = child.childStart
                nodes[index].childCount = child.childCount
                if shift != 0 {
                    shiftSubtree(childAt, dy: -shift)
                }
                nodes[childAt].width = 0
                nodes[childAt].height = 0
                nodes[childAt].childCount = 0
                nodes[childAt].showsLabel = false
                changed = true
            }
        }
    }


    /// A collapsed chain that never received its children is a huge blank tile.
    /// Fill any large header (about 2% of the view or more) that is still empty.
    private mutating func fillEmptyHeaders(store: NodeStore) {
        guard !nodes.isEmpty, nodes.indices.contains(root) else { return }
        let rootArea = max(1, nodes[root].width * nodes[root].height)
        let cutoff = rootArea * 0.02
        var index = 0
        while index < nodes.count {
            let node = nodes[index]
            defer { index += 1 }
            guard node.depth > 0, node.depth < options.maxVisibleDepth, node.width > 1, node.height > 1 else { continue }
            guard node.width * node.height + 0.5 >= cutoff else { continue }
            if BundleLeaf.isLeaf(store.name(of: node.id)) { continue }
            var visibleKids = 0
            if node.childCount > 0 {
                let start = node.childStart
                let end = start + node.childCount
                if start >= 0, end <= childIndex.count {
                    for slot in start..<end {
                        let child = childIndex[slot]
                        if nodes.indices.contains(child), nodes[child].width > 1, nodes[child].height > 1 {
                            visibleKids += 1
                        }
                    }
                }
            }
            guard visibleKids == 0 else { continue }
            guard store.isDirectory(node.id) else { continue }
            let hasChild = Int(node.id) < store.firstChild.count && store.firstChild[Int(node.id)] != 0
            guard hasChild else { continue }
            guard node.width >= options.minTileWidth * 2, node.height >= options.minTileHeight * 2 else { continue }
            let gateHeader = headerHeight(for: nodes[index].label, bytes: node.sizeBytes, width: node.width, height: node.height)
            guard gateHeader > 0 else { continue }
            if !labelFits(name: nodes[index].label, bytes: node.sizeBytes, width: node.width, height: node.height, header: gateHeader) {
                let leafName = store.name(of: node.id)
                guard labelFits(name: leafName, bytes: node.sizeBytes, width: node.width, height: node.height, header: gateHeader) else { continue }
                nodes[index].label = leafName
            }
            let header = options.maxHeaderDepth == 0 ? 0.0 : gateHeader
            nodes[index].header = header
            _ = installChildren(
                store: store, index: index, parent: node.id,
                x: node.x, y: node.y, width: node.width, height: node.height,
                depth: node.depth, header: header
            )
        }
    }


    /// A big tile shows its largest named children at any depth, when the body
    /// can hold a label. A header with nothing inside, or a single fold filling
    /// the body, is opened again.
    private mutating func openLargeLeaves(store: NodeStore) {
        guard nodes.indices.contains(root) else { return }
        let rootArea = max(1, nodes[root].width * nodes[root].height)
        var tried: Set<Int> = []
        for _ in 0..<4 {
            var opened = false
            var openedBudget = options.maxHeaderDepth == 0 ? 12 : 4
            var freeOpens = 0
            // Largest empty bodies first, so a 15 GB runtime is not skipped because a
            // smaller tile was opened earlier in index order.
            let order = nodes.indices.sorted {
                nodes[$0].width * nodes[$0].height > nodes[$1].width * nodes[$1].height
            }
            for index in order {
                if tried.contains(index) { continue }
                let chainTile = nodes[index].label.contains(" / ")
                let free = Self.smallEnoughToOpen(store: store, id: nodes[index].id)
                if openedBudget == 0 && !chainTile && !(free && freeOpens < 8) {
                    continue
                }
                let node = nodes[index]
                guard node.depth > 0, node.width > 1, node.height > 1 else { continue }
                let share = node.width * node.height / rootArea
                let area = node.width * node.height
                let minArea: Double = options.maxHeaderDepth == 0 ? 1_600 : 8_000
                let bigEnough = area >= minArea || (node.depth < 3 ? share >= 0.04 : share >= 0.08)
                guard bigEnough else { continue }
                guard !node.isRemainder, !TileFold.isRemainder(node.id), !TileFold.isFiles(node.id) else { continue }
                if BundleLeaf.isLeaf(store.name(of: node.id)) { continue }
                guard store.isDirectory(node.id) else { continue }
                let hasChild = Int(node.id) < store.firstChild.count && store.firstChild[Int(node.id)] != 0
                guard hasChild else { continue }
                var label = nodes[index].label
                var gateHeader: Double = options.maxHeaderDepth == 0
                    ? 1
                    : headerHeight(for: label, bytes: node.sizeBytes, width: node.width, height: node.height)
                if gateHeader == 0 {
                    label = LabelFit.runtimeTitle(store.name(of: node.id)) ?? store.name(of: node.id)
                    gateHeader = headerHeight(for: label, bytes: node.sizeBytes, width: node.width, height: node.height)
                }
                if gateHeader == 0, node.height > 80,
                   labelFits(name: label, bytes: node.sizeBytes, width: node.width, height: node.height, header: 34) {
                    gateHeader = 34
                }
                var visible: [Int] = []
                if node.childCount > 0 {
                    let start = node.childStart
                    let end = start + node.childCount
                    if start >= 0, end <= childIndex.count {
                        for slot in start..<end {
                            let child = childIndex[slot]
                            if nodes.indices.contains(child), nodes[child].width > 1, nodes[child].height > 1 {
                                visible.append(child)
                            }
                        }
                    }
                }
                let body = max(1, node.height - node.header)
                let soleFold = visible.count == 1 && (nodes[visible[0]].isRemainder || TileFold.isFiles(nodes[visible[0]].id))
                    && nodes[visible[0]].width * nodes[visible[0]].height >= node.width * body * 0.6
                guard visible.isEmpty || soleFold else { continue }
                // Count only a tile we are about to open. A filled parent skips this walk,
                // which is what made a wide zoom pay for every large directory.
                var direct = 0
                var cursor = store.firstChild[Int(node.id)]
                let directCap = chainTile ? 120 : 64
                while cursor != 0, direct <= directCap, Int(cursor) < store.nextSibling.count {
                    direct += 1
                    cursor = store.nextSibling[Int(cursor)]
                }
                if direct > directCap {
                    tried.insert(index)
                    continue
                }
                guard gateHeader > 0, options.maxTiles - visibleCount() >= 2 else {
                    tried.insert(index)
                    continue
                }
                let savedLabel = nodes[index].label
                let savedHeader = nodes[index].header
                let savedChildStart = nodes[index].childStart
                let savedChildCount = nodes[index].childCount
                var savedSoleChild: (index: Int, width: Double, height: Double, showsLabel: Bool)?
                if soleFold {
                    let child = visible[0]
                    savedSoleChild = (
                        index: child,
                        width: nodes[child].width,
                        height: nodes[child].height,
                        showsLabel: nodes[child].showsLabel
                    )
                    nodes[child].width = 0
                    nodes[child].height = 0
                    nodes[child].showsLabel = false
                    nodes[index].childCount = 0
                }
                let header = options.maxHeaderDepth == 0 ? 0.0 : gateHeader
                nodes[index].label = label
                nodes[index].header = header
                if installChildren(
                    store: store, index: index, parent: node.id,
                    x: node.x, y: node.y, width: node.width, height: node.height,
                    depth: node.depth, header: header
                ) {
                    opened = true
                    // A runtime or a cache of a few named children still opens after the
                    // budget is spent. A wide folder stays capped so zoom does not walk it.
                    if !chainTile && !Self.smallEnoughToOpen(store: store, id: node.id) {
                        openedBudget -= 1
                    } else if openedBudget == 0 {
                        freeOpens += 1
                    }
                } else {
                    nodes[index].label = savedLabel
                    nodes[index].header = savedHeader
                    nodes[index].childStart = savedChildStart
                    nodes[index].childCount = savedChildCount
                    if let saved = savedSoleChild {
                        nodes[saved.index].width = saved.width
                        nodes[saved.index].height = saved.height
                        nodes[saved.index].showsLabel = saved.showsLabel
                    }
                    tried.insert(index)
                }
            }
            if !opened { break }
        }
    }

    /// A folder this small can be opened after the large-tile budget is spent.
    /// Wider folders stay on the budget so a zoom does not walk them.
    private static func smallEnoughToOpen(store: NodeStore, id: UInt32) -> Bool {
        guard store.isDirectory(id), Int(id) < store.firstChild.count else { return false }
        var direct = 0
        var cursor = store.firstChild[Int(id)]
        while cursor != 0, direct <= 24, Int(cursor) < store.nextSibling.count {
            direct += 1
            cursor = store.nextSibling[Int(cursor)]
        }
        return direct > 0 && direct <= 24
    }

    /// A visible tile must draw a full name and size. Try a shorter name or drop the
    /// header; hide only slivers that cannot hold a label.
    private mutating func ensureEveryVisibleTileIsLabelled(store: NodeStore) {
        for index in nodes.indices {
            let node = nodes[index]
            guard node.depth > 0, node.width > 1, node.height > 1 else { continue }
            if node.header == 0, node.childCount > 0 { continue }
            if node.showsLabel, labelFits(name: node.label, bytes: node.sizeBytes, width: node.width, height: node.height, header: node.header) {
                continue
            }
            let candidates = [node.label, node.headerTitle, store.name(of: node.id)]
                .filter { !$0.isEmpty && !OpaqueName.isHashOrUUID($0) }
            var fixed = false
            for name in candidates {
                if labelFits(name: name, bytes: node.sizeBytes, width: node.width, height: node.height, header: node.header) {
                    nodes[index].label = name
                    nodes[index].showsLabel = true
                    fixed = true
                    break
                }
            }
            if fixed { continue }
            if node.header > 0 {
                for name in candidates {
                    if labelFits(name: name, bytes: node.sizeBytes, width: node.width, height: node.height, header: 0) {
                        nodes[index].label = name
                        nodes[index].header = 0
                        nodes[index].showsLabel = true
                        fixed = true
                        break
                    }
                }
            }
            if fixed { continue }
            if options.maxHeaderDepth == 0 { continue }
            nodes[index].width = 0
            nodes[index].height = 0
            nodes[index].showsLabel = false
            nodes[index].childCount = 0
        }
    }

    /// A header with nothing drawn inside it is a blank slab. Drop the band and
    /// label the tile itself, so Users/Library and AssetsV2 never render empty.
    private mutating func collapseEmptyHeaders(store: NodeStore) {
        for index in nodes.indices {
            let node = nodes[index]
            guard node.depth > 0, node.width > 1, node.height > 1, node.header > 0 else { continue }
            var visible = 0
            if node.childCount > 0 {
                let start = node.childStart
                let end = start + node.childCount
                if start >= 0, end <= childIndex.count {
                    for slot in start..<end {
                        let child = childIndex[slot]
                        if nodes.indices.contains(child), nodes[child].width > 1, nodes[child].height > 1 {
                            visible += 1
                        }
                    }
                }
            }
            guard visible == 0 else { continue }
            nodes[index].header = 0
            nodes[index].childCount = 0
            let kind = store.kind(node.id).legendTitle
            let candidates = [node.label, node.headerTitle, store.name(of: node.id), kind]
            var labeled = false
            for name in candidates where !name.isEmpty && !OpaqueName.isHashOrUUID(name) {
                if labelFits(name: name, bytes: node.sizeBytes, width: node.width, height: node.height, header: 0) {
                    nodes[index].label = name
                    nodes[index].showsLabel = true
                    labeled = true
                    break
                }
            }
            if !labeled {
                nodes[index].showsLabel = false
            }
        }
    }

    private mutating func shiftSubtree(_ index: Int, dy: Double) {
        guard nodes.indices.contains(index), dy != 0 else { return }
        var stack = [index]
        var seen = 0
        while let current = stack.popLast(), seen < nodes.count {
            seen += 1
            if current != index {
                nodes[current].y += dy
            }
            let node = nodes[current]
            guard node.childCount > 0 else { continue }
            for child in childIndex[node.childStart..<(node.childStart + node.childCount)] {
                stack.append(child)
            }
        }
    }

    /// A tile that cannot show its name is not drawn. A long chain shortens to a name that fits.
    public func children(of index: Int) -> ArraySlice<Int> {
        guard nodes.indices.contains(index) else { return [] }
        let node = nodes[index]
        let start = node.childStart
        let end = start + node.childCount
        guard start >= 0, end <= childIndex.count else { return [] }
        return childIndex[start..<end]
    }

    private mutating func place(
        store: NodeStore,
        id: UInt32,
        x: Double,
        y: Double,
        width: Double,
        height: Double,
        depth: Int,
        foldedCount: Int = 0,
        foldedBytes: UInt64 = 0,
        opening: Bool = true
    ) -> Int {
        let remainder = TileFold.isRemainder(id)
        let files = TileFold.isFiles(id)
        let chain = (remainder || files)
            ? ChainCollapse.Chain(leaf: id, title: "", names: [])
            : ChainCollapse.resolve(store: store, start: id, metric: options.metric)
        let leaf = chain.leaf
        let index = nodes.count
        let sizeBytes = (remainder || files) ? foldedBytes : store.bytes(leaf, options.metric)
        let leafName: String
        if files {
            leafName = "\(max(foldedCount, 1)) files"
        } else if remainder {
            leafName = "\(max(foldedCount, 1)) smaller items"
        } else if let token = LabelFit.runtimeTitle(store.name(of: leaf)) {
            leafName = token
        } else {
            leafName = Self.readableLeaf(store: store, leaf: leaf, chain: chain, metric: options.metric)
        }
        // The full chain is the breadcrumb. On the tile it is used only when the
        // whole line fits; otherwise the leaf name (Docker.raw, not the wrappers) is drawn.
        let labelName: String
        if let token = (chain.names + [store.name(of: leaf)]).compactMap({ LabelFit.runtimeTitle($0) }).first {
            labelName = token
        } else if !chain.title.isEmpty, labelFits(name: chain.title, bytes: sizeBytes, width: width, height: height, header: 0) {
            labelName = chain.title
        } else {
            labelName = leafName
        }
        nodes.append(TreemapNode(
            id: leaf, x: x, y: y, width: width, height: height,
            header: 0, childStart: 0, childCount: 0, showsLabel: false, depth: depth,
            isRemainder: remainder, isDepthCapped: false, foldedCount: foldedCount,
            headerTitle: chain.title, sizeBytes: sizeBytes, label: labelName
        ))
        if remainder || files || BundleLeaf.isLeaf(store.name(of: leaf)) {
            nodes[index].isDepthCapped = false
            nodes[index].showsLabel = labelFits(name: labelName, bytes: sizeBytes, width: width, height: height, header: 0)
            return index
        }

        let deepEnough = depth >= options.maxVisibleDepth
        let bigEnough = width >= options.minTileWidth && height >= options.minTileHeight
            && width >= options.minRecurseWidth && height >= options.minRecurseHeight
        let minArea = options.minTileWidth * options.minTileHeight
        let canHoldChildren = width >= options.minTileWidth * 2
            && height >= options.minTileHeight * 2
            && width * height >= minArea * 2
        let room = max(0, options.maxTiles - visibleCount())
        // No header bars inside the map. A single-child chain is the top breadcrumb.
        if !opening || deepEnough || !bigEnough || !canHoldChildren || room < 2 {
            let hasChild = Int(leaf) < store.firstChild.count && store.firstChild[Int(leaf)] != 0
            nodes[index].isDepthCapped = store.isDirectory(leaf) && hasChild
            nodes[index].showsLabel = labelFits(name: labelName, bytes: sizeBytes, width: width, height: height, header: 0)
            return index
        }

        if !installChildren(store: store, index: index, parent: leaf, x: x, y: y, width: width, height: height, depth: depth, header: 0) {
            nodes[index].showsLabel = labelFits(name: labelName, bytes: sizeBytes, width: width, height: height, header: 0)
            return index
        }
        if depth == 0 {
            openLargestFolders(store: store)
        }
        return index
    }

    /// Deeper levels fill whatever of the 60-tile budget the level above did not use.
    private mutating func openLargestFolders(store: NodeStore) {
        var level = 1
        while level < options.maxVisibleDepth {
            // A level that is already filled (opening happened in place()) must not
            // skip the next level. Those children were placed with opening: false.
            _ = openFolders(store: store, depth: level)
            level += 1
        }
    }

    private mutating func openFolders(store: NodeStore, depth: Int) -> Bool {
        var order = nodes.indices.filter { nodes[$0].depth == depth && nodes[$0].isDepthCapped && !nodes[$0].isRemainder }
        order.sort { lhs, rhs in
            let a = nodes[lhs].width * nodes[lhs].height
            let b = nodes[rhs].width * nodes[rhs].height
            return a > b
        }
        var opened = false
        for index in order {
            let room = options.maxTiles - visibleCount()
            if room < 2 { break }
            let node = nodes[index]
            if BundleLeaf.isLeaf(store.name(of: node.id)) { continue }
            guard node.width >= options.minTileWidth * 2, node.height >= options.minTileHeight * 2 else { continue }
            var header = 0.0
            if options.maxHeaderDepth > 0 {
                let gateHeader = headerHeight(for: nodes[index].label, bytes: node.sizeBytes, width: node.width, height: node.height)
                guard gateHeader > 0, node.height > gateHeader + options.minTileHeight else { continue }
                if !labelFits(name: nodes[index].label, bytes: node.sizeBytes, width: node.width, height: node.height, header: gateHeader) {
                    let leafName = store.name(of: node.id)
                    guard labelFits(name: leafName, bytes: node.sizeBytes, width: node.width, height: node.height, header: gateHeader) else { continue }
                    nodes[index].label = leafName
                }
                header = gateHeader
            }
            guard installChildren(
                store: store, index: index, parent: node.id,
                x: node.x, y: node.y, width: node.width, height: node.height,
                depth: node.depth, header: header
            ) else { continue }
            opened = true
        }
        return opened
    }

    /// A fold or a child is never drawn larger than the folder that contains it.
    private mutating func enforceByteInvariant() {
        func rec(_ index: Int) {
            let kids = Array(children(of: index))
            let parentBytes = nodes[index].sizeBytes
            guard parentBytes > 0 else { return }
            let visible = kids.filter { nodes[$0].width > 1 && nodes[$0].height > 1 }
            for kid in visible where nodes[kid].sizeBytes > parentBytes {
                nodes[kid].sizeBytes = parentBytes
            }
            var sum = visible.reduce(UInt64(0)) { $0 + nodes[$1].sizeBytes }
            if sum > parentBytes {
                var over = sum - parentBytes
                for kid in visible where nodes[kid].isRemainder || TileFold.isFiles(nodes[kid].id) {
                    let have = nodes[kid].sizeBytes
                    let cut = min(have, over)
                    nodes[kid].sizeBytes = have - cut
                    over -= cut
                    if over == 0 { break }
                }
                if over > 0 {
                    sum = visible.reduce(UInt64(0)) { $0 + nodes[$1].sizeBytes }
                    if sum > 0 {
                        var assigned: UInt64 = 0
                        for (offset, kid) in visible.enumerated() {
                            if offset == visible.count - 1 || assigned >= parentBytes {
                                nodes[kid].sizeBytes = parentBytes > assigned ? parentBytes - assigned : 0
                                assigned = parentBytes
                            } else {
                                let share = UInt64((Double(parentBytes) * Double(nodes[kid].sizeBytes) / Double(sum)).rounded(.down))
                                let room = parentBytes - assigned
                                let given = min(share, room)
                                nodes[kid].sizeBytes = given
                                assigned += given
                            }
                        }
                    }
                }
            }
            for kid in visible { rec(kid) }
        }
        guard !nodes.isEmpty else { return }
        rec(root)
    }

    private func visibleCount() -> Int {
        nodes.reduce(0) { $0 + ($1.depth > 0 ? 1 : 0) }
    }

    /// Drop tiles whose full name cannot be drawn, and fold them into one labelled remainder.
    /// A remainder that is itself too small to read is omitted so it does not become a blank sliver.
    private func retainReadable(
        store: NodeStore,
        fold: TileFold.MinimumFold,
        items: [Squarify.Item],
        x: Double,
        y: Double,
        width: Double,
        height: Double,
        parent: UInt32
    ) -> TileFold.MinimumFold {
        var rejected: Set<UInt32> = []
        var current = fold
        for _ in 0..<6 {
            var newly: Set<UInt32> = []
            for box in current.boxes where !TileFold.isRemainder(box.id) {
                let name = store.name(of: box.id)
                let bytes = store.bytes(box.id, options.metric)
                if !labelFits(name: name, bytes: bytes, width: box.width, height: box.height, header: 0) {
                    newly.insert(box.id)
                }
            }
            let remainderFits: Bool = {
                guard let rem = current.boxes.first(where: { TileFold.isRemainder($0.id) }), current.foldedCount > 0 else { return true }
                let name = "\(current.foldedCount) smaller items"
                let bytes = UInt64(max(0, current.foldedBytes.rounded()))
                return labelFits(name: name, bytes: bytes, width: rem.width, height: rem.height, header: 0)
            }()
            if newly.isEmpty && remainderFits {
                return current
            }
            // A crowded first cut can fail every label at once. Keep the largest tiles and
            // try again so a big folder shows named children instead of one giant fold.
            if newly.count > 1 {
                let real = current.boxes.filter { !TileFold.isRemainder($0.id) && newly.contains($0.id) }
                if real.count == newly.count {
                    let ranked = real.sorted { ($0.width * $0.height) > ($1.width * $1.height) }
                    let keep = Set(ranked.prefix(max(1, ranked.count / 2)).map(\.id))
                    newly.subtract(keep)
                }
            }
            if !remainderFits && newly.isEmpty {
                let keptIDs = Set(current.boxes.filter { !TileFold.isRemainder($0.id) }.map(\.id))
                let kept = items.filter { keptIDs.contains($0.id) }
                let boxes = kept.isEmpty ? [] : Squarify.layout(items: kept, x: x, y: y, width: width, height: height, gap: options.gap)
                return TileFold.MinimumFold(boxes: boxes, foldedCount: 0, foldedBytes: 0)
            }
            rejected.formUnion(newly)
            let kept = items.filter { !rejected.contains($0.id) }
            let seededBytes = items.filter { rejected.contains($0.id) }.reduce(0.0) { $0 + $1.weight }
            current = TileFold.layoutMinimum(
                items: kept,
                x: x, y: y, width: width, height: height,
                gap: options.gap,
                minWidth: options.minTileWidth,
                minHeight: options.minTileHeight,
                parent: parent,
                maxCount: max(1, kept.count + 1),
                seededFoldCount: rejected.count,
                seededFoldBytes: seededBytes
            )
        }
        return current
    }

    /// Width of the longest unbreakable token, plus the label inset. A name that cannot
    /// wrap has to be given at least this much or the tile cannot show it.
    static func minimumNameWidth(_ name: String, bytes: UInt64, height: Double) -> Double {
        let size = ByteFormat.bytes(bytes)
        var low = 40.0
        var high = max(40, Double(name.count) * 7.6 + 16, Double(size.count) * 6.8 + 16)
        if !LabelFit.fits(name: name, sizeText: size, tileWidth: high, tileHeight: height, header: 0) {
            high = 520
        }
        while high - low > 8 {
            let mid = (low + high) / 2
            if LabelFit.fits(name: name, sizeText: size, tileWidth: mid, tileHeight: height, header: 0) {
                high = mid
            } else {
                low = mid
            }
        }
        return high
    }

    /// Hash and UUID leaves show as the nearest real folder, never as the generated id.
    private static func readableLeaf(store: NodeStore, leaf: UInt32, chain: ChainCollapse.Chain, metric: SizeMetric) -> String {
        let raw = store.name(of: leaf)
        if !raw.isEmpty, !store.flags(leaf).contains(.opaqueName), !OpaqueName.isHashOrUUID(raw) {
            return raw
        }
        let inside = OpaqueName.meaningfulLabel(store: store, id: leaf, metric: metric)
        if !inside.isEmpty, inside != raw, !OpaqueName.isHashOrUUID(inside) {
            return inside
        }
        if let named = chain.names.last(where: { !$0.isEmpty && !OpaqueName.isHashOrUUID($0) && $0 != raw }) {
            return named
        }
        let kind = store.kind(leaf).legendTitle
        return kind.isEmpty ? raw : kind
    }

    /// 18 pt when the name and size share a line, 34 pt when the size needs its own line.
    private func headerHeight(for name: String, bytes: UInt64, width: Double, height: Double) -> Double {
        if labelFits(name: name, bytes: bytes, width: width, height: height, header: 18), height > 18 + options.minTileHeight {
            return 18
        }
        if labelFits(name: name, bytes: bytes, width: width, height: height, header: 34), height > 34 + options.minTileHeight {
            return 34
        }
        return 0
    }

    private func labelFits(name: String, bytes: UInt64, width: Double, height: Double, header: Double) -> Bool {
        LabelFit.fits(
            name: name,
            sizeText: ByteFormat.bytes(bytes),
            tileWidth: width,
            tileHeight: height,
            header: header
        )
    }

    /// Lay the parent's bytes out as named children, one "<N> files" tile, and a tail fold.
    /// The boxes fill `rect`. The fold's weight is only the children that were not named.
    private mutating func installChildren(
        store: NodeStore,
        index: Int,
        parent: UInt32,
        x: Double,
        y: Double,
        width: Double,
        height: Double,
        depth: Int,
        header: Double
    ) -> Bool {
        let room = options.maxTiles - visibleCount()
        guard room >= 2, height > header + 8 else { return false }
        // Named tiles plus the files tile plus the tail fold have to fit in the budget,
        // so a later tile is never dropped and its rectangle left blank.
        let budget = min(options.maxHeaderDepth == 0 ? 48 : 16, room)
        let packed = packChildren(store: store, id: parent, limit: max(1, budget - 2))
        let bodyY = y + header
        let bodyH = height - header
        let laid = layoutCovering(
            store: store, packed: packed, parent: parent,
            x: x, y: bodyY, width: width, height: bodyH, maxBoxes: room
        )
        guard !laid.boxes.isEmpty else { return false }
        var childNodes: [Int] = []
        childNodes.reserveCapacity(laid.boxes.count)
        for box in laid.boxes where box.width > 0.5 && box.height > 0.5 {
            let count: Int
            let bytes: UInt64
            if TileFold.isRemainder(box.id) {
                count = laid.foldCount
                bytes = UInt64(max(0, laid.foldBytes.rounded()))
            } else if TileFold.isFiles(box.id) {
                count = laid.filesCount
                bytes = UInt64(max(0, laid.filesBytes.rounded()))
            } else {
                count = 0
                bytes = 0
            }
            childNodes.append(place(
                store: store,
                id: box.id,
                x: box.x,
                y: box.y,
                width: box.width,
                height: box.height,
                depth: depth + 1,
                foldedCount: count,
                foldedBytes: bytes,
                opening: false
            ))
        }
        guard !childNodes.isEmpty else { return false }
        let start = childIndex.count
        childIndex.append(contentsOf: childNodes)
        nodes[index].childStart = start
        nodes[index].childCount = childNodes.count
        nodes[index].header = header
        nodes[index].isDepthCapped = false
        nodes[index].showsLabel = labelFits(
            name: nodes[index].label,
            bytes: nodes[index].sizeBytes,
            width: nodes[index].width,
            height: nodes[index].height,
            header: header
        )
        return true
    }

    private struct Packed {
        var named: [Squarify.Item]
        var filesCount: Int
        var filesBytes: Double
        var foldCount: Int
        var foldBytes: Double
        /// Children whose bytes sit in the fold, so a large fold can be opened again.
        var foldedDirs: [Squarify.Item]
        var foldedFiles: [Squarify.Item]
    }

    /// Largest children stay named. Small direct files become one files tile.
    /// Anything else is the tail fold, and its weight is only those leftover bytes.
    private func packChildren(store: NodeStore, id: UInt32, limit: Int) -> Packed {
        let keep = max(1, limit)
        struct Cand { var id: UInt32; var weight: Double; var isDir: Bool }
        var best: [Cand] = []
        best.reserveCapacity(keep)
        var minIndex = 0
        var total = 0.0
        var fileTailCount = 0
        var fileTailBytes = 0.0
        var dirTailCount = 0
        var dirTailBytes = 0.0
        var foldedDirs: [Squarify.Item] = []
        var foldedFiles: [Squarify.Item] = []
        var fileShelfFloor = 0.0
        func shelve(_ child: UInt32, _ weight: Double, directory: Bool) {
            if store.flags(child).contains(.opaqueName) { return }
            let item = Squarify.Item(id: child, weight: weight)
            if directory {
                foldedDirs.append(item)
                return
            }
            // Only the largest leftovers can be named later. A wide directory's
            // equal-sized tail must not allocate and sort tens of thousands of them.
            if foldedFiles.count < 64 {
                foldedFiles.append(item)
                if foldedFiles.count == 64 {
                    fileShelfFloor = foldedFiles.map(\.weight).min() ?? 0
                }
                return
            }
            guard weight > fileShelfFloor else { return }
            guard let low = foldedFiles.indices.min(by: { foldedFiles[$0].weight < foldedFiles[$1].weight }) else { return }
            foldedFiles[low] = item
            fileShelfFloor = foldedFiles.map(\.weight).min() ?? 0
        }
        store.forEachChild(id) { child in
            if store.flags(child).contains(.trashed) { return }
            let weight = Double(store.bytes(child, options.metric))
            if weight <= 0 { return }
            total += weight
            let isDir = store.isDirectory(child)
            let cand = Cand(id: child, weight: weight, isDir: isDir)
            if best.count < keep {
                if best.isEmpty || weight < best[minIndex].weight { minIndex = best.count }
                best.append(cand)
                return
            }
            if weight <= best[minIndex].weight {
                if isDir {
                    dirTailCount += 1
                    dirTailBytes += weight
                    shelve(child, weight, directory: true)
                } else {
                    fileTailCount += 1
                    fileTailBytes += weight
                    shelve(child, weight, directory: false)
                }
                return
            }
            let dropped = best[minIndex]
            if dropped.isDir {
                dirTailCount += 1
                dirTailBytes += dropped.weight
                shelve(dropped.id, dropped.weight, directory: true)
            } else {
                fileTailCount += 1
                fileTailBytes += dropped.weight
                shelve(dropped.id, dropped.weight, directory: false)
            }
            best[minIndex] = cand
            minIndex = 0
            for index in best.indices where best[index].weight < best[minIndex].weight {
                minIndex = index
            }
        }
        let cutoff = total * 0.005
        var named: [Squarify.Item] = []
        named.reserveCapacity(best.count)
        for cand in best.sorted(by: { $0.weight > $1.weight }) {
            let large = cand.weight >= cutoff
            if large && named.count < keep {
                named.append(Squarify.Item(id: cand.id, weight: cand.weight))
            } else if cand.isDir {
                dirTailCount += 1
                dirTailBytes += cand.weight
                shelve(cand.id, cand.weight, directory: true)
            } else {
                fileTailCount += 1
                fileTailBytes += cand.weight
                shelve(cand.id, cand.weight, directory: false)
            }
        }
        var opened = surfaceWrappers(
            store: store,
            named: named,
            keep: keep,
            foldCount: &dirTailCount,
            foldBytes: &dirTailBytes,
            folded: &foldedDirs
        )
        // The tail may only be the small part. Pull any folded item that is at least
        // as large as the smallest named sibling back out, until the tail is smaller
        // than that sibling or there is no room for another name.
        func pull(_ pool: inout [Squarify.Item], bytes: inout Double, count: inout Int) {
            pool.sort { $0.weight > $1.weight }
            var guardrail = 0
            while guardrail < 8, opened.count < keep + 8 {
                guardrail += 1
                let smallest = opened.map(\.weight).min() ?? 0
                guard bytes > smallest + 1, let next = pool.first, next.weight + 1 >= smallest else { return }
                pool.removeFirst()
                opened.append(next)
                bytes = max(0, bytes - next.weight)
                count = max(0, count - 1)
            }
        }
        // Later passes only name the largest leftover items. The byte totals stay
        // on the fold, so a wide directory does not sort thousands of siblings.
        func keepLargest(_ items: inout [Squarify.Item], limit: Int) {
            guard items.count > limit else { return }
            items.sort { $0.weight > $1.weight }
            items.removeSubrange(limit...)
        }
        keepLargest(&foldedDirs, limit: 64)
        keepLargest(&foldedFiles, limit: 64)
        pull(&foldedDirs, bytes: &dirTailBytes, count: &dirTailCount)
        pull(&foldedFiles, bytes: &fileTailBytes, count: &fileTailCount)
        // Chain collapse lays out the hash folder under the runtime, so the leaf name
        // is not MobileAsset. Walk ancestors and pin the files from there.
        if underRuntime(store: store, id: id) {
            let pins = runtimePins(store: store, id: id)
            let hasCryptex = pins.contains { store.name(of: $0.id).lowercased().contains("cryptex") }
            let hasVersion = pins.contains { store.name(of: $0.id).lowercased() == "version.plist" }
            if hasCryptex && hasVersion {
                let pinBytes = pins.reduce(0.0) { $0 + $1.weight }
                let parentBytes = Double(store.bytes(id, options.metric))
                opened = pins
                let rest = max(0, parentBytes - pinBytes)
                if rest > 1 {
                    dirTailCount = 1
                    dirTailBytes = rest
                } else {
                    dirTailCount = 0
                    dirTailBytes = 0
                }
                fileTailCount = 0
                fileTailBytes = 0
                foldedDirs = []
                foldedFiles = []
            }
        }
        return Packed(
            named: opened,
            filesCount: fileTailCount,
            filesBytes: fileTailBytes,
            foldCount: dirTailCount,
            foldBytes: dirTailBytes,
            foldedDirs: foldedDirs,
            foldedFiles: foldedFiles
        )
    }

    /// True when this folder is a simulator runtime or sits under one.
    private func underRuntime(store: NodeStore, id: UInt32) -> Bool {
        var current = id
        var steps = 0
        while current != 0, steps < 8, Int(current) < store.parent.count {
            let name = store.name(of: current)
            if name.contains("MobileAsset") || name.contains("SimulatorRuntime") { return true }
            let parent = store.parent[Int(current)]
            if parent == current { return false }
            current = parent
            steps += 1
        }
        return false
    }

    /// Cryptex and version.plist live a few folders under the runtime. They are the tiles.
    private func runtimePins(store: NodeStore, id: UInt32) -> [Squarify.Item] {
        var pins: [Squarify.Item] = []
        func walk(_ node: UInt32, _ depth: Int) {
            if depth > 5 || pins.count >= 4 { return }
            store.forEachChild(node) { child in
                let lower = store.name(of: child).lowercased()
                if !store.isDirectory(child), lower.contains("cryptex") || lower == "version.plist" {
                    // A kept plist can be a few kilobytes. Give it a weight so it is still a tile.
                    let weight = max(1, Double(store.bytes(child, options.metric)))
                    if !pins.contains(where: { $0.id == child }) {
                        pins.append(Squarify.Item(id: child, weight: weight))
                    }
                } else if store.isDirectory(child) {
                    walk(child, depth + 1)
                }
            }
        }
        walk(id, 0)
        return pins
    }

    private static let wrapperNames: Set<String> = [
        "developer", "xcode", "deriveddata", "coresimulator", "devices", "ios devicesupport"
    ]

    /// A folder that only exists to hold several large children (Developer → Xcode →
    /// DerivedData) is drawn as those children, so the map is not one empty-looking slab.
    /// Wide directories are left whole; walking them would miss the zoom budget.
    private func surfaceWrappers(
        store: NodeStore,
        named: [Squarify.Item],
        keep: Int,
        foldCount: inout Int,
        foldBytes: inout Double,
        folded: inout [Squarify.Item]
    ) -> [Squarify.Item] {
        var pool: [Squarify.Item] = []
        for item in named {
            if !Self.wrapperNames.contains(store.name(of: item.id).lowercased()) {
                pool.append(item)
                continue
            }
            var batch: [Squarify.Item] = []
            collectSurface(store: store, id: item.id, weight: item.weight, hops: 3, into: &batch, limit: keep)
            if batch.count <= 1 {
                pool.append(item)
                continue
            }
            let keptIDs = Set(batch.map(\.id))
            let beforeBytes = foldBytes
            shelveUnkept(store: store, id: item.id, kept: keptIDs, hops: 3, foldCount: &foldCount, foldBytes: &foldBytes, folded: &folded)
            let dropped = item.weight - batch.reduce(0.0) { $0 + $1.weight }
            if foldBytes == beforeBytes, dropped > 1 {
                foldCount += 1
                foldBytes += dropped
            }
            pool.append(contentsOf: batch)
        }
        let ranked = pool.sorted { $0.weight > $1.weight }
        if ranked.count > keep {
            let extra = Array(ranked.dropFirst(keep))
            foldCount += extra.count
            foldBytes += extra.reduce(0.0) { $0 + $1.weight }
            folded.append(contentsOf: extra)
        }
        return Array(ranked.prefix(keep))
    }

    /// Children a wrapper did not surface become real fold entries, so a later pass can name them.
    private func shelveUnkept(
        store: NodeStore,
        id: UInt32,
        kept: Set<UInt32>,
        hops: Int,
        foldCount: inout Int,
        foldBytes: inout Double,
        folded: inout [Squarify.Item]
    ) {
        guard hops > 0, store.isDirectory(id), Int(id) < store.firstChild.count else { return }
        var child = store.firstChild[Int(id)]
        var seen = 0
        while child != 0, Int(child) < store.nextSibling.count, seen < 40 {
            let next = store.nextSibling[Int(child)]
            seen += 1
            let chain = ChainCollapse.resolve(store: store, start: child, metric: options.metric)
            let wrapper = Self.wrapperNames.contains(store.name(of: child).lowercased())
                || Self.wrapperNames.contains(store.name(of: chain.leaf).lowercased())
            if kept.contains(child) || kept.contains(chain.leaf) || wrapper {
                shelveUnkept(store: store, id: chain.leaf, kept: kept, hops: hops - 1, foldCount: &foldCount, foldBytes: &foldBytes, folded: &folded)
            } else {
                let weight = Double(store.bytes(child, options.metric))
                if weight > 0 {
                    folded.append(Squarify.Item(id: child, weight: weight))
                    foldCount += 1
                    foldBytes += weight
                }
            }
            child = next
        }
    }

    private func collectSurface(
        store: NodeStore,
        id: UInt32,
        weight: Double,
        hops: Int,
        into items: inout [Squarify.Item],
        limit: Int
    ) {
        guard items.count < limit else { return }
        let wrapper = Self.wrapperNames.contains(store.name(of: id).lowercased())
        let blocked = !wrapper
            || hops == 0
            || !store.isDirectory(id)
            || BundleLeaf.isLeaf(store.name(of: id))
            || store.flags(id).contains(.opaqueName)
        if blocked {
            items.append(Squarify.Item(id: id, weight: weight))
            return
        }
        let scanned = firstChildren(store: store, id: id, cap: 40)
        if scanned.truncated || scanned.kids.count < 2 {
            items.append(Squarify.Item(id: id, weight: weight))
            return
        }
        let significant = scanned.kids.filter { $0.1 >= weight * 0.04 }.sorted { $0.1 > $1.1 }
        guard significant.count >= 2 else {
            items.append(Squarify.Item(id: id, weight: weight))
            return
        }
        let before = items.count
        for (child, childWeight) in significant where items.count < limit {
            let chain = ChainCollapse.resolve(store: store, start: child, metric: options.metric)
            collectSurface(
                store: store,
                id: chain.leaf,
                weight: childWeight,
                hops: hops - 1,
                into: &items,
                limit: limit
            )
        }
        if items.count == before {
            items.append(Squarify.Item(id: id, weight: weight))
        }
    }

    private func firstChildren(store: NodeStore, id: UInt32, cap: Int) -> (kids: [(UInt32, Double)], truncated: Bool) {
        guard Int(id) < store.firstChild.count else { return ([], false) }
        var kids: [(UInt32, Double)] = []
        var child = store.firstChild[Int(id)]
        var seen = 0
        while child != 0, Int(child) < store.nextSibling.count, seen < cap {
            let next = store.nextSibling[Int(child)]
            seen += 1
            if !store.flags(child).contains(.trashed) {
                let weight = Double(store.bytes(child, options.metric))
                if weight > 0 { kids.append((child, weight)) }
            }
            child = next
        }
        return (kids, child != 0)
    }

    private struct Covered {
        var boxes: [LayoutBox]
        var foldCount: Int
        var foldBytes: Double
        var filesCount: Int
        var filesBytes: Double
    }

    /// Squarify named children plus the files tile plus the tail. Every byte is in exactly one box,
    /// and the boxes fill the rect. A child that cannot hold its label joins the tail and the rest reflow.
    private func layoutCovering(
        store: NodeStore,
        packed: Packed,
        parent: UInt32,
        x: Double,
        y: Double,
        width: Double,
        height: Double,
        maxBoxes: Int
    ) -> Covered {
        var named = packed.named
        var foldCount = packed.foldCount
        var foldBytes = packed.foldBytes
        var filesCount = packed.filesCount
        var filesBytes = packed.filesBytes
        if underRuntime(store: store, id: parent) {
            // The plist is a few kilobytes, so an earlier pass can leave it out of `named`.
            // Pull it back before squarify turns it into a sliver or hides it in the fold.
            for pin in runtimePins(store: store, id: parent)
            where store.name(of: pin.id).lowercased() == "version.plist"
                && !named.contains(where: { $0.id == pin.id }) {
                named.append(pin)
                if foldBytes + 1 >= pin.weight {
                    foldBytes = max(0, foldBytes - pin.weight)
                }
            }
        }
        if let version = named.first(where: { store.name(of: $0.id).lowercased() == "version.plist" }),
           width >= 120, height >= 80 {
            // version.plist is a few kilobytes beside a multi-gigabyte Cryptex, so squarify
            // gives it a sliver that cannot hold a label. A full-width band keeps the name.
            let band = 44.0
            let gap = options.gap
            let topHeight = height - band - gap
            if topHeight >= options.minTileHeight {
                var topItems = named.filter { $0.id != version.id }
                if filesCount > 0, filesBytes > 0 {
                    topItems.append(Squarify.Item(id: TileFold.filesID(parent: parent), weight: filesBytes))
                }
                if foldCount > 0, foldBytes > 0 {
                    topItems.append(Squarify.Item(id: TileFold.remainderID(parent: parent), weight: foldBytes))
                }
                var boxes = topItems.isEmpty
                    ? []
                    : Squarify.layout(items: topItems, x: x, y: y, width: width, height: topHeight, gap: gap)
                boxes.append(LayoutBox(id: version.id, x: x, y: y + topHeight + gap, width: width, height: band))
                return Covered(
                    boxes: boxes, foldCount: foldCount, foldBytes: foldBytes,
                    filesCount: filesCount, filesBytes: filesBytes
                )
            }
        }
        func lay() -> [LayoutBox] {
            var batch = named
            if filesCount > 0, filesBytes > 0 {
                batch.append(Squarify.Item(id: TileFold.filesID(parent: parent), weight: filesBytes))
            }
            if foldCount > 0, foldBytes > 0 {
                batch.append(Squarify.Item(id: TileFold.remainderID(parent: parent), weight: foldBytes))
            }
            guard !batch.isEmpty, width > 1, height > 1 else { return [] }
            if batch.count == 1 {
                return [LayoutBox(id: batch[0].id, x: x, y: y, width: width, height: height)]
            }
            return Squarify.layout(items: batch, x: x, y: y, width: width, height: height, gap: options.gap)
        }
        var chainCache: [UInt32: ChainCollapse.Chain] = [:]
        var leafCache: [UInt32: String] = [:]
        func cachedChain(_ id: UInt32) -> ChainCollapse.Chain {
            if let hit = chainCache[id] { return hit }
            let resolved = ChainCollapse.resolve(store: store, start: id, metric: options.metric)
            chainCache[id] = resolved
            return resolved
        }
        func leafLabel(_ chain: ChainCollapse.Chain) -> String {
            if let hit = leafCache[chain.leaf] { return hit }
            let label = Self.readableLeaf(store: store, leaf: chain.leaf, chain: chain, metric: options.metric)
            leafCache[chain.leaf] = label
            return label
        }
        func fits(_ box: LayoutBox) -> Bool {
            if options.maxHeaderDepth == 0 {
                return box.width + 0.5 >= options.minTileWidth && box.height + 0.5 >= options.minTileHeight
            }
            if TileFold.isRemainder(box.id) {
                let name = "\(max(foldCount, 1)) smaller items"
                return labelFits(name: name, bytes: UInt64(max(0, foldBytes.rounded())), width: box.width, height: box.height, header: 0)
            }
            if TileFold.isFiles(box.id) {
                let name = "\(max(filesCount, 1)) files"
                return labelFits(name: name, bytes: UInt64(max(0, filesBytes.rounded())), width: box.width, height: box.height, header: 0)
            }
            let chain = cachedChain(box.id)
            let bytes = store.bytes(chain.leaf, options.metric)
            let tooSmall = box.width + 0.5 < options.minTileWidth || box.height + 0.5 < options.minTileHeight
            let readable = leafLabel(chain)
            let titleFits = !chain.title.isEmpty && labelFits(
                name: chain.title, bytes: bytes, width: box.width, height: box.height, header: 0
            )
            let name = titleFits ? chain.title : readable
            return !tooSmall && labelFits(name: name, bytes: bytes, width: box.width, height: box.height, header: 0)
        }
        // Keep the largest prefix whose labels fit, so a crowded folder shows as many
        // names as it can and the tail fold stays as small as the labels allow.
        let ranked = named.sorted { $0.weight > $1.weight }
        var chosen = ranked.count
        var boxes = lay()
        var shelvedDirs = packed.foldedDirs
        var shelvedFiles = packed.foldedFiles
        // Surfaced wrappers can repeat bytes that the parent already counted. The fold
        // and the named children then have to share the parent's bytes, never exceed them.
        let parentBudget = Double(store.bytes(parent, options.metric))
        if parentBudget > 0 {
            let namedSum = named.reduce(0.0) { $0 + $1.weight }
            let sum = namedSum + foldBytes + filesBytes
            if sum > parentBudget * 1.01 {
                if namedSum <= parentBudget {
                    let room = max(0, parentBudget - namedSum)
                    let tail = foldBytes + filesBytes
                    if tail > 0 {
                        let scale = room / tail
                        foldBytes *= scale
                        filesBytes *= scale
                    }
                } else {
                    let scale = parentBudget / sum
                    named = named.map { Squarify.Item(id: $0.id, weight: $0.weight * scale) }
                    foldBytes *= scale
                    filesBytes *= scale
                }
            }
        }
        while chosen > 1 && boxes.contains(where: { !fits($0) && !TileFold.isRemainder($0.id) && !TileFold.isFiles($0.id) }) {
            chosen -= 1
            let dropped = ranked[chosen]
            named.removeAll { $0.id == dropped.id }
            if store.isDirectory(dropped.id) {
                foldCount += 1
                foldBytes += dropped.weight
                shelvedDirs.append(dropped)
            } else {
                filesCount += 1
                filesBytes += dropped.weight
                shelvedFiles.append(dropped)
            }
            boxes = lay()
        }
        // A tail that cannot be read is removed and the named tiles are laid out again, filling the rect.
        if boxes.contains(where: { TileFold.isRemainder($0.id) && !fits($0) }) {
            foldCount = 0
            foldBytes = 0
            shelvedDirs.removeAll()
            boxes = lay()
        }
        if boxes.contains(where: { TileFold.isFiles($0.id) && !fits($0) }) {
            filesCount = 0
            filesBytes = 0
            shelvedFiles.removeAll()
            boxes = lay()
        }
        // A fold that came out as a large block still holds nameable children. Lay the
        // largest of those inside the block so the block is not one near-blank slab.
        func carve(_ aggregateID: UInt32, shelved: [Squarify.Item], files: Bool) {
            guard let box = boxes.first(where: { $0.id == aggregateID }),
                  box.width >= 140, box.height >= 96, shelved.count >= 2 else { return }
            let pool = shelved.sorted { $0.weight > $1.weight }
            let totalCount = files ? filesCount : foldCount
            let totalBytes = files ? filesBytes : foldBytes
            let hiddenCount = totalCount - pool.count
            let hiddenBytes = totalBytes - pool.reduce(0.0) { $0 + $1.weight }
            let most = min(6, pool.count)
            for extra in stride(from: most, through: 1, by: -1) {
                let promoted = Array(pool.prefix(extra))
                let leftCount = hiddenCount + (pool.count - extra)
                if leftCount == 1 { continue }
                let leftBytes = hiddenBytes + pool.dropFirst(extra).reduce(0.0) { $0 + $1.weight }
                let saved = (filesCount, filesBytes, foldCount, foldBytes)
                if files {
                    filesCount = leftCount
                    filesBytes = leftBytes
                } else {
                    foldCount = leftCount
                    foldBytes = leftBytes
                }
                let candidates = layouts(promoted, leftCount: leftCount, leftBytes: leftBytes)
                if let laid = candidates.first(where: { boxes.count - 1 + $0.count <= maxBoxes && $0.allSatisfy(fits) }) {
                    let smallestKept = promoted.map(\.weight).min() ?? 0
                    let leftover = laid.first { $0.id == aggregateID }
                    let area = max(1, box.width * box.height)
                    let leftoverShare = (leftover?.width ?? 0) * (leftover?.height ?? 0) / area
                    let byteShare = totalBytes > 0 ? leftBytes / totalBytes : 0
                    let hidesTheTail = leftBytes > smallestKept + 1
                        && leftover != nil
                        && byteShare > leftoverShare * 1.5
                        && byteShare > 0.2
                    if hidesTheTail {
                        (filesCount, filesBytes, foldCount, foldBytes) = saved
                        continue
                    }
                    boxes.removeAll { $0.id == aggregateID }
                    boxes.append(contentsOf: laid)
                    return
                }
                (filesCount, filesBytes, foldCount, foldBytes) = saved
            }
            func layouts(_ promoted: [Squarify.Item], leftCount: Int, leftBytes: Double) -> [[LayoutBox]] {
                var batch = promoted
                if leftCount > 0, leftBytes > 0 {
                    batch.append(Squarify.Item(id: aggregateID, weight: leftBytes))
                }
                var options: [[LayoutBox]] = [
                    Squarify.layout(items: batch, x: box.x, y: box.y, width: box.width, height: box.height, gap: self.options.gap)
                ]
                // Weight-proportional squarify gives a heavy remainder the whole block and
                // leaves the names as strips. Full-width bands keep each name readable.
                let band = 48.0
                let gap = self.options.gap
                var bands: [LayoutBox] = []
                var cursor = box.y
                for item in promoted {
                    let next = cursor + band
                    let limit = box.y + box.height - (leftCount > 0 ? band : 0)
                    if next > limit + 0.5 { break }
                    bands.append(LayoutBox(id: item.id, x: box.x, y: cursor, width: box.width, height: band))
                    cursor = next + gap
                }
                if bands.count == promoted.count {
                    let leftH = box.y + box.height - cursor
                    if leftCount == 0 || leftH >= self.options.minTileHeight {
                        if leftCount > 0 {
                            bands.append(LayoutBox(id: aggregateID, x: box.x, y: cursor, width: box.width, height: max(0, leftH)))
                        }
                        options.append(bands)
                    }
                }
                return options
            }
        }
        func peelHeavyTail(_ aggregateID: UInt32, shelved: inout [Squarify.Item], files: Bool) {
            shelved.sort { $0.weight > $1.weight }
            var guardrail = 0
            while guardrail < 8 {
                guardrail += 1
                let tail = files ? filesBytes : foldBytes
                let smallest = named.map(\.weight).min() ?? 0
                guard tail > smallest + 1, let next = shelved.first, boxes.count < maxBoxes else { return }
                guard let box = boxes.first(where: { $0.id == aggregateID }),
                      box.width >= options.minTileWidth, box.height >= options.minTileHeight else {
                    return
                }
                let countNow = files ? filesCount : foldCount
                if countNow == 2, shelved.count >= 2 {
                    let last = shelved[1]
                    let lastChain = cachedChain(last.id)
                    let lastName = leafLabel(lastChain)
                    let lastBytes = store.bytes(lastChain.leaf, options.metric)
                    let pair = pairBoxes(box, first: next.id, second: last.id)
                    let saved = (filesCount, filesBytes, foldCount, foldBytes, boxes)
                    if files {
                        filesCount = 0
                        filesBytes = 0
                    } else {
                        foldCount = 0
                        foldBytes = 0
                    }
                    if pair.count == 2, pair.allSatisfy(fits),
                       labelFits(name: lastName, bytes: lastBytes, width: pair[1].width, height: pair[1].height, header: 0) {
                        boxes.removeAll { $0.id == aggregateID }
                        boxes.append(contentsOf: pair)
                        named.append(contentsOf: [next, last])
                        shelved.removeAll()
                        return
                    }
                    (filesCount, filesBytes, foldCount, foldBytes, boxes) = saved
                }
                let chain = cachedChain(next.id)
                let readable = leafLabel(chain)
                let bytes = store.bytes(chain.leaf, options.metric)
                let share = next.weight / max(tail, 1)
                let vertical = box.height >= box.width
                // A band thinner than the item's bytes squeezes the tail into a strip that
                // still reads as the large fold. Only peel when the fair share can hold a label.
                let fairH = box.height * share
                let fairW = box.width * share
                if vertical {
                    guard fairH + 0.5 >= options.minTileHeight else { return }
                } else {
                    guard fairW + 0.5 >= options.minTileWidth else { return }
                }
                let sliceH = vertical
                    ? min(box.height - options.minTileHeight - options.gap, max(options.minTileHeight, fairH))
                    : box.height
                let sliceW = vertical
                    ? box.width
                    : min(box.width - options.minTileWidth - options.gap, max(options.minTileWidth, fairW))
                guard sliceW + 0.5 >= options.minTileWidth, sliceH + 0.5 >= options.minTileHeight else { return }
                guard labelFits(name: readable, bytes: bytes, width: sliceW, height: sliceH, header: 0) else { return }
                let leftBytes = max(0, tail - next.weight)
                let leftCount = (files ? filesCount : foldCount) - 1
                // One leftover item would be labelled "1 smaller". Name it as well when it fits.
                if leftCount == 1, let last = shelved.dropFirst().first {
                    let lastChain = cachedChain(last.id)
                    let lastName = leafLabel(lastChain)
                    let lastBytes = store.bytes(lastChain.leaf, options.metric)
                    let pair = pairBoxes(box, first: next.id, second: last.id)
                    let saved = (filesCount, filesBytes, foldCount, foldBytes, boxes)
                    if files {
                        filesCount = 0
                        filesBytes = 0
                    } else {
                        foldCount = 0
                        foldBytes = 0
                    }
                    if pair.count == 2, pair.allSatisfy(fits),
                       labelFits(name: lastName, bytes: lastBytes, width: pair[1].width, height: pair[1].height, header: 0) {
                        boxes.removeAll { $0.id == aggregateID }
                        boxes.append(contentsOf: pair)
                        named.append(next)
                        named.append(last)
                        shelved.removeAll()
                        return
                    }
                    (filesCount, filesBytes, foldCount, foldBytes, boxes) = saved
                    return
                }
                let saved = (filesCount, filesBytes, foldCount, foldBytes, boxes)
                if files {
                    filesCount = max(0, leftCount)
                    filesBytes = leftBytes
                } else {
                    foldCount = max(0, leftCount)
                    foldBytes = leftBytes
                }
                var replacement: [LayoutBox] = [
                    LayoutBox(id: next.id, x: box.x, y: box.y, width: sliceW, height: sliceH)
                ]
                if vertical {
                    let restY = box.y + sliceH + options.gap
                    let restH = box.y + box.height - restY
                    if leftCount > 0, leftBytes > 0, restH >= options.minTileHeight {
                        replacement.append(LayoutBox(id: aggregateID, x: box.x, y: restY, width: box.width, height: restH))
                    }
                } else {
                    let restX = box.x + sliceW + options.gap
                    let restW = box.x + box.width - restX
                    if leftCount > 0, leftBytes > 0, restW >= options.minTileWidth {
                        replacement.append(LayoutBox(id: aggregateID, x: restX, y: box.y, width: restW, height: box.height))
                    }
                }
                if replacement.allSatisfy(fits) {
                    boxes.removeAll { $0.id == aggregateID }
                    boxes.append(contentsOf: replacement)
                    named.append(next)
                    shelved.removeFirst()
                    continue
                }
                (filesCount, filesBytes, foldCount, foldBytes, boxes) = saved
                return
            }
        }
        func pairBoxes(_ box: LayoutBox, first: UInt32, second: UInt32) -> [LayoutBox] {
            let gap = options.gap
            if box.height >= box.width {
                let each = (box.height - gap) / 2
                guard each >= options.minTileHeight else { return [] }
                return [
                    LayoutBox(id: first, x: box.x, y: box.y, width: box.width, height: each),
                    LayoutBox(id: second, x: box.x, y: box.y + each + gap, width: box.width, height: each)
                ]
            }
            let each = (box.width - gap) / 2
            guard each >= options.minTileWidth else { return [] }
            return [
                LayoutBox(id: first, x: box.x, y: box.y, width: each, height: box.height),
                LayoutBox(id: second, x: box.x + each + gap, y: box.y, width: each, height: box.height)
            ]
        }
        carve(TileFold.remainderID(parent: parent), shelved: shelvedDirs, files: false)
        carve(TileFold.filesID(parent: parent), shelved: shelvedFiles, files: true)
        // A fold that still outweighs the smallest named sibling is hiding something
        // large enough to label. Peel those items off until the tail is the small part.
        peelHeavyTail(TileFold.remainderID(parent: parent), shelved: &shelvedDirs, files: false)
        peelHeavyTail(TileFold.filesID(parent: parent), shelved: &shelvedFiles, files: true)
        // A fold may not outweigh the smallest named sibling. Pull the biggest
        // folded items back into the named set, then lay the parent out once.
        // Laying after each pull lets the still-heavy fold squash every label.
        let savedNamed = named
        let savedBoxes = boxes
        let savedShelvedDirs = shelvedDirs
        let savedShelvedFiles = shelvedFiles
        let savedCounts = (filesCount, filesBytes, foldCount, foldBytes)
        var promotions = 0
        // A wide folder's tail is hundreds of entries. Naming them is the demo
        // Library case, not a zoom of the messy fixture, and the search is expensive.
        let parentItems = Int(parent) < store.itemCount.count ? Int(store.itemCount[Int(parent)]) : 0
        let shelved = shelvedDirs.count + shelvedFiles.count
        // A cache of about twenty named children is still named when the folder
        // holds thousands of nested files. A wide directory's tail is not.
        let shortTail = shelved <= 30 || (shelved <= 80 && parentItems <= 2_000)
        let alreadyShown = Set(boxes.map(\.id))
        shelvedFiles.removeAll { alreadyShown.contains($0.id) }
        shelvedDirs.removeAll { alreadyShown.contains($0.id) }
        while shortTail, promotions < 24 {
            promotions += 1
            let shownWeights = boxes.compactMap { box -> Double? in
                if TileFold.isRemainder(box.id) || TileFold.isFiles(box.id) { return nil }
                let bytes = Double(store.bytes(box.id, options.metric))
                return bytes > 0 ? bytes : nil
            }
            let bar = shownWeights.min() ?? named.map(\.weight).min() ?? 0
            let dirHeavy = foldCount > 0 && foldBytes > bar + 1
            let fileHeavy = filesCount > 0 && filesBytes > bar + 1
            if !dirHeavy && !fileHeavy { break }
            var fromFiles = fileHeavy && (!dirHeavy || filesBytes >= foldBytes || shelvedDirs.isEmpty)
            if fromFiles && shelvedFiles.isEmpty { fromFiles = false }
            if !fromFiles && shelvedDirs.isEmpty { fromFiles = true }
            let pool = fromFiles ? shelvedFiles : shelvedDirs
            guard let next = pool.max(by: { $0.weight < $1.weight }) else { break }
            if fromFiles {
                shelvedFiles.removeAll { $0.id == next.id }
                filesCount = max(0, filesCount - 1)
                filesBytes = max(0, filesBytes - next.weight)
                if filesCount == 0 { filesBytes = 0 }
            } else {
                shelvedDirs.removeAll { $0.id == next.id }
                foldCount = max(0, foldCount - 1)
                foldBytes = max(0, foldBytes - next.weight)
                if foldCount == 0 { foldBytes = 0 }
            }
            named.append(next)
        }
        if promotions > 1 {
            let laid = lay()
            let rows = rowLayout()
            func tailIsSmall(_ candidate: [LayoutBox]) -> Bool {
                let smallest = candidate.compactMap { box -> Double? in
                    if TileFold.isRemainder(box.id) || TileFold.isFiles(box.id) { return nil }
                    let bytes = Double(store.bytes(box.id, options.metric))
                    return bytes > 0 ? bytes : nil
                }.min() ?? 0
                return foldBytes <= smallest + 1 && filesBytes <= smallest + 1
            }
            if !laid.isEmpty, laid.allSatisfy(fits), tailIsSmall(laid) {
                boxes = laid
            } else if !rows.isEmpty, rows.allSatisfy(fits), tailIsSmall(rows) {
                boxes = rows
            } else {
                named = savedNamed
                boxes = savedBoxes
                shelvedDirs = savedShelvedDirs
                shelvedFiles = savedShelvedFiles
                (filesCount, filesBytes, foldCount, foldBytes) = savedCounts
            }
        }
        func rowLayout() -> [LayoutBox] {
            struct Cell { var id: UInt32; var minWidth: Double; var weight: Double }
            let rowHeight = max(options.minTileHeight, 56)
            func chosenName(_ id: UInt32, fallback: String, bytes: UInt64) -> String {
                if TileFold.isRemainder(id) || TileFold.isFiles(id) { return fallback }
                let chain = cachedChain(id)
                let readable = leafLabel(chain)
                return readable.isEmpty ? fallback : readable
            }
            var cells: [Cell] = named.map { item in
                let bytes = UInt64(max(0, item.weight.rounded()))
                let chain = cachedChain(item.id)
                let title = chosenName(item.id, fallback: store.name(of: chain.leaf), bytes: bytes)
                return Cell(id: item.id, minWidth: Self.minimumNameWidth(title, bytes: bytes, height: rowHeight), weight: item.weight)
            }
            if filesCount > 0, filesBytes > 0 {
                let bytes = UInt64(max(0, filesBytes.rounded()))
                let title = "\(filesCount) files"
                cells.append(Cell(id: TileFold.filesID(parent: parent), minWidth: Self.minimumNameWidth(title, bytes: bytes, height: rowHeight), weight: filesBytes))
            }
            if foldCount > 0, foldBytes > 0 {
                let bytes = UInt64(max(0, foldBytes.rounded()))
                let title = "\(foldCount) smaller items"
                cells.append(Cell(id: TileFold.remainderID(parent: parent), minWidth: Self.minimumNameWidth(title, bytes: bytes, height: rowHeight), weight: foldBytes))
            }
            guard !cells.isEmpty else { return [] }
            let gap = options.gap
            var rows: [[Cell]] = []
            var current: [Cell] = []
            var used = 0.0
            for cell in cells.sorted(by: { $0.weight > $1.weight }) {
                let next = used + (current.isEmpty ? 0 : gap) + cell.minWidth
                if !current.isEmpty, next > width + 0.5 {
                    rows.append(current)
                    current = [cell]
                    used = cell.minWidth
                } else {
                    current.append(cell)
                    used = next
                }
            }
            if !current.isEmpty { rows.append(current) }
            let needed = Double(rows.count) * rowHeight + Double(max(0, rows.count - 1)) * gap
            guard needed <= height + 0.5 else { return [] }
            let spareHeight = max(0, height - needed)
            let grown = rowHeight + (rows.isEmpty ? 0 : spareHeight / Double(rows.count))
            var produced: [LayoutBox] = []
            var cursorY = y
            for row in rows {
                let gaps = gap * Double(max(0, row.count - 1))
                let spare = max(0, width - gaps - row.reduce(0) { $0 + $1.minWidth })
                let weight = max(1, row.reduce(0) { $0 + $1.weight })
                var cursorX = x
                for cell in row {
                    let extra = spare * cell.weight / weight
                    let cellWidth = min(width, cell.minWidth + extra)
                    produced.append(LayoutBox(id: cell.id, x: cursorX, y: cursorY, width: cellWidth, height: grown))
                    cursorX += cellWidth + gap
                }
                cursorY += grown + gap
            }
            return produced
        }
        if boxes.allSatisfy(fits) {
            var seen: Set<UInt32> = []
            let unique = boxes.filter { seen.insert($0.id).inserted }
            return Covered(boxes: unique, foldCount: foldCount, foldBytes: foldBytes, filesCount: filesCount, filesBytes: filesBytes)
        }
        // A single child keeps its own name. "1 smaller items" is not a label.
        if ranked.count == 1, foldCount == 0, filesCount == 0 {
            return Covered(
                boxes: [LayoutBox(id: ranked[0].id, x: x, y: y, width: width, height: height)],
                foldCount: 0, foldBytes: 0, filesCount: 0, filesBytes: 0
            )
        }
        // Nothing readable at this cut. One labelled fold fills the rect so the
        // parent does not turn into an empty header.
        let folded = ranked.count + foldCount + filesCount
        let bytes = ranked.reduce(0.0) { $0 + $1.weight } + foldBytes + filesBytes
        let name = "\(max(folded, 2)) smaller items"
        if folded > 1, labelFits(name: name, bytes: UInt64(max(0, bytes.rounded())), width: width, height: height, header: 0) {
            return Covered(
                boxes: [LayoutBox(id: TileFold.remainderID(parent: parent), x: x, y: y, width: width, height: height)],
                foldCount: folded, foldBytes: bytes, filesCount: 0, filesBytes: 0
            )
        }
        return Covered(boxes: [], foldCount: 0, foldBytes: 0, filesCount: 0, filesBytes: 0)
    }

    private struct Gathered {
        var items: [Squarify.Item]
        var foldedCount: Int
        var foldedBytes: Double
    }

    /// Keep only the largest `limit` children. The rest become one fold, without sorting the whole directory.
    private func gatherChildren(store: NodeStore, id: UInt32, limit: Int) -> Gathered {
        let keep = max(1, limit)
        var best: [Squarify.Item] = []
        best.reserveCapacity(keep)
        var minIndex = 0
        var foldedCount = 0
        var foldedBytes = 0.0
        store.forEachChild(id) { child in
            if store.flags(child).contains(.trashed) { return }
            let weight = Double(store.bytes(child, options.metric))
            if weight <= 0 { return }
            if best.count < keep {
                if best.isEmpty || weight < best[minIndex].weight { minIndex = best.count }
                best.append(Squarify.Item(id: child, weight: weight))
                return
            }
            if weight <= best[minIndex].weight {
                foldedCount += 1
                foldedBytes += weight
                return
            }
            foldedCount += 1
            foldedBytes += best[minIndex].weight
            best[minIndex] = Squarify.Item(id: child, weight: weight)
            minIndex = 0
            for index in best.indices where best[index].weight < best[minIndex].weight {
                minIndex = index
            }
        }
        return Gathered(items: best, foldedCount: foldedCount, foldedBytes: foldedBytes)
    }

    private func boxesForChildren(store: NodeStore, kids: [Squarify.Item], x: Double, y: Double, width: Double, height: Double, parent: UInt32) -> [LayoutBox] {
        let prepared = TileFold.prepare(kids, width: width, height: height, minimumExtent: options.minChildExtent, parent: parent)
        let hatched = prepared.filter { !TileFold.isRemainder($0.id) && store.flags($0.id).contains(.hatched) }
        let solid = prepared.filter { TileFold.isRemainder($0.id) || !store.flags($0.id).contains(.hatched) }
        guard options.pinHatchedAside, let hatch = hatched.max(by: { $0.weight < $1.weight }), !solid.isEmpty, width > 0 else {
            let laid = Squarify.layout(items: prepared, x: x, y: y, width: width, height: height, gap: options.gap)
            return TileFold.absorbSlivers(laid, minimumExtent: options.minChildExtent)
        }
        let total = solid.reduce(0.0) { $0 + $1.weight } + hatch.weight
        let fraction = total > 0 ? solid.reduce(0.0) { $0 + $1.weight } / total : 0.5
        let scannedW = max(0, min(width, width * fraction))
        var boxes = Squarify.layout(items: solid, x: x, y: y, width: max(scannedW, 1), height: height, gap: options.gap)
        boxes.append(LayoutBox(id: hatch.id, x: x + scannedW, y: y, width: max(0, width - scannedW), height: height))
        return TileFold.absorbSlivers(boxes, minimumExtent: options.minChildExtent)
    }
}

public enum HitTest {
    public static func hit(_ layout: TreemapLayout, x: Double, y: Double) -> UInt32? {
        guard layout.nodes.indices.contains(layout.root) else { return nil }
        let root = layout.nodes[layout.root]
        guard root.contains(x, y) else { return nil }
        if layout.index.columns > 0 {
            return layout.index.hit(nodes: layout.nodes, x: x, y: y) ?? root.id
        }
        var index = layout.root
        while true {
            let node = layout.nodes[index]
            if node.header > 0, y < node.y + node.header {
                return node.id
            }
            var next: Int?
            var nextArea = Double.greatestFiniteMagnitude
            for child in layout.children(of: index) {
                let candidate = layout.nodes[child]
                guard candidate.contains(x, y) else { continue }
                let area = candidate.width * candidate.height
                if area < nextArea {
                    nextArea = area
                    next = child
                }
            }
            if let next {
                index = next
            } else {
                return node.id
            }
        }
    }
}

public enum TileFold {
    public static func remainderID(parent: UInt32) -> UInt32 { aggregateID(parent: parent, generation: 0) }
    public static func isRemainder(_ id: UInt32) -> Bool { id >= 0x8000_0000 }
    /// Low 28 bits are the parent. The next two bits are the nested-aggregate generation.
    public static func remainderParent(_ id: UInt32) -> UInt32 { id & 0x0FFF_FFFF }
    public static func aggregateID(parent: UInt32, generation: Int) -> UInt32 {
        let gen = UInt32(max(0, min(generation, 3)))
        return (parent & 0x0FFF_FFFF) | 0x8000_0000 | (gen << 28)
    }
    public static func aggregateGeneration(_ id: UInt32) -> Int {
        Int((id >> 28) & 0x3)
    }

    /// Direct files that are too small to name on their own. Not a directory fold.
    public static func filesID(parent: UInt32) -> UInt32 { parent | 0x4000_0000 }
    public static func isFiles(_ id: UInt32) -> Bool { (id & 0xC000_0000) == 0x4000_0000 }
    public static func filesParent(_ id: UInt32) -> UInt32 { id & 0x3FFF_FFFF }

    /// Drop children that cannot cover `minimumExtent` on both sides. Their weight becomes one remainder tile when that pile is large enough to draw; otherwise squarify gives the space to the tiles that remain.
    public static func prepare(
        _ items: [Squarify.Item],
        width: Double,
        height: Double,
        minimumExtent: Double,
        parent: UInt32
    ) -> [Squarify.Item] {
        guard minimumExtent > 0, width > 0, height > 0 else { return items }
        let total = items.reduce(0.0) { $0 + max(0, $1.weight) }
        guard total > 0 else { return [] }
        let canvas = width * height
        let minArea = minimumExtent * minimumExtent
        var kept: [Squarify.Item] = []
        var rest = 0.0
        kept.reserveCapacity(items.count)
        for item in items where item.weight > 0 {
            let area = item.weight / total * canvas
            if area >= minArea {
                kept.append(item)
            } else {
                rest += item.weight
            }
        }
        if rest > 0, rest / total * canvas >= minArea {
            kept.append(Squarify.Item(id: remainderID(parent: parent), weight: rest))
        }
        return kept
    }

    public struct MinimumFold: Equatable, Sendable {
        public var boxes: [LayoutBox]
        public var foldedCount: Int
        public var foldedBytes: Double
    }

    /// Lay out children so every tile is at least `minWidth` by `minHeight` (and that area).
    /// The leftovers become one remainder tile. The set is trimmed to what can fit before squarify runs.
    public static func layoutMinimum(
        items: [Squarify.Item],
        x: Double,
        y: Double,
        width: Double,
        height: Double,
        gap: Double,
        minWidth: Double,
        minHeight: Double,
        parent: UInt32,
        maxCount: Int = .max,
        seededFoldCount: Int = 0,
        seededFoldBytes: Double = 0
    ) -> MinimumFold {
        guard width > 0, height > 0 else {
            return MinimumFold(boxes: [], foldedCount: 0, foldedBytes: 0)
        }
        let minArea = max(1, minWidth * minHeight)
        let capacity = max(1, Int(floor((width * height) / minArea)))
        var kept: [Squarify.Item] = []
        var foldedCount = seededFoldCount
        var foldedBytes = seededFoldBytes
        let ranked = items.sorted { $0.weight > $1.weight }
        if ranked.isEmpty {
            guard seededFoldBytes > 0 else { return MinimumFold(boxes: [], foldedCount: 0, foldedBytes: 0) }
            return MinimumFold(
                boxes: [LayoutBox(id: remainderID(parent: parent), x: x, y: y, width: width, height: height)],
                foldedCount: seededFoldCount,
                foldedBytes: seededFoldBytes
            )
        }
        let limit = max(1, min(capacity, maxCount))
        if ranked.count > limit {
            let keepN = max(1, limit - 1)
            kept = Array(ranked.prefix(keepN))
            for item in ranked.dropFirst(keepN) where item.weight > 0 {
                foldedCount += 1
                foldedBytes += item.weight
            }
        } else {
            kept = ranked.filter { $0.weight > 0 }
        }

        func tooSmall(_ box: LayoutBox) -> Bool {
            box.width + 0.01 < minWidth || box.height + 0.01 < minHeight || box.width * box.height + 0.01 < minArea
        }

        func layout(kept: [Squarify.Item], foldedBytes: Double) -> [LayoutBox] {
            var batch = kept
            if foldedBytes > 0 {
                batch.append(Squarify.Item(id: remainderID(parent: parent), weight: foldedBytes))
            }
            guard !batch.isEmpty else { return [] }
            if width < minWidth || height < minHeight || width * height < minArea {
                let id = foldedBytes > 0 ? remainderID(parent: parent) : batch[0].id
                return [LayoutBox(id: id, x: x, y: y, width: width, height: height)]
            }
            if batch.count == 1 {
                return [LayoutBox(id: batch[0].id, x: x, y: y, width: width, height: height)]
            }
            return Squarify.layout(items: batch, x: x, y: y, width: width, height: height, gap: gap)
        }

        func foldUndersized(_ boxes: [LayoutBox], kept: inout [Squarify.Item], foldedBytes: inout Double) -> Bool {
            var rejects = boxes.filter { !isRemainder($0.id) && tooSmall($0) }
            guard !rejects.isEmpty else { return false }
            let real = boxes.filter { !isRemainder($0.id) }
            if rejects.count == real.count, real.count > 1 {
                let ranked = real.sorted { ($0.width * $0.height) > ($1.width * $1.height) }
                let keepIDs = Set(ranked.prefix(max(1, ranked.count / 2)).map(\.id))
                rejects = rejects.filter { !keepIDs.contains($0.id) }
            }
            let rejectIDs = Set(rejects.map(\.id))
            var next: [Squarify.Item] = []
            next.reserveCapacity(kept.count)
            for item in kept {
                if rejectIDs.contains(item.id) {
                    foldedCount += 1
                    foldedBytes += item.weight
                } else {
                    next.append(item)
                }
            }
            guard next.count < kept.count else { return false }
            kept = next
            return true
        }

        var boxes = layout(kept: kept, foldedBytes: foldedBytes)
        for _ in 0..<8 {
            guard foldUndersized(boxes, kept: &kept, foldedBytes: &foldedBytes) else { break }
            boxes = layout(kept: kept, foldedBytes: foldedBytes)
        }
        if boxes.contains(where: { !isRemainder($0.id) && tooSmall($0) }) {
            foldedCount += kept.count
            foldedBytes += kept.reduce(0) { $0 + $1.weight }
            kept = []
            boxes = layout(kept: kept, foldedBytes: foldedBytes)
        }
        return MinimumFold(boxes: boxes, foldedCount: foldedCount, foldedBytes: foldedBytes)
    }

    /// Give a strip thinner than `minimumExtent` to the tile it shares an edge with, so it is not drawn as its own sliver.
    public static func absorbSlivers(_ boxes: [LayoutBox], minimumExtent: Double) -> [LayoutBox] {
        guard minimumExtent > 0 else { return boxes }
        var kept: [LayoutBox] = []
        var slivers: [LayoutBox] = []
        for box in boxes {
            if box.width >= minimumExtent && box.height >= minimumExtent {
                kept.append(box)
            } else if box.width > 0.5 && box.height > 0.5 {
                slivers.append(box)
            }
        }
        for sliver in slivers {
            guard let index = neighbor(of: sliver, in: kept) else { continue }
            kept[index] = extend(kept[index], over: sliver)
        }
        return kept
    }

    private static func neighbor(of sliver: LayoutBox, in boxes: [LayoutBox]) -> Int? {
        var best: Int?
        var bestScore = 0.0
        for index in boxes.indices {
            let score = sharedEdge(boxes[index], sliver)
            if score > bestScore {
                bestScore = score
                best = index
            }
        }
        return best
    }

    private static func sharedEdge(_ box: LayoutBox, _ sliver: LayoutBox) -> Double {
        let verticalTouch = abs(sliver.y - (box.y + box.height)) < 1.25 || abs((sliver.y + sliver.height) - box.y) < 1.25
        let horizontalTouch = abs(sliver.x - (box.x + box.width)) < 1.25 || abs((sliver.x + sliver.width) - box.x) < 1.25
        if verticalTouch {
            return overlap(box.x, box.width, sliver.x, sliver.width)
        }
        if horizontalTouch {
            return overlap(box.y, box.height, sliver.y, sliver.height)
        }
        return 0
    }

    private static func overlap(_ origin: Double, _ length: Double, _ otherOrigin: Double, _ otherLength: Double) -> Double {
        max(0, min(origin + length, otherOrigin + otherLength) - max(origin, otherOrigin))
    }

    private static func extend(_ box: LayoutBox, over sliver: LayoutBox) -> LayoutBox {
        var box = box
        if abs(sliver.y - (box.y + box.height)) < 1.25 {
            box.height = max(box.height, sliver.y + sliver.height - box.y)
        } else if abs((sliver.y + sliver.height) - box.y) < 1.25 {
            let top = min(box.y, sliver.y)
            box.height += box.y - top
            box.y = top
        } else if abs(sliver.x - (box.x + box.width)) < 1.25 {
            box.width = max(box.width, sliver.x + sliver.width - box.x)
        } else if abs((sliver.x + sliver.width) - box.x) < 1.25 {
            let left = min(box.x, sliver.x)
            box.width += box.x - left
            box.x = left
        }
        return box
    }
}

public enum LabelPlacement {
    public struct Frame: Equatable, Sendable {
        public var x: Double
        public var y: Double
        public var width: Double
        public var height: Double
        public var visible: Bool
    }

    /// Top-left label inside the tile. Hidden when the tile, or its header band, is too small to read.
    public static func frame(
        tileX: Double,
        tileY: Double,
        tileWidth: Double,
        tileHeight: Double,
        header: Double,
        inset: Double = 6,
        minWidth: Double = 36,
        minHeight: Double = 16
    ) -> Frame {
        let band = header > 0 ? header : tileHeight
        let visible = tileWidth >= minWidth && tileHeight >= minHeight && band >= minHeight
        let height = min(header > 0 ? max(0, header - 2) : min(28, tileHeight - inset), max(0, tileHeight - 2))
        return Frame(
            x: tileX + inset,
            y: tileY + (header > 0 ? 1 : min(inset, max(0, tileHeight - height))),
            width: max(0, tileWidth - inset * 2),
            height: max(0, height),
            visible: visible
        )
    }
}

public enum LayoutBench {
    public struct Result: Equatable, Sendable {
        public var hoverP99Ms: Double
        public var zoomP99Ms: Double
        public var hoverSamples: Int
        public var zoomSamples: Int
    }

    public static func measure(store: NodeStore, width: Double = 1200, height: Double = 740, hoverSamples: Int = 400, zoomSamples: Int = 40) -> Result {
        let root = store.rootID
        var hoverTimes: [Double] = []
        hoverTimes.reserveCapacity(hoverSamples)
        let layout = TreemapLayout.build(
            store: store,
            rootID: root,
            width: width,
            height: height,
            options: .browsing(metric: .allocated, zoomed: false)
        )
        var seed: UInt64 = 0xC0FFEE
        for _ in 0..<hoverSamples {
            seed = seed &* 6364136223846793005 &+ 1
            let px = Double(seed % 10_000) / 10_000 * width
            seed = seed &* 6364136223846793005 &+ 1
            let py = Double(seed % 10_000) / 10_000 * height
            let start = DispatchTime.now().uptimeNanoseconds
            _ = HitTest.hit(layout, x: px, y: py)
            let end = DispatchTime.now().uptimeNanoseconds
            hoverTimes.append(Double(end - start) / 1_000_000)
        }

        var zoomTimes: [Double] = []
        zoomTimes.reserveCapacity(zoomSamples)
        let focus = store.children(of: root)
        for sample in 0..<zoomSamples {
            let target = focus.isEmpty ? root : focus[sample % focus.count]
            let start = DispatchTime.now().uptimeNanoseconds
            _ = TreemapLayout.build(
                store: store,
                rootID: target,
                width: width,
                height: height,
                options: .browsing(metric: sample.isMultiple(of: 2) ? .allocated : .logical, zoomed: true)
            )
            let end = DispatchTime.now().uptimeNanoseconds
            zoomTimes.append(Double(end - start) / 1_000_000)
        }
        return Result(
            hoverP99Ms: percentile(hoverTimes, 0.99),
            zoomP99Ms: percentile(zoomTimes, 0.99),
            hoverSamples: hoverTimes.count,
            zoomSamples: zoomTimes.count
        )
    }

    public static func percentile(_ values: [Double], _ p: Double) -> Double {
        guard !values.isEmpty else { return 0 }
        let sorted = values.sorted()
        let rank = Int((Double(sorted.count - 1) * p).rounded(.up))
        return sorted[min(sorted.count - 1, max(0, rank))]
    }
}

public enum LayoutAudit {
    public struct Report: Equatable, Sendable {
        public var tiles: Int
        public var unlabeled: Int
    }

    public static func check(store: NodeStore, width: Double = 1200, height: Double = 800) -> Report {
        let layout = TreemapLayout.build(
            store: store,
            rootID: store.rootID,
            width: width,
            height: height,
            options: .browsing(metric: .allocated, zoomed: false)
        )
        var tiles = 0
        var unlabeled = 0
        for node in layout.nodes where node.depth > 0 && node.width > 1 && node.height > 1 {
            tiles += 1
            if layout.options.maxHeaderDepth == 0 {
                if node.label.isEmpty {
                    unlabeled += 1
                }
                continue
            }
            let fits = LabelFit.fits(
                name: node.label,
                sizeText: ByteFormat.bytes(node.sizeBytes),
                tileWidth: node.width,
                tileHeight: node.height,
                header: node.header
            )
            if node.label.isEmpty || !node.showsLabel || !fits {
                unlabeled += 1
            }
        }
        return Report(tiles: tiles, unlabeled: unlabeled)
    }
}

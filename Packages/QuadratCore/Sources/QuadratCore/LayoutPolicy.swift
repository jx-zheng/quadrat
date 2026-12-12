import Foundation

/// Bundles are one tile named after the bundle. Do not walk into Contents.
public enum BundleLeaf {
    public static let suffixes = [".app", ".jdk", ".framework", ".bundle", ".plugin", ".kext", ".xcarchive"]

    public static func isLeaf(_ name: String) -> Bool {
        let lower = name.lowercased()
        return suffixes.contains { lower.hasSuffix($0) }
    }

    public static func name(in names: [String]) -> String? {
        names.first { isLeaf($0) }
    }
}

public enum ChainCollapse {
    public struct Chain: Equatable, Sendable {
        public var leaf: UInt32
        public var title: String
        public var names: [String]
    }

    /// Directories that contain a single directory collapse into that leaf.
    /// `Users / <user> / Library` is one header; the leaf's children are what get drawn.
    public static func resolve(store: NodeStore, start: UInt32, metric: SizeMetric, limit: Int = 16) -> Chain {
        var leaf = start
        var names = [store.name(of: start)]
        var seen: Set<UInt32> = [start]
        var steps = 0
        while steps < limit {
            // A bundle is one tile. Do not walk into Contents.
            if BundleLeaf.isLeaf(store.name(of: leaf)) { break }
            guard let only = soleDirectoryChild(store: store, id: leaf, metric: metric), seen.insert(only).inserted else { break }
            leaf = only
            names.append(store.name(of: only))
            steps += 1
        }
        // A long wrapper chain ending in one file is that file (`Docker.raw`).
        // A folder with a single file keeps the folder, so both names can be drawn.
        if names.count >= 3, let onlyFile = soleFileChild(store: store, id: leaf, metric: metric) {
            names.append(store.name(of: onlyFile))
            leaf = onlyFile
        }
        let title = displayTitle(names: names)
        return Chain(leaf: leaf, title: title, names: names)
    }

    /// `Users / you` stays a chain. `Xcode.app / Contents` is just `Xcode.app`.
    public static func displayTitle(names: [String]) -> String {
        if let bundle = BundleLeaf.name(in: names) {
            return bundle
        }
        let boring: Set<String> = ["contents", "macos", "resources", "frameworks", "versions", "helpers"]
        let kept = names.filter {
            !boring.contains($0.lowercased()) && !OpaqueName.isHashOrUUID($0)
        }
        let use = kept.isEmpty ? names.filter { !OpaqueName.isHashOrUUID($0) } : kept
        if use.isEmpty { return names.last(where: { !OpaqueName.isHashOrUUID($0) }) ?? "" }
        return use.count > 1 ? use.joined(separator: " / ") : (names.count > 1 ? use[0] : "")
    }

    /// Walk upward while this node is the parent's only real child, so a drill-in
    /// at "User 1" can still be titled "Anki2 / User 1".
    public static func upward(store: NodeStore, from start: UInt32, metric: SizeMetric, limit: Int = 16) -> Chain {
        guard start != 0 else { return Chain(leaf: start, title: "", names: []) }
        var names = [store.name(of: start)]
        var current = start
        var steps = 0
        while steps < limit, Int(current) < store.parent.count {
            let parent = store.parent[Int(current)]
            if parent == 0 || parent == store.rootID { break }
            if BundleLeaf.isLeaf(store.name(of: parent)) { break }
            guard soleDirectoryChild(store: store, id: parent, metric: metric) == current else { break }
            names.insert(store.name(of: parent), at: 0)
            current = parent
            steps += 1
        }
        return Chain(leaf: start, title: displayTitle(names: names), names: names)
    }

    /// Full chain when it is readable, otherwise the first meaningful ancestor.
    public static func preferredTitle(names: [String]) -> String {
        let title = displayTitle(names: names)
        if !title.isEmpty { return title }
        return names.last ?? ""
    }

    /// When the full chain does not fit, use a meaningful ancestor, not the generic leaf.
    public static func titleThatFits(names: [String], width: Double, bytes: UInt64) -> String {
        let full = preferredTitle(names: names)
        if full.isEmpty { return names.last ?? "" }
        if LabelFit.fits(name: full, sizeText: ByteFormat.bytes(bytes), tileWidth: max(width, 80), tileHeight: 40, header: 0) {
            return full
        }
        let boring: Set<String> = ["contents", "macos", "resources", "frameworks", "versions", "helpers"]
        if let ancestor = names.first(where: {
            let n = $0.lowercased()
            return !boring.contains(n) && !OpaqueName.isHashOrUUID($0)
        }) {
            return ancestor
        }
        return names.first ?? full
    }

    private static func soleDirectoryChild(store: NodeStore, id: UInt32, metric: SizeMetric) -> UInt32? {
        guard let only = soleSignificantChild(store: store, id: id, metric: metric), store.isDirectory(only) else { return nil }
        return only
    }

    /// A folder that holds one real file (`Docker.raw` under a chain of wrappers) is named for that file.
    private static func soleFileChild(store: NodeStore, id: UInt32, metric: SizeMetric) -> UInt32? {
        guard let only = soleSignificantChild(store: store, id: id, metric: metric), !store.isDirectory(only) else { return nil }
        return only
    }

    private static func soleSignificantChild(store: NodeStore, id: UInt32, metric: SizeMetric) -> UInt32? {
        guard id != 0, Int(id) < store.firstChild.count else { return nil }
        var child = store.firstChild[Int(id)]
        var found: UInt32?
        var count = 0
        var seen = 0
        // A real chain has one child. Stop after a handful of siblings so a wide folder is not walked.
        while child != 0, Int(child) < store.nextSibling.count, seen < 4 {
            seen += 1
            let next = store.nextSibling[Int(child)]
            if !store.flags(child).contains(.trashed), store.bytes(child, metric) > 0 {
                count += 1
                if count > 1 { return nil }
                found = child
            }
            child = next
        }
        if child != 0 { return nil }
        return count == 1 ? found : nil
    }
}

public enum LabelFit {
    public struct Rendered: Equatable, Sendable {
        public var nameLines: [String]
        public var sizeLine: String
        /// Name and size share one line. The size is still complete.
        public var combined: Bool
        /// Explicit lines. Breaks are only at tokens, and the size is never clipped.
        public var text: String {
            if combined, let name = nameLines.first {
                return "\(name)  \(sizeLine)"
            }
            return (nameLines + [sizeLine]).joined(separator: "\n")
        }
    }

    /// Both the full name and the size have to fit. Anything else gets no label.
    public static func fits(
        name: String,
        sizeText: String,
        tileWidth: Double,
        tileHeight: Double,
        header: Double,
        inset: Double = 8
    ) -> Bool {
        render(name: name, sizeText: sizeText, tileWidth: tileWidth, tileHeight: tileHeight, header: header, inset: inset) != nil
    }

    /// Lines the view is allowed to draw. Nil when the name or the size would clip.
    public static func render(
        name: String,
        sizeText: String,
        tileWidth: Double,
        tileHeight: Double,
        header: Double,
        inset: Double = 8
    ) -> Rendered? {
        guard !name.isEmpty, tileWidth > inset * 2, tileHeight > 4 else { return nil }
        if tooThin(width: tileWidth, height: tileHeight) { return nil }
        let available = tileWidth - inset * 2
        guard textWidth(sizeText, size: true) <= available else { return nil }
        let budget = lineBudget(tileHeight: tileHeight, header: header)
        guard budget.nameLines >= 1 else { return nil }
        for candidate in displayNames(name) {
            if let lines = wrap(candidate, available: available, maxLines: budget.nameLines),
               lines.count + 1 <= budget.totalLines {
                return Rendered(nameLines: lines, sizeLine: sizeText, combined: false)
            }
            if budget.sharedLine,
               textWidth(candidate) + textWidth(sizeText, size: true) + 10 <= available {
                return Rendered(nameLines: [candidate], sizeLine: sizeText, combined: true)
            }
        }
        return nil
    }

    /// Why a drawn label is illegal. Nil when the lines are whole tokens and the size is intact.
    public static func violation(
        name: String,
        sizeText: String,
        tileWidth: Double,
        tileHeight: Double,
        header: Double
    ) -> String? {
        guard let drawn = render(
            name: name, sizeText: sizeText, tileWidth: tileWidth, tileHeight: tileHeight, header: header
        ) else {
            return "no fitting label"
        }
        if drawn.sizeLine != sizeText { return "size line changed" }
        if drawn.nameLines.isEmpty { return "missing name" }
        let shown = drawn.nameLines.joined(separator: "")
        if shown.contains("…") {
            let parts = name.components(separatedBy: " / ")
            let allowed = parts.count >= 3 ? "\(parts[0]) / … / \(parts[parts.count - 1])" : ""
            let collapsed = drawn.nameLines.joined(separator: " ").replacingOccurrences(of: "  ", with: " ")
            if collapsed.replacingOccurrences(of: " / ", with: "/") != allowed.replacingOccurrences(of: " / ", with: "/")
                && !drawn.nameLines.joined(separator: " / ").contains(allowed) {
                // The ellipsis form is only legal as first / … / last, possibly wrapped.
                let flat = drawn.nameLines.joined().replacingOccurrences(of: " ", with: "")
                let expect = allowed.replacingOccurrences(of: " ", with: "")
                if flat != expect { return "ellipsis is not a chain collapse" }
            }
        }
        if breaksInsideToken(source: name, lines: drawn.nameLines) {
            return "mid-token break"
        }
        return nil
    }

    public static let minLabelWidth: Double = 40
    public static let minLabelHeight: Double = 36

    private static func lineBudget(tileHeight: Double, header: Double) -> (nameLines: Int, totalLines: Int, sharedLine: Bool) {
        let line: Double = 16
        if header > 0 {
            let total = max(1, Int(header / line))
            return (max(1, total - 1), total, total == 1 || header < 32)
        }
        let total = max(1, Int((tileHeight - 8) / line))
        return (max(1, total - 1), total, false)
    }

    /// Full chain, then `first / … / last` when the chain has a hidden middle.
    /// A trailing hash-like piece (`Atlas-gyeunrzcfqpoti`) can display as `Atlas`.
    private static func displayNames(_ name: String) -> [String] {
        var options = [name]
        let parts = name.components(separatedBy: " / ").filter { !$0.isEmpty }
        if parts.count >= 3 {
            options.insert("\(parts[0]) / … / \(parts[parts.count - 1])", at: 0)
        }
        if let token = runtimeTitle(name), !options.contains(token) {
            options.insert(token, at: 0)
        }
        if let prefix = readablePrefix(name), !options.contains(prefix) {
            options.append(prefix)
        }
        return options
    }

    /// `com_apple_MobileAsset_appleTVOSSimulatorRuntime` is the header `tvOS`.
    /// A Cryptex file keeps its own name.
    public static func runtimeTitle(_ name: String) -> String? {
        let lower = name.lowercased()
        guard lower.contains("mobileasset"), !lower.contains("cryptex"), !name.contains(".") else { return nil }
        let pieces = name.split(whereSeparator: { $0 == "-" || $0 == "_" }).map(String.init)
        return productToken(in: pieces)
    }

    /// Drops a long alphanumeric tail after `-` or `_`. The kept piece is a whole token.
    /// A simulator runtime keeps its product token, so the header is `xrOS` rather than `com-apple`.
    private static func readablePrefix(_ name: String) -> String? {
        let pieces = name.split(whereSeparator: { $0 == "-" || $0 == "_" }).map(String.init)
        guard pieces.count >= 2 else { return nil }
        let lower = name.lowercased()
        if !lower.contains("cryptex"), !name.contains("."),
           (name.contains("OS") || name.contains("os")), let product = productToken(in: pieces) {
            return product
        }
        let kept = pieces.filter { piece in
            let hashLike = piece.count >= 8 && piece.allSatisfy { $0.isLetter || $0.isNumber }
            return !hashLike
        }
        guard !kept.isEmpty, kept.count < pieces.count else { return nil }
        let vendor = Set(["com", "apple"])
        if kept.allSatisfy({ vendor.contains($0.lowercased()) }) { return nil }
        return kept.joined(separator: "-")
    }

    /// `com_apple_MobileAsset_xrOSSimulatorRuntime` displays as `xrOS`.
    private static func productToken(in pieces: [String]) -> String? {
        for piece in pieces {
            let lower = piece.lowercased()
            if lower.contains("xros") { return "xrOS" }
            if lower.contains("watchos") { return "watchOS" }
            if lower.contains("tvos") || lower.contains("appletv") { return "tvOS" }
            if lower.contains("ios") { return "iOS" }
        }
        return nil
    }

    private static func wrap(_ name: String, available: Double, maxLines: Int) -> [String]? {
        let words = tokens(name)
        guard !words.isEmpty, maxLines >= 1 else { return nil }
        var lines: [String] = []
        var line = ""
        for word in words {
            if textWidth(word) > available { return nil }
            let candidate = line.isEmpty ? word : line + word
            if textWidth(candidate) <= available {
                line = candidate
            } else {
                lines.append(line)
                line = word
                if lines.count >= maxLines { return nil }
            }
        }
        if !line.isEmpty { lines.append(line) }
        return lines.count <= maxLines ? lines : nil
    }

    /// Break only on spaces, ` / `, `-`, and `_`. A hash-like segment stays one word.
    static func tokens(_ name: String) -> [String] {
        var tokens: [String] = []
        let segments = name.components(separatedBy: " / ")
        for (index, segment) in segments.enumerated() {
            if index > 0 { tokens.append(" / ") }
            if segment == "…" || OpaqueName.isHashOrUUID(segment) {
                tokens.append(segment)
                continue
            }
            // A space or ` / ` is the break. `_` and `-` stay inside the word when
            // one of those is available, so a line does not end on the connector.
            let splitConnectors = !segment.contains(" ")
            var word = ""
            for character in segment {
                word.append(character)
                if character == " " || (splitConnectors && (character == "-" || character == "_")) {
                    tokens.append(word)
                    word = ""
                }
            }
            if !word.isEmpty { tokens.append(word) }
        }
        return tokens.filter { !$0.isEmpty }
    }

    /// True when a drawn line cuts a token that `tokens` would have kept whole.
    public static func breaksInsideToken(source: String, lines: [String]) -> Bool {
        let allowed = tokens(displayNames(source).first ?? source)
        let collapsed = tokens(displayNames(source).last ?? source)
        return !covers(lines, with: allowed) && !covers(lines, with: collapsed)
    }

    private static func covers(_ lines: [String], with tokens: [String]) -> Bool {
        let flat = lines.joined()
        var built = ""
        var index = 0
        for token in tokens {
            if index >= lines.count && built == flat { return true }
            let next = built + token
            if flat.hasPrefix(next) {
                built = next
                continue
            }
            // A line boundary may fall only on a token boundary, so the join of lines
            // must equal the join of a whole-token prefix.
            return false
        }
        return built == flat
    }

    private static func textWidth(_ text: String, size: Bool = false) -> Double {
        Double(text.count) * (size ? 6.8 : 7.6)
    }

    /// A strip this small cannot hold a name and a size, so it must not be drawn.
    public static func tooThin(width: Double, height: Double) -> Bool {
        width + 0.5 < minLabelWidth || height + 0.5 < minLabelHeight
    }
}

public struct TileGrid: Equatable, Sendable {
    public var originX: Double
    public var originY: Double
    public var cellWidth: Double
    public var cellHeight: Double
    public var columns: Int
    public var rows: Int
    public var buckets: [[Int]]

    public static let empty = TileGrid(
        originX: 0, originY: 0, cellWidth: 1, cellHeight: 1, columns: 0, rows: 0, buckets: []
    )

    public static func build(nodes: [TreemapNode], root: Int) -> TileGrid {
        guard nodes.indices.contains(root) else { return .empty }
        let bounds = nodes[root]
        guard bounds.width > 0, bounds.height > 0 else { return .empty }
        let columns = min(96, max(1, Int(ceil(bounds.width / 64))))
        let rows = min(96, max(1, Int(ceil(bounds.height / 64))))
        let cellWidth = bounds.width / Double(columns)
        let cellHeight = bounds.height / Double(rows)
        guard cellWidth > 0, cellHeight > 0 else { return .empty }
        var buckets = Array(repeating: [Int](), count: columns * rows)
        for index in nodes.indices where index != root {
            let node = nodes[index]
            guard node.width > 0, node.height > 0 else { continue }
            let x0 = clamp(Int(floor((node.x - bounds.x) / cellWidth)), 0, columns - 1)
            let y0 = clamp(Int(floor((node.y - bounds.y) / cellHeight)), 0, rows - 1)
            let x1 = clamp(Int(floor((node.x + node.width - bounds.x - 1e-6) / cellWidth)), 0, columns - 1)
            let y1 = clamp(Int(floor((node.y + node.height - bounds.y - 1e-6) / cellHeight)), 0, rows - 1)
            guard x0 <= x1, y0 <= y1 else { continue }
            for y in y0...y1 {
                for x in x0...x1 {
                    buckets[y * columns + x].append(index)
                }
            }
        }
        return TileGrid(
            originX: bounds.x,
            originY: bounds.y,
            cellWidth: cellWidth,
            cellHeight: cellHeight,
            columns: columns,
            rows: rows,
            buckets: buckets
        )
    }

    /// Smallest visible tile that contains the point. Looks only at the cells the rects were dropped into.
    public func hitIndex(nodes: [TreemapNode], x: Double, y: Double) -> Int? {
        guard columns > 0, rows > 0, cellWidth > 0, cellHeight > 0 else { return nil }
        let gx = Self.clamp(Int(floor((x - originX) / cellWidth)), 0, columns - 1)
        let gy = Self.clamp(Int(floor((y - originY) / cellHeight)), 0, rows - 1)
        var best: Int?
        var bestArea = Double.greatestFiniteMagnitude
        for oy in -1...1 {
            for ox in -1...1 {
                let cx = gx + ox
                let cy = gy + oy
                guard cx >= 0, cy >= 0, cx < columns, cy < rows else { continue }
                for index in buckets[cy * columns + cx] {
                    guard nodes.indices.contains(index) else { continue }
                    let node = nodes[index]
                    guard node.contains(x, y) else { continue }
                    let area = node.width * node.height
                    let isLeaf = node.childCount == 0
                    let bestIsLeaf = best.map { nodes[$0].childCount == 0 } ?? false
                    let deeper = best.map { nodes[$0].depth < node.depth } ?? false
                    if isLeaf != bestIsLeaf {
                        if isLeaf {
                            bestArea = area
                            best = index
                        }
                    } else if area < bestArea || (area == bestArea && deeper) {
                        bestArea = area
                        best = index
                    }
                }
            }
        }
        return best
    }

    /// ID of the smallest visible tile that contains the point.
    public func hit(nodes: [TreemapNode], x: Double, y: Double) -> UInt32? {
        hitIndex(nodes: nodes, x: x, y: y).map { nodes[$0].id }
    }

    private static func clamp(_ value: Int, _ low: Int, _ high: Int) -> Int {
        min(high, max(low, value))
    }
}

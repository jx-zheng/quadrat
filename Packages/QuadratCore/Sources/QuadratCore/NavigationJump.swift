import Foundation

/// One piece of the title-area path. The current location is not a button.
public struct CrumbSegment: Equatable, Sendable {
    public var name: String
    /// Zoom stack after a click. Empty is the volume root. Ignored when `clickable` is false.
    public var zoomStack: [UInt32]
    public var clickable: Bool

    public init(name: String, zoomStack: [UInt32], clickable: Bool) {
        self.name = name
        self.zoomStack = zoomStack
        self.clickable = clickable
    }
}

/// Breadcrumb clicks. A jump replaces the zoom stack once. It does not walk out a level at a time.
public enum CrumbJump {
    /// `names` and `ids` start at the volume root and end at the current location.
    /// `ids[0]` is the root and is not stored in the zoom stack.
    public static func segments(names: [String], ids: [UInt32], trailing: [String] = []) -> [CrumbSegment] {
        guard !names.isEmpty, names.count == ids.count else { return [] }
        var tail = trailing.filter { !$0.isEmpty }
        if let last = names.last {
            while tail.first == last { tail.removeFirst() }
        }
        var built: [CrumbSegment] = names.indices.map { index in
            let stack: [UInt32] = index == 0 ? [] : Array(ids[1...index])
            return CrumbSegment(name: names[index], zoomStack: stack, clickable: index < names.count - 1)
        }
        for name in tail {
            built.append(CrumbSegment(name: name, zoomStack: [], clickable: false))
        }
        return built
    }

    /// `nil` is a no-op: the current segment, a trailing name, or an index that is not in the path.
    /// An empty stack is a jump to the volume root.
    public static func jump(segments: [CrumbSegment], index: Int) -> [UInt32]? {
        guard segments.indices.contains(index), segments[index].clickable else { return nil }
        return segments[index].zoomStack
    }

    /// One replacement of the zoom stack. `forwardAppend` is the skipped levels, nearest first.
    public static func move(segments: [CrumbSegment], index: Int, currentStack: [UInt32]) -> (zoomStack: [UInt32], forwardAppend: [UInt32])? {
        guard let stack = jump(segments: segments, index: index) else { return nil }
        if stack == currentStack { return nil }
        let forward: [UInt32]
        if currentStack.starts(with: stack) {
            forward = Array(currentStack.dropFirst(stack.count).reversed())
        } else {
            forward = []
        }
        return (stack, forward)
    }

    /// Aggregate crumbs whose names and ids differ in length use the plain chain.
    public static func aligned(
        names: [String],
        ids: [UInt32],
        fallbackNames: [String],
        fallbackIDs: [UInt32]
    ) -> (names: [String], ids: [UInt32]) {
        if !names.isEmpty, names.count == ids.count {
            return (names, ids)
        }
        return (fallbackNames, fallbackIDs)
    }
}

/// What the title path draws when the row is narrower than every segment.
public enum CrumbSlot: Equatable, Sendable {
    /// Index into the full segment list.
    case segment(Int)
    /// Ancestors hidden between the root and the tail. Their indices stay clickable from a menu.
    case ellipsis(hidden: [Int])
}

public enum CrumbLayout {
    /// Keeps the root, the current segment, and the last one or two ancestors when the row overflows.
    /// A path that fits, including an exact fit, is unchanged. One name is always returned whole.
    public static func collapse(
        widths: [Double],
        available: Double,
        separator: Double,
        ellipsis: Double
    ) -> [CrumbSlot] {
        let count = widths.count
        guard count > 0 else { return [] }
        if count == 1 { return [.segment(0)] }
        let all = Array(0..<count)
        if fits(all, widths: widths, available: available, separator: separator, ellipsisWidth: ellipsis, withEllipsis: false) {
            return all.map { .segment($0) }
        }
        for ancestors in [2, 1] {
            guard count >= ancestors + 2 else { continue }
            let tailStart = count - 1 - ancestors
            let tail = Array(tailStart..<count)
            let hidden = Array(1..<tailStart)
            let shown = [0] + tail
            if hidden.isEmpty {
                if fits(shown, widths: widths, available: available, separator: separator, ellipsisWidth: ellipsis, withEllipsis: false) {
                    return shown.map { .segment($0) }
                }
                continue
            }
            if fits(shown, widths: widths, available: available, separator: separator, ellipsisWidth: ellipsis, withEllipsis: true) {
                return [.segment(0), .ellipsis(hidden: hidden)] + tail.map { .segment($0) }
            }
        }
        if count >= 3 {
            return [.segment(0), .ellipsis(hidden: Array(1..<(count - 1))), .segment(count - 1)]
        }
        return all.map { .segment($0) }
    }

    private static func fits(
        _ shown: [Int],
        widths: [Double],
        available: Double,
        separator: Double,
        ellipsisWidth: Double,
        withEllipsis: Bool
    ) -> Bool {
        let text = shown.reduce(0.0) { $0 + widths[$1] }
        let pieces = shown.count + (withEllipsis ? 1 : 0)
        let gaps = Double(max(0, pieces - 1)) * separator
        let mark = withEllipsis ? ellipsisWidth : 0
        return text + gaps + mark <= available
    }
}

/// What a click on a sidebar disk row does.
public enum DiskRowAction: Equatable, Sendable {
    /// The row is already the disk on screen. Return to its top level. Do not scan again.
    case resetToTop
    /// A different disk. The existing switch runs once.
    case switchDisk
}

public enum DiskRow {
    public static func action(currentID: String?, clickedID: String) -> DiskRowAction {
        if let currentID, currentID == clickedID {
            return .resetToTop
        }
        return .switchDisk
    }
}

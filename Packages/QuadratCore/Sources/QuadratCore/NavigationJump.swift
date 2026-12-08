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

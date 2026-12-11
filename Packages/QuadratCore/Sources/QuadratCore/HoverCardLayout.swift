import Foundation

/// Where the hover card sits relative to the cursor and the highlighted tile.
public enum HoverCardLayout {
    public static let offset: Double = 14
    public static let padding: Double = 8
    public static let cardWidth: Double = 232
    public static let cardHeight: Double = 96

    public struct Rect: Equatable, Sendable {
        public var x: Double
        public var y: Double
        public var width: Double
        public var height: Double

        public init(x: Double, y: Double, width: Double, height: Double) {
            self.x = x
            self.y = y
            self.width = width
            self.height = height
        }

        public var minX: Double { x }
        public var minY: Double { y }
        public var maxX: Double { x + width }
        public var maxY: Double { y + height }

        public func intersects(_ other: Rect) -> Bool {
            minX < other.maxX && maxX > other.minX && minY < other.maxY && maxY > other.minY
        }

        public func overlapArea(with other: Rect) -> Double {
            let width = min(maxX, other.maxX) - max(minX, other.minX)
            let height = min(maxY, other.maxY) - max(minY, other.minY)
            guard width > 0, height > 0 else { return 0 }
            return width * height
        }
    }

    /// Top-left of the card. Prefers just above-right of the cursor, flips at the
    /// window edge, and stays off the pointer.
    public static func origin(
        cursorX: Double,
        cursorY: Double,
        tile: Rect,
        boundsWidth: Double,
        boundsHeight: Double,
        cardWidth: Double = cardWidth,
        cardHeight: Double = cardHeight
    ) -> (x: Double, y: Double) {
        _ = tile
        let limitX = boundsWidth - padding - cardWidth
        let limitY = boundsHeight - padding - cardHeight

        func onScreen(_ x: Double, _ y: Double) -> Bool {
            x >= padding - 0.01 && y >= padding - 0.01 && x <= limitX + 0.01 && y <= limitY + 0.01
        }
        func missesCursor(_ x: Double, _ y: Double) -> Bool {
            cursorX < x || cursorX > x + cardWidth || cursorY < y || cursorY > y + cardHeight
        }
        func accept(_ x: Double, _ y: Double) -> (Double, Double)? {
            guard limitX >= padding, limitY >= padding, onScreen(x, y) else { return nil }
            return (x, y)
        }

        // Above-right of the pointer, then flip the axis that would leave the window.
        let raw: [(Double, Double)] = [
            (cursorX + offset, cursorY - offset - cardHeight),
            (cursorX - offset - cardWidth, cursorY - offset - cardHeight),
            (cursorX + offset, cursorY + offset),
            (cursorX - offset - cardWidth, cursorY + offset)
        ]
        for candidate in raw {
            if let placed = accept(candidate.0, candidate.1) { return placed }
        }
        // Narrow bounds: clamp to the visible treemap rect, preferring a slot not under the pointer.
        let clamped = raw.map { candidate in
            (
                min(max(padding, candidate.0), max(padding, limitX)),
                min(max(padding, candidate.1), max(padding, limitY))
            )
        }
        if let clear = clamped.first(where: { missesCursor($0.0, $0.1) }) {
            return clear
        }
        return clamped[0]
    }
}

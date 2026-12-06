import Foundation

/// Where the hover card sits relative to the cursor and the highlighted tile.
public enum HoverCardLayout {
    public static let offset: Double = 16
    public static let padding: Double = 8
    public static let cardWidth: Double = 280
    public static let cardHeight: Double = 140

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

    /// Top-left of the card. Prefers 16 pt below-right of the cursor, flips at the
    /// window edge, and does not cover the hovered tile when any on-screen spot is free.
    public static func origin(
        cursorX: Double,
        cursorY: Double,
        tile: Rect,
        boundsWidth: Double,
        boundsHeight: Double,
        cardWidth: Double = cardWidth,
        cardHeight: Double = cardHeight
    ) -> (x: Double, y: Double) {
        let limitX = boundsWidth - padding - cardWidth
        let limitY = boundsHeight - padding - cardHeight

        func misses(_ x: Double, _ y: Double) -> Bool {
            !Rect(x: x, y: y, width: cardWidth, height: cardHeight).intersects(tile)
        }
        func onScreen(_ x: Double, _ y: Double) -> Bool {
            x >= padding - 0.01 && y >= padding - 0.01 && x <= limitX + 0.01 && y <= limitY + 0.01
        }
        func accept(_ x: Double, _ y: Double) -> (Double, Double)? {
            guard limitX >= padding, limitY >= padding, onScreen(x, y), misses(x, y) else { return nil }
            return (x, y)
        }

        // Below-right of the pointer, then flip the axis that would leave the window.
        let raw: [(Double, Double)] = [
            (cursorX + offset, cursorY + offset),
            (cursorX - offset - cardWidth, cursorY + offset),
            (cursorX + offset, cursorY - offset - cardHeight),
            (cursorX - offset - cardWidth, cursorY - offset - cardHeight)
        ]
        for candidate in raw {
            if let placed = accept(candidate.0, candidate.1) { return placed }
        }
        for candidate in raw {
            let x = min(max(padding, candidate.0), max(padding, limitX))
            let y = min(max(padding, candidate.1), max(padding, limitY))
            if let placed = accept(x, y) { return placed }
        }

        // Just outside the tile, still biased toward the cursor.
        let beside: [(Double, Double)] = [
            (tile.maxX + offset, cursorY + offset),
            (tile.minX - offset - cardWidth, cursorY + offset),
            (cursorX + offset, tile.maxY + offset),
            (cursorX + offset, tile.minY - offset - cardHeight),
            (tile.maxX + offset, tile.maxY + offset),
            (tile.minX - offset - cardWidth, tile.maxY + offset),
            (tile.maxX + offset, tile.minY - offset - cardHeight),
            (tile.minX - offset - cardWidth, tile.minY - offset - cardHeight),
            (tile.maxX + offset, tile.minY),
            (tile.minX - offset - cardWidth, tile.minY),
            (tile.minX, tile.maxY + offset),
            (tile.maxX - cardWidth, tile.maxY + offset),
            (tile.minX, tile.minY - offset - cardHeight),
            (tile.maxX - cardWidth, tile.minY - offset - cardHeight)
        ]
        for candidate in beside {
            let x = min(max(padding, candidate.0), max(padding, limitX))
            let y = min(max(padding, candidate.1), max(padding, limitY))
            if let placed = accept(x, y) { return placed }
        }

        // Any in-window slot that misses the tile. Prefer the point closest to below-right of the cursor.
        if limitX >= padding, limitY >= padding {
            let preferredX = cursorX + offset
            let preferredY = cursorY + offset
            var best: (Double, Double, Double)?
            let steps = 16
            for row in 0...steps {
                for column in 0...steps {
                    let x = padding + (limitX - padding) * Double(column) / Double(steps)
                    let y = padding + (limitY - padding) * Double(row) / Double(steps)
                    guard misses(x, y) else { continue }
                    let dx = x - preferredX
                    let dy = y - preferredY
                    let score = dx * dx + dy * dy
                    if best == nil || score < best!.2 {
                        best = (x, y, score)
                    }
                }
            }
            if let best { return (best.0, best.1) }
        }

        // The tile covers every on-screen card. Use the corner farthest from the cursor.
        let corners = [
            (padding, padding),
            (max(padding, limitX), padding),
            (padding, max(padding, limitY)),
            (max(padding, limitX), max(padding, limitY))
        ]
        let ranked = corners.sorted { lhs, rhs in
            let ld = (lhs.0 - cursorX) * (lhs.0 - cursorX) + (lhs.1 - cursorY) * (lhs.1 - cursorY)
            let rd = (rhs.0 - cursorX) * (rhs.0 - cursorX) + (rhs.1 - cursorY) * (rhs.1 - cursorY)
            return ld > rd
        }
        return ranked[0]
    }
}

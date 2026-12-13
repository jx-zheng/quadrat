import AppKit
import os
import QuadratCore
import QuartzCore
import SwiftUI

struct HoverCardCopy {
    var title: String
    var path: String
    var size: String
    var meta: String
}

/// All tiles are rendered into a single WinDirStat-style recursive cushion bitmap on `tilesLayer`.
/// Hover only moves the highlight and card layers without redrawing tiles.
final class TreemapMapView: NSView {
    static let signposter = OSSignposter(subsystem: "app.quadrat.Quadrat", category: "treemap")

    var backingScale: CGFloat = 2
    var drawRects: [NSRect] = []
    var onHoverID: ((UInt32?) -> Void)?
    var onHoverPoint: ((CGPoint) -> Void)?
    var onClick: ((CGPoint) -> Void)?

    private let tilesLayer = CALayer()
    private let highlightLayer = CALayer()
    private let cursorLayer = CAShapeLayer()
    private let cardLayer = CALayer()
    private let cardTitle = CATextLayer()
    private let cardPath = CATextLayer()
    private let cardSize = CATextLayer()
    private let cardMeta = CATextLayer()
    private var tileLayout = TreemapLayout()
    private var rects: [UInt32: CGRect] = [:]
    private struct ColorKey: Hashable {
        let kind: ContentKind
        let scheme: ColorScheme
        let variant: UInt32
    }

    private static let noActions: [String: any CAAction] = [
        "bounds": NSNull(),
        "position": NSNull(),
        "frame": NSNull(),
        "backgroundColor": NSNull(),
        "contents": NSNull(),
        "hidden": NSNull(),
        "opacity": NSNull(),
        "sublayers": NSNull(),
        "zPosition": NSNull(),
        "path": NSNull(),
    ]

    private var shownPicture: MapPicture?
    private var shownScheme: ColorScheme?
    private var leafLayers: [CALayer] = []
    private var groupLayers: [CALayer] = []
    private var activeLeafCount: Int = 0
    private var activeGroupCount: Int = 0
    private var tileColorCache: [ColorKey: CGColor] = [:]
    private var tracking: NSTrackingArea?
    private var lastNotified: UInt32?
    private var lastCardID: UInt32?
    private var lastHoveredRect: CGRect?
    private var layingOut = false
    /// Set once the pointer has moved. Snapshots pin a hover without this.
    var trackedCursor: CGPoint?
    /// Increments on every delivered mouseMoved, including a move that stays on the same tile.
    private(set) var hoverSerial: UInt64 = 0
    private(set) var hoverChangedAt: CFTimeInterval = 0
    private(set) var hoverCommittedAt: CFTimeInterval = 0
    var cardCopy: ((UInt32) -> HoverCardCopy)?

    /// The card is built once. Hover only moves it and replaces its text.
    func positionCard(id: UInt32?, rect: CGRect? = nil, cursor: CGPoint?) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        guard let id, let rect = rect ?? rects[id] else {
            cardLayer.isHidden = true
            cursorLayer.isHidden = true
            lastCardID = nil
            CATransaction.commit()
            return
        }
        if id != lastCardID {
            let copy = cardCopy?(id) ?? HoverCardCopy(title: "", path: "", size: "", meta: "")
            cardTitle.string = copy.title
            cardPath.string = copy.path
            cardSize.string = copy.size
            cardMeta.string = copy.meta
            lastCardID = id
        }
        // A snapshot has no pointer yet. Pin it just inside the tile's bottom edge
        // so the card can sit in the 14 pt gap outside the tile, next to that point.
        let cursorX = Double(cursor?.x ?? rect.midX)
        let cursorY = Double(cursor?.y ?? (rect.maxY - 10))
        showCursor(at: CGPoint(x: cursorX, y: cursorY), snapshot: cursor == nil)
        let placed = HoverCardLayout.origin(
            cursorX: cursorX,
            cursorY: cursorY,
            tile: HoverCardLayout.Rect(x: rect.minX, y: rect.minY, width: rect.width, height: rect.height),
            boundsWidth: bounds.width,
            boundsHeight: bounds.height
        )
        cardLayer.frame = CGRect(
            x: placed.x, y: placed.y,
            width: HoverCardLayout.cardWidth, height: HoverCardLayout.cardHeight
        )
        cardLayer.isHidden = false
        CATransaction.commit()
    }

    /// A small pointer drawn for the pinned hover screenshot. Live moves use the system cursor.
    private func showCursor(at point: CGPoint, snapshot: Bool) {
        cursorLayer.isHidden = !snapshot
        guard snapshot else { return }
        cursorLayer.frame = CGRect(x: point.x - 1, y: point.y - 1, width: 16, height: 20)
    }

    /// True when the highlight layer is visible. The frame is in this view's flipped layer space.
    func highlightIsOnScreen() -> Bool {
        !highlightLayer.isHidden && highlightLayer.frame.width > 4 && highlightLayer.frame.height > 4
    }

    /// Rasterize the highlight and the card so the frame that shows them has been produced.
    func renderHoverFrame() {
        CATransaction.flush()
        highlightLayer.displayIfNeeded()
        cardLayer.displayIfNeeded()
    }

    override var isFlipped: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.isGeometryFlipped = true
        highlightLayer.borderWidth = 2
        highlightLayer.borderColor = NSColor.black.withAlphaComponent(0.9).cgColor
        highlightLayer.cornerRadius = 0
        highlightLayer.isHidden = true
        highlightLayer.zPosition = 1
        tilesLayer.frame = bounds
        tilesLayer.zPosition = 0
        tilesLayer.cornerRadius = 0
        tilesLayer.contentsGravity = .resize
        tilesLayer.magnificationFilter = .linear
        tilesLayer.minificationFilter = .linear
        tilesLayer.contentsScale = 1
        let arrow = CGMutablePath()
        arrow.move(to: CGPoint(x: 1, y: 1))
        arrow.addLine(to: CGPoint(x: 1, y: 16))
        arrow.addLine(to: CGPoint(x: 5, y: 12))
        arrow.addLine(to: CGPoint(x: 9, y: 19))
        arrow.addLine(to: CGPoint(x: 12, y: 17))
        arrow.addLine(to: CGPoint(x: 8, y: 11))
        arrow.addLine(to: CGPoint(x: 13, y: 11))
        arrow.closeSubpath()
        cursorLayer.path = arrow
        cursorLayer.fillColor = NSColor.white.cgColor
        cursorLayer.strokeColor = NSColor.black.cgColor
        cursorLayer.lineWidth = 1
        cursorLayer.isHidden = true
        cursorLayer.zPosition = 3
        layer?.addSublayer(tilesLayer)
        layer?.addSublayer(highlightLayer)
        installCard()
    }

    private func installCard() {
        cardLayer.cornerRadius = 12
        cardLayer.backgroundColor = NSColor.black.withAlphaComponent(0.88).cgColor
        cardLayer.shadowOpacity = 0.28
        cardLayer.shadowRadius = 14
        cardLayer.shadowOffset = CGSize(width: 0, height: 6)
        cardLayer.isHidden = true
        cardLayer.zPosition = 2
        cardLayer.masksToBounds = false
        func style(_ text: CATextLayer, size: CGFloat, alpha: CGFloat, frame: CGRect, wrap: Bool) {
            text.fontSize = size
            text.foregroundColor = NSColor.white.withAlphaComponent(alpha).cgColor
            text.alignmentMode = .left
            text.isWrapped = wrap
            text.truncationMode = .none
            text.contentsScale = 2
            text.frame = frame
            cardLayer.addSublayer(text)
        }
        style(cardTitle, size: 12, alpha: 1, frame: CGRect(x: 10, y: 6, width: 212, height: 16), wrap: false)
        style(cardPath, size: 10, alpha: 0.72, frame: CGRect(x: 10, y: 22, width: 212, height: 16), wrap: false)
        style(cardSize, size: 16, alpha: 1, frame: CGRect(x: 10, y: 40, width: 212, height: 20), wrap: false)
        style(cardMeta, size: 10, alpha: 0.72, frame: CGRect(x: 10, y: 62, width: 212, height: 28), wrap: true)
        layer?.addSublayer(cardLayer)
        layer?.addSublayer(cursorLayer)
    }

    required init?(coder: NSCoder) { nil }

    override func layout() {
        super.layout()
        guard !layingOut else { return }
        layingOut = true
        defer { layingOut = false }
        let scale = resolvedScale
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        tilesLayer.frame = bounds
        tilesLayer.contentsScale = scale
        highlightLayer.contentsScale = scale
        cardLayer.contentsScale = scale
        cardTitle.contentsScale = scale
        cardPath.contentsScale = scale
        cardSize.contentsScale = scale
        cardMeta.contentsScale = scale
        layer?.contentsScale = scale
        CATransaction.commit()
        if activeLeafCount == 0,
           let picture = shownPicture,
           !picture.tiles.isEmpty,
           let scheme = shownScheme {
            applyTiles(picture, scheme: scheme)
        }
        // The first SwiftUI update can run before the view has a size.
        // Place a pinned card again once the bounds are real.
        if trackedCursor == nil, let id = lastCardID, bounds.width > 8, bounds.height > 8 {
            positionCard(id: id, cursor: nil)
        }
    }

    var resolvedScale: CGFloat {
        max(backingScale, window?.backingScaleFactor ?? 1)
    }

    @discardableResult
    func show(picture: MapPicture, scheme: ColorScheme) -> Bool {
        if picture == shownPicture, scheme == shownScheme { return false }
        shownPicture = picture
        shownScheme = scheme
        trackedCursor = nil
        lastHoveredRect = nil
        lastNotified = nil
        positionCard(id: nil, cursor: nil)
        tileLayout = picture.layout
        rects.removeAll(keepingCapacity: true)
        for tile in picture.tiles {
            rects[tile.id] = CGRect(x: tile.x, y: tile.y, width: tile.width, height: tile.height)
        }
        applyTiles(picture, scheme: scheme)
        return true
    }

    func highlight(id: UInt32?) {
        highlight(rect: id.flatMap { rects[$0] })
    }

    func highlight(rect: CGRect?) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if let rect {
            highlightLayer.frame = rect.insetBy(dx: 1, dy: 1)
            highlightLayer.isHidden = false
        } else {
            highlightLayer.isHidden = true
        }
        CATransaction.commit()
    }

    /// The mouse-moved path. Hit-test, move the highlight, flush. Does not redraw tiles.
    @discardableResult
    func moveHover(to point: CGPoint) -> UInt32? {
        let hit = Self.signposter.beginInterval("hit-test")
        let hitIndex = tileLayout.index.hitIndex(nodes: tileLayout.nodes, x: point.x, y: point.y)
        let hitNode: TreemapNode? = hitIndex.flatMap { idx in
            let node = tileLayout.nodes[idx]
            guard rects[node.id] != nil, node.width >= 1, node.height >= 1 else { return nil }
            return node
        }
        let id = hitNode?.id
        let rect = hitNode.map { CGRect(x: $0.x, y: $0.y, width: $0.width, height: $0.height) }
        lastHoveredRect = rect
        Self.signposter.endInterval("hit-test", hit)

        let mark = Self.signposter.beginInterval("highlight")
        highlight(rect: rect)
        CATransaction.flush()
        Self.signposter.endInterval("highlight", mark)
        return id
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        tracking = area
    }

    override func mouseMoved(with event: NSEvent) {
        let frame = Self.signposter.beginInterval("hover-frame")
        let point = convert(event.locationInWindow, from: nil)
        trackedCursor = point
        let id = moveHover(to: point)
        hoverSerial &+= 1
        hoverChangedAt = CACurrentMediaTime()
        positionCard(id: id, rect: lastHoveredRect, cursor: point)
        CATransaction.flush()
        hoverCommittedAt = CACurrentMediaTime()
        Self.signposter.endInterval("hover-frame", frame)
        if id != lastNotified {
            lastNotified = id
            onHoverID?(id)
        }
    }

    override func mouseExited(with event: NSEvent) {
        trackedCursor = nil
        lastHoveredRect = nil
        highlight(rect: nil)
        positionCard(id: nil, cursor: nil)
        CATransaction.flush()
        if lastNotified != nil {
            lastNotified = nil
            onHoverID?(nil)
        }
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        onClick?(point)
    }

    override func draw(_ dirtyRect: NSRect) {
        drawRects.append(dirtyRect)
        let width = Int(dirtyRect.width)
        let height = Int(dirtyRect.height)
        Self.signposter.emitEvent("draw", "\(width)x\(height)")
    }

    func visibleLabelCount() -> Int { 0 }

    func renderedTileCount() -> Int { activeLeafCount }

    func hasCushionImage() -> Bool { activeLeafCount > 0 && CushionTextures.leaf != nil }

    private func cachedColor(kind: ContentKind, scheme: ColorScheme, variant: UInt32) -> CGColor {
        let key = ColorKey(kind: kind, scheme: scheme, variant: variant)
        if let cached = tileColorCache[key] {
            return cached
        }
        let rgb = QuadratTheme.components(kind, scheme, variant: variant)
        let color = NSColor(calibratedRed: rgb.0, green: rgb.1, blue: rgb.2, alpha: 1).cgColor
        tileColorCache[key] = color
        return color
    }

    private func updateHatch(_ box: CALayer, hatched: Bool, size: CGSize) {
        let existing = box.sublayers?.first(where: { $0.name == "hatch" }) as? CAShapeLayer
        guard hatched, size.width >= 2, size.height >= 2 else {
            existing?.isHidden = true
            return
        }
        let line: CAShapeLayer
        if let existing {
            line = existing
        } else {
            let fresh = CAShapeLayer()
            fresh.name = "hatch"
            fresh.actions = Self.noActions
            fresh.strokeColor = NSColor.white.withAlphaComponent(0.35).cgColor
            fresh.lineWidth = 1
            fresh.fillColor = nil
            fresh.zPosition = 1
            box.addSublayer(fresh)
            line = fresh
        }
        line.frame = CGRect(origin: .zero, size: size)
        let path = CGMutablePath()
        let spacing: CGFloat = 8
        let total = size.width + size.height
        var d: CGFloat = 0
        while d <= total {
            let x0 = max(0, d - size.height)
            let y0 = d - x0
            let x1 = min(size.width, d)
            let y1 = d - x1
            path.move(to: CGPoint(x: x0, y: y0))
            path.addLine(to: CGPoint(x: x1, y: y1))
            d += spacing
        }
        line.path = path
        line.isHidden = false
    }

    private func applyTiles(_ picture: MapPicture, scheme: ColorScheme) {
        let scale = resolvedScale
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        tilesLayer.frame = bounds
        tilesLayer.contents = nil
        tilesLayer.contentsScale = scale
        let canvas = scheme == .dark
            ? NSColor(calibratedRed: 0.11, green: 0.11, blue: 0.12, alpha: 1).cgColor
            : NSColor(calibratedWhite: 0.95, alpha: 1).cgColor
        tilesLayer.backgroundColor = canvas
        highlightLayer.borderColor = (scheme == .dark ? NSColor.white : NSColor.black).withAlphaComponent(0.9).cgColor

        let leafTexture = CushionTextures.leaf
        var leafUsed = 0
        for tile in picture.tiles where tile.width > 0 && tile.height > 0 {
            let frame = CGRect(x: tile.x, y: tile.y, width: tile.width, height: tile.height)
            let box: CALayer
            if leafUsed < leafLayers.count {
                box = leafLayers[leafUsed]
            } else {
                let fresh = CALayer()
                fresh.actions = Self.noActions
                fresh.cornerRadius = 0
                fresh.borderWidth = 0
                fresh.masksToBounds = false
                fresh.edgeAntialiasingMask = []
                fresh.contentsGravity = .resize
                fresh.magnificationFilter = .linear
                fresh.minificationFilter = .linear
                fresh.zPosition = 0
                fresh.contents = leafTexture
                tilesLayer.addSublayer(fresh)
                leafLayers.append(fresh)
                box = fresh
            }
            if box.contents == nil, let leafTexture {
                box.contents = leafTexture
            }
            box.frame = frame
            box.backgroundColor = cachedColor(kind: tile.kind, scheme: scheme, variant: UInt32(tile.id % 5))
            box.isHidden = false
            if tile.hatched || box.sublayers != nil {
                updateHatch(box, hatched: tile.hatched, size: frame.size)
            }
            leafUsed += 1
        }
        if leafUsed < activeLeafCount {
            for index in leafUsed..<activeLeafCount {
                leafLayers[index].isHidden = true
            }
        }
        activeLeafCount = leafUsed

        var groupUsed = 0
        let nodes = picture.layout.nodes
        let childIndex = picture.layout.childIndex
        let groupTextures = CushionTextures.groups
        for node in nodes where node.depth >= 1 && node.depth <= groupTextures.count && node.width >= 2 && node.height >= 2 && node.childCount > 0 {
            let start = node.childStart
            let end = start + node.childCount
            guard start >= 0, end <= childIndex.count else { continue }
            var hasVisibleChild = false
            for slot in start..<end {
                let childIdx = childIndex[slot]
                if nodes.indices.contains(childIdx),
                   nodes[childIdx].width >= 1,
                   nodes[childIdx].height >= 1 {
                    hasVisibleChild = true
                    break
                }
            }
            guard hasVisibleChild else { continue }

            let overlay: CALayer
            if groupUsed < groupLayers.count {
                overlay = groupLayers[groupUsed]
            } else {
                let fresh = CALayer()
                fresh.actions = Self.noActions
                fresh.backgroundColor = nil
                fresh.cornerRadius = 0
                fresh.borderWidth = 0
                fresh.masksToBounds = false
                fresh.edgeAntialiasingMask = []
                fresh.contentsGravity = .resize
                fresh.magnificationFilter = .linear
                fresh.minificationFilter = .linear
                tilesLayer.addSublayer(fresh)
                groupLayers.append(fresh)
                overlay = fresh
            }
            overlay.frame = CGRect(x: node.x, y: node.y, width: node.width, height: node.height)
            overlay.zPosition = 0.5 + 0.01 * CGFloat(node.depth)
            overlay.contents = groupTextures[node.depth - 1]
            overlay.isHidden = false
            groupUsed += 1
        }
        if groupUsed < activeGroupCount {
            for index in groupUsed..<activeGroupCount {
                groupLayers[index].isHidden = true
            }
        }
        activeGroupCount = groupUsed
        CATransaction.commit()
    }
}

/// Static scale-invariant van Wijk 2D parabolic cushion shadow & highlight textures composited by Core Animation.
private enum CushionTextures {
    private static let h0: Double = 0.55
    private static let attenuation: Double = 0.72

    static let leaf: CGImage? = makeOverlay(size: 128, height: h0, ambient: 0.62, diffuse: 0.56, specular: 0.28)

    static let groups: [CGImage?] = (1...3).map { depth in
        let scale = pow(attenuation, Double(depth - 1))
        let h = h0 * scale
        return makeOverlay(
            size: 64,
            height: h,
            ambient: 0.88 + 0.08 * (1.0 - scale),
            diffuse: 0.16 * scale,
            specular: 0.06 * scale
        )
    }

    private static func makeOverlay(
        size: Int,
        height h: Double,
        ambient: Double,
        diffuse: Double,
        specular: Double
    ) -> CGImage? {
        guard size > 0 else { return nil }
        let pixelCount = size * size
        var pixels = [UInt32](repeating: 0, count: pixelCount)
        let len = (1.0 + 1.0 + 20.25).squareRoot()
        let lx = -1.0 / len
        let ly = -1.0 / len
        let lz = 4.5 / len
        let invSize = 1.0 / Double(size)
        let slopeScale = 4.0 * h

        for py in 0..<size {
            let ny = (Double(py) + 0.5) * invSize
            let sy = slopeScale * (2.0 * ny - 1.0)
            let rowOffset = py * size
            for px in 0..<size {
                let nx = (Double(px) + 0.5) * invSize
                let sx = slopeScale * (2.0 * nx - 1.0)
                let cosTheta = max(0.0, (sx * lx + sy * ly + lz) / (sx * sx + sy * sy + 1.0).squareRoot())
                let sheen = pow(cosTheta, 6.0) * specular
                let brightness = ambient + diffuse * cosTheta + sheen
                if brightness >= 1.0 {
                    let a = UInt32(max(0, min(255, ((brightness - 1.0) * 255.0).rounded())))
                    pixels[rowOffset + px] = (a << 24) | (a << 16) | (a << 8) | a
                } else {
                    let a = UInt32(max(0, min(255, ((1.0 - brightness) * 255.0).rounded())))
                    pixels[rowOffset + px] = a << 24
                }
            }
        }

        let data = pixels.withUnsafeBytes { Data($0) }
        guard let provider = CGDataProvider(data: data as CFData) else { return nil }
        return CGImage(
            width: size,
            height: size,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: size * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue),
            provider: provider,
            decode: nil,
            shouldInterpolate: true,
            intent: .defaultIntent
        )
    }
}

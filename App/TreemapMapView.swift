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
    private var shownPicture: MapPicture?
    private var shownScheme: ColorScheme?
    private var renderedWidth: Int = 0
    private var renderedHeight: Int = 0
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
        tilesLayer.contentsScale = 1
        highlightLayer.contentsScale = scale
        cardLayer.contentsScale = scale
        cardTitle.contentsScale = scale
        cardPath.contentsScale = scale
        cardSize.contentsScale = scale
        cardMeta.contentsScale = scale
        layer?.contentsScale = scale
        CATransaction.commit()
        if let picture = shownPicture, let scheme = shownScheme {
            let targetW = Int(ceil(picture.width > 0 ? picture.width : bounds.width))
            let targetH = Int(ceil(picture.height > 0 ? picture.height : bounds.height))
            if targetW > 0, targetH > 0,
               (tilesLayer.contents == nil || targetW != renderedWidth || targetH != renderedHeight) {
                applyTiles(picture, scheme: scheme)
            }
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

    func renderedTileCount() -> Int { rects.count }

    func hasCushionImage() -> Bool { tilesLayer.contents != nil }

    private func applyTiles(_ picture: MapPicture, scheme: ColorScheme) {
        let targetW = Int(ceil(picture.width > 0 ? picture.width : bounds.width))
        let targetH = Int(ceil(picture.height > 0 ? picture.height : bounds.height))
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        tilesLayer.frame = bounds
        let canvas = scheme == .dark
            ? NSColor(calibratedRed: 0.11, green: 0.11, blue: 0.12, alpha: 1).cgColor
            : NSColor(calibratedWhite: 0.95, alpha: 1).cgColor
        tilesLayer.backgroundColor = canvas
        highlightLayer.borderColor = (scheme == .dark ? NSColor.white : NSColor.black).withAlphaComponent(0.9).cgColor
        tilesLayer.contents = nil
        if targetW > 0, targetH > 0 {
            tilesLayer.contents = CushionRenderer.render(
                picture: picture, width: targetW, height: targetH, scheme: scheme
            )
            renderedWidth = targetW
            renderedHeight = targetH
        } else {
            renderedWidth = 0
            renderedHeight = 0
        }
        CATransaction.commit()
    }
}

/// van Wijk & van de Wetering (1999) recursive 2D parabolic cushion shading.
/// Accumulates the quadratic height surface from parent folders down to leaf tiles
/// and rasterizes in parallel SIMD4 horizontal bands into a single viewport-sized CGImage.
private enum CushionRenderer {
    private struct Surface {
        var ax: Double = 0
        var bx: Double = 0
        var ay: Double = 0
        var by: Double = 0

        mutating func addRidge(x1: Double, x2: Double, y1: Double, y2: Double, height h: Double) {
            let w = x2 - x1
            if w > 0 {
                let f = 4.0 * h / w
                ax -= f
                bx += f * (x1 + x2)
            }
            let ht = y2 - y1
            if ht > 0 {
                let f = 4.0 * h / ht
                ay -= f
                by += f * (y1 + y2)
            }
        }
    }

    private struct LeafJob: Sendable {
        var ix0: Int
        var ix1: Int
        var iy0: Int
        var iy1: Int
        var baseR: Float
        var baseG: Float
        var baseB: Float
        var a2x: Float
        var negBx: Float
        var a2y: Float
        var negBy: Float
        var hatched: Bool
    }

    private struct SendablePixels: @unchecked Sendable {
        let ptr: UnsafeMutablePointer<UInt32>
    }

    private static let h0: Double = 0.5
    private static let attenuation: Double = 0.75
    private static let ambientF: Float = 0.15
    private static let diffuseF: Float = 0.85
    private static let lightLen: Double = (1.0 + 1.0 + 100.0).squareRoot()
    private static let lxF: Float = Float(-1.0 / lightLen)
    private static let lyF: Float = Float(-1.0 / lightLen)
    private static let lzF: Float = Float(10.0 / lightLen)

    static func render(picture: MapPicture, width: Int, height: Int, scheme: ColorScheme) -> CGImage? {
        guard width > 0, height > 0 else { return nil }

        var tileLookup: [UInt32: TileDraw] = [:]
        tileLookup.reserveCapacity(picture.tiles.count)
        for tile in picture.tiles {
            tileLookup[tile.id] = tile
        }

        var leaves: [LeafJob] = []
        leaves.reserveCapacity(max(64, picture.tiles.count))

        func enqueue(
            x: Double,
            y: Double,
            w: Double,
            h: Double,
            id: UInt32,
            kind: ContentKind,
            hatched: Bool,
            surface: Surface
        ) {
            let ix0 = max(0, min(width, Int(x.rounded())))
            let ix1 = max(ix0, min(width, Int((x + w).rounded())))
            let iy0 = max(0, min(height, Int(y.rounded())))
            let iy1 = max(iy0, min(height, Int((y + h).rounded())))
            guard ix0 < ix1, iy0 < iy1 else { return }

            let rgb = QuadratTheme.components(kind, scheme, variant: UInt32(id % 5))
            leaves.append(LeafJob(
                ix0: ix0,
                ix1: ix1,
                iy0: iy0,
                iy1: iy1,
                baseR: Float(rgb.0) * 255.0,
                baseG: Float(rgb.1) * 255.0,
                baseB: Float(rgb.2) * 255.0,
                a2x: Float(-2.0 * surface.ax),
                negBx: Float(-surface.bx),
                a2y: Float(-2.0 * surface.ay),
                negBy: Float(-surface.by),
                hatched: hatched
            ))
        }

        let nodes = picture.layout.nodes
        let childIndex = picture.layout.childIndex
        let root = picture.layout.root
        if nodes.indices.contains(root), nodes.count > 1 {
            func walk(_ nodeIndex: Int, surface: Surface) {
                let node = nodes[nodeIndex]
                guard node.width > 0, node.height > 0 else { return }
                var current = surface
                if node.depth >= 1 {
                    let h = h0 * pow(attenuation, Double(node.depth - 1))
                    current.addRidge(
                        x1: node.x, x2: node.x + node.width,
                        y1: node.y, y2: node.y + node.height,
                        height: h
                    )
                }
                var hasVisibleChild = false
                if node.childCount > 0 {
                    let start = node.childStart
                    let end = start + node.childCount
                    if start >= 0, end <= childIndex.count {
                        for slot in start..<end {
                            let childIdx = childIndex[slot]
                            if nodes.indices.contains(childIdx),
                               nodes[childIdx].width >= 1,
                               nodes[childIdx].height >= 1 {
                                hasVisibleChild = true
                                walk(childIdx, surface: current)
                            }
                        }
                    }
                }
                if !hasVisibleChild, node.depth >= 1, node.width >= 1, node.height >= 1 {
                    let tile = tileLookup[node.id]
                    enqueue(
                        x: node.x, y: node.y, w: node.width, h: node.height,
                        id: node.id,
                        kind: tile?.kind ?? .other,
                        hatched: tile?.hatched ?? false,
                        surface: current
                    )
                }
            }
            walk(root, surface: Surface())
        } else {
            for tile in picture.tiles where tile.width >= 1 && tile.height >= 1 {
                var surface = Surface()
                let h = h0 * pow(attenuation, Double(max(0, tile.depth - 1)))
                surface.addRidge(
                    x1: tile.x, x2: tile.x + tile.width,
                    y1: tile.y, y2: tile.y + tile.height,
                    height: h
                )
                enqueue(
                    x: tile.x, y: tile.y, w: tile.width, h: tile.height,
                    id: tile.id, kind: tile.kind, hatched: tile.hatched, surface: surface
                )
            }
        }

        let pixelCount = width * height
        let byteCount = pixelCount * 4
        let rawPtr = UnsafeMutableRawPointer.allocate(byteCount: byteCount, alignment: MemoryLayout<UInt32>.alignment)
        let basePtr = rawPtr.bindMemory(to: UInt32.self, capacity: pixelCount)
        let pixels = SendablePixels(ptr: basePtr)
        let bgPixel: UInt32 = scheme == .dark ? 0xFF1C_1C1E : 0xFFF2_F2F2
        let bandCount = (pixelCount >= 65_536 && height >= 8)
            ? min(8, max(1, ProcessInfo.processInfo.activeProcessorCount))
            : 1
        let leafSnapshot = leaves

        @Sendable
        func renderBand(_ band: Int) {
            let bandY0 = (height * band) / bandCount
            let bandY1 = (height * (band + 1)) / bandCount
            guard bandY0 < bandY1 else { return }
            let buffer = pixels.ptr
            let fillStart = bandY0 * width
            let fillCount = (bandY1 - bandY0) * width
            (buffer + fillStart).initialize(repeating: bgPixel, count: fillCount)

            let xOffset = SIMD4<Float>(0.5, 1.5, 2.5, 3.5)
            let lxVec = SIMD4<Float>(repeating: lxF)
            let ambientVec = SIMD4<Float>(repeating: ambientF)
            let diffuseVec = SIMD4<Float>(repeating: diffuseF)
            let zeroVec = SIMD4<Float>.zero
            let max255Vec = SIMD4<Float>(repeating: 255.0)

            for leaf in leafSnapshot {
                guard leaf.iy0 < bandY1, leaf.iy1 > bandY0 else { continue }
                let y0 = max(leaf.iy0, bandY0)
                let y1 = min(leaf.iy1, bandY1)
                let ix0 = leaf.ix0
                let ix1 = leaf.ix1
                let simdEnd = ix0 + ((ix1 - ix0) & ~3)

                if !leaf.hatched {
                    let a2x = leaf.a2x
                    let negBx = leaf.negBx
                    let a2xVec = SIMD4<Float>(repeating: a2x)
                    let negBxVec = SIMD4<Float>(repeating: negBx)
                    let baseR = leaf.baseR
                    let baseG = leaf.baseG
                    let baseB = leaf.baseB
                    let baseRVec = SIMD4<Float>(repeating: baseR)
                    let baseGVec = SIMD4<Float>(repeating: baseG)
                    let baseBVec = SIMD4<Float>(repeating: baseB)

                    for py in y0..<y1 {
                        let ny = leaf.a2y * (Float(py) + 0.5) + leaf.negBy
                        let nyTerm = ny * lyF + lzF
                        let nySqPlus1 = ny * ny + 1.0
                        let nyTermVec = SIMD4<Float>(repeating: nyTerm)
                        let nySqPlus1Vec = SIMD4<Float>(repeating: nySqPlus1)
                        let rowPtr = buffer + py * width

                        var px = ix0
                        while px < simdEnd {
                            let xVec = SIMD4<Float>(repeating: Float(px)) + xOffset
                            let nx = a2xVec * xVec + negBxVec
                            let denom = (nx * nx + nySqPlus1Vec).squareRoot()
                            let cosTheta = pointwiseMax(zeroVec, (nx * lxVec + nyTermVec) / denom)
                            let intensity = ambientVec + diffuseVec * cosTheta
                            let r = pointwiseMin(max255Vec, pointwiseMax(zeroVec, baseRVec * intensity))
                            let g = pointwiseMin(max255Vec, pointwiseMax(zeroVec, baseGVec * intensity))
                            let b = pointwiseMin(max255Vec, pointwiseMax(zeroVec, baseBVec * intensity))
                            rowPtr[px]     = 0xFF00_0000 | (UInt32(r[0]) << 16) | (UInt32(g[0]) << 8) | UInt32(b[0])
                            rowPtr[px + 1] = 0xFF00_0000 | (UInt32(r[1]) << 16) | (UInt32(g[1]) << 8) | UInt32(b[1])
                            rowPtr[px + 2] = 0xFF00_0000 | (UInt32(r[2]) << 16) | (UInt32(g[2]) << 8) | UInt32(b[2])
                            rowPtr[px + 3] = 0xFF00_0000 | (UInt32(r[3]) << 16) | (UInt32(g[3]) << 8) | UInt32(b[3])
                            px += 4
                        }
                        while px < ix1 {
                            let nx = a2x * (Float(px) + 0.5) + negBx
                            let cosTheta = (nx * lxF + nyTerm) / (nx * nx + nySqPlus1).squareRoot()
                            let intensity = ambientF + diffuseF * max(0.0, cosTheta)
                            let ri = UInt32(min(255.0, max(0.0, baseR * intensity)))
                            let gi = UInt32(min(255.0, max(0.0, baseG * intensity)))
                            let bi = UInt32(min(255.0, max(0.0, baseB * intensity)))
                            rowPtr[px] = 0xFF00_0000 | (ri << 16) | (gi << 8) | bi
                            px += 1
                        }
                    }
                } else {
                    let a2x = leaf.a2x
                    let negBx = leaf.negBx
                    let baseR = leaf.baseR
                    let baseG = leaf.baseG
                    let baseB = leaf.baseB
                    for py in y0..<y1 {
                        let ny = leaf.a2y * (Float(py) + 0.5) + leaf.negBy
                        let nyTerm = ny * lyF + lzF
                        let nySqPlus1 = ny * ny + 1.0
                        let rowPtr = buffer + py * width
                        for px in ix0..<ix1 {
                            let nx = a2x * (Float(px) + 0.5) + negBx
                            let cosTheta = (nx * lxF + nyTerm) / (nx * nx + nySqPlus1).squareRoot()
                            let intensity = ambientF + diffuseF * max(0.0, cosTheta)
                            var r = baseR * intensity
                            var g = baseG * intensity
                            var b = baseB * intensity
                            if (px + py) & 7 == 0 {
                                r = r * 0.65 + 255.0 * 0.35
                                g = g * 0.65 + 255.0 * 0.35
                                b = b * 0.65 + 255.0 * 0.35
                            }
                            let ri = UInt32(min(255.0, max(0.0, r)))
                            let gi = UInt32(min(255.0, max(0.0, g)))
                            let bi = UInt32(min(255.0, max(0.0, b)))
                            rowPtr[px] = 0xFF00_0000 | (ri << 16) | (gi << 8) | bi
                        }
                    }
                }
            }
        }

        if bandCount > 1 {
            DispatchQueue.concurrentPerform(iterations: bandCount) { band in
                renderBand(band)
            }
        } else {
            renderBand(0)
        }

        guard let provider = CGDataProvider(
            dataInfo: nil,
            data: UnsafeRawPointer(rawPtr),
            size: byteCount,
            releaseData: { _, data, _ in
                data.deallocate()
            }
        ) else {
            rawPtr.deallocate()
            return nil
        }
        return CGImage(
            width: width,
            height: height,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue),
            provider: provider,
            decode: nil,
            shouldInterpolate: true,
            intent: .defaultIntent
        )
    }
}

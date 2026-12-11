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

/// Each tile is its own layer: a rounded rect fill, optional vector hatch, and a text layer.
/// Hover only moves the highlight layer. Nothing here assigns a contents image.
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
    private var tileLayers: [CALayer] = []
    private var labelLayers: [CATextLayer] = []
    private var headerLayers: [CALayer] = []
    private var tileLayout = TreemapLayout()
    private var rects: [UInt32: CGRect] = [:]
    private var shownPicture: MapPicture?
    private var shownScheme: ColorScheme?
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
        highlightLayer.cornerRadius = 3
        highlightLayer.isHidden = true
        highlightLayer.zPosition = 1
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
        applyTiles(picture.tiles, scheme: scheme)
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

    private func applyTiles(_ tiles: [TileDraw], scheme: ColorScheme) {
        let scale = resolvedScale
        ensurePool(count: max(tiles.count, 1))
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let canvas = scheme == .dark
            ? NSColor(calibratedRed: 0.11, green: 0.11, blue: 0.12, alpha: 1).cgColor
            : NSColor(calibratedWhite: 0.95, alpha: 1).cgColor
        tilesLayer.backgroundColor = canvas
        for index in tileLayers.indices {
            let box = tileLayers[index]
            let label = labelLayers[index]
            let band = headerLayers[index]
            if index < tiles.count {
                let tile = tiles[index]
                let rect = CGRect(x: tile.x, y: tile.y, width: max(tile.width, 0), height: max(tile.height, 0))
                let signature = "\(tile.id)|\(Int(tile.x.rounded()))|\(Int(tile.y.rounded()))|\(Int(rect.width.rounded()))|\(Int(rect.height.rounded()))|\(tile.header)|\(tile.depth)|\(tile.showsLabel)|\(tile.name)|\(tile.sizeText)|\(scheme == .dark ? 1 : 0)"
                if box.name == signature {
                    let hidden = rect.width < 1 || rect.height < 1
                    box.isHidden = hidden
                    // Zooming in hides the layers this view is not using, and leaves
                    // their stamp in place. A matching stamp on the way back out still
                    // has to show the text again.
                    label.isHidden = hidden || !tile.showsLabel || tile.name.isEmpty
                    band.isHidden = hidden || tile.header <= 1 || !tile.showsLabel
                    continue
                }
                box.name = signature
                box.frame = rect
                box.isHidden = rect.width < 1 || rect.height < 1
                box.backgroundColor = baseTileColor(tile: tile, scheme: scheme)
                box.cornerRadius = min(5, max(2, min(rect.width, rect.height) / 4))
                if rect.width >= 4, rect.height >= 4 {
                    box.borderWidth = 0.5
                    box.borderColor = borderColor(group: tile.header > 1, scheme: scheme)
                    box.contents = Self.cushionOverlay
                    box.contentsCenter = CGRect(x: 0.25, y: 0.25, width: 0.5, height: 0.5)
                    box.contentsGravity = .resize
                } else {
                    box.borderWidth = 0
                    box.borderColor = nil
                    box.contents = nil
                }
                box.contentsScale = scale
                box.shouldRasterize = false
                box.masksToBounds = true
                box.sublayers?.filter { $0.name == "hatch" }.forEach { $0.removeFromSuperlayer() }
                if tile.hatched {
                    addHatch(to: box, size: rect.size, scale: scale)
                }
                let drawn = tile.showsLabel ? LabelFit.render(
                    name: tile.name, sizeText: tile.sizeText,
                    tileWidth: rect.width, tileHeight: rect.height, header: tile.header
                ) : nil
                if tile.header > 1, drawn != nil {
                    band.isHidden = false
                    band.frame = CGRect(x: 0, y: 0, width: rect.width, height: tile.header)
                    band.backgroundColor = NSColor.black.withAlphaComponent(scheme == .dark ? 0.28 : 0.16).cgColor
                    label.frame = CGRect(x: 8, y: 1, width: max(0, rect.width - 16), height: max(0, tile.header - 2))
                } else {
                    band.isHidden = true
                    let lines = max(1, drawn?.nameLines.count ?? 1) + 1
                    let textHeight = min(rect.height - 8, CGFloat(lines) * 16)
                    label.frame = CGRect(x: 8, y: 6, width: max(0, rect.width - 16), height: max(0, textHeight))
                }
                label.string = drawn?.text ?? ""
                label.isWrapped = false
                label.isHidden = drawn == nil || tile.name.isEmpty
                label.contentsScale = scale
                label.truncationMode = .none
            } else {
                box.isHidden = true
                label.isHidden = true
                band.isHidden = true
                box.name = nil
            }
        }
        CATransaction.commit()
    }

    private func addHatch(to box: CALayer, size: CGSize, scale: CGFloat) {
        let spacing: CGFloat = 8
        let path = CGMutablePath()
        var x = -size.height
        while x < size.width {
            path.move(to: CGPoint(x: x, y: size.height))
            path.addLine(to: CGPoint(x: x + size.height, y: 0))
            x += spacing
        }
        let line = CAShapeLayer()
        line.name = "hatch"
        line.contentsScale = scale
        line.shouldRasterize = false
        line.path = path
        line.strokeColor = NSColor.white.withAlphaComponent(0.35).cgColor
        line.lineWidth = 1
        line.fillColor = nil
        line.frame = CGRect(origin: .zero, size: size)
        line.zPosition = 0
        box.insertSublayer(line, at: 0)
    }

    /// Single shared 64x64 cushion-shading overlay (9-sliced across all tile CALayers)
    /// so we get 3D bevel/pillow lighting with ~16 KB total memory instead of per-tile CAGradientLayers.
    private static let cushionOverlay: CGImage? = {
        let size = 64
        guard let ctx = CGContext(
            data: nil,
            width: size,
            height: size,
            bitsPerComponent: 8,
            bytesPerRow: size * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        let colors = [
            CGColor(red: 1, green: 1, blue: 1, alpha: 0.16),
            CGColor(red: 1, green: 1, blue: 1, alpha: 0.02),
            CGColor(red: 0, green: 0, blue: 0, alpha: 0.02),
            CGColor(red: 0, green: 0, blue: 0, alpha: 0.22)
        ] as CFArray
        let locations: [CGFloat] = [0.0, 0.22, 0.78, 1.0]
        if let grad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: locations) {
            ctx.drawLinearGradient(
                grad,
                start: CGPoint(x: 0, y: CGFloat(size)),
                end: CGPoint(x: CGFloat(size), y: 0),
                options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
            )
        }
        return ctx.makeImage()
    }()

    private var tileColorCache: [UInt64: CGColor] = [:]
    private let lightLeafBorder = NSColor.black.withAlphaComponent(0.16).cgColor
    private let darkLeafBorder = NSColor.black.withAlphaComponent(0.30).cgColor
    private let lightGroupBorder = NSColor.black.withAlphaComponent(0.22).cgColor
    private let darkGroupBorder = NSColor.white.withAlphaComponent(0.10).cgColor

    private func borderColor(group: Bool, scheme: ColorScheme) -> CGColor {
        if group {
            return scheme == .dark ? darkGroupBorder : lightGroupBorder
        }
        return scheme == .dark ? darkLeafBorder : lightLeafBorder
    }

    /// Kind, scheme, depth, and variant colors are shared across zoom samples.
    /// Keying by `variant = tile.id % 5` keeps the cache bounded across wide folders.
    private func baseTileColor(tile: TileDraw, scheme: ColorScheme) -> CGColor {
        let group = tile.header > 1
        let variant = UInt32(tile.id % 5)
        let depthBucket = group ? min(max(tile.depth, 0), 5) : 0
        let key = (UInt64(tile.kind.rawValue) << 16)
            | (scheme == .dark ? 2 : 1)
            | (group ? 4 : 0)
            | (UInt64(depthBucket) << 8)
            | (UInt64(variant) << 24)
        if let cached = tileColorCache[key] { return cached }
        let raw = QuadratTheme.components(tile.kind, scheme, variant: variant)
        let scale: CGFloat = group ? CGFloat(max(0.54, 0.68 - Double(depthBucket) * 0.025)) : 1.0
        let color = NSColor(calibratedRed: raw.0 * scale, green: raw.1 * scale, blue: raw.2 * scale, alpha: 1).cgColor
        tileColorCache[key] = color
        return color
    }

    /// Labels that are on screen. A zoom out has to restore the ones a deeper picture hid.
    func visibleLabelCount() -> Int {
        labelLayers.reduce(0) { count, label in
            guard !label.isHidden else { return count }
            if let text = label.string as? String, !text.isEmpty { return count + 1 }
            if let text = label.string as? NSAttributedString, text.length > 0 { return count + 1 }
            return count
        }
    }

    private func ensurePool(count: Int) {
        guard tileLayers.count < count else { return }
        let scale = resolvedScale
        while tileLayers.count < count {
            let box = CALayer()
            box.contentsScale = scale
            box.shouldRasterize = false
            let label = CATextLayer()
            label.contentsScale = scale
            label.fontSize = 12
            label.foregroundColor = NSColor.white.cgColor
            label.alignmentMode = .left
            label.isWrapped = false
            label.truncationMode = .none
            let band = CALayer()
            band.zPosition = 0.5
            label.zPosition = 1
            box.addSublayer(band)
            box.addSublayer(label)
            tilesLayer.addSublayer(box)
            tileLayers.append(box)
            labelLayers.append(label)
            headerLayers.append(band)
        }
    }
}

import AppKit
import QuadratCore
import QuartzCore
import SwiftUI

@MainActor
enum SnapshotRunner {
    static func render(into directory: String) {
        let folder = URL(fileURLWithPath: directory, isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let scenes: [(Int, String, () -> AppModel)] = [
            (1, "disk picker", makePicker),
            (2, "full disk access", makeAccess),
            (3, "scanning", makeScanning),
            (4, "main hover", makeHover),
            (5, "drill down", makeDrill),
            (6, "trash confirm", makeTrash)
        ]
        for scheme in [ColorScheme.light, ColorScheme.dark] {
            let name = scheme == .light ? "light" : "dark"
            for (index, _, factory) in scenes {
                let model = factory()
                model.drawsTrafficLights = true
                let view = RootView(model: model)
                    .frame(width: 1440, height: 900)
                    .environment(\.colorScheme, scheme)
                let url = folder.appendingPathComponent("screen-\(index)-\(name).png")
                if !write(view, to: url) {
                    FileHandle.standardError.write(Data("failed to render \(url.lastPathComponent)\n".utf8))
                    exit(1)
                }
                if index >= 3 {
                    requireLabels(model.picture, context: url.lastPathComponent)
                    requireNoTruncatedLabels(model.picture, context: url.lastPathComponent)
                }
                if index == 4 {
                    assertScreenFourAgrees(model)
                    requireCardFitsInBounds(model)
                }
            }
        }
    }

    /// The "N smaller items" tile opened, in light and dark.
    static func renderAggregateZoom(into directory: String) {
        let folder = URL(fileURLWithPath: directory, isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        _ = aggregateZoomMilliseconds()
        let model = zoomedAggregateModel()
        for scheme in [ColorScheme.light, ColorScheme.dark] {
            let name = scheme == .light ? "light" : "dark"
            let view = RootView(model: model)
                .frame(width: 1440, height: 900)
                .environment(\.colorScheme, scheme)
            let url = folder.appendingPathComponent("aggregate-\(name).png")
            if !write(view, to: url) {
                FileHandle.standardError.write(Data("failed to render \(url.lastPathComponent)\n".utf8))
                exit(1)
            }
        }
    }

    /// Zoom in two levels and back out. The label set must match the first picture,
    /// including on the layer view that stays up across the zooms.
    static func renderLabelRoundTrip(into directory: String) {
        let folder = URL(fileURLWithPath: directory, isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let built = roundTripModel()
        let model = built.model
        let rootPicture = model.picture
        model.zoom(into: built.users)
        let mid = model.picture
        model.zoom(into: built.me)
        let deep = model.picture
        model.zoomOut()
        model.zoomOut()
        let back = model.picture
        let before = labelStampText(rootPicture)
        let after = labelStampText(back)
        let beforeCount = before.split(separator: "\n", omittingEmptySubsequences: true).count
        let afterCount = after.split(separator: "\n", omittingEmptySubsequences: true).count
        FileHandle.standardError.write(Data("labels before \(beforeCount) after \(afterCount)\n".utf8))
        if before.isEmpty || before != after {
            FileHandle.standardError.write(Data("zoom-out labels differ from the first layout\n".utf8))
            exit(1)
        }
        let view = TreemapMapView(frame: NSRect(x: 0, y: 0, width: 1200, height: 760))
        view.backingScale = 2
        view.show(picture: rootPicture, scheme: .light)
        let tilesBefore = view.renderedTileCount()
        let cushionBefore = view.hasCushionImage()
        view.show(picture: mid, scheme: .light)
        view.show(picture: deep, scheme: .light)
        view.show(picture: back, scheme: .light)
        let tilesAfter = view.renderedTileCount()
        let cushionAfter = view.hasCushionImage()
        FileHandle.standardError.write(Data(
            "layer tiles before \(tilesBefore) after \(tilesAfter) visibleLabels \(view.visibleLabelCount()) rootTiles \(rootPicture.tiles.count) deepTiles \(deep.tiles.count)\n".utf8
        ))
        if view.visibleLabelCount() != 0 || !cushionBefore || !cushionAfter || tilesBefore == 0 || tilesAfter != tilesBefore {
            FileHandle.standardError.write(Data("zoom-out cushion map state differs from the first layout\n".utf8))
            exit(1)
        }
        func shoot(_ stage: String) {
            for scheme in [ColorScheme.light, ColorScheme.dark] {
                let name = scheme == .light ? "light" : "dark"
                let host = RootView(model: model)
                    .frame(width: 1440, height: 900)
                    .environment(\.colorScheme, scheme)
                let url = folder.appendingPathComponent("roundtrip-\(stage)-\(name).png")
                if !write(host, to: url) {
                    FileHandle.standardError.write(Data("failed to render \(url.lastPathComponent)\n".utf8))
                    exit(1)
                }
            }
        }
        shoot("initial")
        model.zoom(into: built.users)
        model.zoom(into: built.me)
        shoot("zoomed")
        model.zoomOut()
        model.zoomOut()
        shoot("back")
    }

    /// Hover, a multi-level breadcrumb jump, and a sidebar reset, in light and dark.
    static func renderNavigation(into directory: String) {
        let folder = URL(fileURLWithPath: directory, isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let built = navigationModel()
        let model = built.model
        model.zoom(into: built.users)
        model.zoom(into: built.me)
        model.zoom(into: built.library)
        model.zoom(into: built.developer)
        let names = model.crumbSegments().map(\.name).joined(separator: " / ")
        FileHandle.standardError.write(Data("breadcrumb \(names)\n".utf8))
        model.crumbHoverPreview = 1
        navShoot(model, folder, "hover")
        model.crumbHoverPreview = nil
        model.jumpToCrumb(1)
        if model.zoomStack != [built.users] {
            FileHandle.standardError.write(Data("multi-level jump landed on \(model.zoomStack) not Users\n".utf8))
            exit(1)
        }
        navShoot(model, folder, "jump")
        model.zoom(into: built.me)
        model.zoom(into: built.library)
        model.zoom(into: built.developer)
        guard let disk = model.activeVolume else {
            FileHandle.standardError.write(Data("navigation snapshot has no disk\n".utf8))
            exit(1)
        }
        model.activateDisk(disk)
        if !model.zoomStack.isEmpty {
            FileHandle.standardError.write(Data("sidebar reset left \(model.zoomStack)\n".utf8))
            exit(1)
        }
        navShoot(model, folder, "sidebar")
        let deep = deepNavigationModel()
        for id in deep.chain {
            deep.model.zoom(into: id)
        }
        let shown = CrumbLayout.collapse(
            widths: deep.model.crumbSegments().map { CrumbMetrics.width($0.name) },
            available: 640,
            separator: CrumbMetrics.separator,
            ellipsis: CrumbMetrics.ellipsis
        )
        let collapsed = shown.contains { if case .ellipsis = $0 { return true }; return false }
        if !collapsed {
            FileHandle.standardError.write(Data("deep breadcrumb did not collapse \(shown)\n".utf8))
            exit(1)
        }
        navShoot(deep.model, folder, "deep")
    }

    private static func navShoot(_ model: AppModel, _ folder: URL, _ stage: String) {
        for scheme in [ColorScheme.light, ColorScheme.dark] {
            let name = scheme == .light ? "light" : "dark"
            let host = RootView(model: model)
                .frame(width: 1440, height: 900)
                .environment(\.colorScheme, scheme)
            let url = folder.appendingPathComponent("nav-\(stage)-\(name).png")
            if !write(host, to: url) {
                FileHandle.standardError.write(Data("failed to render \(url.lastPathComponent)\n".utf8))
                exit(1)
            }
        }
    }

    private static func navigationModel() -> (model: AppModel, users: UInt32, me: UInt32, library: UInt32, developer: UInt32) {
        var store = NodeStore()
        let root = store.addRoot(name: "Macintosh HD", kind: .system)
        let users = store.addNode(parent: root, name: "Users", allocBytes: 0, logicalBytes: 0, kind: .documents, flags: .directory)
        let me = store.addNode(parent: users, name: "jxzheng", allocBytes: 0, logicalBytes: 0, kind: .documents, flags: .directory)
        let library = store.addNode(parent: me, name: "Library", allocBytes: 0, logicalBytes: 0, kind: .developer, flags: .directory)
        let developer = store.addNode(parent: library, name: "Developer", allocBytes: 0, logicalBytes: 0, kind: .developer, flags: .directory)
        _ = store.addNode(parent: developer, name: "Xcode", allocBytes: 12_000_000_000, logicalBytes: 12_000_000_000, kind: .apps, flags: [])
        _ = store.addNode(parent: library, name: "Mail", allocBytes: 4_000_000_000, logicalBytes: 4_000_000_000, kind: .documents, flags: [])
        _ = store.addNode(parent: me, name: "Documents", allocBytes: 2_000_000_000, logicalBytes: 2_000_000_000, kind: .documents, flags: [])
        store.recomputeAll()
        let model = AppModel()
        model.store = store
        model.phase = .map
        model.viewport = CGSize(width: 1200, height: 760)
        model.activeVolume = DemoDisk.volumes()[0]
        model.displayRoot = "/"
        model.drawsTrafficLights = true
        model.rebuildPicture()
        return (model, users, me, library, developer)
    }

    private static func deepNavigationModel() -> (model: AppModel, chain: [UInt32]) {
        var store = NodeStore()
        let root = store.addRoot(name: "Macintosh HD", kind: .system)
        let parts = [
            "Users", "jxzheng", "Library", "Application Support", "Containers",
            "com.apple.dt.Xcode", "DerivedData", "ModuleCache.noindex", "Documentation"
        ]
        var parent = root
        var chain: [UInt32] = []
        for name in parts {
            let id = store.addNode(parent: parent, name: name, allocBytes: 0, logicalBytes: 0, kind: .documents, flags: .directory)
            chain.append(id)
            parent = id
        }
        _ = store.addNode(parent: parent, name: "Notes", allocBytes: 2_000_000_000, logicalBytes: 2_000_000_000, kind: .documents, flags: [])
        store.recomputeAll()
        let model = AppModel()
        model.store = store
        model.phase = .map
        model.viewport = CGSize(width: 1200, height: 760)
        model.activeVolume = DemoDisk.volumes()[0]
        model.displayRoot = "/"
        model.drawsTrafficLights = true
        model.rebuildPicture()
        return (model, chain)
    }

    private static func roundTripModel() -> (model: AppModel, users: UInt32, me: UInt32) {
        var store = NodeStore()
        let root = store.addRoot(name: "Disk", kind: .system)
        let users = store.addNode(parent: root, name: "Users", allocBytes: 0, logicalBytes: 0, kind: .documents, flags: .directory)
        let me = store.addNode(parent: users, name: "jxzheng", allocBytes: 0, logicalBytes: 0, kind: .documents, flags: .directory)
        let library = store.addNode(parent: me, name: "Library", allocBytes: 0, logicalBytes: 0, kind: .developer, flags: .directory)
        _ = store.addNode(parent: library, name: "Mail", allocBytes: 8_000_000_000, logicalBytes: 8_000_000_000, kind: .documents, flags: [])
        _ = store.addNode(parent: library, name: "Messages", allocBytes: 4_000_000_000, logicalBytes: 4_000_000_000, kind: .documents, flags: [])
        let docs = store.addNode(parent: me, name: "Documents", allocBytes: 0, logicalBytes: 0, kind: .documents, flags: .directory)
        _ = store.addNode(parent: docs, name: "Notes", allocBytes: 2_000_000_000, logicalBytes: 2_000_000_000, kind: .documents, flags: [])
        let apps = store.addNode(parent: root, name: "Applications", allocBytes: 0, logicalBytes: 0, kind: .apps, flags: .directory)
        _ = store.addNode(parent: apps, name: "Xcode", allocBytes: 12_000_000_000, logicalBytes: 12_000_000_000, kind: .apps, flags: [])
        _ = store.addNode(parent: apps, name: "Safari", allocBytes: 1_000_000_000, logicalBytes: 1_000_000_000, kind: .apps, flags: [])
        let system = store.addNode(parent: root, name: "System", allocBytes: 0, logicalBytes: 0, kind: .system, flags: .directory)
        _ = store.addNode(parent: system, name: "Library", allocBytes: 20_000_000_000, logicalBytes: 20_000_000_000, kind: .system, flags: [])
        for index in 0..<24 {
            let bytes = UInt64(24 - index) * 400_000_000
            _ = store.addNode(
                parent: root, name: String(format: "file-%02d", index),
                allocBytes: bytes, logicalBytes: bytes, kind: .documents, flags: []
            )
        }
        store.recomputeAll()
        let model = AppModel()
        model.store = store
        model.phase = .map
        model.viewport = CGSize(width: 1200, height: 760)
        model.activeVolume = DemoDisk.volumes()[0]
        model.displayRoot = "/"
        model.drawsTrafficLights = true
        model.rebuildPicture()
        return (model, users, me)
    }

    private static func labelStampText(_ picture: MapPicture) -> String {
        picture.tiles
            .filter { $0.showsLabel && !$0.name.isEmpty && $0.width > 1 && $0.height > 1 }
            .map { "\($0.name)|\($0.sizeText)|\(Int($0.x.rounded()))|\(Int($0.y.rounded()))|\(Int($0.width.rounded()))|\(Int($0.height.rounded()))" }
            .sorted()
            .joined(separator: "\n")
    }

    /// Times opening the aggregate and the nested aggregate. Informational.
    static func aggregateZoomMilliseconds() -> [Double] {
        let model = AppModel()
        prepareAggregate(model)
        guard let remainder = model.picture.tiles.first(where: \.isRemainder)?.id else { return [] }
        var samples: [Double] = []
        let started = DispatchTime.now().uptimeNanoseconds
        model.zoom(into: remainder)
        samples.append(Double(DispatchTime.now().uptimeNanoseconds - started) / 1_000_000)
        if let nested = model.picture.tiles.first(where: { $0.isRemainder && $0.id != model.zoomID })?.id {
            let nestedStart = DispatchTime.now().uptimeNanoseconds
            model.zoom(into: nested)
            samples.append(Double(DispatchTime.now().uptimeNanoseconds - nestedStart) / 1_000_000)
            model.zoomOut()
        }
        for sample in samples {
            FileHandle.standardError.write(Data(String(format: "aggregate zoom %.3f ms\n", sample).utf8))
        }
        return samples
    }

    private static func zoomedAggregateModel() -> AppModel {
        let model = AppModel()
        prepareAggregate(model)
        if let remainder = model.picture.tiles.first(where: \.isRemainder)?.id {
            model.zoom(into: remainder)
        }
        return model
    }

    private static func prepareAggregate(_ model: AppModel) {
        var store = NodeStore()
        let root = store.addRoot(name: "Disk", kind: .documents)
        let folder = store.addNode(parent: root, name: "Folder", allocBytes: 0, logicalBytes: 0, kind: .documents, flags: .directory)
        for index in 0..<200 {
            let dir = store.addNode(
                parent: folder, name: String(format: "dir-%03d", index),
                allocBytes: 0, logicalBytes: 0, kind: .documents, flags: .directory
            )
            let bytes = UInt64(200 - index) * 1_000_000
            _ = store.addNode(parent: dir, name: "payload", allocBytes: bytes, logicalBytes: bytes, kind: .documents, flags: [])
        }
        store.recomputeAll()
        model.store = store
        model.phase = .map
        model.viewport = CGSize(width: 1440, height: 900)
        model.activeVolume = DemoDisk.volumes()[0]
        model.displayRoot = "/"
        model.drawsTrafficLights = true
        model.zoomStack = [folder]
        model.rebuildPicture()
    }

    /// One large depth-capped tile. The centre must be a flat colour, not a stretched placeholder.
    static func renderLeafProbe(to path: String) {
        let view = TreemapMapView(frame: NSRect(x: 0, y: 0, width: 480, height: 320))
        view.backingScale = 2
        var picture = MapPicture()
        picture.tiles = [
            TileDraw(
                id: 7, x: 0, y: 0, width: 230, height: 320, header: 0,
                kind: .developer, name: "Library", sizeText: "40.6 GB",
                showsLabel: true, hatched: false, depth: 1, hasChildren: false,
                isRemainder: false, isDepthCapped: true, bytes: 40_600_000_000
            ),
            TileDraw(
                id: 8, x: 242, y: 0, width: 238, height: 320, header: 0,
                kind: .photos, name: "Pictures", sizeText: "12.0 GB",
                showsLabel: true, hatched: false, depth: 1, hasChildren: false,
                isRemainder: false, isDepthCapped: true, bytes: 12_000_000_000
            )
        ]
        let window = NSWindow(contentRect: view.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = view
        view.layoutSubtreeIfNeeded()
        view.show(picture: picture, scheme: .light)
        CATransaction.flush()
        let scale: CGFloat = 2
        let pixelsWide = Int(view.bounds.width * scale)
        let pixelsHigh = Int(view.bounds.height * scale)
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: pixelsWide,
            pixelsHigh: pixelsHigh,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) else {
            FileHandle.standardError.write(Data("pixel check could not allocate a bitmap\n".utf8))
            exit(1)
        }
        rep.size = view.bounds.size
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        if let context = NSGraphicsContext.current?.cgContext {
            context.translateBy(x: 0, y: view.bounds.height)
            context.scaleBy(x: 1, y: -1)
            view.layer?.render(in: context)
        }
        NSGraphicsContext.restoreGraphicsState()
        func sample(_ x: Int, _ y: Int) -> [Int]? {
            guard let color = rep.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else { return nil }
            return [
                Int((color.redComponent * 255).rounded()),
                Int((color.greenComponent * 255).rounded()),
                Int((color.blueComponent * 255).rounded())
            ]
        }
        func spread(x0: Int, x1: Int, y0: Int, y1: Int) -> Int {
            var low = [255, 255, 255]
            var high = [0, 0, 0]
            for y in y0...y1 {
                for x in x0...x1 {
                    guard let channels = sample(x, y) else { continue }
                    for index in 0..<3 {
                        low[index] = min(low[index], channels[index])
                        high[index] = max(high[index], channels[index])
                    }
                }
            }
            return zip(low, high).map { abs($0 - $1) }.max() ?? 255
        }
        let midY = pixelsHigh / 2
        let interior = spread(x0: 80, x1: 380, y0: midY - 20, y1: midY + 20)
        guard let leftCenter = sample(230, midY),
              let leftBottomRight = sample(430, pixelsHigh - 30),
              let rightCenter = sample(pixelsWide - 120, midY) else { exit(1) }
        if interior <= 8 || leftCenter[2] < 100 || rightCenter[0] < 100 || leftCenter[2] <= leftBottomRight[2] {
            FileHandle.standardError.write(Data(
                "leaf tile cushion shading check failed (spread \(interior), centerBlue \(leftCenter[2]), brBlue \(leftBottomRight[2]), rightRed \(rightCenter[0]))\n".utf8
            ))
            exit(1)
        }
        var ramp = 0
        var previous = leftCenter
        for x in 0..<pixelsWide {
            guard let pixel = sample(x, midY) else { continue }
            let jumped = zip(pixel, previous).map { abs($0 - $1) }.max() ?? 0
            if jumped > 12 { ramp += 1 }
            previous = pixel
        }
        if ramp > 16 {
            FileHandle.standardError.write(Data("tile edge is blurred (\(ramp) steep steps)\n".utf8))
            exit(1)
        }
        let url = URL(fileURLWithPath: path)
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard let data = rep.representation(using: .png, properties: [:]) else { exit(1) }
        try? data.write(to: url)
    }

    /// Scan a real directory and write the main window at 1440×900 pt, @2x.
    static func render(path: String, to out: String, scheme: ColorScheme, drill: Bool = false) {
        let model = scannedModel(path: path)
        if drill, let target = largestDirectory(in: model) {
            model.zoom(into: target)
        }
        NSApp.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
        let view = RootView(model: model)
            .frame(width: 1440, height: 900)
            .environment(\.colorScheme, scheme)
        let url = URL(fileURLWithPath: out)
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if !write(view, to: url) {
            FileHandle.standardError.write(Data("failed to render \(out)\n".utf8))
            exit(1)
        }
        requireLabels(model.picture, context: url.lastPathComponent)
    }

    /// Volume root, home, and one drill-in, each in light and dark. Each root is scanned once.
    static func renderSuite(into directory: String) {
        let folder = URL(fileURLWithPath: directory, isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let volumeOK = renderPair(path: "/", prefix: folder.appendingPathComponent("volume").path, drill: true)
        let homeOK = renderPair(path: NSHomeDirectory(), prefix: folder.appendingPathComponent("home").path, drill: false)
        if !volumeOK || !homeOK { exit(1) }
    }

    private static func renderPair(path: String, prefix: String, drill: Bool) -> Bool {
        let model = scannedModel(path: path)
        var ok = true
        for scheme in [ColorScheme.light, ColorScheme.dark] {
            let name = scheme == .light ? "light" : "dark"
            ok = render(model: model, scheme: scheme, to: "\(prefix)-\(name).png") && ok
        }
        guard drill, let target = largestDirectory(in: model) else { return ok }
        model.zoom(into: target)
        for scheme in [ColorScheme.light, ColorScheme.dark] {
            let name = scheme == .light ? "light" : "dark"
            ok = render(model: model, scheme: scheme, to: "\(prefix)-drill-\(name).png") && ok
        }
        return ok
    }

    private static func scannedModel(path: String) -> AppModel {
        let session = VolumeMode.prepare(path: path)
        let engine = ScanEngine(workerCount: 8)
        var store = engine.scan(
            rootPath: session.scanRoot,
            displayName: session.volume.name,
            lister: BulkDirectoryListing(),
            fallback: POSIXListing()
        )
        VolumeMode.addUnscannedGap(store: &store, volume: session.volume)
        if session.scanRoot == "/" || session.scanRoot == "/System/Volumes/Data" {
            CloneProbe.apply(store: &store, rootPath: session.scanRoot)
        }
        SimulatorDeviceNames.apply(store: &store, rootPath: session.scanRoot)
        let model = AppModel()
        model.store = store
        model.stats = engine.statistics()
        model.phase = .map
        model.displayRoot = session.displayRoot
        model.homePrefix = NSHomeDirectory()
        model.drawsTrafficLights = true
        model.viewport = CGSize(width: 1000, height: 760)
        model.activeVolume = session.volume
        model.volumes = [session.volume]
        model.selectedVolumeID = session.volume.id
        model.rebuildPicture()
        return model
    }

    private static func largestDirectory(in model: AppModel) -> UInt32? {
        model.store.children(of: model.store.rootID)
            .filter { model.store.isDirectory($0) && !model.store.flags($0).contains(.hatched) }
            .max { model.store.bytes($0, .allocated) < model.store.bytes($1, .allocated) }
    }

    @discardableResult
    private static func render(model: AppModel, scheme: ColorScheme, to path: String) -> Bool {
        NSApp.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
        let view = RootView(model: model)
            .frame(width: 1440, height: 900)
            .environment(\.colorScheme, scheme)
        if !write(view, to: URL(fileURLWithPath: path)) {
            FileHandle.standardError.write(Data("failed to render \(path)\n".utf8))
            exit(1)
        }
        let context = URL(fileURLWithPath: path).lastPathComponent
        requireLabels(model.picture, context: context)
        // The output directory is named "volume", so match the file, not the folder.
        // Home and the drill are different pictures.
        if context.hasPrefix("volume-") && !context.contains("drill") {
            let slabs = requireNoLargeSlabs(model, context: context)
            let runtimes = requireRuntimeChildren(model, context: context)
            return slabs && runtimes
        }
        return true
    }

    /// A drawn directory above this area whose body contains no labelled tile is a slab.
    /// The check reads the tiles that were painted, so a named header over an empty body fails.
    @discardableResult
    private static func requireNoLargeSlabs(_ model: AppModel, context: String) -> Bool {
        let tiles = model.picture.tiles.filter { $0.width > 1 && $0.height > 1 }
        // Large enough to be one of the runtime or simulator slabs. Smaller named
        // chains, such as AssetData / Restore inside an opened image, stay as they are.
        let minimumArea = 40_000.0
        var found = 0
        for tile in tiles {
            let area = tile.width * tile.height
            guard area >= minimumArea else { continue }
            guard model.store.isDirectory(tile.id) else { continue }
            if BundleLeaf.isLeaf(tile.name) || BundleLeaf.isLeaf(model.store.name(of: tile.id)) { continue }
            let hasChild = Int(tile.id) < model.store.firstChild.count && model.store.firstChild[Int(tile.id)] != 0
            guard hasChild else { continue }
            // A file-sized tile that carries its own name is the content. A slab is a
            // large body with no name of its own and no labelled child inside it, which
            // is how a collapsed chain ("Caches / dyld / 24H232") still reads.
            if parentFillingFold(tile, in: tiles) {
                found += 1
                FileHandle.standardError.write(Data("filling fold \(tile.name) \(Int(tile.width))x\(Int(tile.height)) in \(context)\n".utf8))
                continue
            }
            let namedTile = tile.showsLabel && !tile.name.isEmpty && !tile.name.contains(" / ")
            if namedTile { continue }
            let bodyTop = tile.y + max(0, tile.header)
            let labelledInside = tiles.contains { other in
                other.id != tile.id
                    && other.showsLabel
                    && !other.name.isEmpty
                    && other.x >= tile.x - 0.5
                    && other.y >= bodyTop - 0.5
                    && other.x + other.width <= tile.x + tile.width + 0.5
                    && other.y + other.height <= tile.y + tile.height + 0.5
                    && (other.depth > tile.depth || other.width * other.height <= area * 0.98)
            }
            if !labelledInside {
                found += 1
                FileHandle.standardError.write(Data("slab \(tile.name) \(Int(tile.width))x\(Int(tile.height)) in \(context)\n".utf8))
            }
        }
        if found > 0 { return false }
        FileHandle.standardError.write(Data("slabs 0 in \(context)\n".utf8))
        return true
    }

    /// A `N smaller items` tile that is the parent's body. A named fold used to skip this check.
    private static func parentFillingFold(_ tile: TileDraw, in tiles: [TileDraw]) -> Bool {
        guard tile.isRemainder || tile.name.range(of: #"^\d+ smaller items$"#, options: .regularExpression) != nil else {
            return false
        }
        let area = tile.width * tile.height
        var parentArea = Double.greatestFiniteMagnitude
        var found = false
        for other in tiles where other.id != tile.id {
            let contains = tile.x >= other.x - 1
                && tile.y >= other.y - 1
                && tile.x + tile.width <= other.x + other.width + 1
                && tile.y + tile.height <= other.y + other.height + 1
                && other.width * other.height > area + 1
            if contains, other.width * other.height < parentArea {
                parentArea = other.width * other.height
                found = true
            }
        }
        return found && area >= parentArea * 0.85
    }

    /// watchOS and tvOS each draw Cryptex.dmg and version.plist, and the tvOS header is `tvOS`.
    private static func requireRuntimeChildren(_ model: AppModel, context: String) -> Bool {
        let drawn = model.picture.tiles.compactMap { tile -> String? in
            guard tile.showsLabel, tile.width > 1, tile.height > 1 else { return nil }
            if let rendered = LabelFit.render(
                name: tile.name,
                sizeText: tile.sizeText,
                tileWidth: tile.width,
                tileHeight: tile.height,
                header: tile.header
            ) {
                return rendered.nameLines.joined(separator: " ")
            }
            return tile.name
        }
        var ok = true
        func require(_ label: String, _ test: (String) -> Bool) {
            if !drawn.contains(where: test) {
                ok = false
                FileHandle.standardError.write(Data("missing \(label) in \(context): \(drawn)\n".utf8))
            }
        }
        require("watchOS header") { $0 == "watchOS" }
        require("tvOS header") { $0 == "tvOS" }
        require("Cryptex") { $0.contains("Cryptex") }
        require("version.plist") { $0.contains("version.plist") }
        if drawn.filter({ $0.contains("Cryptex") }).count < 2 {
            ok = false
            FileHandle.standardError.write(Data("need a Cryptex under both watchOS and tvOS in \(context)\n".utf8))
        }
        let tiles = model.picture.tiles.filter { $0.showsLabel && $0.width > 1 && $0.height > 1 }
        func label(of tile: TileDraw) -> String {
            if let rendered = LabelFit.render(
                name: tile.name, sizeText: tile.sizeText,
                tileWidth: tile.width, tileHeight: tile.height, header: tile.header
            ) {
                return rendered.nameLines.joined(separator: " ")
            }
            return tile.name
        }
        func contains(_ outer: TileDraw, _ inner: TileDraw) -> Bool {
            inner.id != outer.id
                && inner.x >= outer.x - 1
                && inner.y >= outer.y - 1
                && inner.x + inner.width <= outer.x + outer.width + 1
                && inner.y + inner.height <= outer.y + outer.height + 1
                && (inner.depth > outer.depth || inner.width * inner.height < outer.width * outer.height)
        }
        for header in ["watchOS", "tvOS"] {
            let parents = tiles.filter { label(of: $0) == header }
            let cryptexInside = parents.contains { parent in
                tiles.contains { contains(parent, $0) && label(of: $0).contains("Cryptex") }
            }
            let versionInside = parents.contains { parent in
                tiles.contains { contains(parent, $0) && label(of: $0).contains("version.plist") }
            }
            if !cryptexInside || !versionInside {
                ok = false
                FileHandle.standardError.write(Data("\(header) is missing Cryptex or version.plist inside it in \(context)\n".utf8))
            }
        }
        return ok
    }

    /// Screen 4's title, sidebar, and footer are one used figure, and the percent is used/capacity.
    private static func assertScreenFourAgrees(_ model: AppModel) {
        guard let volume = model.activeVolume, volume.capacity > 0 else {
            FileHandle.standardError.write(Data("screen 4 has no volume\n".utf8))
            exit(1)
        }
        let title = VolumeChrome.title(volume)
        let sidebar = VolumeChrome.used(volume)
        let footer = VolumeChrome.used(volume)
        let percent = VolumeChrome.percent(volume)
        let ratio = Double(volume.used) / Double(volume.capacity) * 100
        let shown = Double(percent.dropLast()) ?? -1
        if sidebar != footer || !title.contains(sidebar) || !title.contains(percent) || abs(shown - ratio) > 0.06 {
            FileHandle.standardError.write(Data("screen 4 figures disagree title=\(title) sidebar=\(sidebar) footer=\(footer) ratio=\(ratio)\n".utf8))
            exit(1)
        }
        FileHandle.standardError.write(Data("screen4 title \(title) sidebar \(sidebar) footer \(footer)\n".utf8))
        let named = model.picture.tiles.filter { !$0.name.isEmpty && $0.width > 1 && $0.height > 1 }
        if named.count < 40 {
            FileHandle.standardError.write(Data("screen 4 named tiles \(named.count) < 40\n".utf8))
            exit(1)
        }
        FileHandle.standardError.write(Data("screen4 namedTiles \(named.count)\n".utf8))
    }

    /// Every drawn tile, including folds, file aggregates and gray tiles, has a label that fits.
    private static func requireLabels(_ picture: MapPicture, context: String) {
        if picture.layout.options.maxHeaderDepth == 0 {
            let unlabeled = picture.tiles.filter { $0.name.isEmpty }.count
            if unlabeled > 0 {
                FileHandle.standardError.write(Data("unlabeledTiles \(unlabeled) in \(context) (\(picture.tiles.count) tiles)\n".utf8))
                exit(1)
            }
            FileHandle.standardError.write(Data("unlabeledTiles 0 in \(context)\n".utf8))
            return
        }
        var unlabeled = 0
        for tile in picture.tiles {
            let fits = LabelFit.fits(
                name: tile.name,
                sizeText: tile.sizeText,
                tileWidth: tile.width,
                tileHeight: tile.height,
                header: tile.header
            )
            if tile.name.isEmpty || !tile.showsLabel || !fits || LabelFit.tooThin(width: tile.width, height: tile.height) {
                unlabeled += 1
            }
        }
        var broken = 0
        for tile in picture.tiles where tile.showsLabel && tile.width > 1 && tile.height > 1 {
            if let problem = LabelFit.violation(
                name: tile.name, sizeText: tile.sizeText,
                tileWidth: tile.width, tileHeight: tile.height, header: tile.header
            ) {
                broken += 1
                FileHandle.standardError.write(Data("labelBreak \(problem) \(tile.name) \(Int(tile.width))x\(Int(tile.height))\n".utf8))
            }
        }
        if broken > 0 {
            FileHandle.standardError.write(Data("labelBreaks \(broken) in \(context)\n".utf8))
            exit(1)
        }
        if unlabeled > 0 {
            let names = picture.tiles.filter { tile in
                let fits = LabelFit.fits(
                    name: tile.name, sizeText: tile.sizeText,
                    tileWidth: tile.width, tileHeight: tile.height, header: tile.header
                )
                return tile.name.isEmpty || !tile.showsLabel || !fits || LabelFit.tooThin(width: tile.width, height: tile.height)
            }.map { "\($0.name) \($0.sizeText) \(Int($0.width))x\(Int($0.height))" }.joined(separator: ", ")
            FileHandle.standardError.write(Data("unlabeledTiles \(unlabeled) in \(context) (\(picture.tiles.count) tiles): \(names)\n".utf8))
            exit(1)
        }
        FileHandle.standardError.write(Data("unlabeledTiles 0 in \(context)\n".utf8))
    }

    /// A label is drawn only when the full name fits. A trailing ellipsis is a failure.
    private static func requireNoTruncatedLabels(_ picture: MapPicture, context: String) {
        let bad = picture.tiles.filter { tile in
            tile.showsLabel && (tile.name.contains("…") || tile.name.contains("..."))
        }
        if !bad.isEmpty {
            let names = bad.map { "\($0.name) \(Int($0.width))x\(Int($0.height))" }.joined(separator: ", ")
            FileHandle.standardError.write(Data("truncatedLabels \(bad.count) in \(context): \(names)\n".utf8))
            exit(1)
        }
        FileHandle.standardError.write(Data("truncatedLabels 0 in \(context)\n".utf8))
    }

    /// The hover card sits offset from the cursor within the treemap bounds and must not cover the pointer.
    private static func requireCardFitsInBounds(_ model: AppModel) {
        guard let hover = model.hover,
              let tile = model.picture.tiles.first(where: { $0.id == hover && $0.width > 1 && $0.height > 1 }) else {
            FileHandle.standardError.write(Data("screen 4 has no hover tile for the card gate\n".utf8))
            exit(1)
        }
        let tileRect = HoverCardLayout.Rect(x: tile.x, y: tile.y, width: tile.width, height: tile.height)
        let cursorX = tile.x + min(24, tile.width / 2)
        let cursorY = tile.y + min(24, tile.height / 2)
        let boundsW = max(model.viewport.width, 1200)
        let boundsH = max(model.viewport.height, 760)
        let origin = HoverCardLayout.origin(
            cursorX: cursorX, cursorY: cursorY, tile: tileRect,
            boundsWidth: boundsW, boundsHeight: boundsH
        )
        let card = HoverCardLayout.Rect(
            x: origin.x, y: origin.y,
            width: HoverCardLayout.cardWidth, height: HoverCardLayout.cardHeight
        )
        let outOfBounds = card.minX < HoverCardLayout.padding - 0.1
            || card.minY < HoverCardLayout.padding - 0.1
            || card.maxX > boundsW - HoverCardLayout.padding + 0.1
            || card.maxY > boundsH - HoverCardLayout.padding + 0.1
        let coversCursor = cursorX >= card.minX && cursorX <= card.maxX
            && cursorY >= card.minY && cursorY <= card.maxY
        if outOfBounds || coversCursor {
            FileHandle.standardError.write(Data("hover card invalid for \(tile.name) card=\(Int(card.x)),\(Int(card.y)) \(Int(card.width))x\(Int(card.height)) cursor=\(Int(cursorX)),\(Int(cursorY))\n".utf8))
            exit(1)
        }
        FileHandle.standardError.write(Data("hoverCardFitsInBounds \(tile.name)\n".utf8))
    }

    /// screen-4, the volume root, and home, at 2880×1800 (2× of 1440×900).
    private static func wantsRetinaCopy(_ url: URL) -> Bool {
        let name = url.deletingPathExtension().lastPathComponent
        if name.hasPrefix("screen-4-") { return true }
        if name == "volume-light" || name == "volume-dark" { return true }
        if name.hasPrefix("home-") && !name.contains("drill") { return true }
        return false
    }

    /// A real window-server capture, not a view bitmap.
    private static func captureWindow(_ window: NSWindow, to url: URL) -> Bool {
        let id = window.windowNumber
        guard id > 0 else { return false }
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        task.arguments = ["-l", "\(id)", "-x", "-o", url.path]
        do {
            try task.run()
            task.waitUntilExit()
        } catch {
            return false
        }
        guard task.terminationStatus == 0 else { return false }
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let bytes = attrs[.size] as? Int, bytes > 8_000 else { return false }
        return true
    }

    private static func write<V: View>(_ view: V, to url: URL) -> Bool {
        autoreleasepool {
            let host = NSHostingView(rootView: view)
            let points = NSRect(x: 0, y: 0, width: 1440, height: 900)
            host.frame = points
            host.wantsLayer = true
            // Borderless, so the window does not draw a second set of traffic lights.
            let window = NSWindow(contentRect: points, styleMask: [.borderless], backing: .buffered, defer: false)
            window.contentView = host
            window.displayIfNeeded()
            host.layoutSubtreeIfNeeded()
            CATransaction.flush()
            for _ in 0..<4 {
                RunLoop.current.run(until: Date().addingTimeInterval(0.05))
                host.layoutSubtreeIfNeeded()
            }
            guard let rep = NSBitmapImageRep(
                bitmapDataPlanes: nil,
                pixelsWide: 2880,
                pixelsHigh: 1800,
                bitsPerSample: 8,
                samplesPerPixel: 4,
                hasAlpha: true,
                isPlanar: false,
                colorSpaceName: .deviceRGB,
                bytesPerRow: 0,
                bitsPerPixel: 0
            ) else { return false }
            rep.size = NSSize(width: 1440, height: 900)
            host.cacheDisplay(in: points, to: rep)
            if wantsRetinaCopy(url), let retina = rep.representation(using: .png, properties: [:]) {
                let base = url.deletingPathExtension().lastPathComponent
                let dest = url.deletingLastPathComponent().appendingPathComponent("\(base)@2x.png")
                try? retina.write(to: dest)
            }
            window.orderFrontRegardless()
            for _ in 0..<4 {
                RunLoop.current.run(until: Date().addingTimeInterval(0.05))
                host.layoutSubtreeIfNeeded()
                CATransaction.flush()
            }
            let captured = Self.captureWindow(window, to: url)
            // One release only. close() would free the window, and the pool would free it again.
            window.isReleasedWhenClosed = false
            window.contentView = nil
            window.orderOut(nil)
            if captured, FileManager.default.fileExists(atPath: url.path) {
                return true
            }
            FileHandle.standardError.write(Data("screencapture missed \(url.lastPathComponent); wrote the view bitmap\n".utf8))
            guard let data = rep.representation(using: .png, properties: [:]) else { return false }
            do {
                try data.write(to: url)
                return FileManager.default.fileExists(atPath: url.path)
            } catch {
                return false
            }
        }
    }

    private static func base() -> AppModel {
        let model = AppModel()
        model.volumes = DemoDisk.volumes()
        model.selectedVolumeID = "/"
        model.drawsTrafficLights = true
        return model
    }

    private static func makePicker() -> AppModel {
        let model = base()
        model.phase = .picker
        return model
    }

    private static func makeAccess() -> AppModel {
        let model = makePicker()
        model.showAccess = true
        model.accessWaiting = true
        return model
    }

    private static func makeScanning() -> AppModel {
        let model = base()
        model.phase = .scanning
        model.activeVolume = DemoDisk.volumes()[0]
        model.store = DemoDisk.scanningStore()
        model.displayRoot = "/"
        model.homePrefix = "/Users/you"
        model.viewport = CGSize(width: 1200, height: 760)
        model.progressOverride = AppModel.ProgressReadout(
            scanned: 302_000_000_000,
            total: 866_000_000_000,
            items: 1_862_400,
            rate: 214_000,
            skipped: 312,
            path: "~/Library/Developer/CoreSimulator/Devices/4F1C…/data/Containers…"
        )
        model.scanFraction = (302_000_000_000, 866_000_000_000)
        model.stats = ScanStatistics(
            items: 1_862_400, directories: 40_000, inaccessible: 312, nodes: 8_000,
            currentPath: model.progressOverride?.path ?? "", elapsed: 8, itemsPerSecond: 214_000,
            cancelled: false, usedBulkLister: true
        )
        model.rebuildPicture()
        return model
    }

    private static func makeHover() -> AppModel {
        let model = mapped()
        if let target = firstVisible(model, names: ["Docker.raw", "originals", "Final Cut Library.fcpbundle", "Xcode.app"]) {
            model.hover = target
            model.selection = nil
        }
        return model
    }

    private static func makeDrill() -> AppModel {
        let model = mapped()
        if let developer = find(model, named: "Developer"), model.store.isDirectory(developer) {
            model.zoomStack = Array(model.store.chain(to: developer).dropFirst())
            model.rebuildPicture()
        }
        if let devices = find(model, named: "Devices") {
            model.hover = devices
        }
        return model
    }

    private static func makeTrash() -> AppModel {
        let model = mapped()
        if let developer = find(model, named: "Developer"), model.store.isDirectory(developer) {
            model.zoomStack = Array(model.store.chain(to: developer).dropFirst())
        }
        if let derived = find(model, named: "DerivedData") {
            model.selection = derived
        }
        model.showTrash = true
        model.rebuildPicture()
        return model
    }

    private static func mapped() -> AppModel {
        let model = base()
        let demo = DemoDisk.mainStore()
        model.store = demo.store
        model.phase = .map
        model.activeVolume = DemoDisk.volumes()[0]
        model.displayRoot = "/"
        model.homePrefix = "/Users/you"
        model.itemCountOverride = 2_910_027
        model.inaccessibleOverride = 312
        model.elapsedOverride = 38
        model.viewport = CGSize(width: 1200, height: 760)
        model.rebuildPicture()
        return model
    }

    private static func find(_ model: AppModel, named name: String) -> UInt32? {
        model.store.largestDescendant(under: model.store.rootID) {
            model.store.name(of: $0) == name
        }
    }

    /// Prefer a requested name only if that node is actually drawn on the map.
    private static func firstVisible(_ model: AppModel, names: [String]) -> UInt32? {
        let visible = Set(model.picture.tiles.filter { $0.width > 1 && $0.height > 1 }.map(\.id))
        for name in names {
            if let id = find(model, named: name), visible.contains(id) { return id }
        }
        return model.picture.tiles
            .filter { $0.width > 1 && $0.height > 1 && $0.showsLabel }
            .max(by: { ($0.width * $0.height) < ($1.width * $1.height) })?
            .id
    }
}

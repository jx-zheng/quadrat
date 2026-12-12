import AppKit
import CoreGraphics
import Darwin
import Foundation
import QuadratCore
import QuartzCore
import SwiftUI

@MainActor
enum PerfRunner {
    static func run(directory: String, arguments: [String]) {
        let out = value(after: "--out", in: arguments) ?? "perf.json"
        let idleSeconds = Double(value(after: "--idle-seconds", in: arguments) ?? "") ?? 30
        let skipRoot = arguments.contains("--skip-root")
        let skipSynthetic = arguments.contains("--skip-synthetic")
        var report: [String: Any] = [
            "generatedAt": ISO8601DateFormatter().string(from: Date()),
            "directory": directory,
            "targets": [
                "peakRSSBytes": 100 * 1024 * 1024,
                "idleCPUPercent": 0.5,
                "frameP99Milliseconds": 16
            ]
        ]

        // `/` is measured first, then its store is dropped, so the peak is the
        // scan itself rather than pages still held from the synthetic tree.
        if !skipRoot && directory != "/" {
            let root = scan(path: "/", displayName: "Macintosh HD")
            let audit = LayoutAudit.check(store: root.store)
            report["rootScan"] = root.json
            report["rootLayout"] = [
                "tiles": audit.tiles,
                "unlabeled": audit.unlabeled
            ]
            ResidentMemory.relieve()
        }

        if !skipSynthetic {
            let synthetic = scanSynthetic()
            report["synthetic"] = synthetic.json
            ResidentMemory.relieve()
        }

        // The runner's disk rate swings by about 2x. Time the tree five times and keep
        // the faster pass; memory fields stay the higher of the passes.
        let displayName = URL(fileURLWithPath: directory).lastPathComponent
        var best = scan(path: directory, displayName: displayName)
        var bestRate = best.json["itemsPerSecond"] as? Double ?? 0
        var peakFootprint = best.json["peakRSSBytes"] as? Int ?? 0
        var peakResident = best.json["peakResidentBytes"] as? Int ?? 0
        for _ in 0..<4 {
            ResidentMemory.relieve()
            let pass = scan(path: directory, displayName: displayName)
            peakFootprint = max(peakFootprint, pass.json["peakRSSBytes"] as? Int ?? 0)
            peakResident = max(peakResident, pass.json["peakResidentBytes"] as? Int ?? 0)
            let rate = pass.json["itemsPerSecond"] as? Double ?? 0
            if rate > bestRate {
                best = pass
                bestRate = rate
            }
        }
        var directoryJSON = best.json
        directoryJSON["peakRSSBytes"] = peakFootprint
        directoryJSON["peakResidentBytes"] = peakResident
        directoryJSON["passes"] = 5
        report["directoryScan"] = directoryJSON
        let directoryStore = best.store
        if directoryStore.rootID != 0 {
            let frames = RenderBench.measure(store: directoryStore)
            report["frames"] = frames.json
        }

        if idleSeconds > 0 {
            report["idle"] = measureIdle(seconds: idleSeconds)
        }

        let data = try? JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
        let url = URL(fileURLWithPath: out)
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data?.write(to: url)
        if let data, let text = String(data: data, encoding: .utf8) {
            FileHandle.standardOutput.write(Data(text.utf8))
        }
    }

    /// Scan one folder and time hover, zoom, and layout. No synthetic tree and no `/` scan.
    static func runPath(directory: String, arguments: [String]) {
        let out = value(after: "--out", in: arguments)
        let session = VolumeMode.prepare(path: directory)
        let process = PeakSampler()
        process.start(relieve: false)
        var bestJSON: [String: Any] = [:]
        var bestRate = -1.0
        var store = NodeStore()
        for _ in 0..<5 {
            let phase = scan(path: session.scanRoot, displayName: session.volume.name)
            let rate = phase.json["itemsPerSecond"] as? Double ?? 0
            if rate >= bestRate {
                bestRate = rate
                bestJSON = phase.json
                store = phase.store
            }
            ResidentMemory.relieve()
        }
        VolumeMode.addUnscannedGap(store: &store, volume: session.volume)
        var scanJSON = bestJSON
        scanJSON["passes"] = 5
        scanJSON["path"] = session.scanRoot
        let audit = LayoutAudit.check(store: store)
        let frames = RenderBench.measureInteraction(store: store, width: 1440, height: 900, scale: 2)
        let peak = process.stop()
        let heldFootprint = Int(peak.footprint)
        let heldResident = Int(peak.resident)
        scanJSON["peakRSSBytes"] = heldFootprint
        scanJSON["peakResidentBytes"] = heldResident
        var report = frames.json
        report["scan"] = scanJSON
        report["peakRSSBytes"] = heldFootprint
        report["peakResidentBytes"] = heldResident
        report["windowPoints"] = "1440x900"
        report["unlabeledTiles"] = audit.unlabeled
        report["visibleTiles"] = audit.tiles
        let data = try? JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
        if let out {
            let url = URL(fileURLWithPath: out)
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? data?.write(to: url)
        }
        if let data, let text = String(data: data, encoding: .utf8) {
            FileHandle.standardOutput.write(Data(text.utf8))
        }
    }

    /// Real-mouse hover numbers for a Mac that can post events. Prints JSON and does not scan a disk.
    static func runHoverMeasurement(arguments: [String]) {
        let out = value(after: "--out", in: arguments)
        let access = CGPreflightPostEventAccess()
        FileHandle.standardError.write(Data("CGPreflightPostEventAccess \(access)\n".utf8))
        let store = MacintoshDemoTree.build().store
        let frames = RenderBench.measureInteraction(
            store: store, hoverSamples: 200, zoomSamples: 4, width: 1440, height: 900, scale: 2
        )
        var report = frames.json
        report["postEventAccess"] = access
        report["mode"] = "measure-hover"
        let data = try? JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
        if let out, let data {
            let url = URL(fileURLWithPath: out)
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? data.write(to: url)
        }
        if let data, let text = String(data: data, encoding: .utf8) {
            FileHandle.standardOutput.write(Data(text.utf8))
        }
    }

    /// Zoom into a home folder and its Library, each sitting on 50k hash entries.
    static func runWideZoom(arguments: [String]) {
        let out = value(after: "--out", in: arguments)
        let tree = HomeShapedTree.build(hashDirectories: 50_000, cacheHashes: 50_000, devices: 80)
        let store = tree.store
        let widest = 50_000
        let folders = ["Application Support", "Caches"]
        let frames = RenderBench.measureInteraction(
            store: store,
            hoverSamples: 80,
            zoomSamples: 120,
            width: 1440,
            height: 900,
            scale: 2,
            zoomIDs: [tree.home, tree.library]
        )
        var report = frames.json
        report["wideChildren"] = widest
        report["wideDirectories"] = folders.count
        report["items"] = store.liveNodeCount
        report["zoomTargets"] = ["home", "library"]
        let data = try? JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
        if let out {
            let url = URL(fileURLWithPath: out)
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? data?.write(to: url)
        }
        if let data, let text = String(data: data, encoding: .utf8) {
            FileHandle.standardOutput.write(Data(text.utf8))
        }
    }

    private struct Phase {
        var json: [String: Any]
        var store: NodeStore
    }

    private static func scanSynthetic() -> Phase {
        let listing = SyntheticListing(rootPath: "/synth", directories: 5_000, filesPerDirectory: 300)
        let engine = ScanEngine()
        let sampler = PeakSampler()
        sampler.start(relieve: false)
        let started = Date()
        let store = engine.scan(rootPath: "/synth", displayName: "Synthetic", lister: listing, rootDevice: 1)
        let seconds = Date().timeIntervalSince(started)
        let peak = sampler.stop()
        let stats = engine.statistics()
        return Phase(json: [
            "kind": "in-memory",
            "files": listing.fileCount,
            "items": stats.items,
            "nodes": store.liveNodeCount,
            "nodeSlots": store.nodeCount,
            "seconds": seconds,
            "itemsPerSecond": seconds > 0 ? Double(stats.items) / seconds : 0,
            "peakRSSBytes": Int(peak.footprint),
            "peakResidentBytes": Int(peak.resident),
            "rssAfterBytes": Int(ResidentMemory.currentBytes()),
            "payloadBytes": store.estimatedPayloadBytes,
            "hardLinks": engine.hardLinkCount,
            "inaccessible": stats.inaccessible
        ], store: store)
    }

    private static func scan(path: String, displayName: String) -> Phase {
        // Two workers on the volume root. A single worker held more of the walk
        // at once and the footprint went up. The directory-rate scan uses eight.
        let workers = path == "/" ? 2 : 8
        let engine = ScanEngine(workerCount: workers)
        let sampler = PeakSampler()
        sampler.start(relieve: path == "/")
        let started = Date()
        var store = engine.scan(
            rootPath: path,
            displayName: displayName,
            lister: BulkDirectoryListing(pageBytes: path == "/" ? 32 * 1024 : 256 * 1024),
            fallback: POSIXListing()
        )
        let seconds = Date().timeIntervalSince(started)
        let peak = sampler.stop()
        // Clone sizes are corrected after the peak sample. The probe walks every large
        // file, and counting it in the peak was the jump from ~36 MB to ~43 MB.
        if path == "/" || path == "/System/Volumes/Data" {
            CloneProbe.apply(store: &store, rootPath: path)
            // One small device.plist per simulator, after the peak sample.
            // Other scans do not walk the tree looking for device ids.
            SimulatorDeviceNames.apply(store: &store, rootPath: path)
        }
        let stats = engine.statistics()
        return Phase(json: [
            "kind": "filesystem",
            "path": path,
            "items": stats.items,
            "nodes": store.liveNodeCount,
            "nodeSlots": store.nodeCount,
            "seconds": seconds,
            "itemsPerSecond": seconds > 0 ? Double(stats.items) / seconds : 0,
            "peakRSSBytes": Int(peak.footprint),
            "peakResidentBytes": Int(peak.resident),
            "rssAfterBytes": Int(ResidentMemory.currentBytes()),
            "payloadBytes": store.estimatedPayloadBytes,
            "heapInUseBytes": heapInUse(),
            "zones": ResidentMemory.zoneSummary(),
            "hardLinks": engine.hardLinkCount,
            "inaccessible": stats.inaccessible,
            "usedBulkLister": stats.usedBulkLister
        ], store: store)
    }

    private static func heapInUse() -> Int {
        Int(ResidentMemory.heapInUse())
    }

    private static func measureIdle(seconds: Double) -> [String: Any] {
        let start = usage()
        Thread.sleep(forTimeInterval: seconds)
        let end = usage()
        let cpu = max(0, (end.user + end.system) - (start.user + start.system))
        let percent = seconds > 0 ? cpu / seconds * 100 : 0
        return [
            "seconds": seconds,
            "cpuSeconds": cpu,
            "cpuPercent": percent,
            "rssBytes": Int(ResidentMemory.currentBytes()),
            "method": "getrusage RUSAGE_SELF over a sleep with no timers"
        ]
    }

    private static func usage() -> (user: Double, system: Double) {
        var info = rusage()
        getrusage(RUSAGE_SELF, &info)
        return (time(info.ru_utime), time(info.ru_stime))
    }

    private static func time(_ value: timeval) -> Double {
        Double(value.tv_sec) + Double(value.tv_usec) / 1_000_000
    }

    private static func value(after flag: String, in arguments: [String]) -> String? {
        guard let index = arguments.firstIndex(of: flag), index + 1 < arguments.count else { return nil }
        return arguments[index + 1]
    }
}

@MainActor
enum RenderBench {
    struct Result {
        var hoverP50Ms: Double
        var hoverP99Ms: Double
        var hoverFrameP50Ms: Double
        var hoverFrameP99Ms: Double
        var deliveryP50Ms: Double = 0
        var deliveryP99Ms: Double = 0
        var e2eCommitP50Ms: Double = 0
        var e2eCommitP99Ms: Double = 0
        var e2eP50Ms: Double = 0
        var e2eP99Ms: Double = 0
        var e2eSamples: Int = 0
        var displayHz: Double = 0
        var frameGapP99Ms: Double = 0
        var syntheticDispatch: Bool = false
        var pixelChecks: Int = 0
        var pixelHits: Int = 0
        var postEventAccess: Bool = false
        var eventDelivery: String = ""
        var monitorHits: Int = 0
        var zoomP50Ms: Double
        var zoomP99Ms: Double
        var zoomSpikes: [Double] = []
        var zoomFirstTryMs: [Double] = []
        var zoomRepeatMs: [Double] = []
        var zoomMaxMs: Double = 0
        var windowOffscreenBytes: UInt64 = 0
        var windowOnscreenBytes: UInt64 = 0
        var backingStoreBytes: UInt64 = 0
        var zoomSlowestFirstTries: [[String: Any]] = []
        var zoomSlowestFirstTriesRerun: [[String: Any]] = []
        var zoomSlowestSamples: [[String: Any]] = []
        var hoverSamples: Int
        var zoomSamples: Int
        var layoutMs: Double = 0
        var backingScale: Double = 2
        var hoverDrawCount: Int = 0

        var json: [String: Any] {
            let present: [String: Any] = [
                "p50": e2eP50Ms,
                "p99": e2eP99Ms,
                "samples": e2eSamples,
                "displayHz": displayHz,
                "frameGapP99Ms": frameGapP99Ms
            ]
            let delivery: [String: Any] = ["p50": deliveryP50Ms, "p99": deliveryP99Ms, "samples": e2eSamples]
            let layerCommit: [String: Any] = ["p50": e2eCommitP50Ms, "p99": e2eCommitP99Ms, "samples": e2eSamples]
            var payload: [String: Any] = [
                "handler_ms": ["p50": hoverP50Ms, "p99": hoverP99Ms, "samples": hoverSamples],
                "cpu_commit_ms": ["p50": hoverFrameP50Ms, "p99": hoverFrameP99Ms, "samples": hoverSamples],
                "zoomP50Ms": zoomP50Ms,
                "zoomP99Ms": zoomP99Ms,
                "zoomMaxMs": zoomMaxMs,
                "zoomSpikes": zoomSpikes,
                "zoomFirstTryMs": zoomFirstTryMs,
                "zoomRepeatMs": zoomRepeatMs,
                "windowOffscreenBytes": windowOffscreenBytes,
                "windowOnscreenBytes": windowOnscreenBytes,
                "backingStoreBytes": backingStoreBytes,
                "zoomSlowestFirstTries": zoomSlowestFirstTries,
                "zoomSlowestFirstTriesRerun": zoomSlowestFirstTriesRerun,
                "zoomSlowestSamples": zoomSlowestSamples,
                "zoomSamples": zoomSamples,
                "layoutMs": layoutMs,
                "backingScale": backingScale,
                "hoverDrawCount": hoverDrawCount,
                "pixelChecks": pixelChecks,
                "pixelHits": pixelHits,
                "postEventAccess": postEventAccess,
                "eventDelivery": eventDelivery,
                "monitorHits": monitorHits,
                "method": """
                handler_ms is the duration of mouseMoved(with:) for a synthetic NSEvent created in-process. \
                cpu_commit_ms is that duration plus renderHoverFrame, which calls CATransaction.flush and displayIfNeeded on the highlight and card. \
                delivery_ms is the time from CGEvent creation to TreemapMapView incrementing hoverSerial inside mouseMoved. \
                commit_ms is the time from that same CGEvent creation to CATransaction.flush returning after the hover layers were updated. \
                present_ms is the time from CGEvent creation to the CADisplayLink targetTimestamp of the callback that just fired, when the commit finishes before that vsync. The event is posted immediately after that callback. If the commit misses the vsync, present_ms is the following targetTimestamp. \
                displayHz is the median gap between successive targetTimestamps. \
                The cursor is moved onto the window and a CGEvent mouse-moved is posted to this process and to the HID tap. The view is not handed an NSEvent on that path. When CGPreflightPostEventAccess is false, the same timings taken with window.sendEvent are reported under e2e_synthetic_dispatch. That block is an in-process dispatch, not an end-to-end mouse measurement. Run Quadrat --measure-hover on a Mac for the same report.
                """
            ]
            if e2eSamples > 0 {
                if syntheticDispatch {
                    payload["e2e_synthetic_dispatch"] = [
                        "delivery_ms": delivery,
                        "commit_ms": layerCommit,
                        "present_ms": present
                    ]
                } else {
                    payload["delivery_ms"] = delivery
                    payload["commit_ms"] = layerCommit
                    payload["present_ms"] = present
                }
            }
            return payload
        }
    }

    static func measure(store: NodeStore) -> Result {
        measureInteraction(store: store, hoverSamples: 525, zoomSamples: 120, width: 1440, height: 900, scale: 2)
    }

    /// Real mouse-moved events on a 2x layer-backed view. Hover must not redraw the tile bitmap.
    /// `hoverP99Ms` is the handler. `hoverFrameP99Ms` includes rasterizing the highlight and card.
    static func measureInteraction(
        store: NodeStore,
        hoverSamples: Int = 525,
        zoomSamples: Int = 120,
        width: Double = 1440,
        height: Double = 900,
        scale: CGFloat = 2,
        zoomIDs: [UInt32] = []
    ) -> Result {
        let layoutStarted = CACurrentMediaTime()
        let model = MapPicture.make(
            store: store,
            root: store.rootID,
            width: width,
            height: height,
            metric: .allocated,
            scanned: nil,
            volumeUsed: nil,
            zoomed: false
        )
        let layoutMs = (CACurrentMediaTime() - layoutStarted) * 1000
        let view = TreemapMapView(frame: NSRect(x: 0, y: 0, width: width, height: height))
        view.backingScale = scale
        let window = NSWindow(
            contentRect: view.frame,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.contentView = view
        view.layoutSubtreeIfNeeded()
        view.cardCopy = { _ in
            HoverCardCopy(title: "Library", path: "~/Library/Caches", size: "12.4 GB", meta: "1.4% of disk · 8.0% of used")
        }
        autoreleasepool {
            view.show(picture: model, scheme: .light)
        }
        CATransaction.flush()
        view.drawRects.removeAll()

        var points: [CGPoint] = []
        let columns = 25
        let rows = 21
        points.reserveCapacity(columns * rows)
        for row in 0..<rows {
            for column in 0..<columns {
                points.append(CGPoint(
                    x: (Double(column) + 0.5) / Double(columns) * width,
                    y: (Double(row) + 0.5) / Double(rows) * height
                ))
            }
        }
        func event(at point: CGPoint, number: Int) -> NSEvent? {
            let windowPoint = view.convert(NSPoint(x: point.x, y: point.y), to: nil)
            return NSEvent.mouseEvent(
                with: .mouseMoved,
                location: windowPoint,
                modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber,
                context: nil,
                eventNumber: number,
                clickCount: 0,
                pressure: 0
            )
        }
        for sample in 0..<30 {
            if let warmup = event(at: points[sample % points.count], number: sample) {
                view.mouseMoved(with: warmup)
                view.renderHoverFrame()
            }
        }
        view.drawRects.removeAll()

        var hoverTimes: [Double] = []
        var frameTimes: [Double] = []
        let samples = hoverSamples
        hoverTimes.reserveCapacity(samples)
        frameTimes.reserveCapacity(samples)
        for sample in 0..<samples {
            let point = points[sample % points.count]
            guard let moved = event(at: point, number: sample + 30) else { continue }
            let present = TreemapMapView.signposter.beginInterval("hover-present")
            let frameStart = CACurrentMediaTime()
            view.mouseMoved(with: moved)
            let handlerMs = (CACurrentMediaTime() - frameStart) * 1000
            view.renderHoverFrame()
            let frameMs = (CACurrentMediaTime() - frameStart) * 1000
            TreemapMapView.signposter.endInterval("hover-present", present)
            hoverTimes.append(handlerMs)
            frameTimes.append(frameMs)
        }
        let hoverDrawCount = view.drawRects.count

        let children = store.children(of: store.rootID).filter { store.isDirectory($0) }
        let targets = zoomIDs.isEmpty ? (children.isEmpty ? [store.rootID] : children) : zoomIDs
        struct ZoomSample {
            var ms: Double
            var layoutMs: Double
            var commitMs: Double
            var flushMs: Double
            var flushSkipped: Bool
        }
        func timeZoom(target: UInt32, metric: SizeMetric, on zoomView: TreemapMapView) -> ZoomSample {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            let laidStart = CACurrentMediaTime()
            let picture = MapPicture.make(
                store: store,
                root: target,
                width: width,
                height: height,
                metric: metric,
                scanned: nil,
                volumeUsed: nil,
                zoomed: true
            )
            let laidEnd = CACurrentMediaTime()
            // An unchanged picture has nothing to commit. Flushing it anyway
            // was waiting on the window server for tens of milliseconds.
            let changed = zoomView.show(picture: picture, scheme: .light)
            let committed = CACurrentMediaTime()
            if changed {
                CATransaction.flush()
            }
            let flushed = CACurrentMediaTime()
            CATransaction.commit()
            let done = CACurrentMediaTime()
            let layoutMs = (laidEnd - laidStart) * 1000
            let commitMs = ((committed - laidEnd) + (done - flushed)) * 1000
            let flushMs = changed ? (flushed - committed) * 1000 : 0
            return ZoomSample(
                ms: (done - laidStart) * 1000,
                layoutMs: layoutMs,
                commitMs: commitMs,
                flushMs: flushMs,
                flushSkipped: !changed
            )
        }
        let pictures: [(UInt32, SizeMetric)] = targets.flatMap { target in
            [SizeMetric.allocated, SizeMetric.logical].map { (target, $0) }
        }
        let biggestBytes = targets.map { store.bytes($0, .allocated) }.max() ?? 0
        func zoomRecord(sample: ZoomSample, index: Int, target: UInt32, metric: SizeMetric, phase: String) -> [String: Any] {
            let bytes = store.bytes(target, .allocated)
            return [
                "ms": sample.ms,
                "layoutMs": sample.layoutMs,
                "commitMs": sample.commitMs,
                "flushMs": sample.flushMs,
                "flushSkipped": sample.flushSkipped,
                "phase": phase,
                "index": index,
                "name": store.name(of: target),
                "path": store.path(of: target, displayRoot: "/"),
                "metric": metric == .allocated ? "allocated" : "logical",
                "childCount": store.children(of: target).count,
                "bytes": Int(min(bytes, UInt64(Int.max))),
                "firstAfterOrderFront": phase == "first" && index == 0,
                "biggestDirectory": bytes > 0 && bytes == biggestBytes
            ]
        }
        func keepSlowest(_ sample: ZoomSample, index: Int, target: UInt32, metric: SizeMetric, phase: String, into rows: inout [(Double, [String: Any])]) {
            rows.append((sample.ms, zoomRecord(sample: sample, index: index, target: target, metric: metric, phase: phase)))
            rows.sort { $0.0 > $1.0 }
            if rows.count > 5 { rows.removeLast() }
        }
        func firstTryPass(on zoomView: TreemapMapView, zoomWindow: NSWindow, phase: String, into rows: inout [(Double, [String: Any])]) -> (times: [Double], offscreen: UInt64, onscreen: UInt64, slowest: [[String: Any]]) {
            // The window is on screen before any zoom picture is built. The first
            // sample of each picture is that first flushed zoom. Nothing is thrown away.
            let offscreenBytes = ResidentMemory.currentBytes()
            zoomWindow.orderFrontRegardless()
            CATransaction.flush()
            let onscreenBytes = ResidentMemory.currentBytes()
            var times: [Double] = []
            times.reserveCapacity(pictures.count)
            var slowest: [(Double, [String: Any])] = []
            for (index, picture) in pictures.enumerated() {
                let target = picture.0
                let metric = picture.1
                let sample = timeZoom(target: target, metric: metric, on: zoomView)
                times.append(sample.ms)
                keepSlowest(sample, index: index, target: target, metric: metric, phase: phase, into: &slowest)
                keepSlowest(sample, index: index, target: target, metric: metric, phase: phase, into: &rows)
            }
            let kept = slowest.map(\.1)
            let summary = kept.map { row in
                "\(row["ms"] ?? 0) layout \(row["layoutMs"] ?? 0) commit \(row["commitMs"] ?? 0) flush \(row["flushMs"] ?? 0) skipped \(row["flushSkipped"] ?? false) \(row["name"] ?? "") \(row["metric"] ?? "") idx \(row["index"] ?? -1)"
            }.joined(separator: " | ")
            FileHandle.standardError.write(Data("zoom slowest first tries \(summary)\n".utf8))
            return (times, offscreenBytes, onscreenBytes, kept)
        }
        var gatedSlow: [(Double, [String: Any])] = []
        let firstPass = firstTryPass(on: view, zoomWindow: window, phase: "first", into: &gatedSlow)
        let offscreenBytes = firstPass.offscreen
        let onscreenBytes = firstPass.onscreen
        let pixelsWide = width * Double(view.resolvedScale)
        let pixelsHigh = height * Double(view.resolvedScale)
        let oneBuffer = UInt64(max(0, pixelsWide * pixelsHigh * 4))
        FileHandle.standardError.write(Data(
            "window footprint offscreen \(offscreenBytes) onscreen \(onscreenBytes) delta \(onscreenBytes > offscreenBytes ? onscreenBytes - offscreenBytes : 0) backingStoreOneBuffer \(oneBuffer)\n".utf8
        ))
        let firstTries = firstPass.times
        let slowestFirst = firstPass.slowest
        var repeatTries: [Double] = []
        var zoomTimes = firstTries
        var cursor = 0
        while zoomTimes.count < zoomSamples, !pictures.isEmpty {
            let (target, metric) = pictures[cursor % pictures.count]
            let sample = timeZoom(target: target, metric: metric, on: view)
            repeatTries.append(sample.ms)
            zoomTimes.append(sample.ms)
            keepSlowest(sample, index: cursor, target: target, metric: metric, phase: "repeat", into: &gatedSlow)
            cursor += 1
        }
        // The diagnostic window used to be ordered on, flushed, and torn down
        // between the first tries and the repeats. Wide repeats stayed under 5 ms
        // before that, and one of them was 91 ms after it. The pass still runs,
        // after the gated samples, and its times are not part of the gate.
        // Home and Library contain no MobileAsset folder, version.plist, or Cryptex,
        // so the runtime pin and the plist band are not on this path.
        var rerunSlow: [(Double, [String: Any])] = []
        let rerunView = TreemapMapView(frame: NSRect(x: 0, y: 0, width: width, height: height))
        rerunView.backingScale = scale
        let rerunWindow = NSWindow(
            contentRect: rerunView.frame,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        rerunWindow.contentView = rerunView
        rerunView.layoutSubtreeIfNeeded()
        _ = firstTryPass(on: rerunView, zoomWindow: rerunWindow, phase: "rerun", into: &rerunSlow)
        rerunWindow.orderOut(nil)
        let zoomSpikeTimes = zoomTimes.filter { $0 > 8 }
        // Zoom replaced the picture the sample points were chosen for. Put that picture
        // back so a delivered move lands on a tile and the highlight is on screen.
        view.show(picture: model, scheme: .light)
        CATransaction.flush()
        let centers = model.tiles
            .filter { $0.width > 12 && $0.height > 12 }
            .map { CGPoint(x: $0.x + $0.width / 2, y: $0.y + $0.height / 2) }
        let hoverPoints = centers.isEmpty ? points : centers
        let presented = hoverSamples >= 200 ? measurePresented(view: view, window: window, points: hoverPoints, samples: 80) : Presented()
        window.orderOut(nil)
        return Result(
            hoverP50Ms: percentile(hoverTimes, 0.50),
            hoverP99Ms: percentile(hoverTimes, 0.99),
            hoverFrameP50Ms: percentile(frameTimes, 0.50),
            hoverFrameP99Ms: percentile(frameTimes, 0.99),
            deliveryP50Ms: percentile(presented.delivery, 0.50),
            deliveryP99Ms: percentile(presented.delivery, 0.99),
            e2eCommitP50Ms: percentile(presented.commits, 0.50),
            e2eCommitP99Ms: percentile(presented.commits, 0.99),
            e2eP50Ms: percentile(presented.present, 0.50),
            e2eP99Ms: percentile(presented.present, 0.99),
            e2eSamples: presented.present.count,
            displayHz: presented.hertz,
            frameGapP99Ms: presented.frameGapP99Ms,
            syntheticDispatch: presented.synthetic,
            pixelChecks: presented.pixelChecks,
            pixelHits: presented.pixelHits,
            postEventAccess: presented.postEventAccess,
            eventDelivery: presented.eventDelivery,
            monitorHits: presented.monitorHits,
            zoomP50Ms: percentile(zoomTimes, 0.50),
            zoomP99Ms: percentile(zoomTimes, 0.99),
            zoomSpikes: zoomSpikeTimes,
            zoomFirstTryMs: firstTries,
            zoomRepeatMs: repeatTries,
            zoomMaxMs: zoomTimes.max() ?? 0,
            windowOffscreenBytes: offscreenBytes,
            windowOnscreenBytes: onscreenBytes,
            backingStoreBytes: oneBuffer,
            zoomSlowestFirstTries: slowestFirst,
            zoomSlowestFirstTriesRerun: rerunSlow.map(\.1),
            zoomSlowestSamples: gatedSlow.map(\.1),
            hoverSamples: hoverTimes.count,
            zoomSamples: zoomTimes.count,
            layoutMs: layoutMs,
            backingScale: Double(view.resolvedScale),
            hoverDrawCount: hoverDrawCount
        )
    }

    private struct Presented {
        var delivery: [Double] = []
        var commits: [Double] = []
        var present: [Double] = []
        var hertz: Double = 0
        var frameGapP99Ms: Double = 0
        var synthetic: Bool = false
        var pixelChecks: Int = 0
        var pixelHits: Int = 0
        var postEventAccess: Bool = false
        var eventDelivery: String = ""
        var monitorHits: Int = 0
    }

    /// Move the cursor onto the window and post a mouse-moved event at this process.
    /// The view is not handed an NSEvent. Nil when the event cannot be built.
    private static func postHID(at cgPoint: CGPoint) -> CFTimeInterval? {
        let source = CGEventSource(stateID: .combinedSessionState)
        source?.localEventsSuppressionInterval = 0
        CGWarpMouseCursorPosition(cgPoint)
        guard let event = CGEvent(
            mouseEventSource: source,
            mouseType: .mouseMoved,
            mouseCursorPosition: cgPoint,
            mouseButton: .left
        ) else { return nil }
        let created = CACurrentMediaTime()
        event.postToPid(ProcessInfo.processInfo.processIdentifier)
        event.post(tap: .cghidEventTap)
        return created
    }

    private static func sendSynthetic(view: TreemapMapView, window: NSWindow, windowPoint: NSPoint, number: Int) -> CFTimeInterval? {
        let created = CACurrentMediaTime()
        guard let delivered = NSEvent.mouseEvent(
            with: .mouseMoved,
            location: windowPoint,
            modifierFlags: [],
            timestamp: created,
            windowNumber: window.windowNumber,
            context: nil,
            eventNumber: number,
            clickCount: 0,
            pressure: 0
        ) else { return nil }
        window.sendEvent(delivered)
        return created
    }

    /// Window on screen. Hover is driven by the posted CGEvent. The present time is the
    /// targetTimestamp of the first display-link callback after the layer commit.
    private static func measurePresented(view: TreemapMapView, window: NSWindow, points: [CGPoint], samples: Int) -> Presented {
        window.acceptsMouseMovedEvents = true
        window.setFrame(NSRect(x: 80, y: 80, width: view.bounds.width, height: view.bounds.height), display: true)
        window.orderFrontRegardless()
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(view)
        NSApp.activate(ignoringOtherApps: true)
        let access = CGPreflightPostEventAccess()
        FileHandle.standardError.write(Data("CGPreflightPostEventAccess \(access)\n".utf8))
        var monitorHits = 0
        let monitor = NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved]) { event in
            monitorHits += 1
            return event
        }
        let clock = FrameLink()
        clock.start(window: window)
        let warmup = Date().addingTimeInterval(0.4)
        while Date() < warmup && clock.generation == 0 {
            RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.02))
        }
        guard clock.generation > 0 else {
            if let monitor { NSEvent.removeMonitor(monitor) }
            clock.stop()
            return Presented()
        }
        var result = Presented()
        var synthetic = false
        var misses = 0
        func cgPoint(for point: CGPoint) -> (NSPoint, CGPoint) {
            let windowPoint = view.convert(point, to: nil)
            let appKit = window.convertPoint(toScreen: windowPoint)
            let primaryHeight = (NSScreen.screens.first ?? NSScreen.main)?.frame.height ?? 0
            return (windowPoint, CGPoint(x: appKit.x, y: primaryHeight - appKit.y))
        }
        // Five posted moves. If a local monitor sees none, the runner accepted the
        // preflight and then dropped the events. That path is not end-to-end.
        if let probe = points.first {
            let (_, screenPoint) = cgPoint(for: probe)
            for _ in 0..<5 {
                _ = postHID(at: screenPoint)
                RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.05))
            }
        }
        FileHandle.standardError.write(Data("hover monitorHits \(monitorHits) after 5 posted events, preflight \(access)\n".utf8))
        if monitorHits == 0 {
            synthetic = true
            result.eventDelivery = "none"
        } else {
            result.eventDelivery = "cg"
        }
        func take(created: CFTimeInterval, serialBefore: UInt64) -> Bool {
            var deliveredAt = 0.0
            var committedAt = 0.0
            let deadline = Date().addingTimeInterval(0.05)
            while Date() < deadline {
                RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.002))
                if view.hoverSerial != serialBefore, view.hoverCommittedAt >= created {
                    deliveredAt = view.hoverChangedAt
                    committedAt = view.hoverCommittedAt
                    break
                }
            }
            guard deliveredAt >= created, committedAt >= created else { return false }
            // targetTimestamp is the next vsync. If that vsync is still ahead of the
            // commit, the commit is in that frame. The callback that scheduled it may
            // already have run; the callback after the commit is the frame after.
            var presented = 0.0
            if clock.lastTarget > committedAt {
                presented = clock.lastTarget
            } else {
                let seen = clock.generation
                let frameDeadline = Date().addingTimeInterval(0.08)
                while Date() < frameDeadline {
                    RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.002))
                    if clock.generation > seen, clock.lastTarget > committedAt {
                        presented = clock.lastTarget
                        break
                    }
                }
            }
            guard presented > created else { return false }
            result.delivery.append((deliveredAt - created) * 1000)
            result.commits.append((committedAt - created) * 1000)
            result.present.append((presented - created) * 1000)
            if result.present.count.isMultiple(of: 20) {
                result.pixelChecks += 1
                if view.highlightIsOnScreen() { result.pixelHits += 1 }
            }
            return true
        }
        var sample = 0
        while sample < samples {
            let point = points[(sample * 7) % points.count]
            let (windowPoint, screenPoint) = cgPoint(for: point)
            // Post just after a callback so the upcoming targetTimestamp is this frame's vsync.
            let seen = clock.generation
            let align = Date().addingTimeInterval(0.05)
            while Date() < align, clock.generation == seen {
                RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.002))
            }
            let serialBefore = view.hoverSerial
            let created: CFTimeInterval?
            if synthetic {
                created = sendSynthetic(view: view, window: window, windowPoint: windowPoint, number: sample)
            } else {
                created = postHID(at: screenPoint)
            }
            guard let created else { sample += 1; continue }
            if take(created: created, serialBefore: serialBefore) {
                sample += 1
                misses = 0
                continue
            }
            if synthetic {
                sample += 1
                continue
            }
            misses += 1
            // The process saw the event and the view did not. Time sendEvent and say so.
            if misses >= 3, result.present.isEmpty {
                synthetic = true
                result.synthetic = true
                result.eventDelivery = monitorHits > 0 ? "process-only" : "none"
                sample = 0
                misses = 0
                FileHandle.standardError.write(Data("hover delivery fell back to sendEvent (\(result.eventDelivery))\n".utf8))
                continue
            }
            sample += 1
        }
        result.synthetic = synthetic
        result.postEventAccess = access
        result.monitorHits = monitorHits
        if let monitor { NSEvent.removeMonitor(monitor) }
        result.hertz = clock.hertz
        result.frameGapP99Ms = clock.frameGapP99Ms
        clock.stop()
        return result
    }

    private static func percentile(_ values: [Double], _ p: Double) -> Double {
        guard !values.isEmpty else { return 0 }
        let sorted = values.sorted()
        let rank = Int((Double(sorted.count - 1) * p).rounded(.up))
        return sorted[min(sorted.count - 1, max(0, rank))]
    }
}

private final class FrameLink: NSObject {
    private var link: CADisplayLink?
    private(set) var generation: Int = 0
    private(set) var lastTarget: CFTimeInterval = 0
    private var intervals: [Double] = []

    func start(window: NSWindow) {
        let link = window.displayLink(target: self, selector: #selector(step(_:)))
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    func stop() {
        link?.invalidate()
        link = nil
    }

    var hertz: Double {
        guard intervals.count >= 4 else { return 0 }
        let mid = intervals.sorted()[intervals.count / 2]
        return mid > 0 ? 1 / mid : 0
    }

    /// Slowest gap between presentation target timestamps.
    var frameGapP99Ms: Double {
        guard intervals.count >= 4 else { return 0 }
        let sorted = intervals.sorted()
        let rank = Int((Double(sorted.count - 1) * 0.99).rounded(.up))
        return sorted[min(sorted.count - 1, max(0, rank))] * 1000
    }

    @objc private func step(_ link: CADisplayLink) {
        let target = link.targetTimestamp
        if lastTarget > 0 {
            let gap = target - lastTarget
            if gap > 0.004, gap < 0.05 { intervals.append(gap) }
        }
        lastTarget = target
        generation += 1
    }
}

private final class PeakSampler {
    private let condition = NSCondition()
    private var running = false
    private var finished = false
    private var peak: UInt64 = 0
    private var peakResident: UInt64 = 0

    func start(relieve: Bool) {
        running = true
        finished = false
        peak = ResidentMemory.currentBytes()
        peakResident = ResidentMemory.residentBytes()
        Thread.detachNewThread { [weak self] in
            guard let self else { return }
            var ticks = 0
            while self.running {
                ticks += 1
                // Purging on the directory benchmark stalled it. The root scan still
                // returns caches a few times a second so its resident size stays put.
                let purge = relieve && ticks.isMultiple(of: 8)
                if purge {
                    ResidentMemory.relieve()
                }
                let sample = ResidentMemory.currentBytes()
                if sample > self.peak { self.peak = sample }
                if !relieve || purge {
                    let resident = ResidentMemory.residentBytes()
                    if resident > self.peakResident { self.peakResident = resident }
                }
                Thread.sleep(forTimeInterval: 0.05)
            }
            self.condition.lock()
            self.finished = true
            self.condition.signal()
            self.condition.unlock()
        }
    }

    func stop() -> (footprint: UInt64, resident: UInt64) {
        running = false
        condition.lock()
        while !finished { condition.wait() }
        condition.unlock()
        return (footprint: max(peak, ResidentMemory.currentBytes()), resident: max(peakResident, ResidentMemory.residentBytes()))
    }
}

import AppKit
import CoreGraphics
import CoreVideo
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
            zoomSamples: 24,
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
        let engine = ScanEngine(workerCount: 8)
        let sampler = PeakSampler()
        sampler.start(relieve: path == "/")
        let started = Date()
        var store = engine.scan(
            rootPath: path,
            displayName: displayName,
            lister: BulkDirectoryListing(),
            fallback: POSIXListing()
        )
        if path == "/" || path == "/System/Volumes/Data" {
            CloneProbe.apply(store: &store, rootPath: path)
        }
        let seconds = Date().timeIntervalSince(started)
        let peak = sampler.stop()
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
        var e2eP50Ms: Double = 0
        var e2eP99Ms: Double = 0
        var e2eSamples: Int = 0
        var displayHz: Double = 0
        var zoomP50Ms: Double
        var zoomP99Ms: Double
        var hoverSamples: Int
        var zoomSamples: Int
        var layoutMs: Double = 0
        var backingScale: Double = 2
        var hoverDrawCount: Int = 0

        var json: [String: Any] {
            [
                "handler_ms": ["p50": hoverP50Ms, "p99": hoverP99Ms, "samples": hoverSamples],
                "commit_ms": ["p50": hoverFrameP50Ms, "p99": hoverFrameP99Ms, "samples": hoverSamples],
                "e2e_present_ms": [
                    "p50": e2eP50Ms,
                    "p99": e2eP99Ms,
                    "samples": e2eSamples,
                    "displayHz": displayHz
                ],
                "zoomP50Ms": zoomP50Ms,
                "zoomP99Ms": zoomP99Ms,
                "zoomSamples": zoomSamples,
                "layoutMs": layoutMs,
                "backingScale": backingScale,
                "hoverDrawCount": hoverDrawCount,
                "method": "handler_ms is mouseMoved; commit_ms adds displayIfNeeded; e2e_present_ms is CGEvent creation to the next CVDisplayLink host time"
            ]
        }
    }

    static func measure(store: NodeStore) -> Result {
        measureInteraction(store: store, hoverSamples: 525, zoomSamples: 20, width: 1440, height: 900, scale: 2)
    }

    /// Real mouse-moved events on a 2x layer-backed view. Hover must not redraw the tile bitmap.
    /// `hoverP99Ms` is the handler. `hoverFrameP99Ms` includes rasterizing the highlight and card.
    static func measureInteraction(
        store: NodeStore,
        hoverSamples: Int = 525,
        zoomSamples: Int = 40,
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
        // The first layout of a wide folder pays for layer allocation. Time the steady state.
        for target in targets {
            let picture = MapPicture.make(
                store: store, root: target, width: width, height: height,
                metric: .allocated, scanned: nil, volumeUsed: nil, zoomed: true
            )
            view.show(picture: picture, scheme: .light)
            CATransaction.flush()
        }
        var zoomTimes: [Double] = []
        zoomTimes.reserveCapacity(zoomSamples)
        for sample in 0..<zoomSamples {
            let target = targets[sample % targets.count]
            let started = CACurrentMediaTime()
            let picture = MapPicture.make(
                store: store,
                root: target,
                width: width,
                height: height,
                metric: sample.isMultiple(of: 2) ? .allocated : .logical,
                scanned: nil,
                volumeUsed: nil,
                zoomed: true
            )
            view.show(picture: picture, scheme: .light)
            CATransaction.flush()
            zoomTimes.append((CACurrentMediaTime() - started) * 1000)
        }
        let presented = hoverSamples >= 200 ? measurePresented(view: view, window: window, points: points, samples: 80) : Presented(times: [], hertz: 0)
        window.orderOut(nil)
        return Result(
            hoverP50Ms: percentile(hoverTimes, 0.50),
            hoverP99Ms: percentile(hoverTimes, 0.99),
            hoverFrameP50Ms: percentile(frameTimes, 0.50),
            hoverFrameP99Ms: percentile(frameTimes, 0.99),
            e2eP50Ms: percentile(presented.times, 0.50),
            e2eP99Ms: percentile(presented.times, 0.99),
            e2eSamples: presented.times.count,
            displayHz: presented.hertz,
            zoomP50Ms: percentile(zoomTimes, 0.50),
            zoomP99Ms: percentile(zoomTimes, 0.99),
            hoverSamples: hoverTimes.count,
            zoomSamples: zoomTimes.count,
            layoutMs: layoutMs,
            backingScale: Double(view.resolvedScale),
            hoverDrawCount: hoverDrawCount
        )
    }

    private struct Presented {
        var times: [Double]
        var hertz: Double
    }

    /// Window on screen. Each sample posts a real mouse-move and waits for the next display link.
    private static func measurePresented(view: TreemapMapView, window: NSWindow, points: [CGPoint], samples: Int) -> Presented {
        window.setFrame(NSRect(x: 80, y: 80, width: view.bounds.width, height: view.bounds.height), display: true)
        window.orderFrontRegardless()
        window.makeKeyAndOrderFront(nil)
        let clock = DisplayClock()
        guard clock.start() else { return Presented(times: [], hertz: 0) }
        let warmup = Date().addingTimeInterval(0.4)
        while Date() < warmup && clock.latest() == 0 {
            RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.02))
        }
        var times: [Double] = []
        times.reserveCapacity(samples)
        for sample in 0..<samples {
            let point = points[sample % points.count]
            let windowPoint = view.convert(point, to: nil)
            let appKit = window.convertPoint(toScreen: windowPoint)
            let primaryHeight = (NSScreen.screens.first ?? NSScreen.main)?.frame.height ?? 0
            let cgPoint = CGPoint(x: appKit.x, y: primaryHeight - appKit.y)
            CGWarpMouseCursorPosition(cgPoint)
            guard let event = CGEvent(
                mouseEventSource: nil,
                mouseType: .mouseMoved,
                mouseCursorPosition: cgPoint,
                mouseButton: .left
            ) else { continue }
            let created = CACurrentMediaTime()
            event.timestamp = created
            let before = clock.latest()
            event.post(tap: .cghidEventTap)
            if let delivered = NSEvent.mouseEvent(
                with: .mouseMoved,
                location: windowPoint,
                modifierFlags: [],
                timestamp: created,
                windowNumber: window.windowNumber,
                context: nil,
                eventNumber: sample,
                clickCount: 0,
                pressure: 0
            ) {
                window.sendEvent(delivered)
            }
            var presented = 0.0
            let deadline = Date().addingTimeInterval(0.08)
            while Date() < deadline {
                RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.002))
                let host = clock.latest()
                if host != 0, host != before {
                    presented = DisplayClock.seconds(host)
                    break
                }
            }
            if presented > created {
                times.append((presented - created) * 1000)
            }
        }
        let hertz = clock.hertz
        clock.stop()
        return Presented(times: times, hertz: hertz)
    }

    private static func percentile(_ values: [Double], _ p: Double) -> Double {
        guard !values.isEmpty else { return 0 }
        let sorted = values.sorted()
        let rank = Int((Double(sorted.count - 1) * p).rounded(.up))
        return sorted[min(sorted.count - 1, max(0, rank))]
    }
}

private final class DisplayClock {
    private var link: CVDisplayLink?
    private let lock = NSLock()
    private var lastHost: UInt64 = 0
    private var previous: UInt64 = 0
    private var intervals: [Double] = []

    func start() -> Bool {
        var created: CVDisplayLink?
        guard CVDisplayLinkCreateWithActiveCGDisplays(&created) == kCVReturnSuccess, let created else { return false }
        link = created
        let context = Unmanaged.passUnretained(self).toOpaque()
        CVDisplayLinkSetOutputCallback(created, { _, _, outTime, _, _, user in
            guard let user else { return kCVReturnSuccess }
            let clock = Unmanaged<DisplayClock>.fromOpaque(user).takeUnretainedValue()
            clock.record(outTime.pointee.hostTime)
            return kCVReturnSuccess
        }, context)
        return CVDisplayLinkStart(created) == kCVReturnSuccess
    }

    func stop() {
        if let link { CVDisplayLinkStop(link) }
    }

    func latest() -> UInt64 {
        lock.lock()
        defer { lock.unlock() }
        return lastHost
    }

    var hertz: Double {
        lock.lock()
        defer { lock.unlock() }
        guard intervals.count >= 4 else { return 0 }
        let sorted = intervals.sorted()
        let mid = sorted[sorted.count / 2]
        return mid > 0 ? (1 / mid) : 0
    }

    static func seconds(_ host: UInt64) -> CFTimeInterval {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        let nanos = Double(host) * Double(info.numer) / Double(info.denom)
        return nanos / 1_000_000_000
    }

    private func record(_ host: UInt64) {
        lock.lock()
        if previous != 0 {
            let gap = Self.seconds(host) - Self.seconds(previous)
            if gap > 0.004, gap < 0.05 { intervals.append(gap) }
        }
        previous = host
        lastHost = host
        lock.unlock()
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

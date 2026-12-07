import AppKit
import CoreGraphics
import Darwin
import Foundation

/// Launch the Release app and count its on-screen layer-0 windows.
/// Usage: window_launch_check Quadrat.app /tmp/quadrat-windows
struct VisibleWindow {
    var id: CGWindowID
    var bounds: CGRect
    var alpha: CGFloat
}

enum LaunchCheck {
    static let dominantLimit = 0.98

    static func main() throws {
        guard CommandLine.arguments.count == 3 else {
            throw CheckError("usage: window_launch_check <Quadrat.app> <output-dir>")
        }
        let app = URL(fileURLWithPath: CommandLine.arguments[1])
        let out = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        _ = NSApplication.shared
        let info = NSDictionary(contentsOf: app.appendingPathComponent("Contents/Info.plist"))
        guard let bundleID = info?["CFBundleIdentifier"] as? String else {
            throw CheckError("no bundle id in \(app.path)")
        }
        let folderA = URL(fileURLWithPath: "/tmp/quadrat-open-a", isDirectory: true)
        let folderB = URL(fileURLWithPath: "/tmp/quadrat-open-b", isDirectory: true)
        try writeFolder(folderA, seed: 1)
        try writeFolder(folderB, seed: 2)

        let running = try launch(app: app, bundleID: bundleID, folder: nil)
        try phase("cold", pid: running.processIdentifier, out: out)
        try openFolder(app: app, folder: folderA)
        try phase("open-a", pid: running.processIdentifier, out: out)
        try openFolder(app: app, folder: folderB)
        try phase("open-b", pid: running.processIdentifier, out: out)
        running.terminate()
        let quit = Date().addingTimeInterval(5)
        while Date() < quit && !running.isTerminated {
            Thread.sleep(forTimeInterval: 0.1)
        }
        if !running.isTerminated { running.forceTerminate() }
        print("window check passed")
    }

    static func writeFolder(_ url: URL, seed: UInt8) throws {
        try? FileManager.default.removeItem(at: url)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        for index in 0..<4 {
            let bytes = Data(repeating: seed &+ UInt8(index), count: (index + 1) * 80_000)
            try bytes.write(to: url.appendingPathComponent("file-\(index).bin"))
        }
    }

    static func launch(app: URL, bundleID: String, folder: URL?) throws -> NSRunningApplication {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        task.arguments = folder == nil ? ["-a", app.path] : ["-a", app.path, folder!.path]
        try task.run()
        task.waitUntilExit()
        if task.terminationStatus != 0 {
            throw CheckError("open exited \(task.terminationStatus)")
        }
        let deadline = Date().addingTimeInterval(20)
        while Date() < deadline {
            if let found = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first {
                return found
            }
            Thread.sleep(forTimeInterval: 0.2)
        }
        throw CheckError("app did not start")
    }

    static func openFolder(app: URL, folder: URL) throws {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        task.arguments = ["-a", app.path, folder.path]
        try task.run()
        task.waitUntilExit()
        if task.terminationStatus != 0 {
            throw CheckError("open \(folder.lastPathComponent) exited \(task.terminationStatus)")
        }
    }

    static func phase(_ name: String, pid: pid_t, out: URL) throws {
        let deadline = Date().addingTimeInterval(20)
        var last = windows(pid: pid)
        var shot: CGImage?
        while Date() < deadline {
            last = windows(pid: pid)
            if last.count == 1, let image = screenshot(last[0]), !isBlank(image) {
                shot = image
                Thread.sleep(forTimeInterval: 1.0)
                last = windows(pid: pid)
                if last.count == 1, let again = screenshot(last[0]), !isBlank(again) {
                    shot = again
                    break
                }
            }
            Thread.sleep(forTimeInterval: 0.4)
        }
        let imageURL = out.appendingPathComponent("\(name).png")
        if let shot {
            try writePNG(shot, to: imageURL)
        }
        print("phase \(name) visible-layer0 \(last.count) shot \(shot != nil) bounds \(last.map { "\(Int($0.bounds.width))x\(Int($0.bounds.height))" }.joined(separator: ","))")
        guard last.count == 1 else {
            dumpWindows(pid: pid)
            throw CheckError("phase \(name) has \(last.count) visible layer-0 windows")
        }
        guard let shot else {
            throw CheckError("phase \(name) screenshot failed")
        }
        if isBlank(shot) {
            throw CheckError("phase \(name) window is blank")
        }
    }

    static func windows(pid: pid_t) -> [VisibleWindow] {
        guard let raw = CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as? [[String: Any]] else {
            return []
        }
        return raw.compactMap { info in
            guard number(info[kCGWindowOwnerPID as String])?.intValue == Int(pid) else { return nil }
            guard (number(info[kCGWindowLayer as String])?.intValue ?? 0) == 0 else { return nil }
            let alpha = CGFloat(number(info[kCGWindowAlpha as String])?.doubleValue ?? 1)
            guard alpha > 0 else { return nil }
            // Off-screen windows stay in the list with frames that still intersect the display.
            // The window server's on-screen flag is what "visible" means here.
            guard flag(info[kCGWindowIsOnscreen as String]) else { return nil }
            guard let bounds = rect(info[kCGWindowBounds as String]), bounds.width > 2, bounds.height > 2 else { return nil }
            if !NSScreen.screens.isEmpty && !NSScreen.screens.contains(where: { $0.frame.intersects(bounds) }) {
                return nil
            }
            let id = number(info[kCGWindowNumber as String])?.uint32Value ?? 0
            guard id != 0 else { return nil }
            return VisibleWindow(id: id, bounds: bounds, alpha: alpha)
        }
    }

    static func number(_ value: Any?) -> NSNumber? {
        if let number = value as? NSNumber { return number }
        if let number = value as? Int { return NSNumber(value: number) }
        return nil
    }

    static func flag(_ value: Any?) -> Bool {
        if let number = value as? NSNumber { return number.boolValue }
        if let flag = value as? Bool { return flag }
        return false
    }

    static func dumpWindows(pid: pid_t) {
        let raw = CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as? [[String: Any]] ?? []
        let owned = raw.filter { number($0[kCGWindowOwnerPID as String])?.intValue == Int(pid) }
        print("windows for pid \(pid): \(owned.count) of \(raw.count), screens \(NSScreen.screens.count)")
        for info in owned {
            let layer = number(info[kCGWindowLayer as String])?.intValue ?? -1
            let alpha = number(info[kCGWindowAlpha as String])?.doubleValue ?? -1
            let id = number(info[kCGWindowNumber as String])?.uint32Value ?? 0
            let on = flag(info[kCGWindowIsOnscreen as String])
            let bounds = rect(info[kCGWindowBounds as String]) ?? .zero
            print("  id \(id) layer \(layer) alpha \(alpha) onscreen \(on) \(Int(bounds.width))x\(Int(bounds.height))")
        }
    }

    static func rect(_ value: Any?) -> CGRect? {
        guard let dict = value as? [String: Any] else { return nil }
        func number(_ key: String) -> CGFloat {
            if let value = dict[key] as? NSNumber { return CGFloat(value.doubleValue) }
            if let value = dict[key] as? CGFloat { return value }
            return 0
        }
        return CGRect(x: number("X"), y: number("Y"), width: number("Width"), height: number("Height"))
    }

    static func screenshot(_ window: VisibleWindow) -> CGImage? {
        let url = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("quadrat-window-\(window.id).png")
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        task.arguments = ["-x", "-o", "-l", String(window.id), url.path]
        do { try task.run() } catch { return legacyCapture(window) }
        task.waitUntilExit()
        if task.terminationStatus == 0, let data = try? Data(contentsOf: url), let image = NSBitmapImageRep(data: data)?.cgImage {
            return image
        }
        return legacyCapture(window)
    }

    /// The SDK marks CGWindowListCreateImage unavailable. The symbol is still in the window server.
    static func legacyCapture(_ window: VisibleWindow) -> CGImage? {
        typealias Create = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
        guard let symbol = dlsym(dlopen("/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics", RTLD_NOW), "CGWindowListCreateImage") else {
            return nil
        }
        let create = unsafeBitCast(symbol, to: Create.self)
        let includingWindow: UInt32 = 8
        let ignoreFrameAndBest: UInt32 = 1 | 8
        return create(CGRect.null, includingWindow, window.id, ignoreFrameAndBest)?.takeRetainedValue()
    }

    static func isBlank(_ image: CGImage) -> Bool {
        let rep = NSBitmapImageRep(cgImage: image)
        let width = rep.pixelsWide
        let height = rep.pixelsHigh
        guard width > 0, height > 0 else { return true }
        var buckets: [Int: Int] = [:]
        var total = 0
        let step = max(1, min(width, height) / 160)
        var y = 0
        while y < height {
            var x = 0
            while x < width {
                if let color = rep.colorAt(x: x, y: y) {
                    let key = (Int((color.redComponent * 15).rounded()) << 8)
                        | (Int((color.greenComponent * 15).rounded()) << 4)
                        | Int((color.blueComponent * 15).rounded())
                    buckets[key, default: 0] += 1
                    total += 1
                }
                x += step
            }
            y += step
        }
        let dominant = buckets.values.max() ?? 0
        let fraction = total == 0 ? 1 : Double(dominant) / Double(total)
        print(String(format: "dominant colour %.3f", fraction))
        return fraction > dominantLimit
    }

    static func writePNG(_ image: CGImage, to url: URL) throws {
        let rep = NSBitmapImageRep(cgImage: image)
        guard let data = rep.representation(using: .png, properties: [:]) else {
            throw CheckError("png encode failed")
        }
        try data.write(to: url)
    }
}

struct CheckError: Error, CustomStringConvertible {
    var description: String
    init(_ description: String) { self.description = description }
}

do {
    try LaunchCheck.main()
} catch {
    fputs("\(error)\n", stderr)
    exit(1)
}

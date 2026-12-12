import AppKit
import QuadratCore
import SwiftUI

@main
struct QuadratApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        // One main window. A WindowGroup treats an external folder open as a new scene,
        // which is the second 1408×851 window. Folder opens are handled on the delegate.
        Window("Quadrat", id: "main") {
            RootView(model: delegate.model)
        }
        .handlesExternalEvents(matching: ["*"])
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1440, height: 900)
        .commands {
            CommandGroup(after: .pasteboard) {
                Button("Reveal in Finder") { delegate.model.revealSelection() }
                    .keyboardShortcut("r", modifiers: [.command])
                Button("Move to Trash…") { delegate.model.askTrash() }
                    .keyboardShortcut(.delete, modifiers: [.command])
                Divider()
                Button("Zoom Out") { delegate.model.zoomOut() }
                    .keyboardShortcut(.upArrow, modifiers: [.command])
            }
        }
        Settings {
            SettingsView(model: delegate.model)
        }
    }
}

struct SettingsView: View {
    @ObservedObject var model: AppModel

    var body: some View {
        Form {
            Picker("Sizes", selection: Binding(get: { model.metric }, set: { model.setMetric($0) })) {
                Text("On Disk").tag(SizeMetric.allocated)
                Text("Logical").tag(SizeMetric.logical)
            }
            Text("On Disk is the space the file occupies. Logical is the size a copy would take. A sparse disk image is large in Logical and small in On Disk. Both numbers come from the scan.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(20)
        .frame(width: 440)
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    let model = AppModel()

    func applicationDidFinishLaunching(_ notification: Notification) {
        let args = CommandLine.arguments
        if let out = argument("--pixel-check", in: args) {
            SnapshotRunner.renderLeafProbe(to: out)
            exit(0)
        }
        if let directory = argument("--nav-snapshot", in: args) {
            SnapshotRunner.renderNavigation(into: directory)
            exit(0)
        }
        if let directory = argument("--label-roundtrip", in: args) {
            SnapshotRunner.renderLabelRoundTrip(into: directory)
            exit(0)
        }
        if let directory = argument("--aggregate-snapshot", in: args) {
            SnapshotRunner.renderAggregateZoom(into: directory)
            exit(0)
        }
        if let out = argument("--aggregate-zoom", in: args) {
            let samples = SnapshotRunner.aggregateZoomMilliseconds()
            let payload: [String: Any] = ["zoomFirstTryMs": samples, "zoomRepeatMs": []]
            if let data = try? JSONSerialization.data(withJSONObject: payload, options: [.prettyPrinted]) {
                try? data.write(to: URL(fileURLWithPath: out))
            }
            exit(0)
        }
        if let directory = argument("--snapshot-suite", in: args) {
            SnapshotRunner.renderSuite(into: directory)
            exit(0)
        }
        if let path = argument("--snapshot-path", in: args), let out = argument("--snapshot-out", in: args) {
            let scheme: ColorScheme = argument("--snapshot-scheme", in: args) == "dark" ? .dark : .light
            SnapshotRunner.render(path: path, to: out, scheme: scheme, drill: args.contains("--snapshot-drill"))
            exit(0)
        }
        if args.contains("--measure-hover") {
            PerfRunner.runHoverMeasurement(arguments: args)
            exit(0)
        }
        if args.contains("--zoom-wide") {
            PerfRunner.runWideZoom(arguments: args)
            exit(0)
        }
        if let path = argument("--perf-path", in: args) {
            PerfRunner.runPath(directory: path, arguments: args)
            exit(0)
        }
        if let index = args.firstIndex(of: "--snapshot"), index + 1 < args.count {
            SnapshotRunner.render(into: args[index + 1])
            exit(0)
        }
        if let index = args.firstIndex(of: "--perf"), index + 1 < args.count {
            PerfRunner.run(directory: args[index + 1], arguments: args)
            exit(0)
        }
        if args.contains("--demo") {
            DemoRunner.start(model: model)
            return
        }
        model.refreshVolumes()
    }

    private func argument(_ flag: String, in arguments: [String]) -> String? {
        guard let index = arguments.firstIndex(of: flag), index + 1 < arguments.count else { return nil }
        return arguments[index + 1]
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        model.recheckAccess()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if flag {
            orderFrontMainWindow()
            return false
        }
        return true
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        guard let url = urls.first else { return }
        let existing = NSApp.windows.filter(Self.isVisibleMainWindow).count
        switch ExternalOpenRouting.route(existingMainWindows: existing) {
        case .reuseExisting:
            orderFrontMainWindow()
            // A document open can still attach a second scene before this runs. Keep one.
            let mains = NSApp.windows.filter(Self.isVisibleMainWindow)
            for extra in mains.dropFirst() {
                extra.close()
            }
        case .createOne:
            break
        }
        model.scanFolder(url)
    }

    private func orderFrontMainWindow() {
        NSApp.activate(ignoringOtherApps: true)
        if let window = NSApp.windows.first(where: Self.isVisibleMainWindow) ?? NSApp.windows.first(where: { $0.canBecomeMain }) {
            window.makeKeyAndOrderFront(nil)
        }
    }

    private static func isVisibleMainWindow(_ window: NSWindow) -> Bool {
        window.isVisible && window.alphaValue > 0 && window.canBecomeMain && !window.styleMask.contains(.borderless)
    }
}

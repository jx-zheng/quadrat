import Foundation

public enum ExternalOpenRoute: Equatable, Sendable {
    /// An external folder open scans in the window that is already on screen.
    case reuseExisting
    /// Nothing is on screen, so the scene creates the single main window.
    case createOne
}

/// The main windows that are already on screen when an external folder open arrives.
public struct MainWindowRegistry: Equatable, Sendable {
    public var existingMainWindows: Int

    public init(existingMainWindows: Int) {
        self.existingMainWindows = existingMainWindows
    }
}

/// What an external open does, and how many main windows are visible afterwards.
public struct ExternalOpenDecision: Equatable, Sendable {
    public var route: ExternalOpenRoute
    /// Reuse closes any extra main window. Create opens the single one.
    public var mainWindowsAfter: Int

    public init(route: ExternalOpenRoute, mainWindowsAfter: Int) {
        self.route = route
        self.mainWindowsAfter = mainWindowsAfter
    }
}

public enum ExternalOpenRouting {
    /// Finder, `open -a`, and a Dock drop all take this route. The result is one main window.
    public static func route(existingMainWindows: Int) -> ExternalOpenRoute {
        existingMainWindows > 0 ? .reuseExisting : .createOne
    }

    /// Applies `route` to a window list. A WindowGroup-style open would report a higher count.
    public static func decide(_ registry: MainWindowRegistry) -> ExternalOpenDecision {
        let existing = registry.existingMainWindows
        let chosen = route(existingMainWindows: existing)
        let after: Int
        switch chosen {
        case .reuseExisting:
            after = existing > 0 ? 1 : 0
        case .createOne:
            after = max(existing, 0) + 1
        }
        return ExternalOpenDecision(route: chosen, mainWindowsAfter: after)
    }

    public static func mainWindowCount(existingMainWindows: Int) -> Int {
        decide(MainWindowRegistry(existingMainWindows: existingMainWindows)).mainWindowsAfter
    }
}

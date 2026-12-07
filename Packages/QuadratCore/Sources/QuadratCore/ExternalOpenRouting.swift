import Foundation

public enum ExternalOpenRoute: Equatable, Sendable {
    /// An external folder open scans in the window that is already on screen.
    case reuseExisting
    /// Nothing is on screen, so the scene creates the single main window.
    case createOne
}

public enum ExternalOpenRouting {
    /// Finder, `open -a`, and a Dock drop all take this route. The result is one main window.
    public static func route(existingMainWindows: Int) -> ExternalOpenRoute {
        existingMainWindows > 0 ? .reuseExisting : .createOne
    }

    public static func mainWindowCount(existingMainWindows: Int) -> Int {
        switch route(existingMainWindows: existingMainWindows) {
        case .reuseExisting, .createOne:
            return 1
        }
    }
}

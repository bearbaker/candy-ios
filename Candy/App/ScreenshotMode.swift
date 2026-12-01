import SwiftUI

/// App Store screenshots. The "App Store" workflow launches a Debug simulator build with
/// `-uiScreenshots <screen>`, and Candy opens the demo on that screen.
/// Debug builds only: the switch doesn't exist in TestFlight or App Store builds.
#if DEBUG
enum ScreenshotMode {
    /// The screen to show, or nil for a normal launch.
    static let screen: String? = {
        let args = ProcessInfo.processInfo.arguments
        guard let index = args.firstIndex(of: "-uiScreenshots"), index + 1 < args.count else { return nil }
        return args[index + 1]
    }()

    /// Sets up the demo and returns the navigation path for the requested screen.
    @MainActor
    static func prepare(_ app: AppContainer) -> [Route] {
        guard let screen else { return [] }
        UIView.setAnimationsEnabled(false)
        if screen == "setup" {
            app.settings.signOut()
            return []
        }
        app.repository.startDemo()
        switch screen {
        case "chat-crash": return [.chat("demo-crash")]
        case "chat-spinner": return [.chat("demo-spinner")]
        case "chat-dark": return [.chat("demo-dark")]
        case "chat-question": return [.chat("demo-button")]
        case "settings": return [.settings]
        default: return []
        }
    }
}
#else
enum ScreenshotMode {
    static let screen: String? = nil
    @MainActor static func prepare(_ app: AppContainer) -> [Route] { [] }
}
#endif

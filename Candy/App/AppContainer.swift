import Foundation
import Observation

/// Hand-rolled dependency container, shared through the SwiftUI environment.
@MainActor
@Observable
final class AppContainer {
    let settings: SettingsStore
    let repository: OpenCodeRepository
    let voice: VoiceInput
    /// "Pair again" from the offline screen: shows the connect screen in place of home.
    var pairing = false

    init() {
        let settings = SettingsStore()
        self.settings = settings
        self.repository = OpenCodeRepository(
            settings: settings,
            demo: DemoBackend(imageBytes: { DemoScreenshot.png })
        )
        self.voice = VoiceInput()
    }
}

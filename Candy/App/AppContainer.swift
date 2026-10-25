import Foundation
import Observation

/// Hand-rolled dependency container, shared through the SwiftUI environment.
@MainActor
@Observable
final class AppContainer {
    let settings: SettingsStore
    let repository: OpenCodeRepository
    let voice: VoiceInput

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

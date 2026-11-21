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
    /// A call asked for from outside the app (Siri, Shortcuts, the Phone app's Recents).
    /// The home screen opens the chat and the chat starts the call.
    var pendingCall: PendingCall?
    /// A call moving to another chat ("switch to the cart chat"): the next chat view takes it over.
    var callHandoff: CandyCall?

    /// The one container, also used by Siri and Shortcuts actions (they run inside the app).
    static let shared = AppContainer()

    /// The chat used last on this server, for calls from outside the app.
    var lastChatId: String? {
        get { UserDefaults.standard.string(forKey: "last_chat:" + settings.serverUrl) }
        set { UserDefaults.standard.set(newValue, forKey: "last_chat:" + settings.serverUrl) }
    }

    /// The chat a call or Siri request goes to: the one asked for, else the last one used, else the newest.
    func chatForCall(_ requested: String?) async throws -> String {
        if let requested { return requested }
        if let last = lastChatId, (try? await repository.session(last)) != nil { return last }
        if let newest = try await repository.sessions().first?.id { return newest }
        return try await repository.createSession(directory: nil).id
    }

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

/// A call to start once the app is showing: in `sessionId`, or the last chat when nil.
struct PendingCall: Equatable {
    var sessionId: String?
    var id = UUID()
    /// Candy asks which chat to use first (calls from outside the app without a named chat).
    var askChat = false
}

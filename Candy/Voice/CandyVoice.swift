import DeviceCheck
import Foundation

/// A pass for Candy's free voice service. The phone proves to Apple (DeviceCheck) that it's a genuine
/// iPhone running Candy, and the service answers with a 24-hour token. Kept in memory only.
actor CandyVoiceSession {
    static let shared = CandyVoiceSession()

    private var session: CandyVoiceAPI.Session?
    private var pending: Task<CandyVoiceAPI.Session, Error>?

    /// A WebSocket request to the relay, signed with a valid pass.
    func request(_ url: URL) async throws -> URLRequest {
        let token = try await current().token
        var request = URLRequest(url: url)
        request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        return request
    }

    /// Forget the pass (the service said it expired); the next request gets a new one.
    func invalidate() {
        session = nil
    }

    private func current() async throws -> CandyVoiceAPI.Session {
        if let session, session.expires.timeIntervalSinceNow > 600 { return session }
        if let pending { return try await pending.value }
        let task = Task { try await Self.fetch() }
        pending = task
        defer { pending = nil }
        let fresh = try await task.value
        session = fresh
        return fresh
    }

    private static func fetch() async throws -> CandyVoiceAPI.Session {
        guard DCDevice.current.isSupported else {
            throw CandyError("Candy's free Hinglish voice needs a real iPhone. Add your own Sarvam key in Settings instead.")
        }
        let deviceToken: Data
        do {
            deviceToken = try await DCDevice.current.generateToken()
        } catch {
            throw CandyError("Couldn't verify this iPhone for Candy's free voice. Check your internet connection.")
        }
        var request = URLRequest(url: CandyVoiceAPI.sessionURL, timeoutInterval: 20)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = CandyVoiceAPI.sessionBody(deviceToken: deviceToken, install: installID())
        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200, let session = CandyVoiceAPI.parseSession(data) else {
            throw CandyError(CandyVoiceAPI.friendlyError(status: status))
        }
        return session
    }

    /// A random ID for this install, used only to count today's free minutes. Never linked to a person.
    private static func installID() -> String {
        if let saved = Keychain.read("voice_install"), !saved.isEmpty { return saved }
        let fresh = UUID().uuidString
        Keychain.write("voice_install", fresh)
        return fresh
    }
}

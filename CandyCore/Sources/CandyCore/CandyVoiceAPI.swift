import Foundation

/// Candy's free voice service (the `candy-voice` Cloudflare Worker in `worker/`).
/// It relays Sarvam speech-to-text and Bulbul voice so the Sarvam key never ships in the app.
/// A personal Sarvam key in Settings skips it and talks to Sarvam directly.
enum CandyVoiceAPI {
    static let base = URL(string: "https://candy-voice.naveenworkstation.workers.dev")!
    /// WebSocket close code the Worker uses when today's free minutes are used up.
    static let quotaCloseCode = 4429

    static var sessionURL: URL { base.appendingPathComponent("v1/session") }

    /// Same query as the direct Sarvam URL, sent to the relay instead.
    static func sttURL(script: String, turnSilenceMs: Int? = nil) -> URL {
        relay(SarvamTranscript.url(script: script, turnSilenceMs: turnSilenceMs), path: "/v1/stt")
    }
    static var ttsURL: URL { relay(SarvamTTS.url, path: "/v1/tts") }

    private static func relay(_ upstream: URL, path: String) -> URL {
        var components = URLComponents(url: upstream, resolvingAgainstBaseURL: false) ?? URLComponents()
        components.scheme = "wss"
        components.host = base.host
        components.port = nil
        components.path = path
        return components.url ?? base
    }

    struct Session: Equatable {
        var token: String
        var expires: Date
    }

    static func sessionBody(deviceToken: Data, install: String) -> Data {
        (try? JSONSerialization.data(withJSONObject: ["deviceToken": deviceToken.base64EncodedString(), "install": install])) ?? Data()
    }

    static func parseSession(_ data: Data) -> Session? {
        guard let json = JSON.parse(data) as? JSONObject, let token = json.str("token")?.nonBlank,
              let expires = json.dbl("expires") else { return nil }
        return Session(token: token, expires: Date(timeIntervalSince1970: expires))
    }

    static func friendlyError(status: Int?, closeCode: Int? = nil) -> String {
        if status == 429 || closeCode == quotaCloseCode {
            return "Today's free Hinglish minutes are used up. Add your own Sarvam key in Settings for more."
        }
        switch status {
        case 401: return "Your voice session expired. Please try again."
        case 403: return "Couldn't verify this iPhone for Candy's free voice."
        case .some(let code) where code >= 500: return "Candy's voice service had a problem. Please try again in a moment."
        default: return "Candy's voice service isn't reachable right now."
        }
    }
}

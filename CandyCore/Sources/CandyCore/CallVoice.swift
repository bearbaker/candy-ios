import Foundation

// MARK: - Call voice

/// Who reads replies aloud during "Call Candy".
enum CallVoice: String, CaseIterable, Identifiable {
    case apple = "apple"
    case sarvamEnglish = "sarvam-en"
    case sarvamHindi = "sarvam-hi"
    case sarvamHinglish = "sarvam-enhi"
    case sarvamHinglishMale = "sarvam-enhi-male"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .apple: return "Apple voice"
        case .sarvamEnglish: return "English (India) · Sarvam"
        case .sarvamHindi: return "Hindi · Sarvam"
        case .sarvamHinglish: return "Hinglish · Sarvam"
        case .sarvamHinglishMale: return "Hinglish, male · Sarvam"
        }
    }

    var hint: String {
        switch self {
        case .apple: return "Free, built into the iPhone."
        case .sarvamEnglish: return "Aparna. Natural Indian English."
        case .sarvamHindi: return "Roopa. Natural Hindi."
        case .sarvamHinglish: return "Simran. Mixes Hindi and English like you do."
        case .sarvamHinglishMale: return "Shubh. Mixes Hindi and English like you do."
        }
    }

    var sarvam: Bool { self != .apple }

    /// Bulbul v4 Flash persona.
    var speaker: String {
        switch self {
        case .apple, .sarvamEnglish: return "aparna_en_companion"
        case .sarvamHindi: return "roopa_hi_companion"
        case .sarvamHinglish: return "simran_enhi_companion"
        case .sarvamHinglishMale: return "shubh_enhi_companion"
        }
    }

    var languageCode: String {
        switch self {
        case .apple, .sarvamEnglish: return "en-IN"
        case .sarvamHindi, .sarvamHinglish, .sarvamHinglishMale: return "hi-IN"
        }
    }

    /// Bulbul pronounces Hindi well only when it is written in Devanagari.
    var wantsDevanagari: Bool { self == .sarvamHindi || self == .sarvamHinglish || self == .sarvamHinglishMale }

    /// Candy's own lines are in Hindi for the Hindi and Hinglish voices.
    var speaksHindi: Bool { wantsDevanagari }

    /// The language the agent is asked to use in its spoken lines.
    var sayLanguage: CallScript.SayLanguage {
        switch self {
        case .apple, .sarvamEnglish: return .english
        case .sarvamHindi: return .hindi
        case .sarvamHinglish, .sarvamHinglishMale: return .hinglish
        }
    }

    /// The saved choice, or the Hinglish Sarvam voice.
    static func resolve(saved: String?, hasKey: Bool) -> CallVoice {
        if let saved, let voice = CallVoice(rawValue: saved) { return voice }
        // Sarvam works without a key through Candy's free relay, so Hinglish is the default for everyone.
        return .sarvamHinglish
    }

    /// The voice a call actually uses: Sarvam voices need a key.
    func effective(hasKey: Bool) -> CallVoice { sarvam && !hasKey ? .apple : self }
}

// MARK: - Sarvam text-to-speech protocol

/// Messages for Sarvam's streaming text-to-speech WebSocket (Bulbul v4 Flash).
enum SarvamTTS {
    static let sampleRate = 24_000
    static let url = URL(string: "wss://api.sarvam.ai/text-to-speech/ws?model=bulbul:v4-flash&send_completion_event=true")!
    /// Uncompressed audio plays the moment it arrives; MP3 is the fallback.
    static let preferredCodec = "wav"
    static let fallbackCodec = "mp3"

    static func config(_ voice: CallVoice, codec: String) -> String {
        var data: [String: Any] = [
            "speaker": voice.speaker,
            "language_code": voice.languageCode,
            "speech_sample_rate": sampleRate,
            "output_audio_codec": codec,
            "pace": 1.05,
            "min_buffer_size": 30,
            "max_chunk_length": 150,
        ]
        if codec == "mp3" { data["output_audio_bitrate"] = "128k" }
        return encode(["type": "config", "data": data])
    }

    static func text(_ text: String) -> String { encode(["type": "text", "data": ["text": text]]) }
    static let flush = #"{"type":"flush"}"#
    static let ping = #"{"type":"ping"}"#

    enum Message: Equatable {
        case audio(Data, contentType: String)
        case final
        case error(String)
        case other
    }

    static func parse(_ text: String) -> Message {
        guard let json = JSON.object(text) else { return .other }
        let data = json.obj("data") ?? [:]
        switch json.str("type") {
        case "audio":
            guard let base64 = data.str("audio"), let bytes = Data(base64Encoded: base64) else { return .other }
            return .audio(bytes, contentType: data.str("content_type") ?? "")
        case "event":
            return data.str("event_type") == "final" ? .final : .other
        case "error":
            return .error(data.str("message")?.nonBlank ?? json.str("message")?.nonBlank ?? "Sarvam couldn't read that aloud.")
        default:
            return .other
        }
    }

    static func friendlyError(status: Int?) -> String {
        switch status {
        case 401, 403: return "Sarvam rejected the API key."
        case 429: return "Sarvam is rate-limiting this key. Try again in a moment."
        case .some(let code) where code >= 500: return "Sarvam's voice service had a problem (\(code))."
        default: return "Couldn't reach Sarvam's voice service."
        }
    }

    private static func encode(_ object: [String: Any]) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]) else { return "{}" }
        return String(decoding: data, as: UTF8.self)
    }
}

// MARK: - Audio chunks

/// Raw audio helpers for streamed speech.
enum AudioChunk {
    /// 16-bit little-endian mono PCM inside a chunk, plus the sample rate if the chunk had a WAV header.
    /// Returns nil for compressed audio (MP3 and friends), which has to be decoded first.
    static func pcm16(_ data: Data, contentType: String) -> (pcm: Data, sampleRate: Int?)? {
        if let wav = parseWAV(data) { return wav }
        let type = contentType.lowercased()
        for compressed in ["mp3", "mpeg", "aac", "opus", "ogg", "flac", "mp4"] where type.contains(compressed) {
            return nil
        }
        // A headerless continuation of a WAV stream, or linear16.
        return (data, nil)
    }

    /// Strips a RIFF/WAVE header. Streamed WAV often has a data size of 0 or 0xFFFFFFFF: then the rest is audio.
    static func parseWAV(_ data: Data) -> (pcm: Data, sampleRate: Int?)? {
        let bytes = [UInt8](data)
        guard bytes.count >= 12, bytes[0..<4] == [0x52, 0x49, 0x46, 0x46], bytes[8..<12] == [0x57, 0x41, 0x56, 0x45] else {
            return nil
        }
        func u32(_ at: Int) -> Int {
            Int(bytes[at]) | Int(bytes[at + 1]) << 8 | Int(bytes[at + 2]) << 16 | Int(bytes[at + 3]) << 24
        }
        var rate: Int?
        var offset = 12
        while offset + 8 <= bytes.count {
            let id = String(decoding: bytes[offset..<offset + 4], as: UTF8.self)
            let size = u32(offset + 4)
            let body = offset + 8
            if id == "fmt ", body + 8 <= bytes.count {
                rate = u32(body + 4)
            } else if id == "data" {
                let end = (size == 0 || size == 0xFFFF_FFFF || body + size > bytes.count) ? bytes.count : body + size
                return (Data(bytes[body..<end]), rate)
            }
            offset = body + size + (size & 1)
        }
        return (Data(), rate)
    }

    /// Converts 16-bit little-endian PCM to floats in -1...1. An odd trailing byte is ignored.
    static func floats(pcm16 data: Data) -> [Float] {
        let bytes = [UInt8](data)
        var out = [Float]()
        out.reserveCapacity(bytes.count / 2)
        var i = 0
        while i + 1 < bytes.count {
            let value = Int16(bitPattern: UInt16(bytes[i]) | UInt16(bytes[i + 1]) << 8)
            out.append(Float(value) / 32768)
            i += 2
        }
        return out
    }

    /// A soft two-note "your turn" tone.
    static func listeningTone(sampleRate: Int = SarvamTTS.sampleRate) -> [Float] {
        var out: [Float] = []
        for (frequency, length) in [(660.0, 0.07), (880.0, 0.09)] {
            let count = Int(Double(sampleRate) * length)
            for n in 0..<count {
                let t = Double(n) / Double(sampleRate)
                let fade = min(1, Double(n) / 120, Double(count - n) / 240)
                out.append(Float(sin(2 * .pi * frequency * t) * 0.14 * fade))
            }
        }
        return out
    }
}

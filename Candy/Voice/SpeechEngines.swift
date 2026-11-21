import AVFoundation
import Foundation
import Speech

/// One dictation engine: opens the mic, streams text while you speak, and
/// returns the final transcript when asked to finish.
///
/// Engines are not actor-isolated: their audio taps and network callbacks run
/// on background threads, and they report back through `@Sendable` closures.
protocol SpeechEngine: AnyObject {
    func start(onPartial: @escaping @Sendable (String) -> Void, onLevel: @escaping @Sendable (Float) -> Void) async throws
    /// Stops the microphone and returns the final text.
    func finish() async throws -> String
    /// Stops everything immediately; safe to call more than once.
    func cancel()
    /// The service heard the end of your turn and everything said so far is transcribed (calls end the turn here).
    var turnEnded: Bool { get }
}

enum Permissions {
    static func microphone() async -> Bool {
        switch AVAudioApplication.shared.recordPermission {
        case .granted: return true
        case .denied: return false
        default: return await AVAudioApplication.requestRecordPermission()
        }
    }

    static func speech() async -> Bool {
        if SFSpeechRecognizer.authorizationStatus() == .authorized { return true }
        return await withCheckedContinuation { cont in
            SFSpeechRecognizer.requestAuthorization { cont.resume(returning: $0 == .authorized) }
        }
    }
}

/// Shared helpers for an `AVAudioEngine` microphone tap.
/// During a call the tap goes on the call's own audio engine, which plays Candy's voice too:
/// with voice processing on, that engine cancels Candy's voice out of the mic (so you can talk over it).
final class MicTap {
    let engine: AVAudioEngine
    private let shared: Bool
    private var running = false

    init(engine: AVAudioEngine? = nil) {
        self.engine = engine ?? AVAudioEngine()
        shared = engine != nil
    }

    /// Installs a tap on the input node and starts the engine. `onBuffer` runs on the audio thread.
    func start(_ onBuffer: @escaping (AVAudioPCMBuffer) -> Void) throws {
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else {
            throw CandyError("No microphone is available right now.")
        }
        input.removeTap(onBus: 0)
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in onBuffer(buffer) }
        if !engine.isRunning {
            engine.prepare()
            try engine.start()
        }
        running = true
    }

    func stop() {
        guard running else { return }
        running = false
        engine.inputNode.removeTap(onBus: 0)
        // A shared engine keeps playing Candy's voice; only the tap goes.
        if !shared { engine.stop() }
    }

    var inputFormat: AVAudioFormat { engine.inputNode.outputFormat(forBus: 0) }

    /// 0…1 level of a buffer (first channel).
    static func level(_ buffer: AVAudioPCMBuffer) -> Float {
        guard let data = buffer.floatChannelData?[0] else { return 0 }
        let samples = Array(UnsafeBufferPointer(start: data, count: Int(buffer.frameLength)))
        return Dictation.level(samples)
    }
}

// MARK: - Apple speech (live, server or on-device)

/// Live dictation with Apple's speech recognizer. Replaces Android's Google
/// speech modes; with `onDeviceOnly` audio never leaves the phone.
final class AppleSpeechEngine: SpeechEngine, @unchecked Sendable {
    private let locale: String
    private let onDeviceOnly: Bool
    private let fast: Bool
    private let mic: MicTap
    private let lock = NSLock()
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private var latest = ""
    private var committed = ""
    private var done = false
    private var failure: String?

    /// `fast` (calls): don't wait long for Apple's final pass, the live text is good enough.
    init(locale: String, onDeviceOnly: Bool, mic: MicTap = MicTap(), fast: Bool = false) {
        self.locale = locale
        self.onDeviceOnly = onDeviceOnly
        self.mic = mic
        self.fast = fast
    }

    var turnEnded: Bool { false }

    func start(onPartial: @escaping @Sendable (String) -> Void, onLevel: @escaping @Sendable (Float) -> Void) async throws {
        guard await Permissions.speech() else {
            throw CandyError("Allow Speech Recognition for Candy in the Settings app to dictate.")
        }
        guard let recognizer = SFSpeechRecognizer(locale: Locale(identifier: locale)) else {
            throw CandyError("Speech recognition doesn't support this language on your iPhone.")
        }
        guard recognizer.isAvailable else {
            throw CandyError("Apple speech isn't available right now. Check your internet connection or pick another mode.")
        }
        if onDeviceOnly && !recognizer.supportsOnDeviceRecognition {
            throw CandyError("This iPhone can't recognise English offline. Pick “English (India) · Apple” instead.")
        }

        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        request.requiresOnDeviceRecognition = onDeviceOnly
        request.addsPunctuation = true
        request.taskHint = .dictation
        request.contextualStrings = ["OpenCode", "GitHub", "commit", "API", "bug", "function", "build", "test", "login"]
        lock.withLock { self.request = request; latest = ""; committed = ""; done = false; failure = nil }

        let task = recognizer.recognitionTask(with: request) { [weak self] result, error in
            guard let self else { return }
            let text: String? = self.lock.withLock {
                if let result {
                    let piece = result.bestTranscription.formattedString
                    self.latest = piece
                    if result.isFinal {
                        // Apple restarts a long take after a pause; keep what was final so far.
                        self.committed = Dictation.join(self.committed, piece)
                        self.latest = ""
                        self.done = true
                    }
                    return Dictation.join(self.committed, self.latest)
                }
                if let error {
                    let nsError = error as NSError
                    // 216 / 301: cancelled by us. 1110: no speech heard.
                    if ![216, 301, 1110].contains(nsError.code) { self.failure = error.localizedDescription }
                    self.done = true
                }
                return nil
            }
            if let text { onPartial(text) }
        }
        lock.withLock { self.task = task }

        try mic.start { buffer in
            request.append(buffer)
            onLevel(MicTap.level(buffer))
        }
    }

    func finish() async throws -> String {
        mic.stop()
        lock.withLock { request?.endAudio() }
        // Wait briefly for the final result.
        for _ in 0..<(fast ? 12 : 80) {
            if lock.withLock({ done }) { break }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        let (text, failure) = lock.withLock { (Dictation.join(committed, latest), self.failure) }
        lock.withLock { task?.cancel(); task = nil; request = nil }
        if text.isEmpty, let failure { throw CandyError(failure) }
        return text
    }

    func cancel() {
        mic.stop()
        lock.withLock {
            request?.endAudio()
            task?.cancel()
            task = nil
            request = nil
        }
    }
}

// MARK: - Sarvam (live Hinglish, cloud)

/// Live Hinglish dictation with Sarvam's Realtime speech-to-text WebSocket.
/// Audio is streamed as base64 16 kHz PCM16 only while dictating, so billing
/// stops with the mic. Each utterance's final text replaces its partial.
final class SarvamEngine: SpeechEngine, @unchecked Sendable {
    private let apiKey: String
    private let script: String
    private let mic: MicTap
    private let fast: Bool
    private let turnSilenceMs: Int?
    private let transcript = SarvamTranscript()
    private let lock = NSLock()
    private var socket: URLSessionWebSocketTask?
    private var converter: AVAudioConverter?
    private var fatal: String?
    private var closed = false
    /// Sarvam's voice detector says you're mid-sentence.
    private var userSpeaking = false

    /// Calls ask Sarvam to end a turn after this much silence (unless that was refused once).
    static let callTurnSilenceMs = 600
    static let fastTurnsOffKey = "stt_fast_turns_off"

    private static let target = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false)!

    /// `fast` (calls): shorter pauses end a turn, and the final text is returned as soon as it's settled.
    init(apiKey: String, script: String, mic: MicTap = MicTap(), fast: Bool = false) {
        self.apiKey = apiKey.trimmed()
        self.script = script
        self.mic = mic
        self.fast = fast
        turnSilenceMs = fast && !UserDefaults.standard.bool(forKey: Self.fastTurnsOffKey) ? Self.callTurnSilenceMs : nil
    }

    var turnEnded: Bool {
        !lock.withLock({ userSpeaking }) && transcript.settled
    }

    func start(onPartial: @escaping @Sendable (String) -> Void, onLevel: @escaping @Sendable (Float) -> Void) async throws {
        transcript.clear()
        // With your own key Candy talks to Sarvam directly; without one it uses Candy's free relay.
        var request: URLRequest
        if apiKey.isEmpty {
            request = try await CandyVoiceSession.shared.request(CandyVoiceAPI.sttURL(script: script, turnSilenceMs: turnSilenceMs))
        } else {
            request = URLRequest(url: SarvamTranscript.url(script: script, turnSilenceMs: turnSilenceMs))
            request.setValue(apiKey, forHTTPHeaderField: "api-subscription-key")
        }
        let relayed = apiKey.isEmpty
        let socket = URLSession.shared.webSocketTask(with: request)
        lock.withLock { self.socket = socket; fatal = nil; closed = false; userSpeaking = false }
        socket.resume()
        receive(socket, relayed: relayed, onPartial: onPartial)

        converter = AVAudioConverter(from: mic.inputFormat, to: Self.target)
        try mic.start { [weak self] buffer in
            guard let self else { return }
            onLevel(MicTap.level(buffer))
            guard let samples = self.resample(buffer), !samples.isEmpty else { return }
            let audio = Dictation.pcm16(samples).base64EncodedString()
            socket.send(.string(#"{"event":"audio_input","audio":"\#(audio)"}"#)) { _ in }
        }
    }

    private func receive(_ socket: URLSessionWebSocketTask, relayed: Bool, onPartial: @escaping @Sendable (String) -> Void) {
        socket.receive { [weak self] result in
            guard let self else { return }
            switch result {
            case .failure(let error):
                self.lock.withLock {
                    if !self.closed {
                        let code = (socket.response as? HTTPURLResponse)?.statusCode
                        let close = socket.closeCode.rawValue
                        // 4000 = a parameter was refused: stop asking for shorter pauses.
                        if close == 4000 && self.turnSilenceMs != nil {
                            UserDefaults.standard.set(true, forKey: Self.fastTurnsOffKey)
                        }
                        if relayed && (code == 429 || close == CandyVoiceAPI.quotaCloseCode) {
                            self.fatal = CandyVoiceAPI.friendlyError(status: 429)
                        } else if self.fatal == nil, self.transcript.text.isEmpty {
                            if relayed {
                                if code == 401 { Task { await CandyVoiceSession.shared.invalidate() } }
                                self.fatal = CandyVoiceAPI.friendlyError(status: code)
                            } else {
                                self.fatal = code.map { SarvamTranscript.friendlyError(code: nil, status: $0, message: nil) }
                                    ?? "Couldn't reach Sarvam. Check your internet connection. (\(error.localizedDescription))"
                            }
                        }
                        self.closed = true
                    }
                }
            case .success(let message):
                var text: String?
                switch message {
                case .string(let s): text = s
                case .data(let d): text = String(data: d, encoding: .utf8)
                @unknown default: text = nil
                }
                if let text, let json = JSON.object(text) {
                    switch json.str("event") {
                    case "transcript.partial":
                        self.transcript.partial(json.int("utterance_idx") ?? -1, json.str("text") ?? "")
                        onPartial(self.transcript.text)
                    case "transcript.final":
                        self.transcript.final(json.int("utterance_idx") ?? -1, json.str("text") ?? "")
                        onPartial(self.transcript.text)
                    case "vad.speech_start":
                        self.lock.withLock { self.userSpeaking = true }
                    case "vad.speech_end":
                        self.lock.withLock { self.userSpeaking = false }
                    case "session.end":
                        self.lock.withLock { self.closed = true }
                    case "error":
                        if (json["is_fatal"] as? Bool) == true {
                            if json.str("code") == "invalid_request" && self.turnSilenceMs != nil {
                                UserDefaults.standard.set(true, forKey: Self.fastTurnsOffKey)
                            }
                            let message = SarvamTranscript.friendlyError(code: json.str("code"), status: json.int("status_code"), message: json.str("message"))
                            self.lock.withLock { self.fatal = message; self.closed = true }
                        }
                    default: break
                    }
                }
                if !self.lock.withLock({ self.closed }) { self.receive(socket, relayed: relayed, onPartial: onPartial) }
            }
        }
    }

    private func resample(_ buffer: AVAudioPCMBuffer) -> [Float]? {
        guard let converter else { return nil }
        let ratio = Self.target.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio + 64)
        guard let out = AVAudioPCMBuffer(pcmFormat: Self.target, frameCapacity: capacity) else { return nil }
        var supplied = false
        var error: NSError?
        _ = converter.convert(to: out, error: &error) { _, status in
            if supplied { status.pointee = .noDataNow; return nil }
            supplied = true
            status.pointee = .haveData
            return buffer
        }
        guard error == nil, let data = out.floatChannelData?[0] else { return nil }
        return Array(UnsafeBufferPointer(start: data, count: Int(out.frameLength)))
    }

    func finish() async throws -> String {
        mic.stop()
        let socket = lock.withLock { self.socket }
        if let fatal = lock.withLock({ self.fatal }) {
            cancel()
            if transcript.text.isEmpty { throw CandyError(fatal) }
            return transcript.text
        }
        // In a call, everything already final means there's nothing left to wait for.
        if fast && transcript.settled {
            let text = transcript.text
            cancel()
            return text
        }
        // Ask Sarvam to finalize the last utterance, then wait briefly for it.
        socket?.send(.string(#"{"event":"end"}"#)) { _ in }
        for _ in 0..<(fast ? 50 : 120) {
            if lock.withLock({ closed }) || (fast && transcript.settled) { break }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        let text = transcript.text
        let fatal = lock.withLock { self.fatal }
        cancel()
        if text.isEmpty, let fatal { throw CandyError(fatal) }
        return text
    }

    func cancel() {
        mic.stop()
        lock.withLock {
            closed = true
            socket?.cancel(with: .normalClosure, reason: nil)
            socket = nil
        }
    }
}

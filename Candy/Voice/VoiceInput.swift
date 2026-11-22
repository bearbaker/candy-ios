import AVFoundation
import Foundation
import Observation
import UIKit

enum VoicePhase: Equatable { case idle, starting, recording, finishing, error }

struct VoiceStatus: Equatable {
    var phase: VoicePhase = .idle
    var owner: String? = nil
    var message: String? = nil

    var busy: Bool { phase == .starting || phase == .recording || phase == .finishing }
}

struct VoiceResult: Equatable {
    let id: Int
    let text: String
}

/// One owned recording at a time. A result is kept until the chat that started
/// it claims it, so leaving and reopening a chat never loses dictated words.
@MainActor
@Observable
final class VoiceInput {
    private(set) var mode: VoiceMode
    private(set) var sarvamKey: String
    private(set) var sarvamScript: String
    private(set) var status = VoiceStatus()
    private(set) var partial = ""
    private(set) var level: Float = 0
    private(set) var seconds = 0
    private(set) var results: [String: VoiceResult] = [:]
    /// The voice "Call Candy" reads replies with. Unset means Hinglish with a personal Sarvam key, Apple's voice without.
    private(set) var savedCallVoice: String?
    var callVoice: CallVoice { CallVoice.resolve(saved: savedCallVoice, hasKey: !sarvamKey.isEmpty) }
    /// Calls keep the mic open while Candy talks, so you can interrupt by talking.
    private(set) var talkOver: Bool

    @ObservationIgnored private let defaults = UserDefaults.standard
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var engine: SpeechEngine?
    @ObservationIgnored private var stopRequested = false
    @ObservationIgnored private var discard = false
    @ObservationIgnored private var sequence = 0
    /// The take belongs to a call: quicker turn ends, and the call's own audio engine as the mic.
    @ObservationIgnored private var callTake = false
    @ObservationIgnored private var callMic: AVAudioEngine?

    /// The speech service says you've finished talking (Sarvam's voice detection); the call ends your turn here.
    var turnEnded: Bool { engine?.turnEnded ?? false }

    init() {
        mode = VoiceMode(rawValue: UserDefaults.standard.string(forKey: "voice_mode") ?? "") ?? .appleEnglishIndia
        sarvamKey = Keychain.read("sarvam_key") ?? ""
        sarvamScript = UserDefaults.standard.string(forKey: "sarvam_script") ?? SarvamTranscript.scriptMixed
        savedCallVoice = UserDefaults.standard.string(forKey: "call_voice")
        talkOver = UserDefaults.standard.object(forKey: "call_talk_over") as? Bool ?? true
    }

    func setTalkOver(_ value: Bool) {
        defaults.set(value, forKey: "call_talk_over")
        talkOver = value
    }

    func setCallVoice(_ value: CallVoice) {
        defaults.set(value.rawValue, forKey: "call_voice")
        savedCallVoice = value.rawValue
    }

    /// Apple's server recognizer stops after about a minute, so takes are capped a little below that.
    var maxSeconds: Int { mode.sarvam ? 600 : 58 }

    func setMode(_ value: VoiceMode) {
        guard !status.busy else { return }
        defaults.set(value.rawValue, forKey: "voice_mode")
        mode = value
    }

    func setSarvamKey(_ value: String) {
        let key = value.trimmed()
        Keychain.write("sarvam_key", key)
        sarvamKey = key
    }

    func setSarvamScript(_ value: String) {
        defaults.set(value, forKey: "sarvam_script")
        sarvamScript = value
    }

    /// `call`: a "Call Candy" take, using `mic` (the call's audio engine) when given.
    func start(owner: String, call: Bool = false, mic: AVAudioEngine? = nil) {
        guard task == nil, results[owner] == nil else { return }
        callTake = call
        callMic = mic
        partial = ""; level = 0; seconds = 0
        stopRequested = false; discard = false
        status = VoiceStatus(phase: .starting, owner: owner)
        task = Task { [weak self] in await self?.run(owner: owner) }
    }

    /// Finish the take (text is delivered), or abandon it if the mic hasn't opened yet.
    func stop(owner: String) {
        guard status.owner == owner else { return }
        switch status.phase {
        case .starting: cancel(owner: owner)
        case .recording: stopRequested = true
        default: break
        }
    }

    /// Abandon the take; nothing is delivered.
    func cancel(owner: String) {
        guard status.owner == owner, task != nil else { return }
        discard = true
        engine?.cancel()
        task?.cancel()
    }

    func dismissError() {
        if task == nil { status = VoiceStatus() }
    }

    func acknowledge(owner: String, id: Int) {
        if results[owner]?.id == id { results[owner] = nil }
    }

    private func makeEngine() -> SpeechEngine {
        let mic = MicTap(engine: callMic)
        if mode.sarvam { return SarvamEngine(apiKey: sarvamKey, script: sarvamScript, mic: mic, fast: callTake) }
        return AppleSpeechEngine(locale: mode.locale, onDeviceOnly: mode.onDeviceOnly, mic: mic, fast: callTake)
    }

    private func run(owner: String) async {
        let engine = makeEngine()
        self.engine = engine
        var finalText = ""
        var failure: String? = nil
        do {
            guard await Permissions.microphone() else {
                throw CandyError("Allow microphone access for Candy in the Settings app.")
            }
            try Task.checkCancellation()
            try AudioSessionConfig.beginDictation()
            try await engine.start(
                onPartial: { [weak self] text in Task { @MainActor in self?.receive(partial: text, owner: owner) } },
                onLevel: { [weak self] value in Task { @MainActor in self?.receive(level: value, owner: owner) } }
            )
            try Task.checkCancellation()
            if status.phase == .starting { status = VoiceStatus(phase: .recording, owner: owner) }
            let started = Date()
            while !stopRequested {
                try await Task.sleep(nanoseconds: 30_000_000)
                seconds = Int(Date().timeIntervalSince(started))
                if seconds >= maxSeconds { break }
            }
            status = VoiceStatus(phase: .finishing, owner: owner)
            finalText = try await engine.finish()
            if finalText.trimmed().isEmpty { finalText = partial }
            if finalText.trimmed().isEmpty { failure = "No speech heard. Try speaking closer to the microphone." }
        } catch is CancellationError {
            discard = true
        } catch {
            finalText = partial
            failure = Errors.friendly(error)
        }

        engine.cancel()
        AudioSessionConfig.endDictation()
        let text = finalText.trimmed()
        if !discard && !text.isEmpty {
            sequence += 1
            results[owner] = VoiceResult(id: sequence, text: text)
        }
        partial = ""; level = 0; seconds = 0
        status = (!discard && failure != nil) ? VoiceStatus(phase: .error, owner: owner, message: failure) : VoiceStatus()
        self.engine = nil
        task = nil
    }

    private func receive(partial text: String, owner: String) {
        guard task != nil, status.owner == owner, status.busy else { return }
        partial = text
    }

    private func receive(level value: Float, owner: String) {
        guard task != nil, status.owner == owner, status.phase == .recording else { return }
        level = value
    }
}

/// Audio-session setup shared by dictation and calls. A call owns the session
/// (voice-chat mode) and dictation inside a call leaves it alone.
enum AudioSessionConfig {
    static func beginDictation() throws {
        let session = AVAudioSession.sharedInstance()
        if session.mode == .voiceChat { return }
        try session.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker, .allowBluetooth])
        try session.setActive(true)
    }

    static func endDictation() {
        let session = AVAudioSession.sharedInstance()
        if session.mode == .voiceChat { return }
        try? session.setActive(false, options: .notifyOthersOnDeactivation)
    }
}

/// Speaker/headset routing and text-to-speech for "Call Candy".
/// Works with Bluetooth headsets and watches that take calls (hands-free profile).
/// Lines are read by Sarvam (streamed) when a Sarvam voice is chosen, with Apple's voice as the fallback.
@MainActor
@Observable
final class CallAudio {
    private(set) var routeLabel = ""
    private(set) var bluetooth = false
    /// Set when the Sarvam voice failed and Apple's voice took over.
    private(set) var issue: String?

    @ObservationIgnored private let synth = AVSpeechSynthesizer()
    @ObservationIgnored private let delegate = SpeechDelegate()
    @ObservationIgnored private var player = PCMPlayer()
    @ObservationIgnored private var sarvam: SarvamSpeaker?
    @ObservationIgnored private var sarvamFailures = 0
    @ObservationIgnored private var appleLanguage = "en-IN"
    @ObservationIgnored private var current: AVSpeechUtterance?
    @ObservationIgnored private var continuation: CheckedContinuation<Void, Never>?
    @ObservationIgnored private var observer: NSObjectProtocol?
    @ObservationIgnored private var earpiece = false
    /// iOS runs the audio session for a system call (CallKit), so Candy doesn't switch it on or off itself.
    @ObservationIgnored private var systemCall = false
    /// When the latest line's first sound played (for the call's timing readout).
    @ObservationIgnored private(set) var lastSoundAt: Date?
    /// The audio moved to another device (watch, headset, phone): the call restarts its listening.
    @ObservationIgnored var onRouteChange: (() -> Void)?

    /// The call's audio engine, to use as the mic while it cancels Candy's own voice. Nil without echo cancellation.
    var micEngine: AVAudioEngine? { player.voiceProcessing ? player.engine : nil }

    init() {
        synth.delegate = delegate
        delegate.onDone = { [weak self] utterance in
            Task { @MainActor in self?.finished(utterance) }
        }
        delegate.onStart = { [weak self] in
            let now = Date()
            Task { @MainActor in self?.lastSoundAt = now }
        }
    }

    /// `echoCancel`: play through an engine with the iPhone's echo cancellation, so the call can listen while Candy talks.
    /// `systemCall`: the call is a CallKit call, which has already switched the audio on.
    func begin(voice: CallVoice, sarvamKey: String, echoCancel: Bool = false, systemCall: Bool = false) {
        self.systemCall = systemCall
        let session = AVAudioSession.sharedInstance()
        if !systemCall {
            try? session.setCategory(.playAndRecord, mode: .voiceChat, options: [.allowBluetooth, .defaultToSpeaker])
            try? session.setActive(true)
        }
        observer = NotificationCenter.default.addObserver(
            forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main
        ) { [weak self] note in
            let raw = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt
            let reason = raw.flatMap { AVAudioSession.RouteChangeReason(rawValue: $0) }
            let moved: Bool = reason.map { [.newDeviceAvailable, .oldDeviceUnavailable, .override].contains($0) } ?? false
            Task { @MainActor in
                self?.refreshRoute()
                if moved { self?.onRouteChange?() }
            }
        }
        refreshRoute()
        UIApplication.shared.isIdleTimerDisabled = true

        appleLanguage = voice == .sarvamHindi ? "hi-IN" : "en-IN"
        player = PCMPlayer(voiceProcessing: echoCancel)
        player.onConfigurationChange = { [weak self] in
            Task { @MainActor in self?.onRouteChange?() }
        }
        player.start()
        if voice.sarvam {
            // Open the voice connection now, so the first line doesn't wait for it.
            // Without a personal key this goes through Candy's free relay.
            let speaker = SarvamSpeaker(apiKey: sarvamKey, voice: voice, player: player)
            speaker.connect()
            sarvam = speaker
        }
    }

    func end() {
        stopSpeaking()
        sarvam?.close()
        sarvam = nil
        player.shutdown()
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
        // Back to dictation settings (a system call's audio is switched off by iOS itself).
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker, .allowBluetooth])
        if !systemCall { try? session.setActive(false, options: .notifyOthersOnDeactivation) }
        systemCall = false
        UIApplication.shared.isIdleTimerDisabled = false
    }

    /// Switch between the Bluetooth device and the phone.
    func toggleRoute() {
        let session = AVAudioSession.sharedInstance()
        let btInput = session.availableInputs?.first { [.bluetoothHFP, .bluetoothLE].contains($0.portType) }
        if bluetooth {
            try? session.setPreferredInput(session.availableInputs?.first { $0.portType == .builtInMic })
            try? session.overrideOutputAudioPort(.speaker)
        } else if let btInput {
            try? session.overrideOutputAudioPort(.none)
            try? session.setPreferredInput(btInput)
        } else {
            earpiece.toggle()
            try? session.setCategory(.playAndRecord, mode: .voiceChat,
                                     options: earpiece ? [.allowBluetooth] : [.allowBluetooth, .defaultToSpeaker])
        }
        refreshRoute()
    }

    private func refreshRoute() {
        guard let output = AVAudioSession.sharedInstance().currentRoute.outputs.first else {
            routeLabel = ""; bluetooth = false; return
        }
        bluetooth = [.bluetoothHFP, .bluetoothA2DP, .bluetoothLE].contains(output.portType)
        switch output.portType {
        case .builtInSpeaker: routeLabel = "Phone speaker"
        case .builtInReceiver: routeLabel = "Phone earpiece"
        default: routeLabel = output.portName
        }
    }

    /// Waits (up to `timeout`) for the call's sound to move to a connected Bluetooth device.
    /// Returns at once when none is connected.
    func waitForBluetooth(timeout: TimeInterval) async {
        let session = AVAudioSession.sharedInstance()
        let available = session.availableInputs?.contains { [.bluetoothHFP, .bluetoothLE].contains($0.portType) } ?? false
        guard available else { return }
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            refreshRoute()
            if bluetooth { break }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        // The engine restarts when the route changes; make sure it's running again.
        player.start()
    }

    /// A short tone that says "your turn".
    func chime() async {
        player.start()
        player.enqueue(samples: AudioChunk.listeningTone(), sampleRate: SarvamTTS.sampleRate)
        await player.waitUntilIdle(timeout: 0.6)
    }

    func speak(_ text: String) async {
        stopSpeaking()
        lastSoundAt = nil
        player.start()
        if let sarvam {
            do {
                try await sarvam.speak(text)
                lastSoundAt = sarvam.lastFirstAudio
                sarvamFailures = 0
                issue = nil
                return
            } catch is CancellationError {
                return
            } catch {
                sarvamFailed(error)
                if Task.isCancelled { return }
            }
        }
        await speakWithApple(text)
    }

    /// Speaks a line that the agent is still writing: Sarvam starts on the first words.
    /// `next` gives the text so far and whether it's complete. Returns the whole line.
    func speakGrowing(_ next: @escaping @MainActor () -> (text: String, done: Bool)) async -> String {
        stopSpeaking()
        lastSoundAt = nil
        player.start()
        if let sarvam {
            do {
                let text = try await sarvam.speakGrowing { await next() }
                lastSoundAt = sarvam.lastFirstAudio
                sarvamFailures = 0
                issue = nil
                return text
            } catch is CancellationError {
                return next().text
            } catch {
                sarvamFailed(error)
                if Task.isCancelled { return next().text }
            }
        }
        // Apple's voice needs the whole line.
        var line = next()
        while !line.done && !Task.isCancelled {
            try? await Task.sleep(nanoseconds: 50_000_000)
            line = next()
        }
        await speakWithApple(line.text)
        return line.text
    }

    private func sarvamFailed(_ error: Error) {
        sarvamFailures += 1
        issue = Errors.friendly(error) + " Using Apple's voice."
        // Two failures in a row: stay with Apple's voice for the rest of the call.
        if sarvamFailures >= 2 {
            sarvam?.close()
            sarvam = nil
        }
    }

    private func speakWithApple(_ text: String) async {
        let utterance = AVSpeechUtterance(string: text)
        // Hindi in Devanagari needs a Hindi voice, whatever the call voice was.
        let devanagari = text.unicodeScalars.contains { (0x900...0x97F).contains($0.value) }
        let language = devanagari ? "hi-IN" : appleLanguage
        utterance.voice = AVSpeechSynthesisVoice(language: language) ?? AVSpeechSynthesisVoice(language: "en-US")
        utterance.rate = AVSpeechUtteranceDefaultSpeechRate
        current = utterance
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            continuation = cont
            synth.speak(utterance)
        }
    }

    func stopSpeaking() {
        sarvam?.stop()
        if synth.isSpeaking { synth.stopSpeaking(at: .immediate) }
        current = nil
        continuation?.resume()
        continuation = nil
    }

    private func finished(_ utterance: AVSpeechUtterance) {
        guard utterance === current else { return }
        current = nil
        continuation?.resume()
        continuation = nil
    }
}

private final class SpeechDelegate: NSObject, AVSpeechSynthesizerDelegate, @unchecked Sendable {
    var onDone: ((AVSpeechUtterance) -> Void)?
    var onStart: (() -> Void)?

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didStart utterance: AVSpeechUtterance) {
        onStart?()
    }

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        onDone?(utterance)
    }

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        onDone?(utterance)
    }
}

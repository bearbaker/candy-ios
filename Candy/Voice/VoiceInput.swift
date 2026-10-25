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

    @ObservationIgnored private let defaults = UserDefaults.standard
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var engine: SpeechEngine?
    @ObservationIgnored private var stopRequested = false
    @ObservationIgnored private var discard = false
    @ObservationIgnored private var sequence = 0

    init() {
        mode = VoiceMode(rawValue: UserDefaults.standard.string(forKey: "voice_mode") ?? "") ?? .appleEnglishIndia
        sarvamKey = Keychain.read("sarvam_key") ?? ""
        sarvamScript = UserDefaults.standard.string(forKey: "sarvam_script") ?? SarvamTranscript.scriptMixed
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

    func start(owner: String) {
        guard task == nil, results[owner] == nil else { return }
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
        if mode.sarvam { return SarvamEngine(apiKey: sarvamKey, script: sarvamScript) }
        return AppleSpeechEngine(locale: mode.locale, onDeviceOnly: mode.onDeviceOnly)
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
                try await Task.sleep(nanoseconds: 100_000_000)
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
@MainActor
@Observable
final class CallAudio {
    private(set) var routeLabel = ""
    private(set) var bluetooth = false

    @ObservationIgnored private let synth = AVSpeechSynthesizer()
    @ObservationIgnored private let delegate = SpeechDelegate()
    @ObservationIgnored private var current: AVSpeechUtterance?
    @ObservationIgnored private var continuation: CheckedContinuation<Void, Never>?
    @ObservationIgnored private var observer: NSObjectProtocol?
    @ObservationIgnored private var earpiece = false

    init() {
        synth.delegate = delegate
        delegate.onDone = { [weak self] utterance in
            Task { @MainActor in self?.finished(utterance) }
        }
    }

    func begin() {
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playAndRecord, mode: .voiceChat, options: [.allowBluetooth, .defaultToSpeaker])
        try? session.setActive(true)
        observer = NotificationCenter.default.addObserver(
            forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.refreshRoute() }
        }
        refreshRoute()
        UIApplication.shared.isIdleTimerDisabled = true
    }

    func end() {
        stopSpeaking()
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker, .allowBluetooth])
        try? session.setActive(false, options: .notifyOthersOnDeactivation)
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

    func speak(_ text: String) async {
        stopSpeaking()
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = AVSpeechSynthesisVoice(language: "en-IN") ?? AVSpeechSynthesisVoice(language: "en-US")
        utterance.rate = AVSpeechUtteranceDefaultSpeechRate
        current = utterance
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            continuation = cont
            synth.speak(utterance)
        }
    }

    func stopSpeaking() {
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

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        onDone?(utterance)
    }

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        onDone?(utterance)
    }
}

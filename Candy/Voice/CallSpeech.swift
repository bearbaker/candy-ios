import AVFoundation
import Foundation

/// Plays mono audio as it arrives: Sarvam's streamed speech and the "your turn" tone.
/// Thread-safe; buffers can be queued from network callbacks.
final class PCMPlayer: @unchecked Sendable {
    /// Also the call's microphone when voice processing is on (see `MicTap`).
    let engine = AVAudioEngine()
    private let node = AVAudioPlayerNode()
    let format: AVAudioFormat
    private let lock = NSLock()
    private var processing = false
    private var changeObserver: NSObjectProtocol?
    /// The audio route changed (say, to a Bluetooth watch) and the engine was restarted for it.
    /// Runs on a background thread.
    var onConfigurationChange: (@Sendable () -> Void)?
    private var pending = 0
    private var generation = 0
    private var carry: UInt8?
    private var converters: [String: AVAudioConverter] = [:]

    /// `voiceProcessing`: the iPhone's echo cancellation, so the mic on this engine doesn't hear Candy's voice.
    init(sampleRate: Int = SarvamTTS.sampleRate, voiceProcessing: Bool = false) {
        format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: Double(sampleRate), channels: 1, interleaved: false)!
        if voiceProcessing {
            processing = (try? engine.inputNode.setVoiceProcessingEnabled(true)) != nil
        }
        engine.attach(node)
        engine.connect(node, to: engine.mainMixerNode, format: format)
        // A new route (watch, headset, speaker) stops the engine and changes its formats.
        changeObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil
        ) { [weak self] _ in
            self?.restartAfterChange()
        }
    }

    deinit {
        if let changeObserver { NotificationCenter.default.removeObserver(changeObserver) }
    }

    /// After a route change: drop what was queued (it won't play), remove the mic tap (its format is stale;
    /// the call starts a new take), and start again on the new route.
    private func restartAfterChange() {
        lock.withLock {
            generation += 1
            pending = 0
            carry = nil
        }
        node.stop()
        if voiceProcessing { engine.inputNode.removeTap(onBus: 0) }
        // The new device (a watch's calling profile) has its own format: connect everything again for it.
        lock.withLock {
            engine.stop()
            engine.disconnectNodeOutput(node)
            engine.connect(node, to: engine.mainMixerNode, format: format)
            engine.disconnectNodeOutput(engine.mainMixerNode)
            engine.connect(engine.mainMixerNode, to: engine.outputNode, format: nil)
        }
        start()
        onConfigurationChange?()
    }

    /// Starts the engine (again, after a route change stopped it).
    func start() {
        lock.withLock {
            if !engine.isRunning {
                engine.prepare()
                do {
                    try engine.start()
                } catch where processing {
                    // No mic right now: play without echo cancellation.
                    try? engine.inputNode.setVoiceProcessingEnabled(false)
                    processing = false
                    engine.prepare()
                    try? engine.start()
                } catch {}
            }
            if engine.isRunning && !node.isPlaying { node.play() }
        }
    }

    /// The engine is running, so queued audio is actually playing.
    var isRunning: Bool { lock.withLock { engine.isRunning } }

    /// Echo cancellation is on, so the call can listen while Candy talks.
    var voiceProcessing: Bool { lock.withLock { processing } }

    /// Nothing is left to play.
    var isIdle: Bool { lock.withLock { pending == 0 || !engine.isRunning } }

    /// 16-bit little-endian PCM, possibly split mid-sample across chunks.
    func enqueue(pcm16 data: Data, sampleRate: Int) {
        var bytes = data
        lock.withLock {
            if let carry { bytes = Data([carry]) + bytes; self.carry = nil }
            if bytes.count % 2 == 1 { carry = bytes.last; bytes = bytes.dropLast() }
        }
        enqueue(samples: AudioChunk.floats(pcm16: bytes), sampleRate: sampleRate)
    }

    func enqueue(samples: [Float], sampleRate: Int) {
        guard !samples.isEmpty else { return }
        let input = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: Double(sampleRate), channels: 1, interleaved: false)!
        guard let buffer = AVAudioPCMBuffer(pcmFormat: input, frameCapacity: AVAudioFrameCount(samples.count)),
              let channel = buffer.floatChannelData?[0] else { return }
        buffer.frameLength = AVAudioFrameCount(samples.count)
        samples.withUnsafeBufferPointer { source in
            for i in 0..<samples.count { channel[i] = source[i] }
        }
        schedule(buffer)
    }

    /// Compressed audio (the MP3 fallback): decoded through a temporary file.
    func enqueue(encoded data: Data, fileExtension: String) {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("candy-say-\(UUID().uuidString).\(fileExtension)")
        defer { try? FileManager.default.removeItem(at: url) }
        guard (try? data.write(to: url)) != nil,
              let file = try? AVAudioFile(forReading: url),
              let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)),
              (try? file.read(into: buffer)) != nil else { return }
        schedule(buffer)
    }

    /// Drops everything queued or playing.
    func stop() {
        lock.withLock {
            generation += 1
            pending = 0
            carry = nil
        }
        node.stop()
    }

    func shutdown() {
        stop()
        engine.stop()
    }

    func waitUntilIdle(timeout: TimeInterval) async {
        let deadline = Date().addingTimeInterval(timeout)
        while !isIdle && Date() < deadline {
            try? await Task.sleep(nanoseconds: 30_000_000)
        }
    }

    private func schedule(_ buffer: AVAudioPCMBuffer) {
        guard let ready = convert(buffer), ready.frameLength > 0 else { return }
        start()
        let current: Int = lock.withLock { pending += 1; return generation }
        node.scheduleBuffer(ready, completionCallbackType: .dataPlayedBack) { [weak self] _ in
            guard let self else { return }
            self.lock.withLock { if self.generation == current && self.pending > 0 { self.pending -= 1 } }
        }
    }

    private func convert(_ buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        let source = buffer.format
        if source.sampleRate == format.sampleRate && source.channelCount == 1 && source.commonFormat == .pcmFormatFloat32
            && !source.isInterleaved {
            return buffer
        }
        let key = "\(source.sampleRate)-\(source.channelCount)-\(source.commonFormat.rawValue)-\(source.isInterleaved)"
        let converter: AVAudioConverter? = lock.withLock {
            if let existing = converters[key] { return existing }
            let made = AVAudioConverter(from: source, to: format)
            converters[key] = made
            return made
        }
        guard let converter else { return nil }
        let ratio = format.sampleRate / source.sampleRate
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio + 64)
        guard let out = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else { return nil }
        var supplied = false
        var error: NSError?
        _ = converter.convert(to: out, error: &error) { _, status in
            if supplied { status.pointee = .noDataNow; return nil }
            supplied = true
            status.pointee = .haveData
            return buffer
        }
        return error == nil ? out : nil
    }
}

/// Reads lines aloud with Sarvam Bulbul v4 Flash over one WebSocket kept open for the whole call,
/// so a line starts playing as soon as its first audio arrives. Without a personal key it goes
/// through Candy's free relay.
final class SarvamSpeaker: @unchecked Sendable {
    private let apiKey: String
    private let voice: CallVoice
    private let player: PCMPlayer
    private let lock = NSLock()
    private var socket: URLSessionWebSocketTask?
    private var codec = SarvamTTS.preferredCodec
    private var keepAlive: Task<Void, Never>?
    private var closed = false
    /// The signed relay request, when there's no personal key.
    private var relayRequest: URLRequest?
    private var relayed: Bool { apiKey.isEmpty }

    // The line being spoken.
    private var line = 0
    private var speaking = false
    private var gotAudio = false
    private var lastAudio = Date.distantPast
    private var firstAudio: Date?
    private var finished = false
    private var failure: String?
    private var serverRejected = false
    private var streamRate = SarvamTTS.sampleRate

    init(apiKey: String, voice: CallVoice, player: PCMPlayer) {
        self.apiKey = apiKey.trimmed()
        self.voice = voice
        self.player = player
    }

    /// Opens the socket ahead of time and keeps it alive with pings (Sarvam closes idle sockets after a minute).
    func connect() {
        lock.withLock { closed = false }
        Task { [weak self] in
            guard let self else { return }
            try? await self.prepare()
            self.lock.withLock { if self.socket == nil && !self.closed { self.openLocked() } }
        }
        guard keepAlive == nil else { return }
        keepAlive = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 20_000_000_000)
                guard let self, !Task.isCancelled else { return }
                let socket = self.lock.withLock { self.speaking ? nil : self.socket }
                socket?.send(.string(SarvamTTS.ping)) { _ in }
            }
        }
    }

    func close() {
        keepAlive?.cancel()
        keepAlive = nil
        lock.withLock {
            closed = true
            line += 1
            socket?.cancel(with: .normalClosure, reason: nil)
            socket = nil
        }
        player.stop()
    }

    /// Stops the current line now. Sarvam has no cancel message, so the socket is replaced
    /// (which drops the rest of the line) and a fresh one opens for the next line.
    func stop() {
        player.stop()
        lock.withLock {
            line += 1
            guard speaking else { return }
            speaking = false
            socket?.cancel(with: .normalClosure, reason: nil)
            socket = nil
            if !closed { openLocked() }
        }
    }

    /// When the latest line's first sound arrived.
    var lastFirstAudio: Date? { lock.withLock { firstAudio } }

    /// Speaks one line and returns when it has finished playing (or was stopped).
    /// Throws when Sarvam produced no audio, so the caller can fall back to another voice.
    func speak(_ text: String) async throws {
        do {
            try await attempt { send, _ in send(text) }
        } catch is SarvamRejected where useFallbackCodec() {
            try await attempt { send, _ in send(text) }
        }
    }

    /// Speaks a line that is still being written, sending it to Sarvam a few words at a time so the
    /// voice starts before the line is finished. `next` gives the text so far and whether it's complete.
    /// Returns the whole line.
    func speakGrowing(_ next: @escaping () async -> (text: String, done: Bool)) async throws -> String {
        var full = ""
        do {
            try await attempt { send, current in
                var sent = 0
                let deadline = Date().addingTimeInterval(30)
                while current() {
                    let line = await next()
                    full = line.text
                    let stable = CallScript.stablePart(line.text, done: line.done)
                    if stable.count > sent {
                        send(String(stable.dropFirst(sent)))
                        sent = stable.count
                    }
                    if line.done || Date() > deadline { return }
                    try await Task.sleep(nanoseconds: 40_000_000)
                }
            }
        } catch is SarvamRejected where useFallbackCodec() {
            var line = await next()
            while !line.done {
                try await Task.sleep(nanoseconds: 50_000_000)
                line = await next()
            }
            let text = line.text
            full = text
            try await attempt { send, _ in send(text) }
        }
        return full
    }

    /// Uncompressed output may not be offered on every plan: switch to MP3 once. False if already switched.
    private func useFallbackCodec() -> Bool {
        lock.withLock {
            guard codec != SarvamTTS.fallbackCodec else { return false }
            codec = SarvamTTS.fallbackCodec
            socket?.cancel(with: .normalClosure, reason: nil)
            socket = nil
            return true
        }
    }

    private struct SarvamRejected: Error { let message: String }

    /// Gets a relay pass when needed (a no-op with a personal key).
    private func prepare() async throws {
        guard relayed, lock.withLock({ relayRequest == nil }) else { return }
        let request = try await CandyVoiceSession.shared.request(CandyVoiceAPI.ttsURL)
        lock.withLock { relayRequest = request }
    }

    /// One line: `feed` sends its text (all at once, or piece by piece while `current()` holds),
    /// then Sarvam is told to finish and this waits until the audio has played.
    private func attempt(_ feed: (_ send: (String) -> Void, _ current: () -> Bool) async throws -> Void) async throws {
        try await prepare()
        let (myLine, task): (Int, URLSessionWebSocketTask?) = lock.withLock {
            if socket == nil && !closed { openLocked() }
            line += 1
            speaking = true
            gotAudio = false
            finished = false
            failure = nil
            serverRejected = false
            streamRate = SarvamTTS.sampleRate
            lastAudio = Date()
            firstAudio = nil
            return (line, socket)
        }
        guard let task else { throw CancellationError() }
        defer { lock.withLock { if line == myLine { speaking = false } } }
        player.start()
        try await feed(
            { piece in task.send(.string(SarvamTTS.text(piece))) { _ in } },
            { self.lock.withLock { self.line == myLine } }
        )
        guard lock.withLock({ line == myLine }) else { return } // stopped while the text was arriving
        task.send(.string(SarvamTTS.flush)) { _ in }
        // Count the quiet gap from here: the last words were only just sent.
        lock.withLock { lastAudio = Date() }

        let started = Date()
        while true {
            try await Task.sleep(nanoseconds: 40_000_000)
            let state = lock.withLock { (line, gotAudio, finished, failure, serverRejected, lastAudio) }
            if state.0 != myLine { return } // stopped
            if let failure = state.3 {
                if !state.1 {
                    if state.4 { throw SarvamRejected(message: failure) }
                    throw CandyError(failure)
                }
                await player.waitUntilIdle(timeout: 10)
                return
            }
            // Sound arrived but the audio engine isn't running (it stopped on a device change and
            // couldn't start again): the line isn't being heard, so let the caller use another voice.
            if state.1 && !player.isRunning {
                player.start()
                if !player.isRunning { throw CandyError("Candy's voice couldn't play on this audio device.") }
            }
            if !state.1 {
                // The line ended without any sound: let the caller say it with another voice.
                // (A little grace first: a late "final" from the previous line can arrive early on.)
                if state.2 && Date().timeIntervalSince(started) > 3 { throw CandyError("Sarvam sent no audio for that line.") }
                if Date().timeIntervalSince(started) > 8 { throw CandyError("Sarvam took too long to answer.") }
                continue
            }
            // Done once Sarvam says the line is complete (or goes quiet) and everything queued has played.
            let quiet = Date().timeIntervalSince(state.5) > 1.5
            if (state.2 || quiet) && player.isIdle { return }
            if Date().timeIntervalSince(started) > 90 { return }
        }
    }

    // MARK: Socket

    private func openLocked() {
        var request: URLRequest
        if relayed {
            guard let signed = relayRequest else { return }
            request = signed
        } else {
            request = URLRequest(url: SarvamTTS.url)
            request.setValue(apiKey, forHTTPHeaderField: "api-subscription-key")
        }
        let task = URLSession.shared.webSocketTask(with: request)
        socket = task
        task.resume()
        task.send(.string(SarvamTTS.config(voice, codec: codec))) { _ in }
        receive(task)
    }

    private func receive(_ task: URLSessionWebSocketTask) {
        task.receive { [weak self] result in
            guard let self else { return }
            switch result {
            case .failure:
                self.lock.withLock {
                    guard self.socket === task else { return }
                    self.socket = nil
                    let status = (task.response as? HTTPURLResponse)?.statusCode
                    if self.relayed && status == 401 {
                        // The pass expired: get a new one next time.
                        self.relayRequest = nil
                        Task { await CandyVoiceSession.shared.invalidate() }
                    }
                    if self.speaking && self.failure == nil {
                        self.failure = self.relayed
                            ? CandyVoiceAPI.friendlyError(status: status, closeCode: task.closeCode.rawValue)
                            : SarvamTTS.friendlyError(status: status)
                    }
                }
            case .success(let message):
                let text: String?
                switch message {
                case .string(let s): text = s
                case .data(let d): text = String(data: d, encoding: .utf8)
                @unknown default: text = nil
                }
                if let text { self.handle(SarvamTTS.parse(text), from: task) }
                if self.lock.withLock({ self.socket === task }) { self.receive(task) }
            }
        }
    }

    private func handle(_ message: SarvamTTS.Message, from task: URLSessionWebSocketTask) {
        switch message {
        case .audio(let data, let type):
            let rate: Int? = lock.withLock {
                guard socket === task, speaking else { return nil }
                return streamRate
            }
            guard var rate else { return }
            if let pcm = AudioChunk.pcm16(data, contentType: type) {
                if let headerRate = pcm.sampleRate, headerRate > 0 {
                    rate = headerRate
                    lock.withLock { streamRate = headerRate }
                }
                player.enqueue(pcm16: pcm.pcm, sampleRate: rate)
            } else {
                player.enqueue(encoded: data, fileExtension: type.lowercased().contains("aac") ? "aac" : "mp3")
            }
            lock.withLock {
                gotAudio = true
                lastAudio = Date()
                if firstAudio == nil { firstAudio = lastAudio }
            }
        case .final:
            lock.withLock { if socket === task && speaking { finished = true } }
        case .error(let text):
            lock.withLock {
                guard socket === task else { return }
                if speaking && failure == nil { failure = text; serverRejected = !gotAudio }
            }
        case .other:
            break
        }
    }
}

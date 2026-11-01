import Foundation
import Observation

@MainActor
@Observable
final class ChatModel {
    private(set) var session: Session?
    private(set) var messages: [ChatMessage] = []
    private(set) var permissions: [PermissionRequest] = []
    private(set) var loading = true
    private(set) var sending = false
    private(set) var working = false
    var error: String?
    var sendError: String?
    /// The PC can't be reached: the chat shows a "Lost connection" card and keeps retrying.
    private(set) var offline = false
    private(set) var draft: DraftValue
    private(set) var canUndoVoice = false
    private(set) var call: CandyCall?

    let sessionId: String
    let voiceOwner: String
    @ObservationIgnored let voice: VoiceInput
    @ObservationIgnored private let repository: ChatDataSource
    @ObservationIgnored private let saveDraft: (String) -> Void
    @ObservationIgnored private var tasks: [Task<Void, Never>] = []
    @ObservationIgnored private var refreshes: AsyncStream<Void>.Continuation?
    @ObservationIgnored private var draftSaveTask: Task<Void, Never>?
    @ObservationIgnored private var dictationAnchor: DraftValue?
    @ObservationIgnored private var undoDraft: DraftValue?
    @ObservationIgnored private var started = false
    @ObservationIgnored private var shotCache: [String: Data] = [:]
    @ObservationIgnored private var offlineRetry: Task<Void, Never>?

    init(repository: ChatDataSource, sessionId: String, voice: VoiceInput, voiceOwner: String,
         initialDraft: String, saveDraft: @escaping (String) -> Void) {
        self.repository = repository
        self.sessionId = sessionId
        self.voice = voice
        self.voiceOwner = voiceOwner
        self.saveDraft = saveDraft
        self.draft = DraftValue(initialDraft)
    }

    deinit {
        tasks.forEach { $0.cancel() }
        offlineRetry?.cancel()
    }

    // MARK: Lifecycle

    func start() {
        guard !started else { return }
        started = true
        let (stream, continuation) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        refreshes = continuation
        tasks.append(Task { [weak self] in await self?.load(silent: false) })
        // Throttle, not debounce: continuous tokens must never postpone a refresh forever.
        tasks.append(Task { [weak self] in
            for await _ in stream {
                try? await Task.sleep(nanoseconds: 150_000_000)
                guard let self, !Task.isCancelled else { return }
                await self.load(silent: true)
            }
        })
        let events = repository.events()
        tasks.append(Task { [weak self] in
            for await event in events {
                guard let self else { return }
                if eventShouldRefresh(event) { self.refresh() }
            }
        })
        claimVoiceResult()
    }

    func stop() {
        tasks.forEach { $0.cancel() }
        tasks = []
        offlineRetry?.cancel()
        offlineRetry = nil
        refreshes?.finish()
        refreshes = nil
        started = false
        endCall()
        persistDraft()
        voice.stop(owner: voiceOwner)
    }

    func refresh() { refreshes?.yield() }

    // MARK: Draft and dictation

    /// What the composer shows: the draft, or the draft with live dictation inserted at the caret.
    var displayedDraft: DraftValue {
        let busy = voice.status.owner == voiceOwner && voice.status.busy
        guard busy, !voice.partial.isEmpty else { return draft }
        return Dictation.insert(voice.partial, into: dictationAnchor ?? draft)
    }

    func editDraft(_ value: DraftValue) {
        if value.text != draft.text {
            undoDraft = nil
            canUndoVoice = false
        }
        draft = value
        draftSaveTask?.cancel()
        draftSaveTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 300_000_000)
            guard let self, !Task.isCancelled else { return }
            self.saveDraft(self.draft.text)
        }
    }

    func startVoice() {
        guard !sending, !voice.status.busy else { return }
        dictationAnchor = draft
        persistDraft()
        voice.start(owner: voiceOwner)
    }

    /// Moves a finished dictation into the draft (at the caret it had when dictation began).
    func claimVoiceResult() {
        guard let result = voice.results[voiceOwner] else { return }
        let before = dictationAnchor ?? draft
        draft = Dictation.insert(result.text, into: before)
        undoDraft = before
        canUndoVoice = true
        dictationAnchor = nil
        persistDraft()
        voice.acknowledge(owner: voiceOwner, id: result.id)
    }

    func undoVoice() {
        if let undoDraft { draft = undoDraft }
        undoDraft = nil
        canUndoVoice = false
        persistDraft()
    }

    private func persistDraft() {
        draftSaveTask?.cancel()
        saveDraft(draft.text)
    }

    // MARK: Sending

    func send() {
        let original = draft.text
        let prompt = original.trimmed()
        guard !prompt.isEmpty, !sending, !voice.status.busy else { return }
        sending = true; working = true; sendError = nil
        persistDraft()
        Task {
            defer { sending = false }
            do {
                try await repository.sendPrompt(sessionId, text: prompt)
                // The draft is removed only after the server accepts it.
                if draft.text == original {
                    draft = DraftValue()
                    undoDraft = nil
                    canUndoVoice = false
                    persistDraft()
                }
                refresh()
            } catch {
                working = false
                if Errors.isOffline(error) {
                    goOffline()
                } else {
                    sendError = "\(Errors.friendly(error)) Your draft is saved."
                }
            }
        }
    }

    /// Asks the agent to capture a screenshot. Leaves the draft alone.
    func requestScreenshot(_ kind: ShotKind) {
        guard !sending else { return }
        sending = true; working = true; sendError = nil
        Task {
            defer { sending = false }
            do {
                try await repository.sendPrompt(sessionId, text: Screenshots.prompt(kind, path: Screenshots.newPath(kind)))
                refresh()
            } catch {
                sendError = "Couldn't ask for a screenshot. \(Errors.friendly(error))"
                working = false
            }
        }
    }

    /// Bytes of a screenshot the agent saved in this session's project. Cached once loaded.
    func screenshot(_ path: String) async throws -> Data {
        if let cached = shotCache[path] { return cached }
        let data = try await repository.readFile(directory: session?.directory, path: path)
        shotCache[path] = data
        return data
    }

    func interrupt() {
        Task {
            do { try await repository.interrupt(sessionId); refresh() }
            catch { self.error = Errors.friendly(error) }
        }
    }

    func replyPermission(_ requestId: String, _ decision: String) {
        Task {
            do {
                try await repository.replyPermission(sessionId: sessionId, requestId: requestId, decision: decision)
                permissions.removeAll { $0.id == requestId }
                refresh()
            } catch {
                self.error = Errors.friendly(error)
            }
        }
    }

    // MARK: Call Candy

    func startCall() {
        guard call == nil, !sending else { return }
        let newCall = CandyCall(voice: voice, owner: voiceOwner + "#call", chat: self)
        call = newCall
        newCall.start()
    }

    func endCall() {
        call?.end()
        call = nil
    }

    /// Sends one spoken turn; throws on failure so the call can say so.
    func sendCallTurn(_ text: String) async throws {
        sending = true; working = true; sendError = nil
        defer { sending = false }
        do {
            try await repository.sendPrompt(sessionId, text: text)
            refresh()
        } catch {
            working = false
            throw error
        }
    }

    // MARK: Loading

    private func load(silent: Bool) async {
        if !silent { loading = true }
        do {
            async let loadedSession = repository.session(sessionId)
            async let loadedMessages = repository.messages(sessionId)
            async let loadedPermissions = repository.permissions(sessionId)
            let (s, m, p) = try await (loadedSession, loadedMessages, loadedPermissions)
            session = s
            if m != messages { messages = m }
            if p != permissions { permissions = p }
            working = Self.isWorking(m) || sending
            loading = false
            error = nil
            backOnline()
        } catch is CancellationError {
            return
        } catch {
            loading = false
            if Errors.isOffline(error) {
                goOffline()
            } else {
                self.error = Errors.friendly(error)
            }
        }
    }

    private func goOffline() {
        error = nil
        offline = true
        // Keep trying every few seconds until the PC answers again.
        guard offlineRetry == nil else { return }
        offlineRetry = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 5_000_000_000)
                guard let self, !Task.isCancelled, self.offline else { return }
                self.refresh()
            }
        }
    }

    private func backOnline() {
        offline = false
        offlineRetry?.cancel()
        offlineRetry = nil
    }

    static func isWorking(_ messages: [ChatMessage]) -> Bool {
        guard let last = messages.last else { return false }
        if last.rawType == "idle" { return false }
        switch last.role {
        case .user: return true
        case .assistant: return !last.finished
        default: return false
        }
    }
}

// MARK: - Call Candy

enum CallPhase { case connecting, listening, thinking, speaking }

/// A hands-free conversation with the agent: listen until you pause, send what
/// you said, read the reply's first "SAY:" line as soon as it streams in, read the
/// closing "SAY:" line when the agent finishes, repeat.
/// Uses the normal dictation engine under its own voice owner, so the chat draft is never touched.
@MainActor
@Observable
final class CandyCall {
    private(set) var phase: CallPhase = .connecting
    private(set) var heard = ""
    private(set) var said = ""
    private(set) var note: String?
    let audio = CallAudio()

    @ObservationIgnored private let voice: VoiceInput
    @ObservationIgnored private let owner: String
    @ObservationIgnored private weak var chat: ChatModel?
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var doneTalking = false
    @ObservationIgnored private var chimeNext = false

    private static let speechLevel: Float = 0.45
    private static let pauseAfterSpeech: TimeInterval = 1.1
    private static let resultTimeout: TimeInterval = 20
    private static let noReply: TimeInterval = 45

    init(voice: VoiceInput, owner: String, chat: ChatModel) {
        self.voice = voice
        self.owner = owner
        self.chat = chat
    }

    func start() {
        guard task == nil else { return }
        task = Task { [weak self] in await self?.run() }
    }

    func end() {
        task?.cancel()
        task = nil
        voice.cancel(owner: owner)
        audio.end()
    }

    /// Tap on the orb: finish your turn while listening, or skip the reply while speaking.
    func tap() {
        switch phase {
        case .listening: doneTalking = true
        case .speaking: audio.stopSpeaking()
        default: break
        }
    }

    private func run() async {
        let speech = voice.callVoice.effective(hasKey: !voice.sarvamKey.isEmpty)
        audio.begin(voice: speech, sarvamKey: voice.sarvamKey)
        try? await Task.sleep(nanoseconds: 900_000_000) // let a Bluetooth link settle so the greeting isn't clipped
        await say("Hi, it's Candy. What should we build?")
        while !Task.isCancelled {
            guard let heard = await listen() else { continue }
            phase = .thinking
            self.heard = heard
            said = ""
            note = nil
            let before = Set(chat?.messages.filter { $0.role == .assistant }.map(\.id) ?? [])
            do {
                try await chat?.sendCallTurn(CallScript.prompt(heard, devanagari: speech.wantsDevanagari))
            } catch {
                if Task.isCancelled { return }
                await say("Sorry, I couldn't send that. Please try again.")
                continue
            }
            await followReply(before: before)
        }
    }

    private func say(_ text: String) async {
        guard !Task.isCancelled, !text.isEmpty else { return }
        phase = .speaking
        said = text
        await audio.speak(text)
        chimeNext = true
    }

    private func pause(_ seconds: Double) async -> Bool {
        do { try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000)); return true } catch { return false }
    }

    /// One turn of listening. Returns what was said, or nil to listen again.
    private func listen() async -> String? {
        if voice.status.busy && voice.status.owner != owner {
            note = "Finish dictating in the chat first."
            _ = await pause(1)
            return nil
        }
        doneTalking = false
        phase = .listening
        if chimeNext {
            chimeNext = false
            await audio.chime()
        }
        voice.start(owner: owner)
        var lastPartial = ""
        var heardSomething = false
        var lastActivity = Date()
        while true {
            guard await pause(0.1) else { voice.cancel(owner: owner); return nil }
            let status = voice.status
            if status.owner == owner && status.phase == .error {
                note = status.message ?? "The microphone stopped."
                voice.dismissError()
                _ = await pause(1)
                return nil
            }
            if voice.results[owner] != nil || (status.owner != owner && !status.busy) { break }
            let partial = voice.partial
            if !partial.isEmpty && partial != lastPartial {
                lastPartial = partial
                heardSomething = true
                lastActivity = Date()
            }
            // Engines without live text still show a level meter.
            if voice.level > Self.speechLevel {
                heardSomething = true
                lastActivity = Date()
            }
            if (heardSomething && Date().timeIntervalSince(lastActivity) > Self.pauseAfterSpeech) || doneTalking { break }
        }
        voice.stop(owner: owner)
        let deadline = Date().addingTimeInterval(Self.resultTimeout)
        while voice.results[owner] == nil {
            if Task.isCancelled || Date() > deadline { voice.cancel(owner: owner); return nil }
            let status = voice.status
            if status.owner == owner && status.phase == .error {
                note = status.message
                voice.dismissError()
                return nil
            }
            if !status.busy { return nil }
            _ = await pause(0.1)
        }
        guard let result = voice.results[owner] else { return nil }
        voice.acknowledge(owner: owner, id: result.id)
        return result.text.trimmed().nonBlank
    }

    /// Reads the reply's opening SAY line as soon as it is complete, while the agent keeps working,
    /// then the closing line once the agent finishes.
    private func followReply(before: Set<String>) async {
        let started = Date()
        var opened: String?
        var warnedPermission = false
        chimeNext = true
        while !Task.isCancelled {
            guard let chat else { await say("The chat closed."); return }
            let replies = chat.messages.filter { $0.role == .assistant && !before.contains($0.id) }
            let text = replies.map(\.text).joined(separator: "\n\n")
            if opened == nil {
                // A started tool or a finished reply means the opening text is complete.
                let moved = replies.contains { !$0.tools.isEmpty || $0.finished }
                if let line = CallScript.openingLine(text, complete: moved) {
                    opened = line
                    await say(line)
                    if !Task.isCancelled { phase = .thinking }
                    continue
                }
            }
            if !chat.permissions.isEmpty {
                if !warnedPermission {
                    warnedPermission = true
                    await say("I need your permission on the screen before I can continue.")
                    if !Task.isCancelled { phase = .thinking }
                }
            } else if !chat.working {
                // The server may not have started the turn yet, so an idle chat with no new reply isn't the end.
                if let last = replies.last, last.finished {
                    if let error = last.error {
                        await say("Something went wrong. " + CallScript.spoken(error))
                    } else if let line = CallScript.closingLine(text, opened: opened) {
                        await say(line)
                    }
                    return
                }
                if replies.isEmpty && Date().timeIntervalSince(started) > Self.noReply {
                    await say("I didn't get a reply. Please check the chat.")
                    return
                }
            }
            _ = await pause(0.25)
        }
    }
}

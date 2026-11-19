import Foundation
import Observation

/// A screenshot Candy took on the PC itself (not through the agent), shown in the chat timeline.
struct LocalShot: Identifiable, Equatable {
    enum State: Equatable {
        case capturing
        case ready(path: String, note: String?)
        case failed(String)
    }

    let id: String
    let kind: ShotKind
    let created: Millis
    var state: State
}

@MainActor
@Observable
final class ChatModel {
    private(set) var session: Session?
    private(set) var messages: [ChatMessage] = []
    private(set) var permissions: [PermissionRequest] = []
    /// Questions the agent asked (OpenCode's question tool), oldest first.
    private(set) var questions: [AgentQuestion] = []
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
    /// Screenshots taken directly in this chat, newest last.
    private(set) var localShots: [LocalShot] = []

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

    /// Screenshot button: captured directly on the PC, with the agent as the fallback.
    func requestScreenshot(_ kind: ShotKind) {
        Task { await takeScreenshot(kind) }
    }

    /// Runs a ready-made capture command on the PC (no model, about a second for the screen),
    /// and falls back to asking the agent when that isn't possible.
    /// Returns a short line Call Candy can say.
    @discardableResult
    func takeScreenshot(_ kind: ShotKind) async -> CallLine {
        let directory = session?.directory
        let os = DirectShot.detect(directory: directory)
        let path = DirectShot.newPath(kind, os: os)
        let urlKey = "app_url:" + (directory ?? "")
        let urls = DirectShot.candidateURLs(saved: UserDefaults.standard.string(forKey: urlKey))
        // Antivirus blocked the direct command before: go straight to the agent (retried after each update).
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? ""
        let blockedKey = "shot_blocked:\(kind.tag):\(build)"
        if UserDefaults.standard.bool(forKey: blockedKey) {
            askAgentForScreenshot(kind)
            return .shotAskedAgent
        }
        let now = nowMillis()
        let id = "shot-\(now)-\(kind.tag)"
        localShots.append(LocalShot(id: id, kind: kind, created: now, state: .capturing))

        do {
            let output = try await repository.runShell(
                directory: directory,
                command: DirectShot.command(kind, os: os, path: path, urls: urls),
                timeoutMs: DirectShot.timeoutMs(kind)
            )
            switch DirectShot.parse(output) {
            case .ok(let url):
                if let url { UserDefaults.standard.set(url, forKey: urlKey) }
                setShot(id, .ready(path: path, note: nil))
                return .shotReady
            case .black:
                setShot(id, .ready(path: path, note: CallLine.shotBlack.text(hindi: false)))
                return .shotBlack
            case .noApp:
                dropShot(id)
                askAgentForScreenshot(kind)
                return .shotAppNotRunning
            case .noBrowser:
                dropShot(id)
                askAgentForScreenshot(kind)
                return .shotAskedAgent
            case .blocked:
                UserDefaults.standard.set(true, forKey: blockedKey)
                dropShot(id)
                askAgentForScreenshot(kind)
                return .shotBlocked
            case .failed(let message):
                setShot(id, .failed(message))
                return .shotFailed(message)
            }
        } catch {
            if Errors.isOffline(error) {
                setShot(id, .failed("Can't reach your PC."))
                return .pcUnreachable
            }
            if let candy = error as? CandyError {
                setShot(id, .failed(candy.message))
                return .shotFailed(candy.message)
            }
            // Older OpenCode without the shell API, or the command was refused: the agent does it the slow way.
            dropShot(id)
            askAgentForScreenshot(kind)
            return .shotAskedAgent
        }
    }

    func retryShot(_ shot: LocalShot) {
        dropShot(shot.id)
        requestScreenshot(shot.kind)
    }

    func askAgentInstead(_ shot: LocalShot) {
        dropShot(shot.id)
        askAgentForScreenshot(shot.kind)
    }

    private func setShot(_ id: String, _ state: LocalShot.State) {
        if let index = localShots.firstIndex(where: { $0.id == id }) { localShots[index].state = state }
    }

    private func dropShot(_ id: String) {
        localShots.removeAll { $0.id == id }
    }

    /// Asks the agent to capture a screenshot (the slow fallback). Leaves the draft alone.
    func askAgentForScreenshot(_ kind: ShotKind) {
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

    /// Sends answers to a question. Returns false (and shows the error) when that failed.
    @discardableResult
    func answerQuestion(_ id: String, _ answers: [String: QuestionValue]) async -> Bool {
        do {
            try await repository.replyQuestion(sessionId: sessionId, questionId: id, answers: answers)
            questions.removeAll { $0.id == id }
            refresh()
            return true
        } catch {
            self.error = Errors.friendly(error)
            refresh()
            return false
        }
    }

    /// Leaves a question unanswered.
    func dismissQuestion(_ id: String) async {
        do {
            try await repository.dismissQuestion(sessionId: sessionId, questionId: id)
            questions.removeAll { $0.id == id }
            refresh()
        } catch {
            self.error = Errors.friendly(error)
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
            async let loadedQuestions = pendingQuestions()
            let (s, m, p) = try await (loadedSession, loadedMessages, loadedPermissions)
            let q = await loadedQuestions
            session = s
            if m != messages { messages = m }
            if p != permissions { permissions = p }
            if q != questions { questions = q }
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

    /// Questions never block the chat from loading: an older server simply has none,
    /// and a failed check keeps what was there.
    private func pendingQuestions() async -> [AgentQuestion] {
        (try? await repository.questions(sessionId)) ?? questions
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

/// A hands-free conversation with the agent: listen until you pause, send what you said,
/// read the reply's first "SAY:" line as soon as it streams in, read the closing "SAY:" line
/// when the agent finishes, repeat. Short phrases like "stop", "screenshot" or "yes" are
/// voice commands that Candy handles itself, also while the agent is working.
/// Uses the normal dictation engine under its own voice owner, so the chat draft is never touched.
@MainActor
@Observable
final class CandyCall {
    private(set) var phase: CallPhase = .connecting
    private(set) var heard = ""
    private(set) var said = ""
    private(set) var note: String?
    /// The agent is working and Candy is listening for commands ("stop", "what are you doing").
    private(set) var listeningForCommands = false
    let audio = CallAudio()

    @ObservationIgnored private let voice: VoiceInput
    @ObservationIgnored private let owner: String
    @ObservationIgnored private weak var chat: ChatModel?
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var doneTalking = false
    @ObservationIgnored private var chimeNext = false
    @ObservationIgnored private var speech: CallVoice = .apple
    /// Candy's own lines in Hindi (Hindi and Hinglish voices).
    @ObservationIgnored private var hindi = false
    @ObservationIgnored private var lastSpoken = ""
    /// Something you said while the agent was working; sent as soon as it finishes.
    @ObservationIgnored private var queued: String?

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
        // Sarvam voices work without a personal key through Candy's free relay (Apple's voice is the fallback).
        speech = voice.callVoice.effective(hasKey: true)
        hindi = speech.speaksHindi
        audio.begin(voice: speech, sarvamKey: voice.sarvamKey)
        try? await Task.sleep(nanoseconds: 900_000_000) // let a Bluetooth link settle so the greeting isn't clipped
        await say(.greeting)
        while !Task.isCancelled {
            if let next = queued {
                queued = nil
                await sendTurn(next)
                continue
            }
            guard let text = await listen() else { continue }
            heard = text
            note = nil
            let command = VoiceCommand.parse(text, permissionPending: !(chat?.permissions.isEmpty ?? true))
            if command == nil, let form = chat?.questions.first {
                // A question is still open: what you said is the answer.
                if await askQuestion(form, firstAnswer: text) == .ended { return }
                continue
            }
            if let command {
                if await perform(command, duringWork: false) { return }
                continue
            }
            await sendTurn(text)
        }
    }

    private func sendTurn(_ text: String) async {
        phase = .thinking
        heard = text
        said = ""
        note = nil
        let before = Set(chat?.messages.filter { $0.role == .assistant }.map(\.id) ?? [])
        do {
            try await chat?.sendCallTurn(CallScript.prompt(text, language: speech.sayLanguage))
        } catch {
            if Task.isCancelled { return }
            await say(.sendFailed)
            return
        }
        await followReply(before: before)
    }

    private func say(_ text: String) async {
        guard !Task.isCancelled, !text.isEmpty else { return }
        phase = .speaking
        said = text
        lastSpoken = text
        await audio.speak(text)
        chimeNext = true
    }

    private func say(_ line: CallLine) async {
        await say(line.text(hindi: hindi))
    }

    private func pause(_ seconds: Double) async -> Bool {
        do { try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000)); return true } catch { return false }
    }

    // MARK: Voice commands

    /// Handles a command. Returns true when the call has ended.
    private func perform(_ command: VoiceCommand, duringWork: Bool) async -> Bool {
        guard let chat else { return true }
        let latest = chat.messages.last { $0.role == .assistant }
        switch command {
        case .stop:
            if chat.working {
                chat.interrupt()
                await say(.stopped)
            } else {
                await say(.notWorking)
            }
        case .repeatLast:
            if lastSpoken.isEmpty { await say(.nothingSaidYet) } else { await say(lastSpoken) }
        case .readFull:
            await say(CallScript.readable(latest?.text ?? "", hindi: hindi))
        case .screenshotApp, .screenshotScreen:
            phase = .thinking
            note = "Taking a screenshot…"
            let line = await chat.takeScreenshot(command == .screenshotApp ? .app : .screen)
            note = nil
            await say(line)
        case .approve, .deny:
            if let request = chat.permissions.first {
                chat.replyPermission(request.id, command == .approve ? "once" : "reject")
                await say(command == .approve ? CallLine.approved : .denied)
            } else {
                await say(.nothingToApprove)
            }
        case .status:
            await say(CallScript.status(latest, working: chat.working, hindi: hindi))
        case .undo:
            if duringWork {
                await say(.stillWorkingUndo)
            } else {
                await say(.undoQuestion)
                if await askYesNo() == true {
                    await sendTurn("Undo the changes you made in your previous reply.")
                } else {
                    await say(.keeping)
                }
            }
        case .endCall:
            await say(.bye)
            chat.endCall()
            return true
        }
        return false
    }

    /// Listens for a plain yes or no, asking once more if it hears something else.
    private func askYesNo() async -> Bool? {
        for attempt in 0..<2 {
            guard let reply = await listen() else { continue }
            heard = reply
            if let answer = VoiceCommand.answer(reply) { return answer }
            if attempt == 0 { await say(.sayYesOrNo) }
        }
        return nil
    }

    // MARK: Listening

    /// One turn of listening. Returns what was said, or nil to listen again.
    /// With `background`, Candy listens quietly while the agent works and gives up
    /// as soon as `abortWhen` says there's something else to do (and nobody is talking yet).
    private func listen(background: Bool = false, abortWhen: () -> Bool = { false }) async -> String? {
        if voice.status.busy && voice.status.owner != owner {
            note = "Finish dictating in the chat first."
            _ = await pause(1)
            return nil
        }
        doneTalking = false
        if background {
            listeningForCommands = true
        } else {
            phase = .listening
            if chimeNext {
                chimeNext = false
                await audio.chime()
            }
        }
        defer { listeningForCommands = false }
        voice.start(owner: owner)
        var lastPartial = ""
        var heardSomething = false
        var lastActivity = Date()
        while true {
            guard await pause(0.1) else { voice.cancel(owner: owner); return nil }
            if !heardSomething && abortWhen() {
                voice.cancel(owner: owner)
                return nil
            }
            let status = voice.status
            if status.owner == owner && status.phase == .error {
                if !background { note = status.message ?? "The microphone stopped." }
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
                if !background { note = status.message }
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

    // MARK: Following the reply

    /// Reads the reply's opening SAY line as soon as it is complete, asks about permissions and questions
    /// out loud, listens for commands while the agent works, and reads the closing line when it finishes.
    private func followReply(before: Set<String>) async {
        let started = Date()
        var opened: String?
        var asked = Set<String>()
        var askedQuestions = Set<String>()
        var stopped = false
        chimeNext = true

        func newReplies(_ chat: ChatModel) -> [ChatMessage] {
            chat.messages.filter { $0.role == .assistant && !before.contains($0.id) }
        }
        func openingReady(_ chat: ChatModel) -> String? {
            let replies = newReplies(chat)
            let moved = replies.contains { !$0.tools.isEmpty || $0.finished }
            return CallScript.openingLine(replies.map(\.text).joined(separator: "\n\n"), complete: moved)
        }

        while !Task.isCancelled {
            guard let chat else { await say(.chatClosed); return }
            let replies = newReplies(chat)
            let text = replies.map(\.text).joined(separator: "\n\n")

            if opened == nil, !stopped, let line = openingReady(chat) {
                opened = line
                await say(line)
                if !Task.isCancelled { phase = .thinking }
                continue
            }

            if let request = chat.permissions.first(where: { !asked.contains($0.id) }) {
                asked.insert(request.id)
                await say(CallScript.permissionQuestion(request, hindi: hindi))
                if let answer = await askYesNo() {
                    if chat.permissions.contains(where: { $0.id == request.id }) {
                        chat.replyPermission(request.id, answer ? "once" : "reject")
                    }
                    await say(answer ? CallLine.approved : .denied)
                } else {
                    await say(.waitForApproval)
                }
                if !Task.isCancelled { phase = .thinking }
                continue
            }

            if let form = chat.questions.first(where: { !askedQuestions.contains($0.id) }) {
                askedQuestions.insert(form.id)
                switch await askQuestion(form) {
                case .done: break
                case .stopped: stopped = true
                case .ended: return
                }
                if !Task.isCancelled { phase = .thinking }
                continue
            }

            if chat.permissions.isEmpty && chat.questions.isEmpty && !chat.working {
                // The server may not have started the turn yet, so an idle chat with no new reply isn't the end.
                if let last = replies.last, last.finished {
                    if stopped { return }
                    if let error = last.error {
                        await say(.somethingWrong(CallScript.spoken(error)))
                    } else if let line = CallScript.closingLine(text, opened: opened) {
                        await say(line)
                    }
                    return
                }
                if replies.isEmpty && (stopped || Date().timeIntervalSince(started) > Self.noReply) {
                    if !stopped { await say(.noReply) }
                    return
                }
                _ = await pause(0.25)
                continue
            }

            // The agent is working: listen for commands until something needs attention.
            let spoken = await listen(background: true) {
                guard let chat = self.chat else { return true }
                if !chat.working && chat.permissions.isEmpty && chat.questions.isEmpty { return true }
                if chat.permissions.contains(where: { !asked.contains($0.id) }) { return true }
                if chat.questions.contains(where: { !askedQuestions.contains($0.id) }) { return true }
                return opened == nil && !stopped && openingReady(chat) != nil
            }
            guard let spoken, !Task.isCancelled else { continue }
            heard = spoken
            let command = VoiceCommand.parse(spoken, permissionPending: !chat.permissions.isEmpty)
            if command == nil, let form = chat.questions.first {
                // Talking while a question is still open: that's the answer.
                switch await askQuestion(form, firstAnswer: spoken) {
                case .done: break
                case .stopped: stopped = true
                case .ended: return
                }
            } else if let command {
                if command == .stop { stopped = true }
                if await perform(command, duringWork: true) { return }
            } else {
                queued = [queued, spoken].compactMap { $0 }.joined(separator: " ")
                await say(.queued)
            }
            if !Task.isCancelled { phase = .thinking }
        }
    }

    // MARK: Questions

    private enum QuestionResult { case done, stopped, ended }
    private enum FieldResult { case answer(QuestionValue), skip, stop, end, gone, gaveUp }

    /// Reads a question and its options aloud, takes the spoken answers and sends them.
    /// `firstAnswer` is something already said for the first field.
    private func askQuestion(_ form: AgentQuestion, firstAnswer: String? = nil) async -> QuestionResult {
        var answers: [String: QuestionValue] = [:]
        var chosen: [String] = []
        for (index, field) in form.fields.enumerated() {
            let result = await askField(field, of: form, number: index + 1, firstAnswer: index == 0 ? firstAnswer : nil)
            switch result {
            case .answer(let value):
                answers[field.key] = value
                chosen.append(field.describe(value))
            case .skip:
                await chat?.dismissQuestion(form.id)
                await say(.questionSkipped)
                return .done
            case .stop:
                _ = await perform(.stop, duringWork: true)
                return .stopped
            case .end:
                _ = await perform(.endCall, duringWork: true)
                return .ended
            case .gone:
                await say(.answeredOnScreen)
                return .done
            case .gaveUp:
                await say(.questionWait)
                return .done
            }
        }
        guard let chat, chat.questions.contains(where: { $0.id == form.id }) else {
            await say(.answeredOnScreen)
            return .done
        }
        if await chat.answerQuestion(form.id, answers) {
            await say(.answered(chosen.joined(separator: ", ")))
        } else {
            await say(.somethingWrong(chat.error ?? ""))
        }
        return .done
    }

    private func askField(_ field: AgentQuestion.Field, of form: AgentQuestion, number: Int, firstAnswer: String?) async -> FieldResult {
        let prompt = CallScript.question(field, number: number, of: form.fields.count, hindi: hindi)
        func stillOpen() -> Bool { chat?.questions.contains(where: { $0.id == form.id }) == true }
        var pending = firstAnswer
        if pending == nil { await say(prompt) }
        var misses = 0
        while misses < 3 && !Task.isCancelled {
            let answer: String
            if let first = pending {
                answer = first
                pending = nil
            } else {
                guard let spoken = await listen(abortWhen: { !stillOpen() }) else {
                    if !stillOpen() { return .gone }
                    misses += 1
                    continue
                }
                answer = spoken
            }
            heard = answer
            if QuestionAnswer.isSkip(answer) { return .skip }
            switch VoiceCommand.parse(answer, permissionPending: false) {
            case .repeatLast?:
                await say(prompt)
                continue
            case .stop?: return .stop
            case .endCall?: return .end
            default: break
            }
            switch QuestionAnswer.match(answer, for: field) {
            case .value(let value):
                return .answer(value)
            case .own(let text):
                await say(.confirmOwn(text))
                if await askYesNo() == true {
                    return .answer(field.kind == .pickMany ? .list([text]) : .text(text))
                }
                await say(prompt)
            case .none:
                misses += 1
                if misses < 3 {
                    let count = field.kind == .pick || field.kind == .pickMany ? field.options.count : 0
                    await say(.didntCatch(options: count))
                }
            }
        }
        return .gaveUp
    }
}

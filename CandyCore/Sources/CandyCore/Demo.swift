import Foundation

/// An error with a message that is already fit to show the user.
struct CandyError: LocalizedError, Equatable {
    var message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

/// What the chat screen needs from a backend (the real server or the demo).
@MainActor
protocol ChatDataSource: AnyObject {
    func session(_ id: String) async throws -> Session
    func messages(_ id: String) async throws -> [ChatMessage]
    func permissions(_ id: String) async throws -> [PermissionRequest]
    func sendPrompt(_ id: String, text: String) async throws
    func interrupt(_ id: String) async throws
    func replyPermission(sessionId: String, requestId: String, decision: String) async throws
    /// Questions the agent is waiting on (OpenCode's question tool). Empty on servers without them.
    func questions(_ id: String) async throws -> [AgentQuestion]
    func replyQuestion(sessionId: String, questionId: String, answers: [String: QuestionValue]) async throws
    /// Leaves a question unanswered; the agent is told it was skipped and carries on.
    func dismissQuestion(sessionId: String, questionId: String) async throws
    /// Models the agent can use, with their effort levels.
    func models() async throws -> [ModelInfo]
    /// Switches the chat's model (and effort) from the agent's next step on.
    func switchModel(sessionId: String, model: ModelInfo, variant: String?) async throws
    func events() -> AsyncStream<ServerEvent>
    /// Raw bytes of a file in the project, e.g. a screenshot the agent saved.
    func readFile(directory: String?, path: String) async throws -> Data
    /// Runs one command on the PC without the model and returns its output (fast screenshots).
    func runShell(directory: String?, command: String, timeoutMs: Int) async throws -> String
}

// MARK: - Demo data

/// Sample content for demo mode. Kept realistic so every screen has something to show.
enum DemoData {
    /// Stored as the "server address" while the demo is on.
    static let url = "demo://candy"
    static let model = "anthropic/claude-sonnet"
    static let note = "(Demo mode: this is a sample reply. Connect your own computer running OpenCode to work on real code.)"

    static let shop = "C:\\Users\\demo\\projects\\sweet-shop"
    static let weather = "C:\\Users\\demo\\projects\\weather-app"
    static let appShot = ".candy/shots/demo-app.png"
    static let screenShot = ".candy/shots/demo-screen.png"

    static let minute: Millis = 60_000
    static let hour: Millis = 60 * minute

    struct Reply { var text: String; var reasoning: String?; var tools: [ToolCall] }

    static func projects(now: Millis = nowMillis()) -> [Project] {
        [
            Project(id: "p-shop", directory: shop, name: "sweet-shop", lastActive: now - minute * 2),
            Project(id: "p-weather", directory: weather, name: "weather-app", lastActive: now - hour * 20),
        ]
    }

    static func agents() -> [AgentInfo] {
        [
            AgentInfo(id: "build", name: "Build", description: "Writes and edits code, runs commands.", mode: "primary"),
            AgentInfo(id: "plan", name: "Plan", description: "Reads the code and plans changes without editing.", mode: "primary"),
        ]
    }

    static func models() -> [ModelInfo] {
        [
            ModelInfo(providerID: "anthropic", modelID: "claude-sonnet", name: "Claude Sonnet", variants: ["low", "medium", "high", "max"]),
            ModelInfo(providerID: "anthropic", modelID: "claude-haiku", name: "Claude Haiku"),
            ModelInfo(providerID: "openai", modelID: "gpt-5", name: "GPT-5", variants: ["minimal", "low", "medium", "high"]),
            ModelInfo(providerID: "google", modelID: "gemini-pro", name: "Gemini Pro", variants: ["low", "high"]),
        ]
    }

    static func sessions(now: Millis = nowMillis()) -> [Session] {
        [
            session("demo-dark", "Add dark mode to settings", weather, now - minute * 2, 0.02),
            session("demo-button", "Make the checkout button stand out", shop, now - minute * 3, 0.03),
            session("demo-crash", "Fix login crash", shop, now - minute * 4, 0.04),
            session("demo-spinner", "Login pe loading spinner", shop, now - minute * 25, 0.06),
            session("demo-explain", "Explain the project structure", weather, now - hour * 20, 0.01),
        ]
    }

    static func messages(now t: Millis = nowMillis()) -> [String: [ChatMessage]] {
        [
            "demo-crash": [
                user("c1", "The app crashes when I tap login with an empty password. Can you fix it and add a test?", t - minute * 6),
                assistant("c2",
                          "Found it. `validate()` reads the password before checking that it's empty, so a blank " +
                          "field throws. I added a guard that shows \"Enter a password\" instead, and a test for it.\n\n" +
                          "All 14 tests pass.",
                          t - minute * 5,
                          reasoning: "The stack trace points at LoginViewModel.validate(). The password is trimmed before the null check.",
                          tools: [
                            tool("c-read", "read", "src/screens/LoginViewModel.ts", "86 lines"),
                            tool("c-edit", "edit", "src/screens/LoginViewModel.ts", "+6 −1"),
                            tool("c-test", "bash", "npm test", "Tests: 14 passed, 14 total\nTime: 3.1 s"),
                          ]),
            ],
            "demo-spinner": [
                user("s1", "Login button dabane pe loading spinner dikhao aur error message thoda friendly karo", t - minute * 30),
                assistant("s2",
                          "Done. The login button now shows a spinner while signing in and can't be tapped twice. " +
                          "Errors read like \"Hmm, that password didn't work. Try again?\" instead of \"401 Unauthorized\".",
                          t - minute * 29,
                          tools: [
                            tool("s-edit1", "edit", "src/components/LoginButton.tsx", "+18 −3"),
                            tool("s-edit2", "edit", "src/screens/Login.tsx", "+9 −4"),
                          ]),
                user("s3", Screenshots.prompt(.app, path: appShot), t - minute * 27),
                assistant("s4", "Here's the login screen at phone size, with the spinner showing: \(appShot)",
                          t - minute * 26,
                          tools: [tool("s-shot", "bash", "npx playwright screenshot --viewport-size=390,844 http://localhost:5173/login \(appShot)", "Screenshot saved")]),
            ],
            "demo-dark": [
                user("d1", "Add a dark mode switch to the settings screen", t - minute * 3),
                ChatMessage(id: "d2", role: .assistant,
                            text: "I'll add a small theme package and wire a switch into Settings.",
                            tools: [ToolCall(id: "d-install", name: "bash", status: "running", input: "npm install use-dark-mode", output: nil, error: nil)],
                            created: t - minute * 2, finished: false),
            ],
            "demo-button": [
                user("b1", "Make the checkout button stand out more", t - minute * 4),
                ChatMessage(id: "b2", role: .assistant,
                            text: "A few ways to do that. Which one do you like?",
                            tools: [ToolCall(id: "b-question", name: "question", status: "running", input: "How should the checkout button stand out?", output: nil, error: nil)],
                            created: t - minute * 3, finished: false),
            ],
            "demo-explain": [
                user("e1", "Explain the project structure to me like I'm new here", t - hour * 20 - minute),
                assistant("e2",
                          "It's a React Native app with three main parts:\n\n" +
                          "- `src/screens` holds one file per screen (Home, Forecast, Settings).\n" +
                          "- `src/api/weather.ts` fetches the forecast and caches it for 10 minutes.\n" +
                          "- `src/theme` keeps colours and fonts in one place.\n\n" +
                          "A good first change is in `Forecast.tsx`. It's small and easy to test.",
                          t - hour * 20,
                          tools: [tool("e-list", "list", "src/", "12 folders, 48 files")]),
            ],
        ]
    }

    static func permissions() -> [String: [PermissionRequest]] {
        ["demo-dark": [PermissionRequest(id: "perm-install", sessionID: "demo-dark", action: "bash",
                                         resources: ["npm install use-dark-mode"], message: "Install a new package")]]
    }

    /// The demo agent's open question, so the question card and voice answers can be tried.
    static func questions() -> [String: [AgentQuestion]] {
        let options = ["Bold colour (Recommended)", "Bigger button", "Gentle pulse"].map {
            AgentQuestion.Option(value: $0, label: $0, detail: nil)
        }
        let field = AgentQuestion.Field(key: "q0", title: "Checkout button",
                                        text: "How should the checkout button stand out?",
                                        kind: .pick, options: options, custom: true)
        return ["demo-button": [AgentQuestion(id: "form-button", sessionID: "demo-button",
                                              title: "Checkout button", fields: [field])]]
    }

    static func titleFor(_ prompt: String) -> String {
        if let kind = Screenshots.requestKind(prompt) { return "Screenshot of \(kind.label)" }
        let words = (CallScript.heardText(prompt) ?? prompt).trimmed()
            .components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }
        let title = words.prefix(6).joined(separator: " ").trimmingTrailing(".,?!")
        guard let first = title.first else { return "New session" }
        return first.uppercased() + title.dropFirst()
    }

    /// Tools shown while the sample reply is "working".
    static func toolsFor(_ prompt: String, running: Bool) -> [ToolCall] {
        let status = running ? "running" : "completed"
        if let kind = Screenshots.requestKind(prompt) {
            let cmd = kind == .app ? "npx playwright screenshot --viewport-size=390,844 http://localhost:5173" : "capture screen"
            return [ToolCall(id: "t-shot", name: "bash", status: status, input: cmd, output: running ? nil : "Screenshot saved", error: nil)]
        }
        return [ToolCall(id: "t-read", name: "read", status: status, input: "src/", output: running ? nil : "Read 3 files", error: nil)]
    }

    static func replyFor(_ prompt: String) -> Reply {
        if let kind = Screenshots.requestKind(prompt) {
            let path = kind == .app ? appShot : screenShot
            let what = kind == .app ? "the app at phone size" : "your screen"
            return Reply(text: "Here's \(what): \(path)\n\n\(note)", reasoning: nil, tools: toolsFor(prompt, running: false))
        }
        let heard = CallScript.heardText(prompt)
        let request = (heard ?? prompt).trimmed()
        let lower = request.lowercased()
        let say: String, body: String, tools: [ToolCall]
        if lower.contains("test") {
            say = "I ran the tests. All 14 pass."
            body = "Ran the full test suite. 14 passed, 0 failed, in 3.1 seconds."
            tools = [tool("t-test", "bash", "npm test", "Tests: 14 passed, 14 total")]
        } else if ["bug", "crash", "fix", "error", "theek", "thik"].contains(where: { lower.contains($0) }) {
            say = "Fixed it, and I added a test so it stays fixed."
            body = "Found the cause, added a guard for the empty case, and wrote a test that covers it. All tests pass."
            tools = [tool("t-edit", "edit", "src/screens/Login.tsx", "+5 −1"), tool("t-test", "bash", "npm test", "Tests: 15 passed, 15 total")]
        } else if ["explain", "samjha", "what does", "kya hai", "how does"].contains(where: { lower.contains($0) }) {
            say = "Short version: screens on top, an API layer underneath, and shared styles."
            body = "The app has screens in `src/screens`, data fetching in `src/api`, and shared colours and fonts in `src/theme`. Ask me about any file and I'll walk you through it."
            tools = [tool("t-list", "list", "src/", "12 folders, 48 files")]
        } else {
            say = "Done. I made that change and the app still builds."
            body = "Made the change you asked for: \"\(request)\". Updated two files and checked that the app builds."
            tools = [tool("t-edit", "edit", "src/screens/Home.tsx", "+12 −3"), tool("t-build", "bash", "npm run build", "Build finished in 4.2 s")]
        }
        let text = heard != nil ? "SAY: \(say)\n\n\(body)\n\n\(note)" : "\(body)\n\n\(note)"
        return Reply(text: text, reasoning: nil, tools: tools)
    }

    private static func session(_ id: String, _ title: String, _ dir: String, _ updated: Millis, _ cost: Double) -> Session {
        Session(id: id, title: title, directory: dir, created: updated - hour, updated: updated, cost: cost,
                agent: "build", model: model, outcome: nil)
    }

    private static func user(_ id: String, _ text: String, _ at: Millis) -> ChatMessage {
        ChatMessage(id: id, role: .user, text: text, created: at)
    }

    private static func assistant(_ id: String, _ text: String, _ at: Millis, reasoning: String? = nil, tools: [ToolCall] = []) -> ChatMessage {
        ChatMessage(id: id, role: .assistant, text: text, reasoning: reasoning, tools: tools, created: at)
    }

    private static func tool(_ id: String, _ name: String, _ input: String, _ output: String) -> ToolCall {
        ToolCall(id: id, name: name, status: "completed", input: input, output: output, error: nil)
    }
}

// MARK: - Demo backend

/// In-memory stand-in for an OpenCode server, used by "Try demo" so people
/// (including App Store reviewers) can explore every screen without a computer.
/// Nothing here touches the network.
final class DemoBackend: @unchecked Sendable {
    private let lock = NSLock()
    private let replyDelay: UInt64
    private let imageBytes: @Sendable () -> Data
    private var sessionList: [Session] = []
    private var messageMap: [String: [ChatMessage]] = [:]
    private var permissionMap: [String: [PermissionRequest]] = [:]
    private var questionMap: [String: [AgentQuestion]] = [:]
    private var pending: [String: Task<Void, Never>] = [:]
    private var listeners: [UUID: AsyncStream<ServerEvent>.Continuation] = [:]
    private var nextId = 1

    init(replyDelayMs: UInt64 = 1_800, imageBytes: @escaping @Sendable () -> Data = { Data() }) {
        self.replyDelay = replyDelayMs
        self.imageBytes = imageBytes
        reset()
    }

    private func locked<T>(_ body: () throws -> T) rethrows -> T {
        lock.lock(); defer { lock.unlock() }
        return try body()
    }

    func events() -> AsyncStream<ServerEvent> {
        AsyncStream { continuation in
            let key = UUID()
            locked { listeners[key] = continuation }
            continuation.onTermination = { [weak self] _ in
                self?.locked { _ = self?.listeners.removeValue(forKey: key) }
            }
        }
    }

    /// Fresh sample data every time the demo starts.
    func reset() {
        locked {
            pending.values.forEach { $0.cancel() }
            pending.removeAll()
            sessionList = DemoData.sessions()
            messageMap = DemoData.messages()
            permissionMap = DemoData.permissions()
            questionMap = DemoData.questions()
        }
    }

    func info() -> ServerInfo { ServerInfo(version: "demo", pid: 0, urls: [DemoData.url]) }

    func sessions(search: String?) -> [Session] {
        locked {
            sessionList
                .filter { s in
                    guard let q = search?.nonBlank else { return true }
                    return s.title.range(of: q, options: .caseInsensitive) != nil
                }
                .sorted { $0.updated > $1.updated }
        }
    }

    func session(_ id: String) throws -> Session {
        try locked {
            guard let s = sessionList.first(where: { $0.id == id }) else { throw CandyError("This demo session no longer exists.") }
            return s
        }
    }

    func createSession(directory: String?) -> Session {
        locked {
            let now = nowMillis()
            let s = Session(id: "demo-new-\(nextId)", title: "New session",
                            directory: directory ?? DemoData.projects().first?.directory,
                            created: now, updated: now, cost: 0, agent: "build", model: DemoData.model, outcome: nil)
            nextId += 1
            sessionList.append(s)
            messageMap[s.id] = []
            return s
        }
    }

    func deleteSession(_ id: String) {
        locked {
            pending.removeValue(forKey: id)?.cancel()
            sessionList.removeAll { $0.id == id }
            messageMap[id] = nil
            permissionMap[id] = nil
            questionMap[id] = nil
        }
        emit()
    }

    func moveSession(_ id: String, directory: String) {
        locked { update(id) { $0.directory = directory } }
        emit()
    }

    func messages(_ id: String) -> [ChatMessage] { locked { messageMap[id] ?? [] } }
    func permissions(_ id: String) -> [PermissionRequest] { locked { permissionMap[id] ?? [] } }
    func questions(_ id: String) -> [AgentQuestion] { locked { questionMap[id] ?? [] } }
    func projects() -> [Project] { DemoData.projects() }
    func agents() -> [AgentInfo] { DemoData.agents() }
    func models() -> [ModelInfo] { DemoData.models() }

    func switchModel(_ id: String, model: ModelInfo, variant: String?) {
        locked {
            update(id) {
                $0.model = model.ref
                $0.variant = variant
            }
        }
        emit()
    }

    /// Pretends to run a capture command: the demo screenshot is served for any `.candy/shots/` path.
    func runShell(command: String) async throws -> String {
        try await Task.sleep(nanoseconds: 700_000_000)
        if command.contains("macro.mjs") {
            if command.contains("'list'") {
                return #"[{"name":"yt-search","description":"Search YouTube and play the first video","params":["query"],"steps":4},"#
                    + #"{"name":"open-mail","description":"Open my inbox","params":[],"steps":2}]"#
            }
            return #"{"ok":true,"macro":"yt-search","stepsDone":4,"stepsTotal":4,"extracted":{"title":"Lofi beats to code to"},"#
                + #""url":"https://www.youtube.com/watch?v=demo","ms":2140}"#
        }
        return "CANDY_URL=http://localhost:5173\nCANDY_OK"
    }

    func readFile(path: String) throws -> Data {
        guard path.hasPrefix(".candy/shots/") else { throw CandyError("File not found in the demo.") }
        return imageBytes()
    }

    func sendPrompt(_ id: String, text: String) {
        let replyId: String = locked {
            let now = nowMillis()
            var list = messageMap[id] ?? []
            list.append(ChatMessage(id: "demo-m\(nextId)", role: .user, text: text, created: now))
            nextId += 1
            let reply = "demo-m\(nextId)"
            nextId += 1
            list.append(ChatMessage(id: reply, role: .assistant, text: "", created: now + 1, finished: false))
            messageMap[id] = list
            update(id) { s in
                s.updated = now
                if s.title == "New session" { s.title = DemoData.titleFor(text) }
            }
            return reply
        }
        emit()
        // Pretend to work for a moment, then answer, like a real agent turn.
        let half = replyDelay / 2 * 1_000_000
        let task = Task { [weak self] in
            try? await Task.sleep(nanoseconds: half)
            guard !Task.isCancelled else { return }
            self?.replace(id, replyId) { $0.tools = DemoData.toolsFor(text, running: true) }
            try? await Task.sleep(nanoseconds: half)
            guard !Task.isCancelled else { return }
            let reply = DemoData.replyFor(text)
            self?.replace(id, replyId) {
                $0.text = reply.text
                $0.reasoning = reply.reasoning
                $0.tools = reply.tools
                $0.finished = true
            }
        }
        locked {
            pending[id]?.cancel()
            pending[id] = task
        }
    }

    func interrupt(_ id: String) {
        locked {
            pending.removeValue(forKey: id)?.cancel()
            if var list = messageMap[id], let index = list.lastIndex(where: { $0.role == .assistant && !$0.finished }) {
                list[index].text = "Stopped."
                list[index].finished = true
                list[index].tools = []
                messageMap[id] = list
            }
            permissionMap[id] = nil
            questionMap[id] = nil
        }
        emit()
    }

    func replyQuestion(sessionId: String, questionId: String, answers: [String: QuestionValue]) {
        locked {
            let question = questionMap[sessionId]?.first { $0.id == questionId }
            questionMap[sessionId]?.removeAll { $0.id == questionId }
            let choice = question?.fields.compactMap { field in answers[field.key].map(field.describe) }
                .joined(separator: ", ").nonBlank ?? "a bold colour"
            finishQuestion(sessionId, text: "SAY: Done. I went with \(choice.lowercased()).\n\n" +
                "Updated the checkout button with your pick: \(choice). It shows on the cart and payment screens.")
        }
        emit()
    }

    func dismissQuestion(sessionId: String, questionId: String) {
        locked {
            questionMap[sessionId]?.removeAll { $0.id == questionId }
            finishQuestion(sessionId, text: "SAY: No problem. I went with a bold colour.\n\n" +
                "You skipped the question, so I gave the checkout button a bold colour. Easy to change later.")
        }
        emit()
    }

    /// Caller must hold the lock.
    private func finishQuestion(_ sessionId: String, text: String) {
        guard var list = messageMap[sessionId],
              let index = list.lastIndex(where: { $0.role == .assistant && !$0.finished }) else { return }
        list[index].text = text
        list[index].tools = list[index].tools.map {
            var t = $0; t.status = "completed"; t.output = "Answered"; return t
        } + [ToolCall(id: "demo-t-button", name: "edit", status: "completed", input: "src/components/CheckoutButton.tsx", output: "+12 −3", error: nil)]
        list[index].finished = true
        messageMap[sessionId] = list
    }

    func replyPermission(sessionId: String, requestId: String, decision: String) {
        locked {
            permissionMap[sessionId]?.removeAll { $0.id == requestId }
            guard var list = messageMap[sessionId],
                  let index = list.lastIndex(where: { $0.role == .assistant && !$0.finished }) else { return }
            if decision == "reject" {
                list[index].text = "OK, I won't install it. I can build the toggle without a new package instead."
            } else {
                list[index].text = "SAY: Dark mode is in. There's a new switch in Settings.\n\n" +
                    "Installed the package and added a Dark mode switch to the Settings screen. " +
                    "The choice is saved, so the app remembers it after a restart."
                list[index].tools = list[index].tools.map {
                    var t = $0; t.status = "completed"; t.output = "added 1 package in 2s"; return t
                } + [ToolCall(id: "demo-t-edit", name: "edit", status: "completed", input: "src/screens/Settings.tsx", output: "+24 −2", error: nil)]
            }
            list[index].finished = true
            messageMap[sessionId] = list
        }
        emit()
    }

    /// Caller must hold the lock.
    private func update(_ id: String, _ change: (inout Session) -> Void) {
        if let index = sessionList.firstIndex(where: { $0.id == id }) { change(&sessionList[index]) }
    }

    private func replace(_ sessionId: String, _ messageId: String, _ change: (inout ChatMessage) -> Void) {
        locked {
            guard var list = messageMap[sessionId], let index = list.firstIndex(where: { $0.id == messageId }) else { return }
            change(&list[index])
            messageMap[sessionId] = list
        }
        emit()
    }

    private func emit() {
        let targets = locked { Array(listeners.values) }
        targets.forEach { $0.yield(ServerEvent(type: "demo.updated", payloadJSON: nil)) }
    }
}

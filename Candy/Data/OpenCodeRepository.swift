import Foundation

/// Single entry point the UI uses to talk to OpenCode (or to the demo).
@MainActor
final class OpenCodeRepository: ChatDataSource {
    private let settings: SettingsStore
    private let demo: DemoBackend

    init(settings: SettingsStore, demo: DemoBackend) {
        self.settings = settings
        self.demo = demo
    }

    /// True while "Try demo" is on: everything is answered locally, nothing goes to the network.
    var isDemo: Bool { settings.serverUrl == DemoData.url }

    private var client: OpenCodeClient { OpenCodeClient(baseURL: settings.serverUrl, token: settings.token) }

    func startDemo() {
        demo.reset()
        settings.setToken("")
        settings.setProjectDir("")
        settings.setServerUrl(DemoData.url)
    }

    func testConnection(_ baseUrl: String, token: String? = nil) async throws -> ServerInfo {
        if baseUrl == DemoData.url { return demo.info() }
        let info = try await OpenCodeClient(baseURL: baseUrl, token: token ?? settings.token).object("GET", "api/info")
        return Mappers.serverInfo(info)
    }

    /// The first address that answers, in the server's order; nil if none do.
    func firstReachable(_ candidates: [String]) async -> String? {
        for candidate in candidates {
            if await OpenCodeClient.isReachable(candidate) { return candidate }
        }
        return nil
    }

    /// Redeems a one-time pairing code and returns the resulting session token.
    func redeemPairingCode(_ baseUrl: String, code: String) async throws -> String {
        let response = try await OpenCodeClient(baseURL: baseUrl, token: "").object("GET", "auth/connect/" + Net.segment(code))
        return response.str("token") ?? ""
    }

    func sessions(search: String? = nil) async throws -> [Session] {
        if isDemo { return demo.sessions(search: search) }
        var query = [URLQueryItem(name: "limit", value: "50"), URLQueryItem(name: "order", value: "desc")]
        if let search = search?.nonBlank { query.append(URLQueryItem(name: "search", value: search)) }
        return Mappers.sessions(try await client.object("GET", "api/session", query: query))
    }

    func session(_ id: String) async throws -> Session {
        if isDemo { return try demo.session(id) }
        return Mappers.session(try await client.object("GET", "api/session/" + Net.segment(id)))
    }

    /// Creates a chat in `directory`. Without a folder OpenCode would use the folder its
    /// server was started from, and the chat wouldn't show up in the project's history.
    func createSession(directory: String?) async throws -> Session {
        if isDemo { return demo.createSession(directory: directory) }
        var body: JSONObject = [:]
        if !settings.agent.isEmpty { body["agent"] = settings.agent }
        let parts = settings.model.split(separator: "/", maxSplits: 1).map(String.init)
        if parts.count == 2, !parts[0].isEmpty, !parts[1].isEmpty {
            var ref: JSONObject = ["providerID": parts[0], "id": parts[1]]
            if let variant = settings.modelVariant.nonBlank { ref["variant"] = variant }
            body["model"] = ref
        }
        if let directory = directory?.nonBlank { body["location"] = ["directory": directory] }
        return Mappers.session(try await client.object("POST", "api/session", body: body))
    }

    func projects() async throws -> [Project] {
        if isDemo { return demo.projects() }
        return Mappers.projects(try await client.any("api/project"))
    }

    func moveSession(_ id: String, directory: String) async throws {
        if isDemo { demo.moveSession(id, directory: directory); return }
        _ = try await client.data("POST", "api/session/\(Net.segment(id))/move", body: ["directory": directory])
    }

    var savedProjectDir: String { settings.projectDir }
    func saveProjectDir(_ directory: String) { settings.setProjectDir(directory) }

    func deleteSession(_ id: String) async throws {
        if isDemo { demo.deleteSession(id); return }
        _ = try await client.data("DELETE", "api/session/" + Net.segment(id))
    }

    func messages(_ id: String) async throws -> [ChatMessage] {
        if isDemo { return demo.messages(id) }
        let query = [URLQueryItem(name: "limit", value: "200"), URLQueryItem(name: "order", value: "desc")]
        return Mappers.messages(try await client.object("GET", "api/session/\(Net.segment(id))/message", query: query))
    }

    func sendPrompt(_ id: String, text: String) async throws {
        if isDemo { demo.sendPrompt(id, text: text); return }
        _ = try await client.data("POST", "api/session/\(Net.segment(id))/prompt", body: ["text": text])
    }

    func interrupt(_ id: String) async throws {
        if isDemo { demo.interrupt(id); return }
        _ = try await client.data("POST", "api/session/\(Net.segment(id))/interrupt")
    }

    func permissions(_ id: String) async throws -> [PermissionRequest] {
        if isDemo { return demo.permissions(id) }
        return Mappers.permissions(try await client.object("GET", "api/session/\(Net.segment(id))/permission"))
    }

    func replyPermission(sessionId: String, requestId: String, decision: String) async throws {
        if isDemo { demo.replyPermission(sessionId: sessionId, requestId: requestId, decision: decision); return }
        _ = try await client.data("POST", "api/session/\(Net.segment(sessionId))/permission/\(Net.segment(requestId))/reply",
                                  body: ["decision": decision])
    }

    func questions(_ id: String) async throws -> [AgentQuestion] {
        if isDemo { return demo.questions(id) }
        do {
            return Mappers.questions(try await client.object("GET", "api/session/\(Net.segment(id))/form"))
        } catch let error as HTTPStatusError where error.code == 404 || error.code == 405 {
            return [] // An OpenCode version without forms.
        }
    }

    func replyQuestion(sessionId: String, questionId: String, answers: [String: QuestionValue]) async throws {
        if isDemo { demo.replyQuestion(sessionId: sessionId, questionId: questionId, answers: answers); return }
        _ = try await client.data("POST", "api/session/\(Net.segment(sessionId))/form/\(Net.segment(questionId))/reply",
                                  body: QuestionValue.reply(answers))
    }

    func dismissQuestion(sessionId: String, questionId: String) async throws {
        if isDemo { demo.dismissQuestion(sessionId: sessionId, questionId: questionId); return }
        // With a message the agent carries on with its own choice instead of stopping.
        _ = try await client.data("DELETE", "api/session/\(Net.segment(sessionId))/form/\(Net.segment(questionId))",
                                  query: [URLQueryItem(name: "message", value: "The user skipped this question. Use your best judgement and continue.")])
    }

    func switchModel(sessionId: String, model: ModelInfo, variant: String?) async throws {
        if isDemo { demo.switchModel(sessionId, model: model, variant: variant); return }
        var ref: JSONObject = ["providerID": model.providerID, "id": model.modelID]
        if let variant { ref["variant"] = variant }
        _ = try await client.data("POST", "api/session/\(Net.segment(sessionId))/model", body: ["model": ref])
    }

    func agents() async throws -> [AgentInfo] {
        if isDemo { return demo.agents() }
        return Mappers.agents(try await client.object("GET", "api/agent"))
    }

    func models() async throws -> [ModelInfo] {
        if isDemo { return demo.models() }
        return Mappers.models(try await client.object("GET", "api/model"))
    }

    func events() -> AsyncStream<ServerEvent> {
        if isDemo { return demo.events() }
        let settings = self.settings
        return EventStream.events { settings.isConfigured ? (url: settings.serverUrl, token: settings.token) : nil }
    }

    func readFile(directory: String?, path: String) async throws -> Data {
        if isDemo { return try demo.readFile(path: path) }
        // The path is already URL-safe (".candy/shots/…png"); keep its slashes.
        var headers: [String: String] = [:]
        if let directory { headers["x-opencode-directory"] = Net.formEncode(directory) }
        return try await client.data("GET", "api/fs/read/" + path, headers: headers)
    }

    /// Runs one command on the PC through OpenCode's shell API (no model involved) and returns
    /// its combined output. Older OpenCode versions without the API throw `HTTPStatusError(404)`.
    func runShell(directory: String?, command: String, timeoutMs: Int) async throws -> String {
        if isDemo { return try await demo.runShell(command: command) }
        var headers: [String: String] = [:]
        if let directory { headers["x-opencode-directory"] = Net.formEncode(directory) }
        let body: JSONObject = ["command": command, "timeout": timeoutMs, "metadata": ["source": "candy"]]
        let created = JSON.parse(try await client.data("POST", "api/shell", body: body, headers: headers)) as? JSONObject
        // Anything but a shell record (an older OpenCode, a web page) means the API isn't there.
        guard let id = created?.obj("data")?.str("id") ?? created?.str("id"), id.hasPrefix("sh_") else {
            throw HTTPStatusError(code: 404)
        }
        let path = "api/shell/" + Net.segment(id)
        let deadline = Date().addingTimeInterval(Double(timeoutMs) / 1000 + 10)
        var status = "running"
        while status == "running" && Date() < deadline {
            try await Task.sleep(nanoseconds: 250_000_000)
            let info = JSON.parse(try await client.data("GET", path, headers: headers)) as? JSONObject
            guard let value = info?.obj("data")?.str("status") ?? info?.str("status") else { throw HTTPStatusError(code: 404) }
            status = value
        }
        let page = JSON.parse(try await client.data("GET", path + "/output",
                                                    query: [URLQueryItem(name: "limit", value: "65536")],
                                                    headers: headers)) as? JSONObject
        let output = page?.obj("data")?.str("output") ?? page?.str("output") ?? ""
        switch status {
        case "running": throw CandyError("The capture took too long.")
        case "timeout": throw CandyError("The capture timed out on your PC.")
        case "killed": throw CandyError("The capture was stopped on your PC.")
        default: break
        }
        // The command's output is kept on the PC (OpenCode's shell folder) so a failure can be looked into.
        return output
    }
}

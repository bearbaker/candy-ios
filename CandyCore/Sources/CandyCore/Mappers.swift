import Foundation

/// Maps raw OpenCode JSON payloads to the app's lightweight models.
///
/// Parsing is intentionally tolerant: unknown message types and fields are
/// ignored so the app keeps working across OpenCode server versions.
enum Mappers {

    static func serverInfo(_ root: JSONObject) -> ServerInfo {
        ServerInfo(
            version: root.str("version") ?? "",
            pid: root.int("pid") ?? 0,
            urls: root.arr("urls")?.compactMap { JSON.string($0) } ?? []
        )
    }

    /// Projects, most recently used first. Accepts a bare array or a {"data": [...]} envelope.
    static func projects(_ root: Any?) -> [Project] {
        let raw: [Any] = (root as? [Any]) ?? (root as? JSONObject)?.arr("data") ?? []
        var seen = Set<String>()
        var result: [Project] = []
        for item in raw {
            guard let o = item as? JSONObject else { continue }
            guard let dir = o.str("canonical") ?? o.str("directory") ?? o.str("worktree") else { continue }
            let time = o.obj("time")
            if time?.i64("archived") != nil { continue }
            let key = ProjectPaths.key(dir)
            if seen.contains(key) { continue }
            seen.insert(key)
            result.append(Project(
                id: o.str("id") ?? dir,
                directory: dir,
                name: o.str("name")?.nonBlank ?? ProjectPaths.folderName(dir),
                lastActive: time?.i64("active") ?? time?.i64("updated") ?? 0
            ))
        }
        return result.sorted { $0.lastActive > $1.lastActive }
    }

    static func sessions(_ root: JSONObject) -> [Session] {
        root.objects("data").map { session($0) }
    }

    static func session(_ root: JSONObject) -> Session {
        // Single-object endpoints wrap the payload as {"data": {…}}; list items are already unwrapped.
        let o = root.obj("data") ?? root
        let time = o.obj("time")
        var modelRef: String? = nil
        var variant: String? = nil
        if let m = o.obj("model"), let provider = m.str("providerID"), let id = m.str("id") {
            modelRef = "\(provider)/\(id)"
            variant = m.str("variant")?.nonBlank
        }
        let created = time?.i64("created") ?? 0
        return Session(
            id: o.str("id") ?? "",
            title: o.str("title")?.nonBlank ?? "New session",
            directory: o.obj("location")?.str("directory"),
            created: created,
            updated: time?.i64("updated") ?? created,
            cost: o.dbl("cost") ?? 0,
            agent: o.str("agent"),
            model: modelRef,
            outcome: o.str("outcome"),
            variant: variant
        )
    }

    static func agents(_ root: JSONObject) -> [AgentInfo] {
        root.objects("data").map {
            let id = $0.str("id") ?? ""
            return AgentInfo(id: id, name: $0.str("name")?.nonBlank ?? id,
                             description: $0.str("description"), mode: $0.str("mode"))
        }
    }

    static func models(_ root: JSONObject) -> [ModelInfo] {
        root.objects("data").compactMap {
            guard let id = $0.str("id"), let provider = $0.str("providerID") else { return nil }
            // Switched-off models can't be used, so they aren't offered.
            let enabled = ($0["enabled"] as? Bool) ?? ($0["enabled"] as? NSNumber)?.boolValue ?? true
            if !enabled { return nil }
            let variants = $0.objects("variants").compactMap { $0.str("id")?.nonBlank }
            return ModelInfo(providerID: provider, modelID: id, name: $0.str("name")?.nonBlank ?? "\(provider)/\(id)",
                             variants: ModelChoice.ordered(variants))
        }
    }

    static func messages(_ root: JSONObject) -> [ChatMessage] {
        // Stable sort by creation time (the API returns newest first).
        root.objects("data").compactMap { message($0) }
            .enumerated()
            .sorted { $0.element.created == $1.element.created ? $0.offset < $1.offset : $0.element.created < $1.element.created }
            .map(\.element)
    }

    static func permissions(_ root: JSONObject) -> [PermissionRequest] {
        root.objects("data").map {
            PermissionRequest(
                id: $0.str("id") ?? "",
                sessionID: $0.str("sessionID") ?? "",
                action: $0.str("action") ?? "",
                resources: $0.arr("resources")?.compactMap { JSON.string($0) } ?? [],
                message: $0.str("message")
            )
        }
    }

    static func message(_ o: JSONObject) -> ChatMessage? {
        guard let id = o.str("id"), let type = o.str("type") else { return nil }
        let created = o.obj("time")?.i64("created") ?? 0

        switch type {
        case "user":
            return ChatMessage(id: id, role: .user, text: o.str("text") ?? "", created: created, rawType: type)

        case "assistant":
            var text = ""
            var reasoning = ""
            var tools: [ToolCall] = []
            for part in o.objects("content") {
                switch part.str("type") {
                case "text": text += part.str("text") ?? ""
                case "reasoning":
                    if !reasoning.isEmpty { reasoning += "\n" }
                    reasoning += part.str("text") ?? ""
                case "tool": tools.append(tool(part))
                default: break
                }
            }
            return ChatMessage(
                id: id, role: .assistant, text: text,
                reasoning: reasoning.nonBlank,
                tools: tools,
                error: o.obj("error")?.str("message"),
                created: created,
                finished: o.has("finish"),
                rawType: type
            )

        case "system", "synthetic":
            return ChatMessage(id: id, role: .system, text: o.str("text") ?? "", created: created, rawType: type)

        case "shell":
            let output = o.obj("output")?.str("output")
            let shellID = o.str("shellID")?.nonBlank ?? id
            return ChatMessage(
                id: id, role: .assistant, text: "",
                tools: [ToolCall(id: shellID, name: "shell", status: o.str("status") ?? "",
                                 input: o.str("command"), output: output?.nonBlank, error: nil)],
                created: created, rawType: type
            )

        case "compaction":
            return ChatMessage(id: id, role: .info, text: "Context compacted", created: created, rawType: type)

        case "idle":
            return ChatMessage(id: id, role: .info, text: "", created: created, rawType: type)

        default:
            return nil
        }
    }

    private static func tool(_ part: JSONObject) -> ToolCall {
        let state = part.obj("state")
        var input: String? = nil
        if let raw = state?["input"] {
            if let s = raw as? String { input = s.nonBlank }
            else if raw is JSONObject { input = JSON.text(raw) }
        }
        let output = state?.objects("content").compactMap { $0.str("text") }.joined(separator: "\n").nonBlank
        return ToolCall(
            id: part.str("id") ?? "",
            name: part.str("name") ?? "",
            status: state?.str("status") ?? "",
            input: input,
            output: output,
            error: state?.obj("error")?.str("message")
        )
    }

    /// Fallback project list: the distinct folders existing sessions live in.
    static func projectsFromSessions(_ sessions: [Session]) -> [Project] {
        var seen = Set<String>()
        return sessions
            .filter { ($0.directory ?? "").nonBlank != nil }
            .sorted { $0.updated > $1.updated }
            .compactMap { s -> Project? in
                guard let dir = s.directory, seen.insert(ProjectPaths.key(dir)).inserted else { return nil }
                return Project(id: dir, directory: dir, name: ProjectPaths.folderName(dir), lastActive: s.updated)
            }
    }
}

import Foundation

/// Milliseconds since 1970, the unit OpenCode uses for every timestamp.
typealias Millis = Int64

func nowMillis() -> Millis { Millis(Date().timeIntervalSince1970 * 1000) }

/// Result of `GET /api/info`.
struct ServerInfo: Equatable, Sendable {
    var version: String
    var pid: Int
    var urls: [String]
}

/// A chat session as returned by `GET /api/session`.
struct Session: Identifiable, Equatable, Hashable, Sendable {
    var id: String
    var title: String
    var directory: String?
    var created: Millis
    var updated: Millis
    var cost: Double
    var agent: String?
    var model: String?
    var outcome: String?
    /// The model's effort level ("variant" in OpenCode), like "high"; nil for the model's default.
    var variant: String? = nil
}

/// An agent as returned by `GET /api/agent`.
struct AgentInfo: Identifiable, Equatable, Sendable {
    var id: String
    var name: String
    var description: String?
    var mode: String?
}

/// A selectable model as returned by `GET /api/model`.
struct ModelInfo: Identifiable, Equatable, Sendable {
    var providerID: String
    var modelID: String
    var name: String
    /// Effort levels the model offers ("low", "medium", "high"…), in OpenCode's order. Empty when it has none.
    var variants: [String] = []

    /// `provider/id` reference used when creating sessions.
    var ref: String { "\(providerID)/\(modelID)" }
    var id: String { ref }
}

/// A pending tool-permission request from `GET /api/session/{id}/permission`.
struct PermissionRequest: Identifiable, Equatable, Sendable {
    var id: String
    var sessionID: String
    var action: String
    var resources: [String]
    var message: String?
}

/// A tool invocation rendered inside an assistant message.
struct ToolCall: Identifiable, Equatable, Sendable {
    var id: String
    var name: String
    var status: String
    var input: String?
    var output: String?
    var error: String?
}

enum ChatRole: Sendable { case user, assistant, system, info }

/// A flattened, UI-ready message.
struct ChatMessage: Identifiable, Equatable, Sendable {
    var id: String
    var role: ChatRole
    var text: String
    var reasoning: String? = nil
    var tools: [ToolCall] = []
    var error: String? = nil
    var created: Millis = 0
    var finished: Bool = true
    var rawType: String = ""
}

/// A project folder OpenCode knows about, from `GET /api/project`.
struct Project: Identifiable, Equatable, Hashable, Sendable {
    var id: String
    var directory: String
    var name: String
    var lastActive: Millis
}

/// One server-sent event. `payload` is the decoded business payload, if any.
struct ServerEvent: Sendable {
    var type: String
    var payloadJSON: String?
}

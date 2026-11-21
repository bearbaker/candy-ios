import AppIntents
import Foundation

// Siri, Shortcuts, Spotlight and the Action button. These actions run inside the app,
// sharing `AppContainer.shared` with the screens.

// MARK: - Chats

/// One of your OpenCode chats, so Siri can say "Call Candy about sweet shop".
struct ChatEntity: AppEntity {
    static var typeDisplayRepresentation: TypeDisplayRepresentation = "Chat"
    static var defaultQuery = ChatQuery()

    var id: String
    var title: String
    var project: String

    init(_ session: Session) {
        id = session.id
        title = session.title
        project = session.directory.map { ProjectPaths.folderName($0) } ?? ""
    }

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(
            title: LocalizedStringResource(stringLiteral: title),
            subtitle: project.isEmpty ? nil : LocalizedStringResource(stringLiteral: project)
        )
    }
}

struct ChatQuery: EntityStringQuery {
    func entities(for identifiers: [String]) async throws -> [ChatEntity] {
        try await SiriBridge.chats(ids: identifiers)
    }

    func suggestedEntities() async throws -> [ChatEntity] {
        try await SiriBridge.recentChats()
    }

    func entities(matching string: String) async throws -> [ChatEntity] {
        try await SiriBridge.chats(matching: string)
    }
}

// MARK: - Actions

struct CallCandyIntent: AppIntent {
    static var title: LocalizedStringResource = "Call Candy"
    static var description = IntentDescription("Starts a voice call with your coding agent, in your last chat or the one you name.")
    static var openAppWhenRun = true

    @Parameter(title: "Chat")
    var chat: ChatEntity?

    @MainActor
    func perform() async throws -> some IntentResult {
        _ = try SiriBridge.connectedApp()
        // Without a named chat, Candy offers your last chat and lets you pick another by voice.
        AppContainer.shared.pendingCall = PendingCall(sessionId: chat?.id, askChat: chat == nil)
        return .result()
    }
}

struct AskCandyIntent: AppIntent {
    static var title: LocalizedStringResource = "Ask Candy"
    static var description = IntentDescription("Sends a request to your coding agent and reads back its short answer, without opening Candy.")

    @Parameter(title: "Request", requestValueDialog: "What should I ask Candy?")
    var request: String

    @Parameter(title: "Chat")
    var chat: ChatEntity?

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let answer = try await SiriBridge.ask(request, chat: chat?.id)
        return .result(dialog: "\(answer)")
    }
}

struct CandyStatusIntent: AppIntent {
    static var title: LocalizedStringResource = "What's Candy Doing"
    static var description = IntentDescription("Tells you what your coding agent is doing in your last chat.")

    @Parameter(title: "Chat")
    var chat: ChatEntity?

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let status = try await SiriBridge.status(chat: chat?.id)
        return .result(dialog: "\(status)")
    }
}

struct CandyShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: CallCandyIntent(),
            // No "Call Candy": Siri sends "call …" to phone and WhatsApp contacts.
            phrases: [
                "Talk to \(.applicationName)",
                "\(.applicationName) call",
                "Start a \(.applicationName) call",
                "Open a \(.applicationName) call",
                "Talk to \(.applicationName) about \(\.$chat)",
                "Start a \(.applicationName) call about \(\.$chat)",
            ],
            shortTitle: "Call Candy",
            systemImageName: "phone.fill"
        )
        AppShortcut(
            intent: AskCandyIntent(),
            phrases: [
                "Ask \(.applicationName)",
                "Tell \(.applicationName)",
                "Send a request to \(.applicationName)",
            ],
            shortTitle: "Ask Candy",
            systemImageName: "bubble.left.fill"
        )
        AppShortcut(
            intent: CandyStatusIntent(),
            phrases: [
                "What's \(.applicationName) doing",
                "What is \(.applicationName) doing",
                "\(.applicationName) status",
            ],
            shortTitle: "Candy Status",
            systemImageName: "waveform"
        )
    }
}

// MARK: - Bridge

enum CandySiriError: Error, CustomLocalizedStringResourceConvertible {
    case notConnected
    case failed(String)

    var localizedStringResource: LocalizedStringResource {
        switch self {
        case .notConnected: return "Open Candy and connect it to your computer first."
        case .failed(let message): return LocalizedStringResource(stringLiteral: message)
        }
    }
}

@MainActor
enum SiriBridge {
    static func connectedApp() throws -> AppContainer {
        let app = AppContainer.shared
        guard app.settings.isConfigured else { throw CandySiriError.notConnected }
        return app
    }

    static func recentChats() async throws -> [ChatEntity] {
        guard AppContainer.shared.settings.isConfigured else { return [] }
        let sessions = (try? await AppContainer.shared.repository.sessions()) ?? []
        return sessions.prefix(12).map { ChatEntity($0) }
    }

    static func chats(ids: [String]) async throws -> [ChatEntity] {
        guard AppContainer.shared.settings.isConfigured else { return [] }
        var found: [ChatEntity] = []
        for id in ids {
            if let session = try? await AppContainer.shared.repository.session(id) { found.append(ChatEntity(session)) }
        }
        return found
    }

    /// Chats whose title or project folder contains what was said.
    static func chats(matching text: String) async throws -> [ChatEntity] {
        guard AppContainer.shared.settings.isConfigured else { return [] }
        let all = (try? await AppContainer.shared.repository.sessions()) ?? []
        let words = QuestionAnswer.words(text)
        return all.map { ChatEntity($0) }.filter { chat in
            let name = QuestionAnswer.words(chat.title + " " + chat.project).joined(separator: " ")
            return words.allSatisfy { name.contains($0) }
        }
    }

    /// Sends a request and waits a little for the agent's first spoken line.
    static func ask(_ request: String, chat: String?) async throws -> String {
        let app = try connectedApp()
        do {
            let id = try await app.chatForCall(chat)
            app.lastChatId = id
            let before = Set(try await app.repository.messages(id).filter { $0.role == .assistant }.map(\.id))
            // Siri reads in its own language, so the agent's spoken lines are asked for in English.
            try await app.repository.sendPrompt(id, text: CallScript.prompt(request, language: .english))
            let deadline = Date().addingTimeInterval(20)
            while Date() < deadline {
                try await Task.sleep(nanoseconds: 700_000_000)
                let replies = try await app.repository.messages(id).filter { $0.role == .assistant && !before.contains($0.id) }
                let text = replies.map(\.text).joined(separator: "\n\n")
                if let last = replies.last, last.finished {
                    if let error = last.error { return "Something went wrong. " + CallScript.spoken(error) }
                    return CallScript.closingLine(text, opened: nil) ?? "Done."
                }
                let moved = replies.contains { !$0.tools.isEmpty }
                if let line = CallScript.openingLine(text, complete: moved) {
                    return line + " It's working on it in Candy."
                }
            }
            return "Sent. Candy is still working on it."
        } catch let error as CandySiriError {
            throw error
        } catch {
            throw CandySiriError.failed(Errors.friendly(error))
        }
    }

    /// What the agent is doing, in one or two sentences.
    static func status(chat: String?) async throws -> String {
        let app = try connectedApp()
        do {
            let id = try await app.chatForCall(chat)
            let session = try await app.repository.session(id)
            let messages = try await app.repository.messages(id)
            let permissions = try await app.repository.permissions(id)
            let questions = (try? await app.repository.questions(id)) ?? []
            let name = "In “\(session.title)”"
            if !permissions.isEmpty { return "\(name), the agent is waiting for your approval. Open Candy to allow it." }
            if !questions.isEmpty { return "\(name), the agent has a question for you. Call Candy or open the app to answer." }
            let latest = messages.last { $0.role == .assistant }
            if ChatModel.isWorking(messages) {
                return "\(name): " + CallScript.status(latest, working: true)
            }
            guard let latest, !latest.text.isEmpty else { return "\(name), nothing is happening right now." }
            return "\(name), the agent is done. " + (CallScript.closingLine(latest.text, opened: nil) ?? "")
        } catch let error as CandySiriError {
            throw error
        } catch {
            throw CandySiriError.failed(Errors.friendly(error))
        }
    }
}

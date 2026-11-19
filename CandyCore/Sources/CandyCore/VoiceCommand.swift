import Foundation

/// Short spoken commands during "Call Candy", handled by Candy itself instead of the agent.
/// English and Hinglish, in Latin or Devanagari script.
enum VoiceCommand: Equatable {
    case stop, repeatLast, readFull, screenshotApp, screenshotScreen
    case approve, deny, status, undo, endCall

    /// Longer sentences always go to the agent: "stop using Redux in the cart" is a request, not a command.
    private static let maxWords = 6

    private static let phrases: [VoiceCommand: [String]] = [
        .stop: ["stop", "stop it", "stop that", "stop working", "cancel", "cancel that", "ruk", "ruko", "ruk jao", "band karo",
                "bas", "bas karo", "stop karo", "रुक", "रुको", "रुक जाओ", "बस", "बस करो", "बंद करो", "स्टॉप", "स्टॉप करो"],
        .repeatLast: ["repeat", "repeat that", "say that again", "say it again", "again", "come again", "what did you say",
                      "phir se bolo", "fir se bolo", "phir se", "dobara bolo", "kya bola", "फिर से बोलो", "फिर से", "दोबारा बोलो", "क्या बोला"],
        .readFull: ["read the whole reply", "read the whole thing", "read it all", "read everything", "read the full reply",
                    "read all", "read the reply", "pura padho", "poora padho", "sab padho", "पूरा पढ़ो", "सब पढ़ो"],
        .screenshotApp: ["screenshot", "take a screenshot", "screenshot the app", "app screenshot", "show me the app", "show the app",
                         "send a screenshot", "send me a screenshot", "screenshot bhejo", "screenshot lo", "app dikhao",
                         "स्क्रीनशॉट", "स्क्रीनशॉट भेजो", "स्क्रीनशॉट लो", "ऐप दिखाओ"],
        .screenshotScreen: ["show my screen", "show me my screen", "screenshot my screen", "screenshot my pc", "show my pc",
                            "screen dikhao", "meri screen dikhao", "स्क्रीन दिखाओ", "मेरी स्क्रीन दिखाओ"],
        .approve: ["yes", "yeah", "yep", "yup", "yes please", "yes go ahead", "yes do it", "yeah go ahead", "sure", "ok", "okay", "go ahead", "do it", "approve", "allow", "allow it",
                   "haan", "han", "haa", "ha", "haan karo", "kar do", "haan kar do", "ha kar do", "theek hai", "thik hai", "हाँ", "हां", "हा", "कर दो", "ठीक है"],
        .deny: ["no", "nope", "dont", "do not", "deny", "reject", "no thanks", "no dont", "no stop", "nahi", "nahin", "mat karo", "nahi karo", "nahi mat karo",
                "नहीं", "नही", "मत करो", "नहीं करो"],
        .status: ["what are you doing", "status", "whats happening", "what is happening", "progress", "how is it going",
                  "hows it going", "kya kar rahe ho", "kya ho raha hai", "क्या कर रहे हो", "क्या हो रहा है"],
        .undo: ["undo", "undo that", "undo it", "undo the last change", "revert", "revert that", "go back", "undo karo",
                "wapas karo", "वापस करो", "अनडू", "अनडू करो"],
        .endCall: ["end call", "end the call", "hang up", "bye", "goodbye", "bye bye", "bye candy", "thats all", "call band karo",
                   "बाय", "कॉल बंद करो"],
    ]

    private static let fillers: Set<String> = ["candy", "hey", "hi", "please", "plz", "now", "just", "can", "you", "could",
                                               "abhi", "zara", "na", "yaar", "bhai", "ji", "कैंडी", "प्लीज", "अभी", "ज़रा", "जरा", "ना", "यार", "जी"]

    /// The command in `text`, or nil to send it to the agent. Yes and no only count while a permission is waiting.
    static func parse(_ text: String, permissionPending: Bool) -> VoiceCommand? {
        let words = normalize(text)
        guard !words.isEmpty, words.count <= maxWords else { return nil }
        for candidate in [words.joined(separator: " "), stripFillers(words).joined(separator: " ")] where !candidate.isEmpty {
            if let match = lookup(candidate, permissionPending: permissionPending) { return match }
        }
        return nil
    }

    /// A plain yes or no, for Candy's own questions ("Undo the last change?"). Nil when it's neither.
    static func answer(_ text: String) -> Bool? {
        switch parse(text, permissionPending: true) {
        case .approve: return true
        case .deny, .stop: return false
        default: return nil
        }
    }

    private static func lookup(_ phrase: String, permissionPending: Bool) -> VoiceCommand? {
        let order: [VoiceCommand] = permissionPending
            ? [.approve, .deny, .stop, .repeatLast, .readFull, .screenshotApp, .screenshotScreen, .status, .undo, .endCall]
            : [.stop, .repeatLast, .readFull, .screenshotApp, .screenshotScreen, .status, .undo, .endCall]
        // "Cancel" while a permission waits means "don't", not "stop the agent".
        if permissionPending && (phrase == "cancel" || phrase == "cancel that") { return .deny }
        for command in order where phrases[command]?.contains(phrase) == true { return command }
        return nil
    }

    private static func normalize(_ text: String) -> [String] {
        var cleaned = text.lowercased()
        for mark in [".", ",", "!", "?", "।", ";", ":", "\"", "…"] { cleaned = cleaned.replacingOccurrences(of: mark, with: " ") }
        cleaned = cleaned.replacingOccurrences(of: "'", with: "").replacingOccurrences(of: "’", with: "")
        return cleaned.split(whereSeparator: { $0.isWhitespace }).map(String.init)
    }

    private static func stripFillers(_ words: [String]) -> [String] {
        var list = words
        while let first = list.first, fillers.contains(first) { list.removeFirst() }
        while let last = list.last, fillers.contains(last) { list.removeLast() }
        return list
    }
}

// MARK: - Spoken summaries

extension CallScript {
    private static let codeFence = try! NSRegularExpression(pattern: #"```[\s\S]*?(```|$)"#)
    private static let inlineTicks = try! NSRegularExpression(pattern: #"`[^`]*`"#)
    private static let sayPrefix = try! NSRegularExpression(pattern: #"(?im)^\s*[*_]*SAY[*_]*\s*:\s*"#)
    private static let marks = try! NSRegularExpression(pattern: #"[*_#>|]+"#)
    private static let blanks = try! NSRegularExpression(pattern: #"\s+"#)

    /// The whole reply as plain speech: no code, no markdown, at most `limit` characters.
    static func readable(_ reply: String, limit: Int = 900, hindi: Bool = false) -> String {
        var text = reply
        for (regex, template) in [(codeFence, hindi ? " (code स्क्रीन पर है) " : " (code on screen) "), (inlineTicks, " "), (sayPrefix, ""), (marks, ""), (blanks, " ")] {
            text = regex.stringByReplacingMatches(in: text, range: NSRange(location: 0, length: (text as NSString).length), withTemplate: template)
        }
        text = text.trimmed()
        if text.isEmpty { return hindi ? "अभी पढ़ने को कुछ नहीं है।" : "There's nothing to read yet." }
        return shorten(text, to: limit)
    }

    /// One spoken line for a permission request, ending with the question.
    static func permissionQuestion(_ request: PermissionRequest, hindi: Bool = false) -> String {
        let what: String
        if let message = request.message?.nonBlank {
            what = message
        } else if hindi {
            let raw = request.resources.first ?? ""
            let target = fileName(raw)
            switch request.action.lowercased() {
            case "bash", "shell": what = raw.isEmpty ? "Agent एक command चलाना चाहता है।" : "Agent ये command चलाना चाहता है: \(raw)"
            case "edit", "write", "patch": what = target.isEmpty ? "Agent एक file बदलना चाहता है।" : "Agent \(target) edit करना चाहता है।"
            case "webfetch", "fetch": what = "Agent एक web page खोलना चाहता है।"
            default: what = target.isEmpty ? "Agent को \(request.action) की permission चाहिए।" : "Agent को \(target) पर \(request.action) की permission चाहिए।"
            }
        } else {
            let raw = request.resources.first ?? ""
            let target = fileName(raw)
            switch request.action.lowercased() {
            case "bash", "shell": what = raw.isEmpty ? "I want to run a command." : "I want to run: \(raw)"
            case "edit", "write", "patch": what = target.isEmpty ? "I want to change a file." : "I want to edit \(target)."
            case "webfetch", "fetch": what = "I want to open a web page."
            default: what = target.isEmpty ? "I need permission to \(request.action)." : "I need permission to \(request.action) \(target)."
            }
        }
        return shorten(what, to: 160) + (hindi ? " आगे बढ़ें? हाँ या ना बोलिए।" : " Should I go ahead? Say yes or no.")
    }

    /// What the agent is doing right now, from the newest tool call of the reply.
    static func status(_ reply: ChatMessage?, working: Bool, hindi: Bool = false) -> String {
        if hindi { return hindiStatus(reply, working: working) }
        guard working else { return "I'm not working on anything right now." }
        guard let tool = reply?.tools.last else { return "I'm thinking about it." }
        let input = tool.input.flatMap { JSON.object($0) }
        let file = (input?.str("filePath") ?? input?.str("path")).map(fileName)
        switch tool.name.lowercased() {
        case "bash", "shell": return "Running a command."
        case "edit", "patch", "multiedit": return file.map { "Editing \($0)." } ?? "Editing a file."
        case "write": return file.map { "Writing \($0)." } ?? "Writing a file."
        case "read": return file.map { "Reading \($0)." } ?? "Reading files."
        case "grep", "glob", "list", "find": return "Searching the code."
        case "webfetch", "websearch": return "Looking something up online."
        case "task": return "Working on a sub-task."
        case "todowrite", "todoread": return "Planning the steps."
        case "question": return "Waiting for your answer to a question."
        default: return "Using \(tool.name)."
        }
    }

    private static func hindiStatus(_ reply: ChatMessage?, working: Bool) -> String {
        guard working else { return CallLine.notWorking.text(hindi: true) }
        guard let tool = reply?.tools.last else { return "Agent अभी सोच रहा है।" }
        let input = tool.input.flatMap { JSON.object($0) }
        let file = (input?.str("filePath") ?? input?.str("path")).map(fileName)
        switch tool.name.lowercased() {
        case "bash", "shell": return "Agent एक command चला रहा है।"
        case "edit", "patch", "multiedit": return file.map { "Agent \($0) edit कर रहा है।" } ?? "Agent एक file edit कर रहा है।"
        case "write": return file.map { "Agent \($0) लिख रहा है।" } ?? "Agent एक file लिख रहा है।"
        case "read": return file.map { "Agent \($0) पढ़ रहा है।" } ?? "Agent files पढ़ रहा है।"
        case "grep", "glob", "list", "find": return "Agent code में ढूँढ रहा है।"
        case "webfetch", "websearch": return "Agent online कुछ देख रहा है।"
        case "task": return "Agent एक sub-task पर काम कर रहा है।"
        case "todowrite", "todoread": return "Agent steps plan कर रहा है।"
        case "question": return "Agent आपसे एक सवाल पूछ रहा है।"
        default: return "Agent \(tool.name) इस्तेमाल कर रहा है।"
        }
    }

    private static func fileName(_ path: String) -> String {
        let normalized = path.replacingOccurrences(of: "\\", with: "/")
        return normalized.split(separator: "/").last.map(String.init) ?? path
    }

    private static func shorten(_ text: String, to limit: Int) -> String {
        guard text.count > limit else { return text }
        let cut = String(text.prefix(limit))
        if let space = cut.range(of: " ", options: .backwards) { return String(cut[..<space.lowerBound]) + "…" }
        return cut + "…"
    }
}

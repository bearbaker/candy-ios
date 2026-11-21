import Foundation

// MARK: - Choosing a chat by voice

/// Spoken requests to change chats during a call: "what are my chats", "new chat in sweet shop",
/// "switch to the cart chat", "login wali chat kholo", and (when Candy asks) "continue".
enum ChatSwitch: Equatable {
    /// Stay in the chat Candy offered.
    case stay
    /// Read the recent chats.
    case list
    /// A new chat, in the named project (or the current one).
    case new(project: String?)
    /// A chat named by its title or project.
    case open(String)

    private static let maxWords = 9

    private static let stayPhrases: Set<String> = [
        "continue", "continue this", "continue that", "continue it", "same", "same chat", "same one", "this one", "this chat",
        "yes", "yeah", "yep", "ok", "okay", "sure", "carry on", "go on", "keep going", "that one", "the same",
        "haan", "han", "haa", "ha", "yahi", "yehi", "isi mein", "isme", "isi me", "wahi", "theek hai", "thik hai", "chalo",
        "हाँ", "हां", "यही", "इसी में", "वही", "ठीक है", "चलो",
    ]
    private static let listPhrases: Set<String> = [
        "what are my chats", "list my chats", "list chats", "list the chats", "my chats", "which chats", "show my chats",
        "read my chats", "what chats do i have", "chats", "other chats", "meri chats", "chats batao", "meri chats batao",
        "kaun si chats", "konsi chats", "kaun kaun si chats hai", "मेरी चैट्स", "चैट्स बताओ", "मेरी चैट्स बताओ",
    ]
    private static let newStarts: [[String]] = [
        ["start", "a", "new", "chat"], ["make", "a", "new", "chat"], ["open", "a", "new", "chat"], ["a", "new", "chat"],
        ["new", "chat"], ["new", "session"], ["naya", "chat"], ["nayi", "chat"], ["nai", "chat"], ["नई", "चैट"], ["नया", "चैट"],
    ]
    private static let openStarts: [[String]] = [
        ["switch", "to"], ["go", "to"], ["move", "to"], ["change", "to"], ["jump", "to"], ["go", "back", "to"],
    ]
    /// A named chat is at most this long ("the cart page one").
    private static let maxTargetWords = 5
    private static let hindiOpenEnds: [[String]] = [
        ["kholo"], ["khol", "do"], ["pe", "chalo"], ["par", "chalo"], ["mein", "chalo"], ["me", "chalo"], ["pe", "jao"], ["par", "jao"],
        ["खोलो"], ["पे", "चलो"], ["पर", "चलो"], ["में", "चलो"],
    ]
    private static let fillers: Set<String> = ["candy", "hey", "please", "the", "my", "to", "chat", "chats", "session", "one", "wala", "wali", "wale", "waala", "waali",
                                               "about", "project", "वाली", "वाला", "चैट"]

    static func parse(_ text: String) -> ChatSwitch? {
        let words = QuestionAnswer.words(text).filter { $0 != "candy" && $0 != "please" && $0 != "hey" }
        guard !words.isEmpty, words.count <= maxWords else { return nil }
        let joined = words.joined(separator: " ")
        if listPhrases.contains(joined) { return .list }
        for start in newStarts where words.starts(with: start) {
            var rest = Array(words.dropFirst(start.count))
            if let first = rest.first, ["in", "for", "on", "mein", "me", "में"].contains(first) { rest.removeFirst() }
            if let last = rest.last, ["mein", "me", "में"].contains(last) { rest.removeLast() }
            let project = clean(rest)
            return .new(project: project.isEmpty ? nil : project)
        }
        // "new chat" said Hindi-style, at the end: "sweet shop mein naya chat"
        for start in newStarts where words.count > start.count && Array(words.suffix(start.count)) == start {
            var rest = Array(words.dropLast(start.count))
            if let last = rest.last, ["mein", "me", "में", "in"].contains(last) { rest.removeLast() }
            let project = clean(rest)
            return .new(project: project.isEmpty ? nil : project)
        }
        if stayPhrases.contains(joined) { return .stay }
        for start in openStarts where words.starts(with: start) && words.count > start.count {
            let rest = Array(words.dropFirst(start.count))
            let target = clean(rest)
            if !target.isEmpty && rest.count <= maxTargetWords { return .open(target) }
        }
        // "open the cart chat" (it has to say chat, or it's a request for the agent)
        if words.first == "open", let last = words.last, ["chat", "session"].contains(last), words.count > 2 {
            let target = clean(Array(words.dropFirst()))
            if !target.isEmpty { return .open(target) }
        }
        for end in hindiOpenEnds where words.count > end.count && Array(words.suffix(end.count)) == end {
            let target = clean(Array(words.dropLast(end.count)))
            if !target.isEmpty { return .open(target) }
        }
        return nil
    }

    private static func clean(_ words: [String]) -> String {
        words.filter { !fillers.contains($0) }.joined(separator: " ")
    }
}

/// A chat Candy can switch to: its id, title and project folder.
struct ChatChoice: Equatable {
    var id: String
    var title: String
    var project: String
}

enum ChatPicker {
    private static let stopWords: Set<String> = ["the", "and", "for", "with", "chat", "chats", "one", "wala", "wali", "about", "that", "this", "fix", "add", "make"]

    /// The chat named in `heard`: a number from the list Candy read, or the best title/project match.
    /// Nil when nothing fits clearly.
    static func match(_ heard: String, in chats: [ChatChoice]) -> ChatChoice? {
        let words = QuestionAnswer.words(heard)
        guard !words.isEmpty, !chats.isEmpty else { return nil }
        if let numbers = QuestionAnswer.numbers(words, count: chats.count), numbers.count == 1,
           (1...chats.count).contains(numbers[0]) {
            return chats[numbers[0] - 1]
        }
        let said = Set(words.filter { $0.count >= 2 && !stopWords.contains($0) })
        guard !said.isEmpty else { return nil }
        // Score: words shared with the title count double; project folder words count once.
        let scores = chats.map { chat -> Int in
            let title = Set(QuestionAnswer.words(chat.title))
            let project = Set(QuestionAnswer.words(chat.project.replacingOccurrences(of: "-", with: " ").replacingOccurrences(of: "_", with: " ")))
            return said.intersection(title).count * 2 + said.intersection(project).count
        }
        guard let top = scores.max(), top > 0 else { return nil }
        let leaders = scores.indices.filter { scores[$0] == top }
        // Several equally good: the first (newest) one, only if the words named a project they share.
        if leaders.count > 1 {
            let projects = Set(leaders.map { chats[$0].project })
            return projects.count == 1 ? chats[leaders[0]] : nil
        }
        return chats[leaders[0]]
    }

    /// The project folder named in `heard`, from the folders of the given chats.
    static func project(_ heard: String, in chats: [ChatChoice]) -> String? {
        let said = Set(QuestionAnswer.words(heard))
        guard !said.isEmpty else { return nil }
        var best: (String, Int)?
        for folder in Set(chats.map(\.project)) where !folder.isEmpty {
            let words = Set(QuestionAnswer.words(folder.replacingOccurrences(of: "-", with: " ").replacingOccurrences(of: "_", with: " ")))
            let score = said.intersection(words).count
            if score > 0 && score > (best?.1 ?? 0) { best = (folder, score) }
        }
        return best?.0
    }
}

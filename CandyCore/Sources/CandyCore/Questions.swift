import Foundation

// MARK: - Agent questions

/// A question the agent asked with OpenCode's "question" tool. The server keeps it as a pending form
/// (GET api/session/:id/form) until it is answered or dismissed.
struct AgentQuestion: Identifiable, Equatable, Sendable {
    struct Option: Equatable, Sendable {
        var value: String
        var label: String
        var detail: String?

        /// The label without the agent's "(Recommended)" tag.
        var plainLabel: String { QuestionAnswer.untagged(label) }
        var recommended: Bool { label.range(of: "recommended", options: .caseInsensitive) != nil }
    }

    enum Kind: Equatable, Sendable {
        /// One of the options (or your own answer when `custom`).
        case pick
        /// Any number of the options.
        case pickMany
        case text
        case yesNo
        case number
    }

    struct Field: Identifiable, Equatable, Sendable {
        var key: String
        var title: String?
        var text: String
        var kind: Kind
        var options: [Option]
        /// Your own answer is allowed besides the options.
        var custom: Bool
        var id: String { key }

        /// What to show or say for a value: option labels instead of their values.
        func describe(_ value: QuestionValue) -> String {
            func label(_ v: String) -> String { options.first { $0.value == v }?.plainLabel ?? v }
            switch value {
            case .text(let v): return label(v)
            case .list(let list): return list.map(label).joined(separator: ", ")
            case .flag(let yes): return yes ? "yes" : "no"
            case .number(let n): return QuestionValue.format(n)
            }
        }
    }

    var id: String
    var sessionID: String
    var title: String
    var fields: [Field]
}

/// One answer, in the type the server expects for its field.
enum QuestionValue: Equatable, Sendable {
    case text(String)
    case list([String])
    case flag(Bool)
    case number(Double)

    var json: Any {
        switch self {
        case .text(let v): return v
        case .list(let v): return v
        case .flag(let v): return v
        case .number(let n): return n.rounded() == n && abs(n) < 1e15 ? Int(n) as Any : n as Any
        }
    }

    static func format(_ n: Double) -> String {
        n.rounded() == n && abs(n) < 1e15 ? String(Int(n)) : String(n)
    }

    /// The form reply body: `{"answer": {key: value}}`.
    static func reply(_ answers: [String: QuestionValue]) -> JSONObject {
        var answer: JSONObject = [:]
        for (key, value) in answers { answer[key] = value.json }
        return ["answer": answer]
    }
}

extension Mappers {
    /// Pending forms. Fields Candy can't show (links to open elsewhere) are left out.
    static func questions(_ root: JSONObject) -> [AgentQuestion] {
        root.objects("data").compactMap { form in
            guard let id = form.str("id") else { return nil }
            let fields: [AgentQuestion.Field] = form.objects("fields").compactMap { f in
                guard let key = f.str("key"), !flag(f["hidden"]) else { return nil }
                let options: [AgentQuestion.Option] = f.objects("options").compactMap { o in
                    guard let value = o.str("value") else { return nil }
                    return AgentQuestion.Option(value: value, label: o.str("label")?.nonBlank ?? value,
                                                detail: o.str("description")?.nonBlank)
                }
                let kind: AgentQuestion.Kind
                switch f.str("type") {
                case "multiselect": kind = .pickMany
                case "boolean": kind = .yesNo
                case "number", "integer": kind = .number
                case "string": kind = options.isEmpty ? .text : .pick
                default: return nil
                }
                let title = f.str("title")?.nonBlank
                return AgentQuestion.Field(
                    key: key,
                    title: title,
                    text: f.str("description")?.nonBlank ?? title ?? key,
                    kind: kind,
                    options: options,
                    custom: (kind == .pick || kind == .pickMany) && flag(f["custom"])
                )
            }
            guard !fields.isEmpty else { return nil }
            return AgentQuestion(id: id, sessionID: form.str("sessionID") ?? "",
                                 title: form.str("title")?.nonBlank ?? "Question", fields: fields)
        }
    }

    private static func flag(_ value: Any?) -> Bool {
        if let b = value as? Bool { return b }
        if let n = value as? NSNumber { return n.boolValue }
        return false
    }
}

// MARK: - Spoken answers

/// Turns what you said into an answer: "two", "option 2", "the second one", "doosra",
/// "दूसरा", the option's name, "the recommended one", or your own words.
enum QuestionAnswer {
    enum Heard: Equatable {
        /// A clear answer: send it.
        case value(QuestionValue)
        /// Your own words for a question that allows them: confirm before sending.
        case own(String)
        /// Not an answer (a number out of range, or no match and no own answers allowed).
        case none
    }

    static func match(_ heard: String, for field: AgentQuestion.Field) -> Heard {
        let spoken = heard.trimmed()
        guard !spoken.isEmpty else { return .none }
        switch field.kind {
        case .text:
            return .value(.text(spoken))
        case .yesNo:
            if let yes = VoiceCommand.answer(spoken) { return .value(.flag(yes)) }
            return .none
        case .number:
            if let n = Double(spoken.replacingOccurrences(of: ",", with: "")) { return .value(.number(n)) }
            if let found = numbers(words(spoken), count: Int.max), found.count == 1 { return .value(.number(Double(found[0]))) }
            return .none
        case .pick, .pickMany:
            break
        }

        let options = field.options
        let tokens = words(spoken)
        let many = field.kind == .pickMany

        if let found = numbers(tokens, count: options.count) {
            let unique = found.reduce(into: [Int]()) { if !$0.contains($1) { $0.append($1) } }
            guard unique.allSatisfy({ (1...max(options.count, 1)).contains($0) }), !options.isEmpty else { return .none }
            if many { return .value(.list(unique.map { options[$0 - 1].value })) }
            return unique.count == 1 ? .value(.text(options[unique[0] - 1].value)) : .none
        }
        if many, !tokens.isEmpty, tokens.allSatisfy({ everyWord.contains($0) }), tokens.contains(where: { everything.contains($0) }) {
            return .value(.list(options.map(\.value)))
        }
        let joined = tokens.joined(separator: " ")
        if recommendWords.contains(where: { joined.contains($0) }), let pick = options.firstIndex(where: \.recommended) {
            if many { return .value(.list([options[pick].value])) }
            return .value(.text(options[pick].value))
        }
        if many {
            // "redux and zustand", "1 aur 3"
            let chunks = split(tokens)
            if chunks.count > 1 {
                let picks = chunks.compactMap { chunk -> Int? in
                    if let n = numbers(chunk, count: options.count), n.count == 1, (1...options.count).contains(n[0]) { return n[0] - 1 }
                    return label(chunk, options: options)
                }
                if picks.count == chunks.count {
                    let unique = picks.reduce(into: [Int]()) { if !$0.contains($1) { $0.append($1) } }
                    return .value(.list(unique.map { options[$0].value }))
                }
            } else if let pick = label(tokens, options: options) {
                return .value(.list([options[pick].value]))
            }
        } else if let pick = label(tokens, options: options) {
            return .value(.text(options[pick].value))
        }
        if field.custom { return .own(spoken) }
        return .none
    }

    /// "Skip", "never mind", "chhodo": leave the question unanswered.
    static func isSkip(_ heard: String) -> Bool {
        skipPhrases.contains(words(heard).joined(separator: " "))
    }

    // MARK: Helpers

    static func untagged(_ label: String) -> String {
        label.replacingOccurrences(of: #"\s*[\(\[]\s*recommended\s*[\)\]]"#, with: "", options: [.regularExpression, .caseInsensitive])
            .replacingOccurrences(of: #"[*_`]+"#, with: "", options: .regularExpression)
            .trimmed()
    }

    private static let punctuation = try! NSRegularExpression(pattern: #"[^\p{L}\p{M}\p{N}\s]+"#)

    static func words(_ text: String) -> [String] {
        let lower = text.lowercased()
        let cleaned = punctuation.stringByReplacingMatches(in: lower, range: NSRange(location: 0, length: (lower as NSString).length), withTemplate: " ")
        return cleaned.split(whereSeparator: { $0.isWhitespace }).map(String.init)
    }

    private static let cardinals: [String: Int] = [
        "one": 1, "two": 2, "three": 3, "four": 4, "five": 5, "six": 6, "seven": 7, "eight": 8, "nine": 9, "ten": 10,
        "ek": 1, "do": 2, "teen": 3, "char": 4, "chaar": 4, "paanch": 5, "panch": 5, "chhe": 6, "che": 6, "chheh": 6,
        "saat": 7, "aath": 8, "nau": 9, "das": 10,
        "एक": 1, "दो": 2, "तीन": 3, "चार": 4, "पांच": 5, "पाँच": 5, "छह": 6, "छः": 6, "छे": 6, "सात": 7, "आठ": 8, "नौ": 9, "दस": 10,
    ]

    private static let ordinals: [String: Int] = [
        "first": 1, "second": 2, "third": 3, "fourth": 4, "fifth": 5, "sixth": 6, "seventh": 7, "eighth": 8, "ninth": 9, "tenth": 10,
        "1st": 1, "2nd": 2, "3rd": 3, "4th": 4, "5th": 5, "6th": 6, "7th": 7, "8th": 8, "9th": 9, "10th": 10,
        "pehla": 1, "pahla": 1, "pehli": 1, "pahli": 1, "pehle": 1, "pehlawala": 1,
        "doosra": 2, "dusra": 2, "doosri": 2, "dusri": 2, "doosre": 2, "dusre": 2,
        "teesra": 3, "tisra": 3, "teesri": 3, "tisri": 3, "teesre": 3,
        "chautha": 4, "chotha": 4, "chauthi": 4, "chothi": 4, "chauthe": 4,
        "paanchva": 5, "panchva": 5, "paanchvi": 5, "panchvi": 5, "paanchwa": 5,
        "पहला": 1, "पहली": 1, "पहले": 1, "दूसरा": 2, "दूसरी": 2, "दूसरे": 2, "तीसरा": 3, "तीसरी": 3, "तीसरे": 3,
        "चौथा": 4, "चौथी": 4, "चौथे": 4, "पांचवा": 5, "पांचवां": 5, "पाँचवाँ": 5, "पांचवी": 5, "पाँचवीं": 5,
    ]

    private static let lastWords: Set<String> = ["last", "aakhri", "akhri", "aakhiri", "आखिरी", "आख़िरी", "अंतिम"]

    /// Words that can surround a number without changing it: "option 2", "number two wala", "मुझे दूसरा चाहिए".
    private static let pointers: Set<String> = [
        "option", "options", "number", "no", "num", "the", "choice", "answer", "pick", "choose", "select", "take", "go", "with",
        "i", "want", "id", "like", "lets", "let", "use", "please", "candy", "is", "its", "it", "my", "a",
        "and", "or", "aur", "ya", "also", "bhi",
        "wala", "wali", "wale", "vala", "vali", "vale", "waala", "waali", "lo", "le", "lena", "karo", "kar", "chahiye",
        "mujhe", "hai", "bhai", "yaar", "ji", "wo", "woh", "vo", "vaala",
        "ऑप्शन", "आप्शन", "नंबर", "वाला", "वाली", "वाले", "लो", "ले", "करो", "चाहिए", "मुझे", "है", "जी", "यार", "और", "या", "भी", "वो",
    ]

    private static let everything: Set<String> = ["all", "everything", "both", "sab", "sabhi", "saare", "sare", "dono", "सब", "सभी", "सारे", "दोनों"]
    private static let everyWord: Set<String> = everything.union(["use", "go", "with", "i", "want", "of", "them", "the", "options", "pick", "select", "choose", "please", "karo", "lo", "le", "chahiye", "ke", "को", "चाहिए", "लो", "करो"])
    private static let recommendWords = ["recommend", "रिकमेंड", "रेकमेंड", "रिकमंड"]
    private static let conjunctions: Set<String> = ["and", "aur", "और", "plus"]

    private static let skipPhrases: Set<String> = [
        "skip", "skip it", "skip this", "skip that", "skip the question", "skip question", "never mind", "nevermind",
        "dismiss", "no answer", "skip karo", "chhodo", "chodo", "chhod do", "chod do", "rehne do", "rahne do", "jane do",
        "छोड़ो", "छोड़ दो", "रहने दो", "जाने दो", "स्किप", "स्किप करो",
    ]

    /// The numbers in an answer made only of numbers and filler words; nil when other words are in it.
    /// "last" counts as the last option, and "one" after an ordinal is dropped ("the second one").
    static func numbers(_ words: [String], count: Int) -> [Int]? {
        var found: [Int] = []
        var afterOrdinal = false
        for word in words {
            if word == "one" && afterOrdinal { afterOrdinal = false; continue }
            if let n = ordinals[word] { found.append(n); afterOrdinal = true; continue }
            if lastWords.contains(word) && count != Int.max { found.append(count); afterOrdinal = true; continue }
            afterOrdinal = false
            if let n = cardinals[word] ?? digits(word) { found.append(n); continue }
            if pointers.contains(word) { continue }
            return nil
        }
        return found.isEmpty ? nil : found
    }

    /// ASCII or Devanagari digits.
    private static func digits(_ word: String) -> Int? {
        var value = 0
        for scalar in word.unicodeScalars {
            let digit: UInt32
            switch scalar.value {
            case 0x30...0x39: digit = scalar.value - 0x30
            case 0x966...0x96F: digit = scalar.value - 0x966
            default: return nil
            }
            value = value * 10 + Int(digit)
            if value > 1000 { return nil }
        }
        return word.isEmpty ? nil : value
    }

    private static func split(_ words: [String]) -> [[String]] {
        var chunks: [[String]] = [[]]
        for word in words {
            if conjunctions.contains(word) { chunks.append([]) } else { chunks[chunks.count - 1].append(word) }
        }
        return chunks.filter { !$0.isEmpty }
    }

    private static let stopWords: Set<String> = ["the", "and", "for", "with", "use", "using", "one", "option", "wala", "wali", "karo", "mujhe", "chahiye"]

    /// The option named in `words`, if exactly one fits best.
    private static func label(_ words: [String], options: [AgentQuestion.Option]) -> Int? {
        let heard = words.joined(separator: " ")
        guard !heard.isEmpty else { return nil }
        let labels = options.map { Self.words($0.plainLabel).joined(separator: " ") }
        if let exact = labels.firstIndex(of: heard) { return exact }

        // The label inside what you said ("let's go with the dark theme"): the longest one wins.
        let inside = labels.indices.filter { !labels[$0].isEmpty && " \(heard) ".contains(" \(labels[$0]) ") }
        if let best = inside.max(by: { labels[$0].count < labels[$1].count }),
           inside.filter({ labels[$0].count == labels[best].count }).count == 1 {
            return best
        }
        // What you said inside one label ("zustand" for "Zustand store").
        if heard.count >= 3 {
            let containing = labels.indices.filter { " \(labels[$0]) ".contains(" \(heard) ") }
            if containing.count == 1 { return containing[0] }
        }
        // Most shared words, if that's at least half of the label.
        let said = Set(words.filter { $0.count >= 3 && !stopWords.contains($0) })
        guard !said.isEmpty else { return nil }
        let scores = labels.map { label -> (shared: Int, size: Int) in
            let own = Set(label.split(separator: " ").map(String.init).filter { $0.count >= 3 && !stopWords.contains($0) })
            return (own.intersection(said).count, own.count)
        }
        guard let top = scores.map({ $0.shared }).max(), top > 0 else { return nil }
        let leaders = scores.indices.filter { scores[$0].shared == top }
        guard leaders.count == 1, top * 2 >= scores[leaders[0]].size else { return nil }
        return leaders[0]
    }
}

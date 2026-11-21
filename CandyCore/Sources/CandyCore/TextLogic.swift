import Foundation

private extension String {
    func replacing(regex: NSRegularExpression, with template: String) -> String {
        regex.stringByReplacingMatches(in: self, range: NSRange(location: 0, length: (self as NSString).length), withTemplate: template)
    }
}

// MARK: - Call Candy prompts

/// Text helpers for "Call Candy": what is sent to the agent and what gets read aloud.
enum CallScript {
    private static let marker = "[Candy call] "
    private static let noteStart = "\n\n(I'm on a voice call"
    /// The language the agent should use in SAY lines, from the call voice.
    enum SayLanguage { case english, hinglish, hindi }

    private static func note(_ language: SayLanguage) -> String {
        noteStart + " and can't see the screen. Begin your reply with one line \"SAY: ...\": one short sentence " +
            "on what you'll do, or the answer if it's a quick question. If you then do any work, finish with a last line " +
            "\"SAY: ...\": one or two short sentences on the result. No code or file paths in SAY lines." +
            languageRule(language) +
            " If you need me to choose between options, ask with the question tool and keep the options short." +
            " Otherwise reply normally.)"
    }

    private static func languageRule(_ language: SayLanguage) -> String {
        switch language {
        case .english:
            return ""
        case .hinglish:
            return " Write SAY lines in the language I used: Hindi or Hinglish if I spoke Hindi, English if I spoke English." +
                " In SAY lines write Hindi words in Devanagari and English words in English letters."
        case .hindi:
            return " Write SAY lines in simple, natural Hindi. In SAY lines write Hindi words in Devanagari and technical English words in English letters."
        }
    }

    private static let say = try! NSRegularExpression(pattern: #"(?im)^\s*[*_]*SAY[*_]*\s*:\s*[*_]*\s*(.+?)\s*$"#)
    private static let codeBlock = try! NSRegularExpression(pattern: #"```[\s\S]*?(```|$)"#)
    private static let inlineCode = try! NSRegularExpression(pattern: #"`[^`]*`"#)
    private static let markdown = try! NSRegularExpression(pattern: #"[*_#>]+"#)
    private static let spaces = try! NSRegularExpression(pattern: #"\s+"#)
    private static let sentenceBreak = try! NSRegularExpression(pattern: #"(?<=[.!?।])\s+"#)
    private static let maxSpoken = 280

    static func prompt(_ heard: String, language: SayLanguage) -> String {
        marker + heard.trimmed() + note(language)
    }

    static func prompt(_ heard: String, devanagari: Bool = false) -> String {
        prompt(heard, language: devanagari ? .hinglish : .english)
    }

    /// What the user said, if `userText` is a call turn; nil for normal messages.
    static func heardText(_ userText: String) -> String? {
        guard userText.hasPrefix(marker) else { return nil }
        return String(userText.dropFirst(marker.count)).substring(before: noteStart).trimmed()
    }

    /// Every SAY line in a reply, cleaned for speaking.
    static func sayLines(_ reply: String) -> [String] {
        let ns = reply as NSString
        return say.matches(in: reply, range: NSRange(location: 0, length: ns.length)).compactMap { match in
            guard match.range(at: 1).location != NSNotFound else { return nil }
            return clip(ns.substring(with: match.range(at: 1)).replacing(regex: markdown, with: "").trimmed()).nonBlank
        }
    }

    /// The first SAY line of a reply that is still streaming, once that line is complete:
    /// a line break follows it, or `complete` says the text has moved on (a tool started, the reply ended).
    static func openingLine(_ reply: String, complete: Bool = false) -> String? {
        let ns = reply as NSString
        guard let match = say.firstMatch(in: reply, range: NSRange(location: 0, length: ns.length)),
              match.range(at: 1).location != NSNotFound else { return nil }
        let lineEnd = match.range(at: 1).location + match.range(at: 1).length
        let lineDone = complete || ns.substring(from: lineEnd).contains("\n")
        guard lineDone else { return nil }
        return clip(ns.substring(with: match.range(at: 1)).replacing(regex: markdown, with: "").trimmed()).nonBlank
    }

    private static let sayStart = try! NSRegularExpression(pattern: #"(?im)^[ \t]*[*_]*SAY[*_]*[ \t]*:[ \t]*"#)

    /// The first SAY line while it is still streaming: its text so far (markdown removed) and whether it's complete.
    /// Nil until "SAY:" has appeared. The text only grows, so it can be read aloud piece by piece.
    static func growingOpening(_ reply: String, complete: Bool = false) -> (text: String, done: Bool)? {
        let ns = reply as NSString
        guard let match = sayStart.firstMatch(in: reply, range: NSRange(location: 0, length: ns.length)) else { return nil }
        let rest = ns.substring(from: match.range.location + match.range.length)
        let lineEnd = rest.firstIndex(of: "\n")
        let line = lineEnd.map { String(rest[..<$0]) } ?? rest
        var text = String(line.replacing(regex: markdown, with: "").drop(while: { $0.isWhitespace }))
        var done = complete || lineEnd != nil
        if done { text = text.trimmed() }
        if text.count >= maxSpoken {
            text = clip(text)
            done = true
        }
        return (text, done)
    }

    /// The part of a growing line that is safe to read now: up to the last space, or all of it when done.
    static func stablePart(_ text: String, done: Bool) -> String {
        if done { return text }
        guard let space = text.lastIndex(where: { $0.isWhitespace }) else { return "" }
        return String(text[...space])
    }

    /// Whether what the mic heard while Candy was talking is you talking over it, and not Candy's own voice:
    /// at least two words that aren't in the line being read, or a plain "stop".
    static func isBargeIn(_ heard: String, over speaking: String) -> Bool {
        let words = QuestionAnswer.words(heard)
        guard !words.isEmpty else { return false }
        let own = Set(QuestionAnswer.words(speaking))
        let fresh = words.filter { !own.contains($0) }
        if fresh.count >= 2 { return true }
        return !fresh.isEmpty && VoiceCommand.parse(heard, permissionPending: false) == .stop
    }

    /// What to say when the agent finishes. `opened` is the opening line already spoken, if any:
    /// then only a different, final SAY line is read (nil means nothing more to say).
    static func closingLine(_ reply: String, opened: String?) -> String? {
        let lines = sayLines(reply)
        guard let opened else { return lines.last ?? spoken(reply) }
        if lines.count > 1, let last = lines.last, last != opened { return last }
        // No closing SAY line: read the start of the rest of the reply rather than staying quiet.
        let rest = say.stringByReplacingMatches(in: reply, range: NSRange(location: 0, length: (reply as NSString).length), withTemplate: "")
        guard let summary = summary(rest), summary != opened else { return nil }
        return summary
    }

    /// The short line to read aloud: the reply's SAY line, or its first sentences without code.
    static func spoken(_ reply: String) -> String {
        if let first = sayLines(reply).first { return first }
        return summary(reply) ?? "Done. The details are on the screen."
    }

    /// The first two sentences of a reply without code or markdown; nil when nothing readable is left.
    static func summary(_ reply: String) -> String? {
        let stripped = reply
            .replacing(regex: codeBlock, with: " ")
            .replacing(regex: inlineCode, with: " ")
            .replacing(regex: markdown, with: "")
        let plain = stripped
            .components(separatedBy: "\n")
            .map { line -> String in
                let t = line.trimmed()
                return t.hasPrefix("- ") ? String(t.dropFirst(2)) : t
            }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
            .replacing(regex: spaces, with: " ")
            .trimmed()
        if plain.isEmpty { return nil }

        // Split after sentence punctuation, keep the first two sentences.
        let pns = plain as NSString
        var sentences: [String] = []
        var start = 0
        for m in sentenceBreak.matches(in: plain, range: NSRange(location: 0, length: pns.length)) {
            sentences.append(pns.substring(with: NSRange(location: start, length: m.range.location - start)))
            start = m.range.location + m.range.length
        }
        sentences.append(pns.substring(from: start))
        return clip(sentences.prefix(2).joined(separator: " "))
    }

    private static func clip(_ text: String) -> String {
        guard text.count > maxSpoken else { return text }
        let cut = String(text.prefix(maxSpoken))
        if let space = cut.range(of: " ", options: .backwards) {
            return String(cut[..<space.lowerBound]) + "…"
        }
        return cut + "…"
    }
}

// MARK: - Dictation

/// A draft plus its caret/selection, in UTF-16 offsets (what UITextView uses).
struct DraftValue: Equatable {
    var text: String
    var selection: NSRange

    init(_ text: String = "", selection: NSRange? = nil) {
        self.text = text
        self.selection = selection ?? NSRange(location: (text as NSString).length, length: 0)
    }
}

enum Dictation {
    /// Insert at the caret (or replace a selection) without changing the rest of a draft.
    static func insert(_ transcript: String, into draft: DraftValue) -> DraftValue {
        let spoken = transcript.trimmed()
        if spoken.isEmpty { return draft }
        let ns = draft.text as NSString
        let length = ns.length
        let start = min(max(draft.selection.location, 0), length)
        let end = min(max(draft.selection.location + draft.selection.length, start), length)
        let before = ns.substring(to: start)
        let after = ns.substring(from: end)

        var prefix = ""
        if let last = before.last, !last.isWhitespace, !"([{/".contains(last) { prefix = " " }
        var suffix = ""
        if let first = after.first, !first.isWhitespace, !".,!?;:)]}/".contains(first) { suffix = " " }

        let insert = prefix + spoken + suffix
        let caret = (before as NSString).length + (insert as NSString).length
        return DraftValue(before + insert + after, selection: NSRange(location: caret, length: 0))
    }

    /// Joins transcript pieces with one space.
    static func join(_ left: String, _ right: String) -> String {
        [left.trimmed(), right.trimmed()].filter { !$0.isEmpty }.joined(separator: " ")
    }

    /// Logarithmic microphone meter (0…1); silence stays at zero, normal speech is visible.
    static func level(_ samples: [Float]) -> Float {
        guard !samples.isEmpty else { return 0 }
        let rms = sqrt(samples.reduce(0.0) { $0 + Double($1) * Double($1) } / Double(samples.count))
        guard rms > 0 else { return 0 }
        return Float(min(max((20 * log10(rms) + 55) / 55, 0), 1))
    }

    /// Normalized floats to little-endian 16-bit PCM (Sarvam's `linear16`).
    static func pcm16(_ samples: [Float]) -> Data {
        var data = Data(capacity: samples.count * 2)
        for sample in samples {
            let v = Int16(max(-1, min(1, sample)) * 32767)
            data.append(UInt8(truncatingIfNeeded: v))
            data.append(UInt8(truncatingIfNeeded: v >> 8))
        }
        return data
    }
}

// MARK: - Sarvam transcript

/// Live transcript keyed by Sarvam's utterance index: finals replace partials.
final class SarvamTranscript: @unchecked Sendable {
    private let lock = NSLock()
    private var finals: [Int: String] = [:]
    private var partials: [Int: String] = [:]

    func partial(_ index: Int, _ text: String) {
        lock.lock(); defer { lock.unlock() }
        if finals[index] == nil { partials[index] = text }
    }

    func final(_ index: Int, _ text: String) {
        lock.lock(); defer { lock.unlock() }
        finals[index] = text
        partials[index] = nil
    }

    func clear() {
        lock.lock(); defer { lock.unlock() }
        finals.removeAll(); partials.removeAll()
    }

    /// Something was said and every utterance so far is final: nothing is still being transcribed.
    var settled: Bool {
        lock.lock(); defer { lock.unlock() }
        return !finals.isEmpty && partials.values.allSatisfy { $0.trimmed().isEmpty }
    }

    var text: String {
        lock.lock(); defer { lock.unlock() }
        var all = partials
        for (k, v) in finals { all[k] = v }
        return all.keys.sorted().reduce("") { Dictation.join($0, all[$1] ?? "") }
    }

    static func friendlyError(code: String?, status: Int?, message: String?) -> String {
        if status == 401 || status == 403 || code == "invalid_api_key_error" {
            return "Sarvam rejected the API key. Check it in Settings → Voice input."
        }
        if code == "insufficient_quota_error" { return "Your Sarvam credits are used up. Top up at dashboard.sarvam.ai." }
        if status == 429 || code == "rate_limit_exceeded_error" { return "Sarvam is busy. Please try again in a moment." }
        return "Sarvam speech stopped\(message.map { ": \($0)" } ?? ""). Please try again."
    }

    /// `turnSilenceMs` shortens how long a pause has to be before Sarvam closes an utterance (default 1000 ms).
    static func url(script: String, turnSilenceMs: Int? = nil) -> URL {
        var c = URLComponents()
        c.scheme = "wss"
        c.host = "api.sarvam.ai"
        c.path = "/speech-to-text-realtime/ws"
        c.queryItems = [
            URLQueryItem(name: "language_code", value: "auto"),
            URLQueryItem(name: "model", value: "saaras:v3-realtime"),
            URLQueryItem(name: "mode", value: script),
            URLQueryItem(name: "encoding", value: "linear16"),
            URLQueryItem(name: "sample_rate", value: "16000"),
            URLQueryItem(name: "prompt", value: "Dictating a message to a coding assistant: code, bug, function, API, file, commit, GitHub, test, build, error."),
        ]
        if let turnSilenceMs { c.queryItems?.append(URLQueryItem(name: "silence_duration_ms", value: String(turnSilenceMs))) }
        return c.url!
    }

    static let scriptMixed = "codemix"
    static let scriptRoman = "translit"
}

// MARK: - Voice modes

/// `live` modes stream text while you speak. iOS uses Apple's speech recognizer
/// where Android used Google's, and Sarvam for Hinglish on both.
enum VoiceMode: String, CaseIterable, Identifiable {
    case sarvamHinglish = "sarvam-hinglish"
    case appleEnglishIndia = "apple-en-in"
    case appleHindi = "apple-hi-in"
    case englishOnDevice = "english-on-device"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .sarvamHinglish: return "Hinglish · Sarvam"
        case .appleEnglishIndia: return "English (India) · Apple"
        case .appleHindi: return "Hindi · Apple"
        case .englishOnDevice: return "English · on this iPhone"
        }
    }

    var hint: String {
        switch self {
        case .sarvamHinglish: return "Live, best for Hinglish. Free daily minutes, or unlimited with your own Sarvam key."
        case .appleEnglishIndia: return "Live, fast and accurate. Uses Apple speech."
        case .appleHindi: return "Live Hindi and Hinglish. Uses Apple speech."
        case .englishOnDevice: return "Live, audio never leaves the phone. English only."
        }
    }

    var sarvam: Bool { self == .sarvamHinglish }

    /// Locale for Apple's recognizer.
    var locale: String {
        switch self {
        case .sarvamHinglish, .appleEnglishIndia: return "en-IN"
        case .appleHindi: return "hi-IN"
        case .englishOnDevice: return "en-US"
        }
    }

    var onDeviceOnly: Bool { self == .englishOnDevice }
}

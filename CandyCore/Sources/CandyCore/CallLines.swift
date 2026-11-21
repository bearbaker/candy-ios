import Foundation

// MARK: - Candy's own lines

/// What Candy says on a call, in English or in Hindi (for the Hindi and Hinglish Sarvam voices).
/// Hindi lines avoid first-person gendered verbs, so they suit both the female and the male voice.
enum CallLine: Equatable {
    case greeting, sendFailed, stopped, notWorking, nothingSaidYet
    case approved, denied, nothingToApprove, waitForApproval
    case stillWorkingUndo, undoQuestion, keeping, bye, sayYesOrNo, chatClosed
    case somethingWrong(String), noReply, queued
    case shotAskedAgent, shotReady, shotBlack, shotAppNotRunning, shotBlocked, shotFailed(String), pcUnreachable
    case answered(String), confirmOwn(String), didntCatch(options: Int), questionWait, questionSkipped, answeredOnScreen
    /// A short "okay" right after you finish talking, so the agent's thinking time isn't silence. Cycles through a few.
    case ack(Int)
    // Choosing and switching chats.
    case chooseChat(String), stayInChat(String), chatList([String]), switchedChat(String), newChat(String)
    case chatNotFound, noChats

    static let ackCount = 4

    func text(hindi: Bool) -> String {
        hindi ? hindiText : englishText
    }

    private var englishText: String {
        switch self {
        case .greeting: return "Hi, it's Candy. What should we build?"
        case .sendFailed: return "Sorry, I couldn't send that. Please try again."
        case .stopped: return "Stopped."
        case .notWorking: return "I'm not working on anything right now."
        case .nothingSaidYet: return "I haven't said anything yet."
        case .approved: return "Okay, going ahead."
        case .denied: return "Okay, I told it no."
        case .nothingToApprove: return "There's nothing waiting for your approval."
        case .waitForApproval: return "I'll wait. You can approve it on the screen."
        case .stillWorkingUndo: return "I'm still working. Say stop first, then undo."
        case .undoQuestion: return "Undo the last change? Say yes or no."
        case .keeping: return "Okay, keeping it."
        case .bye: return "Bye!"
        case .sayYesOrNo: return "Please say yes or no."
        case .chatClosed: return "The chat closed."
        case .somethingWrong(let detail): return "Something went wrong. " + detail
        case .noReply: return "I didn't get a reply. Please check the chat."
        case .queued: return "Got it. I'll send that when I'm done."
        case .shotAskedAgent: return "I asked the agent to take the screenshot."
        case .shotReady: return "The screenshot is in the chat."
        case .shotBlack: return "It came back black. Your PC may be locked or asleep."
        case .shotAppNotRunning: return "Your app isn't running, so I asked the agent to start it and take the screenshot."
        case .shotBlocked: return "Your antivirus blocked the quick screenshot, so I asked the agent to take it."
        case .shotFailed(let detail): return "The screenshot failed. " + detail
        case .pcUnreachable: return "I can't reach your PC."
        case .answered(let answer): return "Okay, \(answer)."
        case .confirmOwn(let answer): return "You said: \(answer). Should I send that?"
        case .didntCatch(let options):
            return options > 0 ? "Sorry, I didn't catch that. Say a number from 1 to \(options)." : "Sorry, I didn't catch that. Please say it again."
        case .questionWait: return "I'll wait. You can answer on the screen."
        case .questionSkipped: return "Okay, I skipped the question."
        case .answeredOnScreen: return "Got your answer from the screen."
        case .ack(let n): return ["Okay.", "Hmm, okay.", "Got it.", "Sure, one sec."][((n % Self.ackCount) + Self.ackCount) % Self.ackCount]
        case .chooseChat(let title): return "Hi, it's Candy. Continue “\(title)”, or another chat?"
        case .stayInChat(let title): return "Okay, continuing “\(title)”. What should we do?"
        case .chatList(let titles):
            let items = titles.enumerated().map { "\($0.offset + 1): \($0.element)." }.joined(separator: " ")
            return "Your recent chats. \(items) Say a number or a name, or new chat."
        case .switchedChat(let title): return "Okay, now in “\(title)”. What should we do?"
        case .newChat(let project): return "New chat in \(project). What should we build?"
        case .chatNotFound: return "I couldn't find that chat. Say a chat name, a number, or new chat."
        case .noChats: return "There are no other chats yet. Say new chat to start one."
        }
    }

    private var hindiText: String {
        switch self {
        case .greeting: return "हाय, मैं Candy. बताइए, आज क्या बनाएँ?"
        case .sendFailed: return "माफ़ कीजिए, ये भेजा नहीं जा सका। फिर से बोलिए।"
        case .stopped: return "रोक दिया।"
        case .notWorking: return "अभी कोई काम नहीं चल रहा।"
        case .nothingSaidYet: return "मैंने अभी तक कुछ नहीं कहा।"
        case .approved: return "ठीक है, आगे बढ़ते हैं।"
        case .denied: return "ठीक है, मना कर दिया।"
        case .nothingToApprove: return "अभी कोई approval बाकी नहीं है।"
        case .waitForApproval: return "ठीक है, रुकते हैं। आप स्क्रीन पर approve कर सकते हैं।"
        case .stillWorkingUndo: return "काम अभी चल रहा है। पहले stop बोलिए, फिर undo।"
        case .undoQuestion: return "आख़िरी बदलाव undo करें? हाँ या ना बोलिए।"
        case .keeping: return "ठीक है, जैसा है वैसा रहने देते हैं।"
        case .bye: return "बाय!"
        case .sayYesOrNo: return "हाँ या ना बोलिए।"
        case .chatClosed: return "चैट बंद हो गई।"
        case .somethingWrong(let detail): return "कुछ गड़बड़ हो गई। " + detail
        case .noReply: return "कोई जवाब नहीं आया। चैट चेक कर लीजिए।"
        case .queued: return "ठीक है। ये काम ख़त्म होते ही भेज देंगे।"
        case .shotAskedAgent: return "Screenshot के लिए agent को बोल दिया है।"
        case .shotReady: return "Screenshot चैट में आ गया है।"
        case .shotBlack: return "Screenshot काला आया। शायद PC lock है या sleep में है।"
        case .shotAppNotRunning: return "आपका app चल नहीं रहा, तो agent को उसे चलाकर screenshot लेने को बोल दिया है।"
        case .shotBlocked: return "Antivirus ने quick screenshot रोक दिया, तो agent को बोल दिया है।"
        case .shotFailed(let detail): return "Screenshot नहीं हो पाया। " + detail
        case .pcUnreachable: return "आपके PC से connect नहीं हो पा रहा।"
        case .answered(let answer): return "ठीक है, \(answer)।"
        case .confirmOwn(let answer): return "आपने कहा: \(answer)। यही भेजें?"
        case .didntCatch(let options):
            return options > 0 ? "समझ नहीं आया। 1 से \(options) तक कोई नंबर बोलिए।" : "समझ नहीं आया। फिर से बोलिए।"
        case .questionWait: return "ठीक है, आप स्क्रीन पर जवाब दे सकते हैं।"
        case .questionSkipped: return "ठीक है, सवाल छोड़ दिया।"
        case .answeredOnScreen: return "स्क्रीन से जवाब मिल गया।"
        case .ack(let n): return ["ठीक है।", "हम्म, ठीक है।", "अच्छा।", "एक सेकंड।"][((n % Self.ackCount) + Self.ackCount) % Self.ackCount]
        case .chooseChat(let title): return "हाय, मैं Candy. “\(title)” में ही आगे बढ़ें, या कोई और चैट?"
        case .stayInChat(let title): return "ठीक है, “\(title)” में ही। बताइए, क्या करना है?"
        case .chatList(let titles):
            let items = titles.enumerated().map { "\($0.offset + 1): \($0.element)।" }.joined(separator: " ")
            return "आपकी हाल की चैट्स। \(items) नंबर या नाम बोलिए, या new chat।"
        case .switchedChat(let title): return "ठीक है, अब “\(title)” में। बताइए, क्या करना है?"
        case .newChat(let project): return "\(project) में नई चैट। बताइए, क्या बनाएँ?"
        case .chatNotFound: return "वो चैट नहीं मिली। चैट का नाम, नंबर या new chat बोलिए।"
        case .noChats: return "अभी कोई और चैट नहीं है। नई चैट के लिए new chat बोलिए।"
        }
    }
}

// MARK: - Reading questions aloud

extension CallScript {
    /// How many options are read out; the rest are on the screen.
    static let spokenOptions = 8

    /// The question, its numbered options and how to answer, e.g.
    /// "Which store should I use? Option 1: Zustand, recommended. Option 2: Redux. Say a number, or your own answer."
    static func question(_ field: AgentQuestion.Field, number: Int, of total: Int, hindi: Bool) -> String {
        var parts: [String] = []
        if total > 1 { parts.append(hindi ? "सवाल \(number), कुल \(total) में से।" : "Question \(number) of \(total).") }
        let asked = readable(field.text, limit: 220)
        parts.append(["?", ".", "!", "।", "…"].contains(where: { asked.hasSuffix($0) }) ? asked : asked + ".")
        switch field.kind {
        case .pick, .pickMany:
            let shown = field.options.prefix(spokenOptions)
            for (index, option) in shown.enumerated() {
                let label = readable(option.plainLabel, limit: 80)
                let tag = option.recommended ? ", recommended" : ""
                parts.append(hindi ? "ऑप्शन \(index + 1): \(label)\(tag)।" : "Option \(index + 1): \(label)\(tag).")
            }
            let more = field.options.count - shown.count
            if more > 0 { parts.append(hindi ? "बाकी \(more) ऑप्शन स्क्रीन पर हैं।" : "\(more) more on the screen.") }
            let many = field.kind == .pickMany
            if hindi {
                parts.append((many ? "एक या ज़्यादा नंबर बोलिए" : "नंबर बोलिए") + (field.custom ? ", या अपना जवाब।" : "।"))
            } else {
                parts.append((many ? "Say one or more numbers" : "Say a number") + (field.custom ? ", or your own answer." : "."))
            }
        case .yesNo: parts.append(hindi ? "हाँ या ना बोलिए।" : "Say yes or no.")
        case .number: parts.append(hindi ? "एक नंबर बोलिए।" : "Say a number.")
        case .text: parts.append(hindi ? "अपना जवाब बोलिए।" : "Say your answer.")
        }
        return parts.joined(separator: " ")
    }
}

// MARK: - Call timing

/// How long one call turn took, for the small readout on the call screen.
struct CallTiming: Equatable {
    /// You stopped talking → your words were ready.
    var transcript: TimeInterval?
    /// Your words were sent → the agent's first spoken line started arriving.
    var agent: TimeInterval?
    /// The line was handed to the voice → its first sound.
    var voice: TimeInterval?
    /// You stopped talking → Candy's answer started playing.
    var total: TimeInterval?

    var summary: String? {
        var parts: [String] = []
        if let transcript { parts.append("words \(Self.seconds(transcript))") }
        if let agent { parts.append("agent \(Self.seconds(agent))") }
        if let voice { parts.append("voice \(Self.seconds(voice))") }
        guard !parts.isEmpty else { return nil }
        let head = total.map { "Reply in \(Self.seconds($0))" }
        return ([head].compactMap { $0 } + [parts.joined(separator: " · ")]).joined(separator: ": ")
    }

    static func seconds(_ value: TimeInterval) -> String {
        String(format: "%.1fs", max(0, value))
    }
}

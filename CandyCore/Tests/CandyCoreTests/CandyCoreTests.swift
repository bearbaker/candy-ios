import XCTest
@testable import CandyCore

final class PairingTests: XCTestCase {
    func testQrJsonPicksAllUrls() {
        let t = Pairing.parse(#"{"code":"AB12","urls":["http://192.168.1.5:4096/","http://10.0.0.2:4096","ftp://x"]}"#, fallbackBaseUrl: "")
        XCTAssertEqual(t.code, "AB12")
        XCTAssertEqual(t.baseUrl, "http://192.168.1.5:4096")
        XCTAssertEqual(t.candidates, ["http://192.168.1.5:4096", "http://10.0.0.2:4096"])
    }

    func testFullLink() {
        let t = Pairing.parse("http://host:49374/auth/connect/AB12CD?x=1", fallbackBaseUrl: "ignored")
        XCTAssertEqual(t.baseUrl, "http://host:49374")
        XCTAssertEqual(t.code, "AB12CD")
    }

    func testBareCodeUsesAddressField() {
        let t = Pairing.parse(" XY99 ", fallbackBaseUrl: " http://pc:4096 ")
        XCTAssertEqual(t.baseUrl, "http://pc:4096")
        XCTAssertEqual(t.code, "XY99")
    }

    func testPlainAddress() {
        let t = Pairing.parse("https://pc.tail.ts.net", fallbackBaseUrl: "")
        XCTAssertEqual(t.baseUrl, "https://pc.tail.ts.net")
        XCTAssertNil(t.code)
    }

    func testEmptyFallsBack() {
        XCTAssertEqual(Pairing.parse("  ", fallbackBaseUrl: "http://a").baseUrl, "http://a")
    }

    func testNormalizeAndAuth() {
        XCTAssertEqual(ServerAddress.normalize("192.168.1.5:4096"), "http://192.168.1.5:4096/")
        XCTAssertEqual(ServerAddress.normalize("https://x/"), "https://x/")
        XCTAssertEqual(ServerAddress.basicAuth("secret"), "Basic b3BlbmNvZGU6c2VjcmV0")
        XCTAssertNil(ServerAddress.basicAuth(" "))
    }
}

final class MappingTests: XCTestCase {
    func testSessionUnwrapsData() {
        let json = JSON.object(#"{"data":{"id":"s1","title":"","time":{"created":5,"updated":9},"cost":0.5,"location":{"directory":"C:\\p\\candy"},"model":{"providerID":"anthropic","id":"claude"}}}"#)!
        let s = Mappers.session(json)
        XCTAssertEqual(s.id, "s1")
        XCTAssertEqual(s.title, "New session")
        XCTAssertEqual(s.updated, 9)
        XCTAssertEqual(s.directory, "C:\\p\\candy")
        XCTAssertEqual(s.model, "anthropic/claude")
        XCTAssertEqual(s.cost, 0.5)
    }

    func testAssistantMessageParts() {
        let json = JSON.object(#"""
        {"data":[
          {"id":"m2","type":"assistant","time":{"created":2},"finish":"stop","content":[
            {"type":"reasoning","text":"think"},
            {"type":"text","text":"Hello "},
            {"type":"tool","id":"t1","name":"bash","state":{"status":"completed","input":{"command":"ls"},"content":[{"type":"text","text":"a\nb"}]}},
            {"type":"text","text":"world"}]},
          {"id":"m1","type":"user","text":"hi","time":{"created":1}},
          {"id":"m3","type":"mystery"}
        ]}
        """#)!
        let messages = Mappers.messages(json)
        XCTAssertEqual(messages.map(\.id), ["m1", "m2"])
        let a = messages[1]
        XCTAssertEqual(a.text, "Hello world")
        XCTAssertEqual(a.reasoning, "think")
        XCTAssertTrue(a.finished)
        XCTAssertEqual(a.tools.first?.input, #"{"command":"ls"}"#)
        XCTAssertEqual(a.tools.first?.output, "a\nb")
    }

    func testUnfinishedAssistant() {
        let m = Mappers.message(["id": "x", "type": "assistant"])!
        XCTAssertFalse(m.finished)
    }

    func testProjectsBareArrayDedupAndArchived() {
        let json = JSON.parse(#"""
        [{"id":"a","directory":"C:\\Work\\Candy","time":{"active":5}},
         {"id":"b","directory":"c:/work/candy/","time":{"active":9}},
         {"id":"c","worktree":"/home/me/old","time":{"archived":1}},
         {"id":"d","canonical":"/home/me/new","name":"New One","time":{"updated":7}}]
        """#)
        let projects = Mappers.projects(json)
        XCTAssertEqual(projects.map(\.id), ["d", "a"])
        XCTAssertEqual(projects[1].name, "Candy")
    }

    func testProjectsFromSessions() {
        let s = [
            Session(id: "1", title: "", directory: "/a/x", created: 0, updated: 1, cost: 0),
            Session(id: "2", title: "", directory: "/A/X/", created: 0, updated: 5, cost: 0),
            Session(id: "3", title: "", directory: nil, created: 0, updated: 9, cost: 0),
        ]
        let p = Mappers.projectsFromSessions(s)
        XCTAssertEqual(p.count, 1)
        XCTAssertEqual(p[0].directory, "/A/X/")
    }
}

final class TextTests: XCTestCase {
    func testScreenshotPrompts() {
        let path = Screenshots.newPath(.screen, now: 42)
        XCTAssertEqual(path, ".candy/shots/42-screen.png")
        XCTAssertEqual(Screenshots.requestKind(Screenshots.prompt(.screen, path: path)), .screen)
        XCTAssertNil(Screenshots.requestKind("hello"))
        XCTAssertEqual(Screenshots.paths(in: "saved .candy\\shots\\1-app.png and .candy/shots/1-app.png, .candy/shots/2.png"),
                       [".candy/shots/1-app.png", ".candy/shots/2.png"])
    }

    func testCallScript() {
        let prompt = CallScript.prompt("  add a button ")
        XCTAssertEqual(CallScript.heardText(prompt), "add a button")
        XCTAssertNil(CallScript.heardText("normal"))
        XCTAssertEqual(CallScript.spoken("**SAY:** Done, it works.\n\nDetails here."), "Done, it works.")
        XCTAssertEqual(CallScript.spoken("First one. Second one! Third one."), "First one. Second one!")
        XCTAssertEqual(CallScript.spoken("```\ncode\n```"), "Done. The details are on the screen.")
        XCTAssertTrue(CallScript.spoken(String(repeating: "word ", count: 100)).hasSuffix("…"))
    }

    func testDictationInsert() {
        var d = DraftValue("fix the", selection: nil)
        d = Dictation.insert("login bug", into: d)
        XCTAssertEqual(d.text, "fix the login bug")
        XCTAssertEqual(d.selection.location, ("fix the login bug" as NSString).length)

        let mid = DraftValue("helloworld", selection: NSRange(location: 5, length: 0))
        XCTAssertEqual(Dictation.insert("big", into: mid).text, "hello big world")

        let punct = DraftValue("(.", selection: NSRange(location: 1, length: 0))
        XCTAssertEqual(Dictation.insert("x", into: punct).text, "(x.")

        let sel = DraftValue("a REPLACE b", selection: NSRange(location: 2, length: 7))
        XCTAssertEqual(Dictation.insert("new", into: sel).text, "a new b")
    }

    func testPcmAndLevel() {
        XCTAssertEqual([UInt8](Dictation.pcm16([1, -1, 0])), [0xFF, 0x7F, 0x01, 0x80, 0, 0])
        XCTAssertEqual(Dictation.level([]), 0)
        XCTAssertEqual(Dictation.level([0, 0]), 0)
        XCTAssertGreaterThan(Dictation.level([0.3, -0.3]), 0.5)
    }

    func testSarvamTranscript() {
        let t = SarvamTranscript()
        t.partial(1, "world")
        t.partial(0, "hel")
        t.final(0, "hello")
        t.partial(0, "ignored")
        XCTAssertEqual(t.text, "hello world")
    }

    func testProjectPathsAndTitles() {
        XCTAssertEqual(ProjectPaths.folderName("C:\\Users\\me\\candy\\"), "candy")
        XCTAssertEqual(ProjectPaths.folderName("/home/me/candy/"), "candy")
        XCTAssertTrue(ProjectPaths.same("C:\\A\\b", "c:/a/B/"))
        XCTAssertEqual(DemoData.titleFor("fix the login crash on the home screen please."), "Fix the login crash on the")
        XCTAssertEqual(DemoData.titleFor(Screenshots.prompt(.app, path: "x")), "Screenshot of the app")
    }

    func testTimeFormat() {
        XCTAssertEqual(TimeFormat.relative(0), "")
        XCTAssertEqual(TimeFormat.relative(1_000, now: 1_000 + 5 * 60_000), "5m ago")
        XCTAssertEqual(TimeFormat.relative(1_000, now: 1_000 + 3 * 3_600_000), "3h ago")
        XCTAssertEqual(TimeFormat.duration(75), "1m 15s")
    }
}

final class EventTests: XCTestCase {
    func testParserDispatchesOnBlankLine() {
        var p = SSEParser()
        XCTAssertNil(p.feed(": keepalive"))
        XCTAssertNil(p.feed("event: message.updated"))
        XCTAssertNil(p.feed("data: {\"a\":"))
        XCTAssertNil(p.feed("data: 1}\r"))
        let e = p.feed("")
        XCTAssertEqual(e?.type, "message.updated")
        XCTAssertEqual(e?.data, "{\"a\":\n1}")
        XCTAssertNil(p.feed(""))
    }

    func testDecodeEnvelopes() {
        XCTAssertEqual(SSEParser.decode(type: nil, data: #"{"event":"session.updated","data":"{\"x\":1}"}"#).type, "session.updated")
        XCTAssertEqual(SSEParser.decode(type: "x.y", data: "{}").type, "x.y")
        XCTAssertEqual(SSEParser.decode(type: nil, data: #"{"type":"server.heartbeat"}"#).type, "server.heartbeat")
        XCTAssertFalse(eventShouldRefresh(ServerEvent(type: "server.heartbeat")))
        XCTAssertTrue(eventShouldRefresh(ServerEvent(type: "stream.open")))
        XCTAssertTrue(eventShouldRefresh(ServerEvent(type: "message.part.updated")))
    }

    func testFriendlyErrors() {
        XCTAssertEqual(Errors.friendly(HTTPStatusError(code: 401)), "Not authorized. Pair again or check the password.")
        XCTAssertEqual(Errors.friendly(URLError(.timedOut)), "The server took too long to respond.")
        XCTAssertEqual(Errors.friendly(CandyError("x")), "x")
    }
}

final class DemoTests: XCTestCase {
    func testDemoTurnFinishesWithReply() async throws {
        let demo = DemoBackend(replyDelayMs: 40)
        let session = demo.createSession(directory: nil)
        demo.sendPrompt(session.id, text: "please run the tests")
        XCTAssertEqual(try demo.session(session.id).title, "Please run the tests")
        XCTAssertFalse(demo.messages(session.id).last!.finished)
        try await Task.sleep(nanoseconds: 300_000_000)
        let last = demo.messages(session.id).last!
        XCTAssertTrue(last.finished)
        XCTAssertTrue(last.text.contains("14 passed"))
    }

    func testPermissionAndInterrupt() {
        let demo = DemoBackend()
        XCTAssertEqual(demo.permissions("demo-dark").count, 1)
        demo.replyPermission(sessionId: "demo-dark", requestId: "perm-install", decision: "once")
        XCTAssertTrue(demo.permissions("demo-dark").isEmpty)
        XCTAssertTrue(demo.messages("demo-dark").last!.finished)

        demo.sendPrompt("demo-crash", text: "hi")
        demo.interrupt("demo-crash")
        XCTAssertEqual(demo.messages("demo-crash").last?.text, "Stopped.")
    }

    func testDemoQuestion() {
        let demo = DemoBackend()
        let question = demo.questions("demo-button").first!
        XCTAssertEqual(question.fields.first?.options.count, 3)
        XCTAssertTrue(question.fields.first!.custom)
        demo.replyQuestion(sessionId: "demo-button", questionId: question.id, answers: ["q0": .text("Bigger button")])
        XCTAssertTrue(demo.questions("demo-button").isEmpty)
        let last = demo.messages("demo-button").last!
        XCTAssertTrue(last.finished)
        XCTAssertTrue(last.text.contains("Bigger button"))

        let other = DemoBackend()
        other.dismissQuestion(sessionId: "demo-button", questionId: "form-button")
        XCTAssertTrue(other.questions("demo-button").isEmpty)
        XCTAssertTrue(other.messages("demo-button").last!.finished)
    }

    func testEventsAreBroadcast() async {
        let demo = DemoBackend()
        let stream = demo.events()
        demo.moveSession("demo-crash", directory: DemoData.weather)
        var iterator = stream.makeAsyncIterator()
        let event = await iterator.next()
        XCTAssertEqual(event?.type, "demo.updated")
        XCTAssertEqual(try? demo.session("demo-crash").directory, DemoData.weather)
    }

    func testSearch() {
        let demo = DemoBackend()
        XCTAssertEqual(demo.sessions(search: "LOGIN").count, 2)
        XCTAssertEqual(demo.sessions(search: nil).first?.id, "demo-dark")
    }
}

final class OfflineTests: XCTestCase {
    func testUnreachableErrorsCountAsOffline() {
        XCTAssertTrue(Errors.isOffline(URLError(.cannotConnectToHost)))
        XCTAssertTrue(Errors.isOffline(URLError(.timedOut)))
        XCTAssertTrue(Errors.isOffline(URLError(.cannotFindHost)))
        XCTAssertTrue(Errors.isOffline(URLError(.secureConnectionFailed)))
        XCTAssertFalse(Errors.isOffline(URLError(.serverCertificateUntrusted)))
        XCTAssertTrue(Errors.isOffline(NSError(domain: NSPOSIXErrorDomain, code: Int(POSIXErrorCode.ECONNREFUSED.rawValue))))
    }

    func testWrappedErrorsAreFound() {
        let inner = NSError(domain: NSPOSIXErrorDomain, code: Int(POSIXErrorCode.EHOSTUNREACH.rawValue))
        let outer = NSError(domain: "Wrapper", code: 1, userInfo: [NSUnderlyingErrorKey: inner])
        XCTAssertTrue(Errors.isOffline(outer))
    }

    func testAuthServerAndOtherErrorsAreNotOffline() {
        XCTAssertFalse(Errors.isOffline(HTTPStatusError(code: 401)))
        XCTAssertFalse(Errors.isOffline(HTTPStatusError(code: 403)))
        XCTAssertFalse(Errors.isOffline(HTTPStatusError(code: 502)))
        XCTAssertFalse(Errors.isOffline(CandyError("x")))
        XCTAssertFalse(Errors.isOffline(URLError(.badURL)))
        XCTAssertFalse(Errors.isOffline(CancellationError()))
    }
}

final class SVGPathTests: XCTestCase {
    typealias P = SVGPath.Point

    func testRelativeQuadAndLine() {
        XCTAssertEqual(SVGPath.parse("M87 60l20 10q5 12-3 24L83 76Z"), [
            .move(P(x: 87, y: 60)), .line(P(x: 107, y: 70)),
            .quad(control: P(x: 112, y: 82), to: P(x: 104, y: 94)),
            .line(P(x: 83, y: 76)), .close,
        ])
    }

    func testSmoothQuadReflectsControl() {
        XCTAssertEqual(SVGPath.parse("M51 72q4.5-4 9 0t9 0"), [
            .move(P(x: 51, y: 72)),
            .quad(control: P(x: 55.5, y: 68), to: P(x: 60, y: 72)),
            .quad(control: P(x: 64.5, y: 76), to: P(x: 69, y: 72)),
        ])
    }

    func testCompactNumbers() {
        let s = SVGPath.parse("M17.4 12.6l3.2 1.6q.7 2.6-.8 4.8l-3.4-3.8Z")
        XCTAssertEqual(s.count, 5)
        guard case .quad(let control, let to) = s[2] else { return XCTFail("expected a quad") }
        XCTAssertEqual(control.x, 21.3, accuracy: 1e-9)
        XCTAssertEqual(control.y, 16.8, accuracy: 1e-9)
        XCTAssertEqual(to.x, 19.8, accuracy: 1e-9)
        XCTAssertEqual(to.y, 19, accuracy: 1e-9)
        guard case .line(let end) = s[3] else { return XCTFail("expected a line") }
        XCTAssertEqual(end.x, 16.4, accuracy: 1e-9)
        XCTAssertEqual(end.y, 15.2, accuracy: 1e-9)
    }

    func testSeveralSubpaths() {
        let s = SVGPath.parse("M47 53l7 7M54 53l-7 7")
        XCTAssertEqual(s, [.move(P(x: 47, y: 53)), .line(P(x: 54, y: 60)), .move(P(x: 54, y: 53)), .line(P(x: 47, y: 60))])
    }
}

final class CallVoiceTests: XCTestCase {
    func testPromptAsksForOpeningAndClosingLines() {
        let plain = CallScript.prompt("fix the login")
        XCTAssertEqual(CallScript.heardText(plain), "fix the login")
        XCTAssertFalse(plain.contains("Devanagari"))
        let hindi = CallScript.prompt("login theek karo", devanagari: true)
        XCTAssertEqual(CallScript.heardText(hindi), "login theek karo")
        XCTAssertTrue(hindi.contains("Devanagari"))
    }

    func testOpeningLineWaitsForTheLineToEnd() {
        XCTAssertNil(CallScript.openingLine(""))
        XCTAssertNil(CallScript.openingLine("SAY: Okay, fixing the log"))
        XCTAssertEqual(CallScript.openingLine("SAY: Okay, fixing the login.\n"), "Okay, fixing the login.")
        XCTAssertEqual(CallScript.openingLine("**SAY:** Okay.\n\nLooking at files"), "Okay.")
        XCTAssertEqual(CallScript.openingLine("SAY: Okay", complete: true), "Okay")
        XCTAssertNil(CallScript.openingLine("Let me look first", complete: true))
    }

    func testClosingLine() {
        let reply = "SAY: Okay, fixing it.\n\nDid things.\n\nSAY: Done, the login works now."
        XCTAssertEqual(CallScript.sayLines(reply), ["Okay, fixing it.", "Done, the login works now."])
        XCTAssertEqual(CallScript.closingLine(reply, opened: "Okay, fixing it."), "Done, the login works now.")
        XCTAssertEqual(CallScript.closingLine(reply, opened: nil), "Done, the login works now.")
        XCTAssertNil(CallScript.closingLine("SAY: It's 42.", opened: "It's 42."))
        XCTAssertNil(CallScript.closingLine("SAY: Hi.\nSAY: Hi.", opened: "Hi."))
        XCTAssertEqual(CallScript.closingLine("No say line. Second.", opened: nil), "No say line. Second.")
    }

    func testVoiceChoice() {
        XCTAssertEqual(CallVoice.resolve(saved: nil, hasKey: false), .sarvamHinglish)
        XCTAssertEqual(CallVoice.resolve(saved: nil, hasKey: true), .sarvamHinglish)
        XCTAssertEqual(CallVoice.resolve(saved: "sarvam-hi", hasKey: false), .sarvamHindi)
        XCTAssertEqual(CallVoice.sarvamHindi.effective(hasKey: false), .apple)
        XCTAssertEqual(CallVoice.sarvamHindi.effective(hasKey: true), .sarvamHindi)
        XCTAssertTrue(CallVoice.sarvamHinglish.wantsDevanagari)
        XCTAssertFalse(CallVoice.sarvamEnglish.wantsDevanagari)
        XCTAssertEqual(CallVoice.sarvamEnglish.languageCode, "en-IN")
    }

    func testSarvamMessages() throws {
        let config = try XCTUnwrap(JSON.object(SarvamTTS.config(.sarvamHinglish, codec: "wav")))
        XCTAssertEqual(config.str("type"), "config")
        let data = try XCTUnwrap(config.obj("data"))
        XCTAssertEqual(data.str("speaker"), "simran_enhi_companion")
        XCTAssertEqual(data.str("language_code"), "hi-IN")
        XCTAssertEqual(data.str("output_audio_codec"), "wav")
        XCTAssertEqual(data.int("speech_sample_rate"), 24_000)
        XCTAssertNil(data["output_audio_bitrate"])
        XCTAssertNotNil(JSON.object(SarvamTTS.config(.sarvamEnglish, codec: "mp3"))?.obj("data")?["output_audio_bitrate"])

        let text = try XCTUnwrap(JSON.object(SarvamTTS.text("Say \"hi\"\nठीक है")))
        XCTAssertEqual(text.obj("data")?.str("text"), "Say \"hi\"\nठीक है")

        let audio = #"{"type":"audio","data":{"content_type":"audio/wav","audio":"AQID"}}"#
        XCTAssertEqual(SarvamTTS.parse(audio), .audio(Data([1, 2, 3]), contentType: "audio/wav"))
        XCTAssertEqual(SarvamTTS.parse(#"{"type":"event","data":{"event_type":"final"}}"#), .final)
        XCTAssertEqual(SarvamTTS.parse(#"{"type":"error","data":{"message":"bad speaker"}}"#), .error("bad speaker"))
        XCTAssertEqual(SarvamTTS.parse("nope"), .other)
        XCTAssertEqual(SarvamTTS.friendlyError(status: 403), "Sarvam rejected the API key.")
    }

    func testWavAndPcm() throws {
        func le32(_ v: UInt32) -> [UInt8] { [UInt8(v & 0xFF), UInt8(v >> 8 & 0xFF), UInt8(v >> 16 & 0xFF), UInt8(v >> 24)] }
        var bytes: [UInt8] = Array("RIFF".utf8)
        bytes += le32(0)
        bytes += Array("WAVE".utf8)
        bytes += Array("fmt ".utf8)
        bytes += le32(16)
        bytes += [1, 0, 1, 0]
        bytes += le32(22_050)
        bytes += le32(44_100)
        bytes += [2, 0, 16, 0]
        bytes += Array("data".utf8)
        bytes += le32(0xFFFF_FFFF)
        bytes += [0x00, 0x40, 0x00, 0xC0]
        let wav = Data(bytes)
        let parsed = try XCTUnwrap(AudioChunk.pcm16(wav, contentType: "audio/wav"))
        XCTAssertEqual(parsed.sampleRate, 22_050)
        XCTAssertEqual(parsed.pcm, Data([0x00, 0x40, 0x00, 0xC0]))
        XCTAssertEqual(AudioChunk.floats(pcm16: parsed.pcm), [0.5, -0.5])

        let raw = try XCTUnwrap(AudioChunk.pcm16(Data([1, 0, 2]), contentType: "audio/wav"))
        XCTAssertNil(raw.sampleRate)
        XCTAssertEqual(AudioChunk.floats(pcm16: raw.pcm).count, 1)
        XCTAssertNil(AudioChunk.pcm16(Data([0xFF, 0xFB]), contentType: "audio/mpeg"))

        let tone = AudioChunk.listeningTone()
        XCTAssertEqual(tone.count, Int(24_000 * 0.07) + Int(24_000 * 0.09))
        XCTAssertLessThanOrEqual(tone.map { abs($0) }.max() ?? 1, 0.15)
    }
}

final class DirectShotTests: XCTestCase {
    func testDetectOS() {
        XCTAssertEqual(DirectShot.detect(directory: "C:\\Users\\navee\\app"), .windows)
        XCTAssertEqual(DirectShot.detect(directory: "D:/code/app"), .windows)
        XCTAssertEqual(DirectShot.detect(directory: "/Users/me/app"), .mac)
        XCTAssertEqual(DirectShot.detect(directory: "/home/me/app"), .linux)
        XCTAssertEqual(DirectShot.detect(directory: nil), .windows)
    }

    func testPathsAndUrls() {
        XCTAssertEqual(DirectShot.newPath(.screen, os: .windows, now: 5), ".candy/shots/5-screen.png")
        XCTAssertEqual(DirectShot.newPath(.screen, os: .mac, now: 5), ".candy/shots/5-screen.jpg")
        XCTAssertEqual(DirectShot.newPath(.app, os: .mac, now: 5), ".candy/shots/5-app.png")
        XCTAssertEqual(DirectShot.newPath(.screen, os: .linux, now: 5), ".candy/shots/5-screen.png")
        XCTAssertEqual(Screenshots.paths(in: "saved .candy/shots/5-screen.jpg"), [".candy/shots/5-screen.jpg"])
        let urls = DirectShot.candidateURLs(saved: "http://localhost:5173")
        XCTAssertEqual(urls.first, "http://localhost:5173")
        XCTAssertEqual(urls.filter { $0 == "http://localhost:5173" }.count, 1)
        XCTAssertEqual(DirectShot.candidateURLs(saved: "http://x'; rm -rf /").first, "http://localhost:3000")
        XCTAssertTrue(DirectShot.isSafeURL("http://127.0.0.1:8080/app"))
        XCTAssertFalse(DirectShot.isSafeURL("http://a b"))
    }

    func testWindowsCommandIsPlainPowerShell() throws {
        let command = DirectShot.command(.screen, os: .windows, path: ".candy/shots/1-screen.png", urls: [])
        XCTAssertFalse(command.contains("EncodedCommand"))
        XCTAssertFalse(command.contains("DllImport"))
        XCTAssertFalse(command.contains("\""), "double quotes get mangled on the way to PowerShell")
        XCTAssertTrue(command.contains(#"'.candy\shots\1-screen.png'"#))
        XCTAssertTrue(command.contains("CopyFromScreen"))
        XCTAssertTrue(command.contains(#"'HKCU:\Control Panel\Desktop\WindowMetrics'"#), "scaled displays need the applied DPI")
        XCTAssertFalse(command.contains("GetPixel"), "extra image processing gets the script flagged by Defender")

        let windowsApp = DirectShot.command(.app, os: .windows, path: ".candy/shots/2-app.png", urls: ["http://localhost:5173"])
        XCTAssertFalse(windowsApp.contains("\""))
        XCTAssertTrue(windowsApp.contains("@('http://localhost:5173')"))
        XCTAssertTrue(windowsApp.contains(#"'\Microsoft\Edge\Application\msedge.exe'"#))

        let app = DirectShot.command(.app, os: .mac, path: ".candy/shots/2-app.png", urls: ["http://localhost:3000"])
        XCTAssertTrue(app.contains("'http://localhost:3000'"))
        XCTAssertTrue(app.contains("--screenshot=\"$PWD/.candy/shots/2-app.png\""))
    }

    func testParseOutcome() {
        XCTAssertEqual(DirectShot.parse("CANDY_URL=http://localhost:5173\r\nCANDY_OK\r\n"), .ok(url: "http://localhost:5173"))
        XCTAssertEqual(DirectShot.parse("CANDY_OK"), .ok(url: nil))
        XCTAssertEqual(DirectShot.parse("CANDY_BLACK"), .black)
        XCTAssertEqual(DirectShot.parse("At line:1 char:1\nThis script contains malicious content and has been blocked by your antivirus software.\n+ FullyQualifiedErrorId : ScriptContainedMaliciousContent"), .blocked)
        XCTAssertEqual(DirectShot.parse("CANDY_NOAPP"), .noApp)
        XCTAssertEqual(DirectShot.parse("CANDY_NOBROWSER"), .noBrowser)
        XCTAssertEqual(DirectShot.parse("CANDY_ERR Access denied"), .failed("Access denied"))
        XCTAssertEqual(DirectShot.parse("garbage"), .failed("The capture didn't finish: garbage"))
        XCTAssertEqual(DirectShot.parse("\n\n"), .failed("The capture didn't finish."))
    }
}

final class MacrosTests: XCTestCase {
    func testWindowsCommandIsPlainPowerShell() throws {
        let play = try XCTUnwrap(Macros.playCommand(name: "yt-search", params: ["query": #"it's "lofi""#, "bad key!": "x"],
                                                    shot: ".candy/shots/1-macro.png", os: .windows))
        XCTAssertFalse(play.contains("\""), "double quotes get mangled on the way to PowerShell")
        XCTAssertTrue(play.contains(#"'.candy\macro\macro.mjs'"#))
        XCTAssertTrue(play.contains(#"& node $m 'play' 'yt-search' '--query=it''s ''lofi''' '--shot=.candy/shots/1-macro.png'"#))
        XCTAssertFalse(play.contains("bad key"))
        XCTAssertTrue(Macros.listCommand(os: .windows).contains("& node $m 'list'"))
        XCTAssertNil(Macros.playCommand(name: "x; rm -rf /", params: [:], shot: "a.png", os: .windows))
    }

    func testUnixCommandQuotes() throws {
        let play = try XCTUnwrap(Macros.playCommand(name: "mail", params: ["q": "a'b"], shot: ".candy/shots/2-macro.png", os: .mac))
        XCTAssertTrue(play.contains(#"node "$m" 'play' 'mail' '--q=a'\''b' '--shot=.candy/shots/2-macro.png'"#))
        XCTAssertEqual(Macros.newShotPath(now: 7), ".candy/shots/7-macro.png")
    }

    func testParseList() {
        let output = "(node:12) ExperimentalWarning: something\r\n"
            + #"[{"name":"yt-search","description":" Play it ","params":["query"],"steps":4},{"name":"bad.json","error":"invalid JSON"},"#
            + #"{"name":"a-mail","params":[],"steps":2}]"#
        guard case .ok(let macros) = Macros.parseList(output) else { return XCTFail("expected macros") }
        XCTAssertEqual(macros.map(\.name), ["a-mail", "yt-search"])
        XCTAssertEqual(macros[1].description, "Play it")
        XCTAssertEqual(macros[1].params, ["query"])
        XCTAssertEqual(macros[0].title, "A mail")
        XCTAssertEqual(Macros.parseList("CANDY_NOMACRO\r\n"), .notInstalled)
        XCTAssertEqual(Macros.parseList("CANDY_NONODE"), .noNode)
        XCTAssertEqual(Macros.parseList("Error [ERR_MODULE_NOT_FOUND]: Cannot find package 'playwright-core' imported from"), .notInstalled)
        XCTAssertEqual(Macros.parseList(#"{"ok":false,"error":"boom"}"#), .failed("boom"))
        XCTAssertEqual(Macros.parseList(""), .failed("Couldn't read your macros."))
    }

    func testParseRun() {
        let ok = #"{"ok":true,"macro":"yt","stepsDone":4,"stepsTotal":4,"extracted":{"title":" Lofi ","text1":"","b":"x"},"url":"https://y.t/w","ms":2140}"#
        guard case .finished(let run) = Macros.parseRun(ok) else { return XCTFail("expected a run") }
        XCTAssertTrue(run.ok)
        XCTAssertNil(run.error)
        XCTAssertEqual(run.extracted.map { $0.key }, ["b", "title"])
        XCTAssertEqual(run.extracted.last?.value, "Lofi")
        XCTAssertEqual(run.ms, 2140)

        let failed = #"{"ok":false,"error":"Element not found: \"Nope\"","failedStep":6,"stepsDone":5,"stepsTotal":7,"extracted":{}}"#
        guard case .finished(let bad) = Macros.parseRun(failed) else { return XCTFail("expected a run") }
        XCTAssertFalse(bad.ok)
        XCTAssertEqual(bad.failedStep, 6)
        XCTAssertEqual(bad.error, #"Element not found: "Nope""#)

        XCTAssertEqual(Macros.parseRun(#"{"ok":false,"error":"Missing params: query (pass --query=...)"}"#),
                       .failed("Missing params: query (pass --query=...)"))
        XCTAssertEqual(Macros.parseRun("CANDY_NOMACRO"), .notInstalled)
        XCTAssertEqual(Macros.parseRun("garbage"), .failed("The macro didn't finish: garbage"))
    }
}

final class VoiceCommandTests: XCTestCase {
    func testCommands() {
        XCTAssertEqual(VoiceCommand.parse("Stop.", permissionPending: false), .stop)
        XCTAssertEqual(VoiceCommand.parse("Candy, stop please", permissionPending: false), .stop)
        XCTAssertEqual(VoiceCommand.parse("रुक जाओ", permissionPending: false), .stop)
        XCTAssertEqual(VoiceCommand.parse("phir se bolo yaar", permissionPending: false), .repeatLast)
        XCTAssertEqual(VoiceCommand.parse("Take a screenshot", permissionPending: false), .screenshotApp)
        XCTAssertEqual(VoiceCommand.parse("show my screen", permissionPending: false), .screenshotScreen)
        XCTAssertEqual(VoiceCommand.parse("What's happening?", permissionPending: false), .status)
        XCTAssertEqual(VoiceCommand.parse("undo that", permissionPending: false), .undo)
        XCTAssertEqual(VoiceCommand.parse("Bye!", permissionPending: false), .endCall)
        XCTAssertEqual(VoiceCommand.parse("read the whole reply", permissionPending: false), .readFull)
    }

    func testRequestsGoToTheAgent() {
        XCTAssertNil(VoiceCommand.parse("stop using Redux in the cart page", permissionPending: false))
        XCTAssertNil(VoiceCommand.parse("add a screenshot button to settings", permissionPending: false))
        XCTAssertNil(VoiceCommand.parse("yes", permissionPending: false))
        XCTAssertNil(VoiceCommand.parse("okay", permissionPending: false))
        XCTAssertNil(VoiceCommand.parse("", permissionPending: false))
    }

    func testApprovals() {
        XCTAssertEqual(VoiceCommand.parse("Yes, go ahead", permissionPending: true), .approve)
        XCTAssertEqual(VoiceCommand.parse("go ahead", permissionPending: true), .approve)
        XCTAssertEqual(VoiceCommand.parse("haan", permissionPending: true), .approve)
        XCTAssertEqual(VoiceCommand.parse("हाँ", permissionPending: true), .approve)
        XCTAssertEqual(VoiceCommand.parse("okay", permissionPending: true), .approve)
        XCTAssertEqual(VoiceCommand.parse("no", permissionPending: true), .deny)
        XCTAssertEqual(VoiceCommand.parse("cancel", permissionPending: true), .deny)
        XCTAssertEqual(VoiceCommand.parse("mat karo", permissionPending: true), .deny)
        XCTAssertEqual(VoiceCommand.answer("yes please"), true)
        XCTAssertEqual(VoiceCommand.answer("nahi"), false)
        XCTAssertNil(VoiceCommand.answer("maybe later"))
    }

    func testSpokenSummaries() {
        XCTAssertEqual(CallScript.readable("SAY: Done.\n\n```swift\nlet x = 1\n```\nThe **button** works."),
                       "Done. (code on screen) The button works.")
        let bash = PermissionRequest(id: "p", sessionID: "s", action: "bash", resources: ["npm install"], message: nil)
        XCTAssertEqual(CallScript.permissionQuestion(bash), "I want to run: npm install Should I go ahead? Say yes or no.")
        let edit = PermissionRequest(id: "p", sessionID: "s", action: "edit", resources: ["C:\\app\\src\\Login.tsx"], message: nil)
        XCTAssertTrue(CallScript.permissionQuestion(edit).hasPrefix("I want to edit Login.tsx."))
        let reply = ChatMessage(id: "m", role: .assistant, text: "",
                                tools: [ToolCall(id: "t", name: "edit", status: "running", input: #"{"filePath":"/a/b/cart.ts"}"#)])
        XCTAssertEqual(CallScript.status(reply, working: true), "Editing cart.ts.")
        XCTAssertEqual(CallScript.status(reply, working: false), "I'm not working on anything right now.")
    }
}

final class CandyVoiceAPITests: XCTestCase {
    func testRelayURLsKeepSarvamQuery() throws {
        let stt = try XCTUnwrap(URLComponents(url: CandyVoiceAPI.sttURL(script: "codemix"), resolvingAgainstBaseURL: false))
        XCTAssertEqual(stt.scheme, "wss")
        XCTAssertEqual(stt.host, "candy-voice.naveenworkstation.workers.dev")
        XCTAssertEqual(stt.path, "/v1/stt")
        XCTAssertEqual(stt.queryItems?.first { $0.name == "mode" }?.value, "codemix")
        XCTAssertEqual(stt.queryItems?.first { $0.name == "sample_rate" }?.value, "16000")

        let tts = try XCTUnwrap(URLComponents(url: CandyVoiceAPI.ttsURL, resolvingAgainstBaseURL: false))
        XCTAssertEqual(tts.path, "/v1/tts")
        XCTAssertEqual(tts.queryItems?.first { $0.name == "model" }?.value, "bulbul:v4-flash")
        XCTAssertEqual(CandyVoiceAPI.sessionURL.absoluteString, "https://candy-voice.naveenworkstation.workers.dev/v1/session")
    }

    func testSessionParsing() throws {
        let body = try XCTUnwrap(JSON.parse(CandyVoiceAPI.sessionBody(deviceToken: Data([1, 2, 3]), install: "abc")) as? JSONObject)
        XCTAssertEqual(body.str("deviceToken"), "AQID")
        XCTAssertEqual(body.str("install"), "abc")
        let session = CandyVoiceAPI.parseSession(Data(#"{"token":"v1.x.9.sig","expires":1800000000,"limits":{}}"#.utf8))
        XCTAssertEqual(session, CandyVoiceAPI.Session(token: "v1.x.9.sig", expires: Date(timeIntervalSince1970: 1_800_000_000)))
        XCTAssertNil(CandyVoiceAPI.parseSession(Data(#"{"error":"quota"}"#.utf8)))
    }

    func testFriendlyErrors() {
        XCTAssertTrue(CandyVoiceAPI.friendlyError(status: 429).hasPrefix("Today's free Hinglish minutes are used up"))
        XCTAssertEqual(CandyVoiceAPI.friendlyError(status: nil, closeCode: 4429), CandyVoiceAPI.friendlyError(status: 429))
        XCTAssertEqual(CandyVoiceAPI.friendlyError(status: 403), "Couldn't verify this iPhone for Candy's free voice.")
        XCTAssertEqual(CandyVoiceAPI.friendlyError(status: nil), "Candy's voice service isn't reachable right now.")
    }
}

final class QuestionTests: XCTestCase {
    private func field(_ labels: [String], kind: AgentQuestion.Kind = .pick, custom: Bool = true) -> AgentQuestion.Field {
        AgentQuestion.Field(key: "q0", title: "Store", text: "Which state library?", kind: kind,
                            options: labels.map { AgentQuestion.Option(value: $0, label: $0, detail: nil) }, custom: custom)
    }

    func testMapsQuestionForms() throws {
        let json = #"{"data":[{"id":"frm_1","sessionID":"ses_1","title":"Questions","metadata":{"kind":"question"},"fields":[{"key":"q0","title":"Store","description":"Which state library?","type":"string","options":[{"value":"Zustand (Recommended)","label":"Zustand (Recommended)","description":"Small"},{"value":"Redux","label":"Redux"}],"custom":true},{"key":"q1","description":"Which pages?","type":"multiselect","options":[{"value":"Cart","label":"Cart"}]},{"key":"q2","type":"external","url":"https://example.com"},{"key":"q3","type":"boolean","title":"Tests?"}]}]}"#
        let questions = Mappers.questions(try XCTUnwrap(JSON.object(json)))
        XCTAssertEqual(questions.count, 1)
        let q = try XCTUnwrap(questions.first)
        XCTAssertEqual(q.id, "frm_1")
        XCTAssertEqual(q.sessionID, "ses_1")
        XCTAssertEqual(q.fields.map { $0.key }, ["q0", "q1", "q3"])
        XCTAssertEqual(q.fields[0].kind, .pick)
        XCTAssertTrue(q.fields[0].custom)
        XCTAssertEqual(q.fields[1].kind, .pickMany)
        XCTAssertFalse(q.fields[1].custom)
        XCTAssertEqual(q.fields[2].kind, .yesNo)
        XCTAssertEqual(q.fields[2].text, "Tests?")
        XCTAssertEqual(q.fields[0].options[0].plainLabel, "Zustand")
        XCTAssertTrue(q.fields[0].options[0].recommended)
        XCTAssertFalse(q.fields[0].options[1].recommended)
        XCTAssertEqual(q.fields[0].options[0].detail, "Small")
        XCTAssertTrue(Mappers.questions([:]).isEmpty)
    }

    func testSpokenPicks() {
        let f = field(["Zustand (Recommended)", "Redux Toolkit", "Jotai", "Plain React context"])
        func pick(_ text: String) -> QuestionAnswer.Heard { QuestionAnswer.match(text, for: f) }
        XCTAssertEqual(pick("2"), .value(.text("Redux Toolkit")))
        XCTAssertEqual(pick("Option two."), .value(.text("Redux Toolkit")))
        XCTAssertEqual(pick("the third one"), .value(.text("Jotai")))
        XCTAssertEqual(pick("doosra wala"), .value(.text("Redux Toolkit")))
        XCTAssertEqual(pick("चौथा"), .value(.text("Plain React context")))
        XCTAssertEqual(pick("नंबर ३"), .value(.text("Jotai")))
        XCTAssertEqual(pick("last one"), .value(.text("Plain React context")))
        XCTAssertEqual(pick("Redux"), .value(.text("Redux Toolkit")))
        XCTAssertEqual(pick("let's go with Jotai"), .value(.text("Jotai")))
        XCTAssertEqual(pick("the recommended one"), .value(.text("Zustand (Recommended)")))
        XCTAssertEqual(pick("react context"), .value(.text("Plain React context")))
        XCTAssertEqual(pick("option 7"), .none)
        XCTAssertEqual(pick("use MobX instead"), .own("use MobX instead"))
        XCTAssertEqual(QuestionAnswer.match("mobx", for: field(["A", "B"], custom: false)), .none)
    }

    func testSpokenMultiplePicksAndOtherKinds() {
        let many = field(["Cart", "Checkout", "Profile"], kind: .pickMany, custom: false)
        XCTAssertEqual(QuestionAnswer.match("1 and 3", for: many), .value(.list(["Cart", "Profile"])))
        XCTAssertEqual(QuestionAnswer.match("cart aur profile", for: many), .value(.list(["Cart", "Profile"])))
        XCTAssertEqual(QuestionAnswer.match("all of them", for: many), .value(.list(["Cart", "Checkout", "Profile"])))
        XCTAssertEqual(QuestionAnswer.match("sab", for: many), .value(.list(["Cart", "Checkout", "Profile"])))
        XCTAssertEqual(QuestionAnswer.match("checkout", for: many), .value(.list(["Checkout"])))

        let yesNo = AgentQuestion.Field(key: "q", title: nil, text: "Add tests?", kind: .yesNo, options: [], custom: false)
        XCTAssertEqual(QuestionAnswer.match("haan", for: yesNo), .value(.flag(true)))
        XCTAssertEqual(QuestionAnswer.match("no thanks", for: yesNo), .value(.flag(false)))
        XCTAssertEqual(QuestionAnswer.match("maybe", for: yesNo), .none)
        let number = AgentQuestion.Field(key: "q", title: nil, text: "How many?", kind: .number, options: [], custom: false)
        XCTAssertEqual(QuestionAnswer.match("3", for: number), .value(.number(3)))
        XCTAssertEqual(QuestionAnswer.match("teen", for: number), .value(.number(3)))
        let text = AgentQuestion.Field(key: "q", title: nil, text: "Name?", kind: .text, options: [], custom: false)
        XCTAssertEqual(QuestionAnswer.match(" Sweet Shop ", for: text), .value(.text("Sweet Shop")))

        XCTAssertTrue(QuestionAnswer.isSkip("Skip it."))
        XCTAssertTrue(QuestionAnswer.isSkip("रहने दो"))
        XCTAssertFalse(QuestionAnswer.isSkip("skip the tests and ship"))
    }

    func testReplyBody() throws {
        let body = QuestionValue.reply(["q0": .text("Redux"), "q1": .list(["Cart"]), "q2": .flag(true), "q3": .number(2)])
        let answer = try XCTUnwrap(body["answer"] as? JSONObject)
        XCTAssertEqual(answer["q0"] as? String, "Redux")
        XCTAssertEqual(answer["q1"] as? [String], ["Cart"])
        XCTAssertEqual(answer["q2"] as? Bool, true)
        XCTAssertEqual(answer["q3"] as? Int, 2)
    }

    func testReadingQuestionsAloud() {
        let f = field(["Zustand (Recommended)", "Redux"])
        XCTAssertEqual(CallScript.question(f, number: 1, of: 1, hindi: false),
                       "Which state library? Option 1: Zustand, recommended. Option 2: Redux. Say a number, or your own answer.")
        XCTAssertEqual(CallScript.question(f, number: 2, of: 3, hindi: true),
                       "सवाल 2, कुल 3 में से। Which state library? ऑप्शन 1: Zustand, recommended। ऑप्शन 2: Redux। नंबर बोलिए, या अपना जवाब।")
        XCTAssertEqual(f.describe(.text("Zustand (Recommended)")), "Zustand")
        let many = field((1...10).map { "Page \($0)" }, kind: .pickMany, custom: false)
        XCTAssertTrue(CallScript.question(many, number: 1, of: 1, hindi: false)
            .hasSuffix("Option 8: Page 8. 2 more on the screen. Say one or more numbers."))
    }
}

final class CallLanguageTests: XCTestCase {
    func testHindiLines() {
        XCTAssertEqual(CallLine.stopped.text(hindi: false), "Stopped.")
        XCTAssertEqual(CallLine.stopped.text(hindi: true), "रोक दिया।")
        XCTAssertEqual(CallLine.didntCatch(options: 4).text(hindi: false), "Sorry, I didn't catch that. Say a number from 1 to 4.")
        XCTAssertEqual(CallLine.answered("Redux").text(hindi: true), "ठीक है, Redux।")
        XCTAssertTrue(CallVoice.sarvamHinglish.speaksHindi)
        XCTAssertTrue(CallVoice.sarvamHindi.speaksHindi)
        XCTAssertFalse(CallVoice.apple.speaksHindi)
        XCTAssertFalse(CallVoice.sarvamEnglish.speaksHindi)
        XCTAssertEqual(CallVoice.sarvamHindi.sayLanguage, .hindi)
        XCTAssertEqual(CallVoice.sarvamHinglishMale.sayLanguage, .hinglish)
        XCTAssertEqual(CallVoice.sarvamEnglish.sayLanguage, .english)
    }

    func testPromptsAskForTheRightLanguage() {
        let hindi = CallScript.prompt("login theek karo", language: .hindi)
        XCTAssertEqual(CallScript.heardText(hindi), "login theek karo")
        XCTAssertTrue(hindi.contains("natural Hindi"))
        XCTAssertTrue(CallScript.prompt("theek karo", language: .hinglish).contains("Hindi or Hinglish if I spoke Hindi"))
        XCTAssertFalse(CallScript.prompt("fix it", language: .english).contains("Devanagari"))
        XCTAssertTrue(CallScript.prompt("fix it").contains("question tool"))
    }

    func testHindiSummaries() {
        let bash = PermissionRequest(id: "p", sessionID: "s", action: "bash", resources: ["npm install"], message: nil)
        XCTAssertEqual(CallScript.permissionQuestion(bash, hindi: true), "Agent ये command चलाना चाहता है: npm install आगे बढ़ें? हाँ या ना बोलिए।")
        XCTAssertEqual(CallScript.status(nil, working: true, hindi: true), "Agent अभी सोच रहा है।")
        XCTAssertEqual(CallScript.status(nil, working: false, hindi: true), "अभी कोई काम नहीं चल रहा।")
        XCTAssertEqual(CallScript.summary("काम हो गया। लॉगिन ठीक है। और भी।"), "काम हो गया। लॉगिन ठीक है।")
    }

    func testClosingLineFallsBackToTheReply() {
        XCTAssertEqual(CallScript.closingLine("SAY: Checking.\n\nI fixed the login form. It validates emails now. Also more.", opened: "Checking."),
                       "I fixed the login form. It validates emails now.")
        XCTAssertNil(CallScript.closingLine("SAY: Checking.\n\n```\ncode\n```", opened: "Checking."))
        XCTAssertNil(CallScript.closingLine("SAY: Checking.", opened: "Checking."))
    }
}

final class CallSpeedTests: XCTestCase {
    func testGrowingOpeningLine() {
        XCTAssertNil(CallScript.growingOpening("Let me look"))
        XCTAssertNil(CallScript.growingOpening("SA"))
        let start = CallScript.growingOpening("SAY:")
        XCTAssertEqual(start?.text, "")
        XCTAssertEqual(start?.done, false)
        let partial = CallScript.growingOpening("SAY: Okay, fixing the log")
        XCTAssertEqual(partial?.text, "Okay, fixing the log")
        XCTAssertEqual(partial?.done, false)
        XCTAssertEqual(CallScript.stablePart("Okay, fixing the log", done: false), "Okay, fixing the ")
        XCTAssertEqual(CallScript.stablePart("Okay", done: false), "")
        XCTAssertEqual(CallScript.stablePart("Okay", done: true), "Okay")
        let whole = CallScript.growingOpening("**SAY:** Okay, fixing it.\nLooking at files")
        XCTAssertEqual(whole?.text, "Okay, fixing it.")
        XCTAssertEqual(whole?.done, true)
        XCTAssertEqual(CallScript.growingOpening("SAY: Okay", complete: true)?.done, true)
        XCTAssertEqual(CallScript.growingOpening("SAY: ठीक है, देखते हैं")?.text, "ठीक है, देखते हैं")
    }

    func testTalkingOverCandy() {
        let line = "I fixed the login form and it works now"
        XCTAssertFalse(CallScript.isBargeIn("", over: line))
        XCTAssertFalse(CallScript.isBargeIn("I fixed the login", over: line))
        XCTAssertFalse(CallScript.isBargeIn("login", over: line))
        XCTAssertTrue(CallScript.isBargeIn("wait, use redux instead", over: line))
        XCTAssertTrue(CallScript.isBargeIn("Stop.", over: line))
        XCTAssertTrue(CallScript.isBargeIn("ruko ruko", over: line))
    }

    func testSettledTranscript() {
        let t = SarvamTranscript()
        XCTAssertFalse(t.settled)
        t.partial(0, "hel")
        XCTAssertFalse(t.settled)
        t.final(0, "hello")
        XCTAssertTrue(t.settled)
        t.partial(1, "and")
        XCTAssertFalse(t.settled)
        t.final(1, "and more")
        XCTAssertTrue(t.settled)
        XCTAssertEqual(t.text, "hello and more")
    }

    func testFasterTurnsQuery() throws {
        let fast = try XCTUnwrap(URLComponents(url: SarvamTranscript.url(script: "codemix", turnSilenceMs: 600), resolvingAgainstBaseURL: false))
        XCTAssertEqual(fast.queryItems?.first { $0.name == "silence_duration_ms" }?.value, "600")
        let normal = try XCTUnwrap(URLComponents(url: SarvamTranscript.url(script: "codemix"), resolvingAgainstBaseURL: false))
        XCTAssertNil(normal.queryItems?.first { $0.name == "silence_duration_ms" })
        let relay = try XCTUnwrap(URLComponents(url: CandyVoiceAPI.sttURL(script: "codemix", turnSilenceMs: 600), resolvingAgainstBaseURL: false))
        XCTAssertEqual(relay.path, "/v1/stt")
        XCTAssertEqual(relay.queryItems?.first { $0.name == "silence_duration_ms" }?.value, "600")
    }

    func testAcksAndTiming() {
        XCTAssertEqual(CallLine.ack(4).text(hindi: false), "Okay.")
        XCTAssertEqual(CallLine.ack(1).text(hindi: false), "Hmm, okay.")
        XCTAssertEqual(CallLine.ack(-1).text(hindi: false), "Sure, one sec.")
        XCTAssertEqual(CallLine.ack(2).text(hindi: true), "अच्छा।")
        XCTAssertEqual(CallTiming(transcript: 0.31, agent: 2.04, voice: 0.52, total: 2.9).summary,
                       "Reply in 2.9s: words 0.3s · agent 2.0s · voice 0.5s")
        XCTAssertEqual(CallTiming(agent: 1.0).summary, "agent 1.0s")
        XCTAssertNil(CallTiming().summary)
    }
}

final class ChatSwitchTests: XCTestCase {
    func testSpokenChatRequests() {
        XCTAssertEqual(ChatSwitch.parse("Continue."), .stay)
        XCTAssertEqual(ChatSwitch.parse("isi mein"), .stay)
        XCTAssertEqual(ChatSwitch.parse("What are my chats?"), .list)
        XCTAssertEqual(ChatSwitch.parse("meri chats batao"), .list)
        XCTAssertEqual(ChatSwitch.parse("New chat"), .new(project: nil))
        XCTAssertEqual(ChatSwitch.parse("Start a new chat in sweet shop"), .new(project: "sweet shop"))
        XCTAssertEqual(ChatSwitch.parse("sweet shop mein naya chat"), .new(project: "sweet shop"))
        XCTAssertEqual(ChatSwitch.parse("switch to the cart chat"), .open("cart"))
        XCTAssertEqual(ChatSwitch.parse("login wali chat kholo"), .open("login"))
        XCTAssertEqual(ChatSwitch.parse("open the weather app chat"), .open("weather app"))
        XCTAssertNil(ChatSwitch.parse("open the settings page and add a dark mode button"))
        XCTAssertNil(ChatSwitch.parse("open the settings page"))
        XCTAssertNil(ChatSwitch.parse("fix the login bug"))
    }

    func testPickingChats() {
        let chats = [
            ChatChoice(id: "1", title: "Fix login bug", project: "sweet-shop"),
            ChatChoice(id: "2", title: "Cart page redesign", project: "sweet-shop"),
            ChatChoice(id: "3", title: "Forecast chart", project: "weather-app"),
        ]
        XCTAssertEqual(ChatPicker.match("cart", in: chats)?.id, "2")
        XCTAssertEqual(ChatPicker.match("the login one", in: chats)?.id, "1")
        XCTAssertEqual(ChatPicker.match("weather app", in: chats)?.id, "3")
        XCTAssertEqual(ChatPicker.match("number two", in: chats)?.id, "2")
        XCTAssertEqual(ChatPicker.match("doosra", in: chats)?.id, "2")
        XCTAssertEqual(ChatPicker.match("sweet shop", in: chats)?.id, "1")
        XCTAssertNil(ChatPicker.match("banana", in: chats))
        XCTAssertEqual(ChatPicker.project("sweet shop mein", in: chats), "sweet-shop")
        XCTAssertEqual(ChatPicker.project("weather", in: chats), "weather-app")
        XCTAssertNil(ChatPicker.project("banana", in: chats))
    }

    func testChatLines() {
        XCTAssertEqual(CallLine.chatList(["Fix login", "Cart"]).text(hindi: false),
                       "Your recent chats. 1: Fix login. 2: Cart. Say a number or a name, or new chat.")
        XCTAssertEqual(CallLine.chooseChat("Fix login").text(hindi: false), "Hi, I'm Candy. Continue “Fix login”, or another chat?")
        XCTAssertEqual(CallLine.switchedChat("Cart").text(hindi: true), "ठीक है, अब “Cart” में। बताइए, क्या करना है?")
    }
}

final class ModelChoiceTests: XCTestCase {
    func testMapsModelsWithEfforts() throws {
        let json = #"{"data":[{"id":"gpt-5","providerID":"openai","name":"GPT-5","enabled":true,"variants":[{"id":"high"},{"id":"minimal"},{"id":"low"}]},{"id":"old","providerID":"openai","name":"Old","enabled":false,"variants":[]},{"id":"claude","providerID":"anthropic"}]}"#
        let models = Mappers.models(try XCTUnwrap(JSON.object(json)))
        XCTAssertEqual(models.map(\.ref), ["openai/gpt-5", "anthropic/claude"])
        XCTAssertEqual(models[0].variants, ["minimal", "low", "high"])
        XCTAssertEqual(models[1].variants, [])
        XCTAssertEqual(models[1].name, "anthropic/claude")
    }

    func testSessionKeepsTheEffort() throws {
        let json = #"{"data":{"id":"s","model":{"providerID":"openai","id":"gpt-5","variant":"high"}}}"#
        let session = Mappers.session(try XCTUnwrap(JSON.object(json)))
        XCTAssertEqual(session.model, "openai/gpt-5")
        XCTAssertEqual(session.variant, "high")
        let plain = Mappers.session(try XCTUnwrap(JSON.object(#"{"data":{"id":"s","model":{"providerID":"a","id":"b"}}}"#)))
        XCTAssertNil(plain.variant)
    }

    func testLabelsAndOrder() {
        let models = [ModelInfo(providerID: "anthropic", modelID: "sonnet", name: "Claude Sonnet", variants: ["low", "high"])]
        XCTAssertEqual(ModelChoice.label(model: "anthropic/sonnet", variant: "high", models: models), "Claude Sonnet · High")
        XCTAssertEqual(ModelChoice.label(model: "anthropic/sonnet", variant: nil, models: models), "Claude Sonnet")
        XCTAssertEqual(ModelChoice.label(model: "x/unknown-model", variant: "xhigh", models: models), "unknown-model · Extra high")
        XCTAssertEqual(ModelChoice.label(model: nil, variant: nil, models: models), "Default model")
        XCTAssertEqual(ModelChoice.ordered(["max", "custom", "low", "high", "low"]), ["low", "high", "max", "custom"])
        XCTAssertEqual(ModelChoice.providerName("openai"), "OpenAI")
        XCTAssertEqual(ModelChoice.providerName("github-copilot"), "GitHub Copilot")
        XCTAssertEqual(ModelChoice.providerName("my-local-llm"), "My Local Llm")
    }

    func testSearchGroupsAndCarryOver() {
        let models = [
            ModelInfo(providerID: "openai", modelID: "gpt-5", name: "GPT-5", variants: ["low", "high"]),
            ModelInfo(providerID: "anthropic", modelID: "claude-sonnet", name: "Claude Sonnet", variants: ["high", "max"]),
            ModelInfo(providerID: "anthropic", modelID: "claude-haiku", name: "Claude Haiku"),
        ]
        XCTAssertEqual(ModelChoice.search(models, "claude son").map(\.modelID), ["claude-sonnet"])
        XCTAssertEqual(ModelChoice.search(models, "openai").map(\.modelID), ["gpt-5"])
        XCTAssertEqual(ModelChoice.search(models, "").count, 3)
        XCTAssertEqual(ModelChoice.byProvider(models).map(\.provider), ["anthropic", "openai"])
        XCTAssertEqual(ModelChoice.byProvider(models).first?.models.map(\.modelID), ["claude-sonnet", "claude-haiku"])
        XCTAssertEqual(ModelChoice.carryOver("high", to: models[1]), "high")
        XCTAssertNil(ModelChoice.carryOver("low", to: models[1]))
        XCTAssertNil(ModelChoice.carryOver("high", to: models[2]))
        XCTAssertEqual(ModelChoice.remember("a", in: ["b", "a", "c", "d", "e"]), ["a", "b", "c", "d"])
    }

    func testDemoSwitchesModel() {
        let demo = DemoBackend(replyDelayMs: 10)
        let id = demo.sessions(search: nil).first!.id
        let gpt = DemoData.models().first { $0.modelID == "gpt-5" }!
        demo.switchModel(id, model: gpt, variant: "high")
        let session = try? demo.session(id)
        XCTAssertEqual(session?.model, "openai/gpt-5")
        XCTAssertEqual(session?.variant, "high")
    }
}

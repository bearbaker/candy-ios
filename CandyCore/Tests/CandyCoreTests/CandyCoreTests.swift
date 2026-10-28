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

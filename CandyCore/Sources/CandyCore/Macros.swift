import Foundation

/// Chrome macros: steps the user recorded once on the PC (~/.candy/macros) and Candy replays
/// through OpenCode's shell API, like `DirectShot`: no model involved.
/// The PC side is the Candy Macro engine at ~/.candy/macro/macro.mjs (Node + Playwright).
enum Macros {
    struct Info: Equatable, Identifiable {
        let name: String
        let description: String
        let params: [String]
        let steps: Int
        var id: String { name }

        /// "yt-search" -> "Yt search": a readable title when the macro has no description.
        var title: String {
            let words = name.replacingOccurrences(of: "-", with: " ").replacingOccurrences(of: "_", with: " ")
            return words.prefix(1).uppercased() + words.dropFirst()
        }
    }

    struct Run: Equatable {
        let ok: Bool
        let error: String?
        let failedStep: Int?
        let stepsDone: Int
        let stepsTotal: Int
        /// Text the user marked with Alt+click while recording, by name ("text1", "title"…).
        let extracted: [(key: String, value: String)]
        let url: String?
        let ms: Int?

        static func == (a: Run, b: Run) -> Bool {
            a.ok == b.ok && a.error == b.error && a.failedStep == b.failedStep && a.stepsDone == b.stepsDone
                && a.stepsTotal == b.stepsTotal && a.url == b.url && a.ms == b.ms
                && a.extracted.map(\.key) == b.extracted.map(\.key) && a.extracted.map(\.value) == b.extracted.map(\.value)
        }
    }

    enum ListOutcome: Equatable {
        case ok([Info])
        /// The engine isn't on this PC yet (~/.candy/macro/macro.mjs missing).
        case notInstalled
        /// Node.js isn't installed or isn't on the PATH OpenCode uses.
        case noNode
        case failed(String)
    }

    enum RunOutcome: Equatable {
        /// The macro ran (or failed at a step); the screenshot was saved either way.
        case finished(Run)
        case notInstalled
        case noNode
        case failed(String)
    }

    static let setupHint = "Set up Candy Macro on your PC (~/.candy/macro), then record a macro there."

    static func isSafeName(_ name: String) -> Bool {
        name.range(of: #"^[A-Za-z0-9_-]{1,64}$"#, options: .regularExpression) != nil
    }

    static func isSafeParam(_ key: String) -> Bool {
        key.range(of: #"^[A-Za-z0-9_]{1,40}$"#, options: .regularExpression) != nil
    }

    /// Where the result screenshot is saved, relative to the project (readable with OpenCode's file API).
    static func newShotPath(now: Millis = nowMillis()) -> String {
        ".candy/shots/\(now)-macro.png"
    }

    static func timeoutMs(steps: Int) -> Int { min(240_000, 60_000 + steps * 15_000) }

    // MARK: Commands

    static func listCommand(os: DirectShot.HostOS) -> String {
        wrap(["list"], os: os)
    }

    /// Builds the play command. Unsafe names or param keys are dropped, values are quoted.
    static func playCommand(name: String, params: [String: String], shot: String, os: DirectShot.HostOS) -> String? {
        guard isSafeName(name) else { return nil }
        var args = ["play", name]
        for key in params.keys.sorted() where isSafeParam(key) {
            args.append("--\(key)=\(params[key] ?? "")")
        }
        args.append("--shot=\(shot)")
        return wrap(args, os: os)
    }

    private static func wrap(_ args: [String], os: DirectShot.HostOS) -> String {
        switch os {
        case .windows:
            // OpenCode runs PowerShell on Windows. Single quotes: nothing inside is expanded.
            // Double quotes get mangled on the way to PowerShell, so none are sent (values swap them for ').
            let quoted = args.map {
                "'" + $0.replacingOccurrences(of: "\"", with: "'").replacingOccurrences(of: "'", with: "''") + "'"
            }.joined(separator: " ")
            return """
            $m = Join-Path $HOME '.candy\\macro\\macro.mjs'
            $pw = Join-Path $HOME '.candy\\macro\\node_modules\\playwright-core'
            if (-not ((Test-Path $m) -and (Test-Path $pw))) { 'CANDY_NOMACRO' }
            elseif (-not (Get-Command node -ErrorAction SilentlyContinue)) { 'CANDY_NONODE' }
            else { & node $m \(quoted) }
            """
        case .mac, .linux:
            let quoted = args.map { "'" + $0.replacingOccurrences(of: "'", with: "'\\''") + "'" }.joined(separator: " ")
            return """
            m="$HOME/.candy/macro/macro.mjs"
            if [ ! -f "$m" ] || [ ! -d "$HOME/.candy/macro/node_modules/playwright-core" ]; then echo CANDY_NOMACRO
            elif ! command -v node >/dev/null 2>&1; then echo CANDY_NONODE
            else node "$m" \(quoted) 2>&1; fi
            """
        }
    }

    // MARK: Parsing

    /// The engine prints one JSON line as its result; anything before it is noise (warnings).
    private static func lastJSON(_ output: String) -> Any? {
        let lines = output.components(separatedBy: .newlines).map { $0.trimmed() }
        for line in lines.reversed() where line.hasPrefix("{") || line.hasPrefix("[") {
            if let value = JSON.parse(line) { return value }
        }
        return nil
    }

    private static func markers(_ output: String) -> (notInstalled: Bool, noNode: Bool) {
        let lines = Set(output.components(separatedBy: .newlines).map { $0.trimmed() })
        let missingModule = output.contains("Cannot find package 'playwright-core'")
            || (output.contains("Cannot find module") && output.contains("playwright"))
        return (lines.contains("CANDY_NOMACRO") || missingModule, lines.contains("CANDY_NONODE"))
    }

    private static func tail(_ output: String) -> String {
        let text = output.components(separatedBy: .newlines).map { $0.trimmed() }.filter { !$0.isEmpty }
            .suffix(2).joined(separator: " ")
        return String(text.prefix(200))
    }

    static func parseList(_ output: String) -> ListOutcome {
        let m = markers(output)
        if m.notInstalled { return .notInstalled }
        if m.noNode { return .noNode }
        let json = lastJSON(output)
        if let array = json as? [Any] {
            let infos = array.compactMap { $0 as? JSONObject }.compactMap { o -> Info? in
                guard let name = o.str("name"), isSafeName(name), o.str("error") == nil else { return nil }
                let params = (o.arr("params") ?? []).compactMap { $0 as? String }.filter(isSafeParam)
                return Info(name: name, description: o.str("description")?.trimmed() ?? "", params: params, steps: o.int("steps") ?? 0)
            }
            return .ok(infos.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending })
        }
        if let o = json as? JSONObject, let error = o.str("error") { return .failed(error) }
        let rest = tail(output)
        return .failed(rest.isEmpty ? "Couldn't read your macros." : "Couldn't read your macros: " + rest)
    }

    static func parseRun(_ output: String) -> RunOutcome {
        let m = markers(output)
        if m.notInstalled { return .notInstalled }
        if m.noNode { return .noNode }
        guard let o = lastJSON(output) as? JSONObject else {
            let rest = tail(output)
            return .failed(rest.isEmpty ? "The macro didn't finish." : "The macro didn't finish: " + rest)
        }
        // A result without step counts is an early error (missing params, unknown macro).
        guard o.has("stepsTotal") else { return .failed(o.str("error") ?? "The macro didn't run.") }
        var extracted: [(key: String, value: String)] = []
        for (key, value) in o.obj("extracted") ?? [:] {
            guard let text = JSON.string(value)?.trimmed(), !text.isEmpty else { continue }
            extracted.append((key: key, value: String(text.prefix(2000))))
        }
        extracted.sort { $0.key < $1.key }
        let ok = (o["ok"] as? Bool) ?? false
        return .finished(Run(
            ok: ok,
            error: ok ? nil : (o.str("error") ?? "A step failed."),
            failedStep: o.int("failedStep"),
            stepsDone: o.int("stepsDone") ?? 0,
            stepsTotal: o.int("stepsTotal") ?? 0,
            extracted: extracted,
            url: o.str("url")?.nonBlank,
            ms: o.int("ms")
        ))
    }
}

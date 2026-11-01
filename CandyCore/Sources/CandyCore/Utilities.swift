import Foundation

// MARK: - String helpers

extension String {
    func trimmed() -> String { trimmingCharacters(in: .whitespacesAndNewlines) }

    func trimmingCharacters(_ chars: String) -> String {
        trimmingCharacters(in: CharacterSet(charactersIn: chars))
    }

    func trimmingTrailing(_ chars: String) -> String {
        var s = self
        while let last = s.last, chars.contains(last) { s.removeLast() }
        return s
    }

    func substring(before separator: String) -> String {
        guard let range = range(of: separator) else { return self }
        return String(self[..<range.lowerBound])
    }

    func substring(afterLast separator: String) -> String {
        guard let range = range(of: separator, options: .backwards) else { return self }
        return String(self[range.upperBound...])
    }
}

// MARK: - Project folders

/// Small helpers for comparing project folders from a Windows, macOS or Linux PC.
enum ProjectPaths {
    /// "C:\\Users\\me\\candy" or "/home/me/candy/" -> "candy".
    static func folderName(_ path: String) -> String {
        let trimmed = path.trimmingTrailing("/\\")
        let name = trimmed.substring(afterLast: "/").substring(afterLast: "\\")
        return name.nonBlank ?? path
    }

    /// Comparable form: forward slashes, no trailing slash, case-insensitive.
    static func key(_ path: String) -> String {
        path.replacingOccurrences(of: "\\", with: "/").trimmingTrailing("/").lowercased()
    }

    static func same(_ a: String?, _ b: String?) -> Bool {
        guard let a, let b else { return false }
        return key(a) == key(b)
    }
}

// MARK: - Server address

enum ServerAddress {
    /// Ensures a scheme and a trailing slash, e.g. "192.168.1.5:4096" -> "http://192.168.1.5:4096/".
    static func normalize(_ raw: String) -> String {
        var value = raw.trimmed()
        if value.isEmpty { return "http://localhost/" }
        if !value.hasPrefix("http://") && !value.hasPrefix("https://") { value = "http://" + value }
        if !value.hasSuffix("/") { value += "/" }
        return value
    }

    /// OpenCode authenticates with HTTP Basic: user `opencode`, password = service password or pairing token.
    static func basicAuth(_ secret: String) -> String? {
        guard secret.nonBlank != nil else { return nil }
        return "Basic " + Data("opencode:\(secret)".utf8).base64EncodedString()
    }
}

// MARK: - Pairing

/// A server address plus an optional one-time pairing code.
/// `candidates` holds every address the server offered (one per network interface).
struct PairingTarget: Equatable {
    var baseUrl: String
    var code: String?
    var candidates: [String]

    init(baseUrl: String, code: String?, candidates: [String]? = nil) {
        self.baseUrl = baseUrl
        self.code = code
        self.candidates = candidates ?? [baseUrl]
    }
}

enum Pairing {
    private static let connectMarker = "/auth/connect/"

    /// Accepts the `opencode pair` QR JSON, a full pairing link, the remote link,
    /// a bare code (combined with the address field) or a plain server address.
    static func parse(_ input: String, fallbackBaseUrl: String) -> PairingTarget {
        let trimmed = input.trimmed()
        if trimmed.isEmpty { return PairingTarget(baseUrl: fallbackBaseUrl.trimmed(), code: nil) }

        if trimmed.hasPrefix("{"), let qr = parseQrJSON(trimmed) { return qr }

        if let range = trimmed.range(of: connectMarker, options: .caseInsensitive), range.lowerBound > trimmed.startIndex {
            let base = String(trimmed[..<range.lowerBound])
            let code = String(trimmed[range.upperBound...])
                .substring(before: "?")
                .substring(before: "#")
                .trimmed()
                .trimmingCharacters("/")
            return PairingTarget(baseUrl: base, code: code.nonBlank)
        }

        if !trimmed.contains("://") {
            return PairingTarget(baseUrl: fallbackBaseUrl.trimmed(), code: trimmed.trimmingCharacters("/"))
        }
        return PairingTarget(baseUrl: trimmed, code: nil)
    }

    private static func parseQrJSON(_ text: String) -> PairingTarget? {
        guard let json = JSON.object(text) else { return nil }
        let code = (json["code"] as? String)?.trimmed().nonBlank
        var urls: [String] = []
        for case let url as String in json.arr("urls") ?? [] {
            let clean = url.trimmed().trimmingTrailing("/")
            if (clean.hasPrefix("http://") || clean.hasPrefix("https://")) && !urls.contains(clean) {
                urls.append(clean)
            }
        }
        guard let first = urls.first else { return nil }
        return PairingTarget(baseUrl: first, code: code, candidates: urls)
    }
}

// MARK: - Screenshots

/// What a screenshot request should capture.
enum ShotKind: String, CaseIterable {
    case app, screen

    var tag: String { rawValue }
    var label: String { self == .app ? "the app" : "my screen" }
}

/// On-demand screenshots: Candy asks the agent to save an image under
/// `.candy/shots/` in the project, then reads it back through the file API.
enum Screenshots {
    private static let marker = "[Candy screenshot: "
    private static let pathRegex = try! NSRegularExpression(pattern: #"\.candy/shots/[A-Za-z0-9._-]+\.(png|jpg)"#)

    static func newPath(_ kind: ShotKind, now: Millis = nowMillis()) -> String {
        ".candy/shots/\(now)-\(kind.tag).png"
    }

    /// The prompt sent to the agent. Its first line marks it so the chat can show a compact bubble.
    static func prompt(_ kind: ShotKind, path: String) -> String {
        switch kind {
        case .app:
            return """
            \(marker)\(kind.tag)]
            Take a screenshot of this project's running app so I can see it on my phone.
            - If a dev server is already running, use it. Otherwise start it in the background without blocking on it.
            - Capture it with a headless browser at phone size, for example: npx -y playwright screenshot --viewport-size=390,844 <url> \(path) (install the browser first if needed).
            - Save it exactly to \(path), relative to the project root. Create the folder if needed.
            - If .gitignore exists and doesn't already ignore .candy/, add it. Don't change anything else.
            - If this project has no visual app, say so instead of guessing.
            - When done, reply with the file path.
            """
        case .screen:
            return """
            \(marker)\(kind.tag)]
            Take a screenshot of my whole PC screen so I can see it on my phone.
            - Windows: use PowerShell with System.Windows.Forms and System.Drawing to capture the primary screen.
            - macOS: screencapture -x \(path). Linux: gnome-screenshot -f \(path), or import -window root \(path).
            - Save it exactly to \(path), relative to the project root. Create the folder if needed.
            - If .gitignore exists and doesn't already ignore .candy/, add it. Don't change anything else.
            - If the capture fails or comes back black (for example the screen is locked, or OpenCode runs as a background service), tell me instead of retrying.
            - When done, reply with the file path.
            """
        }
    }

    /// Which kind of screenshot a user message asked for, or nil for a normal message.
    static func requestKind(_ text: String) -> ShotKind? {
        guard text.hasPrefix(marker) else { return nil }
        let tag = String(text.dropFirst(marker.count)).substring(before: "]")
        return ShotKind(rawValue: tag)
    }

    /// Screenshot paths mentioned in a reply, in order, without duplicates.
    static func paths(in text: String) -> [String] {
        let normalized = text.replacingOccurrences(of: "\\", with: "/")
        let ns = normalized as NSString
        var result: [String] = []
        for match in pathRegex.matches(in: normalized, range: NSRange(location: 0, length: ns.length)) {
            let path = ns.substring(with: match.range)
            if !result.contains(path) { result.append(path) }
        }
        return result
    }
}

// MARK: - Time

enum TimeFormat {
    /// "3m ago" style label, falling back to a date for older items.
    static func relative(_ millis: Millis, now: Millis = nowMillis()) -> String {
        guard millis > 0 else { return "" }
        let minutes = (now - millis) / 60_000
        switch minutes {
        case ..<1: return "just now"
        case ..<60: return "\(minutes)m ago"
        case ..<1_440: return "\(minutes / 60)h ago"
        case ..<10_080: return "\(minutes / 1_440)d ago"
        default:
            let formatter = DateFormatter()
            formatter.dateFormat = "MMM d"
            return formatter.string(from: Date(timeIntervalSince1970: TimeInterval(millis) / 1000))
        }
    }

    static func cost(_ usd: Double) -> String {
        usd <= 0 ? "" : String(format: "$%.4f", usd)
    }

    static func duration(_ seconds: Int) -> String {
        seconds < 60 ? "\(seconds)s" : "\(seconds / 60)m \(seconds % 60)s"
    }
}

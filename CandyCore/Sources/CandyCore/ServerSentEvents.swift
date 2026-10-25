import Foundation

/// Incremental parser for a `text/event-stream` body, fed one line at a time.
struct SSEParser {
    private var eventType: String? = nil
    private var dataLines: [String] = []

    /// Feeds one line (without its line ending). Returns an event when a blank line completes one.
    mutating func feed(_ rawLine: String) -> (type: String?, data: String)? {
        let line = rawLine.hasSuffix("\r") ? String(rawLine.dropLast()) : rawLine
        if line.isEmpty {
            defer { eventType = nil; dataLines = [] }
            guard !dataLines.isEmpty else { return nil }
            return (eventType, dataLines.joined(separator: "\n"))
        }
        if line.hasPrefix(":") { return nil } // comment / keep-alive

        let field: String
        var value: String
        if let colon = line.firstIndex(of: ":") {
            field = String(line[..<colon])
            value = String(line[line.index(after: colon)...])
            if value.hasPrefix(" ") { value.removeFirst() }
        } else {
            field = line
            value = ""
        }
        switch field {
        case "event": eventType = value
        case "data": dataLines.append(value)
        default: break // id, retry: not needed
        }
        return nil
    }

    /// Turns one SSE event into a `ServerEvent`. Two encodings exist: the SSE
    /// event name carries the type and data is the payload, or the whole
    /// {id, event, data} envelope (or a {type, properties} object) is the data.
    static func decode(type: String?, data: String) -> ServerEvent {
        guard let parsed = JSON.object(data) else { return ServerEvent(type: type ?? "", payloadJSON: nil) }
        if let name = parsed["event"] as? String, let inner = parsed["data"] as? String {
            return ServerEvent(type: name, payloadJSON: inner)
        }
        let name = type?.nonBlank ?? (parsed["event"] as? String) ?? (parsed["type"] as? String) ?? ""
        return ServerEvent(type: name, payloadJSON: data)
    }
}

/// Events that should make an open chat reload. Server heartbeats and status pings don't.
func eventShouldRefresh(_ event: ServerEvent) -> Bool {
    event.type == "stream.open" || !event.type.hasPrefix("server.")
}

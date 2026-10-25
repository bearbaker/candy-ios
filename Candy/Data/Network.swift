import Foundation

/// The URLSession every OpenCode request goes through. Cookies from `opencode pair`
/// (a ~30-day session cookie) are kept in the shared, persistent cookie store.
enum Net {
    static let session: URLSession = {
        let config = URLSessionConfiguration.default
        config.httpCookieStorage = .shared
        config.httpCookieAcceptPolicy = .always
        config.httpShouldSetCookies = true
        config.timeoutIntervalForRequest = 60
        config.waitsForConnectivity = false
        return URLSession(configuration: config)
    }()

    /// Long-lived stream connections: a long idle timeout, the server sends heartbeats.
    static let streamSession: URLSession = {
        let config = URLSessionConfiguration.default
        config.httpCookieStorage = .shared
        config.httpCookieAcceptPolicy = .always
        config.timeoutIntervalForRequest = 300
        config.timeoutIntervalForResource = 7 * 24 * 3600
        return URLSession(configuration: config)
    }()

    /// Percent-encodes one path segment (slashes included).
    static func segment(_ value: String) -> String {
        var allowed = CharacterSet.urlPathAllowed
        allowed.remove(charactersIn: "/?#")
        return value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
    }

    /// `application/x-www-form-urlencoded`-style encoding, with %20 for spaces.
    static func formEncode(_ value: String) -> String {
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._*")
        return value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
    }
}

/// HTTP client bound to one server address and secret.
struct OpenCodeClient: Sendable {
    let baseURL: String
    let token: String
    var session: URLSession = Net.session
    var timeout: TimeInterval = 60

    init(baseURL: String, token: String, timeout: TimeInterval = 60) {
        self.baseURL = ServerAddress.normalize(baseURL)
        self.token = token
        self.timeout = timeout
    }

    func data(_ method: String, _ path: String, query: [URLQueryItem] = [], body: JSONObject? = nil,
              headers: [String: String] = [:]) async throws -> Data {
        guard var components = URLComponents(string: baseURL + path) else { throw URLError(.badURL) }
        if !query.isEmpty { components.queryItems = query }
        guard let url = components.url else { throw URLError(.badURL) }
        var request = URLRequest(url: url, timeoutInterval: timeout)
        request.httpMethod = method
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let auth = ServerAddress.basicAuth(token) { request.setValue(auth, forHTTPHeaderField: "Authorization") }
        for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
        if let body {
            request.httpBody = JSON.data(body)
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        guard (200..<300).contains(http.statusCode) else { throw HTTPStatusError(code: http.statusCode) }
        return data
    }

    func object(_ method: String, _ path: String, query: [URLQueryItem] = [], body: JSONObject? = nil) async throws -> JSONObject {
        let data = try await self.data(method, path, query: query, body: body)
        return (JSON.parse(data) as? JSONObject) ?? [:]
    }

    func any(_ path: String) async throws -> Any? {
        JSON.parse(try await self.data("GET", path))
    }

    /// True if anything answers within a few seconds. Any HTTP status counts
    /// (an unauthenticated 401 still proves the address is reachable).
    static func isReachable(_ baseURL: String) async -> Bool {
        guard let url = URL(string: ServerAddress.normalize(baseURL) + "api/info") else { return false }
        var request = URLRequest(url: url, timeoutInterval: 3)
        request.httpMethod = "GET"
        do {
            let (_, response) = try await Net.session.data(for: request)
            return response is HTTPURLResponse
        } catch {
            return false
        }
    }
}

/// Subscribes to `GET /api/event` and reconnects automatically.
///
/// The server stream is volatile: events during a disconnect are missed, which is
/// why consumers refresh after every "stream.open".
enum EventStream {
    typealias Endpoint = @MainActor @Sendable () -> (url: String, token: String)?

    static func events(endpoint: @escaping Endpoint) -> AsyncStream<ServerEvent> {
        AsyncStream { continuation in
            let task = Task.detached(priority: .utility) {
                while !Task.isCancelled {
                    guard let target = await endpoint(), !target.url.isEmpty,
                          let url = URL(string: ServerAddress.normalize(target.url) + "api/event") else { break }
                    var request = URLRequest(url: url)
                    request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
                    if let auth = ServerAddress.basicAuth(target.token) {
                        request.setValue(auth, forHTTPHeaderField: "Authorization")
                    }
                    do {
                        let (bytes, response) = try await Net.streamSession.bytes(for: request)
                        if let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) {
                            continuation.yield(ServerEvent(type: "stream.open"))
                            var parser = SSEParser()
                            var line: [UInt8] = []
                            line.reserveCapacity(4096)
                            // Byte by byte: `bytes.lines` drops the blank lines SSE uses as separators.
                            for try await byte in bytes {
                                if byte == 0x0A {
                                    if let event = parser.feed(String(decoding: line, as: UTF8.self)) {
                                        continuation.yield(SSEParser.decode(type: event.type, data: event.data))
                                    }
                                    line.removeAll(keepingCapacity: true)
                                } else {
                                    line.append(byte)
                                }
                            }
                        }
                    } catch {
                        // Fall through to retry.
                    }
                    if Task.isCancelled { break }
                    continuation.yield(ServerEvent(type: "stream.retrying"))
                    try? await Task.sleep(nanoseconds: 1_500_000_000)
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}

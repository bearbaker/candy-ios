import Foundation

/// A non-2xx HTTP response.
struct HTTPStatusError: Error, Equatable {
    var code: Int
}

/// Turns networking errors into short, human-readable messages.
enum Errors {
    static func friendly(_ error: Error) -> String {
        if let candy = error as? CandyError { return candy.message }
        if let http = error as? HTTPStatusError { return httpMessage(http.code) }
        if let url = error as? URLError {
            switch url.code {
            case .cannotFindHost, .dnsLookupFailed, .unsupportedURL, .badURL:
                return "Can't find that server. Check the address."
            case .cannotConnectToHost, .networkConnectionLost, .notConnectedToInternet:
                return "Couldn't connect. Is OpenCode running and reachable?"
            case .timedOut:
                return "The server took too long to respond."
            case .secureConnectionFailed, .serverCertificateUntrusted, .serverCertificateHasBadDate:
                return "The secure connection failed. Check the address or your tunnel."
            case .cancelled:
                return "Cancelled."
            default:
                return "Network error (\(url.code.rawValue))."
            }
        }
        let text = error.localizedDescription
        return text.nonBlank ?? "Something went wrong."
    }

    /// True when the PC simply can't be reached (off, asleep, OpenCode not running,
    /// no network). Those get the "Can't reach your PC" screen instead of a red error.
    /// Wrong passwords (401/403) and server errors (5xx) are not offline.
    static func isOffline(_ error: Error) -> Bool {
        var current: NSError? = error as NSError
        var depth = 0
        while let ns = current, depth < 8 {
            if ns.domain == NSURLErrorDomain, offlineURLCodes.contains(ns.code) { return true }
            if ns.domain == NSPOSIXErrorDomain, offlinePOSIXCodes.contains(Int32(ns.code)) { return true }
            current = ns.userInfo[NSUnderlyingErrorKey] as? NSError
            depth += 1
        }
        return false
    }

    private static let offlineURLCodes: Set<Int> = Set(([
        .cannotConnectToHost, .cannotFindHost, .dnsLookupFailed, .timedOut,
        .networkConnectionLost, .notConnectedToInternet, .dataNotAllowed, .internationalRoamingOff,
        // A tunnel (opencode pair --remote, Cloudflare, ngrok) whose PC is off often fails the
        // TLS handshake instead of refusing the connection. Bad certificates are not included.
        .secureConnectionFailed,
    ] as [URLError.Code]).map(\.rawValue))

    private static let offlinePOSIXCodes: Set<Int32> = Set(([
        .ECONNREFUSED, .ECONNRESET, .ECONNABORTED, .EHOSTUNREACH, .EHOSTDOWN,
        .ENETUNREACH, .ENETDOWN, .ETIMEDOUT, .ENOTCONN, .EPIPE,
    ] as [POSIXErrorCode]).map(\.rawValue))

    static func httpMessage(_ code: Int) -> String {
        switch code {
        case 401, 403: return "Not authorized. Pair again or check the password."
        case 404: return "Not found. Is this an OpenCode server?"
        case 500...599: return "The server reported an error (\(code))."
        default: return "Request failed (\(code))."
        }
    }
}

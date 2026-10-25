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

    static func httpMessage(_ code: Int) -> String {
        switch code {
        case 401, 403: return "Not authorized. Pair again or check the password."
        case 404: return "Not found. Is this an OpenCode server?"
        case 500...599: return "The server reported an error (\(code))."
        default: return "Request failed (\(code))."
        }
    }
}

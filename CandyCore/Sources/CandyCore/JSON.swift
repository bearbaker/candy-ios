import Foundation

/*
 * Tolerant JSON access over `JSONSerialization` output. The server's JSON is
 * version-dependent, so every accessor returns nil instead of throwing when a
 * field is missing or has an unexpected type.
 */

typealias JSONObject = [String: Any]

enum JSON {
    /// Parses text into any JSON value (object, array, string, number…).
    static func parse(_ data: Data) -> Any? {
        guard !data.isEmpty else { return nil }
        return try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
    }

    static func parse(_ text: String) -> Any? { parse(Data(text.utf8)) }

    static func object(_ text: String) -> JSONObject? { parse(text) as? JSONObject }

    /// Serializes a request body.
    static func data(_ object: JSONObject) -> Data {
        (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])) ?? Data("{}".utf8)
    }

    static func string(_ value: Any?) -> String? {
        switch value {
        case let s as String: return s
        case let i as Int: return String(i)
        case let i as Int64: return String(i)
        case let d as Double: return d.rounded() == d && abs(d) < 1e15 ? String(Int64(d)) : String(d)
        case let n as NSNumber: return n.stringValue
        default: return nil
        }
    }

    static func double(_ value: Any?) -> Double? {
        switch value {
        case let d as Double: return d
        case let i as Int: return Double(i)
        case let i as Int64: return Double(i)
        case let s as String: return Double(s)
        case let n as NSNumber: return n.doubleValue
        default: return nil
        }
    }

    static func int64(_ value: Any?) -> Int64? {
        switch value {
        case let i as Int: return Int64(i)
        case let i as Int64: return i
        case let d as Double: return d.isFinite ? Int64(d) : nil
        case let s as String: return Int64(s) ?? Double(s).flatMap { $0.isFinite ? Int64($0) : nil }
        case let n as NSNumber: return n.int64Value
        default: return nil
        }
    }

    /// Compact text form of any value (used to show tool input objects).
    static func text(_ value: Any) -> String {
        if let s = value as? String { return s }
        if JSONSerialization.isValidJSONObject(value),
           let data = try? JSONSerialization.data(withJSONObject: value, options: [.sortedKeys]),
           let text = String(data: data, encoding: .utf8) {
            return text
        }
        return String(describing: value)
    }
}

extension Dictionary where Key == String, Value == Any {
    func str(_ key: String) -> String? { JSON.string(self[key]) }
    func dbl(_ key: String) -> Double? { JSON.double(self[key]) }
    func i64(_ key: String) -> Int64? { JSON.int64(self[key]) }
    func int(_ key: String) -> Int? { JSON.int64(self[key]).map { Int($0) } }
    func obj(_ key: String) -> JSONObject? { self[key] as? JSONObject }
    func arr(_ key: String) -> [Any]? { self[key] as? [Any] }
    func objects(_ key: String) -> [JSONObject] { (self[key] as? [Any])?.compactMap { $0 as? JSONObject } ?? [] }
    func has(_ key: String) -> Bool {
        guard let value = self[key] else { return false }
        return !(value is NSNull)
    }
}

extension String {
    /// nil when blank, like Kotlin's `takeIf { it.isNotBlank() }`.
    var nonBlank: String? { trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : self }
}

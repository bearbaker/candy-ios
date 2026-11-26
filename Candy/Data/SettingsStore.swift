import Foundation
import Observation
import Security

/// App settings. Plain values live in UserDefaults; the server password/token and
/// the Sarvam key live in the Keychain, readable only by this app on this device.
@MainActor
@Observable
final class SettingsStore {
    @ObservationIgnored private let defaults = UserDefaults.standard

    private(set) var serverUrl: String
    private(set) var token: String
    private(set) var agent: String
    private(set) var model: String
    /// Effort for new chats' model ("high"…); blank for the model's default.
    private(set) var modelVariant: String

    init() {
        serverUrl = defaults.string(forKey: Keys.serverUrl) ?? ""
        agent = defaults.string(forKey: Keys.agent) ?? ""
        model = defaults.string(forKey: Keys.model) ?? ""
        modelVariant = defaults.string(forKey: Keys.modelVariant) ?? ""
        token = Keychain.read(Keys.token) ?? ""
    }

    var isConfigured: Bool { !serverUrl.isEmpty }

    func setServerUrl(_ value: String) { defaults.set(value, forKey: Keys.serverUrl); serverUrl = value }
    func setToken(_ value: String) { Keychain.write(Keys.token, value); token = value }
    func setAgent(_ value: String) { defaults.set(value, forKey: Keys.agent); agent = value }
    /// The default model for new chats; a new model starts at its default effort unless one is given.
    func setModel(_ value: String, variant: String = "") {
        defaults.set(value, forKey: Keys.model)
        defaults.set(variant, forKey: Keys.modelVariant)
        model = value
        modelVariant = variant
    }

    /// Models picked lately in chats, newest first.
    var recentModels: [String] { defaults.stringArray(forKey: Keys.recentModels) ?? [] }
    func setRecentModels(_ value: [String]) { defaults.set(value, forKey: Keys.recentModels) }

    /// Project folder new chats are created in; blank until the user picks one.
    var projectDir: String { defaults.string(forKey: Keys.project) ?? "" }
    func setProjectDir(_ value: String) { defaults.set(value, forKey: Keys.project) }

    func readDraft(_ key: String) -> String { defaults.string(forKey: "draft:" + key) ?? "" }

    func writeDraft(_ key: String, _ value: String) {
        if value.isEmpty { defaults.removeObject(forKey: "draft:" + key) }
        else { defaults.set(value, forKey: "draft:" + key) }
    }

    /// Forget the server, token, drafts and choices (the Sarvam key stays: it's the user's own).
    func signOut() {
        for key in defaults.dictionaryRepresentation().keys where key.hasPrefix("draft:") {
            defaults.removeObject(forKey: key)
        }
        for key in [Keys.serverUrl, Keys.agent, Keys.model, Keys.modelVariant, Keys.recentModels, Keys.project] {
            defaults.removeObject(forKey: key)
        }
        Keychain.write(Keys.token, "")
        serverUrl = ""; token = ""; agent = ""; model = ""; modelVariant = ""
        if let cookies = HTTPCookieStorage.shared.cookies {
            cookies.forEach { HTTPCookieStorage.shared.deleteCookie($0) }
        }
    }

    private enum Keys {
        static let serverUrl = "server_url"
        static let token = "token"
        static let agent = "agent"
        static let model = "model"
        static let modelVariant = "model_variant"
        static let recentModels = "recent_models"
        static let project = "project_dir"
    }
}

/// Minimal generic-password Keychain wrapper.
enum Keychain {
    private static let service = "candy.opencode"

    static func read(_ account: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func write(_ account: String, _ value: String) {
        let base: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(base as CFDictionary)
        guard !value.isEmpty else { return }
        var add = base
        add[kSecValueData as String] = Data(value.utf8)
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(add as CFDictionary, nil)
    }
}

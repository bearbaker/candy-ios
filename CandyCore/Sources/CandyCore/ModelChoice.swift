import Foundation

// MARK: - Model and effort

/// Helpers for the chat's model picker: effort names and order, labels, grouping and search.
enum ModelChoice {
    /// Effort levels from least to most thinking. Others keep OpenCode's order, after these.
    private static let effortOrder = ["none", "minimal", "low", "medium", "high", "xhigh", "max"]

    static func ordered(_ variants: [String]) -> [String] {
        let known = effortOrder.filter { variants.contains($0) }
        let others = variants.filter { !effortOrder.contains($0) }
        var seen = Set<String>()
        return (known + others).filter { seen.insert($0).inserted }
    }

    /// "high" → "High", "xhigh" → "Extra high".
    static func effortLabel(_ variant: String) -> String {
        switch variant.lowercased() {
        case "xhigh": return "Extra high"
        case "none": return "Off"
        default:
            let words = variant.replacingOccurrences(of: "-", with: " ").replacingOccurrences(of: "_", with: " ")
            return words.prefix(1).uppercased() + words.dropFirst()
        }
    }

    /// The pill's text: "Claude Sonnet 4.5 · High", or "Default model" before anything is known.
    static func label(model: String?, variant: String?, models: [ModelInfo]) -> String {
        guard let model else { return "Default model" }
        let name = models.first { $0.ref == model }?.name ?? (model.split(separator: "/").last.map(String.init) ?? model)
        guard let variant else { return name }
        return name + " · " + effortLabel(variant)
    }

    /// "anthropic" → "Anthropic", "openai" → "OpenAI".
    static func providerName(_ id: String) -> String {
        let known = ["openai": "OpenAI", "anthropic": "Anthropic", "google": "Google", "openrouter": "OpenRouter",
                     "xai": "xAI", "deepseek": "DeepSeek", "mistral": "Mistral", "moonshotai": "Moonshot AI",
                     "github-copilot": "GitHub Copilot", "opencode": "OpenCode", "groq": "Groq", "zai": "Z.ai"]
        if let name = known[id.lowercased()] { return name }
        return id.split(separator: "-").map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined(separator: " ")
    }

    /// Models whose name, id or provider contains every word searched for.
    static func search(_ models: [ModelInfo], _ text: String) -> [ModelInfo] {
        let words = text.lowercased().split(whereSeparator: { $0.isWhitespace }).map(String.init)
        guard !words.isEmpty else { return models }
        return models.filter { model in
            let hay = (model.name + " " + model.modelID + " " + model.providerID + " " + providerName(model.providerID)).lowercased()
            return words.allSatisfy { hay.contains($0) }
        }
    }

    struct Section: Identifiable, Equatable {
        let provider: String
        let models: [ModelInfo]
        var id: String { provider }
    }

    /// Provider sections in a stable order (by provider name), models in OpenCode's order within each.
    static func byProvider(_ models: [ModelInfo]) -> [Section] {
        var order: [String] = []
        var groups: [String: [ModelInfo]] = [:]
        for model in models {
            if groups[model.providerID] == nil { order.append(model.providerID) }
            groups[model.providerID, default: []].append(model)
        }
        return order
            .sorted { providerName($0).localizedCaseInsensitiveCompare(providerName($1)) == .orderedAscending }
            .map { Section(provider: $0, models: groups[$0] ?? []) }
    }

    /// The effort to keep when switching to `model`: the same level if it has it, else its default.
    static func carryOver(_ variant: String?, to model: ModelInfo) -> String? {
        guard let variant, model.variants.contains(variant) else { return nil }
        return variant
    }

    /// Recently used model refs, newest first, at most `limit`.
    static func remember(_ ref: String, in recents: [String], limit: Int = 4) -> [String] {
        Array(([ref] + recents.filter { $0 != ref }).prefix(limit))
    }
}

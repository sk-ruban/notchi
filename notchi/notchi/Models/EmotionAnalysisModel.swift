import Foundation

nonisolated struct EmotionAnalysisModel: Identifiable, Hashable {
    let rawValue: String
    let provider: EmotionAnalysisProvider
    let maxOutputTokens: Int
    /// Sent only for presets known to accept it; other models and gateways may reject the parameter.
    let effort: String?
    private let presetName: String?

    var id: String { rawValue }

    var displayName: String { presetName ?? rawValue }

    var isPreset: Bool { presetName != nil }

    private static let claudeAnswerTokens = 50
    private static let openAIAnswerTokens = 80
    // Reasoning models spend most of this on reasoning tokens: ~266 for a one-sentence prompt.
    static let reasoningOutputTokens = 1024

    private init(
        rawValue: String,
        provider: EmotionAnalysisProvider,
        presetName: String?,
        maxOutputTokens: Int,
        effort: String?
    ) {
        self.rawValue = rawValue
        self.provider = provider
        self.presetName = presetName
        self.maxOutputTokens = maxOutputTokens
        self.effort = effort
    }

    static func custom(_ rawValue: String, provider: EmotionAnalysisProvider) -> EmotionAnalysisModel {
        EmotionAnalysisModel(
            rawValue: rawValue,
            provider: provider,
            presetName: nil,
            maxOutputTokens: reasoningOutputTokens,
            effort: nil
        )
    }

    private static func preset(
        _ rawValue: String,
        _ presetName: String,
        _ provider: EmotionAnalysisProvider,
        maxOutputTokens: Int,
        effort: String? = nil
    ) -> EmotionAnalysisModel {
        EmotionAnalysisModel(
            rawValue: rawValue,
            provider: provider,
            presetName: presetName,
            maxOutputTokens: maxOutputTokens,
            effort: effort
        )
    }

    // Claude 5.5 and later think by default, and Sonnet 5.6 can't turn it off, so they get the least
    // effort plus room to think.
    static let claudeHaiku55 = preset(
        "claude-haiku-5-5", "Claude Haiku 5.5", .claude, maxOutputTokens: reasoningOutputTokens, effort: "low")
    static let claudeSonnet56 = preset(
        "claude-sonnet-5-6", "Claude Sonnet 5.6", .claude, maxOutputTokens: reasoningOutputTokens, effort: "low")
    static let claudeHaiku45 = preset(
        "claude-haiku-4-5-20251001", "Claude Haiku 4.5", .claude, maxOutputTokens: claudeAnswerTokens)
    static let claudeSonnet46 = preset(
        "claude-sonnet-4-6", "Claude Sonnet 4.6", .claude, maxOutputTokens: claudeAnswerTokens)
    static let openAIGPT6Luna = preset(
        "gpt-6-luna", "GPT-6 Luna", .openAI, maxOutputTokens: openAIAnswerTokens, effort: "none")
    static let openAIGPT61Terra = preset(
        "gpt-6.1-terra", "GPT-6.1 Terra", .openAI, maxOutputTokens: openAIAnswerTokens, effort: "none")
    static let openAIGPT54Nano = preset(
        "gpt-5.4-nano", "GPT-5.4 nano", .openAI, maxOutputTokens: openAIAnswerTokens)
    static let openAIGPT54Mini = preset(
        "gpt-5.4-mini", "GPT-5.4 mini", .openAI, maxOutputTokens: openAIAnswerTokens)
    static let openAIGPT41Mini = preset(
        "gpt-4.1-mini", "GPT-4.1 mini", .openAI, maxOutputTokens: openAIAnswerTokens)

    static func models(for provider: EmotionAnalysisProvider) -> [EmotionAnalysisModel] {
        switch provider {
        case .claude:
            [.claudeHaiku55, .claudeSonnet56, .claudeHaiku45, .claudeSonnet46]
        case .openAI:
            [.openAIGPT6Luna, .openAIGPT61Terra, .openAIGPT54Mini, .openAIGPT54Nano, .openAIGPT41Mini]
        }
    }

    static func defaultModel(for provider: EmotionAnalysisProvider) -> EmotionAnalysisModel {
        switch provider {
        case .claude:
            .claudeHaiku45
        case .openAI:
            .openAIGPT54Mini
        }
    }

    static func resolve(_ rawValue: String, for provider: EmotionAnalysisProvider) -> EmotionAnalysisModel {
        models(for: provider).first { $0.rawValue == rawValue } ?? custom(rawValue, provider: provider)
    }

    // Identity is the id/provider pair: a fetched model and its preset are the same selection.
    static func == (lhs: EmotionAnalysisModel, rhs: EmotionAnalysisModel) -> Bool {
        lhs.rawValue == rhs.rawValue && lhs.provider == rhs.provider
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(rawValue)
        hasher.combine(provider)
    }
}

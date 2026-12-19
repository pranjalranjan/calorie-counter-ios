import Foundation

// MARK: - Typed AI Models & Reasoning Controls

public enum GeminiModel: String, Codable, CaseIterable, Identifiable, Sendable {
    case helium = "gemini-helium"
    case hydrogen = "gemini-4-hydrogen"
    case neon = "gemini-4-neon"
    case flashLite = "gemini-3.5-flash-lite"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .helium: return "Gemini Helium (Recommended)"
        case .hydrogen: return "Gemini 4 Hydrogen"
        case .neon: return "Gemini 4 Neon (Higher Reasoning)"
        case .flashLite: return "Gemini 3.5 Flash-Lite (Fastest)"
        }
    }

    public var fastestThinkingLevel: GeminiThinkingLevel {
        switch self {
        case .helium, .flashLite: return .minimal
        case .hydrogen, .neon: return .low
        }
    }

    /// Clamps a requested thinking level to what the selected Gemini model supports.
    public func normalizedThinkingLevel(_ requested: GeminiThinkingLevel) -> GeminiThinkingLevel {
        switch self {
        case .helium:
            return requested
        case .hydrogen, .neon:
            return requested == .minimal ? .low : requested
        case .flashLite:
            return requested == .xhigh ? .high : requested
        }
    }
}

public enum GeminiThinkingLevel: String, Codable, CaseIterable, Identifiable, Sendable {
    case minimal = "MINIMAL"
    case low = "LOW"
    case medium = "MEDIUM"
    case high = "HIGH"
    case xhigh = "XHIGH"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .minimal: return "Minimal (Fastest)"
        case .low: return "Low"
        case .medium: return "Medium"
        case .high: return "High (Recommended)"
        case .xhigh: return "Extra High"
        }
    }

    /// Options surfaced to the user for meal analysis and web nutrition grounding.
    public static let userSelectableCases: [GeminiThinkingLevel] = [.low, .medium, .high, .xhigh]
}

// MARK: - Search Relevance Weights

/// Column weights passed to SQLite FTS5 `bm25(ref_foods_fts, name, aliases, category)`.
/// Higher weights prioritize matches in the primary food name over aliases and broad categories.
public struct FTSColumnWeights: Equatable, Sendable {
    public let name: Double
    public let aliases: Double
    public let category: Double

    public init(name: Double, aliases: Double, category: Double) {
        self.name = name
        self.aliases = aliases
        self.category = category
    }

    public static let referenceFoodDefault = FTSColumnWeights(
        name: 4.0,
        aliases: 2.0,
        category: 1.0
    )
}

// MARK: - Centralized Application Configuration

public enum AppConfig {
    public enum Defaults {
        public static let country: String = "CH"
        public static let dietType: DietaryType = .ovoLactoVegetarian
        public static let geminiModel: GeminiModel = .helium
        public static let embeddingModel: String = "gemini-embedding-2"
        public static let embeddingDimensions: Int = 768
        public static let nutritionCacheTTLSeconds: TimeInterval = 60 * 60 * 24 * 14 // 14 days
        public static let weightEMAAlpha: Double = 0.25 // 7-day EMA: 2 / (7 + 1)
        public static let sameContextSimilarityBonus: Float = 0.04
        public static let minMealSimilarityScore: Float = 0.65
        public static let referenceSearchWeights: FTSColumnWeights = .referenceFoodDefault
    }

    /// Task-specific reasoning effort defaults tuned for `gemini-helium`.
    public enum Thinking {
        /// Multimodal meal photo/text decomposition and portion reasoning.
        public static let mealAnalysis: GeminiThinkingLevel = .high
        /// Multi-source Google Search nutrition lookup and conflict reconciliation.
        public static let groundedNutritionLookup: GeminiThinkingLevel = .high
        /// One-time cached dietary classification for unfamiliar regional dishes or brands.
        public static let dietaryClassification: GeminiThinkingLevel = .medium
    }

    public enum API {
        public static let geminiBaseURL = "https://generativelanguage.googleapis.com/v1beta"
        public static let geminiTimeoutSeconds: TimeInterval = 60
        public static let nutritionSearchTimeoutSeconds: TimeInterval = 12
        public static let openFoodFactsUserAgent = "CalorieCounteriOS/0.1 (personal nutrition tracker)"
        public static let usdaSearchEndpoint = "https://api.nal.usda.gov/fdc/v1/foods/search"
        public static let usdaFallbackKey = "DEMO_KEY"
    }
}

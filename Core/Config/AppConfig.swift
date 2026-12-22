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
        case .low: return "Low (Lowest Cost)"
        case .medium: return "Medium (Recommended)"
        case .high: return "High (Higher Cost)"
        case .xhigh: return "Extra High (Max Cost)"
        }
    }

    public var effortRank: Int {
        switch self {
        case .minimal: return 0
        case .low: return 1
        case .medium: return 2
        case .high: return 3
        case .xhigh: return 4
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

    /// Task-specific reasoning effort defaults tuned for `gemini-helium` to balance accuracy with API cost.
    public enum Thinking {
        /// Initial multimodal meal photo/text decomposition and portion reasoning.
        public static let mealAnalysis: GeminiThinkingLevel = .medium
        /// Follow-up tool-result rounds and JSON finalization (mechanical mapping does not require deep thinking).
        public static let toolFollowUp: GeminiThinkingLevel = .low
        /// Google Search nutrition lookup and conflict reconciliation.
        public static let groundedNutritionLookup: GeminiThinkingLevel = .low
        /// One-time cached dietary classification fallback when inline dietFlag is unavailable.
        public static let dietaryClassification: GeminiThinkingLevel = .low
        /// Daily AI Nutrition Coach consultation cap.
        public static let nutritionCoach: GeminiThinkingLevel = .medium

        /// Caps a requested thinking level so lightweight sub-steps never burn high-thinking output tokens.
        public static func capped(_ requested: GeminiThinkingLevel, max maxLevel: GeminiThinkingLevel) -> GeminiThinkingLevel {
            requested.effortRank <= maxLevel.effortRank ? requested : maxLevel
        }
    }

    public enum API {
        public static let geminiBaseURL = "https://generativelanguage.googleapis.com/v1beta"
        public static let geminiTimeoutSeconds: TimeInterval = 90
        public static let nutritionSearchTimeoutSeconds: TimeInterval = 12
        public static let openFoodFactsUserAgent = "CalorieCounteriOS/0.1 (personal nutrition tracker)"
        public static let usdaSearchEndpoint = "https://api.nal.usda.gov/fdc/v1/foods/search"
        public static let usdaFallbackKey = "DEMO_KEY"
    }

    public enum Location {
        public static let defaultHomeRadiusMeters: Double = 100
        public static let defaultOfficeRadiusMeters: Double = 150
        public static let poiSearchRadiusMeters: Double = 120
        public static let gpsTimeoutSeconds: TimeInterval = 6
    }

    public enum Media {
        /// 768 px keeps food plates & nutrition labels sharp while cutting image tokens by ~44% vs 1024 px.
        public static let uploadMaxDimensionPx: Double = 768
        public static let uploadJPEGQuality: Double = 0.72
        public static let thumbnailMaxDimensionPx: Double = 320
        public static let thumbnailJPEGQuality: Double = 0.68
    }

    public enum Agent {
        /// Batched parallel tool lookups let most meals complete in 2 turns (Round 1 tools -> Round 2 JSON).
        public static let maxToolCallRounds: Int = 4
        /// Hard cap on paid Google Search grounded web lookups per meal analysis to prevent cost spikes.
        public static let maxWebLookupsPerMeal: Int = 2
        public static let maxCatalogItemsInFinalization: Int = 40
        public static let maxSimilarMealsToRetrieve: Int = 3
        /// Attach at most 1 reference thumbnail to avoid duplicating large image token payloads across rounds.
        public static let maxVisualReferenceThumbnails: Int = 1
        public static let visualReferenceMinSimilarity: Float = 0.78
        public static let maxCorrectionRulesInPrompt: Int = 20
        public static let maxStaplesInPrompt: Int = 15
        public static let analysisTemperature: Double = 0.15
    }

    public enum NutritionMath {
        public static let kcalPerGramFat: Double = 9.0
        public static let lightOilFatReductionFraction: Double = 0.15
        /// Typical additional cooking fat for rich/European-restaurant curries (+4 g fat per 100 g cooked dish = +10 g per 250 g bowl).
        public static let richOilExtraFatPer100g: Double = 4.0
        /// Minimum per-100g fat (g) for a cooked dish to auto-adjust cooking oil when switching meal context
        /// (avoids adding restaurant oil to raw fruit, plain steamed veg, or black tea/coffee).
        public static let contextAdjustableMinFatPer100g: Double = 1.0
        public static let maxSaneKcalPer100g: Double = 950.0
        public static let maxSaneMacroSumPer100g: Double = 105.0
        public static let atwaterSanityMinKcal: Double = 40.0
        public static let atwaterMinRatio: Double = 0.6
        public static let atwaterMaxRatio: Double = 1.5
    }

    public enum Memory {
        /// Number of confirmed meal occurrences before an item is automatically promoted to a Personal Staple.
        public static let autoPromoteStapleThreshold: Int = 2
        /// EMA smoothing weight for updating a Personal Staple's usual portion size when logged again.
        public static let staplePortionBlendAlpha: Double = 0.35
        public static let maxQuickLogStaples: Int = 8
        /// Maximum recent logged meals scanned on-device before calling Gemini.
        public static let localFastPathRecentMealsLimit: Int = 100
        /// Maximum Personal Staples scanned on-device before calling Gemini.
        public static let localFastPathMaxStaples: Int = 100
    }

    public enum Energy {
        /// CoreMotion CMPedometer retains up to 7 rolling days of step & distance history on-device.
        public static let pedometerLookbackDays: Int = 7
        /// Conservative walking energy coefficient per step per kg body weight (~0.0375 kcal/step at 75 kg).
        public static let kcalPerStepPerKg: Double = 0.0005
        /// Walking energy coefficient per km per kg body weight (~48.8 kcal/km at 75 kg).
        public static let kcalPerKmPerKg: Double = 0.65
        /// Standard metabolic conversion (~7,700 kcal per kg body fat change).
        public static let kcalPerKgFat: Double = 7700.0
    }

    public enum MicronutrientRDA {
        /// Threshold ratio below which a 7-day average triggers a micronutrient gap alert.
        public static let gapAlertRatio: Double = 0.65

        public static let calciumMg: Double = 1000.0
        public static let potassiumMg: Double = 3400.0
        public static let sodiumUpperLimitMg: Double = 2300.0
        public static let vitaminB12Ug: Double = 2.4
        public static let vitaminDUg: Double = 15.0
        public static let folateUg: Double = 400.0

        public static func ironMg(for sex: BiologicalSexForBMR) -> Double {
            sex == .male ? 8.0 : 18.0
        }

        public static func zincMg(for sex: BiologicalSexForBMR) -> Double {
            sex == .male ? 11.0 : 8.0
        }

        public static func magnesiumMg(for sex: BiologicalSexForBMR) -> Double {
            sex == .male ? 400.0 : 310.0
        }

        public static func vitaminCMg(for sex: BiologicalSexForBMR) -> Double {
            sex == .male ? 90.0 : 75.0
        }

        public static func vitaminAUg(for sex: BiologicalSexForBMR) -> Double {
            sex == .male ? 900.0 : 700.0
        }

        /// Evidence-based Tolerable Upper Intake Limits (UL) for overbudget health alerts.
        public static func upperLimit(forID id: String) -> Double? {
            switch id {
            case "sodium": return sodiumUpperLimitMg // 2,300 mg/day
            case "iron": return 45.0                 // mg/day
            case "calcium": return 2500.0            // mg/day
            case "zinc": return 40.0                 // mg/day
            case "vitd": return 100.0                // µg/day (4,000 IU)
            case "folate": return 1000.0             // µg/day
            case "vitc": return 2000.0               // mg/day
            case "vita": return 3000.0               // µg RAE/day
            default: return nil
            }
        }
    }

    /// Evidence-based daily macro guardrails tailored for sustainable fat loss & metabolic health.
    public enum MacroThresholds {
        /// Recommended free/added sugar cap (g/day) for weight loss (~10% of daily kcal budget, clamped 35–50g per WHO).
        public static let sugarMaxFractionOfKcal: Double = 0.10
        public static let sugarAbsoluteMaxG: Double = 50.0
        public static let sugarFloorMaxG: Double = 35.0
        /// Fraction of the free-sugar cap at which free sugar triggers a soft "Watch" check-in when total sugar exceeds cap.
        public static let freeSugarWatchFractionOfCap: Double = 0.60
        /// Upper fat share of calorie budget before flagging as excessive for fat loss (32% of budget).
        public static let fatMaxFractionOfKcal: Double = 0.32
        /// Saturated fat upper limit (10% of calorie budget, AHA/WHO guideline).
        public static let saturatedFatMaxFractionOfKcal: Double = 0.10
        /// Upper carb share of calorie budget before flagging as excessive (55% of budget).
        public static let carbsMaxFractionOfKcal: Double = 0.55
        /// Recommended daily fiber target (~14 g per 1,000 kcal, minimum 25-30 g).
        public static let fiberGramsPer1000Kcal: Double = 14.0
        public static let fiberLowAlertRatio: Double = 0.70
        /// Minimum share of daily calorie budget eaten before flagging low fiber (avoids noisy alerts at breakfast).
        public static let fiberLowCheckMinBudgetFraction: Double = 0.50
        public static let fiberLowCheckMinKcal: Double = 900.0
        /// Minimum share of daily calorie budget eaten before flagging lagging protein.
        public static let proteinLowCheckMinBudgetFraction: Double = 0.65
        public static let proteinLowAlertRatio: Double = 0.60
    }

    public enum Fasting {
        public static let defaultPresetRaw: String = "16:8"
        public static let defaultStartHour: Int = 20
        public static let defaultStartMinute: Int = 0
        public static let minCustomHours: Double = 1.0
        public static let maxCustomHours: Double = 72.0
        /// Number of upcoming days scheduled as smart daily start-fast reminders.
        public static let startReminderDaysAhead: Int = 7
        public static let startNotificationIDPrefix: String = "caloriecounter.fasting.start."
        public static let endNotificationID: String = "caloriecounter.fasting.end"
    }
}

import Foundation

public enum OilRichnessLevel: String, Codable, CaseIterable, Identifiable, Sendable {
    case light
    case normal
    case rich

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .light: return "Light Oil"
        case .normal: return "Normal"
        case .rich: return "Rich / Restaurant"
        }
    }
}

public struct MicronutrientCoverage: Equatable, Sendable {
    public let itemsWithMicronutrients: Int
    public let totalItems: Int

    public init(itemsWithMicronutrients: Int, totalItems: Int) {
        self.itemsWithMicronutrients = itemsWithMicronutrients
        self.totalItems = totalItems
    }

    public var summaryLabel: String {
        guard totalItems > 0 else { return "No items logged" }
        return "\(itemsWithMicronutrients)/\(totalItems) items with full micronutrient data"
    }
}

/// Editable component inside an AI-generated meal draft prior to confirmation/saving.
public struct MealDraftItem: Identifiable, Equatable, Sendable {
    public var id: String
    public var name: String
    public var matchedFoodID: String?
    public var quantity: Double
    public var unit: String
    public var gramsEquivalent: Double
    public var availableServings: [ServingSize]
    public var per100g: NutrientProfile
    public var oilRichness: OilRichnessLevel
    public var isCookedDish: Bool
    public var computedNutrition: NutrientProfile
    public var hasMicronutrientData: Bool
    public var sourceType: NutritionSourceType
    public var sourceRef: String?
    public var confidence: ConfidenceLevel
    public var assumptionNote: String?
    public var reconciliationNote: String?
    public var alternatives: [FoodAlternative]

    public init(
        id: String = UUID().uuidString,
        name: String,
        matchedFoodID: String? = nil,
        quantity: Double,
        unit: String,
        gramsEquivalent: Double,
        availableServings: [ServingSize] = [ServingSize(label: "100 g", unit: "g", grams: 100)],
        per100g: NutrientProfile,
        oilRichness: OilRichnessLevel = .normal,
        isCookedDish: Bool = true,
        hasMicronutrientData: Bool = false,
        sourceType: NutritionSourceType,
        sourceRef: String? = nil,
        confidence: ConfidenceLevel = .medium,
        assumptionNote: String? = nil,
        reconciliationNote: String? = nil,
        alternatives: [FoodAlternative] = []
    ) {
        self.id = id
        self.name = name
        self.matchedFoodID = matchedFoodID
        self.quantity = quantity
        self.unit = unit
        self.gramsEquivalent = max(0, gramsEquivalent)
        self.availableServings = availableServings
        self.per100g = per100g
        self.oilRichness = oilRichness
        self.isCookedDish = isCookedDish
        self.hasMicronutrientData = hasMicronutrientData
        self.sourceType = sourceType
        self.sourceRef = sourceRef
        self.confidence = confidence
        self.assumptionNote = assumptionNote
        self.reconciliationNote = reconciliationNote
        self.alternatives = alternatives
        self.computedNutrition = MealMathCalculator.computeItemNutrition(
            per100g: per100g,
            grams: self.gramsEquivalent,
            oilRichness: isCookedDish ? oilRichness : .normal
        )
    }

    public mutating func updateQuantity(
        _ newQuantity: Double,
        unit newUnit: String? = nil,
        calibration: DishwareCalibration = DishwareCalibration()
    ) {
        quantity = max(0, newQuantity)
        if let newUnit {
            unit = newUnit
        }
        gramsEquivalent = MealMathCalculator.gramsEquivalent(
            quantity: quantity,
            unit: unit,
            availableServings: availableServings,
            calibration: calibration
        )
        recalculate()
    }

    public mutating func updateGramsDirectly(_ grams: Double) {
        gramsEquivalent = max(0, grams)
        if unit.lowercased() == "g" || unit.lowercased() == "ml" {
            quantity = gramsEquivalent
        }
        recalculate()
    }

    public mutating func applyOilRichness(_ level: OilRichnessLevel) {
        oilRichness = level
        recalculate()
    }

    public mutating func recalculate() {
        computedNutrition = MealMathCalculator.computeItemNutrition(
            per100g: per100g,
            grams: gramsEquivalent,
            oilRichness: isCookedDish ? oilRichness : .normal
        )
    }

    public func toMealItem(mealID: String, itemID: String = UUID().uuidString) -> MealItem {
        var item = MealItem(
            id: itemID,
            mealID: mealID,
            name: name,
            quantity: quantity,
            unit: unit,
            gramsEquivalent: gramsEquivalent,
            per100g: per100g,
            hasMicronutrientData: hasMicronutrientData,
            sourceType: sourceType,
            sourceRef: sourceRef,
            confidence: confidence,
            assumptionNote: assumptionNote,
            alternatives: alternatives
        )
        // Preserve oil-richness-adjusted totals when applicable
        item.computedNutrition = computedNutrition
        return item
    }
}

/// Complete analyzed meal proposal ready for interactive user review and editing.
public struct MealDraft: Equatable, Sendable {
    public var summary: String
    public var mealContext: MealContext
    public var venueName: String?
    public var locationCountry: String
    public var capturedAt: Date
    public var items: [MealDraftItem]
    public var similarPastMeals: [SimilarMealMatch]
    public var embedding: [Float]?
    public var aiInitialProposalJSON: String
    public var toolTrace: [String]

    public init(
        summary: String,
        mealContext: MealContext,
        venueName: String? = nil,
        locationCountry: String = AppConfig.Defaults.country,
        capturedAt: Date = Date(),
        items: [MealDraftItem],
        similarPastMeals: [SimilarMealMatch] = [],
        embedding: [Float]? = nil,
        aiInitialProposalJSON: String = "",
        toolTrace: [String] = []
    ) {
        self.summary = summary
        self.mealContext = mealContext
        self.venueName = venueName
        self.locationCountry = locationCountry
        self.capturedAt = capturedAt
        self.items = items
        self.similarPastMeals = similarPastMeals
        self.embedding = embedding
        self.aiInitialProposalJSON = aiInitialProposalJSON
        self.toolTrace = toolTrace
    }

    public var totalMacros: MacroNutrients {
        items.reduce(.zero) { $0 + $1.computedNutrition.macros }
    }

    public var totalMicros: MicroNutrients {
        items.reduce(.empty) { $0.adding($1.computedNutrition.micros) }
    }

    public var micronutrientCoverage: MicronutrientCoverage {
        MicronutrientCoverage(
            itemsWithMicronutrients: items.filter { $0.hasMicronutrientData }.count,
            totalItems: items.count
        )
    }

    public static func == (lhs: MealDraft, rhs: MealDraft) -> Bool {
        lhs.summary == rhs.summary
            && lhs.mealContext == rhs.mealContext
            && lhs.venueName == rhs.venueName
            && lhs.locationCountry == rhs.locationCountry
            && lhs.items == rhs.items
    }

    public func toMealLog(id: String = UUID().uuidString, inputText: String?, imagePath: String?) -> MealLog {
        let mealItems = items.map { $0.toMealItem(mealID: id) }
        return MealLog(
            id: id,
            loggedAt: capturedAt,
            inputText: inputText,
            imagePath: imagePath,
            mealContext: mealContext,
            venueName: venueName,
            locationCountry: locationCountry,
            aiInitialProposalJSON: aiInitialProposalJSON,
            items: mealItems,
            multimodalEmbedding: embedding
        )
    }
}

/// Deterministic nutrition math engine: handles unit-to-gram conversion, oil/richness adjustments,
/// and per-100g Atwater sanity validation so calories and macros are never freehand-estimated by the LLM.
public enum MealMathCalculator {
    public static func computeItemNutrition(
        per100g: NutrientProfile,
        grams: Double,
        oilRichness: OilRichnessLevel = .normal
    ) -> NutrientProfile {
        var scaled = per100g.scaled(forGrams: grams)
        guard grams > 0 else { return .zero }

        switch oilRichness {
        case .normal:
            return scaled
        case .light:
            let fatReduction = scaled.macros.fatG * AppConfig.NutritionMath.lightOilFatReductionFraction
            scaled.macros.fatG = max(0, scaled.macros.fatG - fatReduction)
            scaled.macros.kcal = max(0, scaled.macros.kcal - (fatReduction * AppConfig.NutritionMath.kcalPerGramFat))
            return scaled
        case .rich:
            let extraFat = (grams / 100.0) * AppConfig.NutritionMath.richOilExtraFatPer100g
            scaled.macros.fatG += extraFat
            scaled.macros.kcal += (extraFat * AppConfig.NutritionMath.kcalPerGramFat)
            return scaled
        }
    }

    /// Deterministically converts a quantity + unit into grams/ml using:
    ///   1. Explicit verified `ServingSize` on the food item (e.g., ChariTea 1 bottle = 330 ml, INDB 1 katori = 150 g)
    ///   2. User's `DishwareCalibration` (roti grams, katori ml)
    ///   3. Standard culinary conversion fallback
    public static func gramsEquivalent(
        quantity: Double,
        unit: String,
        availableServings: [ServingSize],
        calibration: DishwareCalibration = DishwareCalibration()
    ) -> Double {
        let qty = max(0, quantity)
        let u = unit.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        if u == "g" || u == "gram" || u == "grams" || u == "ml" {
            return qty
        }

        // 1. Exact unit match in the resolved food's verified serving sizes
        if let matched = availableServings.first(where: { $0.unit.lowercased() == u && $0.grams > 0 }) {
            return qty * matched.grams
        }

        // 2. Calibrated user dishware defaults
        switch u {
        case "roti", "phulka", "chapati", "chapatti":
            return qty * calibration.rotiDefaultGrams
        case "katori":
            return qty * calibration.katoriMl
        default:
            break
        }

        // 3. Standard culinary conversion defaults
        let gramsPerUnit: Double
        switch u {
        case "tsp", "teaspoon": gramsPerUnit = 5
        case "tbsp", "tablespoon": gramsPerUnit = 14
        case "cup", "tea cup": gramsPerUnit = 200
        case "glass": gramsPerUnit = 250
        case "bowl": gramsPerUnit = 250
        case "bottle": gramsPerUnit = 330
        case "can": gramsPerUnit = 330
        case "scoop": gramsPerUnit = 30
        case "slice": gramsPerUnit = 30
        case "piece", "pcs": gramsPerUnit = 50
        case "pack", "packet": gramsPerUnit = 100
        default: gramsPerUnit = 100
        }
        return qty * gramsPerUnit
    }

    /// Sanity-checks a per-100g macro profile against basic Atwater physics (4P + 4C + 9F)
    /// and physical density bounds (0...950 kcal/100g) to flag corrupted/hallucinated entries.
    public static func isSanePer100g(_ macros: MacroNutrients) -> Bool {
        guard macros.kcal >= 0, macros.kcal <= AppConfig.NutritionMath.maxSaneKcalPer100g,
              macros.proteinG >= 0, macros.carbsG >= 0, macros.fatG >= 0,
              (macros.proteinG + macros.carbsG + macros.fatG) <= AppConfig.NutritionMath.maxSaneMacroSumPer100g else {
            return false
        }
        let atwater = (4.0 * macros.proteinG) + (4.0 * macros.carbsG) + (AppConfig.NutritionMath.kcalPerGramFat * macros.fatG)
        if max(macros.kcal, atwater) > AppConfig.NutritionMath.atwaterSanityMinKcal {
            guard atwater > 0 else { return false }
            let ratio = macros.kcal / atwater
            return ratio >= AppConfig.NutritionMath.atwaterMinRatio && ratio <= AppConfig.NutritionMath.atwaterMaxRatio
        }
        return true
    }
}

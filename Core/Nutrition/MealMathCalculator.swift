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

/// Lightweight audit summary of Gemini API calls and token usage incurred while analyzing a meal draft.
public struct MealAPIUsageSummary: Equatable, Sendable {
    public var generateCallCount: Int
    public var webSearchCallCount: Int
    public var embeddingCallCount: Int
    public var promptTokens: Int
    public var outputTokens: Int
    public var thoughtTokens: Int

    public init(
        generateCallCount: Int = 0,
        webSearchCallCount: Int = 0,
        embeddingCallCount: Int = 0,
        promptTokens: Int = 0,
        outputTokens: Int = 0,
        thoughtTokens: Int = 0
    ) {
        self.generateCallCount = generateCallCount
        self.webSearchCallCount = webSearchCallCount
        self.embeddingCallCount = embeddingCallCount
        self.promptTokens = promptTokens
        self.outputTokens = outputTokens
        self.thoughtTokens = thoughtTokens
    }

    public static let zero = MealAPIUsageSummary()

    public var totalAPICalls: Int {
        generateCallCount + webSearchCallCount + embeddingCallCount
    }

    public var totalTokens: Int {
        promptTokens + outputTokens
    }

    public mutating func recordGenerateResponse(_ usage: GeminiUsageMetadata?, isWebSearch: Bool = false) {
        if isWebSearch {
            webSearchCallCount += 1
        } else {
            generateCallCount += 1
        }
        if let usage {
            promptTokens += usage.promptTokenCount ?? 0
            outputTokens += usage.billedOutputTokens
            thoughtTokens += usage.thoughtsTokenCount ?? 0
        }
    }

    public mutating func recordEmbeddingCall() {
        embeddingCallCount += 1
    }

    public var compactBadgeLabel: String {
        guard totalAPICalls > 0 else {
            return "0 API calls • On-device"
        }
        let callWord = totalAPICalls == 1 ? "API call" : "API calls"
        var parts = ["\(totalAPICalls) \(callWord)"]
        if webSearchCallCount > 0 {
            parts.append("\(webSearchCallCount) web")
        }
        if totalTokens > 0 {
            parts.append("\(Self.formatCompact(promptTokens)) in / \(Self.formatCompact(outputTokens)) out")
        }
        return parts.joined(separator: " • ")
    }

    private static func formatCompact(_ count: Int) -> String {
        if count >= 1000 {
            return String(format: "%.1fk", Double(count) / 1000.0)
        }
        return "\(count)"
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
    public var apiUsage: MealAPIUsageSummary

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
        toolTrace: [String] = [],
        apiUsage: MealAPIUsageSummary = .zero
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
        self.apiUsage = apiUsage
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

    /// Reconstructs an editable `MealDraft` from a previously saved `MealLog` (0 API calls),
    /// preserving exact per-unit gram conversions (so incrementing e.g. `1 biscuit (11g)` -> `2 biscuits`
    /// produces exact `22g`) and inferring saved oil-richness adjustments without calorie drift.
    public static func from(
        savedMeal: MealLog,
        forNewTimestamp: Date? = nil
    ) -> MealDraft {
        let isRelog = (forNewTimestamp != nil)
        let draftItems: [MealDraftItem] = savedMeal.items.map { item in
            let isPackaged = (savedMeal.mealContext == .packaged) || (item.sourceType == .openFoodFacts)
            let unitLower = item.unit.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let measureUnit = (unitLower == "ml" || unitLower == "bottle" || unitLower == "can" || unitLower == "glass") ? "ml" : "g"
            let gramsPerUnit: Double = (item.quantity > 0 && item.gramsEquivalent > 0)
                ? (item.gramsEquivalent / item.quantity)
                : max(1, item.gramsEquivalent)

            var servings: [ServingSize] = []
            if unitLower != "g" && unitLower != "gram" && unitLower != "grams" && unitLower != "ml" {
                servings.append(
                    ServingSize(
                        label: "1 \(item.unit) (\(Int(gramsPerUnit.rounded())) \(measureUnit))",
                        unit: item.unit,
                        grams: gramsPerUnit
                    )
                )
            }
            servings.append(ServingSize(label: "100 \(measureUnit)", unit: measureUnit, grams: 100))

            let inferredOil: OilRichnessLevel = {
                guard !isPackaged, item.gramsEquivalent > 0 else { return .normal }
                let baseFat = item.per100g.scaled(forGrams: item.gramsEquivalent).macros.fatG
                let fatDiff = item.computedNutrition.macros.fatG - baseFat
                let expectedRichExtra = (item.gramsEquivalent / 100.0) * AppConfig.NutritionMath.richOilExtraFatPer100g
                let expectedLightDrop = baseFat * AppConfig.NutritionMath.lightOilFatReductionFraction
                if expectedRichExtra > 0.2 && abs(fatDiff - expectedRichExtra) <= max(0.35, expectedRichExtra * 0.25) {
                    return .rich
                }
                if expectedLightDrop > 0.2 && abs(fatDiff + expectedLightDrop) <= max(0.35, expectedLightDrop * 0.25) {
                    return .light
                }
                return .normal
            }()

            var draftItem = MealDraftItem(
                id: isRelog ? UUID().uuidString : item.id,
                name: item.name,
                matchedFoodID: item.sourceRef,
                quantity: item.quantity,
                unit: item.unit,
                gramsEquivalent: item.gramsEquivalent,
                availableServings: servings,
                per100g: item.per100g,
                oilRichness: inferredOil,
                isCookedDish: !isPackaged,
                hasMicronutrientData: item.hasMicronutrientData,
                sourceType: item.sourceType,
                sourceRef: item.sourceRef,
                confidence: item.confidence,
                assumptionNote: item.assumptionNote,
                alternatives: item.alternatives
            )
            // Preserve exact saved computedNutrition until the user modifies quantity, grams, oil, or context
            draftItem.computedNutrition = item.computedNutrition
            return draftItem
        }

        let trimmedNote = savedMeal.inputText?.trimmingCharacters(in: .whitespacesAndNewlines)
        let title: String
        if let trimmedNote, !trimmedNote.isEmpty {
            title = trimmedNote
        } else if !savedMeal.items.isEmpty {
            title = savedMeal.items.map(\.name).joined(separator: ", ")
        } else {
            title = "Logged Meal"
        }

        return MealDraft(
            summary: title,
            mealContext: savedMeal.mealContext,
            venueName: savedMeal.venueName,
            locationCountry: savedMeal.locationCountry,
            capturedAt: forNewTimestamp ?? savedMeal.loggedAt,
            items: draftItems,
            similarPastMeals: [],
            embedding: savedMeal.multimodalEmbedding,
            aiInitialProposalJSON: savedMeal.aiInitialProposalJSON ?? "",
            toolTrace: [isRelog ? "relog_from_saved_meal(\(savedMeal.dateKey) — 0 API calls)" : "edit_saved_meal(\(savedMeal.dateKey) — 0 API calls)"],
            apiUsage: .zero
        )
    }

    /// Updates `mealContext` and deterministically adjusts cooked items (switching restaurant-labeled items
    /// to verified home recipes when available, cleaning "(restaurant style)" suffixes, and adjusting
    /// `oilRichness` + recalculating calories/fat immediately).
    @discardableResult
    public mutating func applyMealContextChange(
        to newContext: MealContext,
        localHomeMatchLookup: ((String) -> ReferenceFoodItem?)? = nil
    ) -> MealContextChangeResult {
        let previousContext = mealContext
        guard newContext != previousContext else {
            return MealContextChangeResult(
                previousContext: previousContext,
                newContext: newContext,
                kcalDelta: 0,
                fatDeltaG: 0,
                itemsAdjustedCount: 0,
                swappedToHomeRecipeNames: []
            )
        }

        let beforeKcal = totalMacros.kcal
        let beforeFatG = totalMacros.fatG
        mealContext = newContext
        if newContext != .restaurant {
            venueName = nil
        }

        var adjustedCount = 0
        var swappedHomeNames: [String] = []

        for idx in items.indices {
            if newContext == .packaged {
                if items[idx].oilRichness != .normal {
                    items[idx].applyOilRichness(.normal)
                    adjustedCount += 1
                }
                continue
            }

            guard items[idx].isCookedDish else { continue }

            switch newContext {
            case .homeCooked:
                let wasRestaurantLabeled = MealMathCalculator.isRestaurantStyleLabel(items[idx].name)
                    || (items[idx].assumptionNote.map(MealMathCalculator.isRestaurantStyleLabel) ?? false)

                if wasRestaurantLabeled {
                    let cleanedName = MealMathCalculator.strippingRestaurantStyleSuffix(from: items[idx].name)
                    if let homeMatch = localHomeMatchLookup?(cleanedName),
                       MealMathCalculator.isReliableHomeRecipeMatch(dishName: cleanedName, candidate: homeMatch) {
                        items[idx].name = homeMatch.name
                        items[idx].matchedFoodID = homeMatch.id
                        items[idx].per100g = homeMatch.per100g
                        items[idx].availableServings = homeMatch.servings
                        items[idx].hasMicronutrientData = homeMatch.hasMicronutrients
                        items[idx].sourceType = homeMatch.source
                        items[idx].sourceRef = homeMatch.sourceURL ?? homeMatch.id
                        items[idx].reconciliationNote = homeMatch.reconciliationNote
                        items[idx].oilRichness = .normal
                        items[idx].assumptionNote = "Switched to home-cooked recipe (\(homeMatch.name)) after changing context to Home-cooked."
                        items[idx].recalculate()
                        swappedHomeNames.append(homeMatch.name)
                        adjustedCount += 1
                        continue
                    }

                    // No exact local home recipe found: strip the misleading restaurant suffix and step fat down.
                    if cleanedName != items[idx].name {
                        items[idx].name = cleanedName
                    }
                    if items[idx].oilRichness == .rich {
                        items[idx].applyOilRichness(.normal)
                    } else if items[idx].oilRichness == .normal {
                        items[idx].applyOilRichness(.light)
                    } else {
                        items[idx].recalculate()
                    }
                    adjustedCount += 1
                    continue
                }

                if items[idx].oilRichness == .rich {
                    items[idx].applyOilRichness(.normal)
                    adjustedCount += 1
                } else if previousContext == .restaurant,
                          items[idx].oilRichness == .normal,
                          items[idx].per100g.macros.fatG >= AppConfig.NutritionMath.contextAdjustableMinFatPer100g {
                    items[idx].applyOilRichness(.light)
                    adjustedCount += 1
                }

            case .restaurant:
                if items[idx].oilRichness == .light {
                    items[idx].applyOilRichness(.normal)
                    adjustedCount += 1
                } else if items[idx].oilRichness == .normal,
                          !MealMathCalculator.isRestaurantStyleLabel(items[idx].name),
                          items[idx].per100g.macros.fatG >= AppConfig.NutritionMath.contextAdjustableMinFatPer100g {
                    items[idx].applyOilRichness(.rich)
                    adjustedCount += 1
                }

            case .officeCafeteria:
                var changed = false
                if MealMathCalculator.isRestaurantStyleLabel(items[idx].name) {
                    items[idx].name = MealMathCalculator.strippingRestaurantStyleSuffix(from: items[idx].name)
                    changed = true
                }
                if items[idx].oilRichness == .rich {
                    items[idx].applyOilRichness(.normal)
                    changed = true
                }
                if changed {
                    adjustedCount += 1
                }

            case .packaged:
                break
            }
        }

        let kcalDelta = totalMacros.kcal - beforeKcal
        let fatDeltaG = totalMacros.fatG - beforeFatG
        return MealContextChangeResult(
            previousContext: previousContext,
            newContext: newContext,
            kcalDelta: kcalDelta,
            fatDeltaG: fatDeltaG,
            itemsAdjustedCount: adjustedCount,
            swappedToHomeRecipeNames: swappedHomeNames
        )
    }
}

/// Summary returned after switching a draft's `MealContext` so the UI can explain exact calorie/fat adjustments.
public struct MealContextChangeResult: Equatable, Sendable {
    public let previousContext: MealContext
    public let newContext: MealContext
    public let kcalDelta: Double
    public let fatDeltaG: Double
    public let itemsAdjustedCount: Int
    public let swappedToHomeRecipeNames: [String]

    public init(
        previousContext: MealContext,
        newContext: MealContext,
        kcalDelta: Double,
        fatDeltaG: Double,
        itemsAdjustedCount: Int,
        swappedToHomeRecipeNames: [String]
    ) {
        self.previousContext = previousContext
        self.newContext = newContext
        self.kcalDelta = kcalDelta
        self.fatDeltaG = fatDeltaG
        self.itemsAdjustedCount = itemsAdjustedCount
        self.swappedToHomeRecipeNames = swappedToHomeRecipeNames
    }

    public var hasNutritionChange: Bool {
        abs(kcalDelta) >= 1.0 || abs(fatDeltaG) >= 0.1
    }

    public var summaryMessage: String? {
        guard previousContext != newContext else { return nil }
        if hasNutritionChange {
            let roundedKcal = Int(kcalDelta.rounded())
            let kcalSign = roundedKcal > 0 ? "+" : ""
            let fatSign = fatDeltaG > 0 ? "+" : ""
            let fatText = String(format: "%@%.1fg fat", fatSign, fatDeltaG)
            if !swappedToHomeRecipeNames.isEmpty {
                let names = swappedToHomeRecipeNames.joined(separator: ", ")
                return "Updated for \(newContext.displayName): \(kcalSign)\(roundedKcal) kcal, \(fatText) (matched home recipe: \(names))."
            }
            return "Updated cooking oil for \(newContext.displayName): \(kcalSign)\(roundedKcal) kcal, \(fatText)."
        }
        if itemsAdjustedCount > 0 {
            return "Updated items for \(newContext.displayName)."
        }
        return "Context set to \(newContext.displayName) (no cooking-oil adjustment needed for these items)."
    }
}

/// Deterministic nutrition math engine: handles unit-to-gram conversion, oil/richness adjustments,
/// and per-100g Atwater sanity validation so calories and macros are never freehand-estimated by the LLM.
public enum MealMathCalculator {
    private static let restaurantStyleMarkers: [String] = [
        "restaurant style",
        "restaurant-style",
        "(restaurant)",
        "dhaba style",
        "dhaba-style",
        "takeaway",
        "take-away",
        "takeout",
        "take-out"
    ]

    private static let homeMatchStopWords: Set<String> = [
        "with", "and", "the", "for", "from", "style", "homemade", "home", "cooked",
        "indian", "curry", "dish", "bowl", "plate", "gravy", "fresh", "plain", "spiced"
    ]

    /// Preparation/dish-form qualifiers that fundamentally change calories/fat; reject a candidate
    /// containing one of these unless the user's dish name ALSO asks for it.
    private static let homeMatchDisqualifiers: Set<String> = [
        "kofta", "poori", "puri", "parantha", "paratha", "pulao", "pulav", "biryani",
        "sandwich", "roll", "wrap", "pakora", "pakoda", "bhaji", "fried", "fry",
        "chilli", "chili", "korma", "makhani", "butter", "shahi", "malai", "tikka",
        "samosa", "kachori", "cutlet", "vada", "dosa", "idli", "soup", "salad", "raita"
    ]

    /// Returns true if a dish name or assumption note explicitly indicates a restaurant/dhaba/takeaway recipe.
    public static func isRestaurantStyleLabel(_ text: String) -> Bool {
        let lower = text.lowercased()
        return restaurantStyleMarkers.contains(where: { lower.contains($0) })
    }

    /// Removes misleading restaurant/dhaba/takeaway suffixes (e.g., `"Palak paneer (restaurant style)"` -> `"Palak paneer"`).
    public static func strippingRestaurantStyleSuffix(from name: String) -> String {
        let patterns = [
            #"\(\s*(?:restaurant|dhaba|take[-\s]?away|take[-\s]?out)(?:[-\s]+style)?\s*\)"#,
            #"\b(?:restaurant|dhaba)[-\s]+style\b"#,
            #"\b(?:take[-\s]?away|take[-\s]?out)\b"#
        ]
        var cleaned = name
        for pattern in patterns {
            if let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) {
                let range = NSRange(cleaned.startIndex..<cleaned.endIndex, in: cleaned)
                cleaned = regex.stringByReplacingMatches(in: cleaned, range: range, withTemplate: "")
            }
        }
        cleaned = cleaned
            .replacingOccurrences(of: #"\s{2,}"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "-,:")))
        return cleaned.isEmpty ? name : cleaned
    }

    /// Verifies that a local DB record (Indian INDB or Personal Staple) is a trustworthy home-cooked match
    /// for a cleaned dish name (e.g. `"Palak paneer"` matches `"Spinach paneer (Palak paneer)"`, while
    /// rejecting `"Spinach paneer kofta curry"`).
    public static func isReliableHomeRecipeMatch(dishName: String, candidate: ReferenceFoodItem) -> Bool {
        guard candidate.source == .indb || candidate.source == .personalStaple else { return false }
        guard !isRestaurantStyleLabel(candidate.name) else { return false }

        let dishTokens = significantTokens(from: dishName)
        guard !dishTokens.isEmpty else { return false }

        let candidateHaystack = "\(candidate.name) \(candidate.aliases)".lowercased()
        let candidateTokens = Set(alphanumericWords(from: candidateHaystack))

        // Every significant token in the dish name must be present in the candidate's name or aliases
        guard dishTokens.allSatisfy({ token in
            candidateTokens.contains(token) || candidateHaystack.contains(token)
        }) else {
            return false
        }

        // Reject fried / kofta / poori / butter / malai variants unless the dish name itself contains them
        let dishWordSet = Set(alphanumericWords(from: dishName.lowercased()))
        for qualifier in homeMatchDisqualifiers {
            if candidateTokens.contains(qualifier) && !dishWordSet.contains(qualifier) {
                return false
            }
        }

        return true
    }

    private static func significantTokens(from text: String) -> [String] {
        alphanumericWords(from: text.lowercased()).filter { $0.count >= 3 && !homeMatchStopWords.contains($0) }
    }

    private static func alphanumericWords(from text: String) -> [String] {
        let cleaned = text.unicodeScalars.map { CharacterSet.alphanumerics.contains($0) ? Character($0) : " " }
        return String(cleaned)
            .split(whereSeparator: { $0.isWhitespace })
            .map(String.init)
    }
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

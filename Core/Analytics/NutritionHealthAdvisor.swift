import Foundation

// MARK: - Macro Weight-Loss Assessment

public enum MacroKind: String, CaseIterable, Identifiable, Sendable {
    case protein
    case carbs
    case fat
    case fiber
    case sugar
    case saturatedFat

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .protein: return "Protein"
        case .carbs: return "Carbs"
        case .fat: return "Fat"
        case .fiber: return "Fiber"
        case .sugar: return "Sugar"
        case .saturatedFat: return "Sat. Fat"
        }
    }
}

public enum MacroHealthStatus: String, Equatable, Sendable {
    case optimal
    case neutral
    case watch
    case low
    case high

    public var isWarning: Bool {
        self == .low || self == .high || self == .watch
    }

    public var shortBadge: String? {
        switch self {
        case .high: return "High"
        case .watch: return "Watch"
        case .low: return "Low"
        case .optimal: return "Hit"
        case .neutral: return nil
        }
    }
}

public enum SugarSourceCategory: String, Equatable, Sendable {
    case freeSugar = "free_sugar"
    case wholeFood = "whole_food"

    public var shortBadge: String {
        switch self {
        case .freeSugar: return "Free / Added"
        case .wholeFood: return "Whole food"
        }
    }

    public var compactTag: String {
        switch self {
        case .freeSugar: return "Free"
        case .wholeFood: return "Whole"
        }
    }
}

public struct SugarSourceBreakdown: Equatable, Sendable {
    public let totalSugarG: Double
    public let freeSugarG: Double
    public let wholeFoodSugarG: Double
    public let topFreeSources: [MacroItemContributor]
    public let topWholeFoodSources: [MacroItemContributor]

    public init(
        totalSugarG: Double,
        freeSugarG: Double,
        wholeFoodSugarG: Double,
        topFreeSources: [MacroItemContributor],
        topWholeFoodSources: [MacroItemContributor]
    ) {
        self.totalSugarG = totalSugarG
        self.freeSugarG = freeSugarG
        self.wholeFoodSugarG = wholeFoodSugarG
        self.topFreeSources = topFreeSources
        self.topWholeFoodSources = topWholeFoodSources
    }

    public static let zero = SugarSourceBreakdown(
        totalSugarG: 0,
        freeSugarG: 0,
        wholeFoodSugarG: 0,
        topFreeSources: [],
        topWholeFoodSources: []
    )

    public var hasWholeFoodSugar: Bool { wholeFoodSugarG >= 1.0 }
    public var hasFreeSugar: Bool { freeSugarG >= 1.0 }
}

public struct MacroAssessmentItem: Identifiable, Equatable, Sendable {
    public var id: String { kind.rawValue }
    public let kind: MacroKind
    public let grams: Double
    public let targetGrams: Double
    public let isUpperLimit: Bool
    public let status: MacroHealthStatus
    public let headline: String
    public let guidance: String
    public let customLimitLabel: String?

    public init(
        kind: MacroKind,
        grams: Double,
        targetGrams: Double,
        isUpperLimit: Bool,
        status: MacroHealthStatus,
        headline: String,
        guidance: String,
        customLimitLabel: String? = nil
    ) {
        self.kind = kind
        self.grams = grams
        self.targetGrams = targetGrams
        self.isUpperLimit = isUpperLimit
        self.status = status
        self.headline = headline
        self.guidance = guidance
        self.customLimitLabel = customLimitLabel
    }

    public var shortLimitLabel: String {
        if let customLimitLabel {
            return customLimitLabel
        }
        let rounded = Int(targetGrams.rounded())
        return isUpperLimit ? "≤\(rounded)g" : "\(rounded)g"
    }
}

public struct MacroAssessmentReport: Equatable, Sendable {
    public let calorieBudgetKcal: Double
    public let itemsByKind: [MacroKind: MacroAssessmentItem]
    public let warnings: [MacroAssessmentItem]
    public let sugarBreakdown: SugarSourceBreakdown

    public init(
        calorieBudgetKcal: Double,
        itemsByKind: [MacroKind: MacroAssessmentItem],
        warnings: [MacroAssessmentItem],
        sugarBreakdown: SugarSourceBreakdown = .zero
    ) {
        self.calorieBudgetKcal = calorieBudgetKcal
        self.itemsByKind = itemsByKind
        self.warnings = warnings
        self.sugarBreakdown = sugarBreakdown
    }

    public func item(for kind: MacroKind) -> MacroAssessmentItem? {
        itemsByKind[kind]
    }
}

// MARK: - Micronutrient Health Advisories

public enum MicronutrientIssueKind: String, Equatable, Sendable {
    case underbudget
    case overbudget

    public var badgeLabel: String {
        switch self {
        case .underbudget: return "Low"
        case .overbudget: return "Over"
        }
    }
}

public struct MicronutrientAdvisory: Identifiable, Equatable, Sendable {
    public let id: String
    public let nutrientName: String
    public let unit: String
    public let currentValue: Double
    public let referenceValue: Double
    public let issue: MicronutrientIssueKind
    public let headline: String
    public let whyItMatters: String
    public let actionRecommendation: String
}

// MARK: - Deterministic Health Advisor

/// Evidence-based, 100% on-device nutrition advisor evaluating daily macros against weight-loss
/// thresholds (applying the WHO 10% cap to free/added sugars rather than whole fruit/plain dairy)
/// and flagging both underbudget and overbudget micronutrients with diet-safe guidance.
public enum NutritionHealthAdvisor {

    public static func evaluateMacros(
        macros: MacroNutrients,
        calorieBudgetKcal: Double,
        profile: UserProfile,
        meals: [MealLog] = []
    ) -> MacroAssessmentReport {
        let budget = max(1200.0, calorieBudgetKcal)
        let proteinTarget = max(40.0, profile.dailyProteinTargetG)
        let fatCapG = (budget * AppConfig.MacroThresholds.fatMaxFractionOfKcal) / 9.0
        let satFatCapG = (budget * AppConfig.MacroThresholds.saturatedFatMaxFractionOfKcal) / 9.0
        let carbsCapG = (budget * AppConfig.MacroThresholds.carbsMaxFractionOfKcal) / 4.0
        let rawSugarCap = (budget * AppConfig.MacroThresholds.sugarMaxFractionOfKcal) / 4.0
        let sugarCapG = min(
            AppConfig.MacroThresholds.sugarAbsoluteMaxG,
            max(AppConfig.MacroThresholds.sugarFloorMaxG, rawSugarCap)
        )
        let sexFiberFloor: Double = (profile.sexForBMR == .male) ? 30.0 : 25.0
        let fiberTargetG = max(sexFiberFloor, (budget / 1000.0) * AppConfig.MacroThresholds.fiberGramsPer1000Kcal)

        let budgetFractionEaten = macros.kcal / budget
        let sugarBreakdown = meals.isEmpty ? SugarSourceBreakdown.zero : analyzeSugarSources(meals: meals)

        // 1. Protein
        let proteinStatus: MacroHealthStatus
        let proteinHeadline: String
        let proteinGuidance: String
        if macros.proteinG >= proteinTarget {
            proteinStatus = .optimal
            proteinHeadline = "Protein target hit (\(Int(macros.proteinG.rounded())) / \(Int(proteinTarget.rounded()))g)"
            proteinGuidance = "Great satiety and lean-mass protection while in a calorie deficit."
        } else if budgetFractionEaten >= AppConfig.MacroThresholds.proteinLowCheckMinBudgetFraction
                    && macros.proteinG < proteinTarget * AppConfig.MacroThresholds.proteinLowAlertRatio {
            proteinStatus = .low
            let needed = Int((proteinTarget - macros.proteinG).rounded())
            proteinHeadline = "Protein lagging (\(Int(macros.proteinG.rounded())) / \(Int(proteinTarget.rounded()))g)"
            proteinGuidance = "Still \(needed)g short — prioritize paneer/tofu, pea protein chunks, skyr/greek yogurt, or dal next."
        } else {
            proteinStatus = .neutral
            proteinHeadline = "Protein \(Int(macros.proteinG.rounded())) / \(Int(proteinTarget.rounded()))g"
            proteinGuidance = "Aim for ~25–35g protein per meal to stay full in a deficit."
        }

        // 2. Sugar (WHO 10% cap applied to Free / Added Sugars & Juices when meal sources are known)
        let sugarStatus: MacroHealthStatus
        let sugarHeadline: String
        let sugarGuidance: String
        let sugarCustomLimitLabel: String?
        let roundedSugarCap = Int(sugarCapG.rounded())
        let roundedTotalSugar = Int(macros.sugarG.rounded())

        if !meals.isEmpty && macros.sugarG >= 0.5 {
            let freeG = sugarBreakdown.freeSugarG
            let wholeG = sugarBreakdown.wholeFoodSugarG
            let roundedFree = Int(freeG.rounded())
            let roundedWhole = Int(wholeG.rounded())
            let topFreeText = formatTopSources(sugarBreakdown.topFreeSources, limit: 2)
            let topWholeText = formatTopSources(sugarBreakdown.topWholeFoodSources, limit: 2)

            sugarCustomLimitLabel = sugarBreakdown.hasWholeFoodSugar
                ? "\(roundedFree)g free/≤\(roundedSugarCap)g"
                : nil

            if freeG > sugarCapG {
                sugarStatus = .high
                sugarHeadline = "Free sugar high (\(roundedFree)g free vs ≤\(roundedSugarCap)g limit)"
                if let topFreeText {
                    let wholeClause = sugarBreakdown.hasWholeFoodSugar
                        ? " (plus ~\(roundedWhole)g from whole fruit/dairy)"
                        : ""
                    sugarGuidance = "Led by \(topFreeText)\(wholeClause). Excess free sugar spikes blood glucose without keeping you full — skip sweet drinks, juices, and desserts for the rest of today."
                } else {
                    sugarGuidance = "Excess free sugar spikes blood glucose and triggers cravings without keeping you full. Skip sweet drinks, juices, and desserts for the rest of today."
                }
            } else if macros.sugarG > sugarCapG && freeG >= sugarCapG * AppConfig.MacroThresholds.freeSugarWatchFractionOfCap {
                sugarStatus = .watch
                sugarHeadline = "Sugar \(roundedTotalSugar)g total (\(roundedFree)g free vs ≤\(roundedSugarCap)g cap)"
                if let topFreeText, let topWholeText {
                    sugarGuidance = "Free sugar is mostly from \(topFreeText); the remaining ~\(roundedWhole)g came from whole foods (\(topWholeText)). Keep remaining drinks and snacks unsweetened."
                } else if let topFreeText {
                    sugarGuidance = "Free sugar is mostly from \(topFreeText) — you're close to your ≤\(roundedSugarCap)g free-sugar cap, so skip sweet drinks or desserts next."
                } else {
                    sugarGuidance = "Free sugar is approaching your ≤\(roundedSugarCap)g cap; keep remaining drinks and snacks unsweetened."
                }
            } else if macros.sugarG > sugarCapG {
                // High total sugar driven primarily by intact whole fruit / plain dairy -> stay calm, no red alarm
                sugarStatus = .neutral
                sugarHeadline = "Sugar \(roundedTotalSugar)g total (\(roundedFree)g free vs ≤\(roundedSugarCap)g cap)"
                if let topWholeText {
                    sugarGuidance = "Mostly intrinsic sugar from whole foods (\(topWholeText)) — free/added sugar (\(roundedFree)g) is comfortably within your ≤\(roundedSugarCap)g limit."
                } else {
                    sugarGuidance = "Mostly intrinsic sugar from whole foods — free/added sugar is comfortably within your ≤\(roundedSugarCap)g limit."
                }
            } else {
                sugarStatus = .neutral
                sugarHeadline = sugarBreakdown.hasWholeFoodSugar
                    ? "Sugar \(roundedTotalSugar)g (\(roundedFree)g free / ≤\(roundedSugarCap)g cap)"
                    : "Sugar \(roundedTotalSugar)g (limit ≤\(roundedSugarCap)g)"
                sugarGuidance = "Keeping free/added sugar under \(roundedSugarCap)g helps curb cravings and supports fat loss."
            }
        } else {
            sugarCustomLimitLabel = nil
            if macros.sugarG > sugarCapG {
                sugarStatus = .high
                sugarHeadline = "Sugar high (\(roundedTotalSugar)g vs ≤\(roundedSugarCap)g limit)"
                sugarGuidance = "Excess sugar spikes blood glucose and triggers cravings without keeping you full. Skip sweet drinks, juices, desserts, and glazed sauces for the rest of today."
            } else {
                sugarStatus = .neutral
                sugarHeadline = "Sugar \(roundedTotalSugar)g (limit ≤\(roundedSugarCap)g)"
                sugarGuidance = "Keeping free/added sugar under \(roundedSugarCap)g helps curb cravings and supports fat loss."
            }
        }

        // 3. Fat (source-aware when meals are present)
        let fatStatus: MacroHealthStatus
        let fatHeadline: String
        let fatGuidance: String
        if macros.fatG > fatCapG {
            fatStatus = .high
            fatHeadline = "Fat high (\(Int(macros.fatG.rounded()))g vs ≤\(Int(fatCapG.rounded()))g target)"
            if let topFat = formatTopItemContributors(for: .fat, meals: meals, limit: 2) {
                fatGuidance = "Led by \(topFat). At 9 kcal/g, extra oil, ghee, cheese, or creamy curries shrink your deficit quickly — favor lighter tawa-roasted or grilled options next."
            } else {
                fatGuidance = "At 9 kcal/g, extra oil, ghee, cheese, or fried coatings rapidly shrink your calorie deficit. Favor tawa-roasted, grilled, or air-fried options next."
            }
        } else {
            fatStatus = .neutral
            fatHeadline = "Fat \(Int(macros.fatG.rounded()))g (target ≤\(Int(fatCapG.rounded()))g)"
            fatGuidance = "Healthy fats are within your daily fat-loss range."
        }

        // 4. Saturated Fat (source-aware when meals are present)
        let satFatStatus: MacroHealthStatus
        let satFatHeadline: String
        let satFatGuidance: String
        if macros.saturatedFatG > satFatCapG {
            satFatStatus = .high
            satFatHeadline = "Saturated fat high (\(Int(macros.saturatedFatG.rounded()))g vs ≤\(Int(satFatCapG.rounded()))g limit)"
            if let topSat = formatTopItemContributors(for: .saturatedFat, meals: meals, limit: 2) {
                satFatGuidance = "Led by \(topSat). Keep remaining meals lighter on butter, ghee, cream, and full-fat cheese."
            } else {
                satFatGuidance = "High saturated fat (butter, ghee, cream, coconut milk, pastries) raises LDL cholesterol. Keep remaining meals lighter."
            }
        } else {
            satFatStatus = .neutral
            satFatHeadline = "Saturated fat \(Int(macros.saturatedFatG.rounded()))g (limit ≤\(Int(satFatCapG.rounded()))g)"
            satFatGuidance = "Within heart-healthy saturated fat guidelines."
        }

        // 5. Fiber
        let fiberStatus: MacroHealthStatus
        let fiberHeadline: String
        let fiberGuidance: String
        let enoughEatenToJudgeFiber = (budgetFractionEaten >= AppConfig.MacroThresholds.fiberLowCheckMinBudgetFraction)
            || (macros.kcal >= AppConfig.MacroThresholds.fiberLowCheckMinKcal)
        if macros.fiberG >= fiberTargetG {
            fiberStatus = .optimal
            fiberHeadline = "Fiber target hit (\(Int(macros.fiberG.rounded())) / \(Int(fiberTargetG.rounded()))g)"
            fiberGuidance = "Strong fiber intake supports fullness, stable glucose, and gut health."
        } else if enoughEatenToJudgeFiber && macros.fiberG < fiberTargetG * AppConfig.MacroThresholds.fiberLowAlertRatio {
            fiberStatus = .low
            fiberHeadline = "Fiber low (\(Int(macros.fiberG.rounded()))g vs \(Int(fiberTargetG.rounded()))g target)"
            fiberGuidance = "Low fiber weakens fullness during weight loss. Add dal, chana/rajma, leafy veggies, chia/flax seeds, or psyllium husk (isabgol)."
        } else {
            fiberStatus = .neutral
            fiberHeadline = "Fiber \(Int(macros.fiberG.rounded())) / \(Int(fiberTargetG.rounded()))g"
            fiberGuidance = "Build toward \(Int(fiberTargetG.rounded()))g/day using lentils, whole grains, and vegetables."
        }

        // 6. Carbs (source-aware when meals are present)
        let carbsStatus: MacroHealthStatus
        let carbsHeadline: String
        let carbsGuidance: String
        if macros.carbsG > carbsCapG {
            carbsStatus = .high
            carbsHeadline = "Carbs high (\(Int(macros.carbsG.rounded()))g vs ≤\(Int(carbsCapG.rounded()))g target)"
            if let topCarbs = formatTopItemContributors(for: .carbs, meals: meals, limit: 2) {
                carbsGuidance = "Led by \(topCarbs). Trim starch portions next and add protein or veggies to stay within budget."
            } else {
                carbsGuidance = "Heavy carbs can crowd out protein and push you over budget. Trim white rice/naan portions and add protein or veggies instead."
            }
        } else {
            carbsStatus = .neutral
            carbsHeadline = "Carbs \(Int(macros.carbsG.rounded()))g (target ≤\(Int(carbsCapG.rounded()))g)"
            carbsGuidance = "Carbohydrates are balanced for your daily calorie budget."
        }

        let items: [MacroAssessmentItem] = [
            MacroAssessmentItem(kind: .protein, grams: macros.proteinG, targetGrams: proteinTarget, isUpperLimit: false, status: proteinStatus, headline: proteinHeadline, guidance: proteinGuidance),
            MacroAssessmentItem(kind: .sugar, grams: macros.sugarG, targetGrams: sugarCapG, isUpperLimit: true, status: sugarStatus, headline: sugarHeadline, guidance: sugarGuidance, customLimitLabel: sugarCustomLimitLabel),
            MacroAssessmentItem(kind: .fat, grams: macros.fatG, targetGrams: fatCapG, isUpperLimit: true, status: fatStatus, headline: fatHeadline, guidance: fatGuidance),
            MacroAssessmentItem(kind: .fiber, grams: macros.fiberG, targetGrams: fiberTargetG, isUpperLimit: false, status: fiberStatus, headline: fiberHeadline, guidance: fiberGuidance),
            MacroAssessmentItem(kind: .carbs, grams: macros.carbsG, targetGrams: carbsCapG, isUpperLimit: true, status: carbsStatus, headline: carbsHeadline, guidance: carbsGuidance),
            MacroAssessmentItem(kind: .saturatedFat, grams: macros.saturatedFatG, targetGrams: satFatCapG, isUpperLimit: true, status: satFatStatus, headline: satFatHeadline, guidance: satFatGuidance)
        ]

        let dict = Dictionary(uniqueKeysWithValues: items.map { ($0.kind, $0) })
        // Priority order for weight-loss warnings: Sugar -> Fat -> Fiber -> Sat Fat -> Carbs -> Protein
        let warnings = items.filter { $0.status.isWarning }
        return MacroAssessmentReport(
            calorieBudgetKcal: budget,
            itemsByKind: dict,
            warnings: warnings,
            sugarBreakdown: sugarBreakdown
        )
    }

    /// Generates actionable, strictly diet-compliant advisories for any underbudget or overbudget micronutrient.
    public static func evaluateMicronutrients(
        rows: [MicronutrientStatusRow],
        dietType: DietaryType,
        countryCode: String = AppConfig.Defaults.country
    ) -> [MicronutrientAdvisory] {
        var advisories: [MicronutrientAdvisory] = []

        for row in rows {
            guard let val = row.dailyAverage else { continue }
            if row.isOverbudget, let limit = row.upperLimit {
                let (why, action) = overbudgetAdvice(forID: row.id, dietType: dietType)
                advisories.append(
                    MicronutrientAdvisory(
                        id: "\(row.id)_over",
                        nutrientName: row.name.replacingOccurrences(of: " (limit)", with: ""),
                        unit: row.unit,
                        currentValue: val,
                        referenceValue: limit,
                        issue: .overbudget,
                        headline: "\(row.name.replacingOccurrences(of: " (limit)", with: "")) over limit (\(formatAmount(val)) / \(formatAmount(limit)) \(row.unit))",
                        whyItMatters: why,
                        actionRecommendation: action
                    )
                )
            } else if row.isUnderbudget {
                let (why, action) = underbudgetAdvice(forID: row.id, dietType: dietType, countryCode: countryCode)
                advisories.append(
                    MicronutrientAdvisory(
                        id: "\(row.id)_low",
                        nutrientName: row.name,
                        unit: row.unit,
                        currentValue: val,
                        referenceValue: row.target,
                        issue: .underbudget,
                        headline: "\(row.name) low (\(formatAmount(val)) / \(formatAmount(row.target)) \(row.unit))",
                        whyItMatters: why,
                        actionRecommendation: action
                    )
                )
            }
        }

        // Surface overbudget issues first (immediate action today), then lowest % of RDA first
        return advisories.sorted { lhs, rhs in
            if lhs.issue != rhs.issue {
                return lhs.issue == .overbudget
            }
            let lRatio = lhs.referenceValue > 0 ? (lhs.currentValue / lhs.referenceValue) : 1.0
            let rRatio = rhs.referenceValue > 0 ? (rhs.currentValue / rhs.referenceValue) : 1.0
            return lhs.issue == .overbudget ? (lRatio > rRatio) : (lRatio < rRatio)
        }
    }

    /// Returns concise single-row guidance for an individual micronutrient row (for Today scorecard).
    public static func advisory(
        for row: MicronutrientStatusRow,
        dietType: DietaryType,
        countryCode: String = AppConfig.Defaults.country
    ) -> MicronutrientAdvisory? {
        evaluateMicronutrients(rows: [row], dietType: dietType, countryCode: countryCode).first
    }

    // MARK: - Diet-Safe Clinical Guidance Tables

    private static func underbudgetAdvice(
        forID id: String,
        dietType: DietaryType,
        countryCode: String
    ) -> (why: String, action: String) {
        let allowsDairy = (dietType != .vegan)
        let allowsEggs = (dietType == .ovoLactoVegetarian || dietType == .omnivore)
        let isEurope = ["CH", "DE", "AT", "FR", "GB", "NL"].contains(countryCode.uppercased())

        switch id {
        case "iron":
            return (
                "Plant (non-heme) iron absorbs more slowly; low iron causes fatigue and reduced workout stamina.",
                "Eat palak/spinach, masoor/toor dal, rajma, chana, tofu, or pumpkin seeds paired with Vitamin C (squeeze fresh lemon on dal/salad). Avoid tea/coffee within 1 hour of iron-rich meals."
            )
        case "calcium":
            let sources = allowsDairy
                ? "curd/dahi, paneer, Swiss milk/skyr/quark, calcium-set tofu, ragi, or sesame seeds (til)"
                : "calcium-set tofu, fortified oat/soy milk, ragi, sesame seeds (til), and broccoli/bok choy"
            return (
                "Essential for bone density, muscle contraction, and metabolic health during weight loss.",
                "Add \(sources)."
            )
        case "zinc":
            let dairyPart = allowsDairy ? ", paneer/cheese," : ""
            return (
                "Supports immunity, hormone balance, and recovery; often lower in plant-heavy diets.",
                "Include pumpkin seeds (1–2 tbsp), chickpeas/chana, lentils, oats\(dairyPart) or cashews."
            )
        case "magnesium":
            return (
                "Supports deep sleep, muscle recovery, and insulin sensitivity.",
                "Add pumpkin seeds, almonds, spinach/palak, black beans/rajma, oats, or 1–2 squares of 85% dark chocolate."
            )
        case "potassium":
            return (
                "Offsets high sodium, reduces water retention on the scale, and supports healthy blood pressure.",
                "Eat banana, spinach/palak, dal/lentils, avocado, boiled potato/sweet potato, or unsweetened coconut water."
            )
        case "b12":
            let sources: String
            if allowsDairy && allowsEggs {
                sources = "curd/dahi, milk, Swiss cheese/skyr, eggs, nutritional yeast, or fortified plant milks — and consider a B12 supplement if consistently low"
            } else if allowsDairy {
                sources = "curd/dahi, milk, paneer, cheese, nutritional yeast, or a reliable B12 supplement"
            } else {
                sources = "fortified plant milks, nutritional yeast, and a reliable B12 supplement (essential on a vegan diet)"
            }
            return (
                "Very common gap in vegetarian diets; critical for energy, red blood cells, and nerve function.",
                "Boost with \(sources)."
            )
        case "vitd":
            let sunNote = isEurope
                ? "In Switzerland/Europe, sunlight is insufficient much of the year — a daily Vitamin D3 supplement (1,000–2,000 IU with a meal containing fat) is the most reliable fix."
                : "Get 15–20 min midday sunlight or consider a Vitamin D3 supplement with a meal."
            let foodPart = allowsEggs ? "fortified dairy/plant milk, eggs, and UV-exposed mushrooms. " : "fortified milk/plant milk and UV-exposed mushrooms. "
            return (
                "Key for immunity, mood, calcium absorption, and fat-loss energy.",
                "Include \(foodPart)\(sunNote)"
            )
        case "folate":
            return (
                "Essential for cell renewal and red blood cell production.",
                "Add palak/spinach, methi, masoor/moong dal, chickpeas, edamame, or broccoli."
            )
        case "vitc":
            return (
                "Boosts immunity and increases plant iron absorption by 2–3×.",
                "Squeeze fresh lemon/lime over dal or salads, or add bell peppers, kiwi, orange, berries, or amla."
            )
        case "vita":
            return (
                "Supports vision, skin repair, and immune defenses.",
                "Add carrots, sweet potato, spinach/palak, pumpkin, or bell peppers (pair with a little healthy fat for absorption)."
            )
        default:
            return (
                "Below daily recommended target.",
                "Add whole vegetables, legumes, nuts/seeds, or fortified foods to close the gap."
            )
        }
    }

    private static func overbudgetAdvice(
        forID id: String,
        dietType: DietaryType
    ) -> (why: String, action: String) {
        switch id {
        case "sodium":
            return (
                "High sodium causes water retention (making scale weight look artificially higher tomorrow) and raises blood pressure.",
                "Drink an extra 500–750 ml water, eat potassium-rich foods (banana, dal, spinach, cucumber), and avoid pickles (achaar), papad, soy/teriyaki sauce, restaurant gravies, and packaged snacks for the rest of today."
            )
        case "iron":
            return (
                "Exceeding 45 mg/day (mostly from supplements or heavy fortification) can cause stomach upset and iron overload over time.",
                "Skip iron supplements today and avoid stacking heavily fortified shakes/bars."
            )
        case "calcium":
            return (
                "Very high calcium (>2,500 mg/day) can interfere with iron and zinc absorption and increase kidney stone risk.",
                "Pause calcium supplements today and stay well hydrated."
            )
        case "zinc":
            return (
                "Chronic high zinc (>40 mg/day) can impair copper absorption and cause nausea.",
                "Avoid zinc lozenges or multivitamins with extra zinc for the rest of today."
            )
        case "vita":
            return (
                "Preformed Vitamin A above 3,000 µg/day accumulates in the liver (beta-carotene from carrots/spinach is safe, but supplements/retinol add up).",
                "Avoid Vitamin A / cod-liver / high-dose multivitamin supplements today; plant beta-carotene from veggies is fine."
            )
        case "vitd":
            return (
                "Vitamin D above 100 µg (4,000 IU)/day can build up over time.",
                "Skip additional Vitamin D supplements today."
            )
        case "folate":
            return (
                "Synthetic folic acid above 1,000 µg/day can mask Vitamin B12 deficiency (especially relevant for vegetarian diets).",
                "Avoid stacking folic-acid supplements or fortified energy drinks today; natural food folate from dal/greens is safe."
            )
        case "vitc":
            return (
                "Vitamin C above 2,000 mg/day can cause digestive discomfort.",
                "Skip Vitamin C effervescent tablets/powders today and stick to regular whole fruits and veggies."
            )
        default:
            return (
                "Above daily recommended upper limit.",
                "Avoid additional supplements or heavily fortified foods containing this nutrient today."
            )
        }
    }

    private static func formatAmount(_ value: Double) -> String {
        if value >= 100 {
            return "\(Int(value.rounded()))"
        }
        return String(format: "%.1f", value)
    }

    // MARK: - Free / Added Sugar vs. Whole-Food Intrinsic Sugar Classification (WHO-Aligned)

    private static let freeSugarRegex = try! NSRegularExpression(
        pattern: #"\b(juice|saft|nektar|nectar|smoothie|multivitamin|soda|cola|limo|limonade|lemonade|iced tea|ice tea|eistee|charitea|fanta|sprite|energy drink|soft drink|fruit squash|lemon squash|orange squash|sharbat|sherbet|lassi|milkshake|shake|frappe|chai latte|matcha latte|hot chocolate|cocoa drink|ovaltine|ovomaltine|sugar|zucker|honey|honig|jaggery|gur|syrup|sirup|agave|molasses|caramel|jam|marmalade|konfitüre|jelly|compote|cake|kuchen|torte|pastry|croissant|gipfeli|muffin|cupcake|brownie|cookie|biscuit|keks|donut|doughnut|waffle|pancake|crepe|crêpe|chocolate|schokolade|candy|sweet|sweets|dessert|ice cream|gelato|glace|sorbet|pudding|custard|tiramisu|cheesecake|halwa|kheer|payasam|gulab jamun|jalebi|ladoo|laddu|barfi|burfi|rasgulla|rasmalai|mithai|peda|mysore pak|soan papdi|granola|muesli bar|protein bar|oat bar|cereal|cornflakes|nutella|spread|frosting|glaze|glazed|sweetened|flavored|flavoured|candied|dried fruit|raisin|raisins|sultana|dates|prunes|dried mango|ketchup|bbq|teriyaki|sweet chili|sweet chilli|sweet & sour|fruchtjoghurt)\b"#,
        options: [.caseInsensitive]
    )

    private static let wholeFruitVegGrainRegex = try! NSRegularExpression(
        pattern: #"\b(apple|apfel|banana|banane|orange|mandarin|clementine|tangerine|pear|birne|grape|grapes|trauben|berry|berries|strawberry|strawberries|erdbeere|blueberry|blueberries|heidelbeere|raspberry|raspberries|himbeere|blackberry|mango|papaya|guava|amrood|pomegranate|anar|watermelon|melon|cantaloupe|kiwi|pineapple|ananas|peach|pfirsich|nectarine|plum|pflaume|apricot|aprikose|cherry|cherries|kirsche|fig|feige|lychee|chikoo|sapota|custard apple|sitaphal|grapefruit|pomelo|passion fruit|dragon fruit|fruit bowl|fruit salad|fresh fruit|tomato|carrot|onion|beet|beetroot|sweet potato|potato|pea|peas|corn|bell pepper|capsicum|broccoli|cauliflower|spinach|palak|cabbage|cucumber|zucchini|eggplant|brinjal|okra|bhindi|pumpkin|butternut|dal|daal|lentil|chickpea|chana|chole|rajma|beans|moong|masoor|toor|urad|sambar|rasam|sabzi|subzi|bharta|roti|chapati|phulka|oats|oatmeal|porridge|quinoa|salad|sprouts)\b"#,
        options: [.caseInsensitive]
    )

    private static let plainDairyRegex = try! NSRegularExpression(
        pattern: #"\b(milk|vollmilch|milch|curd|dahi|yogurt|yoghurt|joghurt|greek yogurt|skyr|quark|buttermilk|chaas|kefir|paneer|cottage cheese|ricotta|mozzarella|cheese|käse)\b"#,
        options: [.caseInsensitive]
    )

    private static let flavoredDairyModifierRegex = try! NSRegularExpression(
        pattern: #"\b(fruit|frucht|berry|strawberry|blueberry|raspberry|mango|peach|apricot|vanilla|vanille|chocolate|choco|mocha|coffee|caramel|honey|maple|stracciatella|coconut|sweet|sugar|flavored|flavoured|blended)\b"#,
        options: [.caseInsensitive]
    )

    private static let unsweetenedRegex = try! NSRegularExpression(
        pattern: #"\b(unsweetened|no added sugar|zero sugar|sugar[- ]?free|ohne zuckerzusatz|ungesüsst)\b"#,
        options: [.caseInsensitive]
    )

    /// Classifies an item's sugar into WHO-aligned Free/Added Sugar (juices, smoothies, sodas,
    /// sweets, desserts, honey/syrups, flavored dairy, packaged snacks) vs. Intrinsic Whole-Food Sugar
    /// (intact whole fruits, vegetables, legumes, and plain unsweetened dairy).
    public static func classifySugarSource(
        itemName: String,
        sourceType: NutritionSourceType,
        mealContext: MealContext,
        sugarPer100g: Double = 0
    ) -> SugarSourceCategory {
        let trimmed = itemName.trimmingCharacters(in: .whitespacesAndNewlines)
        let range = NSRange(trimmed.startIndex..<trimmed.endIndex, in: trimmed)

        // 1. Free-sugar keywords checked first so "apple juice", "banana cake", "mango lassi" count as free sugar.
        if freeSugarRegex.firstMatch(in: trimmed, options: [], range: range) != nil {
            // Preserve plain unsweetened dairy/plant milks explicitly marked "unsweetened" unless it's a juice/soda
            let isExplicitlyUnsweetened = unsweetenedRegex.firstMatch(in: trimmed, options: [], range: range) != nil
            let isPlainDairy = plainDairyRegex.firstMatch(in: trimmed, options: [], range: range) != nil
            if isExplicitlyUnsweetened && isPlainDairy {
                return .wholeFood
            }
            return .freeSugar
        }

        // 2. Plain unsweetened dairy (milk, curd/dahi, plain yogurt, skyr, paneer) vs. fruit/flavored dairy.
        if plainDairyRegex.firstMatch(in: trimmed, options: [], range: range) != nil {
            if flavoredDairyModifierRegex.firstMatch(in: trimmed, options: [], range: range) != nil {
                return .freeSugar
            }
            return .wholeFood
        }

        // 3. Intact whole fruits, vegetables, legumes, and home staples.
        if wholeFruitVegGrainRegex.firstMatch(in: trimmed, options: [], range: range) != nil {
            return .wholeFood
        }

        // 4. Conservative fallback for packaged retail items (EU labels only list total sugar)
        //    and high-sugar restaurant dishes (glazed sauces / sweetened curries).
        if sourceType == .openFoodFacts || mealContext == .packaged {
            return .freeSugar
        }
        if mealContext == .restaurant && sugarPer100g >= 8.0 {
            return .freeSugar
        }
        return .wholeFood
    }

    /// Aggregates today's meals into estimated Free / Added sugar vs. Whole-Food intrinsic sugar
    /// along with ranked top items in each bucket.
    public static func analyzeSugarSources(meals: [MealLog]) -> SugarSourceBreakdown {
        var totalG = 0.0
        var freeG = 0.0
        var wholeG = 0.0
        var freeByName: [String: Double] = [:]
        var wholeByName: [String: Double] = [:]

        for meal in meals {
            for item in meal.items {
                let sugarG = item.computedNutrition.macros.sugarG
                guard sugarG >= 0.1 else { continue }
                totalG += sugarG
                let cat = classifySugarSource(
                    itemName: item.name,
                    sourceType: item.sourceType,
                    mealContext: meal.mealContext,
                    sugarPer100g: item.per100g.macros.sugarG
                )
                switch cat {
                case .freeSugar:
                    freeG += sugarG
                    freeByName[item.name, default: 0] += sugarG
                case .wholeFood:
                    wholeG += sugarG
                    wholeByName[item.name, default: 0] += sugarG
                }
            }
        }

        let topFree = freeByName
            .map { MacroItemContributor(id: "free_\($0.key)", itemName: $0.key, grams: $0.value, sugarCategory: .freeSugar) }
            .sorted { $0.grams > $1.grams }
        let topWhole = wholeByName
            .map { MacroItemContributor(id: "whole_\($0.key)", itemName: $0.key, grams: $0.value, sugarCategory: .wholeFood) }
            .sorted { $0.grams > $1.grams }

        return SugarSourceBreakdown(
            totalSugarG: totalG,
            freeSugarG: freeG,
            wholeFoodSugarG: wholeG,
            topFreeSources: topFree,
            topWholeFoodSources: topWhole
        )
    }

    private static func formatTopSources(_ items: [MacroItemContributor], limit: Int) -> String? {
        let top = items.filter { $0.grams >= 1.0 }.prefix(limit)
        guard !top.isEmpty else { return nil }
        return top.map { "\($0.itemName) (\(Int($0.grams.rounded()))g)" }.joined(separator: " & ")
    }

    private static func formatTopItemContributors(for kind: MacroKind, meals: [MealLog], limit: Int) -> String? {
        guard !meals.isEmpty else { return nil }
        var totalsByName: [String: Double] = [:]
        for meal in meals {
            for item in meal.items {
                let g = macroValue(of: kind, in: item.computedNutrition.macros)
                if g >= 1.0 {
                    totalsByName[item.name, default: 0] += g
                }
            }
        }
        let sorted = totalsByName
            .map { MacroItemContributor(id: $0.key, itemName: $0.key, grams: $0.value) }
            .sorted { $0.grams > $1.grams }
        return formatTopSources(sorted, limit: limit)
    }

    // MARK: - Macro Source Attribution (Meal & Item Breakdown)

    public static func macroValue(of kind: MacroKind, in macros: MacroNutrients) -> Double {
        switch kind {
        case .protein: return macros.proteinG
        case .carbs: return macros.carbsG
        case .fat: return macros.fatG
        case .fiber: return macros.fiberG
        case .sugar: return macros.sugarG
        case .saturatedFat: return macros.saturatedFatG
        }
    }

    /// Picks the most informative default macro tab to expand first (highest-priority warning, else Protein).
    public static func defaultSelectedMacroKind(from report: MacroAssessmentReport) -> MacroKind {
        let priority: [MacroKind] = [.sugar, .fat, .fiber, .carbs, .protein]
        for kind in priority {
            if report.item(for: kind)?.status.isWarning == true {
                return kind
            }
        }
        return .protein
    }

    /// Computes ranked meal contributors (and per-item breakdown inside each meal) for any selected macro.
    public static func macroContributors(
        for kind: MacroKind,
        meals: [MealLog]
    ) -> [MacroMealContributor] {
        let total = meals.reduce(0.0) { $0 + macroValue(of: kind, in: $1.totalMacros) }
        guard total > 0.05 else { return [] }

        var rows: [MacroMealContributor] = []
        for meal in meals {
            let mealGrams = macroValue(of: kind, in: meal.totalMacros)
            guard mealGrams >= 0.1 else { continue }

            let itemBreakdown: [MacroItemContributor] = meal.items.compactMap { item in
                let g = macroValue(of: kind, in: item.computedNutrition.macros)
                guard g >= 0.1 else { return nil }
                let sugarCategory: SugarSourceCategory? = (kind == .sugar)
                    ? classifySugarSource(
                        itemName: item.name,
                        sourceType: item.sourceType,
                        mealContext: meal.mealContext,
                        sugarPer100g: item.per100g.macros.sugarG
                    )
                    : nil
                return MacroItemContributor(
                    id: item.id,
                    itemName: item.name,
                    grams: g,
                    sugarCategory: sugarCategory
                )
            }.sorted { $0.grams > $1.grams }

            let title: String
            if !meal.items.isEmpty {
                title = meal.items.map(\.name).joined(separator: ", ")
            } else if let text = meal.inputText?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty {
                title = text
            } else {
                title = "Logged Meal"
            }

            rows.append(
                MacroMealContributor(
                    id: meal.id,
                    meal: meal,
                    mealTitle: title,
                    loggedAt: meal.loggedAt,
                    mealContext: meal.mealContext,
                    grams: mealGrams,
                    sharePercent: min(100.0, max(0.0, (mealGrams / total) * 100.0)),
                    itemBreakdown: itemBreakdown
                )
            )
        }

        return rows.sorted { lhs, rhs in
            if abs(lhs.grams - rhs.grams) > 0.05 {
                return lhs.grams > rhs.grams
            }
            return lhs.loggedAt > rhs.loggedAt
        }
    }
}

public struct MacroItemContributor: Identifiable, Equatable, Sendable {
    public let id: String
    public let itemName: String
    public let grams: Double
    public let sugarCategory: SugarSourceCategory?

    public init(
        id: String,
        itemName: String,
        grams: Double,
        sugarCategory: SugarSourceCategory? = nil
    ) {
        self.id = id
        self.itemName = itemName
        self.grams = grams
        self.sugarCategory = sugarCategory
    }
}

public struct MacroMealContributor: Identifiable, Equatable, Sendable {
    public let id: String
    public let meal: MealLog
    public let mealTitle: String
    public let loggedAt: Date
    public let mealContext: MealContext
    public let grams: Double
    public let sharePercent: Double
    public let itemBreakdown: [MacroItemContributor]

    public init(
        id: String,
        meal: MealLog,
        mealTitle: String,
        loggedAt: Date,
        mealContext: MealContext,
        grams: Double,
        sharePercent: Double,
        itemBreakdown: [MacroItemContributor]
    ) {
        self.id = id
        self.meal = meal
        self.mealTitle = mealTitle
        self.loggedAt = loggedAt
        self.mealContext = mealContext
        self.grams = grams
        self.sharePercent = sharePercent
        self.itemBreakdown = itemBreakdown
    }
}

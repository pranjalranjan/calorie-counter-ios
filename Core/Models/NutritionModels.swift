import Foundation

// MARK: - Nutrients

public struct MacroNutrients: Codable, Equatable, Sendable {
    public var kcal: Double
    public var proteinG: Double
    public var carbsG: Double
    public var fatG: Double
    public var fiberG: Double
    public var sugarG: Double
    public var saturatedFatG: Double

    public init(
        kcal: Double = 0,
        proteinG: Double = 0,
        carbsG: Double = 0,
        fatG: Double = 0,
        fiberG: Double = 0,
        sugarG: Double = 0,
        saturatedFatG: Double = 0
    ) {
        self.kcal = kcal
        self.proteinG = proteinG
        self.carbsG = carbsG
        self.fatG = fatG
        self.fiberG = fiberG
        self.sugarG = sugarG
        self.saturatedFatG = saturatedFatG
    }

    public static let zero = MacroNutrients()

    public func scaled(by factor: Double) -> MacroNutrients {
        MacroNutrients(
            kcal: kcal * factor,
            proteinG: proteinG * factor,
            carbsG: carbsG * factor,
            fatG: fatG * factor,
            fiberG: fiberG * factor,
            sugarG: sugarG * factor,
            saturatedFatG: saturatedFatG * factor
        )
    }

    public static func + (lhs: MacroNutrients, rhs: MacroNutrients) -> MacroNutrients {
        MacroNutrients(
            kcal: lhs.kcal + rhs.kcal,
            proteinG: lhs.proteinG + rhs.proteinG,
            carbsG: lhs.carbsG + rhs.carbsG,
            fatG: lhs.fatG + rhs.fatG,
            fiberG: lhs.fiberG + rhs.fiberG,
            sugarG: lhs.sugarG + rhs.sugarG,
            saturatedFatG: lhs.saturatedFatG + rhs.saturatedFatG
        )
    }
}

public struct MicroNutrients: Codable, Equatable, Sendable {
    public var ironMg: Double?
    public var calciumMg: Double?
    public var zincMg: Double?
    public var magnesiumMg: Double?
    public var potassiumMg: Double?
    public var sodiumMg: Double?
    public var vitaminB12Ug: Double?
    public var vitaminDUg: Double?
    public var folateUg: Double?
    public var vitaminCMg: Double?
    public var vitaminAUg: Double?

    public init(
        ironMg: Double? = nil,
        calciumMg: Double? = nil,
        zincMg: Double? = nil,
        magnesiumMg: Double? = nil,
        potassiumMg: Double? = nil,
        sodiumMg: Double? = nil,
        vitaminB12Ug: Double? = nil,
        vitaminDUg: Double? = nil,
        folateUg: Double? = nil,
        vitaminCMg: Double? = nil,
        vitaminAUg: Double? = nil
    ) {
        self.ironMg = ironMg
        self.calciumMg = calciumMg
        self.zincMg = zincMg
        self.magnesiumMg = magnesiumMg
        self.potassiumMg = potassiumMg
        self.sodiumMg = sodiumMg
        self.vitaminB12Ug = vitaminB12Ug
        self.vitaminDUg = vitaminDUg
        self.folateUg = folateUg
        self.vitaminCMg = vitaminCMg
        self.vitaminAUg = vitaminAUg
    }

    public static let empty = MicroNutrients()

    public var presentFieldCount: Int {
        let fields: [Double?] = [
            ironMg, calciumMg, zincMg, magnesiumMg, potassiumMg, sodiumMg,
            vitaminB12Ug, vitaminDUg, folateUg, vitaminCMg, vitaminAUg
        ]
        return fields.compactMap { $0 }.count
    }

    public var hasSubstantialData: Bool {
        presentFieldCount >= 3
    }

    public func scaled(by factor: Double) -> MicroNutrients {
        MicroNutrients(
            ironMg: ironMg.map { $0 * factor },
            calciumMg: calciumMg.map { $0 * factor },
            zincMg: zincMg.map { $0 * factor },
            magnesiumMg: magnesiumMg.map { $0 * factor },
            potassiumMg: potassiumMg.map { $0 * factor },
            sodiumMg: sodiumMg.map { $0 * factor },
            vitaminB12Ug: vitaminB12Ug.map { $0 * factor },
            vitaminDUg: vitaminDUg.map { $0 * factor },
            folateUg: folateUg.map { $0 * factor },
            vitaminCMg: vitaminCMg.map { $0 * factor },
            vitaminAUg: vitaminAUg.map { $0 * factor }
        )
    }

    public func adding(_ other: MicroNutrients) -> MicroNutrients {
        func sum(_ a: Double?, _ b: Double?) -> Double? {
            switch (a, b) {
            case let (x?, y?): return x + y
            case let (x?, nil): return x
            case let (nil, y?): return y
            case (nil, nil): return nil
            }
        }
        return MicroNutrients(
            ironMg: sum(ironMg, other.ironMg),
            calciumMg: sum(calciumMg, other.calciumMg),
            zincMg: sum(zincMg, other.zincMg),
            magnesiumMg: sum(magnesiumMg, other.magnesiumMg),
            potassiumMg: sum(potassiumMg, other.potassiumMg),
            sodiumMg: sum(sodiumMg, other.sodiumMg),
            vitaminB12Ug: sum(vitaminB12Ug, other.vitaminB12Ug),
            vitaminDUg: sum(vitaminDUg, other.vitaminDUg),
            folateUg: sum(folateUg, other.folateUg),
            vitaminCMg: sum(vitaminCMg, other.vitaminCMg),
            vitaminAUg: sum(vitaminAUg, other.vitaminAUg)
        )
    }
}

public struct NutrientProfile: Codable, Equatable, Sendable {
    public var macros: MacroNutrients
    public var micros: MicroNutrients

    public init(macros: MacroNutrients = .zero, micros: MicroNutrients = .empty) {
        self.macros = macros
        self.micros = micros
    }

    public static let zero = NutrientProfile()

    /// Deterministically scales a per-100g (or per-100ml) nutrient profile to the given gram/ml amount.
    public func scaled(forGrams grams: Double) -> NutrientProfile {
        let factor = max(0, grams) / 100.0
        return NutrientProfile(
            macros: macros.scaled(by: factor),
            micros: micros.scaled(by: factor)
        )
    }
}

public struct ServingSize: Codable, Equatable, Identifiable, Sendable {
    public var id: String { "\(unit)_\(Int(grams.rounded()))_\(label)" }
    public var label: String
    public var unit: String
    public var grams: Double

    public init(label: String, unit: String, grams: Double) {
        self.label = label
        self.unit = unit
        self.grams = grams
    }
}

// MARK: - Enums

public enum DietFlag: String, Codable, CaseIterable, Sendable {
    case vegan
    case vegetarian
    case ovoVegetarian = "ovo_vegetarian"
    case nonVeg = "non_veg"
}

public enum DietaryType: String, Codable, CaseIterable, Identifiable, Sendable {
    case ovoLactoVegetarian = "ovo_lacto_vegetarian"
    case lactoVegetarian = "lacto_vegetarian"
    case vegan = "vegan"
    case omnivore = "omnivore"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .ovoLactoVegetarian: return "Vegetarian (Dairy & Eggs Allowed)"
        case .lactoVegetarian: return "Lacto-Vegetarian (No Eggs)"
        case .vegan: return "Vegan"
        case .omnivore: return "No Restrictions"
        }
    }

    public var summaryDescription: String {
        switch self {
        case .ovoLactoVegetarian:
            return "Allows plant foods, dairy, and eggs (e.g. cakes, croissants). Strictly blocks all meat, poultry, fish, and seafood."
        case .lactoVegetarian:
            return "Allows plant foods and dairy. Strictly blocks eggs, meat, poultry, fish, and seafood."
        case .vegan:
            return "Plant-based only. Blocks dairy, eggs, meat, poultry, fish, and seafood."
        case .omnivore:
            return "All food categories allowed."
        }
    }

    public func allows(_ flag: DietFlag) -> Bool {
        switch self {
        case .ovoLactoVegetarian:
            return flag != .nonVeg
        case .lactoVegetarian:
            return flag == .vegan || flag == .vegetarian
        case .vegan:
            return flag == .vegan
        case .omnivore:
            return true
        }
    }
}

public enum MealContext: String, Codable, CaseIterable, Identifiable, Sendable {
    case homeCooked = "home_cooked"
    case officeCafeteria = "office_cafeteria"
    case restaurant = "restaurant"
    case packaged = "packaged"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .homeCooked: return "Home-cooked"
        case .officeCafeteria: return "Office Cafeteria"
        case .restaurant: return "Restaurant"
        case .packaged: return "Packaged"
        }
    }

    public var systemImage: String {
        switch self {
        case .homeCooked: return "house.fill"
        case .officeCafeteria: return "building.2.fill"
        case .restaurant: return "fork.knife"
        case .packaged: return "shippingbox.fill"
        }
    }
}

public enum NutritionSourceType: String, Codable, Sendable {
    case personalStaple = "staple"
    case openFoodFacts = "off"
    case indb = "indb"
    case swissFSVO = "ch_fsvo"
    case curated = "curated"
    case usda = "usda"
    case webGrounded = "web"
    case aiEstimate = "estimate"

    public var badgeLabel: String {
        switch self {
        case .personalStaple: return "Personal Staple"
        case .openFoodFacts: return "Open Food Facts"
        case .indb: return "Indian INDB"
        case .swissFSVO: return "Swiss FSVO"
        case .curated: return "Verified Staple"
        case .usda: return "USDA FDC"
        case .webGrounded: return "Web Grounded"
        case .aiEstimate: return "AI Estimate"
        }
    }
}

public enum ConfidenceLevel: String, Codable, Sendable {
    case high
    case medium
    case low
}

public enum FoodCategory: String, Codable, CaseIterable, Sendable {
    case indianDish = "indian_dish"
    case indianBread = "indian_bread"
    case swissFood = "swiss_food"
    case plantProtein = "plant_protein"
    case dairy = "dairy"
    case fatsAndOils = "fats_and_oils"
    case packagedFood = "packaged_food"
    case packagedBeverage = "packaged_beverage"
    case usdaGeneric = "usda_generic"
    case webGrounded = "web_grounded"
    case personalStaple = "personal_staple"
    case other = "other"

    public var displayName: String {
        switch self {
        case .indianDish: return "Indian Dish"
        case .indianBread: return "Indian Bread"
        case .swissFood: return "Swiss Food"
        case .plantProtein: return "Plant Protein"
        case .dairy: return "Dairy"
        case .fatsAndOils: return "Fats & Oils"
        case .packagedFood: return "Packaged Food"
        case .packagedBeverage: return "Packaged Beverage"
        case .usdaGeneric: return "USDA Generic"
        case .webGrounded: return "Web Grounded"
        case .personalStaple: return "Personal Staple"
        case .other: return "Food"
        }
    }

    public static func from(raw: String?, fallback: FoodCategory = .other) -> FoodCategory {
        guard let normalized = raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !normalized.isEmpty else {
            return fallback
        }
        if let exact = FoodCategory(rawValue: normalized) { return exact }
        if normalized.contains("indian bread") { return .indianBread }
        if normalized.contains("indian") { return .indianDish }
        if normalized.contains("plant protein") { return .plantProtein }
        if normalized.contains("dairy") || normalized.contains("milk") || normalized.contains("cheese") { return .dairy }
        if normalized.contains("oil") || normalized.contains("fat") { return .fatsAndOils }
        if normalized.contains("beverage") || normalized.contains("drink") || normalized.contains("tea") { return .packagedBeverage }
        if normalized.contains("packaged") { return .packagedFood }
        if normalized.contains("swiss") { return .swissFood }
        if normalized.contains("usda") { return .usdaGeneric }
        if normalized.contains("web") { return .webGrounded }
        if normalized.contains("staple") { return .personalStaple }
        return fallback
    }
}

public enum DietaryClassificationSource: String, Codable, Sendable {
    case deterministic
    case llm
    case userOverride = "user_override"
}

public struct DietaryClassificationRecord: Codable, Equatable, Identifiable, Sendable {
    public var id: String { normalizedName }
    public var normalizedName: String
    public var dietFlag: DietFlag
    public var source: DietaryClassificationSource
    public var reason: String?
    public var updatedAt: Date

    public init(
        normalizedName: String,
        dietFlag: DietFlag,
        source: DietaryClassificationSource,
        reason: String? = nil,
        updatedAt: Date = Date()
    ) {
        self.normalizedName = normalizedName
        self.dietFlag = dietFlag
        self.source = source
        self.reason = reason
        self.updatedAt = updatedAt
    }
}

public enum BiologicalSexForBMR: String, Codable, CaseIterable, Identifiable, Sendable {
    case male
    case female

    public var id: String { rawValue }
    public var displayName: String { rawValue.capitalized }
}

// MARK: - Domain Records

public struct ReferenceFoodItem: Codable, Identifiable, Equatable, Sendable {
    public var id: String
    public var source: NutritionSourceType
    public var name: String
    public var aliases: String
    public var category: FoodCategory
    public var categoryDetail: String?
    public var country: String
    public var dietFlag: DietFlag
    public var per100g: NutrientProfile
    public var servings: [ServingSize]
    public var hasMicronutrients: Bool
    public var sourceURL: String?
    public var confidence: ConfidenceLevel?
    public var reconciliationNote: String?

    public init(
        id: String,
        source: NutritionSourceType,
        name: String,
        aliases: String = "",
        category: FoodCategory = .other,
        categoryDetail: String? = nil,
        country: String = AppConfig.Defaults.country,
        dietFlag: DietFlag = .vegetarian,
        per100g: NutrientProfile,
        servings: [ServingSize] = [ServingSize(label: "100 g", unit: "g", grams: 100)],
        hasMicronutrients: Bool = false,
        sourceURL: String? = nil,
        confidence: ConfidenceLevel? = nil,
        reconciliationNote: String? = nil
    ) {
        self.id = id
        self.source = source
        self.name = name
        self.aliases = aliases
        self.category = category
        self.categoryDetail = categoryDetail
        self.country = country
        self.dietFlag = dietFlag
        self.per100g = per100g
        self.servings = servings
        self.hasMicronutrients = hasMicronutrients
        self.sourceURL = sourceURL
        self.confidence = confidence
        self.reconciliationNote = reconciliationNote
    }

    public var defaultServing: ServingSize {
        servings.first ?? ServingSize(label: "100 g", unit: "g", grams: 100)
    }

    public func nutrition(forGrams grams: Double) -> NutrientProfile {
        per100g.scaled(forGrams: grams)
    }
}

public struct DishwareCalibration: Codable, Equatable, Sendable {
    public var katoriMl: Double
    public var plateDiameterCm: Double
    public var rotiDefaultGrams: Double

    public init(katoriMl: Double = 150, plateDiameterCm: Double = 26, rotiDefaultGrams: Double = 35) {
        self.katoriMl = katoriMl
        self.plateDiameterCm = plateDiameterCm
        self.rotiDefaultGrams = rotiDefaultGrams
    }
}

public struct UserProfile: Codable, Equatable, Sendable {
    public var id: String
    public var dietType: DietaryType
    public var defaultCountry: String
    public var primaryCuisines: [String]
    public var birthYear: Int
    public var heightCm: Double
    public var sexForBMR: BiologicalSexForBMR
    public var currentWeightKg: Double
    public var targetWeightKg: Double
    public var defaultActiveKcal: Double
    public var targetDailyDeficitKcal: Double
    public var dailyProteinTargetG: Double
    public var geminiModel: GeminiModel
    public var thinkingLevel: GeminiThinkingLevel
    public var dishwareCalibration: DishwareCalibration
    public var fastingSettings: FastingSettings

    public init(
        id: String = "default",
        dietType: DietaryType = AppConfig.Defaults.dietType,
        defaultCountry: String = AppConfig.Defaults.country,
        primaryCuisines: [String] = ["Indian home-cooked", "Swiss/European"],
        birthYear: Int = 1995,
        heightCm: Double = 175,
        sexForBMR: BiologicalSexForBMR = .male,
        currentWeightKg: Double = 75,
        targetWeightKg: Double = 70,
        defaultActiveKcal: Double = 350,
        targetDailyDeficitKcal: Double = 400,
        dailyProteinTargetG: Double = 110,
        geminiModel: GeminiModel = AppConfig.Defaults.geminiModel,
        thinkingLevel: GeminiThinkingLevel = AppConfig.Thinking.mealAnalysis,
        dishwareCalibration: DishwareCalibration = DishwareCalibration(),
        fastingSettings: FastingSettings = FastingSettings()
    ) {
        self.id = id
        self.dietType = dietType
        self.defaultCountry = defaultCountry
        self.primaryCuisines = primaryCuisines
        self.birthYear = birthYear
        self.heightCm = heightCm
        self.sexForBMR = sexForBMR
        self.currentWeightKg = currentWeightKg
        self.targetWeightKg = targetWeightKg
        self.defaultActiveKcal = defaultActiveKcal
        self.targetDailyDeficitKcal = targetDailyDeficitKcal
        self.dailyProteinTargetG = dailyProteinTargetG
        self.geminiModel = geminiModel
        self.thinkingLevel = thinkingLevel
        self.dishwareCalibration = dishwareCalibration
        self.fastingSettings = fastingSettings
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(String.self, forKey: .id) ?? "default"
        dietType = try c.decodeIfPresent(DietaryType.self, forKey: .dietType) ?? AppConfig.Defaults.dietType
        defaultCountry = try c.decodeIfPresent(String.self, forKey: .defaultCountry) ?? AppConfig.Defaults.country
        primaryCuisines = try c.decodeIfPresent([String].self, forKey: .primaryCuisines) ?? ["Indian home-cooked", "Swiss/European"]
        birthYear = try c.decodeIfPresent(Int.self, forKey: .birthYear) ?? 1995
        heightCm = try c.decodeIfPresent(Double.self, forKey: .heightCm) ?? 175
        sexForBMR = try c.decodeIfPresent(BiologicalSexForBMR.self, forKey: .sexForBMR) ?? .male
        currentWeightKg = try c.decodeIfPresent(Double.self, forKey: .currentWeightKg) ?? 75
        targetWeightKg = try c.decodeIfPresent(Double.self, forKey: .targetWeightKg) ?? 70
        defaultActiveKcal = try c.decodeIfPresent(Double.self, forKey: .defaultActiveKcal) ?? 350
        targetDailyDeficitKcal = try c.decodeIfPresent(Double.self, forKey: .targetDailyDeficitKcal) ?? 400
        dailyProteinTargetG = try c.decodeIfPresent(Double.self, forKey: .dailyProteinTargetG) ?? 110
        geminiModel = try c.decodeIfPresent(GeminiModel.self, forKey: .geminiModel) ?? AppConfig.Defaults.geminiModel
        thinkingLevel = try c.decodeIfPresent(GeminiThinkingLevel.self, forKey: .thinkingLevel) ?? AppConfig.Thinking.mealAnalysis
        dishwareCalibration = try c.decodeIfPresent(DishwareCalibration.self, forKey: .dishwareCalibration) ?? DishwareCalibration()
        fastingSettings = try c.decodeIfPresent(FastingSettings.self, forKey: .fastingSettings) ?? FastingSettings()
    }

    /// Mifflin-St Jeor resting energy estimate (kcal/day).
    public func estimatedRestingKcal(referenceYear: Int = Calendar.current.component(.year, from: Date()), weightKgOverride: Double? = nil) -> Double {
        let weight = weightKgOverride ?? currentWeightKg
        let age = Double(max(15, min(100, referenceYear - birthYear)))
        let base = (10.0 * weight) + (6.25 * heightCm) - (5.0 * age)
        let offset = (sexForBMR == .male) ? 5.0 : -161.0
        return max(1000, base + offset)
    }

    public func estimatedDailyBurnKcal(weightKgOverride: Double? = nil) -> Double {
        estimatedRestingKcal(weightKgOverride: weightKgOverride) + defaultActiveKcal
    }

    public func dailyCalorieTarget(weightKgOverride: Double? = nil) -> Double {
        max(1200, estimatedDailyBurnKcal(weightKgOverride: weightKgOverride) - targetDailyDeficitKcal)
    }
}

public struct SavedPlace: Codable, Identifiable, Equatable, Sendable {
    public var id: String
    public var label: String // "home" or "office"
    public var name: String
    public var latitude: Double
    public var longitude: Double
    public var radiusMeters: Double
    public var defaultMealContext: MealContext

    public init(
        id: String = UUID().uuidString,
        label: String,
        name: String,
        latitude: Double,
        longitude: Double,
        radiusMeters: Double = 120,
        defaultMealContext: MealContext
    ) {
        self.id = id
        self.label = label
        self.name = name
        self.latitude = latitude
        self.longitude = longitude
        self.radiusMeters = radiusMeters
        self.defaultMealContext = defaultMealContext
    }
}

public struct FoodAlternative: Codable, Equatable, Identifiable, Sendable {
    public var id: String { name }
    public var name: String
    public var probability: Double
    public var referenceFoodID: String?
    public var per100g: NutrientProfile?

    public init(name: String, probability: Double, referenceFoodID: String? = nil, per100g: NutrientProfile? = nil) {
        self.name = name
        self.probability = probability
        self.referenceFoodID = referenceFoodID
        self.per100g = per100g
    }
}

public struct MealItem: Codable, Identifiable, Equatable, Sendable {
    public var id: String
    public var mealID: String
    public var name: String
    public var quantity: Double
    public var unit: String
    public var gramsEquivalent: Double
    public var per100g: NutrientProfile
    public var computedNutrition: NutrientProfile
    public var hasMicronutrientData: Bool
    public var sourceType: NutritionSourceType
    public var sourceRef: String?
    public var confidence: ConfidenceLevel
    public var assumptionNote: String?
    public var alternatives: [FoodAlternative]

    public init(
        id: String = UUID().uuidString,
        mealID: String,
        name: String,
        quantity: Double,
        unit: String,
        gramsEquivalent: Double,
        per100g: NutrientProfile,
        hasMicronutrientData: Bool,
        sourceType: NutritionSourceType,
        sourceRef: String? = nil,
        confidence: ConfidenceLevel = .medium,
        assumptionNote: String? = nil,
        alternatives: [FoodAlternative] = []
    ) {
        self.id = id
        self.mealID = mealID
        self.name = name
        self.quantity = quantity
        self.unit = unit
        self.gramsEquivalent = gramsEquivalent
        self.per100g = per100g
        self.computedNutrition = per100g.scaled(forGrams: gramsEquivalent)
        self.hasMicronutrientData = hasMicronutrientData
        self.sourceType = sourceType
        self.sourceRef = sourceRef
        self.confidence = confidence
        self.assumptionNote = assumptionNote
        self.alternatives = alternatives
    }

    public mutating func recalculateNutrition() {
        computedNutrition = per100g.scaled(forGrams: gramsEquivalent)
    }
}

public struct MealLog: Codable, Identifiable, Equatable, Sendable {
    public var id: String
    public var loggedAt: Date
    public var dateKey: String
    public var inputText: String?
    public var imagePath: String?
    public var mealContext: MealContext
    public var venueName: String?
    public var locationCountry: String
    public var aiInitialProposalJSON: String?
    public var totalMacros: MacroNutrients
    public var totalMicros: MicroNutrients
    public var items: [MealItem]
    public var multimodalEmbedding: [Float]?

    public init(
        id: String = UUID().uuidString,
        loggedAt: Date = Date(),
        dateKey: String? = nil,
        inputText: String? = nil,
        imagePath: String? = nil,
        mealContext: MealContext = .homeCooked,
        venueName: String? = nil,
        locationCountry: String = "CH",
        aiInitialProposalJSON: String? = nil,
        items: [MealItem] = [],
        multimodalEmbedding: [Float]? = nil
    ) {
        self.id = id
        self.loggedAt = loggedAt
        self.dateKey = dateKey ?? DateKeyFormatter.dateKey(from: loggedAt)
        self.inputText = inputText
        self.imagePath = imagePath
        self.mealContext = mealContext
        self.venueName = venueName
        self.locationCountry = locationCountry
        self.aiInitialProposalJSON = aiInitialProposalJSON
        self.items = items
        self.totalMacros = items.reduce(.zero) { $0 + $1.computedNutrition.macros }
        self.totalMicros = items.reduce(.empty) { $0.adding($1.computedNutrition.micros) }
        self.multimodalEmbedding = multimodalEmbedding
    }
}

public struct PersonalStaple: Codable, Identifiable, Equatable, Sendable {
    public var id: String
    public var canonicalName: String
    public var aliases: [String]
    public var brand: String?
    public var usualContext: MealContext
    public var defaultQuantity: Double
    public var defaultUnit: String
    public var defaultGrams: Double
    public var per100g: NutrientProfile
    public var hasMicronutrients: Bool
    public var usageCount: Int
    public var referenceImagePath: String?

    public init(
        id: String = UUID().uuidString,
        canonicalName: String,
        aliases: [String] = [],
        brand: String? = nil,
        usualContext: MealContext = .homeCooked,
        defaultQuantity: Double = 100,
        defaultUnit: String = "g",
        defaultGrams: Double = 100,
        per100g: NutrientProfile,
        hasMicronutrients: Bool = false,
        usageCount: Int = 1,
        referenceImagePath: String? = nil
    ) {
        self.id = id
        self.canonicalName = canonicalName
        self.aliases = aliases
        self.brand = brand
        self.usualContext = usualContext
        self.defaultQuantity = defaultQuantity
        self.defaultUnit = defaultUnit
        self.defaultGrams = defaultGrams
        self.per100g = per100g
        self.hasMicronutrients = hasMicronutrients
        self.usageCount = usageCount
        self.referenceImagePath = referenceImagePath
    }
}

public struct CorrectionRule: Codable, Identifiable, Equatable, Sendable {
    public var id: String
    public var aiGuessedLabel: String
    public var userCorrectedLabel: String
    public var mealContext: MealContext
    public var occurrenceCount: Int
    public var lastSeenAt: Date

    public init(
        id: String = UUID().uuidString,
        aiGuessedLabel: String,
        userCorrectedLabel: String,
        mealContext: MealContext,
        occurrenceCount: Int = 1,
        lastSeenAt: Date = Date()
    ) {
        self.id = id
        self.aiGuessedLabel = aiGuessedLabel
        self.userCorrectedLabel = userCorrectedLabel
        self.mealContext = mealContext
        self.occurrenceCount = occurrenceCount
        self.lastSeenAt = lastSeenAt
    }
}

public enum WeightSource: String, Codable, Sendable {
    case manual
    case shortcuts
    case appleHealth = "apple_health"
}

public struct WeightLog: Codable, Identifiable, Equatable, Sendable {
    public var id: String { dateKey }
    public var dateKey: String
    public var weightKg: Double
    public var ema7dKg: Double
    public var source: WeightSource
    public var updatedAt: Date

    public init(
        dateKey: String,
        weightKg: Double,
        ema7dKg: Double,
        source: WeightSource = .manual,
        updatedAt: Date = Date()
    ) {
        self.dateKey = dateKey
        self.weightKg = weightKg
        self.ema7dKg = ema7dKg
        self.source = source
        self.updatedAt = updatedAt
    }
}

public enum EnergySource: String, Codable, Sendable {
    case estimated
    case pedometer
    case shortcuts
    case appleHealth = "apple_health"
}

public struct DailyEnergyLog: Codable, Identifiable, Equatable, Sendable {
    public var id: String { dateKey }
    public var dateKey: String
    public var steps: Int
    public var restingKcal: Double
    public var activeKcal: Double
    public var source: EnergySource
    public var syncedAt: Date

    public var totalBurnKcal: Double { restingKcal + activeKcal }

    public init(
        dateKey: String,
        steps: Int = 0,
        restingKcal: Double,
        activeKcal: Double,
        source: EnergySource = .estimated,
        syncedAt: Date = Date()
    ) {
        self.dateKey = dateKey
        self.steps = steps
        self.restingKcal = restingKcal
        self.activeKcal = activeKcal
        self.source = source
        self.syncedAt = syncedAt
    }
}

public struct SimilarMealMatch: Identifiable, Sendable {
    public var id: String { meal.id }
    public var meal: MealLog
    public var similarity: Float

    public init(meal: MealLog, similarity: Float) {
        self.meal = meal
        self.similarity = similarity
    }
}

// MARK: - Date Key Helper

public enum DateKeyFormatter {
    public static func dateKey(from date: Date, timeZone: TimeZone = .current) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let comps = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", comps.year ?? 2026, comps.month ?? 1, comps.day ?? 1)
    }

    public static func date(from dateKey: String, timeZone: TimeZone = .current) -> Date? {
        let parts = dateKey.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        return calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2]))
    }
}

// MARK: - Intermittent Fasting Models

public enum FastingPreset: String, Codable, CaseIterable, Identifiable, Sendable {
    case f12_12 = "12:12"
    case f14_10 = "14:10"
    case f16_8 = "16:8"
    case f17_7 = "17:7"
    case f18_6 = "18:6"
    case f19_5 = "19:5"
    case f20_4 = "20:4"
    case custom = "custom"

    public var id: String { rawValue }

    public var displayLabel: String {
        switch self {
        case .custom: return "Custom"
        default: return rawValue
        }
    }

    public var fixedFastingHours: Double? {
        switch self {
        case .f12_12: return 12
        case .f14_10: return 14
        case .f16_8: return 16
        case .f17_7: return 17
        case .f18_6: return 18
        case .f19_5: return 19
        case .f20_4: return 20
        case .custom: return nil
        }
    }

    public var eatingHours: Double? {
        guard let fast = fixedFastingHours else { return nil }
        return max(0, 24 - fast)
    }

    public var subtitle: String {
        switch self {
        case .f12_12: return "12h fast · 12h eat"
        case .f14_10: return "14h fast · 10h eat"
        case .f16_8: return "16h fast · 8h eat"
        case .f17_7: return "17h fast · 7h eat"
        case .f18_6: return "18h fast · 6h eat"
        case .f19_5: return "19h fast · 5h eat"
        case .f20_4: return "20h fast · 4h eat"
        case .custom: return "Set your own hours"
        }
    }
}

public enum FastingMetabolicPhase: String, Equatable, Sendable {
    case digesting
    case bloodSugarDrop
    case fatBurning
    case deepKetosis

    public var title: String {
        switch self {
        case .digesting: return "Digesting"
        case .bloodSugarDrop: return "Blood Sugar Drop"
        case .fatBurning: return "Fat Burning"
        case .deepKetosis: return "Deep Fast"
        }
    }

    public var systemImage: String {
        switch self {
        case .digesting: return "fork.knife"
        case .bloodSugarDrop: return "arrow.down.right.circle"
        case .fatBurning: return "flame.fill"
        case .deepKetosis: return "sparkles"
        }
    }

    public static func phase(forElapsedHours hours: Double) -> FastingMetabolicPhase {
        switch hours {
        case ..<4: return .digesting
        case 4..<12: return .bloodSugarDrop
        case 12..<16: return .fatBurning
        default: return .deepKetosis
        }
    }
}

public struct FastingSettings: Codable, Equatable, Sendable {
    public var preset: FastingPreset
    public var customFastingHours: Double
    public var preferredStartHour: Int
    public var preferredStartMinute: Int
    public var remindersEnabled: Bool
    public var remindToStartEnabled: Bool
    public var remindToStopEnabled: Bool

    public init(
        preset: FastingPreset = .f16_8,
        customFastingHours: Double = 16.0,
        preferredStartHour: Int = AppConfig.Fasting.defaultStartHour,
        preferredStartMinute: Int = AppConfig.Fasting.defaultStartMinute,
        remindersEnabled: Bool = false,
        remindToStartEnabled: Bool = true,
        remindToStopEnabled: Bool = true
    ) {
        self.preset = preset
        self.customFastingHours = min(
            AppConfig.Fasting.maxCustomHours,
            max(AppConfig.Fasting.minCustomHours, customFastingHours)
        )
        self.preferredStartHour = min(23, max(0, preferredStartHour))
        self.preferredStartMinute = min(59, max(0, preferredStartMinute))
        self.remindersEnabled = remindersEnabled
        self.remindToStartEnabled = remindToStartEnabled
        self.remindToStopEnabled = remindToStopEnabled
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        preset = try c.decodeIfPresent(FastingPreset.self, forKey: .preset) ?? .f16_8
        let rawHours = try c.decodeIfPresent(Double.self, forKey: .customFastingHours) ?? 16.0
        customFastingHours = min(AppConfig.Fasting.maxCustomHours, max(AppConfig.Fasting.minCustomHours, rawHours))
        preferredStartHour = min(23, max(0, try c.decodeIfPresent(Int.self, forKey: .preferredStartHour) ?? AppConfig.Fasting.defaultStartHour))
        preferredStartMinute = min(59, max(0, try c.decodeIfPresent(Int.self, forKey: .preferredStartMinute) ?? AppConfig.Fasting.defaultStartMinute))
        remindersEnabled = try c.decodeIfPresent(Bool.self, forKey: .remindersEnabled) ?? false
        remindToStartEnabled = try c.decodeIfPresent(Bool.self, forKey: .remindToStartEnabled) ?? true
        remindToStopEnabled = try c.decodeIfPresent(Bool.self, forKey: .remindToStopEnabled) ?? true
    }

    public var effectiveFastingHours: Double {
        if let fixed = preset.fixedFastingHours {
            return fixed
        }
        return min(AppConfig.Fasting.maxCustomHours, max(AppConfig.Fasting.minCustomHours, customFastingHours))
    }

    public var effectiveEatingHours: Double {
        max(0, 24.0 - effectiveFastingHours)
    }

    public var planDisplayName: String {
        if preset == .custom {
            let rounded = effectiveFastingHours
            if abs(rounded.rounded() - rounded) < 0.05 {
                return "\(Int(rounded.rounded()))h Custom"
            }
            return String(format: "%.1fh Custom", rounded)
        }
        return preset.displayLabel
    }

    public func preferredStartDate(on referenceDate: Date = Date(), calendar: Calendar = .current) -> Date {
        var comps = calendar.dateComponents([.year, .month, .day], from: referenceDate)
        comps.hour = preferredStartHour
        comps.minute = preferredStartMinute
        comps.second = 0
        return calendar.date(from: comps) ?? referenceDate
    }
}

public struct FastingSession: Codable, Identifiable, Equatable, Sendable {
    public var id: String
    public var startedAt: Date
    public var endedAt: Date?
    public var targetHours: Double
    public var presetRaw: String
    public var note: String?

    public init(
        id: String = UUID().uuidString,
        startedAt: Date = Date(),
        endedAt: Date? = nil,
        targetHours: Double = 16.0,
        presetRaw: String = FastingPreset.f16_8.rawValue,
        note: String? = nil
    ) {
        self.id = id
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.targetHours = max(AppConfig.Fasting.minCustomHours, targetHours)
        self.presetRaw = presetRaw
        self.note = note
    }

    public var isActive: Bool { endedAt == nil }

    public var targetDurationSeconds: TimeInterval {
        max(3600, targetHours * 3600.0)
    }

    public var targetEndDate: Date {
        startedAt.addingTimeInterval(targetDurationSeconds)
    }

    public func elapsedSeconds(at now: Date = Date()) -> TimeInterval {
        let end = endedAt ?? now
        return max(0, end.timeIntervalSince(startedAt))
    }

    public func elapsedHours(at now: Date = Date()) -> Double {
        elapsedSeconds(at: now) / 3600.0
    }

    public func remainingSeconds(at now: Date = Date()) -> TimeInterval {
        max(0, targetDurationSeconds - elapsedSeconds(at: now))
    }

    public func overtimeSeconds(at now: Date = Date()) -> TimeInterval {
        max(0, elapsedSeconds(at: now) - targetDurationSeconds)
    }

    public func progress(at now: Date = Date()) -> Double {
        min(1.0, max(0.0, elapsedSeconds(at: now) / targetDurationSeconds))
    }

    public func didReachGoal(at now: Date = Date()) -> Bool {
        elapsedSeconds(at: now) >= targetDurationSeconds
    }

    public func currentPhase(at now: Date = Date()) -> FastingMetabolicPhase {
        FastingMetabolicPhase.phase(forElapsedHours: elapsedHours(at: now))
    }

    public var planBadge: String {
        if let preset = FastingPreset(rawValue: presetRaw), preset != .custom {
            return preset.displayLabel
        }
        if abs(targetHours.rounded() - targetHours) < 0.05 {
            return "\(Int(targetHours.rounded()))h"
        }
        return String(format: "%.1fh", targetHours)
    }
}

public struct FastingStats: Equatable, Sendable {
    public let totalCompletedCount: Int
    public let goalMetCount: Int
    public let currentStreak: Int
    public let averageCompletedHours: Double
    public let longestFastHours: Double

    public init(
        totalCompletedCount: Int = 0,
        goalMetCount: Int = 0,
        currentStreak: Int = 0,
        averageCompletedHours: Double = 0,
        longestFastHours: Double = 0
    ) {
        self.totalCompletedCount = totalCompletedCount
        self.goalMetCount = goalMetCount
        self.currentStreak = currentStreak
        self.averageCompletedHours = averageCompletedHours
        self.longestFastHours = longestFastHours
    }
}

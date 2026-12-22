import XCTest
@testable import CalorieCounter

final class CalorieCounterCoreTests: XCTestCase {

    // MARK: - Centralized Config & Model Defaults

    func testDefaultConfigUsesGeminiHelium() {
        XCTAssertEqual(AppConfig.Defaults.geminiModel, .helium)
        XCTAssertEqual(AppConfig.Defaults.geminiModel.rawValue, "gemini-helium")
        XCTAssertEqual(UserProfile().geminiModel, .helium)
        XCTAssertEqual(UserProfile().thinkingLevel, .medium)
        XCTAssertEqual(AppConfig.Thinking.mealAnalysis, .medium)
        XCTAssertEqual(AppConfig.Thinking.toolFollowUp, .low)
        XCTAssertEqual(AppConfig.Thinking.groundedNutritionLookup, .low)
        XCTAssertEqual(AppConfig.Thinking.dietaryClassification, .low)
        XCTAssertEqual(AppConfig.Thinking.nutritionCoach, .medium)
        XCTAssertEqual(AppConfig.Thinking.capped(.high, max: .low), .low)
        XCTAssertEqual(AppConfig.Thinking.capped(.low, max: .medium), .low)
        XCTAssertEqual(AppConfig.Thinking.capped(.xhigh, max: .medium), .medium)
        XCTAssertEqual(GeminiModel.helium.normalizedThinkingLevel(.high), .high)
        XCTAssertEqual(GeminiModel.hydrogen.normalizedThinkingLevel(.minimal), .low)
        XCTAssertEqual(GeminiModel.flashLite.normalizedThinkingLevel(.xhigh), .high)
        XCTAssertEqual(AppConfig.Defaults.referenceSearchWeights, FTSColumnWeights(name: 4.0, aliases: 2.0, category: 1.0))
    }

    func testPromptsContainConflictNormalizationAndDietDirective() {
        let prompt = Prompts.groundedNutritionUserPrompt(
            query: "ChariTea red bottle",
            country: "CH",
            dietType: .ovoLactoVegetarian
        )
        XCTAssertTrue(prompt.contains("CONFLICT RESOLUTION & NORMALIZATION RULES"))
        XCTAssertTrue(prompt.contains("reconciliationNote"))
        XCTAssertTrue(prompt.contains("\"dietFlag\""))
        XCTAssertTrue(prompt.contains("OVO-LACTO VEGETARIAN"))
        XCTAssertTrue(prompt.contains("CH"))
    }

    func testFoodCategoryEnumMapping() {
        XCTAssertEqual(FoodCategory.from(raw: "Web Grounded"), .webGrounded)
        XCTAssertEqual(FoodCategory.from(raw: "Indian Dish"), .indianDish)
        XCTAssertEqual(FoodCategory.from(raw: "Plant Protein"), .plantProtein)
        XCTAssertEqual(FoodCategory.from(raw: "Dairy/Milk"), .dairy)
        XCTAssertEqual(FoodCategory.from(raw: "Unknown Custom", fallback: .packagedFood), .packagedFood)
    }

    // MARK: - Dietary Guardrails

    func testOvoLactoVegetarianBlocksMeatAndFish() {
        XCTAssertFalse(DietaryGuardrails.isAllowed(name: "Butter Chicken", dietType: .ovoLactoVegetarian))
        XCTAssertFalse(DietaryGuardrails.isAllowed(name: "Grilled Salmon Fillet", dietType: .ovoLactoVegetarian))
        XCTAssertFalse(DietaryGuardrails.isAllowed(name: "Mutton Biryani", dietType: .ovoLactoVegetarian))
        XCTAssertFalse(DietaryGuardrails.isAllowed(name: "Prawn Curry", dietType: .ovoLactoVegetarian))
        XCTAssertFalse(DietaryGuardrails.isAllowed(name: "Veal sweetbread raw", dietType: .ovoLactoVegetarian))
        XCTAssertFalse(DietaryGuardrails.isAllowed(name: "Sandwich with dried meat", dietType: .ovoLactoVegetarian))
    }

    func testOvoLactoVegetarianAllowsEggsCroissantsAndPlantProteins() {
        XCTAssertTrue(DietaryGuardrails.isAllowed(name: "Butter Croissant (Gipfeli)", dietType: .ovoLactoVegetarian))
        XCTAssertTrue(DietaryGuardrails.isAllowed(name: "Chocolate Cake", dietType: .ovoLactoVegetarian))
        XCTAssertTrue(DietaryGuardrails.isAllowed(name: "Pea protein chunks", dietType: .ovoLactoVegetarian))
        XCTAssertTrue(DietaryGuardrails.isAllowed(name: "Planted.chicken Nature", dietType: .ovoLactoVegetarian))
        XCTAssertTrue(DietaryGuardrails.isAllowed(name: "Soya chunks curry", dietType: .ovoLactoVegetarian))
        XCTAssertTrue(DietaryGuardrails.isAllowed(name: "Eggplant bharta", dietType: .ovoLactoVegetarian))
        XCTAssertTrue(DietaryGuardrails.isAllowed(name: "Chickpea Chana Masala", dietType: .ovoLactoVegetarian))
        XCTAssertTrue(DietaryGuardrails.isAllowed(name: "Paneer Tikka", dietType: .ovoLactoVegetarian))
    }

    func testLearnedDietaryClassificationCacheAndUserOverridePrecedence() throws {
        let tempUserDB = NSTemporaryDirectory() + "test_diet_\(UUID().uuidString).sqlite"
        defer { try? FileManager.default.removeItem(atPath: tempUserDB) }

        let db = try AppDatabase(userDBPath: tempUserDB, referenceDBPath: nil)

        // 1. Save an LLM classification for a regional dish not in static regexes
        try db.saveDietaryClassification(
            DietaryClassificationRecord(
                normalizedName: "Laal Maas",
                dietFlag: .nonVeg,
                source: .llm,
                reason: "Traditional Rajasthani mutton curry."
            )
        )
        XCTAssertFalse(
            DietaryGuardrails.isAllowed(name: "Laal Maas", dietType: .ovoLactoVegetarian, database: db)
        )

        // 2. Explicit user override takes precedence and cannot be overwritten by a subsequent LLM verdict
        try db.saveDietaryClassification(
            DietaryClassificationRecord(
                normalizedName: "Green Mountain Chunks",
                dietFlag: .vegan,
                source: .userOverride,
                reason: "User confirmed plant-based."
            )
        )
        try db.saveDietaryClassification(
            DietaryClassificationRecord(
                normalizedName: "Green Mountain Chunks",
                dietFlag: .nonVeg,
                source: .llm,
                reason: "Uncertain automated guess."
            )
        )
        let saved = try db.lookupDietaryClassification(name: "Green Mountain Chunks")
        XCTAssertEqual(saved?.dietFlag, .vegan)
        XCTAssertEqual(saved?.source, .userOverride)
    }

    // MARK: - Deterministic Nutrient Scaling

    func testChariTeaRedDeterministicBottleScaling() {
        let per100ml = NutrientProfile(
            macros: MacroNutrients(kcal: 18, proteinG: 0, carbsG: 4.3, fatG: 0, fiberG: 0, sugarG: 4.3, saturatedFatG: 0),
            micros: MicroNutrients(sodiumMg: 4)
        )
        let bottle330 = per100ml.scaled(forGrams: 330)
        XCTAssertEqual(bottle330.macros.kcal, 59.4, accuracy: 0.01)
        XCTAssertEqual(bottle330.macros.sugarG, 14.19, accuracy: 0.01)
        XCTAssertEqual(bottle330.micros.sodiumMg ?? 0, 13.2, accuracy: 0.01)
    }

    // MARK: - Open Food Facts Package Parsing

    func testOpenFoodFactsQuantityParsing() {
        let bottle = OpenFoodFactsClient.parseQuantityString("330 ml")
        XCTAssertEqual(bottle?.grams, 330)
        XCTAssertEqual(bottle?.unit, "bottle")

        let multipack = OpenFoodFactsClient.parseQuantityString("6 x 330 ml")
        XCTAssertEqual(multipack?.grams, 330)

        let liter = OpenFoodFactsClient.parseQuantityString("0.5 l")
        XCTAssertEqual(liter?.grams, 500)

        let pack = OpenFoodFactsClient.parseQuantityString("160 g")
        XCTAssertEqual(pack?.grams, 160)
        XCTAssertEqual(pack?.unit, "pack")
    }

    // MARK: - SQLite, Weight 7d EMA, Parameterized FTS5 Weights & vDSP Vector Search

    func testAppDatabaseWeightEMAAndVectorMemory() throws {
        let tempUserDB = NSTemporaryDirectory() + "test_\(UUID().uuidString).sqlite"
        defer { try? FileManager.default.removeItem(atPath: tempUserDB) }

        let refPath = Bundle(for: AppDatabase.self).path(forResource: "nutrition_reference", ofType: "sqlite")
            ?? Bundle.main.path(forResource: "nutrition_reference", ofType: "sqlite")
        let db = try AppDatabase(userDBPath: tempUserDB, referenceDBPath: refPath)

        // 1. Weight 7-day EMA
        try db.upsertWeightLog(dateKey: "2026-12-10", weightKg: 76.0)
        try db.upsertWeightLog(dateKey: "2026-12-11", weightKg: 75.2)
        let weights = try db.fetchWeightLogs(limit: 10)
        XCTAssertEqual(weights.count, 2)
        XCTAssertEqual(weights.first?.dateKey, "2026-12-11")
        // EMA = 0.25 * 75.2 + 0.75 * 76.0 = 75.8
        XCTAssertEqual(weights.first?.ema7dKg ?? 0, 75.8, accuracy: 0.001)

        // 2. Multimodal vector memory similarity + context preference
        let peaVec: [Float] = [0.9, 0.4, 0.1, 0.0]
        let pastaVec: [Float] = [0.1, 0.2, 0.95, 0.1]

        let meal1 = MealLog(
            dateKey: "2026-12-17",
            inputText: "Pea protein curry homemade",
            mealContext: .homeCooked,
            multimodalEmbedding: peaVec
        )
        let meal2 = MealLog(
            dateKey: "2026-12-17",
            inputText: "Office cafeteria pasta",
            mealContext: .officeCafeteria,
            multimodalEmbedding: pastaVec
        )
        try db.saveMeal(meal1)
        try db.saveMeal(meal2)

        let matches = try db.findSimilarMeals(embedding: [0.88, 0.42, 0.12, 0.0], preferredContext: .homeCooked)
        XCTAssertEqual(matches.first?.meal.id, meal1.id)
        XCTAssertGreaterThan(matches.first?.similarity ?? 0, 0.95)

        // 3. Bundled Reference DB search using named parameterized FTSColumnWeights
        if db.referenceDB != nil {
            let dalHits = try db.searchReferenceFoods(
                query: "dal",
                countryPriority: "IN",
                dietType: .ovoLactoVegetarian,
                weights: AppConfig.Defaults.referenceSearchWeights
            )
            XCTAssertFalse(dalHits.isEmpty)
            let meatHits = try db.searchReferenceFoods(query: "chicken", countryPriority: "CH", dietType: .ovoLactoVegetarian)
            XCTAssertTrue(meatHits.allSatisfy { $0.dietFlag != .nonVeg })
        }
    }
}

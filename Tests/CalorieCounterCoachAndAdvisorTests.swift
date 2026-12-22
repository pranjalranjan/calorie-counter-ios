import XCTest
@testable import CalorieCounter

final class CalorieCounterCoachAndAdvisorTests: XCTestCase {

    private final class MockCoachGeminiAPI: GeminiAPIProviding, @unchecked Sendable {
        private let lock = NSLock()
        var responseText: String
        var lastContents: [GeminiContent] = []
        var lastSystemInstruction: String?
        var lastGenerationConfig: GeminiGenerationConfig?
        var lastTools: [GeminiTool]?

        init(responseText: String) {
            self.responseText = responseText
        }

        func generateContent(
            model: GeminiModel,
            systemInstruction: String?,
            contents: [GeminiContent],
            tools: [GeminiTool]?,
            generationConfig: GeminiGenerationConfig
        ) async throws -> GeminiGenerateResponse {
            lock.lock()
            lastSystemInstruction = systemInstruction
            lastContents = contents
            lastTools = tools
            lastGenerationConfig = generationConfig
            let reply = responseText
            lock.unlock()
            return GeminiGenerateResponse(
                candidates: [GeminiCandidate(content: GeminiContent(role: "model", parts: [.text(reply)]))]
            )
        }

        func groundedWebNutritionLookup(
            query: String,
            country: String,
            dietType: DietaryType,
            model: GeminiModel,
            thinkingLevel: GeminiThinkingLevel
        ) async throws -> GroundedNutritionResult? { nil }

        func classifyDietaryFlag(
            name: String,
            category: String,
            ingredients: String,
            model: GeminiModel,
            thinkingLevel: GeminiThinkingLevel
        ) async throws -> DietaryVerdict {
            DietaryVerdict(dietFlag: .vegetarian, reason: "Mock")
        }

        func embedMultimodal(
            text: String?,
            imageJPEGData: Data?,
            outputDimensionality: Int
        ) async throws -> [Float] { [] }
    }

    private func makeTempDB() throws -> (AppDatabase, String) {
        let path = FileManager.default.temporaryDirectory
            .appendingPathComponent("coach_test_\(UUID().uuidString).sqlite").path
        let db = try AppDatabase(userDBPath: path, referenceDBPath: nil)
        return (db, path)
    }

    func testMacroAssessmentFlagsHighSugarHighFatAndLowFiberOnRealisticWeightLossDay() {
        let profile = UserProfile(sexForBMR: .male, dailyProteinTargetG: 110)

        // Mirrors real full day: 1,897 / 1,916 kcal budget, 129g protein, 148g carbs, 87g fat, 16g fiber, 67g sugar
        let fullDayMacros = MacroNutrients(
            kcal: 1897,
            proteinG: 129,
            carbsG: 148,
            fatG: 87,
            fiberG: 16,
            sugarG: 67,
            saturatedFatG: 26
        )
        let report = NutritionHealthAdvisor.evaluateMacros(
            macros: fullDayMacros,
            calorieBudgetKcal: 1916,
            profile: profile
        )

        XCTAssertEqual(report.item(for: .protein)?.status, .optimal)
        XCTAssertEqual(report.item(for: .sugar)?.status, .high)
        XCTAssertEqual(report.item(for: .fat)?.status, .high)
        XCTAssertEqual(report.item(for: .saturatedFat)?.status, .high)
        XCTAssertEqual(report.item(for: .fiber)?.status, .low)
        XCTAssertEqual(report.item(for: .carbs)?.status, .neutral)
        XCTAssertTrue(report.warnings.contains(where: { $0.kind == .sugar }))
        XCTAssertTrue(report.warnings.contains(where: { $0.kind == .fat }))
        XCTAssertTrue(report.warnings.contains(where: { $0.kind == .fiber }))

        // Early morning light breakfast (350 kcal) should NOT prematurely flag low fiber or low protein
        let breakfastMacros = MacroNutrients(kcal: 350, proteinG: 20, carbsG: 40, fatG: 10, fiberG: 5, sugarG: 8)
        let morningReport = NutritionHealthAdvisor.evaluateMacros(
            macros: breakfastMacros,
            calorieBudgetKcal: 1916,
            profile: profile
        )
        XCTAssertEqual(morningReport.item(for: .fiber)?.status, .neutral)
        XCTAssertEqual(morningReport.item(for: .protein)?.status, .neutral)
        XCTAssertTrue(morningReport.warnings.isEmpty)
    }

    func testMicronutrientAdvisorFlagsOverbudgetAndUnderbudgetWithDietCompliantGuidance() {
        let micros = MicroNutrients(
            ironMg: 3.0,          // low (< 65% of 8mg)
            calciumMg: 2700.0,    // overbudget (> 2500mg UL)
            zincMg: 10.0,         // ok
            magnesiumMg: 350.0,   // ok
            potassiumMg: 1200.0,  // low (< 65% of 3400mg)
            sodiumMg: 2950.0,     // overbudget (> 2300mg limit)
            vitaminB12Ug: 0.4,    // low
            vitaminDUg: 2.0,      // low
            folateUg: 380.0,      // ok
            vitaminCMg: 80.0,     // ok
            vitaminAUg: 850.0     // ok
        )

        let rows = ReportsAnalyticsEngine.computeMicronutrientStatuses(forMicrosList: [micros], sex: .male)
        let sodiumRow = rows.first(where: { $0.id == "sodium" })
        let calciumRow = rows.first(where: { $0.id == "calcium" })
        let b12Row = rows.first(where: { $0.id == "b12" })

        XCTAssertEqual(sodiumRow?.isOverbudget, true)
        XCTAssertEqual(calciumRow?.isOverbudget, true)
        XCTAssertEqual(b12Row?.isUnderbudget, true)

        let vegAdvisories = NutritionHealthAdvisor.evaluateMicronutrients(
            rows: rows,
            dietType: .ovoLactoVegetarian,
            countryCode: "CH"
        )
        // Overbudget items must be sorted ahead of underbudget items
        XCTAssertEqual(vegAdvisories.first?.issue, .overbudget)
        XCTAssertTrue(vegAdvisories.contains(where: { $0.id == "sodium_over" }))
        XCTAssertTrue(vegAdvisories.contains(where: { $0.id == "calcium_over" }))
        XCTAssertTrue(vegAdvisories.contains(where: { $0.id == "b12_low" }))
        XCTAssertTrue(vegAdvisories.contains(where: { $0.id == "vitd_low" && $0.actionRecommendation.contains("Switzerland") }))

        // Strict vegetarian check: never suggest meat or fish
        let forbiddenWords = ["chicken", "beef", "pork", "salmon", "tuna", "fish", "liver"]
        for adv in vegAdvisories {
            let lower = adv.actionRecommendation.lowercased()
            for word in forbiddenWords {
                if word == "liver" && adv.id == "vita_over" { continue }
                XCTAssertFalse(lower.contains(word), "Vegetarian advisory unexpectedly mentioned '\(word)': \(adv.actionRecommendation)")
            }
        }

        // Vegan check: B12 guidance must not recommend dairy/eggs
        let veganAdvisories = NutritionHealthAdvisor.evaluateMicronutrients(
            rows: rows,
            dietType: .vegan,
            countryCode: "CH"
        )
        let veganB12 = veganAdvisories.first(where: { $0.id == "b12_low" })
        XCTAssertFalse(veganB12?.actionRecommendation.lowercased().contains("eggs") == true)
        XCTAssertFalse(veganB12?.actionRecommendation.lowercased().contains("curd") == true)
    }

    func testNutritionConsultantBuildsContextAndParsesStructuredCoachAdvice() async throws {
        let (db, path) = try makeTempDB()
        defer { try? FileManager.default.removeItem(atPath: path) }

        let now = Date(timeIntervalSince1970: 1_766_350_000)
        let todayKey = DateKeyFormatter.dateKey(from: now)
        let profile = UserProfile(
            dietType: .ovoLactoVegetarian,
            defaultCountry: "CH",
            currentWeightKg: 92.5,
            targetWeightKg: 82.0,
            targetDailyDeficitKcal: 400,
            dailyProteinTargetG: 110
        )

        // Seed a high-sugar / high-sodium meal today
        let per100 = NutrientProfile(
            macros: MacroNutrients(kcal: 250, proteinG: 8, carbsG: 32, fatG: 14, fiberG: 2, sugarG: 15, saturatedFatG: 6),
            micros: MicroNutrients(sodiumMg: 600, vitaminB12Ug: 0.1)
        )
        let meal = MealLog(
            id: "meal_today_1",
            loggedAt: now.addingTimeInterval(-7200),
            dateKey: todayKey,
            inputText: "Sweet curry & naan",
            mealContext: .restaurant,
            locationCountry: "CH",
            items: [
                MealItem(
                    mealID: "meal_today_1",
                    name: "Sweet Restaurant Curry",
                    quantity: 1,
                    unit: "bowl",
                    gramsEquivalent: 500,
                    per100g: per100,
                    hasMicronutrientData: true,
                    sourceType: .indb
                )
            ]
        )
        try db.saveMeal(meal)

        // Seed an active fast
        let fastingService = FastingService(database: db)
        let activeFast = FastingSession(
            startedAt: now.addingTimeInterval(-10 * 3600),
            endedAt: nil,
            targetHours: 16,
            presetRaw: "16:8"
        )
        try db.upsertFastingSession(activeFast)

        let mockJSON = """
        {
          "verdict": "with_tweaks",
          "headline": "Yes — air-fry it & swap filling for paneer",
          "summary": "You have enough calories left, but your fat and sodium are already high today. Making it with low-oil paneer instead of deep-fried batter keeps your deficit intact.",
          "estimatedImpact": "~340 kcal • 24g protein • 6g fiber",
          "smartTweaks": [
            "Air-fry or tawa-roast instead of deep-frying to save ~180 kcal and 18g fat.",
            "Swap potato filling for 100g grilled paneer or pea protein chunks."
          ],
          "micronutrientNote": "Sodium is over 2,300 mg today — pair with cucumber/spinach and 500 ml water.",
          "betterAlternatives": [
            "Tawa paneer tikka with mint chutney",
            "Moong dal chilla stuffed with spinach & paneer"
          ]
        }
        """
        let mockGemini = MockCoachGeminiAPI(responseText: mockJSON)
        let energyEngine = EnergyEngine(database: db)
        let analyticsEngine = ReportsAnalyticsEngine(database: db, energyEngine: energyEngine)
        let consultant = NutritionConsultantService(
            database: db,
            energyEngine: energyEngine,
            fastingService: fastingService,
            analyticsEngine: analyticsEngine,
            gemini: mockGemini
        )

        let snapshot = consultant.buildDailySnapshot(profile: profile, referenceDate: now)
        XCTAssertEqual(snapshot.todayMeals.count, 1)
        XCTAssertNotNil(snapshot.activeFast)
        XCTAssertTrue(snapshot.macroReport.warnings.contains(where: { $0.kind == .sugar }))
        XCTAssertTrue(snapshot.todayMicroAdvisories.contains(where: { $0.id == "sodium_over" }))

        let advice = try await consultant.consult(
            question: "Can I eat paneer pakoras for dinner?",
            history: [],
            snapshot: snapshot,
            profile: profile,
            now: now
        )

        XCTAssertEqual(advice.verdict, .withTweaks)
        XCTAssertEqual(advice.smartTweaks.count, 2)
        XCTAssertEqual(advice.betterAlternatives.count, 2)
        XCTAssertNotNil(advice.micronutrientNote)
        XCTAssertNil(mockGemini.lastTools)
        XCTAssertEqual(mockGemini.lastGenerationConfig?.responseMimeType, "application/json")

        let sentPrompt = mockGemini.lastContents.last?.parts.compactMap(\.text).joined(separator: "\n") ?? ""
        XCTAssertTrue(sentPrompt.contains("Sweet Restaurant Curry"))
        XCTAssertTrue(sentPrompt.contains("Actively fasting (16:8)"))
        XCTAssertTrue(sentPrompt.contains("MACRO WEIGHT-LOSS FLAGS TODAY"))
        XCTAssertTrue(sentPrompt.contains("Sodium"))
    }

    func testNutritionConsultantDegradesGracefullyOnPlainTextReply() async throws {
        let (db, path) = try makeTempDB()
        defer { try? FileManager.default.removeItem(atPath: path) }

        let mockGemini = MockCoachGeminiAPI(responseText: "Go for roasted chickpeas and a cup of dal with lemon.")
        let energyEngine = EnergyEngine(database: db)
        let fastingService = FastingService(database: db)
        let analyticsEngine = ReportsAnalyticsEngine(database: db, energyEngine: energyEngine)
        let consultant = NutritionConsultantService(
            database: db,
            energyEngine: energyEngine,
            fastingService: fastingService,
            analyticsEngine: analyticsEngine,
            gemini: mockGemini
        )

        let profile = UserProfile()
        let snapshot = consultant.buildDailySnapshot(profile: profile)
        let advice = try await consultant.consult(
            question: "Quick snack idea?",
            history: [],
            snapshot: snapshot,
            profile: profile
        )

        XCTAssertEqual(advice.verdict, .advice)
        XCTAssertTrue(advice.summary.contains("roasted chickpeas"))
    }

    func testMacroContributorsRankMealsAndItemsWithAccurateSharePercentages() {
        let now = Date(timeIntervalSince1970: 1_766_400_000)

        let fruitMeal = MealLog(
            id: "meal_fruit",
            loggedAt: now.addingTimeInterval(-7200),
            dateKey: "2026-12-22",
            inputText: "Banana and apple",
            mealContext: .homeCooked,
            items: [
                MealItem(
                    mealID: "meal_fruit",
                    name: "Banana",
                    quantity: 1,
                    unit: "piece",
                    gramsEquivalent: 100,
                    per100g: NutrientProfile(macros: MacroNutrients(kcal: 89, proteinG: 1.1, carbsG: 23, fatG: 0.3, fiberG: 2.6, sugarG: 14)),
                    hasMicronutrientData: false,
                    sourceType: .indb
                ),
                MealItem(
                    mealID: "meal_fruit",
                    name: "Apple",
                    quantity: 1,
                    unit: "piece",
                    gramsEquivalent: 100,
                    per100g: NutrientProfile(macros: MacroNutrients(kcal: 52, proteinG: 0.3, carbsG: 14, fatG: 0.2, fiberG: 2.4, sugarG: 16)),
                    hasMicronutrientData: false,
                    sourceType: .indb
                )
            ]
        )

        let dessertMeal = MealLog(
            id: "meal_dessert",
            loggedAt: now.addingTimeInterval(-3600),
            dateKey: "2026-12-22",
            inputText: "Sweet lassi and cake",
            mealContext: .restaurant,
            items: [
                MealItem(
                    mealID: "meal_dessert",
                    name: "Mango Lassi",
                    quantity: 1,
                    unit: "glass",
                    gramsEquivalent: 250,
                    per100g: NutrientProfile(macros: MacroNutrients(kcal: 110, proteinG: 3, carbsG: 18, fatG: 2.5, fiberG: 0.5, sugarG: 18)),
                    hasMicronutrientData: false,
                    sourceType: .indb
                )
            ]
        )

        let coffeeMeal = MealLog(
            id: "meal_coffee",
            loggedAt: now,
            dateKey: "2026-12-22",
            inputText: "Black coffee",
            mealContext: .officeCafeteria,
            items: [
                MealItem(
                    mealID: "meal_coffee",
                    name: "Black Coffee",
                    quantity: 1,
                    unit: "cup",
                    gramsEquivalent: 200,
                    per100g: NutrientProfile(macros: MacroNutrients(kcal: 2, proteinG: 0.1, carbsG: 0, fatG: 0, fiberG: 0, sugarG: 0)),
                    hasMicronutrientData: false,
                    sourceType: .curated
                )
            ]
        )

        let sugarSources = NutritionHealthAdvisor.macroContributors(
            for: .sugar,
            meals: [fruitMeal, dessertMeal, coffeeMeal]
        )

        // Black coffee (0g sugar) is omitted; Mango Lassi (45g = 60%) ranks above Banana & Apple (30g = 40%)
        XCTAssertEqual(sugarSources.count, 2)
        XCTAssertEqual(sugarSources[0].id, "meal_dessert")
        XCTAssertEqual(sugarSources[0].grams, 45.0, accuracy: 0.01)
        XCTAssertEqual(sugarSources[0].sharePercent, 60.0, accuracy: 0.1)

        XCTAssertEqual(sugarSources[1].id, "meal_fruit")
        XCTAssertEqual(sugarSources[1].grams, 30.0, accuracy: 0.01)
        XCTAssertEqual(sugarSources[1].sharePercent, 40.0, accuracy: 0.1)
        XCTAssertEqual(sugarSources[1].itemBreakdown.map(\.itemName), ["Apple", "Banana"])
        XCTAssertEqual(sugarSources[1].itemBreakdown[0].grams, 16.0, accuracy: 0.01)
        XCTAssertEqual(sugarSources[1].itemBreakdown[1].grams, 14.0, accuracy: 0.01)

        // Default macro picker prioritizes Sugar when Sugar is flagged High
        let report = NutritionHealthAdvisor.evaluateMacros(
            macros: MacroNutrients(kcal: 1500, proteinG: 80, carbsG: 140, fatG: 45, fiberG: 16, sugarG: 75),
            calorieBudgetKcal: 1639,
            profile: UserProfile()
        )
        XCTAssertEqual(NutritionHealthAdvisor.defaultSelectedMacroKind(from: report), .sugar)
    }

    func testSugarSourceClassifierSeparatesWholeFruitAndPlainDairyFromJuicesAndSweets() {
        // Whole intact fruits, vegetables, and plain unsweetened dairy -> wholeFood
        XCTAssertEqual(
            NutritionHealthAdvisor.classifySugarSource(itemName: "Banana", sourceType: .indb, mealContext: .homeCooked),
            .wholeFood
        )
        XCTAssertEqual(
            NutritionHealthAdvisor.classifySugarSource(itemName: "Apple", sourceType: .swissFSVO, mealContext: .homeCooked),
            .wholeFood
        )
        XCTAssertEqual(
            NutritionHealthAdvisor.classifySugarSource(itemName: "Plain Greek Yogurt", sourceType: .swissFSVO, mealContext: .homeCooked),
            .wholeFood
        )
        XCTAssertEqual(
            NutritionHealthAdvisor.classifySugarSource(itemName: "Vollmilch (Whole Milk)", sourceType: .swissFSVO, mealContext: .homeCooked),
            .wholeFood
        )
        XCTAssertEqual(
            NutritionHealthAdvisor.classifySugarSource(itemName: "Dahi (Plain Curd)", sourceType: .indb, mealContext: .homeCooked),
            .wholeFood
        )
        XCTAssertEqual(
            NutritionHealthAdvisor.classifySugarSource(itemName: "Unsweetened Soy Milk", sourceType: .openFoodFacts, mealContext: .packaged),
            .wholeFood
        )

        // Juices, smoothies, flavored yogurts, iced teas, desserts, and generic packaged snacks -> freeSugar
        XCTAssertEqual(
            NutritionHealthAdvisor.classifySugarSource(itemName: "Multivitamin Juice", sourceType: .openFoodFacts, mealContext: .packaged),
            .freeSugar
        )
        XCTAssertEqual(
            NutritionHealthAdvisor.classifySugarSource(itemName: "Apple Juice", sourceType: .swissFSVO, mealContext: .officeCafeteria),
            .freeSugar
        )
        XCTAssertEqual(
            NutritionHealthAdvisor.classifySugarSource(itemName: "Mango Lassi", sourceType: .indb, mealContext: .restaurant),
            .freeSugar
        )
        XCTAssertEqual(
            NutritionHealthAdvisor.classifySugarSource(itemName: "Strawberry Yogurt", sourceType: .openFoodFacts, mealContext: .packaged),
            .freeSugar
        )
        XCTAssertEqual(
            NutritionHealthAdvisor.classifySugarSource(itemName: "ChariTea Red", sourceType: .curated, mealContext: .packaged),
            .freeSugar
        )
        XCTAssertEqual(
            NutritionHealthAdvisor.classifySugarSource(itemName: "Chocolate Cake", sourceType: .swissFSVO, mealContext: .restaurant),
            .freeSugar
        )
    }

    func testSourceAwareMacroWatchlistAvoidsFruitFalseAlarmsAndCitesTopContributors() {
        let now = Date(timeIntervalSince1970: 1_766_405_000)
        let profile = UserProfile(sexForBMR: .male, dailyProteinTargetG: 110)

        let fruitOnlyMeal = MealLog(
            id: "meal_whole_fruit",
            loggedAt: now,
            dateKey: "2026-12-22",
            inputText: "Bananas and apples",
            mealContext: .homeCooked,
            items: [
                MealItem(
                    mealID: "meal_whole_fruit",
                    name: "Banana",
                    quantity: 2,
                    unit: "piece",
                    gramsEquivalent: 200,
                    per100g: NutrientProfile(macros: MacroNutrients(kcal: 89, proteinG: 1.1, carbsG: 23, fatG: 0.3, fiberG: 2.6, sugarG: 12)),
                    hasMicronutrientData: false,
                    sourceType: .indb
                ),
                MealItem(
                    mealID: "meal_whole_fruit",
                    name: "Apple",
                    quantity: 2,
                    unit: "piece",
                    gramsEquivalent: 300,
                    per100g: NutrientProfile(macros: MacroNutrients(kcal: 52, proteinG: 0.3, carbsG: 14, fatG: 0.2, fiberG: 2.4, sugarG: 10)),
                    hasMicronutrientData: false,
                    sourceType: .swissFSVO
                )
            ]
        )

        // 1. 54g total sugar purely from whole fruit vs ≤41g cap -> stays calm (.neutral), NOT red!
        let fruitReport = NutritionHealthAdvisor.evaluateMacros(
            macros: fruitOnlyMeal.totalMacros,
            calorieBudgetKcal: 1639,
            profile: profile,
            meals: [fruitOnlyMeal]
        )
        XCTAssertEqual(fruitReport.item(for: .sugar)?.status, .neutral)
        XCTAssertFalse(fruitReport.warnings.contains(where: { $0.kind == .sugar }))
        XCTAssertEqual(fruitReport.sugarBreakdown.freeSugarG, 0, accuracy: 0.01)
        XCTAssertEqual(fruitReport.sugarBreakdown.wholeFoodSugarG, 54, accuracy: 0.1)
        XCTAssertEqual(fruitReport.item(for: .sugar)?.shortLimitLabel, "0g free/≤41g")

        // 2. 30g Multivitamin Juice (free) + 45g whole fruit = 75g total vs ≤41g cap -> soft .watch naming actual sources
        let juiceMeal = MealLog(
            id: "meal_juice",
            loggedAt: now.addingTimeInterval(-1800),
            dateKey: "2026-12-22",
            inputText: "Multivitamin juice",
            mealContext: .packaged,
            items: [
                MealItem(
                    mealID: "meal_juice",
                    name: "Multivitamin Juice",
                    quantity: 1,
                    unit: "glass",
                    gramsEquivalent: 300,
                    per100g: NutrientProfile(macros: MacroNutrients(kcal: 45, carbsG: 10.5, sugarG: 10.0)),
                    hasMicronutrientData: false,
                    sourceType: .openFoodFacts
                )
            ]
        )
        let mixedMeals = [fruitOnlyMeal, juiceMeal]
        let mixedMacros = mixedMeals.reduce(MacroNutrients.zero) { $0 + $1.totalMacros }
        let mixedReport = NutritionHealthAdvisor.evaluateMacros(
            macros: mixedMacros,
            calorieBudgetKcal: 1639,
            profile: profile,
            meals: mixedMeals
        )
        let mixedSugar = mixedReport.item(for: .sugar)
        XCTAssertEqual(mixedSugar?.status, .watch)
        XCTAssertEqual(mixedReport.sugarBreakdown.freeSugarG, 30, accuracy: 0.1)
        XCTAssertEqual(mixedReport.sugarBreakdown.wholeFoodSugarG, 54, accuracy: 0.1)
        XCTAssertTrue(mixedSugar?.guidance.contains("Multivitamin Juice") == true)
        XCTAssertFalse(mixedSugar?.guidance.contains("glazed sauces") == true)

        // Contributor item tags carry .freeSugar vs .wholeFood for the Sugar breakdown UI
        let contributors = NutritionHealthAdvisor.macroContributors(for: .sugar, meals: mixedMeals)
        let juiceEntry = contributors.first(where: { $0.id == "meal_juice" })
        let fruitEntry = contributors.first(where: { $0.id == "meal_whole_fruit" })
        XCTAssertEqual(juiceEntry?.itemBreakdown.first?.sugarCategory, .freeSugar)
        XCTAssertEqual(fruitEntry?.itemBreakdown.first?.sugarCategory, .wholeFood)

        // 3. Adding 22g free sugar from cake pushes free sugar to 52g (> 41g cap) -> red .high naming both culprits
        let cakeMeal = MealLog(
            id: "meal_cake",
            loggedAt: now,
            dateKey: "2026-12-22",
            inputText: "Chocolate cake",
            mealContext: .restaurant,
            items: [
                MealItem(
                    mealID: "meal_cake",
                    name: "Chocolate Cake",
                    quantity: 1,
                    unit: "slice",
                    gramsEquivalent: 100,
                    per100g: NutrientProfile(macros: MacroNutrients(kcal: 380, proteinG: 5, carbsG: 48, fatG: 18, sugarG: 22, saturatedFatG: 9)),
                    hasMicronutrientData: false,
                    sourceType: .swissFSVO
                )
            ]
        )
        let heavyMeals = [fruitOnlyMeal, juiceMeal, cakeMeal]
        let heavyMacros = heavyMeals.reduce(MacroNutrients.zero) { $0 + $1.totalMacros }
        let heavyReport = NutritionHealthAdvisor.evaluateMacros(
            macros: heavyMacros,
            calorieBudgetKcal: 1639,
            profile: profile,
            meals: heavyMeals
        )
        XCTAssertEqual(heavyReport.item(for: .sugar)?.status, .high)
        XCTAssertTrue(heavyReport.item(for: .sugar)?.guidance.contains("Multivitamin Juice") == true)
        XCTAssertTrue(heavyReport.item(for: .sugar)?.guidance.contains("Chocolate Cake") == true)

        // 4. Coach snapshot context exposes free vs whole-food sugar split explicitly
        let snapshot = CoachDailySnapshot(
            dateKey: "2026-12-22",
            eatenMacros: mixedMacros,
            eatenMicros: .empty,
            energy: DailyEnergyLog(dateKey: "2026-12-22", steps: 6500, restingKcal: 1700, activeKcal: 339, source: .pedometer),
            calorieBudgetKcal: 1639,
            remainingBudgetKcal: 1639 - mixedMacros.kcal,
            netDeficitKcal: 2039 - mixedMacros.kcal,
            todayMeals: mixedMeals,
            activeFast: nil,
            macroReport: mixedReport,
            todayMicroAdvisories: [],
            weeklyMicroAdvisories: []
        )
        let coachContext = NutritionConsultantService.formatSnapshotContext(snapshot: snapshot, profile: profile, now: now)
        XCTAssertTrue(coachContext.contains("est. 30g free/juice/added; 54g whole fruit/dairy"))
    }
}

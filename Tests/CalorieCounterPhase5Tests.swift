import XCTest
@testable import CalorieCounter

final class CalorieCounterPhase5Tests: XCTestCase {

    // MARK: - Helpers & Mocks

    private struct MockPedometer: PedometerProviding {
        let available: Bool
        let sample: PedometerDaySample?

        func isAvailable() -> Bool { available }
        func query(from start: Date, to end: Date) async -> PedometerDaySample? { sample }
    }

    private func makeTestDatabase() throws -> (AppDatabase, String) {
        let tempUserDB = NSTemporaryDirectory() + "phase5_test_\(UUID().uuidString).sqlite"
        let db = try AppDatabase(userDBPath: tempUserDB, referenceDBPath: nil)
        return (db, tempUserDB)
    }

    private func makeUTCDate(year: Int, month: Int, day: Int, hour: Int = 12) -> Date {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        return cal.date(from: DateComponents(year: year, month: month, day: day, hour: hour))!
    }

    private func makeUTCCalendar() -> Calendar {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        return cal
    }

    // MARK: - 1. 3-Tier Energy Engine & Priority Protection

    func testPedometerActiveBurnAndSourcePriorityProtection() async throws {
        let (db, path) = try makeTestDatabase()
        defer { try? FileManager.default.removeItem(atPath: path) }

        // Distance-based active burn: 5 km * 75 kg * 0.65 = 243.75 kcal
        XCTAssertEqual(
            EnergyEngine.estimateActiveKcal(steps: 6500, distanceMeters: 5000, weightKg: 75),
            243.75,
            accuracy: 0.01
        )
        // Steps-only fallback: 10,000 steps * 75 kg * 0.0005 = 375 kcal
        XCTAssertEqual(
            EnergyEngine.estimateActiveKcal(steps: 10_000, distanceMeters: nil, weightKg: 75),
            375.0,
            accuracy: 0.01
        )

        let cal = makeUTCCalendar()
        let refDate = makeUTCDate(year: 2026, month: 12, day: 19, hour: 16)
        let todayKey = DateKeyFormatter.dateKey(from: refDate, timeZone: cal.timeZone)
        let yesterdayDate = cal.date(byAdding: .day, value: -1, to: refDate)!
        let yesterdayKey = DateKeyFormatter.dateKey(from: yesterdayDate, timeZone: cal.timeZone)

        // Pre-seed today with a higher-priority Apple Health Shortcuts entry (2,230 kcal)
        try db.upsertDailyEnergy(
            DailyEnergyLog(
                dateKey: todayKey,
                steps: 9400,
                restingKcal: 1750,
                activeKcal: 480,
                source: .shortcuts
            )
        )

        let pedometer = MockPedometer(available: true, sample: PedometerDaySample(steps: 6000, distanceMeters: 4200))
        let engine = EnergyEngine(database: db, pedometer: pedometer)
        let syncedCount = await engine.syncRecentPedometerDays(
            days: 3,
            profile: UserProfile(currentWeightKg: 75),
            referenceDate: refDate,
            calendar: cal
        )

        // Only 2 older days should sync; today's Shortcuts record MUST NOT be overwritten
        XCTAssertEqual(syncedCount, 2)

        let todayEnergy = try XCTUnwrap(try db.fetchDailyEnergy(forDateKey: todayKey))
        XCTAssertEqual(todayEnergy.source, .shortcuts)
        XCTAssertEqual(todayEnergy.totalBurnKcal, 2230, accuracy: 0.01)

        let yesterdayEnergy = try XCTUnwrap(try db.fetchDailyEnergy(forDateKey: yesterdayKey))
        XCTAssertEqual(yesterdayEnergy.source, .pedometer)
        XCTAssertEqual(yesterdayEnergy.steps, 6000)
        // 4.2 km * 75 kg * 0.65 = 204.75 kcal active
        XCTAssertEqual(yesterdayEnergy.activeKcal, 204.75, accuracy: 0.05)
    }

    func testShortcutsIngestionOverridesPedometerAndUpdatesWeightEMA() throws {
        let (db, path) = try makeTestDatabase()
        defer { try? FileManager.default.removeItem(atPath: path) }
        let engine = EnergyEngine(database: db, pedometer: MockPedometer(available: false, sample: nil))

        let day1 = makeUTCDate(year: 2026, month: 12, day: 18)
        let day2 = makeUTCDate(year: 2026, month: 12, day: 19)
        let day1Key = DateKeyFormatter.dateKey(from: day1)
        let day2Key = DateKeyFormatter.dateKey(from: day2)

        try db.upsertWeightLog(dateKey: day1Key, weightKg: 76.0, source: .manual)
        try db.upsertDailyEnergy(
            DailyEnergyLog(dateKey: day2Key, steps: 4000, restingKcal: 1700, activeKcal: 150, source: .pedometer)
        )

        // Shortcuts sync arrives with full Apple Health Resting + Active + Weight
        let saved = try engine.ingestExternalEnergy(
            date: day2,
            restingKcal: 1760,
            activeKcal: 520,
            steps: 10_500,
            weightKg: 75.2,
            source: .shortcuts
        )

        XCTAssertEqual(saved.source, .shortcuts)
        XCTAssertEqual(saved.totalBurnKcal, 2280, accuracy: 0.01)

        let fetchedEnergy = try XCTUnwrap(try db.fetchDailyEnergy(forDateKey: day2Key))
        XCTAssertEqual(fetchedEnergy.source, .shortcuts)
        XCTAssertEqual(fetchedEnergy.steps, 10_500)

        let weights = try db.fetchWeightLogs(limit: 5)
        XCTAssertEqual(weights.first?.dateKey, day2Key)
        XCTAssertEqual(weights.first?.source, .shortcuts)
        // EMA = 0.25 * 75.2 + 0.75 * 76.0 = 75.8
        XCTAssertEqual(weights.first?.ema7dKg ?? 0, 75.8, accuracy: 0.001)

        let updatedProfile = try db.loadUserProfile()
        XCTAssertEqual(updatedProfile.currentWeightKg, 75.2, accuracy: 0.01)
    }

    // MARK: - 2. Oil-Richness Computed Nutrition SQLite Persistence

    func testOilRichnessAdjustedCaloriesSurviveSQLiteRoundTrip() throws {
        let (db, path) = try makeTestDatabase()
        defer { try? FileManager.default.removeItem(atPath: path) }

        let basePer100g = NutrientProfile(macros: MacroNutrients(kcal: 150, proteinG: 8, carbsG: 10, fatG: 9))
        let richItem = MealDraftItem(
            name: "Paneer Butter Masala",
            quantity: 1,
            unit: "bowl",
            gramsEquivalent: 200,
            per100g: basePer100g,
            oilRichness: .rich,
            isCookedDish: true,
            sourceType: .indb
        )
        // Base 200 g = 300 kcal, 18 g fat. Rich adds +8 g fat (+72 kcal) = 372 kcal, 26 g fat.
        XCTAssertEqual(richItem.computedNutrition.macros.kcal, 372, accuracy: 0.01)

        let draft = MealDraft(summary: "Rich Curry", mealContext: .restaurant, items: [richItem])
        let savedLog = draft.toMealLog(id: "meal_rich_1", inputText: "rich curry", imagePath: nil)
        try db.saveMeal(savedLog)

        let reloaded = try XCTUnwrap(try db.fetchMeals(forDateKey: savedLog.dateKey).first)
        XCTAssertEqual(reloaded.totalMacros.kcal, 372, accuracy: 0.01)
        XCTAssertEqual(reloaded.items.first?.computedNutrition.macros.fatG ?? 0, 26, accuracy: 0.01)
    }

    // MARK: - 3. WoW / MoM Analytics, Context Breakdown, Heatmap & Micro Gap Alerts

    func testReportsAnalyticsWoWMoMContextBreakdownHeatmapAndMicroGaps() throws {
        let (db, path) = try makeTestDatabase()
        defer { try? FileManager.default.removeItem(atPath: path) }

        let cal = makeUTCCalendar()
        let refDate = makeUTCDate(year: 2026, month: 12, day: 20, hour: 18)
        let profile = UserProfile(
            sexForBMR: .male,
            currentWeightKg: 75,
            targetDailyDeficitKcal: 400
        )

        func seedMeal(daysAgo: Int, kcal: Double, protein: Double, fat: Double, context: MealContext, venue: String? = nil, micros: MicroNutrients = .empty, hasMicros: Bool = false) throws {
            let date = cal.date(byAdding: .day, value: -daysAgo, to: refDate)!
            let dk = DateKeyFormatter.dateKey(from: date, timeZone: cal.timeZone)
            let mealID = UUID().uuidString
            let item = MealItem(
                mealID: mealID,
                name: "Test Dish \(daysAgo)",
                quantity: 100,
                unit: "g",
                gramsEquivalent: 100,
                per100g: NutrientProfile(
                    macros: MacroNutrients(kcal: kcal, proteinG: protein, carbsG: 50, fatG: fat),
                    micros: micros
                ),
                hasMicronutrientData: hasMicros,
                sourceType: .indb
            )
            try db.saveMeal(
                MealLog(
                    id: mealID,
                    loggedAt: date,
                    dateKey: dk,
                    inputText: "Dish \(daysAgo)",
                    mealContext: context,
                    venueName: venue,
                    locationCountry: "CH",
                    items: [item]
                )
            )
            // Fixed 2,200 kcal burn on logged days for deterministic deficit assertions
            try db.upsertDailyEnergy(
                DailyEnergyLog(dateKey: dk, steps: 8000, restingKcal: 1750, activeKcal: 450, source: .shortcuts)
            )
        }

        // Current 7-day window (daysAgo 0, 1, 2 -> 3 logged days):
        // Day 0: Home 1700 kcal -> +500 kcal deficit (hitTarget)
        // Day 1: Office 1800 kcal -> +400 kcal deficit (hitTarget)
        // Day 2: Restaurant 2400 kcal -> -200 kcal surplus (surplus)
        // Current 7d avg intake = (1700+1800+2400)/3 = 1966.67, avg deficit = (500+400-200)/3 = 233.33, total = 700
        let sampleMicros = MicroNutrients(
            ironMg: 12.0,        // >= 8 mg male RDA (OK)
            calciumMg: 400.0,    // 40% of 1000 mg (Alert!)
            sodiumMg: 2900.0,    // > 2300 mg upper limit (Alert!)
            vitaminB12Ug: 0.6,   // 25% of 2.4 ug (Alert!)
            vitaminDUg: 2.0      // 13% of 15 ug (Alert!)
        )
        try seedMeal(daysAgo: 0, kcal: 1700, protein: 110, fat: 45, context: .homeCooked, micros: sampleMicros, hasMicros: true)
        try seedMeal(daysAgo: 1, kcal: 1800, protein: 95, fat: 55, context: .officeCafeteria, venue: "Zurich Office", micros: sampleMicros, hasMicros: true)
        try seedMeal(daysAgo: 2, kcal: 2400, protein: 80, fat: 95, context: .restaurant, venue: "Hiltl", micros: sampleMicros, hasMicros: true)

        // Previous 7-day window (daysAgo 8, 9 -> 2 logged days):
        // Both Home 2000 kcal -> +200 kcal deficit each (avg deficit = 200, total = 400)
        try seedMeal(daysAgo: 8, kcal: 2000, protein: 90, fat: 60, context: .homeCooked)
        try seedMeal(daysAgo: 9, kcal: 2000, protein: 90, fat: 60, context: .homeCooked)

        // Weight logs showing downward EMA trend over 7 days
        let dk10 = DateKeyFormatter.dateKey(from: cal.date(byAdding: .day, value: -10, to: refDate)!, timeZone: cal.timeZone)
        let dk0 = DateKeyFormatter.dateKey(from: refDate, timeZone: cal.timeZone)
        try db.upsertWeightLog(dateKey: dk10, weightKg: 76.0)
        try db.upsertWeightLog(dateKey: dk0, weightKg: 74.8)

        let energyEngine = EnergyEngine(database: db, pedometer: MockPedometer(available: false, sample: nil))
        let analytics = ReportsAnalyticsEngine(database: db, energyEngine: energyEngine)
        let snap = try analytics.buildSnapshot(profile: profile, referenceDate: refDate, calendar: cal)

        // 1. Week-over-Week accuracy (unlogged days excluded from averages!)
        XCTAssertEqual(snap.weekOverWeek.currentLoggedDays, 3)
        XCTAssertEqual(snap.weekOverWeek.previousLoggedDays, 2)
        XCTAssertEqual(snap.weekOverWeek.currentAvgIntakeKcal, 5900.0 / 3.0, accuracy: 0.1)
        XCTAssertEqual(snap.weekOverWeek.previousAvgIntakeKcal, 2000.0, accuracy: 0.1)
        XCTAssertEqual(snap.weekOverWeek.currentAvgDeficitKcal, 700.0 / 3.0, accuracy: 0.1)
        XCTAssertEqual(snap.weekOverWeek.previousAvgDeficitKcal, 200.0, accuracy: 0.1)
        XCTAssertEqual(snap.weekOverWeek.deficitDeltaKcal, (700.0 / 3.0) - 200.0, accuracy: 0.1)

        // 2. Month-over-Month cumulative totals (5 logged meals in trailing 30d, total deficit = 1100 kcal)
        XCTAssertEqual(snap.monthOverMonth.currentLoggedDays, 5)
        XCTAssertEqual(snap.monthOverMonth.currentTotalDeficitKcal, 1100.0, accuracy: 0.1)
        XCTAssertEqual(snap.monthOverMonth.estimatedFatChangeKg, -1100.0 / 7700.0, accuracy: 0.001)

        // 3. Home vs. Office vs. Restaurant breakdown
        let homeRow = try XCTUnwrap(snap.contextBreakdowns.first(where: { $0.context == .homeCooked }))
        let officeRow = try XCTUnwrap(snap.contextBreakdowns.first(where: { $0.context == .officeCafeteria }))
        let restRow = try XCTUnwrap(snap.contextBreakdowns.first(where: { $0.context == .restaurant }))
        XCTAssertEqual(homeRow.mealCount, 3)
        XCTAssertEqual(homeRow.avgKcalPerMeal, (1700 + 2000 + 2000) / 3.0, accuracy: 0.1)
        XCTAssertEqual(officeRow.avgKcalPerMeal, 1800, accuracy: 0.1)
        XCTAssertEqual(restRow.avgKcalPerMeal, 2400, accuracy: 0.1)

        // 4. 11-Micronutrient gap alerts & upper-limit sodium alert
        let byID = Dictionary(uniqueKeysWithValues: snap.micronutrientStatuses7d.map { ($0.id, $0) })
        XCTAssertEqual(snap.micronutrientStatuses7d.count, 11)
        XCTAssertFalse(byID["iron"]?.isAlert ?? true)
        XCTAssertTrue(byID["calcium"]?.isAlert ?? false)
        XCTAssertTrue(byID["b12"]?.isAlert ?? false)
        XCTAssertTrue(byID["vitd"]?.isAlert ?? false)
        XCTAssertTrue(byID["sodium"]?.isAlert ?? false)

        // 5. 28-day Deficit Calendar Heatmap statuses
        XCTAssertEqual(snap.heatmapDays.count, 28)
        let todayTile = try XCTUnwrap(snap.heatmapDays.last)
        XCTAssertEqual(todayTile.status, .hitTarget)
        let surplusTile = snap.heatmapDays[snap.heatmapDays.count - 3]
        XCTAssertEqual(surplusTile.status, .surplus)
        let unloggedTile = snap.heatmapDays[snap.heatmapDays.count - 4]
        XCTAssertEqual(unloggedTile.status, .noData)

        // 6. Weight EMA delta reflects downward progress
        XCTAssertLessThan(snap.weightEMADelta7dKg ?? 0, 0)
    }

    // MARK: - 4. Meal History Search & Context Filtering

    func testMealHistorySearchMatchesItemNameVenueAndContext() throws {
        let (db, path) = try makeTestDatabase()
        defer { try? FileManager.default.removeItem(atPath: path) }

        let m1 = MealLog(
            id: "m1",
            dateKey: "2026-12-18",
            inputText: "Lunch buffet",
            mealContext: .restaurant,
            venueName: "Hiltl Zurich",
            items: [
                MealItem(
                    mealID: "m1",
                    name: "Palak Paneer",
                    quantity: 200,
                    unit: "g",
                    gramsEquivalent: 200,
                    per100g: NutrientProfile(macros: MacroNutrients(kcal: 150)),
                    hasMicronutrientData: true,
                    sourceType: .indb
                )
            ]
        )
        let m2 = MealLog(
            id: "m2",
            dateKey: "2026-12-19",
            inputText: "Quick protein bowl",
            mealContext: .officeCafeteria,
            venueName: "Office",
            items: [
                MealItem(
                    mealID: "m2",
                    name: "Pea protein chunks",
                    quantity: 160,
                    unit: "g",
                    gramsEquivalent: 160,
                    per100g: NutrientProfile(macros: MacroNutrients(kcal: 152)),
                    hasMicronutrientData: false,
                    sourceType: .curated
                )
            ]
        )
        try db.saveMeal(m1)
        try db.saveMeal(m2)

        XCTAssertEqual(try db.searchMeals(query: "Paneer").map(\.id), ["m1"])
        XCTAssertEqual(try db.searchMeals(query: "Hiltl").map(\.id), ["m1"])
        XCTAssertEqual(try db.searchMeals(query: "", context: .officeCafeteria).map(\.id), ["m2"])
        XCTAssertTrue(try db.searchMeals(query: "Paneer", context: .officeCafeteria).isEmpty)
    }
}

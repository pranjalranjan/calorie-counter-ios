import UIKit
import XCTest
@testable import CalorieCounter

final class CalorieCounterPhase3And4Tests: XCTestCase {

    // MARK: - Helpers & Mocks

    private final class MockGeminiRefineAPI: GeminiAPIProviding, @unchecked Sendable {
        private let lock = NSLock()
        private var responses: [GeminiGenerateResponse]
        private var capturedContents: [[GeminiContent]] = []

        init(responses: [GeminiGenerateResponse]) {
            self.responses = responses
        }

        var recordedContents: [[GeminiContent]] {
            lock.lock()
            defer { lock.unlock() }
            return capturedContents
        }

        func generateContent(
            model: GeminiModel,
            systemInstruction: String?,
            contents: [GeminiContent],
            tools: [GeminiTool]?,
            generationConfig: GeminiGenerationConfig
        ) async throws -> GeminiGenerateResponse {
            lock.lock()
            capturedContents.append(contents)
            let next = responses.isEmpty ? nil : responses.removeFirst()
            lock.unlock()
            guard let next else { throw GeminiError.emptyResponse }
            return next
        }

        func groundedWebNutritionLookup(
            query: String,
            country: String,
            dietType: DietaryType,
            model: GeminiModel,
            thinkingLevel: GeminiThinkingLevel
        ) async throws -> GroundedNutritionResult? {
            nil
        }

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
        ) async throws -> [Float] {
            []
        }
    }

    private func makeTestDatabase() throws -> (AppDatabase, String) {
        let tempUserDB = NSTemporaryDirectory() + "phase34_test_\(UUID().uuidString).sqlite"
        let refPath = Bundle(for: AppDatabase.self).path(forResource: "nutrition_reference", ofType: "sqlite")
            ?? Bundle.main.path(forResource: "nutrition_reference", ofType: "sqlite")
        let db = try AppDatabase(userDBPath: tempUserDB, referenceDBPath: refPath)
        return (db, tempUserDB)
    }

    private func makeSampleJPEG() -> Data? {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1.0
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: 120, height: 120), format: format)
        let img = renderer.image { ctx in
            UIColor.systemGreen.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 120, height: 120))
        }
        return img.jpegData(compressionQuality: 0.85)
    }

    // MARK: - 1. Edit-Diff Correction Learning

    func testCorrectionLearnerRecordsEditDiffOnSwapAndIncrementsCount() throws {
        let (db, path) = try makeTestDatabase()
        defer { try? FileManager.default.removeItem(atPath: path) }
        let learner = MealLearningService(database: db)

        let tofuItem = MealDraftItem(
            id: "comp_1",
            name: "Tofu",
            quantity: 1,
            unit: "pack",
            gramsEquivalent: 160,
            per100g: NutrientProfile(macros: MacroNutrients(kcal: 120, proteinG: 12, carbsG: 2, fatG: 7)),
            sourceType: .aiEstimate
        )
        let initialDraft = MealDraft(
            summary: "Protein Bowl",
            mealContext: .homeCooked,
            locationCountry: "CH",
            items: [tofuItem]
        )

        // User swaps item #1 (preserving ID) from Tofu -> Pea protein chunks
        var editedDraft = initialDraft
        editedDraft.items[0].name = "Pea protein chunks"
        editedDraft.items[0].per100g = NutrientProfile(macros: MacroNutrients(kcal: 152, proteinG: 24, carbsG: 6, fatG: 3.5))
        editedDraft.items[0].recalculate()

        let outcome1 = try learner.saveConfirmedMeal(
            initialDraft: initialDraft,
            editedDraft: editedDraft,
            inputText: "pea protein",
            rawImageData: nil
        )
        XCTAssertEqual(outcome1.learnedCorrections, ["Tofu → Pea protein chunks"])

        // Repeat same edit on a second meal -> occurrenceCount increments to 2
        _ = try learner.saveConfirmedMeal(
            initialDraft: initialDraft,
            editedDraft: editedDraft,
            inputText: "pea protein",
            rawImageData: nil
        )

        let rules = try db.fetchCorrectionRules()
        XCTAssertEqual(rules.count, 1)
        XCTAssertEqual(rules[0].aiGuessedLabel, "Tofu")
        XCTAssertEqual(rules[0].userCorrectedLabel, "Pea protein chunks")
        XCTAssertEqual(rules[0].mealContext, .homeCooked)
        XCTAssertEqual(rules[0].occurrenceCount, 2)
    }

    func testCorrectionLearnerCatchesSingleItemFullReplacement() throws {
        let (db, path) = try makeTestDatabase()
        defer { try? FileManager.default.removeItem(atPath: path) }
        let learner = MealLearningService(database: db)

        let initialDraft = MealDraft(
            summary: "Office Lunch",
            mealContext: .officeCafeteria,
            items: [
                MealDraftItem(
                    id: "old_id",
                    name: "Halloumi",
                    quantity: 100,
                    unit: "g",
                    gramsEquivalent: 100,
                    per100g: NutrientProfile(macros: MacroNutrients(kcal: 320, proteinG: 21, carbsG: 2, fatG: 25)),
                    sourceType: .aiEstimate
                )
            ]
        )

        let editedDraft = MealDraft(
            summary: "Office Lunch",
            mealContext: .officeCafeteria,
            items: [
                MealDraftItem(
                    id: "brand_new_id",
                    name: "Paneer",
                    quantity: 100,
                    unit: "g",
                    gramsEquivalent: 100,
                    per100g: NutrientProfile(macros: MacroNutrients(kcal: 265, proteinG: 18, carbsG: 3.5, fatG: 20)),
                    sourceType: .curated
                )
            ]
        )

        let outcome = try learner.saveConfirmedMeal(
            initialDraft: initialDraft,
            editedDraft: editedDraft,
            inputText: nil,
            rawImageData: nil
        )
        XCTAssertEqual(outcome.learnedCorrections, ["Halloumi → Paneer"])

        let rules = try db.fetchCorrectionRules()
        XCTAssertEqual(rules.first?.aiGuessedLabel, "Halloumi")
        XCTAssertEqual(rules.first?.userCorrectedLabel, "Paneer")
        XCTAssertEqual(rules.first?.mealContext, .officeCafeteria)
    }

    // MARK: - 2. Personal Staple Auto-Promotion & EMA Portion Blending

    func testAutoPromotesPersonalStapleOnSecondConfirmedMealAndBlendsPortion() throws {
        let (db, path) = try makeTestDatabase()
        defer { try? FileManager.default.removeItem(atPath: path) }
        let learner = MealLearningService(database: db)

        let peaProfile = NutrientProfile(macros: MacroNutrients(kcal: 152, proteinG: 24, carbsG: 6, fatG: 3.5))
        func makeDraft(grams: Double) -> MealDraft {
            MealDraft(
                summary: "Pea Protein Meal",
                mealContext: .homeCooked,
                items: [
                    MealDraftItem(
                        name: "Pea protein chunks",
                        quantity: grams,
                        unit: "g",
                        gramsEquivalent: grams,
                        per100g: peaProfile,
                        sourceType: .curated
                    )
                ]
            )
        }

        // Meal #1: below autoPromoteStapleThreshold (2) -> not yet a Personal Staple
        let draft1 = makeDraft(grams: 160)
        let out1 = try learner.saveConfirmedMeal(initialDraft: draft1, editedDraft: draft1, inputText: nil, rawImageData: nil)
        XCTAssertTrue(out1.promotedStaples.isEmpty)
        XCTAssertNil(try db.findPersonalStaple(canonicalName: "Pea protein chunks"))

        // Meal #2: reaches threshold (2) -> automatically promoted to Personal Staple
        let draft2 = makeDraft(grams: 160)
        let out2 = try learner.saveConfirmedMeal(initialDraft: draft2, editedDraft: draft2, inputText: nil, rawImageData: nil)
        XCTAssertEqual(out2.promotedStaples, ["Pea protein chunks"])

        let stapleAfter2 = try XCTUnwrap(try db.findPersonalStaple(canonicalName: "Pea protein chunks"))
        XCTAssertEqual(stapleAfter2.usageCount, 2)
        XCTAssertEqual(stapleAfter2.defaultGrams, 160, accuracy: 0.01)

        // Meal #3 with 200 g -> increments usageCount to 3 and blends defaultGrams with alpha=0.35 -> 174.0 g
        let draft3 = makeDraft(grams: 200)
        _ = try learner.saveConfirmedMeal(initialDraft: draft3, editedDraft: draft3, inputText: nil, rawImageData: nil)

        let stapleAfter3 = try XCTUnwrap(try db.findPersonalStaple(canonicalName: "Pea protein chunks"))
        XCTAssertEqual(stapleAfter3.usageCount, 3)
        let expectedGrams = (AppConfig.Memory.staplePortionBlendAlpha * 200.0)
            + ((1.0 - AppConfig.Memory.staplePortionBlendAlpha) * 160.0)
        XCTAssertEqual(stapleAfter3.defaultGrams, expectedGrams, accuracy: 0.01)
    }

    func testExplicitPinImmediatelyPromotesStapleWithThumbnail() throws {
        let (db, path) = try makeTestDatabase()
        defer { try? FileManager.default.removeItem(atPath: path) }

        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("pin_test_\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let photoStore = try MealPhotoStore(baseDirectory: tempDir)
        let learner = MealLearningService(database: db, photoStore: photoStore)

        let dalItem = MealDraftItem(
            id: "dal_item",
            name: "Homemade Dal Tadka",
            quantity: 1,
            unit: "katori",
            gramsEquivalent: 150,
            per100g: NutrientProfile(
                macros: MacroNutrients(kcal: 120, proteinG: 6, carbsG: 15, fatG: 4),
                micros: MicroNutrients(ironMg: 1.8, calciumMg: 25, potassiumMg: 220)
            ),
            hasMicronutrientData: true,
            sourceType: .indb
        )
        let draft = MealDraft(summary: "Dal Tadka", mealContext: .homeCooked, items: [dalItem])
        let photoData = try XCTUnwrap(makeSampleJPEG())

        let outcome = try learner.saveConfirmedMeal(
            initialDraft: draft,
            editedDraft: draft,
            inputText: "1 katori dal",
            rawImageData: photoData,
            explicitlyPinnedItemIDs: ["dal_item"]
        )

        XCTAssertEqual(outcome.promotedStaples, ["Homemade Dal Tadka"])
        let staple = try XCTUnwrap(try db.findPersonalStaple(canonicalName: "Homemade Dal Tadka"))
        XCTAssertEqual(staple.defaultGrams, 150, accuracy: 0.01)
        XCTAssertTrue(staple.hasMicronutrients)
        let thumbPath = try XCTUnwrap(staple.referenceImagePath)
        XCTAssertNotNil(photoStore.loadThumbnailData(filename: thumbPath))
    }

    // MARK: - 3. Natural-Language Quick-Fix Refinement Loop

    func testRefineDraftQuickFixUsesGroundedToolsAndPreservesUnchangedItemsAndMetadata() async throws {
        let (db, path) = try makeTestDatabase()
        defer { try? FileManager.default.removeItem(atPath: path) }
        XCTAssertNotNil(db.referenceDB)

        let capturedAt = Date(timeIntervalSince1970: 1_766_000_000)
        let dalPer100g = NutrientProfile(
            macros: MacroNutrients(kcal: 100, proteinG: 5, carbsG: 14, fatG: 2.5, fiberG: 3),
            micros: MicroNutrients(ironMg: 1.5, calciumMg: 20, potassiumMg: 200)
        )
        let initialDal = MealDraftItem(
            id: "orig_dal_id",
            name: "Split bengal gram dal (Channa dal)",
            matchedFoodID: "indb:OSR142",
            quantity: 200,
            unit: "g",
            gramsEquivalent: 200,
            per100g: dalPer100g,
            hasMicronutrientData: true,
            sourceType: .indb
        )
        let initialDraft = MealDraft(
            summary: "Office Dal Lunch",
            mealContext: .officeCafeteria,
            venueName: "Zurich Office",
            locationCountry: "CH",
            capturedAt: capturedAt,
            items: [initialDal],
            embedding: [0.5, 0.5, 0.0, 0.0],
            aiInitialProposalJSON: "{\"initial\":true}",
            toolTrace: ["search_local_nutrition_db(\"channa dal\") -> 1 hit(s)"]
        )

        // Turn 1 of quick-fix: Gemini looks up ChariTea Red from local DB
        let turn1 = GeminiGenerateResponse(
            candidates: [
                GeminiCandidate(
                    content: GeminiContent(
                        role: "model",
                        parts: [
                            GeminiPart(
                                functionCall: GeminiFunctionCall(
                                    name: GeminiMealAnalyzer.ToolName.searchLocalNutritionDB.rawValue,
                                    args: ["query": .string("charitea red")]
                                ),
                                thoughtSignature: "refine_sig_1"
                            )
                        ]
                    )
                )
            ]
        )

        // Turn 2: Gemini halves the dal (keeping indb:OSR142) and adds ChariTea Red bottle (curated:charitea_red_330ml)
        let refinedJSON = """
        {
          "mealSummary": "Half Dal & ChariTea Red",
          "detectedContext": "office_cafeteria",
          "components": [
            {
              "name": "Split bengal gram dal (Channa dal)",
              "matchedFoodId": "indb:OSR142",
              "quantity": 100,
              "unit": "g",
              "gramsEstimate": 100,
              "oilRichness": "normal",
              "confidence": "high",
              "assumptionNote": "Halved per user quick-fix request.",
              "alternatives": []
            },
            {
              "name": "ChariTea Red (Organic Rooibos Iced Tea)",
              "matchedFoodId": "curated:charitea_red_330ml",
              "quantity": 1,
              "unit": "bottle",
              "gramsEstimate": 330,
              "oilRichness": "normal",
              "confidence": "high",
              "assumptionNote": "Added 330 ml bottle per user request.",
              "alternatives": []
            }
          ]
        }
        """
        let turn2 = GeminiGenerateResponse(
            candidates: [GeminiCandidate(content: GeminiContent(role: "model", parts: [.text(refinedJSON)]))]
        )

        let mockGemini = MockGeminiRefineAPI(responses: [turn1, turn2])
        let analyzer = GeminiMealAnalyzer(
            database: db,
            gemini: mockGemini,
            openFoodFacts: OpenFoodFactsClient(database: db),
            usda: USDAClient(database: db)
        )

        let refined = try await analyzer.refineDraft(
            initialDraft,
            instruction: "Make it half the dal and add a ChariTea red bottle",
            profile: UserProfile()
        )

        XCTAssertEqual(refined.items.count, 2)
        // Dal keeps its original ID, micronutrient flag, INDB source, and halved 100g = 100 kcal
        XCTAssertEqual(refined.items[0].id, "orig_dal_id")
        XCTAssertEqual(refined.items[0].sourceType, .indb)
        XCTAssertTrue(refined.items[0].hasMicronutrientData)
        XCTAssertEqual(refined.items[0].gramsEquivalent, 100, accuracy: 0.01)
        XCTAssertEqual(refined.items[0].computedNutrition.macros.kcal, 100, accuracy: 0.05)

        // Added ChariTea Red resolves deterministically to 59.4 kcal from bundled curated DB
        XCTAssertEqual(refined.items[1].matchedFoodID, "curated:charitea_red_330ml")
        XCTAssertEqual(refined.items[1].sourceType, .curated)
        XCTAssertFalse(refined.items[1].isCookedDish)
        XCTAssertEqual(refined.items[1].computedNutrition.macros.kcal, 59.4, accuracy: 0.05)

        // Original capture metadata, embedding, and audit trail are preserved
        XCTAssertEqual(refined.venueName, "Zurich Office")
        XCTAssertEqual(refined.locationCountry, "CH")
        XCTAssertEqual(refined.capturedAt, capturedAt)
        XCTAssertEqual(refined.embedding, [0.5, 0.5, 0.0, 0.0])
        XCTAssertEqual(refined.aiInitialProposalJSON, "{\"initial\":true}")
        XCTAssertTrue(refined.toolTrace.contains(where: { $0.hasPrefix("refine:search_local_nutrition_db") }))

        // Verify Turn 1 prompt used Prompts.mealRefinementUserPrompt
        let promptText = mockGemini.recordedContents.first?.first?.parts.compactMap(\.text).joined() ?? ""
        XCTAssertTrue(promptText.contains("USER QUICK-FIX REQUEST"))
        XCTAssertTrue(promptText.contains("Make it half the dal"))
    }

    // MARK: - 4. Memory Management Delete Helpers

    func testDatabaseDeleteHelpersForPersonalMemoryManagement() throws {
        let (db, path) = try makeTestDatabase()
        defer { try? FileManager.default.removeItem(atPath: path) }

        let staple = PersonalStaple(
            id: "staple_del_1",
            canonicalName: "Oat Milk",
            per100g: NutrientProfile(macros: MacroNutrients(kcal: 45, proteinG: 1, carbsG: 7, fatG: 1.5))
        )
        try db.upsertPersonalStaple(staple)
        XCTAssertNotNil(try db.findPersonalStaple(canonicalName: "Oat Milk"))
        try db.deletePersonalStaple(id: "staple_del_1")
        XCTAssertNil(try db.findPersonalStaple(canonicalName: "Oat Milk"))

        try db.recordCorrection(aiGuessed: "Rice", userCorrected: "Quinoa", context: .officeCafeteria)
        let ruleID = try XCTUnwrap(try db.fetchCorrectionRules().first?.id)
        try db.deleteCorrectionRule(id: ruleID)
        XCTAssertTrue(try db.fetchCorrectionRules().isEmpty)

        try db.saveDietaryClassification(
            DietaryClassificationRecord(normalizedName: "Laal Maas", dietFlag: .nonVeg, source: .llm)
        )
        XCTAssertNotNil(try db.lookupDietaryClassification(name: "Laal Maas"))
        try db.deleteDietaryClassification(normalizedName: "Laal Maas")
        XCTAssertNil(try db.lookupDietaryClassification(name: "Laal Maas"))
    }

    // MARK: - 5. Edit Saved Meal & 1-Tap Log Again (0 API Calls)

    func testEditSavedMealUpdatesQuantityAndRecalculatesDayWithZeroAPICalls() throws {
        let (db, path) = try makeTestDatabase()
        defer { try? FileManager.default.removeItem(atPath: path) }
        let learner = MealLearningService(database: db)

        let morningDate = Date(timeIntervalSince1970: 1_766_304_000)
        let oreoPer100g = NutrientProfile(
            macros: MacroNutrients(kcal: 480, proteinG: 5, carbsG: 70, fatG: 20, fiberG: 2.7, sugarG: 38, saturatedFatG: 5.2)
        )
        let initialItem = MealDraftItem(
            id: "oreo_item_1",
            name: "Oreo Original Biscuit",
            quantity: 1,
            unit: "biscuit",
            gramsEquivalent: 11,
            availableServings: [ServingSize(label: "1 biscuit (11 g)", unit: "biscuit", grams: 11)],
            per100g: oreoPer100g,
            isCookedDish: false,
            sourceType: .openFoodFacts
        )
        let morningDraft = MealDraft(
            summary: "1 Oreo biscuit",
            mealContext: .packaged,
            locationCountry: "CH",
            capturedAt: morningDate,
            items: [initialItem]
        )

        let savedOutcome = try learner.saveConfirmedMeal(
            initialDraft: morningDraft,
            editedDraft: morningDraft,
            inputText: "1 Oreo biscuit",
            rawImageData: nil
        )
        let savedMeal = savedOutcome.savedMeal
        XCTAssertFalse(savedOutcome.isUpdate)
        XCTAssertEqual(savedMeal.totalMacros.kcal, 52.8, accuracy: 0.05)

        // Reconstruct editable draft from saved meal -> 0 API calls and exact per-biscuit unit conversion
        var editableDraft = MealDraft.from(savedMeal: savedMeal)
        XCTAssertEqual(editableDraft.apiUsage.totalAPICalls, 0)
        XCTAssertEqual(editableDraft.items.count, 1)
        XCTAssertEqual(editableDraft.items[0].availableServings.first?.unit, "biscuit")
        XCTAssertEqual(editableDraft.items[0].gramsEquivalent, 11, accuracy: 0.01)

        // User ate a second Oreo later -> bump quantity 1 -> 2 biscuits
        editableDraft.items[0].updateQuantity(2)
        XCTAssertEqual(editableDraft.items[0].gramsEquivalent, 22, accuracy: 0.01)
        XCTAssertEqual(editableDraft.items[0].computedNutrition.macros.kcal, 105.6, accuracy: 0.05)
        XCTAssertEqual(editableDraft.items[0].computedNutrition.macros.sugarG, 8.36, accuracy: 0.05)

        let updateOutcome = try learner.updateExistingMeal(
            originalMeal: savedMeal,
            editedDraft: editableDraft
        )
        XCTAssertTrue(updateOutcome.isUpdate)
        XCTAssertTrue(updateOutcome.toastSummary.contains("Updated to 106 kcal"))

        // Verify SQLite updated the meal in place (still 1 row for the day, same ID & timestamp, recalculated totals)
        let dayMeals = try db.fetchMeals(forDateKey: savedMeal.dateKey)
        XCTAssertEqual(dayMeals.count, 1)
        let persisted = try XCTUnwrap(dayMeals.first)
        XCTAssertEqual(persisted.id, savedMeal.id)
        XCTAssertEqual(persisted.loggedAt.timeIntervalSince1970, savedMeal.loggedAt.timeIntervalSince1970, accuracy: 0.01)
        XCTAssertEqual(persisted.items.first?.quantity ?? 0, 2, accuracy: 0.01)
        XCTAssertEqual(persisted.items.first?.gramsEquivalent ?? 0, 22, accuracy: 0.01)
        XCTAssertEqual(persisted.totalMacros.kcal, 105.6, accuracy: 0.05)
        XCTAssertEqual(persisted.totalMacros.sugarG, 8.36, accuracy: 0.05)
    }

    func testRelogSavedMealDuplicatesAtNewTimestampWithIndependentThumbnail() throws {
        let (db, path) = try makeTestDatabase()
        defer { try? FileManager.default.removeItem(atPath: path) }

        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("relog_test_\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let photoStore = try MealPhotoStore(baseDirectory: tempDir)
        let learner = MealLearningService(database: db, photoStore: photoStore)

        let morningDate = Date(timeIntervalSince1970: 1_766_304_000)
        let eveningDate = morningDate.addingTimeInterval(8 * 3600)
        let oreoPer100g = NutrientProfile(
            macros: MacroNutrients(kcal: 480, proteinG: 5, carbsG: 70, fatG: 20, fiberG: 2.7, sugarG: 38)
        )
        let draft = MealDraft(
            summary: "Oreo Biscuit",
            mealContext: .packaged,
            capturedAt: morningDate,
            items: [
                MealDraftItem(
                    name: "Oreo Original Biscuit",
                    quantity: 1,
                    unit: "biscuit",
                    gramsEquivalent: 11,
                    availableServings: [ServingSize(label: "1 biscuit (11 g)", unit: "biscuit", grams: 11)],
                    per100g: oreoPer100g,
                    isCookedDish: false,
                    sourceType: .openFoodFacts
                )
            ]
        )

        let photoData = try XCTUnwrap(makeSampleJPEG())
        let morningMeal = try learner.saveConfirmedMeal(
            initialDraft: draft,
            editedDraft: draft,
            inputText: "1 oreo biscuit",
            rawImageData: photoData
        ).savedMeal

        let eveningMeal = try learner.relogSavedMeal(morningMeal, at: eveningDate)

        // Distinct meal & item IDs, new timestamp, same day total doubled
        XCTAssertNotEqual(eveningMeal.id, morningMeal.id)
        XCTAssertNotEqual(eveningMeal.items.first?.id, morningMeal.items.first?.id)
        XCTAssertEqual(eveningMeal.loggedAt.timeIntervalSince1970, eveningDate.timeIntervalSince1970, accuracy: 0.01)

        let dayMeals = try db.fetchMeals(forDateKey: morningMeal.dateKey)
        XCTAssertEqual(dayMeals.count, 2)
        let combinedKcal = dayMeals.reduce(0) { $0 + $1.totalMacros.kcal }
        XCTAssertEqual(combinedKcal, 105.6, accuracy: 0.1)

        // Independent thumbnails: deleting morning meal thumbnail leaves evening thumbnail intact
        let morningThumb = try XCTUnwrap(morningMeal.imagePath)
        let eveningThumb = try XCTUnwrap(eveningMeal.imagePath)
        XCTAssertNotEqual(morningThumb, eveningThumb)
        photoStore.deleteThumbnail(filename: morningThumb)
        XCTAssertNil(photoStore.loadThumbnailData(filename: morningThumb))
        XCTAssertNotNil(photoStore.loadThumbnailData(filename: eveningThumb))
    }

    func testMealDraftFromSavedMealInfersOilRichnessWithoutCalorieDrift() throws {
        let paneerPer100g = NutrientProfile(
            macros: MacroNutrients(kcal: 150, proteinG: 8, carbsG: 6, fatG: 10, fiberG: 2)
        )
        let richItem = MealDraftItem(
            id: "rich_1",
            name: "Palak Paneer",
            quantity: 1,
            unit: "katori",
            gramsEquivalent: 150,
            availableServings: [ServingSize(label: "1 katori (150 g)", unit: "katori", grams: 150)],
            per100g: paneerPer100g,
            oilRichness: .rich,
            isCookedDish: true,
            sourceType: .indb
        )
        let lightItem = MealDraftItem(
            id: "light_1",
            name: "Dal Tadka",
            quantity: 1,
            unit: "katori",
            gramsEquivalent: 150,
            availableServings: [ServingSize(label: "1 katori (150 g)", unit: "katori", grams: 150)],
            per100g: paneerPer100g,
            oilRichness: .light,
            isCookedDish: true,
            sourceType: .indb
        )

        let savedMeal = MealLog(
            id: "meal_oil_test",
            mealContext: .homeCooked,
            items: [
                richItem.toMealItem(mealID: "meal_oil_test", itemID: "rich_1"),
                lightItem.toMealItem(mealID: "meal_oil_test", itemID: "light_1")
            ]
        )

        var reconstructed = MealDraft.from(savedMeal: savedMeal)
        XCTAssertEqual(reconstructed.items[0].oilRichness, .rich)
        XCTAssertEqual(reconstructed.items[1].oilRichness, .light)
        XCTAssertEqual(reconstructed.totalMacros.kcal, savedMeal.totalMacros.kcal, accuracy: 0.05)

        // Doubling rich item preserves the .rich oil adjustment cleanly
        let originalRichKcal = reconstructed.items[0].computedNutrition.macros.kcal
        reconstructed.items[0].updateQuantity(2)
        XCTAssertEqual(reconstructed.items[0].gramsEquivalent, 300, accuracy: 0.01)
        XCTAssertEqual(reconstructed.items[0].computedNutrition.macros.kcal, originalRichKcal * 2, accuracy: 0.05)
    }
}

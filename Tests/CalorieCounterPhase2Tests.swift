import CoreLocation
import ImageIO
import UIKit
import UniformTypeIdentifiers
import XCTest
@testable import CalorieCounter

final class CalorieCounterPhase2Tests: XCTestCase {

    // MARK: - Helpers & Mocks

    private struct MockPlaceProvider: ReverseGeocodeProviding {
        let countryCode: String?
        let nearbyVenue: NearbyPlaceResult?

        func resolveCountryCode(for coordinate: CLLocationCoordinate2D) async -> String? {
            countryCode
        }

        func findNearestFoodVenue(near coordinate: CLLocationCoordinate2D, radiusMeters: Double) async -> NearbyPlaceResult? {
            nearbyVenue
        }
    }

    private struct RecordedGenerateCall {
        let model: GeminiModel
        let systemInstruction: String?
        let contents: [GeminiContent]
        let tools: [GeminiTool]?
        let generationConfig: GeminiGenerationConfig
    }

    private struct RecordedWebLookupCall {
        let query: String
        let country: String
        let thinkingLevel: GeminiThinkingLevel
    }

    private final class MockGeminiAPI: GeminiAPIProviding, @unchecked Sendable {
        private let lock = NSLock()
        private var queuedResponses: [GeminiGenerateResponse]
        private let embeddingResult: [Float]
        private let webLookupHandler: (@Sendable (String, String, GeminiThinkingLevel) -> GroundedNutritionResult?)?
        private var calls: [RecordedGenerateCall] = []
        private var webCalls: [RecordedWebLookupCall] = []
        private var embedCount: Int = 0

        init(
            responses: [GeminiGenerateResponse],
            embedding: [Float] = [],
            webLookupHandler: (@Sendable (String, String, GeminiThinkingLevel) -> GroundedNutritionResult?)? = nil
        ) {
            self.queuedResponses = responses
            self.embeddingResult = embedding
            self.webLookupHandler = webLookupHandler
        }

        var recordedCalls: [RecordedGenerateCall] {
            lock.lock()
            defer { lock.unlock() }
            return calls
        }

        var recordedWebLookups: [RecordedWebLookupCall] {
            lock.lock()
            defer { lock.unlock() }
            return webCalls
        }

        var embedCallCount: Int {
            lock.lock()
            defer { lock.unlock() }
            return embedCount
        }

        func generateContent(
            model: GeminiModel,
            systemInstruction: String?,
            contents: [GeminiContent],
            tools: [GeminiTool]?,
            generationConfig: GeminiGenerationConfig
        ) async throws -> GeminiGenerateResponse {
            lock.lock()
            calls.append(
                RecordedGenerateCall(
                    model: model,
                    systemInstruction: systemInstruction,
                    contents: contents,
                    tools: tools,
                    generationConfig: generationConfig
                )
            )
            let next = queuedResponses.isEmpty ? nil : queuedResponses.removeFirst()
            lock.unlock()

            guard let next else {
                throw GeminiError.emptyResponse
            }
            return next
        }

        func groundedWebNutritionLookup(
            query: String,
            country: String,
            dietType: DietaryType,
            model: GeminiModel,
            thinkingLevel: GeminiThinkingLevel
        ) async throws -> GroundedNutritionResult? {
            lock.lock()
            webCalls.append(RecordedWebLookupCall(query: query, country: country, thinkingLevel: thinkingLevel))
            lock.unlock()
            return webLookupHandler?(query, country, thinkingLevel)
        }

        func classifyDietaryFlag(
            name: String,
            category: String,
            ingredients: String,
            model: GeminiModel,
            thinkingLevel: GeminiThinkingLevel
        ) async throws -> DietaryVerdict {
            DietaryVerdict(dietFlag: .vegetarian, reason: "Mock verdict")
        }

        func embedMultimodal(
            text: String?,
            imageJPEGData: Data?,
            outputDimensionality: Int
        ) async throws -> [Float] {
            lock.lock()
            embedCount += 1
            lock.unlock()
            return embeddingResult
        }
    }

    private func makeTestDatabase() throws -> (AppDatabase, String) {
        let tempUserDB = NSTemporaryDirectory() + "phase2_test_\(UUID().uuidString).sqlite"
        let refPath = Bundle(for: AppDatabase.self).path(forResource: "nutrition_reference", ofType: "sqlite")
            ?? Bundle.main.path(forResource: "nutrition_reference", ofType: "sqlite")
        let db = try AppDatabase(userDBPath: tempUserDB, referenceDBPath: refPath)
        return (db, tempUserDB)
    }

    private func makeSolidImage(size: CGSize, color: UIColor = .systemOrange) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1.0
        let renderer = UIGraphicsImageRenderer(size: size, format: format)
        return renderer.image { ctx in
            color.setFill()
            ctx.fill(CGRect(origin: .zero, size: size))
        }
    }

    private func makeJPEGWithEXIF(
        latitude: Double,
        latitudeRef: String,
        longitude: Double,
        longitudeRef: String,
        dateTimeOriginal: String
    ) -> Data? {
        let image = makeSolidImage(size: CGSize(width: 64, height: 64))
        guard let cgImage = image.cgImage else { return nil }
        let mutableData = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            mutableData,
            UTType.jpeg.identifier as CFString,
            1,
            nil
        ) else {
            return nil
        }

        let properties: [CFString: Any] = [
            kCGImagePropertyGPSDictionary: [
                kCGImagePropertyGPSLatitude: abs(latitude),
                kCGImagePropertyGPSLatitudeRef: latitudeRef,
                kCGImagePropertyGPSLongitude: abs(longitude),
                kCGImagePropertyGPSLongitudeRef: longitudeRef
            ],
            kCGImagePropertyExifDictionary: [
                kCGImagePropertyExifDateTimeOriginal: dateTimeOriginal
            ]
        ]
        CGImageDestinationAddImage(destination, cgImage, properties as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return mutableData as Data
    }

    // MARK: - 1. Location Geofencing & Context Resolution

    func testSavedPlaceGeofenceMatchingAndOverlapResolution() {
        let home = SavedPlace(
            id: "place_home",
            label: "home",
            name: "Home",
            latitude: 47.3769,
            longitude: 8.5417,
            radiusMeters: 100,
            defaultMealContext: .homeCooked
        )
        let office = SavedPlace(
            id: "place_office",
            label: "office",
            name: "Zurich Office",
            latitude: 47.3667,
            longitude: 8.5320,
            radiusMeters: 150,
            defaultMealContext: .officeCafeteria
        )

        // ~20m from Home
        let nearHome = CLLocationCoordinate2D(latitude: 47.37705, longitude: 8.5418)
        XCTAssertEqual(
            LocationContextService.matchSavedPlace(coordinate: nearHome, savedPlaces: [home, office])?.id,
            "place_home"
        )

        // ~30m from Office
        let nearOffice = CLLocationCoordinate2D(latitude: 47.3669, longitude: 8.5321)
        XCTAssertEqual(
            LocationContextService.matchSavedPlace(coordinate: nearOffice, savedPlaces: [home, office])?.id,
            "place_office"
        )

        // Far outside both (~1.5 km away)
        let downtown = CLLocationCoordinate2D(latitude: 47.3900, longitude: 8.5500)
        XCTAssertNil(LocationContextService.matchSavedPlace(coordinate: downtown, savedPlaces: [home, office]))

        // Overlapping geofences pick the closest pin deterministically
        let overlapA = SavedPlace(
            id: "a",
            label: "home",
            name: "Pin A",
            latitude: 47.3769,
            longitude: 8.5417,
            radiusMeters: 300,
            defaultMealContext: .homeCooked
        )
        let overlapB = SavedPlace(
            id: "b",
            label: "office",
            name: "Pin B",
            latitude: 47.3775,
            longitude: 8.5417,
            radiusMeters: 300,
            defaultMealContext: .officeCafeteria
        )
        let closerToB = CLLocationCoordinate2D(latitude: 47.3774, longitude: 8.5417)
        XCTAssertEqual(
            LocationContextService.matchSavedPlace(coordinate: closerToB, savedPlaces: [overlapA, overlapB])?.id,
            "b"
        )
    }

    func testResolveContextForHomeOfficeAndRestaurantAcrossCountries() async {
        let home = SavedPlace(
            id: "place_home",
            label: "home",
            name: "Home",
            latitude: 47.3769,
            longitude: 8.5417,
            radiusMeters: 100,
            defaultMealContext: .homeCooked
        )
        let office = SavedPlace(
            id: "place_office",
            label: "office",
            name: "Zurich Office",
            latitude: 47.3667,
            longitude: 8.5320,
            radiusMeters: 150,
            defaultMealContext: .officeCafeteria
        )

        let chService = LocationContextService(
            placeProvider: MockPlaceProvider(
                countryCode: "CH",
                nearbyVenue: NearbyPlaceResult(name: "Hiltl", categoryLabel: "restaurant", distanceMeters: 25)
            )
        )

        // 1. Inside Home
        let homeResult = await chService.resolveContext(
            forCoordinate: CLLocationCoordinate2D(latitude: 47.37695, longitude: 8.54172),
            fromEXIF: true,
            savedPlaces: [home, office]
        )
        XCTAssertEqual(homeResult.mealContext, .homeCooked)
        XCTAssertEqual(homeResult.countryCode, "CH")
        XCTAssertEqual(homeResult.source, .savedPlace)
        XCTAssertEqual(homeResult.placeLabel, "Home")
        XCTAssertNil(homeResult.venueName)

        // 2. Inside Office
        let officeResult = await chService.resolveContext(
            forCoordinate: CLLocationCoordinate2D(latitude: 47.36675, longitude: 8.53205),
            fromEXIF: false,
            savedPlaces: [home, office]
        )
        XCTAssertEqual(officeResult.mealContext, .officeCafeteria)
        XCTAssertEqual(officeResult.countryCode, "CH")
        XCTAssertEqual(officeResult.source, .savedPlace)
        XCTAssertEqual(officeResult.venueName, "Zurich Office")

        // 3. Outside Home & Office -> Restaurant POI in CH (via photo EXIF)
        let chRestaurant = await chService.resolveContext(
            forCoordinate: CLLocationCoordinate2D(latitude: 47.3733, longitude: 8.5367),
            fromEXIF: true,
            savedPlaces: [home, office]
        )
        XCTAssertEqual(chRestaurant.mealContext, .restaurant)
        XCTAssertEqual(chRestaurant.countryCode, "CH")
        XCTAssertEqual(chRestaurant.venueName, "Hiltl")
        XCTAssertEqual(chRestaurant.source, .photoExifPOI)

        // 4. Traveling in India -> Restaurant POI in IN (via live GPS)
        let inService = LocationContextService(
            placeProvider: MockPlaceProvider(
                countryCode: "IN",
                nearbyVenue: NearbyPlaceResult(name: "MTR Lalbagh", categoryLabel: "restaurant", distanceMeters: 18)
            )
        )
        let inRestaurant = await inService.resolveContext(
            forCoordinate: CLLocationCoordinate2D(latitude: 12.9552, longitude: 77.5855),
            fromEXIF: false,
            savedPlaces: [home, office]
        )
        XCTAssertEqual(inRestaurant.mealContext, .restaurant)
        XCTAssertEqual(inRestaurant.countryCode, "IN")
        XCTAssertEqual(inRestaurant.venueName, "MTR Lalbagh")
        XCTAssertEqual(inRestaurant.source, .liveGPSPOI)
    }

    // MARK: - 2. EXIF Metadata Extraction & Thumbnail Storage

    func testPhotoMetadataExtractorReadsEXIFGPSAndTimestampIncludingSouthWestNegation() throws {
        // North/East (Zurich)
        let zurichJPEG = try XCTUnwrap(
            makeJPEGWithEXIF(
                latitude: 47.3769,
                latitudeRef: "N",
                longitude: 8.5417,
                longitudeRef: "E",
                dateTimeOriginal: "2026:12:18 13:15:00"
            )
        )
        let zurichMeta = PhotoMetadataExtractor.extractMetadata(from: zurichJPEG)
        let zurichCoord = try XCTUnwrap(zurichMeta.coordinate)
        XCTAssertEqual(zurichCoord.latitude, 47.3769, accuracy: 0.0002)
        XCTAssertEqual(zurichCoord.longitude, 8.5417, accuracy: 0.0002)

        let captured = try XCTUnwrap(zurichMeta.capturedAt)
        let comps = Calendar(identifier: .gregorian).dateComponents([.year, .month, .day, .hour, .minute], from: captured)
        XCTAssertEqual(comps.year, 2026)
        XCTAssertEqual(comps.month, 12)
        XCTAssertEqual(comps.day, 18)
        XCTAssertEqual(comps.hour, 13)
        XCTAssertEqual(comps.minute, 15)

        // South/West (Buenos Aires) verifies sign negation from S and W refs
        let swJPEG = try XCTUnwrap(
            makeJPEGWithEXIF(
                latitude: 34.6037,
                latitudeRef: "S",
                longitude: 58.3816,
                longitudeRef: "W",
                dateTimeOriginal: "2026:12:18 20:00:00"
            )
        )
        let swCoord = try XCTUnwrap(PhotoMetadataExtractor.extractMetadata(from: swJPEG).coordinate)
        XCTAssertEqual(swCoord.latitude, -34.6037, accuracy: 0.0002)
        XCTAssertEqual(swCoord.longitude, -58.3816, accuracy: 0.0002)
    }

    func testPhotoDownscalingAndMealPhotoStoreLifecycle() throws {
        let largeImage = makeSolidImage(size: CGSize(width: 1600, height: 1200))
        let rawData = try XCTUnwrap(largeImage.jpegData(compressionQuality: 0.9))

        // Upload downscale caps max side to 1024px
        let uploadData = try XCTUnwrap(PhotoMetadataExtractor.prepareJPEG(from: rawData))
        let uploadImage = try XCTUnwrap(UIImage(data: uploadData))
        XCTAssertLessThanOrEqual(max(uploadImage.size.width, uploadImage.size.height), AppConfig.Media.uploadMaxDimensionPx + 1)

        // Thumbnail store saves <= 320px JPEG, loads it back, and deletes cleanly
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("meal_photos_\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = try MealPhotoStore(baseDirectory: tempDir)
        let filename = try XCTUnwrap(store.saveThumbnail(from: rawData, mealID: "meal_123"))
        XCTAssertEqual(filename, "meal_123.jpg")

        let loaded = try XCTUnwrap(store.loadThumbnailData(filename: filename))
        let thumbImage = try XCTUnwrap(UIImage(data: loaded))
        XCTAssertLessThanOrEqual(max(thumbImage.size.width, thumbImage.size.height), AppConfig.Media.thumbnailMaxDimensionPx + 1)

        store.deleteThumbnail(filename: filename)
        XCTAssertNil(store.loadThumbnailData(filename: filename))
    }

    // MARK: - 3. Deterministic Meal Math Engine

    func testMealMathUnitConversionsAndDishwareCalibration() {
        let bottleServings = [
            ServingSize(label: "1 bottle (330 ml)", unit: "bottle", grams: 330),
            ServingSize(label: "100 ml", unit: "ml", grams: 100)
        ]
        XCTAssertEqual(MealMathCalculator.gramsEquivalent(quantity: 1, unit: "bottle", availableServings: bottleServings), 330, accuracy: 0.01)
        XCTAssertEqual(MealMathCalculator.gramsEquivalent(quantity: 2, unit: "roti", availableServings: []), 70, accuracy: 0.01)
        XCTAssertEqual(
            MealMathCalculator.gramsEquivalent(
                quantity: 2,
                unit: "roti",
                availableServings: [],
                calibration: DishwareCalibration(katoriMl: 180, plateDiameterCm: 26, rotiDefaultGrams: 40)
            ),
            80,
            accuracy: 0.01
        )
        XCTAssertEqual(
            MealMathCalculator.gramsEquivalent(
                quantity: 1,
                unit: "katori",
                availableServings: [],
                calibration: DishwareCalibration(katoriMl: 180, plateDiameterCm: 26, rotiDefaultGrams: 35)
            ),
            180,
            accuracy: 0.01
        )
        XCTAssertEqual(MealMathCalculator.gramsEquivalent(quantity: 1, unit: "scoop", availableServings: []), 30, accuracy: 0.01)
        XCTAssertEqual(MealMathCalculator.gramsEquivalent(quantity: 250, unit: "g", availableServings: []), 250, accuracy: 0.01)
    }

    func testOilRichnessAdjustmentsAndPackagedExemption() {
        let dalPer100g = NutrientProfile(
            macros: MacroNutrients(kcal: 120, proteinG: 6, carbsG: 15, fatG: 4, fiberG: 3.5),
            micros: MicroNutrients(ironMg: 1.8, calciumMg: 25, potassiumMg: 220)
        )

        var dalItem = MealDraftItem(
            name: "Dal Tadka",
            quantity: 1,
            unit: "katori",
            gramsEquivalent: 150,
            per100g: dalPer100g,
            oilRichness: .normal,
            isCookedDish: true,
            hasMicronutrientData: true,
            sourceType: .indb
        )
        XCTAssertEqual(dalItem.computedNutrition.macros.kcal, 180, accuracy: 0.01)
        XCTAssertEqual(dalItem.computedNutrition.macros.fatG, 6.0, accuracy: 0.01)

        // Light oil: -15% fat = -0.9 g fat, -8.1 kcal
        dalItem.applyOilRichness(.light)
        XCTAssertEqual(dalItem.computedNutrition.macros.fatG, 5.1, accuracy: 0.01)
        XCTAssertEqual(dalItem.computedNutrition.macros.kcal, 171.9, accuracy: 0.01)

        // Rich / Restaurant: +4 g fat per 100g = +6 g fat for 150 g (+54 kcal)
        dalItem.applyOilRichness(.rich)
        XCTAssertEqual(dalItem.computedNutrition.macros.fatG, 12.0, accuracy: 0.01)
        XCTAssertEqual(dalItem.computedNutrition.macros.kcal, 234.0, accuracy: 0.01)

        // Packaged items are exempt from oil-richness adjustments
        let teaPer100ml = NutrientProfile(macros: MacroNutrients(kcal: 18, carbsG: 4.3, sugarG: 4.3))
        var teaItem = MealDraftItem(
            name: "ChariTea Red",
            quantity: 1,
            unit: "bottle",
            gramsEquivalent: 330,
            per100g: teaPer100ml,
            oilRichness: .normal,
            isCookedDish: false,
            hasMicronutrientData: false,
            sourceType: .curated
        )
        teaItem.applyOilRichness(.rich)
        XCTAssertEqual(teaItem.computedNutrition.macros.kcal, 59.4, accuracy: 0.01)
        XCTAssertEqual(teaItem.computedNutrition.macros.fatG, 0.0, accuracy: 0.01)

        // Draft totals, micronutrient coverage, and toMealLog preservation
        let draft = MealDraft(
            summary: "Dal & ChariTea",
            mealContext: .homeCooked,
            locationCountry: "CH",
            items: [dalItem, teaItem]
        )
        XCTAssertEqual(draft.totalMacros.kcal, 293.4, accuracy: 0.01)
        XCTAssertEqual(draft.totalMicros.ironMg ?? 0, 2.7, accuracy: 0.01)
        XCTAssertEqual(draft.micronutrientCoverage, MicronutrientCoverage(itemsWithMicronutrients: 1, totalItems: 2))
        XCTAssertEqual(draft.micronutrientCoverage.summaryLabel, "1/2 items with full micronutrient data")

        let log = draft.toMealLog(inputText: "Dal and ChariTea", imagePath: nil)
        XCTAssertEqual(log.totalMacros.kcal, 293.4, accuracy: 0.01)
        XCTAssertEqual(log.items.first?.computedNutrition.macros.kcal ?? 0, 234.0, accuracy: 0.01)
    }

    func testAtwaterSanityCheckFlagsCorruptedPer100gValues() {
        // Valid profiles
        XCTAssertTrue(MealMathCalculator.isSanePer100g(MacroNutrients(kcal: 297, proteinG: 9.8, carbsG: 56, fatG: 3.7)))
        XCTAssertTrue(MealMathCalculator.isSanePer100g(MacroNutrients(kcal: 884, proteinG: 0, carbsG: 0, fatG: 100)))
        XCTAssertTrue(MealMathCalculator.isSanePer100g(MacroNutrients(kcal: 18, proteinG: 0, carbsG: 4.3, fatG: 0)))

        // Impossible energy density (>950 kcal/100g)
        XCTAssertFalse(MealMathCalculator.isSanePer100g(MacroNutrients(kcal: 1200, proteinG: 10, carbsG: 10, fatG: 10)))
        // Impossible macro sum (>105 g per 100 g)
        XCTAssertFalse(MealMathCalculator.isSanePer100g(MacroNutrients(kcal: 500, proteinG: 50, carbsG: 50, fatG: 20)))
        // Severe Atwater physics mismatches (high kcal with tiny/zero macros, or zero kcal with large macros)
        XCTAssertFalse(MealMathCalculator.isSanePer100g(MacroNutrients(kcal: 500, proteinG: 5, carbsG: 5, fatG: 0)))
        XCTAssertFalse(MealMathCalculator.isSanePer100g(MacroNutrients(kcal: 500, proteinG: 0, carbsG: 0, fatG: 0)))
        XCTAssertFalse(MealMathCalculator.isSanePer100g(MacroNutrients(kcal: 0, proteinG: 30, carbsG: 40, fatG: 10)))
    }

    // MARK: - 4. Multi-Turn GeminiMealAnalyzer Pipeline

    func testChariTeaRedToolCallingLoopPreservesThoughtSignatureAndComputesExactCalories() async throws {
        let (db, tempPath) = try makeTestDatabase()
        defer { try? FileManager.default.removeItem(atPath: tempPath) }
        XCTAssertNotNil(db.referenceDB, "Bundled nutrition_reference.sqlite must be available in test host bundle")

        // Turn 1: Gemini requests local nutrition DB lookup with a thoughtSignature
        let turn1 = GeminiGenerateResponse(
            candidates: [
                GeminiCandidate(
                    content: GeminiContent(
                        role: "model",
                        parts: [
                            GeminiPart(
                                functionCall: GeminiFunctionCall(
                                    name: GeminiMealAnalyzer.ToolName.searchLocalNutritionDB.rawValue,
                                    args: [
                                        "query": .string("charitea red"),
                                        "country_priority": .string("CH")
                                    ]
                                ),
                                thoughtSignature: "sig_turn_1_helium_high"
                            )
                        ]
                    )
                )
            ]
        )

        // Turn 2: Gemini emits structured JSON referencing the verified DB record ID
        let finalJSON = """
        {
          "mealSummary": "ChariTea Red Bottle",
          "detectedContext": "packaged",
          "components": [
            {
              "name": "ChariTea Red (Organic Rooibos Iced Tea)",
              "matchedFoodId": "curated:charitea_red_330ml",
              "quantity": 1,
              "unit": "bottle",
              "gramsEstimate": 330,
              "confidence": "high",
              "assumptionNote": "Standard 330 ml retail bottle.",
              "alternatives": []
            }
          ]
        }
        """
        let turn2 = GeminiGenerateResponse(
            candidates: [
                GeminiCandidate(
                    content: GeminiContent(role: "model", parts: [.text(finalJSON)])
                )
            ]
        )

        let mockGemini = MockGeminiAPI(responses: [turn1, turn2], embedding: [0.1, 0.2, 0.3, 0.4])
        let analyzer = GeminiMealAnalyzer(
            database: db,
            gemini: mockGemini,
            openFoodFacts: OpenFoodFactsClient(database: db),
            usda: USDAClient(database: db)
        )

        let draft = try await analyzer.analyzeMeal(
            MealAnalysisRequest(
                inputText: "charitea red bottle",
                rawImageData: nil,
                locationContext: ResolvedMealLocation(mealContext: .packaged, countryCode: "CH"),
                profile: UserProfile()
            )
        )

        // Verify deterministic nutrition from bundled curated record (18 kcal/100 ml * 3.3 = 59.4 kcal)
        XCTAssertEqual(draft.items.count, 1)
        let item = try XCTUnwrap(draft.items.first)
        XCTAssertEqual(item.matchedFoodID, "curated:charitea_red_330ml")
        XCTAssertEqual(item.sourceType, .curated)
        XCTAssertEqual(item.gramsEquivalent, 330, accuracy: 0.01)
        XCTAssertEqual(item.computedNutrition.macros.kcal, 59.4, accuracy: 0.05)
        XCTAssertFalse(item.isCookedDish)
        XCTAssertEqual(draft.toolTrace.count, 1)
        XCTAssertTrue(draft.toolTrace[0].contains("search_local_nutrition_db"))

        // Verify Gemini 3/4 multi-turn contract: model, smart per-round thinking (Medium -> Low), preserved thoughtSignature, and 0 text-only embeddings
        let calls = mockGemini.recordedCalls
        XCTAssertEqual(calls.count, 2)
        XCTAssertEqual(calls[0].model, .helium)
        XCTAssertEqual(calls[0].generationConfig.thinkingConfig?.thinkingLevel, .medium)
        XCTAssertEqual(calls[1].generationConfig.thinkingConfig?.thinkingLevel, .low)
        XCTAssertEqual(mockGemini.embedCallCount, 0)
        XCTAssertEqual(draft.apiUsage.totalAPICalls, 2)

        let turn2Contents = calls[1].contents
        XCTAssertEqual(turn2Contents.count, 3) // [user prompt, model functionCall, user functionResponse]
        XCTAssertEqual(turn2Contents[1].role, "model")
        XCTAssertEqual(turn2Contents[1].parts.first?.thoughtSignature, "sig_turn_1_helium_high")
        XCTAssertEqual(turn2Contents[2].parts.first?.functionResponse?.name, "search_local_nutrition_db")
    }

    func testStrictVegetarianGuardrailAutoRemapsMeatAndResolvesLocalVegetarianNutrition() async throws {
        let (db, tempPath) = try makeTestDatabase()
        defer { try? FileManager.default.removeItem(atPath: tempPath) }

        // Simulate a model hallucinating a meat dish despite system instructions
        let meatHallucinationJSON = """
        {
          "mealSummary": "Indian Curry",
          "detectedContext": "restaurant",
          "components": [
            {
              "name": "Butter Chicken",
              "matchedFoodId": null,
              "quantity": 1,
              "unit": "bowl",
              "gramsEstimate": 200,
              "confidence": "medium",
              "assumptionNote": "Restaurant curry bowl",
              "fallbackPer100g": { "kcal": 180, "proteinG": 14, "carbsG": 6, "fatG": 11 },
              "alternatives": [
                { "name": "Chicken Tikka", "probability": 0.85, "matchedFoodId": null },
                { "name": "Paneer curry", "probability": 0.65, "matchedFoodId": null },
                { "name": "Soya chunks curry", "probability": 0.25, "matchedFoodId": null }
              ]
            }
          ]
        }
        """

        let mockGemini = MockGeminiAPI(
            responses: [
                GeminiGenerateResponse(
                    candidates: [GeminiCandidate(content: GeminiContent(role: "model", parts: [.text(meatHallucinationJSON)]))]
                )
            ]
        )
        let analyzer = GeminiMealAnalyzer(
            database: db,
            gemini: mockGemini,
            openFoodFacts: OpenFoodFactsClient(database: db),
            usda: USDAClient(database: db)
        )

        let draft = try await analyzer.analyzeMeal(
            MealAnalysisRequest(
                inputText: "orange creamy curry at Indian restaurant",
                rawImageData: nil,
                locationContext: ResolvedMealLocation(mealContext: .restaurant, countryCode: "CH", venueName: "Taj Palace"),
                profile: UserProfile(dietType: .ovoLactoVegetarian)
            )
        )

        XCTAssertEqual(draft.items.count, 1)
        let item = try XCTUnwrap(draft.items.first)
        // Chicken Tikka must be stripped from alternatives; Butter Chicken must remap to Paneer curry
        XCTAssertEqual(item.name, "Paneer curry")
        XCTAssertEqual(item.confidence, .low)
        XCTAssertTrue(item.assumptionNote?.contains("dietary guardrails") == true)
        XCTAssertFalse(item.alternatives.contains(where: { $0.name.lowercased().contains("chicken") }))
        if db.referenceDB != nil {
            // Auto-remapped vegetarian candidate resolves real INDB nutrition rather than butter chicken macros
            XCTAssertEqual(item.sourceType, .indb)
            XCTAssertGreaterThan(item.computedNutrition.macros.kcal, 100)
        }
    }

    func testMultimodalVisualMemoryInjectsReferenceThumbnailAndConfirmedLabels() async throws {
        let (db, tempPath) = try makeTestDatabase()
        defer { try? FileManager.default.removeItem(atPath: tempPath) }

        let tempPhotosDir = FileManager.default.temporaryDirectory.appendingPathComponent("visual_mem_\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempPhotosDir) }
        let photoStore = try MealPhotoStore(baseDirectory: tempPhotosDir)

        // 1. Seed a confirmed yesterday meal with thumbnail + embedding (e.g. pea protein chunks)
        let yesterdayPhoto = try XCTUnwrap(makeSolidImage(size: CGSize(width: 240, height: 240), color: .systemBrown).jpegData(compressionQuality: 0.8))
        let thumbFilename = try XCTUnwrap(photoStore.saveThumbnail(from: yesterdayPhoto, mealID: "meal_yesterday"))

        let peaPer100g = NutrientProfile(macros: MacroNutrients(kcal: 155, proteinG: 24, carbsG: 6, fatG: 3.5))
        let yesterdayMeal = MealLog(
            id: "meal_yesterday",
            dateKey: "2026-12-17",
            inputText: "Pea protein chunks with spices",
            imagePath: thumbFilename,
            mealContext: .homeCooked,
            locationCountry: "CH",
            items: [
                MealItem(
                    mealID: "meal_yesterday",
                    name: "Pea protein chunks",
                    quantity: 1,
                    unit: "pack",
                    gramsEquivalent: 160,
                    per100g: peaPer100g,
                    hasMicronutrientData: false,
                    sourceType: .curated
                )
            ],
            multimodalEmbedding: [0.92, 0.38, 0.08, 0.0]
        )
        try db.saveMeal(yesterdayMeal)

        // 2. Analyze today's photo with a highly similar embedding (> 0.78 threshold)
        let todayPhoto = try XCTUnwrap(makeSolidImage(size: CGSize(width: 300, height: 300), color: .systemBrown).jpegData(compressionQuality: 0.8))
        let responseJSON = """
        {
          "mealSummary": "Pea Protein Chunks",
          "detectedContext": "home_cooked",
          "components": [
            {
              "name": "Pea protein chunks",
              "matchedFoodId": null,
              "quantity": 1,
              "unit": "pack",
              "gramsEstimate": 160,
              "confidence": "high",
              "assumptionNote": "Matched visually with yesterday's confirmed pea protein chunks.",
              "fallbackPer100g": { "kcal": 155, "proteinG": 24, "carbsG": 6, "fatG": 3.5 },
              "alternatives": []
            }
          ]
        }
        """
        let mockGemini = MockGeminiAPI(
            responses: [
                GeminiGenerateResponse(
                    candidates: [GeminiCandidate(content: GeminiContent(role: "model", parts: [.text(responseJSON)]))]
                )
            ],
            embedding: [0.91, 0.39, 0.09, 0.0]
        )

        let analyzer = GeminiMealAnalyzer(
            database: db,
            gemini: mockGemini,
            openFoodFacts: OpenFoodFactsClient(database: db),
            usda: USDAClient(database: db),
            photoStore: photoStore
        )

        let draft = try await analyzer.analyzeMeal(
            MealAnalysisRequest(
                inputText: nil,
                rawImageData: todayPhoto,
                locationContext: ResolvedMealLocation(mealContext: .homeCooked, countryCode: "CH"),
                profile: UserProfile()
            )
        )

        XCTAssertEqual(draft.similarPastMeals.count, 1)
        XCTAssertEqual(draft.similarPastMeals.first?.meal.id, "meal_yesterday")

        // Verify Turn 1 sent BOTH the reference thumbnail JPEG and the new photo JPEG alongside confirmed labels
        let firstCall = try XCTUnwrap(mockGemini.recordedCalls.first)
        let userParts = try XCTUnwrap(firstCall.contents.first?.parts)
        let jpegParts = userParts.filter { $0.inlineData?.mimeType == "image/jpeg" }
        let allPromptText = userParts.compactMap { $0.text }.joined(separator: "\n")

        XCTAssertEqual(jpegParts.count, 2, "Expected 1 reference meal thumbnail + 1 new meal photo")
        XCTAssertTrue(allPromptText.contains("REFERENCE PHOTO #1"))
        XCTAssertTrue(allPromptText.contains("Pea protein chunks"))
        XCTAssertTrue(allPromptText.contains("NEW MEAL PHOTO TO ANALYZE"))
    }

    func testMealAnalysisPromptEnforcesTightEstimationAndSugarSaltRules() {
        let customProfile = UserProfile(
            dishwareCalibration: DishwareCalibration(katoriMl: 180, plateDiameterCm: 28, rotiDefaultGrams: 40)
        )
        let prompt = Prompts.mealAnalysisSystemInstruction(
            profile: customProfile,
            correctionRules: [],
            topStaples: []
        )

        // Cooked vs raw state rule
        XCTAssertTrue(prompt.contains("AS-EATEN state"))
        // Hidden fat, sugar, and salt anti-double-counting rules
        XCTAssertTrue(prompt.contains("Sugar & sweeteners"))
        XCTAssertTrue(prompt.contains("Salt & sodium"))
        XCTAssertTrue(prompt.contains("NEVER double-count"))
        // Structured portion estimation hierarchy & calibrated kitchenware anchors
        XCTAssertTrue(prompt.contains("Portion estimation evidence hierarchy"))
        XCTAssertTrue(prompt.contains("plate ≈ 28 cm"))
        XCTAssertTrue(prompt.contains("katori ≈ 180 ml"))
        XCTAssertTrue(prompt.contains("40 g"))
        // Schema includes oilRichness
        XCTAssertTrue(prompt.contains("\"oilRichness\""))
    }

    func testAnalyzerAppliesSuggestedOilRichnessToCookedDishesOnly() async throws {
        let (db, tempPath) = try makeTestDatabase()
        defer { try? FileManager.default.removeItem(atPath: tempPath) }

        // Turn 1: Lookup ChariTea Red from bundled curated DB (packaged beverage)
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
                                )
                            )
                        ]
                    )
                )
            ]
        )

        // Turn 2: Cooked restaurant curry ("rich"), light home dal ("light"), and packaged ChariTea ("rich" should be ignored!)
        let responseJSON = """
        {
          "mealSummary": "Restaurant Curry, Light Dal & ChariTea",
          "detectedContext": "restaurant",
          "components": [
            {
              "name": "Paneer Butter Masala",
              "matchedFoodId": null,
              "quantity": 1,
              "unit": "bowl",
              "gramsEstimate": 200,
              "oilRichness": "rich",
              "confidence": "medium",
              "assumptionNote": "Rich restaurant gravy with visible butter/cream sheen.",
              "fallbackPer100g": { "kcal": 150, "proteinG": 8, "carbsG": 10, "fatG": 9 },
              "alternatives": []
            },
            {
              "name": "Home-style Yellow Dal",
              "matchedFoodId": null,
              "quantity": 1,
              "unit": "katori",
              "gramsEstimate": 100,
              "oilRichness": "light",
              "confidence": "medium",
              "assumptionNote": "Light oil tadka.",
              "fallbackPer100g": { "kcal": 120, "proteinG": 6, "carbsG": 15, "fatG": 4 },
              "alternatives": []
            },
            {
              "name": "ChariTea Red (Organic Rooibos Iced Tea)",
              "matchedFoodId": "curated:charitea_red_330ml",
              "quantity": 1,
              "unit": "bottle",
              "gramsEstimate": 330,
              "oilRichness": "rich",
              "confidence": "high",
              "assumptionNote": "Standard 330 ml bottle.",
              "alternatives": []
            }
          ]
        }
        """
        let turn2 = GeminiGenerateResponse(
            candidates: [GeminiCandidate(content: GeminiContent(role: "model", parts: [.text(responseJSON)]))]
        )

        let mockGemini = MockGeminiAPI(responses: [turn1, turn2])
        let analyzer = GeminiMealAnalyzer(
            database: db,
            gemini: mockGemini,
            openFoodFacts: OpenFoodFactsClient(database: db),
            usda: USDAClient(database: db)
        )

        let draft = try await analyzer.analyzeMeal(
            MealAnalysisRequest(
                inputText: "paneer butter masala, light dal, charitea red bottle",
                rawImageData: nil,
                locationContext: ResolvedMealLocation(mealContext: .restaurant, countryCode: "CH"),
                profile: UserProfile()
            )
        )

        XCTAssertEqual(draft.items.count, 3)

        // 1. Rich restaurant curry: 200 g base (300 kcal, 18 g fat) + 8 g extra fat (+72 kcal) = 372 kcal, 26 g fat
        let richCurry = draft.items[0]
        XCTAssertEqual(richCurry.oilRichness, .rich)
        XCTAssertTrue(richCurry.isCookedDish)
        XCTAssertEqual(richCurry.computedNutrition.macros.fatG, 26.0, accuracy: 0.01)
        XCTAssertEqual(richCurry.computedNutrition.macros.kcal, 372.0, accuracy: 0.01)

        // 2. Light oil dal: 100 g base (120 kcal, 4 g fat) - 15% fat (-0.6 g fat, -5.4 kcal) = 114.6 kcal, 3.4 g fat
        let lightDal = draft.items[1]
        XCTAssertEqual(lightDal.oilRichness, .light)
        XCTAssertTrue(lightDal.isCookedDish)
        XCTAssertEqual(lightDal.computedNutrition.macros.fatG, 3.4, accuracy: 0.01)
        XCTAssertEqual(lightDal.computedNutrition.macros.kcal, 114.6, accuracy: 0.01)

        // 3. Packaged ChariTea Red: forced to .normal and exempt from oil adjustment (59.4 kcal, 0 g fat)
        let tea = draft.items[2]
        XCTAssertEqual(tea.oilRichness, .normal)
        XCTAssertFalse(tea.isCookedDish)
        XCTAssertEqual(tea.computedNutrition.macros.kcal, 59.4, accuracy: 0.05)
        XCTAssertEqual(tea.computedNutrition.macros.fatG, 0.0, accuracy: 0.01)
    }

    func testAnalyzeMealEmitsOrderedLiveProgressStages() async throws {
        let (db, tempPath) = try makeTestDatabase()
        defer { try? FileManager.default.removeItem(atPath: tempPath) }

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
                                )
                            )
                        ]
                    )
                )
            ]
        )
        let finalJSON = """
        {
          "mealSummary": "ChariTea Red",
          "detectedContext": "packaged",
          "components": [
            {
              "name": "ChariTea Red (Organic Rooibos Iced Tea)",
              "matchedFoodId": "curated:charitea_red_330ml",
              "quantity": 1,
              "unit": "bottle",
              "gramsEstimate": 330,
              "confidence": "high",
              "assumptionNote": "Standard 330 ml bottle.",
              "alternatives": []
            }
          ]
        }
        """
        let turn2 = GeminiGenerateResponse(
            candidates: [GeminiCandidate(content: GeminiContent(role: "model", parts: [.text(finalJSON)]))]
        )

        let mockGemini = MockGeminiAPI(responses: [turn1, turn2])
        let analyzer = GeminiMealAnalyzer(
            database: db,
            gemini: mockGemini,
            openFoodFacts: OpenFoodFactsClient(database: db),
            usda: USDAClient(database: db)
        )

        final class ProgressRecorder: @unchecked Sendable {
            private let lock = NSLock()
            var events: [MealAnalysisProgress] = []
            func append(_ e: MealAnalysisProgress) {
                lock.lock()
                events.append(e)
                lock.unlock()
            }
        }
        let recorder = ProgressRecorder()

        _ = try await analyzer.analyzeMeal(
            MealAnalysisRequest(
                inputText: "charitea red bottle",
                rawImageData: nil,
                locationContext: ResolvedMealLocation(mealContext: .packaged, countryCode: "CH"),
                profile: UserProfile()
            ),
            onProgress: { recorder.append($0) }
        )

        let stages = recorder.events.map(\.stage)
        XCTAssertEqual(stages.first, .preparingMemory)
        XCTAssertTrue(stages.contains(.identifyingComponents))
        XCTAssertTrue(stages.contains(.lookingUpNutrition))
        XCTAssertEqual(stages.last, .calculatingNutrition)

        let lookupEvent = try XCTUnwrap(recorder.events.first(where: { $0.stage == .lookingUpNutrition }))
        XCTAssertEqual(lookupEvent.title, "Searching Indian & Swiss Nutrition DB")
        XCTAssertEqual(lookupEvent.detail, "\"charitea red\"")
    }

    func testAnalyzeMealReusesPersonalStapleInstantlyWithZeroGeminiCalls() async throws {
        let (db, tempPath) = try makeTestDatabase()
        defer { try? FileManager.default.removeItem(atPath: tempPath) }

        let peaPer100g = NutrientProfile(macros: MacroNutrients(kcal: 155, proteinG: 24, carbsG: 6, fatG: 3.5))
        let staple = PersonalStaple(
            id: "staple_pea_protein",
            canonicalName: "Pea protein chunks",
            aliases: ["pea chunks"],
            usualContext: .homeCooked,
            defaultQuantity: 160,
            defaultUnit: "g",
            defaultGrams: 160,
            per100g: peaPer100g,
            hasMicronutrients: false,
            usageCount: 4
        )
        try db.upsertPersonalStaple(staple)

        // MockGeminiAPI has ZERO responses — if Gemini were called, it would throw!
        let mockGemini = MockGeminiAPI(responses: [])
        let analyzer = GeminiMealAnalyzer(
            database: db,
            gemini: mockGemini,
            openFoodFacts: OpenFoodFactsClient(database: db),
            usda: USDAClient(database: db)
        )

        // 1. Exact alias match uses usual 160 g portion with 0 API calls
        let exactDraft = try await analyzer.analyzeMeal(
            MealAnalysisRequest(
                inputText: "pea chunks",
                rawImageData: nil,
                locationContext: ResolvedMealLocation(mealContext: .homeCooked, countryCode: "CH"),
                profile: UserProfile()
            )
        )
        XCTAssertTrue(mockGemini.recordedCalls.isEmpty)
        XCTAssertEqual(exactDraft.items.count, 1)
        XCTAssertEqual(exactDraft.items[0].gramsEquivalent, 160, accuracy: 0.01)
        XCTAssertEqual(exactDraft.items[0].computedNutrition.macros.kcal, 248.0, accuracy: 0.1)
        XCTAssertTrue(exactDraft.toolTrace.first?.contains("local_memory_fast_path") == true)

        // 2. Explicit quantity prefix ("200g pea protein chunks") scales deterministically with 0 API calls
        let scaledDraft = try await analyzer.analyzeMeal(
            MealAnalysisRequest(
                inputText: "200g pea protein chunks",
                rawImageData: nil,
                locationContext: ResolvedMealLocation(mealContext: .homeCooked, countryCode: "CH"),
                profile: UserProfile()
            )
        )
        XCTAssertTrue(mockGemini.recordedCalls.isEmpty)
        XCTAssertEqual(scaledDraft.items.count, 1)
        XCTAssertEqual(scaledDraft.items[0].gramsEquivalent, 200, accuracy: 0.01)
        XCTAssertEqual(scaledDraft.items[0].computedNutrition.macros.kcal, 310.0, accuracy: 0.1)
        XCTAssertEqual(scaledDraft.items[0].sourceType, .personalStaple)
    }

    func testAnalyzeMealReusesLoggedMealInSameContextAndCallsGeminiWhenContextChanges() async throws {
        let (db, tempPath) = try makeTestDatabase()
        defer { try? FileManager.default.removeItem(atPath: tempPath) }

        let rotiPer100g = NutrientProfile(macros: MacroNutrients(kcal: 297, proteinG: 9.8, carbsG: 56.0, fatG: 3.7))
        let dalPer100g = NutrientProfile(macros: MacroNutrients(kcal: 118, proteinG: 6.2, carbsG: 14.5, fatG: 3.8))
        let homeMeal = MealLog(
            id: "meal_home_dal_roti",
            dateKey: "2026-12-20",
            inputText: "2 rotis and 1 katori dal tadka",
            mealContext: .homeCooked,
            locationCountry: "CH",
            items: [
                MealItem(
                    mealID: "meal_home_dal_roti",
                    name: "Whole Wheat Roti",
                    quantity: 2,
                    unit: "roti",
                    gramsEquivalent: 70,
                    per100g: rotiPer100g,
                    hasMicronutrientData: false,
                    sourceType: .indb
                ),
                MealItem(
                    mealID: "meal_home_dal_roti",
                    name: "Dal Tadka",
                    quantity: 1,
                    unit: "katori",
                    gramsEquivalent: 150,
                    per100g: dalPer100g,
                    hasMicronutrientData: false,
                    sourceType: .indb
                )
            ]
        )
        try db.saveMeal(homeMeal)

        let restaurantJSON = """
        {
          "mealSummary": "Restaurant Dal & Rotis",
          "detectedContext": "restaurant",
          "components": [
            {
              "name": "Restaurant Dal Tadka",
              "matchedFoodId": null,
              "quantity": 1,
              "unit": "bowl",
              "gramsEstimate": 220,
              "oilRichness": "rich",
              "confidence": "medium",
              "assumptionNote": "Restaurant portion with extra ghee/butter.",
              "fallbackPer100g": { "kcal": 145, "proteinG": 6, "carbsG": 14, "fatG": 7 },
              "alternatives": []
            }
          ]
        }
        """
        let mockGemini = MockGeminiAPI(
            responses: [
                GeminiGenerateResponse(
                    candidates: [GeminiCandidate(content: GeminiContent(role: "model", parts: [.text(restaurantJSON)]))]
                )
            ]
        )
        let analyzer = GeminiMealAnalyzer(
            database: db,
            gemini: mockGemini,
            openFoodFacts: OpenFoodFactsClient(database: db),
            usda: USDAClient(database: db)
        )

        // 1. Same context (Home) -> reuses previously logged 2-item meal instantly with 0 Gemini calls
        let reusedDraft = try await analyzer.analyzeMeal(
            MealAnalysisRequest(
                inputText: "2 rotis and 1 katori dal tadka",
                rawImageData: nil,
                locationContext: ResolvedMealLocation(mealContext: .homeCooked, countryCode: "CH"),
                profile: UserProfile()
            )
        )
        XCTAssertTrue(mockGemini.recordedCalls.isEmpty)
        XCTAssertEqual(reusedDraft.items.count, 2)
        XCTAssertEqual(reusedDraft.totalMacros.kcal, homeMeal.totalMacros.kcal, accuracy: 0.1)
        XCTAssertTrue(reusedDraft.toolTrace.first?.contains("local_memory_fast_path") == true)

        // 2. Different context (Restaurant) -> MUST call Gemini because restaurant portions/oil differ from home-cooked!
        let restaurantDraft = try await analyzer.analyzeMeal(
            MealAnalysisRequest(
                inputText: "2 rotis and 1 katori dal tadka",
                rawImageData: nil,
                locationContext: ResolvedMealLocation(mealContext: .restaurant, countryCode: "CH"),
                profile: UserProfile()
            )
        )
        XCTAssertEqual(mockGemini.recordedCalls.count, 1)
        XCTAssertEqual(restaurantDraft.mealContext, .restaurant)
        XCTAssertEqual(restaurantDraft.items.first?.oilRichness, .rich)
    }

    func testAnalyzeMealRecoversFromMalformedFunctionCallWithCleanJSONFinalization() async throws {
        let (db, tempPath) = try makeTestDatabase()
        defer { try? FileManager.default.removeItem(atPath: tempPath) }

        // Turn 1: Valid tool call populating resolvedCatalog with ChariTea Red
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
                                thoughtSignature: "sig_1"
                            )
                        ]
                    )
                )
            ]
        )

        // Turn 2: Simulate Gemini returning empty parts + MALFORMED_FUNCTION_CALL (previously threw "Model returned no final meal JSON.")
        let turn2 = GeminiGenerateResponse(
            candidates: [
                GeminiCandidate(
                    content: GeminiContent(role: "model", parts: []),
                    finishReason: "MALFORMED_FUNCTION_CALL"
                )
            ]
        )

        // Turn 3: Clean tool-free JSON finalization turn returns valid structured JSON
        let finalJSON = """
        {
          "mealSummary": "ChariTea Red",
          "detectedContext": "packaged",
          "components": [
            {
              "name": "ChariTea Red (Organic Rooibos Iced Tea)",
              "matchedFoodId": "curated:charitea_red_330ml",
              "quantity": 1,
              "unit": "bottle",
              "gramsEstimate": 330,
              "confidence": "high",
              "assumptionNote": "Standard 330 ml bottle.",
              "alternatives": []
            }
          ]
        }
        """
        let turn3 = GeminiGenerateResponse(
            candidates: [GeminiCandidate(content: GeminiContent(role: "model", parts: [.text(finalJSON)]))]
        )

        let mockGemini = MockGeminiAPI(responses: [turn1, turn2, turn3])
        let analyzer = GeminiMealAnalyzer(
            database: db,
            gemini: mockGemini,
            openFoodFacts: OpenFoodFactsClient(database: db),
            usda: USDAClient(database: db)
        )

        let draft = try await analyzer.analyzeMeal(
            MealAnalysisRequest(
                inputText: "charitea red bottle",
                rawImageData: nil,
                locationContext: ResolvedMealLocation(mealContext: .packaged, countryCode: "CH"),
                profile: UserProfile()
            )
        )

        XCTAssertEqual(draft.items.count, 1)
        XCTAssertEqual(draft.items[0].matchedFoodID, "curated:charitea_red_330ml")
        XCTAssertEqual(draft.items[0].computedNutrition.macros.kcal, 59.4, accuracy: 0.05)
        XCTAssertTrue(draft.toolTrace.contains("finalization_json_synthesis"))

        // Verify Turn 3 was a clean, tool-free JSON-enforced request carrying the resolved catalog ID
        XCTAssertEqual(mockGemini.recordedCalls.count, 3)
        let recoveryCall = mockGemini.recordedCalls[2]
        XCTAssertNil(recoveryCall.tools)
        XCTAssertEqual(recoveryCall.generationConfig.responseMimeType, "application/json")
        XCTAssertEqual(recoveryCall.contents.count, 1)
        let recoveryPrompt = recoveryCall.contents[0].parts.compactMap(\.text).joined(separator: "\n")
        XCTAssertTrue(recoveryPrompt.contains("curated:charitea_red_330ml"))
    }

    func testAnalyzeMealRecoversWhenMaxToolCallRoundsExhausted() async throws {
        let (db, tempPath) = try makeTestDatabase()
        defer { try? FileManager.default.removeItem(atPath: tempPath) }

        let toolTurn = GeminiGenerateResponse(
            candidates: [
                GeminiCandidate(
                    content: GeminiContent(
                        role: "model",
                        parts: [
                            GeminiPart(
                                functionCall: GeminiFunctionCall(
                                    name: GeminiMealAnalyzer.ToolName.searchLocalNutritionDB.rawValue,
                                    args: ["query": .string("tofu curry rice")]
                                )
                            )
                        ]
                    )
                )
            ]
        )

        let finalJSON = """
        {
          "mealSummary": "Miss Miu Tofu Curry Bowl",
          "detectedContext": "restaurant",
          "components": [
            {
              "name": "Yellow Coconut Curry with Tofu & Rice",
              "matchedFoodId": null,
              "quantity": 1,
              "unit": "bowl",
              "gramsEstimate": 420,
              "oilRichness": "rich",
              "confidence": "medium",
              "assumptionNote": "Restaurant curry bowl with tofu, peas, rice, and cucumber.",
              "fallbackPer100g": { "kcal": 155, "proteinG": 6.5, "carbsG": 18, "fatG": 6.5 },
              "alternatives": []
            }
          ]
        }
        """
        let finalTurn = GeminiGenerateResponse(
            candidates: [GeminiCandidate(content: GeminiContent(role: "model", parts: [.text(finalJSON)]))]
        )

        // Simulate model calling tools for ALL maxToolCallRounds, then succeeding via clean JSON finalization
        let responses = Array(repeating: toolTurn, count: AppConfig.Agent.maxToolCallRounds) + [finalTurn]
        let mockGemini = MockGeminiAPI(responses: responses)
        let analyzer = GeminiMealAnalyzer(
            database: db,
            gemini: mockGemini,
            openFoodFacts: OpenFoodFactsClient(database: db),
            usda: USDAClient(database: db)
        )

        let draft = try await analyzer.analyzeMeal(
            MealAnalysisRequest(
                inputText: nil,
                rawImageData: makeSolidImage(size: CGSize(width: 240, height: 240), color: .systemYellow).jpegData(compressionQuality: 0.8),
                locationContext: ResolvedMealLocation(mealContext: .restaurant, countryCode: "CH", venueName: "Miss Miu Zürich Europaallee"),
                profile: UserProfile()
            )
        )

        XCTAssertEqual(mockGemini.recordedCalls.count, AppConfig.Agent.maxToolCallRounds + 1)
        // Every tool round kept tools attached; only the clean finalization turn set tools=nil & responseMimeType=application/json
        for roundIdx in 0..<AppConfig.Agent.maxToolCallRounds {
            XCTAssertNotNil(mockGemini.recordedCalls[roundIdx].tools)
        }
        let finalCall = try XCTUnwrap(mockGemini.recordedCalls.last)
        XCTAssertNil(finalCall.tools)
        XCTAssertEqual(finalCall.generationConfig.responseMimeType, "application/json")
        XCTAssertEqual(draft.summary, "Miss Miu Tofu Curry Bowl")
        XCTAssertEqual(draft.items.count, 1)
        XCTAssertTrue(draft.toolTrace.contains("finalization_json_synthesis"))
    }

    func testGeminiGenerateResponseFiltersThoughtPartsAndHandlesMissingParts() throws {
        let thoughtAndAnswerJSON = """
        {
          "candidates": [
            {
              "finishReason": "STOP",
              "content": {
                "role": "model",
                "parts": [
                  { "text": "Let me think step by step about the curry...", "thought": true },
                  { "text": "{\\"mealSummary\\": \\"Tofu Bowl\\", \\"components\\": []}" }
                ]
              }
            }
          ]
        }
        """
        let decoded1 = try JSONDecoder().decode(GeminiGenerateResponse.self, from: Data(thoughtAndAnswerJSON.utf8))
        XCTAssertEqual(decoded1.firstFinishReason, "STOP")
        XCTAssertEqual(decoded1.firstText, "{\"mealSummary\": \"Tofu Bowl\", \"components\": []}")

        // Omitted `parts` (e.g. MALFORMED_FUNCTION_CALL) must decode safely instead of throwing
        let missingPartsJSON = """
        {
          "candidates": [
            {
              "finishReason": "MALFORMED_FUNCTION_CALL",
              "finishMessage": "Malformed function call payload",
              "content": { "role": "model" }
            }
          ]
        }
        """
        let decoded2 = try JSONDecoder().decode(GeminiGenerateResponse.self, from: Data(missingPartsJSON.utf8))
        XCTAssertEqual(decoded2.firstFinishReason, "MALFORMED_FUNCTION_CALL")
        XCTAssertEqual(decoded2.firstFinishMessage, "Malformed function call payload")
        XCTAssertTrue(decoded2.firstFunctionCalls.isEmpty)
        XCTAssertNil(decoded2.firstText)
    }

    // MARK: - 5. Home-Cooked Context Fidelity & Interactive Context Recalculation

    func testHomeCookedContextLockedAndReplacesRestaurantStylePalakPaneerWithINDBHomeRecipe() async throws {
        let (db, tempPath) = try makeTestDatabase()
        defer { try? FileManager.default.removeItem(atPath: tempPath) }

        // Simulate Gemini ignoring Home-cooked and returning a restaurant-style dish + rich oil
        let restaurantLeakJSON = """
        {
          "mealSummary": "Palak Paneer & Roti",
          "detectedContext": "restaurant",
          "components": [
            {
              "name": "Palak paneer (restaurant style)",
              "matchedFoodId": null,
              "quantity": 1,
              "unit": "bowl",
              "gramsEstimate": 250,
              "oilRichness": "rich",
              "confidence": "medium",
              "assumptionNote": "Restaurant-style spinach paneer curry.",
              "fallbackPer100g": { "kcal": 175, "proteinG": 7.0, "carbsG": 6.0, "fatG": 13.0 },
              "alternatives": []
            }
          ]
        }
        """
        let mockGemini = MockGeminiAPI(
            responses: [
                GeminiGenerateResponse(
                    candidates: [GeminiCandidate(content: GeminiContent(role: "model", parts: [.text(restaurantLeakJSON)]))]
                )
            ]
        )
        let analyzer = GeminiMealAnalyzer(
            database: db,
            gemini: mockGemini,
            openFoodFacts: OpenFoodFactsClient(database: db),
            usda: USDAClient(database: db)
        )

        let draft = try await analyzer.analyzeMeal(
            MealAnalysisRequest(
                inputText: "palak paneer",
                rawImageData: nil,
                locationContext: ResolvedMealLocation(mealContext: .homeCooked, countryCode: "CH", venueName: "Nearby Restaurant"),
                profile: UserProfile(),
                isContextUserSelected: true
            )
        )

        // 1. User-selected Home-cooked must remain locked and drop stale restaurant venue
        XCTAssertEqual(draft.mealContext, .homeCooked)
        XCTAssertNil(draft.venueName)

        // 2. Restaurant-style Palak Paneer must be replaced with bundled INDB home-cooked recipe
        XCTAssertEqual(draft.items.count, 1)
        let item = try XCTUnwrap(draft.items.first)
        XCTAssertEqual(item.matchedFoodID, "indb:ASC215")
        XCTAssertEqual(item.sourceType, .indb)
        XCTAssertEqual(item.oilRichness, .normal)
        XCTAssertFalse(item.name.lowercased().contains("restaurant"))
        XCTAssertTrue(item.hasMicronutrientData)
        // 250g * 4.763g fat/100g ≈ 11.9g fat (instead of 29-42g restaurant fat!)
        XCTAssertEqual(item.computedNutrition.macros.fatG, 11.91, accuracy: 0.2)

        // 3. Prompt must explicitly communicate strict user-selected Home-cooked fidelity
        let promptSent = mockGemini.recordedCalls.first?.contents.first?.parts.compactMap(\.text).joined(separator: "\n") ?? ""
        XCTAssertTrue(promptSent.contains("USER-SELECTED — STRICT"))
        XCTAssertTrue(promptSent.contains("Home-cooked fidelity"))
    }

    func testApplyMealContextChangeRecalculatesCaloriesAndSwapsRestaurantStyleToHomeRecipe() throws {
        let (db, tempPath) = try makeTestDatabase()
        defer { try? FileManager.default.removeItem(atPath: tempPath) }

        let restaurantPalak = MealDraftItem(
            name: "Palak paneer (restaurant style)",
            matchedFoodID: "web:palak_restaurant",
            quantity: 1,
            unit: "bowl",
            gramsEquivalent: 250,
            per100g: NutrientProfile(
                macros: MacroNutrients(kcal: 165, proteinG: 7.0, carbsG: 6.5, fatG: 11.6, fiberG: 2.0)
            ),
            oilRichness: .normal,
            isCookedDish: true,
            hasMicronutrientData: false,
            sourceType: .webGrounded
        )
        let richRoti = MealDraftItem(
            name: "Whole wheat roti",
            matchedFoodID: "indb:roti",
            quantity: 2,
            unit: "roti",
            gramsEquivalent: 70,
            per100g: NutrientProfile(
                macros: MacroNutrients(kcal: 297, proteinG: 9.8, carbsG: 56.0, fatG: 1.5, fiberG: 7.0)
            ),
            oilRichness: .rich,
            isCookedDish: true,
            hasMicronutrientData: true,
            sourceType: .indb
        )
        let packagedTea = MealDraftItem(
            name: "ChariTea Red",
            matchedFoodID: "curated:charitea_red_330ml",
            quantity: 1,
            unit: "bottle",
            gramsEquivalent: 330,
            per100g: NutrientProfile(macros: MacroNutrients(kcal: 18, carbsG: 4.3, sugarG: 4.3)),
            oilRichness: .normal,
            isCookedDish: false,
            hasMicronutrientData: false,
            sourceType: .curated
        )

        var draft = MealDraft(
            summary: "Palak Paneer & Roti",
            mealContext: .restaurant,
            venueName: "Indian Palace",
            locationCountry: "CH",
            items: [restaurantPalak, richRoti, packagedTea]
        )

        // Initial restaurant fat: 29.0g (palak) + 3.85g (rich roti) + 0g (tea) = 32.85g
        XCTAssertEqual(draft.items[0].computedNutrition.macros.fatG, 29.0, accuracy: 0.05)

        let homeResult = draft.applyMealContextChange(to: .homeCooked) { dishQuery in
            let matches = (try? db.searchReferenceFoods(
                query: dishQuery,
                countryPriority: "CH",
                dietType: .ovoLactoVegetarian,
                limit: 8
            )) ?? []
            return matches.first(where: {
                MealMathCalculator.isReliableHomeRecipeMatch(dishName: dishQuery, candidate: $0)
            })
        }

        XCTAssertEqual(draft.mealContext, .homeCooked)
        XCTAssertNil(draft.venueName)
        XCTAssertEqual(draft.items[0].matchedFoodID, "indb:ASC215")
        XCTAssertEqual(draft.items[0].sourceType, .indb)
        XCTAssertEqual(draft.items[0].oilRichness, .normal)
        XCTAssertEqual(draft.items[0].computedNutrition.macros.fatG, 11.91, accuracy: 0.2)
        XCTAssertEqual(draft.items[1].oilRichness, .normal)
        // Packaged drink stays completely unchanged
        XCTAssertEqual(draft.items[2].computedNutrition.macros.kcal, 59.4, accuracy: 0.05)
        XCTAssertEqual(draft.items[2].computedNutrition.macros.fatG, 0.0, accuracy: 0.01)
        XCTAssertLessThan(homeResult.kcalDelta, -200)
        XCTAssertLessThan(homeResult.fatDeltaG, -18)
        XCTAssertTrue(homeResult.summaryMessage?.contains("Home-cooked") == true)
        XCTAssertEqual(homeResult.swappedToHomeRecipeNames.count, 1)

        // Switching back Home-cooked -> Restaurant boosts cooked dishes to .rich while leaving packaged tea untouched
        let homeKcal = draft.totalMacros.kcal
        let restResult = draft.applyMealContextChange(to: .restaurant)
        XCTAssertEqual(draft.mealContext, .restaurant)
        XCTAssertEqual(draft.items[0].oilRichness, .rich)
        XCTAssertEqual(draft.items[1].oilRichness, .rich)
        XCTAssertEqual(draft.items[2].computedNutrition.macros.kcal, 59.4, accuracy: 0.05)
        XCTAssertGreaterThan(restResult.kcalDelta, 100)
        XCTAssertGreaterThan(draft.totalMacros.kcal, homeKcal + 100)

        // Switching Restaurant -> Home-cooked returns cleanly back to the exact home-cooked total
        _ = draft.applyMealContextChange(to: .homeCooked)
        XCTAssertEqual(draft.totalMacros.kcal, homeKcal, accuracy: 0.05)
    }

    func testHomeRecipeMatchGuardRejectsKoftaAndStripsRestaurantSuffixes() throws {
        XCTAssertEqual(
            MealMathCalculator.strippingRestaurantStyleSuffix(from: "Palak paneer (restaurant style)"),
            "Palak paneer"
        )
        XCTAssertEqual(
            MealMathCalculator.strippingRestaurantStyleSuffix(from: "Dal Makhani - Dhaba Style"),
            "Dal Makhani"
        )
        XCTAssertEqual(
            MealMathCalculator.strippingRestaurantStyleSuffix(from: "Paneer Tikka Masala (Takeaway)"),
            "Paneer Tikka Masala"
        )

        let (db, tempPath) = try makeTestDatabase()
        defer { try? FileManager.default.removeItem(atPath: tempPath) }

        let candidates = try db.searchReferenceFoods(
            query: "Palak paneer",
            countryPriority: "CH",
            dietType: .ovoLactoVegetarian,
            limit: 8
        )
        let homePalak = try XCTUnwrap(candidates.first(where: { $0.id == "indb:ASC215" }))
        let koftaPalak = try XCTUnwrap(candidates.first(where: { $0.id == "indb:ASC206" }))

        XCTAssertTrue(MealMathCalculator.isReliableHomeRecipeMatch(dishName: "Palak paneer", candidate: homePalak))
        XCTAssertFalse(MealMathCalculator.isReliableHomeRecipeMatch(dishName: "Palak paneer", candidate: koftaPalak))
    }

    // MARK: - 6. API Cost Optimization, Web Budget Cap & Usage Tracking

    func testWebLookupShortCircuitsLocalDBEnforcesMealCapAndTracksAPIUsage() async throws {
        let (db, tempPath) = try makeTestDatabase()
        defer { try? FileManager.default.removeItem(atPath: tempPath) }

        // Turn 1: Model attempts 4 lookup_web_nutrition calls in one batch:
        //   1. "palak paneer" -> should short-circuit to bundled INDB (0 API calls!)
        //   2. "Migros V-Love lentil burger" -> web call #1 (capped to .low thinking)
        //   3. "Coop Karma falafel wrap" -> web call #2 (reaches maxWebLookupsPerMeal = 2)
        //   4. "Alnatura pumpkin oat bar" -> blocked by per-meal budget cap (0 API calls!)
        let turn1 = GeminiGenerateResponse(
            candidates: [
                GeminiCandidate(
                    content: GeminiContent(
                        role: "model",
                        parts: [
                            GeminiPart(functionCall: GeminiFunctionCall(
                                name: GeminiMealAnalyzer.ToolName.lookupWebNutrition.rawValue,
                                args: ["query": .string("palak paneer"), "country": .string("CH")]
                            )),
                            GeminiPart(functionCall: GeminiFunctionCall(
                                name: GeminiMealAnalyzer.ToolName.lookupWebNutrition.rawValue,
                                args: ["query": .string("Migros V-Love lentil burger"), "country": .string("CH")]
                            )),
                            GeminiPart(functionCall: GeminiFunctionCall(
                                name: GeminiMealAnalyzer.ToolName.lookupWebNutrition.rawValue,
                                args: ["query": .string("Coop Karma falafel wrap"), "country": .string("CH")]
                            )),
                            GeminiPart(functionCall: GeminiFunctionCall(
                                name: GeminiMealAnalyzer.ToolName.lookupWebNutrition.rawValue,
                                args: ["query": .string("Alnatura pumpkin oat bar"), "country": .string("CH")]
                            ))
                        ]
                    )
                )
            ],
            usageMetadata: GeminiUsageMetadata(
                promptTokenCount: 1200,
                candidatesTokenCount: 150,
                thoughtsTokenCount: 400,
                totalTokenCount: 1750
            )
        )

        let finalJSON = """
        {
          "mealSummary": "Palak Paneer & V-Love Burger",
          "detectedContext": "home_cooked",
          "components": [
            {
              "name": "Spinach paneer (Palak paneer)",
              "matchedFoodId": "indb:ASC215",
              "quantity": 1,
              "unit": "bowl",
              "gramsEstimate": 200,
              "oilRichness": "normal",
              "confidence": "high",
              "assumptionNote": "Matched from bundled INDB.",
              "alternatives": []
            }
          ]
        }
        """
        let turn2 = GeminiGenerateResponse(
            candidates: [GeminiCandidate(content: GeminiContent(role: "model", parts: [.text(finalJSON)]))],
            usageMetadata: GeminiUsageMetadata(
                promptTokenCount: 1600,
                candidatesTokenCount: 120,
                thoughtsTokenCount: 80,
                totalTokenCount: 1800
            )
        )

        let mockGemini = MockGeminiAPI(
            responses: [turn1, turn2],
            webLookupHandler: { query, country, _ in
                let item = ReferenceFoodItem(
                    id: "web:\(query.lowercased().replacingOccurrences(of: " ", with: "_"))",
                    source: .webGrounded,
                    name: query,
                    category: .webGrounded,
                    country: country,
                    dietFlag: .vegan,
                    per100g: NutrientProfile(macros: MacroNutrients(kcal: 210, proteinG: 12, carbsG: 18, fatG: 9))
                )
                return GroundedNutritionResult(
                    item: item,
                    usage: GeminiUsageMetadata(promptTokenCount: 300, candidatesTokenCount: 90, thoughtsTokenCount: 50, totalTokenCount: 440),
                    wasCacheHit: false
                )
            }
        )

        let analyzer = GeminiMealAnalyzer(
            database: db,
            gemini: mockGemini,
            openFoodFacts: OpenFoodFactsClient(database: db),
            usda: USDAClient(database: db)
        )

        // Even if the user saved `.high` thinking in Profile, follow-up rounds & web lookups must cap to `.low`
        let highProfile = UserProfile(thinkingLevel: .high)
        let draft = try await analyzer.analyzeMeal(
            MealAnalysisRequest(
                inputText: "palak paneer and burger",
                rawImageData: nil,
                locationContext: ResolvedMealLocation(mealContext: .homeCooked, countryCode: "CH"),
                profile: highProfile,
                isContextUserSelected: true
            )
        )

        // 1. Only 2 actual web lookup calls happened (palak paneer served from local DB, 4th call capped)
        XCTAssertEqual(mockGemini.recordedWebLookups.count, AppConfig.Agent.maxWebLookupsPerMeal)
        XCTAssertEqual(mockGemini.recordedWebLookups.map(\.query), ["Migros V-Love lentil burger", "Coop Karma falafel wrap"])
        XCTAssertTrue(mockGemini.recordedWebLookups.allSatisfy { $0.thinkingLevel == .low })

        // 2. Round 0 honored .high, Round 1 stepped down to .low; 0 embeddings for text-only log
        XCTAssertEqual(mockGemini.recordedCalls.count, 2)
        XCTAssertEqual(mockGemini.recordedCalls[0].generationConfig.thinkingConfig?.thinkingLevel, .high)
        XCTAssertEqual(mockGemini.recordedCalls[1].generationConfig.thinkingConfig?.thinkingLevel, .low)
        XCTAssertEqual(mockGemini.embedCallCount, 0)

        // 3. Tool trace clearly records local DB short-circuit and budget cap
        XCTAssertTrue(draft.toolTrace.contains(where: { $0.contains("local_db_hit(0 API calls)") }))
        XCTAssertTrue(draft.toolTrace.contains(where: { $0.contains("skipped(web budget cap)") }))

        // 4. API usage accounting aggregates generate calls, web calls, input tokens, and billed output+thought tokens
        XCTAssertEqual(draft.apiUsage.generateCallCount, 2)
        XCTAssertEqual(draft.apiUsage.webSearchCallCount, 2)
        XCTAssertEqual(draft.apiUsage.embeddingCallCount, 0)
        XCTAssertEqual(draft.apiUsage.totalAPICalls, 4)
        XCTAssertEqual(draft.apiUsage.promptTokens, 1200 + 1600 + 300 + 300)
        XCTAssertEqual(draft.apiUsage.outputTokens, (150 + 400) + (120 + 80) + (90 + 50) + (90 + 50))
        XCTAssertEqual(draft.apiUsage.thoughtTokens, 400 + 80 + 50 + 50)
        XCTAssertTrue(draft.apiUsage.compactBadgeLabel.contains("4 API calls"))
    }

    func testGeminiUsageMetadataDecodingAndWebCacheKeyNormalization() throws {
        let json = """
        {
          "candidates": [
            {
              "finishReason": "STOP",
              "content": { "role": "model", "parts": [{ "text": "OK" }] }
            }
          ],
          "usageMetadata": {
            "promptTokenCount": 980,
            "candidatesTokenCount": 42,
            "thoughtsTokenCount": 310,
            "totalTokenCount": 1332
          }
        }
        """
        let decoded = try JSONDecoder().decode(GeminiGenerateResponse.self, from: Data(json.utf8))
        let usage = try XCTUnwrap(decoded.usageMetadata)
        XCTAssertEqual(usage.promptTokenCount, 980)
        XCTAssertEqual(usage.candidatesTokenCount, 42)
        XCTAssertEqual(usage.thoughtsTokenCount, 310)
        XCTAssertEqual(usage.billedOutputTokens, 352)

        // Normalized web cache keys collapse punctuation & filler nutrition query words
        let keyA = GeminiClient.normalizedWebCacheKey(query: "ChariTea Red 330ml nutrition facts", country: "ch")
        let keyB = GeminiClient.normalizedWebCacheKey(query: "charitea-red 330ml calories per 100ml!", country: "CH")
        XCTAssertEqual(keyA, "web:CH:charitea red 330ml")
        XCTAssertEqual(keyA, keyB)
    }
}

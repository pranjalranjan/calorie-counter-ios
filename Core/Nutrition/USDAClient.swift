import Foundation

/// Fallback client for USDA FoodData Central (Foundation / SR Legacy / FNDDS foods),
/// providing detailed macro & micronutrient coverage for generic whole ingredients.
public final class USDAClient: Sendable {
    private let session: URLSession
    private let keychain: KeychainService
    private let database: AppDatabase?

    public init(
        session: URLSession = .shared,
        keychain: KeychainService = KeychainService(),
        database: AppDatabase? = nil
    ) {
        self.session = session
        self.keychain = keychain
        self.database = database
    }

    public func search(
        query: String,
        dietType: DietaryType = AppConfig.Defaults.dietType,
        limit: Int = 6
    ) async throws -> [ReferenceFoodItem] {
        let normalized = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalized.isEmpty else { return [] }

        let cacheKey = "usda:\(normalized.lowercased())"
        if let cached = try? database?.loadCachedFoods(cacheKey: cacheKey) {
            return cached.filter { dietType.allows($0.dietFlag) }
        }

        // Uses user's optional Keychain USDA key, falling back to USDA's public DEMO_KEY
        let apiKey = keychain.read(.usdaAPIKey) ?? AppConfig.API.usdaFallbackKey
        var components = URLComponents(string: AppConfig.API.usdaSearchEndpoint)!
        components.queryItems = [
            URLQueryItem(name: "query", value: normalized),
            URLQueryItem(name: "dataType", value: "Foundation,SR Legacy,Survey (FNDDS)"),
            URLQueryItem(name: "pageSize", value: String(max(limit * 2, 10))),
            URLQueryItem(name: "api_key", value: apiKey)
        ]

        guard let url = components.url else { return [] }
        var request = URLRequest(url: url)
        request.timeoutInterval = AppConfig.API.nutritionSearchTimeoutSeconds

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            return []
        }

        let decoded = try JSONDecoder().decode(USDASearchResponse.self, from: data)
        let mapped = decoded.foods.compactMap { Self.mapFood($0, database: database) }

        try? database?.saveCachedFoods(
            cacheKey: cacheKey,
            sourceType: .usda,
            queryText: normalized,
            country: "US",
            items: mapped
        )

        return Array(mapped.filter { dietType.allows($0.dietFlag) }.prefix(limit))
    }

    private static func mapFood(_ food: USDAFood, database: AppDatabase?) -> ReferenceFoodItem? {
        var byNumber: [String: Double] = [:]
        for n in food.foodNutrients {
            if let num = n.nutrientNumber, let val = n.value {
                byNumber[num] = val
            }
        }

        guard let kcal = byNumber["208"] ?? byNumber["957"] ?? byNumber["958"] else {
            return nil
        }

        let macros = MacroNutrients(
            kcal: kcal,
            proteinG: byNumber["203"] ?? 0,
            carbsG: byNumber["205"] ?? 0,
            fatG: byNumber["204"] ?? 0,
            fiberG: byNumber["291"] ?? 0,
            sugarG: byNumber["269"] ?? 0,
            saturatedFatG: byNumber["606"] ?? 0
        )

        let micros = MicroNutrients(
            ironMg: byNumber["303"],
            calciumMg: byNumber["301"],
            zincMg: byNumber["309"],
            magnesiumMg: byNumber["304"],
            potassiumMg: byNumber["306"],
            sodiumMg: byNumber["307"],
            vitaminB12Ug: byNumber["418"],
            vitaminDUg: byNumber["328"],
            folateUg: byNumber["417"] ?? byNumber["435"],
            vitaminCMg: byNumber["401"],
            vitaminAUg: byNumber["320"]
        )

        let dietFlag = DietaryGuardrails.classify(
            name: food.description,
            category: food.foodCategory ?? "",
            database: database
        )

        return ReferenceFoodItem(
            id: "usda:\(food.fdcId)",
            source: .usda,
            name: food.description,
            category: FoodCategory.from(raw: food.foodCategory, fallback: .usdaGeneric),
            categoryDetail: food.foodCategory,
            country: "US",
            dietFlag: dietFlag,
            per100g: NutrientProfile(macros: macros, micros: micros),
            servings: [ServingSize(label: "100 g", unit: "g", grams: 100)],
            hasMicronutrients: micros.hasSubstantialData,
            sourceURL: "https://fdc.nal.usda.gov/food-details/\(food.fdcId)/nutrients"
        )
    }
}

private struct USDASearchResponse: Decodable {
    let foods: [USDAFood]
}

private struct USDAFood: Decodable {
    let fdcId: Int
    let description: String
    let foodCategory: String?
    let foodNutrients: [USDANutrient]
}

private struct USDANutrient: Decodable {
    let nutrientNumber: String?
    let value: Double?
}

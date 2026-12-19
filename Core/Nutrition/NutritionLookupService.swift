import Foundation

/// Cascading multi-source nutrition resolver enforcing strict dietary guardrails:
///   Tier 0: Personal Staples
///   Tier 1: Bundled on-device SQLite FTS5 (INDB + Swiss FSVO + Curated)
///   Tier 2: Open Food Facts (region-filtered) & USDA FoodData Central
///   Tier 3: Gemini Google Search Grounding (cached locally with citations)
public final class NutritionLookupService: Sendable {
    private let database: AppDatabase
    private let openFoodFacts: OpenFoodFactsClient
    private let usda: USDAClient
    private let gemini: GeminiClient

    public init(
        database: AppDatabase,
        openFoodFacts: OpenFoodFactsClient,
        usda: USDAClient,
        gemini: GeminiClient
    ) {
        self.database = database
        self.openFoodFacts = openFoodFacts
        self.usda = usda
        self.gemini = gemini
    }

    /// Instant local search across Tier 0 (Personal Staples) and Tier 1 (Bundled INDB + Swiss FSVO + Curated).
    public func searchLocal(
        query: String,
        country: String = AppConfig.Defaults.country,
        dietType: DietaryType = AppConfig.Defaults.dietType,
        limit: Int = 15
    ) throws -> [ReferenceFoodItem] {
        var combined: [ReferenceFoodItem] = []

        // Tier 0: Personal Staples first
        let staples = try database.searchPersonalStaples(query: query, limit: 5)
        for s in staples {
            let flag = DietaryGuardrails.classify(name: s.canonicalName, database: database)
            guard dietType.allows(flag) else { continue }
            combined.append(
                ReferenceFoodItem(
                    id: "staple:\(s.id)",
                    source: .personalStaple,
                    name: s.canonicalName,
                    aliases: s.aliases.joined(separator: ", "),
                    category: .personalStaple,
                    categoryDetail: s.usualContext.displayName,
                    country: country,
                    dietFlag: flag,
                    per100g: s.per100g,
                    servings: [
                        ServingSize(
                            label: "\(Self.formatQty(s.defaultQuantity)) \(s.defaultUnit) (\(Int(s.defaultGrams.rounded())) g)",
                            unit: s.defaultUnit,
                            grams: s.defaultGrams
                        ),
                        ServingSize(label: "100 g", unit: "g", grams: 100)
                    ],
                    hasMicronutrients: s.hasMicronutrients,
                    sourceURL: nil
                )
            )
        }

        // Tier 1: Bundled INDB + Swiss FSVO + Curated
        let refHits = try database.searchReferenceFoods(
            query: query,
            countryPriority: country,
            dietType: dietType,
            limit: limit
        )
        combined.append(contentsOf: refHits)
        return Array(combined.prefix(limit))
    }

    /// Full online lookup across Open Food Facts, USDA FDC, and optional Gemini Web Search Grounding.
    public func searchOnline(
        query: String,
        country: String = AppConfig.Defaults.country,
        dietType: DietaryType = AppConfig.Defaults.dietType,
        includeWebGrounding: Bool = false,
        geminiModel: GeminiModel = AppConfig.Defaults.geminiModel,
        thinkingLevel: GeminiThinkingLevel = AppConfig.Thinking.groundedNutritionLookup
    ) async -> [ReferenceFoodItem] {
        var results: [ReferenceFoodItem] = []

        if let offHits = try? await openFoodFacts.search(
            query: query,
            country: country,
            dietType: dietType,
            limit: 6
        ) {
            results.append(contentsOf: offHits)
        }

        if results.count < 4,
           let usdaHits = try? await usda.search(query: query, dietType: dietType, limit: 4) {
            results.append(contentsOf: usdaHits)
        }

        if includeWebGrounding,
           let grounded = try? await gemini.groundedWebNutritionLookup(
               query: query,
               country: country,
               dietType: dietType,
               model: geminiModel,
               thinkingLevel: thinkingLevel
           ) {
            results.insert(grounded.item, at: 0)
        }

        return results
    }

    private static func formatQty(_ qty: Double) -> String {
        qty.truncatingRemainder(dividingBy: 1) == 0 ? String(Int(qty)) : String(format: "%.1f", qty)
    }
}

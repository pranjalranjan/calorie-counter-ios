import Foundation

/// Region-filtered Open Food Facts client for packaged European, Swiss, and Indian retail items
/// (e.g., ChariTea Red 330 ml, Planted, Migros, Coop, Amul).
public final class OpenFoodFactsClient: Sendable {
    private let session: URLSession
    private let database: AppDatabase?

    public init(session: URLSession = .shared, database: AppDatabase? = nil) {
        self.session = session
        self.database = database
    }

    public func search(
        query: String,
        country: String = AppConfig.Defaults.country,
        dietType: DietaryType = AppConfig.Defaults.dietType,
        limit: Int = 8
    ) async throws -> [ReferenceFoodItem] {
        let normalizedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalizedQuery.isEmpty else { return [] }

        let countryCode = country.uppercased()
        let cacheKey = "off:\(countryCode):\(normalizedQuery.lowercased())"
        if let cached = try? database?.loadCachedFoods(cacheKey: cacheKey) {
            return cached.filter { dietType.allows($0.dietFlag) }
        }

        let subdomain: String = {
            switch countryCode {
            case "CH": return "ch"
            case "DE": return "de"
            case "IN": return "in"
            default: return "world"
            }
        }()

        var components = URLComponents(string: "https://\(subdomain).openfoodfacts.org/cgi/search.pl")!
        components.queryItems = [
            URLQueryItem(name: "search_terms", value: normalizedQuery),
            URLQueryItem(name: "search_simple", value: "1"),
            URLQueryItem(name: "action", value: "process"),
            URLQueryItem(name: "json", value: "1"),
            URLQueryItem(name: "page_size", value: String(max(limit * 2, 12))),
            URLQueryItem(
                name: "fields",
                value: "code,product_name,brands,quantity,serving_size,serving_quantity,categories,ingredients_text,nutriments,url"
            )
        ]

        guard let url = components.url else { return [] }
        var request = URLRequest(url: url)
        request.timeoutInterval = AppConfig.API.nutritionSearchTimeoutSeconds
        request.setValue(AppConfig.API.openFoodFactsUserAgent, forHTTPHeaderField: "User-Agent")

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            return []
        }

        let decoded = try JSONDecoder().decode(OFFSearchResponse.self, from: data)
        let mapped = decoded.products.compactMap { product -> ReferenceFoodItem? in
            Self.mapProduct(product, country: countryCode, database: database)
        }

        try? database?.saveCachedFoods(
            cacheKey: cacheKey,
            sourceType: .openFoodFacts,
            queryText: normalizedQuery,
            country: countryCode,
            items: mapped
        )

        return Array(mapped.filter { dietType.allows($0.dietFlag) }.prefix(limit))
    }

    public static func mapProduct(
        _ product: OFFProduct,
        country: String,
        database: AppDatabase? = nil
    ) -> ReferenceFoodItem? {
        guard let rawName = product.productName?.trimmingCharacters(in: .whitespacesAndNewlines),
              !rawName.isEmpty,
              let nutriments = product.nutriments,
              let kcal = nutriments.energyKcal100g else {
            return nil
        }

        let brand = product.brands?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let displayName = (!brand.isEmpty && !rawName.localizedCaseInsensitiveContains(brand))
            ? "\(brand) \(rawName)"
            : rawName

        let macros = MacroNutrients(
            kcal: kcal,
            proteinG: nutriments.proteins100g ?? 0,
            carbsG: nutriments.carbohydrates100g ?? 0,
            fatG: nutriments.fat100g ?? 0,
            fiberG: nutriments.fiber100g ?? 0,
            sugarG: nutriments.sugars100g ?? 0,
            saturatedFatG: nutriments.saturatedFat100g ?? 0
        )

        // Open Food Facts stores sodium/minerals in grams per 100g; normalize to mg / ug
        let micros = MicroNutrients(
            ironMg: nutriments.iron100g.map { $0 * 1000.0 },
            calciumMg: nutriments.calcium100g.map { $0 * 1000.0 },
            zincMg: nutriments.zinc100g.map { $0 * 1000.0 },
            magnesiumMg: nutriments.magnesium100g.map { $0 * 1000.0 },
            potassiumMg: nutriments.potassium100g.map { $0 * 1000.0 },
            sodiumMg: nutriments.sodium100g.map { $0 * 1000.0 } ?? nutriments.salt100g.map { $0 * 400.0 },
            vitaminB12Ug: nutriments.vitaminB12100g.map { $0 * 1_000_000.0 },
            vitaminDUg: nutriments.vitaminD100g.map { $0 * 1_000_000.0 },
            folateUg: nutriments.folate100g.map { $0 * 1_000_000.0 },
            vitaminCMg: nutriments.vitaminC100g.map { $0 * 1000.0 },
            vitaminAUg: nutriments.vitaminA100g.map { $0 * 1_000_000.0 }
        )

        var servings: [ServingSize] = []
        if let parsedPackage = parseQuantityString(product.quantity) {
            servings.append(parsedPackage)
        }
        if let servingQty = product.servingQuantity, servingQty > 0 {
            let label = product.servingSize?.isEmpty == false
                ? product.servingSize!
                : "1 serving (\(Int(servingQty.rounded())) g)"
            if !servings.contains(where: { abs($0.grams - servingQty) < 1.0 }) {
                servings.append(ServingSize(label: label, unit: "serving", grams: servingQty))
            }
        }
        servings.append(ServingSize(label: "100 g / ml", unit: "g", grams: 100))

        let dietFlag = DietaryGuardrails.classify(
            name: displayName,
            category: product.categories ?? "",
            ingredientsText: product.ingredientsText ?? "",
            database: database
        )

        let code = product.code ?? UUID().uuidString
        let url = product.url ?? "https://world.openfoodfacts.org/product/\(code)"

        return ReferenceFoodItem(
            id: "off:\(code)",
            source: .openFoodFacts,
            name: displayName,
            aliases: brand,
            category: FoodCategory.from(raw: product.categories, fallback: .packagedFood),
            categoryDetail: product.categories,
            country: country,
            dietFlag: dietFlag,
            per100g: NutrientProfile(macros: macros, micros: micros),
            servings: servings,
            hasMicronutrients: micros.hasSubstantialData,
            sourceURL: url
        )
    }

    /// Parses package strings such as "330 ml", "0.33 l", "160 g", or "6 x 330 ml" into a single unit serving.
    public static func parseQuantityString(_ raw: String?) -> ServingSize? {
        guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return nil
        }

        // Handle multipacks like "6 x 330 ml" -> extract individual unit size (330 ml)
        let multipackRegex = try? NSRegularExpression(
            pattern: #"\d+\s*[xX×]\s*(\d+(?:[.,]\d+)?)\s*(ml|cl|l|g|kg)\b"#,
            options: [.caseInsensitive]
        )
        let singleRegex = try? NSRegularExpression(
            pattern: #"(\d+(?:[.,]\d+)?)\s*(ml|cl|l|g|kg)\b"#,
            options: [.caseInsensitive]
        )

        let range = NSRange(raw.startIndex..<raw.endIndex, in: raw)
        let match = multipackRegex?.firstMatch(in: raw, range: range)
            ?? singleRegex?.firstMatch(in: raw, range: range)

        guard let match,
              let numRange = Range(match.range(at: 1), in: raw),
              let unitRange = Range(match.range(at: 2), in: raw) else {
            return nil
        }

        let numStr = raw[numRange].replacingOccurrences(of: ",", with: ".")
        guard let value = Double(numStr), value > 0 else { return nil }
        let unitLower = raw[unitRange].lowercased()

        let gramsOrMl: Double
        let displayUnit: String
        switch unitLower {
        case "l":
            gramsOrMl = value * 1000.0
            displayUnit = "ml"
        case "cl":
            gramsOrMl = value * 10.0
            displayUnit = "ml"
        case "ml":
            gramsOrMl = value
            displayUnit = "ml"
        case "kg":
            gramsOrMl = value * 1000.0
            displayUnit = "g"
        default:
            gramsOrMl = value
            displayUnit = "g"
        }

        guard gramsOrMl >= 5, gramsOrMl <= 3000 else { return nil }
        let containerLabel = (displayUnit == "ml") ? "1 bottle/pack (\(Int(gramsOrMl.rounded())) ml)" : "1 pack (\(Int(gramsOrMl.rounded())) g)"
        return ServingSize(
            label: containerLabel,
            unit: (displayUnit == "ml") ? "bottle" : "pack",
            grams: gramsOrMl
        )
    }
}

// MARK: - Open Food Facts DTOs

public struct OFFSearchResponse: Decodable, Sendable {
    public let products: [OFFProduct]
}

public struct OFFProduct: Decodable, Sendable {
    public let code: String?
    public let productName: String?
    public let brands: String?
    public let quantity: String?
    public let servingSize: String?
    public let servingQuantity: Double?
    public let categories: String?
    public let ingredientsText: String?
    public let nutriments: OFFNutriments?
    public let url: String?

    enum CodingKeys: String, CodingKey {
        case code
        case productName = "product_name"
        case brands
        case quantity
        case servingSize = "serving_size"
        case servingQuantity = "serving_quantity"
        case categories
        case ingredientsText = "ingredients_text"
        case nutriments
        case url
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        code = try? c.decode(String.self, forKey: .code)
        productName = try? c.decode(String.self, forKey: .productName)
        brands = try? c.decode(String.self, forKey: .brands)
        quantity = try? c.decode(String.self, forKey: .quantity)
        servingSize = try? c.decode(String.self, forKey: .servingSize)
        if let d = try? c.decode(Double.self, forKey: .servingQuantity) {
            servingQuantity = d
        } else if let s = try? c.decode(String.self, forKey: .servingQuantity) {
            servingQuantity = Double(s)
        } else {
            servingQuantity = nil
        }
        categories = try? c.decode(String.self, forKey: .categories)
        ingredientsText = try? c.decode(String.self, forKey: .ingredientsText)
        nutriments = try? c.decode(OFFNutriments.self, forKey: .nutriments)
        url = try? c.decode(String.self, forKey: .url)
    }
}

public struct OFFNutriments: Decodable, Sendable {
    public let energyKcal100g: Double?
    public let proteins100g: Double?
    public let carbohydrates100g: Double?
    public let fat100g: Double?
    public let fiber100g: Double?
    public let sugars100g: Double?
    public let saturatedFat100g: Double?
    public let sodium100g: Double?
    public let salt100g: Double?
    public let iron100g: Double?
    public let calcium100g: Double?
    public let zinc100g: Double?
    public let magnesium100g: Double?
    public let potassium100g: Double?
    public let vitaminB12100g: Double?
    public let vitaminD100g: Double?
    public let folate100g: Double?
    public let vitaminC100g: Double?
    public let vitaminA100g: Double?

    enum CodingKeys: String, CodingKey {
        case energyKcal100g = "energy-kcal_100g"
        case proteins100g = "proteins_100g"
        case carbohydrates100g = "carbohydrates_100g"
        case fat100g = "fat_100g"
        case fiber100g = "fiber_100g"
        case sugars100g = "sugars_100g"
        case saturatedFat100g = "saturated-fat_100g"
        case sodium100g = "sodium_100g"
        case salt100g = "salt_100g"
        case iron100g = "iron_100g"
        case calcium100g = "calcium_100g"
        case zinc100g = "zinc_100g"
        case magnesium100g = "magnesium_100g"
        case potassium100g = "potassium_100g"
        case vitaminB12100g = "vitamin-b12_100g"
        case vitaminD100g = "vitamin-d_100g"
        case folate100g = "vitamin-b9_100g"
        case vitaminC100g = "vitamin-c_100g"
        case vitaminA100g = "vitamin-a_100g"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func flexibleDouble(_ key: CodingKeys) -> Double? {
            if let d = try? c.decode(Double.self, forKey: key) { return d }
            if let s = try? c.decode(String.self, forKey: key) { return Double(s) }
            return nil
        }
        energyKcal100g = flexibleDouble(.energyKcal100g)
        proteins100g = flexibleDouble(.proteins100g)
        carbohydrates100g = flexibleDouble(.carbohydrates100g)
        fat100g = flexibleDouble(.fat100g)
        fiber100g = flexibleDouble(.fiber100g)
        sugars100g = flexibleDouble(.sugars100g)
        saturatedFat100g = flexibleDouble(.saturatedFat100g)
        sodium100g = flexibleDouble(.sodium100g)
        salt100g = flexibleDouble(.salt100g)
        iron100g = flexibleDouble(.iron100g)
        calcium100g = flexibleDouble(.calcium100g)
        zinc100g = flexibleDouble(.zinc100g)
        magnesium100g = flexibleDouble(.magnesium100g)
        potassium100g = flexibleDouble(.potassium100g)
        vitaminB12100g = flexibleDouble(.vitaminB12100g)
        vitaminD100g = flexibleDouble(.vitaminD100g)
        folate100g = flexibleDouble(.folate100g)
        vitaminC100g = flexibleDouble(.vitaminC100g)
        vitaminA100g = flexibleDouble(.vitaminA100g)
    }
}

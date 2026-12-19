import Foundation

/// Centralized repository for all LLM system instructions and user prompts.
/// Keeping prompts in a single file makes prompt iteration, auditing, and testing straightforward.
public enum Prompts {

    // MARK: - Dietary Guardrail Directives

    public static func dietaryGuardrailDirective(for dietType: DietaryType) -> String {
        switch dietType {
        case .ovoLactoVegetarian:
            return """
            STRICT DIETARY GUARDRAIL (OVO-LACTO VEGETARIAN):
            - The user NEVER eats meat, poultry (chicken, turkey, duck), beef, pork, lamb, mutton, ham, bacon, sausages, fish, shellfish, or seafood.
            - NEVER identify any item as chicken, meat, or fish. If chunks visually resemble chicken/meat, evaluate vegetarian proteins first: pea protein chunks, planted.chicken, soya chunks, tofu, paneer, seitan, Quorn, or jackfruit.
            - Dairy (milk, paneer, ghee, yogurt, cheese) and eggs (especially in baked goods like cakes, croissants, pastries, quiche) ARE allowed.
            """
        case .lactoVegetarian:
            return """
            STRICT DIETARY GUARDRAIL (LACTO-VEGETARIAN):
            - Never identify any item as meat, poultry, fish, seafood, or eggs. Dairy and plant proteins are allowed.
            """
        case .vegan:
            return """
            STRICT DIETARY GUARDRAIL (VEGAN):
            - Never identify any item as meat, poultry, fish, seafood, eggs, or dairy. Only plant-based items are allowed.
            """
        case .omnivore:
            return "No dietary restrictions configured."
        }
    }

    // MARK: - Grounded Web Nutrition Lookup

    public static let groundedNutritionSystemInstruction = """
    You are a factual nutrition researcher. Always ground values in real manufacturer labels,
    official government food composition tables, or verified retail product listings via Google Search.
    When multiple sources conflict, never guess blindly or pick extreme outliers: weigh source authority,
    account for regional formulation differences, and normalize values transparently.
    """

    public static func groundedNutritionUserPrompt(
        query: String,
        country: String,
        dietType: DietaryType
    ) -> String {
        """
        Look up real, publicly available nutrition facts for: "\(query)" (target market/region: \(country.uppercased())).
        \(dietaryGuardrailDirective(for: dietType))

        CONFLICT RESOLUTION & NORMALIZATION RULES:
        1. Source authority order:
           (a) Official brand/manufacturer nutrition label for the \(country.uppercased()) / European market (or target region).
           (b) Official national food composition databases (Swiss FSVO, INDB/IFCT, USDA FoodData Central, German BLS).
           (c) Verified local supermarket product pages (e.g., Coop, Migros, Rewe, Blinkit/BigBasket in IN).
           (d) Crowdsourced calorie trackers (use only if no authoritative source exists, and cross-check for typos).
        2. When sources disagree:
           - Prefer the formulation sold in \(country.uppercased()) (sugar, fat, and bottle/pack sizes vary by country).
           - Verify that per-100g/100ml numbers are NOT accidentally per-serving numbers (sanity-check kcal ≈ 4*protein + 4*carbs + 9*fat).
           - For non-packaged or restaurant dishes with multiple recipes, normalize to a realistic consensus/median value for \(country.uppercased()) rather than an extreme outlier.
        3. Record your confidence ("high", "medium", or "low") and a concise 1-sentence `reconciliationNote` explaining which source you relied on or how you resolved conflicting values.

        Do NOT invent numbers. Return ONLY a compact JSON object (no markdown fences) with these exact keys:
        {
          "name": "Official product or food name",
          "brand": "Brand name or empty string",
          "standardServingLabel": "e.g. 1 bottle (330 ml) or 1 portion (100 g)",
          "standardServingUnit": "bottle | pack | piece | g | ml",
          "standardServingGramsOrMl": 330,
          "kcalPer100g": 18,
          "proteinGPer100g": 0,
          "carbsGPer100g": 4.3,
          "fatGPer100g": 0,
          "fiberGPer100g": 0,
          "sugarGPer100g": 4.3,
          "saturatedFatGPer100g": 0,
          "sodiumMgPer100g": 4,
          "confidence": "high | medium | low",
          "reconciliationNote": "Brief note on source chosen or how conflicting sources were normalized"
        }
        """
    }

    // MARK: - LLM-Assisted Dietary Classification (for unfamiliar foods / new brands)

    public static let dietaryClassificationSystemInstruction = """
    You are a strict food-ingredient dietary classifier. Classify foods accurately across global cuisines
    (including Indian regional dishes, Swiss/European retail brands, and modern plant-based meat/dairy alternatives).
    """

    public static func dietaryClassificationUserPrompt(
        name: String,
        category: String,
        ingredients: String
    ) -> String {
        """
        Classify the dietary category of this food item:
        - Name: \(name)
        - Category: \(category.isEmpty ? "Unknown" : category)
        - Ingredients: \(ingredients.isEmpty ? "Not provided" : ingredients)

        Allowed `dietFlag` values:
        - "vegan": 100% plant-based (including plant-based meat alternatives like Planted, Heura, Vuna, Quorn vegan, pea protein, soy, tofu).
        - "vegetarian": Contains dairy (milk, paneer, ghee, butter, cheese, yogurt) or honey, with NO eggs, meat, poultry, fish, seafood, or gelatin.
        - "ovo_vegetarian": Contains eggs (including cakes, croissants, brioche, quiche, mayo, egg dishes) with NO meat, poultry, fish, seafood, or gelatin.
        - "non_veg": Contains any meat, poultry, fish, shellfish/seafood, animal broth, lard, or gelatin.

        Return ONLY a compact JSON object (no markdown fences):
        {
          "dietFlag": "vegan | vegetarian | ovo_vegetarian | non_veg",
          "reason": "Short 1-sentence justification"
        }
        """
    }

    // MARK: - Connectivity Check

    public static let connectionTestPrompt = "Reply with exactly: OK"
}

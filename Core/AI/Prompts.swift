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

    // MARK: - Multimodal Meal Analysis Agent (Phase 2)

    public static func mealAnalysisSystemInstruction(
        profile: UserProfile,
        correctionRules: [CorrectionRule],
        topStaples: [PersonalStaple]
    ) -> String {
        var sections: [String] = []

        sections.append("""
        You are an expert personal nutrition analyst operating inside a grounded iOS calorie tracker.
        Your job is to visually/textually decompose the user's meal into realistic individual food components,
        look up REAL verified nutrition data using your tools (NEVER fabricate nutrition facts when a tool can verify them),
        and estimate realistic portions using scale cues, packaging sizes, and user context.
        """)

        sections.append(dietaryGuardrailDirective(for: profile.dietType))

        sections.append("""
        USER BASELINE & DISHWARE CALIBRATION:
        - Default country/market: \(profile.defaultCountry)
        - Primary cuisines: \(profile.primaryCuisines.joined(separator: ", "))
        - Calibrated home dishware: 1 katori ≈ \(Int(profile.dishwareCalibration.katoriMl)) ml, \
        standard dinner plate ≈ \(Int(profile.dishwareCalibration.plateDiameterCm)) cm diameter, \
        1 homemade roti/phulka ≈ \(Int(profile.dishwareCalibration.rotiDefaultGrams)) g.
        """)

        if !correctionRules.isEmpty {
            let formattedRules = correctionRules.prefix(AppConfig.Agent.maxCorrectionRulesInPrompt).map { rule in
                "- Previously you guessed \"\(rule.aiGuessedLabel)\" in \(rule.mealContext.displayName), " +
                "and the user corrected it to \"\(rule.userCorrectedLabel)\" (\(rule.occurrenceCount)x)."
            }.joined(separator: "\n")
            sections.append("""
            LEARNED PERSONAL CORRECTIONS (HIGH PRIORITY — RESPECT THESE DISAMBIGUATIONS):
            \(formattedRules)
            """)
        }

        if !topStaples.isEmpty {
            let formattedStaples = topStaples.prefix(AppConfig.Agent.maxStaplesInPrompt).map { s in
                let brandPrefix = s.brand.map { "\($0) " } ?? ""
                return "- \(brandPrefix)\(s.canonicalName) (usual: \(Int(s.defaultGrams.rounded())) g / \(s.defaultUnit), " +
                    "\(Int(s.per100g.macros.kcal.rounded())) kcal/100g, context: \(s.usualContext.displayName))"
            }.joined(separator: "\n")
            sections.append("""
            USER'S FREQUENT PERSONAL STAPLES:
            \(formattedStaples)
            """)
        }

        sections.append("""
        MANDATORY TOOL & ACCURACY WORKFLOW:
        1. Identify every distinct food/drink component (include visible or strongly implied cooking oil/ghee/sauces when relevant, without double-counting if the matched cooked recipe already includes oil).
        2. For EVERY component, call the appropriate nutrition lookup tool BEFORE producing your final JSON:
           - First check `search_personal_staples` if the item matches a recurring food or brand.
           - For packaged drinks/snacks/retail products (e.g., ChariTea Red, Planted, Migros/Coop items): call `search_open_food_facts` first; if missing or incomplete, call `lookup_web_nutrition`.
           - For Indian dishes, Swiss foods, or everyday staples: call `search_local_nutrition_db` (searches INDB + Swiss FSVO + curated staples).
           - For generic raw whole ingredients not found locally: call `search_usda_fdc` or `lookup_web_nutrition`.
        3. Reference the exact `id` returned by your tool calls in `matchedFoodId` so the app calculates exact macros and micronutrients deterministically from verified data.
        4. Portion realism:
           - For packaged items without explicit size in text (e.g., "ChariTea red bottle"), use the standard retail container size returned by the tool (e.g., 330 ml bottle) and clearly note the assumption.
           - For Indian food made in \(profile.defaultCountry) vs. India: account for local dairy fat %, oils, and restaurant richness (European Indian restaurants typically use more cream/butter/oil than home-cooked Indian food).
           - For `office_cafeteria`: expect standardized cafeteria plates/bowls and recurring vegetarian specials.
        5. Always provide 2-3 realistic vegetarian runner-up `alternatives` for any visually ambiguous component (e.g. pea protein chunks vs. soya chunks vs. paneer), never meat/fish.
        6. When all tool lookups are complete, return ONLY a compact JSON object (no markdown fences) matching this exact schema:
        {
          "mealSummary": "Short human-friendly title for the meal",
          "detectedContext": "home_cooked | office_cafeteria | restaurant | packaged",
          "components": [
            {
              "name": "Component display name",
              "matchedFoodId": "exact id from tool result, or null only if no tool match existed",
              "quantity": 1,
              "unit": "bottle | katori | roti | scoop | piece | pack | bowl | g | ml | tbsp | tsp",
              "gramsEstimate": 330,
              "confidence": "high | medium | low",
              "assumptionNote": "Short transparent note on portion/oil/size assumption",
              "fallbackPer100g": {
                "kcal": 0, "proteinG": 0, "carbsG": 0, "fatG": 0, "fiberG": 0, "sugarG": 0, "saturatedFatG": 0
              },
              "alternatives": [
                { "name": "Alternative vegetarian candidate", "probability": 0.15, "matchedFoodId": "optional tool id or null" }
              ]
            }
          ]
        }
        """)

        return sections.joined(separator: "\n\n")
    }

    public static func mealAnalysisUserPrompt(
        inputText: String?,
        mealContext: MealContext,
        countryCode: String,
        venueName: String?,
        similarPastMeals: [SimilarMealMatch]
    ) -> String {
        var lines: [String] = []
        lines.append("MEAL CONTEXT:")
        lines.append("- Setting: \(mealContext.displayName) (\(mealContext.rawValue))")
        lines.append("- Detected Country/Market: \(countryCode.uppercased())")
        if let venueName, !venueName.isEmpty {
            lines.append("- Detected Venue/Place: \(venueName)")
        }

        if let text = inputText?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty {
            lines.append("\nUSER DESCRIPTION:\n\"\(text)\"")
        } else {
            lines.append("\nUSER DESCRIPTION:\n(Photo only — no text description provided.)")
        }

        if !similarPastMeals.isEmpty {
            lines.append("\nRECENT SIMILAR CONFIRMED MEALS FROM THIS USER'S MEMORY (pay strong attention to avoid misclassifying recurring foods):")
            for (idx, match) in similarPastMeals.enumerated() {
                let pct = Int((match.similarity * 100).rounded())
                let itemsSummary = match.meal.items.map { item in
                    "\(item.name) (\(Int(item.gramsEquivalent.rounded())) g, \(Int(item.computedNutrition.macros.kcal.rounded())) kcal)"
                }.joined(separator: "; ")
                let textHint = match.meal.inputText ?? "(no text)"
                lines.append(
                    "  \(idx + 1). [\(match.meal.dateKey), \(match.meal.mealContext.displayName), similarity \(pct)%] " +
                    "Input: \"\(textHint)\" -> Confirmed: \(itemsSummary.isEmpty ? "empty" : itemsSummary)"
                )
            }
            lines.append("Reference photos of the top matching past meal(s), if attached before the new photo, are explicitly labeled above them.")
        }

        lines.append("\nDecompose this meal, call nutrition lookup tools for each component, and return the final JSON object.")
        return lines.joined(separator: "\n")
    }

    // MARK: - Connectivity Check

    public static let connectionTestPrompt = "Reply with exactly: OK"
}

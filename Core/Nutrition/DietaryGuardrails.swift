import Foundation

/// Hybrid dietary guardrail classifier combining:
///   1. Learned on-device cache & user overrides (`dietary_classifications` table in SQLite) — highest priority.
///   2. Zero-latency deterministic fast-path for obvious meat/fish/egg/dairy keywords (offline safe & 0 ms).
///   3. Optional LLM-assisted fallback (`gemini-helium` at `MINIMAL` thinking) for unfamiliar brands,
///      modern plant-based substitutes, or regional dishes — cached on-device so each item is classified once.
///
/// All LLM prompt text lives centrally in `Core/AI/Prompts.swift`.
public enum DietaryGuardrails {
    private static let plantExemptRegex = try! NSRegularExpression(
        pattern: #"\b(planted\.[a-z]+|(?:plant[- ]?based|vegan|vegetarian|veggie|mock|meatless|meat[- ]?free)\s+[a-z]+|quorn|soy|soya|tofu|seitan|jackfruit|eggplant|chickpea|chickpeas|pea protein|nutmeg|butter|buttermilk|peanut butter|almond butter|coconut meat|sweetmeat|pumpkin|beefsteak tomato)\b"#,
        options: [.caseInsensitive]
    )

    private static let nonVegRegex = try! NSRegularExpression(
        pattern: #"\b(chicken|poultry|turkey|duck|goose|quail|beef|veal|pork|bacon|ham|prosciutto|salami|pepperoni|chorizo|sausage|bratwurst|cervelat|wienerli|fleisch|poulet|rind|kalb|schwein|lamm|lamb|mutton|goat meat|gosht|keema|kheema|nihari|haleem|fish|salmon|lachs|tuna|thunfisch|cod|trout|forelle|mackerel|sardine|anchovy|herring|haddock|tilapia|rohu|hilsa|pomfret|surmai|bhetki|prawn|prawns|shrimp|krevetten|garnelen|crab|lobster|oyster|mussel|clam|squid|calamari|octopus|seafood|meeresfrüchte|fisch|geflügel|wurst|schinken|speck|gelatin|gelatine|lard|schmalz|tallow|venison|deer|rabbit|liver|kidney|brain|sweetbread|offal|bone broth|meat|meats|meatball|meatballs|meatloaf|bolognese|carbonara|shammi kebab|seekh kebab|rogan josh)\b"#,
        options: [.caseInsensitive]
    )

    private static let eggRegex = try! NSRegularExpression(
        pattern: #"\b(egg|eggs|ei|eier|oeuf|oeufs|uova|omelette|omelet|frittata|scrambled|mayonnaise|mayo|meringue|tiramisu|croissant|gipfeli|brioche|quiche|custard|cake|kuchen|torte|muffin|waffle|pancake|crepe|crêpe|spätzli|spätzle)\b"#,
        options: [.caseInsensitive]
    )

    private static let dairyRegex = try! NSRegularExpression(
        pattern: #"\b(milk|milch|cheese|käse|paneer|panir|butter|ghee|cream|rahm|yogurt|yoghurt|joghurt|curd|dahi|quark|skyr|whey|casein|lactose|raita|lassi|malai)\b"#,
        options: [.caseInsensitive]
    )

    public static func normalizedKey(for name: String) -> String {
        name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    /// Synchronous fast-path classification:
    /// checks cached LLM verdicts and user overrides in SQLite first, then falls back to deterministic rules.
    public static func classify(
        name: String,
        category: String = "",
        ingredientsText: String = "",
        database: AppDatabase? = nil
    ) -> DietFlag {
        if let database,
           let cached = try? database.lookupDietaryClassification(name: name) {
            return cached.dietFlag
        }
        return classifyDeterministic(name: name, category: category, ingredientsText: ingredientsText).flag
    }

    /// Hybrid smart classification:
    /// uses cached verdicts / user overrides first, deterministic fast-path when high-confidence,
    /// and invokes Gemini (`MINIMAL` thinking) for unfamiliar/ambiguous items, caching the verdict in SQLite.
    public static func classifySmart(
        name: String,
        category: String = "",
        ingredientsText: String = "",
        database: AppDatabase?,
        gemini: GeminiClient?,
        model: GeminiModel = AppConfig.Defaults.geminiModel
    ) async -> DietFlag {
        if let database,
           let cached = try? database.lookupDietaryClassification(name: name) {
            return cached.dietFlag
        }

        let fast = classifyDeterministic(name: name, category: category, ingredientsText: ingredientsText)
        if fast.isHighConfidence || gemini == nil {
            return fast.flag
        }

        if let gemini,
           let verdict = try? await gemini.classifyDietaryFlag(
               name: name,
               category: category,
               ingredients: ingredientsText,
               model: model
           ) {
            try? database?.saveDietaryClassification(
                DietaryClassificationRecord(
                    normalizedName: normalizedKey(for: name),
                    dietFlag: verdict.dietFlag,
                    source: .llm,
                    reason: verdict.reason
                )
            )
            return verdict.dietFlag
        }

        return fast.flag
    }

    public static func isAllowed(
        name: String,
        category: String = "",
        ingredientsText: String = "",
        dietType: DietaryType,
        database: AppDatabase? = nil
    ) -> Bool {
        let flag = classify(
            name: name,
            category: category,
            ingredientsText: ingredientsText,
            database: database
        )
        return dietType.allows(flag)
    }

    /// Delegates to centralized `Prompts.dietaryGuardrailDirective(for:)`.
    public static func systemPromptDirective(for dietType: DietaryType) -> String {
        Prompts.dietaryGuardrailDirective(for: dietType)
    }

    private static func classifyDeterministic(
        name: String,
        category: String,
        ingredientsText: String
    ) -> (flag: DietFlag, isHighConfidence: Bool) {
        let combined = [name, category, ingredientsText]
            .filter { !$0.isEmpty }
            .joined(separator: " ")

        let fullRange = NSRange(combined.startIndex..<combined.endIndex, in: combined)
        let hadPlantMatch = plantExemptRegex.firstMatch(in: combined, options: [], range: fullRange) != nil
        let scrubbed = plantExemptRegex.stringByReplacingMatches(
            in: combined,
            options: [],
            range: fullRange,
            withTemplate: " "
        )
        let scrubbedRange = NSRange(scrubbed.startIndex..<scrubbed.endIndex, in: scrubbed)

        if nonVegRegex.firstMatch(in: scrubbed, options: [], range: scrubbedRange) != nil {
            return (.nonVeg, true)
        }
        if eggRegex.firstMatch(in: scrubbed, options: [], range: scrubbedRange) != nil {
            return (.ovoVegetarian, true)
        }
        if dairyRegex.firstMatch(in: combined, options: [], range: fullRange) != nil {
            return (.vegetarian, true)
        }
        // Only high-confidence vegan if explicitly plant-matched; otherwise unfamiliar items can be verified by LLM
        return (.vegan, hadPlantMatch)
    }
}

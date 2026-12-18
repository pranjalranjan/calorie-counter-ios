import Foundation

/// Deterministic dietary guardrail filter matching the bundled nutrition DB classifier.
/// Ensures non-vegetarian items (meat, poultry, fish, seafood) never slip through for vegetarian users,
/// while allowing eggs (e.g., cakes, croissants) under ovo-lacto vegetarian rules and avoiding false positives
/// on plant proteins such as pea protein, planted.chicken, tofu, soya chunks, or eggplant.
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

    public static func classify(name: String, category: String = "", ingredientsText: String = "") -> DietFlag {
        let combined = [name, category, ingredientsText]
            .filter { !$0.isEmpty }
            .joined(separator: " ")

        let fullRange = NSRange(combined.startIndex..<combined.endIndex, in: combined)
        let scrubbed = plantExemptRegex.stringByReplacingMatches(
            in: combined,
            options: [],
            range: fullRange,
            withTemplate: " "
        )
        let scrubbedRange = NSRange(scrubbed.startIndex..<scrubbed.endIndex, in: scrubbed)

        if nonVegRegex.firstMatch(in: scrubbed, options: [], range: scrubbedRange) != nil {
            return .nonVeg
        }

        if eggRegex.firstMatch(in: scrubbed, options: [], range: scrubbedRange) != nil {
            return .ovoVegetarian
        }

        if dairyRegex.firstMatch(in: combined, options: [], range: fullRange) != nil {
            return .vegetarian
        }

        return .vegan
    }

    public static func isAllowed(
        name: String,
        category: String = "",
        ingredientsText: String = "",
        dietType: DietaryType
    ) -> Bool {
        let flag = classify(name: name, category: category, ingredientsText: ingredientsText)
        return dietType.allows(flag)
    }

    public static func systemPromptDirective(for dietType: DietaryType) -> String {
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
}

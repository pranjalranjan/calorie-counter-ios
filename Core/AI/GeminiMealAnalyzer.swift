import Foundation

public enum MealAnalyzerError: LocalizedError {
    case emptyInput
    case invalidAnalysisPayload(String)

    public var errorDescription: String? {
        switch self {
        case .emptyInput:
            return "Please provide a food description, a meal photo, or both."
        case .invalidAnalysisPayload(let detail):
            return "Could not parse meal breakdown from Gemini: \(detail)"
        }
    }
}

public enum MealAnalysisStage: String, CaseIterable, Equatable, Sendable {
    case preparingMemory
    case identifyingComponents
    case lookingUpNutrition
    case calculatingNutrition

    public var stepIndex: Int {
        switch self {
        case .preparingMemory: return 0
        case .identifyingComponents: return 1
        case .lookingUpNutrition: return 2
        case .calculatingNutrition: return 3
        }
    }

    public var shortLabel: String {
        switch self {
        case .preparingMemory: return "Personal Memory"
        case .identifyingComponents: return "Ingredients & Portions"
        case .lookingUpNutrition: return "Nutrition Databases"
        case .calculatingNutrition: return "Macros & Guardrails"
        }
    }
}

public struct MealAnalysisProgress: Equatable, Sendable {
    public let stage: MealAnalysisStage
    public let title: String
    public let detail: String?

    public init(stage: MealAnalysisStage, title: String, detail: String? = nil) {
        self.stage = stage
        self.title = title
        self.detail = detail
    }
}

public struct MealAnalysisRequest: Sendable {
    public var inputText: String?
    public var rawImageData: Data?
    public var locationContext: ResolvedMealLocation
    public var profile: UserProfile

    public init(
        inputText: String?,
        rawImageData: Data?,
        locationContext: ResolvedMealLocation,
        profile: UserProfile
    ) {
        self.inputText = inputText
        self.rawImageData = rawImageData
        self.locationContext = locationContext
        self.profile = profile
    }
}

/// Multi-turn grounded Gemini agent for multimodal meal analysis:
///   1. Loads personal correction rules, frequent staples, and top-K context-matched similar meals (`gemini-embedding-2`).
///   2. Injects top matching past meal thumbnails as visual few-shot memory into `gemini-helium`.
///   3. Executes grounded nutrition tool calls (Personal Staples -> Bundled INDB/Swiss FSVO -> Open Food Facts -> USDA -> Web Grounding).
///   4. Enforces deterministic ovo-lacto vegetarian guardrails and computes exact macros/micronutrients via `MealMathCalculator`.
public final class GeminiMealAnalyzer: Sendable {
    public enum ToolName: String, CaseIterable, Sendable {
        case searchPersonalStaples = "search_personal_staples"
        case searchLocalNutritionDB = "search_local_nutrition_db"
        case searchOpenFoodFacts = "search_open_food_facts"
        case searchUSDA = "search_usda_fdc"
        case lookupWebNutrition = "lookup_web_nutrition"

        var progressLabel: String {
            switch self {
            case .searchPersonalStaples: return "Checking Personal Staples"
            case .searchLocalNutritionDB: return "Searching Indian & Swiss Nutrition DB"
            case .searchOpenFoodFacts: return "Searching Open Food Facts"
            case .searchUSDA: return "Checking USDA FoodData Central"
            case .lookupWebNutrition: return "Verifying nutrition on the web"
            }
        }
    }

    private let database: AppDatabase
    private let gemini: GeminiAPIProviding
    private let openFoodFacts: OpenFoodFactsClient
    private let usda: USDAClient
    private let photoStore: MealPhotoStore?

    public init(
        database: AppDatabase,
        gemini: GeminiAPIProviding,
        openFoodFacts: OpenFoodFactsClient,
        usda: USDAClient,
        photoStore: MealPhotoStore? = nil
    ) {
        self.database = database
        self.gemini = gemini
        self.openFoodFacts = openFoodFacts
        self.usda = usda
        self.photoStore = photoStore
    }

    public func analyzeMeal(
        _ request: MealAnalysisRequest,
        onProgress: (@Sendable (MealAnalysisProgress) -> Void)? = nil
    ) async throws -> MealDraft {
        let trimmedText = request.inputText?.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasText = (trimmedText?.isEmpty == false)
        let preparedJPEG = request.rawImageData.flatMap { PhotoMetadataExtractor.prepareJPEG(from: $0) }
        guard hasText || preparedJPEG != nil else {
            throw MealAnalyzerError.emptyInput
        }

        try Task.checkCancellation()
        onProgress?(
            MealAnalysisProgress(
                stage: .preparingMemory,
                title: "Checking your meal memory & staples...",
                detail: preparedJPEG != nil
                    ? "Matching photo against past confirmed meals"
                    : "Loading personal staples & learned rules"
            )
        )

        // 1. Retrieve personal memory (correction rules, top staples, and multimodal visual/text similar meals)
        let correctionRules = (try? database.fetchCorrectionRules(limit: AppConfig.Agent.maxCorrectionRulesInPrompt)) ?? []
        let topStaples = (try? database.searchPersonalStaples(query: nil, limit: AppConfig.Agent.maxStaplesInPrompt)) ?? []

        let embedding: [Float]? = try? await gemini.embedMultimodal(
            text: trimmedText,
            imageJPEGData: preparedJPEG,
            outputDimensionality: AppConfig.Defaults.embeddingDimensions
        )

        try Task.checkCancellation()

        let similarMeals: [SimilarMealMatch]
        if let embedding, !embedding.isEmpty {
            similarMeals = (try? database.findSimilarMeals(
                embedding: embedding,
                preferredContext: request.locationContext.mealContext,
                minSimilarity: AppConfig.Defaults.minMealSimilarityScore,
                limit: AppConfig.Agent.maxSimilarMealsToRetrieve
            )) ?? []
        } else {
            similarMeals = []
        }

        // 2. Construct system instruction & initial multimodal turn (including top reference meal thumbnails)
        let systemInstruction = Prompts.mealAnalysisSystemInstruction(
            profile: request.profile,
            correctionRules: correctionRules,
            topStaples: topStaples
        )

        var userParts: [GeminiPart] = []

        // Inject top visually similar confirmed past meal thumbnails as visual few-shot anchors
        let visualAnchors = similarMeals
            .filter { $0.similarity >= AppConfig.Agent.visualReferenceMinSimilarity }
            .prefix(AppConfig.Agent.maxVisualReferenceThumbnails)

        for (index, match) in visualAnchors.enumerated() {
            if let filename = match.meal.imagePath,
               let thumbData = photoStore?.loadThumbnailData(filename: filename) {
                let confirmedLabels = match.meal.items.map { "\($0.name) (\(Int($0.gramsEquivalent.rounded())) g)" }.joined(separator: ", ")
                userParts.append(.text("REFERENCE PHOTO #\(index + 1) (confirmed on \(match.meal.dateKey), \(match.meal.mealContext.displayName)): \(confirmedLabels)"))
                userParts.append(.jpeg(thumbData))
            }
        }

        let userPrompt = Prompts.mealAnalysisUserPrompt(
            inputText: trimmedText,
            mealContext: request.locationContext.mealContext,
            countryCode: request.locationContext.countryCode,
            venueName: request.locationContext.venueName,
            similarPastMeals: similarMeals
        )
        userParts.append(.text(userPrompt))

        if let preparedJPEG {
            userParts.append(.text("NEW MEAL PHOTO TO ANALYZE:"))
            userParts.append(.jpeg(preparedJPEG))
        }

        // 3. Multi-turn Gemini tool-calling loop
        let model = request.profile.geminiModel
        let thinking = model.normalizedThinkingLevel(request.profile.thinkingLevel)
        let toolDefs: [GeminiTool] = [.functions(Self.toolDeclarations())]

        var conversation: [GeminiContent] = [GeminiContent(role: "user", parts: userParts)]
        var resolvedCatalog: [String: ReferenceFoodItem] = [:]
        var toolTrace: [String] = []
        var finalRawText: String?

        for round in 0..<AppConfig.Agent.maxToolCallRounds {
            try Task.checkCancellation()
            if round == 0 {
                let memoryHint = similarMeals.isEmpty
                    ? "Reasoning about portions for \(request.locationContext.mealContext.displayName)"
                    : "Anchored with \(similarMeals.count) similar past meal\(similarMeals.count == 1 ? "" : "s")"
                onProgress?(
                    MealAnalysisProgress(
                        stage: .identifyingComponents,
                        title: "Identifying ingredients & portions...",
                        detail: memoryHint
                    )
                )
            } else {
                onProgress?(
                    MealAnalysisProgress(
                        stage: .identifyingComponents,
                        title: "Reviewing verified nutrition matches...",
                        detail: "\(resolvedCatalog.count) database record\(resolvedCatalog.count == 1 ? "" : "s") gathered"
                    )
                )
            }

            let allowTools = (round < AppConfig.Agent.maxToolCallRounds - 1)
            let response = try await gemini.generateContent(
                model: model,
                systemInstruction: systemInstruction,
                contents: conversation,
                tools: allowTools ? toolDefs : nil,
                generationConfig: GeminiGenerationConfig(
                    temperature: AppConfig.Agent.analysisTemperature,
                    thinkingConfig: GeminiThinkingConfig(thinkingLevel: thinking)
                )
            )

            try Task.checkCancellation()
            let functionCalls = response.firstFunctionCalls
            if !functionCalls.isEmpty && allowTools {
                // Preserve full model turn (including thoughtSignature) per Gemini 3/4 tool-calling spec
                if let modelContent = response.candidates?.first?.content {
                    conversation.append(modelContent)
                }

                var responseParts: [GeminiPart] = []
                for call in functionCalls {
                    try Task.checkCancellation()
                    let queryHint = call.args?["query"]?.stringValue ?? ""
                    let toolTitle = ToolName(rawValue: call.name)?.progressLabel ?? "Looking up nutrition data"
                    onProgress?(
                        MealAnalysisProgress(
                            stage: .lookingUpNutrition,
                            title: toolTitle,
                            detail: queryHint.isEmpty ? nil : "\"\(queryHint)\""
                        )
                    )

                    let (payload, items, traceEntry) = await executeToolCall(
                        call,
                        defaultCountry: request.locationContext.countryCode,
                        dietType: request.profile.dietType,
                        model: model,
                        thinkingLevel: thinking
                    )
                    for item in items {
                        resolvedCatalog[item.id] = item
                    }
                    toolTrace.append(traceEntry)
                    responseParts.append(
                        GeminiPart(
                            functionResponse: GeminiFunctionResponse(
                                name: call.name,
                                response: payload
                            )
                        )
                    )
                }
                conversation.append(GeminiContent(role: "user", parts: responseParts))
            } else {
                finalRawText = response.firstText
                break
            }
        }

        try Task.checkCancellation()
        onProgress?(
            MealAnalysisProgress(
                stage: .calculatingNutrition,
                title: "Calculating exact calories & macros...",
                detail: "Applying vegetarian guardrails & dishware math"
            )
        )

        guard let rawText = finalRawText, !rawText.isEmpty else {
            throw MealAnalyzerError.invalidAnalysisPayload("Model returned no final meal JSON.")
        }

        let jsonPayload = Self.extractJSONObject(from: rawText)
        guard let data = jsonPayload.data(using: .utf8),
              let dto = try? JSONDecoder().decode(MealAnalysisResponseDTO.self, from: data) else {
            throw MealAnalyzerError.invalidAnalysisPayload("Malformed JSON structure.")
        }

        // 4. Deterministic guardrail verification & exact macro/micronutrient computation
        let effectiveContext = dto.detectedContext
            .flatMap { MealContext(rawValue: $0.lowercased()) }
            ?? request.locationContext.mealContext

        var draftItems: [MealDraftItem] = []
        for comp in dto.components {
            if let verified = buildVerifiedDraftItem(
                from: comp,
                resolvedCatalog: resolvedCatalog,
                profile: request.profile,
                mealContext: effectiveContext
            ) {
                draftItems.append(verified)
            }
        }

        return MealDraft(
            summary: dto.mealSummary?.isEmpty == false ? dto.mealSummary! : (trimmedText ?? "Analyzed Meal"),
            mealContext: effectiveContext,
            venueName: request.locationContext.venueName,
            locationCountry: request.locationContext.countryCode,
            capturedAt: request.locationContext.capturedAt,
            items: draftItems,
            similarPastMeals: similarMeals,
            embedding: embedding,
            aiInitialProposalJSON: jsonPayload,
            toolTrace: toolTrace
        )
    }

    /// Applies a natural-language quick-fix instruction (e.g., "half the rice, swap tofu for pea protein, add ChariTea red")
    /// to an existing `MealDraft` using the same grounded tool-calling loop, while preserving verified nutrition
    /// records for unchanged items and retaining the original capture metadata/embedding.
    public func refineDraft(
        _ currentDraft: MealDraft,
        instruction: String,
        profile: UserProfile,
        onProgress: (@Sendable (MealAnalysisProgress) -> Void)? = nil
    ) async throws -> MealDraft {
        let trimmed = instruction.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw MealAnalyzerError.emptyInput
        }

        try Task.checkCancellation()
        onProgress?(
            MealAnalysisProgress(
                stage: .identifyingComponents,
                title: "Applying your quick-fix changes...",
                detail: "\"\(trimmed)\""
            )
        )

        let correctionRules = (try? database.fetchCorrectionRules(limit: AppConfig.Agent.maxCorrectionRulesInPrompt)) ?? []
        let topStaples = (try? database.searchPersonalStaples(query: nil, limit: AppConfig.Agent.maxStaplesInPrompt)) ?? []

        // Pre-seed catalog from existing draft items so unchanged components retain verified per-100g & micronutrient data
        var resolvedCatalog: [String: ReferenceFoodItem] = [:]
        var serializedComponents: [[String: Any]] = []
        for item in currentDraft.items {
            let stableID = item.matchedFoodID ?? "draft:\(item.id)"
            let synthetic = ReferenceFoodItem(
                id: stableID,
                source: item.sourceType,
                name: item.name,
                category: item.isCookedDish ? .other : .packagedFood,
                country: currentDraft.locationCountry,
                dietFlag: DietaryGuardrails.classify(name: item.name, database: database),
                per100g: item.per100g,
                servings: item.availableServings,
                hasMicronutrients: item.hasMicronutrientData,
                sourceURL: item.sourceRef,
                confidence: item.confidence,
                reconciliationNote: item.reconciliationNote
            )
            resolvedCatalog[stableID] = synthetic
            serializedComponents.append([
                "name": item.name,
                "matchedFoodId": stableID,
                "quantity": item.quantity,
                "unit": item.unit,
                "gramsEstimate": item.gramsEquivalent,
                "oilRichness": item.oilRichness.rawValue,
                "confidence": item.confidence.rawValue
            ])
        }

        let draftSummaryObj: [String: Any] = [
            "mealSummary": currentDraft.summary,
            "detectedContext": currentDraft.mealContext.rawValue,
            "components": serializedComponents
        ]
        let draftJSONData = try? JSONSerialization.data(withJSONObject: draftSummaryObj, options: [.sortedKeys])
        let draftJSONString = draftJSONData.flatMap { String(data: $0, encoding: .utf8) } ?? "{}"

        let systemInstruction = Prompts.mealAnalysisSystemInstruction(
            profile: profile,
            correctionRules: correctionRules,
            topStaples: topStaples
        )
        let userPrompt = Prompts.mealRefinementUserPrompt(
            currentDraftJSON: draftJSONString,
            userInstruction: trimmed,
            mealContext: currentDraft.mealContext,
            countryCode: currentDraft.locationCountry
        )

        let model = profile.geminiModel
        let thinking = model.normalizedThinkingLevel(profile.thinkingLevel)
        let toolDefs: [GeminiTool] = [.functions(Self.toolDeclarations())]

        var conversation: [GeminiContent] = [GeminiContent(role: "user", parts: [.text(userPrompt)])]
        var toolTrace = currentDraft.toolTrace
        var finalRawText: String?

        for round in 0..<AppConfig.Agent.maxToolCallRounds {
            try Task.checkCancellation()
            let allowTools = (round < AppConfig.Agent.maxToolCallRounds - 1)
            let response = try await gemini.generateContent(
                model: model,
                systemInstruction: systemInstruction,
                contents: conversation,
                tools: allowTools ? toolDefs : nil,
                generationConfig: GeminiGenerationConfig(
                    temperature: AppConfig.Agent.analysisTemperature,
                    thinkingConfig: GeminiThinkingConfig(thinkingLevel: thinking)
                )
            )

            try Task.checkCancellation()
            let functionCalls = response.firstFunctionCalls
            if !functionCalls.isEmpty && allowTools {
                if let modelContent = response.candidates?.first?.content {
                    conversation.append(modelContent)
                }
                var responseParts: [GeminiPart] = []
                for call in functionCalls {
                    try Task.checkCancellation()
                    let queryHint = call.args?["query"]?.stringValue ?? ""
                    let toolTitle = ToolName(rawValue: call.name)?.progressLabel ?? "Looking up nutrition data"
                    onProgress?(
                        MealAnalysisProgress(
                            stage: .lookingUpNutrition,
                            title: toolTitle,
                            detail: queryHint.isEmpty ? nil : "\"\(queryHint)\""
                        )
                    )
                    let (payload, items, traceEntry) = await executeToolCall(
                        call,
                        defaultCountry: currentDraft.locationCountry,
                        dietType: profile.dietType,
                        model: model,
                        thinkingLevel: thinking
                    )
                    for item in items {
                        resolvedCatalog[item.id] = item
                    }
                    toolTrace.append("refine:\(traceEntry)")
                    responseParts.append(
                        GeminiPart(
                            functionResponse: GeminiFunctionResponse(
                                name: call.name,
                                response: payload
                            )
                        )
                    )
                }
                conversation.append(GeminiContent(role: "user", parts: responseParts))
            } else {
                finalRawText = response.firstText
                break
            }
        }

        try Task.checkCancellation()
        onProgress?(
            MealAnalysisProgress(
                stage: .calculatingNutrition,
                title: "Updating calories & macros...",
                detail: nil
            )
        )

        guard let rawText = finalRawText, !rawText.isEmpty else {
            throw MealAnalyzerError.invalidAnalysisPayload("Model returned no refined meal JSON.")
        }

        let jsonPayload = Self.extractJSONObject(from: rawText)
        guard let data = jsonPayload.data(using: .utf8),
              let dto = try? JSONDecoder().decode(MealAnalysisResponseDTO.self, from: data) else {
            throw MealAnalyzerError.invalidAnalysisPayload("Malformed refined JSON structure.")
        }

        let effectiveContext = dto.detectedContext
            .flatMap { MealContext(rawValue: $0.lowercased()) }
            ?? currentDraft.mealContext

        var updatedItems: [MealDraftItem] = []
        var usedExistingIDs: Set<String> = []

        for comp in dto.components {
            if var verified = buildVerifiedDraftItem(
                from: comp,
                resolvedCatalog: resolvedCatalog,
                profile: profile,
                mealContext: effectiveContext
            ) {
                // Preserve item ID when updating an existing item so edit-diff learning tracks it accurately
                if let existing = currentDraft.items.first(where: { old in
                    !usedExistingIDs.contains(old.id) && (
                        (old.matchedFoodID != nil && old.matchedFoodID == verified.matchedFoodID)
                        || old.name.lowercased() == verified.name.lowercased()
                        || ("draft:\(old.id)" == comp.matchedFoodId)
                    )
                }) {
                    verified.id = existing.id
                    usedExistingIDs.insert(existing.id)
                }
                updatedItems.append(verified)
            }
        }

        return MealDraft(
            summary: dto.mealSummary?.isEmpty == false ? dto.mealSummary! : currentDraft.summary,
            mealContext: effectiveContext,
            venueName: currentDraft.venueName,
            locationCountry: currentDraft.locationCountry,
            capturedAt: currentDraft.capturedAt,
            items: updatedItems,
            similarPastMeals: currentDraft.similarPastMeals,
            embedding: currentDraft.embedding,
            aiInitialProposalJSON: currentDraft.aiInitialProposalJSON,
            toolTrace: toolTrace
        )
    }

    // MARK: - Tool Dispatch

    private func executeToolCall(
        _ call: GeminiFunctionCall,
        defaultCountry: String,
        dietType: DietaryType,
        model: GeminiModel,
        thinkingLevel: GeminiThinkingLevel
    ) async -> ([String: JSONValue], [ReferenceFoodItem], String) {
        let query = call.args?["query"]?.stringValue ?? ""
        let country = (call.args?["country"]?.stringValue ?? call.args?["country_priority"]?.stringValue ?? defaultCountry).uppercased()

        guard let tool = ToolName(rawValue: call.name) else {
            return (["error": .string("Unknown tool: \(call.name)")], [], "\(call.name)(unknown)")
        }

        var found: [ReferenceFoodItem] = []
        switch tool {
        case .searchPersonalStaples:
            let staples = (try? database.searchPersonalStaples(query: query, limit: 6)) ?? []
            found = staples.compactMap { s in
                let flag = DietaryGuardrails.classify(name: s.canonicalName, database: database)
                guard dietType.allows(flag) else { return nil }
                return ReferenceFoodItem(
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
                        ServingSize(label: "1 \(s.defaultUnit) (\(Int(s.defaultGrams.rounded())) g)", unit: s.defaultUnit, grams: s.defaultGrams),
                        ServingSize(label: "100 g", unit: "g", grams: 100)
                    ],
                    hasMicronutrients: s.hasMicronutrients
                )
            }

        case .searchLocalNutritionDB:
            found = (try? database.searchReferenceFoods(
                query: query,
                countryPriority: country,
                dietType: dietType,
                limit: 8
            )) ?? []

        case .searchOpenFoodFacts:
            found = (try? await openFoodFacts.search(
                query: query,
                country: country,
                dietType: dietType,
                limit: 6
            )) ?? []

        case .searchUSDA:
            found = (try? await usda.search(
                query: query,
                dietType: dietType,
                limit: 5
            )) ?? []

        case .lookupWebNutrition:
            if let grounded = try? await gemini.groundedWebNutritionLookup(
                query: query,
                country: country,
                dietType: dietType,
                model: model,
                thinkingLevel: thinkingLevel
            ) {
                found = [grounded.item]
            }
        }

        let encodedItems: [JSONValue] = found.map { item in
            let servingsJSON: [JSONValue] = item.servings.map { s in
                .object([
                    "label": .string(s.label),
                    "unit": .string(s.unit),
                    "grams": .number(s.grams)
                ])
            }
            return .object([
                "id": .string(item.id),
                "name": .string(item.name),
                "source": .string(item.source.badgeLabel),
                "country": .string(item.country),
                "kcalPer100g": .number(item.per100g.macros.kcal),
                "proteinGPer100g": .number(item.per100g.macros.proteinG),
                "carbsGPer100g": .number(item.per100g.macros.carbsG),
                "fatGPer100g": .number(item.per100g.macros.fatG),
                "fiberGPer100g": .number(item.per100g.macros.fiberG),
                "hasMicronutrients": .bool(item.hasMicronutrients),
                "servings": .array(servingsJSON)
            ])
        }

        let trace = "\(tool.rawValue)(\"\(query)\") -> \(found.count) hit(s)"
        return (["results": .array(encodedItems)], found, trace)
    }

    // MARK: - Deterministic Post-Analysis Guardrail & Math Builder

    private func buildVerifiedDraftItem(
        from dto: AnalyzedComponentDTO,
        resolvedCatalog: [String: ReferenceFoodItem],
        profile: UserProfile,
        mealContext: MealContext
    ) -> MealDraftItem? {
        var chosenName = dto.name.trimmingCharacters(in: .whitespacesAndNewlines)
        var chosenFoodID = dto.matchedFoodId
        var chosenConfidence = dto.confidence.flatMap { ConfidenceLevel(rawValue: $0.lowercased()) } ?? .medium
        var assumptionNote = dto.assumptionNote

        // Filter alternatives deterministically through dietary guardrails
        let safeAlternatives: [FoodAlternative] = (dto.alternatives ?? []).compactMap { alt in
            guard DietaryGuardrails.isAllowed(name: alt.name, dietType: profile.dietType, database: database) else {
                return nil
            }
            let altRef = alt.matchedFoodId.flatMap { resolvedCatalog[$0] }
            return FoodAlternative(
                name: alt.name,
                probability: alt.probability ?? 0.1,
                referenceFoodID: altRef?.id,
                per100g: altRef?.per100g
            )
        }

        // Strict vegetarian guardrail enforcement: if Gemini accidentally proposed a non-veg primary item,
        // automatically re-map to the highest-probability vegetarian alternative instead of leaking meat/fish.
        var wasGuardrailRemapped = false
        if !DietaryGuardrails.isAllowed(name: chosenName, dietType: profile.dietType, database: database) {
            if let fallbackAlt = safeAlternatives.sorted(by: { $0.probability > $1.probability }).first {
                chosenName = fallbackAlt.name
                chosenFoodID = fallbackAlt.referenceFoodID
                chosenConfidence = .low
                assumptionNote = "Auto-adjusted to vegetarian candidate by dietary guardrails."
                wasGuardrailRemapped = true
            } else {
                return nil
            }
        }

        // Prefer verified database record from tool calls over LLM fallback numbers.
        // If guardrails remapped to a vegetarian alternative without a matchedFoodId, look it up locally.
        var matchedRecord = chosenFoodID.flatMap { resolvedCatalog[$0] }
        if matchedRecord == nil && wasGuardrailRemapped {
            matchedRecord = (try? database.searchReferenceFoods(
                query: chosenName,
                countryPriority: profile.defaultCountry,
                dietType: profile.dietType,
                limit: 1
            ))?.first
        }

        let per100g: NutrientProfile
        let sourceType: NutritionSourceType
        let sourceRef: String?
        let hasMicros: Bool
        let availableServings: [ServingSize]
        let reconciliationNote: String?

        if let record = matchedRecord, profile.dietType.allows(record.dietFlag) {
            per100g = record.per100g
            sourceType = record.source
            sourceRef = record.sourceURL ?? record.id
            hasMicros = record.hasMicronutrients
            availableServings = record.servings
            reconciliationNote = record.reconciliationNote
        } else {
            let fallbackMacros = wasGuardrailRemapped ? .zero : (dto.fallbackPer100g?.toMacroNutrients() ?? .zero)
            per100g = NutrientProfile(macros: fallbackMacros, micros: .empty)
            sourceType = .aiEstimate
            sourceRef = nil
            hasMicros = false
            availableServings = [ServingSize(label: "100 g", unit: "g", grams: 100)]
            reconciliationNote = nil
            if !MealMathCalculator.isSanePer100g(fallbackMacros) {
                chosenConfidence = .low
            }
        }

        let quantity = max(0.05, dto.quantity ?? 1.0)
        let unit = (dto.unit?.isEmpty == false) ? dto.unit! : "serving"
        let computedGrams: Double
        if let est = dto.gramsEstimate, est > 0 {
            computedGrams = est
        } else {
            computedGrams = MealMathCalculator.gramsEquivalent(
                quantity: quantity,
                unit: unit,
                availableServings: availableServings,
                calibration: profile.dishwareCalibration
            )
        }

        let isPackaged = (sourceType == .openFoodFacts)
            || (matchedRecord?.category == .packagedBeverage)
            || (matchedRecord?.category == .packagedFood)
            || (mealContext == .packaged)

        let suggestedOilRichness: OilRichnessLevel = {
            guard !isPackaged,
                  let raw = dto.oilRichness?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
                  let parsed = OilRichnessLevel(rawValue: raw) else {
                return .normal
            }
            return parsed
        }()

        return MealDraftItem(
            name: chosenName,
            matchedFoodID: matchedRecord?.id,
            quantity: quantity,
            unit: unit,
            gramsEquivalent: computedGrams,
            availableServings: availableServings,
            per100g: per100g,
            oilRichness: suggestedOilRichness,
            isCookedDish: !isPackaged,
            hasMicronutrientData: hasMicros,
            sourceType: sourceType,
            sourceRef: sourceRef,
            confidence: chosenConfidence,
            assumptionNote: assumptionNote,
            reconciliationNote: reconciliationNote,
            alternatives: safeAlternatives
        )
    }

    // MARK: - Tool Schema Declarations

    public static func toolDeclarations() -> [GeminiFunctionDeclaration] {
        [
            GeminiFunctionDeclaration(
                name: ToolName.searchPersonalStaples.rawValue,
                description: "Search the user's own saved personal staples, recurring brands, and home recipes first.",
                parameters: .object([
                    "type": .string("OBJECT"),
                    "properties": .object([
                        "query": .object([
                            "type": .string("STRING"),
                            "description": .string("Food or brand name to search in personal staples.")
                        ])
                    ]),
                    "required": .array([.string("query")])
                ])
            ),
            GeminiFunctionDeclaration(
                name: ToolName.searchLocalNutritionDB.rawValue,
                description: "Search the bundled on-device Indian Nutrient Databank (INDB, 1,014 recipes), Swiss Food Composition Database (FSVO, 999 foods), and curated vegetarian staples.",
                parameters: .object([
                    "type": .string("OBJECT"),
                    "properties": .object([
                        "query": .object([
                            "type": .string("STRING"),
                            "description": .string("Food or dish name in English, German, or Hindi (e.g., 'dal tadka', 'Vollmilch', 'pea protein', 'roti').")
                        ]),
                        "country_priority": .object([
                            "type": .string("STRING"),
                            "description": .string("ISO country code to prioritize ('CH' or 'IN').")
                        ])
                    ]),
                    "required": .array([.string("query")])
                ])
            ),
            GeminiFunctionDeclaration(
                name: ToolName.searchOpenFoodFacts.rawValue,
                description: "Search Open Food Facts for packaged retail products, drinks, and branded foods with official nutrition labels and container sizes (e.g., 'ChariTea red', 'Planted chicken', 'Oatly').",
                parameters: .object([
                    "type": .string("OBJECT"),
                    "properties": .object([
                        "query": .object([
                            "type": .string("STRING"),
                            "description": .string("Brand and product name.")
                        ]),
                        "country": .object([
                            "type": .string("STRING"),
                            "description": .string("ISO country code ('CH', 'DE', 'IN', 'WORLD').")
                        ])
                    ]),
                    "required": .array([.string("query")])
                ])
            ),
            GeminiFunctionDeclaration(
                name: ToolName.searchUSDA.rawValue,
                description: "Search USDA FoodData Central for generic raw whole foods and micronutrients when not found in local databases.",
                parameters: .object([
                    "type": .string("OBJECT"),
                    "properties": .object([
                        "query": .object([
                            "type": .string("STRING"),
                            "description": .string("Generic ingredient name in English.")
                        ])
                    ]),
                    "required": .array([.string("query")])
                ])
            ),
            GeminiFunctionDeclaration(
                name: ToolName.lookupWebNutrition.rawValue,
                description: "Run a Google Search grounded web lookup to verify real manufacturer nutrition facts, bottle/pack sizes, or café/restaurant items missing from structured databases.",
                parameters: .object([
                    "type": .string("OBJECT"),
                    "properties": .object([
                        "query": .object([
                            "type": .string("STRING"),
                            "description": .string("Specific product or dish query (e.g., 'ChariTea red bottle 330ml nutrition').")
                        ]),
                        "country": .object([
                            "type": .string("STRING"),
                            "description": .string("Target market country code ('CH', 'IN').")
                        ])
                    ]),
                    "required": .array([.string("query")])
                ])
            )
        ]
    }

    private static func extractJSONObject(from text: String) -> String {
        guard let start = text.firstIndex(of: "{"), let end = text.lastIndex(of: "}") else {
            return text
        }
        return String(text[start...end])
    }
}

// MARK: - Structured Response DTOs

private struct MealAnalysisResponseDTO: Decodable {
    let mealSummary: String?
    let detectedContext: String?
    let components: [AnalyzedComponentDTO]
}

private struct AnalyzedComponentDTO: Decodable {
    let name: String
    let matchedFoodId: String?
    let quantity: Double?
    let unit: String?
    let gramsEstimate: Double?
    let oilRichness: String?
    let confidence: String?
    let assumptionNote: String?
    let fallbackPer100g: FallbackMacrosDTO?
    let alternatives: [AnalyzedAlternativeDTO]?
}

private struct AnalyzedAlternativeDTO: Decodable {
    let name: String
    let probability: Double?
    let matchedFoodId: String?
}

private struct FallbackMacrosDTO: Decodable {
    let kcal: Double?
    let proteinG: Double?
    let carbsG: Double?
    let fatG: Double?
    let fiberG: Double?
    let sugarG: Double?
    let saturatedFatG: Double?

    func toMacroNutrients() -> MacroNutrients {
        MacroNutrients(
            kcal: max(0, kcal ?? 0),
            proteinG: max(0, proteinG ?? 0),
            carbsG: max(0, carbsG ?? 0),
            fatG: max(0, fatG ?? 0),
            fiberG: max(0, fiberG ?? 0),
            sugarG: max(0, sugarG ?? 0),
            saturatedFatG: max(0, saturatedFatG ?? 0)
        )
    }
}

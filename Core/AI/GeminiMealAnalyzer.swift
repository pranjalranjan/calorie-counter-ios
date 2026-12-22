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
    public var isContextUserSelected: Bool

    public init(
        inputText: String?,
        rawImageData: Data?,
        locationContext: ResolvedMealLocation,
        profile: UserProfile,
        isContextUserSelected: Bool = false
    ) {
        self.inputText = inputText
        self.rawImageData = rawImageData
        self.locationContext = locationContext
        self.profile = profile
        self.isContextUserSelected = isContextUserSelected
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

        // 0. Smart on-device fast-path (0 API calls):
        // For text-only entries, reuse an exact previously logged meal (same context or packaged)
        // or Personal Staple (with optional explicit quantity like "200g pea protein chunks") instantly.
        if preparedJPEG == nil, let text = trimmedText, !text.isEmpty,
           let localDraft = tryResolveFromLocalMemory(
               inputText: text,
               locationContext: request.locationContext,
               profile: request.profile
           ) {
            onProgress?(
                MealAnalysisProgress(
                    stage: .calculatingNutrition,
                    title: "Matched from your saved meal memory",
                    detail: "Instant on-device match — 0 API calls"
                )
            )
            return localDraft
        }

        // 1. Retrieve personal memory (correction rules, top staples, and multimodal visual memory for photos)
        let correctionRules = (try? database.fetchCorrectionRules(limit: AppConfig.Agent.maxCorrectionRulesInPrompt)) ?? []
        let topStaples = (try? database.searchPersonalStaples(query: nil, limit: AppConfig.Agent.maxStaplesInPrompt)) ?? []

        var apiUsage = MealAPIUsageSummary.zero

        // Only call gemini-embedding-2 when a photo is attached (visual few-shot memory); text-only logs
        // already leverage zero-API local memory fast-path, Personal Staples, and Correction Rules.
        let embedding: [Float]?
        if preparedJPEG != nil {
            apiUsage.recordEmbeddingCall()
            embedding = try? await gemini.embedMultimodal(
                text: trimmedText,
                imageJPEGData: preparedJPEG,
                outputDimensionality: AppConfig.Defaults.embeddingDimensions
            )
        } else {
            embedding = nil
        }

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

        // 2. Construct system instruction & initial multimodal turn (including top reference meal thumbnail)
        let systemInstruction = Prompts.mealAnalysisSystemInstruction(
            profile: request.profile,
            correctionRules: correctionRules,
            topStaples: topStaples
        )

        var userParts: [GeminiPart] = []

        // Inject top visually similar confirmed past meal thumbnail as a visual few-shot anchor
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
            similarPastMeals: similarMeals,
            isContextUserSelected: request.isContextUserSelected
        )
        userParts.append(.text(userPrompt))

        if let preparedJPEG {
            userParts.append(.text("NEW MEAL PHOTO TO ANALYZE:"))
            userParts.append(.jpeg(preparedJPEG))
        }

        // 3. Multi-turn Gemini tool-calling loop with smart per-round thinking budgets & web-search caps
        let model = request.profile.geminiModel
        let thinking = model.normalizedThinkingLevel(request.profile.thinkingLevel)
        var resolvedCatalog: [String: ReferenceFoodItem] = [:]
        var toolTrace: [String] = []

        let memoryHint = similarMeals.isEmpty
            ? "Reasoning about portions for \(request.locationContext.mealContext.displayName)"
            : "Anchored with \(similarMeals.count) similar past meal\(similarMeals.count == 1 ? "" : "s")"

        let loopResult = try await runGroundedMealLoop(
            initialUserParts: userParts,
            systemInstruction: systemInstruction,
            resolvedCatalog: &resolvedCatalog,
            toolTrace: &toolTrace,
            apiUsage: &apiUsage,
            tracePrefix: "",
            defaultCountry: request.locationContext.countryCode,
            dietType: request.profile.dietType,
            model: model,
            thinking: thinking,
            initialRoundHint: memoryHint,
            onProgress: onProgress
        )

        try Task.checkCancellation()
        onProgress?(
            MealAnalysisProgress(
                stage: .calculatingNutrition,
                title: "Calculating exact calories & macros...",
                detail: "Applying vegetarian guardrails & dishware math"
            )
        )

        let dto = loopResult.dto
        let jsonPayload = loopResult.jsonPayload

        // 4. Deterministic guardrail verification & exact macro/micronutrient computation
        let aiContext = dto.detectedContext.flatMap { MealContext(rawValue: $0.lowercased()) }
        let effectiveContext: MealContext = {
            if request.isContextUserSelected {
                return request.locationContext.mealContext
            }
            if (request.locationContext.mealContext == .homeCooked || request.locationContext.mealContext == .officeCafeteria),
               aiContext == .restaurant,
               !Self.textExplicitlyMentionsRestaurant(trimmedText) {
                return request.locationContext.mealContext
            }
            return aiContext ?? request.locationContext.mealContext
        }()

        var draftItems: [MealDraftItem] = []
        for comp in dto.components {
            if let verified = buildVerifiedDraftItem(
                from: comp,
                resolvedCatalog: resolvedCatalog,
                profile: request.profile,
                mealContext: effectiveContext,
                inputText: trimmedText
            ) {
                draftItems.append(verified)
            }
        }

        return MealDraft(
            summary: dto.mealSummary?.isEmpty == false ? dto.mealSummary! : (trimmedText ?? "Analyzed Meal"),
            mealContext: effectiveContext,
            venueName: (effectiveContext == .restaurant || effectiveContext == .officeCafeteria)
                && effectiveContext == request.locationContext.mealContext
                ? request.locationContext.venueName
                : nil,
            locationCountry: request.locationContext.countryCode,
            capturedAt: request.locationContext.capturedAt,
            items: draftItems,
            similarPastMeals: similarMeals,
            embedding: embedding,
            aiInitialProposalJSON: jsonPayload,
            toolTrace: toolTrace,
            apiUsage: apiUsage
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
        let refineThinking = model.normalizedThinkingLevel(
            AppConfig.Thinking.capped(profile.thinkingLevel, max: AppConfig.Thinking.toolFollowUp)
        )
        var toolTrace = currentDraft.toolTrace
        var apiUsage = currentDraft.apiUsage

        let loopResult = try await runGroundedMealLoop(
            initialUserParts: [.text(userPrompt)],
            systemInstruction: systemInstruction,
            resolvedCatalog: &resolvedCatalog,
            toolTrace: &toolTrace,
            apiUsage: &apiUsage,
            tracePrefix: "refine:",
            defaultCountry: currentDraft.locationCountry,
            dietType: profile.dietType,
            model: model,
            thinking: refineThinking,
            initialRoundHint: nil,
            onProgress: onProgress
        )

        try Task.checkCancellation()
        onProgress?(
            MealAnalysisProgress(
                stage: .calculatingNutrition,
                title: "Updating calories & macros...",
                detail: nil
            )
        )

        let dto = loopResult.dto

        let aiContext = dto.detectedContext.flatMap { MealContext(rawValue: $0.lowercased()) }
        let effectiveContext: MealContext = {
            if (currentDraft.mealContext == .homeCooked || currentDraft.mealContext == .officeCafeteria),
               aiContext == .restaurant,
               !Self.textExplicitlyMentionsRestaurant(trimmed) {
                return currentDraft.mealContext
            }
            return aiContext ?? currentDraft.mealContext
        }()

        var updatedItems: [MealDraftItem] = []
        var usedExistingIDs: Set<String> = []

        for comp in dto.components {
            if var verified = buildVerifiedDraftItem(
                from: comp,
                resolvedCatalog: resolvedCatalog,
                profile: profile,
                mealContext: effectiveContext,
                inputText: trimmed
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
            toolTrace: toolTrace,
            apiUsage: apiUsage
        )
    }

    // MARK: - Grounded Multi-Turn Tool Loop & JSON Finalization Recovery

    private struct GroundedLoopResult {
        let dto: MealAnalysisResponseDTO
        let jsonPayload: String
    }

    /// Executes the multi-turn Gemini tool-calling loop while ALWAYS keeping `tools` attached to avoid
    /// tool/history wire mismatches. If the loop exhausts rounds or returns empty / non-JSON output
    /// (e.g., `MALFORMED_FUNCTION_CALL` or thought-only response on a complex multi-ingredient photo),
    /// it runs a clean tool-free JSON finalization turn with `responseMimeType: "application/json"`.
    private func runGroundedMealLoop(
        initialUserParts: [GeminiPart],
        systemInstruction: String,
        resolvedCatalog: inout [String: ReferenceFoodItem],
        toolTrace: inout [String],
        apiUsage: inout MealAPIUsageSummary,
        tracePrefix: String,
        defaultCountry: String,
        dietType: DietaryType,
        model: GeminiModel,
        thinking: GeminiThinkingLevel,
        initialRoundHint: String?,
        onProgress: (@Sendable (MealAnalysisProgress) -> Void)?
    ) async throws -> GroundedLoopResult {
        let toolDefs: [GeminiTool] = [.functions(Self.toolDeclarations())]
        var conversation: [GeminiContent] = [GeminiContent(role: "user", parts: initialUserParts)]
        var lastFinishReason: String?
        var lastFinishMessage: String?
        var webLookupCallsUsed = 0

        let followUpThinking = model.normalizedThinkingLevel(
            AppConfig.Thinking.capped(thinking, max: AppConfig.Thinking.toolFollowUp)
        )

        for round in 0..<AppConfig.Agent.maxToolCallRounds {
            try Task.checkCancellation()
            if let initialRoundHint {
                if round == 0 {
                    onProgress?(
                        MealAnalysisProgress(
                            stage: .identifyingComponents,
                            title: "Identifying ingredients & portions...",
                            detail: initialRoundHint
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
            }

            let roundThinking = (round == 0) ? thinking : followUpThinking
            let response = try await gemini.generateContent(
                model: model,
                systemInstruction: systemInstruction,
                contents: conversation,
                tools: toolDefs,
                generationConfig: GeminiGenerationConfig(
                    temperature: AppConfig.Agent.analysisTemperature,
                    thinkingConfig: GeminiThinkingConfig(thinkingLevel: roundThinking)
                )
            )
            apiUsage.recordGenerateResponse(response.usageMetadata)

            try Task.checkCancellation()
            lastFinishReason = response.firstFinishReason ?? lastFinishReason
            lastFinishMessage = response.firstFinishMessage ?? lastFinishMessage

            let functionCalls = response.firstFunctionCalls
            if !functionCalls.isEmpty {
                // Preserve full model turn (including thought & thoughtSignature) per Gemini 3/4 spec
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
                        defaultCountry: defaultCountry,
                        dietType: dietType,
                        model: model,
                        thinkingLevel: thinking,
                        webLookupCallsUsed: &webLookupCallsUsed,
                        apiUsage: &apiUsage
                    )
                    for item in items {
                        resolvedCatalog[item.id] = item
                    }
                    toolTrace.append("\(tracePrefix)\(traceEntry)")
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
                if let rawText = response.firstText,
                   let decoded = Self.decodeMealDTO(from: rawText) {
                    return decoded
                }
                // Model returned empty text, MALFORMED_FUNCTION_CALL, thought-only parts, or malformed JSON;
                // break cleanly into the dedicated tool-free JSON finalization turn below.
                break
            }
        }

        // Dedicated clean tool-free JSON finalization recovery turn (guaranteed structured JSON output)
        return try await synthesizeFinalMealJSON(
            initialUserParts: initialUserParts,
            systemInstruction: systemInstruction,
            resolvedCatalog: resolvedCatalog,
            toolTrace: &toolTrace,
            apiUsage: &apiUsage,
            tracePrefix: tracePrefix,
            model: model,
            thinking: followUpThinking,
            priorFinishReason: lastFinishReason,
            priorFinishMessage: lastFinishMessage,
            onProgress: onProgress
        )
    }

    private func synthesizeFinalMealJSON(
        initialUserParts: [GeminiPart],
        systemInstruction: String,
        resolvedCatalog: [String: ReferenceFoodItem],
        toolTrace: inout [String],
        apiUsage: inout MealAPIUsageSummary,
        tracePrefix: String,
        model: GeminiModel,
        thinking: GeminiThinkingLevel,
        priorFinishReason: String?,
        priorFinishMessage: String?,
        onProgress: (@Sendable (MealAnalysisProgress) -> Void)?
    ) async throws -> GroundedLoopResult {
        try Task.checkCancellation()
        onProgress?(
            MealAnalysisProgress(
                stage: .calculatingNutrition,
                title: "Finalizing meal breakdown...",
                detail: resolvedCatalog.isEmpty
                    ? "Structuring final nutrition JSON"
                    : "\(resolvedCatalog.count) verified record\(resolvedCatalog.count == 1 ? "" : "s") ready"
            )
        )

        let catalogSummary = Self.formatResolvedCatalogForFinalization(resolvedCatalog)
        var finalUserParts = initialUserParts
        finalUserParts.append(.text(Prompts.mealAnalysisFinalizationUserPrompt(catalogSummary: catalogSummary)))

        let finalResponse = try await gemini.generateContent(
            model: model,
            systemInstruction: systemInstruction,
            contents: [GeminiContent(role: "user", parts: finalUserParts)],
            tools: nil,
            generationConfig: GeminiGenerationConfig(
                temperature: AppConfig.Agent.analysisTemperature,
                responseMimeType: "application/json",
                thinkingConfig: GeminiThinkingConfig(thinkingLevel: thinking)
            )
        )
        apiUsage.recordGenerateResponse(finalResponse.usageMetadata)

        try Task.checkCancellation()
        if let rawText = finalResponse.firstText,
           let decoded = Self.decodeMealDTO(from: rawText) {
            toolTrace.append("\(tracePrefix)finalization_json_synthesis")
            return decoded
        }

        let finishReason = finalResponse.firstFinishReason ?? priorFinishReason
        let finishMessage = finalResponse.firstFinishMessage ?? priorFinishMessage
        var diagnosticParts: [String] = []
        if let finishReason, !finishReason.isEmpty {
            diagnosticParts.append("finishReason=\(finishReason)")
        }
        if let finishMessage, !finishMessage.isEmpty {
            diagnosticParts.append(finishMessage)
        }
        let suffix = diagnosticParts.isEmpty ? "" : " (\(diagnosticParts.joined(separator: ": ")))"

        if finalResponse.firstText == nil {
            throw MealAnalyzerError.invalidAnalysisPayload("Model returned no final meal JSON\(suffix).")
        } else {
            throw MealAnalyzerError.invalidAnalysisPayload("Malformed JSON structure\(suffix).")
        }
    }

    private static func formatResolvedCatalogForFinalization(_ catalog: [String: ReferenceFoodItem]) -> String {
        guard !catalog.isEmpty else { return "" }
        let sortedItems = catalog.values
            .sorted { $0.id < $1.id }
            .prefix(AppConfig.Agent.maxCatalogItemsInFinalization)

        return sortedItems.map { item in
            let m = item.per100g.macros
            let serving = item.defaultServing
            return "- id: \"\(item.id)\" | name: \"\(item.name)\" | source: \(item.source.badgeLabel) | " +
                "per100g: \(Int(m.kcal.rounded())) kcal (P \(String(format: "%.1f", m.proteinG))g, " +
                "C \(String(format: "%.1f", m.carbsG))g, F \(String(format: "%.1f", m.fatG))g) | " +
                "defaultServing: \(serving.label) (\(Int(serving.grams.rounded()))g)"
        }.joined(separator: "\n")
    }

    private static func decodeMealDTO(from rawText: String) -> GroundedLoopResult? {
        let jsonPayload = extractJSONObject(from: rawText)
        guard let data = jsonPayload.data(using: .utf8),
              let dto = try? JSONDecoder().decode(MealAnalysisResponseDTO.self, from: data) else {
            return nil
        }
        return GroundedLoopResult(dto: dto, jsonPayload: jsonPayload)
    }

    // MARK: - Tool Dispatch

    private func executeToolCall(
        _ call: GeminiFunctionCall,
        defaultCountry: String,
        dietType: DietaryType,
        model: GeminiModel,
        thinkingLevel: GeminiThinkingLevel,
        webLookupCallsUsed: inout Int,
        apiUsage: inout MealAPIUsageSummary
    ) async -> ([String: JSONValue], [ReferenceFoodItem], String) {
        let query = call.args?["query"]?.stringValue ?? ""
        let country = (call.args?["country"]?.stringValue ?? call.args?["country_priority"]?.stringValue ?? defaultCountry).uppercased()

        guard let tool = ToolName(rawValue: call.name) else {
            return (["error": .string("Unknown tool: \(call.name)")], [], "\(call.name)(unknown)")
        }

        var found: [ReferenceFoodItem] = []
        var customNotice: String?
        var traceSuffix: String?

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
            // 1. Free on-device short-circuit: if Gemini skipped search_local_nutrition_db for a standard dish
            //    already verified in bundled INDB (and isn't asking for a restaurant/menu), serve it locally ($0).
            if !Self.textExplicitlyMentionsRestaurant(query),
               let localHits = try? database.searchReferenceFoods(
                   query: query,
                   countryPriority: country,
                   dietType: dietType,
                   limit: 6
               ),
               let reliableLocal = localHits.first(where: {
                   MealMathCalculator.isReliableHomeRecipeMatch(dishName: query, candidate: $0)
               }) {
                found = [reliableLocal]
                traceSuffix = "local_db_hit(0 API calls)"
                break
            }

            // 2. Enforce per-meal paid Google Search grounding cap so one plate never triggers runaway calls.
            guard webLookupCallsUsed < AppConfig.Agent.maxWebLookupsPerMeal else {
                customNotice = "Web search budget (\(AppConfig.Agent.maxWebLookupsPerMeal) max per meal) reached. Reuse existing local/OFF/USDA results or provide a realistic vegetarian fallbackPer100g."
                traceSuffix = "skipped(web budget cap)"
                break
            }

            let webThinking = model.normalizedThinkingLevel(
                AppConfig.Thinking.capped(thinkingLevel, max: AppConfig.Thinking.groundedNutritionLookup)
            )
            if let grounded = try? await gemini.groundedWebNutritionLookup(
                query: query,
                country: country,
                dietType: dietType,
                model: model,
                thinkingLevel: webThinking
            ) {
                found = [grounded.item]
                if grounded.wasCacheHit {
                    traceSuffix = "cache_hit(0 API calls)"
                } else {
                    webLookupCallsUsed += 1
                    apiUsage.recordGenerateResponse(grounded.usage, isWebSearch: true)
                }
            } else {
                // Count failed/empty uncached network attempts against budget too to avoid retry loops
                webLookupCallsUsed += 1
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

        var responsePayload: [String: JSONValue] = ["results": .array(encodedItems)]
        if let customNotice {
            responsePayload["notice"] = .string(customNotice)
        }
        let detail = traceSuffix ?? "\(found.count) hit(s)"
        let trace = "\(tool.rawValue)(\"\(query)\") -> \(detail)"
        return (responsePayload, found, trace)
    }

    // MARK: - Deterministic Post-Analysis Guardrail & Math Builder

    private func buildVerifiedDraftItem(
        from dto: AnalyzedComponentDTO,
        resolvedCatalog: [String: ReferenceFoodItem],
        profile: UserProfile,
        mealContext: MealContext,
        inputText: String? = nil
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

        // Home-cooked recipe fidelity guardrail: never leak "(restaurant style)" / takeaway recipes into
        // a Home-cooked meal when a verified home-cooked local recipe exists (e.g. INDB Palak Paneer).
        let wasRestaurantLabeled = MealMathCalculator.isRestaurantStyleLabel(chosenName)
            || (matchedRecord.map { MealMathCalculator.isRestaurantStyleLabel($0.name) } ?? false)
        var swappedToLocalHomeRecipe = false

        if mealContext == .homeCooked && wasRestaurantLabeled {
            let cleanedName = MealMathCalculator.strippingRestaurantStyleSuffix(from: chosenName)
            let localCandidates = (try? database.searchReferenceFoods(
                query: cleanedName,
                countryPriority: profile.defaultCountry,
                dietType: profile.dietType,
                limit: 8
            )) ?? []

            if let homeMatch = localCandidates.first(where: {
                MealMathCalculator.isReliableHomeRecipeMatch(dishName: cleanedName, candidate: $0)
            }) {
                matchedRecord = homeMatch
                chosenName = homeMatch.name
                assumptionNote = "Matched home-cooked recipe (\(homeMatch.name)) for Home-cooked setting."
                swappedToLocalHomeRecipe = true
            } else {
                chosenName = cleanedName
            }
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
            guard !isPackaged else { return .normal }
            var level = dto.oilRichness
                .flatMap { OilRichnessLevel(rawValue: $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()) }
                ?? .normal

            if mealContext == .homeCooked {
                if swappedToLocalHomeRecipe {
                    if level == .rich { level = .normal }
                } else if wasRestaurantLabeled {
                    // Restaurant-style base record with no local home swap: step down fat richness
                    level = (level == .rich) ? .normal : .light
                } else if level == .rich && !Self.textExplicitlyMentionsRichOil(inputText) {
                    level = .normal
                }
            }
            return level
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

    private static func textExplicitlyMentionsRestaurant(_ text: String?) -> Bool {
        guard let lower = text?.lowercased(), !lower.isEmpty else { return false }
        let markers = [
            "restaurant", "takeout", "take-out", "takeaway", "take-away",
            "delivery", "ordered", "dhaba", "uber eats", "just eat", "swiggy", "zomato"
        ]
        return markers.contains(where: { lower.contains($0) })
    }

    private static func textExplicitlyMentionsRichOil(_ text: String?) -> Bool {
        guard let lower = text?.lowercased(), !lower.isEmpty else { return false }
        let markers = [
            "extra oil", "extra ghee", "lots of ghee", "lots of butter", "extra butter",
            "heavy cream", "double cream", "deep fried", "deep-fried", "very oily", "rich gravy"
        ]
        return markers.contains(where: { lower.contains($0) })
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

    // MARK: - Smart On-Device Local Memory Fast-Path (0 API Calls)

    private func tryResolveFromLocalMemory(
        inputText: String,
        locationContext: ResolvedMealLocation,
        profile: UserProfile
    ) -> MealDraft? {
        let normalizedQuery = Self.normalizeForExactMatch(inputText)
        guard !normalizedQuery.isEmpty else { return nil }

        // 1. Reuse an exact previously logged meal (same context, or packaged which is context-invariant)
        let recentMeals = (try? database.searchMeals(
            query: "",
            context: nil,
            limit: AppConfig.Memory.localFastPathRecentMealsLimit
        )) ?? []

        if let matchedMeal = recentMeals.first(where: { meal in
            guard !meal.items.isEmpty else { return false }
            let contextCompatible = (meal.mealContext == locationContext.mealContext)
                || (meal.mealContext == .packaged)
            guard contextCompatible else { return false }

            let inputMatches = meal.inputText.map(Self.normalizeForExactMatch) == normalizedQuery
            let singleItemMatches = meal.items.count == 1
                && Self.normalizeForExactMatch(meal.items[0].name) == normalizedQuery
            guard inputMatches || singleItemMatches else { return false }

            return meal.items.allSatisfy {
                DietaryGuardrails.isAllowed(name: $0.name, dietType: profile.dietType, database: database)
            }
        }) {
            let draftItems: [MealDraftItem] = matchedMeal.items.map { item in
                let isPackaged = (matchedMeal.mealContext == .packaged) || (item.sourceType == .openFoodFacts)
                let measureUnit = item.unit.lowercased() == "ml" ? "ml" : "g"
                let baseServings: [ServingSize] = [
                    ServingSize(
                        label: "Logged (\(Int(item.gramsEquivalent.rounded())) \(measureUnit))",
                        unit: item.unit,
                        grams: item.gramsEquivalent
                    ),
                    ServingSize(label: "100 \(measureUnit)", unit: measureUnit, grams: 100)
                ]
                var draftItem = MealDraftItem(
                    name: item.name,
                    matchedFoodID: item.sourceRef,
                    quantity: item.quantity,
                    unit: item.unit,
                    gramsEquivalent: item.gramsEquivalent,
                    availableServings: baseServings,
                    per100g: item.per100g,
                    oilRichness: .normal,
                    isCookedDish: !isPackaged,
                    hasMicronutrientData: item.hasMicronutrientData,
                    sourceType: item.sourceType,
                    sourceRef: item.sourceRef,
                    confidence: .high,
                    assumptionNote: "Reused from your logged meal on \(matchedMeal.dateKey) (0 API calls).",
                    alternatives: item.alternatives
                )
                draftItem.computedNutrition = item.computedNutrition
                return draftItem
            }

            let summary = matchedMeal.inputText?.trimmingCharacters(in: .whitespacesAndNewlines)
            let resolvedSummary = (summary?.isEmpty == false)
                ? summary!
                : matchedMeal.items.map(\.name).joined(separator: ", ")

            return MealDraft(
                summary: resolvedSummary,
                mealContext: matchedMeal.mealContext,
                venueName: locationContext.venueName ?? matchedMeal.venueName,
                locationCountry: locationContext.countryCode,
                capturedAt: Date(),
                items: draftItems,
                similarPastMeals: [SimilarMealMatch(meal: matchedMeal, similarity: 1.0)],
                embedding: matchedMeal.multimodalEmbedding,
                toolTrace: ["local_memory_fast_path(previous_meal: \(matchedMeal.dateKey))"]
            )
        }

        // 2. Reuse a Personal Staple (exact name/alias match, or "<qty>[g|ml|x] <staple>")
        let allStaples = (try? database.searchPersonalStaples(
            query: nil,
            limit: AppConfig.Memory.localFastPathMaxStaples
        )) ?? []

        let eligibleStaples = allStaples.filter { staple in
            let contextCompatible = (staple.usualContext == locationContext.mealContext)
                || (staple.usualContext == .packaged)
            guard contextCompatible else { return false }
            return DietaryGuardrails.isAllowed(
                name: staple.canonicalName,
                dietType: profile.dietType,
                database: database
            )
        }

        if let exactStaple = eligibleStaples.first(where: { Self.matchesStaple($0, normalizedKey: normalizedQuery) }) {
            return makeStapleDraft(
                staple: exactStaple,
                grams: exactStaple.defaultGrams,
                quantity: exactStaple.defaultQuantity,
                unit: exactStaple.defaultUnit,
                locationContext: locationContext
            )
        }

        if let parsed = Self.parseLeadingQuantity(from: inputText) {
            let remainderKey = Self.normalizeForExactMatch(parsed.remainder)
            if let staple = eligibleStaples.first(where: { Self.matchesStaple($0, normalizedKey: remainderKey) }) {
                if let unit = parsed.unit, ["g", "gm", "gms", "gram", "grams", "ml"].contains(unit) {
                    guard (1...3000).contains(parsed.amount) else { return nil }
                    let normalizedUnit = unit == "ml" ? "ml" : "g"
                    return makeStapleDraft(
                        staple: staple,
                        grams: parsed.amount,
                        quantity: parsed.amount,
                        unit: normalizedUnit,
                        locationContext: locationContext
                    )
                } else {
                    guard (0.1...20).contains(parsed.amount) else { return nil }
                    return makeStapleDraft(
                        staple: staple,
                        grams: staple.defaultGrams * parsed.amount,
                        quantity: staple.defaultQuantity * parsed.amount,
                        unit: staple.defaultUnit,
                        locationContext: locationContext
                    )
                }
            }
        }

        return nil
    }

    private func makeStapleDraft(
        staple: PersonalStaple,
        grams: Double,
        quantity: Double,
        unit: String,
        locationContext: ResolvedMealLocation
    ) -> MealDraft {
        let measureUnit = unit.lowercased() == "ml" || staple.defaultUnit.lowercased() == "ml" ? "ml" : "g"
        var servings: [ServingSize] = [
            ServingSize(
                label: "Usual (\(Int(staple.defaultGrams.rounded())) \(measureUnit))",
                unit: staple.defaultUnit,
                grams: staple.defaultGrams
            ),
            ServingSize(label: "100 \(measureUnit)", unit: measureUnit, grams: 100)
        ]
        if abs(grams - staple.defaultGrams) > 1.0 && abs(grams - 100.0) > 1.0 {
            servings.insert(
                ServingSize(
                    label: "Requested (\(Int(grams.rounded())) \(measureUnit))",
                    unit: unit,
                    grams: grams
                ),
                at: 0
            )
        }

        let item = MealDraftItem(
            name: staple.canonicalName,
            matchedFoodID: "staple:\(staple.id)",
            quantity: quantity,
            unit: unit,
            gramsEquivalent: grams,
            availableServings: servings,
            per100g: staple.per100g,
            oilRichness: .normal,
            isCookedDish: staple.usualContext != .packaged,
            hasMicronutrientData: staple.hasMicronutrients,
            sourceType: .personalStaple,
            sourceRef: "staple:\(staple.id)",
            confidence: .high,
            assumptionNote: "Matched instantly from your Personal Staples (logged \(staple.usageCount)×) — 0 API calls."
        )

        return MealDraft(
            summary: staple.canonicalName,
            mealContext: staple.usualContext,
            venueName: locationContext.venueName,
            locationCountry: locationContext.countryCode,
            capturedAt: Date(),
            items: [item],
            toolTrace: ["local_memory_fast_path(personal_staple: \(staple.canonicalName))"]
        )
    }

    private static func matchesStaple(_ staple: PersonalStaple, normalizedKey: String) -> Bool {
        if normalizeForExactMatch(staple.canonicalName) == normalizedKey {
            return true
        }
        return staple.aliases.contains(where: { normalizeForExactMatch($0) == normalizedKey })
    }

    private static func normalizeForExactMatch(_ text: String) -> String {
        let folded = text.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US_POSIX"))
        let cleaned = folded.unicodeScalars.map { CharacterSet.alphanumerics.contains($0) ? Character($0) : " " }
        return String(cleaned)
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")
    }

    private static func parseLeadingQuantity(from rawText: String) -> (amount: Double, unit: String?, remainder: String)? {
        let lower = rawText.lowercased()
        let multiItemMarkers = [",", "+", "&", " and ", " with "]
        if multiItemMarkers.contains(where: { lower.contains($0) }) {
            return nil
        }

        guard let regex = try? NSRegularExpression(
            pattern: #"^\s*(\d+(?:[.,]\d+)?)\s*(g|gm|gms|gram|grams|ml|x)?\s+(.+?)\s*$"#,
            options: [.caseInsensitive]
        ) else {
            return nil
        }
        let nsRange = NSRange(rawText.startIndex..<rawText.endIndex, in: rawText)
        guard let match = regex.firstMatch(in: rawText, range: nsRange),
              let amountRange = Range(match.range(at: 1), in: rawText),
              let remainderRange = Range(match.range(at: 3), in: rawText) else {
            return nil
        }

        let amountStr = rawText[amountRange].replacingOccurrences(of: ",", with: ".")
        guard let amount = Double(amountStr), amount > 0 else { return nil }

        let unit: String?
        if let unitRange = Range(match.range(at: 2), in: rawText) {
            unit = rawText[unitRange].lowercased()
        } else {
            unit = nil
        }
        let remainder = String(rawText[remainderRange])
        return (amount, unit, remainder)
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

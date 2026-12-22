import Foundation

public enum GeminiError: LocalizedError {
    case missingAPIKey
    case invalidURL
    case httpError(statusCode: Int, message: String)
    case emptyResponse
    case decodingFailed(String)

    public var errorDescription: String? {
        switch self {
        case .missingAPIKey:
            return "Gemini API key not configured. Add it in Profile -> API Keys (stored securely in iOS Keychain)."
        case .invalidURL:
            return "Invalid Gemini API endpoint URL."
        case .httpError(let statusCode, let message):
            return "Gemini API error (HTTP \(statusCode)): \(message)"
        case .emptyResponse:
            return "Gemini returned an empty response."
        case .decodingFailed(let detail):
            return "Could not decode Gemini response: \(detail)"
        }
    }
}

/// Type-safe JSON value container for Gemini tool schemas, function calls, and responses.
public enum JSONValue: Codable, Equatable, Sendable {
    case string(String)
    case number(Double)
    case bool(Bool)
    case object([String: JSONValue])
    case array([JSONValue])
    case null

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let b = try? container.decode(Bool.self) {
            self = .bool(b)
        } else if let n = try? container.decode(Double.self) {
            self = .number(n)
        } else if let s = try? container.decode(String.self) {
            self = .string(s)
        } else if let arr = try? container.decode([JSONValue].self) {
            self = .array(arr)
        } else if let obj = try? container.decode([String: JSONValue].self) {
            self = .object(obj)
        } else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Unsupported JSONValue")
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .string(let s): try container.encode(s)
        case .number(let n): try container.encode(n)
        case .bool(let b): try container.encode(b)
        case .object(let o): try container.encode(o)
        case .array(let a): try container.encode(a)
        case .null: try container.encodeNil()
        }
    }

    public var stringValue: String? {
        if case .string(let s) = self { return s }
        return nil
    }

    public var doubleValue: Double? {
        if case .number(let n) = self { return n }
        return nil
    }

    public var objectValue: [String: JSONValue]? {
        if case .object(let o) = self { return o }
        return nil
    }
}

// MARK: - Gemini REST Wire Types

public struct GeminiContent: Codable, Sendable {
    public let role: String?
    public let parts: [GeminiPart]

    enum CodingKeys: String, CodingKey {
        case role
        case parts
    }

    public init(role: String? = "user", parts: [GeminiPart]) {
        self.role = role
        self.parts = parts
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.role = try container.decodeIfPresent(String.self, forKey: .role)
        self.parts = try container.decodeIfPresent([GeminiPart].self, forKey: .parts) ?? []
    }
}

public struct GeminiPart: Codable, Sendable {
    public let text: String?
    public let inlineData: GeminiInlineData?
    public let functionCall: GeminiFunctionCall?
    public let functionResponse: GeminiFunctionResponse?
    public let thought: Bool?
    public let thoughtSignature: String?

    public init(
        text: String? = nil,
        inlineData: GeminiInlineData? = nil,
        functionCall: GeminiFunctionCall? = nil,
        functionResponse: GeminiFunctionResponse? = nil,
        thought: Bool? = nil,
        thoughtSignature: String? = nil
    ) {
        self.text = text
        self.inlineData = inlineData
        self.functionCall = functionCall
        self.functionResponse = functionResponse
        self.thought = thought
        self.thoughtSignature = thoughtSignature
    }

    public static func text(_ value: String) -> GeminiPart {
        GeminiPart(text: value)
    }

    public static func jpeg(_ data: Data) -> GeminiPart {
        GeminiPart(inlineData: GeminiInlineData(mimeType: "image/jpeg", data: data.base64EncodedString()))
    }
}

public struct GeminiInlineData: Codable, Sendable {
    public let mimeType: String
    public let data: String

    public init(mimeType: String, data: String) {
        self.mimeType = mimeType
        self.data = data
    }
}

public struct GeminiFunctionCall: Codable, Sendable {
    public let name: String
    public let args: [String: JSONValue]?

    public init(name: String, args: [String: JSONValue]? = nil) {
        self.name = name
        self.args = args
    }
}

public struct GeminiFunctionResponse: Codable, Sendable {
    public let name: String
    public let response: [String: JSONValue]

    public init(name: String, response: [String: JSONValue]) {
        self.name = name
        self.response = response
    }
}

public struct GeminiTool: Encodable, Sendable {
    public let functionDeclarations: [GeminiFunctionDeclaration]?
    public let googleSearch: [String: String]?

    enum CodingKeys: String, CodingKey {
        case functionDeclarations
        case googleSearch = "google_search"
    }

    public static func functions(_ decls: [GeminiFunctionDeclaration]) -> GeminiTool {
        GeminiTool(functionDeclarations: decls, googleSearch: nil)
    }

    public static let googleSearchGrounding = GeminiTool(functionDeclarations: nil, googleSearch: [:])
}

public struct GeminiFunctionDeclaration: Encodable, Sendable {
    public let name: String
    public let description: String
    public let parameters: JSONValue

    public init(name: String, description: String, parameters: JSONValue) {
        self.name = name
        self.description = description
        self.parameters = parameters
    }
}

public struct GeminiThinkingConfig: Encodable, Sendable {
    public let thinkingLevel: GeminiThinkingLevel

    public init(thinkingLevel: GeminiThinkingLevel = AppConfig.Thinking.mealAnalysis) {
        self.thinkingLevel = thinkingLevel
    }
}

public struct GeminiGenerationConfig: Encodable, Sendable {
    public let temperature: Double?
    public let responseMimeType: String?
    public let responseSchema: JSONValue?
    public let thinkingConfig: GeminiThinkingConfig?

    public init(
        temperature: Double? = 0.2,
        responseMimeType: String? = nil,
        responseSchema: JSONValue? = nil,
        thinkingConfig: GeminiThinkingConfig? = GeminiThinkingConfig(thinkingLevel: AppConfig.Thinking.mealAnalysis)
    ) {
        self.temperature = temperature
        self.responseMimeType = responseMimeType
        self.responseSchema = responseSchema
        self.thinkingConfig = thinkingConfig
    }
}

public struct GeminiUsageMetadata: Decodable, Equatable, Sendable {
    public let promptTokenCount: Int?
    public let candidatesTokenCount: Int?
    public let thoughtsTokenCount: Int?
    public let totalTokenCount: Int?

    public init(
        promptTokenCount: Int? = nil,
        candidatesTokenCount: Int? = nil,
        thoughtsTokenCount: Int? = nil,
        totalTokenCount: Int? = nil
    ) {
        self.promptTokenCount = promptTokenCount
        self.candidatesTokenCount = candidatesTokenCount
        self.thoughtsTokenCount = thoughtsTokenCount
        self.totalTokenCount = totalTokenCount
    }

    /// Total output tokens billed (candidate output + internal thinking tokens).
    public var billedOutputTokens: Int {
        (candidatesTokenCount ?? 0) + (thoughtsTokenCount ?? 0)
    }
}

public struct GeminiGenerateResponse: Decodable, Sendable {
    public let candidates: [GeminiCandidate]?
    public let usageMetadata: GeminiUsageMetadata?

    public init(
        candidates: [GeminiCandidate]?,
        usageMetadata: GeminiUsageMetadata? = nil
    ) {
        self.candidates = candidates
        self.usageMetadata = usageMetadata
    }

    /// Concatenates non-thought text parts from the primary candidate, returning `nil` if empty.
    public var firstText: String? {
        guard let parts = candidates?.first?.content?.parts else { return nil }
        let nonThoughtTexts = parts
            .filter { $0.thought != true }
            .compactMap { $0.text }
            .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        guard !nonThoughtTexts.isEmpty else { return nil }
        return nonThoughtTexts.joined(separator: "\n")
    }

    public var firstFunctionCalls: [GeminiFunctionCall] {
        candidates?.first?.content?.parts.compactMap { $0.functionCall } ?? []
    }

    public var firstFinishReason: String? {
        candidates?.first?.finishReason
    }

    public var firstFinishMessage: String? {
        candidates?.first?.finishMessage
    }

    public var groundingURLs: [String] {
        candidates?.first?.groundingMetadata?.groundingChunks?.compactMap { $0.web?.uri } ?? []
    }
}

public struct GeminiCandidate: Decodable, Sendable {
    public let content: GeminiContent?
    public let finishReason: String?
    public let finishMessage: String?
    public let groundingMetadata: GeminiGroundingMetadata?

    public init(
        content: GeminiContent?,
        finishReason: String? = nil,
        finishMessage: String? = nil,
        groundingMetadata: GeminiGroundingMetadata? = nil
    ) {
        self.content = content
        self.finishReason = finishReason
        self.finishMessage = finishMessage
        self.groundingMetadata = groundingMetadata
    }
}

public struct GeminiGroundingMetadata: Decodable, Sendable {
    public let groundingChunks: [GeminiGroundingChunk]?

    public init(groundingChunks: [GeminiGroundingChunk]? = nil) {
        self.groundingChunks = groundingChunks
    }
}

public struct GeminiGroundingChunk: Decodable, Sendable {
    public let web: GeminiGroundingWeb?

    public init(web: GeminiGroundingWeb? = nil) {
        self.web = web
    }
}

public struct GeminiGroundingWeb: Decodable, Sendable {
    public let uri: String?
    public let title: String?

    public init(uri: String? = nil, title: String? = nil) {
        self.uri = uri
        self.title = title
    }
}

public struct GroundedNutritionResult: Sendable {
    public let item: ReferenceFoodItem
    public let citations: [String]
    public let usage: GeminiUsageMetadata?
    public let wasCacheHit: Bool

    public init(
        item: ReferenceFoodItem,
        citations: [String] = [],
        usage: GeminiUsageMetadata? = nil,
        wasCacheHit: Bool = false
    ) {
        self.item = item
        self.citations = citations
        self.usage = usage
        self.wasCacheHit = wasCacheHit
    }
}

public struct DietaryVerdict: Sendable {
    public let dietFlag: DietFlag
    public let reason: String?

    public init(dietFlag: DietFlag, reason: String? = nil) {
        self.dietFlag = dietFlag
        self.reason = reason
    }
}

public protocol GeminiAPIProviding: Sendable {
    func generateContent(
        model: GeminiModel,
        systemInstruction: String?,
        contents: [GeminiContent],
        tools: [GeminiTool]?,
        generationConfig: GeminiGenerationConfig
    ) async throws -> GeminiGenerateResponse

    func groundedWebNutritionLookup(
        query: String,
        country: String,
        dietType: DietaryType,
        model: GeminiModel,
        thinkingLevel: GeminiThinkingLevel
    ) async throws -> GroundedNutritionResult?

    func classifyDietaryFlag(
        name: String,
        category: String,
        ingredients: String,
        model: GeminiModel,
        thinkingLevel: GeminiThinkingLevel
    ) async throws -> DietaryVerdict

    func embedMultimodal(
        text: String?,
        imageJPEGData: Data?,
        outputDimensionality: Int
    ) async throws -> [Float]
}

// MARK: - Gemini Client

/// Direct HTTPS client for the Gemini Developer API (`gemini-helium` by default, `gemini-embedding-2`,
/// and Google Search Grounding). Reads the API key exclusively from iOS Keychain via `x-goog-api-key` header.
public final class GeminiClient: GeminiAPIProviding, Sendable {
    private let baseURL: String
    private let session: URLSession
    private let keychain: KeychainService
    private let database: AppDatabase?

    public init(
        baseURL: String = AppConfig.API.geminiBaseURL,
        session: URLSession = .shared,
        keychain: KeychainService = KeychainService(),
        database: AppDatabase? = nil
    ) {
        self.baseURL = baseURL
        self.session = session
        self.keychain = keychain
        self.database = database
    }

    public func generateContent(
        model: GeminiModel = AppConfig.Defaults.geminiModel,
        systemInstruction: String? = nil,
        contents: [GeminiContent],
        tools: [GeminiTool]? = nil,
        generationConfig: GeminiGenerationConfig = GeminiGenerationConfig()
    ) async throws -> GeminiGenerateResponse {
        let apiKey = try requireAPIKey()
        guard let url = URL(string: "\(baseURL)/models/\(model.rawValue):generateContent") else {
            throw GeminiError.invalidURL
        }

        let body = GenerateContentRequest(
            systemInstruction: systemInstruction.map { GeminiContent(role: nil, parts: [.text($0)]) },
            contents: contents,
            tools: tools,
            generationConfig: generationConfig
        )

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = AppConfig.API.geminiTimeoutSeconds
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(apiKey, forHTTPHeaderField: "x-goog-api-key")
        request.httpBody = try JSONEncoder().encode(body)

        let (data, response) = try await session.data(for: request)
        try validateHTTP(response: response, data: data)
        return try JSONDecoder().decode(GeminiGenerateResponse.self, from: data)
    }

    /// Runs a dedicated Google Search grounded lookup for real-world packaged products,
    /// bottle sizes, or restaurant items missing from local DBs (e.g., "ChariTea red bottle").
    /// Instructs the model to weigh authoritative regional sources and normalize conflicting figures.
    public func groundedWebNutritionLookup(
        query: String,
        country: String = AppConfig.Defaults.country,
        dietType: DietaryType = AppConfig.Defaults.dietType,
        model: GeminiModel = AppConfig.Defaults.geminiModel,
        thinkingLevel: GeminiThinkingLevel = AppConfig.Thinking.groundedNutritionLookup
    ) async throws -> GroundedNutritionResult? {
        let normalized = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalized.isEmpty else { return nil }

        let countryCode = country.uppercased()
        let cacheKey = Self.normalizedWebCacheKey(query: normalized, country: countryCode)
        let legacyCacheKey = "web:\(countryCode):\(normalized.lowercased())"
        if let cached = (try? database?.loadCachedFoods(cacheKey: cacheKey))
            ?? (legacyCacheKey != cacheKey ? (try? database?.loadCachedFoods(cacheKey: legacyCacheKey)) : nil),
           let first = cached.first {
            guard dietType.allows(first.dietFlag) else { return nil }
            return GroundedNutritionResult(
                item: first,
                citations: first.sourceURL.map { [$0] } ?? [],
                usage: nil,
                wasCacheHit: true
            )
        }

        let prompt = Prompts.groundedNutritionUserPrompt(
            query: normalized,
            country: countryCode,
            dietType: dietType
        )

        let cappedThinking = AppConfig.Thinking.capped(thinkingLevel, max: AppConfig.Thinking.groundedNutritionLookup)
        let effectiveThinking = model.normalizedThinkingLevel(cappedThinking)
        let response = try await generateContent(
            model: model,
            systemInstruction: Prompts.groundedNutritionSystemInstruction,
            contents: [GeminiContent(role: "user", parts: [.text(prompt)])],
            tools: [.googleSearchGrounding],
            generationConfig: GeminiGenerationConfig(
                temperature: 0.1,
                thinkingConfig: GeminiThinkingConfig(thinkingLevel: effectiveThinking)
            )
        )

        guard let rawText = response.firstText else {
            throw GeminiError.emptyResponse
        }

        let jsonString = Self.extractJSONObject(from: rawText)
        guard let jsonData = jsonString.data(using: .utf8),
              let parsed = try? JSONDecoder().decode(GroundedFoodDTO.self, from: jsonData) else {
            throw GeminiError.decodingFailed("Unexpected web-grounded payload")
        }

        // Resolve dietary flag in 0 extra API calls: deterministic non-veg safety always wins,
        // otherwise use the inline dietFlag returned in the same grounded JSON response.
        let deterministicFlag = DietaryGuardrails.classify(
            name: parsed.name,
            category: FoodCategory.webGrounded.displayName,
            database: database
        )
        let dietFlag: DietFlag
        if deterministicFlag == .nonVeg {
            dietFlag = .nonVeg
        } else if let inlineRaw = parsed.dietFlag?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
                  let inlineFlag = DietFlag(rawValue: inlineRaw) {
            dietFlag = inlineFlag
            try? database?.saveDietaryClassification(
                DietaryClassificationRecord(
                    normalizedName: DietaryGuardrails.normalizedKey(for: parsed.name),
                    dietFlag: inlineFlag,
                    source: .llm,
                    reason: "Inline classification from grounded nutrition lookup."
                )
            )
        } else {
            dietFlag = deterministicFlag
        }
        guard dietType.allows(dietFlag) else { return nil }

        let macros = MacroNutrients(
            kcal: parsed.kcalPer100g,
            proteinG: parsed.proteinGPer100g ?? 0,
            carbsG: parsed.carbsGPer100g ?? 0,
            fatG: parsed.fatGPer100g ?? 0,
            fiberG: parsed.fiberGPer100g ?? 0,
            sugarG: parsed.sugarGPer100g ?? 0,
            saturatedFatG: parsed.saturatedFatGPer100g ?? 0
        )
        let micros = MicroNutrients(sodiumMg: parsed.sodiumMgPer100g)

        var servings: [ServingSize] = []
        if let size = parsed.standardServingGramsOrMl, size > 0 {
            servings.append(
                ServingSize(
                    label: parsed.standardServingLabel ?? "1 serving (\(Int(size.rounded())) g)",
                    unit: parsed.standardServingUnit ?? "serving",
                    grams: size
                )
            )
        }
        servings.append(ServingSize(label: "100 g / ml", unit: "g", grams: 100))

        let citations = response.groundingURLs
        let item = ReferenceFoodItem(
            id: "web:\(normalized.lowercased().replacingOccurrences(of: " ", with: "_"))",
            source: .webGrounded,
            name: parsed.name,
            aliases: parsed.brand ?? "",
            category: .webGrounded,
            country: countryCode,
            dietFlag: dietFlag,
            per100g: NutrientProfile(macros: macros, micros: micros),
            servings: servings,
            hasMicronutrients: false,
            sourceURL: citations.first,
            confidence: parsed.confidence.flatMap { ConfidenceLevel(rawValue: $0.lowercased()) } ?? .medium,
            reconciliationNote: parsed.reconciliationNote
        )

        try? database?.saveCachedFoods(
            cacheKey: cacheKey,
            sourceType: .webGrounded,
            queryText: normalized,
            country: countryCode,
            items: [item]
        )

        return GroundedNutritionResult(
            item: item,
            citations: citations,
            usage: response.usageMetadata,
            wasCacheHit: false
        )
    }

    /// Normalizes web-search nutrition cache keys by removing punctuation and filler lookup terms
    /// (e.g. `"ChariTea Red 330ml nutrition facts"` -> `"web:CH:charitea red 330ml"`) so repeat queries hit cache.
    public static func normalizedWebCacheKey(query: String, country: String) -> String {
        let fillerWords: Set<String> = [
            "nutrition", "nutritional", "facts", "fact", "calories", "calorie",
            "kcal", "macros", "macro", "per", "100g", "100ml", "values", "value", "info"
        ]
        let folded = query.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US_POSIX"))
        let alphanumeric = String(folded.unicodeScalars.map { CharacterSet.alphanumerics.contains($0) ? Character($0) : " " })
        let tokens = alphanumeric
            .split(whereSeparator: { $0.isWhitespace })
            .map(String.init)
            .filter { !fillerWords.contains($0) }
        let normalizedCore = tokens.isEmpty
            ? query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            : tokens.joined(separator: " ")
        return "web:\(country.uppercased()):\(normalizedCore)"
    }

    /// LLM-assisted dietary classification for unfamiliar foods, new plant-based brands,
    /// or regional dishes. Uses configured `dietaryClassification` thinking (`LOW` by default)
    /// and results are cached once on-device in SQLite.
    public func classifyDietaryFlag(
        name: String,
        category: String = "",
        ingredients: String = "",
        model: GeminiModel = AppConfig.Defaults.geminiModel,
        thinkingLevel: GeminiThinkingLevel = AppConfig.Thinking.dietaryClassification
    ) async throws -> DietaryVerdict {
        let prompt = Prompts.dietaryClassificationUserPrompt(
            name: name,
            category: category,
            ingredients: ingredients
        )
        let effectiveThinking = model.normalizedThinkingLevel(thinkingLevel)
        let response = try await generateContent(
            model: model,
            systemInstruction: Prompts.dietaryClassificationSystemInstruction,
            contents: [GeminiContent(role: "user", parts: [.text(prompt)])],
            generationConfig: GeminiGenerationConfig(
                temperature: 0.0,
                thinkingConfig: GeminiThinkingConfig(thinkingLevel: effectiveThinking)
            )
        )

        guard let rawText = response.firstText else {
            throw GeminiError.emptyResponse
        }
        let jsonString = Self.extractJSONObject(from: rawText)
        guard let jsonData = jsonString.data(using: .utf8),
              let dto = try? JSONDecoder().decode(DietaryVerdictDTO.self, from: jsonData),
              let flag = DietFlag(rawValue: dto.dietFlag.lowercased()) else {
            throw GeminiError.decodingFailed("Unexpected dietary verdict payload")
        }
        return DietaryVerdict(dietFlag: flag, reason: dto.reason)
    }

    /// Generates a unified normalized multimodal embedding (text + optional meal photo)
    /// using `gemini-embedding-2` for on-device visual meal memory.
    public func embedMultimodal(
        text: String?,
        imageJPEGData: Data?,
        outputDimensionality: Int = AppConfig.Defaults.embeddingDimensions
    ) async throws -> [Float] {
        let apiKey = try requireAPIKey()
        let embedModel = AppConfig.Defaults.embeddingModel
        guard let url = URL(string: "\(baseURL)/models/\(embedModel):embedContent") else {
            throw GeminiError.invalidURL
        }

        var parts: [GeminiPart] = []
        if let text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            parts.append(.text(text))
        }
        if let imageJPEGData, !imageJPEGData.isEmpty {
            parts.append(.jpeg(imageJPEGData))
        }
        guard !parts.isEmpty else { return [] }

        let body = EmbedContentRequest(
            model: "models/\(embedModel)",
            content: GeminiContent(role: nil, parts: parts),
            outputDimensionality: outputDimensionality
        )

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 25
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(apiKey, forHTTPHeaderField: "x-goog-api-key")
        request.httpBody = try JSONEncoder().encode(body)

        let (data, response) = try await session.data(for: request)
        try validateHTTP(response: response, data: data)
        let decoded = try JSONDecoder().decode(EmbedContentResponse.self, from: data)
        return decoded.embedding.values
    }

    /// Lightweight API key verification ping for Profile -> API Keys.
    public func testConnection(model: GeminiModel = AppConfig.Defaults.geminiModel) async throws -> String {
        let resp = try await generateContent(
            model: model,
            contents: [GeminiContent(role: "user", parts: [.text(Prompts.connectionTestPrompt)])],
            generationConfig: GeminiGenerationConfig(
                temperature: 0,
                thinkingConfig: GeminiThinkingConfig(thinkingLevel: model.fastestThinkingLevel)
            )
        )
        return resp.firstText?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "Connected"
    }

    private func requireAPIKey() throws -> String {
        guard let key = keychain.read(.geminiAPIKey), !key.isEmpty else {
            throw GeminiError.missingAPIKey
        }
        return key
    }

    private func validateHTTP(response: URLResponse, data: Data) throws {
        guard let http = response as? HTTPURLResponse else {
            throw GeminiError.emptyResponse
        }
        guard (200...299).contains(http.statusCode) else {
            let bodyText = String(data: data, encoding: .utf8) ?? "Unknown error"
            throw GeminiError.httpError(statusCode: http.statusCode, message: String(bodyText.prefix(300)))
        }
    }

    private static func extractJSONObject(from text: String) -> String {
        guard let start = text.firstIndex(of: "{"), let end = text.lastIndex(of: "}") else {
            return text
        }
        return String(text[start...end])
    }
}

private struct GenerateContentRequest: Encodable {
    let systemInstruction: GeminiContent?
    let contents: [GeminiContent]
    let tools: [GeminiTool]?
    let generationConfig: GeminiGenerationConfig?
}

private struct EmbedContentRequest: Encodable {
    let model: String
    let content: GeminiContent
    let outputDimensionality: Int
}

private struct EmbedContentResponse: Decodable {
    let embedding: EmbeddingValues
    struct EmbeddingValues: Decodable {
        let values: [Float]
    }
}

private struct GroundedFoodDTO: Decodable {
    let name: String
    let brand: String?
    let dietFlag: String?
    let standardServingLabel: String?
    let standardServingUnit: String?
    let standardServingGramsOrMl: Double?
    let kcalPer100g: Double
    let proteinGPer100g: Double?
    let carbsGPer100g: Double?
    let fatGPer100g: Double?
    let fiberGPer100g: Double?
    let sugarGPer100g: Double?
    let saturatedFatGPer100g: Double?
    let sodiumMgPer100g: Double?
    let confidence: String?
    let reconciliationNote: String?
}

private struct DietaryVerdictDTO: Decodable {
    let dietFlag: String
    let reason: String?
}

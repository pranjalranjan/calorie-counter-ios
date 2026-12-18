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

    public init(role: String? = "user", parts: [GeminiPart]) {
        self.role = role
        self.parts = parts
    }
}

public struct GeminiPart: Codable, Sendable {
    public let text: String?
    public let inlineData: GeminiInlineData?
    public let functionCall: GeminiFunctionCall?
    public let functionResponse: GeminiFunctionResponse?
    public let thoughtSignature: String?

    public init(
        text: String? = nil,
        inlineData: GeminiInlineData? = nil,
        functionCall: GeminiFunctionCall? = nil,
        functionResponse: GeminiFunctionResponse? = nil,
        thoughtSignature: String? = nil
    ) {
        self.text = text
        self.inlineData = inlineData
        self.functionCall = functionCall
        self.functionResponse = functionResponse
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
}

public struct GeminiFunctionCall: Codable, Sendable {
    public let name: String
    public let args: [String: JSONValue]?
}

public struct GeminiFunctionResponse: Codable, Sendable {
    public let name: String
    public let response: [String: JSONValue]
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
    public let thinkingLevel: String // "LOW", "MEDIUM", "HIGH"

    public init(thinkingLevel: String = "LOW") {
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
        thinkingConfig: GeminiThinkingConfig? = GeminiThinkingConfig(thinkingLevel: "LOW")
    ) {
        self.temperature = temperature
        self.responseMimeType = responseMimeType
        self.responseSchema = responseSchema
        self.thinkingConfig = thinkingConfig
    }
}

public struct GeminiGenerateResponse: Decodable, Sendable {
    public let candidates: [GeminiCandidate]?

    public var firstText: String? {
        candidates?.first?.content?.parts.compactMap { $0.text }.joined(separator: "\n")
    }

    public var firstFunctionCalls: [GeminiFunctionCall] {
        candidates?.first?.content?.parts.compactMap { $0.functionCall } ?? []
    }

    public var groundingURLs: [String] {
        candidates?.first?.groundingMetadata?.groundingChunks?.compactMap { $0.web?.uri } ?? []
    }
}

public struct GeminiCandidate: Decodable, Sendable {
    public let content: GeminiContent?
    public let groundingMetadata: GeminiGroundingMetadata?
}

public struct GeminiGroundingMetadata: Decodable, Sendable {
    public let groundingChunks: [GeminiGroundingChunk]?
}

public struct GeminiGroundingChunk: Decodable, Sendable {
    public let web: GeminiGroundingWeb?
}

public struct GeminiGroundingWeb: Decodable, Sendable {
    public let uri: String?
    public let title: String?
}

public struct GroundedNutritionResult: Sendable {
    public let item: ReferenceFoodItem
    public let citations: [String]
}

// MARK: - Gemini Client

/// Direct HTTPS client for the Gemini Developer API (`gemini-4-hydrogen`, `gemini-embedding-2`,
/// and Google Search Grounding). Reads the API key exclusively from iOS Keychain via `x-goog-api-key` header.
public final class GeminiClient: Sendable {
    public static let defaultModel = "gemini-4-hydrogen"
    public static let embeddingModel = "gemini-embedding-2"

    private let baseURL = "https://generativelanguage.googleapis.com/v1beta"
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

    public func generateContent(
        model: String = GeminiClient.defaultModel,
        systemInstruction: String? = nil,
        contents: [GeminiContent],
        tools: [GeminiTool]? = nil,
        generationConfig: GeminiGenerationConfig = GeminiGenerationConfig()
    ) async throws -> GeminiGenerateResponse {
        let apiKey = try requireAPIKey()
        guard let url = URL(string: "\(baseURL)/models/\(model):generateContent") else {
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
        request.timeoutInterval = 45
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(apiKey, forHTTPHeaderField: "x-goog-api-key")
        request.httpBody = try JSONEncoder().encode(body)

        let (data, response) = try await session.data(for: request)
        try validateHTTP(response: response, data: data)
        return try JSONDecoder().decode(GeminiGenerateResponse.self, from: data)
    }

    /// Runs a dedicated Google Search grounded lookup for real-world packaged products,
    /// bottle sizes, or restaurant items missing from local DBs (e.g., "ChariTea red bottle").
    public func groundedWebNutritionLookup(
        query: String,
        country: String = "CH",
        dietType: DietaryType = .ovoLactoVegetarian,
        model: String = GeminiClient.defaultModel
    ) async throws -> GroundedNutritionResult? {
        let normalized = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalized.isEmpty else { return nil }

        let cacheKey = "web:\(country.uppercased()):\(normalized.lowercased())"
        if let cached = try? database?.loadCachedFoods(cacheKey: cacheKey), let first = cached.first {
            guard dietType.allows(first.dietFlag) else { return nil }
            return GroundedNutritionResult(
                item: first,
                citations: first.sourceURL.map { [$0] } ?? []
            )
        }

        let prompt = """
        Look up real, publicly available nutrition facts for: "\(normalized)" (market/region: \(country.uppercased())).
        Use Google Search to find the official nutrition label or verified food composition data and standard retail bottle/package/serving size.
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
          "sodiumMgPer100g": 4
        }
        """

        let response = try await generateContent(
            model: model,
            systemInstruction: "You are a factual nutrition researcher. Always ground claims in real manufacturer or public nutrition data via Google Search.",
            contents: [GeminiContent(role: "user", parts: [.text(prompt)])],
            tools: [.googleSearchGrounding],
            generationConfig: GeminiGenerationConfig(
                temperature: 0.1,
                thinkingConfig: GeminiThinkingConfig(thinkingLevel: "LOW")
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

        let dietFlag = DietaryGuardrails.classify(name: parsed.name)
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
            category: "Web Grounded",
            country: country.uppercased(),
            dietFlag: dietFlag,
            per100g: NutrientProfile(macros: macros, micros: micros),
            servings: servings,
            hasMicronutrients: false,
            sourceURL: citations.first
        )

        try? database?.saveCachedFoods(
            cacheKey: cacheKey,
            sourceType: .webGrounded,
            queryText: normalized,
            country: country.uppercased(),
            items: [item]
        )

        return GroundedNutritionResult(item: item, citations: citations)
    }

    /// Generates a unified 768-dim normalized multimodal embedding (text + optional meal photo)
    /// using `gemini-embedding-2` for on-device visual meal memory.
    public func embedMultimodal(
        text: String?,
        imageJPEGData: Data?,
        outputDimensionality: Int = 768
    ) async throws -> [Float] {
        let apiKey = try requireAPIKey()
        guard let url = URL(string: "\(baseURL)/models/\(Self.embeddingModel):embedContent") else {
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
            model: "models/\(Self.embeddingModel)",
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
    public func testConnection(model: String = GeminiClient.defaultModel) async throws -> String {
        let resp = try await generateContent(
            model: model,
            contents: [GeminiContent(role: "user", parts: [.text("Reply with exactly: OK")])],
            generationConfig: GeminiGenerationConfig(
                temperature: 0,
                thinkingConfig: GeminiThinkingConfig(thinkingLevel: "LOW")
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
}

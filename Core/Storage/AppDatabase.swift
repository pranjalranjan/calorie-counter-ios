import Accelerate
import Foundation

public struct ReferenceDBStats: Sendable {
    public let totalItems: Int
    public let indbCount: Int
    public let swissFSVOCount: Int
    public let curatedCount: Int
    public let attributions: String
}

/// Manages both the writable on-device user SQLite database (`calorie_counter.user.sqlite`)
/// and the bundled read-only reference nutrition database (`nutrition_reference.sqlite`).
public final class AppDatabase: @unchecked Sendable {
    public let userDB: SQLiteDatabase
    public let referenceDB: SQLiteDatabase?

    private let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        return e
    }()

    private let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }()

    public init(userDBPath: String, referenceDBPath: String?) throws {
        self.userDB = try SQLiteDatabase(path: userDBPath, readOnly: false)
        if let referenceDBPath, FileManager.default.fileExists(atPath: referenceDBPath) {
            self.referenceDB = try SQLiteDatabase(path: referenceDBPath, readOnly: true)
        } else {
            self.referenceDB = nil
        }
        try migrateUserSchema()
    }

    public static func makeDefault() throws -> AppDatabase {
        let appSupport = try FileManager.default.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )
        let dir = appSupport.appendingPathComponent("CalorieCounter", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        let userDBURL = dir.appendingPathComponent("calorie_counter.user.sqlite")
        let refPath = Bundle.main.path(forResource: "nutrition_reference", ofType: "sqlite")
        return try AppDatabase(userDBPath: userDBURL.path, referenceDBPath: refPath)
    }

    // MARK: - Schema & Migrations

    private func migrateUserSchema() throws {
        let currentVersion = try userDB.query("PRAGMA user_version;") { $0.int(at: 0) }.first ?? 0
        if currentVersion < 1 {
            try userDB.inTransaction {
                try userDB.execute("""
                    CREATE TABLE IF NOT EXISTS user_profile (
                        id TEXT PRIMARY KEY,
                        profile_json TEXT NOT NULL,
                        updated_at REAL NOT NULL
                    );

                    CREATE TABLE IF NOT EXISTS saved_places (
                        id TEXT PRIMARY KEY,
                        label TEXT NOT NULL,
                        name TEXT NOT NULL,
                        latitude REAL NOT NULL,
                        longitude REAL NOT NULL,
                        radius_meters REAL NOT NULL,
                        default_meal_context TEXT NOT NULL
                    );

                    CREATE TABLE IF NOT EXISTS meal_logs (
                        id TEXT PRIMARY KEY,
                        logged_at REAL NOT NULL,
                        date_key TEXT NOT NULL,
                        input_text TEXT,
                        image_path TEXT,
                        meal_context TEXT NOT NULL,
                        venue_name TEXT,
                        location_country TEXT NOT NULL,
                        ai_initial_proposal_json TEXT,
                        total_macros_json TEXT NOT NULL,
                        total_micros_json TEXT NOT NULL,
                        multimodal_embedding BLOB
                    );
                    CREATE INDEX IF NOT EXISTS idx_meal_logs_date_key ON meal_logs(date_key);
                    CREATE INDEX IF NOT EXISTS idx_meal_logs_context ON meal_logs(meal_context);

                    CREATE TABLE IF NOT EXISTS meal_items (
                        id TEXT PRIMARY KEY,
                        meal_id TEXT NOT NULL REFERENCES meal_logs(id) ON DELETE CASCADE,
                        name TEXT NOT NULL,
                        quantity REAL NOT NULL,
                        unit TEXT NOT NULL,
                        grams_equivalent REAL NOT NULL,
                        per_100g_json TEXT NOT NULL,
                        computed_nutrition_json TEXT NOT NULL,
                        has_micronutrient_data INTEGER NOT NULL DEFAULT 0,
                        source_type TEXT NOT NULL,
                        source_ref TEXT,
                        confidence TEXT NOT NULL,
                        assumption_note TEXT,
                        alternatives_json TEXT NOT NULL DEFAULT '[]'
                    );
                    CREATE INDEX IF NOT EXISTS idx_meal_items_meal_id ON meal_items(meal_id);

                    CREATE TABLE IF NOT EXISTS weight_logs (
                        date_key TEXT PRIMARY KEY,
                        weight_kg REAL NOT NULL,
                        ema_7d_kg REAL NOT NULL,
                        source TEXT NOT NULL,
                        updated_at REAL NOT NULL
                    );

                    CREATE TABLE IF NOT EXISTS daily_energy_logs (
                        date_key TEXT PRIMARY KEY,
                        steps INTEGER NOT NULL DEFAULT 0,
                        resting_kcal REAL NOT NULL,
                        active_kcal REAL NOT NULL,
                        source TEXT NOT NULL,
                        synced_at REAL NOT NULL
                    );

                    CREATE TABLE IF NOT EXISTS personal_staples (
                        id TEXT PRIMARY KEY,
                        canonical_name TEXT NOT NULL,
                        aliases_json TEXT NOT NULL DEFAULT '[]',
                        brand TEXT,
                        usual_context TEXT NOT NULL,
                        default_quantity REAL NOT NULL,
                        default_unit TEXT NOT NULL,
                        default_grams REAL NOT NULL,
                        per_100g_json TEXT NOT NULL,
                        has_micronutrients INTEGER NOT NULL DEFAULT 0,
                        usage_count INTEGER NOT NULL DEFAULT 1,
                        reference_image_path TEXT,
                        updated_at REAL NOT NULL
                    );
                    CREATE INDEX IF NOT EXISTS idx_staples_usage ON personal_staples(usage_count DESC);

                    CREATE TABLE IF NOT EXISTS correction_rules (
                        id TEXT PRIMARY KEY,
                        ai_guessed_label TEXT NOT NULL,
                        user_corrected_label TEXT NOT NULL,
                        meal_context TEXT NOT NULL,
                        occurrence_count INTEGER NOT NULL DEFAULT 1,
                        last_seen_at REAL NOT NULL,
                        UNIQUE(ai_guessed_label, user_corrected_label, meal_context)
                    );

                    CREATE TABLE IF NOT EXISTS nutrition_cache (
                        cache_key TEXT PRIMARY KEY,
                        source_type TEXT NOT NULL,
                        query_text TEXT NOT NULL,
                        country TEXT NOT NULL,
                        items_json TEXT NOT NULL,
                        fetched_at REAL NOT NULL
                    );
                    CREATE INDEX IF NOT EXISTS idx_nutrition_cache_fetched ON nutrition_cache(fetched_at);

                    PRAGMA user_version = 1;
                """)
            }
        }

        if currentVersion < 2 {
            try userDB.inTransaction {
                try userDB.execute("""
                    CREATE TABLE IF NOT EXISTS dietary_classifications (
                        normalized_name TEXT PRIMARY KEY,
                        diet_flag TEXT NOT NULL,
                        source TEXT NOT NULL,
                        reason TEXT,
                        updated_at REAL NOT NULL
                    );

                    PRAGMA user_version = 2;
                """)
            }
        }

        if currentVersion < 3 {
            try userDB.inTransaction {
                try userDB.execute("""
                    CREATE TABLE IF NOT EXISTS fasting_sessions (
                        id TEXT PRIMARY KEY,
                        started_at REAL NOT NULL,
                        ended_at REAL,
                        target_hours REAL NOT NULL,
                        preset_raw TEXT NOT NULL,
                        note TEXT
                    );
                    CREATE INDEX IF NOT EXISTS idx_fasting_started ON fasting_sessions(started_at DESC);

                    PRAGMA user_version = 3;
                """)
            }
        }
    }

    // MARK: - User Profile

    public func loadUserProfile() throws -> UserProfile {
        let rows = try userDB.query(
            "SELECT profile_json FROM user_profile WHERE id = ? LIMIT 1;",
            bindings: [.text("default")]
        ) { $0.string(at: 0) }

        if let json = rows.first, let data = json.data(using: .utf8),
           let profile = try? decoder.decode(UserProfile.self, from: data) {
            return profile
        }
        let defaultProfile = UserProfile()
        try saveUserProfile(defaultProfile)
        return defaultProfile
    }

    public func saveUserProfile(_ profile: UserProfile) throws {
        let data = try encoder.encode(profile)
        let json = String(data: data, encoding: .utf8) ?? "{}"
        try userDB.run(
            """
            INSERT INTO user_profile (id, profile_json, updated_at)
            VALUES (?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET profile_json = excluded.profile_json, updated_at = excluded.updated_at;
            """,
            bindings: [.text(profile.id), .text(json), .double(Date().timeIntervalSince1970)]
        )
    }

    // MARK: - Saved Places

    public func fetchSavedPlaces() throws -> [SavedPlace] {
        try userDB.query(
            "SELECT id, label, name, latitude, longitude, radius_meters, default_meal_context FROM saved_places ORDER BY label;"
        ) { row in
            SavedPlace(
                id: row.string(at: 0),
                label: row.string(at: 1),
                name: row.string(at: 2),
                latitude: row.double(at: 3),
                longitude: row.double(at: 4),
                radiusMeters: row.double(at: 5),
                defaultMealContext: MealContext(rawValue: row.string(at: 6)) ?? .homeCooked
            )
        }
    }

    public func upsertSavedPlace(_ place: SavedPlace) throws {
        try userDB.run(
            """
            INSERT INTO saved_places (id, label, name, latitude, longitude, radius_meters, default_meal_context)
            VALUES (?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET
                label = excluded.label,
                name = excluded.name,
                latitude = excluded.latitude,
                longitude = excluded.longitude,
                radius_meters = excluded.radius_meters,
                default_meal_context = excluded.default_meal_context;
            """,
            bindings: [
                .text(place.id),
                .text(place.label),
                .text(place.name),
                .double(place.latitude),
                .double(place.longitude),
                .double(place.radiusMeters),
                .text(place.defaultMealContext.rawValue)
            ]
        )
    }

    public func deleteSavedPlace(id: String) throws {
        try userDB.run("DELETE FROM saved_places WHERE id = ?;", bindings: [.text(id)])
    }

    // MARK: - Bundled Reference Nutrition Search (INDB + Swiss FSVO + Curated)

    public func referenceStats() -> ReferenceDBStats? {
        guard let ref = referenceDB else { return nil }
        do {
            let counts = try ref.query("SELECT source_db, COUNT(*) FROM ref_foods GROUP BY source_db;") {
                ($0.string(at: 0), $0.int(at: 1))
            }
            let map = Dictionary(uniqueKeysWithValues: counts)
            let total = map.values.reduce(0, +)
            let attr = try ref.query(
                "SELECT value FROM db_metadata WHERE key = 'attributions' LIMIT 1;"
            ) { $0.string(at: 0) }.first ?? "INDB & Swiss FSVO"

            return ReferenceDBStats(
                totalItems: total,
                indbCount: map["indb"] ?? 0,
                swissFSVOCount: map["ch_fsvo"] ?? 0,
                curatedCount: map["curated"] ?? 0,
                attributions: attr
            )
        } catch {
            return nil
        }
    }

    public func searchReferenceFoods(
        query rawQuery: String,
        countryPriority: String = AppConfig.Defaults.country,
        dietType: DietaryType = AppConfig.Defaults.dietType,
        weights: FTSColumnWeights = AppConfig.Defaults.referenceSearchWeights,
        limit: Int = 15
    ) throws -> [ReferenceFoodItem] {
        guard let ref = referenceDB else { return [] }
        let ftsQuery = Self.sanitizeFTS5Query(rawQuery)
        guard !ftsQuery.isEmpty else { return [] }

        // Column weights correspond to the FTS5 index columns: (name, aliases, category)
        let sql = """
            SELECT f.id, f.source_db, f.name, f.aliases, f.category, f.country, f.diet_flag,
                   f.has_micronutrients, f.nutrients_json, f.servings_json, f.source_url,
                   bm25(ref_foods_fts, ?, ?, ?) AS rank
            FROM ref_foods_fts fts
            JOIN ref_foods f ON f.rowid = fts.rowid
            WHERE ref_foods_fts MATCH ?
            ORDER BY
                CASE WHEN f.source_db = 'curated' THEN 0 ELSE 1 END,
                CASE WHEN f.country = ? THEN 0 ELSE 1 END,
                rank ASC
            LIMIT ?;
        """

        let fetchLimit = max(limit * 3, 30)
        let rows = try ref.query(
            sql,
            bindings: [
                .double(weights.name),
                .double(weights.aliases),
                .double(weights.category),
                .text(ftsQuery),
                .text(countryPriority.uppercased()),
                .int(fetchLimit)
            ]
        ) { row -> ReferenceFoodItem? in
            let flag = DietFlag(rawValue: row.string(at: 6)) ?? .vegetarian
            guard dietType.allows(flag) else { return nil }

            let sourceDB = row.string(at: 1)
            let sourceType: NutritionSourceType = {
                switch sourceDB {
                case "indb": return .indb
                case "ch_fsvo": return .swissFSVO
                case "curated": return .curated
                default: return .curated
                }
            }()

            let nutrientsData = Data(row.string(at: 8).utf8)
            let profile = (try? decoder.decode(NutrientProfile.self, from: nutrientsData)) ?? .zero

            let servingsData = Data(row.string(at: 9).utf8)
            let servings = (try? decoder.decode([ServingSize].self, from: servingsData))
                ?? [ServingSize(label: "100 g", unit: "g", grams: 100)]

            let rawCategory = row.string(at: 4)
            let fallbackCategory: FoodCategory = {
                switch sourceType {
                case .indb: return .indianDish
                case .swissFSVO: return .swissFood
                default: return .other
                }
            }()

            return ReferenceFoodItem(
                id: row.string(at: 0),
                source: sourceType,
                name: row.string(at: 2),
                aliases: row.string(at: 3),
                category: FoodCategory.from(raw: rawCategory, fallback: fallbackCategory),
                categoryDetail: rawCategory.isEmpty ? nil : rawCategory,
                country: row.string(at: 5),
                dietFlag: flag,
                per100g: profile,
                servings: servings,
                hasMicronutrients: row.bool(at: 7),
                sourceURL: row.optionalString(at: 10)
            )
        }

        return Array(rows.compactMap { $0 }.prefix(limit))
    }

    public static func sanitizeFTS5Query(_ raw: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(.whitespaces)
        let cleaned = raw.unicodeScalars.map { allowed.contains($0) ? Character($0) : " " }
        let tokens = String(cleaned)
            .split(whereSeparator: { $0.isWhitespace })
            .map { String($0) }
            .filter { !$0.isEmpty }
        guard !tokens.isEmpty else { return "" }
        // Use prefix matching on each token so partial typing ("vollm", "charit", "pane") matches smoothly
        return tokens.map { "\($0)*" }.joined(separator: " ")
    }

    // MARK: - Learned Dietary Classifications (LLM Verdicts & User Overrides)

    public func lookupDietaryClassification(name: String) throws -> DietaryClassificationRecord? {
        let key = DietaryGuardrails.normalizedKey(for: name)
        guard !key.isEmpty else { return nil }
        return try userDB.query(
            """
            SELECT normalized_name, diet_flag, source, reason, updated_at
            FROM dietary_classifications
            WHERE normalized_name = ?
            LIMIT 1;
            """,
            bindings: [.text(key)]
        ) { row in
            DietaryClassificationRecord(
                normalizedName: row.string(at: 0),
                dietFlag: DietFlag(rawValue: row.string(at: 1)) ?? .vegetarian,
                source: DietaryClassificationSource(rawValue: row.string(at: 2)) ?? .llm,
                reason: row.optionalString(at: 3),
                updatedAt: Date(timeIntervalSince1970: row.double(at: 4))
            )
        }.first
    }

    public func saveDietaryClassification(_ record: DietaryClassificationRecord) throws {
        let key = DietaryGuardrails.normalizedKey(for: record.normalizedName)
        guard !key.isEmpty else { return }
        // Never let an automated LLM verdict overwrite an explicit user override
        try userDB.run(
            """
            INSERT INTO dietary_classifications (normalized_name, diet_flag, source, reason, updated_at)
            VALUES (?, ?, ?, ?, ?)
            ON CONFLICT(normalized_name) DO UPDATE SET
                diet_flag = CASE
                    WHEN dietary_classifications.source = 'user_override' AND excluded.source != 'user_override'
                    THEN dietary_classifications.diet_flag
                    ELSE excluded.diet_flag
                END,
                source = CASE
                    WHEN dietary_classifications.source = 'user_override' AND excluded.source != 'user_override'
                    THEN dietary_classifications.source
                    ELSE excluded.source
                END,
                reason = CASE
                    WHEN dietary_classifications.source = 'user_override' AND excluded.source != 'user_override'
                    THEN dietary_classifications.reason
                    ELSE excluded.reason
                END,
                updated_at = excluded.updated_at;
            """,
            bindings: [
                .text(key),
                .text(record.dietFlag.rawValue),
                .text(record.source.rawValue),
                .optionalText(record.reason),
                .double(record.updatedAt.timeIntervalSince1970)
            ]
        )
    }

    public func fetchDietaryClassifications(limit: Int = 50) throws -> [DietaryClassificationRecord] {
        try userDB.query(
            """
            SELECT normalized_name, diet_flag, source, reason, updated_at
            FROM dietary_classifications
            ORDER BY updated_at DESC
            LIMIT ?;
            """,
            bindings: [.int(limit)]
        ) { row in
            DietaryClassificationRecord(
                normalizedName: row.string(at: 0),
                dietFlag: DietFlag(rawValue: row.string(at: 1)) ?? .vegetarian,
                source: DietaryClassificationSource(rawValue: row.string(at: 2)) ?? .llm,
                reason: row.optionalString(at: 3),
                updatedAt: Date(timeIntervalSince1970: row.double(at: 4))
            )
        }
    }

    public func deleteDietaryClassification(normalizedName: String) throws {
        let key = DietaryGuardrails.normalizedKey(for: normalizedName)
        guard !key.isEmpty else { return }
        try userDB.run(
            "DELETE FROM dietary_classifications WHERE normalized_name = ?;",
            bindings: [.text(key)]
        )
    }

    // MARK: - Nutrition API Cache

    public func loadCachedFoods(
        cacheKey: String,
        maxAgeSeconds: TimeInterval = AppConfig.Defaults.nutritionCacheTTLSeconds
    ) throws -> [ReferenceFoodItem]? {
        let cutoff = Date().timeIntervalSince1970 - maxAgeSeconds
        let rows = try userDB.query(
            "SELECT items_json FROM nutrition_cache WHERE cache_key = ? AND fetched_at >= ? LIMIT 1;",
            bindings: [.text(cacheKey), .double(cutoff)]
        ) { $0.string(at: 0) }

        guard let json = rows.first, let data = json.data(using: .utf8) else { return nil }
        return try? decoder.decode([ReferenceFoodItem].self, from: data)
    }

    public func saveCachedFoods(
        cacheKey: String,
        sourceType: NutritionSourceType,
        queryText: String,
        country: String,
        items: [ReferenceFoodItem]
    ) throws {
        let data = try encoder.encode(items)
        let json = String(data: data, encoding: .utf8) ?? "[]"
        try userDB.run(
            """
            INSERT INTO nutrition_cache (cache_key, source_type, query_text, country, items_json, fetched_at)
            VALUES (?, ?, ?, ?, ?, ?)
            ON CONFLICT(cache_key) DO UPDATE SET
                items_json = excluded.items_json,
                fetched_at = excluded.fetched_at;
            """,
            bindings: [
                .text(cacheKey),
                .text(sourceType.rawValue),
                .text(queryText),
                .text(country),
                .text(json),
                .double(Date().timeIntervalSince1970)
            ]
        )
    }

    // MARK: - Personal Staples

    public func searchPersonalStaples(query: String? = nil, limit: Int = 20) throws -> [PersonalStaple] {
        let sql: String
        let bindings: [SQLiteValue]
        if let q = query?.trimmingCharacters(in: .whitespacesAndNewlines), !q.isEmpty {
            let pattern = "%\(q)%"
            sql = """
                SELECT id, canonical_name, aliases_json, brand, usual_context, default_quantity,
                       default_unit, default_grams, per_100g_json, has_micronutrients, usage_count, reference_image_path
                FROM personal_staples
                WHERE canonical_name LIKE ? OR aliases_json LIKE ? OR IFNULL(brand, '') LIKE ?
                ORDER BY usage_count DESC, updated_at DESC
                LIMIT ?;
            """
            bindings = [.text(pattern), .text(pattern), .text(pattern), .int(limit)]
        } else {
            sql = """
                SELECT id, canonical_name, aliases_json, brand, usual_context, default_quantity,
                       default_unit, default_grams, per_100g_json, has_micronutrients, usage_count, reference_image_path
                FROM personal_staples
                ORDER BY usage_count DESC, updated_at DESC
                LIMIT ?;
            """
            bindings = [.int(limit)]
        }

        return try userDB.query(sql, bindings: bindings) { row in
            let aliases = (try? decoder.decode([String].self, from: Data(row.string(at: 2).utf8))) ?? []
            let per100g = (try? decoder.decode(NutrientProfile.self, from: Data(row.string(at: 8).utf8))) ?? .zero
            return PersonalStaple(
                id: row.string(at: 0),
                canonicalName: row.string(at: 1),
                aliases: aliases,
                brand: row.optionalString(at: 3),
                usualContext: MealContext(rawValue: row.string(at: 4)) ?? .homeCooked,
                defaultQuantity: row.double(at: 5),
                defaultUnit: row.string(at: 6),
                defaultGrams: row.double(at: 7),
                per100g: per100g,
                hasMicronutrients: row.bool(at: 9),
                usageCount: row.int(at: 10),
                referenceImagePath: row.optionalString(at: 11)
            )
        }
    }

    public func upsertPersonalStaple(_ staple: PersonalStaple) throws {
        let aliasesJSON = String(data: try encoder.encode(staple.aliases), encoding: .utf8) ?? "[]"
        let per100gJSON = String(data: try encoder.encode(staple.per100g), encoding: .utf8) ?? "{}"
        try userDB.run(
            """
            INSERT INTO personal_staples (
                id, canonical_name, aliases_json, brand, usual_context, default_quantity,
                default_unit, default_grams, per_100g_json, has_micronutrients, usage_count,
                reference_image_path, updated_at
            ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET
                canonical_name = excluded.canonical_name,
                aliases_json = excluded.aliases_json,
                brand = excluded.brand,
                usual_context = excluded.usual_context,
                default_quantity = excluded.default_quantity,
                default_unit = excluded.default_unit,
                default_grams = excluded.default_grams,
                per_100g_json = excluded.per_100g_json,
                has_micronutrients = excluded.has_micronutrients,
                usage_count = excluded.usage_count,
                reference_image_path = excluded.reference_image_path,
                updated_at = excluded.updated_at;
            """,
            bindings: [
                .text(staple.id),
                .text(staple.canonicalName),
                .text(aliasesJSON),
                .optionalText(staple.brand),
                .text(staple.usualContext.rawValue),
                .double(staple.defaultQuantity),
                .text(staple.defaultUnit),
                .double(staple.defaultGrams),
                .text(per100gJSON),
                .bool(staple.hasMicronutrients),
                .int(staple.usageCount),
                .optionalText(staple.referenceImagePath),
                .double(Date().timeIntervalSince1970)
            ]
        )
    }

    public func findPersonalStaple(canonicalName: String) throws -> PersonalStaple? {
        let normalized = canonicalName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !normalized.isEmpty else { return nil }
        return try userDB.query(
            """
            SELECT id, canonical_name, aliases_json, brand, usual_context, default_quantity,
                   default_unit, default_grams, per_100g_json, has_micronutrients, usage_count, reference_image_path
            FROM personal_staples
            WHERE lower(canonical_name) = ?
            LIMIT 1;
            """,
            bindings: [.text(normalized)]
        ) { row in
            let aliases = (try? decoder.decode([String].self, from: Data(row.string(at: 2).utf8))) ?? []
            let per100g = (try? decoder.decode(NutrientProfile.self, from: Data(row.string(at: 8).utf8))) ?? .zero
            return PersonalStaple(
                id: row.string(at: 0),
                canonicalName: row.string(at: 1),
                aliases: aliases,
                brand: row.optionalString(at: 3),
                usualContext: MealContext(rawValue: row.string(at: 4)) ?? .homeCooked,
                defaultQuantity: row.double(at: 5),
                defaultUnit: row.string(at: 6),
                defaultGrams: row.double(at: 7),
                per100g: per100g,
                hasMicronutrients: row.bool(at: 9),
                usageCount: row.int(at: 10),
                referenceImagePath: row.optionalString(at: 11)
            )
        }.first
    }

    public func deletePersonalStaple(id: String) throws {
        try userDB.run("DELETE FROM personal_staples WHERE id = ?;", bindings: [.text(id)])
    }

    public func countConfirmedItemOccurrences(name: String) throws -> Int {
        let normalized = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !normalized.isEmpty else { return 0 }
        return try userDB.query(
            "SELECT COUNT(*) FROM meal_items WHERE lower(trim(name)) = ?;",
            bindings: [.text(normalized)]
        ) { $0.int(at: 0) }.first ?? 0
    }

    // MARK: - Correction Rules

    public func recordCorrection(aiGuessed: String, userCorrected: String, context: MealContext) throws {
        let guessed = aiGuessed.trimmingCharacters(in: .whitespacesAndNewlines)
        let corrected = userCorrected.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !guessed.isEmpty, !corrected.isEmpty, guessed.lowercased() != corrected.lowercased() else { return }

        try userDB.run(
            """
            INSERT INTO correction_rules (id, ai_guessed_label, user_corrected_label, meal_context, occurrence_count, last_seen_at)
            VALUES (?, ?, ?, ?, 1, ?)
            ON CONFLICT(ai_guessed_label, user_corrected_label, meal_context) DO UPDATE SET
                occurrence_count = occurrence_count + 1,
                last_seen_at = excluded.last_seen_at;
            """,
            bindings: [
                .text(UUID().uuidString),
                .text(guessed),
                .text(corrected),
                .text(context.rawValue),
                .double(Date().timeIntervalSince1970)
            ]
        )
    }

    public func fetchCorrectionRules(limit: Int = 25) throws -> [CorrectionRule] {
        try userDB.query(
            """
            SELECT id, ai_guessed_label, user_corrected_label, meal_context, occurrence_count, last_seen_at
            FROM correction_rules
            ORDER BY occurrence_count DESC, last_seen_at DESC
            LIMIT ?;
            """,
            bindings: [.int(limit)]
        ) { row in
            CorrectionRule(
                id: row.string(at: 0),
                aiGuessedLabel: row.string(at: 1),
                userCorrectedLabel: row.string(at: 2),
                mealContext: MealContext(rawValue: row.string(at: 3)) ?? .homeCooked,
                occurrenceCount: row.int(at: 4),
                lastSeenAt: Date(timeIntervalSince1970: row.double(at: 5))
            )
        }
    }

    public func deleteCorrectionRule(id: String) throws {
        try userDB.run("DELETE FROM correction_rules WHERE id = ?;", bindings: [.text(id)])
    }

    // MARK: - Meals & Multimodal Vector Memory

    public func saveMeal(_ meal: MealLog) throws {
        let macrosJSON = String(data: try encoder.encode(meal.totalMacros), encoding: .utf8) ?? "{}"
        let microsJSON = String(data: try encoder.encode(meal.totalMicros), encoding: .utf8) ?? "{}"
        let embeddingBlob = meal.multimodalEmbedding.map { Self.encodeFloatVector($0) }

        try userDB.inTransaction {
            try userDB.run(
                """
                INSERT INTO meal_logs (
                    id, logged_at, date_key, input_text, image_path, meal_context, venue_name,
                    location_country, ai_initial_proposal_json, total_macros_json, total_micros_json,
                    multimodal_embedding
                ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT(id) DO UPDATE SET
                    logged_at = excluded.logged_at,
                    date_key = excluded.date_key,
                    input_text = excluded.input_text,
                    image_path = excluded.image_path,
                    meal_context = excluded.meal_context,
                    venue_name = excluded.venue_name,
                    location_country = excluded.location_country,
                    ai_initial_proposal_json = excluded.ai_initial_proposal_json,
                    total_macros_json = excluded.total_macros_json,
                    total_micros_json = excluded.total_micros_json,
                    multimodal_embedding = excluded.multimodal_embedding;
                """,
                bindings: [
                    .text(meal.id),
                    .double(meal.loggedAt.timeIntervalSince1970),
                    .text(meal.dateKey),
                    .optionalText(meal.inputText),
                    .optionalText(meal.imagePath),
                    .text(meal.mealContext.rawValue),
                    .optionalText(meal.venueName),
                    .text(meal.locationCountry),
                    .optionalText(meal.aiInitialProposalJSON),
                    .text(macrosJSON),
                    .text(microsJSON),
                    .optionalBlob(embeddingBlob)
                ]
            )

            try userDB.run("DELETE FROM meal_items WHERE meal_id = ?;", bindings: [.text(meal.id)])
            for item in meal.items {
                let per100gJSON = String(data: try encoder.encode(item.per100g), encoding: .utf8) ?? "{}"
                let computedJSON = String(data: try encoder.encode(item.computedNutrition), encoding: .utf8) ?? "{}"
                let altsJSON = String(data: try encoder.encode(item.alternatives), encoding: .utf8) ?? "[]"
                try userDB.run(
                    """
                    INSERT INTO meal_items (
                        id, meal_id, name, quantity, unit, grams_equivalent, per_100g_json,
                        computed_nutrition_json, has_micronutrient_data, source_type, source_ref,
                        confidence, assumption_note, alternatives_json
                    ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?);
                    """,
                    bindings: [
                        .text(item.id),
                        .text(meal.id),
                        .text(item.name),
                        .double(item.quantity),
                        .text(item.unit),
                        .double(item.gramsEquivalent),
                        .text(per100gJSON),
                        .text(computedJSON),
                        .bool(item.hasMicronutrientData),
                        .text(item.sourceType.rawValue),
                        .optionalText(item.sourceRef),
                        .text(item.confidence.rawValue),
                        .optionalText(item.assumptionNote),
                        .text(altsJSON)
                    ]
                )
            }
        }
    }

    public func fetchMeals(forDateKey dateKey: String) throws -> [MealLog] {
        let rows = try userDB.query(
            """
            SELECT id, logged_at, date_key, input_text, image_path, meal_context, venue_name,
                   location_country, ai_initial_proposal_json, multimodal_embedding
            FROM meal_logs
            WHERE date_key = ?
            ORDER BY logged_at DESC;
            """,
            bindings: [.text(dateKey)]
        ) { row in
            try buildMealLog(from: row)
        }
        return rows
    }

    public func deleteMeal(id: String) throws {
        try userDB.run("DELETE FROM meal_logs WHERE id = ?;", bindings: [.text(id)])
    }

    public func fetchMeals(fromDateKey startKey: String, toDateKey endKey: String) throws -> [MealLog] {
        try userDB.query(
            """
            SELECT id, logged_at, date_key, input_text, image_path, meal_context, venue_name,
                   location_country, ai_initial_proposal_json, multimodal_embedding
            FROM meal_logs
            WHERE date_key >= ? AND date_key <= ?
            ORDER BY logged_at DESC;
            """,
            bindings: [.text(startKey), .text(endKey)]
        ) { row in
            try buildMealLog(from: row)
        }
    }

    public func searchMeals(query rawQuery: String, context: MealContext? = nil, limit: Int = 100) throws -> [MealLog] {
        let trimmed = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        var conditions: [String] = []
        var bindings: [SQLiteValue] = []

        if let context {
            conditions.append("m.meal_context = ?")
            bindings.append(.text(context.rawValue))
        }
        if !trimmed.isEmpty {
            let pattern = "%\(trimmed)%"
            conditions.append("""
                (IFNULL(m.input_text, '') LIKE ?
                 OR IFNULL(m.venue_name, '') LIKE ?
                 OR EXISTS (SELECT 1 FROM meal_items i WHERE i.meal_id = m.id AND i.name LIKE ?))
                """)
            bindings.append(contentsOf: [.text(pattern), .text(pattern), .text(pattern)])
        }

        let whereClause = conditions.isEmpty ? "" : "WHERE " + conditions.joined(separator: " AND ")
        bindings.append(.int(limit))

        return try userDB.query(
            """
            SELECT m.id, m.logged_at, m.date_key, m.input_text, m.image_path, m.meal_context, m.venue_name,
                   m.location_country, m.ai_initial_proposal_json, m.multimodal_embedding
            FROM meal_logs m
            \(whereClause)
            ORDER BY m.logged_at DESC
            LIMIT ?;
            """,
            bindings: bindings
        ) { row in
            try buildMealLog(from: row)
        }
    }

    /// Performs fast on-device exact cosine similarity via Apple Accelerate (vDSP),
    /// adding a slight bonus when the past meal matches the current location context.
    public func findSimilarMeals(
        embedding queryVector: [Float],
        preferredContext: MealContext? = nil,
        minSimilarity: Float = AppConfig.Defaults.minMealSimilarityScore,
        limit: Int = 3
    ) throws -> [SimilarMealMatch] {
        guard !queryVector.isEmpty else { return [] }

        let rows = try userDB.query(
            """
            SELECT id, logged_at, date_key, input_text, image_path, meal_context, venue_name,
                   location_country, ai_initial_proposal_json, multimodal_embedding
            FROM meal_logs
            WHERE multimodal_embedding IS NOT NULL;
            """
        ) { row -> (MealLog, Float)? in
            guard let blob = row.blob(at: 9) else { return nil }
            let candidate = Self.decodeFloatVector(blob)
            guard candidate.count == queryVector.count else { return nil }
            let rawScore = Self.cosineSimilarity(queryVector, candidate)
            guard rawScore >= minSimilarity else { return nil }

            let meal = try buildMealLog(from: row)
            let contextBonus: Float = (preferredContext != nil && meal.mealContext == preferredContext)
                ? AppConfig.Defaults.sameContextSimilarityBonus
                : 0.0
            return (meal, min(1.0, rawScore + contextBonus))
        }

        return rows
            .compactMap { $0 }
            .sorted { $0.1 > $1.1 }
            .prefix(limit)
            .map { SimilarMealMatch(meal: $0.0, similarity: $0.1) }
    }

    private func buildMealLog(from row: SQLiteRow) throws -> MealLog {
        let mealID = row.string(at: 0)
        let items = try fetchMealItems(mealID: mealID)
        let embedding = row.blob(at: 9).map { Self.decodeFloatVector($0) }
        return MealLog(
            id: mealID,
            loggedAt: Date(timeIntervalSince1970: row.double(at: 1)),
            dateKey: row.string(at: 2),
            inputText: row.optionalString(at: 3),
            imagePath: row.optionalString(at: 4),
            mealContext: MealContext(rawValue: row.string(at: 5)) ?? .homeCooked,
            venueName: row.optionalString(at: 6),
            locationCountry: row.string(at: 7),
            aiInitialProposalJSON: row.optionalString(at: 8),
            items: items,
            multimodalEmbedding: embedding
        )
    }

    private func fetchMealItems(mealID: String) throws -> [MealItem] {
        try userDB.query(
            """
            SELECT id, meal_id, name, quantity, unit, grams_equivalent, per_100g_json,
                   computed_nutrition_json, has_micronutrient_data, source_type, source_ref,
                   confidence, assumption_note, alternatives_json
            FROM meal_items
            WHERE meal_id = ?;
            """,
            bindings: [.text(mealID)]
        ) { row in
            let per100g = (try? decoder.decode(NutrientProfile.self, from: Data(row.string(at: 6).utf8))) ?? .zero
            let persistedComputed = try? decoder.decode(NutrientProfile.self, from: Data(row.string(at: 7).utf8))
            let alts = (try? decoder.decode([FoodAlternative].self, from: Data(row.string(at: 13).utf8))) ?? []
            var item = MealItem(
                id: row.string(at: 0),
                mealID: row.string(at: 1),
                name: row.string(at: 2),
                quantity: row.double(at: 3),
                unit: row.string(at: 4),
                gramsEquivalent: row.double(at: 5),
                per100g: per100g,
                hasMicronutrientData: row.bool(at: 8),
                sourceType: NutritionSourceType(rawValue: row.string(at: 9)) ?? .aiEstimate,
                sourceRef: row.optionalString(at: 10),
                confidence: ConfidenceLevel(rawValue: row.string(at: 11)) ?? .medium,
                assumptionNote: row.optionalString(at: 12),
                alternatives: alts
            )
            if let persistedComputed {
                item.computedNutrition = persistedComputed
            }
            return item
        }
    }

    // MARK: - Weight Logs (with 7-day EMA recalculation)

    public func upsertWeightLog(dateKey: String, weightKg: Double, source: WeightSource = .manual) throws {
        try userDB.inTransaction {
            try userDB.run(
                """
                INSERT INTO weight_logs (date_key, weight_kg, ema_7d_kg, source, updated_at)
                VALUES (?, ?, ?, ?, ?)
                ON CONFLICT(date_key) DO UPDATE SET
                    weight_kg = excluded.weight_kg,
                    source = excluded.source,
                    updated_at = excluded.updated_at;
                """,
                bindings: [
                    .text(dateKey),
                    .double(weightKg),
                    .double(weightKg),
                    .text(source.rawValue),
                    .double(Date().timeIntervalSince1970)
                ]
            )
            try recomputeWeightEMA()
        }
    }

    public func deleteWeightLog(dateKey: String) throws {
        try userDB.inTransaction {
            try userDB.run("DELETE FROM weight_logs WHERE date_key = ?;", bindings: [.text(dateKey)])
            try recomputeWeightEMA()
        }
    }

    private func recomputeWeightEMA() throws {
        let chronological = try userDB.query(
            "SELECT date_key, weight_kg FROM weight_logs ORDER BY date_key ASC;"
        ) { ($0.string(at: 0), $0.double(at: 1)) }

        let alpha = AppConfig.Defaults.weightEMAAlpha
        var runningEMA: Double?
        for (dk, kg) in chronological {
            let nextEMA = runningEMA.map { alpha * kg + (1.0 - alpha) * $0 } ?? kg
            runningEMA = nextEMA
            try userDB.run(
                "UPDATE weight_logs SET ema_7d_kg = ? WHERE date_key = ?;",
                bindings: [.double(nextEMA), .text(dk)]
            )
        }
    }

    public func fetchWeightLogs(limit: Int = 90) throws -> [WeightLog] {
        try userDB.query(
            """
            SELECT date_key, weight_kg, ema_7d_kg, source, updated_at
            FROM weight_logs
            ORDER BY date_key DESC
            LIMIT ?;
            """,
            bindings: [.int(limit)]
        ) { row in
            WeightLog(
                dateKey: row.string(at: 0),
                weightKg: row.double(at: 1),
                ema7dKg: row.double(at: 2),
                source: WeightSource(rawValue: row.string(at: 3)) ?? .manual,
                updatedAt: Date(timeIntervalSince1970: row.double(at: 4))
            )
        }
    }

    // MARK: - Daily Energy Logs

    public func upsertDailyEnergy(_ log: DailyEnergyLog) throws {
        try userDB.run(
            """
            INSERT INTO daily_energy_logs (date_key, steps, resting_kcal, active_kcal, source, synced_at)
            VALUES (?, ?, ?, ?, ?, ?)
            ON CONFLICT(date_key) DO UPDATE SET
                steps = excluded.steps,
                resting_kcal = excluded.resting_kcal,
                active_kcal = excluded.active_kcal,
                source = excluded.source,
                synced_at = excluded.synced_at;
            """,
            bindings: [
                .text(log.dateKey),
                .int(log.steps),
                .double(log.restingKcal),
                .double(log.activeKcal),
                .text(log.source.rawValue),
                .double(log.syncedAt.timeIntervalSince1970)
            ]
        )
    }

    public func fetchDailyEnergy(forDateKey dateKey: String) throws -> DailyEnergyLog? {
        try userDB.query(
            """
            SELECT date_key, steps, resting_kcal, active_kcal, source, synced_at
            FROM daily_energy_logs
            WHERE date_key = ?
            LIMIT 1;
            """,
            bindings: [.text(dateKey)]
        ) { row in
            DailyEnergyLog(
                dateKey: row.string(at: 0),
                steps: row.int(at: 1),
                restingKcal: row.double(at: 2),
                activeKcal: row.double(at: 3),
                source: EnergySource(rawValue: row.string(at: 4)) ?? .estimated,
                syncedAt: Date(timeIntervalSince1970: row.double(at: 5))
            )
        }.first
    }

    public func fetchDailyEnergy(fromDateKey startKey: String, toDateKey endKey: String) throws -> [DailyEnergyLog] {
        try userDB.query(
            """
            SELECT date_key, steps, resting_kcal, active_kcal, source, synced_at
            FROM daily_energy_logs
            WHERE date_key >= ? AND date_key <= ?
            ORDER BY date_key ASC;
            """,
            bindings: [.text(startKey), .text(endKey)]
        ) { row in
            DailyEnergyLog(
                dateKey: row.string(at: 0),
                steps: row.int(at: 1),
                restingKcal: row.double(at: 2),
                activeKcal: row.double(at: 3),
                source: EnergySource(rawValue: row.string(at: 4)) ?? .estimated,
                syncedAt: Date(timeIntervalSince1970: row.double(at: 5))
            )
        }
    }

    // MARK: - Intermittent Fasting Sessions

    public func upsertFastingSession(_ session: FastingSession) throws {
        try userDB.run(
            """
            INSERT INTO fasting_sessions (id, started_at, ended_at, target_hours, preset_raw, note)
            VALUES (?, ?, ?, ?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET
                started_at = excluded.started_at,
                ended_at = excluded.ended_at,
                target_hours = excluded.target_hours,
                preset_raw = excluded.preset_raw,
                note = excluded.note;
            """,
            bindings: [
                .text(session.id),
                .double(session.startedAt.timeIntervalSince1970),
                .optionalDouble(session.endedAt?.timeIntervalSince1970),
                .double(session.targetHours),
                .text(session.presetRaw),
                .optionalText(session.note)
            ]
        )
    }

    public func fetchActiveFastingSession() throws -> FastingSession? {
        try userDB.query(
            """
            SELECT id, started_at, ended_at, target_hours, preset_raw, note
            FROM fasting_sessions
            WHERE ended_at IS NULL
            ORDER BY started_at DESC
            LIMIT 1;
            """
        ) { row in
            FastingSession(
                id: row.string(at: 0),
                startedAt: Date(timeIntervalSince1970: row.double(at: 1)),
                endedAt: row.optionalDouble(at: 2).map { Date(timeIntervalSince1970: $0) },
                targetHours: row.double(at: 3),
                presetRaw: row.string(at: 4),
                note: row.optionalString(at: 5)
            )
        }.first
    }

    public func fetchRecentFastingSessions(limit: Int = 30) throws -> [FastingSession] {
        try userDB.query(
            """
            SELECT id, started_at, ended_at, target_hours, preset_raw, note
            FROM fasting_sessions
            ORDER BY started_at DESC
            LIMIT ?;
            """,
            bindings: [.int(limit)]
        ) { row in
            FastingSession(
                id: row.string(at: 0),
                startedAt: Date(timeIntervalSince1970: row.double(at: 1)),
                endedAt: row.optionalDouble(at: 2).map { Date(timeIntervalSince1970: $0) },
                targetHours: row.double(at: 3),
                presetRaw: row.string(at: 4),
                note: row.optionalString(at: 5)
            )
        }
    }

    public func deleteFastingSession(id: String) throws {
        try userDB.run("DELETE FROM fasting_sessions WHERE id = ?;", bindings: [.text(id)])
    }

    // MARK: - Vector Encoding & Accelerate Cosine Similarity

    public static func encodeFloatVector(_ vector: [Float]) -> Data {
        vector.withUnsafeBufferPointer { Data(buffer: $0) }
    }

    public static func decodeFloatVector(_ data: Data) -> [Float] {
        let count = data.count / MemoryLayout<Float>.size
        guard count > 0 else { return [] }
        return data.withUnsafeBytes { raw in
            Array(raw.bindMemory(to: Float.self).prefix(count))
        }
    }

    public static func cosineSimilarity(_ a: [Float], _ b: [Float]) -> Float {
        guard a.count == b.count, !a.isEmpty else { return 0 }
        var dot: Float = 0
        var normA: Float = 0
        var normB: Float = 0
        let length = vDSP_Length(a.count)
        vDSP_dotpr(a, 1, b, 1, &dot, length)
        vDSP_svesq(a, 1, &normA, length)
        vDSP_svesq(b, 1, &normB, length)
        let denom = sqrtf(normA) * sqrtf(normB)
        return denom > 0 ? (dot / denom) : 0
    }
}

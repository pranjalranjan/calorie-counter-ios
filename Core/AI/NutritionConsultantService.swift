import Foundation

// MARK: - Consultant Domain Models

public enum CoachVerdict: String, Codable, Equatable, Sendable {
    case yes = "yes"
    case withTweaks = "with_tweaks"
    case avoid = "avoid"
    case advice = "advice"

    public var badgeLabel: String {
        switch self {
        case .yes: return "Good to Eat"
        case .withTweaks: return "Yes — With Tweaks"
        case .avoid: return "Better Skip Today"
        case .advice: return "Coach Plan"
        }
    }

    public var systemImage: String {
        switch self {
        case .yes: return "checkmark.circle.fill"
        case .withTweaks: return "wand.and.stars"
        case .avoid: return "exclamationmark.triangle.fill"
        case .advice: return "sparkles"
        }
    }
}

public struct CoachAdviceResponse: Codable, Equatable, Sendable {
    public let verdict: CoachVerdict
    public let headline: String
    public let summary: String
    public let estimatedImpact: String?
    public let smartTweaks: [String]
    public let micronutrientNote: String?
    public let betterAlternatives: [String]

    public init(
        verdict: CoachVerdict,
        headline: String,
        summary: String,
        estimatedImpact: String? = nil,
        smartTweaks: [String] = [],
        micronutrientNote: String? = nil,
        betterAlternatives: [String] = []
    ) {
        self.verdict = verdict
        self.headline = headline
        self.summary = summary
        self.estimatedImpact = estimatedImpact
        self.smartTweaks = smartTweaks
        self.micronutrientNote = micronutrientNote
        self.betterAlternatives = betterAlternatives
    }
}

public struct CoachMessage: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let isUser: Bool
    public let text: String
    public let advice: CoachAdviceResponse?
    public let timestamp: Date

    public init(
        id: UUID = UUID(),
        isUser: Bool,
        text: String,
        advice: CoachAdviceResponse? = nil,
        timestamp: Date = Date()
    ) {
        self.id = id
        self.isUser = isUser
        self.text = text
        self.advice = advice
        self.timestamp = timestamp
    }
}

public struct CoachDailySnapshot: Equatable, Sendable {
    public let dateKey: String
    public let eatenMacros: MacroNutrients
    public let eatenMicros: MicroNutrients
    public let energy: DailyEnergyLog
    public let calorieBudgetKcal: Double
    public let remainingBudgetKcal: Double
    public let netDeficitKcal: Double
    public let todayMeals: [MealLog]
    public let activeFast: FastingSession?
    public let macroReport: MacroAssessmentReport
    public let todayMicroAdvisories: [MicronutrientAdvisory]
    public let weeklyMicroAdvisories: [MicronutrientAdvisory]

    public var allPriorityAdvisories: [MicronutrientAdvisory] {
        var seen: Set<String> = []
        var merged: [MicronutrientAdvisory] = []
        for item in todayMicroAdvisories + weeklyMicroAdvisories {
            if seen.insert(item.id).inserted {
                merged.append(item)
            }
        }
        return merged
    }
}

// MARK: - AI Nutrition Consultant Service

public final class NutritionConsultantService: Sendable {
    private let database: AppDatabase
    private let energyEngine: EnergyEngine
    private let fastingService: FastingService
    private let analyticsEngine: ReportsAnalyticsEngine
    private let gemini: GeminiAPIProviding

    public init(
        database: AppDatabase,
        energyEngine: EnergyEngine,
        fastingService: FastingService,
        analyticsEngine: ReportsAnalyticsEngine,
        gemini: GeminiAPIProviding
    ) {
        self.database = database
        self.energyEngine = energyEngine
        self.fastingService = fastingService
        self.analyticsEngine = analyticsEngine
        self.gemini = gemini
    }

    public func buildDailySnapshot(
        profile: UserProfile,
        referenceDate: Date = Date(),
        calendar: Calendar = .current
    ) -> CoachDailySnapshot {
        let todayKey = DateKeyFormatter.dateKey(from: referenceDate, timeZone: calendar.timeZone)
        let todayMeals = (try? database.fetchMeals(forDateKey: todayKey)) ?? []
        let recentWeights = (try? database.fetchWeightLogs(limit: 7)) ?? []
        let latestWeight = recentWeights.first?.weightKg ?? profile.currentWeightKg

        let energy = energyEngine.resolveDailyEnergy(
            forDateKey: todayKey,
            profile: profile,
            weightKgOverride: latestWeight
        )
        let eatenMacros = todayMeals.reduce(MacroNutrients.zero) { $0 + $1.totalMacros }
        let eatenMicros = todayMeals.reduce(MicroNutrients.empty) { $0.adding($1.totalMicros) }

        let budget = max(1200.0, energy.totalBurnKcal - profile.targetDailyDeficitKcal)
        let remaining = budget - eatenMacros.kcal
        let netDeficit = energy.totalBurnKcal - eatenMacros.kcal

        let macroReport = NutritionHealthAdvisor.evaluateMacros(
            macros: eatenMacros,
            calorieBudgetKcal: budget,
            profile: profile,
            meals: todayMeals
        )

        let todayMicroRows = ReportsAnalyticsEngine.computeMicronutrientStatuses(
            forMicrosList: todayMeals.isEmpty ? [] : [eatenMicros],
            sex: profile.sexForBMR
        )
        let todayMicroAdvisories = NutritionHealthAdvisor.evaluateMicronutrients(
            rows: todayMicroRows,
            dietType: profile.dietType,
            countryCode: profile.defaultCountry
        )

        let weeklyMicroAdvisories: [MicronutrientAdvisory]
        if let reports = try? analyticsEngine.buildSnapshot(profile: profile, referenceDate: referenceDate, calendar: calendar) {
            weeklyMicroAdvisories = NutritionHealthAdvisor.evaluateMicronutrients(
                rows: reports.micronutrientStatuses7d,
                dietType: profile.dietType,
                countryCode: profile.defaultCountry
            )
        } else {
            weeklyMicroAdvisories = []
        }

        let activeFast = fastingService.activeSession()

        return CoachDailySnapshot(
            dateKey: todayKey,
            eatenMacros: eatenMacros,
            eatenMicros: eatenMicros,
            energy: energy,
            calorieBudgetKcal: budget,
            remainingBudgetKcal: remaining,
            netDeficitKcal: netDeficit,
            todayMeals: todayMeals,
            activeFast: activeFast,
            macroReport: macroReport,
            todayMicroAdvisories: todayMicroAdvisories,
            weeklyMicroAdvisories: weeklyMicroAdvisories
        )
    }

    public func consult(
        question: String,
        history: [CoachMessage],
        snapshot: CoachDailySnapshot,
        profile: UserProfile,
        now: Date = Date()
    ) async throws -> CoachAdviceResponse {
        let trimmed = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw MealAnalyzerError.emptyInput
        }

        let topStaples = (try? database.searchPersonalStaples(query: nil, limit: 12)) ?? []
        let systemInstruction = Prompts.nutritionCoachSystemInstruction(
            profile: profile,
            topStaples: topStaples
        )

        let contextBlock = Self.formatSnapshotContext(snapshot: snapshot, profile: profile, now: now)

        var contents: [GeminiContent] = []
        let recentHistory = history.suffix(6)
        for msg in recentHistory {
            if msg.isUser {
                contents.append(GeminiContent(role: "user", parts: [.text(msg.text)]))
            } else if let advice = msg.advice {
                let compactReply = "\(advice.verdict.badgeLabel): \(advice.headline). \(advice.summary)"
                contents.append(GeminiContent(role: "model", parts: [.text(compactReply)]))
            } else {
                contents.append(GeminiContent(role: "model", parts: [.text(msg.text)]))
            }
        }

        let currentTurnPrompt = """
        \(contextBlock)

        USER QUESTION:
        "\(trimmed)"

        Evaluate against today's live state and return ONLY the required JSON object.
        """
        contents.append(GeminiContent(role: "user", parts: [.text(currentTurnPrompt)]))

        let model = profile.geminiModel
        let cappedThinking = AppConfig.Thinking.capped(
            profile.thinkingLevel,
            max: AppConfig.Thinking.nutritionCoach
        )
        let thinking = model.normalizedThinkingLevel(cappedThinking)

        let response = try await gemini.generateContent(
            model: model,
            systemInstruction: systemInstruction,
            contents: contents,
            tools: nil,
            generationConfig: GeminiGenerationConfig(
                temperature: 0.3,
                responseMimeType: "application/json",
                thinkingConfig: GeminiThinkingConfig(thinkingLevel: thinking)
            )
        )

        guard let rawText = response.firstText else {
            throw GeminiError.emptyResponse
        }

        if let parsed = Self.decodeCoachResponse(from: rawText) {
            return parsed
        }

        // Graceful fallback if the model returned plain prose
        return CoachAdviceResponse(
            verdict: .advice,
            headline: "Coach Recommendation",
            summary: rawText.trimmingCharacters(in: .whitespacesAndNewlines),
            estimatedImpact: nil,
            smartTweaks: [],
            micronutrientNote: nil,
            betterAlternatives: []
        )
    }

    public static func formatSnapshotContext(
        snapshot: CoachDailySnapshot,
        profile: UserProfile,
        now: Date = Date()
    ) -> String {
        var lines: [String] = []
        lines.append("TODAY'S LIVE NUTRITION STATE (\(snapshot.dateKey), local time \(now.formatted(date: .omitted, time: .shortened))):")
        lines.append(
            "- Energy: Eaten \(Int(snapshot.eatenMacros.kcal.rounded())) kcal | Daily Burn \(Int(snapshot.energy.totalBurnKcal.rounded())) kcal " +
            "(Resting \(Int(snapshot.energy.restingKcal.rounded())) + Active \(Int(snapshot.energy.activeKcal.rounded())), \(snapshot.energy.steps) steps)"
        )
        lines.append(
            "- Calorie Budget: \(Int(snapshot.calorieBudgetKcal.rounded())) kcal | " +
            "Remaining: \(Int(snapshot.remainingBudgetKcal.rounded())) kcal | " +
            "Current Net Deficit vs Burn: \(Int(snapshot.netDeficitKcal.rounded())) kcal"
        )
        let sugarSplit = snapshot.macroReport.sugarBreakdown
        let sugarSummary: String = {
            let total = Int(snapshot.eatenMacros.sugarG.rounded())
            guard sugarSplit.hasWholeFoodSugar || sugarSplit.hasFreeSugar else {
                return "Sugar \(total)g"
            }
            let free = Int(sugarSplit.freeSugarG.rounded())
            let whole = Int(sugarSplit.wholeFoodSugarG.rounded())
            return "Sugar \(total)g (est. \(free)g free/juice/added; \(whole)g whole fruit/dairy)"
        }()
        lines.append(
            "- Macros So Far: Protein \(Int(snapshot.eatenMacros.proteinG.rounded()))/\(Int(profile.dailyProteinTargetG.rounded()))g | " +
            "Carbs \(Int(snapshot.eatenMacros.carbsG.rounded()))g | Fat \(Int(snapshot.eatenMacros.fatG.rounded()))g " +
            "(Sat. Fat \(Int(snapshot.eatenMacros.saturatedFatG.rounded()))g) | " +
            "Fiber \(Int(snapshot.eatenMacros.fiberG.rounded()))g | \(sugarSummary)"
        )

        if let fast = snapshot.activeFast {
            let elapsed = FastingService.formatCompactDuration(fast.elapsedSeconds(at: now))
            if fast.didReachGoal(at: now) {
                lines.append("- Fasting Status: Actively fasting (\(fast.planBadge)) — GOAL REACHED (\(elapsed) elapsed; ready to break fast).")
            } else {
                let left = FastingService.formatCompactDuration(fast.remainingSeconds(at: now))
                lines.append("- Fasting Status: Actively fasting (\(fast.planBadge)) — \(elapsed) elapsed, \(left) remaining until \(fast.targetEndDate.formatted(date: .omitted, time: .shortened)).")
            }
        } else {
            lines.append("- Fasting Status: Currently in eating window (plan: \(profile.fastingSettings.planDisplayName)).")
        }

        if !snapshot.macroReport.warnings.isEmpty {
            lines.append("\nMACRO WEIGHT-LOSS FLAGS TODAY:")
            for w in snapshot.macroReport.warnings {
                lines.append("- \(w.headline)")
            }
        }

        if !snapshot.todayMeals.isEmpty {
            lines.append("\nMEALS LOGGED TODAY:")
            for meal in snapshot.todayMeals.prefix(8) {
                let names = meal.items.isEmpty ? (meal.inputText ?? "Meal") : meal.items.map(\.name).joined(separator: ", ")
                let t = meal.loggedAt.formatted(date: .omitted, time: .shortened)
                lines.append("- [\(t), \(meal.mealContext.displayName)] \(names): \(Int(meal.totalMacros.kcal.rounded())) kcal, P \(Int(meal.totalMacros.proteinG.rounded()))g, F \(Int(meal.totalMacros.fatG.rounded()))g, Sugar \(Int(meal.totalMacros.sugarG.rounded()))g, Fiber \(Int(meal.totalMacros.fiberG.rounded()))g")
            }
        } else {
            lines.append("\nMEALS LOGGED TODAY: None yet.")
        }

        if !snapshot.todayMicroAdvisories.isEmpty {
            lines.append("\nMICRONUTRIENT FLAGS TODAY:")
            for adv in snapshot.todayMicroAdvisories.prefix(6) {
                lines.append("- [\(adv.issue.badgeLabel.uppercased())] \(adv.headline)")
            }
        }

        if !snapshot.weeklyMicroAdvisories.isEmpty {
            lines.append("\n7-DAY ROLLING MICRONUTRIENT PATTERNS:")
            for adv in snapshot.weeklyMicroAdvisories.prefix(6) {
                lines.append("- [\(adv.issue.badgeLabel.uppercased())] \(adv.headline)")
            }
        }

        return lines.joined(separator: "\n")
    }

    private static func decodeCoachResponse(from rawText: String) -> CoachAdviceResponse? {
        let jsonText: String
        if let start = rawText.firstIndex(of: "{"), let end = rawText.lastIndex(of: "}") {
            jsonText = String(rawText[start...end])
        } else {
            jsonText = rawText
        }
        guard let data = jsonText.data(using: .utf8),
              let dto = try? JSONDecoder().decode(CoachAdviceDTO.self, from: data) else {
            return nil
        }
        let verdict = CoachVerdict(rawValue: dto.verdict?.lowercased() ?? "") ?? .advice
        let headline = dto.headline?.trimmingCharacters(in: .whitespacesAndNewlines)
        let summary = dto.summary?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let summary, !summary.isEmpty else { return nil }

        let tweaks = (dto.smartTweaks ?? [])
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        let alts = (dto.betterAlternatives ?? [])
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        let impact = dto.estimatedImpact?.trimmingCharacters(in: .whitespacesAndNewlines)
        let microNote = dto.micronutrientNote?.trimmingCharacters(in: .whitespacesAndNewlines)

        return CoachAdviceResponse(
            verdict: verdict,
            headline: (headline?.isEmpty == false) ? headline! : verdict.badgeLabel,
            summary: summary,
            estimatedImpact: (impact?.isEmpty == false) ? impact : nil,
            smartTweaks: tweaks,
            micronutrientNote: (microNote?.isEmpty == false) ? microNote : nil,
            betterAlternatives: alts
        )
    }
}

private struct CoachAdviceDTO: Decodable {
    let verdict: String?
    let headline: String?
    let summary: String?
    let estimatedImpact: String?
    let smartTweaks: [String]?
    let micronutrientNote: String?
    let betterAlternatives: [String]?
}

import Foundation

public struct DailyBalancePoint: Identifiable, Equatable, Sendable {
    public var id: String { dateKey }
    public let dateKey: String
    public let date: Date
    public let eatenKcal: Double
    public let burnKcal: Double
    public let restingKcal: Double
    public let activeKcal: Double
    public let steps: Int
    public let energySource: EnergySource
    public let macros: MacroNutrients
    public let micros: MicroNutrients
    public let mealCount: Int
    public let itemsWithMicronutrients: Int
    public let totalItems: Int

    /// Positive means calorie deficit (`burn - eaten > 0`); negative means calorie surplus.
    public var netDeficitKcal: Double { burnKcal - eatenKcal }
    public var hasLoggedMeals: Bool { mealCount > 0 }
}

public struct PeriodComparisonSummary: Equatable, Sendable {
    public let label: String
    public let currentLoggedDays: Int
    public let previousLoggedDays: Int
    public let currentAvgIntakeKcal: Double
    public let previousAvgIntakeKcal: Double
    public let currentAvgBurnKcal: Double
    public let previousAvgBurnKcal: Double
    public let currentAvgDeficitKcal: Double
    public let previousAvgDeficitKcal: Double
    public let currentTotalDeficitKcal: Double
    public let previousTotalDeficitKcal: Double
    public let currentAvgProteinG: Double
    public let previousAvgProteinG: Double

    public var intakeDeltaKcal: Double { currentAvgIntakeKcal - previousAvgIntakeKcal }
    public var burnDeltaKcal: Double { currentAvgBurnKcal - previousAvgBurnKcal }
    public var deficitDeltaKcal: Double { currentAvgDeficitKcal - previousAvgDeficitKcal }
    public var proteinDeltaG: Double { currentAvgProteinG - previousAvgProteinG }
    public var estimatedFatChangeKg: Double { -currentTotalDeficitKcal / AppConfig.Energy.kcalPerKgFat }
}

public struct ContextBreakdownRow: Identifiable, Equatable, Sendable {
    public var id: MealContext { context }
    public let context: MealContext
    public let mealCount: Int
    public let avgKcalPerMeal: Double
    public let avgProteinG: Double
    public let avgFatG: Double
    public let sharePercent: Double
}

public struct MicronutrientStatusRow: Identifiable, Equatable, Sendable {
    public let id: String
    public let name: String
    public let unit: String
    public let dailyAverage: Double?
    public let target: Double
    public let isUpperLimit: Bool
    public let daysReported: Int

    public var percentOfTarget: Double? {
        guard let dailyAverage, target > 0 else { return nil }
        return (dailyAverage / target) * 100.0
    }

    public var upperLimit: Double? {
        isUpperLimit ? target : AppConfig.MicronutrientRDA.upperLimit(forID: id)
    }

    public var isOverbudget: Bool {
        guard let dailyAverage, let limit = upperLimit, limit > 0 else { return false }
        return dailyAverage > limit
    }

    public var isUnderbudget: Bool {
        guard let dailyAverage, !isUpperLimit, target > 0 else { return false }
        return (dailyAverage / target) < AppConfig.MicronutrientRDA.gapAlertRatio
    }

    public var isAlert: Bool {
        isOverbudget || isUnderbudget
    }
}

public enum DeficitHeatmapStatus: String, Equatable, Sendable {
    case noData
    case hitTarget
    case mildDeficit
    case surplus
}

public struct CalendarHeatmapDay: Identifiable, Equatable, Sendable {
    public var id: String { dateKey }
    public let dateKey: String
    public let date: Date
    public let dayNumber: Int
    public let deficitKcal: Double?
    public let status: DeficitHeatmapStatus
}

public struct ReportsSnapshot: Equatable, Sendable {
    public let last30Days: [DailyBalancePoint]
    public let weekOverWeek: PeriodComparisonSummary
    public let monthOverMonth: PeriodComparisonSummary
    public let weightTrend: [WeightLog]
    public let weightEMADelta7dKg: Double?
    public let weightEMADelta30dKg: Double?
    public let contextBreakdowns: [ContextBreakdownRow]
    public let micronutrientStatuses7d: [MicronutrientStatusRow]
    public let micronutrientCoverage7d: MicronutrientCoverage
    public let heatmapDays: [CalendarHeatmapDay]
}

/// Pure deterministic analytics engine computing Week-over-Week (WoW) and Month-over-Month (MoM)
/// calorie deficit reports, 7-day EMA weight trends, Home vs. Office Cafeteria vs. Restaurant averages,
/// 11-micronutrient gap alerts, and deficit calendar heatmaps.
public final class ReportsAnalyticsEngine: Sendable {
    private let database: AppDatabase
    private let energyEngine: EnergyEngine

    public init(database: AppDatabase, energyEngine: EnergyEngine) {
        self.database = database
        self.energyEngine = energyEngine
    }

    public func buildSnapshot(
        profile: UserProfile,
        referenceDate: Date = Date(),
        calendar: Calendar = .current
    ) throws -> ReportsSnapshot {
        let startOfToday = calendar.startOfDay(for: referenceDate)
        guard let start60DaysAgo = calendar.date(byAdding: .day, value: -59, to: startOfToday) else {
            return emptySnapshot()
        }

        let startKey = DateKeyFormatter.dateKey(from: start60DaysAgo, timeZone: calendar.timeZone)
        let endKey = DateKeyFormatter.dateKey(from: startOfToday, timeZone: calendar.timeZone)

        let meals = try database.fetchMeals(fromDateKey: startKey, toDateKey: endKey)
        let energyLogs = try database.fetchDailyEnergy(fromDateKey: startKey, toDateKey: endKey)
        let weightLogsDesc = try database.fetchWeightLogs(limit: 120)
        let weightLogsAsc = weightLogsDesc.reversed().map { $0 }

        let mealsByDay = Dictionary(grouping: meals, by: \.dateKey)
        let energyByDay = Dictionary(uniqueKeysWithValues: energyLogs.map { ($0.dateKey, $0) })

        // Build 60 chronological DailyBalancePoints so both WoW (7 vs 7) and MoM (30 vs 30) are exact
        var all60Days: [DailyBalancePoint] = []
        var latestKnownWeight = weightLogsAsc.first?.weightKg ?? profile.currentWeightKg
        let weightByDay = Dictionary(uniqueKeysWithValues: weightLogsAsc.map { ($0.dateKey, $0.weightKg) })

        for offset in stride(from: -59, through: 0, by: 1) {
            guard let dayDate = calendar.date(byAdding: .day, value: offset, to: startOfToday) else { continue }
            let dk = DateKeyFormatter.dateKey(from: dayDate, timeZone: calendar.timeZone)
            if let loggedWeight = weightByDay[dk] {
                latestKnownWeight = loggedWeight
            }

            let dayMeals = mealsByDay[dk] ?? []
            let dayMacros = dayMeals.reduce(MacroNutrients.zero) { $0 + $1.totalMacros }
            let dayMicros = dayMeals.reduce(MicroNutrients.empty) { $0.adding($1.totalMicros) }
            let totalItems = dayMeals.reduce(0) { $0 + $1.items.count }
            let itemsWithMicros = dayMeals.reduce(0) { acc, meal in
                acc + meal.items.filter(\.hasMicronutrientData).count
            }

            let energy: DailyEnergyLog
            if let synced = energyByDay[dk] {
                energy = synced
            } else {
                let resting = profile.estimatedRestingKcal(weightKgOverride: latestKnownWeight)
                energy = DailyEnergyLog(
                    dateKey: dk,
                    steps: 0,
                    restingKcal: resting,
                    activeKcal: profile.defaultActiveKcal,
                    source: .estimated,
                    syncedAt: dayDate
                )
            }

            all60Days.append(
                DailyBalancePoint(
                    dateKey: dk,
                    date: dayDate,
                    eatenKcal: dayMacros.kcal,
                    burnKcal: energy.totalBurnKcal,
                    restingKcal: energy.restingKcal,
                    activeKcal: energy.activeKcal,
                    steps: energy.steps,
                    energySource: energy.source,
                    macros: dayMacros,
                    micros: dayMicros,
                    mealCount: dayMeals.count,
                    itemsWithMicronutrients: itemsWithMicros,
                    totalItems: totalItems
                )
            )
        }

        let last30 = Array(all60Days.suffix(30))
        let prev30 = Array(all60Days.prefix(max(0, all60Days.count - 30)))
        let last7 = Array(all60Days.suffix(7))
        let prev7 = Array(all60Days.dropLast(7).suffix(7))

        let wow = Self.comparePeriods(label: "Week over Week (7d)", current: last7, previous: prev7)
        let mom = Self.comparePeriods(label: "Month over Month (30d)", current: last30, previous: prev30)

        // Context breakdowns over last 30 days
        let last30StartKey = last30.first?.dateKey ?? startKey
        let mealsLast30 = meals.filter { $0.dateKey >= last30StartKey }
        let contextRows = Self.computeContextBreakdowns(meals: mealsLast30)

        // 7-day Micronutrient averages & coverage
        let loggedLast7 = last7.filter(\.hasLoggedMeals)
        let microRows = Self.computeMicronutrientStatuses(forLoggedDays: loggedLast7, sex: profile.sexForBMR)
        let microCoverage7d = MicronutrientCoverage(
            itemsWithMicronutrients: loggedLast7.reduce(0) { $0 + $1.itemsWithMicronutrients },
            totalItems: loggedLast7.reduce(0) { $0 + $1.totalItems }
        )

        // 28-day Calendar Deficit Heatmap
        let heatmap = Self.buildHeatmap(
            days: Array(all60Days.suffix(28)),
            targetDeficitKcal: profile.targetDailyDeficitKcal,
            calendar: calendar
        )

        // Weight 7d & 30d EMA deltas
        let weightDelta7 = Self.computeEMADelta(weightLogsAsc: weightLogsAsc, daysBack: 7, referenceDate: startOfToday, calendar: calendar)
        let weightDelta30 = Self.computeEMADelta(weightLogsAsc: weightLogsAsc, daysBack: 30, referenceDate: startOfToday, calendar: calendar)

        return ReportsSnapshot(
            last30Days: last30,
            weekOverWeek: wow,
            monthOverMonth: mom,
            weightTrend: weightLogsAsc,
            weightEMADelta7dKg: weightDelta7,
            weightEMADelta30dKg: weightDelta30,
            contextBreakdowns: contextRows,
            micronutrientStatuses7d: microRows,
            micronutrientCoverage7d: microCoverage7d,
            heatmapDays: heatmap
        )
    }

    // MARK: - Reusable Pure Calculations

    public static func comparePeriods(
        label: String,
        current: [DailyBalancePoint],
        previous: [DailyBalancePoint]
    ) -> PeriodComparisonSummary {
        let curLogged = current.filter(\.hasLoggedMeals)
        let prevLogged = previous.filter(\.hasLoggedMeals)

        func avg(_ list: [DailyBalancePoint], _ selector: (DailyBalancePoint) -> Double) -> Double {
            guard !list.isEmpty else { return 0 }
            return list.reduce(0) { $0 + selector($1) } / Double(list.count)
        }

        let curTotalDeficit = curLogged.reduce(0) { $0 + $1.netDeficitKcal }
        let prevTotalDeficit = prevLogged.reduce(0) { $0 + $1.netDeficitKcal }

        return PeriodComparisonSummary(
            label: label,
            currentLoggedDays: curLogged.count,
            previousLoggedDays: prevLogged.count,
            currentAvgIntakeKcal: avg(curLogged, \.eatenKcal),
            previousAvgIntakeKcal: avg(prevLogged, \.eatenKcal),
            currentAvgBurnKcal: avg(curLogged, \.burnKcal),
            previousAvgBurnKcal: avg(prevLogged, \.burnKcal),
            currentAvgDeficitKcal: avg(curLogged, \.netDeficitKcal),
            previousAvgDeficitKcal: avg(prevLogged, \.netDeficitKcal),
            currentTotalDeficitKcal: curTotalDeficit,
            previousTotalDeficitKcal: prevTotalDeficit,
            currentAvgProteinG: avg(curLogged) { $0.macros.proteinG },
            previousAvgProteinG: avg(prevLogged) { $0.macros.proteinG }
        )
    }

    public static func computeContextBreakdowns(meals: [MealLog]) -> [ContextBreakdownRow] {
        guard !meals.isEmpty else { return [] }
        let totalCount = Double(meals.count)
        let grouped = Dictionary(grouping: meals, by: \.mealContext)

        return MealContext.allCases.compactMap { ctx in
            guard let group = grouped[ctx], !group.isEmpty else { return nil }
            let count = Double(group.count)
            return ContextBreakdownRow(
                context: ctx,
                mealCount: group.count,
                avgKcalPerMeal: group.reduce(0) { $0 + $1.totalMacros.kcal } / count,
                avgProteinG: group.reduce(0) { $0 + $1.totalMacros.proteinG } / count,
                avgFatG: group.reduce(0) { $0 + $1.totalMacros.fatG } / count,
                sharePercent: (count / totalCount) * 100.0
            )
        }
        .sorted { $0.mealCount > $1.mealCount }
    }

    /// Computes status rows for all 11 tracked micronutrients (works both for 7-day averages and 1-day Today scorecard).
    public static func computeMicronutrientStatuses(
        forLoggedDays days: [DailyBalancePoint],
        sex: BiologicalSexForBMR
    ) -> [MicronutrientStatusRow] {
        computeMicronutrientStatuses(forMicrosList: days.map(\.micros), sex: sex)
    }

    public static func computeMicronutrientStatuses(
        forMicrosList microsList: [MicroNutrients],
        sex: BiologicalSexForBMR
    ) -> [MicronutrientStatusRow] {
        struct MicroSpec {
            let id: String
            let name: String
            let unit: String
            let target: Double
            let isUpperLimit: Bool
            let extract: (MicroNutrients) -> Double?
        }

        let specs: [MicroSpec] = [
            MicroSpec(id: "iron", name: "Iron", unit: "mg", target: AppConfig.MicronutrientRDA.ironMg(for: sex), isUpperLimit: false, extract: \.ironMg),
            MicroSpec(id: "calcium", name: "Calcium", unit: "mg", target: AppConfig.MicronutrientRDA.calciumMg, isUpperLimit: false, extract: \.calciumMg),
            MicroSpec(id: "zinc", name: "Zinc", unit: "mg", target: AppConfig.MicronutrientRDA.zincMg(for: sex), isUpperLimit: false, extract: \.zincMg),
            MicroSpec(id: "magnesium", name: "Magnesium", unit: "mg", target: AppConfig.MicronutrientRDA.magnesiumMg(for: sex), isUpperLimit: false, extract: \.magnesiumMg),
            MicroSpec(id: "potassium", name: "Potassium", unit: "mg", target: AppConfig.MicronutrientRDA.potassiumMg, isUpperLimit: false, extract: \.potassiumMg),
            MicroSpec(id: "sodium", name: "Sodium (limit)", unit: "mg", target: AppConfig.MicronutrientRDA.sodiumUpperLimitMg, isUpperLimit: true, extract: \.sodiumMg),
            MicroSpec(id: "b12", name: "Vitamin B12", unit: "µg", target: AppConfig.MicronutrientRDA.vitaminB12Ug, isUpperLimit: false, extract: \.vitaminB12Ug),
            MicroSpec(id: "vitd", name: "Vitamin D", unit: "µg", target: AppConfig.MicronutrientRDA.vitaminDUg, isUpperLimit: false, extract: \.vitaminDUg),
            MicroSpec(id: "folate", name: "Folate", unit: "µg", target: AppConfig.MicronutrientRDA.folateUg, isUpperLimit: false, extract: \.folateUg),
            MicroSpec(id: "vitc", name: "Vitamin C", unit: "mg", target: AppConfig.MicronutrientRDA.vitaminCMg(for: sex), isUpperLimit: false, extract: \.vitaminCMg),
            MicroSpec(id: "vita", name: "Vitamin A", unit: "µg", target: AppConfig.MicronutrientRDA.vitaminAUg(for: sex), isUpperLimit: false, extract: \.vitaminAUg)
        ]

        return specs.map { spec in
            let present = microsList.compactMap(spec.extract)
            let average: Double? = present.isEmpty ? nil : (present.reduce(0, +) / Double(present.count))
            return MicronutrientStatusRow(
                id: spec.id,
                name: spec.name,
                unit: spec.unit,
                dailyAverage: average,
                target: spec.target,
                isUpperLimit: spec.isUpperLimit,
                daysReported: present.count
            )
        }
    }

    public static func buildHeatmap(
        days: [DailyBalancePoint],
        targetDeficitKcal: Double,
        calendar: Calendar = .current
    ) -> [CalendarHeatmapDay] {
        let targetThreshold = max(50, targetDeficitKcal * 0.75)
        return days.map { point in
            let dayNum = calendar.component(.day, from: point.date)
            guard point.hasLoggedMeals else {
                return CalendarHeatmapDay(
                    dateKey: point.dateKey,
                    date: point.date,
                    dayNumber: dayNum,
                    deficitKcal: nil,
                    status: .noData
                )
            }
            let status: DeficitHeatmapStatus
            if point.netDeficitKcal >= targetThreshold {
                status = .hitTarget
            } else if point.netDeficitKcal >= 0 {
                status = .mildDeficit
            } else {
                status = .surplus
            }
            return CalendarHeatmapDay(
                dateKey: point.dateKey,
                date: point.date,
                dayNumber: dayNum,
                deficitKcal: point.netDeficitKcal,
                status: status
            )
        }
    }

    private static func computeEMADelta(
        weightLogsAsc: [WeightLog],
        daysBack: Int,
        referenceDate: Date,
        calendar: Calendar
    ) -> Double? {
        guard let latest = weightLogsAsc.last,
              let cutoffDate = calendar.date(byAdding: .day, value: -daysBack, to: referenceDate) else {
            return nil
        }
        let cutoffKey = DateKeyFormatter.dateKey(from: cutoffDate, timeZone: calendar.timeZone)
        guard let baseline = weightLogsAsc.last(where: { $0.dateKey <= cutoffKey }) ?? (weightLogsAsc.count >= 2 ? weightLogsAsc.first : nil),
              baseline.dateKey != latest.dateKey else {
            return nil
        }
        return latest.ema7dKg - baseline.ema7dKg
    }

    private func emptySnapshot() -> ReportsSnapshot {
        let zeroPeriod = PeriodComparisonSummary(
            label: "",
            currentLoggedDays: 0,
            previousLoggedDays: 0,
            currentAvgIntakeKcal: 0,
            previousAvgIntakeKcal: 0,
            currentAvgBurnKcal: 0,
            previousAvgBurnKcal: 0,
            currentAvgDeficitKcal: 0,
            previousAvgDeficitKcal: 0,
            currentTotalDeficitKcal: 0,
            previousTotalDeficitKcal: 0,
            currentAvgProteinG: 0,
            previousAvgProteinG: 0
        )
        return ReportsSnapshot(
            last30Days: [],
            weekOverWeek: zeroPeriod,
            monthOverMonth: zeroPeriod,
            weightTrend: [],
            weightEMADelta7dKg: nil,
            weightEMADelta30dKg: nil,
            contextBreakdowns: [],
            micronutrientStatuses7d: [],
            micronutrientCoverage7d: MicronutrientCoverage(itemsWithMicronutrients: 0, totalItems: 0),
            heatmapDays: []
        )
    }
}

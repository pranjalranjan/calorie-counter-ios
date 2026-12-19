import CoreMotion
import Foundation

public extension Notification.Name {
    static let calorieCounterExternalDataSynced = Notification.Name("CalorieCounterExternalDataSynced")
}

public extension EnergySource {
    /// Higher priority sources (Apple Health > Shortcuts > CoreMotion Pedometer > Estimated BMR)
    /// are never overwritten by lower-tier automatic syncs for the same date.
    var priorityRank: Int {
        switch self {
        case .estimated: return 0
        case .pedometer: return 1
        case .shortcuts: return 2
        case .appleHealth: return 3
        }
    }

    var displayName: String {
        switch self {
        case .estimated: return "Estimated (Mifflin-St Jeor)"
        case .pedometer: return "iPhone Motion Pedometer"
        case .shortcuts: return "Apple Health (Shortcuts)"
        case .appleHealth: return "Apple Health (Direct)"
        }
    }
}

public struct PedometerDaySample: Equatable, Sendable {
    public let steps: Int
    public let distanceMeters: Double?

    public init(steps: Int, distanceMeters: Double? = nil) {
        self.steps = steps
        self.distanceMeters = distanceMeters
    }
}

public protocol PedometerProviding: Sendable {
    func isAvailable() -> Bool
    func query(from start: Date, to end: Date) async -> PedometerDaySample?
}

/// Tier 1 ($0 Free Apple ID): reads up to 7 rolling days of steps and walking distance
/// directly from the iPhone's CoreMotion coprocessor — no paid Apple Developer account required.
public final class CoreMotionPedometerProvider: PedometerProviding, @unchecked Sendable {
    private let pedometer = CMPedometer()

    public init() {}

    public func isAvailable() -> Bool {
        CMPedometer.isStepCountingAvailable()
    }

    public func query(from start: Date, to end: Date) async -> PedometerDaySample? {
        guard CMPedometer.isStepCountingAvailable() else { return nil }
        return await withCheckedContinuation { continuation in
            pedometer.queryPedometerData(from: start, to: end) { data, _ in
                guard let data else {
                    continuation.resume(returning: nil)
                    return
                }
                let sample = PedometerDaySample(
                    steps: data.numberOfSteps.intValue,
                    distanceMeters: data.distance?.doubleValue
                )
                continuation.resume(returning: sample)
            }
        }
    }
}

/// Unified 3-Tier Daily Energy Engine:
///   - Tier 1 (Automatic, $0): CoreMotion `CMPedometer` 7-day steps/distance + Mifflin-St Jeor resting BMR.
///   - Tier 2 (Full Apple Health, $0): iOS Shortcuts `AppIntent` syncing Resting + Active + Steps + Weight.
///   - Tier 3 (Optional paid entitlement): Direct `#if HEALTHKIT_ENABLED` HealthKit reads.
public final class EnergyEngine: Sendable {
    private let database: AppDatabase
    private let pedometer: PedometerProviding

    public init(
        database: AppDatabase,
        pedometer: PedometerProviding = CoreMotionPedometerProvider()
    ) {
        self.database = database
        self.pedometer = pedometer
    }

    public var isPedometerAvailable: Bool {
        pedometer.isAvailable()
    }

    /// Deterministic active burn estimator from CoreMotion steps & optional distance.
    /// Prefers walking distance when available; falls back to step count scaled by body weight.
    public static func estimateActiveKcal(
        steps: Int,
        distanceMeters: Double?,
        weightKg: Double
    ) -> Double {
        let safeWeight = max(35, min(200, weightKg))
        if let meters = distanceMeters, meters > 0 {
            let km = meters / 1000.0
            return max(0, km * safeWeight * AppConfig.Energy.kcalPerKmPerKg)
        }
        return max(0, Double(max(0, steps)) * safeWeight * AppConfig.Energy.kcalPerStepPerKg)
    }

    /// Resolves the best available energy record for a given date key, falling back cleanly
    /// to Mifflin-St Jeor resting BMR + configured baseline active burn when no sensor data exists.
    public func resolveDailyEnergy(
        forDateKey dateKey: String,
        profile: UserProfile,
        weightKgOverride: Double? = nil
    ) -> DailyEnergyLog {
        if let saved = try? database.fetchDailyEnergy(forDateKey: dateKey) {
            return saved
        }
        let resting = profile.estimatedRestingKcal(weightKgOverride: weightKgOverride)
        return DailyEnergyLog(
            dateKey: dateKey,
            steps: 0,
            restingKcal: resting,
            activeKcal: profile.defaultActiveKcal,
            source: .estimated,
            syncedAt: Date()
        )
    }

    /// Syncs up to the last `days` calendar days from CoreMotion `CMPedometer`.
    /// Respects source priority: never overwrites `.shortcuts` or `.appleHealth` records for the same date.
    @discardableResult
    public func syncRecentPedometerDays(
        days: Int = AppConfig.Energy.pedometerLookbackDays,
        profile: UserProfile,
        referenceDate: Date = Date(),
        calendar: Calendar = .current
    ) async -> Int {
        guard pedometer.isAvailable() else { return 0 }

        let latestWeight = (try? database.fetchWeightLogs(limit: 1))?.first?.weightKg ?? profile.currentWeightKg
        let resting = profile.estimatedRestingKcal(weightKgOverride: latestWeight)
        let startOfToday = calendar.startOfDay(for: referenceDate)
        var syncedCount = 0

        for offset in 0..<max(1, days) {
            guard let dayStart = calendar.date(byAdding: .day, value: -offset, to: startOfToday),
                  let nextDayStart = calendar.date(byAdding: .day, value: 1, to: dayStart) else {
                continue
            }
            let dayEnd = (offset == 0) ? referenceDate : nextDayStart
            let dateKey = DateKeyFormatter.dateKey(from: dayStart, timeZone: calendar.timeZone)

            if let existing = try? database.fetchDailyEnergy(forDateKey: dateKey),
               existing.source.priorityRank > EnergySource.pedometer.priorityRank {
                continue
            }

            if let sample = await pedometer.query(from: dayStart, to: dayEnd) {
                let activeKcal = Self.estimateActiveKcal(
                    steps: sample.steps,
                    distanceMeters: sample.distanceMeters,
                    weightKg: latestWeight
                )
                let log = DailyEnergyLog(
                    dateKey: dateKey,
                    steps: sample.steps,
                    restingKcal: resting,
                    activeKcal: activeKcal,
                    source: .pedometer,
                    syncedAt: Date()
                )
                if (try? database.upsertDailyEnergy(log)) != nil {
                    syncedCount += 1
                }
            }
        }
        return syncedCount
    }

    /// Tier 2 / Tier 3 ingestion helper (used by Apple Shortcuts `AppIntent` and optional direct HealthKit).
    /// Overwrites lower-priority records (e.g., `.estimated` or `.pedometer`) for the date,
    /// and optionally updates the daily `WeightLog` + 7-day EMA when body weight is supplied.
    @discardableResult
    public func ingestExternalEnergy(
        date: Date = Date(),
        restingKcal: Double,
        activeKcal: Double,
        steps: Int? = nil,
        weightKg: Double? = nil,
        source: EnergySource = .shortcuts
    ) throws -> DailyEnergyLog {
        let dateKey = DateKeyFormatter.dateKey(from: date)
        let existing = try? database.fetchDailyEnergy(forDateKey: dateKey)
        let effectiveSteps = steps ?? existing?.steps ?? 0

        let log = DailyEnergyLog(
            dateKey: dateKey,
            steps: max(0, effectiveSteps),
            restingKcal: max(0, restingKcal),
            activeKcal: max(0, activeKcal),
            source: source,
            syncedAt: Date()
        )
        if existing == nil || source.priorityRank >= (existing?.source.priorityRank ?? 0) {
            try database.upsertDailyEnergy(log)
        }

        if let weightKg, weightKg >= 25, weightKg <= 250 {
            let weightSource: WeightSource = (source == .appleHealth) ? .appleHealth : .shortcuts
            try database.upsertWeightLog(dateKey: dateKey, weightKg: weightKg, source: weightSource)
            var profile = (try? database.loadUserProfile()) ?? UserProfile()
            profile.currentWeightKg = weightKg
            try? database.saveUserProfile(profile)
        }

        return log
    }
}

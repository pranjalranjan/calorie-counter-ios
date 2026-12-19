import Foundation
#if HEALTHKIT_ENABLED
import HealthKit
#endif

/// Tier 3 Direct HealthKit adapter:
/// Compile-gated behind `-DHEALTHKIT_ENABLED` so builds on a Free Apple ID (which omits
/// the HealthKit capability entitlement) compile cleanly with zero signing errors.
/// If you upgrade to a Paid Apple Developer account, add the HealthKit capability + `HEALTHKIT_ENABLED`
/// Swift flag in `project.yml` to unlock direct HealthKit background sync.
public final class HealthKitService: Sendable {
    public init() {}

    public var isCompiledWithHealthKit: Bool {
        #if HEALTHKIT_ENABLED
        return true
        #else
        return false
        #endif
    }

    public var isAvailableOnDevice: Bool {
        #if HEALTHKIT_ENABLED
        return HKHealthStore.isHealthDataAvailable()
        #else
        return false
        #endif
    }

    public func syncToday(using energyEngine: EnergyEngine) async throws -> Bool {
        #if HEALTHKIT_ENABLED
        guard HKHealthStore.isHealthDataAvailable() else { return false }
        let store = HKHealthStore()
        guard let basalType = HKQuantityType.quantityType(forIdentifier: .basalEnergyBurned),
              let activeType = HKQuantityType.quantityType(forIdentifier: .activeEnergyBurned),
              let stepsType = HKQuantityType.quantityType(forIdentifier: .stepCount),
              let weightType = HKQuantityType.quantityType(forIdentifier: .bodyMass) else {
            return false
        }

        try await store.requestAuthorization(toShare: [], read: [basalType, activeType, stepsType, weightType])

        let calendar = Calendar.current
        let start = calendar.startOfDay(for: Date())
        let now = Date()
        let predicate = HKQuery.predicateForSamples(withStart: start, end: now, options: .strictStartDate)

        async let resting = querySum(store: store, type: basalType, unit: .kilocalorie(), predicate: predicate)
        async let active = querySum(store: store, type: activeType, unit: .kilocalorie(), predicate: predicate)
        async let steps = querySum(store: store, type: stepsType, unit: .count(), predicate: predicate)

        let (r, a, s) = await (resting, active, steps)
        _ = try energyEngine.ingestExternalEnergy(
            date: now,
            restingKcal: r,
            activeKcal: a,
            steps: Int(s.rounded()),
            weightKg: nil,
            source: .appleHealth
        )
        return true
        #else
        return false
        #endif
    }

    #if HEALTHKIT_ENABLED
    private func querySum(
        store: HKHealthStore,
        type: HKQuantityType,
        unit: HKUnit,
        predicate: NSPredicate
    ) async -> Double {
        await withCheckedContinuation { continuation in
            let query = HKStatisticsQuery(quantityType: type, quantitySamplePredicate: predicate, options: .cumulativeSum) { _, stats, _ in
                let val = stats?.sumQuantity()?.doubleValue(for: unit) ?? 0
                continuation.resume(returning: val)
            }
            store.execute(query)
        }
    }
    #endif
}

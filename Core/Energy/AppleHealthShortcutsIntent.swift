import AppIntents
import Foundation

/// Tier 2 Apple Health Bridge ($0 Free Apple ID):
/// Exposes a native iOS Shortcuts action ("Sync Apple Health Energy") that accepts Resting Energy,
/// Active Energy, Steps, and optional Weight from a 3-action Apple Health Personal Automation
/// and stores them directly in the on-device SQLite database.
@available(iOS 17.0, *)
public struct SyncAppleHealthEnergyIntent: AppIntent {
    public static var title: LocalizedStringResource = "Sync Apple Health Energy"
    public static var description = IntentDescription(
        "Syncs daily Resting Energy, Active Energy, Steps, and optional Body Weight from Apple Health into Calorie Counter."
    )
    public static var openAppWhenRun: Bool = false

    @Parameter(title: "Resting Energy (kcal)")
    public var restingKcal: Double

    @Parameter(title: "Active Energy (kcal)")
    public var activeKcal: Double

    @Parameter(title: "Steps")
    public var steps: Int?

    @Parameter(title: "Weight (kg)")
    public var weightKg: Double?

    @Parameter(title: "Date")
    public var date: Date?

    public init() {}

    public func perform() async throws -> some IntentResult & ProvidesDialog {
        let db = try AppDatabase.makeDefault()
        let engine = EnergyEngine(database: db)
        let targetDate = date ?? Date()
        let saved = try engine.ingestExternalEnergy(
            date: targetDate,
            restingKcal: restingKcal,
            activeKcal: activeKcal,
            steps: steps,
            weightKg: weightKg,
            source: .shortcuts
        )

        await MainActor.run {
            NotificationCenter.default.post(name: .calorieCounterExternalDataSynced, object: nil)
        }

        let totalBurn = Int(saved.totalBurnKcal.rounded())
        return .result(
            dialog: "Synced \(totalBurn) kcal total burn (\(Int(saved.restingKcal.rounded())) resting + \(Int(saved.activeKcal.rounded())) active) for \(saved.dateKey)."
        )
    }
}

@available(iOS 17.0, *)
public struct CalorieCounterShortcuts: AppShortcutsProvider {
    public static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: SyncAppleHealthEnergyIntent(),
            phrases: [
                "Sync Apple Health energy in \(.applicationName)",
                "Update daily burn in \(.applicationName)"
            ],
            shortTitle: "Sync Apple Health Energy",
            systemImageName: "flame.fill"
        )
    }
}

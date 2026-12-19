import SwiftUI

/// Guides the user through all 3 on-device Energy & Apple Health Sync tiers:
///  - Tier 1 (Automatic, $0): iPhone CoreMotion Pedometer (7-day steps & distance).
///  - Tier 2 (Full Apple Health Resting + Active + Steps + Weight, $0): 3-action Apple Shortcuts Automation.
///  - Tier 3 (Optional Paid Apple Developer Account): Direct HealthKit compile flag.
struct AppleHealthSyncGuideView: View {
    @EnvironmentObject private var container: AppContainer

    @State private var isSyncingPedometer = false
    @State private var statusMessage: String?

    // Manual Apple Health entry / test sync inputs
    @State private var manualRestingKcal: Double = 1750
    @State private var manualActiveKcal: Double = 420
    @State private var manualSteps: Int = 7500

    var body: some View {
        List {
            // Tier 1: CoreMotion Pedometer
            Section {
                LabeledContent("Status", value: container.energyEngine.isPedometerAvailable ? "Available on this iPhone" : "Not available (Simulator)")
                Button {
                    Task { await syncPedometerNow() }
                } label: {
                    HStack {
                        Label("Sync Last 7 Days from Motion Coprocessor", systemImage: "figure.walk")
                        Spacer()
                        if isSyncingPedometer { ProgressView() }
                    }
                }
                .disabled(isSyncingPedometer || !container.energyEngine.isPedometerAvailable)
            } header: {
                Text("Tier 1: Automatic iPhone Steps (Free Apple ID)")
            } footer: {
                Text("Reads up to 7 rolling days of walking steps & distance directly from your iPhone's M-series motion chip and combines them with your Mifflin-St Jeor resting BMR. Never overwrites richer Apple Health data for the same day.")
            }

            // Tier 2: Apple Shortcuts Bridge (Full Apple Health for $0!)
            Section {
                stepRow(
                    number: "1",
                    title: "Open Apple Shortcuts -> Automation -> New Automation",
                    detail: "Choose Time of Day (e.g., 9:30 PM daily, Run Immediately) or When Calorie Counter Is Opened."
                )
                stepRow(
                    number: "2",
                    title: "Add \"Find Health Samples\" Actions",
                    detail: "Query Today's Sum for Resting Energy (kcal), Active Energy (kcal), Steps, and optionally Latest Weight (kg)."
                )
                stepRow(
                    number: "3",
                    title: "Add \"Sync Apple Health Energy\" (Calorie Counter)",
                    detail: "Pass the Resting Energy, Active Energy, Steps, and Weight variables into the app's built-in AppIntent action — runs silently with $0 paid developer fees!"
                )
            } header: {
                Text("Tier 2: Full Apple Health via Shortcuts (Recommended, $0)")
            }

            // Quick Manual / Test Entry
            Section {
                Stepper("Resting Energy: \(Int(manualRestingKcal)) kcal", value: $manualRestingKcal, in: 1000...3500, step: 25)
                Stepper("Active Energy: \(Int(manualActiveKcal)) kcal", value: $manualActiveKcal, in: 0...2500, step: 25)
                Stepper("Steps: \(manualSteps.formatted())", value: $manualSteps, in: 0...40000, step: 500)

                Button {
                    saveManualEnergy()
                } label: {
                    Label("Save Today's Apple Health Totals", systemImage: "checkmark.circle.fill")
                }
            } header: {
                Text("Manual Energy Override (Today)")
            }

            // Tier 3: Paid Developer HealthKit Status
            Section {
                LabeledContent("Direct HealthKit Build", value: container.healthKitService.isCompiledWithHealthKit ? "Enabled" : "Not Enabled (Free Apple ID mode)")
                if container.healthKitService.isCompiledWithHealthKit {
                    Button {
                        Task { await syncHealthKitNow() }
                    } label: {
                        Label("Sync Today from Direct HealthKit", systemImage: "heart.fill")
                    }
                }
            } header: {
                Text("Tier 3: Direct HealthKit (Optional Paid Developer Account)")
            } footer: {
                Text("If you ever enroll in the Apple Developer Program ($99/yr), add the HealthKit capability and -DHEALTHKIT_ENABLED flag to unlock direct HealthKit background sync.")
            }

            if let statusMessage {
                Section {
                    Text(statusMessage)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .navigationTitle("Steps & Apple Health Sync")
        .onAppear {
            manualRestingKcal = (container.userProfile.estimatedRestingKcal() / 25.0).rounded() * 25.0
            manualActiveKcal = container.userProfile.defaultActiveKcal
        }
    }

    private func stepRow(number: String, title: String, detail: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Text(number)
                .font(.caption.bold())
                .frame(width: 22, height: 22)
                .background(Color.accentColor.opacity(0.16))
                .foregroundStyle(Color.accentColor)
                .clipShape(Circle())
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 2)
    }

    private func syncPedometerNow() async {
        isSyncingPedometer = true
        defer { isSyncingPedometer = false }
        let count = await container.energyEngine.syncRecentPedometerDays(profile: container.userProfile)
        container.notifyMealsChanged()
        statusMessage = count > 0
            ? "Synced \(count) day\(count == 1 ? "" : "s") of steps from iPhone Motion Coprocessor."
            : "No newer pedometer days needed updating (higher-priority Apple Health entries are preserved)."
    }

    private func saveManualEnergy() {
        do {
            let saved = try container.energyEngine.ingestExternalEnergy(
                date: Date(),
                restingKcal: manualRestingKcal,
                activeKcal: manualActiveKcal,
                steps: manualSteps,
                weightKg: nil,
                source: .shortcuts
            )
            container.notifyMealsChanged()
            statusMessage = "Saved \(Int(saved.totalBurnKcal.rounded())) kcal total burn for \(saved.dateKey)."
        } catch {
            statusMessage = error.localizedDescription
        }
    }

    private func syncHealthKitNow() async {
        do {
            let ok = try await container.healthKitService.syncToday(using: container.energyEngine)
            container.notifyMealsChanged()
            statusMessage = ok ? "Synced today's burn from Apple HealthKit." : "HealthKit unavailable."
        } catch {
            statusMessage = error.localizedDescription
        }
    }
}

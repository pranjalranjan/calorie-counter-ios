import SwiftUI

struct TodayView: View {
    @EnvironmentObject private var container: AppContainer
    let onGoToProfile: () -> Void

    var body: some View {
        NavigationStack {
            List {
                if !container.hasGeminiKey {
                    Section {
                        Button(action: onGoToProfile) {
                            HStack(spacing: 12) {
                                Image(systemName: "key.fill")
                                    .foregroundStyle(.orange)
                                    .font(.title3)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("Connect Your Gemini API Key")
                                        .font(.headline)
                                        .foregroundStyle(.primary)
                                    Text("Stored only in your iPhone's Keychain (never in Git).")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                Image(systemName: "chevron.right")
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }

                Section("Daily Energy Target (Estimated Baseline)") {
                    let resting = container.userProfile.estimatedRestingKcal()
                    let active = container.userProfile.defaultActiveKcal
                    let burn = resting + active
                    let target = container.userProfile.dailyCalorieTarget()

                    HStack {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Intake Budget")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Text("\(Int(target.rounded())) kcal")
                                .font(.title2.bold())
                        }
                        Spacer()
                        VStack(alignment: .trailing, spacing: 4) {
                            Text("Est. Daily Burn")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Text("\(Int(burn.rounded())) kcal")
                                .font(.headline)
                                .foregroundStyle(.green)
                        }
                    }

                    HStack {
                        Text("Resting (BMR): \(Int(resting.rounded())) kcal")
                        Spacer()
                        Text("Active: \(Int(active.rounded())) kcal")
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)

                    HStack {
                        Label(
                            "Target Deficit: -\(Int(container.userProfile.targetDailyDeficitKcal.rounded())) kcal/day",
                            systemImage: "arrow.down.right.circle.fill"
                        )
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                        Spacer()
                        Text("Protein: \(Int(container.userProfile.dailyProteinTargetG.rounded())) g")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.secondary)
                    }
                }

                Section("Active Guardrails & Context") {
                    LabeledContent("Diet Mode", value: container.userProfile.dietType.displayName)
                    LabeledContent("Default Region", value: container.userProfile.defaultCountry)
                    LabeledContent("AI Model", value: container.userProfile.geminiModel.displayName)
                    LabeledContent("Reasoning Effort", value: container.userProfile.thinkingLevel.displayName)
                }

                Section("Phase 1 Foundation Ready") {
                    Text("Use the Log tab to test offline search across the 2,020 bundled Indian INDB & Swiss FSVO foods plus live Open Food Facts and Gemini Web Grounding. Photo + AI meal logging arrives in PR #3 & #4.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            .navigationTitle("Today")
        }
    }
}

import SwiftUI
import UIKit

struct TodayView: View {
    @EnvironmentObject private var container: AppContainer
    let onGoToProfile: () -> Void

    @State private var todayMeals: [MealLog] = []

    private var todayDateKey: String {
        DateKeyFormatter.dateKey(from: Date())
    }

    private var totalEatenMacros: MacroNutrients {
        todayMeals.reduce(.zero) { $0 + $1.totalMacros }
    }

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

                Section("Today's Energy Balance") {
                    let resting = container.userProfile.estimatedRestingKcal()
                    let active = container.userProfile.defaultActiveKcal
                    let burn = resting + active
                    let target = container.userProfile.dailyCalorieTarget()
                    let eaten = totalEatenMacros.kcal
                    let remaining = target - eaten

                    HStack {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Eaten Today")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Text("\(Int(eaten.rounded())) kcal")
                                .font(.title2.bold())
                        }
                        Spacer()
                        VStack(alignment: .trailing, spacing: 4) {
                            Text(remaining >= 0 ? "Remaining" : "Over Budget")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Text("\(Int(abs(remaining).rounded())) kcal")
                                .font(.title3.bold())
                                .foregroundStyle(remaining >= 0 ? .green : .orange)
                        }
                    }

                    ProgressView(value: min(1.0, max(0.0, eaten / max(1, target))))
                        .tint(eaten <= target ? .accentColor : .orange)

                    HStack {
                        Text("Budget: \(Int(target.rounded())) kcal")
                        Spacer()
                        Text("Est. Burn: \(Int(burn.rounded())) kcal")
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)

                    HStack {
                        Text("P \(Int(totalEatenMacros.proteinG.rounded()))/\(Int(container.userProfile.dailyProteinTargetG.rounded()))g")
                        Spacer()
                        Text("C \(Int(totalEatenMacros.carbsG.rounded()))g")
                        Spacer()
                        Text("F \(Int(totalEatenMacros.fatG.rounded()))g")
                        Spacer()
                        Text("Fiber \(Int(totalEatenMacros.fiberG.rounded()))g")
                    }
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                }

                Section("Today's Meals (\(todayMeals.count))") {
                    if todayMeals.isEmpty {
                        Text("No meals logged today yet. Open the Log tab to snap a photo or describe a meal.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(todayMeals) { meal in
                            HStack(spacing: 12) {
                                if let imagePath = meal.imagePath,
                                   let data = container.photoStore?.loadThumbnailData(filename: imagePath),
                                   let uiImage = UIImage(data: data) {
                                    Image(uiImage: uiImage)
                                        .resizable()
                                        .scaledToFill()
                                        .frame(width: 48, height: 48)
                                        .clipShape(RoundedRectangle(cornerRadius: 8))
                                } else {
                                    Image(systemName: meal.mealContext.systemImage)
                                        .font(.title3)
                                        .foregroundStyle(Color.accentColor)
                                        .frame(width: 48, height: 48)
                                        .background(Color.accentColor.opacity(0.12))
                                        .clipShape(RoundedRectangle(cornerRadius: 8))
                                }

                                VStack(alignment: .leading, spacing: 3) {
                                    Text(mealTitle(for: meal))
                                        .font(.subheadline.weight(.semibold))
                                        .lineLimit(1)
                                    Text("\(meal.mealContext.displayName) • \(meal.loggedAt.formatted(date: .omitted, time: .shortened))")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                    Text("P \(Int(meal.totalMacros.proteinG.rounded()))g • C \(Int(meal.totalMacros.carbsG.rounded()))g • F \(Int(meal.totalMacros.fatG.rounded()))g")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }

                                Spacer()

                                Text("\(Int(meal.totalMacros.kcal.rounded())) kcal")
                                    .font(.subheadline.bold())
                            }
                            .padding(.vertical, 2)
                        }
                        .onDelete(perform: deleteMeals)
                    }
                }

                Section("Active Guardrails & Context") {
                    LabeledContent("Diet Mode", value: container.userProfile.dietType.displayName)
                    LabeledContent("Default Region", value: container.userProfile.defaultCountry)
                    LabeledContent("AI Model", value: container.userProfile.geminiModel.displayName)
                    LabeledContent("Reasoning Effort", value: container.userProfile.thinkingLevel.displayName)
                }
            }
            .navigationTitle("Today")
            .onAppear { reloadMeals() }
            .onChange(of: container.mealDataVersion) { _, _ in
                reloadMeals()
            }
        }
    }

    private func reloadMeals() {
        todayMeals = (try? container.database.fetchMeals(forDateKey: todayDateKey)) ?? []
    }

    private func deleteMeals(at offsets: IndexSet) {
        for index in offsets {
            let meal = todayMeals[index]
            if let imagePath = meal.imagePath {
                container.photoStore?.deleteThumbnail(filename: imagePath)
            }
            try? container.database.deleteMeal(id: meal.id)
        }
        container.notifyMealsChanged()
        reloadMeals()
    }

    private func mealTitle(for meal: MealLog) -> String {
        if !meal.items.isEmpty {
            return meal.items.map(\.name).joined(separator: ", ")
        }
        return meal.inputText ?? "Logged Meal"
    }
}

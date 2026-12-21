import SwiftUI
import UIKit

struct TodayView: View {
    @EnvironmentObject private var container: AppContainer
    let onGoToProfile: () -> Void

    @State private var todayMeals: [MealLog] = []
    @State private var todayEnergy: DailyEnergyLog?
    @State private var recentWeights: [WeightLog] = []
    @State private var activeFast: FastingSession?
    @State private var recentFasts: [FastingSession] = []
    @State private var isSyncingSteps = false
    @State private var showWeightSheet = false
    @State private var showFastingSheet = false
    @State private var showMicronutrients = false
    @State private var selectedMeal: MealLog?

    private var todayDateKey: String {
        DateKeyFormatter.dateKey(from: Date())
    }

    private var totalEatenMacros: MacroNutrients {
        todayMeals.reduce(.zero) { $0 + $1.totalMacros }
    }

    private var totalEatenMicros: MicroNutrients {
        todayMeals.reduce(.empty) { $0.adding($1.totalMicros) }
    }

    private var todayMicronutrientCoverage: MicronutrientCoverage {
        let totalItems = todayMeals.reduce(0) { $0 + $1.items.count }
        let itemsWithMicros = todayMeals.reduce(0) { acc, meal in
            acc + meal.items.filter(\.hasMicronutrientData).count
        }
        return MicronutrientCoverage(itemsWithMicronutrients: itemsWithMicros, totalItems: totalItems)
    }

    var body: some View {
        NavigationStack {
            List {
                if !container.hasGeminiKey {
                    missingKeyBanner
                }

                energyOffsetCardSection
                fastingCardSection
                macrosAndMicrosSection
                weightCardSection
                todayMealsSection
            }
            .navigationTitle("Today")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        Task { await syncPedometerSteps() }
                    } label: {
                        if isSyncingSteps {
                            ProgressView()
                        } else {
                            Label("Sync Steps", systemImage: "figure.walk")
                        }
                    }
                    .disabled(isSyncingSteps)
                }
            }
            .onAppear {
                reloadToday()
                Task {
                    await syncPedometerSteps()
                    await container.fastingService.syncNotifications(
                        activeSession: activeFast,
                        settings: container.userProfile.fastingSettings
                    )
                }
            }
            .onChange(of: container.mealDataVersion) { _, _ in
                reloadToday()
            }
            .sheet(isPresented: $showWeightSheet) {
                QuickWeightEntrySheet(
                    initialWeightKg: recentWeights.first?.weightKg ?? container.userProfile.currentWeightKg
                ) { date, kg in
                    saveWeight(date: date, weightKg: kg)
                }
            }
            .sheet(isPresented: $showFastingSheet) {
                FastingDetailSheet {
                    reloadToday()
                    container.notifyMealsChanged()
                }
            }
            .sheet(item: $selectedMeal) { meal in
                MealDetailSheet(meal: meal)
            }
        }
    }

    // MARK: - Sections

    private var missingKeyBanner: some View {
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

    private var energyOffsetCardSection: some View {
        let latestWeight = recentWeights.first?.weightKg ?? container.userProfile.currentWeightKg
        let energy = todayEnergy ?? container.energyEngine.resolveDailyEnergy(
            forDateKey: todayDateKey,
            profile: container.userProfile,
            weightKgOverride: latestWeight
        )
        let burn = energy.totalBurnKcal
        let eaten = totalEatenMacros.kcal
        let budget = max(1200, burn - container.userProfile.targetDailyDeficitKcal)
        let remainingBudget = budget - eaten
        let netDeficit = burn - eaten
        let ringProgress = min(1.0, max(0.0, eaten / max(1, budget)))

        return Section {
            HStack(spacing: 18) {
                ZStack {
                    Circle()
                        .stroke(Color.secondary.opacity(0.18), lineWidth: 12)
                    Circle()
                        .trim(from: 0, to: ringProgress)
                        .stroke(
                            eaten <= budget ? Color.accentColor : Color.orange,
                            style: StrokeStyle(lineWidth: 12, lineCap: .round)
                        )
                        .rotationEffect(.degrees(-90))
                        .animation(.easeOut(duration: 0.35), value: ringProgress)

                    VStack(spacing: 1) {
                        Text("\(Int(eaten.rounded()))")
                            .font(.title3.bold())
                        Text("eaten")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(width: 96, height: 96)

                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text(remainingBudget >= 0 ? "Remaining Budget" : "Over Budget")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text("\(Int(abs(remainingBudget).rounded())) kcal")
                            .font(.subheadline.bold())
                            .foregroundStyle(remainingBudget >= 0 ? Color.primary : Color.orange)
                    }

                    HStack {
                        Text("Daily Burn")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text("\(Int(burn.rounded())) kcal")
                            .font(.subheadline.weight(.semibold))
                    }

                    HStack {
                        Text("Net vs. Burn")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text(netDeficit >= 0 ? "-\(Int(netDeficit.rounded())) kcal deficit" : "+\(Int(abs(netDeficit).rounded())) kcal surplus")
                            .font(.caption.bold())
                            .foregroundStyle(netDeficit >= 0 ? Color.green : Color.orange)
                    }
                }
            }
            .padding(.vertical, 6)

            // Resting + Active + Steps + Energy Source footer row
            HStack(spacing: 10) {
                Label("Resting \(Int(energy.restingKcal.rounded()))", systemImage: "bed.double.fill")
                Spacer()
                Label("Active \(Int(energy.activeKcal.rounded()))", systemImage: "flame.fill")
                if energy.steps > 0 {
                    Spacer()
                    Label("\(energy.steps.formatted())", systemImage: "figure.walk")
                }
            }
            .font(.caption2)
            .foregroundStyle(.secondary)

            HStack {
                Text("Source: \(energy.source.displayName)")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Spacer()
                Text("Budget: \(Int(budget.rounded())) kcal")
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(.secondary)
            }
        } header: {
            Text("Intake vs. Energy Burn")
        }
    }

    private var fastingCardSection: some View {
        Section {
            FastingDashboardCard(
                activeSession: activeFast,
                recentSessions: recentFasts,
                onOpenDetail: { showFastingSheet = true },
                onRefresh: {
                    reloadToday()
                    container.notifyMealsChanged()
                }
            )
        } header: {
            Text("Intermittent Fasting")
        }
    }

    private var macrosAndMicrosSection: some View {
        let proteinTarget = max(1, container.userProfile.dailyProteinTargetG)
        let todayMicroRows = ReportsAnalyticsEngine.computeMicronutrientStatuses(
            forMicrosList: todayMeals.isEmpty ? [] : [totalEatenMicros],
            sex: container.userProfile.sexForBMR
        )

        return Section("Macros & Micronutrients") {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("Protein")
                        .font(.subheadline.weight(.semibold))
                    Spacer()
                    Text("\(Int(totalEatenMacros.proteinG.rounded())) / \(Int(proteinTarget.rounded())) g")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.blue)
                }
                ProgressView(value: min(1.0, totalEatenMacros.proteinG / proteinTarget))
                    .tint(.blue)
            }

            HStack(spacing: 12) {
                macroMiniCard("Carbs", grams: totalEatenMacros.carbsG, color: .orange)
                macroMiniCard("Fat", grams: totalEatenMacros.fatG, color: .pink)
                macroMiniCard("Fiber", grams: totalEatenMacros.fiberG, color: .green)
                macroMiniCard("Sugar", grams: totalEatenMacros.sugarG, color: .purple)
            }
            .padding(.vertical, 2)

            DisclosureGroup(isExpanded: $showMicronutrients) {
                if todayMeals.isEmpty || totalEatenMicros.presentFieldCount == 0 {
                    Text("Log meals from INDB, Swiss FSVO, or USDA to populate your 11-micronutrient scorecard.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(todayMicroRows) { row in
                        HStack {
                            Text(row.name)
                                .font(.caption)
                            Spacer()
                            if let val = row.dailyAverage {
                                let pct = Int((row.percentOfTarget ?? 0).rounded())
                                Text(String(format: "%.1f / %.0f %@ (%d%%)", val, row.target, row.unit, pct))
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(row.isAlert ? Color.orange : Color.secondary)
                            } else {
                                Text("—")
                                    .font(.caption)
                                    .foregroundStyle(.tertiary)
                            }
                        }
                    }
                }
            } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Text("11-Micronutrient Scorecard")
                        .font(.subheadline.weight(.medium))
                    Text(todayMicronutrientCoverage.summaryLabel)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private var weightCardSection: some View {
        let latest = recentWeights.first
        let previous = recentWeights.dropFirst().first
        let deltaEMA: Double? = {
            guard let latest, let previous else { return nil }
            return latest.ema7dKg - previous.ema7dKg
        }()

        return Section("Weight & 7-Day EMA") {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    if let latest {
                        Text(String(format: "%.1f kg", latest.weightKg))
                            .font(.title3.bold())
                        Text(String(format: "7-day EMA: %.1f kg (%@)", latest.ema7dKg, latest.dateKey))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        Text(String(format: "%.1f kg (Profile)", container.userProfile.currentWeightKg))
                            .font(.title3.bold())
                        Text("Log daily weigh-ins to smooth fluctuations with 7-day EMA.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                Spacer()

                VStack(alignment: .trailing, spacing: 6) {
                    if let deltaEMA {
                        Text(String(format: "%+.2f kg EMA", deltaEMA))
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(deltaEMA <= 0 ? .green : .orange)
                    }
                    Button {
                        showWeightSheet = true
                    } label: {
                        Label("Log Weight", systemImage: "scalemass.fill")
                            .font(.caption.weight(.semibold))
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                }
            }
            .padding(.vertical, 2)
        }
    }

    private var todayMealsSection: some View {
        Section("Today's Meals (\(todayMeals.count))") {
            if todayMeals.isEmpty {
                Text("No meals logged today yet. Open the Log tab to snap a photo or describe a meal.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(todayMeals) { meal in
                    Button {
                        selectedMeal = meal
                    } label: {
                        HStack(spacing: 12) {
                            if let imagePath = meal.imagePath,
                               let data = container.photoStore?.loadThumbnailData(filename: imagePath),
                               let uiImage = UIImage(data: data) {
                                Image(uiImage: uiImage)
                                    .resizable()
                                    .scaledToFill()
                                    .frame(width: 48, height: 48)
                                    .clipped()
                                    .clipShape(RoundedRectangle(cornerRadius: 8))
                                    .contentShape(RoundedRectangle(cornerRadius: 8))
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
                                    .foregroundStyle(.primary)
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
                                .foregroundStyle(.primary)
                        }
                        .padding(.vertical, 2)
                    }
                    .buttonStyle(.plain)
                }
                .onDelete(perform: deleteMeals)
            }
        }
    }

    // MARK: - Helpers

    private func macroMiniCard(_ label: String, grams: Double, color: Color) -> some View {
        VStack(spacing: 2) {
            Text("\(Int(grams.rounded()))g")
                .font(.caption.bold())
                .foregroundStyle(color)
            Text(label)
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 6)
        .background(color.opacity(0.10))
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }

    private func reloadToday() {
        todayMeals = (try? container.database.fetchMeals(forDateKey: todayDateKey)) ?? []
        recentWeights = (try? container.database.fetchWeightLogs(limit: 14)) ?? []
        activeFast = container.fastingService.activeSession()
        recentFasts = container.fastingService.recentSessions(limit: 30)
        let latestWeight = recentWeights.first?.weightKg ?? container.userProfile.currentWeightKg
        todayEnergy = container.energyEngine.resolveDailyEnergy(
            forDateKey: todayDateKey,
            profile: container.userProfile,
            weightKgOverride: latestWeight
        )
    }

    private func syncPedometerSteps() async {
        isSyncingSteps = true
        defer { isSyncingSteps = false }
        let synced = await container.energyEngine.syncRecentPedometerDays(profile: container.userProfile)
        if synced > 0 {
            container.notifyMealsChanged()
        }
        reloadToday()
    }

    private func saveWeight(date: Date, weightKg: Double) {
        let dk = DateKeyFormatter.dateKey(from: date)
        try? container.database.upsertWeightLog(dateKey: dk, weightKg: weightKg, source: .manual)
        if dk == todayDateKey {
            var updated = container.userProfile
            updated.currentWeightKg = weightKg
            container.saveProfile(updated)
        }
        container.notifyMealsChanged()
        reloadToday()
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
        reloadToday()
    }

    private func mealTitle(for meal: MealLog) -> String {
        if !meal.items.isEmpty {
            return meal.items.map(\.name).joined(separator: ", ")
        }
        return meal.inputText ?? "Logged Meal"
    }
}

private struct QuickWeightEntrySheet: View {
    @State private var weightText: String
    @State private var date: Date = Date()
    @FocusState private var isFieldFocused: Bool

    private let fallbackWeightKg: Double
    let onSave: (Date, Double) -> Void
    @Environment(\.dismiss) private var dismiss

    init(initialWeightKg: Double, onSave: @escaping (Date, Double) -> Void) {
        let rounded = (initialWeightKg * 10).rounded() / 10.0
        self.fallbackWeightKg = rounded
        _weightText = State(initialValue: String(format: "%.1f", rounded))
        self.onSave = onSave
    }

    private var parsedWeightKg: Double? {
        let normalized = weightText
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: ",", with: ".")
        guard let value = Double(normalized), value >= 25, value <= 250 else {
            return nil
        }
        return (value * 10).rounded() / 10.0
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    VStack(spacing: 14) {
                        HStack(alignment: .center, spacing: 8) {
                            Spacer()
                            TextField(String(format: "%.1f", fallbackWeightKg), text: $weightText)
                                .keyboardType(.decimalPad)
                                .multilineTextAlignment(.center)
                                .font(.system(size: 40, weight: .bold, design: .rounded))
                                .monospacedDigit()
                                .frame(minWidth: 118, maxWidth: 165)
                                .padding(.vertical, 6)
                                .background(Color(.tertiarySystemFill))
                                .clipShape(RoundedRectangle(cornerRadius: 12))
                                .focused($isFieldFocused)

                            Text("kg")
                                .font(.title2.weight(.semibold))
                                .foregroundStyle(Color.secondary)

                            if !weightText.isEmpty {
                                Button {
                                    weightText = ""
                                    isFieldFocused = true
                                } label: {
                                    Image(systemName: "xmark.circle.fill")
                                        .font(.title3)
                                        .foregroundStyle(Color.secondary.opacity(0.75))
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("Clear weight")
                            }
                            Spacer()
                        }

                        // Quick 1-tap nudge pills for fast daily adjustments
                        HStack(spacing: 6) {
                            ForEach([-1.0, -0.5, -0.1, 0.1, 0.5, 1.0], id: \.self) { delta in
                                Button {
                                    adjustWeight(by: delta)
                                } label: {
                                    Text(delta > 0 ? String(format: "+%.1f", delta) : String(format: "%.1f", delta))
                                        .font(.caption2.monospacedDigit().weight(.semibold))
                                        .foregroundStyle(Color.primary)
                                        .frame(maxWidth: .infinity)
                                        .padding(.vertical, 7)
                                        .background(Color(.tertiarySystemFill))
                                        .overlay(
                                            Capsule()
                                                .stroke(Color.secondary.opacity(0.25), lineWidth: 0.8)
                                        )
                                        .clipShape(Capsule())
                                }
                                .buttonStyle(.plain)
                            }
                        }

                        if parsedWeightKg == nil && !weightText.isEmpty {
                            Text("Enter a valid weight between 25 and 250 kg.")
                                .font(.caption)
                                .foregroundStyle(Color.orange)
                        }
                    }
                    .padding(.vertical, 6)

                    DatePicker("Date", selection: $date, displayedComponents: .date)
                } header: {
                    Text("Log Body Weight")
                } footer: {
                    Text("Type directly with the keypad or tap a quick-adjust pill. Automatically recalculates your 7-day EMA trend and resting metabolic estimate.")
                }
            }
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle("Log Weight")
            .navigationBarTitleDisplayMode(.inline)
            .onAppear {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                    isFieldFocused = true
                }
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        if let validWeight = parsedWeightKg {
                            onSave(date, validWeight)
                            dismiss()
                        }
                    }
                    .fontWeight(.semibold)
                    .disabled(parsedWeightKg == nil)
                }
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("Done") { isFieldFocused = false }
                }
            }
        }
    }

    private func adjustWeight(by delta: Double) {
        let base = parsedWeightKg ?? fallbackWeightKg
        let updated = min(250.0, max(25.0, ((base + delta) * 10).rounded() / 10.0))
        weightText = String(format: "%.1f", updated)
    }
}

private struct MealDetailSheet: View {
    let meal: MealLog
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section("Meal Summary") {
                    LabeledContent("Calories", value: "\(Int(meal.totalMacros.kcal.rounded())) kcal")
                    LabeledContent("Context", value: meal.mealContext.displayName)
                    if let venue = meal.venueName, !venue.isEmpty {
                        LabeledContent("Place / Venue", value: "\(venue) (\(meal.locationCountry))")
                    }
                    LabeledContent("Logged At", value: meal.loggedAt.formatted(date: .abbreviated, time: .shortened))
                    if let text = meal.inputText, !text.isEmpty {
                        LabeledContent("Input Note", value: text)
                    }
                }

                Section("Components (\(meal.items.count))") {
                    ForEach(meal.items) { item in
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text(item.name)
                                    .font(.subheadline.weight(.semibold))
                                Spacer()
                                Text("\(Int(item.computedNutrition.macros.kcal.rounded())) kcal")
                                    .font(.subheadline.bold())
                            }
                            Text("\(Int(item.gramsEquivalent.rounded())) g (\(item.unit)) • \(item.sourceType.badgeLabel)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Text("P \(Int(item.computedNutrition.macros.proteinG.rounded()))g • C \(Int(item.computedNutrition.macros.carbsG.rounded()))g • F \(Int(item.computedNutrition.macros.fatG.rounded()))g • Fiber \(Int(item.computedNutrition.macros.fiberG.rounded()))g")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                            if let note = item.assumptionNote, !note.isEmpty {
                                Text(note)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .padding(.vertical, 2)
                    }
                }
            }
            .navigationTitle("Meal Details")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}

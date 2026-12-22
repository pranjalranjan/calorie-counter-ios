import SwiftUI
import UIKit

struct TodayView: View {
    @EnvironmentObject private var container: AppContainer
    let onGoToProfile: () -> Void
    var onGoToCoach: () -> Void = {}

    @State private var todayMeals: [MealLog] = []
    @State private var todayEnergy: DailyEnergyLog?
    @State private var recentWeights: [WeightLog] = []
    @State private var activeFast: FastingSession?
    @State private var recentFasts: [FastingSession] = []
    @State private var isSyncingSteps = false
    @State private var showWeightSheet = false
    @State private var showFastingSheet = false
    @State private var showMacroBreakdown = false
    @State private var selectedMacroForBreakdown: MacroKind?
    @State private var showMicronutrients = false
    @State private var selectedMeal: MealLog?
    @State private var editingMeal: MealLog?
    @State private var actionToast: String?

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

                if let toast = actionToast {
                    Section {
                        HStack(spacing: 8) {
                            Image(systemName: "checkmark.circle.fill")
                                .foregroundStyle(Color.green)
                            Text(toast)
                                .font(.caption.weight(.medium))
                                .foregroundStyle(Color.primary)
                            Spacer()
                            Button {
                                actionToast = nil
                            } label: {
                                Image(systemName: "xmark")
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(Color.secondary)
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(.vertical, 2)
                    }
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
                MealDetailSheet(meal: meal) { message in
                    actionToast = message
                    reloadToday()
                }
            }
            .sheet(item: $editingMeal) { meal in
                MealReviewSheet(
                    initialDraft: MealDraft.from(savedMeal: meal),
                    inputText: meal.inputText,
                    rawImageData: nil,
                    editingMeal: meal
                ) { outcome in
                    actionToast = outcome.toastSummary
                    reloadToday()
                }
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

            // Resting + Active + Steps color-coded energy breakdown row
            HStack(spacing: 10) {
                HStack(spacing: 5) {
                    Image(systemName: "bed.double.fill")
                        .foregroundStyle(Color.indigo)
                    Text("Resting \(Int(energy.restingKcal.rounded()))")
                        .foregroundStyle(Color.primary.opacity(0.85))
                }
                Spacer()
                HStack(spacing: 5) {
                    Image(systemName: "flame.fill")
                        .foregroundStyle(Color.orange)
                    Text("Active \(Int(energy.activeKcal.rounded()))")
                        .foregroundStyle(Color.primary.opacity(0.85))
                }
                if energy.steps > 0 {
                    Spacer()
                    HStack(spacing: 5) {
                        Image(systemName: "figure.walk")
                            .foregroundStyle(Color.green)
                        Text("\(energy.steps.formatted())")
                            .foregroundStyle(Color.primary.opacity(0.85))
                    }
                }
            }
            .font(.caption2.weight(.medium))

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
        let latestWeight = recentWeights.first?.weightKg ?? container.userProfile.currentWeightKg
        let energy = todayEnergy ?? container.energyEngine.resolveDailyEnergy(
            forDateKey: todayDateKey,
            profile: container.userProfile,
            weightKgOverride: latestWeight
        )
        let budget = max(1200, energy.totalBurnKcal - container.userProfile.targetDailyDeficitKcal)
        let proteinTarget = max(1, container.userProfile.dailyProteinTargetG)
        let macroReport = NutritionHealthAdvisor.evaluateMacros(
            macros: totalEatenMacros,
            calorieBudgetKcal: budget,
            profile: container.userProfile,
            meals: todayMeals
        )
        let proteinItem = macroReport.item(for: .protein)
        let proteinBarColor: Color = {
            switch proteinItem?.status {
            case .optimal: return .green
            case .low, .watch: return .orange
            default: return .blue
            }
        }()

        let todayMicroRows = ReportsAnalyticsEngine.computeMicronutrientStatuses(
            forMicrosList: todayMeals.isEmpty ? [] : [totalEatenMicros],
            sex: container.userProfile.sexForBMR
        )
        let todayMicroAdvisories = NutritionHealthAdvisor.evaluateMicronutrients(
            rows: todayMicroRows,
            dietType: container.userProfile.dietType,
            countryCode: container.userProfile.defaultCountry
        )
        let overMicroCount = todayMicroAdvisories.filter { $0.issue == .overbudget }.count
        let lowMicroCount = todayMicroAdvisories.filter { $0.issue == .underbudget }.count

        let activeBreakdownMacro = selectedMacroForBreakdown
            ?? NutritionHealthAdvisor.defaultSelectedMacroKind(from: macroReport)
        let activeContributors = NutritionHealthAdvisor.macroContributors(
            for: activeBreakdownMacro,
            meals: todayMeals
        )

        return Section("Macros & Micronutrients") {
            Button {
                toggleMacroBreakdown(for: .protein, defaultMacro: activeBreakdownMacro)
            } label: {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("Protein")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(Color.primary)
                        if let badge = proteinItem?.status.shortBadge {
                            Text(badge)
                                .font(.caption2.weight(.bold))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(proteinBarColor.opacity(0.16))
                                .foregroundStyle(proteinBarColor)
                                .clipShape(Capsule())
                        }
                        Spacer()
                        Text("\(Int(totalEatenMacros.proteinG.rounded())) / \(Int(proteinTarget.rounded())) g")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(proteinBarColor)
                    }
                    ProgressView(value: min(1.0, totalEatenMacros.proteinG / proteinTarget))
                        .tint(proteinBarColor)
                }
            }
            .buttonStyle(.plain)

            HStack(spacing: 8) {
                macroCardButton(
                    "Carbs",
                    kind: .carbs,
                    grams: totalEatenMacros.carbsG,
                    color: .orange,
                    assessment: macroReport.item(for: .carbs),
                    activeMacro: activeBreakdownMacro
                )
                macroCardButton(
                    "Fat",
                    kind: .fat,
                    grams: totalEatenMacros.fatG,
                    color: .pink,
                    assessment: macroReport.item(for: .fat),
                    activeMacro: activeBreakdownMacro
                )
                macroCardButton(
                    "Fiber",
                    kind: .fiber,
                    grams: totalEatenMacros.fiberG,
                    color: .green,
                    assessment: macroReport.item(for: .fiber),
                    activeMacro: activeBreakdownMacro
                )
                macroCardButton(
                    "Sugar",
                    kind: .sugar,
                    grams: totalEatenMacros.sugarG,
                    color: .purple,
                    assessment: macroReport.item(for: .sugar),
                    activeMacro: activeBreakdownMacro
                )
            }
            .padding(.vertical, 2)

            DisclosureGroup(isExpanded: $showMacroBreakdown) {
                macroSourcesDropdownContent(
                    activeMacro: activeBreakdownMacro,
                    contributors: activeContributors,
                    macroReport: macroReport
                )
            } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Where Your Macros Came From")
                        .font(.subheadline.weight(.medium))
                    if let top = activeContributors.first {
                        Text("Top \(activeBreakdownMacro.displayName) source: \(top.mealTitle) (\(formatMacroGrams(top.grams)) • \(Int(top.sharePercent.rounded()))%)")
                            .font(.caption2)
                            .foregroundStyle(Color.secondary)
                            .lineLimit(1)
                    } else {
                        Text("Tap any macro above or expand to see meal-by-meal sources")
                            .font(.caption2)
                            .foregroundStyle(Color.secondary)
                    }
                }
            }

            if !macroReport.warnings.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 6) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.caption)
                            .foregroundStyle(Color.orange)
                        Text("Weight-Loss Watchlist")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Color.orange)
                        Spacer()
                    }

                    ForEach(macroReport.warnings) { warning in
                        let iconName: String = {
                            switch warning.status {
                            case .high: return "arrow.up.circle.fill"
                            case .watch: return "eye.circle.fill"
                            default: return "arrow.down.circle.fill"
                            }
                        }()
                        let iconColor: Color = warning.status == .high ? .red : .orange
                        HStack(alignment: .top, spacing: 6) {
                            Image(systemName: iconName)
                                .font(.caption2)
                                .foregroundStyle(iconColor)
                                .padding(.top, 2)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(warning.headline)
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(Color.primary)
                                Text(warning.guidance)
                                    .font(.caption2)
                                    .foregroundStyle(Color.secondary)
                            }
                        }
                    }

                    Button {
                        onGoToCoach()
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "sparkles")
                            Text("Ask Coach how to balance today")
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.caption2)
                        }
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Color.accentColor)
                        .padding(.top, 2)
                    }
                    .buttonStyle(.plain)
                }
                .padding(10)
                .background(Color.orange.opacity(0.08))
                .overlay(
                    RoundedRectangle(cornerRadius: 10)
                        .stroke(Color.orange.opacity(0.25), lineWidth: 0.8)
                )
                .clipShape(RoundedRectangle(cornerRadius: 10))
                .padding(.vertical, 2)
            }

            DisclosureGroup(isExpanded: $showMicronutrients) {
                if todayMeals.isEmpty || totalEatenMicros.presentFieldCount == 0 {
                    Text("Log meals from INDB, Swiss FSVO, or USDA to populate your 11-micronutrient scorecard.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(todayMicroRows) { row in
                        let advisory = NutritionHealthAdvisor.advisory(
                            for: row,
                            dietType: container.userProfile.dietType,
                            countryCode: container.userProfile.defaultCountry
                        )
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 6) {
                                Text(row.name)
                                    .font(.caption.weight(row.isAlert ? .semibold : .regular))
                                if row.isOverbudget {
                                    Text("Over")
                                        .font(.system(size: 10, weight: .bold))
                                        .padding(.horizontal, 5)
                                        .padding(.vertical, 1)
                                        .background(Color.red.opacity(0.18))
                                        .foregroundStyle(Color.red)
                                        .clipShape(Capsule())
                                } else if row.isUnderbudget {
                                    Text("Low")
                                        .font(.system(size: 10, weight: .bold))
                                        .padding(.horizontal, 5)
                                        .padding(.vertical, 1)
                                        .background(Color.orange.opacity(0.18))
                                        .foregroundStyle(Color.orange)
                                        .clipShape(Capsule())
                                }
                                Spacer()
                                if let val = row.dailyAverage {
                                    let pct = Int((row.percentOfTarget ?? 0).rounded())
                                    let valueColor: Color = row.isOverbudget
                                        ? .red
                                        : (row.isUnderbudget ? .orange : .secondary)
                                    Text(String(format: "%.1f / %.0f %@ (%d%%)", val, row.target, row.unit, pct))
                                        .font(.caption.monospacedDigit())
                                        .foregroundStyle(valueColor)
                                } else {
                                    Text("—")
                                        .font(.caption)
                                        .foregroundStyle(.tertiary)
                                }
                            }

                            if let advisory {
                                Text(advisory.actionRecommendation)
                                    .font(.caption2)
                                    .foregroundStyle(Color.secondary)
                                    .padding(.leading, 4)
                            }
                        }
                        .padding(.vertical, 2)
                    }
                }
            } label: {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("11-Micronutrient Scorecard")
                            .font(.subheadline.weight(.medium))
                        Text(todayMicronutrientCoverage.summaryLabel)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    if overMicroCount > 0 || lowMicroCount > 0 {
                        let summaryParts = [
                            overMicroCount > 0 ? "\(overMicroCount) over" : nil,
                            lowMicroCount > 0 ? "\(lowMicroCount) low" : nil
                        ].compactMap { $0 }.joined(separator: " • ")
                        Text(summaryParts)
                            .font(.caption2.weight(.semibold))
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background((overMicroCount > 0 ? Color.red : Color.orange).opacity(0.15))
                            .foregroundStyle(overMicroCount > 0 ? Color.red : Color.orange)
                            .clipShape(Capsule())
                    }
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
        Section {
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
                    .swipeActions(edge: .leading, allowsFullSwipe: false) {
                        Button {
                            relogMealNow(meal)
                        } label: {
                            Label("Log Again", systemImage: "plus.circle.fill")
                        }
                        .tint(.green)

                        Button {
                            editingMeal = meal
                        } label: {
                            Label("Edit", systemImage: "pencil")
                        }
                        .tint(.blue)
                    }
                }
                .onDelete(perform: deleteMeals)
            }
        } header: {
            Text("Today's Meals (\(todayMeals.count))")
        } footer: {
            if !todayMeals.isEmpty {
                Text("Tap any meal to edit or log again, or swipe right for 1-tap Log Again & Edit (0 API calls).")
            }
        }
    }

    // MARK: - Helpers

    private func toggleMacroBreakdown(for kind: MacroKind, defaultMacro: MacroKind) {
        withAnimation(.easeInOut(duration: 0.2)) {
            if showMacroBreakdown && (selectedMacroForBreakdown ?? defaultMacro) == kind {
                showMacroBreakdown = false
            } else {
                selectedMacroForBreakdown = kind
                showMacroBreakdown = true
            }
        }
    }

    private func macroCardButton(
        _ label: String,
        kind: MacroKind,
        grams: Double,
        color: Color,
        assessment: MacroAssessmentItem?,
        activeMacro: MacroKind
    ) -> some View {
        let isSelected = showMacroBreakdown && activeMacro == kind
        return Button {
            toggleMacroBreakdown(for: kind, defaultMacro: activeMacro)
        } label: {
            macroMiniCard(label, grams: grams, color: color, assessment: assessment, isSelected: isSelected)
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private func macroSourcesDropdownContent(
        activeMacro: MacroKind,
        contributors: [MacroMealContributor],
        macroReport: MacroAssessmentReport
    ) -> some View {
        let orderedKinds: [MacroKind] = [.sugar, .fat, .fiber, .carbs, .protein, .saturatedFat]
        let activeTotal = NutritionHealthAdvisor.macroValue(of: activeMacro, in: totalEatenMacros)
        let activeColor = macroColor(for: activeMacro, assessment: macroReport.item(for: activeMacro))

        VStack(alignment: .leading, spacing: 10) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(orderedKinds) { kind in
                        let isSelected = (kind == activeMacro)
                        let grams = NutritionHealthAdvisor.macroValue(of: kind, in: totalEatenMacros)
                        let pillColor = macroColor(for: kind, assessment: macroReport.item(for: kind))

                        Button {
                            withAnimation(.easeInOut(duration: 0.15)) {
                                selectedMacroForBreakdown = kind
                            }
                        } label: {
                            HStack(spacing: 4) {
                                Text(kind.displayName)
                                Text(formatMacroGrams(grams))
                                    .monospacedDigit()
                            }
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(isSelected ? Color.white : Color.primary)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 5)
                            .background(isSelected ? pillColor : Color(.tertiarySystemFill))
                            .clipShape(Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            if todayMeals.isEmpty {
                Text("Log a meal to see which foods contributed each macro.")
                    .font(.caption)
                    .foregroundStyle(Color.secondary)
            } else if contributors.isEmpty {
                Text("No meals today contributed \(activeMacro.displayName.lowercased()) yet.")
                    .font(.caption)
                    .foregroundStyle(Color.secondary)
            } else {
                if activeMacro == .sugar,
                   (macroReport.sugarBreakdown.hasFreeSugar || macroReport.sugarBreakdown.hasWholeFoodSugar) {
                    let sugarCap = Int((macroReport.item(for: .sugar)?.targetGrams ?? AppConfig.MacroThresholds.sugarFloorMaxG).rounded())
                    let freeStatusColor: Color = {
                        switch macroReport.item(for: .sugar)?.status {
                        case .high: return .red
                        case .watch: return .orange
                        default: return .purple
                        }
                    }()
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            HStack(spacing: 4) {
                                Image(systemName: "drop.fill")
                                    .font(.system(size: 9))
                                Text("Free/Added: \(formatMacroGrams(macroReport.sugarBreakdown.freeSugarG)) (≤\(sugarCap)g)")
                                    .font(.caption2.weight(.semibold))
                                    .lineLimit(1)
                            }
                            .foregroundStyle(freeStatusColor)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(freeStatusColor.opacity(0.12))
                            .clipShape(Capsule())

                            if macroReport.sugarBreakdown.hasWholeFoodSugar {
                                HStack(spacing: 4) {
                                    Image(systemName: "leaf.fill")
                                        .font(.system(size: 9))
                                    Text("Whole food: \(formatMacroGrams(macroReport.sugarBreakdown.wholeFoodSugarG))")
                                        .font(.caption2.weight(.semibold))
                                        .lineLimit(1)
                                }
                                .foregroundStyle(Color.green)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(Color.green.opacity(0.12))
                                .clipShape(Capsule())
                            }
                        }
                    }
                    .padding(.vertical, 2)
                }

                HStack {
                    Text("\(activeMacro.displayName) sources (\(formatMacroGrams(activeTotal)) total)")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Color.secondary)
                    Spacer()
                    Text("\(contributors.count) meal\(contributors.count == 1 ? "" : "s")")
                        .font(.caption2)
                        .foregroundStyle(Color.secondary)
                }

                ForEach(contributors) { entry in
                    Button {
                        selectedMeal = entry.meal
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(alignment: .firstTextBaseline, spacing: 6) {
                                Text(entry.mealTitle)
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(Color.primary)
                                    .lineLimit(1)
                                Spacer()
                                Text(formatMacroGrams(entry.grams))
                                    .font(.caption.bold().monospacedDigit())
                                    .foregroundStyle(activeColor)
                                Text("(\(Int(entry.sharePercent.rounded()))%)")
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(Color.secondary)
                            }

                            ProgressView(value: min(1.0, max(0.0, entry.sharePercent / 100.0)))
                                .tint(activeColor)

                            HStack(spacing: 4) {
                                Text("\(entry.loggedAt.formatted(date: .omitted, time: .shortened)) • \(entry.mealContext.displayName)")
                                    .font(.caption2)
                                    .foregroundStyle(Color.secondary)
                                if activeMacro == .sugar,
                                   entry.itemBreakdown.count == 1,
                                   let cat = entry.itemBreakdown.first?.sugarCategory {
                                    Text("• \(cat.shortBadge)")
                                        .font(.caption2.weight(.semibold))
                                        .foregroundStyle(cat == .freeSugar ? Color.orange : Color.green)
                                }
                                Spacer()
                            }

                            if entry.itemBreakdown.count > 1 {
                                let parts = entry.itemBreakdown.prefix(4).map { item -> String in
                                    if activeMacro == .sugar, let cat = item.sugarCategory {
                                        return "\(item.itemName) \(formatMacroGrams(item.grams)) [\(cat.compactTag)]"
                                    }
                                    return "\(item.itemName) \(formatMacroGrams(item.grams))"
                                }.joined(separator: " • ")
                                Text(parts)
                                    .font(.caption2)
                                    .foregroundStyle(Color.secondary)
                                    .lineLimit(2)
                            }
                        }
                        .padding(.vertical, 4)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(.vertical, 4)
    }

    private func macroColor(for kind: MacroKind, assessment: MacroAssessmentItem?) -> Color {
        if let status = assessment?.status {
            if status == .high { return .red }
            if status == .low || status == .watch { return .orange }
        }
        switch kind {
        case .protein: return .blue
        case .carbs: return .orange
        case .fat: return .pink
        case .fiber: return .green
        case .sugar: return .purple
        case .saturatedFat: return .red
        }
    }

    private func formatMacroGrams(_ grams: Double) -> String {
        if grams < 10 && abs(grams.rounded() - grams) >= 0.05 {
            return String(format: "%.1fg", grams)
        }
        return "\(Int(grams.rounded()))g"
    }

    private func macroMiniCard(
        _ label: String,
        grams: Double,
        color: Color,
        assessment: MacroAssessmentItem? = nil,
        isSelected: Bool = false
    ) -> some View {
        let status = assessment?.status ?? .neutral
        let accent: Color = {
            switch status {
            case .high: return .red
            case .low, .watch: return .orange
            case .optimal: return .green
            case .neutral: return color
            }
        }()
        let borderColor: Color = isSelected
            ? Color.accentColor
            : (status.isWarning ? accent.opacity(0.65) : Color.clear)
        let borderWidth: CGFloat = isSelected ? 1.8 : 1.2

        return VStack(spacing: 2) {
            Text("\(Int(grams.rounded()))g")
                .font(.caption.bold().monospacedDigit())
                .foregroundStyle(status.isWarning ? accent : color)

            Text(label)
                .font(.caption2)
                .foregroundStyle(Color.secondary)

            if status == .high {
                Text("▲ High")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(Color.red)
            } else if status == .watch {
                Text(assessment?.customLimitLabel ?? "• Watch")
                    .font(.system(size: 8.5, weight: .bold))
                    .foregroundStyle(Color.orange)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            } else if status == .low {
                Text("▼ Low")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(Color.orange)
            } else if status == .optimal {
                Text("✓ Good")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(Color.green)
            } else if let limit = assessment?.shortLimitLabel {
                Text(limit)
                    .font(.system(size: 8.5, weight: .medium))
                    .foregroundStyle(Color.secondary.opacity(0.75))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 7)
        .background((status.isWarning ? accent : color).opacity(status.isWarning || isSelected ? 0.16 : 0.10))
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .stroke(borderColor, lineWidth: borderWidth)
        )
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

    private func relogMealNow(_ meal: MealLog) {
        do {
            let relogged = try container.learningService.relogSavedMeal(meal)
            container.notifyMealsChanged()
            reloadToday()
            let kcal = Int(relogged.totalMacros.kcal.rounded())
            actionToast = "Logged again: \(mealTitle(for: relogged)) (+\(kcal) kcal) • 0 API calls"
        } catch {
            actionToast = "Could not log meal again: \(error.localizedDescription)"
        }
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

struct MealDetailSheet: View {
    let meal: MealLog
    var onMealMutated: ((String) -> Void)? = nil

    @EnvironmentObject private var container: AppContainer
    @Environment(\.dismiss) private var dismiss

    @State private var showEditSheet = false
    @State private var pendingEditToast: String?
    @State private var actionError: String?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack(spacing: 10) {
                        Button {
                            showEditSheet = true
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: "pencil")
                                    .font(.subheadline.weight(.semibold))
                                Text("Edit Meal")
                                    .font(.subheadline.weight(.semibold))
                            }
                            .foregroundStyle(Color.blue)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 11)
                            .background(Color.blue.opacity(0.12))
                            .overlay(
                                RoundedRectangle(cornerRadius: 11)
                                    .stroke(Color.blue.opacity(0.28), lineWidth: 1)
                            )
                            .clipShape(RoundedRectangle(cornerRadius: 11))
                        }
                        .buttonStyle(.plain)

                        Button {
                            relogNow()
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: "plus.circle.fill")
                                    .font(.subheadline.weight(.semibold))
                                Text("Log Again Now")
                                    .font(.subheadline.weight(.semibold))
                            }
                            .foregroundStyle(Color.green)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 11)
                            .background(Color.green.opacity(0.12))
                            .overlay(
                                RoundedRectangle(cornerRadius: 11)
                                    .stroke(Color.green.opacity(0.28), lineWidth: 1)
                            )
                            .clipShape(RoundedRectangle(cornerRadius: 11))
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.vertical, 2)

                    if let actionError {
                        Text(actionError)
                            .font(.caption)
                            .foregroundStyle(Color.red)
                    }
                } footer: {
                    Text("Edit updates this entry in place (e.g., 1 → 2 biscuits) and recalculates the day. Log Again adds a fresh entry right now — both use 0 API calls.")
                }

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
                            Text("\(formattedPortion(for: item)) • \(item.sourceType.badgeLabel)")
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
            .sheet(
                isPresented: $showEditSheet,
                onDismiss: {
                    if let toast = pendingEditToast {
                        pendingEditToast = nil
                        onMealMutated?(toast)
                        dismiss()
                    }
                }
            ) {
                MealReviewSheet(
                    initialDraft: MealDraft.from(savedMeal: meal),
                    inputText: meal.inputText,
                    rawImageData: nil,
                    editingMeal: meal
                ) { outcome in
                    pendingEditToast = outcome.toastSummary
                }
            }
        }
    }

    private func relogNow() {
        actionError = nil
        do {
            let relogged = try container.learningService.relogSavedMeal(meal)
            container.notifyMealsChanged()
            let title = relogged.items.isEmpty ? (relogged.inputText ?? "Meal") : relogged.items.map(\.name).joined(separator: ", ")
            let kcal = Int(relogged.totalMacros.kcal.rounded())
            onMealMutated?("Logged again: \(title) (+\(kcal) kcal) • 0 API calls")
            dismiss()
        } catch {
            actionError = error.localizedDescription
        }
    }

    private func formattedPortion(for item: MealItem) -> String {
        let unitLower = item.unit.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let gramsInt = Int(item.gramsEquivalent.rounded())
        if unitLower == "g" || unitLower == "gram" || unitLower == "grams" || unitLower == "ml" {
            let label = unitLower == "ml" ? "ml" : "g"
            return "\(gramsInt) \(label)"
        }
        let qtyText = abs(item.quantity.rounded() - item.quantity) < 0.05
            ? "\(Int(item.quantity.rounded()))"
            : String(format: "%.1f", item.quantity)
        let measureUnit = (unitLower == "bottle" || unitLower == "can" || unitLower == "glass") ? "ml" : "g"
        return "\(qtyText) \(item.unit) (\(gramsInt) \(measureUnit))"
    }
}

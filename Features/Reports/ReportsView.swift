import Charts
import SwiftUI
import UIKit

/// Reports & History tab powered by native Apple Swift Charts:
/// - Overview: Week-over-Week (WoW) & Month-over-Month (MoM) calorie deficit reports,
///   28-day Deficit Calendar Heatmap, and Home vs. Office Cafeteria vs. Restaurant breakdowns.
/// - Charts & Micros: Daily Intake vs. Burn bar/line chart, Weight & 7-Day EMA chart,
///   and 7-day 11-Micronutrient Gap Alerts.
/// - History: Searchable, context-filterable meal archive with thumbnails & swipe-to-delete.
struct ReportsView: View {
    @EnvironmentObject private var container: AppContainer

    enum SectionTab: String, CaseIterable, Identifiable {
        case overview = "WoW & MoM"
        case charts = "Charts & Micros"
        case history = "History"

        var id: String { rawValue }
    }

    @State private var selectedTab: SectionTab = .overview
    @State private var snapshot: ReportsSnapshot?

    // History search & edit/relog state
    @State private var historyQuery: String = ""
    @State private var historyContextFilter: MealContext? = nil
    @State private var historyMeals: [MealLog] = []
    @State private var selectedHistoryMeal: MealLog?
    @State private var editingHistoryMeal: MealLog?
    @State private var historyActionToast: String?

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Picker("Report View", selection: $selectedTab) {
                    ForEach(SectionTab.allCases) { tab in
                        Text(tab.rawValue).tag(tab)
                    }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal)
                .padding(.vertical, 8)

                switch selectedTab {
                case .overview:
                    overviewList
                case .charts:
                    chartsAndMicrosList
                case .history:
                    historyList
                }
            }
            .navigationTitle("Reports & History")
            .onAppear {
                reloadReports()
                reloadHistory()
            }
            .onChange(of: container.mealDataVersion) { _, _ in
                reloadReports()
                reloadHistory()
            }
            .onChange(of: historyQuery) { _, _ in
                reloadHistory()
            }
            .onChange(of: historyContextFilter) { _, _ in
                reloadHistory()
            }
            .sheet(item: $selectedHistoryMeal) { meal in
                MealDetailSheet(meal: meal) { message in
                    historyActionToast = message
                    reloadHistory()
                    reloadReports()
                }
            }
            .sheet(item: $editingHistoryMeal) { meal in
                MealReviewSheet(
                    initialDraft: MealDraft.from(savedMeal: meal),
                    inputText: meal.inputText,
                    rawImageData: nil,
                    editingMeal: meal
                ) { outcome in
                    historyActionToast = outcome.toastSummary
                    reloadHistory()
                    reloadReports()
                }
            }
        }
    }

    // MARK: - Tab 1: WoW, MoM, Heatmap & Context Breakdown

    @ViewBuilder
    private var overviewList: some View {
        if let snap = snapshot {
            List {
                periodCardSection(snap.weekOverWeek, periodUnit: "7-day")
                periodCardSection(snap.monthOverMonth, periodUnit: "30-day")
                heatmapSection(snap.heatmapDays)
                contextBreakdownSection(snap.contextBreakdowns)
            }
        } else {
            ProgressView("Loading reports...")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func periodCardSection(_ summary: PeriodComparisonSummary, periodUnit: String) -> some View {
        Section(summary.label) {
            if summary.currentLoggedDays == 0 {
                Text("No meals logged in the current \(periodUnit) window yet.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else {
                HStack {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Avg Daily Deficit")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        let def = summary.currentAvgDeficitKcal
                        Text(def >= 0 ? "-\(Int(def.rounded())) kcal/d" : "+\(Int(abs(def).rounded())) kcal/d")
                            .font(.title3.bold())
                            .foregroundStyle(def >= 0 ? .green : .orange)
                    }
                    Spacer()
                    if summary.previousLoggedDays > 0 {
                        deltaBadge(
                            value: summary.deficitDeltaKcal,
                            suffix: " kcal/d vs prior",
                            higherIsBetter: true
                        )
                    } else {
                        Text("\(summary.currentLoggedDays) logged day\(summary.currentLoggedDays == 1 ? "" : "s")")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                LabeledContent("Avg Daily Intake") {
                    HStack(spacing: 6) {
                        Text("\(Int(summary.currentAvgIntakeKcal.rounded())) kcal")
                            .fontWeight(.medium)
                        if summary.previousLoggedDays > 0 {
                            Text(String(format: "(%+.0f)", summary.intakeDeltaKcal))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                LabeledContent("Avg Daily Burn") {
                    HStack(spacing: 6) {
                        Text("\(Int(summary.currentAvgBurnKcal.rounded())) kcal")
                            .fontWeight(.medium)
                        if summary.previousLoggedDays > 0 {
                            Text(String(format: "(%+.0f)", summary.burnDeltaKcal))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                LabeledContent("Avg Daily Protein") {
                    Text(String(format: "%.0f g", summary.currentAvgProteinG))
                }

                LabeledContent("Cumulative Deficit") {
                    let total = summary.currentTotalDeficitKcal
                    Text(
                        String(
                            format: "%@%.0f kcal (≈ %+.2f kg)",
                            total >= 0 ? "-" : "+",
                            abs(total),
                            summary.estimatedFatChangeKg
                        )
                    )
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(total >= 0 ? .green : .orange)
                }
            }
        }
    }

    private func heatmapSection(_ days: [CalendarHeatmapDay]) -> some View {
        let columns = Array(repeating: GridItem(.flexible(), spacing: 6), count: 7)
        return Section {
            LazyVGrid(columns: columns, spacing: 6) {
                ForEach(days) { day in
                    heatmapTile(day)
                }
            }
            .padding(.vertical, 4)

            HStack(spacing: 12) {
                legendDot(color: .green, label: "Hit Target")
                legendDot(color: .mint, label: "Mild Deficit")
                legendDot(color: .orange, label: "Surplus")
                legendDot(color: Color.secondary.opacity(0.22), label: "Unlogged")
            }
            .font(.caption2)
            .foregroundStyle(.secondary)
        } header: {
            Text("28-Day Calorie Deficit Calendar")
        }
    }

    private func heatmapTile(_ day: CalendarHeatmapDay) -> some View {
        let textColor: Color = (day.status == .noData) ? .secondary : .white
        return VStack(spacing: 2) {
            Text("\(day.dayNumber)")
                .font(.caption2.bold())
                .foregroundStyle(textColor)
            if let deficit = day.deficitKcal {
                Text(deficit >= 0 ? "-\(Int(deficit.rounded()))" : "+\(Int(abs(deficit).rounded()))")
                    .font(.system(size: 8, weight: .medium, design: .rounded))
                    .foregroundStyle(Color.white.opacity(0.9))
                    .lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: 36)
        .background(heatmapColor(for: day.status))
        .clipShape(RoundedRectangle(cornerRadius: 7))
    }

    private func contextBreakdownSection(_ rows: [ContextBreakdownRow]) -> some View {
        Section("Home vs. Office Cafeteria vs. Restaurant (30d)") {
            if rows.isEmpty {
                Text("Log meals across Home, Office Cafeteria, and Restaurants to compare average calories and macros by setting.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(rows) { row in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Label(row.context.displayName, systemImage: row.context.systemImage)
                                .font(.subheadline.weight(.semibold))
                            Spacer()
                            Text("\(Int(row.avgKcalPerMeal.rounded())) kcal / meal")
                                .font(.subheadline.bold())
                        }
                        HStack {
                            Text("\(row.mealCount) meals (\(Int(row.sharePercent.rounded()))%)")
                            Spacer()
                            Text("Avg P \(Int(row.avgProteinG.rounded()))g • F \(Int(row.avgFatG.rounded()))g")
                        }
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 2)
                }
            }
        }
    }

    // MARK: - Tab 2: Swift Charts & 11-Micronutrient Gaps

    @ViewBuilder
    private var chartsAndMicrosList: some View {
        if let snap = snapshot {
            List {
                // Chart 1: 14-Day Intake vs. Burn
                Section("Daily Intake vs. Burn (Last 14 Days)") {
                    let recent14 = Array(snap.last30Days.suffix(14))
                    if recent14.allSatisfy({ !$0.hasLoggedMeals }) {
                        Text("Log at least one meal to plot daily intake against your resting + active energy burn.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    } else {
                        Chart {
                            ForEach(recent14) { point in
                                BarMark(
                                    x: .value("Day", point.date, unit: .day),
                                    y: .value("Eaten", point.eatenKcal)
                                )
                                .foregroundStyle(point.netDeficitKcal >= 0 ? Color.accentColor.opacity(0.75) : Color.orange.opacity(0.8))
                                .cornerRadius(4)

                                LineMark(
                                    x: .value("Day", point.date, unit: .day),
                                    y: .value("Burn", point.burnKcal)
                                )
                                .foregroundStyle(.green)
                                .lineStyle(StrokeStyle(lineWidth: 2, dash: [5, 3]))
                            }
                        }
                        .frame(height: 190)
                        .padding(.vertical, 6)

                        HStack(spacing: 14) {
                            legendDot(color: .accentColor, label: "Eaten (Deficit)")
                            legendDot(color: .orange, label: "Eaten (Surplus)")
                            legendDot(color: .green, label: "Daily Burn")
                        }
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    }
                }

                // Chart 2: Weight & 7-Day EMA Trend
                Section("Weight & 7-Day EMA Trend") {
                    if snap.weightTrend.isEmpty {
                        Text("Log daily weigh-ins on the Today tab (or sync via Apple Shortcuts) to see your smoothed 7-day EMA weight trend.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    } else {
                        if let delta7 = snap.weightEMADelta7dKg {
                            HStack {
                                Text("7-Day EMA Change")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                Spacer()
                                Text(String(format: "%+.2f kg", delta7))
                                    .font(.subheadline.bold())
                                    .foregroundStyle(delta7 <= 0 ? .green : .orange)
                            }
                        }

                        Chart {
                            ForEach(snap.weightTrend) { entry in
                                if let date = DateKeyFormatter.date(from: entry.dateKey) {
                                    PointMark(
                                        x: .value("Date", date),
                                        y: .value("Raw Weight", entry.weightKg)
                                    )
                                    .foregroundStyle(.secondary.opacity(0.55))
                                    .symbolSize(24)

                                    LineMark(
                                        x: .value("Date", date),
                                        y: .value("7d EMA", entry.ema7dKg)
                                    )
                                    .foregroundStyle(Color.accentColor)
                                    .interpolationMethod(.catmullRom)
                                    .lineStyle(StrokeStyle(lineWidth: 2.5))
                                }
                            }
                        }
                        .chartYScale(domain: .automatic(includesZero: false))
                        .frame(height: 190)
                        .padding(.vertical, 6)
                    }
                }

                // Micronutrient Gap Alerts & 7-Day Averages
                Section {
                    let alerts = snap.micronutrientStatuses7d.filter(\.isAlert)
                    if !alerts.isEmpty {
                        VStack(alignment: .leading, spacing: 4) {
                            Label("7-Day Watchlist (\(alerts.count))", systemImage: "exclamationmark.triangle.fill")
                                .font(.caption.bold())
                                .foregroundStyle(.orange)
                            Text(alerts.map { row in
                                row.isUpperLimit
                                    ? "\(row.name) above daily limit"
                                    : "\(row.name) below \(Int(AppConfig.MicronutrientRDA.gapAlertRatio * 100))% RDA"
                            }.joined(separator: " • "))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 2)
                    }

                    ForEach(snap.micronutrientStatuses7d) { row in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(row.name)
                                    .font(.subheadline)
                                if row.daysReported > 0 {
                                    Text("\(row.daysReported) logged day\(row.daysReported == 1 ? "" : "s") reported")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            Spacer()
                            if let avg = row.dailyAverage, let pct = row.percentOfTarget {
                                VStack(alignment: .trailing, spacing: 2) {
                                    Text(String(format: "%.1f / %.0f %@", avg, row.target, row.unit))
                                        .font(.caption.weight(.semibold).monospacedDigit())
                                    Text("\(Int(pct.rounded()))%")
                                        .font(.caption2.bold())
                                        .foregroundStyle(row.isAlert ? .orange : .green)
                                }
                            } else {
                                Text("No data")
                                    .font(.caption)
                                    .foregroundStyle(.tertiary)
                            }
                        }
                    }
                } header: {
                    Text("7-Day Micronutrient Averages")
                } footer: {
                    Text("Coverage: \(snap.micronutrientCoverage7d.summaryLabel). Packaged items without vitamin/mineral labels are excluded from averages rather than treated as zero.")
                }
            }
        } else {
            ProgressView()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    // MARK: - Tab 3: Searchable Meal History

    private var historyList: some View {
        VStack(spacing: 0) {
            // Search & context filter strip
            VStack(spacing: 8) {
                HStack {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(.secondary)
                    TextField("Search food, dal, pea protein, venue...", text: $historyQuery)
                        .autocorrectionDisabled()
                    if !historyQuery.isEmpty {
                        Button {
                            historyQuery = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .padding(9)
                .background(Color(.secondarySystemGroupedBackground))
                .clipShape(RoundedRectangle(cornerRadius: 10))
                .padding(.horizontal)

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        filterChip(label: "All", isSelected: historyContextFilter == nil) {
                            historyContextFilter = nil
                        }
                        ForEach(MealContext.allCases) { ctx in
                            filterChip(label: ctx.displayName, isSelected: historyContextFilter == ctx) {
                                historyContextFilter = (historyContextFilter == ctx) ? nil : ctx
                            }
                        }
                    }
                    .padding(.horizontal)
                }
            }
            .padding(.vertical, 6)

            if let toast = historyActionToast {
                HStack(spacing: 8) {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(Color.green)
                    Text(toast)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(Color.primary)
                        .lineLimit(2)
                    Spacer()
                    Button {
                        historyActionToast = nil
                    } label: {
                        Image(systemName: "xmark")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(Color.secondary)
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(Color.green.opacity(0.12))
                .clipShape(RoundedRectangle(cornerRadius: 10))
                .padding(.horizontal)
                .padding(.bottom, 6)
            }

            if historyMeals.isEmpty {
                ContentUnavailableView(
                    "No Matching Meals",
                    systemImage: "fork.knife.circle",
                    description: Text(historyQuery.isEmpty ? "Meals you log will appear in your searchable history here." : "No logged meals matched \"\(historyQuery)\".")
                )
            } else {
                let groupedKeys = Array(Set(historyMeals.map(\.dateKey))).sorted(by: >)
                let mealsByDate = Dictionary(grouping: historyMeals, by: \.dateKey)

                List {
                    ForEach(groupedKeys, id: \.self) { dateKey in
                        let dayMeals = mealsByDate[dateKey] ?? []
                        let dayKcal = Int(dayMeals.reduce(0) { $0 + $1.totalMacros.kcal }.rounded())
                        Section("\(dateKey) • \(dayKcal) kcal") {
                            ForEach(dayMeals) { meal in
                                Button {
                                    selectedHistoryMeal = meal
                                } label: {
                                    HStack(spacing: 10) {
                                        if let imagePath = meal.imagePath,
                                           let data = container.photoStore?.loadThumbnailData(filename: imagePath),
                                           let uiImage = UIImage(data: data) {
                                            Image(uiImage: uiImage)
                                                .resizable()
                                                .scaledToFill()
                                                .frame(width: 44, height: 44)
                                                .clipped()
                                                .clipShape(RoundedRectangle(cornerRadius: 8))
                                                .contentShape(RoundedRectangle(cornerRadius: 8))
                                        } else {
                                            Image(systemName: meal.mealContext.systemImage)
                                                .foregroundStyle(Color.accentColor)
                                                .frame(width: 44, height: 44)
                                                .background(Color.accentColor.opacity(0.12))
                                                .clipShape(RoundedRectangle(cornerRadius: 8))
                                        }

                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(meal.items.isEmpty ? (meal.inputText ?? "Logged Meal") : meal.items.map(\.name).joined(separator: ", "))
                                                .font(.subheadline.weight(.semibold))
                                                .foregroundStyle(Color.primary)
                                                .lineLimit(1)
                                            let place = meal.venueName.map { " • \($0)" } ?? ""
                                            Text("\(meal.mealContext.displayName)\(place) • \(meal.loggedAt.formatted(date: .omitted, time: .shortened))")
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                        }

                                        Spacer()

                                        Text("\(Int(meal.totalMacros.kcal.rounded())) kcal")
                                            .font(.subheadline.bold())
                                            .foregroundStyle(Color.primary)
                                    }
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .swipeActions(edge: .leading, allowsFullSwipe: false) {
                                    Button {
                                        relogHistoryMealNow(meal)
                                    } label: {
                                        Label("Log Again", systemImage: "plus.circle.fill")
                                    }
                                    .tint(.green)

                                    Button {
                                        editingHistoryMeal = meal
                                    } label: {
                                        Label("Edit", systemImage: "pencil")
                                    }
                                    .tint(.blue)
                                }
                            }
                            .onDelete { offsets in
                                deleteHistoryMeals(dayMeals: dayMeals, at: offsets)
                            }
                        }
                    }
                }
                .scrollDismissesKeyboard(.interactively)
            }
        }
    }

    // MARK: - Helpers

    private func reloadReports() {
        snapshot = try? container.analyticsEngine.buildSnapshot(profile: container.userProfile)
    }

    private func reloadHistory() {
        historyMeals = (try? container.database.searchMeals(
            query: historyQuery,
            context: historyContextFilter,
            limit: 150
        )) ?? []
    }

    private func deleteHistoryMeals(dayMeals: [MealLog], at offsets: IndexSet) {
        for idx in offsets {
            let meal = dayMeals[idx]
            if let imagePath = meal.imagePath {
                container.photoStore?.deleteThumbnail(filename: imagePath)
            }
            try? container.database.deleteMeal(id: meal.id)
        }
        container.notifyMealsChanged()
        reloadHistory()
        reloadReports()
    }

    private func relogHistoryMealNow(_ meal: MealLog) {
        do {
            let relogged = try container.learningService.relogSavedMeal(meal)
            container.notifyMealsChanged()
            reloadHistory()
            reloadReports()
            let title = relogged.items.isEmpty ? (relogged.inputText ?? "Meal") : relogged.items.map(\.name).joined(separator: ", ")
            let kcal = Int(relogged.totalMacros.kcal.rounded())
            historyActionToast = "Logged today: \(title) (+\(kcal) kcal) • 0 API calls"
        } catch {
            historyActionToast = "Could not log meal again: \(error.localizedDescription)"
        }
    }

    private func filterChip(label: String, isSelected: Bool, action: @escaping () -> Void) -> some View {
        Button(label, action: action)
            .font(.caption.weight(.medium))
            .buttonStyle(.bordered)
            .tint(isSelected ? .accentColor : .secondary)
            .controlSize(.small)
    }

    private func deltaBadge(value: Double, suffix: String, higherIsBetter: Bool) -> some View {
        let isPositive = value >= 0
        let isGood = higherIsBetter ? isPositive : !isPositive
        let color: Color = isGood ? .green : .orange
        return Text(String(format: "%+.0f%@", value, suffix))
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(color.opacity(0.14))
            .foregroundStyle(color)
            .clipShape(Capsule())
    }

    private func heatmapColor(for status: DeficitHeatmapStatus) -> Color {
        switch status {
        case .noData: return Color.secondary.opacity(0.20)
        case .hitTarget: return .green
        case .mildDeficit: return .mint
        case .surplus: return .orange
        }
    }

    private func legendDot(color: Color, label: String) -> some View {
        HStack(spacing: 4) {
            Circle()
                .fill(color)
                .frame(width: 8, height: 8)
            Text(label)
        }
    }
}

import SwiftUI

/// Phase 1 interactive nutrition lookup tester (to be expanded into Photo + Text AI Capture in PR #3/#4).
/// Lets you verify offline INDB + Swiss FSVO FTS5 search, strict vegetarian filtering,
/// live Open Food Facts lookups, and Gemini Web Search Grounding directly on your iPhone.
struct NutritionExplorerView: View {
    @EnvironmentObject private var container: AppContainer
    @State private var query: String = ""
    @State private var localResults: [ReferenceFoodItem] = []
    @State private var onlineResults: [ReferenceFoodItem] = []
    @State private var isSearchingOnline = false
    @State private var onlineError: String?
    @State private var selectedFood: ReferenceFoodItem?

    var body: some View {
        NavigationStack {
            List {
                if query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Section("Try Searching") {
                        ForEach(["dal tadka", "roti", "Vollmilch", "croissant", "pea protein", "charitea red"], id: \.self) { sample in
                            Button {
                                query = sample
                                runLocalSearch()
                            } label: {
                                Label(sample, systemImage: "magnifyingglass")
                            }
                        }
                    }
                }

                if !localResults.isEmpty {
                    Section("On-Device DB (INDB + Swiss FSVO + Staples)") {
                        ForEach(localResults) { item in
                            foodRow(item)
                        }
                    }
                }

                if !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Section("Online Grounded Lookup") {
                        Button {
                            Task { await runOnlineLookup(includeWebGrounding: false) }
                        } label: {
                            HStack {
                                Label("Search Open Food Facts & USDA (\(container.userProfile.defaultCountry))", systemImage: "globe")
                                Spacer()
                                if isSearchingOnline { ProgressView() }
                            }
                        }
                        .disabled(isSearchingOnline)

                        Button {
                            Task { await runOnlineLookup(includeWebGrounding: true) }
                        } label: {
                            HStack {
                                Label("Verify with Gemini Google Search Grounding", systemImage: "sparkles")
                                Spacer()
                                if isSearchingOnline { ProgressView() }
                            }
                        }
                        .disabled(isSearchingOnline || !container.hasGeminiKey)

                        if !container.hasGeminiKey {
                            Text("Add your Gemini API key in Profile -> API Keys to test Search Grounding.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }

                        if let onlineError {
                            Text(onlineError)
                                .font(.caption)
                                .foregroundStyle(.red)
                        }

                        ForEach(onlineResults) { item in
                            foodRow(item)
                        }
                    }
                }
            }
            .navigationTitle("Log & Lookup")
            .searchable(text: $query, prompt: "Search dal, Vollmilch, ChariTea red...")
            .onChange(of: query) { _, _ in
                runLocalSearch()
                onlineResults = []
                onlineError = nil
            }
            .sheet(item: $selectedFood) { item in
                FoodDetailSheet(item: item)
            }
        }
    }

    private func foodRow(_ item: ReferenceFoodItem) -> some View {
        Button {
            selectedFood = item
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(item.name)
                        .font(.body.weight(.medium))
                        .foregroundStyle(.primary)
                        .lineLimit(2)
                    Spacer()
                    Text("\(Int(item.per100g.macros.kcal.rounded())) kcal")
                        .font(.subheadline.bold())
                        .foregroundStyle(.primary)
                }
                HStack(spacing: 8) {
                    Text(item.source.badgeLabel)
                        .font(.caption2.weight(.semibold))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.accentColor.opacity(0.15))
                        .foregroundStyle(Color.accentColor)
                        .clipShape(Capsule())
                    Text("per 100g • P \(Int(item.per100g.macros.proteinG.rounded()))g • C \(Int(item.per100g.macros.carbsG.rounded()))g • F \(Int(item.per100g.macros.fatG.rounded()))g")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private func runLocalSearch() {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            localResults = []
            return
        }
        localResults = (try? container.nutritionLookup.searchLocal(
            query: trimmed,
            country: container.userProfile.defaultCountry,
            dietType: container.userProfile.dietType,
            limit: 15
        )) ?? []
    }

    private func runOnlineLookup(includeWebGrounding: Bool) async {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        isSearchingOnline = true
        onlineError = nil
        defer { isSearchingOnline = false }

        let hits = await container.nutritionLookup.searchOnline(
            query: trimmed,
            country: container.userProfile.defaultCountry,
            dietType: container.userProfile.dietType,
            includeWebGrounding: includeWebGrounding,
            geminiModel: container.userProfile.geminiModel,
            thinkingLevel: container.userProfile.thinkingLevel
        )
        onlineResults = hits
        if hits.isEmpty {
            onlineError = "No vegetarian-safe online matches found for \"\(trimmed)\"."
        }
    }
}

private struct FoodDetailSheet: View {
    let item: ReferenceFoodItem
    @State private var grams: Double
    @State private var gramsText: String
    @FocusState private var isAmountFocused: Bool
    @Environment(\.dismiss) private var dismiss

    init(item: ReferenceFoodItem) {
        self.item = item
        let initial = item.defaultServing.grams
        _grams = State(initialValue: initial)
        _gramsText = State(initialValue: "\(Int(initial.rounded()))")
    }

    var body: some View {
        let scaled = item.nutrition(forGrams: grams)
        NavigationStack {
            List {
                Section("Portion") {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(item.servings) { serving in
                                Button(serving.label) {
                                    isAmountFocused = false
                                    grams = serving.grams
                                    gramsText = "\(Int(serving.grams.rounded()))"
                                }
                                .buttonStyle(.bordered)
                                .tint(abs(grams - serving.grams) < 0.5 ? .accentColor : .secondary)
                            }
                        }
                        .padding(.vertical, 4)
                    }
                    HStack(spacing: 6) {
                        Text("Amount")
                        Spacer()
                        TextField("100", text: $gramsText)
                            .keyboardType(.decimalPad)
                            .multilineTextAlignment(.trailing)
                            .monospacedDigit()
                            .frame(width: 82)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 5)
                            .background(Color(.tertiarySystemFill))
                            .clipShape(RoundedRectangle(cornerRadius: 8))
                            .focused($isAmountFocused)
                            .onChange(of: gramsText) { _, newText in
                                let normalized = newText
                                    .trimmingCharacters(in: .whitespacesAndNewlines)
                                    .replacingOccurrences(of: ",", with: ".")
                                if let parsed = Double(normalized), (5...2000).contains(parsed) {
                                    grams = parsed
                                }
                            }
                            .onChange(of: isAmountFocused) { _, focused in
                                if !focused {
                                    let normalized = gramsText
                                        .trimmingCharacters(in: .whitespacesAndNewlines)
                                        .replacingOccurrences(of: ",", with: ".")
                                    if let parsed = Double(normalized) {
                                        let clamped = min(2000, max(5, parsed))
                                        grams = clamped
                                        gramsText = "\(Int(clamped.rounded()))"
                                    } else {
                                        gramsText = "\(Int(grams.rounded()))"
                                    }
                                }
                            }
                        Text("g / ml")
                            .font(.caption)
                            .foregroundStyle(Color.secondary)
                    }
                }

                Section("Macros (Calculated Deterministically)") {
                    LabeledContent("Calories", value: "\(Int(scaled.macros.kcal.rounded())) kcal")
                    LabeledContent("Protein", value: String(format: "%.1f g", scaled.macros.proteinG))
                    LabeledContent("Carbs", value: String(format: "%.1f g", scaled.macros.carbsG))
                    LabeledContent("Fat", value: String(format: "%.1f g", scaled.macros.fatG))
                    LabeledContent("Fiber", value: String(format: "%.1f g", scaled.macros.fiberG))
                    LabeledContent("Sugar", value: String(format: "%.1f g", scaled.macros.sugarG))
                    LabeledContent("Saturated Fat", value: String(format: "%.1f g", scaled.macros.saturatedFatG))
                }

                Section("Micronutrients") {
                    if scaled.micros.presentFieldCount == 0 {
                        Text("Source label does not report micronutrient values.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    } else {
                        microRow("Iron", value: scaled.micros.ironMg, unit: "mg")
                        microRow("Calcium", value: scaled.micros.calciumMg, unit: "mg")
                        microRow("Zinc", value: scaled.micros.zincMg, unit: "mg")
                        microRow("Magnesium", value: scaled.micros.magnesiumMg, unit: "mg")
                        microRow("Potassium", value: scaled.micros.potassiumMg, unit: "mg")
                        microRow("Sodium", value: scaled.micros.sodiumMg, unit: "mg")
                        microRow("Vitamin B12", value: scaled.micros.vitaminB12Ug, unit: "µg")
                        microRow("Vitamin D", value: scaled.micros.vitaminDUg, unit: "µg")
                        microRow("Folate", value: scaled.micros.folateUg, unit: "µg")
                        microRow("Vitamin C", value: scaled.micros.vitaminCMg, unit: "mg")
                        microRow("Vitamin A", value: scaled.micros.vitaminAUg, unit: "µg")
                    }
                }

                Section("Source & Verification") {
                    LabeledContent("Database", value: item.source.badgeLabel)
                    LabeledContent("Category", value: item.categoryDetail ?? item.category.displayName)
                    LabeledContent("Region", value: item.country)
                    if let confidence = item.confidence {
                        LabeledContent("Confidence", value: confidence.rawValue.capitalized)
                    }
                    if let note = item.reconciliationNote, !note.isEmpty {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Normalization Note")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                            Text(note)
                                .font(.footnote)
                        }
                    }
                    if let urlStr = item.sourceURL, let url = URL(string: urlStr) {
                        Link("View Source", destination: url)
                    }
                }
            }
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle(item.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("Done") { isAmountFocused = false }
                }
            }
        }
    }

    @ViewBuilder
    private func microRow(_ label: String, value: Double?, unit: String) -> some View {
        if let value {
            LabeledContent(label, value: String(format: "%.2f %@", value, unit))
        }
    }
}

import SwiftUI

/// Interactive Meal Review & Edit Sheet: lets the user inspect Gemini's grounded breakdown,
/// tap vegetarian disambiguation alternatives, toggle oil/richness, adjust quantities/servings,
/// swap/add/remove components, apply natural-language quick fixes, and save with automatic learning.
struct MealReviewSheet: View {
    let initialDraft: MealDraft
    let inputText: String?
    let rawImageData: Data?
    let onSaved: (MealSaveOutcome) -> Void

    @EnvironmentObject private var container: AppContainer
    @Environment(\.dismiss) private var dismiss

    @State private var draft: MealDraft
    @State private var pinnedItemIDs: Set<String> = []
    @State private var quickFixText: String = ""
    @State private var isRefining = false
    @State private var refineStatusText: String = "Applying quick-fix..."
    @State private var refineError: String?
    @State private var saveError: String?
    @State private var showMicronutrients = false
    @State private var showToolTrace = false

    private struct SwapTarget: Identifiable {
        let id: String
        let name: String
    }

    @State private var activeSwapTarget: SwapTarget?
    @State private var isAddingComponent = false

    init(
        initialDraft: MealDraft,
        inputText: String?,
        rawImageData: Data?,
        onSaved: @escaping (MealSaveOutcome) -> Void
    ) {
        self.initialDraft = initialDraft
        self.inputText = inputText
        self.rawImageData = rawImageData
        self.onSaved = onSaved
        _draft = State(initialValue: initialDraft)
    }

    var body: some View {
        NavigationStack {
            List {
                summarySection
                if container.hasGeminiKey {
                    quickFixSection
                }
                componentsSection
                if !draft.toolTrace.isEmpty {
                    toolAuditSection
                }
            }
            .navigationTitle("Review & Edit Meal")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save Meal") {
                        saveMeal()
                    }
                    .fontWeight(.semibold)
                    .disabled(draft.items.isEmpty || isRefining)
                }
            }
            .sheet(item: $activeSwapTarget) { target in
                FoodComponentSearchSheet(
                    title: "Swap \"\(target.name)\"",
                    initialQuery: target.name,
                    countryCode: draft.locationCountry
                ) { replacement in
                    applyComponentSwap(itemID: target.id, with: replacement)
                }
            }
            .sheet(isPresented: $isAddingComponent) {
                FoodComponentSearchSheet(
                    title: "Add Component",
                    initialQuery: "",
                    countryCode: draft.locationCountry
                ) { added in
                    appendComponent(from: added)
                }
            }
        }
    }

    // MARK: - Summary & Micronutrients

    private var summarySection: some View {
        Section {
            TextField("Meal title", text: $draft.summary)
                .font(.headline)

            Picker("Context", selection: $draft.mealContext) {
                ForEach(MealContext.allCases) { context in
                    Label(context.displayName, systemImage: context.systemImage).tag(context)
                }
            }

            if let venue = draft.venueName, !venue.isEmpty {
                LabeledContent("Place / Venue", value: "\(venue) (\(draft.locationCountry))")
                    .font(.caption)
            } else {
                LabeledContent("Region", value: draft.locationCountry)
                    .font(.caption)
            }

            if let topMatch = draft.similarPastMeals.first {
                HStack(spacing: 6) {
                    Image(systemName: "brain.head.profile")
                        .foregroundStyle(.purple)
                    Text("Memory anchor: matched \(topMatch.meal.dateKey) (\(Int((topMatch.similarity * 100).rounded()))% similar)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            // Live Macro Totals Bar
            let totals = draft.totalMacros
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .firstTextBaseline) {
                    Text("\(Int(totals.kcal.rounded()))")
                        .font(.system(size: 32, weight: .bold, design: .rounded))
                    Text("kcal total")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text("\(draft.items.count) item\(draft.items.count == 1 ? "" : "s")")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                HStack(spacing: 10) {
                    macroPill(label: "Protein", grams: totals.proteinG, color: .blue)
                    macroPill(label: "Carbs", grams: totals.carbsG, color: .orange)
                    macroPill(label: "Fat", grams: totals.fatG, color: .pink)
                    macroPill(label: "Fiber", grams: totals.fiberG, color: .green)
                }
            }
            .padding(.vertical, 4)

            // Micronutrient Coverage Disclosure
            DisclosureGroup(isExpanded: $showMicronutrients) {
                let micros = draft.totalMicros
                if micros.presentFieldCount == 0 {
                    Text("None of the matched items reported micronutrient profiles.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    microRow("Iron", value: micros.ironMg, unit: "mg")
                    microRow("Calcium", value: micros.calciumMg, unit: "mg")
                    microRow("Zinc", value: micros.zincMg, unit: "mg")
                    microRow("Magnesium", value: micros.magnesiumMg, unit: "mg")
                    microRow("Potassium", value: micros.potassiumMg, unit: "mg")
                    microRow("Sodium", value: micros.sodiumMg, unit: "mg")
                    microRow("Vitamin B12", value: micros.vitaminB12Ug, unit: "µg")
                    microRow("Vitamin D", value: micros.vitaminDUg, unit: "µg")
                    microRow("Folate", value: micros.folateUg, unit: "µg")
                    microRow("Vitamin C", value: micros.vitaminCMg, unit: "mg")
                    microRow("Vitamin A", value: micros.vitaminAUg, unit: "µg")
                }
            } label: {
                Label(draft.micronutrientCoverage.summaryLabel, systemImage: "leaf.circle")
                    .font(.caption.weight(.medium))
            }

            if let saveError {
                Text(saveError)
                    .font(.caption)
                    .foregroundStyle(.red)
            }
        }
    }

    // MARK: - Natural-Language Quick Fix

    private var quickFixSection: some View {
        Section {
            HStack(spacing: 8) {
                TextField("e.g. half the rice, swap tofu for pea protein, add 1 tsp ghee", text: $quickFixText, axis: .vertical)
                    .lineLimit(1...3)
                    .font(.subheadline)
                Button {
                    Task { await runQuickFix() }
                } label: {
                    if isRefining {
                        ProgressView()
                    } else {
                        Text("Apply")
                            .font(.subheadline.weight(.semibold))
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(quickFixText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isRefining)
            }

            if isRefining {
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                    Text(refineStatusText)
                        .font(.caption)
                        .foregroundStyle(Color.secondary)
                }
                .padding(.vertical, 2)
            }

            if let refineError {
                Text(refineError)
                    .font(.caption)
                    .foregroundStyle(.red)
            }
        } header: {
            Text("Natural-Language Quick Fix")
        }
    }

    // MARK: - Editable Components List

    private var componentsSection: some View {
        Section {
            if draft.items.isEmpty {
                Text("No items in this meal yet. Tap Add Component below.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

            ForEach(Array(draft.items.enumerated()), id: \.element.id) { index, item in
                componentCard(index: index, item: item)
                    .padding(.vertical, 4)
            }

            Button {
                isAddingComponent = true
            } label: {
                Label("Add Component", systemImage: "plus.circle.fill")
                    .font(.subheadline.weight(.semibold))
            }
        } header: {
            Text("Food Components")
        } footer: {
            Text("Swapping a component or tapping a vegetarian alternative automatically teaches the app your preferences for next time.")
        }
    }

    private func componentCard(index: Int, item: MealDraftItem) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            // Header: Name + Live Calories + Source/Confidence badges
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(item.name)
                        .font(.body.weight(.semibold))
                    HStack(spacing: 6) {
                        Text(item.sourceType.badgeLabel)
                            .font(.caption2.weight(.semibold))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color.accentColor.opacity(0.14))
                            .foregroundStyle(Color.accentColor)
                            .clipShape(Capsule())

                        confidenceBadge(item.confidence)
                    }
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 2) {
                    Text("\(Int(item.computedNutrition.macros.kcal.rounded())) kcal")
                        .font(.headline)
                    Text(
                        "P \(Int(item.computedNutrition.macros.proteinG.rounded()))g • " +
                        "C \(Int(item.computedNutrition.macros.carbsG.rounded()))g • " +
                        "F \(Int(item.computedNutrition.macros.fatG.rounded()))g"
                    )
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                }
            }

            // Assumption & Reconciliation notes
            if let note = item.assumptionNote, !note.isEmpty {
                Text(note)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if let rec = item.reconciliationNote, !rec.isEmpty {
                Text("Source note: \(rec)")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            // 1-Tap Vegetarian Alternative Chips
            if !item.alternatives.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Did you mean?")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(item.alternatives) { alt in
                                Button {
                                    applyAlternativeChip(index: index, alternative: alt)
                                } label: {
                                    Text(alt.name)
                                        .font(.caption.weight(.medium))
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                            }
                        }
                    }
                }
            }

            // Serving Presets
            if item.availableServings.count > 1 {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(item.availableServings) { serving in
                            let isSelected = abs(item.gramsEquivalent - serving.grams) < 1.0
                            Button(serving.label) {
                                draft.items[index].unit = serving.unit
                                draft.items[index].quantity = (serving.unit == "g" || serving.unit == "ml") ? serving.grams : 1
                                draft.items[index].updateGramsDirectly(serving.grams)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .tint(isSelected ? .accentColor : .secondary)
                        }
                    }
                }
            }

            // Instant Quantity & Gram Controls
            let stepSize = quantityStep(for: item.unit)
            Stepper(
                value: Binding(
                    get: { draft.items.indices.contains(index) ? draft.items[index].quantity : item.quantity },
                    set: { newQty in
                        guard draft.items.indices.contains(index) else { return }
                        draft.items[index].updateQuantity(
                            newQty,
                            calibration: container.userProfile.dishwareCalibration
                        )
                    }
                ),
                in: stepSize...2000,
                step: stepSize
            ) {
                Text("Portion: \(formattedQuantity(item.quantity)) \(item.unit) (\(Int(item.gramsEquivalent.rounded())) g)")
                    .font(.subheadline)
            }

            Stepper(
                value: Binding(
                    get: { draft.items.indices.contains(index) ? draft.items[index].gramsEquivalent : item.gramsEquivalent },
                    set: { newGrams in
                        guard draft.items.indices.contains(index) else { return }
                        draft.items[index].updateGramsDirectly(newGrams)
                    }
                ),
                in: 5...2000,
                step: 5
            ) {
                Text("Exact weight: \(Int(item.gramsEquivalent.rounded())) g / ml")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            // Oil / Richness Toggle (cooked dishes only — hidden for packaged items!)
            if item.isCookedDish {
                Picker(
                    "Oil / Richness",
                    selection: Binding(
                        get: { draft.items.indices.contains(index) ? draft.items[index].oilRichness : .normal },
                        set: { level in
                            guard draft.items.indices.contains(index) else { return }
                            draft.items[index].applyOilRichness(level)
                        }
                    )
                ) {
                    ForEach(OilRichnessLevel.allCases) { level in
                        Text(level.displayName).tag(level)
                    }
                }
                .pickerStyle(.segmented)
            }

            // Component Actions: Swap, Pin as Staple, Remove
            HStack(spacing: 12) {
                Button {
                    activeSwapTarget = SwapTarget(id: item.id, name: item.name)
                } label: {
                    Label("Swap", systemImage: "arrow.triangle.2.circlepath")
                        .font(.caption.weight(.medium))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                let isPinned = pinnedItemIDs.contains(item.id)
                Button {
                    if isPinned {
                        pinnedItemIDs.remove(item.id)
                    } else {
                        pinnedItemIDs.insert(item.id)
                    }
                } label: {
                    Label(isPinned ? "Pinned Staple" : "Pin Staple", systemImage: isPinned ? "star.fill" : "star")
                        .font(.caption.weight(.medium))
                }
                .buttonStyle(.bordered)
                .tint(isPinned ? .yellow : .secondary)
                .controlSize(.small)

                Spacer()

                Button(role: .destructive) {
                    removeItem(id: item.id)
                } label: {
                    Image(systemName: "trash")
                        .font(.caption)
                }
                .buttonStyle(.borderless)
            }
        }
    }

    // MARK: - Tool Trace Section

    private var toolAuditSection: some View {
        Section {
            DisclosureGroup("Nutrition Lookup Audit (\(draft.toolTrace.count) tool calls)", isExpanded: $showToolTrace) {
                ForEach(Array(draft.toolTrace.enumerated()), id: \.offset) { _, entry in
                    Text(entry)
                        .font(.caption2.monospaced())
                        .foregroundStyle(.secondary)
                }
            }
            .font(.caption)
        }
    }

    // MARK: - Actions & Helpers

    private func applyAlternativeChip(index: Int, alternative: FoodAlternative) {
        guard draft.items.indices.contains(index) else { return }
        var updated = draft.items[index]
        let previousName = updated.name

        if let localMatch = (try? container.nutritionLookup.searchLocal(
            query: alternative.name,
            country: draft.locationCountry,
            dietType: container.userProfile.dietType,
            limit: 1
        ))?.first {
            updated.name = localMatch.name
            updated.matchedFoodID = localMatch.id
            updated.per100g = localMatch.per100g
            updated.availableServings = localMatch.servings
            updated.hasMicronutrientData = localMatch.hasMicronutrients
            updated.sourceType = localMatch.source
            updated.sourceRef = localMatch.sourceURL ?? localMatch.id
            updated.isCookedDish = (localMatch.category != .packagedBeverage && localMatch.category != .packagedFood && localMatch.source != .openFoodFacts)
        } else {
            updated.name = alternative.name
            if let altProfile = alternative.per100g {
                updated.per100g = altProfile
            }
            updated.matchedFoodID = alternative.referenceFoodID
        }

        updated.confidence = .high
        updated.assumptionNote = "Swapped from \"\(previousName)\" by user."
        updated.alternatives.removeAll { $0.name.lowercased() == alternative.name.lowercased() }
        updated.recalculate()
        draft.items[index] = updated
    }

    private func applyComponentSwap(itemID: String, with replacement: ReferenceFoodItem) {
        guard let index = draft.items.firstIndex(where: { $0.id == itemID }) else { return }
        var updated = draft.items[index]
        let isPackaged = (replacement.source == .openFoodFacts)
            || (replacement.category == .packagedBeverage)
            || (replacement.category == .packagedFood)

        // Preserve item.id so MealLearningService detects the edit-diff and records a CorrectionRule!
        updated.name = replacement.name
        updated.matchedFoodID = replacement.id
        updated.per100g = replacement.per100g
        updated.availableServings = replacement.servings
        updated.hasMicronutrientData = replacement.hasMicronutrients
        updated.sourceType = replacement.source
        updated.sourceRef = replacement.sourceURL ?? replacement.id
        updated.reconciliationNote = replacement.reconciliationNote
        updated.confidence = .high
        updated.isCookedDish = !isPackaged
        if isPackaged {
            updated.oilRichness = .normal
        }
        updated.recalculate()
        draft.items[index] = updated
    }

    private func appendComponent(from food: ReferenceFoodItem) {
        let defaultServing = food.defaultServing
        let isPackaged = (food.source == .openFoodFacts)
            || (food.category == .packagedBeverage)
            || (food.category == .packagedFood)
        let qty = (defaultServing.unit == "g" || defaultServing.unit == "ml") ? defaultServing.grams : 1.0

        let newItem = MealDraftItem(
            name: food.name,
            matchedFoodID: food.id,
            quantity: qty,
            unit: defaultServing.unit,
            gramsEquivalent: defaultServing.grams,
            availableServings: food.servings,
            per100g: food.per100g,
            oilRichness: .normal,
            isCookedDish: !isPackaged,
            hasMicronutrientData: food.hasMicronutrients,
            sourceType: food.source,
            sourceRef: food.sourceURL ?? food.id,
            confidence: .high,
            assumptionNote: "Added manually (\(defaultServing.label)).",
            reconciliationNote: food.reconciliationNote
        )
        draft.items.append(newItem)
    }

    private func removeItem(id: String) {
        draft.items.removeAll { $0.id == id }
        pinnedItemIDs.remove(id)
    }

    private func runQuickFix() async {
        let instruction = quickFixText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !instruction.isEmpty else { return }
        isRefining = true
        refineStatusText = "Applying quick-fix..."
        refineError = nil
        defer { isRefining = false }

        do {
            let refined = try await container.mealAnalyzer.refineDraft(
                draft,
                instruction: instruction,
                profile: container.userProfile,
                onProgress: { update in
                    Task { @MainActor in
                        if let detail = update.detail, !detail.isEmpty {
                            refineStatusText = "\(update.title) (\(detail))"
                        } else {
                            refineStatusText = update.title
                        }
                    }
                }
            )
            draft = refined
            quickFixText = ""
        } catch {
            if !(error is CancellationError) {
                refineError = error.localizedDescription
            }
        }
    }

    private func saveMeal() {
        saveError = nil
        do {
            let outcome = try container.learningService.saveConfirmedMeal(
                initialDraft: initialDraft,
                editedDraft: draft,
                inputText: inputText,
                rawImageData: rawImageData,
                explicitlyPinnedItemIDs: pinnedItemIDs
            )
            container.notifyMealsChanged()
            onSaved(outcome)
            dismiss()
        } catch {
            saveError = error.localizedDescription
        }
    }

    private func quantityStep(for unit: String) -> Double {
        let u = unit.lowercased()
        if u == "g" || u == "gram" || u == "grams" || u == "ml" {
            return 10
        }
        return 0.5
    }

    private func formattedQuantity(_ value: Double) -> String {
        if abs(value.rounded() - value) < 0.05 {
            return "\(Int(value.rounded()))"
        }
        return String(format: "%.1f", value)
    }

    private func macroPill(label: String, grams: Double, color: Color) -> some View {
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

    @ViewBuilder
    private func confidenceBadge(_ level: ConfidenceLevel) -> some View {
        let color: Color = {
            switch level {
            case .high: return .green
            case .medium: return .secondary
            case .low: return .orange
            }
        }()
        Text(level == .low ? "Check portion/item" : level.rawValue.capitalized)
            .font(.caption2.weight(.medium))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(color.opacity(0.14))
            .foregroundStyle(color)
            .clipShape(Capsule())
    }

    @ViewBuilder
    private func microRow(_ label: String, value: Double?, unit: String) -> some View {
        if let value {
            LabeledContent(label, value: String(format: "%.2f %@", value, unit))
                .font(.caption)
        }
    }
}

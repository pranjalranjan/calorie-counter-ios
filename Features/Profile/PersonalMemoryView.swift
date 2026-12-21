import SwiftUI

/// Lets the user inspect, edit, add, and delete their on-device Personal Staples,
/// Learned Correction Rules, and Dietary Classification Overrides.
struct PersonalMemoryView: View {
    @EnvironmentObject private var container: AppContainer

    @State private var staples: [PersonalStaple] = []
    @State private var correctionRules: [CorrectionRule] = []
    @State private var dietClassifications: [DietaryClassificationRecord] = []

    @State private var showAddRuleSheet = false
    @State private var showAddStapleSheet = false
    @State private var showAddDietOverrideSheet = false
    @State private var editingStaple: PersonalStaple?

    var body: some View {
        List {
            // MARK: Personal Staples
            Section {
                if staples.isEmpty {
                    Text("Foods you log 2+ times (or pin with the star icon) automatically appear here with your usual portion size.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(staples) { staple in
                        Button {
                            editingStaple = staple
                        } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                HStack {
                                    Text(staple.canonicalName)
                                        .font(.body.weight(.medium))
                                        .foregroundStyle(.primary)
                                    Spacer()
                                    Text("\(staple.usageCount)×")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(.secondary)
                                }
                                let usualKcal = Int(staple.per100g.scaled(forGrams: staple.defaultGrams).macros.kcal.rounded())
                                Text("Usual: \(Int(staple.defaultGrams.rounded())) g (\(staple.defaultUnit)) • \(usualKcal) kcal • \(staple.usualContext.displayName)")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                    .onDelete(perform: deleteStaples)
                }

                Button {
                    showAddStapleSheet = true
                } label: {
                    Label("Add Personal Staple from Food DB", systemImage: "plus.circle")
                }
            } header: {
                Text("Personal Staples (\(staples.count))")
            } footer: {
                Text("Staples appear in Quick-Log and are prioritized by Gemini before searching generic databases.")
            }

            // MARK: Learned Correction Rules
            Section {
                if correctionRules.isEmpty {
                    Text("When you swap a misclassified food in the Review Sheet (e.g., Tofu → Pea protein chunks), the app remembers it here automatically.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(correctionRules) { rule in
                        VStack(alignment: .leading, spacing: 3) {
                            HStack {
                                Text("\(rule.aiGuessedLabel) → \(rule.userCorrectedLabel)")
                                    .font(.subheadline.weight(.medium))
                                Spacer()
                                Text("\(rule.occurrenceCount)×")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.secondary)
                            }
                            Text(rule.mealContext.displayName)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .onDelete(perform: deleteRules)
                }

                Button {
                    showAddRuleSheet = true
                } label: {
                    Label("Add Custom Disambiguation Rule", systemImage: "plus.circle")
                }
            } header: {
                Text("Learned Corrections (\(correctionRules.count))")
            }

            // MARK: Dietary Classification Cache & Overrides
            Section {
                if dietClassifications.isEmpty {
                    Text("Cached LLM verdicts for unfamiliar dishes/brands and your explicit overrides appear here.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(dietClassifications) { record in
                        VStack(alignment: .leading, spacing: 3) {
                            HStack {
                                Text(record.normalizedName.capitalized)
                                    .font(.subheadline.weight(.medium))
                                Spacer()
                                Text(dietFlagLabel(record.dietFlag))
                                    .font(.caption2.weight(.semibold))
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(record.dietFlag == .nonVeg ? Color.red.opacity(0.14) : Color.green.opacity(0.14))
                                    .foregroundStyle(record.dietFlag == .nonVeg ? .red : .green)
                                    .clipShape(Capsule())
                            }
                            HStack {
                                Text(record.source == .userOverride ? "User Override" : "AI Cached")
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(.secondary)
                                if let reason = record.reason, !reason.isEmpty {
                                    Text("• \(reason)")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                            }
                        }
                    }
                    .onDelete(perform: deleteClassifications)
                }

                Button {
                    showAddDietOverrideSheet = true
                } label: {
                    Label("Add Dietary Override", systemImage: "checkmark.shield")
                }
            } header: {
                Text("Dietary Memory & Overrides (\(dietClassifications.count))")
            }
        }
        .navigationTitle("Personalization & Memory")
        .onAppear { reloadAll() }
        .sheet(isPresented: $showAddStapleSheet) {
            FoodComponentSearchSheet(
                title: "Pin a Personal Staple",
                countryCode: container.userProfile.defaultCountry
            ) { food in
                let serving = food.defaultServing
                let item = MealDraftItem(
                    name: food.name,
                    matchedFoodID: food.id,
                    quantity: (serving.unit == "g" || serving.unit == "ml") ? serving.grams : 1,
                    unit: serving.unit,
                    gramsEquivalent: serving.grams,
                    availableServings: food.servings,
                    per100g: food.per100g,
                    hasMicronutrientData: food.hasMicronutrients,
                    sourceType: food.source
                )
                _ = try? container.learningService.promoteItemToStaple(item, context: .homeCooked)
                container.notifyMealsChanged()
                reloadAll()
            }
        }
        .sheet(item: $editingStaple) { staple in
            EditStapleSheet(staple: staple) { updated in
                try? container.database.upsertPersonalStaple(updated)
                container.notifyMealsChanged()
                reloadAll()
            }
        }
        .sheet(isPresented: $showAddRuleSheet) {
            AddCorrectionRuleSheet { guessed, corrected, context in
                try? container.database.recordCorrection(
                    aiGuessed: guessed,
                    userCorrected: corrected,
                    context: context
                )
                reloadAll()
            }
        }
        .sheet(isPresented: $showAddDietOverrideSheet) {
            AddDietaryOverrideSheet { name, flag, reason in
                try? container.database.saveDietaryClassification(
                    DietaryClassificationRecord(
                        normalizedName: name,
                        dietFlag: flag,
                        source: .userOverride,
                        reason: reason.isEmpty ? "Confirmed by user" : reason
                    )
                )
                reloadAll()
            }
        }
    }

    private func reloadAll() {
        staples = (try? container.database.searchPersonalStaples(query: nil, limit: 100)) ?? []
        correctionRules = (try? container.database.fetchCorrectionRules(limit: 100)) ?? []
        dietClassifications = (try? container.database.fetchDietaryClassifications(limit: 100)) ?? []
    }

    private func deleteStaples(at offsets: IndexSet) {
        for idx in offsets {
            try? container.database.deletePersonalStaple(id: staples[idx].id)
        }
        container.notifyMealsChanged()
        reloadAll()
    }

    private func deleteRules(at offsets: IndexSet) {
        for idx in offsets {
            try? container.database.deleteCorrectionRule(id: correctionRules[idx].id)
        }
        reloadAll()
    }

    private func deleteClassifications(at offsets: IndexSet) {
        for idx in offsets {
            try? container.database.deleteDietaryClassification(normalizedName: dietClassifications[idx].normalizedName)
        }
        reloadAll()
    }

    private func dietFlagLabel(_ flag: DietFlag) -> String {
        switch flag {
        case .vegan: return "Vegan"
        case .vegetarian: return "Vegetarian"
        case .ovoVegetarian: return "Ovo-Veg"
        case .nonVeg: return "Non-Veg"
        }
    }
}

private struct EditStapleSheet: View {
    @State private var staple: PersonalStaple
    @State private var gramsText: String
    @FocusState private var isGramsFocused: Bool
    let onSave: (PersonalStaple) -> Void
    @Environment(\.dismiss) private var dismiss

    init(staple: PersonalStaple, onSave: @escaping (PersonalStaple) -> Void) {
        _staple = State(initialValue: staple)
        _gramsText = State(initialValue: "\(Int(staple.defaultGrams.rounded()))")
        self.onSave = onSave
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Staple Details") {
                    TextField("Name", text: $staple.canonicalName)
                    Picker("Usual Context", selection: $staple.usualContext) {
                        ForEach(MealContext.allCases) { ctx in
                            Text(ctx.displayName).tag(ctx)
                        }
                    }
                    HStack(spacing: 6) {
                        Text("Usual Portion")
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
                            .focused($isGramsFocused)
                            .onChange(of: gramsText) { _, newText in
                                let normalized = newText
                                    .trimmingCharacters(in: .whitespacesAndNewlines)
                                    .replacingOccurrences(of: ",", with: ".")
                                if let parsed = Double(normalized), (5...1500).contains(parsed) {
                                    staple.defaultGrams = parsed
                                }
                            }
                            .onChange(of: isGramsFocused) { _, focused in
                                if !focused {
                                    commitGrams()
                                }
                            }
                        Text("g")
                            .font(.caption)
                            .foregroundStyle(Color.secondary)
                    }
                    TextField("Default Unit (e.g. pack, bowl, g, bottle)", text: $staple.defaultUnit)
                }

                Section("Nutrition Preview") {
                    let scaled = staple.per100g.scaled(forGrams: staple.defaultGrams)
                    LabeledContent("Calories (usual portion)", value: "\(Int(scaled.macros.kcal.rounded())) kcal")
                    LabeledContent("Protein", value: String(format: "%.1f g", scaled.macros.proteinG))
                    LabeledContent("Carbs", value: String(format: "%.1f g", scaled.macros.carbsG))
                    LabeledContent("Fat", value: String(format: "%.1f g", scaled.macros.fatG))
                }
            }
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle("Edit Staple")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        commitGrams()
                        onSave(staple)
                        dismiss()
                    }
                    .disabled(staple.canonicalName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("Done") { isGramsFocused = false }
                }
            }
        }
    }

    private func commitGrams() {
        let normalized = gramsText
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: ",", with: ".")
        if let parsed = Double(normalized) {
            let clamped = min(1500, max(5, parsed))
            staple.defaultGrams = clamped
            gramsText = "\(Int(clamped.rounded()))"
        } else {
            gramsText = "\(Int(staple.defaultGrams.rounded()))"
        }
    }
}

private struct AddCorrectionRuleSheet: View {
    let onAdd: (String, String, MealContext) -> Void
    @Environment(\.dismiss) private var dismiss

    @State private var guessed = ""
    @State private var corrected = ""
    @State private var context: MealContext = .homeCooked

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("When AI guesses (e.g. Tofu)", text: $guessed)
                    TextField("Always prefer (e.g. Pea protein chunks)", text: $corrected)
                    Picker("Meal Context", selection: $context) {
                        ForEach(MealContext.allCases) { ctx in
                            Text(ctx.displayName).tag(ctx)
                        }
                    }
                } footer: {
                    Text("Injected directly into Gemini's system instruction so recurring visual lookalikes are recognized accurately.")
                }
            }
            .navigationTitle("New Disambiguation Rule")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Add") {
                        onAdd(guessed, corrected, context)
                        dismiss()
                    }
                    .disabled(
                        guessed.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                            || corrected.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    )
                }
            }
        }
    }
}

private struct AddDietaryOverrideSheet: View {
    let onAdd: (String, DietFlag, String) -> Void
    @Environment(\.dismiss) private var dismiss

    @State private var foodName = ""
    @State private var flag: DietFlag = .vegan
    @State private var reason = ""

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Brand or dish name (e.g. Green Mountain Chunks)", text: $foodName)
                    Picker("Dietary Classification", selection: $flag) {
                        Text("Vegan (Plant-based)").tag(DietFlag.vegan)
                        Text("Vegetarian (Dairy allowed)").tag(DietFlag.vegetarian)
                        Text("Ovo-Vegetarian (Contains eggs)").tag(DietFlag.ovoVegetarian)
                        Text("Non-Veg (Block for vegetarian)").tag(DietFlag.nonVeg)
                    }
                    TextField("Optional note", text: $reason)
                } footer: {
                    Text("User overrides always take top precedence over automated regexes and LLM verdicts.")
                }
            }
            .navigationTitle("New Dietary Override")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        onAdd(foodName, flag, reason)
                        dismiss()
                    }
                    .disabled(foodName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
    }
}

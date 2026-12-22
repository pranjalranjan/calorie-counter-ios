import SwiftUI
import UIKit

struct ProfileView: View {
    @EnvironmentObject private var container: AppContainer

    @State private var geminiKeyInput: String = ""
    @State private var usdaKeyInput: String = ""
    @State private var keyStatusMessage: String?
    @State private var isTestingGemini = false
    @State private var geminiTestResult: String?
    @State private var showOptionalKeys = false
    @State private var showFastingSheet = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    if let masked = container.keychain.maskedPreview(.geminiAPIKey) {
                        LabeledContent("Gemini Key (Keychain)", value: masked)
                    } else {
                        Text("No Gemini API key saved yet.")
                            .foregroundStyle(.secondary)
                    }

                    SecureField("Paste Gemini API key (AI Studio)", text: $geminiKeyInput)
                        .textContentType(.password)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .submitLabel(.done)
                        .onSubmit { dismissKeyboard() }

                    HStack {
                        Button("Save to Keychain") {
                            saveGeminiKey()
                        }
                        .disabled(geminiKeyInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                        Spacer()

                        if container.hasGeminiKey {
                            Button("Remove", role: .destructive) {
                                dismissKeyboard()
                                try? container.keychain.delete(.geminiAPIKey)
                                container.refreshKeychainState()
                                geminiTestResult = nil
                                keyStatusMessage = "Gemini API key removed from Keychain."
                            }
                        }
                    }

                    if container.hasGeminiKey {
                        Button {
                            dismissKeyboard()
                            Task { await testGemini() }
                        } label: {
                            HStack {
                                Label("Test Gemini Connection", systemImage: "checkmark.seal.fill")
                                Spacer()
                                if isTestingGemini { ProgressView() }
                            }
                        }
                        .disabled(isTestingGemini)
                    }

                    if let keyStatusMessage {
                        Text(keyStatusMessage)
                            .font(.caption)
                            .foregroundStyle(.green)
                    }
                    if let geminiTestResult {
                        Text(geminiTestResult)
                            .font(.caption)
                            .foregroundStyle(geminiTestResult.hasPrefix("Connected") ? .green : .red)
                    }
                } header: {
                    Text("Gemini API Key (iOS Keychain Only)")
                } footer: {
                    Text("Keys are stored exclusively in this iPhone's hardware Keychain and never written to git or cloud storage. Uses your Google AI Pro $10/month AI Studio credits.")
                }

                Section("Dietary Guardrails") {
                    Picker("Diet Mode", selection: profileBinding(\.dietType)) {
                        ForEach(DietaryType.allCases) { mode in
                            Text(mode.displayName).tag(mode)
                        }
                    }
                    Text(container.userProfile.dietType.summaryDescription)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Section("Region & AI Model") {
                    Picker("Default Country", selection: profileBinding(\.defaultCountry)) {
                        Text("Switzerland (CH)").tag("CH")
                        Text("India (IN)").tag("IN")
                        Text("Germany (DE)").tag("DE")
                        Text("Global").tag("WORLD")
                    }

                    Picker("Gemini Model", selection: profileBinding(\.geminiModel)) {
                        ForEach(GeminiModel.allCases) { model in
                            Text(model.displayName).tag(model)
                        }
                    }

                    Picker("Reasoning Effort", selection: profileBinding(\.thinkingLevel)) {
                        ForEach(GeminiThinkingLevel.userSelectableCases) { level in
                            Text(level.displayName).tag(level)
                        }
                    }

                    Text("Low or Medium uses 3–5× fewer thinking tokens than High while staying accurate for meal photos. Follow-up tool steps & web lookups automatically stay on Low.")
                        .font(.caption2)
                        .foregroundStyle(Color.secondary)

                    NavigationLink {
                        SavedPlacesView()
                    } label: {
                        Label("Saved Places (Home & Office)", systemImage: "mappin.and.ellipse")
                    }

                    NavigationLink {
                        PersonalMemoryView()
                    } label: {
                        Label("Personal Staples & Learned Rules", systemImage: "brain.head.profile")
                    }

                    NavigationLink {
                        AppleHealthSyncGuideView()
                    } label: {
                        Label("Steps & Apple Health Sync", systemImage: "flame.fill")
                    }

                    Button {
                        showFastingSheet = true
                    } label: {
                        HStack {
                            Label("Fasting Schedule & Reminders", systemImage: "moon.stars.fill")
                                .foregroundStyle(Color.primary)
                            Spacer()
                            Text(container.userProfile.fastingSettings.planDisplayName)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(Color.secondary)
                            Image(systemName: "chevron.right")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(Color.secondary.opacity(0.6))
                        }
                    }
                }

                Section("BMR & Daily Deficit Targets") {
                    Picker("Sex (for BMR)", selection: profileBinding(\.sexForBMR)) {
                        ForEach(BiologicalSexForBMR.allCases) { sex in
                            Text(sex.displayName).tag(sex)
                        }
                    }
                    Picker("Birth Year", selection: profileBinding(\.birthYear)) {
                        ForEach((1940...2012).reversed(), id: \.self) { year in
                            Text(verbatim: "\(year)").tag(year)
                        }
                    }
                    ProfileDoubleRow(
                        title: "Height",
                        unit: "cm",
                        value: profileBinding(\.heightCm),
                        range: 120...230,
                        decimals: 0
                    )
                    ProfileDoubleRow(
                        title: "Current Weight",
                        unit: "kg",
                        value: profileBinding(\.currentWeightKg),
                        range: 25...250,
                        decimals: 1
                    )
                    ProfileDoubleRow(
                        title: "Target Weight",
                        unit: "kg",
                        value: profileBinding(\.targetWeightKg),
                        range: 25...250,
                        decimals: 1
                    )
                    ProfileDoubleRow(
                        title: "Baseline Active Burn",
                        unit: "kcal",
                        value: profileBinding(\.defaultActiveKcal),
                        range: 0...2500,
                        decimals: 0
                    )
                    ProfileDoubleRow(
                        title: "Daily Deficit Goal",
                        unit: "kcal",
                        value: profileBinding(\.targetDailyDeficitKcal),
                        range: 0...1500,
                        decimals: 0
                    )
                    ProfileDoubleRow(
                        title: "Protein Target",
                        unit: "g",
                        value: profileBinding(\.dailyProteinTargetG),
                        range: 30...300,
                        decimals: 0
                    )
                }

                Section {
                    ProfileDoubleRow(
                        title: "Katori Volume",
                        unit: "ml",
                        value: profileBinding(\.dishwareCalibration.katoriMl),
                        range: 60...400,
                        decimals: 0
                    )
                    ProfileDoubleRow(
                        title: "Dinner Plate",
                        unit: "cm",
                        value: profileBinding(\.dishwareCalibration.plateDiameterCm),
                        range: 18...35,
                        decimals: 0
                    )
                    ProfileDoubleRow(
                        title: "Homemade Roti",
                        unit: "g",
                        value: profileBinding(\.dishwareCalibration.rotiDefaultGrams),
                        range: 20...80,
                        decimals: 0
                    )
                } header: {
                    Text("Home Dishware Calibration")
                } footer: {
                    Text("Tap any number to type directly. Calibrates visual scale anchors and deterministic katori/roti gram conversions to your actual kitchenware.")
                }

                Section("Bundled Reference Nutrition DB") {
                    if let stats = container.referenceStats {
                        LabeledContent("Total Foods", value: "\(stats.totalItems)")
                        LabeledContent("Indian INDB Recipes", value: "\(stats.indbCount)")
                        LabeledContent("Swiss FSVO Foods", value: "\(stats.swissFSVOCount)")
                        LabeledContent("Curated Staples", value: "\(stats.curatedCount)")
                        Text(stats.attributions)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    } else {
                        Text("Bundled nutrition_reference.sqlite not found in app resources.")
                            .foregroundStyle(.red)
                    }
                }

                Section("Advanced / Optional") {
                    DisclosureGroup("Optional USDA FoodData Central Key", isExpanded: $showOptionalKeys) {
                        Text("Not required. USDA fallback lookups automatically use USDA's free built-in DEMO_KEY unless you choose to add your own higher-rate-limit key.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        if let masked = container.keychain.maskedPreview(.usdaAPIKey) {
                            LabeledContent("Saved Key", value: masked)
                        }
                        SecureField("Optional USDA FDC key", text: $usdaKeyInput)
                            .autocorrectionDisabled()
                            .textInputAutocapitalization(.never)
                            .submitLabel(.done)
                            .onSubmit { dismissKeyboard() }
                        Button("Save Optional USDA Key") {
                            dismissKeyboard()
                            do {
                                try container.keychain.save(usdaKeyInput, for: .usdaAPIKey)
                                usdaKeyInput = ""
                                container.refreshKeychainState()
                                keyStatusMessage = "Saved optional USDA key to Keychain."
                            } catch {
                                keyStatusMessage = error.localizedDescription
                            }
                        }
                        .disabled(usdaKeyInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
            }
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle("Profile & Security")
            .toolbar {
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("Done") { dismissKeyboard() }
                }
            }
            .sheet(isPresented: $showFastingSheet) {
                FastingDetailSheet {
                    container.notifyMealsChanged()
                }
            }
        }
    }

    private func dismissKeyboard() {
        UIApplication.shared.sendAction(
            #selector(UIResponder.resignFirstResponder),
            to: nil,
            from: nil,
            for: nil
        )
    }

    private func profileBinding<T>(_ keyPath: WritableKeyPath<UserProfile, T>) -> Binding<T> {
        Binding(
            get: { container.userProfile[keyPath: keyPath] },
            set: { newValue in
                var copy = container.userProfile
                copy[keyPath: keyPath] = newValue
                container.saveProfile(copy)
            }
        )
    }

    private func saveGeminiKey() {
        dismissKeyboard()
        do {
            try container.keychain.save(geminiKeyInput, for: .geminiAPIKey)
            geminiKeyInput = ""
            container.refreshKeychainState()
            geminiTestResult = nil
            keyStatusMessage = "Gemini API key saved securely to iOS Keychain."
        } catch {
            keyStatusMessage = error.localizedDescription
        }
    }

    private func testGemini() async {
        isTestingGemini = true
        geminiTestResult = nil
        defer { isTestingGemini = false }
        do {
            let reply = try await container.gemini.testConnection(model: container.userProfile.geminiModel)
            geminiTestResult = "Connected (\(container.userProfile.geminiModel.rawValue)): \(reply)"
        } catch {
            geminiTestResult = error.localizedDescription
        }
    }
}

private struct ProfileDoubleRow: View {
    let title: String
    let unit: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    let decimals: Int

    @State private var text: String
    @FocusState private var isFocused: Bool

    init(title: String, unit: String, value: Binding<Double>, range: ClosedRange<Double>, decimals: Int) {
        self.title = title
        self.unit = unit
        self._value = value
        self.range = range
        self.decimals = decimals
        _text = State(initialValue: Self.format(value.wrappedValue, decimals: decimals))
    }

    var body: some View {
        HStack(spacing: 6) {
            Text(title)
            Spacer()
            TextField("", text: $text)
                .keyboardType(decimals > 0 ? .decimalPad : .numberPad)
                .multilineTextAlignment(.trailing)
                .monospacedDigit()
                .frame(width: 82)
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(Color(.tertiarySystemFill))
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .focused($isFocused)
                .onChange(of: text) { _, newText in
                    let normalized = newText
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                        .replacingOccurrences(of: ",", with: ".")
                    if let parsed = Double(normalized), range.contains(parsed) {
                        value = parsed
                    }
                }
                .onChange(of: isFocused) { _, focused in
                    if !focused {
                        let normalized = text
                            .trimmingCharacters(in: .whitespacesAndNewlines)
                            .replacingOccurrences(of: ",", with: ".")
                        if let parsed = Double(normalized) {
                            let clamped = min(range.upperBound, max(range.lowerBound, parsed))
                            value = clamped
                            text = Self.format(clamped, decimals: decimals)
                        } else {
                            text = Self.format(value, decimals: decimals)
                        }
                    }
                }
                .onChange(of: value) { _, updated in
                    if !isFocused {
                        text = Self.format(updated, decimals: decimals)
                    }
                }

            if !unit.isEmpty {
                Text(unit)
                    .font(.caption)
                    .foregroundStyle(Color.secondary)
                    .frame(width: 30, alignment: .leading)
            }
        }
    }

    private static func format(_ val: Double, decimals: Int) -> String {
        decimals > 0 ? String(format: "%.\(decimals)f", val) : "\(Int(val.rounded()))"
    }
}

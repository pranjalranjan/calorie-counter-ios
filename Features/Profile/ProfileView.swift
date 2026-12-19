import SwiftUI

struct ProfileView: View {
    @EnvironmentObject private var container: AppContainer

    @State private var geminiKeyInput: String = ""
    @State private var usdaKeyInput: String = ""
    @State private var keyStatusMessage: String?
    @State private var isTestingGemini = false
    @State private var geminiTestResult: String?
    @State private var showOptionalKeys = false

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

                    HStack {
                        Button("Save to Keychain") {
                            saveGeminiKey()
                        }
                        .disabled(geminiKeyInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                        Spacer()

                        if container.hasGeminiKey {
                            Button("Remove", role: .destructive) {
                                try? container.keychain.delete(.geminiAPIKey)
                                container.refreshKeychainState()
                                geminiTestResult = nil
                                keyStatusMessage = "Gemini API key removed from Keychain."
                            }
                        }
                    }

                    if container.hasGeminiKey {
                        Button {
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
                }

                Section("BMR & Daily Deficit Targets") {
                    Picker("Sex (for BMR)", selection: profileBinding(\.sexForBMR)) {
                        ForEach(BiologicalSexForBMR.allCases) { sex in
                            Text(sex.displayName).tag(sex)
                        }
                    }
                    Stepper("Birth Year: \(container.userProfile.birthYear)", value: profileBinding(\.birthYear), in: 1940...2012)
                    Stepper("Height: \(Int(container.userProfile.heightCm.rounded())) cm", value: profileBinding(\.heightCm), in: 130...220, step: 1)
                    Stepper("Weight: \(String(format: "%.1f", container.userProfile.currentWeightKg)) kg", value: profileBinding(\.currentWeightKg), in: 35...180, step: 0.5)
                    Stepper("Target Weight: \(String(format: "%.1f", container.userProfile.targetWeightKg)) kg", value: profileBinding(\.targetWeightKg), in: 35...180, step: 0.5)
                    Stepper("Baseline Active Burn: \(Int(container.userProfile.defaultActiveKcal.rounded())) kcal", value: profileBinding(\.defaultActiveKcal), in: 0...1500, step: 25)
                    Stepper("Daily Deficit Goal: \(Int(container.userProfile.targetDailyDeficitKcal.rounded())) kcal", value: profileBinding(\.targetDailyDeficitKcal), in: 0...1000, step: 50)
                    Stepper("Protein Target: \(Int(container.userProfile.dailyProteinTargetG.rounded())) g", value: profileBinding(\.dailyProteinTargetG), in: 40...250, step: 5)
                }

                Section {
                    Stepper(
                        "Katori Volume: \(Int(container.userProfile.dishwareCalibration.katoriMl.rounded())) ml",
                        value: profileBinding(\.dishwareCalibration.katoriMl),
                        in: 80...300,
                        step: 10
                    )
                    Stepper(
                        "Dinner Plate: \(Int(container.userProfile.dishwareCalibration.plateDiameterCm.rounded())) cm",
                        value: profileBinding(\.dishwareCalibration.plateDiameterCm),
                        in: 20...32,
                        step: 1
                    )
                    Stepper(
                        "Homemade Roti: \(Int(container.userProfile.dishwareCalibration.rotiDefaultGrams.rounded())) g",
                        value: profileBinding(\.dishwareCalibration.rotiDefaultGrams),
                        in: 25...60,
                        step: 5
                    )
                } header: {
                    Text("Home Dishware Calibration")
                } footer: {
                    Text("Calibrates Gemini's visual scale anchors and deterministic katori/roti gram conversions to your actual kitchenware.")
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
                        Button("Save Optional USDA Key") {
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
            .navigationTitle("Profile & Security")
        }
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

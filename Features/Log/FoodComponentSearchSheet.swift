import SwiftUI

/// Reusable nutrition search sheet for swapping an existing meal component or adding a new one
/// using Personal Staples, the bundled INDB + Swiss FSVO DB, Open Food Facts, USDA, or Gemini Search Grounding.
struct FoodComponentSearchSheet: View {
    let title: String
    let initialQuery: String
    let countryCode: String
    let onSelect: (ReferenceFoodItem) -> Void

    @EnvironmentObject private var container: AppContainer
    @Environment(\.dismiss) private var dismiss

    @State private var query: String
    @State private var staples: [PersonalStaple] = []
    @State private var localResults: [ReferenceFoodItem] = []
    @State private var onlineResults: [ReferenceFoodItem] = []
    @State private var isSearchingOnline = false
    @State private var statusMessage: String?

    init(
        title: String,
        initialQuery: String = "",
        countryCode: String = AppConfig.Defaults.country,
        onSelect: @escaping (ReferenceFoodItem) -> Void
    ) {
        self.title = title
        self.initialQuery = initialQuery
        self.countryCode = countryCode
        self.onSelect = onSelect
        _query = State(initialValue: initialQuery)
    }

    var body: some View {
        NavigationStack {
            List {
                if query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !staples.isEmpty {
                    Section("Your Personal Staples") {
                        ForEach(staples) { staple in
                            Button {
                                onSelect(Self.referenceItem(from: staple, country: countryCode))
                                dismiss()
                            } label: {
                                VStack(alignment: .leading, spacing: 3) {
                                    HStack {
                                        Text(staple.canonicalName)
                                            .font(.body.weight(.medium))
                                            .foregroundStyle(.primary)
                                        Spacer()
                                        Text("\(Int(staple.per100g.macros.kcal.rounded())) kcal/100g")
                                            .font(.caption.weight(.semibold))
                                            .foregroundStyle(.secondary)
                                    }
                                    Text("Usual: \(Int(staple.defaultGrams.rounded())) g (\(staple.defaultUnit)) • Used \(staple.usageCount)×")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }

                if !localResults.isEmpty {
                    Section("On-Device DB (Staples + INDB + Swiss FSVO)") {
                        ForEach(localResults) { item in
                            resultRow(item)
                        }
                    }
                }

                let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty {
                    Section("Online Grounded Lookup") {
                        Button {
                            Task { await runOnlineSearch(includeWebGrounding: false) }
                        } label: {
                            HStack {
                                Label("Search Open Food Facts & USDA (\(countryCode))", systemImage: "globe")
                                Spacer()
                                if isSearchingOnline { ProgressView() }
                            }
                        }
                        .disabled(isSearchingOnline)

                        if container.hasGeminiKey {
                            Button {
                                Task { await runOnlineSearch(includeWebGrounding: true) }
                            } label: {
                                HStack {
                                    Label("Verify with Gemini Google Search", systemImage: "sparkles")
                                    Spacer()
                                    if isSearchingOnline { ProgressView() }
                                }
                            }
                            .disabled(isSearchingOnline)
                        }

                        if let statusMessage {
                            Text(statusMessage)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }

                        ForEach(onlineResults) { item in
                            resultRow(item)
                        }
                    }
                }
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search pea protein, dal, ChariTea, roti...")
            .onAppear {
                staples = (try? container.database.searchPersonalStaples(query: nil, limit: 12)) ?? []
                runLocalSearch()
            }
            .onChange(of: query) { _, _ in
                runLocalSearch()
                onlineResults = []
                statusMessage = nil
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
        }
    }

    private func resultRow(_ item: ReferenceFoodItem) -> some View {
        Button {
            onSelect(item)
            dismiss()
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
                        .background(Color.accentColor.opacity(0.14))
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
            country: countryCode,
            dietType: container.userProfile.dietType,
            limit: 15
        )) ?? []
    }

    private func runOnlineSearch(includeWebGrounding: Bool) async {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        isSearchingOnline = true
        statusMessage = nil
        defer { isSearchingOnline = false }

        let hits = await container.nutritionLookup.searchOnline(
            query: trimmed,
            country: countryCode,
            dietType: container.userProfile.dietType,
            includeWebGrounding: includeWebGrounding,
            geminiModel: container.userProfile.geminiModel,
            thinkingLevel: container.userProfile.thinkingLevel
        )
        onlineResults = hits
        if hits.isEmpty {
            statusMessage = "No vegetarian-safe online matches found for \"\(trimmed)\"."
        }
    }

    static func referenceItem(from staple: PersonalStaple, country: String) -> ReferenceFoodItem {
        ReferenceFoodItem(
            id: "staple:\(staple.id)",
            source: .personalStaple,
            name: staple.canonicalName,
            aliases: staple.aliases.joined(separator: ", "),
            category: .personalStaple,
            categoryDetail: staple.usualContext.displayName,
            country: country,
            dietFlag: .vegetarian,
            per100g: staple.per100g,
            servings: [
                ServingSize(
                    label: "Usual (\(Int(staple.defaultGrams.rounded())) g)",
                    unit: staple.defaultUnit,
                    grams: staple.defaultGrams
                ),
                ServingSize(label: "100 g", unit: "g", grams: 100)
            ],
            hasMicronutrients: staple.hasMicronutrients,
            confidence: .high
        )
    }
}

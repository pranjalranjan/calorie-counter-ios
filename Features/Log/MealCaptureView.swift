import PhotosUI
import SwiftUI
import UIKit

/// Main "Log" tab: multimodal meal composer supporting Camera photos, Photo Library (preserving EXIF GPS),
/// natural-language descriptions, automatic 1-tap editable Location Context, Quick-Log Personal Staples,
/// and direct offline Food DB lookup.
struct MealCaptureView: View {
    @EnvironmentObject private var container: AppContainer
    let onGoToProfile: () -> Void

    @State private var inputText: String = ""
    @State private var selectedPhotoItem: PhotosPickerItem?
    @State private var rawImageData: Data?
    @State private var previewImage: UIImage?
    @State private var detectedEXIFLabel: String?

    @State private var locationContext: ResolvedMealLocation = ResolvedMealLocation(mealContext: .homeCooked)
    @State private var isResolvingLocation = false
    @State private var isEditingContext = false

    @State private var quickStaples: [PersonalStaple] = []
    @State private var isAnalyzing = false
    @State private var analysisError: String?
    @State private var lastSaveBanner: String?

    @State private var showCamera = false
    @State private var showFoodExplorer = false
    @State private var showManualAddSheet = false
    @State private var activeReviewSession: ReviewSession?

    private struct ReviewSession: Identifiable {
        let id = UUID()
        let draft: MealDraft
        let inputText: String?
        let rawImageData: Data?
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if let lastSaveBanner {
                        saveBannerView(lastSaveBanner)
                    }

                    if !container.hasGeminiKey {
                        missingKeyCard
                    }

                    locationContextBar
                    photoComposerCard
                    textComposerCard
                    analyzeButtonsSection

                    if !quickStaples.isEmpty {
                        quickStaplesSection
                    }
                }
                .padding()
            }
            .navigationTitle("Log Meal")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        showFoodExplorer = true
                    } label: {
                        Label("Food DB", systemImage: "magnifyingglass")
                    }
                }
            }
            .onAppear {
                reloadQuickStaples()
                Task { await refreshLocationContext(photoData: rawImageData) }
            }
            .onChange(of: container.mealDataVersion) { _, _ in
                reloadQuickStaples()
            }
            .onChange(of: selectedPhotoItem) { _, newItem in
                guard let newItem else { return }
                Task { await loadPickedPhoto(newItem) }
            }
            .sheet(isPresented: $showCamera) {
                CameraPickerView { capturedData in
                    guard let capturedData else { return }
                    Task { await attachPhotoData(capturedData) }
                }
            }
            .sheet(isPresented: $showFoodExplorer) {
                NutritionExplorerView()
            }
            .sheet(isPresented: $showManualAddSheet) {
                FoodComponentSearchSheet(
                    title: "Quick Log From Food DB",
                    initialQuery: inputText,
                    countryCode: locationContext.countryCode
                ) { food in
                    openManualReview(with: food)
                }
            }
            .sheet(item: $activeReviewSession) { session in
                MealReviewSheet(
                    initialDraft: session.draft,
                    inputText: session.inputText,
                    rawImageData: session.rawImageData
                ) { outcome in
                    lastSaveBanner = outcome.toastSummary
                    clearComposer()
                    reloadQuickStaples()
                }
            }
        }
    }

    // MARK: - Banners & Location Pill

    private func saveBannerView(_ message: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(.green)
            Text(message)
                .font(.subheadline.weight(.medium))
            Spacer()
            Button {
                lastSaveBanner = nil
            } label: {
                Image(systemName: "xmark")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(12)
        .background(Color.green.opacity(0.12))
        .clipShape(RoundedRectangle(cornerRadius: 12))
    }

    private var missingKeyCard: some View {
        Button(action: onGoToProfile) {
            HStack(spacing: 12) {
                Image(systemName: "key.fill")
                    .foregroundStyle(.orange)
                    .font(.title3)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Add Gemini API Key to Enable AI Analysis")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                    Text("Stored strictly in iOS Keychain. You can still log manually from the 2,020 bundled foods below.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.leading)
                }
                Spacer()
                Image(systemName: "chevron.right")
                    .foregroundStyle(.secondary)
            }
            .padding(12)
            .background(Color.orange.opacity(0.12))
            .clipShape(RoundedRectangle(cornerRadius: 12))
        }
        .buttonStyle(.plain)
    }

    private var locationContextBar: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Button {
                    withAnimation { isEditingContext.toggle() }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: locationContext.mealContext.systemImage)
                        Text(locationContext.mealContext.displayName)
                            .fontWeight(.semibold)
                        if let place = locationContext.venueName ?? locationContext.placeLabel, !place.isEmpty {
                            Text("• \(place)")
                                .lineLimit(1)
                        }
                        Text("(\(locationContext.countryCode))")
                            .foregroundStyle(.secondary)
                        Image(systemName: isEditingContext ? "chevron.up" : "chevron.down")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    .font(.caption)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .background(Color.accentColor.opacity(0.12))
                    .foregroundStyle(Color.accentColor)
                    .clipShape(Capsule())
                }
                .buttonStyle(.plain)

                Spacer()

                Button {
                    Task { await refreshLocationContext(photoData: rawImageData) }
                } label: {
                    if isResolvingLocation {
                        ProgressView()
                            .controlSize(.small)
                    } else {
                        Image(systemName: "location.circle")
                            .font(.title3)
                            .foregroundStyle(.secondary)
                    }
                }
                .accessibilityLabel("Refresh location context")
            }

            if isEditingContext {
                VStack(alignment: .leading, spacing: 8) {
                    Picker("Meal Setting", selection: $locationContext.mealContext) {
                        ForEach(MealContext.allCases) { ctx in
                            Text(ctx.displayName).tag(ctx)
                        }
                    }
                    .pickerStyle(.segmented)

                    HStack {
                        Text("Region / Market:")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Picker("Region", selection: $locationContext.countryCode) {
                            Text("Switzerland (CH)").tag("CH")
                            Text("India (IN)").tag("IN")
                            Text("Germany (DE)").tag("DE")
                            Text("Global").tag("WORLD")
                        }
                        .pickerStyle(.menu)
                        Spacer()
                    }
                }
                .padding(10)
                .background(Color(.secondarySystemGroupedBackground))
                .clipShape(RoundedRectangle(cornerRadius: 12))
            }
        }
    }

    // MARK: - Photo & Text Composer

    private var photoComposerCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let previewImage {
                ZStack(alignment: .topTrailing) {
                    Image(uiImage: previewImage)
                        .resizable()
                        .scaledToFill()
                        .frame(maxWidth: .infinity)
                        .frame(height: 210)
                        .clipShape(RoundedRectangle(cornerRadius: 14))

                    Button {
                        clearPhoto()
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.title2)
                            .symbolRenderingMode(.palette)
                            .foregroundStyle(.white, Color.black.opacity(0.65))
                            .padding(8)
                    }
                }

                if let detectedEXIFLabel {
                    Label(detectedEXIFLabel, systemImage: "mappin.and.ellipse")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            HStack(spacing: 10) {
                Button {
                    showCamera = true
                } label: {
                    Label("Camera", systemImage: "camera.fill")
                        .font(.subheadline.weight(.medium))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                }
                .buttonStyle(.bordered)
                .disabled(!UIImagePickerController.isSourceTypeAvailable(.camera))

                PhotosPicker(selection: $selectedPhotoItem, matching: .images) {
                    Label(previewImage == nil ? "Photo Library" : "Change Photo", systemImage: "photo.on.rectangle")
                        .font(.subheadline.weight(.medium))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                }
                .buttonStyle(.bordered)
            }
        }
    }

    private var textComposerCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("What did you eat? (optional if photo attached)")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)

            TextField(
                "e.g. 2 rotis, 1 katori dal tadka, pea protein chunks, ChariTea red bottle",
                text: $inputText,
                axis: .vertical
            )
            .lineLimit(3...6)
            .padding(12)
            .background(Color(.secondarySystemGroupedBackground))
            .clipShape(RoundedRectangle(cornerRadius: 12))

            if inputText.isEmpty && rawImageData == nil {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach([
                            "ChariTea red bottle",
                            "2 rotis and 1 katori dal tadka",
                            "160g pea protein chunks with rice",
                            "Butter croissant and oat latte"
                        ], id: \.self) { sample in
                            Button(sample) {
                                inputText = sample
                            }
                            .font(.caption)
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }
                    }
                }
            }
        }
    }

    private var analyzeButtonsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            let canAnalyze = (!inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || rawImageData != nil)
                && container.hasGeminiKey
                && !isAnalyzing

            Button {
                Task { await analyzeMeal() }
            } label: {
                HStack(spacing: 8) {
                    if isAnalyzing {
                        ProgressView()
                            .tint(.white)
                        Text("Analyzing with \(container.userProfile.geminiModel.rawValue)...")
                    } else {
                        Image(systemName: "sparkles")
                        Text("Analyze Meal with Gemini")
                            .fontWeight(.semibold)
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 13)
            }
            .buttonStyle(.borderedProminent)
            .disabled(!canAnalyze)

            HStack {
                Text("\(container.userProfile.geminiModel.rawValue) • \(container.userProfile.thinkingLevel.displayName) • \(container.userProfile.dietType.displayName)")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Spacer()
            }

            Button {
                showManualAddSheet = true
            } label: {
                Label("Log Manually from Offline DB (0 API calls)", systemImage: "list.bullet.rectangle")
                    .font(.subheadline.weight(.medium))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 9)
            }
            .buttonStyle(.bordered)

            if let analysisError {
                Text(analysisError)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.red.opacity(0.08))
                    .clipShape(RoundedRectangle(cornerRadius: 10))
            }
        }
    }

    // MARK: - Quick-Log Personal Staples

    private var quickStaplesSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Quick-Log Your Personal Staples")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    ForEach(quickStaples) { staple in
                        Button {
                            openStapleQuickReview(staple)
                        } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(staple.canonicalName)
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)
                                let usualKcal = Int(staple.per100g.scaled(forGrams: staple.defaultGrams).macros.kcal.rounded())
                                Text("\(Int(staple.defaultGrams.rounded())) g • \(usualKcal) kcal")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 9)
                            .background(Color(.secondarySystemGroupedBackground))
                            .clipShape(RoundedRectangle(cornerRadius: 12))
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    // MARK: - Logic

    private func reloadQuickStaples() {
        quickStaples = (try? container.database.searchPersonalStaples(
            query: nil,
            limit: AppConfig.Memory.maxQuickLogStaples
        )) ?? []
    }

    private func loadPickedPhoto(_ item: PhotosPickerItem) async {
        if let data = try? await item.loadTransferable(type: Data.self) {
            await attachPhotoData(data)
        }
    }

    private func attachPhotoData(_ data: Data) async {
        rawImageData = data
        previewImage = UIImage(data: data)
        analysisError = nil

        let meta = PhotoMetadataExtractor.extractMetadata(from: data)
        var labelParts: [String] = []
        if meta.coordinate != nil {
            labelParts.append("Photo EXIF GPS detected")
        }
        if let captured = meta.capturedAt {
            labelParts.append(captured.formatted(date: .abbreviated, time: .shortened))
        }
        detectedEXIFLabel = labelParts.isEmpty ? nil : labelParts.joined(separator: " • ")

        await refreshLocationContext(photoData: data)
    }

    private func clearPhoto() {
        rawImageData = nil
        previewImage = nil
        selectedPhotoItem = nil
        detectedEXIFLabel = nil
    }

    private func clearComposer() {
        inputText = ""
        clearPhoto()
        analysisError = nil
    }

    private func refreshLocationContext(photoData: Data?) async {
        isResolvingLocation = true
        defer { isResolvingLocation = false }

        let savedPlaces = (try? container.database.fetchSavedPlaces()) ?? []
        let resolved = await container.locationService.resolveContext(
            forPhotoData: photoData,
            fallbackCountry: container.userProfile.defaultCountry,
            savedPlaces: savedPlaces,
            useLiveGPSIfNoEXIF: true
        )
        locationContext = resolved
    }

    private func analyzeMeal() async {
        isAnalyzing = true
        analysisError = nil
        lastSaveBanner = nil
        defer { isAnalyzing = false }

        do {
            let draft = try await container.mealAnalyzer.analyzeMeal(
                MealAnalysisRequest(
                    inputText: inputText,
                    rawImageData: rawImageData,
                    locationContext: locationContext,
                    profile: container.userProfile
                )
            )
            activeReviewSession = ReviewSession(
                draft: draft,
                inputText: inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : inputText,
                rawImageData: rawImageData
            )
        } catch {
            analysisError = error.localizedDescription
        }
    }

    private func openManualReview(with food: ReferenceFoodItem) {
        let serving = food.defaultServing
        let isPackaged = (food.source == .openFoodFacts)
            || (food.category == .packagedBeverage)
            || (food.category == .packagedFood)
        let qty = (serving.unit == "g" || serving.unit == "ml") ? serving.grams : 1.0

        let item = MealDraftItem(
            name: food.name,
            matchedFoodID: food.id,
            quantity: qty,
            unit: serving.unit,
            gramsEquivalent: serving.grams,
            availableServings: food.servings,
            per100g: food.per100g,
            oilRichness: .normal,
            isCookedDish: !isPackaged,
            hasMicronutrientData: food.hasMicronutrients,
            sourceType: food.source,
            sourceRef: food.sourceURL ?? food.id,
            confidence: .high,
            assumptionNote: "Selected directly from verified database (\(serving.label)).",
            reconciliationNote: food.reconciliationNote
        )
        let draft = MealDraft(
            summary: food.name,
            mealContext: isPackaged ? .packaged : locationContext.mealContext,
            venueName: locationContext.venueName,
            locationCountry: locationContext.countryCode,
            capturedAt: Date(),
            items: [item]
        )
        activeReviewSession = ReviewSession(draft: draft, inputText: food.name, rawImageData: nil)
    }

    private func openStapleQuickReview(_ staple: PersonalStaple) {
        let item = MealDraftItem(
            name: staple.canonicalName,
            matchedFoodID: "staple:\(staple.id)",
            quantity: staple.defaultQuantity,
            unit: staple.defaultUnit,
            gramsEquivalent: staple.defaultGrams,
            availableServings: [
                ServingSize(
                    label: "Usual (\(Int(staple.defaultGrams.rounded())) g)",
                    unit: staple.defaultUnit,
                    grams: staple.defaultGrams
                ),
                ServingSize(label: "100 g", unit: "g", grams: 100)
            ],
            per100g: staple.per100g,
            oilRichness: .normal,
            isCookedDish: staple.usualContext != .packaged,
            hasMicronutrientData: staple.hasMicronutrients,
            sourceType: .personalStaple,
            sourceRef: "staple:\(staple.id)",
            confidence: .high,
            assumptionNote: "Your usual Personal Staple portion (logged \(staple.usageCount)×)."
        )
        let draft = MealDraft(
            summary: staple.canonicalName,
            mealContext: staple.usualContext,
            venueName: locationContext.venueName,
            locationCountry: locationContext.countryCode,
            capturedAt: Date(),
            items: [item]
        )
        activeReviewSession = ReviewSession(draft: draft, inputText: staple.canonicalName, rawImageData: nil)
    }
}

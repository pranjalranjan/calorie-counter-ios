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
    @State private var hasManualContextOverride = false
    @State private var hasManualCountryOverride = false

    @State private var quickStaples: [PersonalStaple] = []
    @State private var isAnalyzing = false
    @State private var analysisStartedAt: Date = Date()
    @State private var analysisProgress: MealAnalysisProgress?
    @State private var recentActivity: [String] = []
    @State private var analysisTask: Task<Void, Never>?
    @State private var activeAnalysisID: UUID?
    @State private var analysisError: String?
    @State private var lastSaveBanner: String?

    @State private var showCamera = false
    @State private var showFoodExplorer = false
    @State private var activeReviewSession: ReviewSession?
    @FocusState private var isComposerFocused: Bool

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
                        .zIndex(2)
                    photoComposerCard
                        .zIndex(1)
                    textComposerCard
                    analyzeButtonsSection

                    if !quickStaples.isEmpty {
                        quickStaplesSection
                    }
                }
                .padding()
            }
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle("Log Meal")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        dismissKeyboard()
                        showFoodExplorer = true
                    } label: {
                        Label("Food DB", systemImage: "magnifyingglass")
                    }
                }
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("Done") { dismissKeyboard() }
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
                    Text("Stored strictly in iOS Keychain. Saved meals and Personal Staples still work offline.")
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
                    dismissKeyboard()
                    withAnimation(.easeInOut(duration: 0.2)) {
                        isEditingContext.toggle()
                    }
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
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)

                Spacer()

                Button {
                    dismissKeyboard()
                    Task { await refreshLocationContext(photoData: rawImageData, forceResetOverrides: true) }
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
                .buttonStyle(.plain)
                .accessibilityLabel("Refresh location context")
            }

            if isEditingContext {
                VStack(alignment: .leading, spacing: 8) {
                    Picker(
                        "Meal Setting",
                        selection: Binding(
                            get: { locationContext.mealContext },
                            set: { newContext in
                                hasManualContextOverride = true
                                if locationContext.mealContext != newContext {
                                    locationContext.mealContext = newContext
                                    locationContext.venueName = nil
                                    locationContext.placeLabel = nil
                                }
                            }
                        )
                    ) {
                        ForEach(MealContext.allCases) { ctx in
                            Text(shortContextLabel(for: ctx)).tag(ctx)
                        }
                    }
                    .pickerStyle(.segmented)

                    HStack {
                        Text("Region / Market:")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Picker(
                            "Region",
                            selection: Binding(
                                get: { locationContext.countryCode },
                                set: { newCountry in
                                    hasManualCountryOverride = true
                                    locationContext.countryCode = newCountry
                                }
                            )
                        ) {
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

    private func shortContextLabel(for context: MealContext) -> String {
        switch context {
        case .homeCooked: return "Home"
        case .officeCafeteria: return "Office"
        case .restaurant: return "Restaurant"
        case .packaged: return "Packaged"
        }
    }

    // MARK: - Photo & Text Composer

    private var photoComposerCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let previewImage {
                ZStack(alignment: .topTrailing) {
                    Color.clear
                        .frame(maxWidth: .infinity)
                        .frame(height: 210)
                        .overlay {
                            Image(uiImage: previewImage)
                                .resizable()
                                .scaledToFill()
                                .allowsHitTesting(false)
                        }
                        .clipped()
                        .clipShape(RoundedRectangle(cornerRadius: 14))
                        .contentShape(RoundedRectangle(cornerRadius: 14))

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
                    dismissKeyboard()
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
            .focused($isComposerFocused)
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
                                dismissKeyboard()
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
            let hasText = !inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            let canAnalyze = (hasText || (rawImageData != nil && container.hasGeminiKey))
                && !isAnalyzing

            Button {
                startAnalysis()
            } label: {
                HStack(spacing: 8) {
                    if isAnalyzing {
                        ProgressView()
                            .tint(.white)
                        Text("Analyzing Food...")
                            .fontWeight(.semibold)
                    } else {
                        Image(systemName: "sparkles")
                        Text("Analyze Food")
                            .fontWeight(.semibold)
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 13)
            }
            .buttonStyle(.borderedProminent)
            .disabled(!canAnalyze)

            if isAnalyzing {
                MealAnalysisProgressCard(
                    startedAt: analysisStartedAt,
                    progress: analysisProgress,
                    recentActivity: recentActivity,
                    onCancel: { cancelAnalysis() }
                )
                .transition(.opacity.combined(with: .move(edge: .top)))
            }

            HStack {
                Text("Checks saved meal memory first • \(container.userProfile.geminiModel.rawValue) (\(container.userProfile.thinkingLevel.displayName))")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Spacer()
            }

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
        .animation(.easeInOut(duration: 0.25), value: isAnalyzing)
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
        hasManualContextOverride = false
        hasManualCountryOverride = false
    }

    private func refreshLocationContext(photoData: Data?, forceResetOverrides: Bool = false) async {
        if forceResetOverrides {
            hasManualContextOverride = false
            hasManualCountryOverride = false
        }
        isResolvingLocation = true
        defer { isResolvingLocation = false }

        let savedPlaces = (try? container.database.fetchSavedPlaces()) ?? []
        var resolved = await container.locationService.resolveContext(
            forPhotoData: photoData,
            fallbackCountry: container.userProfile.defaultCountry,
            savedPlaces: savedPlaces,
            useLiveGPSIfNoEXIF: true
        )
        if hasManualContextOverride {
            resolved.mealContext = locationContext.mealContext
            resolved.venueName = locationContext.venueName
            resolved.placeLabel = locationContext.placeLabel
        }
        if hasManualCountryOverride {
            resolved.countryCode = locationContext.countryCode
        }
        locationContext = resolved
    }

    private func startAnalysis() {
        dismissKeyboard()
        analysisTask?.cancel()
        let runID = UUID()
        activeAnalysisID = runID
        isAnalyzing = true
        analysisStartedAt = Date()
        analysisProgress = MealAnalysisProgress(
            stage: .preparingMemory,
            title: "Starting food analysis...",
            detail: rawImageData != nil ? "Preparing photo & reading context" : "Checking your saved meal memory"
        )
        recentActivity = []
        analysisError = nil
        lastSaveBanner = nil

        let capturedText = inputText
        let capturedPhoto = rawImageData
        let capturedLocation = locationContext
        let capturedProfile = container.userProfile
        let capturedManualContextOverride = hasManualContextOverride

        analysisTask = Task {
            defer {
                Task { @MainActor in
                    guard activeAnalysisID == runID else { return }
                    isAnalyzing = false
                    analysisProgress = nil
                    analysisTask = nil
                }
            }

            do {
                let draft = try await container.mealAnalyzer.analyzeMeal(
                    MealAnalysisRequest(
                        inputText: capturedText,
                        rawImageData: capturedPhoto,
                        locationContext: capturedLocation,
                        profile: capturedProfile,
                        isContextUserSelected: capturedManualContextOverride
                    ),
                    onProgress: { update in
                        Task { @MainActor in
                            guard activeAnalysisID == runID else { return }
                            analysisProgress = update
                            if update.stage == .lookingUpNutrition {
                                let entry = update.detail.map { "\(update.title): \($0)" } ?? update.title
                                if recentActivity.last != entry {
                                    recentActivity.append(entry)
                                    if recentActivity.count > 4 {
                                        recentActivity.removeFirst(recentActivity.count - 4)
                                    }
                                }
                            }
                        }
                    }
                )

                await MainActor.run {
                    guard activeAnalysisID == runID else { return }
                    activeReviewSession = ReviewSession(
                        draft: draft,
                        inputText: capturedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : capturedText,
                        rawImageData: capturedPhoto
                    )
                }
            } catch is CancellationError {
                // User cancelled intentionally — keep UI clean without an error banner
            } catch {
                await MainActor.run {
                    guard activeAnalysisID == runID else { return }
                    analysisError = error.localizedDescription
                }
            }
        }
    }

    private func cancelAnalysis() {
        activeAnalysisID = nil
        analysisTask?.cancel()
        analysisTask = nil
        isAnalyzing = false
        analysisProgress = nil
    }

    private func dismissKeyboard() {
        isComposerFocused = false
        UIApplication.shared.sendAction(
            #selector(UIResponder.resignFirstResponder),
            to: nil,
            from: nil,
            for: nil
        )
    }

    private func openStapleQuickReview(_ staple: PersonalStaple) {
        dismissKeyboard()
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

/// Interactive live progress card displayed while `GeminiMealAnalyzer` runs multi-turn reasoning
/// and nutrition database lookups, combining a ticking elapsed timer, pulsing indicator,
/// 4-stage pipeline stepper, real-time tool query feed, and a Cancel button.
private struct MealAnalysisProgressCard: View {
    let startedAt: Date
    let progress: MealAnalysisProgress?
    let recentActivity: [String]
    let onCancel: () -> Void

    var body: some View {
        TimelineView(.periodic(from: startedAt, by: 0.5)) { timeline in
            let elapsedSeconds = max(0, Int(timeline.date.timeIntervalSince(startedAt)))
            let tick = max(0, Int(timeline.date.timeIntervalSince(startedAt) * 2))
            let activeStage = progress?.stage ?? .preparingMemory

            VStack(alignment: .leading, spacing: 12) {
                // Header: pulsing icon + active headline + live elapsed timer + cancel
                HStack(alignment: .center, spacing: 10) {
                    Image(systemName: "sparkles")
                        .font(.title3)
                        .foregroundStyle(Color.accentColor)
                        .symbolEffect(.pulse, isActive: true)

                    VStack(alignment: .leading, spacing: 2) {
                        Text(progress?.title ?? "Analyzing your food...")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(Color.primary)
                        if let detail = progress?.detail, !detail.isEmpty {
                            Text(detail)
                                .font(.caption)
                                .foregroundStyle(Color.secondary)
                                .lineLimit(2)
                        }
                    }

                    Spacer()

                    VStack(alignment: .trailing, spacing: 4) {
                        Text("\(elapsedSeconds)s")
                            .font(.caption.monospacedDigit().weight(.semibold))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(Color.accentColor.opacity(0.14))
                            .foregroundStyle(Color.accentColor)
                            .clipShape(Capsule())

                        Button("Cancel", role: .cancel, action: onCancel)
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(Color.secondary)
                    }
                }

                // Animated pulse dots bar so activity is unmistakably live every 0.5s
                HStack(spacing: 6) {
                    ForEach(0..<4, id: \.self) { idx in
                        let isLit = (tick % 4) == idx
                        Capsule()
                            .fill(isLit ? Color.accentColor : Color.accentColor.opacity(0.22))
                            .frame(height: 4)
                            .animation(.easeInOut(duration: 0.35), value: tick)
                    }
                }

                // 4-step pipeline checklist
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(MealAnalysisStage.allCases, id: \.self) { stage in
                        stageRow(stage: stage, activeStage: activeStage)
                    }
                }

                // Live nutrition lookup feed
                if !recentActivity.isEmpty {
                    Divider()
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Live Lookups")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(Color.secondary)
                        ForEach(Array(recentActivity.enumerated()), id: \.offset) { idx, entry in
                            HStack(spacing: 6) {
                                Image(systemName: idx == recentActivity.count - 1 ? "magnifyingglass" : "checkmark")
                                    .font(.caption2)
                                    .foregroundStyle(idx == recentActivity.count - 1 ? Color.accentColor : Color.green)
                                Text(entry)
                                    .font(.caption2)
                                    .foregroundStyle(idx == recentActivity.count - 1 ? Color.primary : Color.secondary)
                                    .lineLimit(1)
                            }
                        }
                    }
                }
            }
            .padding(14)
            .background(Color(.secondarySystemGroupedBackground))
            .overlay(
                RoundedRectangle(cornerRadius: 14)
                    .stroke(Color.accentColor.opacity(0.28), lineWidth: 1)
            )
            .clipShape(RoundedRectangle(cornerRadius: 14))
        }
    }

    @ViewBuilder
    private func stageRow(stage: MealAnalysisStage, activeStage: MealAnalysisStage) -> some View {
        let isCompleted = stage.stepIndex < activeStage.stepIndex
        let isCurrent = stage.stepIndex == activeStage.stepIndex

        HStack(spacing: 8) {
            if isCompleted {
                Image(systemName: "checkmark.circle.fill")
                    .font(.caption)
                    .foregroundStyle(Color.green)
                    .frame(width: 16, height: 16)
            } else if isCurrent {
                ProgressView()
                    .controlSize(.mini)
                    .frame(width: 16, height: 16)
            } else {
                Image(systemName: "circle")
                    .font(.caption)
                    .foregroundStyle(Color.secondary.opacity(0.45))
                    .frame(width: 16, height: 16)
            }

            Text(stage.shortLabel)
                .font(.caption.weight(isCurrent ? .semibold : .regular))
                .foregroundStyle(isCurrent ? Color.primary : Color.secondary)

            Spacer()
        }
    }
}

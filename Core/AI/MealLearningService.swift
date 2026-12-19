import Foundation

public struct MealSaveOutcome: Equatable, Sendable {
    public let savedMeal: MealLog
    public let learnedCorrections: [String]
    public let promotedStaples: [String]

    public init(savedMeal: MealLog, learnedCorrections: [String], promotedStaples: [String]) {
        self.savedMeal = savedMeal
        self.learnedCorrections = learnedCorrections
        self.promotedStaples = promotedStaples
    }

    public var toastSummary: String {
        var parts: [String] = ["Logged \(Int(savedMeal.totalMacros.kcal.rounded())) kcal"]
        if !learnedCorrections.isEmpty {
            parts.append("Learned \(learnedCorrections.count) preference\(learnedCorrections.count == 1 ? "" : "s")")
        }
        if !promotedStaples.isEmpty {
            parts.append("Saved \(promotedStaples.count) staple\(promotedStaples.count == 1 ? "" : "s")")
        }
        return parts.joined(separator: " • ")
    }
}

/// Orchestrates persisting confirmed meals, extracting edit-diff correction rules
/// (e.g., AI guessed "Tofu" -> User swapped to "Pea protein chunks"), and automatically
/// promoting recurring or pinned foods into Personal Staples with rolling portion calibration.
public final class MealLearningService: Sendable {
    private let database: AppDatabase
    private let photoStore: MealPhotoStore?

    public init(database: AppDatabase, photoStore: MealPhotoStore? = nil) {
        self.database = database
        self.photoStore = photoStore
    }

    public func saveConfirmedMeal(
        initialDraft: MealDraft,
        editedDraft: MealDraft,
        inputText: String?,
        rawImageData: Data?,
        explicitlyPinnedItemIDs: Set<String> = []
    ) throws -> MealSaveOutcome {
        let mealID = UUID().uuidString

        // 1. Save compressed on-device thumbnail for future visual few-shot memory
        let imageFilename: String?
        if let rawImageData, let photoStore {
            imageFilename = try? photoStore.saveThumbnail(from: rawImageData, mealID: mealID)
        } else {
            imageFilename = nil
        }

        // 2. Persist confirmed meal + embedding + items
        let mealLog = editedDraft.toMealLog(id: mealID, inputText: inputText, imagePath: imageFilename)
        try database.saveMeal(mealLog)

        // 3. Edit-Diff Correction Learner
        var learnedCorrections: [String] = []
        let initialByID = Dictionary(uniqueKeysWithValues: initialDraft.items.map { ($0.id, $0) })

        for editedItem in editedDraft.items {
            if let original = initialByID[editedItem.id],
               !Self.isSameFoodLabel(original.name, editedItem.name) {
                try database.recordCorrection(
                    aiGuessed: original.name,
                    userCorrected: editedItem.name,
                    context: editedDraft.mealContext
                )
                learnedCorrections.append("\(original.name) → \(editedItem.name)")
            }
        }

        // Also catch single-component full replace (user deleted 1 wrong item and added 1 replacement)
        if learnedCorrections.isEmpty,
           initialDraft.items.count == 1,
           editedDraft.items.count == 1,
           let original = initialDraft.items.first,
           let replacement = editedDraft.items.first,
           original.id != replacement.id,
           !Self.isSameFoodLabel(original.name, replacement.name) {
            try database.recordCorrection(
                aiGuessed: original.name,
                userCorrected: replacement.name,
                context: editedDraft.mealContext
            )
            learnedCorrections.append("\(original.name) → \(replacement.name)")
        }

        // 4. Personal Staple Promotion & Portion Calibration
        var promotedStaples: [String] = []
        for item in editedDraft.items {
            let trimmedName = item.name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedName.isEmpty else { continue }

            if var existing = try database.findPersonalStaple(canonicalName: trimmedName) {
                let alpha = AppConfig.Memory.staplePortionBlendAlpha
                existing.usageCount += 1
                if item.gramsEquivalent > 0 {
                    existing.defaultGrams = (alpha * item.gramsEquivalent) + ((1.0 - alpha) * existing.defaultGrams)
                }
                existing.defaultUnit = item.unit
                existing.defaultQuantity = item.quantity
                existing.usualContext = editedDraft.mealContext
                if item.per100g.macros.kcal > 0 {
                    existing.per100g = item.per100g
                    existing.hasMicronutrients = item.hasMicronutrientData
                }
                if let imageFilename {
                    existing.referenceImagePath = imageFilename
                }
                try database.upsertPersonalStaple(existing)
            } else {
                let isPinned = explicitlyPinnedItemIDs.contains(item.id)
                let seenCount = (try? database.countConfirmedItemOccurrences(name: trimmedName)) ?? 0
                if isPinned || seenCount >= AppConfig.Memory.autoPromoteStapleThreshold {
                    let staple = PersonalStaple(
                        canonicalName: trimmedName,
                        aliases: [],
                        brand: nil,
                        usualContext: editedDraft.mealContext,
                        defaultQuantity: item.quantity,
                        defaultUnit: item.unit,
                        defaultGrams: max(1, item.gramsEquivalent),
                        per100g: item.per100g,
                        hasMicronutrients: item.hasMicronutrientData,
                        usageCount: max(1, seenCount),
                        referenceImagePath: imageFilename
                    )
                    try database.upsertPersonalStaple(staple)
                    promotedStaples.append(trimmedName)
                }
            }
        }

        return MealSaveOutcome(
            savedMeal: mealLog,
            learnedCorrections: learnedCorrections,
            promotedStaples: promotedStaples
        )
    }

    public func promoteItemToStaple(
        _ item: MealDraftItem,
        context: MealContext,
        imagePath: String? = nil
    ) throws -> PersonalStaple {
        let trimmedName = item.name.trimmingCharacters(in: .whitespacesAndNewlines)
        if var existing = try database.findPersonalStaple(canonicalName: trimmedName) {
            existing.usageCount += 1
            existing.defaultQuantity = item.quantity
            existing.defaultUnit = item.unit
            existing.defaultGrams = max(1, item.gramsEquivalent)
            existing.per100g = item.per100g
            existing.hasMicronutrients = item.hasMicronutrientData
            existing.usualContext = context
            if let imagePath { existing.referenceImagePath = imagePath }
            try database.upsertPersonalStaple(existing)
            return existing
        }

        let created = PersonalStaple(
            canonicalName: trimmedName,
            usualContext: context,
            defaultQuantity: item.quantity,
            defaultUnit: item.unit,
            defaultGrams: max(1, item.gramsEquivalent),
            per100g: item.per100g,
            hasMicronutrients: item.hasMicronutrientData,
            usageCount: 1,
            referenceImagePath: imagePath
        )
        try database.upsertPersonalStaple(created)
        return created
    }

    private static func isSameFoodLabel(_ a: String, _ b: String) -> Bool {
        a.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            == b.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }
}

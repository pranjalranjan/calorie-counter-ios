import Foundation
import SwiftUI

@MainActor
public final class AppContainer: ObservableObject {
    public let database: AppDatabase
    public let keychain: KeychainService
    public let openFoodFacts: OpenFoodFactsClient
    public let usda: USDAClient
    public let gemini: GeminiClient
    public let nutritionLookup: NutritionLookupService

    @Published public var userProfile: UserProfile
    @Published public var referenceStats: ReferenceDBStats?
    @Published public var hasGeminiKey: Bool
    @Published public var hasUSDAKey: Bool
    @Published public var startupError: String?

    public init() {
        let keychain = KeychainService()
        self.keychain = keychain

        let db: AppDatabase
        do {
            db = try AppDatabase.makeDefault()
        } catch {
            // Fallback to temporary path so UI can still present a clear error state
            let fallback = NSTemporaryDirectory() + "calorie_counter_fallback.sqlite"
            db = try! AppDatabase(userDBPath: fallback, referenceDBPath: nil)
            self.startupError = error.localizedDescription
        }
        self.database = db

        let off = OpenFoodFactsClient(database: db)
        let usda = USDAClient(keychain: keychain, database: db)
        let gemini = GeminiClient(keychain: keychain, database: db)
        self.openFoodFacts = off
        self.usda = usda
        self.gemini = gemini
        self.nutritionLookup = NutritionLookupService(
            database: db,
            openFoodFacts: off,
            usda: usda,
            gemini: gemini
        )

        self.userProfile = (try? db.loadUserProfile()) ?? UserProfile()
        self.referenceStats = db.referenceStats()
        self.hasGeminiKey = keychain.hasKey(.geminiAPIKey)
        self.hasUSDAKey = keychain.hasKey(.usdaAPIKey)
    }

    public func saveProfile(_ updated: UserProfile) {
        userProfile = updated
        try? database.saveUserProfile(updated)
    }

    public func refreshKeychainState() {
        hasGeminiKey = keychain.hasKey(.geminiAPIKey)
        hasUSDAKey = keychain.hasKey(.usdaAPIKey)
    }
}

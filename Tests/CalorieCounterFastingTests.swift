import XCTest
@testable import CalorieCounter

final class CalorieCounterFastingTests: XCTestCase {

    private final class MockNotificationScheduler: FastingNotificationScheduling, @unchecked Sendable {
        private let lock = NSLock()
        var authState: FastingNotificationAuthorizationState
        var grantOnRequest: Bool
        var scheduledItems: [FastingNotificationItem] = []
        var removeCount: Int = 0

        init(authState: FastingNotificationAuthorizationState = .authorized, grantOnRequest: Bool = true) {
            self.authState = authState
            self.grantOnRequest = grantOnRequest
        }

        func authorizationStatus() async -> FastingNotificationAuthorizationState {
            lock.lock()
            defer { lock.unlock() }
            return authState
        }

        func requestAuthorization() async -> Bool {
            lock.lock()
            defer { lock.unlock() }
            if grantOnRequest {
                authState = .authorized
            } else {
                authState = .denied
            }
            return grantOnRequest
        }

        func replaceFastingNotifications(with items: [FastingNotificationItem]) async {
            lock.lock()
            scheduledItems = items
            lock.unlock()
        }

        func removeAllFastingNotifications() async {
            lock.lock()
            scheduledItems = []
            removeCount += 1
            lock.unlock()
        }
    }

    private func makeTempDB() throws -> (AppDatabase, String) {
        let path = FileManager.default.temporaryDirectory
            .appendingPathComponent("fasting_test_\(UUID().uuidString).sqlite").path
        let db = try AppDatabase(userDBPath: path, referenceDBPath: nil)
        return (db, path)
    }

    func testFastingPresetsAndLegacyProfileBackwardCompatibility() throws {
        XCTAssertEqual(FastingPreset.f16_8.fixedFastingHours, 16)
        XCTAssertEqual(FastingPreset.f16_8.eatingHours, 8)
        XCTAssertEqual(FastingPreset.f17_7.fixedFastingHours, 17)
        XCTAssertEqual(FastingPreset.f17_7.eatingHours, 7)
        XCTAssertEqual(FastingPreset.f18_6.fixedFastingHours, 18)
        XCTAssertEqual(FastingPreset.f20_4.fixedFastingHours, 20)

        let customSettings = FastingSettings(preset: .custom, customFastingHours: 22.5)
        XCTAssertEqual(customSettings.effectiveFastingHours, 22.5, accuracy: 0.01)
        XCTAssertEqual(customSettings.effectiveEatingHours, 1.5, accuracy: 0.01)
        XCTAssertEqual(customSettings.planDisplayName, "22.5h Custom")

        // Existing saved UserProfile JSON without `fastingSettings` must decode cleanly with 16:8 default
        let legacyJSON = """
        {
          "id": "default",
          "dietType": "ovo_lacto_vegetarian",
          "defaultCountry": "CH",
          "birthYear": 1995,
          "heightCm": 175,
          "currentWeightKg": 75
        }
        """
        let decoded = try JSONDecoder().decode(UserProfile.self, from: Data(legacyJSON.utf8))
        XCTAssertEqual(decoded.fastingSettings.preset, .f16_8)
        XCTAssertEqual(decoded.fastingSettings.preferredStartHour, 20)
        XCTAssertFalse(decoded.fastingSettings.remindersEnabled)
    }

    func testStartUpdateEndAndDiscardFastSQLiteRoundTrip() async throws {
        let (db, path) = try makeTempDB()
        defer { try? FileManager.default.removeItem(atPath: path) }

        let scheduler = MockNotificationScheduler(authState: .authorized)
        let service = FastingService(database: db, notificationScheduler: scheduler)

        let start = Date(timeIntervalSince1970: 1_766_340_000) // fixed reference timestamp
        let settings16 = FastingSettings(preset: .f16_8, remindersEnabled: true)

        // 1. Start 16:8 fast
        let started = try await service.startFast(at: start, settings: settings16, now: start)
        XCTAssertTrue(started.isActive)
        XCTAssertEqual(started.targetHours, 16, accuracy: 0.01)
        XCTAssertEqual(service.activeSession()?.id, started.id)

        // 2. Switch mid-fast to 18:6 and backdate start by 30 min
        let backdatedStart = start.addingTimeInterval(-1800)
        let settings18 = FastingSettings(preset: .f18_6, remindersEnabled: true)
        let updated = try await service.updateActiveFast(
            startedAt: backdatedStart,
            preset: .f18_6,
            targetHours: 18,
            settings: settings18,
            now: start
        )
        XCTAssertEqual(updated?.targetHours, 18)
        XCTAssertEqual(updated?.presetRaw, "18:6")
        XCTAssertEqual(updated?.startedAt.timeIntervalSince1970 ?? 0, backdatedStart.timeIntervalSince1970, accuracy: 0.5)

        // 3. Complete fast after 18.5 hours
        let end = backdatedStart.addingTimeInterval(18.5 * 3600)
        let finished = try await service.endFast(at: end, discard: false, settings: settings18, now: end)
        XCTAssertNotNil(finished?.endedAt)
        XCTAssertTrue(finished?.didReachGoal() == true)
        XCTAssertNil(service.activeSession())
        XCTAssertEqual(service.recentSessions().count, 1)

        // 4. Start another fast and discard it -> removed from DB
        _ = try await service.startFast(at: end.addingTimeInterval(3600), settings: settings18, now: end.addingTimeInterval(3600))
        XCTAssertNotNil(service.activeSession())
        let discarded = try await service.endFast(at: end.addingTimeInterval(3700), discard: true, settings: settings18)
        XCTAssertNil(discarded)
        XCTAssertNil(service.activeSession())
        XCTAssertEqual(service.recentSessions().count, 1)
    }

    func testSmartNotificationSchedulingSuppressesStartReminderWhileActivelyFasting() async throws {
        let (db, path) = try makeTempDB()
        defer { try? FileManager.default.removeItem(atPath: path) }

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 3600)! // Europe/Zurich winter CET (+1)

        // Now = Dec 21, 2026 at 19:30; user's daily preferred start time = 20:00
        let now = calendar.date(from: DateComponents(year: 2026, month: 12, day: 21, hour: 19, minute: 30))!
        let settings = FastingSettings(
            preset: .f16_8,
            preferredStartHour: 20,
            preferredStartMinute: 0,
            remindersEnabled: true,
            remindToStartEnabled: true,
            remindToStopEnabled: true
        )

        // Case 1: Actively fasting starting 19:30 -> target end is Dec 22 at 11:30
        let activeSession = FastingSession(startedAt: now, endedAt: nil, targetHours: 16, presetRaw: "16:8")
        let plannedActive = FastingService.buildPlannedNotifications(
            activeSession: activeSession,
            settings: settings,
            now: now,
            calendar: calendar
        )

        // Expect exact End Fast reminder at Dec 22 11:30
        let endItem = try XCTUnwrap(plannedActive.first(where: { $0.identifier == AppConfig.Fasting.endNotificationID }))
        let expectedEnd = calendar.date(from: DateComponents(year: 2026, month: 12, day: 22, hour: 11, minute: 30))!
        XCTAssertEqual(endItem.fireDate.timeIntervalSince1970, expectedEnd.timeIntervalSince1970, accuracy: 1.0)
        XCTAssertTrue(endItem.title.contains("16:8"))

        // Today's 20:00 Start Fast reminder (dayOffset 0) MUST be suppressed since user is already fasting!
        let startItems = plannedActive.filter { $0.identifier.hasPrefix(AppConfig.Fasting.startNotificationIDPrefix) }
        XCTAssertEqual(startItems.count, AppConfig.Fasting.startReminderDaysAhead - 1)
        let todayStart = calendar.date(from: DateComponents(year: 2026, month: 12, day: 21, hour: 20, minute: 0))!
        XCTAssertFalse(startItems.contains(where: { abs($0.fireDate.timeIntervalSince(todayStart)) < 60 }))

        // Case 2: Not fasting at 19:30 -> today's 20:00 Start Fast reminder IS scheduled, and NO End Fast reminder
        let plannedIdle = FastingService.buildPlannedNotifications(
            activeSession: nil,
            settings: settings,
            now: now,
            calendar: calendar
        )
        XCTAssertNil(plannedIdle.first(where: { $0.identifier == AppConfig.Fasting.endNotificationID }))
        XCTAssertEqual(plannedIdle.count, AppConfig.Fasting.startReminderDaysAhead)
        XCTAssertTrue(plannedIdle.contains(where: { abs($0.fireDate.timeIntervalSince(todayStart)) < 60 }))

        // Case 3: Disabling reminders removes all scheduled notifications
        let scheduler = MockNotificationScheduler(authState: .authorized)
        let service = FastingService(database: db, notificationScheduler: scheduler)
        await service.syncNotifications(activeSession: activeSession, settings: settings, now: now, calendar: calendar)
        XCTAssertFalse(scheduler.scheduledItems.isEmpty)

        var disabledSettings = settings
        disabledSettings.remindersEnabled = false
        await service.syncNotifications(activeSession: activeSession, settings: disabledSettings, now: now, calendar: calendar)
        XCTAssertTrue(scheduler.scheduledItems.isEmpty)
        XCTAssertGreaterThanOrEqual(scheduler.removeCount, 1)
    }

    func testFastingStreakStatsAndMetabolicPhases() {
        let base = Date(timeIntervalSince1970: 1_766_000_000)

        let fast1 = FastingSession(startedAt: base, endedAt: base.addingTimeInterval(14 * 3600), targetHours: 16, presetRaw: "16:8") // missed goal
        let fast2 = FastingSession(startedAt: base.addingTimeInterval(86400), endedAt: base.addingTimeInterval(86400 + 16.5 * 3600), targetHours: 16, presetRaw: "16:8") // met
        let fast3 = FastingSession(startedAt: base.addingTimeInterval(172800), endedAt: base.addingTimeInterval(172800 + 18.0 * 3600), targetHours: 17, presetRaw: "17:7") // met
        let accidentalShort = FastingSession(startedAt: base.addingTimeInterval(250000), endedAt: base.addingTimeInterval(250120), targetHours: 16, presetRaw: "16:8") // 2 min -> ignored

        let stats = FastingService.computeStats(from: [fast1, fast2, fast3, accidentalShort])
        XCTAssertEqual(stats.totalCompletedCount, 3)
        XCTAssertEqual(stats.goalMetCount, 2)
        XCTAssertEqual(stats.currentStreak, 2)
        XCTAssertEqual(stats.longestFastHours, 18.0, accuracy: 0.01)
        XCTAssertEqual(stats.averageCompletedHours, (14.0 + 16.5 + 18.0) / 3.0, accuracy: 0.01)

        XCTAssertEqual(FastingMetabolicPhase.phase(forElapsedHours: 2.0), .digesting)
        XCTAssertEqual(FastingMetabolicPhase.phase(forElapsedHours: 8.5), .bloodSugarDrop)
        XCTAssertEqual(FastingMetabolicPhase.phase(forElapsedHours: 14.0), .fatBurning)
        XCTAssertEqual(FastingMetabolicPhase.phase(forElapsedHours: 17.5), .deepKetosis)
    }
}

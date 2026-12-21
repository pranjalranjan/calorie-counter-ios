import Foundation
import UserNotifications

// MARK: - Notification Scheduling Abstraction

public enum FastingNotificationAuthorizationState: Equatable, Sendable {
    case notDetermined
    case authorized
    case denied
}

public struct FastingNotificationItem: Equatable, Sendable {
    public let identifier: String
    public let title: String
    public let body: String
    public let fireDate: Date

    public init(identifier: String, title: String, body: String, fireDate: Date) {
        self.identifier = identifier
        self.title = title
        self.body = body
        self.fireDate = fireDate
    }
}

public protocol FastingNotificationScheduling: Sendable {
    func authorizationStatus() async -> FastingNotificationAuthorizationState
    func requestAuthorization() async -> Bool
    func replaceFastingNotifications(with items: [FastingNotificationItem]) async
    func removeAllFastingNotifications() async
}

/// Production iOS local notification scheduler backed by `UNUserNotificationCenter`.
/// Works on free Apple ID Personal Team builds with zero paid entitlements.
public final class UserNotificationsFastingScheduler: FastingNotificationScheduling, Sendable {
    public init() {}

    public func authorizationStatus() async -> FastingNotificationAuthorizationState {
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        switch settings.authorizationStatus {
        case .authorized, .provisional, .ephemeral:
            return .authorized
        case .denied:
            return .denied
        case .notDetermined:
            return .notDetermined
        @unknown default:
            return .notDetermined
        }
    }

    public func requestAuthorization() async -> Bool {
        do {
            return try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge])
        } catch {
            return false
        }
    }

    public func replaceFastingNotifications(with items: [FastingNotificationItem]) async {
        await removeAllFastingNotifications()
        let center = UNUserNotificationCenter.current()
        let calendar = Calendar.current

        for item in items {
            let content = UNMutableNotificationContent()
            content.title = item.title
            content.body = item.body
            content.sound = .default

            let components = calendar.dateComponents(
                [.year, .month, .day, .hour, .minute, .second],
                from: item.fireDate
            )
            let trigger = UNCalendarNotificationTrigger(dateMatching: components, repeats: false)
            let request = UNNotificationRequest(identifier: item.identifier, content: content, trigger: trigger)
            try? await center.add(request)
        }
    }

    public func removeAllFastingNotifications() async {
        let center = UNUserNotificationCenter.current()
        var ids = [AppConfig.Fasting.endNotificationID]
        for dayOffset in 0..<AppConfig.Fasting.startReminderDaysAhead {
            ids.append("\(AppConfig.Fasting.startNotificationIDPrefix)\(dayOffset)")
        }
        center.removePendingNotificationRequests(withIdentifiers: ids)
    }
}

// MARK: - Fasting Service

/// Manages intermittent fasting sessions, streaks/analytics, and smart local start/stop reminders.
public final class FastingService: Sendable {
    private let database: AppDatabase
    private let notificationScheduler: FastingNotificationScheduling

    public init(
        database: AppDatabase,
        notificationScheduler: FastingNotificationScheduling = UserNotificationsFastingScheduler()
    ) {
        self.database = database
        self.notificationScheduler = notificationScheduler
    }

    // MARK: - Queries

    public func activeSession() -> FastingSession? {
        try? database.fetchActiveFastingSession()
    }

    public func recentSessions(limit: Int = 30) -> [FastingSession] {
        (try? database.fetchRecentFastingSessions(limit: limit)) ?? []
    }

    public func notificationAuthorizationStatus() async -> FastingNotificationAuthorizationState {
        await notificationScheduler.authorizationStatus()
    }

    public func requestNotificationPermission() async -> Bool {
        await notificationScheduler.requestAuthorization()
    }

    // MARK: - Lifecycle Actions

    @discardableResult
    public func startFast(
        at startedAt: Date = Date(),
        settings: FastingSettings,
        now: Date = Date()
    ) async throws -> FastingSession {
        // Close any previously left-open session cleanly so only one active fast exists at a time
        if var existing = try database.fetchActiveFastingSession() {
            existing.endedAt = max(existing.startedAt, startedAt)
            try database.upsertFastingSession(existing)
        }

        let session = FastingSession(
            startedAt: startedAt,
            endedAt: nil,
            targetHours: settings.effectiveFastingHours,
            presetRaw: settings.preset.rawValue
        )
        try database.upsertFastingSession(session)
        await syncNotifications(activeSession: session, settings: settings, now: now)
        return session
    }

    @discardableResult
    public func updateActiveFast(
        startedAt: Date? = nil,
        preset: FastingPreset? = nil,
        targetHours: Double? = nil,
        settings: FastingSettings,
        now: Date = Date()
    ) async throws -> FastingSession? {
        guard var session = try database.fetchActiveFastingSession() else {
            await syncNotifications(activeSession: nil, settings: settings, now: now)
            return nil
        }
        if let startedAt {
            session.startedAt = min(startedAt, now)
        }
        if let preset {
            session.presetRaw = preset.rawValue
        }
        if let targetHours {
            session.targetHours = min(
                AppConfig.Fasting.maxCustomHours,
                max(AppConfig.Fasting.minCustomHours, targetHours)
            )
        }
        try database.upsertFastingSession(session)
        await syncNotifications(activeSession: session, settings: settings, now: now)
        return session
    }

    @discardableResult
    public func endFast(
        at endedAt: Date = Date(),
        discard: Bool = false,
        settings: FastingSettings,
        now: Date? = nil
    ) async throws -> FastingSession? {
        let effectiveNow = now ?? endedAt
        guard var session = try database.fetchActiveFastingSession() else {
            await syncNotifications(activeSession: nil, settings: settings, now: effectiveNow)
            return nil
        }

        if discard {
            try database.deleteFastingSession(id: session.id)
            await syncNotifications(activeSession: nil, settings: settings, now: effectiveNow)
            return nil
        }

        session.endedAt = max(session.startedAt, endedAt)
        try database.upsertFastingSession(session)
        await syncNotifications(activeSession: nil, settings: settings, now: effectiveNow)
        return session
    }

    public func deleteSession(id: String, settings: FastingSettings, now: Date = Date()) async throws {
        try database.deleteFastingSession(id: id)
        let active = try database.fetchActiveFastingSession()
        await syncNotifications(activeSession: active, settings: settings, now: now)
    }

    // MARK: - Smart Local Notification Sync

    public func syncNotifications(
        activeSession: FastingSession? = nil,
        settings: FastingSettings,
        now: Date = Date(),
        calendar: Calendar = .current
    ) async {
        guard settings.remindersEnabled else {
            await notificationScheduler.removeAllFastingNotifications()
            return
        }

        let status = await notificationScheduler.authorizationStatus()
        guard status == .authorized else {
            await notificationScheduler.removeAllFastingNotifications()
            return
        }

        let resolvedActive = activeSession ?? (try? database.fetchActiveFastingSession())
        let planned = Self.buildPlannedNotifications(
            activeSession: resolvedActive,
            settings: settings,
            now: now,
            calendar: calendar
        )
        await notificationScheduler.replaceFastingNotifications(with: planned)
    }

    /// Pure deterministic reminder planner:
    /// - Schedules an exact End Fast alert when an active fast's target completion time is in the future.
    /// - Schedules upcoming daily Start Fast alerts for the next 7 days at `preferredStartHour:preferredStartMinute`,
    ///   automatically suppressing any Start Fast alert that falls while the user is already actively fasting.
    public static func buildPlannedNotifications(
        activeSession: FastingSession?,
        settings: FastingSettings,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> [FastingNotificationItem] {
        guard settings.remindersEnabled else { return [] }
        var items: [FastingNotificationItem] = []

        if settings.remindToStopEnabled,
           let active = activeSession,
           active.isActive,
           active.targetEndDate > now {
            items.append(
                FastingNotificationItem(
                    identifier: AppConfig.Fasting.endNotificationID,
                    title: "\(active.planBadge) Fast Complete!",
                    body: "You hit your \(formatHoursLabel(active.targetHours)) fasting goal. Ready to break your fast and log your first meal.",
                    fireDate: active.targetEndDate
                )
            )
        }

        if settings.remindToStartEnabled {
            for dayOffset in 0..<AppConfig.Fasting.startReminderDaysAhead {
                guard let dayDate = calendar.date(byAdding: .day, value: dayOffset, to: now) else { continue }
                let candidateFireDate = settings.preferredStartDate(on: dayDate, calendar: calendar)
                guard candidateFireDate > now else { continue }

                // Don't nag the user to start fasting if they are already actively fasting through that time
                if let active = activeSession, active.isActive, candidateFireDate <= active.targetEndDate {
                    continue
                }

                items.append(
                    FastingNotificationItem(
                        identifier: "\(AppConfig.Fasting.startNotificationIDPrefix)\(dayOffset)",
                        title: "Time to Start Your \(settings.planDisplayName) Fast",
                        body: "Tap to start your \(formatHoursLabel(settings.effectiveFastingHours)) fasting timer.",
                        fireDate: candidateFireDate
                    )
                )
            }
        }

        return items
    }

    // MARK: - Stats & Formatting

    public static func computeStats(from sessions: [FastingSession]) -> FastingStats {
        let completed = sessions
            .filter { !$0.isActive && $0.elapsedSeconds() >= 900 } // >= 15 min
            .sorted { ($0.endedAt ?? $0.startedAt) > ($1.endedAt ?? $1.startedAt) }

        guard !completed.isEmpty else { return FastingStats() }

        let goalMetCount = completed.filter { $0.didReachGoal() }.count
        var streak = 0
        for session in completed {
            if session.didReachGoal() {
                streak += 1
            } else {
                break
            }
        }

        let totalHours = completed.reduce(0.0) { $0 + $1.elapsedHours() }
        let longest = completed.map { $0.elapsedHours() }.max() ?? 0

        return FastingStats(
            totalCompletedCount: completed.count,
            goalMetCount: goalMetCount,
            currentStreak: streak,
            averageCompletedHours: totalHours / Double(completed.count),
            longestFastHours: longest
        )
    }

    public static func formatClockDuration(_ seconds: TimeInterval) -> String {
        let clamped = max(0, Int(seconds.rounded(.down)))
        let h = clamped / 3600
        let m = (clamped % 3600) / 60
        let s = clamped % 60
        return String(format: "%02d:%02d:%02d", h, m, s)
    }

    public static func formatCompactDuration(_ seconds: TimeInterval) -> String {
        let clamped = max(0, Int(seconds.rounded(.down)))
        let h = clamped / 3600
        let m = (clamped % 3600) / 60
        if h > 0 {
            return "\(h)h \(m)m"
        }
        return "\(m)m"
    }

    public static func formatHoursLabel(_ hours: Double) -> String {
        if abs(hours.rounded() - hours) < 0.05 {
            return "\(Int(hours.rounded()))h"
        }
        return String(format: "%.1fh", hours)
    }
}

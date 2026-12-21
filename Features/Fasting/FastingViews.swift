import SwiftUI
import UIKit

/// Compact live fasting card embedded on the Today tab.
struct FastingDashboardCard: View {
    @EnvironmentObject private var container: AppContainer

    let activeSession: FastingSession?
    let recentSessions: [FastingSession]
    let onOpenDetail: () -> Void
    let onRefresh: () -> Void

    @State private var showEndConfirmation = false

    private var settings: FastingSettings {
        container.userProfile.fastingSettings
    }

    private var stats: FastingStats {
        FastingService.computeStats(from: recentSessions)
    }

    var body: some View {
        Group {
            if let session = activeSession {
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    activeFastContent(session: session, now: context.date)
                }
            } else {
                idleFastContent
            }
        }
        .confirmationDialog(
            "End Current Fast?",
            isPresented: $showEndConfirmation,
            titleVisibility: .visible
        ) {
            Button("End & Save Fast") {
                endFast(discard: false)
            }
            Button("Discard Fast", role: .destructive) {
                endFast(discard: true)
            }
            Button("Keep Fasting", role: .cancel) {}
        } message: {
            if let session = activeSession {
                let elapsed = FastingService.formatCompactDuration(session.elapsedSeconds())
                if session.didReachGoal() {
                    Text("You reached your \(session.planBadge) goal (\(elapsed)). Save this fast to your history?")
                } else {
                    Text("You've fasted \(elapsed) toward your \(session.planBadge) goal.")
                }
            }
        }
    }

    @ViewBuilder
    private func activeFastContent(session: FastingSession, now: Date) -> some View {
        let progress = session.progress(at: now)
        let reachedGoal = session.didReachGoal(at: now)
        let phase = session.currentPhase(at: now)
        let ringColor: Color = reachedGoal ? .green : .accentColor

        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 14) {
                ZStack {
                    Circle()
                        .stroke(Color.secondary.opacity(0.18), lineWidth: 8)
                    Circle()
                        .trim(from: 0, to: progress)
                        .stroke(ringColor, style: StrokeStyle(lineWidth: 8, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                    Text("\(Int((progress * 100).rounded()))%")
                        .font(.caption.bold().monospacedDigit())
                        .foregroundStyle(reachedGoal ? Color.green : Color.primary)
                }
                .frame(width: 62, height: 62)

                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Text(FastingService.formatClockDuration(session.elapsedSeconds(at: now)))
                            .font(.title3.bold().monospacedDigit())
                        Text(session.planBadge)
                            .font(.caption2.weight(.semibold))
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(ringColor.opacity(0.16))
                            .foregroundStyle(ringColor)
                            .clipShape(Capsule())
                        Spacer()
                        Button {
                            onOpenDetail()
                        } label: {
                            Image(systemName: "slider.horizontal.3")
                                .font(.subheadline)
                                .foregroundStyle(Color.secondary)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Fasting settings and details")
                    }

                    HStack(spacing: 6) {
                        Image(systemName: phase.systemImage)
                            .font(.caption2)
                            .foregroundStyle(ringColor)
                        Text(phase.title)
                            .font(.caption.weight(.medium))
                            .foregroundStyle(Color.primary)
                        Text("•")
                            .foregroundStyle(Color.secondary)
                        if reachedGoal {
                            Text("Goal met (+\(FastingService.formatCompactDuration(session.overtimeSeconds(at: now))))")
                                .font(.caption)
                                .foregroundStyle(Color.green)
                        } else {
                            Text("\(FastingService.formatCompactDuration(session.remainingSeconds(at: now))) left")
                                .font(.caption)
                                .foregroundStyle(Color.secondary)
                        }
                    }

                    Text("Started \(shortTime(session.startedAt)) → Goal \(shortTime(session.targetEndDate))")
                        .font(.caption2)
                        .foregroundStyle(Color.secondary)
                }
            }

            HStack(spacing: 10) {
                Button {
                    showEndConfirmation = true
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: reachedGoal ? "checkmark.circle.fill" : "stop.circle.fill")
                        Text(reachedGoal ? "Complete Fast" : "End Fast")
                    }
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Color.white)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 9)
                    .background(ringColor)
                    .clipShape(RoundedRectangle(cornerRadius: 10))
                }
                .buttonStyle(.plain)

                Button {
                    onOpenDetail()
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: settings.remindersEnabled ? "bell.fill" : "clock")
                        Text("Details")
                    }
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(Color.primary)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 9)
                    .background(Color(.tertiarySystemFill))
                    .clipShape(RoundedRectangle(cornerRadius: 10))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.vertical, 4)
    }

    private var idleFastContent: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Image(systemName: "moon.stars.fill")
                    .font(.title3)
                    .foregroundStyle(Color.accentColor)
                    .frame(width: 36, height: 36)
                    .background(Color.accentColor.opacity(0.14))
                    .clipShape(RoundedRectangle(cornerRadius: 9))

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text("Fasting Timer")
                            .font(.subheadline.weight(.semibold))
                        Text(settings.planDisplayName)
                            .font(.caption2.weight(.semibold))
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(Color.accentColor.opacity(0.14))
                            .foregroundStyle(Color.accentColor)
                            .clipShape(Capsule())
                    }

                    if let lastCompleted = recentSessions.first(where: { !$0.isActive }) {
                        let duration = FastingService.formatCompactDuration(lastCompleted.elapsedSeconds())
                        let streakSuffix = stats.currentStreak >= 2 ? " • \(stats.currentStreak)-fast streak" : ""
                        Text("Eating window • Last fast \(duration)\(streakSuffix)")
                            .font(.caption)
                            .foregroundStyle(Color.secondary)
                            .lineLimit(1)
                    } else if settings.remindersEnabled && settings.remindToStartEnabled {
                        Text("Eating window • Reminder at \(shortTime(settings.preferredStartDate()))")
                            .font(.caption)
                            .foregroundStyle(Color.secondary)
                    } else {
                        Text("Eating window • \(FastingService.formatHoursLabel(settings.effectiveFastingHours)) fast target")
                            .font(.caption)
                            .foregroundStyle(Color.secondary)
                    }
                }

                Spacer()

                Button {
                    onOpenDetail()
                } label: {
                    Image(systemName: "slider.horizontal.3")
                        .font(.subheadline)
                        .foregroundStyle(Color.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Configure fasting plan and reminders")
            }

            HStack(spacing: 10) {
                Button {
                    startFastNow()
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "play.fill")
                        Text("Start \(settings.planDisplayName) Fast")
                    }
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Color.white)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 9)
                    .background(Color.accentColor)
                    .clipShape(RoundedRectangle(cornerRadius: 10))
                }
                .buttonStyle(.plain)

                Button {
                    onOpenDetail()
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: settings.remindersEnabled ? "bell.badge.fill" : "bell")
                        Text("Plan")
                    }
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(Color.primary)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 9)
                    .background(Color(.tertiarySystemFill))
                    .clipShape(RoundedRectangle(cornerRadius: 10))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.vertical, 4)
    }

    private func startFastNow() {
        Task {
            _ = try? await container.fastingService.startFast(
                at: Date(),
                settings: settings
            )
            onRefresh()
        }
    }

    private func endFast(discard: Bool) {
        Task {
            _ = try? await container.fastingService.endFast(
                at: Date(),
                discard: discard,
                settings: settings
            )
            onRefresh()
        }
    }

    private func shortTime(_ date: Date) -> String {
        date.formatted(date: .omitted, time: .shortened)
    }
}

// MARK: - Full Fasting Detail, Preset Customizer & Reminders Sheet

struct FastingDetailSheet: View {
    @EnvironmentObject private var container: AppContainer
    @Environment(\.dismiss) private var dismiss

    let onChanged: () -> Void

    @State private var activeSession: FastingSession?
    @State private var recentSessions: [FastingSession] = []
    @State private var showRemainingCountdown = false
    @State private var customHoursText: String = "16"
    @State private var backdatedStartDate: Date = Date()
    @State private var useBackdatedStart = false
    @State private var authState: FastingNotificationAuthorizationState = .notDetermined
    @State private var showEndConfirmation = false
    @State private var statusBanner: String?
    @FocusState private var isCustomHoursFocused: Bool

    private var settings: FastingSettings {
        container.userProfile.fastingSettings
    }

    private var stats: FastingStats {
        FastingService.computeStats(from: recentSessions)
    }

    private var completedHistory: [FastingSession] {
        recentSessions.filter { !$0.isActive }
    }

    var body: some View {
        NavigationStack {
            List {
                timerHeroSection
                presetsSection
                remindersSection
                statsAndHistorySection
            }
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle("Fasting Tracker")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("Done") {
                        isCustomHoursFocused = false
                        commitCustomHours()
                    }
                }
            }
            .onAppear {
                reloadAll()
                customHoursText = Self.formatHoursNumber(settings.customFastingHours)
                Task {
                    authState = await container.fastingService.notificationAuthorizationStatus()
                }
            }
            .confirmationDialog(
                "End Current Fast?",
                isPresented: $showEndConfirmation,
                titleVisibility: .visible
            ) {
                Button("End & Save Fast") {
                    endActiveFast(discard: false)
                }
                Button("Discard Fast", role: .destructive) {
                    endActiveFast(discard: true)
                }
                Button("Keep Fasting", role: .cancel) {}
            }
        }
    }

    // MARK: - Section 1: Live Timer Hero

    private var timerHeroSection: some View {
        Section {
            if let session = activeSession {
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    activeHeroBody(session: session, now: context.date)
                }
            } else {
                idleHeroBody
            }

            if let statusBanner {
                Text(statusBanner)
                    .font(.caption)
                    .foregroundStyle(Color.secondary)
            }
        }
    }

    @ViewBuilder
    private func activeHeroBody(session: FastingSession, now: Date) -> some View {
        let progress = session.progress(at: now)
        let reachedGoal = session.didReachGoal(at: now)
        let ringColor: Color = reachedGoal ? .green : .accentColor
        let phase = session.currentPhase(at: now)
        let displayedTime: String = showRemainingCountdown && !reachedGoal
            ? FastingService.formatClockDuration(session.remainingSeconds(at: now))
            : FastingService.formatClockDuration(session.elapsedSeconds(at: now))

        VStack(spacing: 14) {
            Button {
                withAnimation(.easeInOut(duration: 0.15)) {
                    showRemainingCountdown.toggle()
                }
            } label: {
                ZStack {
                    Circle()
                        .stroke(Color.secondary.opacity(0.16), lineWidth: 14)
                    Circle()
                        .trim(from: 0, to: progress)
                        .stroke(ringColor, style: StrokeStyle(lineWidth: 14, lineCap: .round))
                        .rotationEffect(.degrees(-90))

                    VStack(spacing: 4) {
                        Text(showRemainingCountdown && !reachedGoal ? "Remaining" : "Elapsed (\(Int((progress * 100).rounded()))%)")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(Color.secondary)
                        Text(displayedTime)
                            .font(.system(size: 30, weight: .bold, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(Color.primary)
                        HStack(spacing: 4) {
                            Image(systemName: phase.systemImage)
                                .font(.caption2)
                            Text(reachedGoal ? "Goal Complete!" : phase.title)
                                .font(.caption2.weight(.semibold))
                        }
                        .foregroundStyle(ringColor)
                    }
                }
                .frame(width: 184, height: 184)
            }
            .buttonStyle(.plain)
            .frame(maxWidth: .infinity)
            .padding(.top, 4)

            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Started")
                        .font(.caption2)
                        .foregroundStyle(Color.secondary)
                    Text(session.startedAt.formatted(date: .abbreviated, time: .shortened))
                        .font(.caption.weight(.semibold))
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 2) {
                    Text("Target (\(session.planBadge))")
                        .font(.caption2)
                        .foregroundStyle(Color.secondary)
                    Text(session.targetEndDate.formatted(date: .abbreviated, time: .shortened))
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(ringColor)
                }
            }
            .padding(.horizontal, 4)

            DatePicker(
                "Adjust Start Time",
                selection: Binding(
                    get: { session.startedAt },
                    set: { newStart in
                        updateActiveStartTime(newStart)
                    }
                ),
                in: Date().addingTimeInterval(-72 * 3600)...Date(),
                displayedComponents: [.date, .hourAndMinute]
            )
            .font(.subheadline)

            Button {
                showEndConfirmation = true
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: reachedGoal ? "checkmark.circle.fill" : "stop.circle.fill")
                    Text(reachedGoal ? "Complete & Save Fast" : "End Fast")
                }
                .font(.headline)
                .foregroundStyle(Color.white)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
                .background(ringColor)
                .clipShape(RoundedRectangle(cornerRadius: 12))
            }
            .buttonStyle(.plain)
        }
        .padding(.vertical, 6)
    }

    private var idleHeroBody: some View {
        VStack(spacing: 14) {
            ZStack {
                Circle()
                    .stroke(Color.secondary.opacity(0.16), lineWidth: 12)
                VStack(spacing: 4) {
                    Image(systemName: "moon.stars.fill")
                        .font(.title2)
                        .foregroundStyle(Color.accentColor)
                    Text(settings.planDisplayName)
                        .font(.title2.bold())
                    Text("\(FastingService.formatHoursLabel(settings.effectiveFastingHours)) fast · \(FastingService.formatHoursLabel(settings.effectiveEatingHours)) eat")
                        .font(.caption2)
                        .foregroundStyle(Color.secondary)
                }
            }
            .frame(width: 162, height: 162)
            .frame(maxWidth: .infinity)
            .padding(.top, 4)

            Toggle("Already stopped eating earlier?", isOn: $useBackdatedStart)
                .font(.subheadline)

            if useBackdatedStart {
                DatePicker(
                    "Fast Started",
                    selection: $backdatedStartDate,
                    in: Date().addingTimeInterval(-48 * 3600)...Date(),
                    displayedComponents: [.date, .hourAndMinute]
                )
                .font(.subheadline)
            }

            Button {
                let startAt = useBackdatedStart ? min(backdatedStartDate, Date()) : Date()
                startFast(at: startAt)
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "play.fill")
                    Text("Start \(settings.planDisplayName) Fast")
                }
                .font(.headline)
                .foregroundStyle(Color.white)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
                .background(Color.accentColor)
                .clipShape(RoundedRectangle(cornerRadius: 12))
            }
            .buttonStyle(.plain)
        }
        .padding(.vertical, 6)
    }

    // MARK: - Section 2: Customizable Presets

    private var presetsSection: some View {
        Section {
            let columns = [
                GridItem(.flexible(), spacing: 8),
                GridItem(.flexible(), spacing: 8),
                GridItem(.flexible(), spacing: 8),
                GridItem(.flexible(), spacing: 8)
            ]

            LazyVGrid(columns: columns, spacing: 8) {
                ForEach(FastingPreset.allCases) { preset in
                    let isSelected = settings.preset == preset
                    Button {
                        selectPreset(preset)
                    } label: {
                        VStack(spacing: 3) {
                            Text(preset.displayLabel)
                                .font(.subheadline.weight(.bold))
                                .foregroundStyle(isSelected ? Color.white : Color.primary)
                            Text(preset == .custom ? "1–72h" : "\(Int(preset.fixedFastingHours ?? 16))h")
                                .font(.caption2)
                                .foregroundStyle(isSelected ? Color.white.opacity(0.88) : Color.secondary)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                        .background(isSelected ? Color.accentColor : Color(.tertiarySystemFill))
                        .clipShape(RoundedRectangle(cornerRadius: 10))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.vertical, 4)

            if settings.preset == .custom {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 8) {
                        Text("Custom Fast Length")
                        Spacer()
                        TextField("16", text: $customHoursText)
                            .keyboardType(.decimalPad)
                            .multilineTextAlignment(.trailing)
                            .monospacedDigit()
                            .frame(width: 72)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 5)
                            .background(Color(.tertiarySystemFill))
                            .clipShape(RoundedRectangle(cornerRadius: 8))
                            .focused($isCustomHoursFocused)
                            .onChange(of: customHoursText) { _, newText in
                                let normalized = newText
                                    .trimmingCharacters(in: .whitespacesAndNewlines)
                                    .replacingOccurrences(of: ",", with: ".")
                                if let parsed = Double(normalized),
                                   (AppConfig.Fasting.minCustomHours...AppConfig.Fasting.maxCustomHours).contains(parsed) {
                                    applyCustomHours(parsed)
                                }
                            }
                            .onChange(of: isCustomHoursFocused) { _, focused in
                                if !focused {
                                    commitCustomHours()
                                }
                            }
                        Text("hrs")
                            .font(.caption)
                            .foregroundStyle(Color.secondary)
                    }

                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach([13.0, 15.0, 16.5, 21.0, 22.0, 24.0, 36.0], id: \.self) { hours in
                                Button {
                                    isCustomHoursFocused = false
                                    customHoursText = Self.formatHoursNumber(hours)
                                    applyCustomHours(hours)
                                } label: {
                                    Text(FastingService.formatHoursLabel(hours))
                                        .font(.caption.monospacedDigit().weight(.semibold))
                                        .foregroundStyle(Color.primary)
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 6)
                                        .background(Color(.tertiarySystemFill))
                                        .clipShape(Capsule())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
                .padding(.vertical, 4)
            }
        } header: {
            Text("Fasting Schedule")
        } footer: {
            Text(activeSession != nil
                 ? "Switching presets updates your active fast goal and reschedules your stop reminder automatically."
                 : "Pick a standard intermittent fasting window (16:8, 17:7, 18:6, etc.) or enter any custom duration from 1 to 72 hours.")
        }
    }

    // MARK: - Section 3: Local Notification Reminders

    private var remindersSection: some View {
        Section {
            Toggle(
                "Fasting Reminders",
                isOn: Binding(
                    get: { settings.remindersEnabled },
                    set: { enable in
                        toggleReminders(enable)
                    }
                )
            )

            if authState == .denied {
                HStack(spacing: 10) {
                    Image(systemName: "bell.slash.fill")
                        .foregroundStyle(Color.orange)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Notifications Disabled in iOS Settings")
                            .font(.caption.weight(.semibold))
                        Text("Allow notifications for Calorie Counter to get start & stop fast alerts.")
                            .font(.caption2)
                            .foregroundStyle(Color.secondary)
                    }
                    Spacer()
                    Button("Settings") {
                        if let url = URL(string: UIApplication.openSettingsURLString) {
                            UIApplication.shared.open(url)
                        }
                    }
                    .font(.caption.weight(.semibold))
                    .buttonStyle(.bordered)
                }
            }

            if settings.remindersEnabled {
                Toggle(
                    "Remind to Start Fast",
                    isOn: Binding(
                        get: { settings.remindToStartEnabled },
                        set: { newValue in
                            updateSettings { $0.remindToStartEnabled = newValue }
                        }
                    )
                )

                if settings.remindToStartEnabled {
                    DatePicker(
                        "Daily Start Time",
                        selection: Binding(
                            get: { settings.preferredStartDate() },
                            set: { newDate in
                                let comps = Calendar.current.dateComponents([.hour, .minute], from: newDate)
                                updateSettings {
                                    $0.preferredStartHour = comps.hour ?? AppConfig.Fasting.defaultStartHour
                                    $0.preferredStartMinute = comps.minute ?? AppConfig.Fasting.defaultStartMinute
                                }
                            }
                        ),
                        displayedComponents: .hourAndMinute
                    )
                }

                Toggle(
                    "Remind to Stop Fast",
                    isOn: Binding(
                        get: { settings.remindToStopEnabled },
                        set: { newValue in
                            updateSettings { $0.remindToStopEnabled = newValue }
                        }
                    )
                )
            }
        } header: {
            Text("Start & Stop Reminders")
        } footer: {
            Text(reminderFooterDescription)
        }
    }

    private var reminderFooterDescription: String {
        guard settings.remindersEnabled else {
            return "100% on-device iOS notifications remind you when to begin fasting and celebrate when your target fast ends."
        }
        var parts: [String] = []
        if settings.remindToStartEnabled {
            let startStr = settings.preferredStartDate().formatted(date: .omitted, time: .shortened)
            parts.append("Daily start alert at \(startStr) (automatically skipped if you're already fasting)")
        }
        if settings.remindToStopEnabled {
            if let active = activeSession, active.targetEndDate > Date() {
                parts.append("Stop alert scheduled for \(active.targetEndDate.formatted(date: .abbreviated, time: .shortened))")
            } else {
                parts.append("Stop alert fires \(FastingService.formatHoursLabel(settings.effectiveFastingHours)) after you start")
            }
        }
        return parts.isEmpty
            ? "Enable at least one reminder toggle above to receive alerts."
            : parts.joined(separator: " • ") + "."
    }

    // MARK: - Section 4: Stats & History

    private var statsAndHistorySection: some View {
        Section("Streak & Recent Fasts") {
            HStack {
                statTile(title: "Streak", value: "\(stats.currentStreak)", unit: stats.currentStreak == 1 ? "fast" : "fasts")
                Divider()
                statTile(
                    title: "Average",
                    value: stats.totalCompletedCount > 0 ? String(format: "%.1f", stats.averageCompletedHours) : "—",
                    unit: stats.totalCompletedCount > 0 ? "hrs" : ""
                )
                Divider()
                statTile(
                    title: "Longest",
                    value: stats.totalCompletedCount > 0 ? String(format: "%.1f", stats.longestFastHours) : "—",
                    unit: stats.totalCompletedCount > 0 ? "hrs" : ""
                )
            }
            .padding(.vertical, 4)

            if completedHistory.isEmpty {
                Text("Completed fasts will appear here once you finish your first fast.")
                    .font(.caption)
                    .foregroundStyle(Color.secondary)
            } else {
                ForEach(completedHistory.prefix(10)) { session in
                    HStack {
                        Image(systemName: session.didReachGoal() ? "checkmark.circle.fill" : "clock.badge.checkmark")
                            .foregroundStyle(session.didReachGoal() ? Color.green : Color.secondary)

                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text(FastingService.formatCompactDuration(session.elapsedSeconds()))
                                    .font(.subheadline.weight(.semibold))
                                Text(session.planBadge)
                                    .font(.caption2.weight(.medium))
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 1)
                                    .background(Color(.tertiarySystemFill))
                                    .clipShape(Capsule())
                            }
                            Text("\(session.startedAt.formatted(date: .abbreviated, time: .shortened)) → \((session.endedAt ?? Date()).formatted(date: .omitted, time: .shortened))")
                                .font(.caption2)
                                .foregroundStyle(Color.secondary)
                        }

                        Spacer()
                    }
                }
                .onDelete(perform: deleteHistorySessions)
            }
        }
    }

    private func statTile(title: String, value: String, unit: String) -> some View {
        VStack(spacing: 2) {
            Text(title)
                .font(.caption2)
                .foregroundStyle(Color.secondary)
            HStack(alignment: .firstTextBaseline, spacing: 2) {
                Text(value)
                    .font(.headline.monospacedDigit())
                if !unit.isEmpty {
                    Text(unit)
                        .font(.caption2)
                        .foregroundStyle(Color.secondary)
                }
            }
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: - Actions

    private func reloadAll() {
        activeSession = container.fastingService.activeSession()
        recentSessions = container.fastingService.recentSessions(limit: 30)
    }

    private func startFast(at date: Date) {
        Task {
            _ = try? await container.fastingService.startFast(at: date, settings: settings)
            useBackdatedStart = false
            reloadAll()
            onChanged()
        }
    }

    private func updateActiveStartTime(_ newStart: Date) {
        Task {
            _ = try? await container.fastingService.updateActiveFast(
                startedAt: newStart,
                settings: settings
            )
            reloadAll()
            onChanged()
        }
    }

    private func endActiveFast(discard: Bool) {
        Task {
            _ = try? await container.fastingService.endFast(
                at: Date(),
                discard: discard,
                settings: settings
            )
            reloadAll()
            onChanged()
        }
    }

    private func selectPreset(_ preset: FastingPreset) {
        isCustomHoursFocused = false
        updateSettings { updated in
            updated.preset = preset
            if let fixed = preset.fixedFastingHours {
                updated.customFastingHours = fixed
                customHoursText = Self.formatHoursNumber(fixed)
            }
        } updateActiveGoal: { true }
    }

    private func applyCustomHours(_ hours: Double) {
        let clamped = min(AppConfig.Fasting.maxCustomHours, max(AppConfig.Fasting.minCustomHours, hours))
        updateSettings { updated in
            updated.preset = .custom
            updated.customFastingHours = clamped
        } updateActiveGoal: { true }
    }

    private func commitCustomHours() {
        let normalized = customHoursText
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: ",", with: ".")
        if let parsed = Double(normalized) {
            let clamped = min(AppConfig.Fasting.maxCustomHours, max(AppConfig.Fasting.minCustomHours, parsed))
            customHoursText = Self.formatHoursNumber(clamped)
            applyCustomHours(clamped)
        } else {
            customHoursText = Self.formatHoursNumber(settings.customFastingHours)
        }
    }

    private func toggleReminders(_ enable: Bool) {
        if !enable {
            updateSettings { $0.remindersEnabled = false }
            statusBanner = nil
            return
        }

        Task {
            let granted = await container.fastingService.requestNotificationPermission()
            authState = await container.fastingService.notificationAuthorizationStatus()
            if granted {
                updateSettings { $0.remindersEnabled = true }
                statusBanner = "Fasting reminders enabled."
            } else {
                updateSettings { $0.remindersEnabled = false }
                statusBanner = "Notification permission was declined. Enable it in iPhone Settings."
            }
        }
    }

    private func updateSettings(
        _ mutate: (inout FastingSettings) -> Void,
        updateActiveGoal: () -> Bool = { false }
    ) {
        var profile = container.userProfile
        mutate(&profile.fastingSettings)
        container.saveProfile(profile)

        let updatedSettings = profile.fastingSettings
        let shouldUpdateActive = updateActiveGoal()
        Task {
            if shouldUpdateActive, activeSession != nil {
                _ = try? await container.fastingService.updateActiveFast(
                    preset: updatedSettings.preset,
                    targetHours: updatedSettings.effectiveFastingHours,
                    settings: updatedSettings
                )
            } else {
                await container.fastingService.syncNotifications(
                    activeSession: activeSession,
                    settings: updatedSettings
                )
            }
            reloadAll()
            onChanged()
        }
    }

    private func deleteHistorySessions(at offsets: IndexSet) {
        let history = Array(completedHistory.prefix(10))
        let idsToDelete = offsets.compactMap { idx -> String? in
            guard idx < history.count else { return nil }
            return history[idx].id
        }
        Task {
            for id in idsToDelete {
                try? await container.fastingService.deleteSession(id: id, settings: settings)
            }
            reloadAll()
            onChanged()
        }
    }

    private static func formatHoursNumber(_ hours: Double) -> String {
        if abs(hours.rounded() - hours) < 0.05 {
            return "\(Int(hours.rounded()))"
        }
        return String(format: "%.1f", hours)
    }
}

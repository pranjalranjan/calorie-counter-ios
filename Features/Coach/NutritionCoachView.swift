import SwiftUI
import UIKit

/// Dedicated AI Nutrition Coach & Health Advisor tab:
/// - Displays live daily snapshot (remaining budget, protein, fasting status)
/// - Surfaces deterministic on-device macro warnings & micronutrient over/underbudget guidance (0 API calls)
/// - Lets the user ask whether eating any dish/craving fits today and returns structured verdicts + smart cooking/ingredient tweaks
struct NutritionCoachView: View {
    @EnvironmentObject private var container: AppContainer
    let onGoToProfile: () -> Void

    @State private var snapshot: CoachDailySnapshot?
    @State private var messages: [CoachMessage] = []
    @State private var questionText: String = ""
    @State private var isConsulting = false
    @State private var consultStartedAt: Date = Date()
    @State private var consultTask: Task<Void, Never>?
    @State private var activeConsultID: UUID?
    @State private var errorMessage: String?
    @State private var showAllAdvisories = false
    @FocusState private var isInputFocused: Bool

    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        if !container.hasGeminiKey {
                            missingKeyCard
                        }

                        if let snapshot {
                            liveSnapshotStrip(snapshot)
                            healthInsightsCard(snapshot)
                        }

                        if messages.isEmpty {
                            starterPromptsCard
                        } else {
                            conversationSection
                        }

                        if isConsulting {
                            thinkingCard
                                .id("coach_thinking")
                        }

                        if let errorMessage {
                            Text(errorMessage)
                                .font(.caption)
                                .foregroundStyle(Color.red)
                                .padding(10)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(Color.red.opacity(0.10))
                                .clipShape(RoundedRectangle(cornerRadius: 10))
                        }

                        Color.clear
                            .frame(height: 8)
                            .id("coach_bottom")
                    }
                    .padding()
                }
                .scrollDismissesKeyboard(.interactively)
                .onChange(of: messages.count) { _, _ in
                    withAnimation {
                        proxy.scrollTo("coach_bottom", anchor: .bottom)
                    }
                }
                .onChange(of: isConsulting) { _, consulting in
                    if consulting {
                        withAnimation {
                            proxy.scrollTo("coach_thinking", anchor: .bottom)
                        }
                    }
                }
            }
            .safeAreaInset(edge: .bottom) {
                composerBar
            }
            .navigationTitle("Nutrition Coach")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    HStack(spacing: 12) {
                        if !messages.isEmpty {
                            Button {
                                cancelConsult()
                                messages = []
                                errorMessage = nil
                            } label: {
                                Image(systemName: "trash")
                            }
                            .accessibilityLabel("Clear conversation")
                        }

                        Button {
                            reloadSnapshot()
                        } label: {
                            Image(systemName: "arrow.clockwise")
                        }
                        .accessibilityLabel("Refresh today's nutrition snapshot")
                    }
                }
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("Done") { dismissKeyboard() }
                }
            }
            .onAppear {
                reloadSnapshot()
            }
            .onChange(of: container.mealDataVersion) { _, _ in
                reloadSnapshot()
            }
        }
    }

    // MARK: - Missing Key Card

    private var missingKeyCard: some View {
        Button(action: onGoToProfile) {
            HStack(spacing: 12) {
                Image(systemName: "key.fill")
                    .foregroundStyle(Color.orange)
                    .font(.title3)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Connect Gemini API Key for AI Coaching")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Color.primary)
                    Text("On-device macro & micronutrient alerts below work offline anytime.")
                        .font(.caption)
                        .foregroundStyle(Color.secondary)
                }
                Spacer()
                Image(systemName: "chevron.right")
                    .foregroundStyle(Color.secondary)
            }
            .padding(12)
            .background(Color.orange.opacity(0.12))
            .clipShape(RoundedRectangle(cornerRadius: 12))
        }
        .buttonStyle(.plain)
    }

    // MARK: - Live Snapshot Pills

    private func liveSnapshotStrip(_ snap: CoachDailySnapshot) -> some View {
        let remKcal = Int(snap.remainingBudgetKcal.rounded())
        let budgetColor: Color = remKcal >= 0 ? .green : .orange
        let proteinTarget = Int(container.userProfile.dailyProteinTargetG.rounded())
        let proteinEaten = Int(snap.eatenMacros.proteinG.rounded())
        let proteinColor: Color = proteinEaten >= proteinTarget ? .green : .blue

        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                snapshotPill(
                    icon: "flame.fill",
                    color: budgetColor,
                    text: remKcal >= 0 ? "\(remKcal) kcal left" : "\(abs(remKcal)) kcal over"
                )

                snapshotPill(
                    icon: "figure.strengthtraining.traditional",
                    color: proteinColor,
                    text: "Protein \(proteinEaten)/\(proteinTarget)g"
                )

                if let fast = snap.activeFast {
                    let label = fast.didReachGoal()
                        ? "Fast goal hit (\(fast.planBadge))"
                        : "Fasting • \(FastingService.formatCompactDuration(fast.remainingSeconds())) left"
                    snapshotPill(
                        icon: "moon.stars.fill",
                        color: fast.didReachGoal() ? .green : .indigo,
                        text: label
                    )
                }

                let alertCount = snap.macroReport.warnings.count + snap.allPriorityAdvisories.count
                if alertCount > 0 {
                    snapshotPill(
                        icon: "exclamationmark.triangle.fill",
                        color: .orange,
                        text: "\(alertCount) health alert\(alertCount == 1 ? "" : "s")"
                    )
                }
            }
        }
    }

    private func snapshotPill(icon: String, color: Color, text: String) -> some View {
        HStack(spacing: 5) {
            Image(systemName: icon)
                .font(.caption2)
                .foregroundStyle(color)
            Text(text)
                .font(.caption.weight(.semibold))
                .foregroundStyle(Color.primary)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(color.opacity(0.14))
        .overlay(
            Capsule()
                .stroke(color.opacity(0.30), lineWidth: 0.8)
        )
        .clipShape(Capsule())
    }

    // MARK: - On-Device Macro & Micronutrient Health Advisor Card

    private func healthInsightsCard(_ snap: CoachDailySnapshot) -> some View {
        let macroWarnings = snap.macroReport.warnings
        let microAdvisories = snap.allPriorityAdvisories
        let totalCount = macroWarnings.count + microAdvisories.count

        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("Today's Health & Nutrient Radar", systemImage: "heart.text.square.fill")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Color.primary)
                Spacer()
                if totalCount > 0 {
                    Text("\(totalCount) item\(totalCount == 1 ? "" : "s")")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(Color.orange)
                } else {
                    Text("Balanced")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(Color.green)
                }
            }

            if totalCount == 0 {
                Text(snap.todayMeals.isEmpty
                     ? "Log your first meal today to see live macro watchlists and micronutrient recommendations here."
                     : "Your macros and tracked micronutrients look well balanced so far today!")
                    .font(.caption)
                    .foregroundStyle(Color.secondary)
            } else {
                let displayedMacros = showAllAdvisories ? macroWarnings : Array(macroWarnings.prefix(2))
                ForEach(displayedMacros) { item in
                    advisoryRow(
                        badge: item.status == .high ? "High" : "Low",
                        badgeColor: item.status == .high ? .red : .orange,
                        title: item.headline,
                        detail: item.guidance
                    )
                }

                let microLimit = showAllAdvisories ? microAdvisories.count : max(0, 3 - displayedMacros.count)
                let displayedMicros = Array(microAdvisories.prefix(microLimit))
                ForEach(displayedMicros) { adv in
                    advisoryRow(
                        badge: adv.issue.badgeLabel,
                        badgeColor: adv.issue == .overbudget ? .red : .orange,
                        title: adv.headline,
                        detail: adv.actionRecommendation
                    )
                }

                if totalCount > (displayedMacros.count + displayedMicros.count) || showAllAdvisories {
                    Button {
                        withAnimation(.easeInOut(duration: 0.2)) {
                            showAllAdvisories.toggle()
                        }
                    } label: {
                        Text(showAllAdvisories ? "Show fewer" : "Show all \(totalCount) nutrient alerts")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Color.accentColor)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(14)
        .background(Color(.secondarySystemGroupedBackground))
        .clipShape(RoundedRectangle(cornerRadius: 14))
    }

    private func advisoryRow(badge: String, badgeColor: Color, title: String, detail: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Text(badge)
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(badgeColor)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(badgeColor.opacity(0.16))
                .clipShape(Capsule())
                .padding(.top, 1)

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Color.primary)
                Text(detail)
                    .font(.caption2)
                    .foregroundStyle(Color.secondary)
            }
        }
    }

    // MARK: - Starter Prompts

    private var starterPromptsCard: some View {
        let prompts: [String] = {
            var list: [String] = [
                "Can I eat paneer tikka or masala dosa right now? Suggest healthy tweaks.",
                "What should I eat for my next meal to hit my goals?",
                "How do I fix today's macro & micronutrient gaps?",
                "Can I have a sweet snack right now, or what's a better swap?"
            ]
            if let snap = snapshot, snap.remainingBudgetKcal < 250 {
                list[1] = "I'm almost at my calorie budget — what light vegetarian option keeps me full?"
            }
            return list
        }()

        return VStack(alignment: .leading, spacing: 10) {
            Text("Ask Your Coach Anything")
                .font(.subheadline.weight(.semibold))
            Text("Ask whether a craving or dish fits your day — Coach checks your remaining calories, sugar/fat/fiber, active fast, and vitamin gaps, then suggests realistic cooking & ingredient tweaks.")
                .font(.caption)
                .foregroundStyle(Color.secondary)

            VStack(spacing: 8) {
                ForEach(prompts, id: \.self) { prompt in
                    Button {
                        askCoach(prompt)
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: "sparkles")
                                .font(.caption)
                                .foregroundStyle(Color.accentColor)
                            Text(prompt)
                                .font(.caption.weight(.medium))
                                .foregroundStyle(Color.primary)
                                .multilineTextAlignment(.leading)
                            Spacer()
                            Image(systemName: "arrow.up.circle.fill")
                                .foregroundStyle(Color.accentColor.opacity(0.8))
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 10)
                        .background(Color(.secondarySystemGroupedBackground))
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                    }
                    .buttonStyle(.plain)
                    .disabled(isConsulting || !container.hasGeminiKey)
                }
            }
        }
        .padding(.top, 2)
    }

    // MARK: - Conversation Messages

    private var conversationSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(messages) { message in
                if message.isUser {
                    HStack {
                        Spacer(minLength: 36)
                        Text(message.text)
                            .font(.subheadline)
                            .foregroundStyle(Color.white)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 10)
                            .background(Color.accentColor)
                            .clipShape(RoundedRectangle(cornerRadius: 16))
                    }
                } else if let advice = message.advice {
                    coachAdviceCard(advice)
                } else {
                    Text(message.text)
                        .font(.subheadline)
                        .padding(12)
                        .background(Color(.secondarySystemGroupedBackground))
                        .clipShape(RoundedRectangle(cornerRadius: 14))
                }
            }
        }
    }

    private func coachAdviceCard(_ advice: CoachAdviceResponse) -> some View {
        let accent: Color = {
            switch advice.verdict {
            case .yes: return .green
            case .withTweaks: return .orange
            case .avoid: return .red
            case .advice: return .blue
            }
        }()

        return VStack(alignment: .leading, spacing: 10) {
            // Verdict Badge + Headline
            HStack(spacing: 6) {
                Image(systemName: advice.verdict.systemImage)
                    .font(.caption.weight(.bold))
                Text(advice.verdict.badgeLabel)
                    .font(.caption.weight(.bold))
            }
            .foregroundStyle(accent)
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .background(accent.opacity(0.16))
            .clipShape(Capsule())

            Text(advice.headline)
                .font(.headline)
                .foregroundStyle(Color.primary)

            Text(advice.summary)
                .font(.subheadline)
                .foregroundStyle(Color.primary.opacity(0.9))

            if let impact = advice.estimatedImpact, !impact.isEmpty {
                HStack(spacing: 6) {
                    Image(systemName: "chart.bar.fill")
                        .font(.caption2)
                        .foregroundStyle(accent)
                    Text(impact)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Color.primary)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(Color(.tertiarySystemFill))
                .clipShape(RoundedRectangle(cornerRadius: 8))
            }

            if !advice.smartTweaks.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Label("Smart Tweaks to Make It Fit", systemImage: "wand.and.stars")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(Color.accentColor)

                    ForEach(advice.smartTweaks, id: \.self) { tweak in
                        HStack(alignment: .top, spacing: 6) {
                            Text("•")
                                .font(.caption.bold())
                                .foregroundStyle(Color.accentColor)
                            Text(tweak)
                                .font(.caption)
                                .foregroundStyle(Color.primary)
                        }
                    }
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.accentColor.opacity(0.08))
                .clipShape(RoundedRectangle(cornerRadius: 10))
            }

            if let microNote = advice.micronutrientNote, !microNote.isEmpty {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "leaf.fill")
                        .font(.caption)
                        .foregroundStyle(Color.green)
                        .padding(.top, 2)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Micronutrient & Health Note")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Color.green)
                        Text(microNote)
                            .font(.caption)
                            .foregroundStyle(Color.secondary)
                    }
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.green.opacity(0.08))
                .clipShape(RoundedRectangle(cornerRadius: 10))
            }

            if !advice.betterAlternatives.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Better / Alternative Ideas")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Color.secondary)

                    ForEach(advice.betterAlternatives, id: \.self) { alt in
                        Button {
                            askCoach("How can I prepare \(alt) to fit my remaining budget today?")
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: "arrow.turn.down.right")
                                    .font(.caption2)
                                    .foregroundStyle(Color.accentColor)
                                Text(alt)
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(Color.primary)
                                    .multilineTextAlignment(.leading)
                                Spacer()
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 7)
                            .background(Color(.tertiarySystemFill))
                            .clipShape(RoundedRectangle(cornerRadius: 9))
                        }
                        .buttonStyle(.plain)
                        .disabled(isConsulting)
                    }
                }
            }
        }
        .padding(14)
        .background(Color(.secondarySystemGroupedBackground))
        .overlay(
            RoundedRectangle(cornerRadius: 16)
                .stroke(accent.opacity(0.28), lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: 16))
    }

    // MARK: - Live Thinking Indicator

    private var thinkingCard: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let elapsed = max(0, Int(context.date.timeIntervalSince(consultStartedAt)))
            HStack(spacing: 10) {
                ProgressView()
                VStack(alignment: .leading, spacing: 2) {
                    Text("Coach is reviewing your day...")
                        .font(.subheadline.weight(.semibold))
                    Text("Checking remaining budget, macros, fasting & vitamin gaps")
                        .font(.caption2)
                        .foregroundStyle(Color.secondary)
                }
                Spacer()
                Text("\(elapsed)s")
                    .font(.caption.monospacedDigit().weight(.semibold))
                    .foregroundStyle(Color.accentColor)
                Button("Cancel") {
                    cancelConsult()
                }
                .font(.caption.weight(.semibold))
                .foregroundStyle(Color.secondary)
                .buttonStyle(.plain)
            }
            .padding(12)
            .background(Color(.secondarySystemGroupedBackground))
            .clipShape(RoundedRectangle(cornerRadius: 14))
        }
    }

    // MARK: - Bottom Composer

    private var composerBar: some View {
        let canSend = !questionText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && container.hasGeminiKey
            && !isConsulting

        return HStack(alignment: .bottom, spacing: 8) {
            TextField(
                "Ask e.g. \"Can I eat masala dosa tonight?\"",
                text: $questionText,
                axis: .vertical
            )
            .lineLimit(1...4)
            .focused($isInputFocused)
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .background(Color(.secondarySystemGroupedBackground))
            .clipShape(RoundedRectangle(cornerRadius: 18))

            Button {
                let text = questionText
                questionText = ""
                askCoach(text)
            } label: {
                Image(systemName: "arrow.up.circle.fill")
                    .font(.system(size: 32))
                    .foregroundStyle(canSend ? Color.accentColor : Color.secondary.opacity(0.4))
            }
            .buttonStyle(.plain)
            .disabled(!canSend)
            .accessibilityLabel("Ask Coach")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(.ultraThinMaterial)
    }

    // MARK: - Actions

    private func reloadSnapshot() {
        snapshot = container.consultantService.buildDailySnapshot(profile: container.userProfile)
    }

    private func askCoach(_ rawQuestion: String) {
        let trimmed = rawQuestion.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        dismissKeyboard()

        reloadSnapshot()
        guard let currentSnapshot = snapshot else { return }

        let priorHistory = messages
        messages.append(CoachMessage(isUser: true, text: trimmed))
        errorMessage = nil

        consultTask?.cancel()
        let runID = UUID()
        activeConsultID = runID
        isConsulting = true
        consultStartedAt = Date()

        let profile = container.userProfile

        consultTask = Task {
            defer {
                Task { @MainActor in
                    guard activeConsultID == runID else { return }
                    isConsulting = false
                    consultTask = nil
                }
            }

            do {
                let advice = try await container.consultantService.consult(
                    question: trimmed,
                    history: priorHistory,
                    snapshot: currentSnapshot,
                    profile: profile
                )
                await MainActor.run {
                    guard activeConsultID == runID else { return }
                    messages.append(CoachMessage(isUser: false, text: advice.summary, advice: advice))
                }
            } catch is CancellationError {
                // Cancelled intentionally by user
            } catch {
                await MainActor.run {
                    guard activeConsultID == runID else { return }
                    errorMessage = error.localizedDescription
                }
            }
        }
    }

    private func cancelConsult() {
        activeConsultID = nil
        consultTask?.cancel()
        consultTask = nil
        isConsulting = false
    }

    private func dismissKeyboard() {
        isInputFocused = false
        UIApplication.shared.sendAction(
            #selector(UIResponder.resignFirstResponder),
            to: nil,
            from: nil,
            for: nil
        )
    }
}

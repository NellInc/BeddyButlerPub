import AppKit
import Foundation
import SwiftUI

extension View {
    @ViewBuilder
    func badgeActionStyle(primary: Bool) -> some View {
        if primary {
            primaryGlassButton()
        } else {
            buttonStyle(BeddySecondaryButtonStyle())
        }
    }
}

struct TonightPresentation {
    let panelTitle: String
    let statusTitle: String
    let statusColor: Color
    let eyebrow: String
    let value: String
    let date: Date?
    let detail: String
    let symbol: String
    let accent: Color
    let orbColors: [Color]

    /// Faint stays on the dot and capsule but is too low in contrast for the status text.
    var statusTextColor: Color {
        statusColor == BeddyPalette.faint ? BeddyPalette.muted : statusColor
    }

    init(state: ButlerEveningState, delivery: NudgeDelivery, hasActivatedSchedule: Bool = true) {
        switch state {
        case .awaitingSetup:
            panelTitle = "Good evening."
            statusTitle = "Awaiting setup"
            statusColor = BeddyPalette.faint
            eyebrow = "NEXT NUDGE"
            value = "Not started"
            date = nil
            detail = "Choose your bedtime in Preferences."
            symbol = "moon.zzz.fill"
            accent = BeddyPalette.blue
            orbColors = [BeddyPalette.blueBright, BeddyPalette.orbBottom]
        case .finishedTonight(let nextNudge):
            panelTitle = "Good night."
            statusTitle = "Finished"
            statusColor = BeddyPalette.violet
            eyebrow = "NEXT REMINDER"
            value = nextNudge.map { LocalizedScheduleText.time($0) } ?? "No plans"
            date = nextNudge
            detail = nextNudge == nil ? "No further reminders scheduled" : ""
            symbol = "moon.zzz.fill"
            accent = BeddyPalette.violet
            orbColors = [Color(red: 196 / 255, green: 204 / 255, blue: 1), BeddyPalette.violet]
        case .visualNudgeWaiting(let count, _, _, _):
            panelTitle = hasActivatedSchedule ? "A nudge is waiting" : "Badge preview waiting"
            statusTitle = hasActivatedSchedule ? "Waiting" : "Badge preview"
            statusColor = BeddyPalette.warm
            eyebrow = hasActivatedSchedule ? "NUDGE WAITING" : "BADGE PREVIEW"
            value = count == 1 ? "Ready" : "\(count) waiting"
            date = nil
            detail =
                hasActivatedSchedule
                ? "Acknowledge to clear the moon badge."
                : "Acknowledge to clear the preview moon badge."
            symbol = MenuBarIcon.nudgeSymbol
            accent = BeddyPalette.warm
            orbColors = [Color(red: 252 / 255, green: 212 / 255, blue: 158 / 255), BeddyPalette.warm]
        case .snoozed(let until):
            panelTitle = "Quiet for a moment"
            statusTitle = "Snoozed"
            statusColor = BeddyPalette.warm
            eyebrow = "SNOOZED UNTIL"
            value = LocalizedScheduleText.time(until)
            date = until
            detail = "Reminders will resume automatically"
            symbol = "timer"
            accent = BeddyPalette.warm
            orbColors = [Color(red: 252 / 255, green: 212 / 255, blue: 158 / 255), BeddyPalette.warm]
        case .paused(let until):
            panelTitle = "Rest easy for now"
            statusTitle = "Paused"
            statusColor = BeddyPalette.warm
            eyebrow = "PAUSED UNTIL"
            value = LocalizedScheduleText.time(until)
            date = until
            detail = "Tonight’s reminders are taking a break"
            symbol = "pause.fill"
            accent = BeddyPalette.warm
            orbColors = [Color(red: 252 / 255, green: 212 / 255, blue: 158 / 255), BeddyPalette.warm]
        case .scheduled(let nextNudge, let personality):
            panelTitle = "Wind down gently"
            statusTitle = "On duty"
            statusColor = BeddyPalette.success
            eyebrow = "NEXT NUDGE"
            value = LocalizedScheduleText.time(nextNudge)
            date = nextNudge
            symbol = "moon.zzz.fill"
            switch delivery {
            case .sound:
                detail = "\(personality.title) Butler · Sound"
            case .visual:
                detail = "Persistent visual badge"
            case .both:
                detail = "\(personality.title) Butler · Sound + badge"
            }
            if delivery == .visual {
                accent = BeddyPalette.violet
                orbColors = [Color(red: 196 / 255, green: 204 / 255, blue: 1), BeddyPalette.violet]
            } else {
                switch personality {
                case .shy:
                    accent = BeddyPalette.blue
                    orbColors = [BeddyPalette.blueBright, BeddyPalette.orbBottom]
                case .insistent:
                    accent = BeddyPalette.violet
                    orbColors = [Color(red: 204 / 255, green: 198 / 255, blue: 1), BeddyPalette.violet]
                case .zombie:
                    accent = BeddyPalette.zombie
                    orbColors = [Color(red: 198 / 255, green: 235 / 255, blue: 174 / 255), BeddyPalette.zombie]
                }
            }
        case .noSchedule:
            panelTitle = "Check your bedtime"
            statusTitle = "Needs a schedule"
            statusColor = BeddyPalette.faint
            eyebrow = "NEXT NUDGE"
            value = "Waiting"
            date = nil
            detail = "Set a valid bedtime window in Preferences."
            symbol = "moon.zzz.fill"
            accent = BeddyPalette.blue
            orbColors = [BeddyPalette.blueBright, BeddyPalette.orbBottom]
        }
    }
}

@MainActor
struct TonightPopoverView: View {
    @ObservedObject var settings: AppSettings
    @ObservedObject var scheduler: ButlerTimer
    var staticCapture = false

    let openPreferences: () -> Void
    let openAbout: () -> Void
    let preview: () -> Void
    let acknowledge: () -> Void
    let snooze: () -> Void
    let finishTonight: () -> Void
    let undoFinishTonight: () -> Void
    let togglePause: () -> Void
    let pauseTonight: () -> Void
    let quit: () -> Void

    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    private var increasedContrast: Bool { contrast == .increased }

    var body: some View {
        let state = scheduler.eveningState
        let presentation = TonightPresentation(
            state: state,
            delivery: settings.nudgeDelivery,
            hasActivatedSchedule: settings.hasActivatedSchedule
        )
        ZStack {
            BeddyBackdrop()

            VStack(alignment: .leading, spacing: 18) {
                panelHeader(presentation)
                nextNudgeCard(presentation, state: state)
                if staticCapture {
                    scheduleSummary(at: Date(), accent: presentation.accent)
                } else {
                    TimelineView(.periodic(from: .now, by: 60)) { context in
                        scheduleSummary(at: context.date, accent: presentation.accent)
                    }
                }
                if case .finishedTonight = state {
                    Button {
                        undoFinishTonight()
                    } label: {
                        Text("Undo finish")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(BeddySecondaryButtonStyle())
                    .accessibilityIdentifier("popover.undoFinish")
                    .help("Resume reminders and restore any waiting menu bar badge.")
                }
                if case .visualNudgeWaiting(_, let nextNudge, let mutedUntil, let isSnoozed) = state {
                    Text(
                        !settings.hasActivatedSchedule
                            ? "Not started yet — set up Beddy Butler when ready."
                            : mutedUntil.map {
                                let verb = isSnoozed ? "snoozed" : "paused"
                                return "Reminders \(verb) until \(LocalizedScheduleText.dayAndTime($0))"
                            }
                                ?? "Next nudge: \(nextNudge.map { LocalizedScheduleText.dayAndTime($0) } ?? "none scheduled")"
                    )
                    .font(.callout)
                    .foregroundStyle(BeddyPalette.muted)
                }

                if scheduler.visualNudgePending {
                    Button {
                        acknowledge()
                    } label: {
                        Label("Acknowledge badge", systemImage: "checkmark.circle.fill")
                            .frame(maxWidth: .infinity)
                    }
                    .badgeActionStyle(primary: settings.hasActivatedSchedule)
                    .accessibilityIdentifier("popover.acknowledge")
                    .help("Clear the waiting visual bedtime badge.")
                }

                if !scheduler.hasFinishedTonight { actionGrid }
                if settings.hasActivatedSchedule { progressionFooter }
                utilityFooter
            }
            .padding(24)
        }
        .frame(width: 420)
        .foregroundStyle(BeddyPalette.ink)
        .tint(BeddyPalette.blue)
        .preferredColorScheme(.dark)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Beddy Butler Tonight panel")
    }

    private func panelHeader(_ presentation: TonightPresentation) -> some View {
        HStack(alignment: .top, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text("TONIGHT")
                    .font(.system(size: 12, weight: .bold))
                    .tracking(1.6)
                    .foregroundStyle(BeddyPalette.blue)
                Text(presentation.panelTitle)
                    .font(.system(size: 21, weight: .bold))
                    .tracking(-0.4)
                    .foregroundStyle(BeddyPalette.ink)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
            }

            Spacer(minLength: 8)

            HStack(spacing: 6) {
                Circle()
                    .fill(presentation.statusColor)
                    .frame(width: 6, height: 6)
                    .shadow(color: reduceTransparency ? .clear : presentation.statusColor, radius: 4)
                Text(presentation.statusTitle)
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(presentation.statusTextColor)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(
                reduceTransparency ? BeddyPalette.solidCard : presentation.statusColor.opacity(0.12),
                in: Capsule()
            )
            .overlay {
                if increasedContrast {
                    Capsule()
                        .strokeBorder(
                            BeddyPalette.highContrastBorder(reduceTransparency: reduceTransparency),
                            lineWidth: 1.5
                        )
                } else if reduceTransparency {
                    Capsule()
                        .strokeBorder(BeddyPalette.lineSolid, lineWidth: 1)
                }
            }
            .accessibilityLabel("Status: \(presentation.statusTitle)")
        }
    }

    private func nextNudgeCard(_ presentation: TonightPresentation, state: ButlerEveningState) -> some View {
        HStack(spacing: 0) {
            ZStack {
                LinearGradient(
                    colors: presentation.orbColors,
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
                Image(systemName: presentation.symbol)
                    .font(.system(size: 25, weight: .medium))
                    .foregroundStyle(BeddyPalette.orbGlyph)
            }
            .frame(width: 52, height: 52)
            .clipShape(RoundedRectangle(cornerRadius: 15, style: .continuous))
            .shadow(color: reduceTransparency ? .clear : presentation.accent.opacity(0.24), radius: 12, y: 6)
            .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 2) {
                Text(presentation.eyebrow)
                    .font(.system(size: 12, weight: .bold))
                    .tracking(1.2)
                    .foregroundStyle(BeddyPalette.cardEyebrow)
                Text(presentation.value)
                    .font(.system(size: 24, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .tracking(-0.7)
                    .foregroundStyle(BeddyPalette.ink)
                if let date = presentation.date {
                    Text(LocalizedScheduleText.dayLabel(date))
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(BeddyPalette.muted)
                }
                if !presentation.detail.isEmpty {
                    Text(presentation.detail)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(BeddyPalette.muted)
                }
            }
            .padding(.leading, 15)
            .frame(maxWidth: .infinity, alignment: .leading)

            // Only show a portrait when a voice is scheduled. Keep the face clear of the date and controls.
            if case .scheduled(_, let personality) = state, settings.nudgeDelivery.includesSound,
                let image = NSImage(named: personality.rigAssetName)
            {
                Color.clear
                    .frame(width: 68, height: 76)
                    .overlay(alignment: .top) {
                        Image(nsImage: image)
                            .resizable()
                            .interpolation(.high)
                            .scaledToFit()
                            .frame(width: 146)
                            .fixedSize(horizontal: false, vertical: true)
                            .offset(y: -12)
                    }
                    .accessibilityHidden(true)
            }
        }
        .padding(17)
        .clipShape(RoundedRectangle(cornerRadius: 17, style: .continuous))
        .background {
            if reduceTransparency {
                RoundedRectangle(cornerRadius: 17, style: .continuous)
                    .fill(BeddyPalette.solidCard)
            } else {
                LinearGradient(
                    colors: [presentation.accent.opacity(0.17), Color.white.opacity(0.04)],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
                .clipShape(RoundedRectangle(cornerRadius: 17, style: .continuous))
            }
        }
        .overlay {
            RoundedRectangle(cornerRadius: 17, style: .continuous)
                .strokeBorder(
                    increasedContrast
                        ? BeddyPalette.highContrastBorder(reduceTransparency: reduceTransparency)
                        : (reduceTransparency ? BeddyPalette.lineSolid : presentation.accent.opacity(0.20)),
                    lineWidth: increasedContrast ? 1.5 : 1
                )
        }
        .accessibilityElement(children: .combine)
    }

    private func scheduleSummary(at referenceDate: Date, accent: Color) -> some View {
        let presentation = Self.schedulePresentation(
            at: referenceDate,
            hasFinishedTonight: scheduler.hasFinishedTonight,
            finishedWindowEnd: settings.finishedWindowEnd,
            schedule: settings.weeklySchedule,
            primaryName: settings.primaryScheduleName,
            alternateName: settings.alternateScheduleName
        )
        let name = presentation?.name ?? settings.primaryScheduleName
        let times = presentation.map {
            (LocalizedScheduleText.time($0.window.start), LocalizedScheduleText.time($0.window.end))
        }
        let overnight =
            presentation.map {
                !Calendar.autoupdatingCurrent.isDate($0.window.start, inSameDayAs: $0.window.end)
            } ?? false
        let windowText = times.map { "\($0.0)  →  \($0.1)\(overnight ? " +1d" : "")" } ?? "No valid window"
        let spokenWindow = times.map { "\($0.0) to \($0.1)\(overnight ? " next day" : "")" } ?? "No valid window"
        let activeProgress: Double? = {
            guard !scheduler.hasFinishedTonight, let window = presentation?.window, window.contains(referenceDate),
                window.duration > 0
            else {
                return nil
            }
            return min(max(referenceDate.timeIntervalSince(window.start) / window.duration, 0.03), 1)
        }()

        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 14) {
                Text(name)
                    .foregroundStyle(BeddyPalette.muted)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 8)
                Text(windowText)
                    .layoutPriority(1)
                    .fontWeight(.semibold)
                    .foregroundStyle(BeddyPalette.scheduleTime)
                    .monospacedDigit()
                    .lineLimit(1)
            }
            .font(.system(size: 13))

            if let activeProgress {
                GeometryReader { proxy in
                    ZStack(alignment: .leading) {
                        Capsule()
                            .fill(
                                increasedContrast
                                    ? (reduceTransparency
                                        ? BeddyPalette.progressTrackHighContrast : Color.white.opacity(0.42))
                                    : (reduceTransparency
                                        ? BeddyPalette.progressTrackSolid : Color.white.opacity(0.10))
                            )
                        Capsule()
                            .fill(
                                LinearGradient(
                                    colors: [accent, BeddyPalette.blueBright],
                                    startPoint: .leading,
                                    endPoint: .trailing
                                )
                            )
                            .frame(width: max(8, proxy.size.width * activeProgress))
                    }
                }
                .frame(height: 4)
                .accessibilityHidden(true)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(name), \(spokenWindow)")
    }

    private var actionGrid: some View {
        VStack(spacing: 9) {
            HStack(spacing: 9) {
                Button {
                    preview()
                } label: {
                    Label(previewButtonLabel, systemImage: previewButtonSymbol)
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(BeddySecondaryButtonStyle())
                .accessibilityLabel(previewButtonAccessibilityLabel)
                .accessibilityIdentifier("popover.preview")
                .help(previewButtonHelp)

                Button {
                    snooze()
                } label: {
                    Label("Snooze \(settings.snoozeMinutes) min", systemImage: "timer")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(BeddySecondaryButtonStyle())
                .disabled(!scheduler.canSnooze)
                .help(
                    "Available during the bedtime window. Snooze stops at bedtime if the chosen duration would run past it."
                )
                .accessibilityLabel("Snooze \(settings.snoozeMinutes) minutes")
                .accessibilityIdentifier("popover.snooze")
            }

            if !settings.hasActivatedSchedule {
                Button {
                    openPreferences()
                } label: {
                    Label("Set up Beddy Butler", systemImage: "moon.stars")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(BeddyPrimaryButtonStyle(glow: BeddyPalette.blue))
                .accessibilityIdentifier("popover.setup")
            } else if scheduler.canSnooze || scheduler.isSnoozed {
                // Acknowledge badge is the primary action while a badge waits, so this steps back.
                if scheduler.visualNudgePending {
                    finishTonightButton.buttonStyle(BeddySecondaryButtonStyle())
                } else {
                    finishTonightButton.buttonStyle(BeddyPrimaryButtonStyle(glow: BeddyPalette.blue))
                }
            }

            if !scheduler.hasFinishedTonight {
                Button {
                    togglePause()
                } label: {
                    Label(
                        settings.isMuted() ? "Resume nudges" : "Pause tonight",
                        systemImage: settings.isMuted() ? "play.circle.fill" : "pause.circle"
                    )
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(BeddySubtleButtonStyle())
                .foregroundStyle(BeddyPalette.muted)
                .accessibilityIdentifier("popover.pause")
                .disabled(!settings.hasActivatedSchedule || (!settings.isMuted() && !scheduler.canPause))
                .help(
                    settings.isMuted()
                        ? "Resume bedtime reminders for tonight."
                        : "Pause reminders for the current or next bedtime window."
                )
            }

            if scheduler.isSnoozed {
                Button {
                    pauseTonight()
                } label: {
                    Label("Pause tonight", systemImage: "pause.circle")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(BeddySubtleButtonStyle())
                .foregroundStyle(BeddyPalette.muted)
                .accessibilityIdentifier("popover.pauseTonight")
                .help("Pause reminders for the current or next bedtime window.")
            }
        }
    }

    private var finishTonightButton: some View {
        Button {
            finishTonight()
        } label: {
            Text("I’m heading to bed")
                .frame(maxWidth: .infinity)
        }
        .accessibilityIdentifier("popover.finishTonight")
        .help(
            "Clear reminders and pause tonight."
        )
    }

    private var progressionFooter: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(footerModeTitle)
                .foregroundStyle(BeddyPalette.muted)
            Spacer(minLength: 8)
            Text(footerModeDetail)
                .fontWeight(.semibold)
                .foregroundStyle(BeddyPalette.blue)
        }
        .font(.system(size: 12))
        .padding(.top, 16)
        .overlay(alignment: .top) {
            Rectangle()
                .fill(
                    increasedContrast
                        ? BeddyPalette.highContrastBorder(reduceTransparency: reduceTransparency)
                        : (reduceTransparency ? BeddyPalette.lineSolid : Color.white.opacity(0.09))
                )
                .frame(height: increasedContrast ? 1.5 : 1)
        }
        .accessibilityElement(children: .combine)
    }

    private var utilityFooter: some View {
        HStack {
            Button("Preferences…") {
                openPreferences()
            }
            .keyboardShortcut(",")
            .accessibilityIdentifier("popover.preferences")
            .help("Open Beddy Butler Preferences.")

            Spacer()

            Button("About") {
                openAbout()
            }
            .accessibilityLabel("About Beddy Butler")
            .accessibilityIdentifier("popover.about")
            .help("Show information about Beddy Butler.")

            Spacer()

            Button("Quit") {
                quit()
            }
            .keyboardShortcut("q")
            .accessibilityIdentifier("popover.quit")
            .help("Quit Beddy Butler.")
        }
        .buttonStyle(BeddySubtleButtonStyle())
        .font(.system(size: 13, weight: .medium))
        .foregroundStyle(BeddyPalette.muted)
    }

    private var previewButtonLabel: String {
        switch settings.nudgeDelivery {
        case .sound: "Hear sample"
        case .visual: "Preview badge"
        case .both: "Preview both"
        }
    }

    private var previewButtonAccessibilityLabel: String {
        settings.nudgeDelivery == .both ? "Preview sound and badge" : previewButtonLabel
    }

    private var previewButtonHelp: String {
        switch settings.nudgeDelivery {
        case .sound: "Play a sample of the selected Butler voice."
        case .visual: "Show a preview of the persistent menu bar badge."
        case .both: "Play a voice sample and show a menu bar badge preview."
        }
    }

    private var previewButtonSymbol: String {
        settings.nudgeDelivery.includesSound ? "play.fill" : MenuBarIcon.nudgeSymbol
    }

    private var footerModeTitle: String {
        if settings.nudgeDelivery == .visual { return "Visual mode" }
        return settings.canEscalateVoice ? "Gradually firmer" : "Steady mode"
    }

    private var footerModeDetail: String {
        if settings.nudgeDelivery == .visual { return "Persistent badge" }
        return settings.canEscalateVoice
            ? "\(settings.personality.title) to \(settings.effectiveMaximumPersonality.title)"
            : settings.personality.title
    }

    static func schedulePresentation(
        at referenceDate: Date,
        hasFinishedTonight: Bool,
        finishedWindowEnd: Date?,
        schedule: WeeklyBedtimeSchedule,
        primaryName: String,
        alternateName: String,
        calendar: Calendar = .autoupdatingCurrent
    ) -> (name: String, window: BedtimeWindow)? {
        let queryDate =
            hasFinishedTonight
            ? max(finishedWindowEnd ?? referenceDate, referenceDate)
            : referenceDate
        guard
            let window = ScheduleCalculator(calendar: calendar).window(
                containingOrAfter: queryDate,
                schedule: schedule
            ),
            let selection = schedule.selection(for: window.anchorDay, calendar: calendar)
        else {
            return nil
        }

        let name =
            switch selection {
            case .primary: primaryName
            case .alternate: alternateName
            case .oneNightOverride: "Tonight’s adjustment"
            }
        return (name, window)
    }

}

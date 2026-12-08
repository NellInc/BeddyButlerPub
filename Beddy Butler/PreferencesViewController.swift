import AppKit
import SwiftUI

struct WallClockTime {
    static func date(
        for seconds: Int,
        relativeTo referenceDate: Date = Date(),
        calendar: Calendar = .autoupdatingCurrent
    ) -> Date {
        WallClockDateResolver.date(
            seconds: seconds,
            on: referenceDate,
            calendar: calendar
        ) ?? referenceDate
    }

    static func seconds(from date: Date, calendar: Calendar = .autoupdatingCurrent) -> Int {
        let components = calendar.dateComponents([.hour, .minute, .second], from: date)
        return (components.hour ?? 0) * 3_600
            + (components.minute ?? 0) * 60
            + (components.second ?? 0)
    }
}

enum LocalizedScheduleText {
    private struct CacheKey: Hashable {
        let kind: String
        let localeIdentifier: String
        let timeZoneIdentifier: String
        let calendarIdentifier: String
    }

    private final class FormatterCache: @unchecked Sendable {
        private let lock = NSLock()
        private var formatters: [CacheKey: DateFormatter] = [:]

        func string(from date: Date, key: CacheKey, build: () -> DateFormatter) -> String {
            lock.lock()
            defer { lock.unlock() }
            if let existing = formatters[key] {
                return existing.string(from: date)
            }
            if formatters.count >= 32 {
                formatters.removeAll(keepingCapacity: true)
            }
            let created = build()
            formatters[key] = created
            return created.string(from: date)
        }
    }

    private static let cache = FormatterCache()

    static func dayLabel(
        _ date: Date, relativeTo reference: Date = Date(), calendar: Calendar = .autoupdatingCurrent,
        locale: Locale = .autoupdatingCurrent
    ) -> String {
        if calendar.isDate(date, inSameDayAs: reference) { return "Today" }
        return template("EEEE d MMM", date: date, calendar: calendar, locale: locale)
    }

    static func shortDay(
        _ date: Date,
        calendar: Calendar = .autoupdatingCurrent,
        locale: Locale = .autoupdatingCurrent
    ) -> String {
        template("EEE d MMM", date: date, calendar: calendar, locale: locale)
    }

    static func dayAndTime(
        _ date: Date,
        locale: Locale = .autoupdatingCurrent,
        timeZone: TimeZone = .autoupdatingCurrent
    ) -> String {
        let key = CacheKey(
            kind: "template:EEE d MMM jm",
            localeIdentifier: locale.identifier,
            timeZoneIdentifier: timeZone.identifier,
            calendarIdentifier: ""
        )
        return cache.string(from: date, key: key) {
            let formatter = DateFormatter()
            formatter.locale = locale
            formatter.timeZone = timeZone
            formatter.setLocalizedDateFormatFromTemplate("EEE d MMM jm")
            return formatter
        }
    }

    static func time(
        _ date: Date,
        locale: Locale = .autoupdatingCurrent,
        timeZone: TimeZone = .autoupdatingCurrent
    ) -> String {
        let key = CacheKey(
            kind: "time:short",
            localeIdentifier: locale.identifier,
            timeZoneIdentifier: timeZone.identifier,
            calendarIdentifier: ""
        )
        return cache.string(from: date, key: key) {
            let formatter = DateFormatter()
            formatter.locale = locale
            formatter.timeZone = timeZone
            formatter.dateStyle = .none
            formatter.timeStyle = .short
            return formatter
        }
    }

    private static func template(
        _ format: String,
        date: Date,
        calendar: Calendar,
        locale: Locale
    ) -> String {
        let key = CacheKey(
            kind: "template:\(format)",
            localeIdentifier: locale.identifier,
            timeZoneIdentifier: calendar.timeZone.identifier,
            calendarIdentifier: String(describing: calendar.identifier)
        )
        return cache.string(from: date, key: key) {
            let formatter = DateFormatter()
            formatter.calendar = calendar
            formatter.timeZone = calendar.timeZone
            formatter.locale = locale
            formatter.setLocalizedDateFormatFromTemplate(format)
            return formatter
        }
    }
}

struct ScheduleDayPreview: Equatable {
    let dayLabel: String
    let selection: BedtimeScheduleSelection?
    let scheduleName: String?
    let compactRangeText: String
    let accessibilityText: String
    let hasValidWindow: Bool
}

private struct BedtimeRangePickers: View {
    let startLabel: String
    let startPickerLabel: String
    let startAccessibilityLabel: String?
    let startIdentifier: String
    let startSeconds: Int
    let updateStart: (Int) -> Void

    let bedLabel: String
    let bedNextDayLabel: String
    let bedPickerLabel: String
    let bedAccessibilityLabel: String?
    let bedIdentifier: String
    let bedSeconds: Int
    let updateBed: (Int) -> Void

    var body: some View {
        HStack(alignment: .bottom, spacing: 14) {
            VStack(alignment: .leading, spacing: 5) {
                Text(startLabel)
                    .font(.callout.weight(.medium))
                DatePicker(
                    startPickerLabel,
                    selection: timeBinding(seconds: startSeconds, update: updateStart),
                    displayedComponents: [.hourAndMinute]
                )
                .labelsHidden()
                .accessibilityLabel(startAccessibilityLabel ?? startPickerLabel)
                .accessibilityIdentifier(startIdentifier)
            }

            Image(systemName: "arrow.right")
                .foregroundStyle(.secondary)
                .padding(.bottom, 6)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 5) {
                Text(bedSeconds < startSeconds ? bedNextDayLabel : bedLabel)
                    .font(.callout.weight(.medium))
                DatePicker(
                    bedPickerLabel,
                    selection: timeBinding(seconds: bedSeconds, update: updateBed),
                    displayedComponents: [.hourAndMinute]
                )
                .labelsHidden()
                .accessibilityLabel(bedAccessibilityLabel ?? bedPickerLabel)
                .accessibilityIdentifier(bedIdentifier)
            }

            BeddyDurationBadge(startSeconds: startSeconds, bedSeconds: bedSeconds)
                .padding(.bottom, 2)

            Spacer()
        }
    }

    private func timeBinding(seconds: Int, update: @escaping (Int) -> Void) -> Binding<Date> {
        Binding(
            get: { WallClockTime.date(for: seconds) },
            set: { update((WallClockTime.seconds(from: $0) / 60) * 60) }
        )
    }
}

private struct WeekdayChoice: Identifiable {
    let weekday: Int
    let label: String
    let fullLabel: String

    var id: Int { weekday }
}

@MainActor
final class PreferencesWindowController: NSWindowController {
    init(
        settings: AppSettings,
        scheduler: ButlerTimer,
        loginItemManager: LoginItemManager,
        notificationManager: LocalNotificationManager
    ) {
        let content = PreferencesView(
            settings: settings,
            scheduler: scheduler,
            loginItemManager: loginItemManager,
            notificationManager: notificationManager
        )
        let hostingController = NSHostingController(rootView: content)
        let window = NSWindow(contentViewController: hostingController)
        window.title = "Beddy Butler Preferences"
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isMovableByWindowBackground = true
        window.backgroundColor = .clear
        window.appearance = NSAppearance(named: .darkAqua)
        window.setContentSize(NSSize(width: 720, height: 800))
        window.minSize = NSSize(width: 640, height: 420)
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.center()

        super.init(window: window)
        shouldCascadeWindows = false
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is unavailable")
    }

    func present() {
        guard let window else { return }
        let wasVisible = window.isVisible
        NSApp.activate(ignoringOtherApps: true)
        showWindow(nil)
        window.makeKeyAndOrderFront(nil)
        if !wasVisible {
            // AppKit would otherwise focus the schedule name with its text selected,
            // so one stray keystroke could rename the schedule. SwiftUI may assign
            // focus a turn later, hence the deferred clear.
            window.makeFirstResponder(nil)
            Task { @MainActor [weak window] in
                window?.makeFirstResponder(nil)
            }
        }
    }
}

private struct AnimatedButlerArtwork: View {
    enum Presentation {
        case header
        case preview
    }

    let personality: ButlerPersonality
    let presentation: Presentation
    let viewportHeight: CGFloat
    var staticCapture = false

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @State private var isWithinViewport = true

    var body: some View {
        artwork
            .background {
                if presentation == .preview, !reduceTransparency {
                    RadialGradient(
                        colors: [accent.opacity(0.24), accent.opacity(0.06), .clear],
                        center: .center,
                        startRadius: 8,
                        endRadius: 86
                    )
                    .frame(width: 164, height: 184)
                }
            }
            .shadow(color: accent.opacity(0.18), radius: 9, x: 0, y: 5)
            .animation(
                reduceMotion ? nil : .easeOut(duration: 0.24),
                value: personality
            )
            .background {
                GeometryReader { proxy in
                    let frame = proxy.frame(in: .named("beddy-preferences-scroll"))
                    Color.clear
                        .onAppear {
                            updateVisibility(frame)
                        }
                        .onChange(of: frame) { updatedFrame in
                            updateVisibility(updatedFrame)
                        }
                }
            }
            .accessibilityHidden(true)
    }

    @ViewBuilder
    private var artwork: some View {
        switch presentation {
        case .header:
            // The full-bleed asset; recent macOS pads and masks applicationIconImage.
            Image(nsImage: NSImage(named: "AppIcon") ?? NSApp.applicationIconImage)
                .resizable()
                .interpolation(.high)
                .scaledToFit()
                .frame(width: 108, height: 108)
                .background(BeddyPalette.nightLifted)
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .strokeBorder(BeddyPalette.lineStrong, lineWidth: 1)
                }
        case .preview:
            if staticCapture, let image = NSImage(named: personality.rigAssetName) {
                Image(nsImage: image)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFit()
                    .frame(width: 144, height: 172)
            } else {
                ButlerRiggedView(
                    personality: personality,
                    motionEnabled: !reduceMotion && isWithinViewport,
                    isVisible: isWithinViewport,
                    contentMode: .fit,
                    intensity: 1
                )
                .frame(width: 144, height: 172)
            }
        }
    }

    private func updateVisibility(_ frame: CGRect) {
        guard viewportHeight > 0 else { return }
        let isVisible = frame.maxY > -16 && frame.minY < viewportHeight + 16
        if isVisible != isWithinViewport {
            isWithinViewport = isVisible
        }
    }

    private var accent: Color {
        switch personality {
        case .shy: BeddyPalette.blue
        case .insistent: BeddyPalette.violet
        case .zombie: BeddyPalette.zombie
        }
    }
}

private struct ScheduleNameTextField: View {
    let placeholder: String
    let value: String
    let accessibilityLabel: String
    let accessibilityIdentifier: String
    let commit: (String) -> String

    @State private var draft: String
    @FocusState private var isFocused: Bool

    init(
        placeholder: String,
        value: String,
        accessibilityLabel: String,
        accessibilityIdentifier: String,
        commit: @escaping (String) -> String
    ) {
        self.placeholder = placeholder
        self.value = value
        self.accessibilityLabel = accessibilityLabel
        self.accessibilityIdentifier = accessibilityIdentifier
        self.commit = commit
        _draft = State(initialValue: value)
    }

    var body: some View {
        TextField(placeholder, text: $draft)
            .textFieldStyle(.roundedBorder)
            .focused($isFocused)
            .onSubmit(commitDraft)
            .onChange(of: isFocused) { focused in
                if !focused {
                    commitDraft()
                }
            }
            .onChange(of: value) { updatedValue in
                if !isFocused {
                    draft = updatedValue
                }
            }
            .accessibilityLabel(accessibilityLabel)
            .accessibilityIdentifier(accessibilityIdentifier)
    }

    private func commitDraft() {
        draft = commit(draft)
    }
}

struct PreferencesView: View {
    @ObservedObject var settings: AppSettings
    @ObservedObject var scheduler: ButlerTimer
    @ObservedObject var loginItemManager: LoginItemManager
    @ObservedObject var notificationManager: LocalNotificationManager
    let captureAllSections: Bool

    @State private var timeZoneIdentifier = TimeZone.autoupdatingCurrent.identifier
    @State private var scrollViewportHeight: CGFloat = 800
    @State private var showingRestoreDefaultsConfirmation = false
    @State private var showingTonightOverride: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    private var strongEdges: Bool { reduceTransparency || contrast == .increased }

    init(
        settings: AppSettings,
        scheduler: ButlerTimer,
        loginItemManager: LoginItemManager,
        notificationManager: LocalNotificationManager,
        captureAllSections: Bool = false
    ) {
        self.settings = settings
        self.scheduler = scheduler
        self.loginItemManager = loginItemManager
        self.notificationManager = notificationManager
        self.captureAllSections = captureAllSections
        _showingTonightOverride = State(initialValue: settings.tonightOverridePending())
    }

    @ViewBuilder
    var body: some View {
        if captureAllSections {
            ZStack {
                BeddyBackdrop()
                preferenceSections
                    .coordinateSpace(name: "beddy-preferences-scroll")
            }
            .frame(width: 720)
            .tint(BeddyPalette.blue)
            .preferredColorScheme(.dark)
        } else {
            ZStack {
                BeddyBackdrop()

                ScrollViewReader { proxy in
                    ScrollView {
                        preferenceSections
                    }
                    .coordinateSpace(name: "beddy-preferences-scroll")
                    .overlay(alignment: .top) {
                        // Backs the transparent title bar so scrolled content does not run under the window buttons.
                        LinearGradient(
                            colors: [BeddyPalette.nightLifted, BeddyPalette.nightLifted.opacity(0)],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                        .frame(height: 44)
                        .ignoresSafeArea(edges: .top)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                    }
                    .background {
                        GeometryReader { viewport in
                            Color.clear
                                .onAppear {
                                    scrollViewportHeight = viewport.size.height
                                }
                                .onChange(of: viewport.size.height) { updatedHeight in
                                    scrollViewportHeight = updatedHeight
                                }
                        }
                    }
                    .onReceive(
                        NotificationCenter.default.publisher(for: .beddyWelcomeGuideRequested, object: settings)
                    ) { _ in
                        // The Welcome card sits at the top, and may already be shown but scrolled away.
                        scrollToTop(proxy)
                    }
                    .onChange(of: settings.hasCompletedOnboarding) { _ in
                        scrollToTop(proxy)
                    }
                }
            }
            .frame(minWidth: 640, minHeight: 420)
            .tint(BeddyPalette.blue)
            .preferredColorScheme(.dark)
            .onReceive(NotificationCenter.default.publisher(for: .NSSystemTimeZoneDidChange)) { _ in
                NSTimeZone.resetSystemTimeZone()
                timeZoneIdentifier = TimeZone.autoupdatingCurrent.identifier
            }
            .onChange(of: settings.tonightOverrideDate) { updatedDate in
                if updatedDate == nil {
                    showingTonightOverride = false
                }
            }
        }
    }

    private func scrollToTop(_ proxy: ScrollViewProxy) {
        DispatchQueue.main.async {
            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.3)) {
                proxy.scrollTo("preferences-top", anchor: .top)
            }
        }
    }

    private var preferenceSections: some View {
        VStack(alignment: .leading, spacing: 16) {
            header
            if !settings.hasCompletedOnboarding {
                welcomeSection
            }
            tonightSection
            scheduleSection
            upcomingWeekSection
            personalitySection
            if settings.nudgeDelivery.includesSound {
                behaviorSection
            }
            BeddyCard(title: "Everyday controls", symbol: "timer", tint: BeddyPalette.blue) {
                Picker(
                    "Snooze duration",
                    selection: Binding(
                        get: { settings.snoozeMinutes }, set: { settings.updateSnoozeMinutes($0) }
                    )
                ) {
                    ForEach([10, 20, 30, 60], id: \.self) { Text("\($0) minutes").tag($0) }
                }
                .accessibilityIdentifier("behavior.snoozeDuration")
            }
            startupSection
            footer
        }
        .padding(.horizontal, 26)
        .padding(.top, 18)
        .padding(.bottom, 24)
        .id("preferences-top")
        .animation(
            reduceMotion ? nil : .easeInOut(duration: 0.2),
            value: settings.alternateScheduleEnabled
        )
        .animation(
            reduceMotion ? nil : .easeInOut(duration: 0.2),
            value: settings.nudgeDelivery
        )
    }

    private var upcomingWeekSection: some View {
        BeddyCard(title: "Your next seven days", symbol: "calendar", tint: BeddyPalette.blue) {
            DisclosureGroup("Preview your schedule") {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(0..<7, id: \.self) { offset in
                        schedulePreviewRow(offset: offset)
                    }
                }
                .padding(.top, 8)
            }
            .accessibilityIdentifier("schedule.weekPreview")
        }
    }

    private func schedulePreviewRow(offset: Int) -> some View {
        let preview = Self.scheduleDayPreview(
            offset: offset,
            schedule: settings.weeklySchedule,
            primaryName: settings.primaryScheduleName,
            alternateName: settings.alternateScheduleName
        )
        let rowLabel = offset == 0 ? "Tonight · \(preview.dayLabel)" : preview.dayLabel
        let pillTint: Color =
            switch preview.selection {
            case .oneNightOverride: BeddyPalette.violet
            case .alternate: BeddyPalette.warm
            case .primary: BeddyPalette.blue
            case nil: BeddyPalette.faint
            }

        return HStack(spacing: 10) {
            Text(rowLabel)
                .font(.system(size: 12.5, weight: offset == 0 ? .semibold : .regular))
                .foregroundStyle(offset == 0 ? BeddyPalette.ink : BeddyPalette.muted)
                .lineLimit(1)

            if let scheduleName = preview.scheduleName {
                Text(scheduleName)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(pillTint)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 2.5)
                    .background(
                        reduceTransparency ? BeddyPalette.nightDeep : pillTint.opacity(0.14),
                        in: Capsule()
                    )
                    .overlay {
                        if strongEdges {
                            Capsule().strokeBorder(pillTint.opacity(0.55), lineWidth: 1)
                        }
                    }
                    .lineLimit(1)
            }

            Spacer(minLength: 8)

            Text(preview.compactRangeText)
                .font(.system(size: 12.5, weight: preview.hasValidWindow ? .semibold : .regular))
                .monospacedDigit()
                .foregroundStyle(preview.hasValidWindow ? BeddyPalette.scheduleTime : BeddyPalette.muted)
                .lineLimit(1)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(
            offset == 0
                ? (reduceTransparency ? BeddyPalette.nightLifted : BeddyPalette.blue.opacity(0.10))
                : Color.white.opacity(offset.isMultiple(of: 2) ? 0.025 : 0),
            in: RoundedRectangle(cornerRadius: 9, style: .continuous)
        )
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(preview.accessibilityText)
    }

    static func scheduleDayPreview(
        offset: Int,
        referenceDate: Date = Date(),
        schedule: WeeklyBedtimeSchedule,
        primaryName: String,
        alternateName: String,
        calendar: Calendar = .autoupdatingCurrent,
        locale: Locale = .autoupdatingCurrent
    ) -> ScheduleDayPreview {
        guard let day = calendar.date(byAdding: .day, value: offset, to: calendar.startOfDay(for: referenceDate))
        else {
            return ScheduleDayPreview(
                dayLabel: "",
                selection: nil,
                scheduleName: nil,
                compactRangeText: "",
                accessibilityText: "",
                hasValidWindow: false
            )
        }
        let label = LocalizedScheduleText.shortDay(day, calendar: calendar, locale: locale)
        let selection = schedule.selection(for: day, calendar: calendar)
        let scheduleName: String? =
            switch selection {
            case .oneNightOverride: "Tonight’s adjustment"
            case .alternate: alternateName
            case .primary: primaryName
            case nil: nil
            }
        guard let times = schedule.times(for: day, calendar: calendar) else {
            return ScheduleDayPreview(
                dayLabel: label,
                selection: nil,
                scheduleName: nil,
                compactRangeText: "No reminders",
                accessibilityText: "\(label): no reminders",
                hasValidWindow: false
            )
        }
        guard let window = ScheduleCalculator(calendar: calendar).window(on: day, schedule: schedule) else {
            return ScheduleDayPreview(
                dayLabel: label,
                selection: selection,
                scheduleName: scheduleName,
                compactRangeText: "No valid window",
                accessibilityText: "\(label): no valid window",
                hasValidWindow: false
            )
        }
        let crossesMidnight = times.bed < times.start
        let startText = LocalizedScheduleText.time(window.start, locale: locale, timeZone: calendar.timeZone)
        let endText = LocalizedScheduleText.time(window.end, locale: locale, timeZone: calendar.timeZone)
        let resolvedName = scheduleName ?? primaryName
        return ScheduleDayPreview(
            dayLabel: label,
            selection: selection,
            scheduleName: resolvedName,
            compactRangeText: "\(startText) → \(endText)\(crossesMidnight ? " +1d" : "")",
            accessibilityText:
                "\(label): \(resolvedName), \(startText) to \(endText)\(crossesMidnight ? " next day" : "")",
            hasValidWindow: true
        )
    }

    static func schedulePreview(
        offset: Int,
        referenceDate: Date = Date(),
        schedule: WeeklyBedtimeSchedule,
        primaryName: String,
        alternateName: String,
        calendar: Calendar = .autoupdatingCurrent,
        locale: Locale = .autoupdatingCurrent
    ) -> String {
        scheduleDayPreview(
            offset: offset,
            referenceDate: referenceDate,
            schedule: schedule,
            primaryName: primaryName,
            alternateName: alternateName,
            calendar: calendar,
            locale: locale
        ).accessibilityText
    }

    private var header: some View {
        HStack(spacing: 17) {
            AnimatedButlerArtwork(
                personality: .shy,
                presentation: .header,
                viewportHeight: scrollViewportHeight
            )

            VStack(alignment: .leading, spacing: 3) {
                Text("YOUR EVENING, BEAUTIFULLY")
                    .font(.system(size: 10.5, weight: .bold))
                    .tracking(1.3)
                    .foregroundStyle(BeddyPalette.blueBright)
                Text("Beddy Butler")
                    .font(.largeTitle.weight(.semibold))
                    .foregroundStyle(BeddyPalette.ink)
                Text("Gentle reminders for a better-rested tomorrow.")
                    .foregroundStyle(BeddyPalette.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 12)

            Label(headerStatusTitle, systemImage: headerStatusSymbol)
                .font(.callout.weight(.semibold))
                .foregroundStyle(headerStatusTextColor)
                .padding(.horizontal, 13)
                .padding(.vertical, 8)
                .glassCapsule(tint: headerStatusTint)
                .accessibilityLabel("Beddy Butler status: \(headerStatusTitle)")
        }
        .padding(.horizontal, 2)
        .padding(.top, 4)
    }

    private var welcomeSection: some View {
        BeddyCard(
            title: "Welcome to the night shift",
            symbol: "sparkles",
            tint: BeddyPalette.violet,
            emphasized: true
        ) {
            Text("Set tonight’s routine below. Beddy Butler saves changes instantly and waits in your menu bar.")
                .fixedSize(horizontal: false, vertical: true)

            VStack(alignment: .leading, spacing: 7) {
                Label("Choose when reminders begin and when you intend to be in bed.", systemImage: "1.circle.fill")
                Label("Choose sound, a visual badge, or both; then preview it.", systemImage: "2.circle.fill")
                Label("Click Start Beddy Butler when tonight looks right.", systemImage: "3.circle.fill")
            }
            .font(.callout)
            .foregroundStyle(.secondary)

            Button("Start Beddy Butler") {
                settings.completeOnboarding()
                if let nextNudge = scheduler.nextNudge {
                    AccessibilityAnnouncer.post(
                        "Beddy Butler started. Next nudge: \(LocalizedScheduleText.dayAndTime(nextNudge))."
                    )
                } else {
                    AccessibilityAnnouncer.post("Beddy Butler started.")
                }
            }
            .primaryGlassButton()
            .controlSize(.large)
            .accessibilityLabel("Start Beddy Butler")
            .accessibilityIdentifier("onboarding.start")
            .accessibilityHint("Completes setup; settings can still be changed at any time")
        }
    }

    private var tonightSection: some View {
        BeddyCard(
            title: "Tonight",
            symbol: showsPausedStyle ? "pause.circle.fill" : "moon.stars.fill",
            tint: showsPausedStyle ? BeddyPalette.warm : BeddyPalette.violet,
            emphasized: true
        ) {
            VStack(alignment: .leading, spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(scheduleHeading)
                        .font(.title3.weight(.semibold))
                        .textSelection(.enabled)
                    if captureAllSections {
                        Text(scheduleDetail(relativeTo: Date()))
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    } else {
                        TimelineView(.periodic(from: .now, by: 60)) { context in
                            Text(scheduleDetail(relativeTo: context.date))
                                .font(.callout)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }

                HStack(spacing: 10) {
                    if scheduler.visualNudgePending {
                        Button {
                            scheduler.acknowledgeVisualNudge()
                            AccessibilityAnnouncer.post(scheduler.lastEvent)
                        } label: {
                            Label("Acknowledge Badge", systemImage: "checkmark")
                        }
                        .primaryGlassButton()
                        .accessibilityIdentifier("tonight.acknowledge")
                        .accessibilityHint("Clears the persistent visual bedtime nudge")
                    }

                    if scheduler.hasFinishedTonight {
                        Button {
                            scheduler.undoFinishTonight()
                            AccessibilityAnnouncer.post(scheduler.lastEvent)
                        } label: {
                            Label("Undo Finish", systemImage: "arrow.uturn.backward")
                        }
                        .primaryGlassButton()
                        .accessibilityLabel("Undo finish")
                        .accessibilityIdentifier("tonight.undoFinish")
                        .help("Resume reminders and restore any waiting menu bar badge.")
                    } else if settings.isMuted() {
                        Button {
                            scheduler.resumeNudges()
                            AccessibilityAnnouncer.post(scheduler.lastEvent)
                        } label: {
                            Label("Resume Nudges", systemImage: "play.fill")
                        }
                        .primaryGlassButton()
                        .accessibilityLabel("Resume nudges")
                        .accessibilityIdentifier("tonight.resume")

                        if scheduler.isSnoozed {
                            Button("I’m heading to bed") {
                                scheduler.finishTonight()
                                AccessibilityAnnouncer.post(scheduler.lastEvent)
                            }
                            .buttonStyle(BeddySecondaryButtonStyle())
                            .accessibilityIdentifier("tonight.finishTonight")
                            .help("Clear reminders and finish for tonight.")

                            Button("Pause Tonight") {
                                scheduler.muteForCurrentWindow()
                                AccessibilityAnnouncer.post(scheduler.lastEvent)
                            }
                            .buttonStyle(BeddySecondaryButtonStyle())
                            .accessibilityIdentifier("tonight.pause")
                            .accessibilityHint("Pause reminders for the current or next bedtime window")
                            .help("Pause reminders for the current or next bedtime window")
                        }
                    } else {
                        Button {
                            scheduler.snooze()
                            AccessibilityAnnouncer.post(scheduler.lastEvent)
                        } label: {
                            Label("Snooze \(settings.snoozeMinutes) minutes", systemImage: "timer")
                        }
                        .buttonStyle(BeddySecondaryButtonStyle())
                        .disabled(!scheduler.canSnooze)
                        .accessibilityIdentifier("tonight.snooze")
                        .accessibilityHint(snoozeHelp)
                        .help(snoozeHelp)

                        if scheduler.canSnooze {
                            Button("I’m heading to bed") {
                                scheduler.finishTonight()
                                AccessibilityAnnouncer.post(scheduler.lastEvent)
                            }
                            .buttonStyle(BeddySecondaryButtonStyle())
                            .accessibilityIdentifier("tonight.finishTonight")
                            .help("Clear reminders and finish for tonight.")
                        }

                        Button("Pause Tonight") {
                            scheduler.muteForCurrentWindow()
                            AccessibilityAnnouncer.post(scheduler.lastEvent)
                        }
                        .buttonStyle(BeddySecondaryButtonStyle())
                        .accessibilityIdentifier("tonight.pause")
                        .disabled(!settings.hasActivatedSchedule)
                        .accessibilityHint("Pause reminders for the current or next bedtime window")
                        .help("Pause reminders for the current or next bedtime window")
                    }
                }

                DisclosureGroup("One-night adjustment", isExpanded: $showingTonightOverride) {
                    VStack(alignment: .leading, spacing: 10) {
                        Toggle("Use different times tonight", isOn: tonightOverrideBinding)
                            .accessibilityIdentifier("tonight.override.enabled")
                            .accessibilityHint("Temporarily overrides your regular schedule for tonight only")

                        if tonightOverrideBinding.wrappedValue {
                            BedtimeRangePickers(
                                startLabel: "Begin nudging",
                                startPickerLabel: "Tonight begin nudging",
                                startAccessibilityLabel: nil,
                                startIdentifier: "tonight.override.start",
                                startSeconds: settings.tonightOverrideStartSeconds,
                                updateStart: settings.updateTonightOverrideStartSeconds,
                                bedLabel: "Bedtime",
                                bedNextDayLabel: "Bedtime next day",
                                bedPickerLabel: "Tonight bedtime",
                                bedAccessibilityLabel: nil,
                                bedIdentifier: "tonight.override.bedtime",
                                bedSeconds: settings.tonightOverrideBedSeconds,
                                updateBed: settings.updateTonightOverrideBedSeconds
                            )

                            Text("This one-night window takes priority, even on a normally inactive night.")
                                .font(.callout)
                                .foregroundStyle(.secondary)

                            if settings.tonightOverrideStartSeconds == settings.tonightOverrideBedSeconds {
                                Label(
                                    "Choose different start and bedtime hours for tonight.",
                                    systemImage: "clock.badge.exclamationmark"
                                )
                                .font(.callout)
                                .foregroundStyle(.orange)
                            }
                        }
                    }
                    .padding(.top, 8)
                }
                .accessibilityIdentifier("tonight.override.disclosure")

                if !visibleStatusMessage.isEmpty {
                    Text(visibleStatusMessage)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var scheduleSection: some View {
        BeddyCard(title: "Bedtime window", symbol: "clock.fill", tint: BeddyPalette.blue) {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text("Schedule name")
                    ScheduleNameTextField(
                        placeholder: "Regular",
                        value: settings.primaryScheduleName,
                        accessibilityLabel: "Primary schedule name",
                        accessibilityIdentifier: "schedule.primary.name",
                        commit: settings.updatePrimaryScheduleName
                    )
                    .frame(maxWidth: 240)
                    Spacer()
                }

                BedtimeRangePickers(
                    startLabel: "Begin nudging",
                    startPickerLabel: "Begin nudging",
                    startAccessibilityLabel: "Begin nudging",
                    startIdentifier: "schedule.primary.start",
                    startSeconds: settings.startSeconds,
                    updateStart: settings.updateStartSeconds,
                    bedLabel: "Bedtime",
                    bedNextDayLabel: "Bedtime next day",
                    bedPickerLabel: "Bedtime",
                    bedAccessibilityLabel: "Bedtime",
                    bedIdentifier: "schedule.primary.bedtime",
                    bedSeconds: settings.bedSeconds,
                    updateBed: settings.updateBedSeconds
                )

                if settings.startSeconds == settings.bedSeconds {
                    Label(
                        "Choose different start and bedtime hours.",
                        systemImage: "clock.badge.exclamationmark"
                    )
                    .font(.callout)
                    .foregroundStyle(.orange)
                }

                Divider()

                HStack {
                    Text("Nudge frequency")
                    Slider(value: frequencyBinding, in: 1...30, step: 1)
                        .accessibilityLabel("Base nudge frequency")
                        .accessibilityValue("\(Int(settings.frequencyMinutes)) minutes")
                        .accessibilityIdentifier("schedule.frequency")
                    Text("\(Int(settings.frequencyMinutes))–\(Int(ceil(settings.frequencyMinutes * 1.7))) min")
                        .monospacedDigit()
                        .frame(minWidth: 80, alignment: .trailing)
                }

                Text(
                    "Timing varies naturally, up to \(Int(ceil(settings.frequencyMinutes * 1.7))) minutes between nudges."
                )
                .font(.callout)
                .foregroundStyle(.secondary)

                Divider()

                VStack(alignment: .leading, spacing: 8) {
                    Text("Active nights")
                        .font(.callout.weight(.medium))

                    HStack(spacing: 7) {
                        ForEach(weekdayChoices) { choice in
                            let selected = settings.activeWeekdays.contains(choice.weekday)
                            Button {
                                settings.updateActiveWeekday(choice.weekday, isActive: !selected)
                            } label: {
                                weekdayLabel(choice.label, selected: selected)
                            }
                            .buttonStyle(BeddyWeekdayChipStyle(selected: selected, tint: BeddyPalette.blue))
                            .accessibilityLabel("\(choice.fullLabel) nights")
                            .accessibilityValue(selected ? "Active" : "Inactive")
                            .accessibilityAddTraits(selected ? .isSelected : [])
                            .accessibilityIdentifier("schedule.weekday.\(choice.weekday)")
                        }
                    }

                    if settings.activeWeekdays.isEmpty {
                        Label("No active nights. Beddy Butler will not schedule nudges.", systemImage: "moon.slash")
                            .font(.callout)
                            .foregroundStyle(.orange)
                    }
                }

                Toggle("Use a second schedule", isOn: alternateScheduleBinding)
                    .accessibilityLabel("Use a second schedule")
                    .accessibilityIdentifier("schedule.alternate.enabled")
                    .accessibilityHint("Allows selected weekdays or a rotating cycle to use different times")

                if settings.alternateScheduleEnabled {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack {
                            Text("Schedule name")
                            ScheduleNameTextField(
                                placeholder: "Alternate",
                                value: settings.alternateScheduleName,
                                accessibilityLabel: "Alternate schedule name",
                                accessibilityIdentifier: "schedule.alternate.name",
                                commit: settings.updateAlternateScheduleName
                            )
                            .frame(maxWidth: 240)
                            Spacer()
                        }

                        Picker("Repeat pattern", selection: alternateSchedulePatternBinding) {
                            ForEach(AlternateSchedulePattern.allCases) { pattern in
                                Text(pattern.title).tag(pattern)
                            }
                        }
                        .pickerStyle(.segmented)
                        .accessibilityIdentifier("schedule.alternate.pattern")

                        if settings.alternateSchedulePattern == .selectedWeekdays {
                            VStack(alignment: .leading, spacing: 8) {
                                Text(Self.alternateScheduleNightsTitle(settings.alternateScheduleName))
                                    .font(.callout.weight(.medium))

                                HStack(spacing: 7) {
                                    ForEach(weekdayChoices) { choice in
                                        let selected = settings.alternateScheduleWeekdays.contains(choice.weekday)
                                        Button {
                                            settings.updateAlternateScheduleWeekday(
                                                choice.weekday,
                                                isSelected: !selected
                                            )
                                        } label: {
                                            weekdayLabel(choice.label, selected: selected)
                                        }
                                        .buttonStyle(BeddyWeekdayChipStyle(selected: selected, tint: BeddyPalette.warm))
                                        .accessibilityLabel(
                                            Self.alternateWeekdayAccessibilityLabel(
                                                scheduleName: settings.alternateScheduleName,
                                                weekdayName: choice.fullLabel
                                            )
                                        )
                                        .accessibilityValue(selected ? "Selected" : "Not selected")
                                        .accessibilityAddTraits(selected ? .isSelected : [])
                                        .accessibilityIdentifier("schedule.alternate.weekday.\(choice.weekday)")
                                    }
                                }

                                Text(
                                    "Choose any recurring nights, including an observance, community routine, or weekly shift."
                                )
                                .font(.callout)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)

                                if settings.alternateScheduleWeekdays.isEmpty {
                                    Label(
                                        "Choose at least one night. \(settings.primaryScheduleName) currently applies every active night.",
                                        systemImage: "calendar.badge.exclamationmark"
                                    )
                                    .font(.callout)
                                    .foregroundStyle(.orange)
                                }
                            }
                        } else {
                            VStack(alignment: .leading, spacing: 10) {
                                Text("Rotating cycle")
                                    .font(.callout.weight(.medium))

                                VStack(alignment: .leading, spacing: 10) {
                                    Stepper(
                                        "\(settings.primaryScheduleName): \(Self.dayCount(settings.rotationPrimaryDays))",
                                        value: rotationPrimaryDaysBinding,
                                        in: 1...28
                                    )
                                    .accessibilityIdentifier("schedule.rotation.primaryDays")
                                    Stepper(
                                        "\(settings.alternateScheduleName): \(Self.dayCount(settings.rotationAlternateDays))",
                                        value: rotationAlternateDaysBinding,
                                        in: 1...28
                                    )
                                    .accessibilityIdentifier("schedule.rotation.alternateDays")
                                }

                                DatePicker(
                                    "Cycle begins with \(settings.primaryScheduleName)",
                                    selection: rotationAnchorDateBinding,
                                    displayedComponents: [.date]
                                )
                                .accessibilityIdentifier("schedule.rotation.anchor")

                                Text(
                                    "The cycle repeats continuously, independent of the weekday. This supports patterns such as four days on and four days off."
                                )
                                .font(.callout)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                            }
                        }

                        BedtimeRangePickers(
                            startLabel: "\(settings.alternateScheduleName) start",
                            startPickerLabel: "Alternate start",
                            startAccessibilityLabel: "\(settings.alternateScheduleName) nudge start time",
                            startIdentifier: "schedule.alternate.start",
                            startSeconds: settings.alternateStartSeconds,
                            updateStart: settings.updateAlternateStartSeconds,
                            bedLabel: "\(settings.alternateScheduleName) bedtime",
                            bedNextDayLabel: "\(settings.alternateScheduleName) bedtime next day",
                            bedPickerLabel: "Alternate bedtime",
                            bedAccessibilityLabel: "\(settings.alternateScheduleName) bedtime",
                            bedIdentifier: "schedule.alternate.bedtime",
                            bedSeconds: settings.alternateBedSeconds,
                            updateBed: settings.updateAlternateBedSeconds
                        )

                        if settings.alternateStartSeconds == settings.alternateBedSeconds {
                            Label(
                                "Choose different start and bedtime hours for \(settings.alternateScheduleName).",
                                systemImage: "clock.badge.exclamationmark"
                            )
                            .font(.callout)
                            .foregroundStyle(.orange)
                        }
                    }
                    .padding(12)
                    .background(
                        reduceTransparency ? BeddyPalette.nightDeep : Color.primary.opacity(0.035),
                        in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                    )
                    .overlay {
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(
                                strongEdges ? BeddyPalette.lineStrong : Color.primary.opacity(0.07),
                                lineWidth: 1
                            )
                    }
                }

                Label(
                    "\(Self.timeZoneDisplayName(timeZoneIdentifier)). Travel and clock changes update automatically.",
                    systemImage: "globe"
                )
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var personalitySection: some View {
        BeddyCard(title: "Nudge", symbol: "bell.badge.fill", tint: BeddyPalette.violet) {
            VStack(alignment: .leading, spacing: 14) {
                Picker("Nudge delivery", selection: nudgeDeliveryBinding) {
                    ForEach(NudgeDelivery.allCases) { delivery in
                        Text(delivery.title).tag(delivery)
                    }
                }
                .pickerStyle(.segmented)
                .accessibilityLabel("Nudge delivery")
                .accessibilityIdentifier("nudge.delivery")
                .accessibilityHint("Choose an audible reminder, a persistent visual badge, or both")

                Text(settings.nudgeDelivery.guidance)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                if settings.nudgeDelivery.includesSound {
                    Divider()

                    Picker("Butler personality", selection: personalityBinding) {
                        ForEach(ButlerPersonality.allCases) { personality in
                            Text(personality.title).tag(personality)
                        }
                    }
                    .pickerStyle(.segmented)
                    .accessibilityLabel("Butler personality")
                    .accessibilityIdentifier("nudge.personality")
                    .accessibilityHint("Selects the style of voice reminder")
                }

                HStack(alignment: .center, spacing: 18) {
                    if settings.nudgeDelivery.includesSound {
                        AnimatedButlerArtwork(
                            personality: settings.personality,
                            presentation: .preview,
                            viewportHeight: scrollViewportHeight,
                            staticCapture: captureAllSections
                        )
                    } else {
                        Image(systemName: "bell.badge.fill")
                            .font(.system(size: 48, weight: .medium))
                            .symbolRenderingMode(.hierarchical)
                            .foregroundStyle(BeddyPalette.violet)
                            .frame(width: 144, height: 172)
                            .accessibilityHidden(true)
                    }

                    VStack(alignment: .leading, spacing: 10) {
                        Text(previewGuidance)
                            .font(.body.weight(.medium))
                            .fixedSize(horizontal: false, vertical: true)

                        Button {
                            scheduler.previewNudge(settings.personality)
                            AccessibilityAnnouncer.post(scheduler.lastEvent)
                        } label: {
                            Label(previewLabel, systemImage: previewSymbol)
                        }
                        .primaryGlassButton(tint: BeddyPalette.violet)
                        // A badge preview is withheld after finishing tonight, so the button would do nothing.
                        .disabled(settings.nudgeDelivery == .visual && scheduler.hasFinishedTonight)
                        .accessibilityLabel(previewLabel)
                        .accessibilityIdentifier("nudge.preview")
                        .accessibilityHint(previewAccessibilityHint)
                    }
                }

                if settings.nudgeDelivery.includesSound {
                    Divider()

                    HStack(spacing: 10) {
                        Label("Voice volume", systemImage: volumeSymbol)
                        Slider(value: volumeBinding, in: 0...1, step: 0.05)
                            .accessibilityLabel("Voice volume")
                            .accessibilityValue("\(volumePercent) percent")
                            .accessibilityIdentifier("nudge.volume")
                        Text("\(volumePercent)%")
                            .monospacedDigit()
                            .frame(width: 46, alignment: .trailing)
                    }

                    if volumePercent == 0 {
                        Label(
                            "Voice volume is at 0%, so spoken reminders will be silent.",
                            systemImage: "speaker.slash.fill"
                        )
                        .font(.callout)
                        .foregroundStyle(.orange)
                    }
                }

                if settings.nudgeDelivery.includesVisual {
                    Divider()

                    Toggle("Also show a silent Notification Centre alert", isOn: notificationAlertBinding)
                        .accessibilityIdentifier("nudge.notifications")
                        .accessibilityHint("Adds a local visual alert with acknowledge, snooze, and pause actions")

                    if notificationManager.authorizationState == .denied {
                        VStack(alignment: .leading, spacing: 8) {
                            Label(
                                "Notification permission is disabled in System Settings. The menu-bar badge still works.",
                                systemImage: "exclamationmark.triangle.fill"
                            )
                            .font(.callout)
                            .foregroundStyle(.orange)

                            Button("Open Notification Settings") {
                                notificationManager.openSystemSettings()
                            }
                            .buttonStyle(BeddySecondaryButtonStyle())
                            .accessibilityIdentifier("nudge.openNotificationSettings")
                        }
                    }

                    if let error = notificationManager.lastError {
                        Label(error, systemImage: "xmark.octagon.fill")
                            .font(.callout)
                            .foregroundStyle(.red)
                            .textSelection(.enabled)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var behaviorSection: some View {
        BeddyCard(title: "Behaviour", symbol: "dial.medium", tint: BeddyPalette.warm) {
            VStack(alignment: .leading, spacing: 10) {
                Toggle("Gradually firmer reminders", isOn: progressiveBinding)
                    .fontWeight(.medium)
                    .accessibilityIdentifier("behavior.progressive")
                    .accessibilityHint("Escalates the selected personality after every two or three nudges")

                Picker(
                    "Firmest reminder",
                    selection: Binding(
                        get: { settings.effectiveMaximumPersonality },
                        set: { settings.updateMaximumPersonality($0) }
                    )
                ) {
                    ForEach(availableMaximumPersonalities) { Text($0.title).tag($0) }
                }
                .disabled(!settings.progressiveMode || availableMaximumPersonalities.count <= 1)
                .accessibilityIdentifier("behavior.maximumPersonality")

                if settings.progressiveMode {
                    Label(
                        "\(settings.personality.title)  →  \(settings.effectiveMaximumPersonality.title)",
                        systemImage: "chart.line.uptrend.xyaxis"
                    )
                    .font(.callout.weight(.medium))
                    .foregroundStyle(.secondary)
                    .accessibilityLabel(
                        "\(settings.personality.title) to \(settings.effectiveMaximumPersonality.title)"
                    )

                    Text("Every few nudges, the butler grows more persuasive. Each bedtime window resets the voice.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var startupSection: some View {
        BeddyCard(title: "Startup", symbol: "power", tint: BeddyPalette.zombie) {
            VStack(alignment: .leading, spacing: 10) {
                Toggle("Open Beddy Butler at login", isOn: launchAtLoginBinding)
                    .accessibilityLabel("Open Beddy Butler at login")
                    .accessibilityIdentifier("startup.openAtLogin")
                    .accessibilityHint("Lets Beddy Butler begin waiting in the menu bar after you sign in")

                if loginItemManager.state == .requiresApproval {
                    Label("macOS is waiting for approval in Login Items.", systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                    Button("Open Login Items Settings") {
                        loginItemManager.openSystemSettings()
                    }
                    .buttonStyle(BeddySecondaryButtonStyle())
                    .accessibilityLabel("Open Login Items Settings")
                    .accessibilityIdentifier("startup.openSettings")
                } else if loginItemManager.state == .unavailable {
                    #if DEBUG
                        Label("Launch at login becomes available in a signed app build.", systemImage: "info.circle")
                            .foregroundStyle(.secondary)
                    #endif
                }

                if let error = loginItemManager.lastError {
                    Label(error, systemImage: "xmark.octagon.fill")
                        .font(.callout)
                        .foregroundStyle(.red)
                        .textSelection(.enabled)
                }

                Divider()

                HStack(spacing: 12) {
                    Button("Show Welcome Guide") {
                        settings.replayOnboarding()
                    }
                    .buttonStyle(BeddySecondaryButtonStyle())
                    .accessibilityIdentifier("startup.replayOnboarding")
                    .accessibilityHint("Shows the original setup guidance without changing settings")

                    Button("Restore Recommended Defaults…", role: .destructive) {
                        showingRestoreDefaultsConfirmation = true
                    }
                    .buttonStyle(BeddySecondaryButtonStyle(destructive: true))
                    .accessibilityIdentifier("startup.restoreDefaults")
                    .accessibilityHint("Asks before restoring Beddy Butler settings")
                }

                Text("Restoring defaults keeps Open at Login and macOS notification permission unchanged.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .confirmationDialog(
            "Restore recommended defaults?",
            isPresented: $showingRestoreDefaultsConfirmation
        ) {
            Button("Restore Recommended Defaults", role: .destructive) {
                notificationManager.setEnabled(false, settings: settings)
                settings.restoreRecommendedDefaults()
                showingTonightOverride = false
                scheduler.resetAfterDefaultsRestore()
                AccessibilityAnnouncer.post("Recommended defaults restored.")
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(
                "Schedules, personality, volume, nudge options, pauses, one-night adjustments, and pending visual nudges will return to their original recommended values."
            )
        }
    }

    private var footer: some View {
        HStack {
            Label("Changes save automatically.", systemImage: "checkmark.circle.fill")
            Spacer()
            Text("\(ApplicationMetadata.displayName) \(ApplicationMetadata.shortVersion)")
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 4)
    }

    @ViewBuilder
    private func weekdayLabel(_ label: String, selected: Bool) -> some View {
        HStack(spacing: 4) {
            if selected {
                Image(systemName: "checkmark")
                    .font(.caption2.weight(.bold))
            }
            Text(label)
        }
        .frame(minWidth: 34)
        .contentShape(Rectangle())
    }

    static func dayCount(_ days: Int) -> String {
        "\(days) \(days == 1 ? "day" : "days")"
    }

    static func timeZoneDisplayName(_ identifier: String, locale: Locale = .autoupdatingCurrent) -> String {
        TimeZone(identifier: identifier)?.localizedName(for: .generic, locale: locale)
            ?? identifier.replacingOccurrences(of: "_", with: " ")
    }

    static func alternateScheduleNightsTitle(_ scheduleName: String) -> String {
        "\(scheduleName) nights"
    }

    static func alternateWeekdayAccessibilityLabel(
        scheduleName: String,
        weekdayName: String
    ) -> String {
        "\(scheduleName) schedule on \(weekdayName) nights"
    }

    /// "I'm heading to bed" keeps the evening styling rather than the paused warning styling.
    private var showsPausedStyle: Bool {
        settings.isMuted() && !scheduler.hasFinishedTonight
    }

    private var availableMaximumPersonalities: [ButlerPersonality] {
        ButlerPersonality.allCases.filter { $0.capped(at: settings.personality) == settings.personality }
    }

    private var headerStatus: (title: String, symbol: String, tint: Color) {
        switch scheduler.eveningState {
        case .awaitingSetup:
            ("Awaiting setup", "clock", BeddyPalette.blueBright)
        case .finishedTonight:
            ("Finished", "moon.zzz.fill", BeddyPalette.violet)
        case .visualNudgeWaiting:
            ("Nudge waiting", "bell.badge.fill", BeddyPalette.warm)
        case .snoozed:
            ("Snoozed", "timer", BeddyPalette.warm)
        case .paused:
            ("Paused", "pause.fill", BeddyPalette.warm)
        case .scheduled:
            ("On duty", "checkmark.circle.fill", BeddyPalette.success)
        case .noSchedule:
            ("Needs a schedule", "exclamationmark.circle.fill", BeddyPalette.faint)
        }
    }

    private var headerStatusTitle: String { headerStatus.title }
    private var headerStatusSymbol: String { headerStatus.symbol }
    private var headerStatusTint: Color { headerStatus.tint }

    /// Faint is too low in contrast for text, so the pill label uses muted in that state.
    private var headerStatusTextColor: Color {
        headerStatusTint == BeddyPalette.faint ? BeddyPalette.muted : headerStatusTint
    }

    private var scheduleHeading: String {
        switch scheduler.eveningState {
        case .awaitingSetup:
            return "Awaiting setup"
        case .finishedTonight:
            return "Good night."
        case .visualNudgeWaiting(let count, _, _, _):
            return count == 1
                ? "Visual bedtime nudge waiting"
                : "\(count) visual bedtime nudges waiting"
        case .snoozed(let until):
            return "Snoozed until \(LocalizedScheduleText.dayAndTime(until))"
        case .paused(let until):
            return "Paused until \(LocalizedScheduleText.dayAndTime(until))"
        case .scheduled(let nextNudge, _):
            return "Next nudge: \(LocalizedScheduleText.dayAndTime(nextNudge))"
        case .noSchedule:
            return "Waiting for a valid bedtime window"
        }
    }

    private func scheduleDetail(relativeTo referenceDate: Date) -> String {
        switch scheduler.eveningState {
        case .awaitingSetup:
            return "Press Start Beddy Butler when ready."
        case .finishedTonight(let nextNudge):
            if let nextNudge {
                return "Next reminder: \(LocalizedScheduleText.dayAndTime(nextNudge))."
            }
            return "No further reminders scheduled."
        case .visualNudgeWaiting:
            return "The menu-bar badge and count remain until you acknowledge them."
        case .snoozed, .paused:
            return "Beddy Butler will remain quiet, then continue automatically."
        case .scheduled(let nextNudge, let personality):
            let relative = RelativeDateTimeFormatter().localizedString(for: nextNudge, relativeTo: referenceDate)
            let presentation =
                switch settings.nudgeDelivery {
                case .sound:
                    "\(personality.title) voice"
                case .visual:
                    "Visual badge"
                case .both:
                    "\(personality.title) voice and visual badge"
                }
            return "\(presentation), \(relative)."
        case .noSchedule:
            return "Adjust the bedtime window below to resume scheduling."
        }
    }

    private var snoozeHelp: String {
        scheduler.canSnooze
            ? "Stay quiet for \(settings.snoozeMinutes) minutes, or until bedtime if sooner"
            : "Snooze becomes available during the bedtime window"
    }

    private var previewLabel: String {
        switch settings.nudgeDelivery {
        case .sound:
            settings.personality.sampleLabel
        case .visual:
            "Preview Visual Badge"
        case .both:
            scheduler.hasFinishedTonight ? settings.personality.sampleLabel : "Preview Sound + Badge"
        }
    }

    private var previewSymbol: String {
        settings.nudgeDelivery.includesSound ? "speaker.wave.2.fill" : "bell.badge.fill"
    }

    private var previewGuidance: String {
        settings.nudgeDelivery.includesSound
            ? settings.personality.guidance
            : "A clear, silent reminder that stays in the menu bar until you acknowledge it."
    }

    private var previewAccessibilityHint: String {
        switch settings.nudgeDelivery {
        case .sound:
            "Plays one randomly selected voice clip at the chosen volume"
        case .visual:
            "Shows a silent menu-bar badge that remains until acknowledged"
        case .both:
            "Plays one randomly selected voice clip and shows a menu-bar badge"
        }
    }

    private var volumePercent: Int {
        Int((settings.voiceVolume * 100).rounded())
    }

    private var volumeSymbol: String {
        switch volumePercent {
        case 0: "speaker.slash"
        case 1...33: "speaker.wave.1"
        case 34...66: "speaker.wave.2"
        default: "speaker.wave.3"
        }
    }

    private var visibleStatusMessage: String {
        let event = scheduler.lastEvent
        if !event.isEmpty, event != "Schedule is active.", !isStaleStatusReceipt(event) {
            return event
        }
        if !settings.hasActivatedSchedule { return "" }
        if settings.activeWeekdays.isEmpty {
            return "No active nights are selected."
        }
        if scheduler.nextNudge == nil, !settings.isMuted() {
            return "No valid bedtime window is configured."
        }
        return scheduler.canSnooze || scheduler.isSnoozed
            ? "Your bedtime window is active."
            : "Waiting for tonight’s bedtime window."
    }

    /// Receipts describing a state that has since ended (a pause that expired or was
    /// resumed, or a schedule that became valid again) fall back to the live lines.
    private func isStaleStatusReceipt(_ event: String) -> Bool {
        Self.isStaleStatusReceipt(
            event,
            nextNudge: scheduler.nextNudge,
            isMuted: settings.isMuted(),
            canSnooze: scheduler.canSnooze,
            visualNudgePending: scheduler.visualNudgePending
        )
    }

    static func isStaleStatusReceipt(
        _ event: String,
        nextNudge: Date?,
        isMuted: Bool,
        canSnooze: Bool,
        visualNudgePending: Bool = false
    ) -> Bool {
        if event == "No valid bedtime window is configured."
            || event == "No bedtime window is available to mute."
        {
            return nextNudge != nil
        }
        if event == "Snooze is available during your bedtime window." {
            return canSnooze || isMuted
        }
        let describesWaitingBadge =
            event == "Visual badge preview is waiting in the menu bar."
            || event == "Visual bedtime badge is waiting in the menu bar."
            || event.hasSuffix(" Visual badge preview is waiting in the menu bar.")
            || event.hasSuffix(" Visual bedtime badge is waiting in the menu bar.")
        if describesWaitingBadge, !visualNudgePending {
            return true
        }
        let describesPause =
            event.hasPrefix("Snoozed until ")
            || event == "Snooze reaches bedtime, so nudges are paused for tonight."
            || event == "Nudges are paused for this bedtime window."
            || event == "Good night."
        return describesPause && !isMuted
    }

    private var weekdayChoices: [WeekdayChoice] {
        let calendar = Calendar.autoupdatingCurrent
        let short = calendar.shortStandaloneWeekdaySymbols
        let full = calendar.weekdaySymbols
        let first = calendar.firstWeekday
        return (0..<7).map { offset in
            let weekday = (first - 1 + offset) % 7 + 1
            let index = weekday - 1
            return WeekdayChoice(
                weekday: weekday,
                label: short.indices.contains(index) ? short[index] : "?",
                fullLabel: full.indices.contains(index) ? full[index] : "Day"
            )
        }
    }

    private var frequencyBinding: Binding<Double> {
        Binding(
            get: { settings.frequencyMinutes },
            set: { settings.updateFrequencyMinutes($0) }
        )
    }

    private var personalityBinding: Binding<ButlerPersonality> {
        Binding(
            get: { settings.personality },
            set: { settings.updatePersonality($0) }
        )
    }

    private var progressiveBinding: Binding<Bool> {
        Binding(
            get: { settings.progressiveMode },
            set: { settings.updateProgressiveMode($0) }
        )
    }

    private var alternateScheduleBinding: Binding<Bool> {
        Binding(
            get: { settings.alternateScheduleEnabled },
            set: { settings.updateAlternateScheduleEnabled($0) }
        )
    }

    private var tonightOverrideBinding: Binding<Bool> {
        Binding(
            get: { settings.tonightOverridePending() },
            set: { $0 ? settings.enableTonightOverride() : settings.clearTonightOverride() }
        )
    }

    private var alternateSchedulePatternBinding: Binding<AlternateSchedulePattern> {
        Binding(
            get: { settings.alternateSchedulePattern },
            set: { settings.updateAlternateSchedulePattern($0) }
        )
    }

    private var rotationAnchorDateBinding: Binding<Date> {
        Binding(
            get: { settings.rotationAnchorDate },
            set: { settings.updateRotationAnchorDate($0) }
        )
    }

    private var rotationPrimaryDaysBinding: Binding<Int> {
        Binding(
            get: { settings.rotationPrimaryDays },
            set: { settings.updateRotationPrimaryDays($0) }
        )
    }

    private var rotationAlternateDaysBinding: Binding<Int> {
        Binding(
            get: { settings.rotationAlternateDays },
            set: { settings.updateRotationAlternateDays($0) }
        )
    }

    private var notificationAlertBinding: Binding<Bool> {
        Binding(
            get: { settings.notificationAlertsEnabled },
            set: { notificationManager.setEnabled($0, settings: settings) }
        )
    }

    private var volumeBinding: Binding<Double> {
        Binding(
            get: { settings.voiceVolume },
            set: { settings.updateVoiceVolume($0) }
        )
    }

    private var nudgeDeliveryBinding: Binding<NudgeDelivery> {
        Binding(
            get: { settings.nudgeDelivery },
            set: { settings.updateNudgeDelivery($0) }
        )
    }

    private var launchAtLoginBinding: Binding<Bool> {
        Binding(
            get: { loginItemManager.isEnabled },
            set: { loginItemManager.setEnabled($0) }
        )
    }
}

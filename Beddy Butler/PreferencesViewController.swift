import AppKit
import SwiftUI

struct WallClockTime {
    /// A fixed Gregorian day with no DST transitions in any IANA time zone, so recurring
    /// wall-clock pickers round-trip all 1,440 minutes cleanly even on a spring-forward day.
    static func referenceDay(in calendar: Calendar = .autoupdatingCurrent) -> Date {
        var gregorian = Calendar(identifier: .gregorian)
        gregorian.timeZone = calendar.timeZone
        return gregorian.date(from: DateComponents(year: 2026, month: 1, day: 15, hour: 12))
            ?? Date(timeIntervalSinceReferenceDate: 0)
    }

    static func date(
        for seconds: Int,
        relativeTo referenceDate: Date? = nil,
        calendar: Calendar = .autoupdatingCurrent
    ) -> Date {
        let clamped = min(max(seconds, 0), AppSettings.secondsPerDay - 1)
        if let referenceDate,
            let resolved = WallClockDateResolver.date(
                seconds: clamped,
                on: referenceDate,
                calendar: calendar
            ),
            Self.seconds(from: resolved, calendar: calendar) == clamped
        {
            return resolved
        }
        let fallbackDay = referenceDay(in: calendar)
        return WallClockDateResolver.date(
            seconds: clamped,
            on: fallbackDay,
            calendar: calendar
        ) ?? fallbackDay
    }

    static func seconds(from date: Date, calendar: Calendar = .autoupdatingCurrent) -> Int {
        let components = calendar.dateComponents([.hour, .minute, .second], from: date)
        return (components.hour ?? 0) * 3_600
            + (components.minute ?? 0) * 60
            + (components.second ?? 0)
    }
}

enum LocalizedScheduleText {
    struct CacheKey: Hashable {
        let kind: String
        let localeIdentifier: String
        let timeZoneIdentifier: String
        let calendarIdentifier: String
        let hourFormat: String
    }

    final class FormatterCache: @unchecked Sendable {
        private let lock = NSLock()
        private var formatters: [CacheKey: DateFormatter] = [:]
        private var relativeFormatters: [String: RelativeDateTimeFormatter] = [:]

        init(observeLocaleChanges: Bool = true) {
            if observeLocaleChanges {
                NotificationCenter.default.addObserver(
                    forName: NSLocale.currentLocaleDidChangeNotification,
                    object: nil,
                    queue: nil
                ) { [weak self] _ in
                    self?.removeAll()
                }
            }
        }

        func removeAll() {
            lock.lock()
            formatters.removeAll(keepingCapacity: true)
            relativeFormatters.removeAll(keepingCapacity: true)
            lock.unlock()
        }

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

        func relativeString(
            for date: Date,
            relativeTo referenceDate: Date,
            locale: Locale,
            onBuild: (() -> Void)? = nil
        ) -> String {
            let key = locale.identifier
            lock.lock()
            defer { lock.unlock() }
            if let existing = relativeFormatters[key] {
                return existing.localizedString(for: date, relativeTo: referenceDate)
            }
            if relativeFormatters.count >= 32 {
                relativeFormatters.removeAll(keepingCapacity: true)
            }
            let created = RelativeDateTimeFormatter()
            created.locale = locale
            onBuild?()
            relativeFormatters[key] = created
            return created.localizedString(for: date, relativeTo: referenceDate)
        }
    }

    static let cache = FormatterCache()

    /// Reflects the active 12h/24h hour cycle even when macOS flips the system clock setting
    /// at runtime without changing `locale.identifier`.
    static func hourFormatSignature(for locale: Locale) -> String {
        let template = DateFormatter.dateFormat(fromTemplate: "j", options: 0, locale: locale) ?? ""
        return "\(locale.hourCycle)|\(template)"
    }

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
        calendar: Calendar = .autoupdatingCurrent,
        locale: Locale = .autoupdatingCurrent,
        timeZone: TimeZone? = nil
    ) -> String {
        let resolvedTimeZone = timeZone ?? calendar.timeZone
        var resolvedCalendar = calendar
        resolvedCalendar.timeZone = resolvedTimeZone
        let key = CacheKey(
            kind: "template:EEE d MMM jm",
            localeIdentifier: locale.identifier,
            timeZoneIdentifier: resolvedTimeZone.identifier,
            calendarIdentifier: String(describing: resolvedCalendar.identifier),
            hourFormat: hourFormatSignature(for: locale)
        )
        return cache.string(from: date, key: key) {
            let formatter = DateFormatter()
            formatter.calendar = resolvedCalendar
            formatter.locale = locale
            formatter.timeZone = resolvedTimeZone
            formatter.setLocalizedDateFormatFromTemplate("EEE d MMM jm")
            return formatter
        }
    }

    static func relativeTime(
        _ date: Date,
        relativeTo referenceDate: Date,
        locale: Locale = .autoupdatingCurrent
    ) -> String {
        cache.relativeString(for: date, relativeTo: referenceDate, locale: locale)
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
            calendarIdentifier: "",
            hourFormat: hourFormatSignature(for: locale)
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
            calendarIdentifier: String(describing: calendar.identifier),
            hourFormat: ""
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

private final class SizingDatePicker: NSDatePicker {
    override var intrinsicContentSize: NSSize {
        let base = super.intrinsicContentSize
        // AppKit's NSDatePickerCell under-measures RTL/Arabic-Indic 12-hour times (e.g. "١٠:٠٠ م"),
        // clipping the trailing bezel or AM/PM marker. Reserve breathing room across all locales.
        return NSSize(width: max(ceil(base.width) + 14, 98), height: max(ceil(base.height), 24))
    }
}

private struct WallClockDatePicker: NSViewRepresentable {
    let label: String
    let identifier: String
    @Binding var selection: Date

    @MainActor
    final class Coordinator: NSObject {
        var selection: Binding<Date>

        init(selection: Binding<Date>) {
            self.selection = selection
        }

        @objc func dateChanged(_ sender: NSDatePicker) {
            selection.wrappedValue = sender.dateValue
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(selection: $selection)
    }

    func makeNSView(context: Context) -> NSDatePicker {
        let picker = SizingDatePicker()
        picker.datePickerStyle = .textFieldAndStepper
        picker.datePickerElements = .hourMinute
        picker.isBezeled = true
        picker.drawsBackground = true
        picker.target = context.coordinator
        picker.action = #selector(Coordinator.dateChanged(_:))
        picker.setContentHuggingPriority(.required, for: .horizontal)
        picker.setContentCompressionResistancePriority(.required, for: .horizontal)
        applyConfiguration(to: picker, context: context)
        return picker
    }

    func updateNSView(_ nsView: NSDatePicker, context: Context) {
        context.coordinator.selection = $selection
        applyConfiguration(to: nsView, context: context)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSDatePicker, context: Context) -> CGSize? {
        nsView.intrinsicContentSize
    }

    private func applyConfiguration(to picker: NSDatePicker, context: Context) {
        let locale = context.environment.locale
        if picker.locale != locale {
            picker.locale = locale
            picker.invalidateIntrinsicContentSize()
        }
        let calendar = context.environment.calendar
        if picker.calendar != calendar {
            picker.calendar = calendar
        }
        if picker.timeZone != calendar.timeZone {
            picker.timeZone = calendar.timeZone
        }
        let direction: NSUserInterfaceLayoutDirection =
            context.environment.layoutDirection == .rightToLeft ? .rightToLeft : .leftToRight
        if picker.userInterfaceLayoutDirection != direction {
            picker.userInterfaceLayoutDirection = direction
        }
        if picker.dateValue != selection {
            picker.dateValue = selection
        }
        picker.setAccessibilityLabel(label)
        picker.setAccessibilityIdentifier(identifier)
    }
}

private struct BedtimeRangePickers: View {
    let startLabel: String
    let startPickerLabel: String
    let startIdentifier: String
    let startSeconds: Int
    let updateStart: (Int) -> Void

    let bedLabel: String
    let bedNextDayLabel: String
    let bedPickerLabel: String
    let bedIdentifier: String
    let bedSeconds: Int
    let updateBed: (Int) -> Void

    var body: some View {
        HStack(alignment: .bottom, spacing: 14) {
            VStack(alignment: .leading, spacing: 5) {
                Text(startLabel)
                    .font(.callout.weight(.medium))
                WallClockDatePicker(
                    label: startPickerLabel,
                    identifier: startIdentifier,
                    selection: timeBinding(seconds: startSeconds, update: updateStart)
                )
            }

            Image(systemName: "arrow.right")
                .flipsForRightToLeftLayoutDirection(true)
                .foregroundStyle(BeddyPalette.muted)
                .padding(.bottom, 6)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 5) {
                Text(bedSeconds < startSeconds ? bedNextDayLabel : bedLabel)
                    .font(.callout.weight(.medium))
                WallClockDatePicker(
                    label: bedPickerLabel + (bedSeconds < startSeconds ? ", next day" : ""),
                    identifier: bedIdentifier,
                    selection: timeBinding(seconds: bedSeconds, update: updateBed)
                )
            }

            BeddyDurationBadge(startSeconds: startSeconds, bedSeconds: bedSeconds)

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
    var playingVoice: @MainActor () -> ButlerPersonality? = { nil }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast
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
                    // A taller window can reveal the artwork without moving it.
                    let isVisible = viewportHeight <= 0 || (frame.maxY > -16 && frame.minY < viewportHeight + 16)
                    Color.clear
                        .onAppear { isWithinViewport = isVisible }
                        .onChange(of: isVisible) { isWithinViewport = $0 }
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
                        .strokeBorder(
                            contrast == .increased
                                ? BeddyPalette.highContrastBorder(reduceTransparency: reduceTransparency)
                                : (reduceTransparency ? BeddyPalette.lineSolid : BeddyPalette.lineHover),
                            lineWidth: contrast == .increased ? 1.5 : 1
                        )
                }
        case .preview:
            if staticCapture, let image = NSImage(named: personality.rigAssetName) {
                let frame = personality.fullFigure(
                    in: CGSize(width: 144, height: 172), aspect: image.size.width / image.size.height
                )
                Image(nsImage: image)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: frame.width, height: frame.height)
                    .position(x: frame.midX, y: frame.midY)
                    .frame(width: 144, height: 172)
            } else {
                ButlerRiggedView(
                    personality: personality,
                    motionEnabled: !reduceMotion && isWithinViewport,
                    isVisible: isWithinViewport,
                    contentMode: .fit,
                    intensity: 1,
                    playingVoice: playingVoice
                )
                .frame(width: 144, height: 172)
            }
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
    @State private var savedName: String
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
        _savedName = State(initialValue: value)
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
            // Save while typing: closing the window or quitting does not end editing first.
            .onChange(of: draft) { savedName = commit($0) }
            .onChange(of: value) { updatedValue in
                // A name set elsewhere, such as by Restore Defaults, replaces the text being typed.
                if updatedValue != savedName {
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

/// Keep the native disclosure triangle for keyboard and VoiceOver. Extend its
/// click target across the heading, without intercepting the controls below.
private struct PreferencesDisclosure<Content: View>: View {
    let title: LocalizedStringKey
    let identifier: String
    @Binding var isExpanded: Bool
    @ViewBuilder let content: Content
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @State private var hovering = false

    var body: some View {
        DisclosureGroup(isExpanded: $isExpanded) {
            content
        } label: {
            Text(title)
                .padding(.leading, 4)
                .frame(maxWidth: .infinity, minHeight: 30, alignment: .leading)
                .background(
                    hovering
                        ? (reduceTransparency ? BeddyPalette.solidControl : Color.white.opacity(0.065))
                        : Color.clear,
                    in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                )
                .contentShape(Rectangle())
                .onHover { hovering = $0 }
                .onTapGesture {
                    withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) {
                        isExpanded.toggle()
                    }
                }
                // On macOS an ID on DisclosureGroup itself overrides every descendant.
                .accessibilityIdentifier(identifier)
                .padding(.leading, -4)
                // Compensate for macOS DisclosureGroup's built-in 4pt trailing label inset so the
                // full row width stays clickable right up to the card's inner trailing edge.
                .padding(.trailing, -4)
        }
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
    @State private var showingWeekPreview = false

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    private var increasedContrast: Bool { contrast == .increased }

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
                    VStack(spacing: 0) {
                        sectionLinks(proxy)
                            .background(alignment: .top) {
                                // Backs the transparent title bar behind the fixed section links.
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
                        ScrollView {
                            preferenceSections
                        }
                        .coordinateSpace(name: "beddy-preferences-scroll")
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
                    }
                    .onReceive(
                        NotificationCenter.default.publisher(for: .beddyWelcomeGuideRequested, object: settings)
                    ) { _ in
                        // The Welcome card sits at the top, and may already be shown but scrolled away.
                        scroll(to: "preferences-top", using: proxy)
                    }
                    .onChange(of: settings.hasCompletedOnboarding) { _ in
                        scroll(to: "preferences-top", using: proxy)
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
            .onReceive(
                // The week preview names tonight, and a window can stay open past midnight.
                NotificationCenter.default.publisher(for: .NSCalendarDayChanged).receive(on: DispatchQueue.main)
            ) { _ in
                scheduler.refreshTimeDependentState()
            }
        }
    }

    private func sectionLinks(_ proxy: ScrollViewProxy) -> some View {
        HStack(spacing: 0) {
            sectionLink(settings.hasCompletedOnboarding ? "Tonight" : "Welcome", "moon.stars", "preferences-top", proxy)
            Spacer()
            sectionLink("Bedtime", "clock", "bedtime", proxy)
            Spacer()
            sectionLink("Nudges", "moon.zzz", "nudges", proxy)
            Spacer()
            sectionLink("Snooze", "timer", "snooze", proxy)
            Spacer()
            sectionLink("Startup", "power", "startup", proxy)
        }
        .buttonStyle(BeddySubtleButtonStyle())
        .font(.callout.weight(.medium))
        .foregroundStyle(BeddyPalette.blueBright)
        .frame(maxWidth: 800)
        .padding(.horizontal, 18)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity)
        .overlay(alignment: .bottom) { Divider() }
    }

    private func sectionLink(_ title: String, _ symbol: String, _ target: String, _ proxy: ScrollViewProxy) -> some View
    {
        Button {
            scroll(to: target, using: proxy)
        } label: {
            Label(title, systemImage: symbol)
                .labelStyle(.titleAndIcon)
        }
        .accessibilityHint("Scroll to \(title)")
        .accessibilityIdentifier("preferences.jump.\(target)")
    }

    private func scroll(to target: String, using proxy: ScrollViewProxy) {
        DispatchQueue.main.async {
            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.3)) {
                proxy.scrollTo(target, anchor: .top)
            }
        }
    }

    private var preferenceSections: some View {
        VStack(alignment: .leading, spacing: 4) {
            header
            tonightSection.padding(.top, 12)
            scheduleSection.padding(.top, 12).id("bedtime")
            upcomingWeekSection.padding(.top, 12)
            personalitySection.padding(.top, 12).id("nudges")
            if settings.nudgeDelivery.includesSound && availableMaximumPersonalities.count > 1 {
                behaviorSection.padding(.top, 12)
            }
            BeddyCard(title: "Snooze", symbol: "timer", tint: BeddyPalette.blue) {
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
            .padding(.top, 12)
            .id("snooze")
            startupSection.padding(.top, 12).id("startup")
            footer.padding(.top, 12)
        }
        .frame(maxWidth: 800)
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
            PreferencesDisclosure(
                title: "Preview your schedule", identifier: "schedule.weekPreview", isExpanded: $showingWeekPreview
            ) {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(0..<7, id: \.self) { offset in
                        schedulePreviewRow(offset: offset)
                    }
                }
                .padding(.top, 8)
            }
        }
    }

    private func schedulePreviewRow(offset: Int) -> some View {
        let firstRow = Self.firstPreviewRow(schedule: settings.weeklySchedule)
        let preview = Self.scheduleDayPreview(
            offset: firstRow.offset + offset,
            schedule: settings.weeklySchedule,
            primaryName: settings.primaryScheduleName,
            alternateName: settings.alternateScheduleName
        )
        let isTonight = offset == 0 && firstRow.isTonight
        let rowLabel = isTonight ? "Tonight · \(preview.dayLabel)" : preview.dayLabel
        let pillTint: Color =
            switch preview.selection {
            case .oneNightOverride: BeddyPalette.violet
            case .alternate: BeddyPalette.warm
            case .primary: BeddyPalette.blue
            case nil: BeddyPalette.faint
            }

        return HStack(spacing: 10) {
            Text(rowLabel)
                .font(.system(size: 12.5, weight: isTonight ? .semibold : .regular))
                .foregroundStyle(isTonight ? BeddyPalette.ink : BeddyPalette.muted)
                .lineLimit(1)

            if let scheduleName = preview.scheduleName {
                Text(scheduleName)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(pillTint)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 2.5)
                    .background(
                        reduceTransparency ? BeddyPalette.solidWell : pillTint.opacity(0.14),
                        in: Capsule()
                    )
                    .overlay {
                        if increasedContrast {
                            Capsule().strokeBorder(pillTint, lineWidth: 1.25)
                        } else if reduceTransparency {
                            Capsule().strokeBorder(pillTint.opacity(0.65), lineWidth: 1)
                        }
                    }
                    .lineLimit(1)
            }

            Spacer(minLength: 8)

            Text(preview.compactRangeText)
                .font(.system(size: 12.5, weight: preview.hasValidWindow ? .semibold : .regular))
                .monospacedDigit()
                .foregroundStyle(
                    preview.hasValidWindow || isTonight ? BeddyPalette.scheduleTime : BeddyPalette.muted
                )
                .lineLimit(1)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(
            isTonight
                ? (reduceTransparency ? BeddyPalette.solidControl : BeddyPalette.blue.opacity(0.10))
                : (reduceTransparency
                    ? (offset.isMultiple(of: 2) ? BeddyPalette.solidWell : Color.clear)
                    : Color.white.opacity(offset.isMultiple(of: 2) ? 0.025 : 0)),
            in: RoundedRectangle(cornerRadius: 9, style: .continuous)
        )
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(.isStaticText)
        .accessibilityLabel(isTonight ? "Tonight, \(preview.accessibilityText)" : preview.accessibilityText)
    }

    /// The row that opens the week preview, and whether it is tonight's. A window that begins after
    /// midnight is tonight's although it carries tomorrow's date, so once this morning's is over the
    /// list moves on.
    static func firstPreviewRow(
        at referenceDate: Date = Date(),
        schedule: WeeklyBedtimeSchedule,
        calendar: Calendar = .autoupdatingCurrent
    ) -> (offset: Int, isTonight: Bool) {
        let today = calendar.startOfDay(for: referenceDate)
        guard firstPreviewNight(at: referenceDate, schedule: schedule, calendar: calendar) == today,
            schedule.selection(for: today, calendar: calendar) != .oneNightOverride,
            let tomorrow = calendar.date(byAdding: .day, value: 1, to: today)
        else {
            return (0, true)
        }
        let calculator = ScheduleCalculator(calendar: calendar)
        let tonightBeginsAfterMidnight = schedule.regularWindowBeginsAfterMidnight(on: tomorrow, calendar: calendar)
        let tomorrowIsTonight =
            tonightBeginsAfterMidnight || calculator.window(on: tomorrow, schedule: schedule) == nil
        if schedule.dayReplacedByAdjustment(calendar: calendar) == today {
            // The adjusted night is over and took this morning's window with it, so tomorrow comes first.
            return (0, tomorrowIsTonight)
        }
        guard let window = calculator.window(on: today, schedule: schedule) else {
            return (tonightBeginsAfterMidnight ? 1 : 0, true)
        }
        guard window.end <= referenceDate,
            schedule.regularWindowBeginsAfterMidnight(on: today, calendar: calendar)
        else {
            return (0, true)
        }
        return (1, tomorrowIsTonight)
    }

    /// Last night comes first until its window is over. Otherwise the list begins today.
    private static func firstPreviewNight(
        at referenceDate: Date,
        schedule: WeeklyBedtimeSchedule,
        calendar: Calendar
    ) -> Date {
        let today = calendar.startOfDay(for: referenceDate)
        guard let yesterday = calendar.date(byAdding: .day, value: -1, to: today),
            let lastNight = ScheduleCalculator(calendar: calendar).window(on: yesterday, schedule: schedule),
            lastNight.end > referenceDate
        else {
            return today
        }
        return yesterday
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
        let calculator = ScheduleCalculator(calendar: calendar)
        let firstNight = firstPreviewNight(at: referenceDate, schedule: schedule, calendar: calendar)
        var night = calendar.date(byAdding: .day, value: offset, to: firstNight)
        if let replacedDay = schedule.dayReplacedByAdjustment(calendar: calendar), firstNight <= replacedDay,
            let listedNight = night, calendar.startOfDay(for: listedNight) >= replacedDay
        {
            // The adjusted night already covers this day, so the rows from here move on by one.
            night = calendar.date(byAdding: .day, value: 1, to: listedNight)
        }
        guard let day = night else {
            return ScheduleDayPreview(
                dayLabel: "",
                selection: nil,
                scheduleName: nil,
                compactRangeText: "",
                accessibilityText: "",
                hasValidWindow: false
            )
        }
        let window = calculator.window(on: day, schedule: schedule)
        let shortDay = LocalizedScheduleText.shortDay(window?.start ?? day, calendar: calendar, locale: locale)
        // A one-night adjustment (or midnight DST jump) that shifts past midnight starts on the
        // following calendar day; distinguish it so Row 0 and Row 1 never duplicate the day label.
        let shiftedToNextDay =
            window.map {
                !calendar.isDate($0.start, inSameDayAs: day) && calendar.component(.hour, from: $0.start) < 12
            } ?? false
        let label = shiftedToNextDay ? "Early \(shortDay)" : shortDay
        let selection = schedule.selection(for: day, calendar: calendar)
        let scheduleName: String? =
            switch selection {
            case .oneNightOverride: "Tonight’s adjustment"
            case .alternate: alternateName
            case .primary: primaryName
            case nil: nil
            }
        guard schedule.times(for: day, calendar: calendar) != nil else {
            return ScheduleDayPreview(
                dayLabel: label,
                selection: nil,
                scheduleName: nil,
                compactRangeText: "No reminders",
                accessibilityText: "\(label): no reminders",
                hasValidWindow: false
            )
        }
        guard let window else {
            return ScheduleDayPreview(
                dayLabel: label,
                selection: selection,
                scheduleName: scheduleName,
                compactRangeText: "No valid window",
                accessibilityText: "\(label): no valid window",
                hasValidWindow: false
            )
        }
        let crossesMidnight = !calendar.isDate(window.start, inSameDayAs: window.end)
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

            Text("Beddy Butler")
                .font(.largeTitle.weight(.semibold))
                .foregroundStyle(BeddyPalette.ink)
                .accessibilityAddTraits(.isHeader)

            Spacer(minLength: 12)

            Label(headerStatusTitle, systemImage: headerStatusSymbol)
                .font(.callout.weight(.semibold))
                .foregroundStyle(headerStatusTextColor)
                .padding(.horizontal, 13)
                .padding(.vertical, 8)
                .statusCapsule(tint: headerStatusTint)
                .accessibilityLabel("Beddy Butler status: \(headerStatusTitle)")
        }
        .padding(.horizontal, 2)
        .padding(.top, 4)
    }

    private var welcomeSchedule: some View {
        var firstRow = Self.firstPreviewRow(schedule: settings.weeklySchedule)
        if firstRow == (0, true),
            let window = ScheduleCalculator().window(on: Date(), schedule: settings.weeklySchedule),
            window.end <= Date()
        {
            // Tonight's window is already over, so Start leads to the next one.
            firstRow = (1, false)
        }
        let preview = Self.scheduleDayPreview(
            offset: firstRow.offset,
            schedule: settings.weeklySchedule,
            primaryName: settings.primaryScheduleName,
            alternateName: settings.alternateScheduleName
        )
        let delivery =
            switch settings.nudgeDelivery {
            case .sound: "\(settings.personality.title) voice"
            case .visual: "Silent badge"
            case .both: "\(settings.personality.title) voice and badge"
            }
        let night = firstRow.isTonight ? "Tonight" : preview.dayLabel
        let summary =
            preview.hasValidWindow
            ? "\(night): \(preview.compactRangeText)  ·  \(delivery)"
            : "\(night): \(preview.compactRangeText)"
        return Text(summary)
            .font(.body.weight(.semibold))
            .monospacedDigit()
            .foregroundStyle(BeddyPalette.blueBright)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityLabel(
                preview.hasValidWindow ? "\(preview.accessibilityText), \(delivery)" : preview.accessibilityText)
    }

    private var welcomeSection: some View {
        HStack(spacing: 20) {
            deliveryArtwork
            VStack(alignment: .leading, spacing: 12) {
                Text("I’ll be in your menu bar when it’s time to turn in.")
                    .font(.title3.weight(.semibold))
                    .fixedSize(horizontal: false, vertical: true)

                if !settings.hasActivatedSchedule {
                    welcomeSchedule
                    Toggle("Open Beddy Butler at login", isOn: launchAtLoginBinding)
                        .accessibilityIdentifier("onboarding.openAtLogin")
                    loginItemError
                }

                Button(settings.hasActivatedSchedule ? "Close Welcome Guide" : "Start Beddy Butler") {
                    let replay = settings.hasActivatedSchedule
                    settings.completeOnboarding()
                    if replay {
                        AccessibilityAnnouncer.post("Welcome guide closed.")
                    } else if let nextNudge = scheduler.nextNudge {
                        AccessibilityAnnouncer.post(
                            "Beddy Butler started. Next nudge: \(LocalizedScheduleText.dayAndTime(nextNudge))."
                        )
                    } else {
                        AccessibilityAnnouncer.post("Beddy Butler started.")
                    }
                }
                .primaryGlassButton()
                .controlSize(.large)
                .accessibilityLabel(settings.hasActivatedSchedule ? "Close Welcome Guide" : "Start Beddy Butler")
                .accessibilityIdentifier("onboarding.start")
                .accessibilityHint(
                    settings.hasActivatedSchedule
                        ? "Dismiss the guide without changing your schedule"
                        : "Completes setup; settings can still be changed at any time"
                )

                VStack(alignment: .leading, spacing: 7) {
                    Label("Choose when reminders begin and when you intend to be in bed.", systemImage: "1.circle.fill")
                    Label("Choose sound, a visual badge, or both; then preview it.", systemImage: "2.circle.fill")
                    if !settings.hasActivatedSchedule {
                        Label("Click Start Beddy Butler when tonight looks right.", systemImage: "3.circle.fill")
                    }
                }
                .font(.callout)
                .foregroundStyle(BeddyPalette.muted)
                .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var tonightSection: some View {
        BeddyCard(
            title: settings.hasCompletedOnboarding ? "Tonight" : "Welcome to the night shift",
            symbol: showsPausedStyle ? "pause.circle.fill" : "moon.stars.fill",
            tint: showsPausedStyle ? BeddyPalette.warm : BeddyPalette.violet,
            emphasized: true
        ) {
            if !settings.hasCompletedOnboarding {
                welcomeSection
            }
            VStack(alignment: .leading, spacing: 12) {
                if settings.hasActivatedSchedule {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(scheduleHeading)
                            .font(.title3.weight(.semibold))
                            .textSelection(.enabled)
                        if captureAllSections {
                            scheduleDetailText(relativeTo: Date())
                        } else {
                            TimelineView(.periodic(from: .now, by: 60)) { context in
                                scheduleDetailText(relativeTo: context.date)
                            }
                        }
                    }
                }

                if scheduler.visualNudgePending {
                    Button {
                        scheduler.acknowledgeVisualNudge()
                        AccessibilityAnnouncer.post(scheduler.lastEvent)
                    } label: {
                        Label("Acknowledge badge", systemImage: "checkmark")
                    }
                    .badgeActionStyle(primary: settings.hasCompletedOnboarding && !settings.isMuted())
                    .accessibilityIdentifier("tonight.acknowledge")
                    .accessibilityHint("Clears the persistent visual bedtime nudge")
                }

                if settings.hasActivatedSchedule {
                    tonightActions
                }

                PreferencesDisclosure(
                    title: "One-night adjustment", identifier: "tonight.override.disclosure",
                    isExpanded: $showingTonightOverride
                ) {
                    VStack(alignment: .leading, spacing: 10) {
                        Toggle("Use different times tonight", isOn: tonightOverrideBinding)
                            .accessibilityIdentifier("tonight.override.enabled")
                            .help("These times take priority tonight, even on a normally inactive night.")
                            .accessibilityHint("Temporarily overrides your regular schedule for tonight only")

                        if tonightOverrideBinding.wrappedValue {
                            BedtimeRangePickers(
                                startLabel: "Begin nudging",
                                startPickerLabel: "Tonight begin nudging",
                                startIdentifier: "tonight.override.start",
                                startSeconds: settings.tonightOverrideStartSeconds,
                                updateStart: { settings.updateTonightOverrideStartSeconds($0) },
                                bedLabel: "Bedtime",
                                bedNextDayLabel: "Bedtime next day",
                                bedPickerLabel: "Tonight bedtime",
                                bedIdentifier: "tonight.override.bedtime",
                                bedSeconds: settings.tonightOverrideBedSeconds,
                                updateBed: { settings.updateTonightOverrideBedSeconds($0) }
                            )

                            if settings.tonightOverrideStartSeconds == settings.tonightOverrideBedSeconds {
                                Label(
                                    "Choose two different times.",
                                    systemImage: "clock.badge.exclamationmark"
                                )
                                .font(.callout)
                                .foregroundStyle(BeddyPalette.warm)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, 8)
                }

                if !visibleStatusMessage.isEmpty {
                    Text(visibleStatusMessage)
                        .font(.caption)
                        .foregroundStyle(BeddyPalette.muted)
                        .textSelection(.enabled)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var tonightActions: some View {
        HStack(spacing: 10) {
            if scheduler.hasFinishedTonight {
                Button {
                    scheduler.undoFinishTonight()
                    AccessibilityAnnouncer.post(scheduler.lastEvent)
                } label: {
                    Label("Undo finish", systemImage: "arrow.uturn.backward")
                }
                .badgeActionStyle(primary: settings.hasCompletedOnboarding)
                .accessibilityLabel("Undo finish")
                .accessibilityIdentifier("tonight.undoFinish")
                .help("Resume reminders and restore any waiting menu bar badge.")
            } else if settings.isMuted() {
                Button {
                    scheduler.resumeNudges()
                    AccessibilityAnnouncer.post(scheduler.lastEvent)
                } label: {
                    Label("Resume nudges", systemImage: "play.fill")
                }
                .badgeActionStyle(primary: settings.hasCompletedOnboarding)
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

                    Button("Pause tonight") {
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

                Button(scheduler.pausesTonight ? "Pause tonight" : "Pause next bedtime") {
                    scheduler.muteForCurrentWindow()
                    AccessibilityAnnouncer.post(scheduler.lastEvent)
                }
                .buttonStyle(BeddySecondaryButtonStyle())
                .accessibilityIdentifier("tonight.pause")
                .disabled(!scheduler.canPause)
                .accessibilityHint("Pause reminders for the current or next bedtime window")
                .help("Pause reminders for the current or next bedtime window")
            }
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
                    startIdentifier: "schedule.primary.start",
                    startSeconds: settings.startSeconds,
                    updateStart: settings.updateStartSeconds,
                    bedLabel: "Bedtime",
                    bedNextDayLabel: "Bedtime next day",
                    bedPickerLabel: "Bedtime",
                    bedIdentifier: "schedule.primary.bedtime",
                    bedSeconds: settings.bedSeconds,
                    updateBed: settings.updateBedSeconds
                )

                if settings.startSeconds == settings.bedSeconds {
                    Label(
                        "Choose two different times.",
                        systemImage: "clock.badge.exclamationmark"
                    )
                    .font(.callout)
                    .foregroundStyle(BeddyPalette.warm)
                }

                Divider()

                HStack {
                    Text("Nudge every")
                    Slider(value: frequencyBinding, in: 1...30, step: 1)
                        .accessibilityLabel("Nudge every")
                        .accessibilityValue(
                            "\(Int(settings.frequencyMinutes)) to \(Int(ceil(settings.frequencyMinutes * 1.7))) minutes"
                        )
                        .accessibilityIdentifier("schedule.frequency")
                        .help("The time between nudges varies naturally within this range.")
                    Text("\(Int(settings.frequencyMinutes)) to \(Int(ceil(settings.frequencyMinutes * 1.7))) min")
                        .monospacedDigit()
                        .frame(minWidth: 80, alignment: .trailing)
                }

                Divider()

                VStack(alignment: .leading, spacing: 8) {
                    Text("Active nights")
                        .font(.callout.weight(.medium))

                    BeddyChipFlowLayout(horizontalSpacing: 6, verticalSpacing: 6) {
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
                        Label("No active nights selected.", systemImage: "calendar.badge.exclamationmark")
                            .font(.callout)
                            .foregroundStyle(BeddyPalette.warm)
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
                                placeholder: "Other",
                                value: settings.alternateScheduleName,
                                accessibilityLabel: "Second schedule name",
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
                        .help(
                            "A rotating cycle counts every day, so it suits patterns such as four days on and four days off. Regular reminders still come only on active nights."
                        )

                        if settings.alternateSchedulePattern == .selectedWeekdays {
                            VStack(alignment: .leading, spacing: 8) {
                                Text(Self.alternateScheduleNightsTitle(settings.alternateScheduleName))
                                    .font(.callout.weight(.medium))

                                BeddyChipFlowLayout(horizontalSpacing: 6, verticalSpacing: 6) {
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

                                if let warning = Self.alternateScheduleWeekdaysWarning(
                                    activeWeekdays: settings.activeWeekdays,
                                    alternateWeekdays: settings.alternateScheduleWeekdays,
                                    primaryScheduleName: settings.primaryScheduleName,
                                    alternateScheduleName: settings.alternateScheduleName
                                ) {
                                    Label(warning, systemImage: "calendar.badge.exclamationmark")
                                        .font(.callout)
                                        .foregroundStyle(BeddyPalette.warm)
                                        .fixedSize(horizontal: false, vertical: true)
                                        .accessibilityIdentifier("schedule.alternate.warning")
                                }
                            }
                        } else {
                            VStack(alignment: .leading, spacing: 10) {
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
                            }
                        }

                        BedtimeRangePickers(
                            startLabel: "Begin nudging",
                            startPickerLabel: "\(settings.alternateScheduleName) nudge start time",
                            startIdentifier: "schedule.alternate.start",
                            startSeconds: settings.alternateStartSeconds,
                            updateStart: settings.updateAlternateStartSeconds,
                            bedLabel: "Bedtime",
                            bedNextDayLabel: "Bedtime next day",
                            bedPickerLabel: "\(settings.alternateScheduleName) bedtime",
                            bedIdentifier: "schedule.alternate.bedtime",
                            bedSeconds: settings.alternateBedSeconds,
                            updateBed: settings.updateAlternateBedSeconds
                        )

                        if settings.alternateStartSeconds == settings.alternateBedSeconds {
                            Label(
                                "Choose two different times.",
                                systemImage: "clock.badge.exclamationmark"
                            )
                            .font(.callout)
                            .foregroundStyle(BeddyPalette.warm)
                        }
                    }
                    .padding(12)
                    .background(
                        reduceTransparency ? BeddyPalette.solidWell : Color.primary.opacity(0.035),
                        in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                    )
                    .overlay {
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(
                                increasedContrast
                                    ? BeddyPalette.highContrastBorder(reduceTransparency: reduceTransparency)
                                    : (reduceTransparency ? BeddyPalette.lineSolid : Color.primary.opacity(0.07)),
                                lineWidth: increasedContrast ? 1.5 : 1
                            )
                    }
                }

                Label(Self.timeZoneDisplayName(timeZoneIdentifier), systemImage: "globe")
                    .font(.callout)
                    .foregroundStyle(BeddyPalette.muted)
                    .fixedSize(horizontal: false, vertical: true)
                    .help("Travel and clock changes update automatically.")
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder
    private var deliveryArtwork: some View {
        if settings.nudgeDelivery.includesSound {
            butlerPortrait
        } else {
            Image(systemName: MenuBarIcon.nudgeSymbol)
                .font(.system(size: 48, weight: .medium))
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(BeddyPalette.violet)
                .frame(width: 144, height: 172)
                .accessibilityHidden(true)
        }
    }

    private var butlerPortrait: some View {
        AnimatedButlerArtwork(
            personality: settings.personality,
            presentation: .preview,
            viewportHeight: scrollViewportHeight,
            staticCapture: captureAllSections,
            playingVoice: { [weak source = scheduler] in source?.playingPersonality }
        )
    }

    private var personalitySection: some View {
        BeddyCard(title: "Nudges", symbol: MenuBarIcon.nudgeSymbol, tint: BeddyPalette.violet) {
            VStack(alignment: .leading, spacing: 14) {
                Picker("Nudge delivery", selection: nudgeDeliveryBinding) {
                    ForEach(NudgeDelivery.allCases) { delivery in
                        Text(delivery.title).tag(delivery)
                    }
                }
                .pickerStyle(.segmented)
                .accessibilityLabel("Nudge delivery")
                .accessibilityIdentifier("nudge.delivery")
                .help(settings.nudgeDelivery.guidance)
                .accessibilityHint("Choose an audible reminder, a persistent visual badge, or both")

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
                    deliveryArtwork

                    VStack(alignment: .leading, spacing: 10) {
                        Text(settings.nudgeDelivery.includesSound ? settings.personality.title : "Silent badge")
                            .font(.title3.weight(.semibold))
                            .foregroundStyle(BeddyPalette.ink)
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
                        .disabled(scheduler.previewDelivery == nil)
                        .accessibilityLabel(previewLabel)
                        .accessibilityIdentifier("nudge.preview")
                        .accessibilityHint(previewAccessibilityHint)
                    }
                }

                if settings.nudgeDelivery.includesSound {
                    Divider()

                    HStack(spacing: 10) {
                        Label {
                            Text("Voice volume")
                        } icon: {
                            // The symbols differ in width, which would move the slider while it is dragged.
                            Image(systemName: volumeSymbol).frame(width: 22, alignment: .leading)
                        }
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
                        .foregroundStyle(BeddyPalette.warm)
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
                                "Notification permission is disabled in System Settings. The menu bar badge still works.",
                                systemImage: "exclamationmark.triangle.fill"
                            )
                            .font(.callout)
                            .foregroundStyle(BeddyPalette.warm)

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
                            .foregroundStyle(BeddyPalette.danger)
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
                    .help("Every few nudges, the butler grows more persuasive. Each bedtime window resets the voice.")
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
                .disabled(!settings.progressiveMode)
                .accessibilityIdentifier("behavior.maximumPersonality")

                if settings.canEscalateVoice {
                    Label(
                        "\(settings.personality.title)  →  \(settings.effectiveMaximumPersonality.title)",
                        systemImage: "chart.line.uptrend.xyaxis"
                    )
                    .font(.callout.weight(.medium))
                    .foregroundStyle(BeddyPalette.muted)
                    .accessibilityLabel(
                        "\(settings.personality.title) to \(settings.effectiveMaximumPersonality.title)"
                    )
                } else if settings.progressiveMode {
                    Text("Steady mode")
                        .font(.callout)
                        .foregroundStyle(BeddyPalette.muted)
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
                        .foregroundStyle(BeddyPalette.warm)
                    Button("Open Login Items Settings") {
                        loginItemManager.openSystemSettings()
                    }
                    .buttonStyle(BeddySecondaryButtonStyle())
                    .accessibilityLabel("Open Login Items Settings")
                    .accessibilityIdentifier("startup.openSettings")
                } else if loginItemManager.state == .unavailable {
                    #if DEBUG
                        Label("Launch at login becomes available in a signed app build.", systemImage: "info.circle")
                            .foregroundStyle(BeddyPalette.muted)
                    #endif
                }

                loginItemError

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
                "Schedules, personality, volume, snooze duration and nudge options will return to their recommended values. Pauses, one-night adjustments and waiting nudges will be cleared. Open at Login and macOS notification permission stay unchanged."
            )
        }
    }

    @ViewBuilder
    private var loginItemError: some View {
        if let error = loginItemManager.lastError {
            Label(error, systemImage: "xmark.octagon.fill")
                .font(.callout)
                .foregroundStyle(BeddyPalette.danger)
                .textSelection(.enabled)
        }
    }

    private var footer: some View {
        Text("\(ApplicationMetadata.displayName) \(ApplicationMetadata.shortVersion)")
            .font(.caption)
            .foregroundStyle(BeddyPalette.muted)
            .frame(maxWidth: .infinity)
    }

    @ViewBuilder
    private func weekdayLabel(_ label: String, selected: Bool) -> some View {
        HStack(spacing: 3) {
            if selected {
                Image(systemName: "checkmark")
                    .font(.caption2.weight(.bold))
            }
            Text(label)
                .lineLimit(1)
        }
        .fixedSize(horizontal: true, vertical: false)
        .frame(minWidth: 30)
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

    static func alternateScheduleWeekdaysWarning(
        activeWeekdays: Set<Int>,
        alternateWeekdays: Set<Int>,
        primaryScheduleName: String,
        alternateScheduleName: String
    ) -> String? {
        if alternateWeekdays.isEmpty {
            return "Choose at least one night. \(primaryScheduleName) currently applies on every active night."
        }
        if activeWeekdays.intersection(alternateWeekdays).isEmpty {
            return
                "None of the selected \(alternateScheduleName) nights are active above, so \(alternateScheduleName) won’t run."
        }
        return nil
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

    static func headerStatus(
        for state: ButlerEveningState,
        hasActivatedSchedule: Bool
    ) -> (title: String, symbol: String, tint: Color) {
        switch state {
        case .awaitingSetup:
            ("Awaiting setup", "clock", BeddyPalette.blueBright)
        case .finishedTonight:
            ("Finished", "moon.zzz.fill", BeddyPalette.violet)
        case .visualNudgeWaiting(let count, _, _, _):
            (
                hasActivatedSchedule ? (count == 1 ? "Nudge waiting" : "Nudges waiting") : "Badge preview",
                MenuBarIcon.nudgeSymbol, BeddyPalette.warm
            )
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

    private var headerStatus: (title: String, symbol: String, tint: Color) {
        Self.headerStatus(for: scheduler.eveningState, hasActivatedSchedule: settings.hasActivatedSchedule)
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
            return settings.activeWeekdays.isEmpty ? "No active nights" : "Waiting for a valid bedtime window"
        }
    }

    @ViewBuilder
    private func scheduleDetailText(relativeTo referenceDate: Date) -> some View {
        if let detail = scheduleDetail(relativeTo: referenceDate) {
            Text(detail)
                .font(.callout)
                .foregroundStyle(BeddyPalette.muted)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func scheduleDetail(relativeTo referenceDate: Date) -> String? {
        switch scheduler.eveningState {
        case .awaitingSetup, .snoozed, .paused:
            return nil
        case .finishedTonight(let nextNudge):
            if let nextNudge {
                return "Next nudge: \(LocalizedScheduleText.dayAndTime(nextNudge))."
            }
            return "No further nudges scheduled."
        case .visualNudgeWaiting(_, let nextNudge, let mutedUntil, let isSnoozed):
            if let mutedUntil {
                let action = isSnoozed ? "Snoozed" : "Paused"
                return "\(action) until \(LocalizedScheduleText.dayAndTime(mutedUntil))."
            }
            return nextNudge.map { "Next nudge: \(LocalizedScheduleText.dayAndTime($0))." }
        case .scheduled(let nextNudge, let personality):
            let relative = LocalizedScheduleText.relativeTime(nextNudge, relativeTo: referenceDate)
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
            return settings.activeWeekdays.isEmpty
                ? "Choose at least one night below to resume scheduling."
                : "Adjust the bedtime window below to resume scheduling."
        }
    }

    private var snoozeHelp: String {
        scheduler.canSnooze
            ? "Stay quiet for \(settings.snoozeMinutes) minutes, or until bedtime if sooner"
            : "Snooze becomes available during the bedtime window"
    }

    private var previewLabel: String {
        switch scheduler.previewDelivery ?? .visual {
        case .sound:
            settings.personality.sampleLabel
        case .visual:
            "Preview Visual Badge"
        case .both:
            "Preview Sound + Badge"
        }
    }

    private var previewSymbol: String {
        settings.nudgeDelivery.includesSound ? "speaker.wave.2.fill" : MenuBarIcon.nudgeSymbol
    }

    private var previewGuidance: String {
        switch scheduler.previewDelivery ?? .visual {
        case .sound, .both:
            settings.personality.guidance
        case .visual:
            scheduler.hasFinishedTonight
                ? "You’ve finished for tonight. Undo finish to preview a badge."
                : settings.nudgeDelivery.guidance
        }
    }

    private var previewAccessibilityHint: String {
        switch scheduler.previewDelivery ?? .visual {
        case .sound:
            "Plays one randomly selected voice clip at the chosen volume"
        case .visual:
            scheduler.hasFinishedTonight
                ? "Unavailable after finishing tonight. Undo finish to preview a badge"
                : "Shows a silent menu bar badge that remains until acknowledged"
        case .both:
            "Plays one randomly selected voice clip and shows a menu bar badge"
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
        return isStaleStatusReceipt(event) ? "" : Self.receiptBesideHeading(event)
    }

    /// The heading and its detail already give the live status, so the receipt leaves out what they
    /// say. VoiceOver still announces all of it.
    static func receiptBesideHeading(_ event: String) -> String {
        if receiptsShownInHeading.contains(event) || event.hasPrefix("Snoozed until ") { return "" }
        let waitingBadge = " Visual bedtime badge is waiting in the menu bar."
        return event.hasSuffix(waitingBadge) ? String(event.dropLast(waitingBadge.count)) : event
    }

    private static let receiptsShownInHeading: Set<String> = [
        "Schedule is active.",
        "No active nights are selected.",
        "No valid bedtime window is configured.",
        "Visual bedtime badge is waiting in the menu bar.",
        "Good night.",
        "Nudges are paused for this bedtime window.",
    ]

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

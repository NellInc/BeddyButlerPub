import Combine
import Foundation

enum NudgeDelivery: String, CaseIterable, Identifiable, Codable, Sendable {
    case sound
    case visual
    case both

    var id: String { rawValue }

    var title: String {
        switch self {
        case .sound: "Sound"
        case .visual: "Visual"
        case .both: "Both"
        }
    }

    var includesSound: Bool { self != .visual }
    var includesVisual: Bool { self != .sound }

    var guidance: String {
        switch self {
        case .sound:
            "Play a spoken bedtime reminder."
        case .visual:
            "Show a persistent badge in the menu bar until you acknowledge it."
        case .both:
            "Play the reminder and keep a visual badge waiting in the menu bar."
        }
    }

    init(storedValue: String?) {
        self = Self(rawValue: storedValue?.lowercased() ?? "") ?? .sound
    }
}

enum AlternateSchedulePattern: String, CaseIterable, Identifiable, Codable, Sendable {
    case selectedWeekdays
    case rotatingCycle

    var id: String { rawValue }

    var title: String {
        switch self {
        case .selectedWeekdays: "Selected weekdays"
        case .rotatingCycle: "Rotating cycle"
        }
    }

    init(storedValue: String?) {
        self = Self(rawValue: storedValue ?? "") ?? .selectedWeekdays
    }
}

enum UserDefaultKeys: String, CaseIterable {
    case bedTimeValue
    case startTimeValue
    case runStartup
    case selectedSound
    case frequency
    case isMuted
    case progressive
    case mutedUntil
    case voiceVolume
    case nudgeDelivery
    case activeWeekdays
    case alternateScheduleEnabled
    case alternateScheduleWeekdays
    case alternateStartTimeValue
    case alternateBedTimeValue
    case primaryScheduleName
    case alternateScheduleName
    case alternateSchedulePattern
    case rotationAnchorDate
    case rotationPrimaryDays
    case rotationAlternateDays
    case tonightOverrideDate
    case tonightOverrideAfterMidnight
    case tonightOverrideStartTimeValue
    case tonightOverrideBedTimeValue
    // Legacy Swift 6 revival keys, migrated to the neutral alternate-schedule model.
    case separateWeekendSchedule
    case weekendStartTimeValue
    case weekendBedTimeValue
    case notificationAlertsEnabled
    case pendingVisualNudgeCount
    case previewedVisualNudgeAt
    case lastVisualNudgeAt
    case lastNudgeAt
    case onboardingVersion
    case hasActivatedSchedule
    case snoozeMinutes
    case maximumPersonality
    case finishedWindowEnd
    case finishedBadgeCount
    case finishedBadgeDate
    case mutedWholeWindow
    case weekdaysNameNights
}

extension Notification.Name {
    static let beddySettingsDidChange = Notification.Name("BeddyButler.settingsDidChange")
    static let beddyScheduleDidChange = Notification.Name("BeddyButler.scheduleDidChange")
    static let beddyWelcomeGuideRequested = Notification.Name("BeddyButler.welcomeGuideRequested")
}

/// A user-selected calendar day whose identity survives time-zone changes.
struct LocalCalendarDate: Equatable, Comparable, Sendable {
    let year: Int
    let month: Int
    let day: Int

    static func < (lhs: LocalCalendarDate, rhs: LocalCalendarDate) -> Bool {
        (lhs.year, lhs.month, lhs.day) < (rhs.year, rhs.month, rhs.day)
    }

    init(date: Date, calendar: Calendar = .autoupdatingCurrent) {
        var gregorian = Calendar(identifier: .gregorian)
        gregorian.timeZone = calendar.timeZone
        let components = gregorian.dateComponents([.year, .month, .day], from: date)
        year = components.year ?? 1970
        month = components.month ?? 1
        day = components.day ?? 1
    }

    init?(storedValue: String) {
        let components = storedValue.split(separator: "-", omittingEmptySubsequences: false)
        guard components.count == 3,
            let year = Int(components[0]),
            let month = Int(components[1]),
            let day = Int(components[2]),
            (1...12).contains(month),
            (1...31).contains(day)
        else {
            return nil
        }
        self.year = year
        self.month = month
        self.day = day
        var gregorian = Calendar(identifier: .gregorian)
        gregorian.timeZone = TimeZone(secondsFromGMT: 0) ?? .gmt
        guard let date = self.date(calendar: gregorian) else {
            return nil
        }
        let validated = gregorian.dateComponents([.year, .month, .day], from: date)
        guard validated.year == year, validated.month == month, validated.day == day else {
            return nil
        }
    }

    var storedValue: String {
        String(format: "%04d-%02d-%02d", year, month, day)
    }

    func date(calendar: Calendar = .autoupdatingCurrent) -> Date? {
        var gregorian = Calendar(identifier: .gregorian)
        gregorian.timeZone = calendar.timeZone
        return gregorian.date(from: DateComponents(year: year, month: month, day: day))
    }
}

/// The persisted preferences shared by the menu, preferences window, and scheduler.
///
/// Start and bed times remain stored as seconds after local midnight. This preserves
/// compatibility with the original releases while avoiding their manual GMT offsets.
@MainActor
final class AppSettings: ObservableObject {
    nonisolated static let secondsPerDay = 86_400

    nonisolated static let defaultStartSeconds = 21 * 3_600 + 30 * 60
    nonisolated static let defaultBedSeconds = 23 * 3_600
    nonisolated static let defaultFrequencyMinutes = 8.0
    nonisolated static let defaultVoiceVolume = 0.8
    nonisolated static let currentOnboardingVersion = 1
    nonisolated static let restoringDefaultsUserInfoKey = "restoringDefaults"

    @Published private(set) var startSeconds: Int
    @Published private(set) var bedSeconds: Int
    @Published private(set) var snoozeMinutes: Int
    @Published private(set) var maximumPersonality: ButlerPersonality
    @Published private(set) var frequencyMinutes: Double
    @Published private(set) var personality: ButlerPersonality
    @Published private(set) var progressiveMode: Bool
    @Published private(set) var mutedUntil: Date?
    @Published private(set) var finishedWindowEnd: Date?
    /// True when `mutedUntil` marks the end of a whole bedtime window rather than a short snooze.
    private(set) var mutedWholeWindow: Bool
    private var finishedBadgeCount: Int
    private var finishedBadgeDate: Date?
    @Published private(set) var voiceVolume: Double
    @Published private(set) var nudgeDelivery: NudgeDelivery
    @Published private(set) var activeWeekdays: Set<Int>
    @Published private(set) var alternateScheduleEnabled: Bool
    @Published private(set) var alternateScheduleWeekdays: Set<Int>
    @Published private(set) var alternateStartSeconds: Int
    @Published private(set) var alternateBedSeconds: Int
    @Published private(set) var primaryScheduleName: String
    @Published private(set) var alternateScheduleName: String
    @Published private(set) var alternateSchedulePattern: AlternateSchedulePattern
    @Published private var rotationAnchorCalendarDate: LocalCalendarDate
    @Published private(set) var rotationPrimaryDays: Int
    @Published private(set) var rotationAlternateDays: Int
    private var tonightOverrideAfterMidnight: Bool
    @Published private var tonightOverrideCalendarDate: LocalCalendarDate?
    @Published private(set) var tonightOverrideStartSeconds: Int
    @Published private(set) var tonightOverrideBedSeconds: Int
    @Published private(set) var notificationAlertsEnabled: Bool
    @Published private(set) var pendingVisualNudgeCount: Int
    /// When the waiting badge was previewed. Releases before 2.0.9 leave this behind when they add
    /// a real nudge, so it counts only while it is still the latest.
    private var previewedVisualNudgeAt: Date?
    @Published private(set) var lastVisualNudgeAt: Date?
    /// The last nudge of either kind. Saved so that a relaunch knows whether tonight has had one.
    private(set) var lastNudgeAt: Date?
    @Published private(set) var hasActivatedSchedule: Bool = false
    @Published private(set) var hasCompletedOnboarding: Bool

    private let defaults: UserDefaults

    var rotationAnchorDate: Date {
        rotationAnchorCalendarDate.date() ?? Date()
    }

    var tonightOverrideDate: Date? {
        tonightOverrideCalendarDate?.date()
    }

    /// True while the waiting badge was only previewed and no real nudge has joined it.
    var visualNudgeIsPreview: Bool {
        pendingVisualNudgeCount > 0 && previewedVisualNudgeAt != nil && previewedVisualNudgeAt == lastVisualNudgeAt
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        // An update that was cut short while it moved the weekdays carries on where it stopped.
        if let moved = defaults.object(forKey: UserDefaultKeys.weekdaysNameNights.rawValue) as? [String: Any] {
            for key in [UserDefaultKeys.activeWeekdays, .alternateScheduleWeekdays, .rotationAnchorDate] {
                if let value = moved[key.rawValue] { defaults.set(value, forKey: key.rawValue) }
            }
        }
        let hadExistingConfiguration = Self.hasExistingConfiguration(in: defaults)
        startSeconds = Self.readSeconds(
            key: .startTimeValue,
            from: defaults,
            fallback: Self.defaultStartSeconds
        )
        bedSeconds = Self.readSeconds(
            key: .bedTimeValue,
            from: defaults,
            fallback: Self.defaultBedSeconds
        )

        let storedSnooze = Self.readInt(key: .snoozeMinutes, from: defaults)
        snoozeMinutes = storedSnooze.flatMap { [10, 20, 30, 60].contains($0) ? $0 : nil } ?? 30
        maximumPersonality = ButlerPersonality(
            storedValue: defaults.string(forKey: UserDefaultKeys.maximumPersonality.rawValue),
            fallback: .zombie
        )
        let storedFrequency = Self.finiteNumber(defaults.object(forKey: UserDefaultKeys.frequency.rawValue))
        frequencyMinutes = Self.clampFrequency(storedFrequency?.doubleValue ?? Self.defaultFrequencyMinutes)

        let storedPersonality = defaults.string(forKey: UserDefaultKeys.selectedSound.rawValue)
        personality = ButlerPersonality(storedValue: storedPersonality)
        progressiveMode = Self.storedBool(defaults.object(forKey: UserDefaultKeys.progressive.rawValue)) ?? false
        let rawMutedUntil = Self.finiteDate(defaults.object(forKey: UserDefaultKeys.mutedUntil.rawValue))
        let rawFinishedEnd = Self.finiteDate(defaults.object(forKey: UserDefaultKeys.finishedWindowEnd.rawValue))
        mutedUntil = rawMutedUntil
        if let rawMutedUntil, rawFinishedEnd == rawMutedUntil {
            finishedWindowEnd = rawFinishedEnd
            finishedBadgeCount = Self.clampVisualNudgeCount(
                Self.readInt(key: .finishedBadgeCount, from: defaults) ?? 0
            )
            finishedBadgeDate = Self.finiteDate(defaults.object(forKey: UserDefaultKeys.finishedBadgeDate.rawValue))
        } else {
            finishedWindowEnd = nil
            finishedBadgeCount = 0
            finishedBadgeDate = nil
        }
        mutedWholeWindow = rawMutedUntil != nil && defaults.bool(forKey: UserDefaultKeys.mutedWholeWindow.rawValue)
        let storedVolume = Self.finiteNumber(defaults.object(forKey: UserDefaultKeys.voiceVolume.rawValue))
        voiceVolume = Self.clampVolume(storedVolume?.doubleValue ?? Self.defaultVoiceVolume)
        nudgeDelivery = NudgeDelivery(
            storedValue: defaults.string(forKey: UserDefaultKeys.nudgeDelivery.rawValue)
        )
        activeWeekdays = Self.readActiveWeekdays(from: defaults)
        alternateScheduleEnabled = Self.readMigratedBool(
            key: .alternateScheduleEnabled,
            legacyKey: .separateWeekendSchedule,
            from: defaults,
            fallback: false
        )
        alternateScheduleWeekdays = Self.readAlternateScheduleWeekdays(from: defaults)
        alternateStartSeconds = Self.readMigratedSeconds(
            key: .alternateStartTimeValue,
            legacyKey: .weekendStartTimeValue,
            from: defaults,
            fallback: Self.defaultStartSeconds
        )
        alternateBedSeconds = Self.readMigratedSeconds(
            key: .alternateBedTimeValue,
            legacyKey: .weekendBedTimeValue,
            from: defaults,
            fallback: Self.defaultBedSeconds
        )
        primaryScheduleName = Self.readScheduleName(
            defaults.string(forKey: UserDefaultKeys.primaryScheduleName.rawValue),
            fallback: "Regular"
        )
        alternateScheduleName = Self.readScheduleName(
            defaults.string(forKey: UserDefaultKeys.alternateScheduleName.rawValue),
            fallback: "Other"
        )
        alternateSchedulePattern = AlternateSchedulePattern(
            storedValue: defaults.string(forKey: UserDefaultKeys.alternateSchedulePattern.rawValue)
        )
        rotationAnchorCalendarDate = Self.readCalendarDate(
            key: .rotationAnchorDate,
            from: defaults,
            fallback: Date()
        )
        rotationPrimaryDays = Self.clampCycleDays(
            Self.readInt(key: .rotationPrimaryDays, from: defaults) ?? 4
        )
        rotationAlternateDays = Self.clampCycleDays(
            Self.readInt(key: .rotationAlternateDays, from: defaults) ?? 4
        )
        tonightOverrideAfterMidnight = defaults.bool(forKey: UserDefaultKeys.tonightOverrideAfterMidnight.rawValue)
        tonightOverrideCalendarDate = Self.readOptionalCalendarDate(
            key: .tonightOverrideDate,
            from: defaults
        )
        tonightOverrideStartSeconds = Self.readSeconds(
            key: .tonightOverrideStartTimeValue,
            from: defaults,
            fallback: Self.defaultStartSeconds
        )
        tonightOverrideBedSeconds = Self.readSeconds(
            key: .tonightOverrideBedTimeValue,
            from: defaults,
            fallback: Self.defaultBedSeconds
        )
        notificationAlertsEnabled =
            defaults.object(forKey: UserDefaultKeys.notificationAlertsEnabled.rawValue) as? Bool ?? false
        pendingVisualNudgeCount = Self.clampVisualNudgeCount(
            Self.readInt(key: .pendingVisualNudgeCount, from: defaults) ?? 0
        )
        previewedVisualNudgeAt = Self.finiteDate(
            defaults.object(forKey: UserDefaultKeys.previewedVisualNudgeAt.rawValue)
        )
        lastVisualNudgeAt = Self.finiteDate(defaults.object(forKey: UserDefaultKeys.lastVisualNudgeAt.rawValue))
        lastNudgeAt = Self.finiteDate(defaults.object(forKey: UserDefaultKeys.lastNudgeAt.rawValue))

        if let storedVersion = Self.readInt(key: .onboardingVersion, from: defaults) {
            hasCompletedOnboarding = storedVersion >= Self.currentOnboardingVersion
        } else {
            // Anyone with settings from a historical release has already configured the app.
            hasCompletedOnboarding = hadExistingConfiguration
            if !hadExistingConfiguration {
                defaults.set(0, forKey: UserDefaultKeys.onboardingVersion.rawValue)
            }
        }

        // Neither replaying the welcome guide nor updating from a release without the Start
        // step (2.0.2 and earlier) may turn off an established routine.
        let alreadyCompleted = hasCompletedOnboarding
        hasActivatedSchedule =
            (defaults.object(forKey: UserDefaultKeys.hasActivatedSchedule.rawValue) as? Bool)
            ?? (alreadyCompleted || hadExistingConfiguration)
        defaults.set(hasActivatedSchedule, forKey: UserDefaultKeys.hasActivatedSchedule.rawValue)
        if defaults.object(forKey: UserDefaultKeys.weekdaysNameNights.rawValue) == nil {
            moveSavedWeekdaysToTheirNights()
            defaults.set(
                [
                    UserDefaultKeys.activeWeekdays.rawValue: activeWeekdays.sorted(),
                    UserDefaultKeys.alternateScheduleWeekdays.rawValue: alternateScheduleWeekdays.sorted(),
                    UserDefaultKeys.rotationAnchorDate.rawValue: rotationAnchorCalendarDate.storedValue,
                ] as [String: Any], forKey: UserDefaultKeys.weekdaysNameNights.rawValue)
        }
        persistAll()
    }

    /// Before 2.0.9 a weekday was the day a window began on, so Friday at 00:30 came early on Friday. It now
    /// names the night, and an existing schedule moves with it so that every reminder keeps its time. Two
    /// schedules on either side of midnight could give one night two windows and the next none. Those keep
    /// their weekdays, which now mean what they say, and so does a rotation between them.
    private func moveSavedWeekdaysToTheirNights(calendar: Calendar = .autoupdatingCurrent) {
        let schedule = weeklySchedule(oneNightOverride: nil)
        let primary = (start: startSeconds, bed: bedSeconds)
        let alternate = (start: alternateStartSeconds, bed: alternateBedSeconds)
        // Equal times make no window, so nights off move with the other schedule.
        func moves(_ times: (start: Int, bed: Int), with other: (start: Int, bed: Int)) -> Bool {
            let times = times.start == times.bed ? other : times
            return schedule.beginsNextDay(start: times.start, bed: times.bed)
        }
        func dayBefore(_ weekdays: Set<Int>) -> Set<Int> { Set(weekdays.map { $0 == 1 ? 7 : $0 - 1 }) }
        let primaryMoves = moves(primary, with: alternate)
        let alternateMoves = moves(alternate, with: primary)
        if primaryMoves, alternateMoves {
            // Everything moves, including the days and the cycle that are not in use now but may be again.
            activeWeekdays = dayBefore(activeWeekdays)
            alternateScheduleWeekdays = dayBefore(alternateScheduleWeekdays)
            if let anchor = calendar.date(byAdding: .day, value: -1, to: rotationAnchorDate) {
                rotationAnchorCalendarDate = LocalCalendarDate(date: anchor, calendar: calendar)
            }
            return
        }
        guard alternateScheduleEnabled else {
            if primaryMoves { activeWeekdays = dayBefore(activeWeekdays) }
            return
        }
        guard alternateSchedulePattern == .selectedWeekdays, primaryMoves || alternateMoves else { return }

        let alternateDays = alternateScheduleWeekdays
        var nights: Set<Int> = []
        var alternateNights: Set<Int> = []
        for night in 1...7 {
            let nextDay = night % 7 + 1
            let primaryDay = primaryMoves ? nextDay : night
            let alternateDay = alternateMoves ? nextDay : night
            let hasPrimary = activeWeekdays.contains(primaryDay) && !alternateDays.contains(primaryDay)
            let hasAlternate = activeWeekdays.contains(alternateDay) && alternateDays.contains(alternateDay)
            if hasPrimary, hasAlternate { return }
            if hasPrimary || hasAlternate { nights.insert(night) }
            if !hasPrimary, alternateDays.contains(alternateDay) { alternateNights.insert(night) }
        }
        activeWeekdays = nights
        alternateScheduleWeekdays = alternateNights
    }

    var weeklySchedule: WeeklyBedtimeSchedule {
        weeklySchedule(oneNightOverride: tonightOverrideDate.map { adjustment(on: $0) })
    }

    private func adjustment(
        on anchor: Date,
        calendar: Calendar = .autoupdatingCurrent
    ) -> OneNightScheduleOverride {
        var adjustment = OneNightScheduleOverride(
            anchorDate: anchor,
            startSeconds: tonightOverrideStartSeconds,
            bedSeconds: tonightOverrideBedSeconds,
            startsNextDay: tonightOverrideAfterMidnight && tonightOverrideStartSeconds <= tonightOverrideBedSeconds
        )
        // Releases before 2.0.9 saved an adjustment to the small hours under their own day, not the night before.
        let regular = weeklySchedule(oneNightOverride: nil)
        if adjustment.coversOwnMorning, let nightBefore = calendar.date(byAdding: .day, value: -1, to: anchor),
            [nightBefore, anchor].contains(where: { regular.regularWindowBeginsNextDay(on: $0, calendar: calendar) })
        {
            adjustment.anchorDate = nightBefore
            adjustment.startsNextDay = true
        }
        return adjustment
    }

    /// The progressive ceiling, never softer than the selected personality.
    var effectiveMaximumPersonality: ButlerPersonality {
        // `capped(at:)` returns the softer of the two, so this returns the firmer.
        maximumPersonality.capped(at: personality) == maximumPersonality ? personality : maximumPersonality
    }

    var canEscalateVoice: Bool {
        nudgeDelivery.includesSound && progressiveMode && personality != effectiveMaximumPersonality
    }

    func weeklySchedule(oneNightOverride: OneNightScheduleOverride?) -> WeeklyBedtimeSchedule {
        WeeklyBedtimeSchedule(
            startSeconds: startSeconds,
            bedSeconds: bedSeconds,
            activeWeekdays: activeWeekdays,
            alternateScheduleEnabled: alternateScheduleEnabled,
            alternateWeekdays: alternateScheduleWeekdays,
            alternateStartSeconds: alternateStartSeconds,
            alternateBedSeconds: alternateBedSeconds,
            alternatePattern: alternateSchedulePattern,
            rotationAnchorDate: rotationAnchorDate,
            rotationPrimaryDays: rotationPrimaryDays,
            rotationAlternateDays: rotationAlternateDays,
            oneNightOverride: oneNightOverride
        )
    }

    func updateSnoozeMinutes(_ value: Int) {
        guard [10, 20, 30, 60].contains(value), value != snoozeMinutes else { return }
        snoozeMinutes = value
        defaults.set(value, forKey: UserDefaultKeys.snoozeMinutes.rawValue)
        announceChange()
    }

    func updateMaximumPersonality(_ value: ButlerPersonality) {
        guard value != maximumPersonality else { return }
        maximumPersonality = value
        defaults.set(value.rawValue, forKey: UserDefaultKeys.maximumPersonality.rawValue)
        announceChange()
    }

    func updateStartSeconds(_ value: Int) {
        let normalized = Self.clampSeconds(value)
        guard normalized != startSeconds else { return }
        startSeconds = normalized
        defaults.set(Double(normalized), forKey: UserDefaultKeys.startTimeValue.rawValue)
        announceChange()
    }

    func updateBedSeconds(_ value: Int) {
        let normalized = Self.clampSeconds(value)
        guard normalized != bedSeconds else { return }
        bedSeconds = normalized
        defaults.set(Double(normalized), forKey: UserDefaultKeys.bedTimeValue.rawValue)
        announceChange()
    }

    func updateFrequencyMinutes(_ value: Double) {
        let normalized = Self.clampFrequency(value)
        guard normalized != frequencyMinutes else { return }
        frequencyMinutes = normalized
        defaults.set(normalized, forKey: UserDefaultKeys.frequency.rawValue)
        announceChange()
    }

    func updatePersonality(_ value: ButlerPersonality) {
        guard value != personality else { return }
        personality = value
        defaults.set(value.rawValue, forKey: UserDefaultKeys.selectedSound.rawValue)
        announceChange()
    }

    func updateProgressiveMode(_ value: Bool) {
        guard value != progressiveMode else { return }
        progressiveMode = value
        defaults.set(value, forKey: UserDefaultKeys.progressive.rawValue)
        announceChange()
    }

    func updateVoiceVolume(_ value: Double) {
        let normalized = Self.clampVolume(value)
        guard normalized != voiceVolume else { return }
        voiceVolume = normalized
        defaults.set(normalized, forKey: UserDefaultKeys.voiceVolume.rawValue)
        announceChange()
    }

    func updateNudgeDelivery(_ value: NudgeDelivery) {
        guard value != nudgeDelivery else { return }
        nudgeDelivery = value
        defaults.set(value.rawValue, forKey: UserDefaultKeys.nudgeDelivery.rawValue)
        announceChange()
    }

    func updateActiveWeekday(_ weekday: Int, isActive: Bool) {
        guard (1...7).contains(weekday) else { return }
        var updated = activeWeekdays
        if isActive {
            updated.insert(weekday)
        } else {
            updated.remove(weekday)
        }
        guard updated != activeWeekdays else { return }
        activeWeekdays = updated
        defaults.set(updated.sorted(), forKey: UserDefaultKeys.activeWeekdays.rawValue)
        announceChange()
    }

    func updateAlternateScheduleEnabled(_ value: Bool) {
        guard value != alternateScheduleEnabled else { return }
        alternateScheduleEnabled = value
        defaults.set(value, forKey: UserDefaultKeys.alternateScheduleEnabled.rawValue)
        announceChange()
    }

    func updateAlternateScheduleWeekday(_ weekday: Int, isSelected: Bool) {
        guard (1...7).contains(weekday) else { return }
        var updated = alternateScheduleWeekdays
        if isSelected {
            updated.insert(weekday)
        } else {
            updated.remove(weekday)
        }
        guard updated != alternateScheduleWeekdays else { return }
        alternateScheduleWeekdays = updated
        defaults.set(updated.sorted(), forKey: UserDefaultKeys.alternateScheduleWeekdays.rawValue)
        announceChange()
    }

    func updateAlternateStartSeconds(_ value: Int) {
        let normalized = Self.clampSeconds(value)
        guard normalized != alternateStartSeconds else { return }
        alternateStartSeconds = normalized
        defaults.set(Double(normalized), forKey: UserDefaultKeys.alternateStartTimeValue.rawValue)
        announceChange()
    }

    func updateAlternateBedSeconds(_ value: Int) {
        let normalized = Self.clampSeconds(value)
        guard normalized != alternateBedSeconds else { return }
        alternateBedSeconds = normalized
        defaults.set(Double(normalized), forKey: UserDefaultKeys.alternateBedTimeValue.rawValue)
        announceChange()
    }

    @discardableResult
    func updatePrimaryScheduleName(_ value: String) -> String {
        let normalized = Self.readScheduleName(value, fallback: "Regular")
        guard normalized != primaryScheduleName else { return normalized }
        primaryScheduleName = normalized
        defaults.set(normalized, forKey: UserDefaultKeys.primaryScheduleName.rawValue)
        announceChange()
        return normalized
    }

    @discardableResult
    func updateAlternateScheduleName(_ value: String) -> String {
        let normalized = Self.readScheduleName(value, fallback: "Other")
        guard normalized != alternateScheduleName else { return normalized }
        alternateScheduleName = normalized
        defaults.set(normalized, forKey: UserDefaultKeys.alternateScheduleName.rawValue)
        announceChange()
        return normalized
    }

    func updateAlternateSchedulePattern(_ value: AlternateSchedulePattern) {
        guard value != alternateSchedulePattern else { return }
        alternateSchedulePattern = value
        defaults.set(value.rawValue, forKey: UserDefaultKeys.alternateSchedulePattern.rawValue)
        announceChange()
    }

    func updateRotationAnchorDate(
        _ value: Date,
        calendar: Calendar = .autoupdatingCurrent
    ) {
        let normalized = LocalCalendarDate(date: value, calendar: calendar)
        guard normalized != rotationAnchorCalendarDate else { return }
        rotationAnchorCalendarDate = normalized
        defaults.set(normalized.storedValue, forKey: UserDefaultKeys.rotationAnchorDate.rawValue)
        announceChange()
    }

    func updateRotationPrimaryDays(_ value: Int) {
        let normalized = Self.clampCycleDays(value)
        guard normalized != rotationPrimaryDays else { return }
        rotationPrimaryDays = normalized
        defaults.set(normalized, forKey: UserDefaultKeys.rotationPrimaryDays.rawValue)
        announceChange()
    }

    func updateRotationAlternateDays(_ value: Int) {
        let normalized = Self.clampCycleDays(value)
        guard normalized != rotationAlternateDays else { return }
        rotationAlternateDays = normalized
        defaults.set(normalized, forKey: UserDefaultKeys.rotationAlternateDays.rawValue)
        announceChange()
    }

    /// Starts a one-night adjustment for the night in progress at `date`, or for the coming night.
    ///
    /// It starts from the times that night would otherwise use, or from the regular times on a night
    /// off. A window that begins after midnight belongs to the evening before, whichever side of
    /// midnight `date` is on.
    func enableTonightOverride(
        on date: Date = Date(),
        calendar: Calendar = .autoupdatingCurrent
    ) {
        let usual = usualTonight(at: date, calendar: calendar)
        tonightOverrideStartSeconds = usual.start
        tonightOverrideBedSeconds = usual.bed
        tonightOverrideCalendarDate = LocalCalendarDate(date: date, calendar: calendar)
        placeTonightOverride(at: date, calendar: calendar)
        defaults.set(
            Double(tonightOverrideStartSeconds),
            forKey: UserDefaultKeys.tonightOverrideStartTimeValue.rawValue
        )
        defaults.set(
            Double(tonightOverrideBedSeconds),
            forKey: UserDefaultKeys.tonightOverrideBedTimeValue.rawValue
        )
        announceChange()
    }

    /// The times that an adjustment made at `date` starts from, and their window while it is under way or
    /// still to come tonight.
    private func usualTonight(
        at date: Date,
        calendar: Calendar
    ) -> (start: Int, bed: Int, window: BedtimeWindow?) {
        let schedule = weeklySchedule(oneNightOverride: nil)
        let today = calendar.startOfDay(for: date)
        let window = ScheduleCalculator(calendar: calendar).window(containingOrAfter: date, schedule: schedule)
            .flatMap { $0.evening(calendar: calendar) <= today ? $0 : nil }
        let regular = (start: startSeconds, bed: bedSeconds)
        let other = (start: alternateStartSeconds, bed: alternateBedSeconds)
        // Equal times are a night off too.
        let times =
            [schedule.times(for: window?.anchorDay ?? today, calendar: calendar), regular, other]
            .compactMap { $0 }.first { $0.start != $0.bed } ?? regular
        return (times.start, times.bed, window)
    }

    func clearTonightOverride() {
        guard tonightOverrideCalendarDate != nil else { return }
        clearTonightOverrideSilently()
        announceChange()
    }

    /// Clears without announcing, so the scheduler can call it mid-recalculation.
    private func clearTonightOverrideSilently() {
        tonightOverrideCalendarDate = nil
        tonightOverrideAfterMidnight = false
        defaults.removeObject(forKey: UserDefaultKeys.tonightOverrideAfterMidnight.rawValue)
        defaults.removeObject(forKey: UserDefaultKeys.tonightOverrideDate.rawValue)
    }

    func updateTonightOverrideStartSeconds(
        _ value: Int,
        at date: Date = Date(),
        calendar: Calendar = .autoupdatingCurrent
    ) {
        let normalized = Self.clampSeconds(value)
        guard normalized != tonightOverrideStartSeconds else { return }
        tonightOverrideStartSeconds = normalized
        placeTonightOverride(at: date, calendar: calendar)
        defaults.set(Double(normalized), forKey: UserDefaultKeys.tonightOverrideStartTimeValue.rawValue)
        announceChange()
    }

    func updateTonightOverrideBedSeconds(
        _ value: Int,
        at date: Date = Date(),
        calendar: Calendar = .autoupdatingCurrent
    ) {
        let normalized = Self.clampSeconds(value)
        guard normalized != tonightOverrideBedSeconds else { return }
        tonightOverrideBedSeconds = normalized
        placeTonightOverride(at: date, calendar: calendar)
        defaults.set(Double(normalized), forKey: UserDefaultKeys.tonightOverrideBedTimeValue.rawValue)
        announceChange()
    }

    /// Puts the adjustment on the night that its times mean at `date`.
    ///
    /// The time fields send every digit and click, so this reads only the times and the clock, never
    /// the night that a half-typed time chose a moment ago. The usual times mean the usual night. Other
    /// times that cover `date` are in force now, and the rest mean the next time they come round.
    private func placeTonightOverride(at date: Date, calendar: Calendar) {
        let today = calendar.startOfDay(for: date)
        guard var night = tonightOverrideCalendarDate,
            let yesterday = calendar.date(byAdding: .day, value: -1, to: today)
        else {
            return
        }
        var usual: (evening: Date, startsNextDay: Bool)?
        if [yesterday, today].contains(where: { night == LocalCalendarDate(date: $0, calendar: calendar) }) {
            usual = nightWithTheseUsualTimes(yesterday: yesterday, today: today, at: date, calendar: calendar)
            let isLastNight =
                usual.map { $0.evening < today }
                ?? adjustmentBelongsToLastNight(yesterday: yesterday, today: today, at: date, calendar: calendar)
            night = LocalCalendarDate(date: isLastNight ? yesterday : today, calendar: calendar)
        }
        guard let anchor = night.date(calendar: calendar) else { return }
        tonightOverrideCalendarDate = night
        tonightOverrideAfterMidnight =
            usual?.startsNextDay ?? adjustmentFallsAfterMidnight(anchor: anchor, at: date, calendar: calendar)
        defaults.set(night.storedValue, forKey: UserDefaultKeys.tonightOverrideDate.rawValue)
        defaults.set(
            tonightOverrideAfterMidnight,
            forKey: UserDefaultKeys.tonightOverrideAfterMidnight.rawValue
        )
    }

    /// Whether the adjusted times belong to the night that began yesterday: they cover `date`, or lie
    /// in the small hours or the morning still ahead.
    private func adjustmentBelongsToLastNight(
        yesterday: Date,
        today: Date,
        at date: Date,
        calendar: Calendar
    ) -> Bool {
        let startSeconds = tonightOverrideStartSeconds
        let bedSeconds = tonightOverrideBedSeconds
        let noon = WeeklyBedtimeSchedule.noonSeconds
        let regular = weeklySchedule(oneNightOverride: nil)
        let calculator = ScheduleCalculator(calendar: calendar)
        // Last evening's own window, still running after midnight, stays replaced until it would have ended.
        let lastNight = calculator.window(on: yesterday, schedule: regular)
        if let lastNight, lastNight.start < today, lastNight.contains(date) { return true }
        guard let bedtime = WallClockDateResolver.date(seconds: bedSeconds, on: today, calendar: calendar) else {
            return false
        }
        if bedtime <= date {
            // An earlier bedtime for the usual small-hours window that is still running ends the night.
            let morning =
                regular.regularWindowIsMorningSleep(on: today, calendar: calendar)
                ? calculator.window(on: today, schedule: regular) : nil
            return startSeconds <= bedSeconds && startSeconds < noon
                && [lastNight, morning].contains { $0?.contains(date) == true && $0?.contains(bedtime) == true }
        }
        if startSeconds > bedSeconds { return bedSeconds <= noon }
        if startSeconds >= noon {
            // From noon on they are today's, when today has an evening window of its own to replace.
            return !hasEveningWindow(on: today, calendar: calendar)
                && adjustmentFallsAfterMidnight(anchor: yesterday, at: date, calendar: calendar)
        }
        // An early-morning adjustment (e.g. 00:30-01:30 set at 00:15) belongs to the night that
        // just passed rather than shadowing that evening's distinct regular window (e.g. 21:30-23:00).
        guard hasEveningWindow(on: today, calendar: calendar) else {
            return bedSeconds <= noon + WeeklyBedtimeSchedule.separateSleepSeconds
        }
        return isDistinctEarlyMorningWindow(
            on: today, startSeconds: startSeconds, bedSeconds: bedSeconds, calendar: calendar)
    }

    /// The night that the times mean when an adjustment made at `date` would start from exactly these, and
    /// whether they begin after its midnight. So switching one on changes nothing by itself, except that a
    /// night off gets a window.
    ///
    /// After midnight on a night off they mean the rest of that night, just as they did before midnight.
    private func nightWithTheseUsualTimes(
        yesterday: Date,
        today: Date,
        at date: Date,
        calendar: Calendar
    ) -> (evening: Date, startsNextDay: Bool)? {
        let usual = usualTonight(at: date, calendar: calendar)
        guard (usual.start, usual.bed) == (tonightOverrideStartSeconds, tonightOverrideBedSeconds) else {
            return nil
        }
        let regular = weeklySchedule(oneNightOverride: nil)
        let evening = usual.window?.evening(calendar: calendar) ?? today
        if calendar.isDate(evening, inSameDayAs: today) {
            let calculator = ScheduleCalculator(calendar: calendar)
            let hadAWindowLastNight = [yesterday, today].contains { day in
                calculator.window(on: day, schedule: regular)
                    .map { calendar.isDate($0.evening(calendar: calendar), inSameDayAs: yesterday) } ?? false
            }
            // Usual times in the morning mean the next time they come round, once this morning's are over.
            let isAnotherMorning =
                usual.window == nil && regular.beginsInOwnMorning(start: usual.start, bed: usual.bed)
            guard hadAWindowLastNight, !isAnotherMorning else { return nil }
        }
        let startsNextDay =
            usual.window.map { !calendar.isDate($0.start, inSameDayAs: evening) }
            ?? regular.beginsNextDay(start: usual.start, bed: usual.bed)
        return (evening, startsNextDay)
    }

    /// When the regular night that `adjustment` replaces is over. A sleep on the following morning is
    /// part of the same night.
    private func replacedNightEnd(_ adjustment: OneNightScheduleOverride, calendar: Calendar) -> Date? {
        let regular = weeklySchedule(oneNightOverride: nil)
        let adjusted = weeklySchedule(oneNightOverride: adjustment)
        let calculator = ScheduleCalculator(calendar: calendar)
        return [adjustment.anchorDate, adjusted.dayReplacedByAdjustment(calendar: calendar)]
            .compactMap { $0.flatMap { calculator.window(on: $0, schedule: regular)?.end } }
            .max()
    }

    private func hasEveningWindow(on day: Date, calendar: Calendar) -> Bool {
        let regular = weeklySchedule(oneNightOverride: nil)
        guard let times = regular.times(for: day, calendar: calendar) else { return false }
        return times.start != times.bed && !regular.regularWindowBeginsNextDay(on: day, calendar: calendar)
            && !regular.regularWindowIsMorningSleep(on: day, calendar: calendar)
    }

    private func isDistinctEarlyMorningWindow(
        on anchor: Date,
        startSeconds: Int,
        bedSeconds: Int,
        calendar: Calendar
    ) -> Bool {
        guard startSeconds <= bedSeconds, bedSeconds <= WeeklyBedtimeSchedule.noonSeconds,
            let regular = weeklySchedule(oneNightOverride: nil).times(for: anchor, calendar: calendar),
            regular.start != regular.bed,
            regular.start >= WeeklyBedtimeSchedule.noonSeconds,
            let overrideEnd = WallClockDateResolver.date(seconds: bedSeconds, on: anchor, calendar: calendar),
            let regularStart = WallClockDateResolver.date(seconds: regular.start, on: anchor, calendar: calendar)
        else {
            return false
        }
        return regularStart.timeIntervalSince(overrideEnd)
            >= TimeInterval(WeeklyBedtimeSchedule.separateSleepSeconds)
    }

    /// Whether the edited times fall on the day after `anchor`.
    ///
    /// Times still ahead on `anchor` itself stay there. Once they are over, small hours can only
    /// mean the night that follows. Later times go wherever they are nearer to a window that night
    /// already has, so a daytime sleep can move past noon without changing days.
    private func adjustmentFallsAfterMidnight(anchor: Date, at date: Date, calendar: Calendar) -> Bool {
        let startSeconds = tonightOverrideStartSeconds
        let bedSeconds = tonightOverrideBedSeconds
        guard startSeconds <= bedSeconds,
            let nextDay = calendar.date(byAdding: .day, value: 1, to: anchor),
            let sameDayEnd = WallClockDateResolver.date(seconds: bedSeconds, on: anchor, calendar: calendar),
            sameDayEnd <= date
        else {
            return false
        }
        if startSeconds < WeeklyBedtimeSchedule.noonSeconds { return true }

        let regular = weeklySchedule(oneNightOverride: nil)
        let endsInSmallHours = regular.regularWindowBeginsNextDay(on: anchor, calendar: calendar)
        var usualStarts: [Int] = []
        if endsInSmallHours || hasEveningWindow(on: anchor, calendar: calendar),
            let own = regular.times(for: anchor, calendar: calendar)
        {
            usualStarts.append(own.start + (endsInSmallHours ? Self.secondsPerDay : 0))
        }
        if regular.regularWindowIsMorningSleep(on: nextDay, calendar: calendar),
            let morning = regular.times(for: nextDay, calendar: calendar)
        {
            usualStarts.append(morning.start + Self.secondsPerDay)
        }
        func distance(_ start: Int) -> Int { usualStarts.map { abs($0 - start) }.min() ?? 0 }
        let sameDay = distance(startSeconds)
        let later = distance(startSeconds + Self.secondsPerDay)
        // Halfway between two nights that end in the small hours, today's times belong to the first.
        return later < sameDay
            || later == sameDay && endsInSmallHours && calendar.isDate(date, inSameDayAs: nextDay)
    }

    /// Keeps the adjustment until both its bedtime and its calendar day have passed, so an
    /// adjustment made after tonight's bedtime is not removed before it can be edited.
    /// Discards stale future-dated anchors beyond today's local day (for example after a
    /// backward clock correction or westward Date-Line flight).
    func clearExpiredTonightOverride(at date: Date = Date(), calendar: Calendar = .autoupdatingCurrent) {
        guard let overrideDate = tonightOverrideCalendarDate else { return }
        if overrideDate > LocalCalendarDate(date: date, calendar: calendar) {
            clearTonightOverrideSilently()
            return
        }
        guard let expiry = tonightOverrideExpiry(calendar: calendar) else {
            clearTonightOverrideSilently()
            return
        }
        if date >= expiry {
            clearTonightOverrideSilently()
        }
    }

    func tonightOverrideExpiryDate(calendar: Calendar = .autoupdatingCurrent) -> Date? {
        tonightOverrideExpiry(calendar: calendar)
    }

    /// The latest of the adjustment's bedtime, the regular bedtime it replaces, and the end of its
    /// calendar day. An adjustment made after midnight belongs to the previous night, and moving its
    /// bedtime before now must not bring back the regular window it replaced.
    private func tonightOverrideExpiry(calendar: Calendar) -> Date? {
        guard let savedDay = tonightOverrideCalendarDate?.date(calendar: calendar) else { return nil }
        let adjustment = adjustment(on: savedDay, calendar: calendar)
        let anchor = adjustment.anchorDate
        guard let nextDay = calendar.date(byAdding: .day, value: 1, to: anchor) else { return nil }
        if !adjustment.startsNextDay,
            isDistinctEarlyMorningWindow(
                on: anchor,
                startSeconds: tonightOverrideStartSeconds,
                bedSeconds: tonightOverrideBedSeconds,
                calendar: calendar
            ),
            let overrideEnd = tonightOverrideEnd(calendar: calendar)
        {
            return overrideEnd
        }
        let replacedEnd = replacedNightEnd(adjustment, calendar: calendar)
        // This morning's adjustment is over with this morning's window, so the coming night is free
        // to be adjusted in its turn.
        if adjustment.coversOwnMorning, let overrideEnd = tonightOverrideEnd(calendar: calendar) {
            let regular = weeklySchedule(oneNightOverride: nil)
            if regular.selection(for: anchor, calendar: calendar) == nil
                || regular.regularWindowIsMorningSleep(on: anchor, calendar: calendar)
            {
                return max(overrideEnd, replacedEnd ?? overrideEnd)
            }
        }
        var expiry = max(tonightOverrideEnd(calendar: calendar) ?? anchor, calendar.startOfDay(for: nextDay))
        // Keep an in-progress post-midnight equal-time edit alive until that wall-clock mark passes.
        if tonightOverrideStartSeconds == tonightOverrideBedSeconds,
            adjustment.startsNextDay,
            let equalMark = WallClockDateResolver.date(
                seconds: tonightOverrideBedSeconds,
                on: nextDay,
                calendar: calendar
            )
        {
            expiry = max(expiry, equalMark)
        }
        return max(expiry, replacedEnd ?? expiry)
    }

    func tonightOverrideIsActive(
        at date: Date = Date(),
        calendar: Calendar = .autoupdatingCurrent
    ) -> Bool {
        guard let overrideDate = tonightOverrideCalendarDate,
            overrideDate <= LocalCalendarDate(date: date, calendar: calendar),
            let tonightOverrideDate = overrideDate.date(calendar: calendar),
            let end = tonightOverrideEnd(calendar: calendar)
        else {
            return false
        }
        return date >= tonightOverrideDate && date < end
    }

    /// Whether the adjustment belongs to today or to a night still in progress.
    func tonightOverridePending(
        at date: Date = Date(),
        calendar: Calendar = .autoupdatingCurrent
    ) -> Bool {
        guard let overrideDate = tonightOverrideCalendarDate,
            overrideDate <= LocalCalendarDate(date: date, calendar: calendar),
            let expiry = tonightOverrideExpiry(calendar: calendar)
        else {
            return false
        }
        return date < expiry
    }

    /// The adjustment's bedtime, or nil when equal times make it an invalid window.
    private func tonightOverrideEnd(calendar: Calendar) -> Date? {
        guard let savedDay = tonightOverrideCalendarDate?.date(calendar: calendar) else { return nil }
        let adjustment = adjustment(on: savedDay, calendar: calendar)
        return ScheduleCalculator(calendar: calendar).window(
            on: adjustment.anchorDate, schedule: weeklySchedule(oneNightOverride: adjustment))?.end
    }

    func updateNotificationAlertsEnabled(_ value: Bool) {
        guard value != notificationAlertsEnabled else { return }
        notificationAlertsEnabled = value
        defaults.set(value, forKey: UserDefaultKeys.notificationAlertsEnabled.rawValue)
        announceChange()
    }

    func recordNudge(at date: Date) {
        lastNudgeAt = date
        defaults.set(date, forKey: UserDefaultKeys.lastNudgeAt.rawValue)
    }

    /// The first real nudge takes over a previewed badge rather than counting on top of it.
    func recordVisualNudge(at date: Date = Date()) {
        let waiting = visualNudgeIsPreview ? 0 : pendingVisualNudgeCount
        pendingVisualNudgeCount = Self.clampVisualNudgeCount(waiting + 1)
        storeVisualNudge(at: date, isPreview: false)
    }

    /// A preview shows the badge without adding to the count of real nudges.
    func recordVisualNudgePreview(at date: Date = Date()) {
        let isPreview = pendingVisualNudgeCount == 0 || visualNudgeIsPreview
        pendingVisualNudgeCount = max(pendingVisualNudgeCount, 1)
        storeVisualNudge(at: date, isPreview: isPreview)
    }

    private func storeVisualNudge(at date: Date, isPreview: Bool) {
        previewedVisualNudgeAt = isPreview ? date : nil
        defaults.set(previewedVisualNudgeAt, forKey: UserDefaultKeys.previewedVisualNudgeAt.rawValue)
        lastVisualNudgeAt = date
        defaults.set(
            pendingVisualNudgeCount,
            forKey: UserDefaultKeys.pendingVisualNudgeCount.rawValue
        )
        defaults.set(date, forKey: UserDefaultKeys.lastVisualNudgeAt.rawValue)
    }

    func clearVisualNudges() {
        guard pendingVisualNudgeCount > 0 || lastVisualNudgeAt != nil else { return }
        pendingVisualNudgeCount = 0
        previewedVisualNudgeAt = nil
        lastVisualNudgeAt = nil
        defaults.removeObject(forKey: UserDefaultKeys.previewedVisualNudgeAt.rawValue)
        defaults.set(0, forKey: UserDefaultKeys.pendingVisualNudgeCount.rawValue)
        defaults.removeObject(forKey: UserDefaultKeys.lastVisualNudgeAt.rawValue)
    }

    func completeOnboarding() {
        guard !hasCompletedOnboarding else { return }
        hasCompletedOnboarding = true
        hasActivatedSchedule = true
        defaults.set(true, forKey: UserDefaultKeys.hasActivatedSchedule.rawValue)
        defaults.set(
            Self.currentOnboardingVersion,
            forKey: UserDefaultKeys.onboardingVersion.rawValue
        )
        announceChange()
    }

    func replayOnboarding() {
        // Posted on every request so Preferences can scroll back to a Welcome card that is already shown.
        NotificationCenter.default.post(name: .beddyWelcomeGuideRequested, object: self)
        guard hasCompletedOnboarding else { return }
        // Session only: persisting the replay would reopen Preferences at every launch until Start is pressed.
        hasCompletedOnboarding = false
        announceChange()
    }

    func restoreRecommendedDefaults(calendar: Calendar = .autoupdatingCurrent) {
        startSeconds = Self.defaultStartSeconds
        bedSeconds = Self.defaultBedSeconds
        snoozeMinutes = 30
        maximumPersonality = .zombie
        frequencyMinutes = Self.defaultFrequencyMinutes
        personality = .shy
        progressiveMode = false
        mutedUntil = nil
        mutedWholeWindow = false
        clearFinishedWindow()
        voiceVolume = Self.defaultVoiceVolume
        nudgeDelivery = .sound
        activeWeekdays = Set(1...7)
        alternateScheduleEnabled = false
        alternateScheduleWeekdays = [6, 7]
        alternateStartSeconds = Self.defaultStartSeconds
        alternateBedSeconds = Self.defaultBedSeconds
        primaryScheduleName = "Regular"
        alternateScheduleName = "Other"
        alternateSchedulePattern = .selectedWeekdays
        rotationAnchorCalendarDate = LocalCalendarDate(date: Date(), calendar: calendar)
        rotationPrimaryDays = 4
        rotationAlternateDays = 4
        clearTonightOverrideSilently()
        tonightOverrideStartSeconds = Self.defaultStartSeconds
        tonightOverrideBedSeconds = Self.defaultBedSeconds
        notificationAlertsEnabled = false
        pendingVisualNudgeCount = 0
        previewedVisualNudgeAt = nil
        lastVisualNudgeAt = nil
        lastNudgeAt = nil

        defaults.removeObject(forKey: UserDefaultKeys.lastNudgeAt.rawValue)
        persistAll()
        announceChange(restoringDefaults: true)
    }

    func finishWindow(until date: Date) {
        // Undo brings back the nudges that were waiting, not a badge that was only previewed.
        finishedBadgeCount = visualNudgeIsPreview ? 0 : pendingVisualNudgeCount
        finishedBadgeDate = visualNudgeIsPreview ? nil : lastVisualNudgeAt
        finishedWindowEnd = date
        pendingVisualNudgeCount = 0
        previewedVisualNudgeAt = nil
        lastVisualNudgeAt = nil
        mutedUntil = date
        mutedWholeWindow = false
        defaults.set(date, forKey: UserDefaultKeys.mutedUntil.rawValue)
        defaults.set(true, forKey: UserDefaultKeys.isMuted.rawValue)
        persistAll()
        announceChange()
    }

    @discardableResult
    func undoFinishedWindow(at date: Date = Date()) -> Bool {
        guard let end = finishedWindowEnd, end == mutedUntil, date < end else { return false }
        pendingVisualNudgeCount = Self.clampVisualNudgeCount(pendingVisualNudgeCount + finishedBadgeCount)
        lastVisualNudgeAt = [lastVisualNudgeAt, finishedBadgeDate].compactMap { $0 }.max()
        persistAll()
        resumeNudges()
        return true
    }

    private func clearFinishedWindow() {
        finishedWindowEnd = nil
        finishedBadgeCount = 0
        finishedBadgeDate = nil
        for key in [UserDefaultKeys.finishedWindowEnd, .finishedBadgeCount, .finishedBadgeDate] {
            defaults.removeObject(forKey: key.rawValue)
        }
    }

    /// Mutes until `date`. `wholeWindow` marks a pause that lasts until bedtime, which then
    /// follows the bedtime if the window is later widened.
    func mute(until date: Date, wholeWindow: Bool = false) {
        clearFinishedWindow()
        mutedUntil = date
        mutedWholeWindow = wholeWindow
        defaults.set(date, forKey: UserDefaultKeys.mutedUntil.rawValue)
        defaults.set(true, forKey: UserDefaultKeys.isMuted.rawValue)
        defaults.set(wholeWindow, forKey: UserDefaultKeys.mutedWholeWindow.rawValue)
        announceChange()
    }

    /// The mute in force, if any.
    var currentMute: BedtimeMute? {
        guard let mutedUntil else { return nil }
        if finishedWindowEnd == mutedUntil { return BedtimeMute(until: mutedUntil, kind: .finish) }
        return BedtimeMute(until: mutedUntil, kind: mutedWholeWindow ? .pause : .snooze)
    }

    /// Moves the mute to where new times put it. `nil` lifts it for the moment, while the badges that
    /// finishing set aside wait. Silent, for use mid-recalculation.
    func moveMute(to mute: BedtimeMute?) {
        mutedUntil = mute?.until
        mutedWholeWindow = mute?.kind == .pause
        finishedWindowEnd = mute?.kind == .finish ? mute?.until : nil
        persistAll()
    }

    func resumeNudges() {
        guard mutedUntil != nil || defaults.bool(forKey: UserDefaultKeys.isMuted.rawValue) else { return }
        clearMuteSilently()
        announceChange()
    }

    /// Longest plausible gap to a future window end (a 28+28 day rotation on one weekday is <= 385 days).
    private static let maximumPlausibleMuteLeadTime: TimeInterval = 400 * TimeInterval(secondsPerDay)

    func isMuted(at date: Date = Date()) -> Bool {
        guard let mutedUntil, mutedUntil.timeIntervalSinceReferenceDate.isFinite else { return false }
        return date < mutedUntil
    }

    func clearExpiredMute(at date: Date = Date()) {
        guard let mutedUntil else { return }
        if !mutedUntil.timeIntervalSinceReferenceDate.isFinite
            || mutedUntil <= date
            || mutedUntil.timeIntervalSince(date) > Self.maximumPlausibleMuteLeadTime
        {
            clearMuteSilently()
        }
    }

    func clearMuteSilently() {
        mutedUntil = nil
        mutedWholeWindow = false
        clearFinishedWindow()
        defaults.removeObject(forKey: UserDefaultKeys.mutedUntil.rawValue)
        defaults.set(false, forKey: UserDefaultKeys.isMuted.rawValue)
        defaults.set(false, forKey: UserDefaultKeys.mutedWholeWindow.rawValue)
    }

    private func persistAll() {
        defaults.set(finishedWindowEnd, forKey: UserDefaultKeys.finishedWindowEnd.rawValue)
        defaults.set(finishedBadgeCount, forKey: UserDefaultKeys.finishedBadgeCount.rawValue)
        defaults.set(finishedBadgeDate, forKey: UserDefaultKeys.finishedBadgeDate.rawValue)
        defaults.set(snoozeMinutes, forKey: UserDefaultKeys.snoozeMinutes.rawValue)
        defaults.set(maximumPersonality.rawValue, forKey: UserDefaultKeys.maximumPersonality.rawValue)
        defaults.set(Double(startSeconds), forKey: UserDefaultKeys.startTimeValue.rawValue)
        defaults.set(Double(bedSeconds), forKey: UserDefaultKeys.bedTimeValue.rawValue)
        defaults.set(frequencyMinutes, forKey: UserDefaultKeys.frequency.rawValue)
        defaults.set(personality.rawValue, forKey: UserDefaultKeys.selectedSound.rawValue)
        defaults.set(progressiveMode, forKey: UserDefaultKeys.progressive.rawValue)
        defaults.set(voiceVolume, forKey: UserDefaultKeys.voiceVolume.rawValue)
        defaults.set(nudgeDelivery.rawValue, forKey: UserDefaultKeys.nudgeDelivery.rawValue)
        defaults.set(activeWeekdays.sorted(), forKey: UserDefaultKeys.activeWeekdays.rawValue)
        defaults.set(alternateScheduleEnabled, forKey: UserDefaultKeys.alternateScheduleEnabled.rawValue)
        defaults.set(
            alternateScheduleWeekdays.sorted(),
            forKey: UserDefaultKeys.alternateScheduleWeekdays.rawValue
        )
        defaults.set(Double(alternateStartSeconds), forKey: UserDefaultKeys.alternateStartTimeValue.rawValue)
        defaults.set(Double(alternateBedSeconds), forKey: UserDefaultKeys.alternateBedTimeValue.rawValue)
        defaults.set(primaryScheduleName, forKey: UserDefaultKeys.primaryScheduleName.rawValue)
        defaults.set(alternateScheduleName, forKey: UserDefaultKeys.alternateScheduleName.rawValue)
        defaults.set(
            alternateSchedulePattern.rawValue,
            forKey: UserDefaultKeys.alternateSchedulePattern.rawValue
        )
        defaults.set(
            rotationAnchorCalendarDate.storedValue,
            forKey: UserDefaultKeys.rotationAnchorDate.rawValue
        )
        defaults.set(rotationPrimaryDays, forKey: UserDefaultKeys.rotationPrimaryDays.rawValue)
        defaults.set(rotationAlternateDays, forKey: UserDefaultKeys.rotationAlternateDays.rawValue)
        defaults.set(
            Double(tonightOverrideStartSeconds),
            forKey: UserDefaultKeys.tonightOverrideStartTimeValue.rawValue
        )
        defaults.set(
            Double(tonightOverrideBedSeconds),
            forKey: UserDefaultKeys.tonightOverrideBedTimeValue.rawValue
        )
        if let tonightOverrideCalendarDate {
            defaults.set(
                tonightOverrideCalendarDate.storedValue,
                forKey: UserDefaultKeys.tonightOverrideDate.rawValue
            )
            defaults.set(
                tonightOverrideAfterMidnight,
                forKey: UserDefaultKeys.tonightOverrideAfterMidnight.rawValue
            )
        } else {
            defaults.removeObject(forKey: UserDefaultKeys.tonightOverrideDate.rawValue)
            defaults.removeObject(forKey: UserDefaultKeys.tonightOverrideAfterMidnight.rawValue)
        }
        defaults.removeObject(forKey: UserDefaultKeys.separateWeekendSchedule.rawValue)
        defaults.removeObject(forKey: UserDefaultKeys.weekendStartTimeValue.rawValue)
        defaults.removeObject(forKey: UserDefaultKeys.weekendBedTimeValue.rawValue)
        defaults.set(
            notificationAlertsEnabled,
            forKey: UserDefaultKeys.notificationAlertsEnabled.rawValue
        )
        defaults.set(
            pendingVisualNudgeCount,
            forKey: UserDefaultKeys.pendingVisualNudgeCount.rawValue
        )
        defaults.set(previewedVisualNudgeAt, forKey: UserDefaultKeys.previewedVisualNudgeAt.rawValue)
        if let lastVisualNudgeAt {
            defaults.set(lastVisualNudgeAt, forKey: UserDefaultKeys.lastVisualNudgeAt.rawValue)
        } else {
            defaults.removeObject(forKey: UserDefaultKeys.lastVisualNudgeAt.rawValue)
        }

        if hasCompletedOnboarding {
            defaults.set(
                Self.currentOnboardingVersion,
                forKey: UserDefaultKeys.onboardingVersion.rawValue
            )
        }

        if let mutedUntil {
            defaults.set(mutedUntil, forKey: UserDefaultKeys.mutedUntil.rawValue)
            defaults.set(true, forKey: UserDefaultKeys.isMuted.rawValue)
        } else {
            defaults.removeObject(forKey: UserDefaultKeys.mutedUntil.rawValue)
            defaults.set(false, forKey: UserDefaultKeys.isMuted.rawValue)
        }
        defaults.set(mutedWholeWindow, forKey: UserDefaultKeys.mutedWholeWindow.rawValue)
        // Last, because until then it holds the weekdays that an update is moving.
        defaults.set(true, forKey: UserDefaultKeys.weekdaysNameNights.rawValue)
    }

    private func announceChange(restoringDefaults: Bool = false) {
        let userInfo: [AnyHashable: Any]? =
            restoringDefaults ? [Self.restoringDefaultsUserInfoKey: true] : nil
        NotificationCenter.default.post(
            name: .beddySettingsDidChange,
            object: self,
            userInfo: userInfo
        )
    }

    private static func finiteDate(_ object: Any?) -> Date? {
        guard let date = object as? Date, date.timeIntervalSinceReferenceDate.isFinite else { return nil }
        return date
    }

    private static func finiteNumber(_ object: Any?) -> NSNumber? {
        guard let number = object as? NSNumber else { return nil }
        // Foundation bridges Swift Booleans as CFBoolean/NSNumber; reject them for numeric keys.
        guard CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        guard number.doubleValue.isFinite else { return nil }
        return number
    }

    private static func readInt(key: UserDefaultKeys, from defaults: UserDefaults) -> Int? {
        guard let number = finiteNumber(defaults.object(forKey: key.rawValue)) else { return nil }
        let value = number.doubleValue
        if value >= Double(Int.max) { return Int.max }
        if value <= Double(Int.min) { return Int.min }
        return Int(value)
    }

    private static func readSeconds(from object: Any?) -> Int? {
        guard let number = finiteNumber(object) else { return nil }
        let value = number.doubleValue
        if value >= Double(secondsPerDay - 1) { return secondsPerDay - 1 }
        if value <= 0 { return 0 }
        return clampSeconds(Int(value))
    }

    private static func readSeconds(
        key: UserDefaultKeys,
        from defaults: UserDefaults,
        fallback: Int
    ) -> Int {
        readSeconds(from: defaults.object(forKey: key.rawValue)) ?? clampSeconds(fallback)
    }

    private static func readMigratedSeconds(
        key: UserDefaultKeys,
        legacyKey: UserDefaultKeys,
        from defaults: UserDefaults,
        fallback: Int
    ) -> Int {
        readSeconds(from: defaults.object(forKey: key.rawValue))
            ?? readSeconds(from: defaults.object(forKey: legacyKey.rawValue))
            ?? clampSeconds(fallback)
    }

    private static func readMigratedBool(
        key: UserDefaultKeys,
        legacyKey: UserDefaultKeys,
        from defaults: UserDefaults,
        fallback: Bool
    ) -> Bool {
        if let stored = storedBool(defaults.object(forKey: key.rawValue)) {
            return stored
        }
        return storedBool(defaults.object(forKey: legacyKey.rawValue)) ?? fallback
    }

    private static func storedBool(_ object: Any?) -> Bool? {
        if let value = object as? Bool {
            return value
        }
        if let value = object as? NSNumber, value.doubleValue.isFinite {
            return value.boolValue
        }
        if let value = object as? String {
            switch value.lowercased() {
            case "1", "true", "yes": return true
            case "0", "false", "no": return false
            default: return nil
            }
        }
        return nil
    }

    private static func clampSeconds(_ value: Int) -> Int {
        min(max(value, 0), secondsPerDay - 1)
    }

    private static func clampFrequency(_ value: Double) -> Double {
        guard value.isFinite else { return defaultFrequencyMinutes }
        return min(max(value, 1), 30)
    }

    private static func clampVolume(_ value: Double) -> Double {
        guard value.isFinite else { return defaultVoiceVolume }
        return min(max(value, 0), 1)
    }

    private static func clampVisualNudgeCount(_ value: Int) -> Int {
        min(max(value, 0), 99)
    }

    private static func clampCycleDays(_ value: Int) -> Int {
        min(max(value, 1), 28)
    }

    private static func isBidiControlScalar(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x061C, 0x200E...0x200F, 0x202A...0x202E, 0x2066...0x2069:
            return true
        default:
            return false
        }
    }

    private static func readScheduleName(_ value: String?, fallback: String) -> String {
        guard let value else { return fallback }
        var sanitized = ""
        sanitized.reserveCapacity(min(value.count, 30))
        var pendingSpace = false
        // Replace control characters and line/paragraph separators with single spaces, and strip
        // Unicode BiDi control overrides/isolates while preserving ZWJ (\u{200D}) and RTL scripts.
        for scalar in value.unicodeScalars {
            if isBidiControlScalar(scalar) {
                continue
            }
            let category = scalar.properties.generalCategory
            if category == .control || category == .lineSeparator || category == .paragraphSeparator {
                pendingSpace = true
            } else if pendingSpace && scalar == " " {
                continue
            } else {
                if pendingSpace, !sanitized.isEmpty, !sanitized.hasSuffix(" ") {
                    sanitized.append(" ")
                }
                pendingSpace = false
                sanitized.unicodeScalars.append(scalar)
            }
        }
        let trimmed = sanitized.trimmingCharacters(in: .whitespacesAndNewlines)
        return String((trimmed.isEmpty ? fallback : trimmed).prefix(30))
    }

    private static func readCalendarDate(
        key: UserDefaultKeys,
        from defaults: UserDefaults,
        fallback: Date,
        calendar: Calendar = .autoupdatingCurrent
    ) -> LocalCalendarDate {
        if let stored = defaults.string(forKey: key.rawValue),
            let calendarDate = LocalCalendarDate(storedValue: stored)
        {
            return calendarDate
        }
        if let legacyDate = defaults.object(forKey: key.rawValue) as? Date {
            return LocalCalendarDate(date: legacyDate, calendar: calendar)
        }
        return LocalCalendarDate(date: fallback, calendar: calendar)
    }

    private static func readOptionalCalendarDate(
        key: UserDefaultKeys,
        from defaults: UserDefaults,
        calendar: Calendar = .autoupdatingCurrent
    ) -> LocalCalendarDate? {
        if let stored = defaults.string(forKey: key.rawValue) {
            return LocalCalendarDate(storedValue: stored)
        }
        return (defaults.object(forKey: key.rawValue) as? Date).map {
            LocalCalendarDate(date: $0, calendar: calendar)
        }
    }

    private static func readActiveWeekdays(from defaults: UserDefaults) -> Set<Int> {
        guard let stored = defaults.array(forKey: UserDefaultKeys.activeWeekdays.rawValue) as? [Int] else {
            return Set(1...7)
        }
        return Set(stored.filter { (1...7).contains($0) })
    }

    private static func readAlternateScheduleWeekdays(from defaults: UserDefaults) -> Set<Int> {
        guard
            let stored = defaults.array(forKey: UserDefaultKeys.alternateScheduleWeekdays.rawValue)
                as? [Int]
        else {
            // Preserve the original Friday and Saturday behavior for upgraded users.
            return [6, 7]
        }
        return Set(stored.filter { (1...7).contains($0) })
    }

    private static func hasExistingConfiguration(in defaults: UserDefaults) -> Bool {
        if finiteNumber(defaults.object(forKey: UserDefaultKeys.bedTimeValue.rawValue)) != nil
            || finiteNumber(defaults.object(forKey: UserDefaultKeys.startTimeValue.rawValue)) != nil
            || finiteNumber(defaults.object(forKey: UserDefaultKeys.frequency.rawValue)) != nil
        {
            return true
        }
        if storedBool(defaults.object(forKey: UserDefaultKeys.runStartup.rawValue)) != nil
            || storedBool(defaults.object(forKey: UserDefaultKeys.progressive.rawValue)) != nil
        {
            return true
        }
        if let sound = defaults.object(forKey: UserDefaultKeys.selectedSound.rawValue) as? String,
            ButlerPersonality.parse(storedValue: sound) != nil
        {
            return true
        }
        return false
    }
}

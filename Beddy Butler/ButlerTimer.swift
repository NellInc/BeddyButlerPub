import Cocoa
import Foundation
import OSLog

struct BedtimeWindow: Equatable, Sendable {
    /// The day that names the night. A window in the small hours begins on the day after it.
    let anchorDay: Date
    let start: Date
    let end: Date

    var duration: TimeInterval { end.timeIntervalSince(start) }

    func contains(_ date: Date) -> Bool {
        start <= date && date < end
    }

    func overlaps(_ other: BedtimeWindow) -> Bool {
        start < other.end && other.start < end
    }

    /// The day whose night this is. A sleep in the small hours or the morning is part of the night before.
    func evening(calendar: Calendar) -> Date {
        let day = calendar.startOfDay(for: start)
        let noon = WeeklyBedtimeSchedule.noonSeconds
        func time(_ seconds: Int) -> Date? {
            WallClockDateResolver.date(seconds: seconds, on: day, calendar: calendar)
        }
        guard let midday = time(noon), let evening = time(noon + WeeklyBedtimeSchedule.separateSleepSeconds),
            start < midday, end <= evening
        else {
            return day
        }
        // Where the clocks change at midnight, a day earlier is not quite the start of that day.
        return calendar.date(byAdding: .day, value: -1, to: day).map(calendar.startOfDay(for:)) ?? day
    }
}

/// The mute that the settings hold: a snooze, a pause until bedtime, or "I'm heading to bed".
struct BedtimeMute: Equatable, Sendable {
    enum Kind: Sendable {
        case snooze, pause, finish
    }

    let until: Date
    let kind: Kind
}

struct ScheduledNudge: Equatable, Sendable {
    let fireDate: Date
    let window: BedtimeWindow
}

enum WallClockDateResolver {
    static func date(
        seconds: Int,
        on day: Date,
        calendar: Calendar,
        matchingPolicy: Calendar.MatchingPolicy = .nextTimePreservingSmallerComponents
    ) -> Date? {
        let clamped = min(max(seconds, 0), AppSettings.secondsPerDay - 1)
        let components = DateComponents(
            hour: clamped / 3_600,
            minute: (clamped % 3_600) / 60,
            second: clamped % 60
        )
        let dayStart = calendar.startOfDay(for: day)
        let searchStart = dayStart.addingTimeInterval(-1)
        let resolved = calendar.nextDate(
            after: searchStart,
            matching: components,
            matchingPolicy: matchingPolicy,
            repeatedTimePolicy: .first,
            direction: .forward
        )
        let nextDayStart = calendar.date(byAdding: .day, value: 1, to: dayStart)
            .map { calendar.startOfDay(for: $0) }
        if let resolved, nextDayStart.map({ resolved < $0 }) ?? true {
            return resolved
        }
        // Spring-forward gaps that cross midnight (23:00->00:00) or shift by != 60 min
        // (+30m Lord Howe, +120m Troll) can make Calendar.nextDate jump ~24h to the next day.
        // Bound resolution to the transition instant on `day` (or the end of `day`).
        if let transition = calendar.timeZone.nextDaylightSavingTimeTransition(after: searchStart),
            nextDayStart.map({ transition <= $0 }) ?? true
        {
            return transition
        }
        return nextDayStart ?? resolved
    }
}

struct OneNightScheduleOverride: Equatable, Sendable {
    var anchorDate: Date
    let startSeconds: Int
    let bedSeconds: Int
    // An adjustment can move entirely past midnight while still replacing the previous night.
    var startsNextDay = false

    /// Whether the adjustment begins in the small hours or the morning of its own calendar day, in
    /// which case the night that follows keeps its regular window.
    var coversOwnMorning: Bool {
        !startsNextDay && startSeconds <= bedSeconds && startSeconds < WeeklyBedtimeSchedule.noonSeconds
    }
}

enum BedtimeScheduleSelection: Equatable, Sendable {
    case primary
    case alternate
    case oneNightOverride
}

struct WeeklyBedtimeSchedule: Equatable, Sendable {
    static let noonSeconds = 12 * 3_600
    /// Times that begin before this belong to the night before: Friday at 00:30 is early on Saturday.
    static let smallHoursEndSeconds = 5 * 3_600
    /// Two windows at least this far apart are separate sleeps, not one night.
    static let separateSleepSeconds = 6 * 3_600

    let startSeconds: Int
    let bedSeconds: Int
    let activeWeekdays: Set<Int>
    let alternateScheduleEnabled: Bool
    let alternateWeekdays: Set<Int>
    let alternateStartSeconds: Int
    let alternateBedSeconds: Int
    let alternatePattern: AlternateSchedulePattern
    let rotationAnchorDate: Date
    let rotationPrimaryDays: Int
    let rotationAlternateDays: Int
    let oneNightOverride: OneNightScheduleOverride?

    init(
        startSeconds: Int,
        bedSeconds: Int,
        activeWeekdays: Set<Int>,
        alternateScheduleEnabled: Bool,
        alternateWeekdays: Set<Int>,
        alternateStartSeconds: Int,
        alternateBedSeconds: Int,
        alternatePattern: AlternateSchedulePattern = .selectedWeekdays,
        rotationAnchorDate: Date = .distantPast,
        rotationPrimaryDays: Int = 4,
        rotationAlternateDays: Int = 4,
        oneNightOverride: OneNightScheduleOverride? = nil
    ) {
        self.startSeconds = startSeconds
        self.bedSeconds = bedSeconds
        self.activeWeekdays = activeWeekdays
        self.alternateScheduleEnabled = alternateScheduleEnabled
        self.alternateWeekdays = alternateWeekdays
        self.alternateStartSeconds = alternateStartSeconds
        self.alternateBedSeconds = alternateBedSeconds
        self.alternatePattern = alternatePattern
        self.rotationAnchorDate = rotationAnchorDate
        self.rotationPrimaryDays = min(max(rotationPrimaryDays, 1), 28)
        self.rotationAlternateDays = min(max(rotationAlternateDays, 1), 28)
        self.oneNightOverride = oneNightOverride
    }

    static func everyNight(startSeconds: Int, bedSeconds: Int) -> Self {
        Self(
            startSeconds: startSeconds,
            bedSeconds: bedSeconds,
            activeWeekdays: Set(1...7),
            alternateScheduleEnabled: false,
            alternateWeekdays: [],
            alternateStartSeconds: startSeconds,
            alternateBedSeconds: bedSeconds
        )
    }

    /// Whether usual times begin in the small hours of the day after their night.
    ///
    /// People who sleep in the morning have one sleep a day, so beside such a schedule every weekday keeps
    /// its own date. Small hours on Saturday and a morning on Friday would otherwise share a weekday.
    func beginsNextDay(start: Int, bed: Int) -> Bool {
        start < Self.smallHoursEndSeconds && Self.beginsAfterMidnight(start: start, bed: bed) && !includesMorningSleep
    }

    private var includesMorningSleep: Bool {
        Self.isMorningSleep(start: startSeconds, bed: bedSeconds)
            || alternateScheduleEnabled && Self.isMorningSleep(start: alternateStartSeconds, bed: alternateBedSeconds)
    }

    private static func isMorningSleep(start: Int, bed: Int) -> Bool {
        start >= smallHoursEndSeconds && beginsAfterMidnight(start: start, bed: bed)
    }

    /// In the small hours or the morning. A window that lasts into the evening is its own day's.
    private static func beginsAfterMidnight(start: Int, bed: Int) -> Bool {
        start < bed && start < noonSeconds && bed <= noonSeconds + separateSleepSeconds
    }

    func times(for anchorDay: Date, calendar: Calendar) -> (start: Int, bed: Int)? {
        times(of: selection(for: anchorDay, calendar: calendar))
    }

    private func times(of selection: BedtimeScheduleSelection?) -> (start: Int, bed: Int)? {
        switch selection {
        case .some(.oneNightOverride):
            guard let oneNightOverride else { return nil }
            return (oneNightOverride.startSeconds, oneNightOverride.bedSeconds)
        case .some(.alternate):
            return (alternateStartSeconds, alternateBedSeconds)
        case .some(.primary):
            return (startSeconds, bedSeconds)
        case nil:
            return nil
        }
    }

    func selection(for anchorDay: Date, calendar: Calendar) -> BedtimeScheduleSelection? {
        if let oneNightOverride,
            calendar.isDate(anchorDay, inSameDayAs: oneNightOverride.anchorDate)
        {
            return .oneNightOverride
        }
        if let replacedDay = dayReplacedByAdjustment(calendar: calendar),
            calendar.isDate(anchorDay, inSameDayAs: replacedDay)
        {
            return nil
        }
        if adjustmentReplacesSmallHours(of: anchorDay, calendar: calendar) { return nil }
        return regularSelection(for: anchorDay, calendar: calendar)
    }

    /// Whether the window of `night` begins on the day after it.
    func windowBeginsNextDay(on night: Date, calendar: Calendar) -> Bool {
        if selection(for: night, calendar: calendar) == .oneNightOverride {
            return oneNightOverride?.startsNextDay == true
        }
        return regularWindowBeginsNextDay(on: night, calendar: calendar)
    }

    func regularWindowBeginsNextDay(on night: Date, calendar: Calendar) -> Bool {
        times(of: regularSelection(for: night, calendar: calendar))
            .map { beginsNextDay(start: $0.start, bed: $0.bed) } ?? false
    }

    /// Whether the regular window on `day` is a sleep in the early hours of that same day. It is listed under
    /// its own day, but a one-night adjustment to the evening before replaces it.
    func regularWindowIsMorningSleep(on day: Date, calendar: Calendar) -> Bool {
        times(of: regularSelection(for: day, calendar: calendar))
            .map { beginsInOwnMorning(start: $0.start, bed: $0.bed) } ?? false
    }

    func beginsInOwnMorning(start: Int, bed: Int) -> Bool {
        Self.beginsAfterMidnight(start: start, bed: bed) && !beginsNextDay(start: start, bed: bed)
    }

    /// Whether the window of `night` begins in the small hours of the adjusted day. New times for the coming
    /// evening that were set during those hours are in place of them too.
    private func adjustmentReplacesSmallHours(of night: Date, calendar: Calendar) -> Bool {
        guard let oneNightOverride,
            let nextDay = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: night)),
            calendar.isDate(nextDay, inSameDayAs: oneNightOverride.anchorDate)
        else {
            return false
        }
        return regularWindowBeginsNextDay(on: night, calendar: calendar)
    }

    /// The day after the one-night adjustment, when that day's own window is a sleep in its morning.
    /// It belongs to the adjusted night, so the adjustment replaces it too.
    func dayReplacedByAdjustment(calendar: Calendar) -> Date? {
        guard let oneNightOverride, !oneNightOverride.coversOwnMorning,
            let nextDay = calendar.date(
                byAdding: .day, value: 1, to: calendar.startOfDay(for: oneNightOverride.anchorDate)),
            regularWindowIsMorningSleep(on: nextDay, calendar: calendar),
            !adjustmentKeepsSeparateSleep(on: nextDay, calendar: calendar)
        else {
            return nil
        }
        return calendar.startOfDay(for: nextDay)
    }

    /// Whether the window on `nextDay` is a separate sleep that the adjustment leaves alone, because
    /// it stands in for its own day's window. That is so when a rotation turns from sleeping at night
    /// to sleeping by day, and when today's sleep by day is moved to later today. A window that only
    /// the adjustment runs into is not a separate sleep.
    private func adjustmentKeepsSeparateSleep(on nextDay: Date, calendar: Calendar) -> Bool {
        guard let oneNightOverride,
            let own = times(of: regularSelection(for: oneNightOverride.anchorDate, calendar: calendar)),
            own.start != own.bed,
            let next = times(of: regularSelection(for: nextDay, calendar: calendar))
        else {
            return false
        }
        let day = AppSettings.secondsPerDay
        let ownEnd = own.start + (own.bed - own.start + day) % day
        let nextStart = next.start + day
        let adjustedStart = oneNightOverride.startSeconds + (oneNightOverride.startsNextDay ? day : 0)
        let adjustedEnd =
            adjustedStart + (oneNightOverride.bedSeconds - oneNightOverride.startSeconds + day) % day
        return adjustedStart - own.start <= nextStart - adjustedStart
            && (adjustedEnd < nextStart || adjustedEnd <= ownEnd)
    }

    private func regularSelection(for anchorDay: Date, calendar: Calendar) -> BedtimeScheduleSelection? {
        let weekday = calendar.component(.weekday, from: anchorDay)
        guard activeWeekdays.contains(weekday) else { return nil }
        if alternateScheduleEnabled, usesAlternateSchedule(on: anchorDay, calendar: calendar) {
            return .alternate
        }
        return .primary
    }

    func usesAlternateSchedule(on anchorDay: Date, calendar: Calendar) -> Bool {
        switch alternatePattern {
        case .selectedWeekdays:
            return alternateWeekdays.contains(calendar.component(.weekday, from: anchorDay))
        case .rotatingCycle:
            let anchorComponents = calendar.dateComponents([.era, .year, .month, .day], from: rotationAnchorDate)
            let dayComponents = calendar.dateComponents([.era, .year, .month, .day], from: anchorDay)
            var utcCalendar = Calendar(identifier: calendar.identifier)
            utcCalendar.timeZone = TimeZone(secondsFromGMT: 0) ?? .gmt
            let elapsed: Int
            if let utcAnchor = utcCalendar.date(from: anchorComponents),
                let utcDay = utcCalendar.date(from: dayComponents)
            {
                elapsed = utcCalendar.dateComponents([.day], from: utcAnchor, to: utcDay).day ?? 0
            } else {
                let anchor = calendar.startOfDay(for: rotationAnchorDate)
                let day = calendar.startOfDay(for: anchorDay)
                elapsed = calendar.dateComponents([.day], from: anchor, to: day).day ?? 0
            }
            let cycleLength = rotationPrimaryDays + rotationAlternateDays
            let position = ((elapsed % cycleLength) + cycleLength) % cycleLength
            return position >= rotationPrimaryDays
        }
    }
}

/// Performs all scheduling in a real calendar and time zone.
///
/// The original app shifted `Date` values by the GMT offset manually, which applied
/// the offset twice and failed around midnight and daylight-saving changes. This
/// calculator works with local wall-clock components and lets Calendar resolve DST.
struct ScheduleCalculator: Sendable {
    private var calendar: Calendar

    init(calendar: Calendar = .autoupdatingCurrent) {
        self.calendar = calendar
    }

    func window(
        containingOrAfter date: Date,
        startSeconds: Int,
        bedSeconds: Int
    ) -> BedtimeWindow? {
        window(
            containingOrAfter: date,
            schedule: .everyNight(startSeconds: startSeconds, bedSeconds: bedSeconds)
        )
    }

    func window(
        containingOrAfter date: Date,
        schedule: WeeklyBedtimeSchedule
    ) -> BedtimeWindow? {
        windows(around: date, schedule: schedule)
            .first { $0.contains(date) || $0.start > date }
    }

    /// The contiguous active span covering `date` (merging strictly overlapping active windows),
    /// or `nil` when `date` is outside every configured window.
    func activeSpan(
        containing date: Date,
        schedule: WeeklyBedtimeSchedule
    ) -> BedtimeWindow? {
        let all = windows(around: date, schedule: schedule)
        let active = all.filter { $0.contains(date) }
        guard let first = active.first else { return nil }
        var start = first.start
        var end = first.end
        var endAnchor = first.anchorDay
        for window in active where window.end > end {
            end = window.end
            endAnchor = window.anchorDay
        }
        for window in all where window.start < end && window.end > end {
            end = window.end
            endAnchor = window.anchorDay
        }
        // Extend backward across immediately preceding windows that strictly overlap `start`,
        // so `activeSpan` stays invariant across the full contiguous overlapping span.
        var cursorDay = calendar.startOfDay(for: first.anchorDay)
        for _ in 0..<7 {
            guard let previousDay = calendar.date(byAdding: .day, value: -1, to: cursorDay) else { break }
            cursorDay = previousDay
            guard let previous = window(on: previousDay, schedule: schedule),
                previous.end > start, previous.start < start
            else {
                break
            }
            start = previous.start
        }
        return BedtimeWindow(anchorDay: endAnchor, start: start, end: end)
    }

    func nextNudge(
        after date: Date,
        interval: TimeInterval,
        startSeconds: Int,
        bedSeconds: Int
    ) -> ScheduledNudge? {
        nextNudge(
            after: date,
            interval: interval,
            schedule: .everyNight(startSeconds: startSeconds, bedSeconds: bedSeconds)
        )
    }

    /// Pass `awaitingFirstNudge` while the window containing `date` has had no nudge. Starting or
    /// waking late can draw an interval that runs past bedtime and leave the night silent, so the
    /// first nudge then comes halfway through the time that is left.
    func nextNudge(
        after date: Date,
        interval: TimeInterval,
        schedule: WeeklyBedtimeSchedule,
        awaitingFirstNudge: Bool = false
    ) -> ScheduledNudge? {
        let safeInterval = max(interval, 1)
        let candidateWindows = windows(around: date, schedule: schedule)

        let candidate = date.addingTimeInterval(safeInterval)
        let currentWindows = candidateWindows.filter { $0.contains(date) }
        if let window = currentWindows.first(where: { $0.contains(candidate) }) {
            return ScheduledNudge(fireDate: candidate, window: window)
        }
        if awaitingFirstNudge, let window = currentWindows.max(by: { $0.end < $1.end }) {
            let remaining = window.end.timeIntervalSince(date)
            return ScheduledNudge(fireDate: date.addingTimeInterval(remaining / 2), window: window)
        }

        guard let futureWindow = candidateWindows.first(where: { $0.start > date }) else {
            return nil
        }

        let delay = min(safeInterval, futureWindow.duration / 2)
        return ScheduledNudge(
            fireDate: futureWindow.start.addingTimeInterval(delay),
            window: futureWindow
        )
    }

    static func intervalRange(frequencyMinutes: Double) -> ClosedRange<TimeInterval> {
        let finiteFrequency =
            frequencyMinutes.isFinite
            ? frequencyMinutes
            : AppSettings.defaultFrequencyMinutes
        let base = min(max(finiteFrequency, 1), 30) * 60
        return base...(base * 1.7)
    }

    private func windows(
        around date: Date,
        schedule: WeeklyBedtimeSchedule
    ) -> [BedtimeWindow] {
        let startOfReferenceDay = calendar.startOfDay(for: date)

        // A rotating schedule can leave just one weekday usable every several cycles.
        // Weekdays and the rotation realign after their least common multiple. Allow
        // a second pass for a night suppressed by an override or a DST gap.
        var period = 7
        if schedule.alternateScheduleEnabled, schedule.alternatePattern == .rotatingCycle,
            !schedule.activeWeekdays.isEmpty,
            (schedule.startSeconds == schedule.bedSeconds)
                != (schedule.alternateStartSeconds == schedule.alternateBedSeconds)
        {
            let cycle = schedule.rotationPrimaryDays + schedule.rotationAlternateDays
            period = cycle.isMultiple(of: 7) ? cycle : 7 * cycle
        }

        var candidates: [BedtimeWindow] = []
        var isAhead = false
        for dayOffset in -1...(2 * period) {
            guard
                let anchorDay = calendar.date(
                    byAdding: .day,
                    value: dayOffset,
                    to: startOfReferenceDay
                ),
                let candidate = window(on: anchorDay, schedule: schedule),
                candidate.end > date
            else {
                continue
            }
            candidates.append(candidate)
            // One that begins after midnight can share its day with the window of the next night.
            if candidate.start > date {
                if isAhead || calendar.isDate(candidate.start, inSameDayAs: anchorDay) { break }
                isAhead = true
            }
        }
        return candidates.sorted { $0.start < $1.start }
    }

    func window(
        on anchorDay: Date,
        schedule: WeeklyBedtimeSchedule
    ) -> BedtimeWindow? {
        let anchorDay = calendar.startOfDay(for: anchorDay)
        guard
            let startDay = schedule.windowBeginsNextDay(on: anchorDay, calendar: calendar)
                ? calendar.date(byAdding: .day, value: 1, to: anchorDay) : anchorDay,
            let times = schedule.times(for: anchorDay, calendar: calendar),
            // Equal begin and bed times are not a 24-hour window; that night has no window.
            times.bed != times.start,
            let start = wallClockDate(seconds: times.start, on: startDay)
        else {
            return nil
        }

        let crossesMidnight = times.bed < times.start
        guard
            let endDay = crossesMidnight
                ? calendar.date(byAdding: .day, value: 1, to: startDay)
                : startDay,
            let end = wallClockDate(seconds: times.bed, on: endDay)
        else {
            return nil
        }
        if end > start {
            return BedtimeWindow(anchorDay: anchorDay, start: start, end: end)
        }

        // A begin time inside a spring-forward gap is pushed forward by the whole gap,
        // which can pass a bedtime just after the gap. Begin at the first valid instant.
        guard
            let gapStart = WallClockDateResolver.date(
                seconds: times.start,
                on: startDay,
                calendar: calendar,
                matchingPolicy: .nextTime
            ),
            end > gapStart
        else {
            return nil
        }
        return BedtimeWindow(anchorDay: anchorDay, start: gapStart, end: end)
    }

    private func wallClockDate(seconds: Int, on day: Date) -> Date? {
        WallClockDateResolver.date(seconds: seconds, on: day, calendar: calendar)
    }
}

@MainActor
protocol VisualNotificationDelivering: AnyObject {
    func deliverVisualNudge(count: Int, personality: ButlerPersonality?)
    func clearVisualNudges()
}

struct ProgressiveState: Equatable, Sendable {
    private(set) var base: ButlerPersonality
    private(set) var current: ButlerPersonality
    private(set) var nudgeCount = 0
    private(set) var escalationThreshold: Int

    init(base: ButlerPersonality, escalationThreshold: Int = 2) {
        self.base = base
        current = base
        self.escalationThreshold = Self.clampThreshold(escalationThreshold)
    }

    mutating func reset(base: ButlerPersonality, escalationThreshold: Int) {
        self.base = base
        current = base
        nudgeCount = 0
        self.escalationThreshold = Self.clampThreshold(escalationThreshold)
    }

    mutating func recordNudge(progressive: Bool, nextThreshold: Int) {
        guard progressive else {
            current = base
            nudgeCount = 0
            return
        }

        nudgeCount += 1
        guard nudgeCount >= escalationThreshold else { return }

        current = current.escalated
        nudgeCount = 0
        escalationThreshold = Self.clampThreshold(nextThreshold)
    }

    private static func clampThreshold(_ value: Int) -> Int {
        min(max(value, 2), 3)
    }
}

enum ButlerEveningState: Equatable, Sendable {
    case awaitingSetup
    case finishedTonight(nextNudge: Date?)
    case visualNudgeWaiting(count: Int, nextNudge: Date?, mutedUntil: Date?, isSnoozed: Bool)
    case snoozed(until: Date)
    case paused(until: Date)
    case scheduled(nextNudge: Date, personality: ButlerPersonality)
    case noSchedule
}

private struct UncheckedTimerRef: @unchecked Sendable {
    let timer: Timer
}

/// Lock-protected timer slot so `@MainActor` `ButlerTimer` can safely invalidate active
/// `RunLoop.main` timers from `nonisolated deinit` under Swift 6 strict concurrency.
private final class ScheduledTimerBox: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Timer?

    var current: Timer? {
        lock.lock()
        defer { lock.unlock() }
        return stored
    }

    func replace(with next: Timer?) {
        let previous: Timer?
        lock.lock()
        previous = stored
        stored = next
        lock.unlock()
        Self.invalidateOnMain(previous)
    }

    func invalidate() {
        replace(with: nil)
    }

    deinit {
        invalidate()
    }

    private static func invalidateOnMain(_ timer: Timer?) {
        guard let timer else { return }
        if Thread.isMainThread {
            timer.invalidate()
        } else {
            let ref = UncheckedTimerRef(timer: timer)
            DispatchQueue.main.async {
                ref.timer.invalidate()
            }
        }
    }
}

/// What Snooze, Pause or "I'm heading to bed" asked for.
///
/// The time fields send every digit, and a half-typed time can cut a snooze short or leave a pause with
/// nothing to cover. The saved mute is worked out from the request each time, so only the final times count.
private struct MuteRequest {
    /// The mute as asked for. A snooze ends when it was promised to, wherever its window goes.
    let asked: BedtimeMute
    /// The window that a pause or a finished night is for, or `nil` for a snooze.
    let window: BedtimeWindow?
    /// The windows already there beside it, which are never that window moved.
    let others: [BedtimeWindow]
    /// What the request comes to now, or `nil` while new times leave nothing to mute.
    var mute: BedtimeMute?
    var liftedAt = Date.distantPast
    var receipt: String?
}

@MainActor
final class ButlerTimer: NSObject, ObservableObject {
    @Published private(set) var nextNudge: Date?
    @Published private(set) var nextPersonality: ButlerPersonality
    @Published private(set) var lastEvent = "Schedule is active."

    private let logger = Logger(
        subsystem: Bundle.main.bundleIdentifier ?? "BeddyButler",
        category: "scheduler"
    )
    private let settings: AppSettings
    var playingPersonality: ButlerPersonality? { audioPlayer.playingPersonality }

    private let audioPlayer: any AudioPlaying
    private let now: () -> Date
    private let intervalProvider: (ClosedRange<TimeInterval>) -> TimeInterval
    private let escalationProvider: () -> Int
    private weak var visualNotifier: (any VisualNotificationDelivering)?

    private var progression: ProgressiveState
    private var scheduledWindow: BedtimeWindow?
    private var scheduledMutedUntil: Date?
    private var muteRequest: MuteRequest?

    /// False while another person has the Mac after fast user switching.
    var sessionIsActive = true {
        didSet {
            if sessionIsActive {
                recalculate(preservingPendingNudge: true)
            } else {
                audioPlayer.stop()
            }
        }
    }

    private let nudgeTimerBox = ScheduledTimerBox()
    private let boundaryTimerBox = ScheduledTimerBox()

    var timer: Timer? { nudgeTimerBox.current }
    /// Fires at the next window start, window end or pause end so clock-dependent UI refreshes.
    var boundaryTimer: Timer? { boundaryTimerBox.current }

    var canSnooze: Bool {
        guard settings.hasActivatedSchedule, !settings.isMuted(at: now()) else { return false }
        return activeWindow(at: now()) != nil
    }

    // Unlike Snooze, Pause can also apply to the next scheduled window.
    var canPause: Bool {
        settings.hasActivatedSchedule && !hasFinishedTonight && pauseWindow != nil
    }

    /// Whether Pause would cover the night in progress or the coming one, rather than a later night.
    var pausesTonight: Bool {
        let calendar = Calendar.autoupdatingCurrent
        guard let window = pauseWindow,
            let tomorrow = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: now())),
            let noon = WallClockDateResolver.date(
                seconds: WeeklyBedtimeSchedule.noonSeconds, on: tomorrow, calendar: calendar)
        else {
            return true
        }
        return window.start < noon
    }

    private var pauseWindow: BedtimeWindow? {
        currentOrNextWindow(
            at: now(),
            calculator: ScheduleCalculator(calendar: .autoupdatingCurrent),
            schedule: settings.weeklySchedule
        )
    }

    /// A short snooze inside tonight's window. A whole-night pause, or a snooze that
    /// reaches bedtime, counts as paused instead.
    var isSnoozed: Bool { isSnoozed(at: now()) }

    private func isSnoozed(at currentDate: Date) -> Bool {
        guard settings.hasActivatedSchedule, settings.isMuted(at: currentDate), !hasFinishedTonight(at: currentDate),
            let mutedUntil = settings.mutedUntil,
            let window = activeWindow(at: currentDate)
        else {
            return false
        }
        return mutedUntil < window.end
    }

    var hasFinishedTonight: Bool { hasFinishedTonight(at: now()) }

    private func hasFinishedTonight(at date: Date) -> Bool {
        settings.finishedWindowEnd == settings.mutedUntil && settings.finishedWindowEnd != nil
            && settings.isMuted(at: date)
    }

    /// A voice sample is still available after finishing; a badge would reopen the night.
    var previewDelivery: NudgeDelivery? {
        guard hasFinishedTonight else { return settings.nudgeDelivery }
        return settings.nudgeDelivery.includesSound ? .sound : nil
    }

    var visualNudgePending: Bool { settings.pendingVisualNudgeCount > 0 }
    var pendingVisualNudgeCount: Int { settings.pendingVisualNudgeCount }

    var eveningState: ButlerEveningState {
        eveningState(at: now())
    }

    func eveningState(at referenceDate: Date) -> ButlerEveningState {
        if settings.hasActivatedSchedule, hasFinishedTonight(at: referenceDate) {
            return .finishedTonight(nextNudge: nextNudge)
        }
        if visualNudgePending {
            let activeMute =
                settings.hasActivatedSchedule && settings.isMuted(at: referenceDate)
                ? settings.mutedUntil : nil
            return .visualNudgeWaiting(
                count: pendingVisualNudgeCount,
                nextNudge: nextNudge,
                mutedUntil: activeMute,
                isSnoozed: activeMute != nil && isSnoozed(at: referenceDate)
            )
        }
        guard settings.hasActivatedSchedule else { return .awaitingSetup }
        if let mutedUntil = settings.mutedUntil, settings.isMuted(at: referenceDate) {
            return isSnoozed(at: referenceDate) ? .snoozed(until: mutedUntil) : .paused(until: mutedUntil)
        }
        if let nextNudge {
            return .scheduled(nextNudge: nextNudge, personality: nextPersonality)
        }
        return .noSchedule
    }

    init(
        settings: AppSettings,
        audioPlayer: any AudioPlaying,
        now: @escaping () -> Date = Date.init,
        intervalProvider: @escaping (ClosedRange<TimeInterval>) -> TimeInterval = {
            Double.random(in: $0)
        },
        escalationProvider: @escaping () -> Int = {
            Int.random(in: 2...3)
        },
        visualNotifier: (any VisualNotificationDelivering)? = nil
    ) {
        self.settings = settings
        self.audioPlayer = audioPlayer
        self.now = now
        self.intervalProvider = intervalProvider
        self.escalationProvider = escalationProvider
        self.visualNotifier = visualNotifier
        progression = ProgressiveState(
            base: settings.personality,
            escalationThreshold: escalationProvider()
        )
        nextPersonality = settings.personality
        super.init()

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(settingsDidChange(_:)),
            name: .beddySettingsDidChange,
            object: settings
        )
        recalculate()
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
        nudgeTimerBox.invalidate()
        boundaryTimerBox.invalidate()
    }

    /// Reschedules the next nudge. `preservingPendingNudge` keeps an already drawn nudge
    /// when nothing that decides it has changed, so opening a window or adjusting an
    /// unrelated setting does not push the nudge back.
    func recalculate(preservingPendingNudge: Bool = false) {
        let currentDate = now()
        clearExpiredAdjustment(at: currentDate)

        guard settings.hasActivatedSchedule else {
            invalidateTimers()
            nextNudge = nil
            scheduledWindow = nil
            lastEvent = ""
            NotificationCenter.default.post(name: .beddyScheduleDidChange, object: self)
            return
        }

        let wasMuted = settings.mutedUntil != nil
        settings.clearExpiredMute(at: currentDate)
        if wasMuted, settings.mutedUntil == nil { scheduledMutedUntil = nil }

        let calculator = ScheduleCalculator(calendar: .autoupdatingCurrent)
        let schedule = settings.weeklySchedule
        let intervalRange = ScheduleCalculator.intervalRange(
            frequencyMinutes: settings.frequencyMinutes
        )
        followMuteRequest(at: currentDate, calculator: calculator, schedule: schedule)

        let pendingNudge =
            preservingPendingNudge
            ? reusablePendingNudge(
                at: currentDate,
                calculator: calculator,
                schedule: schedule,
                intervalRange: intervalRange
            ) : nil
        let nudge: ScheduledNudge?
        if let pendingNudge {
            nudge = pendingNudge
        } else if let mutedUntil = settings.mutedUntil,
            mutedUntil > currentDate,
            let resumeWindow = calculator.window(
                containingOrAfter: mutedUntil,
                schedule: schedule
            ),
            resumeWindow.contains(mutedUntil)
        {
            // A short snooze resumes at the promised time. A whole-night pause ends
            // exactly at the window boundary and therefore schedules the next night.
            nudge = ScheduledNudge(fireDate: mutedUntil, window: resumeWindow)
        } else {
            let schedulingDate = settings.mutedUntil.flatMap { $0 > currentDate ? $0 : nil } ?? currentDate
            let night = calculator.activeSpan(containing: schedulingDate, schedule: schedule)
            nudge = calculator.nextNudge(
                after: schedulingDate,
                interval: intervalProvider(intervalRange),
                schedule: schedule,
                awaitingFirstNudge: !(night.map(hasNudged) ?? false)
            )
        }

        guard let nudge else {
            nudgeTimerBox.invalidate()
            nextNudge = nil
            scheduledWindow = nil
            lastEvent = settings.activeWeekdays.isEmpty ? Self.noNightsReceipt : Self.noWindowReceipt
            scheduleBoundaryRefresh(after: currentDate, calculator: calculator, schedule: schedule)
            NotificationCenter.default.post(name: .beddyScheduleDidChange, object: self)
            return
        }

        if [Self.noNightsReceipt, Self.noWindowReceipt].contains(lastEvent) {
            lastEvent = muteRequest?.receipt ?? "Schedule is active."
        }
        if progression.base != settings.personality || !settings.progressiveMode {
            restartProgression()
        }

        // The next nudge can belong to a later night while tonight goes on, as during a pause. That
        // night begins with the chosen voice, and tonight's stays where it is until then.
        nextPersonality =
            settings.progressiveMode && hasNudged(in: nudge.window)
            ? progression.current.capped(at: settings.effectiveMaximumPersonality) : settings.personality
        nextNudge = nudge.fireDate
        scheduledWindow = nudge.window
        scheduledMutedUntil = settings.mutedUntil

        if pendingNudge == nil {
            let nextTimer = Timer(fire: nudge.fireDate, interval: 0, repeats: false) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.handleTimerFire()
                }
            }
            let remainingToFire = max(nudge.fireDate.timeIntervalSince(currentDate), 0)
            let remainingInWindow = max(nudge.window.end.timeIntervalSince(nudge.fireDate) - 1, 0)
            nextTimer.tolerance = min(30, remainingToFire * 0.05, remainingInWindow)
            RunLoop.main.add(nextTimer, forMode: .common)
            // Invalidate any previously scheduled timer as we swap in the new one.
            nudgeTimerBox.replace(with: nextTimer)
        }
        scheduleBoundaryRefresh(after: currentDate, calculator: calculator, schedule: schedule)

        logger.debug("Scheduled next nudge for \(nudge.fireDate, privacy: .public)")
        NotificationCenter.default.post(name: .beddyScheduleDidChange, object: self)
    }

    private func restartProgression() {
        progression.reset(base: settings.personality, escalationThreshold: escalationProvider())
    }

    /// Whether the night of `window` has already had a nudge. One shortly before it counts too, unless
    /// it has a window of its own: moving tonight's start past the last nudge does not make another night.
    private func hasNudged(in window: BedtimeWindow) -> Bool {
        guard let lastNudge = settings.lastNudgeAt, lastNudge < window.end else { return false }
        if lastNudge >= window.start { return true }
        return window.start.timeIntervalSince(lastNudge) < TimeInterval(WeeklyBedtimeSchedule.separateSleepSeconds)
            && ScheduleCalculator(calendar: .autoupdatingCurrent)
                .activeSpan(containing: lastNudge, schedule: settings.weeklySchedule) == nil
    }

    func snooze(minutes: Int? = nil) {
        guard settings.hasActivatedSchedule else { return }
        let currentDate = now()
        guard let window = activeWindow(at: currentDate) else {
            lastEvent = "Snooze is available during your bedtime window."
            NotificationCenter.default.post(name: .beddyScheduleDidChange, object: self)
            return
        }

        // A stale notification's Snooze must not shorten a pause that is already running.
        if let mutedUntil = settings.mutedUntil, settings.isMuted(at: currentDate) {
            lastEvent =
                isSnoozed
                ? "Snoozed until \(LocalizedScheduleText.time(mutedUntil))."
                : "Nudges are paused for this bedtime window."
            NotificationCenter.default.post(name: .beddyScheduleDidChange, object: self)
            return
        }

        let requestedResume = currentDate.addingTimeInterval(
            TimeInterval(min(max(minutes ?? settings.snoozeMinutes, 1), 1440) * 60))
        audioPlayer.stop()
        // Kept as asked for, because bedtime can still move. One that reaches bedtime is a pause until then.
        settings.mute(until: requestedResume)
        lastEvent =
            requestedResume < window.end
            ? "Snoozed until \(LocalizedScheduleText.time(requestedResume))."
            : "Snooze reaches bedtime, so nudges are paused for tonight."
    }

    func muteForCurrentWindow() {
        guard settings.hasActivatedSchedule else { return }
        if hasFinishedTonight {
            lastEvent = "Good night."
            NotificationCenter.default.post(name: .beddyScheduleDidChange, object: self)
            return
        }
        guard let window = pauseWindow else {
            lastEvent = "No bedtime window is available to mute."
            NotificationCenter.default.post(name: .beddyScheduleDidChange, object: self)
            return
        }

        // Half-typed times can have turned a snooze into the very same mute.
        muteRequest = nil
        settings.mute(until: window.end, wholeWindow: true)
        audioPlayer.stop()
        visualNotifier?.clearVisualNudges()
        lastEvent = "Nudges are paused for this bedtime window."
    }

    func finishTonight() {
        guard settings.hasActivatedSchedule else { return }
        guard !hasFinishedTonight, canSnooze || isSnoozed, let window = activeWindow(at: now()) else {
            // The button was stale (for example, bedtime has passed). Refresh so it disappears.
            objectWillChange.send()
            NotificationCenter.default.post(name: .beddyScheduleDidChange, object: self)
            return
        }
        settings.finishWindow(until: window.end)
        audioPlayer.stop()
        visualNotifier?.clearVisualNudges()
        lastEvent = "Good night."
    }

    func undoFinishTonight() {
        if settings.undoFinishedWindow(at: now()) {
            lastEvent = "Nudges resumed."
        } else {
            refreshTimeDependentState()
        }
    }

    /// Resumes from any pause. After "I'm heading to bed" this is the same as Undo, so the
    /// badges set aside by finishing are restored rather than discarded.
    func resumeNudges() {
        let currentDate = now()
        guard settings.isMuted(at: currentDate) else {
            refreshTimeDependentState()
            return
        }
        if hasFinishedTonight {
            settings.undoFinishedWindow(at: currentDate)
        } else {
            settings.resumeNudges()
        }
        lastEvent = "Nudges resumed."
    }

    func resetAfterDefaultsRestore() {
        audioPlayer.stop()
        recalculate()
        lastEvent = "Recommended defaults restored."
        NotificationCenter.default.post(name: .beddyScheduleDidChange, object: self)
    }

    func previewSelectedNudge() {
        previewNudge(settings.personality)
    }

    func previewNudge(_ personality: ButlerPersonality) {
        var messages: [String] = []
        if settings.nudgeDelivery.includesSound {
            do {
                let clip = try audioPlayer.play(personality, volume: settings.voiceVolume)
                messages.append("Previewed \(personality.indefiniteArticle) \(personality.title) reminder.")
                logger.debug("Previewed \(clip.lastPathComponent, privacy: .public)")
            } catch {
                messages.append(error.localizedDescription)
                logger.error("Preview failed: \(error.localizedDescription, privacy: .public)")
            }
        }
        if previewDelivery?.includesVisual == true {
            recordVisualNudge(
                personality: settings.nudgeDelivery.includesSound ? personality : nil,
                preview: true
            )
            messages.append("Visual badge preview is waiting in the menu bar.")
        }
        if !messages.isEmpty {
            lastEvent = messages.joined(separator: " ")
        }
        NotificationCenter.default.post(name: .beddyScheduleDidChange, object: self)
    }

    func acknowledgeVisualNudge() {
        guard visualNudgePending else { return }
        settings.clearVisualNudges()
        audioPlayer.stop()
        visualNotifier?.clearVisualNudges()
        lastEvent = "Visual nudge acknowledged."
        NotificationCenter.default.post(name: .beddyScheduleDidChange, object: self)
    }

    /// Invalidates both timers, for example before the Mac sleeps. Wake recalculates.
    func invalidateTimers() {
        nudgeTimerBox.invalidate()
        boundaryTimerBox.invalidate()
    }

    /// Republishes clock-dependent state (window start or end, a pause ending, or an expired
    /// one-night adjustment) without drawing a new nudge interval.
    func refreshTimeDependentState() {
        let currentDate = now()
        let wasMuted = settings.mutedUntil != nil
        settings.clearExpiredMute(at: currentDate)
        if wasMuted, settings.mutedUntil == nil { scheduledMutedUntil = nil }
        if clearExpiredAdjustment(at: currentDate), settings.hasActivatedSchedule {
            recalculate()
            return
        }
        if settings.hasActivatedSchedule {
            let calculator = ScheduleCalculator(calendar: .autoupdatingCurrent)
            let schedule = settings.weeklySchedule
            let mute = settings.currentMute
            followMuteRequest(at: currentDate, calculator: calculator, schedule: schedule)
            if settings.currentMute != mute {
                recalculate()
                return
            }
            scheduleBoundaryRefresh(
                after: currentDate,
                calculator: calculator,
                schedule: schedule
            )
        }
        objectWillChange.send()
        NotificationCenter.default.post(name: .beddyScheduleDidChange, object: self)
    }

    @objc private func settingsDidChange(_ notification: Notification) {
        if notification.userInfo?[AppSettings.restoringDefaultsUserInfoKey] as? Bool == true {
            muteRequest = nil
            audioPlayer.stop()
        } else {
            audioPlayer.updateVolume(settings.voiceVolume)
        }
        recalculate(preservingPendingNudge: true)
    }

    func handleTimerFire() {
        // The nudge would reach the other person. Switching back recalculates.
        guard sessionIsActive else { return }
        let currentDate = now()
        guard !settings.isMuted(at: currentDate) else {
            recalculate()
            return
        }
        guard let scheduledWindow, scheduledWindow.contains(currentDate) else {
            recalculate()
            return
        }

        // Each night starts again with the chosen voice.
        if !hasNudged(in: scheduledWindow) { restartProgression() }
        deliverNudge()

        progression.recordNudge(
            progressive: settings.progressiveMode && settings.nudgeDelivery.includesSound,
            nextThreshold: escalationProvider()
        )
        recalculate()
    }

    func deliverNudge() {
        guard settings.hasActivatedSchedule else { return }
        forgetLiftedMute()
        settings.recordNudge(at: now())
        let personality =
            settings.progressiveMode
            ? progression.current.capped(at: settings.effectiveMaximumPersonality) : settings.personality
        var messages: [String] = []

        if settings.nudgeDelivery.includesSound {
            do {
                let clip = try audioPlayer.play(personality, volume: settings.voiceVolume)
                messages.append("\(personality.title) played at \(LocalizedScheduleText.time(now())).")
                logger.info("Played \(clip.lastPathComponent, privacy: .public)")
            } catch {
                messages.append(error.localizedDescription)
                logger.error("Nudge playback failed: \(error.localizedDescription, privacy: .public)")
            }
        }

        if settings.nudgeDelivery.includesVisual {
            recordVisualNudge(personality: settings.nudgeDelivery.includesSound ? personality : nil)
            messages.append("Visual bedtime badge is waiting in the menu bar.")
        }

        lastEvent = messages.joined(separator: " ")
        NotificationCenter.default.post(name: .beddyScheduleDidChange, object: self)
    }

    private func activeWindow(at date: Date) -> BedtimeWindow? {
        ScheduleCalculator(calendar: .autoupdatingCurrent).activeSpan(
            containing: date,
            schedule: settings.weeklySchedule
        )
    }

    private func reusablePendingNudge(
        at currentDate: Date,
        calculator: ScheduleCalculator,
        schedule: WeeklyBedtimeSchedule,
        intervalRange: ClosedRange<TimeInterval>
    ) -> ScheduledNudge? {
        guard let timer, timer.isValid,
            let pendingDate = nextNudge,
            let pendingWindow = scheduledWindow,
            // The timer may fire late by its tolerance, so a nudge that has just fallen due still counts.
            pendingDate > currentDate.addingTimeInterval(-timer.tolerance),
            // A shorter frequency or a backward clock change draws again.
            pendingDate <= max(currentDate, pendingWindow.start).addingTimeInterval(intervalRange.upperBound),
            settings.mutedUntil == nil,
            scheduledMutedUntil == nil,
            calculator.window(on: pendingWindow.anchorDay, schedule: schedule) == pendingWindow,
            pendingWindow.contains(pendingDate),
            pendingWindow.contains(currentDate)
                || calculator.window(containingOrAfter: currentDate, schedule: schedule) == pendingWindow
        else {
            return nil
        }
        return ScheduledNudge(fireDate: pendingDate, window: pendingWindow)
    }

    /// Keeps Snooze, Pause and "I'm heading to bed" as they were asked for when the schedule changes.
    ///
    /// A lifted mute is remembered until its own end or, when its night has moved later than that, long
    /// enough to finish typing.
    private func followMuteRequest(
        at currentDate: Date,
        calculator: ScheduleCalculator,
        schedule: WeeklyBedtimeSchedule
    ) {
        if settings.currentMute != muteRequest?.mute {
            // Asked for or resumed just now, or saved before a relaunch.
            muteRequest = newMuteRequest(at: currentDate, calculator: calculator, schedule: schedule)
        }
        guard var request = muteRequest else { return }
        if request.mute == nil, currentDate >= max(request.asked.until, request.liftedAt.addingTimeInterval(1_800)) {
            forgetLiftedMute()
            return
        }

        let (mute, receipt) = outcome(of: request, at: currentDate, calculator: calculator, schedule: schedule)
        if receipt != request.receipt { lastEvent = receipt ?? "Schedule is active." }
        if mute != request.mute {
            settings.moveMute(to: mute)
            if mute == nil { request.liftedAt = currentDate }
        }
        request.mute = mute
        request.receipt = receipt
        muteRequest = request
    }

    /// The request behind the mute in the settings. After a relaunch the saved schedule and mute still
    /// describe the same window. Discards a pause that reaches past the current or next window, which is
    /// stale or corrupt (for example after a backward clock jump).
    private func newMuteRequest(
        at currentDate: Date,
        calculator: ScheduleCalculator,
        schedule: WeeklyBedtimeSchedule
    ) -> MuteRequest? {
        guard let mute = settings.currentMute else { return nil }
        let receipt = Self.receipt(for: mute)
        if mute.kind == .snooze {
            return MuteRequest(asked: mute, window: nil, others: [], mute: mute, receipt: receipt)
        }
        // It can still cover a usual window that an adjustment has since replaced.
        let schedules = [schedule, settings.weeklySchedule(oneNightOverride: nil)]
        let windows = schedules.map { currentOrNextWindow(at: currentDate, calculator: calculator, schedule: $0) }
        for case (let schedule, let window?) in zip(schedules, windows) where window.end == mute.until {
            let others = self.windows(near: window, calculator: calculator, schedule: schedule)
                .filter { !$0.overlaps(window) }
            return MuteRequest(asked: mute, window: window, others: others, mute: mute, receipt: receipt)
        }
        if mute.until > windows[0]?.end ?? .distantPast { settings.clearMuteSilently() }
        return nil
    }

    /// What `request` comes to under `schedule`, and what to say about it.
    private func outcome(
        of request: MuteRequest,
        at currentDate: Date,
        calculator: ScheduleCalculator,
        schedule: WeeklyBedtimeSchedule
    ) -> (mute: BedtimeMute?, receipt: String?) {
        let next = currentOrNextWindow(at: currentDate, calculator: calculator, schedule: schedule)
        var mute = request.asked
        if let window = request.window {
            // Its usual window counts even while an adjustment replaces it, because switching that off brings
            // it back.
            let night = [schedule, settings.weeklySchedule(oneNightOverride: nil)].lazy
                .compactMap { schedule in
                    self.windowNow(for: window, besides: request.others, calculator: calculator, schedule: schedule)
                        .map { self.merged($0, at: currentDate, calculator: calculator, schedule: schedule) }
                }
                .first { $0.end > currentDate }
            guard let night else { return (nil, nil) }
            if let next, next.end < night.end {
                return (nil, "The pause has ended, because an earlier bedtime window now comes first.")
            }
            mute = BedtimeMute(until: night.end, kind: mute.kind)
        } else {
            let remaining = mute.until.timeIntervalSince(currentDate)
            guard remaining > 0, remaining <= TimeInterval(AppSettings.secondsPerDay),
                let next, next.start < mute.until
            else {
                return (nil, nil)
            }
            if next.end <= mute.until { mute = BedtimeMute(until: next.end, kind: .pause) }
        }
        return (mute, Self.receipt(for: mute))
    }

    private static let noNightsReceipt = "No active nights are selected."
    private static let noWindowReceipt = "No valid bedtime window is configured."

    private static func receipt(for mute: BedtimeMute) -> String {
        switch mute.kind {
        case .snooze: "Snoozed until \(LocalizedScheduleText.time(mute.until))."
        case .pause: "Nudges are paused for this bedtime window."
        case .finish: "Good night."
        }
    }

    /// Where the night of `paused` is under `schedule`: the window that overlaps it, or else the nearest one
    /// of the same evening. A short move past noon does not make another night.
    private func windowNow(
        for paused: BedtimeWindow,
        besides others: [BedtimeWindow],
        calculator: ScheduleCalculator,
        schedule: WeeklyBedtimeSchedule
    ) -> BedtimeWindow? {
        let calendar = Calendar.autoupdatingCurrent
        func distance(_ window: BedtimeWindow) -> TimeInterval { abs(window.start.timeIntervalSince(paused.start)) }
        let candidates = windows(near: paused, calculator: calculator, schedule: schedule)
        let overlapping = candidates.filter { $0.overlaps(paused) }
        let moved = candidates.filter {
            !others.contains($0)
                && ($0.evening(calendar: calendar) == paused.evening(calendar: calendar)
                    || distance($0) < TimeInterval(WeeklyBedtimeSchedule.separateSleepSeconds))
        }
        return (overlapping.isEmpty ? moved : overlapping).min { distance($0) < distance($1) }
    }

    /// The windows of the days around `window`. An adjusted one can start on the day after its own.
    private func windows(
        near window: BedtimeWindow,
        calculator: ScheduleCalculator,
        schedule: WeeklyBedtimeSchedule
    ) -> [BedtimeWindow] {
        (-2...1).compactMap { offset in
            Calendar.autoupdatingCurrent.date(byAdding: .day, value: offset, to: window.start)
                .flatMap { calculator.window(on: $0, schedule: schedule) }
        }
    }

    private func currentOrNextWindow(
        at currentDate: Date,
        calculator: ScheduleCalculator,
        schedule: WeeklyBedtimeSchedule
    ) -> BedtimeWindow? {
        calculator.window(containingOrAfter: currentDate, schedule: schedule)
            .map { merged($0, at: currentDate, calculator: calculator, schedule: schedule) }
    }

    /// `window` up to the end of any others that overlap it.
    private func merged(
        _ window: BedtimeWindow,
        at currentDate: Date,
        calculator: ScheduleCalculator,
        schedule: WeeklyBedtimeSchedule
    ) -> BedtimeWindow {
        let date = window.contains(currentDate) ? currentDate : window.start
        let end = calculator.activeSpan(containing: date, schedule: schedule)?.end ?? window.end
        return BedtimeWindow(anchorDay: window.anchorDay, start: window.start, end: end)
    }

    private func forgetLiftedMute() {
        guard let request = muteRequest, request.mute == nil else { return }
        settings.clearMuteSilently()
        muteRequest = nil
    }

    /// Returns true when a one-night adjustment has just run out. A mute that was lifted for it is over too.
    @discardableResult
    private func clearExpiredAdjustment(at currentDate: Date) -> Bool {
        guard settings.tonightOverrideDate != nil else { return false }
        settings.clearExpiredTonightOverride(at: currentDate)
        guard settings.tonightOverrideDate == nil else { return false }
        forgetLiftedMute()
        return true
    }

    private func scheduleBoundaryRefresh(
        after currentDate: Date,
        calculator: ScheduleCalculator,
        schedule: WeeklyBedtimeSchedule
    ) {
        boundaryTimerBox.invalidate()
        var boundaries: [Date] = []
        if let window = calculator.window(containingOrAfter: currentDate, schedule: schedule) {
            boundaries.append(window.contains(currentDate) ? window.end : window.start)
        }
        if let mutedUntil = settings.mutedUntil, mutedUntil > currentDate {
            boundaries.append(mutedUntil)
        }
        if let overrideExpiry = settings.tonightOverrideExpiryDate(), overrideExpiry > currentDate {
            boundaries.append(overrideExpiry)
        }
        guard let fireDate = boundaries.min() else { return }
        let nextTimer = Timer(fire: fireDate, interval: 0, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.refreshTimeDependentState()
            }
        }
        nextTimer.tolerance = 1
        RunLoop.main.add(nextTimer, forMode: .common)
        boundaryTimerBox.replace(with: nextTimer)
    }

    private func recordVisualNudge(personality: ButlerPersonality?, preview: Bool = false) {
        if preview {
            settings.recordVisualNudgePreview(at: now())
        } else {
            settings.recordVisualNudge(at: now())
        }
        if settings.notificationAlertsEnabled {
            visualNotifier?.deliverVisualNudge(
                count: settings.pendingVisualNudgeCount,
                personality: personality
            )
        }
    }
}

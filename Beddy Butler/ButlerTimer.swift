import Cocoa
import Foundation
import OSLog

struct BedtimeWindow: Equatable, Sendable {
    let anchorDay: Date
    let start: Date
    let end: Date

    var duration: TimeInterval { end.timeIntervalSince(start) }

    func contains(_ date: Date) -> Bool {
        start <= date && date < end
    }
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
    let anchorDate: Date
    let startSeconds: Int
    let bedSeconds: Int
    // An adjustment can move entirely past midnight while still replacing the previous night.
    var startsNextDay = false
}

enum BedtimeScheduleSelection: Equatable, Sendable {
    case primary
    case alternate
    case oneNightOverride
}

struct WeeklyBedtimeSchedule: Equatable, Sendable {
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

    func times(for anchorDay: Date, calendar: Calendar) -> (start: Int, bed: Int)? {
        switch selection(for: anchorDay, calendar: calendar) {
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

    func nextNudge(
        after date: Date,
        interval: TimeInterval,
        schedule: WeeklyBedtimeSchedule
    ) -> ScheduledNudge? {
        let safeInterval = max(interval, 1)
        let candidateWindows = windows(around: date, schedule: schedule)

        let candidate = date.addingTimeInterval(safeInterval)
        if let window = candidateWindows.first(where: { $0.contains(date) && $0.contains(candidate) }) {
            return ScheduledNudge(fireDate: candidate, window: window)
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
            // A shifted override and the following regular window can start on the same day.
            if candidate.start > date, calendar.isDate(candidate.start, inSameDayAs: anchorDay) { break }
        }
        return candidates.sorted { $0.start < $1.start }
    }

    func window(
        on anchorDay: Date,
        schedule: WeeklyBedtimeSchedule
    ) -> BedtimeWindow? {
        let anchorDay = calendar.startOfDay(for: anchorDay)
        let shifted =
            schedule.selection(for: anchorDay, calendar: calendar) == .oneNightOverride
            && schedule.oneNightOverride?.startsNextDay == true
        guard
            let startDay = shifted ? calendar.date(byAdding: .day, value: 1, to: anchorDay) : anchorDay,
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
    private var progressionWindowStart: Date?
    private var scheduledWindow: BedtimeWindow?
    private var scheduledMutedUntil: Date?
    private var mutedWindowDay: LocalCalendarDate?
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

    private var pauseWindow: BedtimeWindow? {
        let currentDate = now()
        let calculator = ScheduleCalculator(calendar: .autoupdatingCurrent)
        return calculator.activeSpan(containing: currentDate, schedule: settings.weeklySchedule)
            ?? calculator.window(containingOrAfter: currentDate, schedule: settings.weeklySchedule)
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
        settings.clearExpiredTonightOverride(at: currentDate)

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
        if wasMuted, settings.mutedUntil == nil {
            scheduledMutedUntil = nil
            mutedWindowDay = nil
        }

        let calculator = ScheduleCalculator(calendar: .autoupdatingCurrent)
        let schedule = settings.weeklySchedule
        let intervalRange = ScheduleCalculator.intervalRange(
            frequencyMinutes: settings.frequencyMinutes
        )
        followMutedWindow(at: currentDate, calculator: calculator, schedule: schedule)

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
            nudge = calculator.nextNudge(
                after: schedulingDate,
                interval: intervalProvider(intervalRange),
                schedule: schedule
            )
        }

        guard let nudge else {
            nudgeTimerBox.invalidate()
            nextNudge = nil
            scheduledWindow = nil
            lastEvent = "No valid bedtime window is configured."
            scheduleBoundaryRefresh(after: currentDate, calculator: calculator, schedule: schedule)
            NotificationCenter.default.post(name: .beddyScheduleDidChange, object: self)
            return
        }

        let baseChanged = progression.base != settings.personality
        let windowChanged = progressionWindowStart != nudge.window.start
        if baseChanged || windowChanged || !settings.progressiveMode {
            progression.reset(
                base: settings.personality,
                escalationThreshold: escalationProvider()
            )
            progressionWindowStart = nudge.window.start
        }

        nextPersonality =
            settings.progressiveMode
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
        if requestedResume < window.end {
            settings.mute(until: requestedResume)
            lastEvent = "Snoozed until \(LocalizedScheduleText.time(requestedResume))."
        } else {
            settings.mute(until: window.end, wholeWindow: true)
            lastEvent = "Snooze reaches bedtime, so nudges are paused for tonight."
        }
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
        if wasMuted, settings.mutedUntil == nil {
            scheduledMutedUntil = nil
            mutedWindowDay = nil
        }
        let hadOverride = settings.tonightOverrideDate != nil
        settings.clearExpiredTonightOverride(at: currentDate)
        if hadOverride, settings.tonightOverrideDate == nil, settings.hasActivatedSchedule {
            recalculate()
            return
        }
        if settings.hasActivatedSchedule {
            let calculator = ScheduleCalculator(calendar: .autoupdatingCurrent)
            let schedule = settings.weeklySchedule
            if settings.mutedUntil != nil {
                followMutedWindow(at: currentDate, calculator: calculator, schedule: schedule)
                if settings.mutedUntil == nil {
                    scheduledMutedUntil = nil
                    mutedWindowDay = nil
                    recalculate()
                    return
                }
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
            audioPlayer.stop()
        } else {
            audioPlayer.updateVolume(settings.voiceVolume)
        }
        recalculate(preservingPendingNudge: true)
    }

    func handleTimerFire() {
        let currentDate = now()
        guard !settings.isMuted(at: currentDate) else {
            recalculate()
            return
        }
        guard let scheduledWindow, scheduledWindow.contains(currentDate) else {
            recalculate()
            return
        }

        deliverNudge()

        progression.recordNudge(
            progressive: settings.progressiveMode && settings.nudgeDelivery.includesSound,
            nextThreshold: escalationProvider()
        )
        recalculate()
    }

    func deliverNudge() {
        guard settings.hasActivatedSchedule else { return }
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
        guard timer?.isValid == true,
            let pendingDate = nextNudge,
            let pendingWindow = scheduledWindow,
            pendingDate > currentDate,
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

    /// Remember the night being paused, even if its new start is later than its old end.
    /// On relaunch the persisted schedule and mute still describe the same window.
    /// Discards stale or corrupt future mutes that extend beyond the current or upcoming window
    /// (for example after a backward clock jump).
    private func followMutedWindow(
        at currentDate: Date,
        calculator: ScheduleCalculator,
        schedule: WeeklyBedtimeSchedule
    ) {
        let calendar = Calendar.autoupdatingCurrent
        let currentOrNext =
            calculator.activeSpan(containing: currentDate, schedule: schedule)
            ?? calculator.window(containingOrAfter: currentDate, schedule: schedule)

        guard settings.mutesWholeWindow else {
            mutedWindowDay = nil
            guard let mutedUntil = settings.mutedUntil, mutedUntil > currentDate else { return }
            if mutedUntil.timeIntervalSince(currentDate) > TimeInterval(AppSettings.secondsPerDay) {
                settings.clearMuteSilently()
                return
            }
            if let active = calculator.activeSpan(containing: currentDate, schedule: schedule) {
                if active.end <= mutedUntil {
                    settings.clampSnoozeToWindowEnd(active.end)
                    mutedWindowDay = LocalCalendarDate(date: active.anchorDay)
                }
                return
            }
            // Keep an in-progress equal-time edit from dropping a snooze before the second picker updates.
            let today = calendar.startOfDay(for: currentDate)
            let yesterday = calendar.date(byAdding: .day, value: -1, to: today)
            let hasMidEditEqualTimes = [today, yesterday].compactMap { $0 }.contains { day in
                if let times = schedule.times(for: day, calendar: calendar) {
                    return times.start == times.bed
                }
                return false
            }
            if !hasMidEditEqualTimes {
                settings.clearMuteSilently()
            }
            return
        }

        if mutedWindowDay == nil {
            if let window = currentOrNext, window.end == settings.mutedUntil {
                mutedWindowDay = LocalCalendarDate(date: window.anchorDay)
            } else {
                if currentOrNext == nil
                    || (settings.mutedUntil.map { $0 > (currentOrNext?.end ?? .distantPast) } ?? false)
                {
                    settings.clearMuteSilently()
                }
                return
            }
        }
        guard let anchor = mutedWindowDay?.date() else {
            settings.clearMuteSilently()
            mutedWindowDay = nil
            return
        }
        guard let window = calculator.window(on: anchor, schedule: schedule) else {
            // Do not discard Pause/Finish or stashed badges during a momentary equal-time edit.
            if let times = schedule.times(for: anchor, calendar: calendar), times.start == times.bed {
                return
            }
            settings.clearMuteSilently()
            mutedWindowDay = nil
            return
        }
        guard window.end > currentDate else {
            settings.clearMuteSilently()
            mutedWindowDay = nil
            return
        }
        let targetEnd =
            (window.contains(currentDate)
                ? calculator.activeSpan(containing: currentDate, schedule: schedule)?.end
                : nil) ?? window.end
        let today = LocalCalendarDate(date: currentDate, calendar: calendar)
        if let currentOrNext, let mutedDay = mutedWindowDay, targetEnd > currentOrNext.end {
            let isFutureAnchor = mutedDay > today
            let skippedEarlierActiveWindow =
                currentOrNext.contains(currentDate)
                && settings.mutedUntil == targetEnd
                && window.start >= currentOrNext.end
            if isFutureAnchor || skippedEarlierActiveWindow {
                settings.clearMuteSilently()
                mutedWindowDay = nil
                return
            }
        }
        settings.extendWholeWindowMute(until: targetEnd)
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

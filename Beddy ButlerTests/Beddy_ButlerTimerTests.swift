import Combine
import Foundation
import XCTest

@testable import Beddy_Butler

@MainActor
private final class RecordingAudioPlayer: AudioPlaying {
    private(set) var playCount = 0
    private(set) var stopCount = 0
    private(set) var personalities: [ButlerPersonality] = []
    private(set) var updatedVolumes: [Double] = []

    func play(_ personality: ButlerPersonality, volume: Double) throws -> URL {
        playCount += 1
        personalities.append(personality)
        // Mirrors the bundled clip names, which must never reach the interface.
        return URL(fileURLWithPath: "/tmp/Previewed 20151210 - Nell Watson - \(personality.title).18tuned.mp3")
    }

    func updateVolume(_ volume: Double) {
        updatedVolumes.append(volume)
    }

    func stop() {
        stopCount += 1
    }
}

@MainActor
private final class RecordingVisualNotifier: VisualNotificationDelivering {
    private(set) var deliveries: [(count: Int, personality: ButlerPersonality?)] = []
    private(set) var clearCount = 0

    func deliverVisualNudge(count: Int, personality: ButlerPersonality?) {
        deliveries.append((count, personality))
    }

    func clearVisualNudges() {
        clearCount += 1
    }
}

@MainActor
private final class TestClock {
    var now: Date

    init(_ now: Date) {
        self.now = now
    }
}

final class BeddyButlerTimerTests: XCTestCase {
    @MainActor
    func testFreshInstallWaitsForStartBeforeSchedulingOrDelivering() throws {
        let defaults = makeIsolatedDefaults(prefix: "BeddyButler.SetupTests")
        let settings = AppSettings(defaults: defaults)
        let audio = RecordingAudioPlayer()
        let scheduler = ButlerTimer(settings: settings, audioPlayer: audio)
        defer { scheduler.invalidateTimers() }
        XCTAssertFalse(settings.hasCompletedOnboarding)
        XCTAssertNil(scheduler.nextNudge)
        XCTAssertNil(scheduler.timer)
        settings.updateStartSeconds(21 * 3600)
        XCTAssertFalse(AppSettings(defaults: defaults).hasActivatedSchedule)
        XCTAssertNil(scheduler.nextNudge)
        XCTAssertFalse(scheduler.canSnooze)
        scheduler.snooze()
        scheduler.muteForCurrentWindow()
        scheduler.finishTonight()
        XCTAssertNil(settings.mutedUntil)
        scheduler.handleTimerFire()
        scheduler.deliverNudge()
        XCTAssertEqual(audio.playCount, 0)
        settings.completeOnboarding()
        XCTAssertFalse(scheduler.lastEvent.contains("Awaiting setup"))
        XCTAssertNotNil(scheduler.nextNudge)
        XCTAssertNotNil(scheduler.timer)
        settings.replayOnboarding()
        XCTAssertNotNil(scheduler.nextNudge)
        XCTAssertNotNil(scheduler.timer)
        XCTAssertTrue(AppSettings(defaults: defaults).hasActivatedSchedule)
    }

    private func calendar(timeZone identifier: String = "Europe/London") -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        guard let timeZone = TimeZone(identifier: identifier) else {
            fatalError("Missing test time zone \(identifier)")
        }
        calendar.timeZone = timeZone
        return calendar
    }

    private func date(
        _ year: Int,
        _ month: Int,
        _ day: Int,
        _ hour: Int,
        _ minute: Int = 0,
        calendar: Calendar
    ) -> Date {
        guard
            let result = calendar.date(
                from: DateComponents(
                    year: year,
                    month: month,
                    day: day,
                    hour: hour,
                    minute: minute
                )
            )
        else {
            fatalError("Could not create test date")
        }
        return result
    }

    func testSchedulesAfterFutureWindowBegins() throws {
        let calendar = calendar()
        let now = date(2026, 7, 21, 20, calendar: calendar)
        let calculator = ScheduleCalculator(calendar: calendar)

        let nudge = try XCTUnwrap(
            calculator.nextNudge(
                after: now,
                interval: 10 * 60,
                startSeconds: 21 * 3_600 + 30 * 60,
                bedSeconds: 23 * 3_600
            ))

        XCTAssertEqual(
            calendar.dateComponents([.day, .hour, .minute], from: nudge.fireDate),
            DateComponents(day: 21, hour: 21, minute: 40)
        )
    }

    func testSchedulesFromNowInsideWindow() throws {
        let calendar = calendar()
        let now = date(2026, 7, 21, 22, calendar: calendar)
        let calculator = ScheduleCalculator(calendar: calendar)

        let nudge = try XCTUnwrap(
            calculator.nextNudge(
                after: now,
                interval: 10 * 60,
                startSeconds: 21 * 3_600 + 30 * 60,
                bedSeconds: 23 * 3_600
            ))

        XCTAssertEqual(nudge.fireDate, now.addingTimeInterval(10 * 60))
    }

    func testPastWindowMovesToTomorrow() throws {
        let calendar = calendar()
        let now = date(2026, 7, 21, 23, 10, calendar: calendar)
        let calculator = ScheduleCalculator(calendar: calendar)

        let nudge = try XCTUnwrap(
            calculator.nextNudge(
                after: now,
                interval: 10 * 60,
                startSeconds: 21 * 3_600 + 30 * 60,
                bedSeconds: 23 * 3_600
            ))

        XCTAssertEqual(
            calendar.dateComponents([.day, .hour, .minute], from: nudge.fireDate),
            DateComponents(day: 22, hour: 21, minute: 40)
        )
    }

    func testCrossMidnightWindowContainsEarlyMorning() throws {
        let calendar = calendar()
        let now = date(2026, 7, 22, 0, 30, calendar: calendar)
        let calculator = ScheduleCalculator(calendar: calendar)

        let nudge = try XCTUnwrap(
            calculator.nextNudge(
                after: now,
                interval: 10 * 60,
                startSeconds: 22 * 3_600,
                bedSeconds: 1 * 3_600
            ))

        XCTAssertEqual(nudge.fireDate, now.addingTimeInterval(10 * 60))
        XCTAssertTrue(nudge.window.contains(now))
    }

    func testWallClockScheduleFollowsSelectedTimeZone() throws {
        for identifier in ["Europe/London", "America/Los_Angeles", "Asia/Tokyo"] {
            let calendar = calendar(timeZone: identifier)
            let now = date(2026, 7, 21, 20, calendar: calendar)
            let calculator = ScheduleCalculator(calendar: calendar)

            let nudge = try XCTUnwrap(
                calculator.nextNudge(
                    after: now,
                    interval: 10 * 60,
                    startSeconds: 21 * 3_600 + 30 * 60,
                    bedSeconds: 23 * 3_600
                ))

            XCTAssertEqual(calendar.component(.hour, from: nudge.fireDate), 21, identifier)
            XCTAssertEqual(calendar.component(.minute, from: nudge.fireDate), 40, identifier)
        }
    }

    func testSpringDSTGapResolvesToAValidFutureTime() throws {
        let calendar = calendar()
        let now = date(2026, 3, 29, 0, 30, calendar: calendar)
        let calculator = ScheduleCalculator(calendar: calendar)

        let nudge = try XCTUnwrap(
            calculator.nextNudge(
                after: now,
                interval: 10 * 60,
                startSeconds: 1 * 3_600 + 30 * 60,
                bedSeconds: 3 * 3_600
            ))

        XCTAssertGreaterThan(nudge.fireDate, now)
        XCTAssertTrue((2...3).contains(calendar.component(.hour, from: nudge.fireDate)))
    }

    func testRandomIntervalRangeUsesConfiguredBaseAndSeventyPercentJitter() {
        let range = ScheduleCalculator.intervalRange(frequencyMinutes: 10)

        XCTAssertEqual(range.lowerBound, 600)
        XCTAssertEqual(range.upperBound, 1_020)
    }

    func testNonFiniteIntervalUsesTheSafeDefault() {
        let range = ScheduleCalculator.intervalRange(frequencyMinutes: .nan)

        XCTAssertEqual(range.lowerBound, AppSettings.defaultFrequencyMinutes * 60)
        XCTAssertEqual(range.upperBound, AppSettings.defaultFrequencyMinutes * 60 * 1.7)
    }

    func testSpringDSTGapPreservesMinuteOffsetsAndWindowDuration() throws {
        let calendar = calendar()
        let now = date(2026, 3, 29, 0, 30, calendar: calendar)
        let nudge = try XCTUnwrap(
            ScheduleCalculator(calendar: calendar).nextNudge(
                after: now,
                interval: 5 * 60,
                startSeconds: 1 * 3_600 + 10 * 60,
                bedSeconds: 1 * 3_600 + 50 * 60
            )
        )

        XCTAssertEqual(
            calendar.dateComponents([.hour, .minute], from: nudge.window.start),
            DateComponents(hour: 2, minute: 10)
        )
        XCTAssertEqual(
            calendar.dateComponents([.hour, .minute], from: nudge.window.end),
            DateComponents(hour: 2, minute: 50)
        )
        XCTAssertEqual(nudge.window.duration, 40 * 60)
    }

    func testAutumnDSTRepeatedHourUsesFirstOccurrenceDeterministically() throws {
        let calendar = calendar()
        let now = date(2026, 10, 25, 0, 15, calendar: calendar)
        let nudge = try XCTUnwrap(
            ScheduleCalculator(calendar: calendar).nextNudge(
                after: now,
                interval: 5 * 60,
                startSeconds: 1 * 3_600 + 30 * 60,
                bedSeconds: 2 * 3_600 + 30 * 60
            )
        )

        XCTAssertEqual(
            calendar.dateComponents([.hour, .minute], from: nudge.window.start),
            DateComponents(hour: 1, minute: 30)
        )
        XCTAssertEqual(
            calendar.dateComponents([.hour, .minute], from: nudge.window.end),
            DateComponents(hour: 2, minute: 30)
        )
        XCTAssertEqual(nudge.window.duration, 2 * 3_600)
        XCTAssertEqual(nudge.fireDate, nudge.window.start.addingTimeInterval(5 * 60))
    }

    func testInactiveNightsAreSkipped() throws {
        let calendar = calendar()
        let tuesday = date(2026, 7, 21, 20, calendar: calendar)
        let schedule = WeeklyBedtimeSchedule(
            startSeconds: 21 * 3_600 + 30 * 60,
            bedSeconds: 23 * 3_600,
            activeWeekdays: [5],
            alternateScheduleEnabled: false,
            alternateWeekdays: [],
            alternateStartSeconds: 0,
            alternateBedSeconds: 0
        )

        let nudge = try XCTUnwrap(
            ScheduleCalculator(calendar: calendar).nextNudge(
                after: tuesday,
                interval: 10 * 60,
                schedule: schedule
            )
        )

        XCTAssertEqual(
            calendar.dateComponents([.weekday, .hour, .minute], from: nudge.fireDate),
            DateComponents(hour: 21, minute: 40, weekday: 5)
        )
    }

    func testSparseRotationFindsNextMatchingWeekdayOrStopsIfNoneCanMatch() throws {
        let calendar = calendar()
        let monday = date(2026, 7, 20, 0, calendar: calendar)
        let calculator = ScheduleCalculator(calendar: calendar)
        func rotation(weekday: Int, daysOff: Int) -> WeeklyBedtimeSchedule {
            WeeklyBedtimeSchedule(
                startSeconds: 21 * 3_600,
                bedSeconds: 23 * 3_600,
                activeWeekdays: [weekday],
                alternateScheduleEnabled: true,
                alternateWeekdays: [],
                alternateStartSeconds: 0,
                alternateBedSeconds: 0,
                alternatePattern: .rotatingCycle,
                rotationAnchorDate: monday,
                rotationPrimaryDays: 1,
                rotationAlternateDays: daysOff
            )
        }

        // A 29-day cycle starts on Monday again only after seven rotations.
        let afterBed = date(2026, 7, 20, 23, calendar: calendar)
        let schedule = rotation(weekday: 2, daysOff: 28)
        let next = try XCTUnwrap(calculator.nextNudge(after: afterBed, interval: 300, schedule: schedule))
        let nextMonday = try XCTUnwrap(calendar.date(byAdding: .day, value: 203, to: monday))
        XCTAssertEqual(next.fireDate, nextMonday.addingTimeInterval(21 * 3_600 + 300))
        XCTAssertEqual(calculator.window(containingOrAfter: afterBed, schedule: schedule), next.window)

        // A Monday-only rotation can never meet a Tuesday-only weekday filter.
        XCTAssertNil(calculator.nextNudge(after: afterBed, interval: 300, schedule: rotation(weekday: 3, daysOff: 6)))
    }

    func testOneSecondWindowSchedulesBeforeExclusiveBedtime() throws {
        let calendar = calendar()
        let next = try XCTUnwrap(
            ScheduleCalculator(calendar: calendar).nextNudge(
                after: date(2026, 7, 21, 20, calendar: calendar),
                interval: 60,
                startSeconds: 21 * 3_600,
                bedSeconds: 21 * 3_600 + 1
            )
        )
        XCTAssertTrue(next.window.contains(next.fireDate))
    }

    func testSelectedSundayUsesAlternateSchedule() throws {
        let calendar = calendar()
        let sunday = date(2026, 7, 26, 22, calendar: calendar)
        let schedule = WeeklyBedtimeSchedule(
            startSeconds: 21 * 3_600,
            bedSeconds: 23 * 3_600,
            activeWeekdays: Set(1...7),
            alternateScheduleEnabled: true,
            alternateWeekdays: [1],
            alternateStartSeconds: 23 * 3_600,
            alternateBedSeconds: 2 * 3_600
        )

        let nudge = try XCTUnwrap(
            ScheduleCalculator(calendar: calendar).nextNudge(
                after: sunday,
                interval: 10 * 60,
                schedule: schedule
            )
        )

        XCTAssertEqual(
            calendar.dateComponents([.day, .hour, .minute], from: nudge.fireDate),
            DateComponents(day: 26, hour: 23, minute: 10)
        )
        XCTAssertEqual(schedule.selection(for: nudge.window.start, calendar: calendar), .alternate)
    }

    func testUnselectedFridayKeepsPrimarySchedule() throws {
        let calendar = calendar()
        let friday = date(2026, 7, 24, 20, calendar: calendar)
        let schedule = WeeklyBedtimeSchedule(
            startSeconds: 21 * 3_600,
            bedSeconds: 23 * 3_600,
            activeWeekdays: Set(1...7),
            alternateScheduleEnabled: true,
            alternateWeekdays: [1],
            alternateStartSeconds: 23 * 3_600,
            alternateBedSeconds: 2 * 3_600
        )

        let nudge = try XCTUnwrap(
            ScheduleCalculator(calendar: calendar).nextNudge(
                after: friday,
                interval: 10 * 60,
                schedule: schedule
            )
        )

        XCTAssertEqual(
            calendar.dateComponents([.day, .hour, .minute], from: nudge.fireDate),
            DateComponents(day: 24, hour: 21, minute: 10)
        )
    }

    func testRotatingCycleAlternatesAfterConfiguredPrimaryRun() {
        let calendar = calendar()
        let anchor = date(2026, 7, 20, 0, calendar: calendar)
        let schedule = WeeklyBedtimeSchedule(
            startSeconds: 21 * 3_600,
            bedSeconds: 23 * 3_600,
            activeWeekdays: Set(1...7),
            alternateScheduleEnabled: true,
            alternateWeekdays: [],
            alternateStartSeconds: 23 * 3_600,
            alternateBedSeconds: 2 * 3_600,
            alternatePattern: .rotatingCycle,
            rotationAnchorDate: anchor,
            rotationPrimaryDays: 4,
            rotationAlternateDays: 4
        )

        XCTAssertFalse(
            schedule.usesAlternateSchedule(
                on: date(2026, 7, 23, 12, calendar: calendar),
                calendar: calendar
            )
        )
        XCTAssertTrue(
            schedule.usesAlternateSchedule(
                on: date(2026, 7, 24, 12, calendar: calendar),
                calendar: calendar
            )
        )
        XCTAssertFalse(
            schedule.usesAlternateSchedule(
                on: date(2026, 7, 28, 12, calendar: calendar),
                calendar: calendar
            )
        )
    }

    func testRotatingCycleRepeatsCorrectlyBeforeAnchor() {
        let calendar = calendar()
        let anchor = date(2026, 7, 20, 0, calendar: calendar)
        let schedule = WeeklyBedtimeSchedule(
            startSeconds: 21 * 3_600,
            bedSeconds: 23 * 3_600,
            activeWeekdays: Set(1...7),
            alternateScheduleEnabled: true,
            alternateWeekdays: [],
            alternateStartSeconds: 23 * 3_600,
            alternateBedSeconds: 2 * 3_600,
            alternatePattern: .rotatingCycle,
            rotationAnchorDate: anchor,
            rotationPrimaryDays: 2,
            rotationAlternateDays: 2
        )

        XCTAssertTrue(
            schedule.usesAlternateSchedule(
                on: date(2026, 7, 19, 12, calendar: calendar),
                calendar: calendar
            )
        )
        XCTAssertFalse(
            schedule.usesAlternateSchedule(
                on: date(2026, 7, 17, 12, calendar: calendar),
                calendar: calendar
            )
        )
    }

    func testOneNightOverrideTakesPriorityOnAnInactiveNight() throws {
        let calendar = calendar()
        let tuesday = date(2026, 7, 21, 20, calendar: calendar)
        let schedule = WeeklyBedtimeSchedule(
            startSeconds: 21 * 3_600,
            bedSeconds: 23 * 3_600,
            activeWeekdays: [],
            alternateScheduleEnabled: false,
            alternateWeekdays: [],
            alternateStartSeconds: 0,
            alternateBedSeconds: 0,
            oneNightOverride: OneNightScheduleOverride(
                anchorDate: tuesday,
                startSeconds: 22 * 3_600,
                bedSeconds: 1 * 3_600
            )
        )

        let nudge = try XCTUnwrap(
            ScheduleCalculator(calendar: calendar).nextNudge(
                after: tuesday,
                interval: 10 * 60,
                schedule: schedule
            )
        )

        XCTAssertEqual(
            calendar.dateComponents([.day, .hour, .minute], from: nudge.fireDate),
            DateComponents(day: 21, hour: 22, minute: 10)
        )
    }

    func testProgressiveModeEscalatesAndResets() {
        var state = ProgressiveState(base: .shy, escalationThreshold: 2)

        state.recordNudge(progressive: true, nextThreshold: 3)
        XCTAssertEqual(state.current, .shy)
        state.recordNudge(progressive: true, nextThreshold: 3)
        XCTAssertEqual(state.current, .insistent)
        state.recordNudge(progressive: true, nextThreshold: 2)
        state.recordNudge(progressive: true, nextThreshold: 2)
        state.recordNudge(progressive: true, nextThreshold: 2)
        XCTAssertEqual(state.current, .zombie)

        state.reset(base: .shy, escalationThreshold: 2)
        XCTAssertEqual(state.current, .shy)
        XCTAssertEqual(state.nudgeCount, 0)
    }

    @MainActor
    func testRememberedSnoozeAndFinishTonightPreserveSchedule() throws {
        let defaults = makeIsolatedDefaults(prefix: "BeddyButler.EverydayTests")
        let settings = AppSettings(defaults: defaults)
        settings.completeOnboarding()
        settings.updateStartSeconds(21 * 3600)
        settings.updateBedSeconds(23 * 3600)
        settings.updateSnoozeMinutes(20)
        let now = date(2026, 7, 21, 22, calendar: .autoupdatingCurrent)
        let scheduler = ButlerTimer(
            settings: settings, audioPlayer: AudioPlayer(), now: { now },
            intervalProvider: { $0.lowerBound }, escalationProvider: { 2 })
        defer { scheduler.invalidateTimers() }
        scheduler.snooze()
        XCTAssertEqual(settings.mutedUntil, now.addingTimeInterval(20 * 60))
        scheduler.resumeNudges()
        scheduler.finishTonight()
        XCTAssertEqual(settings.mutedUntil, now.addingTimeInterval(60 * 60))
        XCTAssertEqual(settings.startSeconds, 21 * 3600)
        XCTAssertEqual(settings.bedSeconds, 23 * 3600)
        XCTAssertFalse(scheduler.visualNudgePending)
        XCTAssertTrue(scheduler.hasFinishedTonight)
        XCTAssertGreaterThan(try XCTUnwrap(scheduler.nextNudge), try XCTUnwrap(settings.finishedWindowEnd))
        scheduler.undoFinishTonight()
        XCTAssertFalse(scheduler.hasFinishedTonight)
        XCTAssertNil(settings.mutedUntil)
    }

    @MainActor
    func testVisualDeliveryUsesPersistentBadgeWithoutPlayingAudio() throws {
        let defaults = makeIsolatedDefaults(prefix: "BeddyButlerVisualTests")
        let settings = AppSettings(defaults: defaults)
        settings.completeOnboarding()
        settings.updateNudgeDelivery(.visual)
        let audioPlayer = RecordingAudioPlayer()
        settings.updateNotificationAlertsEnabled(true)
        let notifier = RecordingVisualNotifier()
        let scheduler = ButlerTimer(
            settings: settings,
            audioPlayer: audioPlayer,
            visualNotifier: notifier
        )
        defer {
            scheduler.invalidateTimers()
        }

        scheduler.deliverNudge()

        XCTAssertTrue(scheduler.visualNudgePending)
        XCTAssertEqual(scheduler.pendingVisualNudgeCount, 1)
        XCTAssertEqual(audioPlayer.playCount, 0)
        XCTAssertEqual(notifier.deliveries.count, 1)
        XCTAssertEqual(notifier.deliveries.first?.count, 1)
        XCTAssertNil(notifier.deliveries.first?.personality)
        XCTAssertTrue(scheduler.lastEvent.contains("Visual bedtime badge"))

        scheduler.acknowledgeVisualNudge()
        XCTAssertFalse(scheduler.visualNudgePending)
        XCTAssertEqual(notifier.clearCount, 1)
        XCTAssertEqual(scheduler.lastEvent, "Visual nudge acknowledged.")
    }

    @MainActor
    func testCombinedDeliveryPlaysAudioAndKeepsVisualBadge() throws {
        let defaults = makeIsolatedDefaults(prefix: "BeddyButlerBothTests")
        let settings = AppSettings(defaults: defaults)
        settings.completeOnboarding()
        settings.updateNudgeDelivery(.both)
        let audioPlayer = RecordingAudioPlayer()
        let scheduler = ButlerTimer(settings: settings, audioPlayer: audioPlayer)
        defer {
            scheduler.invalidateTimers()
        }

        scheduler.deliverNudge()
        scheduler.deliverNudge()

        XCTAssertEqual(audioPlayer.playCount, 2)
        XCTAssertTrue(scheduler.visualNudgePending)
        XCTAssertEqual(scheduler.pendingVisualNudgeCount, 2)
        XCTAssertTrue(scheduler.lastEvent.contains("Shy played"))
        XCTAssertTrue(scheduler.lastEvent.contains("Visual bedtime badge"))
    }

    @MainActor
    func testOverdueTimerDoesNotDeliverOutsideItsScheduledWindow() throws {
        let defaults = makeIsolatedDefaults(prefix: "BeddyButlerOverdueTimerTests")
        let settings = AppSettings(defaults: defaults)
        settings.completeOnboarding()
        settings.updateStartSeconds(21 * 3_600)
        settings.updateBedSeconds(23 * 3_600)
        let currentCalendar = Calendar.autoupdatingCurrent
        var currentDate = date(2026, 7, 21, 22, calendar: currentCalendar)
        let audioPlayer = RecordingAudioPlayer()
        let scheduler = ButlerTimer(
            settings: settings,
            audioPlayer: audioPlayer,
            now: { currentDate },
            intervalProvider: { $0.lowerBound },
            escalationProvider: { 2 }
        )
        defer {
            scheduler.invalidateTimers()
        }

        currentDate = date(2026, 7, 22, 12, calendar: currentCalendar)
        scheduler.handleTimerFire()

        XCTAssertEqual(audioPlayer.playCount, 0)
        XCTAssertGreaterThan(try XCTUnwrap(scheduler.nextNudge), currentDate)
    }

    @MainActor
    func testLateTimerFireInsideWindowDeliversOneNudgeThenReschedules() throws {
        let defaults = makeIsolatedDefaults(prefix: "BeddyButlerWakeTimerTests")
        let settings = AppSettings(defaults: defaults)
        settings.completeOnboarding()
        settings.updateStartSeconds(21 * 3_600)
        settings.updateBedSeconds(23 * 3_600)
        let currentCalendar = Calendar.autoupdatingCurrent
        var currentDate = date(2026, 7, 21, 22, calendar: currentCalendar)
        let audioPlayer = RecordingAudioPlayer()
        let scheduler = ButlerTimer(
            settings: settings,
            audioPlayer: audioPlayer,
            now: { currentDate },
            intervalProvider: { $0.lowerBound },
            escalationProvider: { 2 }
        )
        defer {
            scheduler.invalidateTimers()
        }

        currentDate = date(2026, 7, 21, 22, 45, calendar: currentCalendar)
        scheduler.handleTimerFire()

        XCTAssertEqual(audioPlayer.playCount, 1)
        XCTAssertEqual(
            try XCTUnwrap(scheduler.nextNudge),
            currentDate.addingTimeInterval(AppSettings.defaultFrequencyMinutes * 60)
        )
    }

    @MainActor
    func testBackwardClockCorrectionRecalculatesFromCorrectedWallTime() throws {
        let defaults = makeIsolatedDefaults(prefix: "BeddyButlerBackwardClockTests")
        let settings = AppSettings(defaults: defaults)
        settings.completeOnboarding()
        settings.updateStartSeconds(21 * 3_600)
        settings.updateBedSeconds(23 * 3_600)
        settings.updateFrequencyMinutes(10)
        let currentCalendar = Calendar.autoupdatingCurrent
        var currentDate = date(2026, 7, 21, 22, 30, calendar: currentCalendar)
        let scheduler = ButlerTimer(
            settings: settings,
            audioPlayer: AudioPlayer(),
            now: { currentDate },
            intervalProvider: { $0.lowerBound },
            escalationProvider: { 2 }
        )
        defer {
            scheduler.invalidateTimers()
        }
        let originalNudge = try XCTUnwrap(scheduler.nextNudge)

        currentDate = date(2026, 7, 21, 21, 45, calendar: currentCalendar)
        scheduler.recalculate()

        let correctedNudge = try XCTUnwrap(scheduler.nextNudge)
        XCTAssertEqual(correctedNudge, currentDate.addingTimeInterval(10 * 60))
        XCTAssertLessThan(correctedNudge, originalNudge)
    }

    @MainActor
    func testSnoozeResumesAtPromisedTimeInsideWindow() throws {
        let defaults = makeIsolatedDefaults(prefix: "BeddyButlerSnoozeTests")
        let settings = AppSettings(defaults: defaults)
        settings.completeOnboarding()
        settings.updateStartSeconds(21 * 3_600)
        settings.updateBedSeconds(23 * 3_600)
        settings.updateFrequencyMinutes(10)

        let currentCalendar = Calendar.autoupdatingCurrent
        let now = date(2026, 7, 21, 22, calendar: currentCalendar)
        let scheduler = ButlerTimer(
            settings: settings,
            audioPlayer: AudioPlayer(),
            now: { now },
            intervalProvider: { $0.lowerBound },
            escalationProvider: { 2 }
        )
        defer {
            scheduler.invalidateTimers()
        }

        XCTAssertTrue(scheduler.canSnooze)
        scheduler.snooze(minutes: 30)

        XCTAssertEqual(settings.mutedUntil, now.addingTimeInterval(30 * 60))
        XCTAssertEqual(scheduler.nextNudge, now.addingTimeInterval(30 * 60))
        XCTAssertEqual(scheduler.timer?.tolerance, 30)
        XCTAssertTrue(scheduler.lastEvent.hasPrefix("Snoozed until "))
    }

    @MainActor
    func testSnoozeOutsideWindowDoesNotChangeMuteState() throws {
        let defaults = makeIsolatedDefaults(prefix: "BeddyButlerSnoozeTests")
        let settings = AppSettings(defaults: defaults)
        settings.completeOnboarding()
        settings.updateStartSeconds(21 * 3_600)
        settings.updateBedSeconds(23 * 3_600)

        let currentCalendar = Calendar.autoupdatingCurrent
        let now = date(2026, 7, 21, 12, calendar: currentCalendar)
        let scheduler = ButlerTimer(
            settings: settings,
            audioPlayer: AudioPlayer(),
            now: { now },
            intervalProvider: { $0.lowerBound },
            escalationProvider: { 2 }
        )
        defer {
            scheduler.invalidateTimers()
        }

        XCTAssertFalse(scheduler.canSnooze)
        scheduler.snooze()

        XCTAssertNil(settings.mutedUntil)
        XCTAssertEqual(scheduler.lastEvent, "Snooze is available during your bedtime window.")
    }

    @MainActor
    func testSnoozeThatReachesBedtimePausesUntilTomorrow() throws {
        let defaults = makeIsolatedDefaults(prefix: "BeddyButlerSnoozeTests")
        let settings = AppSettings(defaults: defaults)
        settings.completeOnboarding()
        settings.updateStartSeconds(21 * 3_600)
        settings.updateBedSeconds(23 * 3_600)
        settings.updateFrequencyMinutes(10)

        let currentCalendar = Calendar.autoupdatingCurrent
        let now = date(2026, 7, 21, 22, 50, calendar: currentCalendar)
        let scheduler = ButlerTimer(
            settings: settings,
            audioPlayer: AudioPlayer(),
            now: { now },
            intervalProvider: { $0.lowerBound },
            escalationProvider: { 2 }
        )
        defer {
            scheduler.invalidateTimers()
        }

        scheduler.snooze(minutes: 30)

        let mutedUntil = try XCTUnwrap(settings.mutedUntil)
        XCTAssertEqual(
            currentCalendar.dateComponents([.day, .hour, .minute], from: mutedUntil),
            DateComponents(day: 21, hour: 23, minute: 0)
        )
        let nextNudge = try XCTUnwrap(scheduler.nextNudge)
        XCTAssertEqual(
            currentCalendar.dateComponents([.day, .hour, .minute], from: nextNudge),
            DateComponents(day: 22, hour: 21, minute: 10)
        )
        XCTAssertEqual(scheduler.lastEvent, "Snooze reaches bedtime, so nudges are paused for tonight.")
    }

    @MainActor
    func testFrequencyAndDeliveryEditsPreservePromisedSnoozeResume() throws {
        let defaults = makeIsolatedDefaults(prefix: "BeddyButlerSnoozeEditTests")
        let settings = AppSettings(defaults: defaults)
        settings.completeOnboarding()
        settings.updateStartSeconds(21 * 3_600)
        settings.updateBedSeconds(23 * 3_600)
        let currentCalendar = Calendar.autoupdatingCurrent
        let now = date(2026, 7, 21, 22, calendar: currentCalendar)
        let scheduler = ButlerTimer(
            settings: settings,
            audioPlayer: AudioPlayer(),
            now: { now },
            intervalProvider: { $0.lowerBound },
            escalationProvider: { 2 }
        )
        defer {
            scheduler.invalidateTimers()
        }

        scheduler.snooze(minutes: 30)
        settings.updateFrequencyMinutes(20)
        settings.updateNudgeDelivery(.visual)

        XCTAssertEqual(settings.mutedUntil, now.addingTimeInterval(30 * 60))
        XCTAssertEqual(scheduler.nextNudge, now.addingTimeInterval(30 * 60))
        XCTAssertEqual(scheduler.nextPersonality, settings.personality)
    }

    @MainActor
    func testDisablingCurrentNightWhileSnoozedMovesToNextActiveWindow() throws {
        let defaults = makeIsolatedDefaults(prefix: "BeddyButlerSnoozeNightEditTests")
        let settings = AppSettings(defaults: defaults)
        settings.completeOnboarding()
        settings.updateStartSeconds(21 * 3_600)
        settings.updateBedSeconds(23 * 3_600)
        settings.updateFrequencyMinutes(10)
        let currentCalendar = Calendar.autoupdatingCurrent
        let now = date(2026, 7, 21, 22, calendar: currentCalendar)
        let scheduler = ButlerTimer(
            settings: settings,
            audioPlayer: AudioPlayer(),
            now: { now },
            intervalProvider: { $0.lowerBound },
            escalationProvider: { 2 }
        )
        defer {
            scheduler.invalidateTimers()
        }

        scheduler.snooze(minutes: 30)
        settings.updateActiveWeekday(
            currentCalendar.component(.weekday, from: now),
            isActive: false
        )

        let nextNudge = try XCTUnwrap(scheduler.nextNudge)
        XCTAssertEqual(
            currentCalendar.dateComponents([.day, .hour, .minute], from: nextNudge),
            DateComponents(day: 22, hour: 21, minute: 10)
        )
        XCTAssertNil(settings.mutedUntil)
    }

    // MARK: - Scheduler integration

    @MainActor
    private func activatedSettings(
        _ label: String
    ) throws -> (settings: AppSettings, defaults: UserDefaults) {
        let defaults = makeIsolatedDefaults(prefix: "BeddyButler.\(label)")
        let settings = AppSettings(defaults: defaults)
        settings.completeOnboarding()
        settings.updateStartSeconds(21 * 3_600)
        settings.updateBedSeconds(23 * 3_600)
        return (settings, defaults)
    }

    @MainActor
    private func makeScheduler(
        _ settings: AppSettings,
        clock: TestClock,
        audio: RecordingAudioPlayer = RecordingAudioPlayer(),
        notifier: RecordingVisualNotifier? = nil,
        intervalProvider: @escaping (ClosedRange<TimeInterval>) -> TimeInterval = { $0.lowerBound }
    ) -> ButlerTimer {
        ButlerTimer(
            settings: settings,
            audioPlayer: audio,
            now: { clock.now },
            intervalProvider: intervalProvider,
            escalationProvider: { 2 },
            visualNotifier: notifier
        )
    }

    @MainActor
    func testPauseRequiresAWindowAndAcceptsAnOverrideOnAnInactiveNight() throws {
        let (settings, _) = try activatedSettings("PauseAvailability")
        let clock = TestClock(date(2026, 7, 21, 20, calendar: .autoupdatingCurrent))
        let scheduler = makeScheduler(settings, clock: clock)
        defer { scheduler.invalidateTimers() }

        XCTAssertTrue(scheduler.canPause)
        XCTAssertFalse(scheduler.canSnooze)
        settings.updateBedSeconds(settings.startSeconds)
        XCTAssertFalse(scheduler.canPause)
        settings.updateBedSeconds(23 * 3_600)
        for weekday in 1...7 { settings.updateActiveWeekday(weekday, isActive: false) }
        XCTAssertFalse(scheduler.canPause)

        settings.enableTonightOverride(on: clock.now)
        XCTAssertTrue(scheduler.canPause)
        scheduler.muteForCurrentWindow()
        XCTAssertTrue(settings.isMuted(at: clock.now))
        scheduler.resumeNudges()
        settings.clearTonightOverride()
        XCTAssertFalse(scheduler.canPause)
    }

    @MainActor
    func testProgressionPresentationRequiresRoomForAFirmerVoice() throws {
        let (settings, _) = try activatedSettings("ProgressionPresentation")
        settings.updateNudgeDelivery(.both)
        settings.updateProgressiveMode(true)
        settings.updateMaximumPersonality(.insistent)
        settings.updatePersonality(.shy)
        XCTAssertTrue(settings.canEscalateVoice)
        settings.updatePersonality(.insistent)
        XCTAssertFalse(settings.canEscalateVoice)
        settings.updatePersonality(.zombie)
        XCTAssertFalse(settings.canEscalateVoice)
        settings.updatePersonality(.shy)
        XCTAssertTrue(settings.canEscalateVoice)
        settings.updateNudgeDelivery(.visual)
        XCTAssertFalse(settings.canEscalateVoice)
        XCTAssertTrue(settings.progressiveMode)
    }

    @MainActor
    func testCrossingWindowBoundariesPublishWithoutRedrawingTheNudge() throws {
        let (settings, _) = try activatedSettings("Boundary")
        let calendar = Calendar.autoupdatingCurrent
        let clock = TestClock(date(2026, 7, 21, 20, calendar: calendar))
        var draws = 0
        let scheduler = makeScheduler(settings, clock: clock) { range in
            draws += 1
            return range.lowerBound
        }
        defer { scheduler.invalidateTimers() }
        var publishes = 0
        var posts = 0
        let publishSubscription = scheduler.objectWillChange.sink { publishes += 1 }
        let postSubscription = NotificationCenter.default
            .publisher(for: .beddyScheduleDidChange, object: scheduler)
            .sink { _ in posts += 1 }
        defer {
            publishSubscription.cancel()
            postSubscription.cancel()
        }
        let drawsAfterInit = draws
        let nudge = try XCTUnwrap(scheduler.nextNudge)

        XCTAssertEqual(scheduler.boundaryTimer?.fireDate, date(2026, 7, 21, 21, calendar: calendar))
        clock.now = date(2026, 7, 21, 21, calendar: calendar)
        scheduler.refreshTimeDependentState()
        XCTAssertTrue(scheduler.canSnooze)
        XCTAssertGreaterThan(publishes, 0)
        XCTAssertEqual(posts, 1)
        XCTAssertEqual(scheduler.boundaryTimer?.fireDate, date(2026, 7, 21, 23, calendar: calendar))

        clock.now = date(2026, 7, 21, 23, calendar: calendar)
        scheduler.refreshTimeDependentState()
        XCTAssertFalse(scheduler.canSnooze)
        XCTAssertEqual(posts, 2)
        XCTAssertEqual(scheduler.boundaryTimer?.fireDate, date(2026, 7, 22, 21, calendar: calendar))
        XCTAssertEqual(draws, drawsAfterInit)
        XCTAssertEqual(scheduler.nextNudge, nudge)
    }

    @MainActor
    func testBoundaryRefreshClearsAnEndedPause() throws {
        let (settings, _) = try activatedSettings("PauseBoundary")
        let calendar = Calendar.autoupdatingCurrent
        let clock = TestClock(date(2026, 7, 21, 22, calendar: calendar))
        let scheduler = makeScheduler(settings, clock: clock)
        defer { scheduler.invalidateTimers() }

        scheduler.snooze(minutes: 20)
        let mutedUntil = try XCTUnwrap(settings.mutedUntil)
        XCTAssertEqual(scheduler.boundaryTimer?.fireDate, mutedUntil)

        clock.now = mutedUntil
        scheduler.refreshTimeDependentState()
        XCTAssertNil(settings.mutedUntil)
        XCTAssertTrue(scheduler.canSnooze)
    }

    @MainActor
    func testStaleFinishTonightAfterBedtimePublishesAndDoesNotFinish() throws {
        let (settings, _) = try activatedSettings("StaleFinish")
        let calendar = Calendar.autoupdatingCurrent
        let clock = TestClock(date(2026, 7, 21, 22, calendar: calendar))
        let scheduler = makeScheduler(settings, clock: clock)
        defer { scheduler.invalidateTimers() }
        var publishes = 0
        let subscription = scheduler.objectWillChange.sink { publishes += 1 }
        defer { subscription.cancel() }

        clock.now = date(2026, 7, 21, 23, 5, calendar: calendar)
        scheduler.finishTonight()

        XCTAssertGreaterThan(publishes, 0)
        XCTAssertNil(settings.finishedWindowEnd)
        XCTAssertNil(settings.mutedUntil)
        XCTAssertFalse(scheduler.hasFinishedTonight)
    }

    @MainActor
    func testStaleUndoFinishTonightAfterBedtimeClearsExpiredFinishAndPublishes() throws {
        let (settings, _) = try activatedSettings("StaleUndoFinish")
        let calendar = Calendar.autoupdatingCurrent
        let clock = TestClock(date(2026, 7, 21, 22, calendar: calendar))
        let scheduler = makeScheduler(settings, clock: clock)
        defer { scheduler.invalidateTimers() }

        scheduler.finishTonight()
        XCTAssertTrue(scheduler.hasFinishedTonight)

        var posts = 0
        let subscription = NotificationCenter.default
            .publisher(for: .beddyScheduleDidChange, object: scheduler)
            .sink { _ in posts += 1 }
        defer { subscription.cancel() }

        clock.now = date(2026, 7, 21, 23, 5, calendar: calendar)
        scheduler.undoFinishTonight()

        XCTAssertNil(settings.finishedWindowEnd)
        XCTAssertNil(settings.mutedUntil)
        XCTAssertFalse(scheduler.hasFinishedTonight)
        XCTAssertEqual(posts, 1)
    }

    @MainActor
    func testUnrelatedChangesAndActivationKeepThePendingNudge() throws {
        let (settings, _) = try activatedSettings("Preserve")
        settings.updateFrequencyMinutes(10)
        let calendar = Calendar.autoupdatingCurrent
        let clock = TestClock(date(2026, 7, 21, 22, calendar: calendar))
        var draws = 0
        let scheduler = makeScheduler(settings, clock: clock) { range in
            draws += 1
            return range.lowerBound + Double(draws) * 17
        }
        defer { scheduler.invalidateTimers() }
        let original = try XCTUnwrap(scheduler.nextNudge)
        let drawsAfterInit = draws

        settings.updateVoiceVolume(0.35)
        settings.updatePrimaryScheduleName("Weeknights")
        clock.now = clock.now.addingTimeInterval(120)
        scheduler.recalculate(preservingPendingNudge: true)
        settings.updatePersonality(.insistent)

        XCTAssertEqual(scheduler.nextNudge, original)
        XCTAssertEqual(draws, drawsAfterInit)
        XCTAssertEqual(scheduler.nextPersonality, .insistent)
        XCTAssertEqual(scheduler.timer?.fireDate, original)
    }

    @MainActor
    func testScheduleAffectingChangesRedrawThePendingNudge() throws {
        let (settings, _) = try activatedSettings("Redraw")
        settings.updateFrequencyMinutes(10)
        let calendar = Calendar.autoupdatingCurrent
        let clock = TestClock(date(2026, 7, 21, 22, calendar: calendar))
        var draws = 0
        let scheduler = makeScheduler(settings, clock: clock) { range in
            draws += 1
            return range.lowerBound + Double(draws) * 17
        }
        defer { scheduler.invalidateTimers() }
        let original = try XCTUnwrap(scheduler.nextNudge)

        settings.updateFrequencyMinutes(2)
        let shorter = try XCTUnwrap(scheduler.nextNudge)
        XCTAssertLessThan(shorter, original)

        let drawsBeforeEdit = draws
        settings.updateStartSeconds(20 * 3_600)
        XCTAssertEqual(draws, drawsBeforeEdit + 1)
        XCTAssertNotEqual(scheduler.nextNudge, shorter)

        let drawsBeforeSleep = draws
        scheduler.invalidateTimers()
        scheduler.recalculate(preservingPendingNudge: true)
        XCTAssertEqual(draws, drawsBeforeSleep + 1)
        XCTAssertEqual(scheduler.timer?.isValid, true)
    }

    @MainActor
    func testResumeMidSnoozeRedrawsInsteadOfKeepingTheSnoozeEnd() throws {
        let (settings, _) = try activatedSettings("ResumeRedraw")
        let calendar = Calendar.autoupdatingCurrent
        let clock = TestClock(date(2026, 7, 21, 22, 50, calendar: calendar))
        let scheduler = makeScheduler(settings, clock: clock)
        defer { scheduler.invalidateTimers() }

        scheduler.snooze(minutes: 5)
        XCTAssertEqual(scheduler.nextNudge, clock.now.addingTimeInterval(5 * 60))
        scheduler.resumeNudges()

        // Without the snapshot check, the 22:55 snooze end would be kept as the next nudge.
        XCTAssertNil(settings.mutedUntil)
        XCTAssertEqual(scheduler.nextNudge, clock.now.addingTimeInterval(AppSettings.defaultFrequencyMinutes * 60))
    }

    @MainActor
    func testExpiredOneNightAdjustmentIsClearedWithoutANestedReschedule() throws {
        let (settings, _) = try activatedSettings("ExpiredOverride")
        let calendar = Calendar.autoupdatingCurrent
        settings.enableTonightOverride(on: date(2026, 7, 20, 20, calendar: calendar), calendar: calendar)
        XCTAssertNotNil(settings.tonightOverrideDate)
        let clock = TestClock(date(2026, 7, 21, 22, calendar: calendar))
        var draws = 0
        var posts = 0
        let subscription = NotificationCenter.default
            .publisher(for: .beddySettingsDidChange, object: settings)
            .sink { _ in posts += 1 }
        defer { subscription.cancel() }

        let scheduler = makeScheduler(settings, clock: clock) { range in
            draws += 1
            return range.lowerBound
        }
        defer { scheduler.invalidateTimers() }

        XCTAssertNil(settings.tonightOverrideDate)
        XCTAssertEqual(draws, 1)
        XCTAssertEqual(posts, 0)
        XCTAssertEqual(scheduler.timer?.fireDate, scheduler.nextNudge)
    }

    func testEqualBeginAndBedTimesHaveNoWindow() {
        let calendar = calendar()
        let now = date(2026, 7, 21, 20, calendar: calendar)
        XCTAssertNil(
            ScheduleCalculator(calendar: calendar).nextNudge(
                after: now,
                interval: 10 * 60,
                startSeconds: 22 * 3_600,
                bedSeconds: 22 * 3_600
            )
        )
    }

    @MainActor
    func testEqualBeginAndBedTimesScheduleNothing() throws {
        let (settings, _) = try activatedSettings("EqualTimes")
        settings.updateBedSeconds(21 * 3_600)
        let clock = TestClock(date(2026, 7, 21, 22, calendar: .autoupdatingCurrent))
        let scheduler = makeScheduler(settings, clock: clock)
        defer { scheduler.invalidateTimers() }

        XCTAssertNil(scheduler.nextNudge)
        XCTAssertNil(scheduler.timer)
        XCTAssertFalse(scheduler.canSnooze)
        XCTAssertEqual(scheduler.lastEvent, "No valid bedtime window is configured.")
    }

    func testWindowBeginningInsideSpringForwardGapStartsAtFirstValidInstant() throws {
        let london = calendar()
        let londonWindow = try XCTUnwrap(
            ScheduleCalculator(calendar: london).window(
                containingOrAfter: date(2026, 3, 29, 0, calendar: london),
                startSeconds: 1 * 3_600 + 30 * 60,
                bedSeconds: 2 * 3_600 + 15 * 60
            )
        )
        XCTAssertEqual(
            london.dateComponents([.day, .hour, .minute], from: londonWindow.start),
            DateComponents(day: 29, hour: 2, minute: 0)
        )
        XCTAssertEqual(
            london.dateComponents([.day, .hour, .minute], from: londonWindow.end),
            DateComponents(day: 29, hour: 2, minute: 15)
        )

        let santiago = calendar(timeZone: "America/Santiago")
        let beforeGap = date(2026, 9, 5, 23, calendar: santiago)
        let santiagoWindow = try XCTUnwrap(
            ScheduleCalculator(calendar: santiago).window(
                containingOrAfter: beforeGap,
                startSeconds: 30 * 60,
                bedSeconds: 1 * 3_600 + 30 * 60
            )
        )
        XCTAssertEqual(
            santiago.dateComponents([.day, .hour, .minute], from: santiagoWindow.start),
            DateComponents(day: 6, hour: 1, minute: 0)
        )
        XCTAssertEqual(santiagoWindow.duration, 30 * 60)

        // A window lying wholly inside the gap has no duration, so that night is skipped.
        let emptyWindow = try XCTUnwrap(
            ScheduleCalculator(calendar: santiago).window(
                containingOrAfter: beforeGap,
                startSeconds: 30 * 60,
                bedSeconds: 1 * 3_600
            )
        )
        XCTAssertEqual(santiago.component(.day, from: emptyWindow.start), 7)
    }

    @MainActor
    func testProgressiveCeilingBelowSelectedPersonalityDoesNotSoftenNudges() throws {
        let (settings, _) = try activatedSettings("Ceiling")
        settings.updatePersonality(.zombie)
        settings.updateMaximumPersonality(.shy)
        settings.updateProgressiveMode(true)
        let audio = RecordingAudioPlayer()
        let clock = TestClock(date(2026, 7, 21, 21, 5, calendar: .autoupdatingCurrent))
        let scheduler = makeScheduler(settings, clock: clock, audio: audio)
        defer { scheduler.invalidateTimers() }

        XCTAssertEqual(settings.effectiveMaximumPersonality, .zombie)
        XCTAssertEqual(scheduler.nextPersonality, .zombie)
        clock.now = try XCTUnwrap(scheduler.nextNudge)
        scheduler.handleTimerFire()
        XCTAssertEqual(audio.personalities, [.zombie])
    }

    @MainActor
    func testProgressiveEscalationStopsAtTheCeiling() throws {
        let (settings, _) = try activatedSettings("Escalation")
        settings.updateProgressiveMode(true)
        settings.updateMaximumPersonality(.insistent)
        let audio = RecordingAudioPlayer()
        let clock = TestClock(date(2026, 7, 21, 21, 5, calendar: .autoupdatingCurrent))
        let scheduler = makeScheduler(settings, clock: clock, audio: audio)
        defer { scheduler.invalidateTimers() }

        for _ in 0..<7 {
            clock.now = try XCTUnwrap(scheduler.nextNudge)
            scheduler.handleTimerFire()
        }

        XCTAssertEqual(audio.playCount, 7)
        XCTAssertEqual(Array(audio.personalities.prefix(2)), [.shy, .shy])
        XCTAssertTrue(audio.personalities.contains(.insistent))
        XCTAssertFalse(audio.personalities.contains(.zombie))
    }

    @MainActor
    func testProgressiveModeDoesNotEscalateVisualOnlyNudges() throws {
        let (settings, _) = try activatedSettings("VisualProgressive")
        settings.updateProgressiveMode(true)
        settings.updateNudgeDelivery(.visual)
        let clock = TestClock(date(2026, 7, 21, 21, 5, calendar: .autoupdatingCurrent))
        let scheduler = makeScheduler(settings, clock: clock)
        defer { scheduler.invalidateTimers() }

        for _ in 0..<4 {
            clock.now = try XCTUnwrap(scheduler.nextNudge)
            scheduler.handleTimerFire()
        }

        XCTAssertEqual(settings.pendingVisualNudgeCount, 4)
        XCTAssertEqual(scheduler.nextPersonality, .shy)
    }

    @MainActor
    func testPauseTonightInsideAndBeforeWindowEndsAtBedtime() throws {
        let calendar = Calendar.autoupdatingCurrent
        for hour in [22, 12] {
            let (settings, _) = try activatedSettings("PauseTonight")
            let notifier = RecordingVisualNotifier()
            let clock = TestClock(date(2026, 7, 21, hour, calendar: calendar))
            let scheduler = makeScheduler(settings, clock: clock, notifier: notifier)
            defer { scheduler.invalidateTimers() }

            scheduler.muteForCurrentWindow()

            XCTAssertEqual(settings.mutedUntil, date(2026, 7, 21, 23, calendar: calendar), "\(hour)")
            XCTAssertEqual(notifier.clearCount, 1, "\(hour)")
            XCTAssertFalse(scheduler.isSnoozed, "\(hour)")
            XCTAssertEqual(
                calendar.dateComponents([.day, .hour], from: try XCTUnwrap(scheduler.nextNudge)),
                DateComponents(day: 22, hour: 21),
                "\(hour)"
            )
        }
    }

    @MainActor
    func testSnoozeEndDeliversOneNudge() throws {
        let (settings, _) = try activatedSettings("SnoozeEnd")
        let audio = RecordingAudioPlayer()
        let clock = TestClock(date(2026, 7, 21, 22, calendar: .autoupdatingCurrent))
        let scheduler = makeScheduler(settings, clock: clock, audio: audio)
        defer { scheduler.invalidateTimers() }

        scheduler.snooze(minutes: 20)
        clock.now = try XCTUnwrap(settings.mutedUntil)
        scheduler.handleTimerFire()

        XCTAssertEqual(audio.playCount, 1)
        XCTAssertNil(settings.mutedUntil)
        XCTAssertGreaterThan(try XCTUnwrap(scheduler.nextNudge), clock.now)
    }

    @MainActor
    func testWhileSnoozedTheUserCanFinishOrPauseTonight() throws {
        let calendar = Calendar.autoupdatingCurrent
        let (settings, _) = try activatedSettings("SnoozedActions")
        let clock = TestClock(date(2026, 7, 21, 22, calendar: calendar))
        let scheduler = makeScheduler(settings, clock: clock)
        defer { scheduler.invalidateTimers() }

        scheduler.snooze(minutes: 20)
        XCTAssertTrue(scheduler.isSnoozed)
        XCTAssertFalse(scheduler.canSnooze)
        scheduler.finishTonight()
        XCTAssertTrue(scheduler.hasFinishedTonight)
        XCTAssertEqual(settings.mutedUntil, date(2026, 7, 21, 23, calendar: calendar))
        XCTAssertFalse(scheduler.isSnoozed)

        scheduler.undoFinishTonight()
        scheduler.snooze(minutes: 20)
        scheduler.muteForCurrentWindow()
        XCTAssertEqual(settings.mutedUntil, date(2026, 7, 21, 23, calendar: calendar))
        XCTAssertFalse(scheduler.isSnoozed)
    }

    @MainActor
    func testSnoozeClampedToBedtimeCountsAsPausedNotSnoozed() throws {
        let (settings, _) = try activatedSettings("ClampedSnooze")
        let clock = TestClock(date(2026, 7, 21, 22, 50, calendar: .autoupdatingCurrent))
        let scheduler = makeScheduler(settings, clock: clock)
        defer { scheduler.invalidateTimers() }

        scheduler.snooze(minutes: 30)

        XCTAssertTrue(settings.isMuted(at: clock.now))
        XCTAssertFalse(scheduler.isSnoozed)
    }

    @MainActor
    func testStaleSnoozeDoesNotShortenAPause() throws {
        let calendar = Calendar.autoupdatingCurrent
        let (settings, _) = try activatedSettings("StaleSnooze")
        let clock = TestClock(date(2026, 7, 21, 22, calendar: calendar))
        let scheduler = makeScheduler(settings, clock: clock)
        defer { scheduler.invalidateTimers() }

        scheduler.muteForCurrentWindow()
        scheduler.snooze(minutes: 10)

        XCTAssertEqual(settings.mutedUntil, date(2026, 7, 21, 23, calendar: calendar))
        XCTAssertEqual(scheduler.lastEvent, "Nudges are paused for this bedtime window.")
    }

    @MainActor
    func testAfterMidnightEditKeepsTheLogicalNightAndFollowingEvening() throws {
        let cal = Calendar.autoupdatingCurrent
        let now = date(2026, 12, 15, 0, 30, calendar: cal)
        for openedEarlier in [false, true] {
            let (settings, defaults) = try activatedSettings("AfterMidnightEdit")
            settings.updateStartSeconds(23 * 3600)
            settings.updateBedSeconds(3600)
            let opened = openedEarlier ? date(2026, 12, 14, 23, 30, calendar: cal) : now
            settings.enableTonightOverride(on: opened)
            let scheduler = makeScheduler(settings, clock: TestClock(now)) { _ in 600 }
            defer { scheduler.invalidateTimers() }
            if openedEarlier {
                settings.updateTonightOverrideBedSeconds(7200)
                settings.updateTonightOverrideStartSeconds(40 * 60, at: now)
            } else {
                settings.updateTonightOverrideStartSeconds(40 * 60)
                settings.updateTonightOverrideBedSeconds(7200)
            }
            XCTAssertEqual(scheduler.nextNudge, date(2026, 12, 15, 0, 50, calendar: cal))
            let saved = AppSettings(defaults: defaults)
            let schedule = saved.weeklySchedule
            let end = date(2026, 12, 15, 2, calendar: cal)
            XCTAssertEqual(saved.tonightOverrideExpiryDate(), end)
            let popover = try XCTUnwrap(
                TonightPopoverView.schedulePresentation(
                    at: now, hasFinishedTonight: false, finishedWindowEnd: nil, schedule: schedule,
                    primaryName: "Regular", alternateName: "Alternate"))
            XCTAssertEqual(popover.name, "Tonight’s adjustment")
            XCTAssertEqual(popover.window.start, date(2026, 12, 15, 0, 40, calendar: cal))
            XCTAssertEqual(popover.window.end, end)
            let following = ScheduleCalculator().window(containingOrAfter: end, schedule: schedule)
            XCTAssertEqual(following?.start, date(2026, 12, 15, 23, calendar: cal))
            saved.clearExpiredTonightOverride(at: end)
            XCTAssertNil(saved.tonightOverrideDate)
        }
    }

    @MainActor
    func testOvernightPreviewBeginsWithActiveAdjustmentThenTodaysRegularNight() throws {
        let cal = Calendar.autoupdatingCurrent
        let now = date(2026, 12, 15, 0, 30, calendar: cal)
        let (settings, _) = try activatedSettings("OvernightPreview")
        settings.updateStartSeconds(23 * 3600)
        settings.updateBedSeconds(3600)
        settings.enableTonightOverride(on: now)
        settings.updateTonightOverrideBedSeconds(7200)
        let rows = (0..<7).map {
            PreferencesView.scheduleDayPreview(
                offset: $0, referenceDate: now, schedule: settings.weeklySchedule,
                primaryName: "Regular", alternateName: "Alternate", locale: Locale(identifier: "en_GB"))
        }
        XCTAssertEqual(rows[0].selection, .oneNightOverride)
        XCTAssertEqual(rows[0].compactRangeText, "23:00 → 02:00 +1d")
        XCTAssertEqual(rows[1].selection, .primary)
        XCTAssertEqual(rows[1].dayLabel, LocalizedScheduleText.shortDay(now, locale: Locale(identifier: "en_GB")))
        XCTAssertEqual(Set(rows.map(\.dayLabel)).count, 7)
    }

    func testNudgeContinuesThroughOverlappingWindows() throws {
        let cal = Calendar.autoupdatingCurrent
        let schedule = WeeklyBedtimeSchedule(
            startSeconds: 22 * 3600, bedSeconds: 10 * 3600, activeWeekdays: [2, 3, 4],
            alternateScheduleEnabled: true, alternateWeekdays: [3],
            alternateStartSeconds: 8 * 3600, alternateBedSeconds: 12 * 3600)
        let next = ScheduleCalculator(calendar: cal).nextNudge(
            after: date(2026, 12, 15, 9, 50, calendar: cal), interval: 15 * 60, schedule: schedule)
        XCTAssertEqual(next?.fireDate, date(2026, 12, 15, 10, 5, calendar: cal))
        XCTAssertEqual(next?.window.end, date(2026, 12, 15, 12, calendar: cal))
    }

    @MainActor
    func testWholeWindowMuteTracksItsOwnNightAndClearsWhenRemoved() throws {
        let cal = Calendar.autoupdatingCurrent
        let (settings, defaults) = try activatedSettings("MovedPause")
        let clock = TestClock(date(2026, 12, 14, 20, calendar: cal))
        let scheduler = makeScheduler(settings, clock: clock)
        defer { scheduler.invalidateTimers() }
        scheduler.muteForCurrentWindow()
        settings.updateStartSeconds(23 * 3600 + 15 * 60)
        settings.updateBedSeconds(30 * 60)
        XCTAssertEqual(settings.mutedUntil, date(2026, 12, 15, 0, 30, calendar: cal))
        XCTAssertGreaterThan(try XCTUnwrap(scheduler.nextNudge), date(2026, 12, 15, 23, calendar: cal))
        settings.updateActiveWeekday(2, isActive: false)
        XCTAssertNil(settings.mutedUntil)
        XCTAssertNil(AppSettings(defaults: defaults).mutedUntil)
    }

    @MainActor
    func testFinishExpiresWhenBedtimeMovesIntoPastAndPreviewsRespectDelivery() throws {
        let cal = Calendar.autoupdatingCurrent
        let (settings, defaults) = try activatedSettings("MovedFinish")
        let clock = TestClock(date(2026, 12, 14, 22, calendar: cal))
        let audio = RecordingAudioPlayer()
        let scheduler = makeScheduler(settings, clock: clock, audio: audio)
        defer { scheduler.invalidateTimers() }
        scheduler.snooze(minutes: 15)
        let snoozedAt = clock.now
        clock.now = snoozedAt.addingTimeInterval(900)
        XCTAssertEqual(scheduler.eveningState(at: snoozedAt), .snoozed(until: clock.now))
        clock.now = snoozedAt
        XCTAssertEqual(
            scheduler.eveningState(at: clock.now.addingTimeInterval(900)),
            .scheduled(nextNudge: try XCTUnwrap(scheduler.nextNudge), personality: .shy))
        scheduler.finishTonight()
        XCTAssertTrue(scheduler.hasFinishedTonight)
        if case .finishedTonight = scheduler.eveningState(at: clock.now.addingTimeInterval(3600)) {
            XCTFail("Finish must expire at the supplied reference time")
        }
        for mode in NudgeDelivery.allCases {
            settings.updateNudgeDelivery(mode)
            XCTAssertEqual(scheduler.previewDelivery, mode.includesSound ? .sound : nil)
            scheduler.previewSelectedNudge()
            XCTAssertFalse(scheduler.visualNudgePending)
        }
        XCTAssertEqual(audio.playCount, 2)
        settings.updateBedSeconds(21 * 3600 + 45 * 60)
        XCTAssertFalse(scheduler.hasFinishedTonight)
        XCTAssertNil(settings.mutedUntil)
        XCTAssertNil(AppSettings(defaults: defaults).finishedWindowEnd)
    }

    @MainActor
    func testFinishAndPauseFollowALaterBedtime() throws {
        let calendar = Calendar.autoupdatingCurrent
        for finishes in [true, false] {
            let (settings, defaults) = try activatedSettings("WidenedWindow")
            let clock = TestClock(date(2026, 7, 21, 22, calendar: calendar))
            let scheduler = makeScheduler(settings, clock: clock)
            defer { scheduler.invalidateTimers() }

            if finishes {
                scheduler.finishTonight()
            } else {
                scheduler.muteForCurrentWindow()
            }
            settings.updateBedSeconds(0)

            let midnight = date(2026, 7, 22, 0, calendar: calendar)
            XCTAssertEqual(settings.mutedUntil, midnight, "finish: \(finishes)")
            XCTAssertEqual(scheduler.hasFinishedTonight, finishes)
            XCTAssertEqual(
                calendar.dateComponents([.day, .hour], from: try XCTUnwrap(scheduler.nextNudge)),
                DateComponents(day: 22, hour: 21),
                "finish: \(finishes)"
            )
            XCTAssertEqual(AppSettings(defaults: defaults).mutedUntil, midnight)
        }
    }

    @MainActor
    func testFinishAndPauseFollowAnEarlierBedtime() throws {
        let calendar = Calendar.autoupdatingCurrent
        for finishes in [true, false] {
            let (settings, defaults) = try activatedSettings("ShortenedWindow")
            let clock = TestClock(date(2026, 7, 21, 21, 30, calendar: calendar))
            let scheduler = makeScheduler(settings, clock: clock)
            defer { scheduler.invalidateTimers() }

            if finishes {
                scheduler.finishTonight()
            } else {
                scheduler.muteForCurrentWindow()
            }
            settings.updateBedSeconds(22 * 3_600 + 30 * 60)

            let earlierBedtime = date(2026, 7, 21, 22, 30, calendar: calendar)
            XCTAssertEqual(settings.mutedUntil, earlierBedtime, "finish: \(finishes)")
            XCTAssertEqual(scheduler.hasFinishedTonight, finishes)
            XCTAssertFalse(scheduler.isSnoozed, "finish: \(finishes)")
            XCTAssertEqual(
                calendar.dateComponents([.day, .hour], from: try XCTUnwrap(scheduler.nextNudge)),
                DateComponents(day: 22, hour: 21),
                "finish: \(finishes)"
            )
            XCTAssertEqual(AppSettings(defaults: defaults).mutedUntil, earlierBedtime)
        }
    }

    @MainActor
    func testShortSnoozeDoesNotFollowALaterBedtime() throws {
        let (settings, _) = try activatedSettings("SnoozeWidened")
        let clock = TestClock(date(2026, 7, 21, 22, calendar: .autoupdatingCurrent))
        let scheduler = makeScheduler(settings, clock: clock)
        defer { scheduler.invalidateTimers() }

        scheduler.snooze(minutes: 20)
        settings.updateBedSeconds(0)

        XCTAssertEqual(settings.mutedUntil, clock.now.addingTimeInterval(20 * 60))
        XCTAssertEqual(scheduler.nextNudge, clock.now.addingTimeInterval(20 * 60))
    }

    @MainActor
    func testResumeAfterFinishingRestoresSetAsideBadges() throws {
        let (settings, _) = try activatedSettings("ResumeFinished")
        settings.updateNudgeDelivery(.visual)
        let clock = TestClock(date(2026, 7, 21, 22, calendar: .autoupdatingCurrent))
        let scheduler = makeScheduler(settings, clock: clock)
        defer { scheduler.invalidateTimers() }
        scheduler.deliverNudge()
        scheduler.deliverNudge()

        scheduler.finishTonight()
        XCTAssertEqual(scheduler.pendingVisualNudgeCount, 0)
        scheduler.resumeNudges()

        XCTAssertEqual(scheduler.pendingVisualNudgeCount, 2)
        XCTAssertFalse(scheduler.hasFinishedTonight)
        XCTAssertNil(settings.mutedUntil)
    }

    @MainActor
    func testVisualPreviewShowsOneBadgeAndNoneAfterFinishing() throws {
        let (settings, _) = try activatedSettings("Preview")
        settings.updateNudgeDelivery(.visual)
        let clock = TestClock(date(2026, 7, 21, 22, calendar: .autoupdatingCurrent))
        let scheduler = makeScheduler(settings, clock: clock)
        defer { scheduler.invalidateTimers() }

        scheduler.previewSelectedNudge()
        scheduler.previewSelectedNudge()
        XCTAssertEqual(scheduler.pendingVisualNudgeCount, 1)

        scheduler.acknowledgeVisualNudge()
        scheduler.finishTonight()
        scheduler.previewSelectedNudge()
        XCTAssertEqual(scheduler.pendingVisualNudgeCount, 0)
        XCTAssertEqual(scheduler.lastEvent, "Good night.")
    }

    @MainActor
    func testStatusMessagesNeverExposeClipFileNames() throws {
        let (settings, _) = try activatedSettings("ClipNames")
        settings.updateNudgeDelivery(.both)
        let clock = TestClock(date(2026, 7, 21, 22, calendar: .autoupdatingCurrent))
        let scheduler = makeScheduler(settings, clock: clock)
        defer { scheduler.invalidateTimers() }

        scheduler.previewNudge(.insistent)
        XCTAssertTrue(scheduler.lastEvent.hasPrefix("Previewed an Insistent reminder."))
        assertNoClipFileName(in: scheduler.lastEvent)

        scheduler.deliverNudge()
        XCTAssertTrue(scheduler.lastEvent.hasPrefix("Shy played at "))
        assertNoClipFileName(in: scheduler.lastEvent)
    }

    private func assertNoClipFileName(in message: String, line: UInt = #line) {
        for fragment in [".mp3", "20151210", "Nell Watson", "18tuned"] {
            XCTAssertFalse(message.contains(fragment), "\(message) leaks \(fragment)", line: line)
        }
    }

    func testPlaybackErrorsDoNotNameTheClipFile() {
        let clip = URL(fileURLWithPath: "/tmp/20151210 - Nell Watson - Shy.18tuned.mp3")
        let errors: [AudioPlayerError] = [
            .playbackRefused(clip),
            .playbackFailed(clip, CocoaError(.fileReadCorruptFile)),
        ]
        for error in errors {
            let description = error.localizedDescription
            XCTAssertFalse(description.contains("20151210"), description)
            XCTAssertFalse(description.contains(".mp3"), description)
        }
    }

    @MainActor
    func testQuietingActionsStopAClipThatIsStillPlaying() throws {
        let (settings, _) = try activatedSettings("StopAudio")
        settings.updateNudgeDelivery(.both)
        let audio = RecordingAudioPlayer()
        let clock = TestClock(date(2026, 7, 21, 21, 30, calendar: .autoupdatingCurrent))
        let scheduler = makeScheduler(settings, clock: clock, audio: audio)
        defer { scheduler.invalidateTimers() }

        scheduler.deliverNudge()
        scheduler.acknowledgeVisualNudge()
        XCTAssertEqual(audio.stopCount, 1)

        scheduler.snooze(minutes: 10)
        XCTAssertEqual(audio.stopCount, 2)
        scheduler.resumeNudges()
        XCTAssertEqual(audio.stopCount, 2, "Resuming must not stop audio")

        scheduler.snooze(minutes: 120)  // Reaches bedtime, so it pauses the window.
        XCTAssertEqual(audio.stopCount, 3)
        scheduler.resumeNudges()

        scheduler.muteForCurrentWindow()
        XCTAssertEqual(audio.stopCount, 4)
        scheduler.resumeNudges()

        scheduler.finishTonight()
        XCTAssertEqual(audio.stopCount, 5)
        scheduler.undoFinishTonight()
        scheduler.previewSelectedNudge()
        XCTAssertEqual(audio.stopCount, 5, "Undo and preview must not stop audio")
    }

    @MainActor
    func testWakeInsideWindowRecalculatesWithoutCatchingUp() throws {
        let (settings, _) = try activatedSettings("Wake")
        let audio = RecordingAudioPlayer()
        let clock = TestClock(date(2026, 7, 21, 20, calendar: .autoupdatingCurrent))
        let scheduler = makeScheduler(settings, clock: clock, audio: audio)
        defer { scheduler.invalidateTimers() }

        scheduler.invalidateTimers()  // The Mac sleeps through the first nudge.
        clock.now = date(2026, 7, 21, 22, 45, calendar: .autoupdatingCurrent)
        scheduler.recalculate()  // What systemDidWake does.

        XCTAssertEqual(audio.playCount, 0)
        XCTAssertGreaterThan(try XCTUnwrap(scheduler.nextNudge), clock.now)
        XCTAssertEqual(scheduler.timer?.isValid, true)
    }

    @MainActor
    func testTimerToleranceStaysInsideBedtimeWindow() throws {
        let (settings, _) = try activatedSettings("ToleranceClamp")
        settings.updateFrequencyMinutes(1)
        let calendar = Calendar.autoupdatingCurrent
        // 22:58:55 with a 1-minute interval fires at 22:59:55, leaving 5 seconds before 23:00:00.
        let now = date(2026, 7, 21, 22, 58, calendar: calendar).addingTimeInterval(55)
        let clock = TestClock(now)
        let scheduler = makeScheduler(settings, clock: clock)
        defer { scheduler.invalidateTimers() }

        let timer = try XCTUnwrap(scheduler.timer)
        XCTAssertLessThanOrEqual(timer.tolerance, 4.0)
        XCTAssertGreaterThanOrEqual(timer.tolerance, 0)
    }

    @MainActor
    func testBoundaryRefreshClearsExpiredTonightOverrideAndSchedulesExpiry() throws {
        let (settings, _) = try activatedSettings("OverrideBoundary")
        let calendar = Calendar.autoupdatingCurrent
        let evening = date(2026, 7, 21, 20, calendar: calendar)
        settings.enableTonightOverride(on: evening, calendar: calendar)
        settings.updateTonightOverrideStartSeconds(20 * 3_600 + 30 * 60)
        settings.updateTonightOverrideBedSeconds(21 * 3_600)

        let clock = TestClock(date(2026, 7, 21, 20, 45, calendar: calendar))
        let scheduler = makeScheduler(settings, clock: clock)
        defer { scheduler.invalidateTimers() }

        XCTAssertNotNil(settings.tonightOverrideDate)
        XCTAssertEqual(scheduler.boundaryTimer?.fireDate, date(2026, 7, 21, 21, calendar: calendar))

        // After the day rolls past the override anchor, boundary refresh clears it.
        let afterExpiry = try XCTUnwrap(settings.tonightOverrideExpiryDate(calendar: calendar))
        clock.now = afterExpiry.addingTimeInterval(1)
        scheduler.refreshTimeDependentState()
        XCTAssertNil(settings.tonightOverrideDate)
    }

    @MainActor
    func testExpiredPausePreservesScheduledNextNightNudgeOnRecalculate() throws {
        let (settings, _) = try activatedSettings("ExpiredPausePreserve")
        let calendar = Calendar.autoupdatingCurrent
        let clock = TestClock(date(2026, 7, 21, 22, calendar: calendar))
        var draws = 0
        let scheduler = makeScheduler(settings, clock: clock) { range in
            draws += 1
            return range.lowerBound + Double(draws) * 19
        }
        defer { scheduler.invalidateTimers() }

        scheduler.muteForCurrentWindow()
        let nextNightNudge = try XCTUnwrap(scheduler.nextNudge)
        let drawsAfterMute = draws

        clock.now = date(2026, 7, 21, 23, 5, calendar: calendar)
        scheduler.refreshTimeDependentState()
        XCTAssertNil(settings.mutedUntil)

        scheduler.recalculate(preservingPendingNudge: true)
        XCTAssertEqual(scheduler.nextNudge, nextNightNudge)
        XCTAssertEqual(draws, drawsAfterMute)
    }

    @MainActor
    func testMuteWithNoConfiguredWindowPostsScheduleDidChange() throws {
        let (settings, _) = try activatedSettings("MuteNoWindowPost")
        for day in 1...7 {
            settings.updateActiveWeekday(day, isActive: false)
        }
        let clock = TestClock(date(2026, 7, 21, 22, calendar: .autoupdatingCurrent))
        let scheduler = makeScheduler(settings, clock: clock)
        defer { scheduler.invalidateTimers() }

        var posts = 0
        let subscription = NotificationCenter.default
            .publisher(for: .beddyScheduleDidChange, object: scheduler)
            .sink { _ in posts += 1 }
        defer { subscription.cancel() }

        scheduler.muteForCurrentWindow()
        XCTAssertEqual(scheduler.lastEvent, "No bedtime window is available to mute.")
        XCTAssertEqual(posts, 1)
    }

    @MainActor
    func testVolumeChangeUpdatesActiveAudioPlaybackLive() throws {
        let (settings, _) = try activatedSettings("LiveVolumeUpdate")
        let audio = RecordingAudioPlayer()
        let clock = TestClock(date(2026, 7, 21, 20, calendar: .autoupdatingCurrent))
        let scheduler = makeScheduler(settings, clock: clock, audio: audio)
        defer { scheduler.invalidateTimers() }

        settings.updateVoiceVolume(0.35)
        XCTAssertEqual(audio.updatedVolumes.last ?? -1, 0.35, accuracy: 0.0001)
    }

    @MainActor
    func testMuteForCurrentWindowDoesNotOverwriteFinishedTonightOrSavedBadges() throws {
        let (settings, _) = try activatedSettings("MutePreservesFinish")
        settings.updateNudgeDelivery(.both)
        let calendar = Calendar.autoupdatingCurrent
        let clock = TestClock(date(2026, 7, 21, 22, calendar: calendar))
        let scheduler = makeScheduler(settings, clock: clock)
        defer { scheduler.invalidateTimers() }

        scheduler.deliverNudge()
        XCTAssertEqual(scheduler.pendingVisualNudgeCount, 1)

        scheduler.finishTonight()
        XCTAssertTrue(scheduler.hasFinishedTonight)
        XCTAssertEqual(scheduler.pendingVisualNudgeCount, 0)

        // A stale notification's "Pause Tonight" action must not overwrite "Good night."
        scheduler.muteForCurrentWindow()
        XCTAssertTrue(scheduler.hasFinishedTonight)
        XCTAssertEqual(scheduler.lastEvent, "Good night.")

        scheduler.undoFinishTonight()
        XCTAssertFalse(scheduler.hasFinishedTonight)
        XCTAssertEqual(scheduler.pendingVisualNudgeCount, 1)
    }

    @MainActor
    func testResumeNudgesAfterPauseExpiredRefreshesWithoutStaleReceipt() throws {
        let (settings, _) = try activatedSettings("ResumeExpiredMute")
        let calendar = Calendar.autoupdatingCurrent
        let clock = TestClock(date(2026, 7, 21, 22, calendar: calendar))
        let scheduler = makeScheduler(settings, clock: clock)
        defer { scheduler.invalidateTimers() }

        scheduler.muteForCurrentWindow()
        clock.now = date(2026, 7, 21, 23, 5, calendar: calendar)
        scheduler.resumeNudges()

        XCTAssertNil(settings.mutedUntil)
        XCTAssertNotEqual(scheduler.lastEvent, "Nudges resumed.")
    }

    @MainActor
    func testResetAfterDefaultsRestoreSetsCleanStatusReceipt() throws {
        let (settings, _) = try activatedSettings("DefaultsRestoreReceipt")
        let clock = TestClock(date(2026, 7, 21, 20, calendar: .autoupdatingCurrent))
        let scheduler = makeScheduler(settings, clock: clock)
        defer { scheduler.invalidateTimers() }

        settings.restoreRecommendedDefaults()
        scheduler.resetAfterDefaultsRestore()

        XCTAssertEqual(scheduler.lastEvent, "Recommended defaults restored.")
        XCTAssertNotNil(scheduler.nextNudge)
    }

    @MainActor
    func testEveningStateClassifiesEveryProductStateDeterministically() throws {
        let defaults = makeIsolatedDefaults(prefix: "BeddyButler.EveningState")
        let settings = AppSettings(defaults: defaults)
        let calendar = Calendar.autoupdatingCurrent
        let clock = TestClock(date(2026, 7, 21, 22, calendar: calendar))
        let scheduler = makeScheduler(settings, clock: clock)
        defer { scheduler.invalidateTimers() }

        // 1. Fresh install awaits setup.
        XCTAssertEqual(scheduler.eveningState, .awaitingSetup)

        // 2. Previewing a visual badge during onboarding surfaces waiting state cleanly.
        settings.updateNudgeDelivery(.visual)
        scheduler.previewSelectedNudge()
        XCTAssertEqual(
            scheduler.eveningState,
            .visualNudgeWaiting(count: 1, nextNudge: nil, mutedUntil: nil, isSnoozed: false)
        )
        scheduler.acknowledgeVisualNudge()
        XCTAssertEqual(scheduler.eveningState, .awaitingSetup)

        // 3. Activating schedules the evening.
        settings.completeOnboarding()
        guard case .scheduled(let scheduledNudge, let personality) = scheduler.eveningState else {
            return XCTFail("Expected .scheduled, got \(scheduler.eveningState)")
        }
        XCTAssertEqual(personality, .shy)
        XCTAssertGreaterThan(scheduledNudge, clock.now)

        // 4. Short snooze inside the window classifies as .snoozed (not .paused).
        scheduler.snooze(minutes: 15)
        XCTAssertEqual(scheduler.eveningState, .snoozed(until: clock.now.addingTimeInterval(15 * 60)))

        // 5. Waiting visual badge while snoozed preserves isSnoozed = true.
        scheduler.previewSelectedNudge()
        XCTAssertEqual(
            scheduler.eveningState,
            .visualNudgeWaiting(
                count: 1,
                nextNudge: clock.now.addingTimeInterval(15 * 60),
                mutedUntil: clock.now.addingTimeInterval(15 * 60),
                isSnoozed: true
            )
        )
        scheduler.acknowledgeVisualNudge()

        // 6. Whole-window pause classifies as .paused.
        scheduler.muteForCurrentWindow()
        XCTAssertEqual(scheduler.eveningState, .paused(until: date(2026, 7, 21, 23, calendar: calendar)))

        // 7. Finishing tonight classifies as .finishedTonight.
        scheduler.resumeNudges()
        scheduler.finishTonight()
        guard case .finishedTonight(let tomorrowNudge) = scheduler.eveningState else {
            return XCTFail("Expected .finishedTonight, got \(scheduler.eveningState)")
        }
        XCTAssertNotNil(tomorrowNudge)

        // 8. Disabling all active nights classifies as .noSchedule.
        scheduler.undoFinishTonight()
        for day in 1...7 {
            settings.updateActiveWeekday(day, isActive: false)
        }
        XCTAssertEqual(scheduler.eveningState, .noSchedule)
    }

    @MainActor
    func testPreMidnightEditToPostMidnightOverrideResolvesToTonightInBothOrders() throws {
        let cal = Calendar.autoupdatingCurrent
        let mon2330 = date(2026, 12, 14, 23, 30, calendar: cal)
        for bedFirst in [false, true] {
            let (settings, defaults) = try activatedSettings("PreMidnightToPostMidnight")
            settings.updateStartSeconds(23 * 3_600)
            settings.updateBedSeconds(3_600)
            let scheduler = makeScheduler(settings, clock: TestClock(mon2330)) { _ in 600 }
            defer { scheduler.invalidateTimers() }

            settings.enableTonightOverride(on: mon2330, calendar: cal)
            if bedFirst {
                settings.updateTonightOverrideBedSeconds(2 * 3_600, at: mon2330)
                settings.updateTonightOverrideStartSeconds(40 * 60, at: mon2330)
            } else {
                settings.updateTonightOverrideStartSeconds(40 * 60, at: mon2330)
                settings.updateTonightOverrideBedSeconds(2 * 3_600, at: mon2330)
            }

            let window = try XCTUnwrap(
                ScheduleCalculator(calendar: cal).window(containingOrAfter: mon2330, schedule: settings.weeklySchedule)
            )
            XCTAssertEqual(window.start, date(2026, 12, 15, 0, 40, calendar: cal))
            XCTAssertEqual(window.end, date(2026, 12, 15, 2, 0, calendar: cal))
            XCTAssertEqual(scheduler.nextNudge, date(2026, 12, 15, 0, 50, calendar: cal))
            XCTAssertEqual(AppSettings(defaults: defaults).weeklySchedule.oneNightOverride?.startsNextDay, true)
        }
    }

    @MainActor
    func testPostMidnightOverrideSurvivesMidEditEqualTimesAndDoesNotShiftEveningHoursToNextNight() throws {
        let cal = Calendar.autoupdatingCurrent
        let tue0030 = date(2026, 12, 15, 0, 30, calendar: cal)
        let tue0115 = date(2026, 12, 15, 1, 15, calendar: cal)
        let (settings, _) = try activatedSettings("PostMidnightEqualAndEvening")
        settings.updateStartSeconds(23 * 3_600)
        settings.updateBedSeconds(3_600)
        let clock = TestClock(tue0030)
        let scheduler = makeScheduler(settings, clock: clock) { _ in 600 }
        defer { scheduler.invalidateTimers() }

        settings.enableTonightOverride(on: tue0030, calendar: cal)
        settings.updateTonightOverrideBedSeconds(2 * 3_600, at: tue0030)

        // Past regular 01:00 bedtime, momentarily matching Start == Bed == 02:00 must not clear mid-edit.
        clock.now = tue0115
        settings.updateTonightOverrideStartSeconds(2 * 3_600, at: tue0115)
        XCTAssertNotNil(settings.tonightOverrideDate)
        settings.updateTonightOverrideBedSeconds(3 * 3_600, at: tue0115)
        XCTAssertEqual(scheduler.nextNudge, date(2026, 12, 15, 2, 10, calendar: cal))

        // Editing back to late-evening hours (23:30–23:50) must stay on Monday, not collide with Tuesday night.
        clock.now = tue0030
        settings.updateTonightOverrideStartSeconds(23 * 3_600 + 30 * 60, at: tue0030)
        settings.updateTonightOverrideBedSeconds(23 * 3_600 + 50 * 60, at: tue0030)
        let monWindow = ScheduleCalculator(calendar: cal).window(
            on: date(2026, 12, 14, 0, 0, calendar: cal),
            schedule: settings.weeklySchedule
        )
        XCTAssertEqual(monWindow?.start, date(2026, 12, 14, 23, 30, calendar: cal))
        XCTAssertEqual(monWindow?.end, date(2026, 12, 14, 23, 50, calendar: cal))
    }

    @MainActor
    func testOverlappingWindowsSupportSnoozePauseFinishAndPendingNudgePreservation() throws {
        let cal = Calendar.autoupdatingCurrent
        let (settings, _) = try activatedSettings("OverlapActions")
        settings.updateStartSeconds(22 * 3_600)
        settings.updateBedSeconds(10 * 3_600)
        settings.updateAlternateScheduleEnabled(true)
        for weekday in 1...7 {
            settings.updateAlternateScheduleWeekday(weekday, isSelected: weekday == 3)
        }
        settings.updateAlternateStartSeconds(8 * 3_600)
        settings.updateAlternateBedSeconds(12 * 3_600)
        settings.updateFrequencyMinutes(15)

        let tue0950 = date(2026, 12, 15, 9, 50, calendar: cal)
        var draws = 0
        let scheduler = makeScheduler(settings, clock: TestClock(tue0950)) { _ in
            draws += 1
            return 900 + Double(draws) * 10
        }
        defer { scheduler.invalidateTimers() }

        let initialNudge = try XCTUnwrap(scheduler.nextNudge)
        let drawsBeforeVolume = draws
        settings.updateVoiceVolume(0.5)
        XCTAssertEqual(scheduler.nextNudge, initialNudge)
        XCTAssertEqual(draws, drawsBeforeVolume)

        scheduler.snooze(minutes: 30)
        XCTAssertEqual(settings.mutedUntil, date(2026, 12, 15, 10, 20, calendar: cal))
        XCTAssertEqual(scheduler.nextNudge, date(2026, 12, 15, 10, 20, calendar: cal))
        XCTAssertTrue(scheduler.isSnoozed)
        scheduler.resumeNudges()

        scheduler.muteForCurrentWindow()
        XCTAssertEqual(settings.mutedUntil, date(2026, 12, 15, 12, 0, calendar: cal))
        XCTAssertGreaterThan(try XCTUnwrap(scheduler.nextNudge), date(2026, 12, 15, 22, 0, calendar: cal))
        scheduler.resumeNudges()

        scheduler.finishTonight()
        XCTAssertEqual(settings.mutedUntil, date(2026, 12, 15, 12, 0, calendar: cal))
        XCTAssertGreaterThan(try XCTUnwrap(scheduler.nextNudge), date(2026, 12, 15, 22, 0, calendar: cal))
    }

    @MainActor
    func testMidEditEqualTimesPreservesPauseAndFinishAndShortSnoozeTracksWindowChanges() throws {
        let cal = Calendar.autoupdatingCurrent
        let mon2200 = date(2026, 12, 14, 22, 0, calendar: cal)
        for isFinish in [false, true] {
            let (settings, _) = try activatedSettings("MidEditEqualMute")
            settings.updateNudgeDelivery(.visual)
            let scheduler = makeScheduler(settings, clock: TestClock(mon2200))
            defer { scheduler.invalidateTimers() }
            if isFinish {
                scheduler.deliverNudge()
                scheduler.deliverNudge()
                scheduler.finishTonight()
            } else {
                scheduler.muteForCurrentWindow()
            }
            settings.updateStartSeconds(23 * 3_600)
            settings.updateBedSeconds(30 * 60)
            XCTAssertEqual(settings.mutedUntil, date(2026, 12, 15, 0, 30, calendar: cal))
            XCTAssertEqual(scheduler.hasFinishedTonight, isFinish)
            if isFinish {
                scheduler.undoFinishTonight()
                XCTAssertEqual(scheduler.pendingVisualNudgeCount, 2)
            }
        }

        let (settings, _) = try activatedSettings("ShortSnoozeWindowEdits")
        let scheduler = makeScheduler(settings, clock: TestClock(mon2200))
        defer { scheduler.invalidateTimers() }

        scheduler.snooze(minutes: 30)
        settings.updateActiveWeekday(2, isActive: false)
        XCTAssertNil(settings.mutedUntil)
        settings.updateActiveWeekday(2, isActive: true)

        scheduler.snooze(minutes: 30)
        settings.updateBedSeconds(21 * 3_600 + 45 * 60)
        XCTAssertNil(settings.mutedUntil)
        settings.updateBedSeconds(23 * 3_600)

        scheduler.snooze(minutes: 30)
        settings.updateBedSeconds(22 * 3_600 + 15 * 60)
        XCTAssertEqual(settings.mutedUntil, date(2026, 12, 14, 22, 15, calendar: cal))
        XCTAssertTrue(settings.mutesWholeWindow)
    }

    @MainActor
    func testBackwardClockJumpAndCorruptFutureMuteClearStalePauseAndFinish() throws {
        let cal = Calendar.autoupdatingCurrent
        let dec15 = date(2026, 12, 15, 22, calendar: cal)
        let dec14 = date(2026, 12, 14, 22, calendar: cal)
        let twoYearsBack = date(2024, 12, 14, 22, calendar: cal)

        // 1. Same-session -24h NTP jump while paused clears the future pause so Dec 14 schedules normally.
        do {
            let (settings, _) = try activatedSettings("NTPPauseBack24h")
            let clock = TestClock(dec15)
            let scheduler = makeScheduler(settings, clock: clock)
            defer { scheduler.invalidateTimers() }

            scheduler.muteForCurrentWindow()
            XCTAssertEqual(settings.mutedUntil, date(2026, 12, 15, 23, calendar: cal))

            clock.now = dec14
            scheduler.recalculate()
            XCTAssertNil(settings.mutedUntil)
            XCTAssertLessThan(try XCTUnwrap(scheduler.nextNudge), date(2026, 12, 14, 23, calendar: cal))
        }

        // 2. Same-session -2yr NTP jump while paused clears immediately.
        do {
            let (settings, _) = try activatedSettings("NTPPauseBack2yr")
            let clock = TestClock(dec15)
            let scheduler = makeScheduler(settings, clock: clock)
            defer { scheduler.invalidateTimers() }

            scheduler.muteForCurrentWindow()
            clock.now = twoYearsBack
            scheduler.recalculate()
            XCTAssertNil(settings.mutedUntil)
            XCTAssertLessThan(try XCTUnwrap(scheduler.nextNudge), date(2024, 12, 14, 23, calendar: cal))
        }

        // 3. After relaunch (mutedWindowDay == nil) with -24h jump while finished clears finish & mute.
        do {
            let (settings, defaults) = try activatedSettings("NTPFinishRelaunch")
            let initialClock = TestClock(dec15)
            let initialScheduler = makeScheduler(settings, clock: initialClock)
            initialScheduler.finishTonight()
            initialScheduler.invalidateTimers()

            let relaunchedSettings = AppSettings(defaults: defaults)
            let relaunchedScheduler = makeScheduler(relaunchedSettings, clock: TestClock(dec14))
            defer { relaunchedScheduler.invalidateTimers() }

            XCTAssertNil(relaunchedSettings.mutedUntil)
            XCTAssertNil(relaunchedSettings.finishedWindowEnd)
            XCTAssertFalse(relaunchedScheduler.hasFinishedTonight)
            XCTAssertLessThan(try XCTUnwrap(relaunchedScheduler.nextNudge), date(2026, 12, 14, 23, calendar: cal))
        }

        // 4. Corrupt Date.distantFuture mute (whole-window, finished, and short snooze) clears cleanly.
        for mode in ["wholeWindow", "finished", "shortSnooze"] {
            let (settings, defaults) = try activatedSettings("CorruptFutureMute.\(mode)")
            defaults.set(Date.distantFuture, forKey: UserDefaultKeys.mutedUntil.rawValue)
            defaults.set(true, forKey: UserDefaultKeys.isMuted.rawValue)
            defaults.set(mode == "wholeWindow", forKey: UserDefaultKeys.mutedWholeWindow.rawValue)
            if mode == "finished" {
                defaults.set(Date.distantFuture, forKey: UserDefaultKeys.finishedWindowEnd.rawValue)
            }

            let reloaded = AppSettings(defaults: defaults)
            let scheduler = makeScheduler(reloaded, clock: TestClock(dec14))
            defer { scheduler.invalidateTimers() }

            XCTAssertNil(reloaded.mutedUntil, mode)
            XCTAssertNil(reloaded.finishedWindowEnd, mode)
            XCTAssertFalse(reloaded.isMuted(at: dec14), mode)
            XCTAssertLessThan(try XCTUnwrap(scheduler.nextNudge), date(2026, 12, 14, 23, calendar: cal), mode)
            _ = settings
        }

        // 5. -24h jump while short-snoozed clears snooze instead of pausing Dec 14.
        do {
            let (settings, _) = try activatedSettings("NTPSnoozeBack24h")
            let clock = TestClock(dec15)
            let scheduler = makeScheduler(settings, clock: clock)
            defer { scheduler.invalidateTimers() }

            scheduler.snooze(minutes: 30)
            clock.now = dec14
            scheduler.recalculate()
            XCTAssertNil(settings.mutedUntil)
            XCTAssertFalse(settings.mutesWholeWindow)
        }
    }

    func testRotatingCycleAnchoredOnMidnightSpringForwardDSTDayDoesNotShift() throws {
        let cases: [(zone: String, year: Int, month: Int, day: Int)] = [
            ("America/Santiago", 2026, 9, 6),
            ("America/Havana", 2026, 3, 8),
        ]
        for item in cases {
            let cal = calendar(timeZone: item.zone)
            let anchor = try XCTUnwrap(
                cal.date(from: DateComponents(year: item.year, month: item.month, day: item.day))
            )
            // Verify these are true midnight spring-forward days (00:00 skipped -> startOfDay is 01:00).
            XCTAssertEqual(cal.component(.hour, from: cal.startOfDay(for: anchor)), 1, item.zone)

            let schedule = WeeklyBedtimeSchedule(
                startSeconds: 21 * 3_600,
                bedSeconds: 23 * 3_600,
                activeWeekdays: Set(1...7),
                alternateScheduleEnabled: true,
                alternateWeekdays: [],
                alternateStartSeconds: 22 * 3_600,
                alternateBedSeconds: 23 * 3_600 + 30 * 60,
                alternatePattern: .rotatingCycle,
                rotationAnchorDate: anchor,
                rotationPrimaryDays: 1,
                rotationAlternateDays: 1
            )

            let actual = try (0..<6).map { offset -> Bool in
                let day = try XCTUnwrap(cal.date(byAdding: .day, value: offset, to: anchor))
                return schedule.usesAlternateSchedule(on: day, calendar: cal)
            }
            XCTAssertEqual(actual, [false, true, false, true, false, true], item.zone)

            let dayBefore = try XCTUnwrap(cal.date(byAdding: .day, value: -1, to: anchor))
            XCTAssertTrue(schedule.usesAlternateSchedule(on: dayBefore, calendar: cal), item.zone)
        }
    }

    @MainActor
    func testButlerTimerDeallocatesWithoutExplicitInvalidateAndInvalidatesTimers() throws {
        let (settings, _) = try activatedSettings("TimerDealloc")
        let clock = TestClock(date(2026, 7, 21, 20, calendar: .autoupdatingCurrent))

        weak var weakScheduler: ButlerTimer?
        let capturedNudgeTimer: Timer
        let capturedBoundaryTimer: Timer
        do {
            let scheduler = makeScheduler(settings, clock: clock)
            weakScheduler = scheduler
            capturedNudgeTimer = try XCTUnwrap(scheduler.timer)
            capturedBoundaryTimer = try XCTUnwrap(scheduler.boundaryTimer)
            XCTAssertTrue(capturedNudgeTimer.isValid)
            XCTAssertTrue(capturedBoundaryTimer.isValid)
            // Intentionally do NOT call scheduler.invalidateTimers() before leaving scope.
        }

        XCTAssertNil(weakScheduler, "ButlerTimer must not retain itself through RunLoop timers")
        XCTAssertFalse(capturedNudgeTimer.isValid, "deinit must invalidate the nudge timer")
        XCTAssertFalse(capturedBoundaryTimer.isValid, "deinit must invalidate the boundary timer")
    }

    @MainActor
    func testSpringForwardDSTGapsNeverStretchTo24HoursAcrossAllIANAZones() throws {
        // 1. Explicitly verify all 5 affected non-standard spring-forward zones plus standard zones.
        let scoresbysund = calendar(timeZone: "America/Scoresbysund")
        let scoresbysundDay = date(2026, 3, 28, 0, calendar: scoresbysund)
        let scoresbysundEndInGap = try XCTUnwrap(
            ScheduleCalculator(calendar: scoresbysund).window(
                on: scoresbysundDay,
                schedule: .everyNight(startSeconds: 22 * 3_600 + 30 * 60, bedSeconds: 23 * 3_600 + 30 * 60)
            )
        )
        XCTAssertEqual(scoresbysundEndInGap.duration, 30 * 60, accuracy: 1)
        let scoresbysundPreview = PreferencesView.scheduleDayPreview(
            offset: 0,
            referenceDate: date(2026, 3, 28, 12, calendar: scoresbysund),
            schedule: .everyNight(startSeconds: 22 * 3_600 + 30 * 60, bedSeconds: 23 * 3_600 + 30 * 60),
            primaryName: "Regular",
            alternateName: "Alternate",
            calendar: scoresbysund,
            locale: Locale(identifier: "en_GB")
        )
        XCTAssertEqual(scoresbysundPreview.compactRangeText, "22:30 → 00:00 +1d")

        let scoresbysundStartInGap = try XCTUnwrap(
            ScheduleCalculator(calendar: scoresbysund).window(
                on: scoresbysundDay,
                schedule: .everyNight(startSeconds: 23 * 3_600 + 30 * 60, bedSeconds: 30 * 60)
            )
        )
        XCTAssertEqual(scoresbysundStartInGap.duration, 30 * 60, accuracy: 1)

        for greenlandZone in ["America/Nuuk", "America/Godthab"] {
            let cal = calendar(timeZone: greenlandZone)
            let day = date(2026, 3, 28, 0, calendar: cal)
            let win = try XCTUnwrap(
                ScheduleCalculator(calendar: cal).window(
                    on: day,
                    schedule: .everyNight(startSeconds: 22 * 3_600 + 30 * 60, bedSeconds: 23 * 3_600 + 30 * 60)
                ),
                greenlandZone
            )
            XCTAssertEqual(win.duration, 30 * 60, accuracy: 1, greenlandZone)
            let startInGap = try XCTUnwrap(
                ScheduleCalculator(calendar: cal).window(
                    on: day,
                    schedule: .everyNight(startSeconds: 23 * 3_600 + 30 * 60, bedSeconds: 30 * 60)
                ),
                greenlandZone
            )
            XCTAssertEqual(startInGap.duration, 30 * 60, accuracy: 1, greenlandZone)
        }

        let lordHowe = calendar(timeZone: "Australia/Lord_Howe")
        let lordHoweDay = date(2026, 10, 4, 0, calendar: lordHowe)
        let lordHoweEndInGap = try XCTUnwrap(
            ScheduleCalculator(calendar: lordHowe).window(
                on: lordHoweDay,
                schedule: .everyNight(startSeconds: 1 * 3_600 + 30 * 60, bedSeconds: 2 * 3_600 + 15 * 60)
            )
        )
        XCTAssertEqual(lordHoweEndInGap.duration, 30 * 60, accuracy: 1)
        XCTAssertTrue(lordHowe.isDate(lordHoweEndInGap.start, inSameDayAs: lordHoweEndInGap.end))

        let lordHoweStartInGap = try XCTUnwrap(
            ScheduleCalculator(calendar: lordHowe).window(
                on: lordHoweDay,
                schedule: .everyNight(startSeconds: 2 * 3_600 + 15 * 60, bedSeconds: 3 * 3_600)
            )
        )
        XCTAssertEqual(
            lordHowe.dateComponents([.day, .hour, .minute], from: lordHoweStartInGap.start),
            DateComponents(day: 4, hour: 2, minute: 30)
        )
        XCTAssertEqual(lordHoweStartInGap.duration, 30 * 60, accuracy: 1)

        let troll = calendar(timeZone: "Antarctica/Troll")
        let trollDay = date(2026, 3, 29, 0, calendar: troll)
        let trollEndInGap = try XCTUnwrap(
            ScheduleCalculator(calendar: troll).window(
                on: trollDay,
                schedule: .everyNight(startSeconds: 30 * 60, bedSeconds: 2 * 3_600)
            )
        )
        XCTAssertEqual(trollEndInGap.duration, 30 * 60, accuracy: 1)
        let trollStartInGap = try XCTUnwrap(
            ScheduleCalculator(calendar: troll).window(
                on: trollDay,
                schedule: .everyNight(startSeconds: 2 * 3_600, bedSeconds: 3 * 3_600 + 30 * 60)
            )
        )
        XCTAssertEqual(trollStartInGap.duration, 30 * 60, accuracy: 1)

        // Standard zones remain intact.
        for (tzID, y, m, d, sh, sm, bh, bm) in [
            ("America/New_York", 2026, 3, 8, 1, 30, 2, 30),
            ("Europe/London", 2026, 3, 29, 0, 30, 1, 30),
            ("America/Santiago", 2026, 9, 5, 23, 30, 0, 30),
            ("America/Havana", 2026, 3, 7, 23, 30, 0, 30),
        ] {
            let cal = calendar(timeZone: tzID)
            let anchor = date(y, m, d, 0, calendar: cal)
            let win = try XCTUnwrap(
                ScheduleCalculator(calendar: cal).window(
                    on: anchor,
                    schedule: .everyNight(startSeconds: sh * 3_600 + sm * 60, bedSeconds: bh * 3_600 + bm * 60)
                ),
                tzID
            )
            XCTAssertLessThanOrEqual(win.duration, 2 * 3_600, tzID)
        }

        // 2. Exhaustive scan across all IANA time zones for 2026 spring-forward transitions.
        let utc = calendar(timeZone: "UTC")
        let jan1 = date(2026, 1, 1, 0, calendar: utc)
        for tzID in TimeZone.knownTimeZoneIdentifiers {
            guard let tz = TimeZone(identifier: tzID) else { continue }
            var cal = Calendar(identifier: .gregorian)
            cal.timeZone = tz
            var cursor = jan1
            for _ in 0..<2 {
                guard let tr = tz.nextDaylightSavingTimeTransition(after: cursor),
                    cal.component(.year, from: tr) == 2026
                else { break }
                cursor = tr.addingTimeInterval(3_600)
                let shift =
                    tz.secondsFromGMT(for: tr.addingTimeInterval(60))
                    - tz.secondsFromGMT(for: tr.addingTimeInterval(-60))
                guard shift > 0 else { continue }
                let before = cal.dateComponents([.hour, .minute], from: tr.addingTimeInterval(-60))
                let gapStartMinutes = ((before.hour ?? 0) * 60 + (before.minute ?? 0) + 1) % 1_440
                let gapMidMinutes = (gapStartMinutes + shift / 120) % 1_440
                let startBeforeGap = (gapStartMinutes - 30 + 1_440) % 1_440
                let anchorDay =
                    startBeforeGap < gapMidMinutes && gapStartMinutes == 0
                    ? cal.startOfDay(for: tr) : cal.startOfDay(for: tr.addingTimeInterval(-60))
                let sched = WeeklyBedtimeSchedule.everyNight(
                    startSeconds: startBeforeGap * 60,
                    bedSeconds: gapMidMinutes * 60
                )
                if let win = ScheduleCalculator(calendar: cal).window(on: anchorDay, schedule: sched) {
                    XCTAssertLessThanOrEqual(
                        win.duration,
                        4 * 3_600,
                        "Runaway DST window in \(tzID): \(win.duration / 3_600)h"
                    )
                }
            }
        }
    }

    @MainActor
    func testOnboardingVisualBadgePreviewPresentsCoherentStateWithoutContradiction() throws {
        let defaults = makeIsolatedDefaults(prefix: "BeddyButler.OnboardingBadgePreview")
        let settings = AppSettings(defaults: defaults)
        let clock = TestClock(date(2026, 12, 14, 22, calendar: .autoupdatingCurrent))
        let scheduler = makeScheduler(settings, clock: clock)
        defer { scheduler.invalidateTimers() }

        XCTAssertFalse(settings.hasActivatedSchedule)
        XCTAssertEqual(scheduler.eveningState, .awaitingSetup)
        XCTAssertEqual(
            PreferencesView.headerStatus(for: scheduler.eveningState, hasActivatedSchedule: false).title,
            "Awaiting setup"
        )

        settings.updateNudgeDelivery(.visual)
        scheduler.previewSelectedNudge()

        XCTAssertEqual(
            scheduler.eveningState,
            .visualNudgeWaiting(count: 1, nextNudge: nil, mutedUntil: nil, isSnoozed: false)
        )
        let onboardingPresentation = TonightPresentation(
            state: scheduler.eveningState,
            delivery: settings.nudgeDelivery,
            hasActivatedSchedule: settings.hasActivatedSchedule
        )
        XCTAssertEqual(onboardingPresentation.panelTitle, "Badge preview waiting")
        XCTAssertEqual(onboardingPresentation.statusTitle, "Badge preview")
        XCTAssertEqual(onboardingPresentation.eyebrow, "BADGE PREVIEW")
        XCTAssertEqual(onboardingPresentation.value, "Ready")
        XCTAssertEqual(
            PreferencesView.headerStatus(for: scheduler.eveningState, hasActivatedSchedule: false).title,
            "Badge preview"
        )

        // Once activated, a waiting badge switches to the live waiting presentation.
        settings.completeOnboarding()
        let activePresentation = TonightPresentation(
            state: scheduler.eveningState,
            delivery: settings.nudgeDelivery,
            hasActivatedSchedule: settings.hasActivatedSchedule
        )
        XCTAssertEqual(activePresentation.panelTitle, "A nudge is waiting")
        XCTAssertEqual(activePresentation.statusTitle, "Waiting")
        XCTAssertEqual(
            PreferencesView.headerStatus(for: scheduler.eveningState, hasActivatedSchedule: true).title,
            "Nudge waiting"
        )
    }

    @MainActor
    func testPostMidnightEarlyMorningOverrideExpiresAndDoesNotShadowEveningWindow() throws {
        let cal = Calendar.autoupdatingCurrent
        let tue0015 = date(2026, 12, 15, 0, 15, calendar: cal)
        let tue0130 = date(2026, 12, 15, 1, 30, calendar: cal)
        let tue0200 = date(2026, 12, 15, 2, 0, calendar: cal)
        let tue2200 = date(2026, 12, 15, 22, 0, calendar: cal)

        for bedFirst in [false, true] {
            let (settings, defaults) = try activatedSettings("EarlyMorningOverride.\(bedFirst)")
            settings.updateStartSeconds(21 * 3_600 + 30 * 60)
            settings.updateBedSeconds(23 * 3_600)
            let clock = TestClock(tue0015)
            let scheduler = makeScheduler(settings, clock: clock) { _ in 8 * 60 }
            defer { scheduler.invalidateTimers() }

            settings.enableTonightOverride(on: tue0015, calendar: cal)
            if bedFirst {
                settings.updateTonightOverrideBedSeconds(90 * 60, at: tue0015, calendar: cal)
                settings.updateTonightOverrideStartSeconds(30 * 60, at: tue0015, calendar: cal)
            } else {
                settings.updateTonightOverrideStartSeconds(30 * 60, at: tue0015, calendar: cal)
                settings.updateTonightOverrideBedSeconds(90 * 60, at: tue0015, calendar: cal)
            }

            XCTAssertTrue(settings.tonightOverridePending(at: tue0015, calendar: cal))
            XCTAssertEqual(settings.tonightOverrideExpiryDate(calendar: cal), tue0130)
            XCTAssertEqual(scheduler.nextNudge, date(2026, 12, 15, 0, 38, calendar: cal))

            // Tuesday evening's regular 21:30-23:00 window remains unshadowed even before expiry.
            let eveningSpan = try XCTUnwrap(
                ScheduleCalculator(calendar: cal).activeSpan(
                    containing: tue2200,
                    schedule: settings.weeklySchedule
                )
            )
            XCTAssertEqual(eveningSpan.start, date(2026, 12, 15, 21, 30, calendar: cal))
            XCTAssertEqual(eveningSpan.end, date(2026, 12, 15, 23, 0, calendar: cal))

            // Once 01:30 passes, boundary refresh clears the override and schedules Tuesday evening.
            clock.now = tue0200
            scheduler.refreshTimeDependentState()
            XCTAssertNil(settings.tonightOverrideDate)
            XCTAssertFalse(settings.tonightOverridePending(at: tue0200, calendar: cal))
            XCTAssertEqual(scheduler.nextNudge, date(2026, 12, 15, 21, 38, calendar: cal))

            // Editing back to evening hours at 00:20 targets Tuesday evening rather than Monday's past evening.
            let (editBack, _) = try activatedSettings("EarlyMorningEditBack.\(bedFirst)")
            editBack.updateStartSeconds(21 * 3_600 + 30 * 60)
            editBack.updateBedSeconds(23 * 3_600)
            editBack.enableTonightOverride(on: tue0015, calendar: cal)
            editBack.updateTonightOverrideStartSeconds(30 * 60, at: tue0015, calendar: cal)
            editBack.updateTonightOverrideBedSeconds(90 * 60, at: tue0015, calendar: cal)
            let tue0020 = date(2026, 12, 15, 0, 20, calendar: cal)
            editBack.updateTonightOverrideStartSeconds(22 * 3_600, at: tue0020, calendar: cal)
            editBack.updateTonightOverrideBedSeconds(23 * 3_600 + 30 * 60, at: tue0020, calendar: cal)
            let eveningOverride = try XCTUnwrap(
                ScheduleCalculator(calendar: cal).window(containingOrAfter: tue0020, schedule: editBack.weeklySchedule)
            )
            XCTAssertEqual(eveningOverride.start, date(2026, 12, 15, 22, 0, calendar: cal))
            XCTAssertEqual(eveningOverride.end, date(2026, 12, 15, 23, 30, calendar: cal))
            _ = defaults
        }

        // Direct UserDefaults load of an early-morning 00:30-01:30 override anchored to Tue also expires at 01:30.
        let directDefaults = makeIsolatedDefaults(prefix: "BeddyButler.DirectEarlyOverride")
        directDefaults.set("2026-12-15", forKey: UserDefaultKeys.tonightOverrideDate.rawValue)
        directDefaults.set(false, forKey: UserDefaultKeys.tonightOverrideAfterMidnight.rawValue)
        directDefaults.set(Double(30 * 60), forKey: UserDefaultKeys.tonightOverrideStartTimeValue.rawValue)
        directDefaults.set(Double(90 * 60), forKey: UserDefaultKeys.tonightOverrideBedTimeValue.rawValue)
        let directSettings = AppSettings(defaults: directDefaults)
        XCTAssertEqual(directSettings.tonightOverrideExpiryDate(calendar: cal), tue0130)
        directSettings.clearExpiredTonightOverride(at: tue0200, calendar: cal)
        XCTAssertNil(directSettings.tonightOverrideDate)
    }

    @MainActor
    func testRestoreRecommendedDefaultsStopsActiveAudioWithoutBoostingVolume() throws {
        let (settings, _) = try activatedSettings("RestoreDefaultsStopsAudio")
        settings.updatePersonality(.zombie)
        settings.updateVoiceVolume(0.0)
        let audio = RecordingAudioPlayer()
        let clock = TestClock(date(2026, 12, 14, 20, calendar: .autoupdatingCurrent))
        let scheduler = makeScheduler(settings, clock: clock, audio: audio)
        defer { scheduler.invalidateTimers() }

        scheduler.previewSelectedNudge()
        XCTAssertEqual(audio.playCount, 1)
        let stopsBefore = audio.stopCount
        let volumesBefore = audio.updatedVolumes.count

        settings.restoreRecommendedDefaults()
        scheduler.resetAfterDefaultsRestore()

        XCTAssertGreaterThan(audio.stopCount, stopsBefore, "Restore defaults must stop any playing preview clip")
        XCTAssertEqual(
            audio.updatedVolumes.count,
            volumesBefore,
            "Restore defaults must not boost the active clip volume to 80% before stopping"
        )
    }

    @MainActor
    func testShiftedPostMidnightOverridePreviewHasDistinctDayLabelsAndKeepsEveningWindow() throws {
        let cal = Calendar.autoupdatingCurrent
        let gb = Locale(identifier: "en_GB")

        // Case 1: Mon 23:55 edited to 00:10-01:00.
        do {
            let (settings, _) = try activatedSettings("ShiftedPreview2355")
            settings.updateStartSeconds(21 * 3_600 + 30 * 60)
            settings.updateBedSeconds(23 * 3_600)
            let mon2355 = date(2026, 12, 14, 23, 55, calendar: cal)
            settings.enableTonightOverride(on: mon2355, calendar: cal)
            settings.updateTonightOverrideStartSeconds(10 * 60, at: mon2355, calendar: cal)
            settings.updateTonightOverrideBedSeconds(60 * 60, at: mon2355, calendar: cal)
            let rows = (0..<7).map {
                PreferencesView.scheduleDayPreview(
                    offset: $0,
                    referenceDate: mon2355,
                    schedule: settings.weeklySchedule,
                    primaryName: "Regular",
                    alternateName: "Alternate",
                    calendar: cal,
                    locale: gb
                )
            }
            XCTAssertEqual(rows[0].selection, .oneNightOverride)
            XCTAssertEqual(rows[0].compactRangeText, "00:10 → 01:00")
            XCTAssertEqual(rows[1].selection, .primary)
            XCTAssertEqual(rows[1].compactRangeText, "21:30 → 23:00")
            XCTAssertNotEqual(rows[0].dayLabel, rows[1].dayLabel)
            XCTAssertEqual(Set(rows.map(\.dayLabel)).count, 7)
        }

        // Case 2: Tue 00:30 inside 23:00-01:00 edited to 00:40-02:00.
        do {
            let (settings, _) = try activatedSettings("ShiftedPreview0030")
            settings.updateStartSeconds(23 * 3_600)
            settings.updateBedSeconds(3_600)
            let tue0030 = date(2026, 12, 15, 0, 30, calendar: cal)
            settings.enableTonightOverride(on: tue0030, calendar: cal)
            settings.updateTonightOverrideStartSeconds(40 * 60, at: tue0030, calendar: cal)
            settings.updateTonightOverrideBedSeconds(120 * 60, at: tue0030, calendar: cal)
            let rows = (0..<7).map {
                PreferencesView.scheduleDayPreview(
                    offset: $0,
                    referenceDate: tue0030,
                    schedule: settings.weeklySchedule,
                    primaryName: "Regular",
                    alternateName: "Alternate",
                    calendar: cal,
                    locale: gb
                )
            }
            XCTAssertEqual(rows[0].selection, .oneNightOverride)
            XCTAssertEqual(rows[0].compactRangeText, "00:40 → 02:00")
            XCTAssertEqual(rows[1].selection, .primary)
            XCTAssertEqual(rows[1].compactRangeText, "23:00 → 01:00 +1d")
            XCTAssertNotEqual(rows[0].dayLabel, rows[1].dayLabel)
            XCTAssertEqual(Set(rows.map(\.dayLabel)).count, 7)
        }
    }
}

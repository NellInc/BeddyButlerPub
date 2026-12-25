import Combine
import Foundation
import XCTest

@testable import Beddy_Butler

final class BeddyButlerUserDefaultsTests: XCTestCase {
    private func freshDefaults() -> UserDefaults {
        makeIsolatedDefaults(prefix: "BeddyButlerTests")
    }

    @MainActor
    func testFinishUndoSurvivesRelaunchAndRestoresBadge() {
        let defaults = freshDefaults()
        let settings = AppSettings(defaults: defaults)
        let now = Date(timeIntervalSince1970: 2_000_000_000)
        settings.recordVisualNudge(at: now)
        settings.recordVisualNudge(at: now)
        settings.finishWindow(until: now.addingTimeInterval(3600))
        XCTAssertEqual(settings.pendingVisualNudgeCount, 0)
        let restored = AppSettings(defaults: defaults)
        XCTAssertEqual(restored.finishedWindowEnd, now.addingTimeInterval(3600))
        XCTAssertTrue(restored.undoFinishedWindow(at: now))
        XCTAssertNil(restored.mutedUntil)
        XCTAssertNil(restored.finishedWindowEnd)
        XCTAssertEqual(restored.pendingVisualNudgeCount, 2)
        XCTAssertEqual(restored.lastVisualNudgeAt, now)
        XCTAssertFalse(restored.undoFinishedWindow(at: now))
        XCTAssertEqual(AppSettings(defaults: defaults).pendingVisualNudgeCount, 2)
    }

    @MainActor
    func testFinishUndoExpiresAndPauseSupersedesIt() {
        let settings = AppSettings(defaults: freshDefaults())
        let now = Date(timeIntervalSince1970: 2_000_000_000)
        settings.finishWindow(until: now)
        XCTAssertFalse(settings.undoFinishedWindow(at: now))
        settings.clearExpiredMute(at: now)
        XCTAssertNil(settings.finishedWindowEnd)
        settings.finishWindow(until: now.addingTimeInterval(3600))
        settings.mute(until: now.addingTimeInterval(600))
        XCTAssertFalse(settings.undoFinishedWindow(at: now))
        XCTAssertNil(settings.finishedWindowEnd)
    }

    func testDateLabelDistinguishesTodayFromFutureAcrossMidnight() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let today = Date(timeIntervalSince1970: 0)
        XCTAssertEqual(LocalizedScheduleText.dayLabel(today, relativeTo: today, calendar: calendar), "Today")
        let future = today.addingTimeInterval(86400)
        let label = LocalizedScheduleText.dayLabel(
            future, relativeTo: today, calendar: calendar, locale: Locale(identifier: "en_GB"))
        XCTAssertTrue(label.contains("Friday"))
        XCTAssertFalse(label.contains("Today"))
    }

    @MainActor
    func testEverydayControlsPersistValidateAndReset() {
        let defaults = freshDefaults()
        let settings = AppSettings(defaults: defaults)
        XCTAssertEqual(settings.snoozeMinutes, 30)
        XCTAssertEqual(settings.maximumPersonality, .zombie)
        settings.updateSnoozeMinutes(20)
        settings.updateMaximumPersonality(.insistent)
        settings.updateSnoozeMinutes(-1)
        let restored = AppSettings(defaults: defaults)
        XCTAssertEqual(restored.snoozeMinutes, 20)
        XCTAssertEqual(restored.maximumPersonality, .insistent)
        restored.restoreRecommendedDefaults()
        XCTAssertEqual(restored.snoozeMinutes, 30)
        XCTAssertEqual(restored.maximumPersonality, .zombie)
    }

    func testPersonalityCeilingNeverEscalatesPastPreference() {
        XCTAssertEqual(ButlerPersonality.zombie.capped(at: .insistent), .insistent)
        XCTAssertEqual(ButlerPersonality.shy.capped(at: .zombie), .shy)
        XCTAssertEqual(ButlerPersonality.insistent.capped(at: .shy), .shy)
    }

    @MainActor
    func testDefaultsUseSensibleFirstLaunchValues() {
        let defaults = freshDefaults()
        let settings = AppSettings(defaults: defaults)

        XCTAssertEqual(settings.startSeconds, 21 * 3_600 + 30 * 60)
        XCTAssertEqual(settings.bedSeconds, 23 * 3_600)
        XCTAssertEqual(settings.frequencyMinutes, 8)
        XCTAssertEqual(settings.personality, .shy)
        XCTAssertFalse(settings.progressiveMode)
        XCTAssertEqual(settings.voiceVolume, 0.8)
        XCTAssertEqual(settings.nudgeDelivery, .sound)
        XCTAssertEqual(settings.activeWeekdays, Set(1...7))
        XCTAssertFalse(settings.alternateScheduleEnabled)
        XCTAssertEqual(settings.alternateScheduleWeekdays, [6, 7])
        XCTAssertEqual(settings.primaryScheduleName, "Regular")
        XCTAssertEqual(settings.alternateScheduleName, "Other")
        XCTAssertEqual(settings.alternateSchedulePattern, .selectedWeekdays)
        XCTAssertEqual(settings.rotationPrimaryDays, 4)
        XCTAssertEqual(settings.rotationAlternateDays, 4)
        XCTAssertNil(settings.tonightOverrideDate)
        XCTAssertFalse(settings.notificationAlertsEnabled)
        XCTAssertEqual(settings.pendingVisualNudgeCount, 0)
        XCTAssertNil(settings.lastVisualNudgeAt)
        XCTAssertFalse(settings.hasCompletedOnboarding)
        XCTAssertFalse(settings.hasActivatedSchedule)
        XCTAssertFalse(AppSettings(defaults: defaults).hasActivatedSchedule)
        XCTAssertFalse(AppSettings(defaults: defaults).hasCompletedOnboarding)
    }

    @MainActor
    func testLegacyNumbersAndPersonalityAreMigrated() {
        let defaults = freshDefaults()
        defaults.set(75_000.0, forKey: UserDefaultKeys.startTimeValue.rawValue)
        defaults.set(85_000, forKey: UserDefaultKeys.bedTimeValue.rawValue)
        defaults.set("INSISTENT", forKey: UserDefaultKeys.selectedSound.rawValue)
        defaults.set(14, forKey: UserDefaultKeys.frequency.rawValue)

        let settings = AppSettings(defaults: defaults)

        XCTAssertEqual(settings.startSeconds, 75_000)
        XCTAssertEqual(settings.bedSeconds, 85_000)
        XCTAssertEqual(settings.personality, .insistent)
        XCTAssertEqual(settings.frequencyMinutes, 14)
        XCTAssertTrue(settings.hasCompletedOnboarding)
        XCTAssertTrue(settings.hasActivatedSchedule)
        XCTAssertTrue(AppSettings(defaults: defaults).hasActivatedSchedule)
    }

    @MainActor
    func testUpdatesPersistAndClampUnsafeValues() {
        let defaults = freshDefaults()
        let settings = AppSettings(defaults: defaults)

        settings.updateStartSeconds(-10)
        settings.updateBedSeconds(100_000)
        settings.updateFrequencyMinutes(100)
        settings.updatePersonality(.zombie)
        settings.updateProgressiveMode(true)
        settings.updateVoiceVolume(2)
        settings.updateNudgeDelivery(.visual)
        settings.updateActiveWeekday(2, isActive: false)
        settings.updateAlternateScheduleEnabled(true)
        settings.updateAlternateScheduleWeekday(6, isSelected: false)
        settings.updateAlternateScheduleWeekday(1, isSelected: true)
        settings.updateAlternateStartSeconds(22 * 3_600)
        settings.updateAlternateBedSeconds(2 * 3_600)
        settings.updatePrimaryScheduleName("Weekday")
        settings.updateAlternateScheduleName("Night shift")
        settings.updateAlternateSchedulePattern(.rotatingCycle)
        settings.updateRotationPrimaryDays(35)
        settings.updateRotationAlternateDays(0)
        let tonight = Date(timeIntervalSince1970: 2_000_000_000)
        settings.enableTonightOverride(on: tonight)
        settings.updateTonightOverrideStartSeconds(20 * 3_600)
        settings.updateTonightOverrideBedSeconds(1 * 3_600)
        settings.updateNotificationAlertsEnabled(true)
        settings.completeOnboarding()

        let restored = AppSettings(defaults: defaults)
        XCTAssertEqual(restored.startSeconds, 0)
        XCTAssertEqual(restored.bedSeconds, 86_399)
        XCTAssertEqual(restored.frequencyMinutes, 30)
        XCTAssertEqual(restored.personality, .zombie)
        XCTAssertTrue(restored.progressiveMode)
        XCTAssertEqual(restored.voiceVolume, 1)
        XCTAssertEqual(restored.nudgeDelivery, .visual)
        XCTAssertFalse(restored.activeWeekdays.contains(2))
        XCTAssertTrue(restored.alternateScheduleEnabled)
        XCTAssertEqual(restored.alternateScheduleWeekdays, [1, 7])
        XCTAssertEqual(restored.alternateStartSeconds, 22 * 3_600)
        XCTAssertEqual(restored.alternateBedSeconds, 2 * 3_600)
        XCTAssertEqual(restored.primaryScheduleName, "Weekday")
        XCTAssertEqual(restored.alternateScheduleName, "Night shift")
        XCTAssertEqual(restored.alternateSchedulePattern, .rotatingCycle)
        XCTAssertEqual(restored.rotationPrimaryDays, 28)
        XCTAssertEqual(restored.rotationAlternateDays, 1)
        XCTAssertEqual(
            restored.tonightOverrideDate,
            Calendar.autoupdatingCurrent.startOfDay(for: tonight)
        )
        XCTAssertEqual(restored.tonightOverrideStartSeconds, 20 * 3_600)
        XCTAssertEqual(restored.tonightOverrideBedSeconds, 1 * 3_600)
        XCTAssertTrue(restored.notificationAlertsEnabled)
        XCTAssertTrue(restored.hasCompletedOnboarding)
    }

    @MainActor
    func testLegacyWeekendScheduleMigratesToFridayAndSaturdayAlternateNights() {
        let defaults = freshDefaults()
        defaults.set(true, forKey: UserDefaultKeys.separateWeekendSchedule.rawValue)
        defaults.set(23 * 3_600, forKey: UserDefaultKeys.weekendStartTimeValue.rawValue)
        defaults.set(2 * 3_600, forKey: UserDefaultKeys.weekendBedTimeValue.rawValue)

        let settings = AppSettings(defaults: defaults)

        XCTAssertTrue(settings.alternateScheduleEnabled)
        XCTAssertEqual(settings.alternateScheduleWeekdays, [6, 7])
        XCTAssertEqual(settings.alternateStartSeconds, 23 * 3_600)
        XCTAssertEqual(settings.alternateBedSeconds, 2 * 3_600)
        XCTAssertNil(defaults.object(forKey: UserDefaultKeys.separateWeekendSchedule.rawValue))
        XCTAssertEqual(
            defaults.array(forKey: UserDefaultKeys.alternateScheduleWeekdays.rawValue) as? [Int],
            [6, 7]
        )
    }

    @MainActor
    func testAlternateScheduleAcceptsCommandLineStyleBooleanStrings() {
        let defaults = freshDefaults()
        defaults.set("YES", forKey: UserDefaultKeys.alternateScheduleEnabled.rawValue)

        XCTAssertTrue(AppSettings(defaults: defaults).alternateScheduleEnabled)
    }

    @MainActor
    func testVolumeClampsAtBothEnds() {
        let settings = AppSettings(defaults: freshDefaults())

        settings.updateVoiceVolume(-1)
        XCTAssertEqual(settings.voiceVolume, 0)
        settings.updateVoiceVolume(0.55)
        XCTAssertEqual(settings.voiceVolume, 0.55)
        settings.updateVoiceVolume(20)
        XCTAssertEqual(settings.voiceVolume, 1)
    }

    @MainActor
    func testNonFiniteFrequencyAndVolumeRecoverToSafeDefaults() {
        let defaults = freshDefaults()
        defaults.set(Double.nan, forKey: UserDefaultKeys.frequency.rawValue)
        defaults.set(Double.infinity, forKey: UserDefaultKeys.voiceVolume.rawValue)

        let settings = AppSettings(defaults: defaults)

        XCTAssertEqual(settings.frequencyMinutes, AppSettings.defaultFrequencyMinutes)
        XCTAssertEqual(settings.voiceVolume, AppSettings.defaultVoiceVolume)
        XCTAssertTrue(settings.frequencyMinutes.isFinite)
        XCTAssertTrue(settings.voiceVolume.isFinite)

        settings.updateFrequencyMinutes(-Double.infinity)
        settings.updateVoiceVolume(Double.nan)
        XCTAssertEqual(settings.frequencyMinutes, AppSettings.defaultFrequencyMinutes)
        XCTAssertEqual(settings.voiceVolume, AppSettings.defaultVoiceVolume)
    }

    func testCalendarDateIdentitySurvivesTimeZoneChanges() throws {
        var london = Calendar(identifier: .gregorian)
        london.timeZone = try XCTUnwrap(TimeZone(identifier: "Europe/London"))
        var newYork = Calendar(identifier: .gregorian)
        newYork.timeZone = try XCTUnwrap(TimeZone(identifier: "America/New_York"))
        let selectedDate = try XCTUnwrap(
            london.date(from: DateComponents(year: 2026, month: 7, day: 21))
        )

        let calendarDate = LocalCalendarDate(date: selectedDate, calendar: london)
        let reconstructed = try XCTUnwrap(calendarDate.date(calendar: newYork))

        XCTAssertEqual(calendarDate.storedValue, "2026-07-21")
        XCTAssertEqual(
            newYork.dateComponents([.year, .month, .day], from: reconstructed),
            DateComponents(year: 2026, month: 7, day: 21)
        )
    }

    @MainActor
    func testUnknownNudgeDeliveryMigratesToSound() {
        let defaults = freshDefaults()
        defaults.set("Haptic", forKey: UserDefaultKeys.nudgeDelivery.rawValue)

        XCTAssertEqual(AppSettings(defaults: defaults).nudgeDelivery, .sound)
    }

    @MainActor
    func testVisualNudgeStatePersistsUntilAcknowledged() {
        let defaults = freshDefaults()
        let settings = AppSettings(defaults: defaults)
        let timestamp = Date(timeIntervalSince1970: 2_000_000_000)

        settings.recordVisualNudge(at: timestamp)
        settings.recordVisualNudge(at: timestamp.addingTimeInterval(60))

        let restored = AppSettings(defaults: defaults)
        XCTAssertEqual(restored.pendingVisualNudgeCount, 2)
        XCTAssertEqual(restored.lastVisualNudgeAt, timestamp.addingTimeInterval(60))

        restored.clearVisualNudges()
        let cleared = AppSettings(defaults: defaults)
        XCTAssertEqual(cleared.pendingVisualNudgeCount, 0)
        XCTAssertNil(cleared.lastVisualNudgeAt)
    }

    @MainActor
    func testLegacyDisplayValuesNormalizeToStableIdentifiers() {
        let defaults = freshDefaults()
        defaults.set("Visual", forKey: UserDefaultKeys.nudgeDelivery.rawValue)
        defaults.set("Zombie", forKey: UserDefaultKeys.selectedSound.rawValue)

        let settings = AppSettings(defaults: defaults)

        XCTAssertEqual(settings.nudgeDelivery, .visual)
        XCTAssertEqual(settings.personality, .zombie)
        XCTAssertEqual(defaults.string(forKey: UserDefaultKeys.nudgeDelivery.rawValue), "visual")
        XCTAssertEqual(defaults.string(forKey: UserDefaultKeys.selectedSound.rawValue), "zombie")
    }

    @MainActor
    func testMuteExpiresAndCanBeResumed() {
        let settings = AppSettings(defaults: freshDefaults())
        let now = Date(timeIntervalSince1970: 2_000_000_000)

        settings.mute(until: now.addingTimeInterval(600))
        XCTAssertTrue(settings.isMuted(at: now))
        settings.clearExpiredMute(at: now.addingTimeInterval(601))
        XCTAssertFalse(settings.isMuted(at: now.addingTimeInterval(601)))

        settings.mute(until: now.addingTimeInterval(600))
        settings.resumeNudges()
        XCTAssertFalse(settings.isMuted(at: now))
    }

    @MainActor
    func testOneNightOverrideExpiresAfterItsCrossMidnightWindow() throws {
        let settings = AppSettings(defaults: freshDefaults())
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "Europe/London"))
        let anchor = try XCTUnwrap(
            calendar.date(from: DateComponents(year: 2026, month: 7, day: 21))
        )
        settings.enableTonightOverride(on: anchor, calendar: calendar)
        settings.updateTonightOverrideStartSeconds(22 * 3_600)
        settings.updateTonightOverrideBedSeconds(1 * 3_600)

        let beforeBed = try XCTUnwrap(
            calendar.date(from: DateComponents(year: 2026, month: 7, day: 22, hour: 0, minute: 30))
        )
        settings.clearExpiredTonightOverride(at: beforeBed, calendar: calendar)
        XCTAssertNotNil(settings.tonightOverrideDate)

        let afterBed = try XCTUnwrap(
            calendar.date(from: DateComponents(year: 2026, month: 7, day: 22, hour: 1, minute: 1))
        )
        settings.clearExpiredTonightOverride(at: afterBed, calendar: calendar)
        XCTAssertNil(settings.tonightOverrideDate)
    }

    @MainActor
    func testWelcomeGuideCanBeReplayedWithoutChangingProductSettings() {
        let defaults = freshDefaults()
        let settings = AppSettings(defaults: defaults)
        settings.updatePersonality(.zombie)
        settings.updateFrequencyMinutes(19)
        settings.completeOnboarding()

        settings.replayOnboarding()

        XCTAssertFalse(settings.hasCompletedOnboarding)
        XCTAssertTrue(settings.hasActivatedSchedule)
        XCTAssertTrue(AppSettings(defaults: defaults).hasActivatedSchedule)
        XCTAssertEqual(settings.personality, .zombie)
        XCTAssertEqual(settings.frequencyMinutes, 19)
        XCTAssertTrue(AppSettings(defaults: defaults).hasCompletedOnboarding)
        XCTAssertEqual(
            defaults.integer(forKey: UserDefaultKeys.onboardingVersion.rawValue),
            AppSettings.currentOnboardingVersion
        )
    }

    @MainActor
    func testRestoreRecommendedDefaultsResetsProductStateAndKeepsOnboardingComplete() {
        let defaults = freshDefaults()
        let settings = AppSettings(defaults: defaults)
        settings.updateStartSeconds(1)
        settings.updateBedSeconds(2)
        settings.updateFrequencyMinutes(23)
        settings.updatePersonality(.zombie)
        settings.updateProgressiveMode(true)
        settings.updateVoiceVolume(0.2)
        settings.updateNudgeDelivery(.both)
        settings.updateActiveWeekday(2, isActive: false)
        settings.updateAlternateScheduleEnabled(true)
        settings.updateAlternateScheduleWeekday(1, isSelected: true)
        settings.updateAlternateStartSeconds(20 * 3_600)
        settings.updateAlternateBedSeconds(3 * 3_600)
        settings.updatePrimaryScheduleName("Changed")
        settings.updateAlternateScheduleName("Changed too")
        settings.updateAlternateSchedulePattern(.rotatingCycle)
        settings.updateRotationPrimaryDays(8)
        settings.updateRotationAlternateDays(9)
        settings.enableTonightOverride()
        settings.updateNotificationAlertsEnabled(true)
        settings.recordVisualNudge()
        settings.recordNudge(at: Date())
        settings.mute(until: Date().addingTimeInterval(3_600))
        settings.completeOnboarding()

        settings.restoreRecommendedDefaults()

        XCTAssertEqual(settings.startSeconds, AppSettings.defaultStartSeconds)
        XCTAssertEqual(settings.bedSeconds, AppSettings.defaultBedSeconds)
        XCTAssertEqual(settings.frequencyMinutes, AppSettings.defaultFrequencyMinutes)
        XCTAssertEqual(settings.personality, .shy)
        XCTAssertFalse(settings.progressiveMode)
        XCTAssertEqual(settings.voiceVolume, AppSettings.defaultVoiceVolume)
        XCTAssertEqual(settings.nudgeDelivery, .sound)
        XCTAssertEqual(settings.activeWeekdays, Set(1...7))
        XCTAssertFalse(settings.alternateScheduleEnabled)
        XCTAssertEqual(settings.alternateScheduleWeekdays, [6, 7])
        XCTAssertEqual(settings.alternateStartSeconds, AppSettings.defaultStartSeconds)
        XCTAssertEqual(settings.alternateBedSeconds, AppSettings.defaultBedSeconds)
        XCTAssertEqual(settings.primaryScheduleName, "Regular")
        XCTAssertEqual(settings.alternateScheduleName, "Other")
        XCTAssertEqual(settings.alternateSchedulePattern, .selectedWeekdays)
        XCTAssertEqual(settings.rotationPrimaryDays, 4)
        XCTAssertEqual(settings.rotationAlternateDays, 4)
        XCTAssertNil(settings.tonightOverrideDate)
        XCTAssertFalse(settings.notificationAlertsEnabled)
        XCTAssertEqual(settings.pendingVisualNudgeCount, 0)
        XCTAssertNil(settings.lastVisualNudgeAt)
        XCTAssertNil(settings.lastNudgeAt)
        XCTAssertNil(settings.mutedUntil)
        XCTAssertTrue(settings.hasCompletedOnboarding)

        let restored = AppSettings(defaults: defaults)
        XCTAssertNil(restored.lastNudgeAt)
        XCTAssertEqual(restored.personality, .shy)
        XCTAssertEqual(restored.activeWeekdays, Set(1...7))
        XCTAssertNil(restored.mutedUntil)
        XCTAssertTrue(restored.hasCompletedOnboarding)
    }

    @MainActor
    func testUpdatingFromARelease202InstallKeepsRemindersOn() {
        let defaults = freshDefaults()
        // 2.0.2 wrote onboardingVersion 0 on fresh installs and on replay, and had no Start step.
        defaults.set(0, forKey: UserDefaultKeys.onboardingVersion.rawValue)
        defaults.set(Double(22 * 3_600), forKey: UserDefaultKeys.startTimeValue.rawValue)
        defaults.set(Double(23 * 3_600), forKey: UserDefaultKeys.bedTimeValue.rawValue)

        let settings = AppSettings(defaults: defaults)

        XCTAssertTrue(settings.hasActivatedSchedule)
        XCTAssertFalse(settings.hasCompletedOnboarding)
        XCTAssertTrue(AppSettings(defaults: defaults).hasActivatedSchedule)
        XCTAssertFalse(AppSettings(defaults: defaults).hasCompletedOnboarding)
    }

    private func localCalendar() -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .autoupdatingCurrent
        return calendar
    }

    private func localDate(_ day: Int, _ hour: Int, _ minute: Int = 0, calendar: Calendar) throws -> Date {
        try XCTUnwrap(
            calendar.date(from: DateComponents(year: 2026, month: 7, day: day, hour: hour, minute: minute))
        )
    }

    @MainActor
    func testTonightAdjustmentStartsFromAnAlternateWeekdayNight() throws {
        let calendar = localCalendar()
        let settings = AppSettings(defaults: freshDefaults())
        settings.updateAlternateScheduleEnabled(true)
        settings.updateAlternateScheduleWeekday(1, isSelected: true)
        settings.updateAlternateStartSeconds(23 * 3_600)
        settings.updateAlternateBedSeconds(1 * 3_600)
        let sundayEvening = try localDate(26, 20, calendar: calendar)

        settings.enableTonightOverride(on: sundayEvening, calendar: calendar)

        XCTAssertEqual(settings.tonightOverrideStartSeconds, 23 * 3_600)
        XCTAssertEqual(settings.tonightOverrideBedSeconds, 1 * 3_600)
        let window = try XCTUnwrap(
            ScheduleCalculator(calendar: calendar).window(
                containingOrAfter: sundayEvening,
                schedule: settings.weeklySchedule
            )
        )
        XCTAssertEqual(window.start, try localDate(26, 23, calendar: calendar))
    }

    @MainActor
    func testTonightAdjustmentStartsFromARotatingAlternateNight() throws {
        let calendar = localCalendar()
        let settings = AppSettings(defaults: freshDefaults())
        settings.updateAlternateScheduleEnabled(true)
        settings.updateAlternateSchedulePattern(.rotatingCycle)
        settings.updateRotationAnchorDate(try localDate(20, 12, calendar: calendar), calendar: calendar)
        settings.updateRotationPrimaryDays(1)
        settings.updateRotationAlternateDays(1)
        settings.updateAlternateStartSeconds(22 * 3_600)
        settings.updateAlternateBedSeconds(2 * 3_600)

        settings.enableTonightOverride(on: try localDate(21, 20, calendar: calendar), calendar: calendar)

        XCTAssertEqual(settings.tonightOverrideStartSeconds, 22 * 3_600)
        XCTAssertEqual(settings.tonightOverrideBedSeconds, 2 * 3_600)
    }

    @MainActor
    func testReenablingTonightAdjustmentStartsFromTheScheduleNotTheOldAdjustment() throws {
        let calendar = localCalendar()
        let settings = AppSettings(defaults: freshDefaults())
        let evening = try localDate(21, 20, calendar: calendar)
        settings.enableTonightOverride(on: evening, calendar: calendar)
        settings.updateTonightOverrideStartSeconds(19 * 3_600)
        settings.updateTonightOverrideBedSeconds(19 * 3_600 + 30 * 60)

        settings.enableTonightOverride(on: evening, calendar: calendar)

        XCTAssertEqual(settings.tonightOverrideStartSeconds, AppSettings.defaultStartSeconds)
        XCTAssertEqual(settings.tonightOverrideBedSeconds, AppSettings.defaultBedSeconds)
    }

    @MainActor
    func testTonightAdjustmentAfterMidnightBelongsToTheNightInProgress() throws {
        let calendar = localCalendar()
        let settings = AppSettings(defaults: freshDefaults())
        settings.updateStartSeconds(22 * 3_600)
        settings.updateBedSeconds(1 * 3_600)
        let afterMidnight = try localDate(22, 0, 30, calendar: calendar)

        settings.enableTonightOverride(on: afterMidnight, calendar: calendar)
        settings.updateTonightOverrideBedSeconds(2 * 3_600)

        XCTAssertEqual(settings.tonightOverrideDate, try localDate(21, 0, calendar: calendar))
        XCTAssertTrue(settings.tonightOverrideIsActive(at: afterMidnight, calendar: calendar))
        XCTAssertTrue(settings.tonightOverridePending(at: afterMidnight, calendar: calendar))
        let window = try XCTUnwrap(
            ScheduleCalculator(calendar: calendar).window(
                containingOrAfter: afterMidnight,
                schedule: settings.weeklySchedule
            )
        )
        XCTAssertEqual(window.end, try localDate(22, 2, calendar: calendar))
    }

    @MainActor
    func testTonightAdjustmentEnabledAfterBedtimeStaysOn() throws {
        let calendar = localCalendar()
        let settings = AppSettings(defaults: freshDefaults())
        let afterBedtime = try localDate(21, 23, 30, calendar: calendar)

        settings.enableTonightOverride(on: afterBedtime, calendar: calendar)
        settings.clearExpiredTonightOverride(at: afterBedtime, calendar: calendar)

        XCTAssertNotNil(settings.tonightOverrideDate)
        XCTAssertTrue(settings.tonightOverridePending(at: afterBedtime, calendar: calendar))
    }

    @MainActor
    func testMovingTonightsBedtimeEarlierThanNowKeepsTheEdit() throws {
        let calendar = localCalendar()
        let settings = AppSettings(defaults: freshDefaults())
        let now = try localDate(21, 22, 30, calendar: calendar)
        settings.enableTonightOverride(on: now, calendar: calendar)

        settings.updateTonightOverrideBedSeconds(22 * 3_600)
        settings.clearExpiredTonightOverride(at: now, calendar: calendar)

        XCTAssertNotNil(settings.tonightOverrideDate)
        XCTAssertEqual(settings.tonightOverrideBedSeconds, 22 * 3_600)
        XCTAssertTrue(settings.tonightOverridePending(at: now, calendar: calendar))
    }

    @MainActor
    func testMovingAnAfterMidnightBedtimeBeforeNowDoesNotRestoreTheRegularWindow() throws {
        let calendar = localCalendar()
        let settings = AppSettings(defaults: freshDefaults())
        settings.updateStartSeconds(22 * 3_600)
        settings.updateBedSeconds(1 * 3_600)
        let afterMidnight = try localDate(22, 0, 30, calendar: calendar)
        settings.enableTonightOverride(on: afterMidnight, calendar: calendar)

        settings.updateTonightOverrideBedSeconds(15 * 60)
        settings.clearExpiredTonightOverride(at: afterMidnight, calendar: calendar)

        XCTAssertNotNil(settings.tonightOverrideDate)
        XCTAssertTrue(settings.tonightOverridePending(at: afterMidnight, calendar: calendar))
        let nudge = ScheduleCalculator(calendar: calendar).nextNudge(
            after: afterMidnight,
            interval: 300,
            schedule: settings.weeklySchedule
        )
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(nudge).fireDate, try localDate(22, 22, calendar: calendar))

        let afterRegularBedtime = try localDate(22, 1, 0, calendar: calendar)
        settings.clearExpiredTonightOverride(at: afterRegularBedtime, calendar: calendar)
        XCTAssertNil(settings.tonightOverrideDate)
    }

    @MainActor
    func testTonightAdjustmentClearsOnTheFollowingDay() throws {
        let calendar = localCalendar()
        let settings = AppSettings(defaults: freshDefaults())
        settings.enableTonightOverride(on: try localDate(21, 20, calendar: calendar), calendar: calendar)

        settings.clearExpiredTonightOverride(at: try localDate(21, 23, 59, calendar: calendar), calendar: calendar)
        XCTAssertNotNil(settings.tonightOverrideDate)

        let nextMorning = try localDate(22, 0, 1, calendar: calendar)
        XCTAssertFalse(settings.tonightOverridePending(at: nextMorning, calendar: calendar))
        settings.clearExpiredTonightOverride(at: nextMorning, calendar: calendar)
        XCTAssertNil(settings.tonightOverrideDate)
    }

    @MainActor
    func testTonightAdjustmentWithEqualTimesIsNeverActive() throws {
        let calendar = localCalendar()
        let settings = AppSettings(defaults: freshDefaults())
        let evening = try localDate(21, 20, calendar: calendar)
        settings.enableTonightOverride(on: evening, calendar: calendar)
        settings.updateTonightOverrideBedSeconds(settings.tonightOverrideStartSeconds)

        XCTAssertFalse(settings.tonightOverrideIsActive(at: evening, calendar: calendar))
        XCTAssertTrue(settings.tonightOverridePending(at: evening, calendar: calendar))
    }

    @MainActor
    func testUpdatingMaximumPersonalityToSameValueDoesNotPostChange() {
        let defaults = freshDefaults()
        let settings = AppSettings(defaults: defaults)
        var posts = 0
        let subscription = NotificationCenter.default
            .publisher(for: .beddySettingsDidChange, object: settings)
            .sink { _ in posts += 1 }
        defer { subscription.cancel() }

        settings.updateMaximumPersonality(settings.maximumPersonality)
        XCTAssertEqual(posts, 0)

        settings.updateMaximumPersonality(.insistent)
        XCTAssertEqual(posts, 1)
        settings.updateMaximumPersonality(.insistent)
        XCTAssertEqual(posts, 1)
    }

    @MainActor
    func testFutureTonightOverrideIsClearedAndNotPending() throws {
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        let dec14 = try XCTUnwrap(utc.date(from: DateComponents(year: 2026, month: 12, day: 14, hour: 20)))

        for futureValue in ["2026-12-16", "2030-06-15", "9999-12-31"] {
            let defaults = freshDefaults()
            defaults.set(futureValue, forKey: UserDefaultKeys.tonightOverrideDate.rawValue)
            defaults.set(Double(21 * 3_600), forKey: UserDefaultKeys.tonightOverrideStartTimeValue.rawValue)
            defaults.set(Double(23 * 3_600), forKey: UserDefaultKeys.tonightOverrideBedTimeValue.rawValue)
            let settings = AppSettings(defaults: defaults)

            XCTAssertFalse(settings.tonightOverridePending(at: dec14, calendar: utc), futureValue)
            XCTAssertFalse(settings.tonightOverrideIsActive(at: dec14, calendar: utc), futureValue)
            settings.clearExpiredTonightOverride(at: dec14, calendar: utc)
            XCTAssertNil(settings.tonightOverrideDate, futureValue)
            XCTAssertNil(defaults.object(forKey: UserDefaultKeys.tonightOverrideDate.rawValue), futureValue)
        }

        // Westward Date-Line flight: enabled at 22:00 Dec 15 in UTC+14, then evaluated in UTC-11 (Dec 14).
        var kiritimati = Calendar(identifier: .gregorian)
        kiritimati.timeZone = try XCTUnwrap(TimeZone(identifier: "Pacific/Kiritimati"))
        var pagoPago = Calendar(identifier: .gregorian)
        pagoPago.timeZone = try XCTUnwrap(TimeZone(identifier: "Pacific/Pago_Pago"))
        let flightInstant = try XCTUnwrap(
            kiritimati.date(from: DateComponents(year: 2026, month: 12, day: 15, hour: 22))
        )
        let flightSettings = AppSettings(defaults: freshDefaults())
        flightSettings.enableTonightOverride(on: flightInstant, calendar: kiritimati)
        XCTAssertTrue(flightSettings.tonightOverridePending(at: flightInstant, calendar: kiritimati))
        XCTAssertFalse(flightSettings.tonightOverridePending(at: flightInstant, calendar: pagoPago))
        flightSettings.clearExpiredTonightOverride(at: flightInstant, calendar: pagoPago)
        XCTAssertNil(flightSettings.tonightOverrideDate)

        // Valid active early-morning override (anchored yesterday) must remain pending and intact.
        let overnightSettings = AppSettings(defaults: freshDefaults())
        overnightSettings.updateStartSeconds(22 * 3_600)
        overnightSettings.updateBedSeconds(2 * 3_600)
        let dec15Early = try XCTUnwrap(
            utc.date(from: DateComponents(year: 2026, month: 12, day: 15, hour: 0, minute: 30))
        )
        overnightSettings.enableTonightOverride(on: dec15Early, calendar: utc)
        XCTAssertTrue(overnightSettings.tonightOverridePending(at: dec15Early, calendar: utc))
        overnightSettings.clearExpiredTonightOverride(at: dec15Early, calendar: utc)
        XCTAssertNotNil(overnightSettings.tonightOverrideDate)
    }

    @MainActor
    func testScheduleNamesSanitizeNewlinesAndControlCharsWhilePreservingEmojiAndUnicode() {
        let defaults = freshDefaults()
        defaults.set("Night\n\n\n\n\nShift", forKey: UserDefaultKeys.primaryScheduleName.rawValue)
        defaults.set("  Late\r\n\tHour\u{2028}Plan\u{2029} ", forKey: UserDefaultKeys.alternateScheduleName.rawValue)

        let settings = AppSettings(defaults: defaults)
        XCTAssertEqual(settings.primaryScheduleName, "Night Shift")
        XCTAssertEqual(settings.alternateScheduleName, "Late Hour Plan")

        XCTAssertEqual(settings.updatePrimaryScheduleName("\n\r\t\u{0000}"), "Regular")
        XCTAssertEqual(settings.updateAlternateScheduleName("A\u{0000}B\n\nC"), "A B C")

        // Preserve ZWJ family emoji, RTL Arabic, and CJK while capping at 30 grapheme clusters.
        let family30 = String(repeating: "👨‍👩‍👧‍👦", count: 30)
        XCTAssertEqual(settings.updatePrimaryScheduleName(family30 + "👨‍👩‍👧‍👦"), family30)
        XCTAssertEqual(settings.primaryScheduleName.count, 30)
        XCTAssertTrue(settings.primaryScheduleName.unicodeScalars.contains("\u{200D}"))

        let arabic = "مناوبة\nالليل"
        XCTAssertEqual(settings.updateAlternateScheduleName(arabic), "مناوبة الليل")

        // Strip Unicode BiDi control scalars while preserving ZWJ, ZWNJ, and RTL scripts.
        let bidiPoison = "Shift\u{202E}evil\u{202A}\u{202C}\u{2066}\u{2069}\u{200E}\u{200F}\u{061C}"
        XCTAssertEqual(settings.updatePrimaryScheduleName(bidiPoison), "Shiftevil")
        XCTAssertEqual(settings.updatePrimaryScheduleName("\u{202E}\u{2066}\u{200F}\u{061C}"), "Regular")
        XCTAssertEqual(settings.updateAlternateScheduleName("سه‌شنبه 👨‍👩‍👧‍👦"), "سه‌شنبه 👨‍👩‍👧‍👦")
        XCTAssertTrue(settings.alternateScheduleName.unicodeScalars.contains("\u{200D}"))
        XCTAssertTrue(settings.alternateScheduleName.unicodeScalars.contains("\u{200C}"))
    }

    @MainActor
    func testCorruptUserDefaultsRecoverSafelyWithoutSkippingOnboarding() {
        let defaults = freshDefaults()
        defaults.set("corrupt-personality", forKey: UserDefaultKeys.maximumPersonality.rawValue)
        defaults.set(Data([0xFF, 0x00, 0xAB]), forKey: UserDefaultKeys.startTimeValue.rawValue)
        defaults.set(Double.nan, forKey: UserDefaultKeys.bedTimeValue.rawValue)
        defaults.set(Double.infinity, forKey: UserDefaultKeys.alternateStartTimeValue.rawValue)
        defaults.set(-Double.infinity, forKey: UserDefaultKeys.alternateBedTimeValue.rawValue)
        defaults.set(true, forKey: UserDefaultKeys.frequency.rawValue)
        defaults.set(true, forKey: UserDefaultKeys.voiceVolume.rawValue)
        defaults.set(true, forKey: UserDefaultKeys.snoozeMinutes.rawValue)
        defaults.set("unknown-sound", forKey: UserDefaultKeys.selectedSound.rawValue)
        defaults.set(Data([0x01]), forKey: UserDefaultKeys.progressive.rawValue)

        let settings = AppSettings(defaults: defaults)
        XCTAssertEqual(settings.maximumPersonality, .zombie)
        XCTAssertEqual(settings.startSeconds, AppSettings.defaultStartSeconds)
        XCTAssertEqual(settings.bedSeconds, AppSettings.defaultBedSeconds)
        XCTAssertEqual(settings.alternateStartSeconds, AppSettings.defaultStartSeconds)
        XCTAssertEqual(settings.alternateBedSeconds, AppSettings.defaultBedSeconds)
        XCTAssertEqual(settings.frequencyMinutes, AppSettings.defaultFrequencyMinutes)
        XCTAssertEqual(settings.voiceVolume, AppSettings.defaultVoiceVolume)
        XCTAssertEqual(settings.snoozeMinutes, 30)
        XCTAssertEqual(settings.personality, .shy)
        XCTAssertFalse(settings.hasCompletedOnboarding)
        XCTAssertFalse(settings.hasActivatedSchedule)

        // Bool(true) in startTimeValue / bedTimeValue must also fall back to defaults instead of 1s.
        let boolDefaults = freshDefaults()
        boolDefaults.set(true, forKey: UserDefaultKeys.startTimeValue.rawValue)
        boolDefaults.set(false, forKey: UserDefaultKeys.bedTimeValue.rawValue)
        let boolSettings = AppSettings(defaults: boolDefaults)
        XCTAssertEqual(boolSettings.startSeconds, AppSettings.defaultStartSeconds)
        XCTAssertEqual(boolSettings.bedSeconds, AppSettings.defaultBedSeconds)
        XCTAssertFalse(boolSettings.hasCompletedOnboarding)
        XCTAssertFalse(boolSettings.hasActivatedSchedule)
    }

    @MainActor
    func testDaytimeAdjustmentPastMidnightCoversTheComingNightInEitherEditOrder() throws {
        let calendar = localCalendar()
        let calculator = ScheduleCalculator(calendar: calendar)
        let morning = try localDate(21, 10, calendar: calendar)
        for startFirst in [true, false] {
            let defaults = freshDefaults()
            let settings = AppSettings(defaults: defaults)
            settings.enableTonightOverride(on: morning, calendar: calendar)
            if startFirst {
                settings.updateTonightOverrideStartSeconds(30 * 60, at: morning, calendar: calendar)
            }
            settings.updateTonightOverrideBedSeconds(2 * 3_600, at: morning, calendar: calendar)
            if !startFirst {
                settings.updateTonightOverrideStartSeconds(30 * 60, at: morning, calendar: calendar)
            }

            // Read back what a relaunch would see.
            let restored = AppSettings(defaults: defaults)
            XCTAssertTrue(restored.tonightOverridePending(at: morning, calendar: calendar))
            let window = try XCTUnwrap(
                calculator.window(containingOrAfter: morning, schedule: restored.weeklySchedule))
            XCTAssertEqual(window.start, try localDate(22, 0, 30, calendar: calendar))
            XCTAssertEqual(window.end, try localDate(22, 2, calendar: calendar))
            // The evening it replaces stays quiet, and the one after is back to normal.
            XCTAssertEqual(
                calculator.window(containingOrAfter: window.end, schedule: restored.weeklySchedule)?.start,
                try localDate(22, 21, 30, calendar: calendar))
            XCTAssertEqual(restored.tonightOverrideExpiryDate(calendar: calendar), window.end)
        }
    }

    @MainActor
    func testAdjustmentReplacesARegularWindowThatBeginsAfterMidnight() throws {
        let calendar = localCalendar()
        let calculator = ScheduleCalculator(calendar: calendar)
        let evening = try localDate(21, 20, calendar: calendar)
        let morning = try localDate(22, 2, calendar: calendar)
        let followingNight = try localDate(23, 0, 30, calendar: calendar)
        let settings = AppSettings(defaults: freshDefaults())
        settings.updateStartSeconds(30 * 60)
        settings.updateBedSeconds(2 * 3_600)

        // Switching it on changes nothing until the times are edited.
        settings.enableTonightOverride(on: evening, calendar: calendar)
        XCTAssertEqual(settings.tonightOverrideStartSeconds, 30 * 60)
        XCTAssertEqual(settings.tonightOverrideBedSeconds, 2 * 3_600)
        let unchanged = calculator.window(containingOrAfter: evening, schedule: settings.weeklySchedule)
        XCTAssertEqual(unchanged?.start, try localDate(22, 0, 30, calendar: calendar))
        XCTAssertEqual(unchanged?.end, morning)
        XCTAssertEqual(
            calculator.window(containingOrAfter: morning, schedule: settings.weeklySchedule)?.start, followingNight)

        settings.updateTonightOverrideStartSeconds(22 * 3_600, at: evening, calendar: calendar)
        settings.updateTonightOverrideBedSeconds(23 * 3_600, at: evening, calendar: calendar)
        let earlier = try XCTUnwrap(
            calculator.window(containingOrAfter: evening, schedule: settings.weeklySchedule))
        XCTAssertEqual(earlier.start, try localDate(21, 22, calendar: calendar))
        XCTAssertEqual(earlier.end, try localDate(21, 23, calendar: calendar))
        // The usual 00:30 has moved, so it must not nudge as well.
        XCTAssertEqual(
            calculator.window(containingOrAfter: earlier.end, schedule: settings.weeklySchedule)?.start,
            followingNight)

        // The adjustment holds that window back until it would have ended.
        XCTAssertEqual(settings.tonightOverrideExpiryDate(calendar: calendar), morning)
        settings.clearExpiredTonightOverride(at: morning, calendar: calendar)
        XCTAssertNil(settings.tonightOverrideDate)
        XCTAssertEqual(
            calculator.window(containingOrAfter: morning, schedule: settings.weeklySchedule)?.start, followingNight)
    }

    @MainActor
    func testAdjustingTheSmallHoursAheadLeavesTheFollowingNightAlone() throws {
        let calendar = localCalendar()
        let calculator = ScheduleCalculator(calendar: calendar)
        let justAfterMidnight = try localDate(22, 0, 15, calendar: calendar)
        let settings = AppSettings(defaults: freshDefaults())
        settings.updateStartSeconds(30 * 60)
        settings.updateBedSeconds(2 * 3_600)

        settings.enableTonightOverride(on: justAfterMidnight, calendar: calendar)
        settings.updateTonightOverrideBedSeconds(3 * 3_600, at: justAfterMidnight, calendar: calendar)

        let window = try XCTUnwrap(
            calculator.window(containingOrAfter: justAfterMidnight, schedule: settings.weeklySchedule))
        XCTAssertEqual(window.start, try localDate(22, 0, 30, calendar: calendar))
        XCTAssertEqual(window.end, try localDate(22, 3, calendar: calendar))
        XCTAssertEqual(
            calculator.window(containingOrAfter: window.end, schedule: settings.weeklySchedule)?.start,
            try localDate(23, 0, 30, calendar: calendar))
        // It ends with this morning, so the coming night can be adjusted in its turn.
        XCTAssertEqual(settings.tonightOverrideExpiryDate(calendar: calendar), window.end)
    }

    @MainActor
    func testMovingARunningAfterMidnightAdjustmentEarlierKeepsTheSameNight() throws {
        let calendar = localCalendar()
        let calculator = ScheduleCalculator(calendar: calendar)
        let running = try localDate(22, 0, 45, calendar: calendar)
        let settings = AppSettings(defaults: freshDefaults())
        settings.updateStartSeconds(30 * 60)
        settings.updateBedSeconds(2 * 3_600)
        settings.enableTonightOverride(on: try localDate(21, 20, calendar: calendar), calendar: calendar)

        settings.updateTonightOverrideStartSeconds(23 * 3_600, at: running, calendar: calendar)

        let window = try XCTUnwrap(
            calculator.window(containingOrAfter: running, schedule: settings.weeklySchedule))
        XCTAssertEqual(window.start, try localDate(21, 23, calendar: calendar))
        XCTAssertEqual(window.end, try localDate(22, 2, calendar: calendar))
        XCTAssertEqual(
            calculator.window(containingOrAfter: window.end, schedule: settings.weeklySchedule)?.start,
            try localDate(23, 0, 30, calendar: calendar))
    }

    @MainActor
    func testEditingARunningAdjustmentAfterMidnightStaysWithItsNight() throws {
        let calendar = localCalendar()
        let calculator = ScheduleCalculator(calendar: calendar)
        let evening = try localDate(21, 20, calendar: calendar)
        let running = try localDate(22, 0, 30, calendar: calendar)
        let tomorrow = try localDate(22, 21, 30, calendar: calendar)
        let settings = AppSettings(defaults: freshDefaults())
        settings.enableTonightOverride(on: evening, calendar: calendar)
        settings.updateTonightOverrideStartSeconds(22 * 3_600, at: evening, calendar: calendar)
        settings.updateTonightOverrideBedSeconds(2 * 3_600, at: evening, calendar: calendar)

        // The usual 23:00 bedtime is over, but the adjusted night is not.
        settings.updateTonightOverrideBedSeconds(3 * 3_600, at: running, calendar: calendar)
        let extended = try XCTUnwrap(
            calculator.window(containingOrAfter: running, schedule: settings.weeklySchedule))
        XCTAssertEqual(extended.start, try localDate(21, 22, calendar: calendar))
        XCTAssertEqual(extended.end, try localDate(22, 3, calendar: calendar))
        XCTAssertEqual(
            calculator.window(containingOrAfter: extended.end, schedule: settings.weeklySchedule)?.start, tomorrow)

        // Times that are over by now mean the coming evening.
        settings.updateTonightOverrideBedSeconds(23 * 3_600 + 45 * 60, at: running, calendar: calendar)
        let coming = try XCTUnwrap(
            calculator.window(containingOrAfter: running, schedule: settings.weeklySchedule))
        XCTAssertEqual(coming.start, try localDate(22, 22, calendar: calendar))
        XCTAssertEqual(coming.end, try localDate(22, 23, 45, calendar: calendar))
    }

    @MainActor
    func testAdjustingAnAfterMidnightWindowInTheSmallHoursChangesOneNight() throws {
        let calendar = localCalendar()
        let calculator = ScheduleCalculator(calendar: calendar)
        let usualEnd = try localDate(22, 2, calendar: calendar)
        let followingNight = try localDate(23, 0, 30, calendar: calendar)
        // Before and during the usual 00:30 to 02:00.
        for minute in [15, 45] {
            let now = try localDate(22, 0, minute, calendar: calendar)
            let settings = AppSettings(defaults: freshDefaults())
            settings.updateStartSeconds(30 * 60)
            settings.updateBedSeconds(2 * 3_600)
            settings.enableTonightOverride(on: now, calendar: calendar)

            settings.updateTonightOverrideStartSeconds(23 * 3_600, at: now, calendar: calendar)
            let window = try XCTUnwrap(
                calculator.window(containingOrAfter: now, schedule: settings.weeklySchedule))
            XCTAssertEqual(window.start, try localDate(21, 23, calendar: calendar))
            XCTAssertEqual(window.end, usualEnd)
            XCTAssertEqual(
                calculator.window(containingOrAfter: usualEnd, schedule: settings.weeklySchedule)?.start,
                followingNight)

            // With both times over, they mean the coming evening, in place of the small hours after it.
            settings.updateTonightOverrideBedSeconds(23 * 3_600 + 30 * 60, at: now, calendar: calendar)
            let coming = try XCTUnwrap(
                calculator.window(containingOrAfter: now, schedule: settings.weeklySchedule))
            XCTAssertEqual(coming.start, try localDate(22, 23, calendar: calendar))
            XCTAssertEqual(coming.end, try localDate(22, 23, 30, calendar: calendar))
            XCTAssertEqual(
                calculator.window(containingOrAfter: coming.end, schedule: settings.weeklySchedule)?.start,
                try localDate(24, 0, 30, calendar: calendar))
        }
    }

    @MainActor
    func testAdjustingTheLastEveningBeforeDaySleepLeavesTheNextMorningAlone() throws {
        let calendar = localCalendar()
        let calculator = ScheduleCalculator(calendar: calendar)
        let settings = AppSettings(defaults: freshDefaults())
        // Tuesday 21 July is the last evening of day shifts. From Wednesday, sleep moves to the morning.
        settings.updateStartSeconds(22 * 3_600)
        settings.updateBedSeconds(23 * 3_600 + 30 * 60)
        settings.updateAlternateScheduleEnabled(true)
        for weekday in 1...7 {
            settings.updateAlternateScheduleWeekday(weekday, isSelected: (4...7).contains(weekday))
        }
        settings.updateAlternateStartSeconds(8 * 3_600)
        settings.updateAlternateBedSeconds(10 * 3_600)

        let evening = try localDate(21, 20, calendar: calendar)
        settings.enableTonightOverride(on: evening, calendar: calendar)
        settings.updateTonightOverrideStartSeconds(21 * 3_600, at: evening, calendar: calendar)
        let tonight = try XCTUnwrap(
            calculator.window(containingOrAfter: evening, schedule: settings.weeklySchedule))
        XCTAssertEqual(tonight.start, try localDate(21, 21, calendar: calendar))
        XCTAssertEqual(
            calculator.window(containingOrAfter: tonight.end, schedule: settings.weeklySchedule)?.start,
            try localDate(22, 8, calendar: calendar))

        // Moved to the morning and then, after midnight, back to last evening, it leaves both mornings alone.
        let smallHours = try localDate(22, 0, 30, calendar: calendar)
        settings.updateTonightOverrideBedSeconds(11 * 3_600, at: evening, calendar: calendar)
        settings.updateTonightOverrideStartSeconds(9 * 3_600, at: evening, calendar: calendar)
        settings.updateTonightOverrideStartSeconds(23 * 3_600, at: smallHours, calendar: calendar)
        settings.updateTonightOverrideBedSeconds(1 * 3_600, at: smallHours, calendar: calendar)
        XCTAssertEqual(
            calculator.window(containingOrAfter: smallHours, schedule: settings.weeklySchedule)?.start,
            try localDate(21, 23, calendar: calendar))
        for (from, morning) in try [
            (localDate(22, 1, calendar: calendar), 22), (localDate(22, 10, calendar: calendar), 23),
        ] {
            XCTAssertEqual(
                calculator.window(containingOrAfter: from, schedule: settings.weeklySchedule)?.start,
                try localDate(morning, 8, calendar: calendar))
        }
        settings.clearTonightOverride()

        // Later that evening the morning is next, and moving it past noon keeps it on Wednesday.
        let lateEvening = try localDate(21, 23, 45, calendar: calendar)
        settings.enableTonightOverride(on: lateEvening, calendar: calendar)
        XCTAssertEqual(settings.tonightOverrideStartSeconds, 8 * 3_600)
        settings.updateTonightOverrideBedSeconds(14 * 3_600, at: lateEvening, calendar: calendar)
        settings.updateTonightOverrideStartSeconds(12 * 3_600 + 30 * 60, at: lateEvening, calendar: calendar)
        let moved = try XCTUnwrap(
            calculator.window(containingOrAfter: lateEvening, schedule: settings.weeklySchedule))
        XCTAssertEqual(moved.start, try localDate(22, 12, 30, calendar: calendar))
        XCTAssertEqual(moved.end, try localDate(22, 14, calendar: calendar))
        XCTAssertEqual(
            calculator.window(containingOrAfter: moved.end, schedule: settings.weeklySchedule)?.start,
            try localDate(23, 8, calendar: calendar))
    }

    @MainActor
    func testAnAdjustmentStaysOnWhileItsTimesRunIntoTheNextSleep() throws {
        let calendar = localCalendar()
        let calculator = ScheduleCalculator(calendar: calendar)
        let settings = AppSettings(defaults: freshDefaults())
        // Nights from 22:00, but on Wednesday 22 July sleep is by day.
        settings.updateStartSeconds(22 * 3_600)
        settings.updateBedSeconds(1 * 3_600)
        settings.updateAlternateScheduleEnabled(true)
        for weekday in 1...7 {
            settings.updateAlternateScheduleWeekday(weekday, isSelected: weekday == 4)
        }
        settings.updateAlternateStartSeconds(8 * 3_600)
        settings.updateAlternateBedSeconds(16 * 3_600)

        let morning = try localDate(22, 9, 40, calendar: calendar)
        settings.enableTonightOverride(on: morning, calendar: calendar)
        settings.updateTonightOverrideStartSeconds(30 * 60, at: morning, calendar: calendar)
        // The bedtime is stepped down from 16:00, so the times cover this moment until it reads 09:00.
        for bedtime in stride(from: 15, through: 2, by: -1) {
            settings.updateTonightOverrideBedSeconds(bedtime * 3_600, at: morning, calendar: calendar)
            settings.clearExpiredTonightOverride(at: morning, calendar: calendar)
            XCTAssertNotNil(settings.tonightOverrideDate, "\(bedtime):00")
        }
        let window = calculator.window(containingOrAfter: morning, schedule: settings.weeklySchedule)
        XCTAssertEqual(window?.start, try localDate(23, 0, 30, calendar: calendar))
        XCTAssertEqual(window?.end, try localDate(23, 2, calendar: calendar))
    }

    @MainActor
    func testMovingTodaysDaySleepLeavesTomorrowsAlone() throws {
        let calendar = localCalendar()
        let calculator = ScheduleCalculator(calendar: calendar)
        let settings = AppSettings(defaults: freshDefaults())
        settings.updateStartSeconds(8 * 3_600)
        settings.updateBedSeconds(10 * 3_600)

        // This morning's window is over. A time still ahead today is today's, not tomorrow's.
        let noon = try localDate(22, 12, calendar: calendar)
        settings.enableTonightOverride(on: noon, calendar: calendar)
        settings.updateTonightOverrideBedSeconds(14 * 3_600, at: noon, calendar: calendar)
        settings.updateTonightOverrideStartSeconds(12 * 3_600 + 30 * 60, at: noon, calendar: calendar)
        let moved = try XCTUnwrap(calculator.window(containingOrAfter: noon, schedule: settings.weeklySchedule))
        XCTAssertEqual(moved.start, try localDate(22, 12, 30, calendar: calendar))
        XCTAssertEqual(moved.end, try localDate(22, 14, calendar: calendar))
        XCTAssertEqual(
            calculator.window(containingOrAfter: moved.end, schedule: settings.weeklySchedule)?.start,
            try localDate(23, 8, calendar: calendar))
    }

    @MainActor
    func testNewTimesAfterMidnightMeanTheNextTimeTheyComeRound() throws {
        let calendar = localCalendar()
        let calculator = ScheduleCalculator(calendar: calendar)
        let hour = 3_600
        let half = 30 * 60
        let daySleep = (8 * hour, 10 * hour)
        let smallHours = (half, 2 * hour)
        let lateEvening = (22 * hour, 23 * hour + half)
        // The usual window, a moment on 22 July, the new times, and when they should begin and end.
        let cases = try [
            (daySleep, localDate(22, 7, 30, calendar: calendar), lateEvening, (22, 22, 0), (22, 23, 30)),
            (daySleep, localDate(22, 7, 30, calendar: calendar), (22 * hour, 2 * hour), (22, 22, 0), (23, 2, 0)),
            (daySleep, localDate(22, 7, 30, calendar: calendar), (20 * hour, 22 * hour), (22, 20, 0), (22, 22, 0)),
            (daySleep, localDate(22, 6, 40, calendar: calendar), (half, 3 * hour), (23, 0, 30), (23, 3, 0)),
            ((5 * hour, 6 * hour), localDate(22, 2, 30, calendar: calendar), lateEvening, (22, 22, 0), (22, 23, 30)),
            (smallHours, localDate(22, 0, 20, calendar: calendar), lateEvening, (22, 22, 0), (22, 23, 30)),
            // The usual window is under way.
            (daySleep, localDate(22, 9, calendar: calendar), lateEvening, (22, 22, 0), (22, 23, 30)),
            (smallHours, localDate(22, 0, 45, calendar: calendar), lateEvening, (22, 22, 0), (22, 23, 30)),
        ]
        for (usual, now, new, begins, ends) in cases {
            for startFirst in [true, false] {
                let settings = AppSettings(defaults: freshDefaults())
                settings.updateStartSeconds(usual.0)
                settings.updateBedSeconds(usual.1)
                settings.enableTonightOverride(on: now, calendar: calendar)
                if startFirst {
                    settings.updateTonightOverrideStartSeconds(new.0, at: now, calendar: calendar)
                    settings.clearExpiredTonightOverride(at: now, calendar: calendar)
                }
                settings.updateTonightOverrideBedSeconds(new.1, at: now, calendar: calendar)
                settings.clearExpiredTonightOverride(at: now, calendar: calendar)
                settings.updateTonightOverrideStartSeconds(new.0, at: now, calendar: calendar)
                settings.clearExpiredTonightOverride(at: now, calendar: calendar)

                let context = "\(usual) to \(new) at \(now), \(startFirst)"
                XCTAssertTrue(settings.tonightOverridePending(at: now, calendar: calendar), context)
                let window = calculator.window(containingOrAfter: now, schedule: settings.weeklySchedule)
                XCTAssertEqual(
                    window?.start, try localDate(begins.0, begins.1, begins.2, calendar: calendar), context)
                XCTAssertEqual(window?.end, try localDate(ends.0, ends.1, ends.2, calendar: calendar), context)
            }
        }
    }

    @MainActor
    func testCuttingTheUsualSmallHoursShortEndsThatNight() throws {
        let calendar = localCalendar()
        let running = try localDate(22, 0, 45, calendar: calendar)
        let settings = AppSettings(defaults: freshDefaults())
        settings.updateStartSeconds(30 * 60)
        settings.updateBedSeconds(2 * 3_600)
        settings.enableTonightOverride(on: running, calendar: calendar)
        settings.updateTonightOverrideBedSeconds(40 * 60, at: running, calendar: calendar)
        settings.clearExpiredTonightOverride(at: running, calendar: calendar)

        XCTAssertEqual(
            ScheduleCalculator(calendar: calendar)
                .window(containingOrAfter: running, schedule: settings.weeklySchedule)?.start,
            try localDate(23, 0, 30, calendar: calendar))
        // The adjustment holds the usual window back until it would have ended.
        XCTAssertEqual(
            settings.tonightOverrideExpiryDate(calendar: calendar), try localDate(22, 2, calendar: calendar))
    }

    @MainActor
    func testAnEarlierBedtimeThatIsOverMeansTheNextTimeItComesRound() throws {
        let calendar = localCalendar()
        let calculator = ScheduleCalculator(calendar: calendar)
        let hour = 3_600
        let half = 30 * 60
        // The usual window, tonight's times and when they were set, then a new bedtime and when it was set.
        let cases = try [
            (
                (21 * hour + half, 23 * hour), (half, 2 * hour), localDate(21, 20, calendar: calendar),
                hour, localDate(22, 1, 15, calendar: calendar),
                localDate(23, 0, 30, calendar: calendar), localDate(23, 1, calendar: calendar)
            ),
            (
                (half, 2 * hour), (23 * hour + 45 * 60, 2 * hour), localDate(21, 23, 50, calendar: calendar),
                0, localDate(22, 0, 5, calendar: calendar),
                localDate(22, 23, 45, calendar: calendar), localDate(23, 0, calendar: calendar)
            ),
            (
                (8 * hour, 10 * hour), (22 * hour, 2 * hour), localDate(21, 20, calendar: calendar),
                23 * hour + half, localDate(22, 1, calendar: calendar),
                localDate(22, 22, calendar: calendar), localDate(22, 23, 30, calendar: calendar)
            ),
        ]
        for (usual, tonight, setAt, newBedtime, movedAt, begins, ends) in cases {
            let settings = AppSettings(defaults: freshDefaults())
            settings.updateStartSeconds(usual.0)
            settings.updateBedSeconds(usual.1)
            settings.enableTonightOverride(on: setAt, calendar: calendar)
            settings.updateTonightOverrideStartSeconds(tonight.0, at: setAt, calendar: calendar)
            settings.updateTonightOverrideBedSeconds(tonight.1, at: setAt, calendar: calendar)
            XCTAssertEqual(
                calculator.window(containingOrAfter: movedAt, schedule: settings.weeklySchedule)?.contains(movedAt),
                true)

            settings.updateTonightOverrideBedSeconds(newBedtime, at: movedAt, calendar: calendar)
            settings.clearExpiredTonightOverride(at: movedAt, calendar: calendar)
            let window = calculator.window(containingOrAfter: movedAt, schedule: settings.weeklySchedule)
            XCTAssertEqual(window?.start, begins, "\(usual) to \(tonight)")
            XCTAssertEqual(window?.end, ends, "\(usual) to \(tonight)")
        }
    }

    @MainActor
    func testTimesThatCoverThisMomentAreInForceNow() throws {
        let calendar = localCalendar()
        let calculator = ScheduleCalculator(calendar: calendar)
        let begins = try localDate(21, 21, 30, calendar: calendar)
        for isNightOff in [false, true] {
            // The usual window is over on both sides of midnight.
            for now in try [localDate(21, 23, 50, calendar: calendar), localDate(22, 0, 20, calendar: calendar)] {
                let settings = AppSettings(defaults: freshDefaults())
                settings.updateActiveWeekday(3, isActive: !isNightOff)
                settings.enableTonightOverride(on: now, calendar: calendar)
                settings.updateTonightOverrideBedSeconds(45 * 60, at: now, calendar: calendar)

                let window = try XCTUnwrap(
                    calculator.window(containingOrAfter: now, schedule: settings.weeklySchedule))
                XCTAssertEqual(window.start, begins, "at \(now)")
                XCTAssertEqual(window.end, try localDate(22, 0, 45, calendar: calendar), "at \(now)")
                XCTAssertEqual(
                    calculator.window(containingOrAfter: window.end, schedule: settings.weeklySchedule)?.start,
                    try localDate(22, 21, 30, calendar: calendar), "at \(now)")
            }
        }
    }

    /// The time fields send every digit and click. Only the finished times may decide the outcome.
    @MainActor
    func testHalfTypedTimesLeaveNoTrace() throws {
        let calendar = localCalendar()
        let hour = 3_600
        let half = 30 * 60
        func steps(from old: Int, to new: Int) -> [[Int]] {
            let hours = new / hour * hour
            let minutes = new % hour
            return [
                [new],
                [hours + old % hour, new],
                [old / hour * hour + minutes, new],
                // Digit by digit: 2, 22, 22:3, 22:30.
                [new / hour / 10 * hour + old % hour, hours + old % hour, hours + minutes / 600 * 60, new],
            ]
        }
        let moments = try [(21, 23, 45), (22, 0, 20), (22, 0, 45), (22, 9, 0)].map {
            try localDate($0.0, $0.1, $0.2, calendar: calendar)
        }
        let usuals = [(21 * hour + half, 23 * hour), (22 * hour, hour), (half, 2 * hour), (8 * hour, 10 * hour)]
        let edits = [
            (20 * hour, 22 * hour + half), (22 * hour + half, half), (23 * hour, 45 * 60), (15 * 60, 50 * 60),
            (9 * hour + 15 * 60, 11 * hour),
        ]
        for usual in usuals {
            let defaults = freshDefaults()
            let settings = AppSettings(defaults: defaults)
            settings.updateStartSeconds(usual.0)
            settings.updateBedSeconds(usual.1)
            for now in moments {
                func enter(_ values: [Int], isStart: Bool, _ context: String) {
                    for value in values {
                        if isStart {
                            settings.updateTonightOverrideStartSeconds(value, at: now, calendar: calendar)
                        } else {
                            settings.updateTonightOverrideBedSeconds(value, at: now, calendar: calendar)
                        }
                        settings.clearExpiredTonightOverride(at: now, calendar: calendar)
                        XCTAssertNotNil(settings.tonightOverrideDate, "\(context) switched off at \(value)")
                    }
                }
                for (start, bed) in edits {
                    settings.clearTonightOverride()
                    settings.enableTonightOverride(on: now, calendar: calendar)
                    let old = (settings.tonightOverrideStartSeconds, settings.tonightOverrideBedSeconds)
                    enter([start], isStart: true, "whole")
                    enter([bed], isStart: false, "whole")
                    let expected = settings.weeklySchedule

                    for (style, (starts, beds)) in zip(steps(from: old.0, to: start), steps(from: old.1, to: bed))
                        .enumerated()
                    {
                        for startFirst in [true, false] {
                            settings.clearTonightOverride()
                            settings.enableTonightOverride(on: now, calendar: calendar)
                            let context = "\(usual) at \(now) to \(start)-\(bed), style \(style), \(startFirst)"
                            enter(startFirst ? starts : beds, isStart: startFirst, context)
                            if style == 1 {
                                // A relaunch between the two fields changes nothing either.
                                let relaunched = AppSettings(defaults: defaults)
                                XCTAssertEqual(relaunched.weeklySchedule, settings.weeklySchedule, context)
                            }
                            enter(startFirst ? beds : starts, isStart: !startFirst, context)
                            XCTAssertEqual(settings.weeklySchedule, expected, context)
                        }
                    }
                }
            }
        }
    }

    @MainActor
    func testTheComingEveningCanBeSetWhileAnAdjustedNightIsStillRunning() throws {
        let calendar = localCalendar()
        let calculator = ScheduleCalculator(calendar: calendar)
        let evening = try localDate(21, 20, calendar: calendar)
        let running = try localDate(22, 0, 30, calendar: calendar)
        let settings = AppSettings(defaults: freshDefaults())
        settings.enableTonightOverride(on: evening, calendar: calendar)
        settings.updateTonightOverrideStartSeconds(22 * 3_600, at: evening, calendar: calendar)
        settings.updateTonightOverrideBedSeconds(2 * 3_600, at: evening, calendar: calendar)

        settings.updateTonightOverrideStartSeconds(21 * 3_600, at: running, calendar: calendar)
        settings.updateTonightOverrideBedSeconds(22 * 3_600 + 30 * 60, at: running, calendar: calendar)

        let window = try XCTUnwrap(
            calculator.window(containingOrAfter: running, schedule: settings.weeklySchedule))
        XCTAssertEqual(window.start, try localDate(22, 21, calendar: calendar))
        XCTAssertEqual(window.end, try localDate(22, 22, 30, calendar: calendar))
        XCTAssertEqual(
            calculator.window(containingOrAfter: window.end, schedule: settings.weeklySchedule)?.start,
            try localDate(23, 21, 30, calendar: calendar))
    }

    @MainActor
    func testAnAdjustedNightOffInTheSmallHoursBelongsToTheEveningBefore() throws {
        let calendar = localCalendar()
        let calculator = ScheduleCalculator(calendar: calendar)
        let justAfterMidnight = try localDate(22, 0, 5, calendar: calendar)
        let running = try localDate(22, 0, 45, calendar: calendar)
        let settings = AppSettings(defaults: freshDefaults())
        settings.updateStartSeconds(30 * 60)
        settings.updateBedSeconds(2 * 3_600)
        settings.updateActiveWeekday(3, isActive: false)

        settings.enableTonightOverride(on: justAfterMidnight, calendar: calendar)
        XCTAssertEqual(
            calculator.window(containingOrAfter: justAfterMidnight, schedule: settings.weeklySchedule)?.start,
            try localDate(22, 0, 30, calendar: calendar))
        settings.updateTonightOverrideStartSeconds(23 * 3_600, at: running, calendar: calendar)

        let window = try XCTUnwrap(
            calculator.window(containingOrAfter: running, schedule: settings.weeklySchedule))
        XCTAssertEqual(window.start, try localDate(21, 23, calendar: calendar))
        XCTAssertEqual(window.end, try localDate(22, 2, calendar: calendar))
        XCTAssertEqual(
            calculator.window(containingOrAfter: window.end, schedule: settings.weeklySchedule)?.start,
            try localDate(23, 0, 30, calendar: calendar))
    }

    @MainActor
    func testAdjustingALateWeekendNightLeavesSundayNightAlone() throws {
        let calendar = localCalendar()
        let calculator = ScheduleCalculator(calendar: calendar)
        let saturday = try localDate(25, 20, calendar: calendar)
        let sunday = try localDate(26, 0, 15, calendar: calendar)
        for (moment, start, bed, expectedStart, expectedEnd) in try [
            (saturday, 23, 1, localDate(25, 23, calendar: calendar), localDate(26, 1, calendar: calendar)),
            (saturday, 1, 3, localDate(26, 1, calendar: calendar), localDate(26, 3, calendar: calendar)),
            (sunday, 23, 1, localDate(25, 23, calendar: calendar), localDate(26, 1, calendar: calendar)),
            (sunday, 1, 3, localDate(26, 1, calendar: calendar), localDate(26, 3, calendar: calendar)),
        ] {
            let settings = AppSettings(defaults: freshDefaults())
            settings.updateAlternateScheduleEnabled(true)
            settings.updateAlternateStartSeconds(30 * 60)
            settings.updateAlternateBedSeconds(2 * 3_600)
            for weekday in 1...7 { settings.updateAlternateScheduleWeekday(weekday, isSelected: weekday > 5) }

            settings.enableTonightOverride(on: moment, calendar: calendar)
            XCTAssertEqual(settings.tonightOverrideStartSeconds, 30 * 60)
            XCTAssertEqual(settings.tonightOverrideBedSeconds, 2 * 3_600)
            settings.updateTonightOverrideStartSeconds(start * 3_600, at: moment, calendar: calendar)
            settings.updateTonightOverrideBedSeconds(bed * 3_600, at: moment, calendar: calendar)

            let window = try XCTUnwrap(
                calculator.window(containingOrAfter: moment, schedule: settings.weeklySchedule))
            XCTAssertEqual(window.start, expectedStart)
            XCTAssertEqual(window.end, expectedEnd)
            XCTAssertEqual(
                calculator.window(containingOrAfter: window.end, schedule: settings.weeklySchedule)?.start,
                try localDate(26, 21, 30, calendar: calendar))
            XCTAssertEqual(
                settings.tonightOverrideExpiryDate(calendar: calendar),
                max(expectedEnd, try localDate(26, 2, calendar: calendar)))
        }
    }

    @MainActor
    func testAdjustingANightOffStartsFromTimesThatMakeAWindow() throws {
        let calendar = localCalendar()
        let evening = (start: AppSettings.defaultStartSeconds, bed: AppSettings.defaultBedSeconds)
        let off = (start: 0, bed: 0)
        // Tuesday 21 July uses the other schedule, and one of the two is a night off.
        for (regular, other, tuesday) in [(evening, off, 3), (off, evening, 4)] {
            let settings = AppSettings(defaults: freshDefaults())
            settings.updateStartSeconds(regular.start)
            settings.updateBedSeconds(regular.bed)
            settings.updateAlternateScheduleEnabled(true)
            for weekday in 1...7 {
                settings.updateAlternateScheduleWeekday(weekday, isSelected: weekday == tuesday)
            }
            settings.updateAlternateStartSeconds(other.start)
            settings.updateAlternateBedSeconds(other.bed)

            settings.enableTonightOverride(on: try localDate(21, 20, calendar: calendar), calendar: calendar)

            XCTAssertEqual(settings.tonightOverrideStartSeconds, evening.start)
            XCTAssertEqual(settings.tonightOverrideBedSeconds, evening.bed)
        }
    }

    @MainActor
    func testAdjustingALateNightAfterAnEveningBedtimeChangesNothingByItself() throws {
        let calendar = localCalendar()
        let calculator = ScheduleCalculator(calendar: calendar)
        let half = 30 * 60
        let fridayNight = try localDate(25, 0, 30, calendar: calendar)
        // Thursday's 21:30 to 23:00 is over, and Friday night's 00:30 to 02:00 is a day away.
        for (hour, minute) in [(0, 15), (1, 15), (9, 0)] {
            let now = try localDate(24, hour, minute, calendar: calendar)
            let settings = AppSettings(defaults: freshDefaults())
            settings.updateAlternateScheduleEnabled(true)
            settings.updateAlternateStartSeconds(half)
            settings.updateAlternateBedSeconds(4 * half)
            for weekday in 1...7 { settings.updateAlternateScheduleWeekday(weekday, isSelected: weekday > 5) }
            func nextStart(after date: Date) -> Date? {
                calculator.window(containingOrAfter: date, schedule: settings.weeklySchedule)?.start
            }

            settings.enableTonightOverride(on: now, calendar: calendar)
            XCTAssertEqual(settings.tonightOverrideStartSeconds, half)
            XCTAssertEqual(settings.tonightOverrideBedSeconds, 4 * half)
            XCTAssertEqual(nextStart(after: now), fridayNight, "\(now)")

            // Other small hours still ahead mean this morning, and Friday night stays as it was.
            guard hour < 9 else { continue }
            settings.updateTonightOverrideStartSeconds(45 * 60, at: now, calendar: calendar)
            settings.updateTonightOverrideBedSeconds(3 * half, at: now, calendar: calendar)
            XCTAssertEqual(nextStart(after: now), try localDate(24, 0, 45, calendar: calendar), "\(now)")
            XCTAssertEqual(nextStart(after: try localDate(24, 1, 30, calendar: calendar)), fridayNight, "\(now)")

            settings.updateTonightOverrideBedSeconds(4 * half, at: now, calendar: calendar)
            settings.updateTonightOverrideStartSeconds(half, at: now, calendar: calendar)
            XCTAssertEqual(nextStart(after: now), fridayNight, "\(now)")
        }
    }

    /// Settings with regular and other times in minutes after midnight.
    @MainActor
    private func settings(regular: (Int, Int), other: (Int, Int), on weekdays: Set<Int>) -> AppSettings {
        let settings = AppSettings(defaults: freshDefaults())
        settings.updateStartSeconds(regular.0 * 60)
        settings.updateBedSeconds(regular.1 * 60)
        settings.updateAlternateScheduleEnabled(!weekdays.isEmpty)
        settings.updateAlternateStartSeconds(other.0 * 60)
        settings.updateAlternateBedSeconds(other.1 * 60)
        for weekday in 1...7 {
            settings.updateAlternateScheduleWeekday(weekday, isSelected: weekdays.contains(weekday))
        }
        return settings
    }

    @MainActor
    private func windows(ahead count: Int, of date: Date, in settings: AppSettings, calendar: Calendar) -> [[Date]] {
        let calculator = ScheduleCalculator(calendar: calendar)
        var moment = date
        var windows: [[Date]] = []
        while windows.count < count,
            let window = calculator.window(containingOrAfter: moment, schedule: settings.weeklySchedule)
        {
            windows.append([window.start, window.end])
            moment = window.end
        }
        return windows
    }

    @MainActor
    func testSwitchingAnAdjustmentOnOnlyAddsAWindowToANightWithoutOne() throws {
        let calendar = localCalendar()
        let evening = (1_290, 1_380)
        let late = (1_380, 30)
        let smallHours = (30, 120)
        let morning = (360, 420)
        // The regular and the other times, the weekdays with the other times, a night off, the moment, and the
        // start of the window that is added.
        let cases: [((Int, Int), (Int, Int), Set<Int>, Int?, (Int, Int, Int), (Int, Int, Int)?)] = [
            (evening, evening, [], nil, (21, 20, 0), nil),
            (evening, evening, [], nil, (21, 23, 30), nil),
            (late, late, [], nil, (22, 0, 10), nil),
            (smallHours, smallHours, [], nil, (22, 0, 10), nil),
            (smallHours, smallHours, [], nil, (22, 3, 0), nil),
            (morning, morning, [], nil, (21, 17, 0), nil),
            // Last night's bedtime is over, and tonight's times cover this time of night or lie just ahead of it.
            (evening, late, [6], nil, (24, 0, 10), nil),
            (evening, morning, [3], 2, (20, 0, 10), nil),
            // Tonight is followed by tomorrow's own sleep, a few hours later or before tonight's is over.
            (morning, late, [2, 3], nil, (21, 20, 0), nil),
            ((300, 360), (1_380, 330), [2, 3], nil, (21, 20, 0), nil),
            // Wednesday is a night off. Tuesday's bedtime is over, so its night is not the one that gains a window.
            (late, evening, [3], 4, (22, 0, 10), (22, 23, 0)),
            (smallHours, evening, [3], 4, (22, 0, 10), (23, 0, 30)),
            // After Tuesday's morning sleep there is nothing until Wednesday evening.
            (evening, morning, [3], nil, (21, 17, 0), (22, 6, 0)),
        ]
        for (regular, other, weekdays, nightOff, moment, added) in cases {
            let now = try localDate(moment.0, moment.1, moment.2, calendar: calendar)
            let settings = settings(regular: regular, other: other, on: weekdays)
            if let nightOff { settings.updateActiveWeekday(nightOff, isActive: false) }
            let before = windows(ahead: 4, of: now, in: settings, calendar: calendar)

            settings.enableTonightOverride(on: now, calendar: calendar)
            settings.clearExpiredTonightOverride(at: now, calendar: calendar)

            let context = "\(regular) and \(other) at \(moment)"
            XCTAssertTrue(settings.tonightOverridePending(at: now, calendar: calendar), context)
            let after = windows(ahead: added == nil ? 4 : 5, of: now, in: settings, calendar: calendar)
            XCTAssertEqual(after.filter { before.contains($0) }, before, context)
            let start = try added.map { try localDate($0.0, $0.1, $0.2, calendar: calendar) }
            XCTAssertEqual(after.filter { !before.contains($0) }.map { $0[0] }, start.map { [$0] } ?? [], context)
        }
    }

    @MainActor
    func testAnAdjustmentReplacesItsOwnNightAndNoOther() throws {
        let calendar = localCalendar()
        // The regular and the other times, the weekdays with the other times, the moment, the new times, and
        // when the next two windows begin.
        let cases: [((Int, Int), (Int, Int), Set<Int>, (Int, Int, Int), (Int, Int), [(Int, Int, Int)])] = [
            // On Friday morning an afternoon is Friday's, because Friday has a window of its own.
            ((240, 300), (1_080, 1_140), [1, 6, 7], (24, 9, 0), (950, 1_010), [(24, 15, 50), (25, 18, 0)]),
            ((30, 120), (720, 840), [6], (24, 9, 0), (750, 870), [(24, 12, 30), (26, 0, 30)]),
            // More of the same small hours are still last night's.
            ((30, 120), (30, 120), [], (22, 3, 0), (240, 300), [(22, 4, 0), (23, 0, 30)]),
            // An earlier start tonight leaves tomorrow's own sleep alone.
            ((360, 420), (1_380, 30), [2, 3], (21, 20, 0), (1_350, 0), [(21, 22, 30), (22, 6, 0)]),
            // Tomorrow's early sleep is the rest of tonight when tonight has no other.
            ((480, 600), (30, 120), [4], (21, 20, 0), (1_320, 1_380), [(21, 22, 0), (23, 8, 0)]),
            ((1_320, 1_320), (360, 420), [4, 5], (21, 20, 0), (1_350, 1_410), [(21, 22, 30), (23, 6, 0)]),
        ]
        for (regular, other, weekdays, moment, new, starts) in cases {
            for startFirst in [true, false] {
                let now = try localDate(moment.0, moment.1, moment.2, calendar: calendar)
                let settings = settings(regular: regular, other: other, on: weekdays)
                settings.enableTonightOverride(on: now, calendar: calendar)
                if startFirst {
                    settings.updateTonightOverrideStartSeconds(new.0 * 60, at: now, calendar: calendar)
                }
                settings.updateTonightOverrideBedSeconds(new.1 * 60, at: now, calendar: calendar)
                settings.updateTonightOverrideStartSeconds(new.0 * 60, at: now, calendar: calendar)

                XCTAssertEqual(
                    windows(ahead: 2, of: now, in: settings, calendar: calendar).map { $0[0] },
                    try starts.map { try localDate($0.0, $0.1, $0.2, calendar: calendar) },
                    "\(regular) and \(other) at \(moment), \(startFirst)")
            }
        }
    }

    /// Settings as an earlier release left them, when a weekday was the day that a window began on.
    @MainActor
    private func settingsBeforeNights(
        in defaults: UserDefaults? = nil, _ configure: (AppSettings) throws -> Void
    ) rethrows -> UserDefaults {
        let defaults = defaults ?? freshDefaults()
        try configure(AppSettings(defaults: defaults))
        defaults.removeObject(forKey: UserDefaultKeys.weekdaysNameNights.rawValue)
        return defaults
    }

    @MainActor
    func testUpdatingMovesWeekdaysToTheirNightsAndKeepsEveryReminder() throws {
        typealias Minutes = (start: Int, bed: Int)
        let calendar = localCalendar()
        let calculator = ScheduleCalculator(calendar: calendar)
        let small: Minutes = (30, 120)
        let smaller: Minutes = (90, 180)
        let evening: Minutes = (1_320, 1_380)
        let off: Minutes = (0, 0)
        let all = Set(1...7)
        // The regular and the other times, the days in use and the other days, before and after.
        let cases: [(Minutes, Minutes, before: (Set<Int>, Set<Int>), after: (Set<Int>, Set<Int>))] = [
            (small, small, ([7], []), ([6], [])),
            (small, smaller, (all, [7, 1]), (all, [6, 7])),
            (small, off, (all, [6]), (all, [5])),
            (small, evening, ([7], []), ([6], [])),
            (evening, small, ([1, 2, 3, 4, 5, 7], [7]), ([1, 2, 3, 4, 5, 6], [6])),
            (evening, (480, 600), (all, [7, 1]), (all, [7, 1])),
            (evening, (1_410, 60), ([6, 7], [7]), ([6, 7], [7])),
            // A sleep in the morning keeps its date, and so do small hours beside one.
            ((300, 420), small, ([7], []), ([7], [])),
            ((480, 540), small, (all, [7, 1]), (all, [7, 1])),
            (small, (480, 540), ([2, 3, 7], [3]), ([2, 3, 7], [3])),
        ]
        for (regular, other, before, after) in cases {
            let defaults = settingsBeforeNights { settings in
                settings.updateStartSeconds(regular.start * 60)
                settings.updateBedSeconds(regular.bed * 60)
                for weekday in 1...7 { settings.updateActiveWeekday(weekday, isActive: before.0.contains(weekday)) }
                settings.updateAlternateScheduleEnabled(!before.1.isEmpty)
                settings.updateAlternateStartSeconds(other.start * 60)
                settings.updateAlternateBedSeconds(other.bed * 60)
                for weekday in 1...7 {
                    settings.updateAlternateScheduleWeekday(weekday, isSelected: before.1.contains(weekday))
                }
            }
            for launch in 1...2 {
                let settings = AppSettings(defaults: defaults)
                let context = "\(regular) \(other) \(before), launch \(launch)"
                XCTAssertEqual(settings.activeWeekdays, after.0, context)
                XCTAssertEqual(settings.alternateScheduleWeekdays, after.1, context)

                var moment = try localDate(6, 0, calendar: calendar)
                for day in 6...26 {
                    let weekday = calendar.component(.weekday, from: try localDate(day, 12, calendar: calendar))
                    let times = before.1.contains(weekday) ? other : regular
                    guard before.0.contains(weekday), times.start != times.bed else { continue }
                    let window = calculator.window(containingOrAfter: moment, schedule: settings.weeklySchedule)
                    XCTAssertEqual(window?.start, try localDate(day, 0, times.start, calendar: calendar), context)
                    moment = try XCTUnwrap(window?.end)
                }
            }
        }
    }

    @MainActor
    func testUpdatingLeavesWeekdaysAloneWhenTwoSchedulesWouldShareANight() throws {
        let calendar = localCalendar()
        let calculator = ScheduleCalculator(calendar: calendar)
        let defaults = settingsBeforeNights { settings in
            settings.updateStartSeconds(22 * 3_600)
            settings.updateBedSeconds(23 * 3_600)
            settings.updateAlternateScheduleEnabled(true)
            settings.updateAlternateStartSeconds(30 * 60)
            settings.updateAlternateBedSeconds(2 * 3_600)
            for weekday in 1...7 { settings.updateAlternateScheduleWeekday(weekday, isSelected: weekday > 5) }
        }
        let settings = AppSettings(defaults: defaults)
        XCTAssertEqual(settings.activeWeekdays, Set(1...7))
        XCTAssertEqual(settings.alternateScheduleWeekdays, [6, 7])
        XCTAssertTrue(defaults.bool(forKey: UserDefaultKeys.weekdaysNameNights.rawValue))
        // Friday and Saturday night are the late ones, as their weekdays say.
        var moment = try localDate(23, 12, calendar: calendar)
        for (day, hour, minute) in [(23, 22, 0), (25, 0, 30), (26, 0, 30), (26, 22, 0)] {
            let window = try XCTUnwrap(
                calculator.window(containingOrAfter: moment, schedule: settings.weeklySchedule))
            XCTAssertEqual(window.start, try localDate(day, hour, minute, calendar: calendar))
            moment = window.end
        }
    }

    @MainActor
    func testUpdatingMovesARotationThatBeginsAfterMidnight() throws {
        let calendar = localCalendar()
        // Nights off move with the small hours. Beside evenings or mornings the cycle stays where it is.
        for (otherStart, otherBed, day, weekdays) in [
            (0, 0, 19, [1, 2, 3, 4, 5, 7]), (22, 23, 20, Array(1...6)), (8, 9, 20, Array(1...6)),
        ] {
            let defaults = try settingsBeforeNights { settings in
                settings.updateStartSeconds(30 * 60)
                settings.updateBedSeconds(2 * 3_600)
                settings.updateActiveWeekday(7, isActive: false)
                settings.updateAlternateScheduleEnabled(true)
                settings.updateAlternateSchedulePattern(.rotatingCycle)
                settings.updateAlternateStartSeconds(otherStart * 3_600)
                settings.updateAlternateBedSeconds(otherBed * 3_600)
                settings.updateRotationAnchorDate(try localDate(20, 12, calendar: calendar), calendar: calendar)
            }
            for _ in 1...2 {
                let settings = AppSettings(defaults: defaults)
                XCTAssertEqual(settings.rotationAnchorDate, try localDate(day, 0, calendar: calendar))
                XCTAssertEqual(settings.activeWeekdays, Set(weekdays))
            }
        }
    }

    @MainActor
    func testUpdatingMovesTheDaysThatAreSwitchedOffToo() throws {
        let calendar = localCalendar()
        let calculator = ScheduleCalculator(calendar: calendar)
        let defaults = try settingsBeforeNights { settings in
            settings.updateStartSeconds(30 * 60)
            settings.updateBedSeconds(90 * 60)
            settings.updateAlternateStartSeconds(2 * 3_600)
            settings.updateAlternateBedSeconds(3 * 3_600)
            for weekday in 1...7 { settings.updateAlternateScheduleWeekday(weekday, isSelected: weekday == 6) }
            settings.updateRotationAnchorDate(try localDate(20, 12, calendar: calendar), calendar: calendar)
            settings.updateRotationPrimaryDays(2)
            settings.updateRotationAlternateDays(1)
        }
        let settings = AppSettings(defaults: defaults)
        // Switched on later, both patterns begin on the dates that they always have.
        settings.updateAlternateScheduleEnabled(true)
        for (pattern, lateDays) in [
            (AlternateSchedulePattern.selectedWeekdays, [24]), (.rotatingCycle, [22, 25]),
        ] {
            settings.updateAlternateSchedulePattern(pattern)
            for day in 20...26 {
                let window = calculator.window(
                    containingOrAfter: try localDate(day, 0, calendar: calendar), schedule: settings.weeklySchedule)
                let start =
                    lateDays.contains(day)
                    ? try localDate(day, 2, calendar: calendar) : try localDate(day, 0, 30, calendar: calendar)
                XCTAssertEqual(window?.start, start, "\(pattern)")
            }
        }
    }

    /// Saves nothing more after a number of changes, as when the app is forced to quit.
    private final class InterruptedDefaults: UserDefaults, @unchecked Sendable {
        var changesLeft = Int.max

        override func set(_ value: Any?, forKey key: String) {
            guard changesLeft > 0 else { return }
            changesLeft -= 1
            super.set(value, forKey: key)
        }

        override func set(_ value: Bool, forKey key: String) { set(value as Any?, forKey: key) }
        override func set(_ value: Int, forKey key: String) { set(value as Any?, forKey: key) }
        override func set(_ value: Double, forKey key: String) { set(value as Any?, forKey: key) }

        override func removeObject(forKey key: String) {
            guard changesLeft > 0 else { return }
            changesLeft -= 1
            super.removeObject(forKey: key)
        }
    }

    @MainActor
    func testAnUpdateThatIsCutShortFinishesAtTheNextLaunch() throws {
        let calendar = localCalendar()
        let monday = try localDate(20, 0, calendar: calendar)
        let sunday = try localDate(19, 0, calendar: calendar)
        let earlierSuite = makeIsolatedSuiteName(prefix: "BeddyButlerBeforeUpdate")
        let earlier = settingsBeforeNights(in: try XCTUnwrap(UserDefaults(suiteName: earlierSuite))) { settings in
            settings.updateStartSeconds(30 * 60)
            settings.updateBedSeconds(2 * 3_600)
            settings.updateActiveWeekday(1, isActive: false)
            for weekday in 1...7 { settings.updateAlternateScheduleWeekday(weekday, isSelected: weekday == 7) }
            settings.updateAlternateStartSeconds(1 * 3_600)
            settings.updateAlternateBedSeconds(3 * 3_600)
            settings.updateRotationAnchorDate(monday, calendar: calendar)
        }
        let saved = try XCTUnwrap(earlier.persistentDomain(forName: earlierSuite))
        var changes = 0
        var isFinished = false
        while !isFinished {
            let suite = makeIsolatedSuiteName(prefix: "BeddyButlerInterruptedUpdate")
            let defaults = try XCTUnwrap(InterruptedDefaults(suiteName: suite))
            for (key, value) in saved { defaults.set(value, forKey: key) }

            defaults.changesLeft = changes
            _ = AppSettings(defaults: defaults)
            isFinished = defaults.changesLeft > 0
            defaults.changesLeft = .max
            let settings = AppSettings(defaults: defaults)
            XCTAssertEqual(settings.activeWeekdays, Set(1...6), "\(changes) changes saved")
            XCTAssertEqual(settings.alternateScheduleWeekdays, [6], "\(changes) changes saved")
            XCTAssertEqual(settings.rotationAnchorDate, sunday, "\(changes) changes saved")
            changes += 1
        }
        XCTAssertGreaterThan(changes, 10)
    }

    @MainActor
    func testAnAdjustmentSavedByTheLastVersionKeepsItsSmallHours() throws {
        let calendar = localCalendar()
        let calculator = ScheduleCalculator(calendar: calendar)
        let wednesday = try localDate(22, 0, 20, calendar: calendar)
        let defaults = settingsBeforeNights { settings in
            settings.updateStartSeconds(30 * 60)
            settings.updateBedSeconds(2 * 3_600)
        }
        // Set at 00:20 on Wednesday, and saved under Wednesday rather than Tuesday night.
        defaults.set(
            LocalCalendarDate(date: wednesday, calendar: calendar).storedValue,
            forKey: UserDefaultKeys.tonightOverrideDate.rawValue)
        defaults.set(Double(45 * 60), forKey: UserDefaultKeys.tonightOverrideStartTimeValue.rawValue)
        defaults.set(Double(90 * 60), forKey: UserDefaultKeys.tonightOverrideBedTimeValue.rawValue)

        let settings = AppSettings(defaults: defaults)
        let window = try XCTUnwrap(
            calculator.window(containingOrAfter: wednesday, schedule: settings.weeklySchedule))
        XCTAssertEqual(window.start, try localDate(22, 0, 45, calendar: calendar))
        XCTAssertEqual(window.end, try localDate(22, 1, 30, calendar: calendar))
        XCTAssertEqual(
            calculator.window(containingOrAfter: window.end, schedule: settings.weeklySchedule)?.start,
            try localDate(23, 0, 30, calendar: calendar))
        XCTAssertEqual(
            settings.tonightOverrideExpiryDate(calendar: calendar), try localDate(22, 2, calendar: calendar))
    }

    /// Whatever the times, the moment and the order of the edits, new times land ahead of now and take
    /// the place of the sleep around them. Every other night stays as it was.
    @MainActor
    func testAnAdjustmentLandsAheadAndLeavesOtherNightsAlone() throws {
        let calendar = localCalendar()
        let calculator = ScheduleCalculator(calendar: calendar)
        let days = try (19...26).map { try localDate($0, 0, calendar: calendar) }
        let midnight = try localDate(22, 0, calendar: calendar)
        let moments = try [(21, 20, 0), (21, 23, 30), (22, 0, 15), (22, 0, 45), (22, 9, 0)].map {
            try localDate($0.0, $0.1, $0.2, calendar: calendar)
        }
        let half = 30 * 60
        let hour = 3_600
        let regulars = [
            (21 * hour + half, 23 * hour), (22 * hour, hour), (half, 2 * hour), (8 * hour, 10 * hour),
        ]
        let edits = [
            (20 * hour, 22 * hour), (22 * hour, 2 * hour), (23 * hour + half, hour), (half, 3 * hour),
            (7 * hour, 9 * hour + half), (12 * hour + half, 14 * hour),
        ]
        func windows(_ schedule: WeeklyBedtimeSchedule, after date: Date) -> [DateInterval] {
            days.compactMap { calculator.window(on: $0, schedule: schedule) }.filter { $0.end > date }
                .map { DateInterval(start: $0.start, end: $0.end) }.sorted()
        }
        for (start, bed) in regulars {
            let settings = AppSettings(defaults: freshDefaults())
            settings.updateStartSeconds(start)
            settings.updateBedSeconds(bed)
            let regular = settings.weeklySchedule
            for (index, switchedOn) in moments.enumerated() {
                for edited in moments[index...] {
                    let usual = windows(regular, after: edited)
                    // Last evening's usual window keeps its adjustment until it would have ended.
                    let lastEveningGoesOn = usual[0].start < midnight && edited >= midnight
                    for (newStart, newBed) in edits {
                        for startFirst in [true, false] {
                            settings.clearTonightOverride()
                            settings.enableTonightOverride(on: switchedOn, calendar: calendar)
                            settings.clearExpiredTonightOverride(at: edited, calendar: calendar)
                            guard settings.tonightOverrideDate != nil else { continue }
                            if startFirst {
                                settings.updateTonightOverrideStartSeconds(newStart, at: edited, calendar: calendar)
                            }
                            settings.updateTonightOverrideBedSeconds(newBed, at: edited, calendar: calendar)
                            settings.updateTonightOverrideStartSeconds(newStart, at: edited, calendar: calendar)

                            let adjusted = windows(settings.weeklySchedule, after: edited)
                            let added = adjusted.filter { !usual.contains($0) }
                            let context =
                                "\(start)-\(bed) to \(newStart)-\(newBed), on \(switchedOn), edited \(edited), \(startFirst)"
                            XCTAssertLessThanOrEqual(added.count, 1, context)
                            // Before midnight, evening times that are over mean that tonight is over.
                            if edited >= midnight, !lastEveningGoesOn {
                                XCTAssertEqual(added.count, 1, context)
                            }
                            for lost in usual where lost != usual[0] && !adjusted.contains(lost) {
                                let distance = added.first.map { abs($0.start.timeIntervalSince(lost.start)) }
                                XCTAssertLessThan(distance ?? .infinity, 12 * 3_600, "\(context) lost \(lost)")
                            }
                            for kept in adjusted {
                                guard let new = added.first, kept != new else { continue }
                                let apart = max(
                                    kept.start.timeIntervalSince(new.end), new.start.timeIntervalSince(kept.end))
                                XCTAssertGreaterThanOrEqual(apart, 6 * 3_600, "\(context) keeps \(kept)")
                            }
                        }
                    }
                }
            }
        }
    }

    @MainActor
    func testFirstRealNudgeTakesOverAPreviewedBadge() {
        let defaults = freshDefaults()
        let settings = AppSettings(defaults: defaults)
        let now = Date(timeIntervalSince1970: 2_000_000_000)

        settings.recordVisualNudgePreview(at: now)
        XCTAssertEqual(settings.pendingVisualNudgeCount, 1)
        XCTAssertTrue(AppSettings(defaults: defaults).visualNudgeIsPreview)

        settings.recordVisualNudge(at: now)
        XCTAssertEqual(settings.pendingVisualNudgeCount, 1)
        XCTAssertFalse(AppSettings(defaults: defaults).visualNudgeIsPreview)
        settings.recordVisualNudge(at: now)
        XCTAssertEqual(settings.pendingVisualNudgeCount, 2)

        // Previewing beside waiting nudges leaves them real.
        settings.recordVisualNudgePreview(at: now)
        XCTAssertEqual(settings.pendingVisualNudgeCount, 2)
        XCTAssertFalse(settings.visualNudgeIsPreview)
        settings.clearVisualNudges()
        settings.recordVisualNudgePreview(at: now)
        settings.clearVisualNudges()
        XCTAssertFalse(AppSettings(defaults: defaults).visualNudgeIsPreview)
    }

    @MainActor
    func testARealNudgeFromAnEarlierReleaseEndsABadgePreview() {
        let defaults = freshDefaults()
        let now = Date(timeIntervalSince1970: 2_000_000_000)
        AppSettings(defaults: defaults).recordVisualNudgePreview(at: now)
        XCTAssertTrue(AppSettings(defaults: defaults).visualNudgeIsPreview)

        // Version 2.0.8 counts its nudges on top and does not know that the first was a preview.
        defaults.set(3, forKey: UserDefaultKeys.pendingVisualNudgeCount.rawValue)
        defaults.set(now.addingTimeInterval(600), forKey: UserDefaultKeys.lastVisualNudgeAt.rawValue)
        let settings = AppSettings(defaults: defaults)
        XCTAssertFalse(settings.visualNudgeIsPreview)
        settings.recordVisualNudge(at: now.addingTimeInterval(1_200))
        XCTAssertEqual(settings.pendingVisualNudgeCount, 4)
    }

    @MainActor
    func testUndoFinishDoesNotBringBackAPreviewedBadge() {
        let settings = AppSettings(defaults: freshDefaults())
        let now = Date(timeIntervalSince1970: 2_000_000_000)
        settings.recordVisualNudgePreview(at: now)
        settings.finishWindow(until: now.addingTimeInterval(3_600))
        XCTAssertFalse(settings.visualNudgeIsPreview)
        XCTAssertTrue(settings.undoFinishedWindow(at: now))
        XCTAssertEqual(settings.pendingVisualNudgeCount, 0)
        XCTAssertNil(settings.lastVisualNudgeAt)
    }
}

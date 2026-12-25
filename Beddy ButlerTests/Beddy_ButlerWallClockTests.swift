import AppKit
import ApplicationServices
import Foundation
import ServiceManagement
import SwiftUI
import UserNotifications
import XCTest

@testable import Beddy_Butler

final class BeddyButlerWallClockTests: XCTestCase {
    func testNativeSnapshotValidationRejectsAnAllBlackFrame() throws {
        let bitmap = try makeSolidBitmap(red: 0, green: 0, blue: 0)
        XCTAssertFalse(NativeSnapshotValidation.hasVisibleContent(bitmap))
    }

    func testNativeSnapshotValidationAcceptsTheDarkInterfaceBackdrop() throws {
        let bitmap = try makeSolidBitmap(red: 6, green: 17, blue: 38)
        XCTAssertTrue(NativeSnapshotValidation.hasVisibleContent(bitmap))
    }

    private func makeSolidBitmap(red: UInt8, green: UInt8, blue: UInt8) throws
        -> NSBitmapImageRep
    {
        let width = 16
        let height = 16
        var pixels = [UInt8]()
        pixels.reserveCapacity(width * height * 4)
        for _ in 0..<(width * height) {
            pixels.append(contentsOf: [red, green, blue, 255])
        }
        let image = try pixels.withUnsafeMutableBytes { buffer in
            let context = try XCTUnwrap(
                CGContext(
                    data: buffer.baseAddress,
                    width: width,
                    height: height,
                    bitsPerComponent: 8,
                    bytesPerRow: width * 4,
                    space: CGColorSpaceCreateDeviceRGB(),
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                )
            )
            return try XCTUnwrap(context.makeImage())
        }
        return NSBitmapImageRep(cgImage: image)
    }

    private var calendar: Calendar {
        var result = Calendar(identifier: .gregorian)
        result.timeZone = TimeZone(secondsFromGMT: 0) ?? .gmt
        return result
    }

    func testWallClockRoundTrip() {
        let expected = 22 * 3_600 + 45 * 60 + 12
        let date = WallClockTime.date(
            for: expected,
            relativeTo: Date(timeIntervalSince1970: 1_700_000_000),
            calendar: calendar
        )

        XCTAssertEqual(WallClockTime.seconds(from: date, calendar: calendar), expected)
    }

    func testWallClockInputIsClampedToOneDay() {
        let date = WallClockTime.date(
            for: 100_000,
            relativeTo: Date(timeIntervalSince1970: 1_700_000_000),
            calendar: calendar
        )

        XCTAssertEqual(WallClockTime.seconds(from: date, calendar: calendar), 86_399)
    }

    func testScheduleTimesRespectTwelveAndTwentyFourHourLocales() {
        let date = Date(timeIntervalSince1970: 1_700_001_000)
        let timeZone = TimeZone(secondsFromGMT: 0) ?? .gmt

        let twelveHourTime = LocalizedScheduleText.time(
            date,
            locale: Locale(identifier: "en_US"),
            timeZone: timeZone
        )
        XCTAssertTrue(twelveHourTime.hasPrefix("10:30"))
        XCTAssertTrue(twelveHourTime.hasSuffix("PM"))
        XCTAssertEqual(
            LocalizedScheduleText.time(
                date,
                locale: Locale(identifier: "en_GB"),
                timeZone: timeZone
            ),
            "22:30"
        )
    }

    func testExternalWebsiteAndFeedbackLinksUseSecureURLs() throws {
        let website = try XCTUnwrap(ExternalLinks.website)
        let feedback = try XCTUnwrap(ExternalLinks.feedback)
        let source = try XCTUnwrap(ExternalLinks.source)

        XCTAssertEqual(website.scheme, "https")
        XCTAssertEqual(feedback.scheme, "https")
        XCTAssertEqual(source.scheme, "https")
        XCTAssertEqual(website.host, "www.beddybutler.com")
        XCTAssertEqual(feedback.host, "github.com")
        XCTAssertEqual(source.host, "github.com")
    }

    @MainActor
    func testSchedulePreviewHandlesEqualTimesAndCrossMidnightDST() throws {
        var london = Calendar(identifier: .gregorian)
        london.timeZone = try XCTUnwrap(TimeZone(identifier: "Europe/London"))
        let equalSchedule = WeeklyBedtimeSchedule(
            startSeconds: 22 * 3_600,
            bedSeconds: 22 * 3_600,
            activeWeekdays: Set(1...7),
            alternateScheduleEnabled: false,
            alternateWeekdays: [],
            alternateStartSeconds: 0,
            alternateBedSeconds: 0
        )
        let summer = try XCTUnwrap(
            london.date(from: DateComponents(year: 2026, month: 7, day: 21, hour: 12))
        )
        let equalPreview = PreferencesView.schedulePreview(
            offset: 0,
            referenceDate: summer,
            schedule: equalSchedule,
            primaryName: "Regular",
            alternateName: "Alternate",
            calendar: london,
            locale: Locale(identifier: "en_GB")
        )
        XCTAssertTrue(equalPreview.hasSuffix(": no valid window"), equalPreview)

        // 28 March 2026 crosses midnight into UK spring-forward day (29 March 2026, 01:00 -> 02:00).
        let springEve = try XCTUnwrap(
            london.date(from: DateComponents(year: 2026, month: 3, day: 28, hour: 12))
        )
        let crossMidnightSchedule = WeeklyBedtimeSchedule(
            startSeconds: 23 * 3_600,
            bedSeconds: 1 * 3_600 + 30 * 60,
            activeWeekdays: Set(1...7),
            alternateScheduleEnabled: false,
            alternateWeekdays: [],
            alternateStartSeconds: 0,
            alternateBedSeconds: 0
        )
        let dstPreview = PreferencesView.schedulePreview(
            offset: 0,
            referenceDate: springEve,
            schedule: crossMidnightSchedule,
            primaryName: "Regular",
            alternateName: "Alternate",
            calendar: london,
            locale: Locale(identifier: "en_GB")
        )
        XCTAssertTrue(dstPreview.contains("23:00 to 02:30 next day"), dstPreview)

        // A window starting inside the 29 March 2026 gap (01:30 -> 02:15) begins at 02:00. Those small
        // hours are Saturday night's, so they are listed under 28 March.
        let gapStartSchedule = WeeklyBedtimeSchedule.everyNight(
            startSeconds: 1 * 3_600 + 30 * 60,
            bedSeconds: 2 * 3_600 + 15 * 60
        )
        let gapStartPreview = PreferencesView.schedulePreview(
            offset: 0,
            referenceDate: springEve,
            schedule: gapStartSchedule,
            primaryName: "Regular",
            alternateName: "Alternate",
            calendar: london,
            locale: Locale(identifier: "en_GB")
        )
        XCTAssertTrue(gapStartPreview.contains("02:00 to 02:15"), gapStartPreview)

        // A window starting inside the gap and ending at the gap boundary (01:30 -> 02:00) collapses to zero duration.
        let emptyGapSchedule = WeeklyBedtimeSchedule.everyNight(
            startSeconds: 1 * 3_600 + 30 * 60,
            bedSeconds: 2 * 3_600
        )
        let emptyGapPreview = PreferencesView.schedulePreview(
            offset: 0,
            referenceDate: springEve,
            schedule: emptyGapSchedule,
            primaryName: "Regular",
            alternateName: "Alternate",
            calendar: london,
            locale: Locale(identifier: "en_GB")
        )
        XCTAssertTrue(emptyGapPreview.hasSuffix(": no valid window"), emptyGapPreview)
    }

    @MainActor
    func testStaleStatusReceiptsClearWhenStateAdvances() {
        let future = Date(timeIntervalSince1970: 2_000_000_000)
        XCTAssertTrue(
            PreferencesView.isStaleStatusReceipt(
                "No valid bedtime window is configured.",
                nextNudge: future,
                isMuted: false,
                canSnooze: false
            )
        )
        XCTAssertTrue(
            PreferencesView.isStaleStatusReceipt(
                "No bedtime window is available to mute.",
                nextNudge: future,
                isMuted: false,
                canSnooze: false
            )
        )
        XCTAssertFalse(
            PreferencesView.isStaleStatusReceipt(
                "No bedtime window is available to mute.",
                nextNudge: nil,
                isMuted: false,
                canSnooze: false
            )
        )
        XCTAssertTrue(
            PreferencesView.isStaleStatusReceipt(
                "Snooze is available during your bedtime window.",
                nextNudge: future,
                isMuted: false,
                canSnooze: true
            )
        )
        XCTAssertFalse(
            PreferencesView.isStaleStatusReceipt(
                "Snooze is available during your bedtime window.",
                nextNudge: future,
                isMuted: false,
                canSnooze: false
            )
        )
        XCTAssertTrue(
            PreferencesView.isStaleStatusReceipt(
                "Nudges are paused for this bedtime window.",
                nextNudge: future,
                isMuted: false,
                canSnooze: true
            )
        )
        XCTAssertTrue(
            PreferencesView.isStaleStatusReceipt(
                "Visual badge preview is waiting in the menu bar.",
                nextNudge: future,
                isMuted: false,
                canSnooze: false,
                visualNudgePending: false
            )
        )
        XCTAssertFalse(
            PreferencesView.isStaleStatusReceipt(
                "Visual badge preview is waiting in the menu bar.",
                nextNudge: future,
                isMuted: false,
                canSnooze: false,
                visualNudgePending: true
            )
        )
        XCTAssertTrue(
            PreferencesView.isStaleStatusReceipt(
                "Previewed a Shy reminder. Visual badge preview is waiting in the menu bar.",
                nextNudge: future,
                isMuted: false,
                canSnooze: false,
                visualNudgePending: false
            )
        )
    }

    func testDurationFormatterHandlesSameDayCrossMidnightAndEqualTimes() {
        XCTAssertEqual(
            BeddyDurationFormatter.text(startSeconds: 21 * 3_600 + 30 * 60, bedSeconds: 23 * 3_600),
            "1 hr 30 min"
        )
        XCTAssertEqual(
            BeddyDurationFormatter.text(startSeconds: 22 * 3_600 + 15 * 60, bedSeconds: 23 * 3_600),
            "45 min"
        )
        XCTAssertEqual(
            BeddyDurationFormatter.text(startSeconds: 22 * 3_600 + 30 * 60, bedSeconds: 30 * 60),
            "2 hr"
        )
        XCTAssertNil(
            BeddyDurationFormatter.text(startSeconds: 22 * 3_600, bedSeconds: 22 * 3_600)
        )
    }

    func testDayAndTimeRespectsLocaleAndTimeZone() {
        let date = Date(timeIntervalSince1970: 1_700_001_000)
        let utc = TimeZone(secondsFromGMT: 0) ?? .gmt
        let formatted = LocalizedScheduleText.dayAndTime(
            date,
            locale: Locale(identifier: "en_GB"),
            timeZone: utc
        )
        XCTAssertTrue(formatted.contains("22:30"), formatted)
    }

    @MainActor
    func testTonightPopoverSchedulePresentationAdvancesAfterFinishingTonight() throws {
        var london = Calendar(identifier: .gregorian)
        london.timeZone = try XCTUnwrap(TimeZone(identifier: "Europe/London"))
        let fridayEvening = try XCTUnwrap(
            london.date(from: DateComponents(year: 2026, month: 7, day: 24, hour: 22))
        )
        let fridayBedtime = try XCTUnwrap(
            london.date(from: DateComponents(year: 2026, month: 7, day: 24, hour: 23))
        )
        let schedule = WeeklyBedtimeSchedule(
            startSeconds: 21 * 3_600,
            bedSeconds: 23 * 3_600,
            activeWeekdays: Set(1...7),
            alternateScheduleEnabled: true,
            alternateWeekdays: [7],
            alternateStartSeconds: 22 * 3_600 + 30 * 60,
            alternateBedSeconds: 30 * 60,
            oneNightOverride: OneNightScheduleOverride(
                anchorDate: fridayEvening,
                startSeconds: 21 * 3_600 + 30 * 60,
                bedSeconds: 23 * 3_600
            )
        )

        let activePresentation = try XCTUnwrap(
            TonightPopoverView.schedulePresentation(
                at: fridayEvening,
                hasFinishedTonight: false,
                finishedWindowEnd: nil,
                schedule: schedule,
                primaryName: "Regular",
                alternateName: "Weekend",
                calendar: london
            )
        )
        XCTAssertEqual(activePresentation.name, "Tonight’s adjustment")
        XCTAssertEqual(activePresentation.window.end, fridayBedtime)

        let finishedPresentation = try XCTUnwrap(
            TonightPopoverView.schedulePresentation(
                at: fridayEvening,
                hasFinishedTonight: true,
                finishedWindowEnd: fridayBedtime,
                schedule: schedule,
                primaryName: "Regular",
                alternateName: "Weekend",
                calendar: london
            )
        )
        XCTAssertEqual(finishedPresentation.name, "Weekend")
        XCTAssertGreaterThan(finishedPresentation.window.start, fridayBedtime)
    }

    @MainActor
    func testAlternateScheduleCopyUsesTheChosenNameAndWeekday() {
        XCTAssertEqual(
            PreferencesView.alternateScheduleNightsTitle("Observance"),
            "Observance nights"
        )
        XCTAssertEqual(
            PreferencesView.alternateWeekdayAccessibilityLabel(
                scheduleName: "Observance",
                weekdayName: "Friday"
            ),
            "Observance schedule on Friday nights"
        )
    }

    func testPopoverIsClampedBelowTheNotchAndInsideScreenEdges() {
        let screenFrame = NSRect(x: 0, y: 0, width: 1_728, height: 1_117)
        let visibleFrame = NSRect(x: 0, y: 0, width: 1_728, height: 1_084)
        let safeInsets = NSEdgeInsets(top: 32, left: 0, bottom: 0, right: 0)
        let usableFrame = NotchSafePopoverPlacement.usableFrame(
            screenFrame: screenFrame,
            visibleFrame: visibleFrame,
            safeAreaInsets: safeInsets
        )

        let clippedAtTopLeft = NSRect(x: -20, y: 900, width: 390, height: 200)
        let adjustedTopLeft = NotchSafePopoverPlacement.clampedFrame(
            clippedAtTopLeft,
            inside: usableFrame
        )
        XCTAssertEqual(adjustedTopLeft.minX, 8)
        XCTAssertEqual(adjustedTopLeft.maxY, 1_076)

        let clippedAtBottomRight = NSRect(x: 1_500, y: -30, width: 390, height: 200)
        let adjustedBottomRight = NotchSafePopoverPlacement.clampedFrame(
            clippedAtBottomRight,
            inside: usableFrame
        )
        XCTAssertEqual(adjustedBottomRight.maxX, 1_720)
        XCTAssertEqual(adjustedBottomRight.minY, 8)
    }

    func testOnlyTheVisiblePanelHasToClearTheMenuBar() {
        // Where macOS 26 puts the panel on a 1024 by 768 screen: 13 points of border, 12 points below the menu bar.
        let usableFrame = NSRect(x: 8, y: 71, width: 1_008, height: 658)
        let window = NSRect(x: 565, y: 289, width: 446, height: 450)
        func placed(_ window: NSRect) -> NSRect {
            NotchSafePopoverPlacement.windowFrame(
                window,
                showing: window.insetBy(dx: 13, dy: 13),
                inside: usableFrame
            )
        }
        XCTAssertEqual(placed(window), window)
        // Twenty points higher, the panel itself would come too close.
        XCTAssertEqual(placed(window.offsetBy(dx: 0, dy: 20)), window.offsetBy(dx: 0, dy: 3))
    }

    func testOversizedPopoverIsFittedInsideTheUsableFrame() {
        let usableFrame = NSRect(x: 8, y: 8, width: 320, height: 360)
        let oversized = NSRect(x: -40, y: -70, width: 390, height: 520)

        let adjusted = NotchSafePopoverPlacement.clampedFrame(
            oversized,
            inside: usableFrame
        )

        XCTAssertEqual(adjusted, usableFrame)
    }

    @MainActor
    func testMenuBarIconIsAVisibleTemplateSymbol() throws {
        let icon = try XCTUnwrap(MenuBarIcon.make())
        let mutedIcon = try XCTUnwrap(MenuBarIcon.make(state: .muted))
        let pendingIcon = try XCTUnwrap(MenuBarIcon.make(state: .pendingVisualNudge))

        for image in [icon, mutedIcon, pendingIcon] {
            XCTAssertTrue(image.isTemplate)
            XCTAssertGreaterThan(image.size.width, 0)
            XCTAssertGreaterThan(image.size.height, 0)
            XCTAssertNotNil(image.tiffRepresentation)
        }
        XCTAssertNotEqual(icon.tiffRepresentation, mutedIcon.tiffRepresentation)
        XCTAssertNotEqual(icon.tiffRepresentation, pendingIcon.tiffRepresentation)
    }

    @MainActor
    func testPreferencesOpensWithoutFocusingTheScheduleName() async throws {
        guard ProcessInfo.processInfo.environment["BEDDY_KEYBOARD_PROOF"] == "1" else {
            throw XCTSkip("Takes the keyboard, so it runs in CI, where nobody is typing")
        }
        let defaults = makeIsolatedDefaults(prefix: "BeddyButlerPreferencesFocusTests")

        let settings = AppSettings(defaults: defaults)
        let scheduler = ButlerTimer(
            settings: settings,
            audioPlayer: AudioPlayer(),
            intervalProvider: { $0.lowerBound },
            escalationProvider: { 2 }
        )
        let controller = PreferencesWindowController(
            settings: settings,
            scheduler: scheduler,
            loginItemManager: LoginItemManager(),
            notificationManager: LocalNotificationManager()
        )
        defer {
            scheduler.invalidateTimers()
            controller.close()
        }

        controller.present()
        try await Task.sleep(for: .milliseconds(300))

        let window = try XCTUnwrap(controller.window)
        // A focused text field would have the shared field editor (an NSText) as first responder.
        XCTAssertFalse(window.firstResponder is NSText, "A text field is focused on open")
    }

    @MainActor
    func testRotationStepperUsesSingularForOneDay() {
        XCTAssertEqual(PreferencesView.dayCount(1), "1 day")
        XCTAssertEqual(PreferencesView.dayCount(4), "4 days")
    }

    @MainActor
    func testTimeZoneIsShownByNameRatherThanIdentifier() {
        let name = PreferencesView.timeZoneDisplayName(
            "America/Argentina/Buenos_Aires",
            locale: Locale(identifier: "en_GB")
        )
        XCTAssertFalse(name.contains("/"), name)
        XCTAssertFalse(name.contains("_"), name)
        XCTAssertEqual(PreferencesView.timeZoneDisplayName("Not/A_Zone"), "Not/A Zone")
    }

    @MainActor
    func testPreferencesWindowHasAResizableModernLayout() async throws {
        let defaults = makeIsolatedDefaults(prefix: "BeddyButlerPreferencesTests")

        let settings = AppSettings(defaults: defaults)
        let audioPlayer = AudioPlayer()
        let scheduler = ButlerTimer(
            settings: settings,
            audioPlayer: audioPlayer,
            intervalProvider: { $0.lowerBound },
            escalationProvider: { 2 }
        )
        let controller = PreferencesWindowController(
            settings: settings,
            scheduler: scheduler,
            loginItemManager: LoginItemManager(),
            notificationManager: LocalNotificationManager()
        )
        defer {
            scheduler.invalidateTimers()
            controller.close()
        }

        let window = try XCTUnwrap(controller.window)
        let contentView = try XCTUnwrap(window.contentView)
        contentView.layoutSubtreeIfNeeded()

        XCTAssertTrue(window.styleMask.contains(.resizable))
        XCTAssertTrue(window.styleMask.contains(.fullSizeContentView))
        XCTAssertEqual(window.titleVisibility, .hidden)
        XCTAssertTrue(window.titlebarAppearsTransparent)
        XCTAssertTrue(window.backgroundColor.isEqual(NSColor.clear))
        XCTAssertFalse(window.isRestorable)
        XCTAssertGreaterThanOrEqual(window.minSize.width, 640)
        // Short enough for a 1024 x 640 "Larger Text" display; the content scrolls.
        XCTAssertLessThanOrEqual(window.minSize.height, 540)
        XCTAssertGreaterThanOrEqual(window.minSize.height, 420)
        XCTAssertGreaterThanOrEqual(contentView.bounds.width, 640)
        XCTAssertGreaterThanOrEqual(contentView.bounds.height, 420)

        if let snapshotPath = ProcessInfo.processInfo.environment["BEDDY_BUTLER_SNAPSHOT_PATH"] {
            controller.showWindow(nil)
            window.makeKeyAndOrderFront(nil)
            try await Task.sleep(for: .milliseconds(500))
            try capture(contentView: contentView, at: snapshotPath)
        }

        let completedPath = ProcessInfo.processInfo.environment[
            "BEDDY_BUTLER_COMPLETED_SNAPSHOT_PATH"
        ]
        if let completedPath {
            settings.completeOnboarding()
            controller.showWindow(nil)
            window.makeKeyAndOrderFront(nil)
            try await Task.sleep(for: .milliseconds(500))
            try capture(contentView: contentView, at: completedPath)
        }

        if let darkPath = ProcessInfo.processInfo.environment["BEDDY_BUTLER_DARK_SNAPSHOT_PATH"] {
            settings.completeOnboarding()
            window.appearance = NSAppearance(named: .darkAqua)
            controller.showWindow(nil)
            window.makeKeyAndOrderFront(nil)
            try await Task.sleep(for: .milliseconds(500))
            try capture(contentView: contentView, at: darkPath)
            window.appearance = nil
        }

        if let minimumPath = ProcessInfo.processInfo.environment["BEDDY_BUTLER_MINIMUM_SNAPSHOT_PATH"] {
            settings.completeOnboarding()
            let topEdge = window.frame.maxY
            let minimumOrigin = NSPoint(
                x: window.frame.minX,
                y: topEdge - window.minSize.height
            )
            window.setFrame(NSRect(origin: minimumOrigin, size: window.minSize), display: true)
            controller.showWindow(nil)
            window.makeKeyAndOrderFront(nil)
            try await Task.sleep(for: .milliseconds(500))
            try capture(contentView: contentView, at: minimumPath)
        }
    }

    @MainActor
    private func capture(contentView: NSView, at path: String) throws {
        contentView.layoutSubtreeIfNeeded()
        contentView.displayIfNeeded()

        let representation = try XCTUnwrap(
            contentView.bitmapImageRepForCachingDisplay(in: contentView.bounds)
        )
        contentView.cacheDisplay(in: contentView.bounds, to: representation)
        let data = try XCTUnwrap(representation.representation(using: .png, properties: [:]))
        try data.write(to: URL(fileURLWithPath: path), options: .atomic)
    }

    func testWallClockRoundTripsAllMinutesOnSpringForwardDays() throws {
        let springCases: [(zone: String, year: Int, month: Int, day: Int)] = [
            ("America/New_York", 2026, 3, 8),
            ("Europe/London", 2026, 3, 29),
            ("America/Santiago", 2026, 9, 6),
        ]
        for item in springCases {
            var cal = Calendar(identifier: .gregorian)
            cal.timeZone = try XCTUnwrap(TimeZone(identifier: item.zone))
            let springDay = try XCTUnwrap(
                cal.date(from: DateComponents(year: item.year, month: item.month, day: item.day, hour: 12))
            )

            for minute in 0..<1_440 {
                let seconds = minute * 60
                let defaultDate = WallClockTime.date(for: seconds, calendar: cal)
                XCTAssertEqual(
                    WallClockTime.seconds(from: defaultDate, calendar: cal),
                    seconds,
                    "Default picker date failed minute \(minute) in \(item.zone)"
                )
                let explicitDate = WallClockTime.date(for: seconds, relativeTo: springDay, calendar: cal)
                XCTAssertEqual(
                    WallClockTime.seconds(from: explicitDate, calendar: cal),
                    seconds,
                    "Explicit spring-forward date failed minute \(minute) in \(item.zone)"
                )
            }
        }
    }

    func testLocalizedScheduleTextCacheRespectsHourCycleFlipsAndLocaleChanges() {
        let us12 = Locale(identifier: "en_US@hours=h12")
        let us24 = Locale(identifier: "en_US@hours=h23")
        let gb24 = Locale(identifier: "en_GB")
        let gb12 = Locale(identifier: "en_GB@hours=h12")
        XCTAssertNotEqual(
            LocalizedScheduleText.hourFormatSignature(for: us12),
            LocalizedScheduleText.hourFormatSignature(for: us24)
        )
        XCTAssertNotEqual(
            LocalizedScheduleText.hourFormatSignature(for: gb24),
            LocalizedScheduleText.hourFormatSignature(for: gb12)
        )

        // Same base localeIdentifier + timeZoneIdentifier with flipped hourFormat must not reuse stale formatter.
        let testCache = LocalizedScheduleText.FormatterCache(observeLocaleChanges: false)
        let utc = TimeZone(secondsFromGMT: 0) ?? .gmt
        let date = Date(timeIntervalSince1970: 1_700_001_000)  // 22:30 UTC
        var builds = 0

        let key12 = LocalizedScheduleText.CacheKey(
            kind: "time:short",
            localeIdentifier: "en_US",
            timeZoneIdentifier: utc.identifier,
            calendarIdentifier: "",
            hourFormat: "oneToTwelve|h a"
        )
        let key24 = LocalizedScheduleText.CacheKey(
            kind: "time:short",
            localeIdentifier: "en_US",
            timeZoneIdentifier: utc.identifier,
            calendarIdentifier: "",
            hourFormat: "zeroToTwentyThree|HH"
        )
        let formatted12 = testCache.string(from: date, key: key12) {
            builds += 1
            let formatter = DateFormatter()
            formatter.locale = us12
            formatter.timeZone = utc
            formatter.dateStyle = .none
            formatter.timeStyle = .short
            return formatter
        }
        let formatted24 = testCache.string(from: date, key: key24) {
            builds += 1
            let formatter = DateFormatter()
            formatter.locale = us24
            formatter.timeZone = utc
            formatter.dateStyle = .none
            formatter.timeStyle = .short
            return formatter
        }
        XCTAssertEqual(builds, 2)
        XCTAssertTrue(formatted12.contains("10:30"), formatted12)
        XCTAssertTrue(formatted24.contains("22:30"), formatted24)

        // Posting NSLocale.currentLocaleDidChangeNotification must invalidate cached entries immediately.
        let observingCache = LocalizedScheduleText.FormatterCache(observeLocaleChanges: true)
        var observedBuilds = 0
        _ = observingCache.string(from: date, key: key12) {
            observedBuilds += 1
            let formatter = DateFormatter()
            formatter.locale = us12
            formatter.timeZone = utc
            formatter.dateStyle = .none
            formatter.timeStyle = .short
            return formatter
        }
        XCTAssertEqual(observedBuilds, 1)
        NotificationCenter.default.post(name: NSLocale.currentLocaleDidChangeNotification, object: nil)
        _ = observingCache.string(from: date, key: key12) {
            observedBuilds += 1
            let formatter = DateFormatter()
            formatter.locale = us24
            formatter.timeZone = utc
            formatter.dateStyle = .none
            formatter.timeStyle = .short
            return formatter
        }
        XCTAssertEqual(observedBuilds, 2)
    }

    @MainActor
    func testAlternateScheduleWeekdaysWarningDetectsEmptyAndDisjointSelections() {
        let emptyWarning = PreferencesView.alternateScheduleWeekdaysWarning(
            activeWeekdays: Set(1...7),
            alternateWeekdays: [],
            primaryScheduleName: "Regular",
            alternateScheduleName: "Weekend"
        )
        XCTAssertNotNil(emptyWarning)
        XCTAssertTrue(emptyWarning?.contains("Regular") == true)

        let disjointWarning = PreferencesView.alternateScheduleWeekdaysWarning(
            activeWeekdays: [1, 2, 3, 4, 5],
            alternateWeekdays: [6, 7],
            primaryScheduleName: "Regular",
            alternateScheduleName: "Weekend"
        )
        XCTAssertNotNil(disjointWarning)
        XCTAssertTrue(disjointWarning?.contains("Weekend") == true)

        let noActiveWarning = PreferencesView.alternateScheduleWeekdaysWarning(
            activeWeekdays: [],
            alternateWeekdays: [6, 7],
            primaryScheduleName: "Regular",
            alternateScheduleName: "Alternate"
        )
        XCTAssertNotNil(noActiveWarning)

        XCTAssertNil(
            PreferencesView.alternateScheduleWeekdaysWarning(
                activeWeekdays: [1, 2, 3, 4, 5, 6],
                alternateWeekdays: [6, 7],
                primaryScheduleName: "Regular",
                alternateScheduleName: "Weekend"
            )
        )
    }

    func testAccessibilityPaletteTokensMeetWCAGAndSeparateAllFourModes() throws {
        func rgba(_ color: Color) throws -> (r: Double, g: Double, b: Double, a: Double) {
            let srgb = try XCTUnwrap(NSColor(color).usingColorSpace(.sRGB))
            return (
                Double(srgb.redComponent),
                Double(srgb.greenComponent),
                Double(srgb.blueComponent),
                Double(srgb.alphaComponent)
            )
        }
        func composite(_ fg: Color, over bg: (Double, Double, Double)) throws -> (Double, Double, Double) {
            let c = try rgba(fg)
            return (
                c.r * c.a + bg.0 * (1 - c.a),
                c.g * c.a + bg.1 * (1 - c.a),
                c.b * c.a + bg.2 * (1 - c.a)
            )
        }
        func luminance(_ rgb: (Double, Double, Double)) -> Double {
            func lin(_ channel: Double) -> Double {
                channel <= 0.03928 ? channel / 12.92 : pow((channel + 0.055) / 1.055, 2.4)
            }
            return 0.2126 * lin(rgb.0) + 0.7152 * lin(rgb.1) + 0.0722 * lin(rgb.2)
        }
        func contrast(_ c1: (Double, Double, Double), _ c2: (Double, Double, Double)) -> Double {
            let l1 = luminance(c1)
            let l2 = luminance(c2)
            return (max(l1, l2) + 0.05) / (min(l1, l2) + 0.05)
        }

        let nightDeep = try composite(BeddyPalette.nightDeep, over: (0, 0, 0))
        let night = try composite(BeddyPalette.night, over: (0, 0, 0))
        let glass = try composite(BeddyPalette.glass, over: night)
        let solidCard = try composite(BeddyPalette.solidCard, over: (0, 0, 0))
        let solidControl = try composite(BeddyPalette.solidControl, over: (0, 0, 0))
        let solidControlHover = try composite(BeddyPalette.solidControlHover, over: (0, 0, 0))
        let solidDestructive = try composite(BeddyPalette.solidDestructive, over: (0, 0, 0))
        let solidDestructiveHover = try composite(BeddyPalette.solidDestructiveHover, over: (0, 0, 0))

        // Surface elevation separation under Reduce Transparency.
        XCTAssertGreaterThanOrEqual(contrast(solidCard, nightDeep), 1.5)
        XCTAssertGreaterThanOrEqual(contrast(solidControl, solidCard), 1.5)
        XCTAssertGreaterThanOrEqual(contrast(solidControlHover, solidControl), 1.3)
        XCTAssertGreaterThanOrEqual(contrast(solidDestructiveHover, solidDestructive), 1.3)

        // WCAG 1.4.11 (>= 3.0:1) for High Contrast borders and progress track on all adjacent surfaces.
        for surface in [nightDeep, night, glass, solidCard, solidControl] {
            let hcLine = try composite(BeddyPalette.lineStrong, over: surface)
            XCTAssertGreaterThanOrEqual(contrast(hcLine, surface), 3.0)
        }
        for surface in [nightDeep, solidCard, solidControl] {
            let hcSolid = try composite(BeddyPalette.lineStrongSolid, over: surface)
            XCTAssertGreaterThanOrEqual(contrast(hcSolid, surface), 3.0)
        }
        XCTAssertGreaterThanOrEqual(
            contrast(try composite(BeddyPalette.progressTrackHighContrast, over: (0, 0, 0)), nightDeep),
            3.0
        )

        // Text legibility (WCAG AA >= 4.5:1) on solid Reduce Transparency surfaces.
        for textColor in [
            BeddyPalette.ink, BeddyPalette.muted, BeddyPalette.cardEyebrow,
            BeddyPalette.blue, BeddyPalette.danger, BeddyPalette.warm,
            BeddyPalette.violet, BeddyPalette.success,
        ] {
            XCTAssertGreaterThanOrEqual(contrast(try composite(textColor, over: solidCard), solidCard), 4.5)
        }
        XCTAssertGreaterThanOrEqual(contrast(try composite(BeddyPalette.ink, over: solidControl), solidControl), 4.5)
        XCTAssertGreaterThanOrEqual(
            contrast(try composite(BeddyPalette.danger, over: solidDestructive), solidDestructive),
            4.5
        )
        XCTAssertGreaterThanOrEqual(
            contrast(try composite(BeddyPalette.danger, over: solidDestructiveHover), solidDestructiveHover),
            4.5
        )
        let solidDestructivePressed = try composite(BeddyPalette.solidDestructivePressed, over: (0, 0, 0))
        XCTAssertGreaterThanOrEqual(
            contrast(try composite(BeddyPalette.danger, over: solidDestructivePressed), solidDestructivePressed),
            4.5
        )
        for quietFill in [BeddyPalette.solidWell, BeddyPalette.solidSubtle] {
            let surface = try composite(quietFill, over: (0, 0, 0))
            XCTAssertGreaterThanOrEqual(contrast(try composite(BeddyPalette.muted, over: surface), surface), 4.5)
        }

        // All 4 accessibility modes produce distinct border tokens while Normal Dark remains unchanged.
        let normal = BeddyPalette.borderColor(reduceTransparency: false, increasedContrast: false)
        let rtOnly = BeddyPalette.borderColor(reduceTransparency: true, increasedContrast: false)
        let hcOnly = BeddyPalette.borderColor(reduceTransparency: false, increasedContrast: true)
        let both = BeddyPalette.borderColor(reduceTransparency: true, increasedContrast: true)
        XCTAssertEqual(normal, BeddyPalette.line)
        XCTAssertEqual(
            BeddyPalette.borderColor(reduceTransparency: false, increasedContrast: false, hovered: true),
            BeddyPalette.lineHover
        )
        XCTAssertEqual(Set([normal, rtOnly, hcOnly, both]).count, 4)
    }

    @MainActor
    func testScheduleNameIsSavedWhileTypingAndGivesWayToRestoredDefaults() throws {
        let defaults = makeIsolatedDefaults(prefix: "BeddyButlerNameTests")
        let settings = AppSettings(defaults: defaults)
        let scheduler = ButlerTimer(settings: settings, audioPlayer: SilentTestAudioPlayer())
        defer { scheduler.invalidateTimers() }
        // The panel is never shown, so the test takes no focus from other apps.
        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 720, height: 1_800),
            styleMask: [.titled, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isReleasedWhenClosed = false
        defer { panel.close() }
        let host = NSHostingView(
            rootView: PreferencesView(
                settings: settings,
                scheduler: scheduler,
                loginItemManager: LoginItemManager(service: SilentTestLoginService()),
                notificationManager: LocalNotificationManager(
                    center: SilentTestNotificationCenter(), settings: settings)
            )
        )
        panel.contentView = host
        host.layoutSubtreeIfNeeded()
        func settle() { RunLoop.main.run(until: Date().addingTimeInterval(0.1)) }
        func nameField(in view: NSView) -> NSTextField? {
            if let field = view as? NSTextField, field.isEditable, field.stringValue == "Regular" { return field }
            return view.subviews.lazy.compactMap { nameField(in: $0) }.first
        }
        settle()

        let field = try XCTUnwrap(nameField(in: host))
        XCTAssertTrue(panel.makeFirstResponder(field))
        let editor = try XCTUnwrap(field.currentEditor() as? NSTextView)
        editor.selectAll(nil)
        editor.insertText("Night shift ", replacementRange: editor.selectedRange())
        settle()
        // Saved before editing ends, without disturbing the space that has just been typed.
        XCTAssertEqual(AppSettings(defaults: defaults).primaryScheduleName, "Night shift")
        XCTAssertEqual(field.stringValue, "Night shift ")

        settings.restoreRecommendedDefaults()
        settle()
        XCTAssertEqual(field.stringValue, "Regular")
        panel.makeFirstResponder(nil)
        settle()
        XCTAssertEqual(AppSettings(defaults: defaults).primaryScheduleName, "Regular")
    }

    @MainActor
    func testDisclosureRowsReachFullCardInnerTrailingEdge() throws {
        // Wake SwiftUI's in-process accessibility bridge so AXDisclosureTriangle frames populate.
        var axWarmup: CFTypeRef?
        _ = AXUIElementCopyAttributeValue(
            AXUIElementCreateApplication(getpid()),
            kAXChildrenAttribute as CFString,
            &axWarmup
        )
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))

        let defaults = makeIsolatedDefaults(prefix: "BeddyButlerDisclosureTests")
        let settings = AppSettings(defaults: defaults)
        settings.completeOnboarding()
        let scheduler = ButlerTimer(settings: settings, audioPlayer: SilentTestAudioPlayer())
        defer { scheduler.invalidateTimers() }
        let login = LoginItemManager(service: SilentTestLoginService())
        let notifications = LocalNotificationManager(center: SilentTestNotificationCenter(), settings: settings)

        let size = NSSize(width: 720, height: 1_800)
        let origin = NSScreen.main?.visibleFrame.origin ?? .zero
        let panel = NSPanel(
            contentRect: NSRect(origin: origin, size: size),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.appearance = NSAppearance(named: .darkAqua)
        panel.isReleasedWhenClosed = false
        panel.isRestorable = false
        panel.hidesOnDeactivate = false
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.alphaValue = 0.01
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.normal.rawValue - 1)
        defer { panel.close() }

        let host = NSHostingView(
            rootView: PreferencesView(
                settings: settings,
                scheduler: scheduler,
                loginItemManager: login,
                notificationManager: notifications,
                captureAllSections: false
            )
        )
        host.appearance = NSAppearance(named: .darkAqua)
        host.frame = NSRect(origin: .zero, size: size)
        panel.contentView = host
        panel.orderBack(nil)
        host.layoutSubtreeIfNeeded()
        host.displayIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.15))

        func firstScrollView(in view: NSView) -> NSScrollView? {
            if let sv = view as? NSScrollView { return sv }
            for sub in view.subviews {
                if let found = firstScrollView(in: sub) { return found }
            }
            return nil
        }

        let scrollView = try XCTUnwrap(firstScrollView(in: host))
        let docView = try XCTUnwrap(scrollView.documentView)
        let docRect = docView.convert(docView.bounds, to: nil)
        // Outer section padding (26pt) + BeddyCard inner padding (18pt) = 44pt.
        let innerRight = docRect.maxX - 44.0

        var queue: [AnyObject] = [panel]
        var seen = Set<ObjectIdentifier>()
        var disclosureRects: [String: NSRect] = [:]
        while !queue.isEmpty {
            let obj = queue.removeFirst()
            guard seen.insert(ObjectIdentifier(obj)).inserted else { continue }
            let identifier = obj.accessibilityIdentifier?() ?? ""
            if identifier == "tonight.override.disclosure" || identifier == "schedule.weekPreview",
                let frame = obj.accessibilityFrame?(),
                frame.width > 0
            {
                disclosureRects[identifier] = panel.convertFromScreen(frame)
            }
            if let children = (obj as? NSWindow)?.accessibilityChildren() {
                queue.append(contentsOf: children.map { $0 as AnyObject })
            }
            if let view = obj as? NSView {
                if let children = view.accessibilityChildren() {
                    queue.append(contentsOf: children.map { $0 as AnyObject })
                }
                queue.append(contentsOf: view.subviews)
            } else if let children = obj.accessibilityChildren?() {
                queue.append(contentsOf: children.map { $0 as AnyObject })
            }
        }

        let overrideRect = try XCTUnwrap(disclosureRects["tonight.override.disclosure"])
        let previewRect = try XCTUnwrap(disclosureRects["schedule.weekPreview"])
        XCTAssertGreaterThanOrEqual(overrideRect.maxX, innerRight - 0.5)
        XCTAssertGreaterThanOrEqual(previewRect.maxX, innerRight - 0.5)
    }

    @MainActor
    func testTonightPopoverHeightStaysCompactWithAdversarialScheduleNames() throws {
        func measureHeight(primaryName: String) -> CGFloat {
            let defaults = makeIsolatedDefaults(prefix: "BeddyButlerPopoverHeight")
            defaults.set(primaryName, forKey: UserDefaultKeys.primaryScheduleName.rawValue)
            let settings = AppSettings(defaults: defaults)
            settings.completeOnboarding()
            let scheduler = ButlerTimer(settings: settings, audioPlayer: SilentTestAudioPlayer())
            defer { scheduler.invalidateTimers() }
            let view = TonightPopoverView(
                settings: settings,
                scheduler: scheduler,
                staticCapture: true,
                openPreferences: {},
                openAbout: {},
                preview: {},
                acknowledge: {},
                snooze: {},
                finishTonight: {},
                undoFinishTonight: {},
                togglePause: {},
                pauseTonight: {},
                quit: {}
            )
            .fixedSize(horizontal: false, vertical: true)
            let host = NSHostingView(rootView: view)
            host.frame = NSRect(x: 0, y: 0, width: 420, height: 1_000)
            host.layoutSubtreeIfNeeded()
            return host.fittingSize.height
        }

        let baselineHeight = measureHeight(primaryName: "Regular")
        let newlineHeight = measureHeight(primaryName: "Night\n\n\n\n\nShift")
        let longWideHeight = measureHeight(primaryName: String(repeating: "W", count: 40))
        XCTAssertEqual(newlineHeight, baselineHeight, accuracy: 1.0)
        XCTAssertEqual(longWideHeight, baselineHeight, accuracy: 1.0)
    }

    func testDayAndTimeRespectsExplicitCalendarAndCachesSeparatelyByCalendarIdentifier() throws {
        var gregUTC = Calendar(identifier: .gregorian)
        gregUTC.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        var hebrewUTC = Calendar(identifier: .hebrew)
        hebrewUTC.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        let dec14 = try XCTUnwrap(
            gregUTC.date(from: DateComponents(year: 2026, month: 12, day: 14, hour: 22, minute: 15))
        )

        let arDayAndTime = LocalizedScheduleText.dayAndTime(
            dec14,
            calendar: gregUTC,
            locale: Locale(identifier: "ar_SA")
        )
        XCTAssertTrue(arDayAndTime.contains("ديسمبر"), "ar_SA + Gregorian must use Gregorian month: \(arDayAndTime)")
        XCTAssertFalse(arDayAndTime.contains("رجب"), "ar_SA + Gregorian must not leak Hijri month: \(arDayAndTime)")

        let faDayAndTime = LocalizedScheduleText.dayAndTime(
            dec14,
            calendar: gregUTC,
            locale: Locale(identifier: "fa_IR")
        )
        XCTAssertTrue(faDayAndTime.contains("دسامبر"), "fa_IR + Gregorian must use Gregorian month: \(faDayAndTime)")
        XCTAssertFalse(faDayAndTime.contains("آذر"), "fa_IR + Gregorian must not leak Persian month: \(faDayAndTime)")

        let enGreg = LocalizedScheduleText.dayAndTime(
            dec14,
            calendar: gregUTC,
            locale: Locale(identifier: "en_US")
        )
        let enHebrew = LocalizedScheduleText.dayAndTime(
            dec14,
            calendar: hebrewUTC,
            locale: Locale(identifier: "en_US")
        )
        XCTAssertTrue(enGreg.contains("Dec"), enGreg)
        XCTAssertTrue(enHebrew.contains("Tevet"), enHebrew)
        XCTAssertNotEqual(enGreg, enHebrew)
    }

    func testRelativeTimeCacheReusesFormatterAndClearsOnLocaleChange() {
        let cache = LocalizedScheduleText.FormatterCache(observeLocaleChanges: true)
        let now = Date(timeIntervalSince1970: 2_000_000_000)
        let future = now.addingTimeInterval(3_600)
        let us = Locale(identifier: "en_US")
        var builds = 0

        let first = cache.relativeString(for: future, relativeTo: now, locale: us) { builds += 1 }
        let second = cache.relativeString(for: future, relativeTo: now, locale: us) { builds += 1 }
        XCTAssertEqual(first, second)
        XCTAssertEqual(builds, 1)

        NotificationCenter.default.post(name: NSLocale.currentLocaleDidChangeNotification, object: nil)
        _ = cache.relativeString(for: future, relativeTo: now, locale: us) { builds += 1 }
        XCTAssertEqual(builds, 2)
    }

    @MainActor
    func testPreviewMenuPresentationUpdatesDisabledTooltipAfterFinishingTonight() {
        let activeVisual = AppDelegate.previewMenuPresentation(delivery: .visual, personality: .shy)
        XCTAssertTrue(activeVisual.isEnabled)
        XCTAssertEqual(activeVisual.title, "Preview Visual Badge")
        XCTAssertEqual(activeVisual.toolTip, "Show a preview of the persistent menu bar badge")

        let disabledAfterFinish = AppDelegate.previewMenuPresentation(delivery: nil, personality: .shy)
        XCTAssertFalse(disabledAfterFinish.isEnabled)
        XCTAssertEqual(disabledAfterFinish.title, "Preview Visual Badge")
        XCTAssertEqual(
            disabledAfterFinish.toolTip,
            "You’ve finished for tonight. Undo finish to preview a badge."
        )
    }

    @MainActor
    func testWeekdayChipsFitSingleLineInsideMinimumWidthSubCardAcrossRTLAndPersianLocales() {
        for localeID in ["en_US", "de_DE", "ar_SA", "he_IL", "fa_IR"] {
            var cal = Calendar(identifier: .gregorian)
            cal.locale = Locale(identifier: localeID)
            let symbols = cal.shortStandaloneWeekdaySymbols
            let chipRow = BeddyChipFlowLayout(horizontalSpacing: 6, verticalSpacing: 6) {
                ForEach(0..<7, id: \.self) { index in
                    Button {
                    } label: {
                        HStack(spacing: 3) {
                            Image(systemName: "checkmark")
                                .font(.caption2.weight(.bold))
                            Text(symbols[index])
                                .lineLimit(1)
                        }
                        .fixedSize(horizontal: true, vertical: false)
                        .frame(minWidth: 30)
                    }
                    .buttonStyle(BeddyWeekdayChipStyle(selected: true, tint: BeddyPalette.warm))
                }
            }
            .frame(maxWidth: 528, alignment: .leading)
            let host = NSHostingView(rootView: chipRow)
            host.frame = NSRect(x: 0, y: 0, width: 528, height: 120)
            host.layoutSubtreeIfNeeded()
            let fit = host.fittingSize
            XCTAssertLessThanOrEqual(
                fit.width,
                528.0,
                "\(localeID) chips overflowed 528pt Alternate sub-card (\(fit.width)pt)"
            )
            XCTAssertLessThanOrEqual(
                fit.height,
                36.0,
                "\(localeID) chips wrapped past a single line (\(fit.height)pt)"
            )
        }

        // Verify ar_SA RTL Preferences NSDatePickers receive enough width for "١٠:٠٠ م" without clipping.
        let defaults = makeIsolatedDefaults(prefix: "BeddyButlerRTLDatePickerWidth")
        let settings = AppSettings(defaults: defaults)
        settings.completeOnboarding()
        settings.updateStartSeconds(22 * 3_600)
        settings.updateBedSeconds(23 * 3_600 + 45 * 60)
        let scheduler = ButlerTimer(settings: settings, audioPlayer: SilentTestAudioPlayer())
        defer { scheduler.invalidateTimers() }
        let rtlView = PreferencesView(
            settings: settings,
            scheduler: scheduler,
            loginItemManager: LoginItemManager(service: SilentTestLoginService()),
            notificationManager: LocalNotificationManager(center: SilentTestNotificationCenter(), settings: settings),
            captureAllSections: false
        )
        .environment(\.layoutDirection, .rightToLeft)
        .environment(\.locale, Locale(identifier: "ar_SA"))
        let rtlHost = NSHostingView(rootView: rtlView)
        rtlHost.frame = NSRect(x: 0, y: 0, width: 640, height: 1_500)
        rtlHost.layoutSubtreeIfNeeded()
        func findDatePickers(in view: NSView) -> [NSDatePicker] {
            var found: [NSDatePicker] = []
            if let picker = view as? NSDatePicker { found.append(picker) }
            for sub in view.subviews { found.append(contentsOf: findDatePickers(in: sub)) }
            return found
        }
        let pickers = findDatePickers(in: rtlHost)
        XCTAssertFalse(pickers.isEmpty)
        for picker in pickers {
            let aligned = picker.alignmentRect(forFrame: picker.frame)
            XCTAssertGreaterThanOrEqual(aligned.width, 96.0, "ar_SA NSDatePicker too narrow: \(aligned)")
            XCTAssertGreaterThanOrEqual(aligned.minX, 0, "ar_SA NSDatePicker shifted outside clip: \(aligned)")
        }
    }

    @MainActor
    func testAboutViewExposesHeadingAndTonightPopoverSnoozeUsesFullMinutesLabel() throws {
        var axWarmup: CFTypeRef?
        _ = AXUIElementCopyAttributeValue(
            AXUIElementCreateApplication(getpid()),
            kAXChildrenAttribute as CFString,
            &axWarmup
        )
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))

        func collectAXNodes(in panel: NSPanel) -> [(role: String, identifier: String, title: String, label: String)] {
            var result: [(role: String, identifier: String, title: String, label: String)] = []
            var queue: [AnyObject] = [panel]
            var seen = Set<ObjectIdentifier>()
            while !queue.isEmpty {
                let obj = queue.removeFirst()
                guard seen.insert(ObjectIdentifier(obj)).inserted else { continue }
                result.append(
                    (
                        role: obj.accessibilityRole?()?.rawValue ?? "",
                        identifier: obj.accessibilityIdentifier?() ?? "",
                        title: obj.accessibilityTitle?() ?? "",
                        label: obj.accessibilityLabel?() ?? ""
                    ))
                if let children = (obj as? NSWindow)?.accessibilityChildren() {
                    queue.append(contentsOf: children.map { $0 as AnyObject })
                }
                if let view = obj as? NSView {
                    if let children = view.accessibilityChildren() {
                        queue.append(contentsOf: children.map { $0 as AnyObject })
                    }
                    queue.append(contentsOf: view.subviews)
                } else if let children = obj.accessibilityChildren?() {
                    queue.append(contentsOf: children.map { $0 as AnyObject })
                }
            }
            return result
        }

        // 1. AboutBeddyButlerView exposes a semantic AXHeading on about.title.
        do {
            let size = NSSize(width: 520, height: 650)
            let panel = NSPanel(
                contentRect: NSRect(origin: NSScreen.main?.visibleFrame.origin ?? .zero, size: size),
                styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered,
                defer: false
            )
            panel.isReleasedWhenClosed = false
            panel.ignoresMouseEvents = true
            panel.alphaValue = 0.01
            defer { panel.close() }
            let host = NSHostingView(rootView: AboutBeddyButlerView())
            host.frame = NSRect(origin: .zero, size: size)
            panel.contentView = host
            panel.orderBack(nil)
            host.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.15))

            let nodes = collectAXNodes(in: panel)
            XCTAssertTrue(
                nodes.contains { $0.role == "AXHeading" && $0.identifier == "about.title" },
                "About title must expose AXHeading for VoiceOver rotor navigation"
            )
        }

        // 2. TonightPopoverView Snooze button speaks "Snooze 30 minutes" to VoiceOver.
        do {
            let defaults = makeIsolatedDefaults(prefix: "BeddyButlerPopoverSnoozeAX")
            let settings = AppSettings(defaults: defaults)
            settings.completeOnboarding()
            let scheduler = ButlerTimer(settings: settings, audioPlayer: SilentTestAudioPlayer())
            defer { scheduler.invalidateTimers() }
            let view = TonightPopoverView(
                settings: settings,
                scheduler: scheduler,
                staticCapture: true,
                openPreferences: {},
                openAbout: {},
                preview: {},
                acknowledge: {},
                snooze: {},
                finishTonight: {},
                undoFinishTonight: {},
                togglePause: {},
                pauseTonight: {},
                quit: {}
            )
            .fixedSize(horizontal: false, vertical: true)
            let host = NSHostingView(rootView: view)
            let size = NSSize(width: 420, height: max(host.fittingSize.height, 400))
            let panel = NSPanel(
                contentRect: NSRect(origin: NSScreen.main?.visibleFrame.origin ?? .zero, size: size),
                styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered,
                defer: false
            )
            panel.isReleasedWhenClosed = false
            panel.ignoresMouseEvents = true
            panel.alphaValue = 0.01
            defer { panel.close() }
            host.frame = NSRect(origin: .zero, size: size)
            panel.contentView = host
            panel.orderBack(nil)
            host.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.15))

            let nodes = collectAXNodes(in: panel)
            let snoozeNode = try XCTUnwrap(nodes.first { $0.identifier == "popover.snooze" })
            XCTAssertEqual(snoozeNode.label, "Snooze 30 minutes")
        }
    }
}

@MainActor
private final class SilentTestAudioPlayer: AudioPlaying {
    func play(_ personality: ButlerPersonality, volume: Double) throws -> URL {
        URL(fileURLWithPath: "/dev/null/test.mp3")
    }
    func stop() {}
}

private final class SilentTestLoginService: LoginItemService {
    var status: SMAppService.Status = .notRegistered
    func register() throws {}
    func unregister() throws {}
}

@MainActor
private final class SilentTestNotificationCenter: LocalNotificationCenter {
    func setDelegate(_ delegate: (any UNUserNotificationCenterDelegate)?) {}
    func setNotificationCategories(_ categories: Set<UNNotificationCategory>) {}
    func requestAuthorization(
        options: UNAuthorizationOptions,
        completionHandler: @escaping @Sendable (Bool, (any Error)?) -> Void
    ) {
        completionHandler(false, nil)
    }
    func getAuthorizationStatus(
        _ completionHandler: @escaping @Sendable (UNAuthorizationStatus) -> Void
    ) {
        completionHandler(.notDetermined)
    }
    func add(
        _ request: UNNotificationRequest,
        withCompletionHandler completionHandler: @escaping @Sendable ((any Error)?) -> Void
    ) {
        completionHandler(nil)
    }
    func removePendingNotificationRequests(withIdentifiers identifiers: [String]) {}
    func removeDeliveredNotifications(withIdentifiers identifiers: [String]) {}
}

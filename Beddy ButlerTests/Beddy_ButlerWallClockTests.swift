import AppKit
import Foundation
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

        // A window starting inside the 29 March 2026 gap (01:30 -> 02:15) begins at 02:00.
        let springDay = try XCTUnwrap(
            london.date(from: DateComponents(year: 2026, month: 3, day: 29, hour: 12))
        )
        let gapStartSchedule = WeeklyBedtimeSchedule.everyNight(
            startSeconds: 1 * 3_600 + 30 * 60,
            bedSeconds: 2 * 3_600 + 15 * 60
        )
        let gapStartPreview = PreferencesView.schedulePreview(
            offset: 0,
            referenceDate: springDay,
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
            referenceDate: springDay,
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
}

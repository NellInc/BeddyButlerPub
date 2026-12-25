import UserNotifications
import XCTest

@testable import Beddy_Butler

@MainActor
final class BeddyButlerNotificationTests: XCTestCase {
    func testLaunchReconcilesPersistedAlertsWithoutWaitingForActivation() async {
        let settings = AppSettings(defaults: makeDefaults())
        settings.updateNotificationAlertsEnabled(true)
        let center = TestLocalNotificationCenter()
        let manager = LocalNotificationManager(center: center, settings: settings)

        center.completeNextStatus(.denied)
        await settleMainActorTasks()

        XCTAssertEqual(manager.authorizationState, .denied)
        XCTAssertFalse(settings.notificationAlertsEnabled)
    }

    func testLaunchReconcilesPersistedAlertsWhenNotDeterminedAndBlocksUnrequestedDelivery() async {
        let settings = AppSettings(defaults: makeDefaults())
        settings.updateNotificationAlertsEnabled(true)
        let center = TestLocalNotificationCenter()
        let manager = LocalNotificationManager(center: center, settings: settings)

        center.completeNextStatus(.notDetermined)
        await settleMainActorTasks()

        XCTAssertEqual(manager.authorizationState, .unknown)
        XCTAssertFalse(settings.notificationAlertsEnabled)

        // Direct delivery while .notDetermined must never call UNUserNotificationCenter.add.
        manager.deliverVisualNudge(count: 1, personality: .shy)
        XCTAssertTrue(center.addedRequests.isEmpty)

        // User-initiated toggle still requests authorization and delivers once granted.
        manager.setEnabled(true, settings: settings)
        center.completeNextRequest(granted: true)
        await settleMainActorTasks()
        XCTAssertEqual(manager.authorizationState, .authorized)
        XCTAssertTrue(settings.notificationAlertsEnabled)

        manager.deliverVisualNudge(count: 1, personality: .shy)
        XCTAssertEqual(center.addedRequests.count, 1)

        // Revoking to .denied clears the flag and blocks direct delivery as well.
        manager.refreshAuthorizationState(settings: settings)
        center.completeNextStatus(.denied)
        await settleMainActorTasks()
        XCTAssertEqual(manager.authorizationState, .denied)
        XCTAssertFalse(settings.notificationAlertsEnabled)
        manager.deliverVisualNudge(count: 2, personality: .zombie)
        XCTAssertEqual(center.addedRequests.count, 1)

        // .provisional keeps alerts enabled and permits delivery.
        let provisionalSettings = AppSettings(defaults: makeDefaults())
        provisionalSettings.updateNotificationAlertsEnabled(true)
        let provisionalCenter = TestLocalNotificationCenter()
        let provisionalManager = LocalNotificationManager(
            center: provisionalCenter,
            settings: provisionalSettings
        )
        provisionalCenter.completeNextStatus(.provisional)
        await settleMainActorTasks()
        XCTAssertEqual(provisionalManager.authorizationState, .authorized)
        XCTAssertTrue(provisionalSettings.notificationAlertsEnabled)
        provisionalManager.deliverVisualNudge(count: 1, personality: nil)
        XCTAssertEqual(provisionalCenter.addedRequests.count, 1)
    }

    func testRefreshFromDuringPromptCannotOverrideGrant() async {
        let settings = AppSettings(defaults: makeDefaults())
        let center = TestLocalNotificationCenter()
        let manager = LocalNotificationManager(center: center)
        center.completeNextStatus(.notDetermined)
        manager.setEnabled(true, settings: settings)
        manager.refreshAuthorizationState(settings: settings)
        center.completeNextRequest(granted: true)
        await settleMainActorTasks()
        center.completeNextStatus(.notDetermined)
        await settleMainActorTasks()

        XCTAssertEqual(manager.authorizationState, .authorized)
        XCTAssertTrue(settings.notificationAlertsEnabled)
    }

    func testDeliveryErrorsRecoverAndCannotReturnAfterDisable() async {
        let settings = AppSettings(defaults: makeDefaults())
        let center = TestLocalNotificationCenter()
        let manager = LocalNotificationManager(center: center)
        center.nextAddError = CocoaError(.coderInvalidValue)
        manager.deliverVisualNudge(count: 1, personality: nil)
        await settleMainActorTasks()
        XCTAssertNotNil(manager.lastError)
        manager.deliverVisualNudge(count: 2, personality: nil)
        await settleMainActorTasks()
        XCTAssertNil(manager.lastError)

        center.nextAddError = CocoaError(.coderInvalidValue)
        manager.deliverVisualNudge(count: 3, personality: nil)
        manager.setEnabled(false, settings: settings)
        await settleMainActorTasks()
        XCTAssertNil(manager.lastError)
    }

    func testDeniedAuthorizationCanBecomeAllowedAtRuntime() async {
        let defaults = makeDefaults()
        let settings = AppSettings(defaults: defaults)
        let center = TestLocalNotificationCenter()
        let manager = LocalNotificationManager(center: center)

        center.completeNextStatus(.denied)
        await settleMainActorTasks()
        XCTAssertEqual(manager.authorizationState, .denied)

        manager.setEnabled(true, settings: settings)
        center.completeNextRequest(granted: true)
        await settleMainActorTasks()

        XCTAssertEqual(manager.authorizationState, .authorized)
        XCTAssertTrue(settings.notificationAlertsEnabled)
    }

    func testRequestErrorGoesOnceAlertsAreAllowedInSystemSettings() async {
        let settings = AppSettings(defaults: makeDefaults())
        let center = TestLocalNotificationCenter()
        let manager = LocalNotificationManager(center: center)
        center.completeNextStatus(.denied)
        await settleMainActorTasks()

        manager.setEnabled(true, settings: settings)
        center.completeNextRequest(granted: false, error: CocoaError(.featureUnsupported))
        await settleMainActorTasks()
        center.completeNextStatus(.denied)
        await settleMainActorTasks()
        XCTAssertNotNil(manager.lastError)

        manager.refreshAuthorizationState(settings: settings)
        center.completeNextStatus(.authorized)
        await settleMainActorTasks()
        XCTAssertNil(manager.lastError)
    }

    func testAuthorizationRefreshDisablesAlertsAfterPermissionIsRevoked() async {
        let defaults = makeDefaults()
        let settings = AppSettings(defaults: defaults)
        let center = TestLocalNotificationCenter()
        let manager = LocalNotificationManager(center: center)

        center.completeNextStatus(.authorized)
        await settleMainActorTasks()
        manager.setEnabled(true, settings: settings)
        center.completeNextRequest(granted: true)
        await settleMainActorTasks()
        XCTAssertTrue(settings.notificationAlertsEnabled)

        manager.refreshAuthorizationState(settings: settings)
        center.completeNextStatus(.denied)
        await settleMainActorTasks()

        XCTAssertEqual(manager.authorizationState, .denied)
        XCTAssertFalse(settings.notificationAlertsEnabled)
    }

    func testOlderAuthorizationReplyCannotOverrideANewerChoice() async {
        let defaults = makeDefaults()
        let settings = AppSettings(defaults: defaults)
        let center = TestLocalNotificationCenter()
        let manager = LocalNotificationManager(center: center)

        center.completeNextStatus(.notDetermined)
        await settleMainActorTasks()
        manager.setEnabled(true, settings: settings)
        manager.setEnabled(false, settings: settings)
        center.completeNextRequest(granted: true)
        await settleMainActorTasks()

        XCTAssertFalse(settings.notificationAlertsEnabled)
        XCTAssertEqual(center.removedPendingIdentifiers, [LocalNotificationManager.notificationIdentifier])
        XCTAssertEqual(center.removedDeliveredIdentifiers, [LocalNotificationManager.notificationIdentifier])
    }

    func testNotificationActionsRouteExplicitlyAndIgnoreDismissal() {
        let center = TestLocalNotificationCenter()
        let manager = LocalNotificationManager(center: center)
        var events: [String] = []
        manager.onAcknowledge = { events.append("acknowledge") }
        manager.onSnooze = { events.append("snooze") }
        manager.onPause = { events.append("pause") }
        manager.onOpen = { events.append("open") }

        manager.handleNotificationAction(LocalNotificationManager.acknowledgeAction)
        manager.handleNotificationAction(LocalNotificationManager.snoozeAction)
        manager.handleNotificationAction(LocalNotificationManager.pauseAction)
        manager.handleNotificationAction(UNNotificationDefaultActionIdentifier)
        manager.handleNotificationAction(UNNotificationDismissActionIdentifier)
        manager.handleNotificationAction("BEDDY_BUTLER_UNKNOWN_ACTION")

        XCTAssertEqual(events, ["acknowledge", "snooze", "pause", "open"])
    }

    func testAlertActionsStayWithinTheirOvernightWindow() throws {
        let settings = AppSettings(defaults: makeDefaults())
        settings.completeOnboarding()
        settings.updateStartSeconds(23 * 3600)
        settings.updateBedSeconds(3600)
        let manager = LocalNotificationManager(center: TestLocalNotificationCenter(), settings: settings)
        var events: [String] = []
        manager.onSnooze = { events.append("snooze") }
        manager.onPause = { events.append("pause") }
        manager.onAcknowledge = { events.append("acknowledge") }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        let date = DateComponents(year: 2026, month: 12, day: 14, hour: 23, minute: 30)
        let delivery = try XCTUnwrap(calendar.date(from: date))
        func respond(_ action: String, afterMinutes minutes: Int) {
            manager.handleNotificationResponse(
                action, deliveredAt: delivery,
                now: delivery.addingTimeInterval(TimeInterval(minutes * 60)), calendar: calendar
            )
        }

        for action in [LocalNotificationManager.pauseAction, LocalNotificationManager.snoozeAction] {
            respond(action, afterMinutes: 60)
            respond(action, afterMinutes: 90)
            respond(action, afterMinutes: 1440)
        }
        respond(LocalNotificationManager.acknowledgeAction, afterMinutes: 1440)
        XCTAssertEqual(events, ["pause", "snooze", "acknowledge"])
    }

    func testAlertActionsSucceedAcrossOverlappingActiveSpanAndStillRejectAfterSpanEnds() throws {
        let settings = AppSettings(defaults: makeDefaults())
        settings.completeOnboarding()
        settings.updateStartSeconds(22 * 3_600)
        settings.updateBedSeconds(10 * 3_600)
        settings.updateAlternateScheduleEnabled(true)
        for weekday in 1...7 {
            settings.updateAlternateScheduleWeekday(weekday, isSelected: weekday == 3)
        }
        settings.updateAlternateStartSeconds(8 * 3_600)
        settings.updateAlternateBedSeconds(12 * 3_600)

        let manager = LocalNotificationManager(center: TestLocalNotificationCenter(), settings: settings)
        var events: [String] = []
        manager.onSnooze = { events.append("snooze") }
        manager.onPause = { events.append("pause") }

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        // Mon 22:00..Tue 10:00 overlaps Tue 08:00..Tue 12:00 -> single active span Mon 22:00..Tue 12:00.
        let deliveredBeforeOverlap = try XCTUnwrap(
            calendar.date(from: DateComponents(year: 2026, month: 12, day: 15, hour: 7, minute: 30))
        )
        let deliveredInOverlap = try XCTUnwrap(
            calendar.date(from: DateComponents(year: 2026, month: 12, day: 15, hour: 9, minute: 30))
        )
        let nowInSecondWindow = try XCTUnwrap(
            calendar.date(from: DateComponents(year: 2026, month: 12, day: 15, hour: 10, minute: 30))
        )
        let nowAfterSpanEnded = try XCTUnwrap(
            calendar.date(from: DateComponents(year: 2026, month: 12, day: 15, hour: 12, minute: 0))
        )
        let nowNextNight = try XCTUnwrap(
            calendar.date(from: DateComponents(year: 2026, month: 12, day: 15, hour: 22, minute: 30))
        )

        manager.handleNotificationResponse(
            LocalNotificationManager.snoozeAction,
            deliveredAt: deliveredBeforeOverlap,
            now: nowInSecondWindow,
            calendar: calendar
        )
        manager.handleNotificationResponse(
            LocalNotificationManager.pauseAction,
            deliveredAt: deliveredInOverlap,
            now: nowInSecondWindow,
            calendar: calendar
        )
        // Must still reject once the contiguous span ends or on the next night's separate window.
        manager.handleNotificationResponse(
            LocalNotificationManager.pauseAction,
            deliveredAt: deliveredBeforeOverlap,
            now: nowAfterSpanEnded,
            calendar: calendar
        )
        manager.handleNotificationResponse(
            LocalNotificationManager.snoozeAction,
            deliveredAt: deliveredInOverlap,
            now: nowNextNight,
            calendar: calendar
        )

        XCTAssertEqual(events, ["snooze", "pause"])
    }

    func testDeliverVisualNudgeBuildsSilentGroupedRequestsAndSurfacesErrors() async throws {
        let center = TestLocalNotificationCenter()
        let manager = LocalNotificationManager(center: center)

        manager.deliverVisualNudge(count: 1, personality: nil)
        let silentSingle = try XCTUnwrap(center.addedRequests.last)
        XCTAssertEqual(silentSingle.identifier, LocalNotificationManager.notificationIdentifier)
        XCTAssertEqual(silentSingle.content.title, "Bedtime nudge")
        XCTAssertEqual(
            silentSingle.content.body,
            "A silent bedtime reminder is waiting in the menu bar."
        )
        XCTAssertEqual(
            silentSingle.content.categoryIdentifier,
            LocalNotificationManager.categoryIdentifier
        )
        XCTAssertEqual(
            silentSingle.content.threadIdentifier,
            LocalNotificationManager.notificationIdentifier
        )
        XCTAssertNil(silentSingle.content.sound)

        manager.deliverVisualNudge(count: 1, personality: .shy)
        let voicedSingle = try XCTUnwrap(center.addedRequests.last)
        XCTAssertEqual(
            voicedSingle.content.body,
            "Your shy butler is waiting in the menu bar."
        )

        manager.deliverVisualNudge(count: 3, personality: .zombie)
        let multiple = try XCTUnwrap(center.addedRequests.last)
        XCTAssertEqual(multiple.content.body, "3 bedtime nudges are waiting.")

        center.nextAddError = CocoaError(.coderInvalidValue)
        manager.deliverVisualNudge(count: 1, personality: nil)
        await settleMainActorTasks()
        XCTAssertNotNil(manager.lastError)
    }

    func testSnoozeActionTitleTracksConfiguredDuration() throws {
        let center = TestLocalNotificationCenter()
        let manager = LocalNotificationManager(center: center, snoozeMinutes: 30)

        let initialCategory = try XCTUnwrap(center.registeredCategories.first)
        let initialSnooze = try XCTUnwrap(
            initialCategory.actions.first { $0.identifier == LocalNotificationManager.snoozeAction }
        )
        XCTAssertEqual(initialSnooze.title, "Snooze 30 min")
        XCTAssertEqual(center.categoryRegistrationCount, 1)

        manager.updateSnoozeMinutes(30)
        XCTAssertEqual(center.categoryRegistrationCount, 1)

        manager.updateSnoozeMinutes(20)
        XCTAssertEqual(center.categoryRegistrationCount, 2)
        let updatedCategory = try XCTUnwrap(center.registeredCategories.first)
        let updatedSnooze = try XCTUnwrap(
            updatedCategory.actions.first { $0.identifier == LocalNotificationManager.snoozeAction }
        )
        XCTAssertEqual(updatedSnooze.title, "Snooze 20 min")
    }

    func testSnoozeAndPauseOnAPreviewedAlertPutThePreviewAway() throws {
        let settings = AppSettings(defaults: makeDefaults())
        settings.completeOnboarding()
        let manager = LocalNotificationManager(center: TestLocalNotificationCenter(), settings: settings)
        var events: [String] = []
        manager.onAcknowledge = { events.append("acknowledge") }
        manager.onSnooze = { events.append("snooze") }
        manager.onPause = { events.append("pause") }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        let midday = try XCTUnwrap(
            calendar.date(from: DateComponents(year: 2026, month: 12, day: 15, hour: 12)))
        let bedtime = try XCTUnwrap(
            calendar.date(from: DateComponents(year: 2026, month: 12, day: 15, hour: 22)))
        let respond = { (action: String, date: Date) in
            manager.handleNotificationResponse(action, deliveredAt: date, now: date, calendar: calendar)
        }

        settings.recordVisualNudgePreview(at: midday)
        respond(LocalNotificationManager.snoozeAction, midday)
        respond(LocalNotificationManager.pauseAction, midday)
        XCTAssertEqual(events, ["acknowledge", "acknowledge"])

        // During the bedtime window the buttons do what they say.
        respond(LocalNotificationManager.snoozeAction, bedtime)
        XCTAssertEqual(events.last, "snooze")

        // A real nudge left from an earlier night keeps waiting.
        settings.recordVisualNudge(at: midday)
        respond(LocalNotificationManager.pauseAction, midday)
        XCTAssertEqual(events, ["acknowledge", "acknowledge", "snooze"])
    }

    private func makeDefaults() -> UserDefaults {
        makeIsolatedDefaults(prefix: "BeddyButler.NotificationTests")
    }

    private func settleMainActorTasks() async {
        for _ in 0..<4 {
            await Task.yield()
        }
    }
}

@MainActor
private final class TestLocalNotificationCenter: LocalNotificationCenter {
    private var statusCompletions: [@Sendable (UNAuthorizationStatus) -> Void] = []
    private var requestCompletions: [@Sendable (Bool, (any Error)?) -> Void] = []

    private(set) var addedRequests: [UNNotificationRequest] = []
    private(set) var registeredCategories: Set<UNNotificationCategory> = []
    private(set) var categoryRegistrationCount = 0
    private(set) var removedPendingIdentifiers: [String] = []
    private(set) var removedDeliveredIdentifiers: [String] = []
    var nextAddError: (any Error)?

    func setDelegate(_ delegate: (any UNUserNotificationCenterDelegate)?) {}

    func setNotificationCategories(_ categories: Set<UNNotificationCategory>) {
        registeredCategories = categories
        categoryRegistrationCount += 1
    }

    func requestAuthorization(
        options: UNAuthorizationOptions,
        completionHandler: @escaping @Sendable (Bool, (any Error)?) -> Void
    ) {
        requestCompletions.append(completionHandler)
    }

    func getAuthorizationStatus(
        _ completionHandler: @escaping @Sendable (UNAuthorizationStatus) -> Void
    ) {
        statusCompletions.append(completionHandler)
    }

    func add(
        _ request: UNNotificationRequest,
        withCompletionHandler completionHandler: @escaping @Sendable ((any Error)?) -> Void
    ) {
        addedRequests.append(request)
        let error = nextAddError
        nextAddError = nil
        completionHandler(error)
    }

    func removePendingNotificationRequests(withIdentifiers identifiers: [String]) {
        removedPendingIdentifiers = identifiers
    }

    func removeDeliveredNotifications(withIdentifiers identifiers: [String]) {
        removedDeliveredIdentifiers = identifiers
    }

    func completeNextStatus(_ status: UNAuthorizationStatus) {
        XCTAssertFalse(statusCompletions.isEmpty)
        statusCompletions.removeFirst()(status)
    }

    func completeNextRequest(granted: Bool, error: (any Error)? = nil) {
        XCTAssertFalse(requestCompletions.isEmpty)
        requestCompletions.removeFirst()(granted, error)
    }
}

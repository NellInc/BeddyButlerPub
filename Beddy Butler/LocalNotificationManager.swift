import AppKit
import SwiftUI
import UserNotifications

enum NotificationAuthorizationState: Equatable {
    case unknown
    case authorized
    case denied
}

@MainActor
protocol LocalNotificationCenter: AnyObject {
    func setDelegate(_ delegate: (any UNUserNotificationCenterDelegate)?)
    func setNotificationCategories(_ categories: Set<UNNotificationCategory>)
    func requestAuthorization(
        options: UNAuthorizationOptions,
        completionHandler: @escaping @Sendable (Bool, (any Error)?) -> Void
    )
    func getAuthorizationStatus(
        _ completionHandler: @escaping @Sendable (UNAuthorizationStatus) -> Void
    )
    func add(
        _ request: UNNotificationRequest,
        withCompletionHandler completionHandler: @escaping @Sendable ((any Error)?) -> Void
    )
    func removePendingNotificationRequests(withIdentifiers identifiers: [String])
    func removeDeliveredNotifications(withIdentifiers identifiers: [String])
}

@MainActor
final class SystemLocalNotificationCenter: LocalNotificationCenter {
    private let center: UNUserNotificationCenter

    init(center: UNUserNotificationCenter = .current()) {
        self.center = center
    }

    func setDelegate(_ delegate: (any UNUserNotificationCenterDelegate)?) {
        center.delegate = delegate
    }

    func setNotificationCategories(_ categories: Set<UNNotificationCategory>) {
        center.setNotificationCategories(categories)
    }

    func requestAuthorization(
        options: UNAuthorizationOptions,
        completionHandler: @escaping @Sendable (Bool, (any Error)?) -> Void
    ) {
        center.requestAuthorization(options: options, completionHandler: completionHandler)
    }

    func getAuthorizationStatus(
        _ completionHandler: @escaping @Sendable (UNAuthorizationStatus) -> Void
    ) {
        center.getNotificationSettings { settings in
            completionHandler(settings.authorizationStatus)
        }
    }

    func add(
        _ request: UNNotificationRequest,
        withCompletionHandler completionHandler: @escaping @Sendable ((any Error)?) -> Void
    ) {
        center.add(request, withCompletionHandler: completionHandler)
    }

    func removePendingNotificationRequests(withIdentifiers identifiers: [String]) {
        center.removePendingNotificationRequests(withIdentifiers: identifiers)
    }

    func removeDeliveredNotifications(withIdentifiers identifiers: [String]) {
        center.removeDeliveredNotifications(withIdentifiers: identifiers)
    }
}

@MainActor
final class LocalNotificationManager: NSObject, ObservableObject, VisualNotificationDelivering,
    UNUserNotificationCenterDelegate
{
    static let categoryIdentifier = "BEDDY_BUTLER_VISUAL_NUDGE"
    static let acknowledgeAction = "BEDDY_BUTLER_ACKNOWLEDGE"
    static let snoozeAction = "BEDDY_BUTLER_SNOOZE"
    static let pauseAction = "BEDDY_BUTLER_PAUSE"
    static let notificationIdentifier = "BeddyButler.visualNudge"

    @Published private(set) var authorizationState: NotificationAuthorizationState = .unknown
    @Published private(set) var lastError: String?

    var onAcknowledge: (() -> Void)?
    var onSnooze: (() -> Void)?
    var onPause: (() -> Void)?
    var onOpen: (() -> Void)?

    private let center: any LocalNotificationCenter
    private weak var settings: AppSettings?
    private var snoozeMinutes: Int
    private var lastAuthorizationStatus: UNAuthorizationStatus?
    private var authorizationRequestID = UUID()
    private var authorizationRefreshID = UUID()
    private var deliveryID = UUID()

    init(
        center: any LocalNotificationCenter = SystemLocalNotificationCenter(),
        snoozeMinutes: Int = 30,
        settings: AppSettings? = nil
    ) {
        self.center = center
        self.snoozeMinutes = snoozeMinutes
        self.settings = settings
        super.init()
        center.setDelegate(self)
        registerCategory()
        refreshAuthorizationState(settings: settings)
    }

    func updateSnoozeMinutes(_ minutes: Int) {
        let normalized = min(max(minutes, 1), 1440)
        guard normalized != snoozeMinutes else { return }
        snoozeMinutes = normalized
        registerCategory()
    }

    func setEnabled(_ enabled: Bool, settings: AppSettings) {
        lastError = nil
        authorizationRequestID = UUID()
        authorizationRefreshID = UUID()
        let requestID = authorizationRequestID
        guard enabled else {
            settings.updateNotificationAlertsEnabled(false)
            clearVisualNudges()
            return
        }

        center.requestAuthorization(options: [.alert]) { [weak self, weak settings] granted, error in
            Task { @MainActor in
                guard let self, let settings else { return }
                guard self.authorizationRequestID == requestID else { return }
                // Reactivation can start a status read while the permission prompt is open.
                self.authorizationRefreshID = UUID()
                if let error {
                    self.lastError = error.localizedDescription
                    settings.updateNotificationAlertsEnabled(false)
                    self.refreshAuthorizationState(settings: settings)
                } else {
                    self.lastError = nil
                    self.lastAuthorizationStatus = granted ? .authorized : .denied
                    self.authorizationState = granted ? .authorized : .denied
                    settings.updateNotificationAlertsEnabled(granted)
                }
            }
        }
    }

    func refreshAuthorizationState(settings: AppSettings? = nil) {
        authorizationRefreshID = UUID()
        let refreshID = authorizationRefreshID
        let targetSettings = settings ?? self.settings
        center.getAuthorizationStatus { [weak self, weak targetSettings] status in
            Task { @MainActor in
                guard let self else { return }
                guard self.authorizationRefreshID == refreshID else { return }
                self.lastAuthorizationStatus = status
                switch status {
                case .authorized, .provisional, .ephemeral:
                    // Allowed in System Settings since a request failed, so its error is out of date.
                    if self.authorizationState != .authorized { self.lastError = nil }
                    self.authorizationState = .authorized
                case .denied:
                    self.authorizationState = .denied
                    targetSettings?.updateNotificationAlertsEnabled(false)
                case .notDetermined:
                    self.authorizationState = .unknown
                    targetSettings?.updateNotificationAlertsEnabled(false)
                @unknown default:
                    self.authorizationState = .unknown
                }
            }
        }
    }

    func deliverVisualNudge(count: Int, personality: ButlerPersonality?) {
        guard authorizationState != .denied, lastAuthorizationStatus != .notDetermined else { return }
        deliveryID = UUID()
        let requestID = deliveryID
        let content = UNMutableNotificationContent()
        content.title = "Bedtime nudge"
        if count > 1 {
            content.body = "\(count) bedtime nudges are waiting."
        } else if let personality {
            content.body = "Your \(personality.title.lowercased()) butler is waiting in the menu bar."
        } else {
            content.body = "A silent bedtime reminder is waiting in the menu bar."
        }
        content.categoryIdentifier = Self.categoryIdentifier
        content.threadIdentifier = Self.notificationIdentifier
        content.sound = nil

        center.add(
            UNNotificationRequest(
                identifier: Self.notificationIdentifier,
                content: content,
                trigger: nil
            ),
            withCompletionHandler: { [weak self] error in
                Task { @MainActor in
                    guard let self, self.deliveryID == requestID else { return }
                    self.lastError = error?.localizedDescription
                }
            }
        )
    }

    func clearVisualNudges() {
        deliveryID = UUID()
        center.removePendingNotificationRequests(withIdentifiers: [Self.notificationIdentifier])
        center.removeDeliveredNotifications(withIdentifiers: [Self.notificationIdentifier])
    }

    func openSystemSettings() {
        guard
            let url = URL(
                string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension"
            )
        else {
            return
        }
        NSWorkspace.shared.open(url)
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner, .list]
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse
    ) async {
        let actionIdentifier = response.actionIdentifier
        let deliveredAt = response.notification.date
        await MainActor.run { [weak self] in
            self?.handleNotificationResponse(actionIdentifier, deliveredAt: deliveredAt)
        }
    }

    func handleNotificationResponse(
        _ actionIdentifier: String,
        deliveredAt: Date,
        now: Date = Date(),
        calendar: Calendar = .autoupdatingCurrent
    ) {
        // Alerts can outlive their window. Pause from an old alert must never mute the next night.
        if actionIdentifier == Self.pauseAction || actionIdentifier == Self.snoozeAction {
            guard let settings, settings.hasActivatedSchedule, deliveredAt <= now,
                let span = ScheduleCalculator(calendar: calendar).activeSpan(
                    containing: now, schedule: settings.weeklySchedule
                ),
                span.contains(deliveredAt)
            else {
                // A preview outside the bedtime window has nothing to snooze or pause, so either
                // button puts it away.
                if settings?.visualNudgeIsPreview == true { onAcknowledge?() }
                return
            }
        }
        handleNotificationAction(actionIdentifier)
    }

    func handleNotificationAction(_ actionIdentifier: String) {
        switch actionIdentifier {
        case Self.acknowledgeAction:
            onAcknowledge?()
        case Self.snoozeAction:
            onSnooze?()
        case Self.pauseAction:
            onPause?()
        case UNNotificationDefaultActionIdentifier:
            onOpen?()
        case UNNotificationDismissActionIdentifier:
            break
        default:
            break
        }
    }

    private func registerCategory() {
        let actions = [
            UNNotificationAction(
                identifier: Self.acknowledgeAction,
                title: "Acknowledge"
            ),
            UNNotificationAction(
                identifier: Self.snoozeAction,
                title: "Snooze \(snoozeMinutes) min"
            ),
            UNNotificationAction(
                identifier: Self.pauseAction,
                title: "Pause Tonight"
            ),
        ]
        center.setNotificationCategories([
            UNNotificationCategory(
                identifier: Self.categoryIdentifier,
                actions: actions,
                intentIdentifiers: []
            )
        ])
    }
}

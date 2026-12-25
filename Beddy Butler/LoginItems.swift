import Combine
import ServiceManagement

protocol LoginItemService: AnyObject {
    var status: SMAppService.Status { get }
    func register() throws
    func unregister() throws
}

extension SMAppService: LoginItemService {}

enum LoginItemState: Equatable, Sendable {
    case disabled
    case enabled
    case requiresApproval
    case unavailable

    init(status: SMAppService.Status) {
        switch status {
        case .notRegistered:
            self = .disabled
        case .enabled:
            self = .enabled
        case .requiresApproval:
            self = .requiresApproval
        case .notFound:
            self = .unavailable
        @unknown default:
            self = .unavailable
        }
    }
}

@MainActor
final class LoginItemManager: ObservableObject {
    @Published private(set) var state: LoginItemState
    @Published private(set) var lastError: String?

    private let service: LoginItemService

    init(service: LoginItemService = SMAppService.mainApp) {
        self.service = service
        state = LoginItemState(status: service.status)
    }

    var isEnabled: Bool {
        state == .enabled || state == .requiresApproval
    }

    func refresh() {
        let updated = LoginItemState(status: service.status)
        // An error about the last attempt is out of date once the state has moved on.
        if updated != state { lastError = nil }
        state = updated
    }

    func setEnabled(_ enabled: Bool) {
        lastError = nil

        do {
            let isRegistered = service.status == .enabled || service.status == .requiresApproval
            if enabled {
                // Registering from .notFound often succeeds; otherwise the error surfaces in lastError.
                if !isRegistered {
                    try service.register()
                }
            } else if isRegistered {
                try service.unregister()
            }
        } catch {
            lastError = error.localizedDescription
        }

        // A failed attempt can itself change the state, and its error has to stay.
        state = LoginItemState(status: service.status)
    }

    func openSystemSettings() {
        SMAppService.openSystemSettingsLoginItems()
    }
}

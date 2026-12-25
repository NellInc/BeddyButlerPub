import AppKit
import ServiceManagement
import SwiftUI
import XCTest

@testable import Beddy_Butler

private final class FakeLoginItemService: LoginItemService {
    var status: SMAppService.Status
    var error: Error?
    var statusAfterError: SMAppService.Status?
    var registerCount = 0
    var unregisterCount = 0

    init(status: SMAppService.Status) {
        self.status = status
    }

    func register() throws {
        registerCount += 1
        if let error {
            status = statusAfterError ?? status
            throw error
        }
        status = .enabled
    }

    func unregister() throws {
        unregisterCount += 1
        if let error { throw error }
        status = .notRegistered
    }
}

private struct TestLoginError: LocalizedError {
    var errorDescription: String? { "Login item test failure" }
}

final class BeddyButlerLoginTests: XCTestCase {
    func testAboutPanelCreditsBothDesignersAndEngineers() throws {
        XCTAssertEqual(
            ApplicationMetadata.creditLine,
            "Design and engineering by Nell Watson and David Garces."
        )
        XCTAssertEqual(ApplicationMetadata.qaCreditLine, "QA by Filip Alimpić.")
        XCTAssertEqual(ApplicationMetadata.versionDescription, "Version 2.0.9 · Build 621")
        XCTAssertEqual(ApplicationMetadata.versionCopyText, "Beddy Butler 2.0.9 (Build 621)")
        XCTAssertEqual(ApplicationMetadata.copyrightLine, "© 2015–2026 Nell Watson Inc.")
    }

    func testSystemStatusesMapToPresentationState() {
        XCTAssertEqual(LoginItemState(status: .notRegistered), .disabled)
        XCTAssertEqual(LoginItemState(status: .enabled), .enabled)
        XCTAssertEqual(LoginItemState(status: .requiresApproval), .requiresApproval)
        XCTAssertEqual(LoginItemState(status: .notFound), .unavailable)
    }

    @MainActor
    func testManagerRegistersAndUnregisters() {
        let service = FakeLoginItemService(status: .notRegistered)
        let manager = LoginItemManager(service: service)

        manager.setEnabled(true)
        XCTAssertTrue(manager.isEnabled)

        manager.setEnabled(false)
        XCTAssertFalse(manager.isEnabled)
    }

    @MainActor
    func testManagerSurfacesRegistrationErrors() {
        let service = FakeLoginItemService(status: .notRegistered)
        service.error = TestLoginError()
        let manager = LoginItemManager(service: service)

        manager.setEnabled(true)

        XCTAssertEqual(manager.lastError, "Login item test failure")
        XCTAssertFalse(manager.isEnabled)
    }

    @MainActor
    func testManagerAttemptsRegistrationWhenServiceIsNotFound() {
        let service = FakeLoginItemService(status: .notFound)
        let manager = LoginItemManager(service: service)
        XCTAssertEqual(manager.state, .unavailable)

        manager.setEnabled(true)

        XCTAssertEqual(service.registerCount, 1)
        XCTAssertEqual(manager.state, .enabled)
    }

    @MainActor
    func testManagerSurfacesNotFoundRegistrationErrors() {
        let service = FakeLoginItemService(status: .notFound)
        service.error = TestLoginError()
        let manager = LoginItemManager(service: service)

        manager.setEnabled(true)
        XCTAssertEqual(manager.lastError, "Login item test failure")

        manager.setEnabled(false)
        XCTAssertEqual(service.unregisterCount, 0)
        XCTAssertEqual(manager.state, .unavailable)
    }

    @MainActor
    func testErrorStaysAfterAFailedAttemptAndGoesOnceTheStateHasMovedOn() {
        let service = FakeLoginItemService(status: .notRegistered)
        service.error = TestLoginError()
        service.statusAfterError = .requiresApproval
        let manager = LoginItemManager(service: service)

        manager.setEnabled(true)
        XCTAssertEqual(manager.state, .requiresApproval)
        XCTAssertNotNil(manager.lastError)
        manager.refresh()
        XCTAssertNotNil(manager.lastError)

        service.status = .enabled
        manager.refresh()
        XCTAssertNil(manager.lastError)
    }

    @MainActor
    func testManagerKeepsPendingApprovalWhenEnablingAgain() {
        let service = FakeLoginItemService(status: .requiresApproval)
        let manager = LoginItemManager(service: service)

        manager.setEnabled(true)

        XCTAssertEqual(service.registerCount, 0)
        XCTAssertEqual(service.unregisterCount, 0)
        XCTAssertEqual(manager.state, .requiresApproval)
        XCTAssertTrue(manager.isEnabled)
    }

    @MainActor
    func testControlClickOnStatusItemRequestsTheMenu() {
        XCTAssertTrue(AppDelegate.isMenuRequest(type: .rightMouseUp, modifierFlags: []))
        XCTAssertTrue(AppDelegate.isMenuRequest(type: .leftMouseUp, modifierFlags: [.control]))
        XCTAssertFalse(AppDelegate.isMenuRequest(type: .leftMouseUp, modifierFlags: []))
        XCTAssertFalse(AppDelegate.isMenuRequest(type: .leftMouseUp, modifierFlags: [.option]))
        XCTAssertFalse(AppDelegate.isMenuRequest(type: nil, modifierFlags: []))
    }

    /// An app that lives in the menu bar is not active, so its panel has to ask for the keyboard.
    @MainActor
    func testThePanelHasTheKeyboardAndEscapeClosesIt() async throws {
        guard ProcessInfo.processInfo.environment["BEDDY_KEYBOARD_PROOF"] == "1" else {
            throw XCTSkip("Takes the keyboard, so it runs in CI, where nobody is typing")
        }
        func wait(until condition: () -> Bool) async throws {
            for _ in 0..<100 where !condition() { try await Task.sleep(nanoseconds: 50_000_000) }
        }
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        defer { NSStatusBar.system.removeStatusItem(item) }
        let button = try XCTUnwrap(item.button)
        let popover = NSPopover()
        popover.behavior = .transient
        popover.animates = false
        popover.contentViewController = NSHostingController(rootView: Button("Good night") {}.padding(40))
        defer { popover.close() }

        // Nothing opens from a new icon until the menu bar has given it a place.
        try await wait {
            if !popover.isShown { AppDelegate.show(popover, from: button) }
            return popover.isShown
        }
        let panel = try XCTUnwrap(popover.contentViewController?.view.window)
        try await wait { panel.isKeyWindow }
        XCTAssertTrue(panel.isKeyWindow)

        let escape = try XCTUnwrap(
            NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: panel.windowNumber, context: nil, characters: "\u{1B}",
                charactersIgnoringModifiers: "\u{1B}", isARepeat: false, keyCode: 53))
        NSApp.postEvent(escape, atStart: false)
        try await wait { !popover.isShown }
        XCTAssertFalse(popover.isShown)
    }

    private final class Rows: ObservableObject {
        @Published var extra: CGFloat = 0
    }

    /// Like the Tonight panel: a backdrop that would fill any height, behind rows that come and go.
    /// Wide enough to leave the screen on a Mac with few menu bar icons, unless it moves left of its arrow.
    private struct PanelWithRows: View {
        @ObservedObject var rows: Rows

        var body: some View {
            ZStack {
                Color.black
                Color.clear.frame(height: 200 + rows.extra)
            }
            .frame(width: 700)
        }
    }

    @MainActor
    func testThePanelFollowsItsContentAndStaysOnTheScreen() async throws {
        guard ProcessInfo.processInfo.environment["BEDDY_KEYBOARD_PROOF"] == "1" else {
            throw XCTSkip("Takes the keyboard, so it runs in CI, where nobody is typing")
        }
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        defer { NSStatusBar.system.removeStatusItem(item) }
        let button = try XCTUnwrap(item.button)
        let rows = Rows()
        let popover = NSPopover()
        popover.animates = false
        popover.contentViewController = AppDelegate.panelContent(PanelWithRows(rows: rows))
        defer { popover.close() }
        let screen = try XCTUnwrap(NSScreen.main).frame
        // A new icon starts at the left. A panel opened from there would only slide along with it.
        for _ in 0..<100 where !popover.isShown {
            if let icon = button.window?.frame, icon.midX > screen.midX { AppDelegate.show(popover, from: button) }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        let panel = try XCTUnwrap(popover.contentViewController?.view.window)
        try await Task.sleep(nanoseconds: 500_000_000)

        let height = panel.frame.height
        XCTAssertGreaterThanOrEqual(panel.frame.width, 700)
        for extra in [60, 0] as [CGFloat] {
            XCTAssertGreaterThanOrEqual(panel.frame.minX, screen.minX)
            XCTAssertLessThanOrEqual(panel.frame.maxX, screen.maxX)
            rows.extra = extra
            try await Task.sleep(nanoseconds: 500_000_000)
            XCTAssertEqual(panel.frame.height, height + extra, accuracy: 1)
        }
    }

    @MainActor
    func testAboutOpensInTheMiddleOfTheScreen() throws {
        let window = try XCTUnwrap(AboutWindowController().window)
        window.layoutIfNeeded()
        let screen = try XCTUnwrap(window.screen ?? NSScreen.main)
        XCTAssertEqual(window.frame.width, 520, accuracy: 1)
        XCTAssertEqual(window.frame.midX, screen.visibleFrame.midX, accuracy: 1)
    }

    @MainActor
    func testTestHostDoesNotStartTheApp() {
        // A live AppDelegate would arm real nudges from the developer's own defaults.
        XCTAssertNil(NSApp.delegate)
    }

    @MainActor
    func testMainMenuProvidesStandardKeyEquivalents() throws {
        // The test host runs without an AppDelegate, so build the menu from one directly.
        let delegate = AppDelegate()
        defer { withExtendedLifetime(delegate) {} }
        let mainMenu = delegate.makeMainMenu()
        func item(_ action: Selector, _ key: String, _ modifiers: NSEvent.ModifierFlags = .command) -> NSMenuItem? {
            mainMenu.items.compactMap(\.submenu).flatMap(\.items).first {
                $0.action == action && $0.keyEquivalent == key && $0.keyEquivalentModifierMask == modifiers
            }
        }

        XCTAssertNotNil(item(#selector(NSApplication.terminate(_:)), "q"))
        XCTAssertNotNil(item(#selector(NSApplication.hide(_:)), "h"))
        XCTAssertNotNil(item(Selector(("undo:")), "z"))
        XCTAssertNotNil(item(Selector(("redo:")), "z", [.command, .shift]))
        XCTAssertNotNil(item(#selector(NSText.cut(_:)), "x"))
        XCTAssertNotNil(item(#selector(NSText.copy(_:)), "c"))
        XCTAssertNotNil(item(#selector(NSText.paste(_:)), "v"))
        XCTAssertNotNil(item(#selector(NSText.selectAll(_:)), "a"))
        XCTAssertNotNil(item(#selector(NSWindow.performClose(_:)), "w"))
        XCTAssertNotNil(item(#selector(NSWindow.performMiniaturize(_:)), "m"))
        let preferences = try XCTUnwrap(
            mainMenu.items.compactMap(\.submenu).flatMap(\.items).first { $0.keyEquivalent == "," }
        )
        XCTAssertTrue(preferences.target is AppDelegate)
    }
}

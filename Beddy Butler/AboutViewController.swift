import AppKit
import Foundation
import SwiftUI

enum ApplicationMetadata {
    static let creditLine = "Design and engineering by Nell Watson and David Garces."
    static let qaCreditLine = "QA by Filip Alimpić."
    static let copyrightLine = "© 2015–2026 Nell Watson Inc."

    static var displayName: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String
            ?? Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String
            ?? "Beddy Butler"
    }

    static var versionDescription: String {
        "Version \(shortVersion) · Build \(buildNumber)"
    }

    static var versionCopyText: String {
        "\(displayName) \(shortVersion) (Build \(buildNumber))"
    }

    static var shortVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
            ?? "Unknown"
    }

    static var buildNumber: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String
            ?? "Unknown"
    }
}

@MainActor
struct AboutBeddyButlerView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast
    @State private var copiedVersion = false
    @State private var copyAttempt: UUID?
    @State private var hoveringVersion = false

    private var increasedContrast: Bool { contrast == .increased }

    private var versionLabel: String {
        guard copyAttempt != nil else { return ApplicationMetadata.versionDescription }
        return copiedVersion ? "Copied version" : "Copy failed"
    }

    private var versionSymbol: String {
        guard copyAttempt != nil else { return "doc.on.doc" }
        return copiedVersion ? "checkmark" : "xmark"
    }

    var body: some View {
        ZStack {
            BeddyBackdrop()

            VStack(spacing: 0) {
                // The full-bleed asset; recent macOS pads and masks applicationIconImage.
                Image(nsImage: NSImage(named: "AppIcon") ?? NSApp.applicationIconImage)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFit()
                    .frame(width: 154, height: 154)
                    .clipShape(RoundedRectangle(cornerRadius: 34, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 34, style: .continuous)
                            .strokeBorder(
                                increasedContrast
                                    ? BeddyPalette.highContrastBorder(reduceTransparency: reduceTransparency)
                                    : (reduceTransparency ? BeddyPalette.lineSolid : Color.white.opacity(0.16)),
                                lineWidth: increasedContrast ? 1.5 : 1
                            )
                    }
                    .shadow(
                        color: reduceTransparency ? .clear : .black.opacity(0.42),
                        radius: 24,
                        y: 12
                    )
                    .accessibilityLabel("Beddy Butler yawning beside a crescent moon")
                    .accessibilityIdentifier("about.icon")

                Text(ApplicationMetadata.displayName)
                    .font(.system(size: 32, weight: .bold, design: .rounded))
                    .tracking(-0.7)
                    .foregroundStyle(BeddyPalette.ink)
                    .padding(.top, 24)
                    .accessibilityIdentifier("about.title")

                Text("A gracious last call for the evening.")
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(BeddyPalette.blueBright)
                    .padding(.top, 5)

                Button {
                    NSPasteboard.general.clearContents()
                    copiedVersion = NSPasteboard.general.setString(
                        ApplicationMetadata.versionCopyText, forType: .string
                    )
                    copyAttempt = UUID()
                    AccessibilityAnnouncer.post(
                        copiedVersion ? "Copied \(ApplicationMetadata.versionCopyText)." : "Couldn’t copy version."
                    )
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: versionSymbol)
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(copiedVersion ? BeddyPalette.success : BeddyPalette.blue)
                        Text(versionLabel)
                            .font(.system(size: 11, weight: .semibold, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(copiedVersion ? BeddyPalette.success : BeddyPalette.muted)
                    }
                    .padding(.horizontal, 13)
                    .padding(.vertical, 7)
                    .background(
                        reduceTransparency
                            ? (hoveringVersion ? BeddyPalette.solidControl : BeddyPalette.solidCard)
                            : (hoveringVersion ? BeddyPalette.glassStrong : BeddyPalette.glass),
                        in: Capsule()
                    )
                    .overlay {
                        Capsule()
                            .strokeBorder(
                                copiedVersion
                                    ? BeddyPalette.success.opacity(increasedContrast ? 0.95 : 0.55)
                                    : BeddyPalette.borderColor(
                                        reduceTransparency: reduceTransparency,
                                        increasedContrast: increasedContrast,
                                        hovered: hoveringVersion
                                    ),
                                lineWidth: increasedContrast ? 1.5 : 1
                            )
                    }
                }
                .buttonStyle(.plain)
                .task(id: copyAttempt) {
                    guard copyAttempt != nil else { return }
                    try? await Task.sleep(for: .seconds(1.8))
                    guard !Task.isCancelled else { return }
                    copyAttempt = nil
                    copiedVersion = false
                }
                .onHover { hoveringVersion = $0 }
                .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: copiedVersion)
                .help("Copy version and build number for support reports.")
                .accessibilityLabel(ApplicationMetadata.versionDescription)
                .accessibilityHint("Copies the version and build number to the clipboard")
                .accessibilityIdentifier("about.version")
                .padding(.top, 15)

                Text(
                    "Beddy Butler waits quietly in your menu bar, then offers a gentle, persistent, occasionally theatrical reminder that tomorrow deserves a rested you."
                )
                .font(.system(size: 14))
                .foregroundStyle(BeddyPalette.muted)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 24)

                Text(ApplicationMetadata.creditLine)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(BeddyPalette.ink)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 18)
                    .accessibilityIdentifier("about.credit")

                Text(ApplicationMetadata.qaCreditLine)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(BeddyPalette.muted)
                    .padding(.top, 5)
                    .accessibilityIdentifier("about.qa-credit")

                HStack(spacing: 12) {
                    if let website = ExternalLinks.website {
                        Link(destination: website) {
                            Label("Visit website", systemImage: "safari")
                                .frame(minWidth: 120)
                        }
                        .buttonStyle(BeddyPrimaryButtonStyle(glow: BeddyPalette.blue))
                        .accessibilityIdentifier("about.website")
                    }

                    if let source = ExternalLinks.source {
                        Link(destination: source) {
                            Label("View source", systemImage: "chevron.left.forwardslash.chevron.right")
                                .frame(minWidth: 120)
                        }
                        .buttonStyle(BeddySecondaryButtonStyle())
                        .accessibilityIdentifier("about.source")
                    }
                }
                .padding(.top, 25)

                Text(ApplicationMetadata.copyrightLine)
                    .font(.system(size: 10))
                    .foregroundStyle(BeddyPalette.muted)
                    .padding(.top, 23)
            }
            .frame(maxWidth: 410)
            .padding(.horizontal, 48)
            .padding(.vertical, 40)
        }
        .frame(width: 520, height: 650)
        .preferredColorScheme(.dark)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("About Beddy Butler")
    }
}

@MainActor
final class AboutWindowController: NSWindowController {
    init() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 520, height: 650),
            styleMask: [.titled, .closable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.title = "About Beddy Butler"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isMovableByWindowBackground = true
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.backgroundColor = .clear
        window.appearance = NSAppearance(named: .darkAqua)
        window.contentViewController = NSHostingController(rootView: AboutBeddyButlerView())
        window.center()

        super.init(window: window)
        shouldCascadeWindows = false
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func present() {
        NSApp.activate(ignoringOtherApps: true)
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
    }
}

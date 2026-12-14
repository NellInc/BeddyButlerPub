import AppKit
import SwiftUI

enum BeddyPalette {
    static let night = Color(red: 6 / 255, green: 17 / 255, blue: 38 / 255)
    static let nightDeep = Color(red: 3 / 255, green: 9 / 255, blue: 22 / 255)
    static let nightLifted = Color(red: 7 / 255, green: 21 / 255, blue: 44 / 255)
    static let ink = Color(red: 246 / 255, green: 249 / 255, blue: 1)
    static let muted = Color(red: 174 / 255, green: 187 / 255, blue: 208 / 255)
    static let faint = Color(red: 120 / 255, green: 137 / 255, blue: 165 / 255)
    static let blue = Color(red: 128 / 255, green: 198 / 255, blue: 1)
    static let blueBright = Color(red: 169 / 255, green: 221 / 255, blue: 1)
    static let violet = Color(red: 158 / 255, green: 169 / 255, blue: 1)
    static let warm = Color(red: 242 / 255, green: 179 / 255, blue: 117 / 255)
    static let zombie = Color(red: 166 / 255, green: 209 / 255, blue: 138 / 255)
    static let success = Color(red: 166 / 255, green: 226 / 255, blue: 190 / 255)
    static let danger = Color(red: 244 / 255, green: 146 / 255, blue: 146 / 255)
    static let glass = Color(red: 15 / 255, green: 31 / 255, blue: 58 / 255).opacity(0.74)
    static let glassStrong = Color(red: 14 / 255, green: 29 / 255, blue: 54 / 255).opacity(0.90)
    // Opaque elevation surfaces for Reduce Transparency (stepped >= 1.5:1 from backdrop -> card -> control).
    static let solidWell = Color(red: 14 / 255, green: 26 / 255, blue: 49 / 255)
    static let solidSubtle = Color(red: 22 / 255, green: 38 / 255, blue: 66 / 255)
    static let solidCard = Color(red: 30 / 255, green: 49 / 255, blue: 82 / 255)
    static let solidControl = Color(red: 54 / 255, green: 79 / 255, blue: 118 / 255)
    static let solidControlHover = Color(red: 70 / 255, green: 98 / 255, blue: 140 / 255)
    static let solidControlPressed = Color(red: 84 / 255, green: 113 / 255, blue: 156 / 255)
    static let solidDestructive = Color(red: 72 / 255, green: 24 / 255, blue: 38 / 255)
    static let solidDestructiveHover = Color(red: 106 / 255, green: 36 / 255, blue: 55 / 255)
    static let solidDestructivePressed = Color(red: 124 / 255, green: 44 / 255, blue: 66 / 255)
    static let solidChipBlue = Color(red: 34 / 255, green: 82 / 255, blue: 138 / 255)
    static let solidChipBlueHover = Color(red: 46 / 255, green: 98 / 255, blue: 158 / 255)
    static let solidChipWarm = Color(red: 112 / 255, green: 74 / 255, blue: 38 / 255)
    static let solidChipWarmHover = Color(red: 132 / 255, green: 88 / 255, blue: 46 / 255)
    static let progressTrackSolid = Color(red: 46 / 255, green: 69 / 255, blue: 106 / 255)
    static let progressTrackHighContrast = Color(red: 104 / 255, green: 124 / 255, blue: 156 / 255)
    static let line = Color.white.opacity(0.12)
    static let lineHover = Color.white.opacity(0.20)
    static let lineSolid = Color(red: 74 / 255, green: 98 / 255, blue: 136 / 255)
    static let lineSolidHover = Color(red: 104 / 255, green: 132 / 255, blue: 174 / 255)
    // Meets WCAG 1.4.11 (>= 3.0:1) against nightDeep, night, glass, solidCard, and solidControl.
    static let lineStrong = Color.white.opacity(0.50)
    static let lineStrongSolid = Color(red: 152 / 255, green: 174 / 255, blue: 208 / 255)
    static let orbBottom = Color(red: 100 / 255, green: 143 / 255, blue: 228 / 255)
    static let orbGlyph = Color(red: 16 / 255, green: 37 / 255, blue: 66 / 255)
    static let cardEyebrow = Color(red: 145 / 255, green: 170 / 255, blue: 200 / 255)
    static let scheduleTime = Color(red: 219 / 255, green: 232 / 255, blue: 248 / 255)

    static func highContrastBorder(reduceTransparency: Bool) -> Color {
        reduceTransparency ? lineStrongSolid : lineStrong
    }

    static func borderColor(
        reduceTransparency: Bool,
        increasedContrast: Bool,
        hovered: Bool = false
    ) -> Color {
        if increasedContrast {
            return highContrastBorder(reduceTransparency: reduceTransparency)
        }
        if reduceTransparency {
            return hovered ? lineSolidHover : lineSolid
        }
        return hovered ? lineHover : line
    }
}

struct BeddyBackdrop: View {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        ZStack {
            if reduceTransparency {
                BeddyPalette.nightDeep
            } else {
                LinearGradient(
                    colors: [BeddyPalette.nightLifted, BeddyPalette.night, BeddyPalette.nightDeep],
                    startPoint: .top,
                    endPoint: .bottom
                )

                RadialGradient(
                    colors: [
                        Color(red: 44 / 255, green: 116 / 255, blue: 197 / 255).opacity(0.30),
                        .clear,
                    ],
                    center: .topTrailing,
                    startRadius: 20,
                    endRadius: 560
                )

                RadialGradient(
                    colors: [
                        Color(red: 85 / 255, green: 51 / 255, blue: 146 / 255).opacity(0.16),
                        .clear,
                    ],
                    center: .leading,
                    startRadius: 10,
                    endRadius: 620
                )

            }
        }
        .ignoresSafeArea()
        .accessibilityHidden(true)
    }
}

struct BeddyCard<Content: View>: View {
    let title: String
    let symbol: String
    let tint: Color
    var emphasized = false
    @ViewBuilder let content: () -> Content

    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    private var increasedContrast: Bool { contrast == .increased }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 10) {
                Image(systemName: symbol)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(tint)
                    .frame(width: 28, height: 28)
                    .background(
                        reduceTransparency ? BeddyPalette.solidWell : tint.opacity(0.16),
                        in: Circle()
                    )
                    .accessibilityHidden(true)

                Text(title)
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(BeddyPalette.ink)
                    .accessibilityAddTraits(.isHeader)
            }

            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(18)
        .background {
            ZStack {
                if reduceTransparency {
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .fill(BeddyPalette.solidCard)
                } else {
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .fill(.ultraThinMaterial)

                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .fill(BeddyPalette.glass)
                }

                if emphasized, !reduceTransparency {
                    LinearGradient(
                        colors: [tint.opacity(0.16), .clear],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                    .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                }
            }
        }
        .overlay {
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(
                    increasedContrast
                        ? AnyShapeStyle(BeddyPalette.highContrastBorder(reduceTransparency: reduceTransparency))
                        : reduceTransparency
                            ? AnyShapeStyle(BeddyPalette.lineSolid)
                            : AnyShapeStyle(
                                LinearGradient(
                                    colors: [
                                        Color.white.opacity(emphasized ? 0.22 : 0.16),
                                        BeddyPalette.line,
                                        Color.white.opacity(0.07),
                                    ],
                                    startPoint: .top,
                                    endPoint: .bottom
                                )
                            ),
                    lineWidth: increasedContrast ? 1.5 : 1
                )
        }
        .shadow(
            color: reduceTransparency ? .clear : .black.opacity(0.34),
            radius: emphasized ? 20 : 14,
            x: 0,
            y: emphasized ? 10 : 7
        )
        .foregroundStyle(BeddyPalette.ink)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text(title))
    }
}

private struct GlassCapsuleModifier: ViewModifier {
    let tint: Color

    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    private var increasedContrast: Bool { contrast == .increased }

    @ViewBuilder
    func body(content: Content) -> some View {
        if reduceTransparency {
            content
                .background(BeddyPalette.solidCard, in: Capsule())
                .overlay {
                    Capsule().strokeBorder(
                        increasedContrast ? BeddyPalette.lineStrongSolid : BeddyPalette.lineSolid,
                        lineWidth: increasedContrast ? 1.5 : 1
                    )
                }
        } else if #available(macOS 26.0, *) {
            content
                .glassEffect(.regular.tint(tint.opacity(0.24)), in: Capsule())
                .overlay {
                    if increasedContrast {
                        Capsule().strokeBorder(BeddyPalette.lineStrong, lineWidth: 1.5)
                    }
                }
        } else {
            content
                .background(.thinMaterial, in: Capsule())
                .overlay {
                    Capsule().strokeBorder(
                        increasedContrast ? BeddyPalette.lineStrong : BeddyPalette.line,
                        lineWidth: increasedContrast ? 1.5 : 1
                    )
                }
        }
    }
}

private struct BeddyControlState {
    let isEnabled: Bool
    let isHovering: Bool
    let isPressed: Bool
    let reduceMotion: Bool
    let reduceTransparency: Bool
    let increasedContrast: Bool

    var hovered: Bool { isHovering && isEnabled }
}

private struct BeddyButtonChrome<Content: View>: View {
    let isPressed: Bool
    let pressedScale: CGFloat
    let disabledOpacity: Double
    var highContrastDisabledOpacity: Double? = nil
    @ViewBuilder let content: (BeddyControlState) -> Content

    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast
    @State private var isHovering = false

    var body: some View {
        let increasedContrast = contrast == .increased
        let state = BeddyControlState(
            isEnabled: isEnabled,
            isHovering: isHovering,
            isPressed: isPressed,
            reduceMotion: reduceMotion,
            reduceTransparency: reduceTransparency,
            increasedContrast: increasedContrast
        )
        let resolvedDisabledOpacity =
            increasedContrast ? (highContrastDisabledOpacity ?? disabledOpacity) : disabledOpacity
        content(state)
            .scaleEffect(isPressed && !reduceMotion ? pressedScale : 1)
            .opacity(isEnabled ? 1 : resolvedDisabledOpacity)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: isHovering)
            .onHover { isHovering = $0 }
    }
}

struct BeddyPrimaryButtonStyle: ButtonStyle {
    let glow: Color

    func makeBody(configuration: Configuration) -> some View {
        BeddyButtonChrome(
            isPressed: configuration.isPressed,
            pressedScale: 0.98,
            disabledOpacity: 0.42,
            highContrastDisabledOpacity: 0.56
        ) { state in
            configuration.label
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(BeddyPalette.nightDeep)
                .padding(.horizontal, 15)
                .padding(.vertical, 9)
                .frame(minHeight: 36)
                .background {
                    LinearGradient(
                        colors: [
                            Color.white,
                            state.hovered
                                ? Color(red: 228 / 255, green: 241 / 255, blue: 1)
                                : Color(red: 216 / 255, green: 234 / 255, blue: 1),
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                    .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
                }
                .overlay {
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .strokeBorder(
                            state.increasedContrast
                                ? Color.white
                                : Color.white.opacity(state.hovered ? 0.8 : 0.55),
                            lineWidth: state.increasedContrast ? 1.5 : 1
                        )
                }
                .shadow(
                    color: state.reduceTransparency ? .clear : glow.opacity(state.hovered ? 0.34 : 0.24),
                    radius: state.hovered ? 14 : 11,
                    y: 6
                )
                .opacity(state.isPressed ? 0.84 : 1)
        }
    }
}

struct BeddySecondaryButtonStyle: ButtonStyle {
    var destructive = false

    func makeBody(configuration: Configuration) -> some View {
        BeddyButtonChrome(isPressed: configuration.isPressed, pressedScale: 0.985, disabledOpacity: 0.38) { state in
            configuration.label
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(destructive ? BeddyPalette.danger : BeddyPalette.ink)
                .padding(.horizontal, 13)
                .padding(.vertical, 8)
                .frame(minHeight: 34)
                .background {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(backgroundColor(state))
                }
                .overlay {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(borderColor(state), lineWidth: state.increasedContrast ? 1.5 : 1)
                }
        }
    }

    private func backgroundColor(_ state: BeddyControlState) -> Color {
        if state.reduceTransparency {
            if destructive {
                return state.isPressed
                    ? BeddyPalette.solidDestructivePressed
                    : (state.hovered ? BeddyPalette.solidDestructiveHover : BeddyPalette.solidDestructive)
            }
            return state.isPressed
                ? BeddyPalette.solidControlPressed
                : (state.hovered ? BeddyPalette.solidControlHover : BeddyPalette.solidControl)
        }
        if destructive {
            return BeddyPalette.danger.opacity(state.isPressed ? 0.18 : (state.hovered ? 0.13 : 0.075))
        }
        return Color.white.opacity(state.isPressed ? 0.13 : (state.hovered ? 0.095 : 0.055))
    }

    private func borderColor(_ state: BeddyControlState) -> Color {
        if destructive {
            if state.increasedContrast {
                return BeddyPalette.danger.opacity(state.reduceTransparency ? 0.95 : 0.90)
            }
            if state.reduceTransparency {
                return BeddyPalette.danger.opacity(state.hovered ? 0.65 : 0.45)
            }
            return BeddyPalette.danger.opacity(state.hovered ? 0.45 : 0.28)
        }
        return BeddyPalette.borderColor(
            reduceTransparency: state.reduceTransparency,
            increasedContrast: state.increasedContrast,
            hovered: state.hovered
        )
    }
}

struct BeddySubtleButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        BeddyButtonChrome(isPressed: configuration.isPressed, pressedScale: 1, disabledOpacity: 0.42) { state in
            configuration.label
                .padding(.horizontal, 9)
                .padding(.vertical, 6)
                .background(
                    backgroundColor(state),
                    in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                )
                .overlay {
                    if let stroke = borderColor(state) {
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(stroke, lineWidth: state.increasedContrast ? 1.5 : 1)
                    }
                }
                .contentShape(Rectangle())
                .opacity(state.isPressed ? 0.85 : 1)
        }
    }

    private func backgroundColor(_ state: BeddyControlState) -> Color {
        if state.reduceTransparency {
            return state.isPressed
                ? BeddyPalette.solidControlHover
                : (state.hovered ? BeddyPalette.solidControl : BeddyPalette.solidSubtle)
        }
        return Color.white.opacity(state.isPressed ? 0.11 : (state.hovered ? 0.065 : 0))
    }

    private func borderColor(_ state: BeddyControlState) -> Color? {
        if state.increasedContrast {
            return BeddyPalette.highContrastBorder(reduceTransparency: state.reduceTransparency)
        }
        if state.reduceTransparency {
            return state.hovered ? BeddyPalette.lineSolidHover : BeddyPalette.lineSolid
        }
        return nil
    }
}

struct BeddyCapsuleButtonStyle: ButtonStyle {
    var highlighted = false
    var highlightColor: Color = BeddyPalette.success

    func makeBody(configuration: Configuration) -> some View {
        BeddyButtonChrome(isPressed: configuration.isPressed, pressedScale: 0.985, disabledOpacity: 0.42) { state in
            configuration.label
                .padding(.horizontal, 13)
                .padding(.vertical, 7)
                .background(backgroundColor(state), in: Capsule())
                .overlay {
                    Capsule()
                        .strokeBorder(
                            borderColor(state),
                            lineWidth: state.increasedContrast ? 1.5 : 1
                        )
                }
                .contentShape(Capsule())
        }
    }

    private func backgroundColor(_ state: BeddyControlState) -> Color {
        if state.reduceTransparency {
            return state.isPressed
                ? BeddyPalette.solidControlHover
                : (state.hovered ? BeddyPalette.solidControl : BeddyPalette.solidCard)
        }
        return state.hovered || state.isPressed ? BeddyPalette.glassStrong : BeddyPalette.glass
    }

    private func borderColor(_ state: BeddyControlState) -> Color {
        if highlighted {
            return highlightColor.opacity(state.increasedContrast ? 0.95 : 0.55)
        }
        return BeddyPalette.borderColor(
            reduceTransparency: state.reduceTransparency,
            increasedContrast: state.increasedContrast,
            hovered: state.hovered
        )
    }
}

struct BeddyChipFlowLayout: Layout {
    var horizontalSpacing: CGFloat = 6
    var verticalSpacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = computeRows(maxWidth: proposal.width, subviews: subviews)
        let width = rows.map(\.width).max() ?? 0
        let height =
            rows.reduce(CGFloat(0)) { partial, row in
                partial + row.height
            } + CGFloat(max(rows.count - 1, 0)) * verticalSpacing
        return CGSize(width: width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let rows = computeRows(maxWidth: bounds.width, subviews: subviews)
        var y = bounds.minY
        for row in rows {
            var x = bounds.minX
            for item in row.items {
                let yOffset = (row.height - item.size.height) / 2
                subviews[item.index].place(
                    at: CGPoint(x: x, y: y + yOffset),
                    proposal: ProposedViewSize(item.size)
                )
                x += item.size.width + horizontalSpacing
            }
            y += row.height + verticalSpacing
        }
    }

    private struct RowItem {
        let index: Int
        let size: CGSize
    }

    private struct Row {
        var items: [RowItem] = []
        var width: CGFloat = 0
        var height: CGFloat = 0
    }

    private func computeRows(maxWidth: CGFloat?, subviews: Subviews) -> [Row] {
        let limit = maxWidth ?? .infinity
        var rows: [Row] = []
        var current = Row()
        for index in subviews.indices {
            let size = subviews[index].sizeThatFits(.unspecified)
            let candidateWidth =
                current.items.isEmpty ? size.width : current.width + horizontalSpacing + size.width
            if !current.items.isEmpty, candidateWidth > limit {
                rows.append(current)
                current = Row()
            }
            current.items.append(RowItem(index: index, size: size))
            current.width =
                current.items.count == 1 ? size.width : current.width + horizontalSpacing + size.width
            current.height = max(current.height, size.height)
        }
        if !current.items.isEmpty {
            rows.append(current)
        }
        return rows
    }
}

struct BeddyWeekdayChipStyle: ButtonStyle {
    let selected: Bool
    var tint: Color = BeddyPalette.blue

    func makeBody(configuration: Configuration) -> some View {
        BeddyButtonChrome(isPressed: configuration.isPressed, pressedScale: 0.97, disabledOpacity: 0.42) { state in
            configuration.label
                .font(.system(size: 12, weight: selected ? .semibold : .medium))
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .foregroundStyle(selected ? BeddyPalette.ink : BeddyPalette.muted)
                .padding(.horizontal, 7)
                .padding(.vertical, 6)
                .frame(minWidth: 48, minHeight: 30)
                .background {
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(backgroundColor(state))
                }
                .overlay {
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .strokeBorder(borderColor(state), lineWidth: state.increasedContrast ? 1.5 : 1)
                }
        }
    }

    private func backgroundColor(_ state: BeddyControlState) -> Color {
        if selected {
            if state.reduceTransparency {
                let isWarm = tint == BeddyPalette.warm
                if state.hovered || state.isPressed {
                    return isWarm ? BeddyPalette.solidChipWarmHover : BeddyPalette.solidChipBlueHover
                }
                return isWarm ? BeddyPalette.solidChipWarm : BeddyPalette.solidChipBlue
            }
            return tint.opacity(state.isPressed ? 0.34 : (state.hovered ? 0.28 : 0.22))
        }
        if state.reduceTransparency {
            return state.isPressed
                ? BeddyPalette.solidControl
                : (state.hovered ? BeddyPalette.solidSubtle : BeddyPalette.solidWell)
        }
        return Color.white.opacity(state.isPressed ? 0.10 : (state.hovered ? 0.075 : 0.04))
    }

    private func borderColor(_ state: BeddyControlState) -> Color {
        if selected {
            if state.increasedContrast {
                return tint
            }
            if state.reduceTransparency {
                return tint.opacity(state.hovered ? 0.85 : 0.72)
            }
            return tint.opacity(state.hovered ? 0.72 : 0.56)
        }
        return BeddyPalette.borderColor(
            reduceTransparency: state.reduceTransparency,
            increasedContrast: state.increasedContrast,
            hovered: state.hovered
        )
    }
}

enum BeddyDurationFormatter {
    static func text(startSeconds: Int, bedSeconds: Int) -> String? {
        guard startSeconds != bedSeconds else { return nil }
        let spanSeconds =
            bedSeconds > startSeconds
            ? bedSeconds - startSeconds
            : (AppSettings.secondsPerDay - startSeconds) + bedSeconds
        let totalMinutes = max(spanSeconds / 60, 1)
        let hours = totalMinutes / 60
        let minutes = totalMinutes % 60
        switch (hours, minutes) {
        case (0, let mins):
            return "\(mins) min"
        case (let hrs, 0):
            return "\(hrs) hr"
        case (let hrs, let mins):
            return "\(hrs) hr \(mins) min"
        }
    }
}

struct BeddyDurationBadge: View {
    let startSeconds: Int
    let bedSeconds: Int

    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    private var increasedContrast: Bool { contrast == .increased }

    var body: some View {
        if let label = BeddyDurationFormatter.text(startSeconds: startSeconds, bedSeconds: bedSeconds) {
            Text(label)
                .font(.system(size: 11.5, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(BeddyPalette.scheduleTime)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(
                    reduceTransparency ? BeddyPalette.solidWell : Color.white.opacity(0.06),
                    in: Capsule()
                )
                .overlay {
                    Capsule()
                        .strokeBorder(
                            BeddyPalette.borderColor(
                                reduceTransparency: reduceTransparency,
                                increasedContrast: increasedContrast
                            ),
                            lineWidth: increasedContrast ? 1.5 : 1
                        )
                }
                .accessibilityLabel("Window duration, \(label)")
        }
    }
}

private struct PrimaryGlassButtonModifier: ViewModifier {
    let tint: Color

    @ViewBuilder
    func body(content: Content) -> some View {
        content.buttonStyle(BeddyPrimaryButtonStyle(glow: tint))
    }
}

extension View {
    func glassCapsule(tint: Color) -> some View {
        modifier(GlassCapsuleModifier(tint: tint))
    }

    func primaryGlassButton(tint: Color = BeddyPalette.blue) -> some View {
        modifier(PrimaryGlassButtonModifier(tint: tint))
    }
}

@MainActor
enum AccessibilityAnnouncer {
    static func post(_ message: String) {
        guard !message.isEmpty else { return }
        NSAccessibility.post(
            element: NSApplication.shared,
            notification: .announcementRequested,
            userInfo: [
                .announcement: message,
                .priority: NSNumber(value: NSAccessibilityPriorityLevel.medium.rawValue),
            ]
        )
    }
}

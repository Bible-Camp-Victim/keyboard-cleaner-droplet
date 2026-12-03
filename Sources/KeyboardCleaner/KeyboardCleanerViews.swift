//
//  KeyboardCleanerViews.swift
//  KeyboardCleaner
//
//  The shelf widget, the notch row and the settings pane.
//

import AppKit
import DroppyKit
import SwiftUI

// MARK: - Colours

extension Color {
    /// A colour with a value for dark surfaces and one for light ones.
    static func keyboardCleaner(dark: (Double, Double, Double), light: (Double, Double, Double)) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            let value = isDark ? dark : light
            return NSColor(srgbRed: value.0, green: value.1, blue: value.2, alpha: 1)
        })
    }

    /// The teal of the keyboard.
    static let cleanerTeal = keyboardCleaner(dark: (0.40, 0.84, 0.94), light: (0.05, 0.47, 0.62))
    /// The yellow of the sparkle: a hold in progress.
    static let cleanerSpark = keyboardCleaner(dark: (1.00, 0.84, 0.30), light: (0.76, 0.50, 0.00))
    /// Let go.
    static let cleanerDone = keyboardCleaner(dark: (0.40, 0.88, 0.58), light: (0.10, 0.56, 0.30))
    /// The tick on the solid green disc.
    static let cleanerOnDone = keyboardCleaner(dark: (0.02, 0.13, 0.07), light: (1.00, 1.00, 1.00))
}

extension KeyboardCleanerDroplet {
    var isHolding: Bool { phase == .locked && holdStartedAt != nil }

    var tint: Color {
        switch phase {
        case .idle: return .cleanerTeal
        case .locked: return isHolding ? .cleanerSpark : .cleanerTeal
        case .unlocked: return .cleanerDone
        }
    }
}

// MARK: - Clocks

/// The widget's clock: Droppy's own timeline, which pauses with the shelf,
/// or the fixed moment a picture is drawn for.
private struct CleanerTimeline<Content: View>: View {
    @ObservedObject var droplet: KeyboardCleanerDroplet
    let step: Double
    @ViewBuilder let content: (Date) -> Content

    var body: some View {
        if let date = droplet.renderDate {
            content(date)
        } else {
            DroppyWidgetTimeline(every: step) { date in content(date) }
        }
    }
}

/// The same for the row in the notch.
private struct CleanerCompactClock<Content: View>: View {
    @ObservedObject var droplet: KeyboardCleanerDroplet
    let step: Double
    @ViewBuilder let content: (Date) -> Content

    var body: some View {
        if let date = droplet.renderDate {
            content(date)
        } else {
            DroppyCompactClock(every: step) { date in content(date) }
        }
    }
}

/// How far the hold has come, from 0 to 1. It runs to 1 over the hold's
/// length the moment a button goes down and springs back when it comes up,
/// so nothing redraws per frame.
private struct HoldProgress<Content: View>: View {
    @ObservedObject var droplet: KeyboardCleanerDroplet
    @ViewBuilder let content: (Double) -> Content
    @State private var fill = 0.0

    var body: some View {
        content(droplet.renderHold ?? fill)
            .onAppear { follow(animated: false) }
            .onChange(of: droplet.holdStartedAt) { _, _ in follow(animated: true) }
    }

    private func follow(animated: Bool) {
        guard droplet.renderHold == nil else { return }
        if let start = droplet.holdStartedAt, droplet.phase == .locked {
            let length = droplet.activeOptions.holdSeconds
            let done = min(1, max(0, Date().timeIntervalSince(start) / length))
            fill = done
            withAnimation(.linear(duration: length * (1 - done))) { fill = 1 }
        } else if animated {
            withAnimation(.spring(response: 0.4, dampingFraction: 0.8)) { fill = 0 }
        } else {
            fill = 0
        }
    }
}

// MARK: - Widget

struct KeyboardCleanerWidget: View {
    @ObservedObject var droplet: KeyboardCleanerDroplet

    var body: some View {
        DropletWidgetComposition {
            ShelfWidgetScaffold("Keyboard Cleaner", systemImage: "keyboard") {
                headerControls
            } content: {
                HStack(alignment: .center, spacing: DroppySpacing.md) {
                    KeyboardCleanerHero(droplet: droplet, showsCaption: true)
                    KeyboardCleanerDivider()
                    pane
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                        .animation(DroppyAnimation.state, value: droplet.phase)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            }
        } split: {
            ShelfWidgetScaffold("Keyboard Cleaner", systemImage: "keyboard") {
                headerControls
            } content: {
                HStack(alignment: .center, spacing: DroppySpacing.sm) {
                    KeyboardCleanerHero(droplet: droplet, showsCaption: false)
                    compactPane
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                        .animation(DroppyAnimation.state, value: droplet.phase)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            }
        }
    }

    @ViewBuilder private var headerControls: some View {
        if droplet.phase != .locked {
            Button(String(dropletLocalized: "Settings"), systemImage: "gearshape") {
                _ = droplet.host?.workspace.openSettings()
            }
            .labelStyle(.iconOnly)
            .help(String(dropletLocalized: "Keyboard Cleaner settings"))
        }
    }

    // MARK: Alone on the shelf

    @ViewBuilder private var pane: some View {
        if droplet.needsPermission, droplet.phase == .idle {
            message(
                String(dropletLocalized: "Accessibility is off"),
                String(dropletLocalized: "Droppy needs it to hold back the keyboard. Press the icon to open settings.")
            )
            .transition(DroppyTransition.element)
        } else {
            switch droplet.phase {
            case .idle:
                bars.transition(DroppyTransition.element)
            case .locked:
                locked.transition(DroppyTransition.element)
            case .unlocked:
                message(
                    String(dropletLocalized: "Unlocked"),
                    goodbye
                )
                .transition(DroppyTransition.element)
            }
        }
    }

    private var goodbye: String {
        let time = KeyboardCleanerFormat.clock(droplet.lastDuration)
        let keys = droplet.lastBlockedKeys
        if keys == 0 { return String(dropletLocalized: "Locked for \(time). Nothing was typed.") }
        return String(dropletLocalized: "Locked for \(time). \(keys) key presses went nowhere.")
    }

    private func message(_ title: String, _ detail: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .droppyWidgetText(.title)
                .lineLimit(1)
            Text(detail)
                .droppyWidgetText(.secondary)
                .lineLimit(2)
        }
    }

    /// Two bars of pills: what the lock covers and how long the hold is,
    /// then when it lets go by itself.
    private var bars: some View {
        VStack(alignment: .leading, spacing: DroppySpacing.xsm) {
            KeyboardCleanerPillBar(pills: topPills)
            KeyboardCleanerPillBar(pills: bottomPills)
        }
    }

    private var topPills: [KeyboardCleanerPill] {
        [1.0, 2, 3, 5, 10].map { seconds in
            let label = KeyboardCleanerFormat.seconds(seconds)
            return KeyboardCleanerPill(
                id: "hold.\(seconds)",
                title: String(dropletLocalized: "Hold \(label)"),
                systemImage: "hand.tap.fill",
                tint: .cleanerSpark,
                isOn: droplet.holdSeconds == seconds,
                help: String(dropletLocalized: "Hold a mouse or trackpad button this long to unlock")
            ) { droplet.set(seconds, for: "holdSeconds") }
        }
    }

    private var bottomPills: [KeyboardCleanerPill] {
        var pills = [
            KeyboardCleanerPill(
                id: "pointer",
                title: String(dropletLocalized: "Trackpad and mouse"),
                systemImage: "cursorarrow.motionlines",
                tint: .cleanerTeal,
                isOn: droplet.blocksPointer,
                help: String(dropletLocalized: "Lock the trackpad and mouse too")
            ) { droplet.set(!droplet.blocksPointer, for: "blocksPointer") }
        ]
        let choices: [(Double, String)] = [
            (0, String(dropletLocalized: "No timer")),
            (60, String(dropletLocalized: "1 min")),
            (120, String(dropletLocalized: "2 min")),
            (300, String(dropletLocalized: "5 min"))
        ]
        for (seconds, title) in choices {
            pills.append(
                KeyboardCleanerPill(
                    id: "auto.\(seconds)",
                    title: title,
                    systemImage: seconds == 0 ? "infinity" : "timer",
                    tint: .cleanerDone,
                    isOn: droplet.autoUnlockSeconds == seconds,
                    help: seconds == 0
                        ? String(dropletLocalized: "Stay locked until you hold a button")
                        : String(dropletLocalized: "Unlock by itself after this long")
                ) { droplet.set(seconds, for: "autoUnlockSeconds") }
            )
        }
        pills.append(
            KeyboardCleanerPill(
                id: "awake",
                title: String(dropletLocalized: "Display on"),
                systemImage: "sun.max.fill",
                tint: .cleanerSpark,
                isOn: droplet.keepsDisplayAwake,
                help: String(dropletLocalized: "Keep the display awake while locked")
            ) { droplet.set(!droplet.keepsDisplayAwake, for: "keepsDisplayAwake") }
        )
        return pills
    }

    private var lockedTitle: String {
        droplet.activeOptions.blocksPointer
            ? String(dropletLocalized: "Keyboard and trackpad locked")
            : String(dropletLocalized: "Keyboard locked")
    }

    private var locked: some View {
        VStack(alignment: .leading, spacing: DroppySpacing.xsm) {
            VStack(alignment: .leading, spacing: 2) {
                Text(lockedTitle)
                    .droppyWidgetText(.title)
                    .lineLimit(1)
                Text(holdHint)
                    .droppyWidgetText(.secondary)
                    .lineLimit(1)
                    .contentTransition(.opacity)
                    .animation(DroppyAnimation.state, value: droplet.isHolding)
            }
            HoldProgress(droplet: droplet) { progress in
                KeyboardCleanerHoldBar(progress: progress, tint: droplet.tint)
            }
            CleanerTimeline(droplet: droplet, step: 0.5) { date in
                HStack(spacing: DroppySpacing.sm) {
                    Text(keysLine)
                        .droppyWidgetText(.caption)
                        .lineLimit(1)
                        .contentTransition(.numericText())
                    Spacer(minLength: 0)
                    if let left = autoUnlockLeft(at: date) {
                        Text(String(dropletLocalized: "Unlocks in \(KeyboardCleanerFormat.clock(left))"))
                            .droppyWidgetText(.caption)
                            .monospacedDigit()
                            .lineLimit(1)
                    }
                }
            }
        }
    }

    private var holdHint: String {
        let length = KeyboardCleanerFormat.seconds(droplet.activeOptions.holdSeconds)
        return droplet.isHolding
            ? String(dropletLocalized: "Keep holding to unlock")
            : String(dropletLocalized: "Hold the mouse or trackpad button for \(length) to unlock")
    }

    private var keysLine: String {
        let keys = droplet.renderDate != nil ? droplet.lastBlockedKeys : droplet.blockedKeys
        return keys == 0
            ? String(dropletLocalized: "Wipe away")
            : String(dropletLocalized: "\(keys) key presses held back")
    }

    private func autoUnlockLeft(at date: Date) -> TimeInterval? {
        guard let after = droplet.activeOptions.autoUnlockAfter, let lockedAt = droplet.lockedAt else { return nil }
        return max(0, after - date.timeIntervalSince(lockedAt))
    }

    // MARK: Beside another widget

    @ViewBuilder private var compactPane: some View {
        switch droplet.phase {
        case .idle:
            if droplet.needsPermission {
                message(String(dropletLocalized: "Set up"), String(dropletLocalized: "Accessibility is off"))
            } else {
                let length = KeyboardCleanerFormat.seconds(droplet.holdSeconds)
                message(String(dropletLocalized: "Lock to clean"), String(dropletLocalized: "Hold \(length) to unlock"))
            }
        case .locked:
            VStack(alignment: .leading, spacing: DroppySpacing.xs) {
                message(
                    String(dropletLocalized: "Locked"),
                    droplet.isHolding ? String(dropletLocalized: "Keep holding") : String(dropletLocalized: "Hold to unlock")
                )
                HoldProgress(droplet: droplet) { progress in
                    KeyboardCleanerHoldBar(progress: progress, tint: droplet.tint)
                }
            }
        case .unlocked:
            message(String(dropletLocalized: "Unlocked"), KeyboardCleanerFormat.clock(droplet.lastDuration))
        }
    }
}

// MARK: - The icon

/// The big round mark: press it to lock. While locked an arc runs round it,
/// and a hold fills the ring until the lock lets go.
struct KeyboardCleanerHero: View {
    @ObservedObject var droplet: KeyboardCleanerDroplet
    let showsCaption: Bool

    @Environment(\.dropletWidgetLayout) private var layout
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovered = false
    @State private var bounce = 0

    var body: some View {
        Button {
            bounce += 1
            droplet.heroPressed()
        } label: {
            VStack(spacing: DroppySpacing.xs) {
                mark
                if showsCaption {
                    caption
                        .fixedSize()
                        .layoutPriority(1)
                }
            }
        }
        .buttonStyle(KeyboardCleanerHeroButtonStyle(isHovered: isHovered))
        .onHover { isHovered = $0 }
        .help(help)
        .accessibilityLabel(help)
    }

    private var tint: Color { droplet.tint }

    private var isDone: Bool { droplet.phase == .unlocked }
    private var diameter: CGFloat { layout?.metrics.ringDiameter ?? 56 }

    /// The mark rests a little inside its square and grows to fill it under
    /// the pointer. It never grows past the square: the icon sits at the
    /// shelf's edge, and anything outside would be cut off there.
    private var markScale: CGFloat {
        if droplet.phase == .locked { return 0.98 }
        return isHovered || droplet.renderHover ? 1 : 0.94
    }

    private var mark: some View {
        ZStack {
            if isDone {
                done
                    .transition(.scale(scale: 0.6).combined(with: .opacity))
            } else {
                Circle()
                    .fill(tint.opacity(isHovered ? 0.26 : 0.16))
                ring
                Image(systemName: glyph)
                    .font(.system(size: (layout?.metrics.ringGlyphSize ?? 18), weight: .semibold))
                    .foregroundStyle(tint)
                    .contentTransition(.symbolEffect(.replace))
                    .symbolEffect(.bounce, value: bounce)
                if droplet.phase == .idle {
                    // The sparkle of a clean keyboard.
                    Image(systemName: "sparkle")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(Color.cleanerSpark)
                        .symbolEffect(.bounce, value: bounce + (isHovered ? 1 : 0))
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                        .padding(DroppySpacing.sm)
                        .transition(.scale.combined(with: .opacity))
                }
            }
        }
        .scaleEffect(markScale)
        .aspectRatio(1, contentMode: .fit)
        // Full size where there is room; where the shelf gives the widget
        // less height, the mark gives way so its caption is never cut.
        .frame(minWidth: 36, idealWidth: diameter, maxWidth: diameter, minHeight: 36, idealHeight: diameter, maxHeight: diameter)
        .animation(DroppyAnimation.hover, value: isHovered)
        .animation(DroppyAnimation.state, value: droplet.phase)
        .animation(DroppyAnimation.state, value: droplet.isHolding)
    }

    /// Unlocked: a solid green disc with the tick cut out of it, and two
    /// sparkles of the same green in the corners the disc leaves free, on
    /// the shelf itself, where they read clearly.
    private var done: some View {
        ZStack {
            Circle()
                .fill(Color.cleanerDone)
                .padding(7)
            Image(systemName: "checkmark")
                .font(.system(size: (layout?.metrics.ringGlyphSize ?? 18), weight: .bold))
                .foregroundStyle(Color.cleanerOnDone)
            Image(systemName: "sparkle")
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(Color.cleanerDone)
                .symbolEffect(.bounce, value: bounce + (isHovered ? 1 : 0))
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
            Image(systemName: "sparkle")
                .font(.system(size: 7, weight: .bold))
                .foregroundStyle(Color.cleanerDone.opacity(0.75))
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                .padding(2)
        }
    }

    @ViewBuilder private var ring: some View {
        let width = layout?.metrics.ringLineWidth ?? 4
        switch droplet.phase {
        case .locked:
            HoldProgress(droplet: droplet) { progress in
                ZStack {
                    KeyboardCleanerOrbit(droplet: droplet, tint: .cleanerTeal, lineWidth: width)
                        .opacity(progress > 0.001 ? 0.25 : 1)
                    Circle()
                        .trim(from: 0, to: progress)
                        .stroke(Color.cleanerSpark, style: StrokeStyle(lineWidth: width, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                        .padding(width / 2)
                        .opacity(progress > 0.001 ? 1 : 0)
                }
            }
        case .unlocked:
            EmptyView()
        case .idle:
            if !reduceMotion {
                KeyboardCleanerPulse(tint: tint, lineWidth: width * 0.6, trigger: bounce + (isHovered ? 1 : 0))
            }
        }
    }

    private var glyph: String {
        if droplet.needsPermission, droplet.phase == .idle { return "hand.raised.fill" }
        switch droplet.phase {
        case .idle: return "keyboard.fill"
        case .locked: return droplet.isHolding ? "lock.open.fill" : "lock.fill"
        case .unlocked: return "checkmark"
        }
    }

    @ViewBuilder private var caption: some View {
        switch droplet.phase {
        case .locked:
            CleanerTimeline(droplet: droplet, step: 0.5) { date in
                Text(KeyboardCleanerFormat.clock(date.timeIntervalSince(droplet.lockedAt ?? date)))
                    .droppyWidgetText(.caption)
                    .monospacedDigit()
                    .lineLimit(1)
                    .contentTransition(.numericText())
            }
        case .idle:
            Text(droplet.needsPermission ? String(dropletLocalized: "Set up") : String(dropletLocalized: "Lock"))
                .droppyWidgetText(.caption)
                .lineLimit(1)
        case .unlocked:
            Text(String(dropletLocalized: "Clean"))
                .droppyWidgetText(.caption)
                .lineLimit(1)
        }
    }

    private var help: String {
        switch droplet.phase {
        case .idle, .unlocked:
            return droplet.needsPermission
                ? String(dropletLocalized: "Open settings")
                : String(dropletLocalized: "Lock the keyboard")
        case .locked:
            return String(dropletLocalized: "Unlock")
        }
    }
}

/// The ring while locked: an arc that runs ahead, stretches, and lets its
/// tail catch up. Each tick names where the arc is headed and a linear
/// animation carries it there, so the display draws it at its own pace.
private struct KeyboardCleanerOrbit: View {
    @ObservedObject var droplet: KeyboardCleanerDroplet
    let tint: Color
    let lineWidth: CGFloat

    private static let period = 1.8
    private static let step = 0.05

    var body: some View {
        CleanerTimeline(droplet: droplet, step: Self.step) { date in
            let time = date.timeIntervalSinceReferenceDate + Self.step
            let cycle = (time / Self.period).rounded(.down)
            let turn = time / Self.period - cycle
            let head = Self.ease(min(1, turn / 0.7))
            let tail = Self.ease(max(0, (turn - 0.3) / 0.7))
            let turns = cycle * 0.82 + time / (Self.period * 4) + (cycle + turn) * 0.18
            Circle()
                .trim(from: tail * 0.82, to: 0.06 + head * 0.82)
                .stroke(tint, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                .rotationEffect(.degrees(-90 + turns.truncatingRemainder(dividingBy: 1000) * 360))
                .padding(lineWidth / 2)
                .animation(droplet.renderDate == nil ? .linear(duration: Self.step) : nil, value: time)
        }
    }

    private static func ease(_ value: Double) -> Double {
        value * value * (3 - 2 * value)
    }
}

/// A ring that swells out and fades once each time `trigger` changes.
private struct KeyboardCleanerPulse: View {
    let tint: Color
    let lineWidth: CGFloat
    let trigger: Int

    var body: some View {
        Circle()
            .stroke(tint, lineWidth: lineWidth)
            .phaseAnimator([0, 1, 2], trigger: trigger) { ring, phase in
                ring
                    .scaleEffect(phase == 1 ? 0.92 : (phase == 2 ? 1.0 : 0.8))
                    .opacity(phase == 1 ? 0.5 : 0)
            } animation: { phase in
                phase == 1 ? .spring(response: 0.3, dampingFraction: 0.7) : .easeOut(duration: 0.5)
            }
    }
}

private struct KeyboardCleanerHeroButtonStyle: ButtonStyle {
    let isHovered: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.92 : 1)
            .contentShape(Rectangle())
            .animation(.spring(response: 0.32, dampingFraction: 0.58), value: configuration.isPressed)
            .animation(.spring(response: 0.36, dampingFraction: 0.7), value: isHovered)
    }
}

/// The short rule between the icon and the bars.
private struct KeyboardCleanerDivider: View {
    var body: some View {
        Capsule()
            .fill(AdaptiveColors.notchSurfaceCardHoverFill)
            .frame(width: 1.5)
            .padding(.vertical, DroppySpacing.md)
    }
}

/// The bar a hold fills.
private struct KeyboardCleanerHoldBar: View {
    let progress: Double
    let tint: Color

    var body: some View {
        Capsule()
            .fill(AdaptiveColors.notchSurfaceCardHoverFill)
            .frame(height: 5)
            .overlay(alignment: .leading) {
                GeometryReader { proxy in
                    Capsule()
                        .fill(tint)
                        .frame(width: max(progress > 0.001 ? 5 : 0, proxy.size.width * progress))
                }
            }
            .accessibilityLabel(String(dropletLocalized: "Hold to unlock"))
            .accessibilityValue(progress.formatted(.percent.precision(.fractionLength(0))))
    }
}

// MARK: - The bars

struct KeyboardCleanerPill: Identifiable {
    let id: String
    let title: String
    let systemImage: String
    let tint: Color
    let isOn: Bool
    let help: String
    let action: @MainActor () -> Void
}

/// One bar of pills that scrolls sideways. A pill fades and shrinks as it
/// leaves either end, and the bar itself fades on the edge that has more.
private struct KeyboardCleanerPillBar: View {
    let pills: [KeyboardCleanerPill]

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: DroppySpacing.xsm) {
                ForEach(pills) { pill in
                    Button {
                        pill.action()
                    } label: {
                        Label(pill.title, systemImage: pill.systemImage)
                    }
                    .buttonStyle(KeyboardCleanerPillButtonStyle(tint: pill.tint, isOn: pill.isOn))
                    .help(pill.help)
                    .accessibilityAddTraits(pill.isOn ? .isSelected : [])
                    .scrollTransition(.interactive, axis: .horizontal) { content, phase in
                        content
                            .opacity(phase.isIdentity ? 1 : 0.3)
                            .scaleEffect(phase.isIdentity ? 1 : 0.92)
                    }
                }
            }
        }
        .droppyScrollEdgeFade(.horizontal)
    }
}

/// A pill is the widget's content: an option's glyph and its name, lit in
/// its colour while it is the one chosen.
private struct KeyboardCleanerPillButtonStyle: ButtonStyle {
    let tint: Color
    let isOn: Bool

    func makeBody(configuration: Configuration) -> some View {
        Pill(configuration: configuration, tint: tint, isOn: isOn)
    }

    private struct Pill: View {
        let configuration: Configuration
        let tint: Color
        let isOn: Bool
        @State private var isHovered = false

        private var wash: Double {
            if configuration.isPressed { return 0.36 }
            if isOn { return isHovered ? 0.34 : 0.26 }
            return isHovered ? 0.14 : 0.07
        }

        var body: some View {
            HStack(spacing: DroppySpacing.xs) {
                configuration.label
                    .labelStyle(.iconOnly)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(isOn ? AnyShapeStyle(tint) : AnyShapeStyle(.secondary))
                    .symbolEffect(.bounce, value: isOn)
                configuration.label
                    .labelStyle(.titleOnly)
                    .droppyWidgetText(.secondary)
                    .lineLimit(1)
                    .fixedSize()
                    .opacity(isOn ? 1 : 0.7)
            }
            .padding(.horizontal, DroppySpacing.smd)
            .padding(.vertical, DroppySpacing.xsm)
            .background((isOn ? tint : Color.primary).opacity(wash), in: Capsule())
            .scaleEffect(configuration.isPressed ? 0.93 : (isHovered ? 1.03 : 1))
            .contentShape(Capsule())
            .onHover { isHovered = $0 }
            .animation(.spring(response: 0.3, dampingFraction: 0.68), value: isHovered)
            .animation(.spring(response: 0.3, dampingFraction: 0.7), value: isOn)
            .animation(.spring(response: 0.26, dampingFraction: 0.55), value: configuration.isPressed)
        }
    }
}

// MARK: - Notch row

/// The running icon: the keyboard's lock inside an arc that keeps turning,
/// and fills while a button is held.
struct KeyboardCleanerCompactLeading: View {
    @ObservedObject var droplet: KeyboardCleanerDroplet

    var body: some View {
        ZStack {
            if droplet.phase == .locked {
                HoldProgress(droplet: droplet) { progress in
                    ZStack {
                        CleanerCompactClock(droplet: droplet, step: 0.1) { date in
                            let turns = (date.timeIntervalSinceReferenceDate + 0.1).truncatingRemainder(dividingBy: 9000) / 1.1
                            Circle()
                                .trim(from: 0, to: 0.62)
                                .stroke(Color.cleanerTeal, style: StrokeStyle(lineWidth: 1.8, lineCap: .round))
                                .rotationEffect(.degrees(turns * 360))
                                .animation(droplet.renderDate == nil ? .linear(duration: 0.1) : nil, value: turns)
                        }
                        .opacity(progress > 0.001 ? 0.25 : 1)
                        Circle()
                            .trim(from: 0, to: progress)
                            .stroke(Color.cleanerSpark, style: StrokeStyle(lineWidth: 1.8, lineCap: .round))
                            .rotationEffect(.degrees(-90))
                            .opacity(progress > 0.001 ? 1 : 0)
                    }
                }
            }
            Image(systemName: glyph)
                .font(.system(size: droplet.phase == .locked ? 8.5 : DroppyLiveActivityMetrics.iconSize, weight: .bold))
                .foregroundStyle(droplet.tint)
                .contentTransition(.symbolEffect(.replace))
        }
        .aspectRatio(1, contentMode: .fit)
        .padding(.vertical, DroppySpacing.xs)
        .accessibilityLabel(String(dropletLocalized: "Keyboard locked"))
    }

    private var glyph: String {
        switch droplet.phase {
        case .locked: return droplet.isHolding ? "lock.open.fill" : "lock.fill"
        case .unlocked: return "checkmark.circle.fill"
        case .idle: return "keyboard.fill"
        }
    }
}

struct KeyboardCleanerCompactTrailing: View {
    @ObservedObject var droplet: KeyboardCleanerDroplet

    var body: some View {
        CleanerCompactClock(droplet: droplet, step: 0.25) { date in
            let label = label(at: date)
            Text(label)
                .font(.system(size: DroppyLiveActivityMetrics.labelFontSize, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(droplet.isHolding ? AnyShapeStyle(Color.cleanerSpark) : AnyShapeStyle(AdaptiveColors.notchSurfacePrimaryText))
                .lineLimit(1)
                .contentTransition(.numericText())
                .animation(DroppyAnimation.state, value: label)
        }
    }

    private func label(at date: Date) -> String {
        switch droplet.phase {
        case .locked:
            if let start = droplet.holdStartedAt {
                let length = droplet.activeOptions.holdSeconds
                let done = droplet.renderHold.map { $0 * length } ?? date.timeIntervalSince(start)
                let left = max(0, length - done)
                return KeyboardCleanerFormat.seconds(left.rounded(.up))
            }
            return KeyboardCleanerFormat.clock(date.timeIntervalSince(droplet.lockedAt ?? date))
        case .unlocked:
            return String(dropletLocalized: "Unlocked")
        case .idle:
            return ""
        }
    }
}

// MARK: - Settings pane

struct KeyboardCleanerSettings: View {
    @ObservedObject var droplet: KeyboardCleanerDroplet
    @State private var accessibility: DropletPermissionStatus = .notDetermined

    var body: some View {
        DropletSettingsPane {
            DropletSettingsSection {
                settingsSectionHeader("Permission")
            } content: {
                DropletSettingsCard {
                    DropletControlRow(
                        title: "Accessibility",
                        infoTip: "Droppy holds back key presses and clicks through Accessibility while the lock is on. Nothing is recorded."
                    ) {
                        HStack(spacing: DroppySpacing.sm) {
                            Text(accessibility == .granted
                                 ? String(dropletLocalized: "Granted")
                                 : String(dropletLocalized: "Not granted"))
                                .font(.subheadline)
                                .foregroundStyle(accessibility == .granted ? .green : .secondary)
                            if accessibility != .granted {
                                Button(accessibility == .denied
                                       ? String(dropletLocalized: "Open Settings")
                                       : String(dropletLocalized: "Grant")) {
                                    grant()
                                }
                                .controlSize(.small)
                            }
                        }
                    }
                }
            }

            DropletSettingsSection {
                settingsSectionHeader("Lock")
            } content: {
                DropletSettingsCard {
                    DropletToggleRow(
                        title: "Lock the trackpad and mouse",
                        subtitle: "Clicks, scrolling and gestures are held back with the keyboard.",
                        isOn: droplet.binding("blocksPointer", default: true)
                    )
                    DropletSliderRow(
                        title: "Hold to unlock",
                        value: KeyboardCleanerFormat.seconds(droplet.holdSeconds),
                        binding: Binding(
                            get: { droplet.holdSeconds },
                            set: { droplet.set($0, for: "holdSeconds") }
                        ),
                        range: 1...10,
                        step: 0.5
                    )
                    DropletSliderRow(
                        title: "Unlock by itself",
                        value: droplet.autoUnlockSeconds == 0
                            ? String(dropletLocalized: "Never")
                            : KeyboardCleanerFormat.clock(droplet.autoUnlockSeconds),
                        binding: Binding(
                            get: { droplet.autoUnlockSeconds },
                            set: { droplet.set($0, for: "autoUnlockSeconds") }
                        ),
                        range: 0...600,
                        step: 30
                    )
                }
            }

            DropletSettingsSection {
                settingsSectionHeader("While locked")
            } content: {
                DropletSettingsCard {
                    DropletToggleRow(
                        title: "Keep the display awake",
                        subtitle: "So you can see the smudges you are wiping.",
                        isOn: droplet.binding("keepsDisplayAwake", default: true)
                    )
                    DropletToggleRow(
                        title: "Keep the shelf open",
                        subtitle: "The hold to unlock stays in view.",
                        isOn: droplet.binding("holdsShelfOpen", default: true)
                    )
                    DropletToggleRow(
                        title: "Show the lock in the notch",
                        subtitle: "A running icon and the time locked, while the shelf is closed.",
                        isOn: droplet.binding("showsLiveActivity", default: true)
                    )
                    DropletToggleRow(
                        title: "Feedback",
                        subtitle: "Droppy's tick when the lock goes on and its cue when it lets go.",
                        isOn: droplet.binding("playsFeedback", default: true)
                    )
                }
            }
        }
        .onAppear { refresh() }
    }

    private func refresh() {
        accessibility = droplet.host?.permissions.status(for: .accessibility) ?? .notDetermined
    }

    private func grant() {
        guard let permissions = droplet.host?.permissions else { return }
        if accessibility == .denied {
            permissions.openSystemSettings(for: .accessibility)
        } else {
            Task { @MainActor in
                accessibility = await permissions.request(.accessibility)
            }
        }
    }
}

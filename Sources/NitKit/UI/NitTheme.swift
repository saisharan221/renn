import AppKit
import SwiftUI

/// Renn's visual tokens.
///
/// Capture chrome (HUD, overlay) is always dark glass, because it floats over arbitrary screens. Windows and
/// the menubar use soft neutrals at three heights: wells pressed into a canvas, and cards lifted off it, all lit from
/// above. The one warm accent marks what is live, focused or highlighted, and red appears only on buttons that delete.
enum NitTheme {
    // MARK: - Accent (restrained warm ember — never chunky saturated buttons)

    /// Restrained warm vermilion/ember for tiny live dots, active mic waveforms, and crisp highlight frames.
    static let ember = Color(red: 0.96, green: 0.34, blue: 0.26)
    /// Freehand strokes and arrows, here and in the exported screenshot.
    static let pen = Color(nsColor: hex(0xFF5A47))
    static let emberWash = ember.opacity(0.14)
    static let emberBorder = ember.opacity(0.42)

    // MARK: - Peripheral Dark Glass (HUD, Overlay Chrome)

    /// Deep warm-graphite obsidian glass tint layered over `.hudWindow` / `.ultraThickMaterial`.
    static let obsidian = Color(red: 0.082, green: 0.082, blue: 0.090)
    static let darkHairline = Color.white.opacity(0.09)
    static let darkHairlineFocused = Color.white.opacity(0.24)
    static let darkDivider = Color.white.opacity(0.08)
    static let darkShadow = Color.black.opacity(0.34)
    static let darkSheen = LinearGradient(
        colors: [.white.opacity(0.07), .clear],
        startPoint: .top,
        endPoint: .bottom
    )

    // MARK: - Windows & menubar

    static let canvas = adaptive(light: hex(0xF4F5F7), dark: hex(0x141518))
    static let card = adaptive(light: hex(0xFFFFFF), dark: hex(0x1D1F24))
    /// Buttons and selected rows, a step above a card.
    static let raised = adaptive(light: hex(0xFFFFFF), dark: hex(0x2E3037))
    static let raisedHover = adaptive(light: hex(0xF4F5F7), dark: hex(0x373A42))
    /// The edge of a raised surface: catching the light on top, in its own shade below.
    static let raisedEdge = fromAbove(
        adaptive(light: hex(0xE1E2E7), dark: .white.withAlphaComponent(0.17)),
        adaptive(light: hex(0xCDCFD6), dark: .white.withAlphaComponent(0.05))
    )
    /// The same for a surface pressed in, where the top edge is the shaded one.
    static let wellEdge = fromAbove(
        adaptive(light: hex(0xCFD1D8), dark: .black.withAlphaComponent(0.55)),
        adaptive(light: hex(0xE4E5EA), dark: .white.withAlphaComponent(0.13))
    )
    /// The strong button's, whose fill is ink.
    static let strongEdge = fromAbove(
        adaptive(light: .white.withAlphaComponent(0.30), dark: .white),
        adaptive(light: .white.withAlphaComponent(0.05), dark: .black.withAlphaComponent(0.30))
    )
    /// Over a button's fill, to round it.
    static let bevel = fromAbove(
        adaptive(light: .white.withAlphaComponent(0.15), dark: .white.withAlphaComponent(0.05)),
        .clear,
        adaptive(light: .black.withAlphaComponent(0.045), dark: .black.withAlphaComponent(0.11))
    )
    /// Over the sidebar's glass, so its small print stays readable whatever the desktop looks like.
    static let sidebarTint = adaptive(light: hex(0xEDEEF2).withAlphaComponent(0.72), dark: hex(0x1B1C21).withAlphaComponent(0.55))
    static let liftShade = adaptive(light: hex(0x1B1F2A).withAlphaComponent(0.10), dark: .black.withAlphaComponent(0.36))
    static let wellShade = adaptive(light: hex(0x1B1F2A).withAlphaComponent(0.13), dark: .black.withAlphaComponent(0.55))
    static let markInk = adaptive(light: hex(0x121214), dark: hex(0xFFFFFF))
    static let guardsRed = adaptive(light: hex(0xD52B1E), dark: hex(0xEF4435))
    static let ink = adaptive(light: hex(0x171717), dark: hex(0xF4F4F5))
    static let inkSecondary = adaptive(light: hex(0x62626B), dark: hex(0xA1A1AA))
    static let divider = adaptive(light: .black.withAlphaComponent(0.09), dark: .white.withAlphaComponent(0.08))
    /// Behind screenshots.
    static let mat = adaptive(light: hex(0xE7E9ED), dark: hex(0x0D0E10))
    /// Around a screenshot, whatever its colors are.
    static let pictureEdge = adaptive(light: .black.withAlphaComponent(0.13), dark: .white.withAlphaComponent(0.15))
    static let hover = ink.opacity(0.045)
    static let selection = ink.opacity(0.075)
    /// Switches and checkboxes: dark enough that their white knob or check shows in both appearances.
    static let control = adaptive(light: hex(0x3F3F46), dark: hex(0x7C7C86))
    static let danger = adaptive(light: hex(0xB4413C), dark: hex(0xE58A84))

    static let cardRadius: CGFloat = 10
    static let controlRadius: CGFloat = 8

    // MARK: - Semantic Status (high contrast in both light and dark appearances)

    static let success = adaptive(
        light: NSColor(srgbRed: 0.10, green: 0.48, blue: 0.26, alpha: 1),
        dark: NSColor(srgbRed: 0.36, green: 0.80, blue: 0.54, alpha: 1)
    )
    static let warning = adaptive(
        light: NSColor(srgbRed: 0.64, green: 0.37, blue: 0.05, alpha: 1),
        dark: NSColor(srgbRed: 0.95, green: 0.68, blue: 0.30, alpha: 1)
    )

    private static func adaptive(light: NSColor, dark: NSColor) -> Color {
        Color(nsColor: NSColor(name: nil) { $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light })
    }

    private static func fromAbove(_ colors: Color...) -> LinearGradient {
        LinearGradient(colors: colors, startPoint: .top, endPoint: .bottom)
    }

    static func hex(_ value: Int) -> NSColor {
        NSColor(
            srgbRed: CGFloat(value >> 16 & 0xFF) / 255,
            green: CGFloat(value >> 8 & 0xFF) / 255,
            blue: CGFloat(value & 0xFF) / 255,
            alpha: 1
        )
    }

    // MARK: - Formatters

    @MainActor
    private static let relativeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        formatter.doesRelativeDateFormatting = true
        return formatter
    }()

    @MainActor
    static func relativeDate(_ date: Date) -> String { relativeFormatter.string(from: date) }

    /// "Today, 12:48" or "Dec 24, 22:20", for narrow rows.
    @MainActor
    static func compactDate(_ date: Date) -> String {
        let calendar = Calendar.current
        let day = calendar.isDateInToday(date) || calendar.isDateInYesterday(date)
            ? relativeDayFormatter.string(from: date)
            : date.formatted(.dateTime.month(.abbreviated).day())
        return "\(day), \(date.formatted(date: .omitted, time: .shortened))"
    }

    @MainActor
    private static let relativeDayFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .none
        formatter.doesRelativeDateFormatting = true
        return formatter
    }()

    static func pinCount(_ count: Int) -> String { count == 1 ? "1 pin" : "\(count) pins" }

    static func byteCount(_ bytes: Int) -> String { Int64(bytes).formatted(.byteCount(style: .file)) }

    /// `MM:SS`, or `H:MM:SS` from one hour.
    static func clock(_ interval: TimeInterval) -> String {
        let total = max(0, Int(interval))
        let (hours, minutes, seconds) = (total / 3600, total / 60 % 60, total % 60)
        return hours > 0
            ? String(format: "%d:%02d:%02d", hours, minutes, seconds)
            : String(format: "%02d:%02d", minutes, seconds)
    }
}

extension PinType {
    /// Where the full label is too long.
    var shortLabel: String {
        switch self {
        case .bug: "Bug"
        case .uxPolish: "Polish"
        case .idea: "Idea"
        }
    }
}

// MARK: - Shared Indicators & Micro-Visuals

struct ShortcutBadge: View {
    let keys: String
    var fontSize: CGFloat = 10.5
    var opacity: Double = 0.62

    init(_ keys: String, fontSize: CGFloat = 10.5, opacity: Double = 0.62) {
        self.keys = keys
        self.fontSize = fontSize
        self.opacity = opacity
    }

    var body: some View {
        HStack(spacing: 0) {
            // SF Mono draws ⌘ and ⇧ wider than its own cell, so they overlap unless each symbol gets a slot.
            let symbols = keys.prefix { !$0.isLetter && !$0.isNumber }
            ForEach(Array(symbols.enumerated()), id: \.offset) { _, key in
                Text(String(key)).frame(width: fontSize)
            }
            Text(keys.dropFirst(symbols.count)).padding(.leading, symbols.isEmpty ? 0 : fontSize * 0.2)
        }
        .font(.system(size: fontSize, weight: .medium, design: .monospaced))
        .opacity(opacity)
        .accessibilityHidden(true)
    }
}

struct KeycapPill: View {
    let keys: String

    init(_ keys: String) { self.keys = keys }

    var body: some View {
        ShortcutBadge(keys, fontSize: 11, opacity: 0.8)
            .padding(.horizontal, 7)
            .frame(height: 22)
            .background { Lifted(fill: NitTheme.raised, cornerRadius: 6, height: 1.5) }
            .accessibilityHidden(false)
            .accessibilityLabel(keys)
    }
}

/// A word next to a name, such as "Recommended".
struct QuietBadge: View {
    let text: String

    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text)
            .font(.system(size: 10.5, weight: .medium))
            .foregroundStyle(NitTheme.inkSecondary)
            .padding(.horizontal, 6)
            .frame(height: 18)
            .background(NitTheme.selection, in: .rect(cornerRadius: 5, style: .continuous))
            .fixedSize()
    }
}

/// As wide as it is given.
struct DownloadTrack: View {
    let fraction: Double

    var body: some View {
        GeometryReader { track in
            Capsule().fill(NitTheme.ink.opacity(0.11))
            Capsule().fill(NitTheme.ink.opacity(0.62)).frame(width: max(4, track.size.width * fraction))
        }
        .frame(height: 4)
        .accessibilityElement()
        .accessibilityLabel("\(Int(fraction * 100)) percent")
    }
}

struct ElapsedTime: View {
    let startedAt: Date

    init(since startedAt: Date) { self.startedAt = startedAt }

    var body: some View {
        TimelineView(.periodic(from: startedAt, by: 1)) { context in
            Text(NitTheme.clock(context.date.timeIntervalSince(startedAt) + 0.05))
                .monospacedDigit()
        }
    }
}

/// Pulses in the render server through Core Animation. A repeating SwiftUI animation would redraw on the
/// main thread for the whole session.
struct RecordingIndicator: View {
    var diameter: CGFloat = 6.5

    var body: some View {
        PulsingDisc(diameter: diameter)
            .accessibilityElement()
            .accessibilityLabel("Recording")
    }
}

struct PulsingDisc: View {
    let diameter: CGFloat
    var opacity: Float = 1

    var body: some View {
        PulsingLayer(diameter: diameter, opacity: opacity).frame(width: diameter, height: diameter)
    }

    private struct PulsingLayer: NSViewRepresentable {
        let diameter: CGFloat
        let opacity: Float
        func makeNSView(context: Context) -> PulsingView { PulsingView(diameter: diameter, opacity: opacity) }
        func updateNSView(_ view: PulsingView, context: Context) {}
    }

    private final class PulsingView: NSView {
        /// A sublayer, because SwiftUI resets the corner radius of the backing layer.
        private let disc = CALayer()
        private let diameter: CGFloat

        init(diameter: CGFloat, opacity: Float) {
            self.diameter = diameter
            super.init(frame: .zero)
            disc.opacity = opacity
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            wantsLayer = true
            disc.frame = CGRect(x: 0, y: 0, width: diameter, height: diameter)
            disc.cornerRadius = diameter / 2
            disc.backgroundColor = NSColor(NitTheme.ember).cgColor
            if disc.superlayer == nil { layer?.addSublayer(disc) }
            disc.removeAllAnimations()
            guard window != nil, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
            let pulse = CABasicAnimation(keyPath: "opacity")
            pulse.fromValue = disc.opacity
            pulse.toValue = disc.opacity * 0.28
            pulse.duration = 1.05
            pulse.autoreverses = true
            pulse.repeatCount = .infinity
            pulse.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            pulse.isRemovedOnCompletion = false
            disc.add(pulse, forKey: "pulse")
        }
    }
}

/// Wispr Flow-inspired 5-bar audio waveform. Given a `level`, the bars follow the microphone: dots in silence, crisp
/// bars while speaking. Without one, they breathe on their own, driven by Core Animation in the render server.
/// Pauses cleanly whenever `isActive` is false or the hosting window closes, keeping main-thread CPU near 0%.
struct AudioWaveform: View {
    let isActive: Bool
    /// 0…1 microphone level; nil breathes instead.
    var level: Float?
    var color: Color = NitTheme.ember
    var width: CGFloat = 17
    var height: CGFloat = 12

    var body: some View {
        WaveformLayer(isActive: isActive, level: level, color: color, size: CGSize(width: width, height: height))
            .frame(width: width, height: height)
            .accessibilityHidden(true)
    }

    private struct WaveformLayer: NSViewRepresentable {
        let isActive: Bool
        let level: Float?
        let color: Color
        let size: CGSize

        func makeNSView(context: Context) -> WaveformView {
            WaveformView(isActive: isActive, level: level, color: NSColor(color), size: size)
        }

        func updateNSView(_ view: WaveformView, context: Context) {
            view.update(isActive: isActive, level: level, color: NSColor(color))
        }
    }

    private final class WaveformView: NSView {
        private static let barCount = 5
        private static let barWidth: CGFloat = 1.8
        /// Organic resting heights (outer bars shortest, center bar tallest).
        private static let restFractions: [CGFloat] = [0.30, 0.55, 0.80, 0.50, 0.30]
        /// Staggered breathing curves per bar for natural peripheral motion.
        private static let keyframeSets: [[CGFloat]] = [
            [0.26, 0.72, 0.34, 0.58, 0.26],
            [0.42, 0.94, 0.38, 0.78, 0.42],
            [0.34, 0.86, 1.00, 0.44, 0.34],
            [0.52, 0.34, 0.92, 0.48, 0.52],
            [0.28, 0.66, 0.30, 0.74, 0.28],
        ]
        private static let durations: [CFTimeInterval] = [0.82, 0.66, 0.92, 0.72, 0.86]
        /// How much of the level each bar shows, so a voice peaks in the middle.
        private static let levelWeights: [CGFloat] = [0.55, 0.85, 1.0, 0.8, 0.6]

        private var bars: [CALayer] = []
        private var isActive: Bool
        private var level: Float?
        private var barColor: NSColor
        private let viewSize: CGSize
        /// Advances with every level, so neighboring bars never move in lockstep.
        private var phase: CGFloat = 0

        init(isActive: Bool, level: Float?, color: NSColor, size: CGSize) {
            self.isActive = isActive
            self.level = level
            self.barColor = color
            self.viewSize = size
            super.init(frame: CGRect(origin: .zero, size: size))
            wantsLayer = true
            buildBars()
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

        private func buildBars() {
            let spacing = (viewSize.width - CGFloat(Self.barCount) * Self.barWidth) / CGFloat(Self.barCount - 1)
            for index in 0..<Self.barCount {
                let bar = CALayer()
                let x = CGFloat(index) * (Self.barWidth + spacing) + Self.barWidth / 2
                let restHeight = max(2, viewSize.height * Self.restFractions[index])
                bar.bounds = CGRect(x: 0, y: 0, width: Self.barWidth, height: restHeight)
                bar.position = CGPoint(x: x, y: viewSize.height / 2)
                bar.cornerRadius = Self.barWidth / 2
                bars.append(bar)
            }
        }

        func update(isActive: Bool, level: Float?, color: NSColor) {
            barColor = color
            applyBarColor()
            let modeChanged = self.isActive != isActive || (self.level == nil) != (level == nil)
            self.isActive = isActive
            self.level = level
            if modeChanged { syncAnimations() } else if level != nil { applyLevel() }
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            wantsLayer = true
            for bar in bars where bar.superlayer == nil {
                layer?.addSublayer(bar)
            }
            applyBarColor()
            syncAnimations()
        }

        private func applyBarColor() {
            effectiveAppearance.performAsCurrentDrawingAppearance {
                let cgColor = barColor.cgColor
                for bar in bars { bar.backgroundColor = cgColor }
            }
        }

        private func syncAnimations() {
            for bar in bars { bar.removeAllAnimations() }
            if level != nil { return applyLevel() }
            guard isActive,
                  window != nil,
                  !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            else { return }

            for (index, bar) in bars.enumerated() {
                let anim = CAKeyframeAnimation(keyPath: "bounds.size.height")
                anim.values = Self.keyframeSets[index].map { max(2, viewSize.height * $0) }
                anim.duration = Self.durations[index]
                anim.repeatCount = .infinity
                anim.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                anim.isRemovedOnCompletion = false
                bar.add(anim, forKey: "wave")
            }
        }

        private func applyLevel() {
            let level = isActive ? CGFloat(level ?? 0) : 0
            let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            phase += 0.9
            CATransaction.begin()
            CATransaction.setAnimationDuration(reduceMotion ? 0 : 0.09)
            CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .easeOut))
            for (index, bar) in bars.enumerated() {
                let jitter = reduceMotion ? 1 : 0.78 + 0.22 * sin(phase + CGFloat(index) * 1.7)
                let height = viewSize.height * level * Self.levelWeights[index] * jitter
                bar.bounds.size.height = max(Self.barWidth, height)
            }
            CATransaction.commit()
        }
    }
}

/// A waveform that follows the microphone. Observes only the meter, so its 30 updates a second redraw nothing else.
struct LiveAudioWaveform: View {
    @ObservedObject var meter: AudioLevelMeter
    var color: Color = NitTheme.ember
    var width: CGFloat = 17
    var height: CGFloat = 12

    var body: some View {
        AudioWaveform(isActive: true, level: meter.level, color: color, width: width, height: height)
    }
}

// MARK: - Surfaces

/// Lies on the surface behind it: cards, selected rows, and screenshots on their stage.
struct Lifted: View {
    let fill: Color
    let cornerRadius: CGFloat
    var height: CGFloat = 3

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        Stretched(look: [fill, cornerRadius, height], cornerRadius: cornerRadius, bleed: height * 2) {
            shape
                .fill(fill.shadow(.drop(color: NitTheme.liftShade, radius: height, y: height / 3)))
                .overlay { shape.strokeBorder(NitTheme.raisedEdge, lineWidth: 1) }
        }
    }
}

/// Pressed into the surface around it: text fields, and the stage itself.
struct Well: View {
    let fill: Color
    var cornerRadius = NitTheme.controlRadius
    var depth: CGFloat = 1.5
    var isFocused = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        Stretched(look: [fill, cornerRadius, depth, isFocused], cornerRadius: cornerRadius) {
            shape
                .fill(fill.shadow(.inner(color: NitTheme.wellShade, radius: depth, y: 1)))
                .overlay { shape.strokeBorder(isFocused ? AnyShapeStyle(NitTheme.emberBorder) : AnyShapeStyle(NitTheme.wellEdge), lineWidth: 1) }
        }
    }
}

/// Draws a surface once, then only stretches its middle. A pin has seven, and blurring every one of them again made
/// switching pins 50% slower.
private struct Stretched<Surface: View>: View {
    /// Everything `surface` depends on, besides the appearance.
    let look: [AnyHashable]
    let cornerRadius: CGFloat
    /// How far its shadow reaches past its edge.
    var bleed: CGFloat = 0
    @ViewBuilder let surface: Surface
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        // A continuous corner starts curving well before its radius.
        let corner = (cornerRadius * 1.6).rounded(.up)
        if let image = image(side: corner * 2 + 1) {
            let cap = bleed + corner
            Image(decorative: image, scale: displayScale)
                .resizable(capInsets: EdgeInsets(top: cap, leading: cap, bottom: cap, trailing: cap))
                .padding(-bleed)
        }
    }

    private func image(side: CGFloat) -> CGImage? {
        let key = look + [AnyHashable(colorScheme), AnyHashable(displayScale)]
        if let image = SurfaceImages.drawn[key] { return image }
        let renderer = ImageRenderer(
            content: surface.frame(width: side, height: side).padding(bleed).environment(\.colorScheme, colorScheme)
        )
        renderer.scale = displayScale
        let image = renderer.cgImage
        SurfaceImages.drawn[key] = image
        return image
    }
}

@MainActor
private enum SurfaceImages {
    /// A few dozen at most, each about the size of an icon.
    static var drawn: [[AnyHashable]: CGImage] = [:]
}

/// The system's own sidebar glass, in Renn's neutrals.
struct SidebarBackground: View {
    var body: some View {
        GlassBackground(material: .sidebar)
            .overlay(NitTheme.sidebarTint)
            .ignoresSafeArea()
    }
}

/// Behind a row in a sidebar: lifted when it is the current one.
struct SidebarRowBackground: View {
    let isSelected: Bool
    let isHovered: Bool

    var body: some View {
        if isSelected {
            Lifted(fill: NitTheme.raised, cornerRadius: NitTheme.controlRadius, height: 2)
        } else if isHovered {
            RoundedRectangle(cornerRadius: NitTheme.controlRadius, style: .continuous).fill(NitTheme.hover)
        }
    }
}

// MARK: - Buttons

/// Instant pressed feedback and no dimming when the window isn't key (the floating HUD never is).
struct TactileButtonStyle: ButtonStyle {
    enum Prominence {
        /// The one main action: canvas on ink.
        case strong
        case quiet
        /// Transparent until hovered.
        case ghost
        /// A ghost that deletes.
        case destructive
    }

    let prominence: Prominence
    let cornerRadius: CGFloat
    var fontSize: CGFloat = 12.5
    var onDarkSurface: Bool = false
    @Environment(\.isEnabled) private var isEnabled

    init(
        _ prominence: Prominence,
        cornerRadius: CGFloat = 8,
        fontSize: CGFloat = 12.5,
        onDarkSurface: Bool = false
    ) {
        self.prominence = prominence
        self.cornerRadius = cornerRadius
        self.fontSize = fontSize
        self.onDarkSurface = onDarkSurface
    }

    func makeBody(configuration: Configuration) -> some View {
        HoverReader { isHovered in
            configuration.label
                .font(.system(size: fontSize, weight: prominence == .strong ? .semibold : .medium))
                .foregroundStyle(foreground(isHovered: isHovered))
                .background {
                    let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    shape.fill(fill(isHovered: isHovered, isPressed: configuration.isPressed))
                    // Gradients, not a shadow: the button shrinks when pressed, and a blur would be drawn for each frame.
                    if let edge = edge(isHovered: isHovered) {
                        if !onDarkSurface { shape.fill(NitTheme.bevel) }
                        shape.strokeBorder(edge, lineWidth: 1)
                    }
                }
                .contentShape(.rect(cornerRadius: cornerRadius))
                .scaleEffect(configuration.isPressed ? 0.98 : 1)
                .opacity(isEnabled ? (configuration.isPressed ? 0.86 : 1) : 0.42)
                .animation(.easeOut(duration: 0.09), value: configuration.isPressed)
        }
    }

    private func foreground(isHovered: Bool) -> Color {
        switch prominence {
        case .strong:
            onDarkSurface ? Color(white: 0.08) : NitTheme.canvas
        case .quiet:
            onDarkSurface ? .white.opacity(isHovered ? 0.96 : 0.80) : NitTheme.ink
        case .ghost:
            onDarkSurface
                ? .white.opacity(isHovered ? 0.94 : 0.64)
                : (isHovered ? NitTheme.ink : NitTheme.inkSecondary)
        case .destructive:
            NitTheme.danger
        }
    }

    private func fill(isHovered: Bool, isPressed: Bool) -> Color {
        switch prominence {
        case .strong:
            if onDarkSurface {
                return .white.opacity(isPressed ? 0.84 : isHovered ? 0.98 : 0.92)
            }
            return NitTheme.ink.opacity(isPressed ? 0.80 : isHovered ? 0.88 : 1)
        case .quiet:
            if onDarkSurface {
                return .white.opacity(isPressed ? 0.14 : isHovered ? 0.11 : 0.065)
            }
            return isPressed || isHovered ? NitTheme.raisedHover : NitTheme.raised
        case .ghost:
            if onDarkSurface {
                return .white.opacity(isPressed ? 0.12 : isHovered ? 0.085 : 0)
            }
            return isPressed ? NitTheme.selection : isHovered ? NitTheme.hover : .clear
        case .destructive:
            return NitTheme.danger.opacity(isPressed ? 0.16 : isHovered ? 0.10 : 0)
        }
    }

    private func edge(isHovered: Bool) -> AnyShapeStyle? {
        switch prominence {
        case .ghost, .destructive:
            nil
        case .strong:
            onDarkSurface || !isEnabled ? nil : AnyShapeStyle(NitTheme.strongEdge)
        case .quiet:
            onDarkSurface ? AnyShapeStyle(.white.opacity(isHovered ? 0.14 : 0.08)) : AnyShapeStyle(NitTheme.raisedEdge)
        }
    }
}

struct IconButtonStyle: ButtonStyle {
    var size: CGFloat = 24

    func makeBody(configuration: Configuration) -> some View {
        HoverReader { isHovered in
            configuration.label
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(isHovered ? NitTheme.ink : NitTheme.inkSecondary)
                .frame(width: size, height: size)
                .background(
                    configuration.isPressed ? NitTheme.selection : isHovered ? NitTheme.hover : .clear,
                    in: .rect(cornerRadius: 6, style: .continuous)
                )
                .contentShape(.rect)
        }
    }
}

struct HoverReader<Content: View>: View {
    @ViewBuilder let content: (Bool) -> Content
    @State private var isHovered = false

    var body: some View {
        content(isHovered).onHover { isHovered = $0 }
    }
}

// MARK: - Windows

/// A one point line between rows and regions.
struct RowDivider: View {
    var isVertical = false

    var body: some View {
        Rectangle()
            .fill(NitTheme.divider)
            .frame(width: isVertical ? 1 : nil, height: isVertical ? nil : 1)
    }
}

struct InlineError: View {
    let message: String

    var body: some View {
        Label(message, systemImage: "exclamationmark.triangle.fill")
            .font(.system(size: 12))
            .foregroundStyle(NitTheme.warning)
            .fixedSize(horizontal: false, vertical: true)
            .textSelection(.enabled)
    }
}

/// Behind-window glass that stays vibrant in windows that never become active.
struct GlassBackground: NSViewRepresentable {
    var material: NSVisualEffectView.Material = .hudWindow
    /// Clips through `maskImage`, which the window shadow follows; a layer corner radius would leave square shadows.
    var cornerRadius: CGFloat = 0

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = material
        view.blendingMode = .behindWindow
        view.state = cornerRadius > 0 ? .active : .followsWindowActiveState
        if cornerRadius > 0 {
            let radius = cornerRadius
            let side = radius * 2 + 1
            let mask = NSImage(size: NSSize(width: side, height: side), flipped: false) { rect in
                NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
                return true
            }
            mask.capInsets = NSEdgeInsets(top: radius, left: radius, bottom: radius, right: radius)
            mask.resizingMode = .stretch
            view.maskImage = mask
        }
        return view
    }

    func updateNSView(_ view: NSVisualEffectView, context: Context) {}
}

/// Edit shortcuts for windows shown while no Edit menu is active, as in a menubar-only app. Without them ⌘V does
/// nothing in the API key field.
@MainActor
enum EditingShortcuts {
    static func perform(_ event: NSEvent, in window: NSWindow) -> Bool {
        guard let action = action(for: event, in: window) else { return false }
        return NSApp.sendAction(action, to: nil, from: window)
    }

    static func action(for event: NSEvent, in window: NSWindow) -> Selector? {
        let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])
        return switch (flags, event.charactersIgnoringModifiers?.lowercased()) {
        case (.command, "x"): #selector(NSText.cut(_:))
        case (.command, "c"): #selector(NSText.copy(_:))
        case (.command, "v"): #selector(NSText.paste(_:))
        case (.command, "a"): #selector(NSText.selectAll(_:))
        case (.command, "z"): Selector(("undo:"))
        case ([.command, .shift], "z"): Selector(("redo:"))
        case (.command, "w"): window.styleMask.contains(.closable) ? #selector(NSWindow.performClose(_:)) : nil
        default: nil
        }
    }
}

extension NSWindow {
    /// In front of every other app, even when macOS doesn't let Renn become active: a menubar-only app opening a
    /// window from a hotkey or the pill is often refused, which left the window behind the browser.
    func bringToFront() {
        if isMiniaturized { deminiaturize(nil) }
        NSRunningApplication.current.activate(options: [.activateAllWindows, .activateIgnoringOtherApps])
        orderFrontRegardless()
        makeKeyAndOrderFront(nil)
    }
}

final class EditableWindow: NSWindow {
    /// A window whose canvas runs up behind the traffic lights.
    static func onCanvas(
        title: String,
        size: NSSize,
        minSize: NSSize,
        styleMask: NSWindow.StyleMask = [.resizable]
    ) -> EditableWindow {
        let window = EditableWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: styleMask.union([.titled, .closable, .fullSizeContentView]),
            backing: .buffered,
            defer: false
        )
        window.title = title
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.backgroundColor = NSColor(NitTheme.canvas)
        window.contentMinSize = minSize
        window.isReleasedWhenClosed = false
        return window
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        super.performKeyEquivalent(with: event) || EditingShortcuts.perform(event, in: self)
    }
}

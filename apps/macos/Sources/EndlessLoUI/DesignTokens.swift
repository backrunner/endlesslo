import AppKit
import SwiftUI

// MARK: - Tone

/// The interface is monochrome: white at five strengths. All colour belongs to the fluid field
/// underneath, so the components never compete with it.
enum Ink {
    /// Headlines, the active item, filled controls.
    static let strong = Color.white.opacity(0.94)
    /// Running text.
    static let body = Color.white.opacity(0.78)
    /// Secondary text and resting glyphs.
    static let muted = Color.white.opacity(0.58)
    /// Captions and inactive entries.
    static let faint = Color.white.opacity(0.44)
    /// Untuned station marks, and the allowed part of the storage line.
    static let mark = Color.white.opacity(0.28)
    /// Rules and slider tracks.
    static let rule = Color.white.opacity(0.15)
    /// Glyph drawn on a filled white control.
    static let onFill = Color.black.opacity(0.88)
}

// MARK: - Type

/// One family throughout: the system sans (SF Pro, with PingFang / Hiragino / Apple SD Gothic
/// for CJK and Hangul at matching weights).
enum Typeface {
    static func text(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        .system(size: size, weight: weight)
    }

    /// Tabular figures for anything that ticks.
    static func figures(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        .system(size: size, weight: weight).monospacedDigit()
    }
}

// MARK: - Measure

/// Per-surface measurements.
struct SurfaceMetrics {
    let margin: CGFloat
    let nameSize: CGFloat
    let subtitleSize: CGFloat
    let volumeWidth: CGFloat

    /// Height of the transport row, and the gap between it and the progress line.
    static let transportHeight: CGFloat = 28
    static let transportGap: CGFloat = 8
    /// Distance the lower block lifts when the pointer enters; at rest the progress line
    /// aligns cleanly with `margin` from the bottom edge rather than pinching the corners.
    static let restLiftOffset: CGFloat = transportHeight + transportGap - 6

    static func make(_ surface: RadioViewModel.PresentationSurface) -> SurfaceMetrics {
        switch surface {
        case .standaloneWindow:
            return SurfaceMetrics(margin: 24, nameSize: 18.5, subtitleSize: 11, volumeWidth: 66)
        case .trayPopover:
            return SurfaceMetrics(margin: 22, nameSize: 17.5, subtitleSize: 10.5, volumeWidth: 60)
        }
    }
}

// MARK: - Small parts

/// A one-device-pixel rule.
struct Hairline: View {
    var color: Color = Ink.rule
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        Rectangle()
            .fill(color)
            .frame(height: 1.0 / max(displayScale, 1.0))
            .allowsHitTesting(false)
    }
}

/// Press feedback shared by every control: a small, quick dip.
struct PressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(configuration.isPressed ? 0.6 : 1.0)
            .scaleEffect(configuration.isPressed ? 0.94 : 1.0)
            .animation(.easeOut(duration: 0.09), value: configuration.isPressed)
    }
}

/// A bare SF Symbol button with no plate behind it. Rests muted, rises to full white under the pointer.
struct GlyphButton: View {
    let systemName: String
    var size: CGFloat = 12.5
    var weight: Font.Weight = .regular
    var hitSize: CGFloat = 28
    /// Drawn at full strength regardless of hover (e.g. a kept heart, an engaged pin).
    var isOn: Bool = false
    let help: String
    let action: () -> Void

    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: size, weight: weight))
                .foregroundStyle(isOn || isHovering ? Ink.strong : Ink.muted)
                .frame(width: hitSize, height: hitSize)
                .contentShape(Rectangle())
                .animation(.easeOut(duration: 0.14), value: isHovering)
        }
        .buttonStyle(PressStyle())
        .onHover { isHovering = $0 }
        .help(help)
        .accessibilityLabel(help)
    }
}

/// A plain word you can press. Rests muted, rises to full white under the pointer.
struct TextButton: View {
    let title: String
    let help: String
    let action: () -> Void

    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(Typeface.text(12))
                .lineLimit(1)
                .fixedSize()
                .foregroundStyle(isHovering ? Ink.strong : Ink.muted)
                .padding(.vertical, 4)
                .contentShape(Rectangle())
                .animation(.easeOut(duration: 0.14), value: isHovering)
        }
        .buttonStyle(PressStyle())
        .onHover { isHovering = $0 }
        .help(help)
        .accessibilityLabel(help)
    }
}

/// A slider drawn as a line with a point on it. Owns its drag so it never moves the window.
///
/// With `fill` set, the line carries two readings: the point is the value (an allowance), and
/// the bright part is how much of that allowance is in use.
struct LineSlider: View {
    @Binding var value: Double
    let range: ClosedRange<Double>
    var fill: Double? = nil
    var onEditingChanged: (Bool) -> Void = { _ in }

    /// The line stops this far short of each end of the frame so the point never clips.
    static let inset: CGFloat = 4.5

    @State private var isHovering = false
    @State private var isDragging = false

    var body: some View {
        GeometryReader { geo in
            let span = max(range.upperBound - range.lowerBound, 1e-9)
            let norm = CGFloat(min(max((value - range.lowerBound) / span, 0.0), 1.0))
            let lifted = isHovering || isDragging
            let knob: CGFloat = lifted ? 9 : 6
            let inset = Self.inset
            let travel = max(geo.size.width - inset * 2, 1)
            let x = inset + norm * travel
            let used = fill.map { CGFloat(min(max($0, 0.0), 1.0)) }

            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Ink.rule)
                    .frame(height: 1.5)
                    .padding(.horizontal, inset)
                Capsule()
                    .fill(used == nil ? Ink.strong : Ink.mark)
                    .frame(width: max(x - inset, 0), height: 1.5)
                    .offset(x: inset)
                if let used {
                    Capsule()
                        .fill(Ink.strong)
                        .frame(width: max((x - inset) * used, 2), height: 1.5)
                        .offset(x: inset)
                }
                Circle()
                    .fill(Color.white)
                    .frame(width: knob, height: knob)
                    .offset(x: x - knob / 2)
                    .animation(.easeOut(duration: 0.12), value: lifted)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
            .onHover { isHovering = $0 }
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { gesture in
                        if !isDragging {
                            isDragging = true
                            onEditingChanged(true)
                        }
                        let pct = Double(min(max((gesture.location.x - inset) / travel, 0.0), 1.0))
                        value = range.lowerBound + pct * span
                    }
                    .onEnded { _ in
                        isDragging = false
                        onEditingChanged(false)
                    }
            )
        }
    }
}

/// Explicit AppKit window-drag surface placed behind interactive SwiftUI controls.
/// `isMovableByWindowBackground` stays off on both windows so slider drags are never hijacked;
/// this view starts a window drag only from bare surface.
struct WindowDragRegion: NSViewRepresentable {
    final class DragView: NSView {
        override var mouseDownCanMoveWindow: Bool { false }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func mouseDown(with event: NSEvent) {
            window?.performDrag(with: event)
        }
    }

    func makeNSView(context: Context) -> DragView { DragView() }
    func updateNSView(_ nsView: DragView, context: Context) {}
}

/// Reports whether the pointer is over the surface. The controls are drawn only while it is.
/// A tracking area rather than SwiftUI hover, so it also works in the non-activating tray panel
/// and does not depend on which view is under the pointer.
struct PointerPresence: NSViewRepresentable {
    @Binding var isInside: Bool

    final class TrackingView: NSView {
        var onChange: (Bool) -> Void = { _ in }
        private var area: NSTrackingArea?
        private var last: Bool?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            if let area { removeTrackingArea(area) }
            let fresh = NSTrackingArea(
                rect: .zero,
                options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect],
                owner: self,
                userInfo: nil
            )
            addTrackingArea(fresh)
            area = fresh
            syncWithPointer()
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            syncWithPointer()
        }

        /// The window may appear under a pointer that never "entered" it.
        private func syncWithPointer() {
            guard let window else { return }
            let point = convert(window.mouseLocationOutsideOfEventStream, from: nil)
            report(window.isVisible && bounds.contains(point))
        }

        private func report(_ inside: Bool) {
            guard last != inside else { return }
            last = inside
            onChange(inside)
        }

        override func mouseEntered(with event: NSEvent) { report(true) }
        override func mouseMoved(with event: NSEvent) { report(true) }
        override func mouseExited(with event: NSEvent) { report(false) }
    }

    func makeNSView(context: Context) -> TrackingView {
        let view = TrackingView()
        view.onChange = { inside in
            DispatchQueue.main.async { isInside = inside }
        }
        return view
    }

    func updateNSView(_ nsView: TrackingView, context: Context) {}
}

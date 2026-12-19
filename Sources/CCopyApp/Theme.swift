// Shared Reeder-style components ("Linee guida estetica - Reeder.md"), copied from Encore.
import AppKit
import SwiftUI

/// System colours, light or dark with the system (as in Maintenance): no fixed black, no accent blue.
enum TypeScale {
    static let title: CGFloat = 21
    static let large: CGFloat = 15
    static let body: CGFloat = 13
    static let small: CGFloat = 11
}

extension Color {
    static let strong = Color.primary
    static let soft = Color.primary.opacity(0.75)
    static let quiet = Color(nsColor: .secondaryLabelColor)
    /// The one colour of every line and edge in the app (sheet and cover edges, hairlines, the
    /// list header's rule and column dividers), so they all read the same.
    static let line = Color(nsColor: .ccopyLine)
    /// The tab strip, as the window's own colour.
    static let window = Color(nsColor: .windowBackgroundColor)
    /// The page under the tabs: a step lighter than the strip, so the selected tab and the page
    /// read as one sheet over it (as in Chrome).
    static let page = Color.adaptive(light: NSColor(white: 0.985, alpha: 1), dark: NSColor(white: 0.205, alpha: 1))
    /// Raised controls (selected tab, search field, selected segment): lighter still, with an edge
    /// and a soft shadow, as Reeder's selection.
    static let raised = Color.adaptive(light: .white, dark: NSColor(white: 0.27, alpha: 1))
    static let edge = Color.line
    static let shadow = Color.adaptive(light: NSColor(white: 0, alpha: 0.08), dark: NSColor(white: 0, alpha: 0.40))
    /// Edge and shadow of raised controls (fields, menus, buttons): softer than `edge`/`shadow`,
    /// which stay for sheets, panels and images.
    static let raisedEdge = Color.adaptive(light: NSColor(white: 0, alpha: 0.08), dark: NSColor(white: 1, alpha: 0.07))
    static let raisedShadow = Color.adaptive(light: NSColor(white: 0, alpha: 0.06), dark: NSColor(white: 0, alpha: 0.25))

    static func adaptive(light: NSColor, dark: NSColor) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
        })
    }
}

extension View {
    /// A slightly raised surface (Reeder §3): lighter fill, an even 1 pt `raisedEdge` all round,
    /// soft `raisedShadow` (radius 1.5, y 1; radius 3 when active).
    func raised<S: InsettableShape>(_ shape: S, strong: Bool = false) -> some View {
        background(
            shape.fill(Color.raised)
                .shadow(color: Color.raisedShadow, radius: strong ? 3 : 1.5, y: 1)
                .overlay(shape.strokeBorder(Color.raisedEdge, lineWidth: 1))
        )
    }
}

enum Motion {
    static let standard = Animation.timingCurve(0.3, 0, 0.2, 1, duration: 0.25)
    static let hover = Animation.easeOut(duration: 0.12)
    /// Tabs opening, closing, sliding.
    static let tab = Animation.timingCurve(0.3, 0, 0.2, 1, duration: 0.28)
    static let enter = Animation.timingCurve(0.2, 0.8, 0.2, 1, duration: 0.36)

    static var reduceMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
    static func animated(_ animation: Animation) -> Animation? { reduceMotion ? nil : animation }
}

struct Hairline: View {
    var vertical = false
    var body: some View {
        Rectangle().fill(Color.line)
            .frame(width: vertical ? 1 : nil, height: vertical ? nil : 1)
    }
}

/// Text button in the suite style: quiet, soft on hover.
struct QuietButton: View {
    let title: String
    var size: CGFloat = TypeScale.body
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: size, weight: .medium))
                .foregroundStyle(hover ? Color.strong : Color.soft)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(hover ? 0.08 : 0)))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { h in withAnimation(Motion.animated(Motion.hover)) { hover = h } }
    }
}

/// Round icon button (close tab, new tab).
struct IconButton: View {
    let symbol: String
    var size: CGFloat = 26
    var symbolSize: CGFloat = 12
    var weight: Font.Weight = .semibold
    var rotation: Double = 0
    let label: String
    let action: () -> Void
    @State private var hover = false
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: symbolSize, weight: weight))
                .rotationEffect(.degrees(rotation))
                .foregroundStyle(!isEnabled ? Color.primary.opacity(0.28) : (hover ? Color.strong : Color.soft))
                .frame(width: size, height: size)
                .background(Circle().fill(Color.primary.opacity(isEnabled && hover ? 0.12 : 0)))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help(label)
        .accessibilityLabel(label)
        .onHover { h in withAnimation(Motion.animated(Motion.hover)) { hover = h } }
    }
}

/// Round icon menu matching `IconButton` (hover fill, disabled dimming, accessibility label).
struct IconMenu<Content: View>: View {
    let symbol: String
    var size: CGFloat = 32
    var symbolSize: CGFloat = 15
    var weight: Font.Weight = .medium
    let label: String
    @ViewBuilder let content: () -> Content
    @State private var hover = false
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Menu {
            content()
        } label: {
            Image(systemName: symbol)
                .font(.system(size: symbolSize, weight: weight))
                .foregroundStyle(!isEnabled ? Color.primary.opacity(0.28) : (hover ? Color.strong : Color.soft))
                .frame(width: size, height: size)
                .background(Circle().fill(Color.primary.opacity(isEnabled && hover ? 0.12 : 0)))
                .contentShape(Circle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .frame(width: size, height: size)
        .help(label)
        .accessibilityLabel(label)
        .onHover { h in withAnimation(Motion.animated(Motion.hover)) { hover = h } }
    }
}

/// Small spinner in `soft` (the system one can pick up the accent colour).
struct Spinner: View {
    var size: CGFloat = 12
    var color: Color = .soft
    @State private var turning = false

    var body: some View {
        Circle()
            .trim(from: 0.15, to: 0.85)
            .stroke(color, style: StrokeStyle(lineWidth: 1.6, lineCap: .round))
            .frame(width: size, height: size)
            .rotationEffect(.degrees(turning ? 360 : 0))
            .onAppear {
                guard !Motion.reduceMotion else { return }
                withAnimation(.linear(duration: 0.9).repeatForever(autoreverses: false)) { turning = true }
            }
    }
}

/// The scroll bar floats over the content as a bare knob (no track), whatever the system's
/// "show scroll bars" setting: a bar that takes room would narrow the grid and reflow it
/// every time it appears.
struct OverlayScroller: NSViewRepresentable {
    func makeNSView(context: Context) -> Probe { Probe() }
    func updateNSView(_ v: Probe, context: Context) { v.apply() }

    final class Probe: NSView {
        private var observers: [Any] = []
        private var styleWatch: NSKeyValueObservation?
        private weak var watched: NSScrollView?

        override func viewDidMoveToSuperview() {
            super.viewDidMoveToSuperview()
            apply()
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window == nil { detach() } else { apply() }
        }

        private func detach() {
            styleWatch?.invalidate()
            styleWatch = nil
            observers.forEach(NotificationCenter.default.removeObserver)
            observers.removeAll()
            watched = nil
        }

        func apply() {
            guard let sv = enclosingScrollView else { return }
            if sv.scrollerStyle != .overlay { sv.scrollerStyle = .overlay }
            sv.autohidesScrollers = true
            if sv.hasHorizontalScroller { sv.hasHorizontalScroller = false }
            if !(sv.verticalScroller is RaillessScroller) {
                sv.verticalScroller = RaillessScroller()
                sv.scrollerStyle = .overlay
            }
            guard watched !== sv else { return }
            detach()
            watched = sv
            // The system (and SwiftUI, when the content first outgrows the view) can set the
            // style back: put ours back at once, before the grid is laid out at a narrower width.
            styleWatch = sv.observe(\.scrollerStyle, options: [.new]) { [weak self] sv, _ in
                guard sv.scrollerStyle != .overlay else { return }
                DispatchQueue.main.async { self?.apply() }
            }
            let nc = NotificationCenter.default
            observers.append(nc.addObserver(forName: NSScroller.preferredScrollerStyleDidChangeNotification,
                                            object: nil, queue: .main) { [weak self] _ in
                DispatchQueue.main.async { self?.apply() }
            })
            if let doc = sv.documentView {
                doc.postsFrameChangedNotifications = true
                observers.append(nc.addObserver(forName: NSView.frameDidChangeNotification, object: doc, queue: nil) { [weak sv] _ in
                    MainActor.assumeIsolated {
                        if let sv, sv.scrollerStyle != .overlay { sv.scrollerStyle = .overlay }
                    }
                })
            }
        }

        deinit {
            styleWatch?.invalidate()
            observers.forEach(NotificationCenter.default.removeObserver)
        }
    }
}

/// An overlay scroller without the rail: only the knob shows, also while the pointer is on it.
final class RaillessScroller: NSScroller {
    override class var isCompatibleWithOverlayScrollers: Bool { true }
    override func drawKnobSlot(in slotRect: NSRect, highlight flag: Bool) {}
}

extension View {
    /// Put inside a ScrollView's content: see OverlayScroller.
    func overlayScroller() -> some View { background(OverlayScroller().frame(width: 0, height: 0)) }
}

extension NSColor {
    /// See Color.line.
    static let ccopyLine = NSColor(name: nil) {
        $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? NSColor(white: 1, alpha: 0.11) : NSColor(white: 0, alpha: 0.11)
    }
}

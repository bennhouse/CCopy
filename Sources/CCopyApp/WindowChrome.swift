import AppKit
import SwiftUI

/// No title bar: a 40 pt top bar takes its place ("Linee guida estetica - Reeder.md" §4). AppKit
/// keeps the traffic lights at the top of a 28 pt bar, so they are moved down to the bar's middle
/// and put back after every resize or full-screen change.
enum WindowChrome {
    static let barHeight: CGFloat = 40
    static let lightsWidth: CGFloat = 94
    static let fullScreenInset: CGFloat = 14

    @MainActor private static var observers: [ObjectIdentifier: [NSObjectProtocol]] = [:]

    @MainActor
    static func configure(_ window: NSWindow) {
        applyChrome(window)
        placeLights(window)
        let id = ObjectIdentifier(window)
        guard observers[id] == nil else { return }
        let nc = NotificationCenter.default
        let names: [Notification.Name] = [
            NSWindow.didResizeNotification,
            NSWindow.didEndLiveResizeNotification,
            NSWindow.didExitFullScreenNotification,
            NSWindow.didEnterFullScreenNotification,
            NSWindow.didBecomeKeyNotification,
            NSWindow.didDeminiaturizeNotification,
            NSWindow.didChangeScreenNotification,
        ]
        var tokens: [NSObjectProtocol] = names.map { name in
            nc.addObserver(forName: name, object: window, queue: .main) { note in
                MainActor.assumeIsolated {
                    if let w = note.object as? NSWindow {
                        // SwiftUI can put the title and toolbar back (Settings does): take them off again.
                        if name == NSWindow.didBecomeKeyNotification { applyChrome(w) }
                        placeLights(w)
                    }
                }
            }
        }
        tokens.append(nc.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: .main) { _ in
            MainActor.assumeIsolated {
                if let list = observers.removeValue(forKey: id) {
                    list.forEach { nc.removeObserver($0) }
                }
            }
        })
        observers[id] = tokens
    }

    @MainActor
    private static func applyChrome(_ window: NSWindow) {
        if !window.titlebarAppearsTransparent { window.titlebarAppearsTransparent = true }
        if window.titleVisibility != .hidden { window.titleVisibility = .hidden }
        if window.titlebarSeparatorStyle != .none { window.titlebarSeparatorStyle = .none }
        if !window.styleMask.contains(.fullSizeContentView) { window.styleMask.insert(.fullSizeContentView) }
        if window.isMovableByWindowBackground { window.isMovableByWindowBackground = false }
        if window.backgroundColor != .windowBackgroundColor { window.backgroundColor = .windowBackgroundColor }
        if window.tabbingMode != .disallowed { window.tabbingMode = .disallowed }
        if let tb = window.toolbar, tb.isVisible { tb.isVisible = false }
    }

    @MainActor
    static func placeLights(_ window: NSWindow) {
        guard !window.styleMask.contains(.fullScreen) else { return }
        for (i, kind) in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton].enumerated() {
            guard let b = window.standardWindowButton(kind), let bar = b.superview else { continue }
            let y = bar.frame.height - barHeight / 2 - b.frame.height / 2
            let x = 14 + CGFloat(i) * 20
            if abs(b.frame.origin.y - y) > 0.5 || abs(b.frame.origin.x - x) > 0.5 { b.setFrameOrigin(NSPoint(x: x, y: y)) }
        }
    }

    /// Double-click on the empty bar: what the user set in System Settings.
    @MainActor
    static func doubleClick(_ w: NSWindow?) {
        guard let w else { return }
        switch UserDefaults.standard.string(forKey: "AppleActionOnDoubleClick") ?? "Maximize" {
        case "Minimize": w.performMiniaturize(nil)
        case "None": break
        default: w.performZoom(nil)
        }
    }
}

/// Gets hold of the hosting NSWindow once the view is in it and tracks full-screen state cleanly.
struct WindowHook: NSViewRepresentable {
    let onWindow: (NSWindow) -> Void
    var onFullScreen: ((Bool) -> Void)? = nil

    final class Probe: NSView {
        var onWindow: ((NSWindow) -> Void)?
        var onFullScreen: ((Bool) -> Void)?
        private weak var hooked: NSWindow?
        private var tokens: [NSObjectProtocol] = []

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let w = window else { detach(); return }
            guard hooked !== w else { return }
            detach()
            hooked = w
            onWindow?(w)
            if onFullScreen != nil {
                let nc = NotificationCenter.default
                tokens.append(nc.addObserver(forName: NSWindow.willEnterFullScreenNotification, object: w, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.onFullScreen?(true) }
                })
                tokens.append(nc.addObserver(forName: NSWindow.willExitFullScreenNotification, object: w, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.onFullScreen?(false) }
                })
            }
        }

        private func detach() {
            let nc = NotificationCenter.default
            tokens.forEach { nc.removeObserver($0) }
            tokens.removeAll()
            hooked = nil
        }

        deinit {
            let nc = NotificationCenter.default
            tokens.forEach { nc.removeObserver($0) }
        }
    }

    func makeNSView(context: Context) -> Probe {
        let v = Probe()
        v.onWindow = onWindow
        v.onFullScreen = onFullScreen
        return v
    }

    func updateNSView(_ nsView: Probe, context: Context) {
        nsView.onWindow = onWindow
        nsView.onFullScreen = onFullScreen
    }
}

/// The empty part of the top bar: drags the window, double-click does the system's action.
struct DragArea: NSViewRepresentable {
    final class V: NSView {
        override func mouseDown(with e: NSEvent) {
            if e.clickCount == 2 { WindowChrome.doubleClick(window) } else { window?.performDrag(with: e) }
        }
    }
    func makeNSView(context: Context) -> V { V() }
    func updateNSView(_ nsView: V, context: Context) {}
}

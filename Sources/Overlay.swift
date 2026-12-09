import AppKit
import QuartzCore

struct Selection {
    /// Padded bounding box of the selection, in global Cocoa coordinates.
    let rect: CGRect
    let screen: NSScreen
}

/// Transparent, click-through floating panel covering one display. Input is blocked
/// by the event tap, not by this window, so it never steals focus from the app underneath.
final class OverlayWindow: NSPanel {
    let trail: TrailView

    init(screen: NSScreen) {
        trail = TrailView(frame: NSRect(origin: .zero, size: screen.frame.size))
        super.init(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isFloatingPanel = true
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        ignoresMouseEvents = true
        level = .screenSaver
        // Avoid `.stationary` so the overlay follows across Full Screen Spaces reliably.
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        animationBehavior = .none
        contentView = trail
        setFrame(screen.frame, display: true)
        trail.updateScale(backingScaleFactor)
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

final class OverlayController {
    private var windows: [CGDirectDisplayID: OverlayWindow] = [:]
    private var drawing: OverlayWindow?
    private var selected: OverlayWindow?
    private var hideGeneration = 0

    static let padding: CGFloat = 16

    private func displayID(_ screen: NSScreen) -> CGDirectDisplayID {
        (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID) ?? 0
    }

    private func syncWindows() {
        var live = Set<CGDirectDisplayID>()
        for screen in NSScreen.screens {
            let id = displayID(screen)
            live.insert(id)
            if let window = windows[id] {
                if window.frame != screen.frame {
                    window.setFrame(screen.frame, display: true)
                    window.trail.frame = NSRect(origin: .zero, size: screen.frame.size)
                }
                window.trail.updateScale(window.backingScaleFactor)
            } else {
                windows[id] = OverlayWindow(screen: screen)
            }
        }
        for (id, window) in windows where !live.contains(id) {
            window.orderOut(nil)
            windows[id] = nil
        }
    }

    private func window(at point: CGPoint) -> OverlayWindow? {
        guard let screen = Geo.screen(containing: point) else { return nil }
        return windows[displayID(screen)]
    }

    private func local(_ point: CGPoint, in window: OverlayWindow) -> CGPoint {
        CGPoint(x: point.x - window.frame.minX, y: point.y - window.frame.minY)
    }

    /// The trigger key went down: bring the overlay up on every display.
    func arm(at point: CGPoint) {
        syncWindows()
        hideGeneration += 1
        let target = window(at: point)
        for window in windows.values {
            window.orderFrontRegardless()
            window.trail.setArmed(true, dotAt: window === target ? local(point, in: window) : nil)
        }
    }

    func pointerMoved(to point: CGPoint) {
        let target = window(at: point)
        for window in windows.values {
            window.trail.moveDot(to: window === target ? local(point, in: window) : nil)
        }
    }

    func begin(at point: CGPoint, rectangle: Bool = false) {
        syncWindows()
        hideGeneration += 1
        guard let window = window(at: point) else { return }
        drawing = window
        window.orderFrontRegardless()
        window.trail.beginStroke(at: local(point, in: window), rectangle: rectangle)
    }

    func addPoint(_ point: CGPoint, rectangle: Bool = false) {
        guard let window = drawing else { return }
        let clamped = CGPoint(
            x: min(max(point.x - window.frame.minX, 0), window.frame.width),
            y: min(max(point.y - window.frame.minY, 0), window.frame.height)
        )
        window.trail.addPoint(clamped, rectangle: rectangle)
    }

    /// Ends the stroke and snaps a frame around its bounding box.
    func finish(processing: Bool = true) -> Selection? {
        guard let window = drawing, let screen = window.screen ?? Geo.screen(containing: window.frame.origin) else {
            cancel()
            return nil
        }
        hideGeneration += 1
        drawing = nil
        let stroke = window.trail.endStroke(padding: Self.padding)
        disarm()
        guard let stroke else {
            hideIdleWindows()
            return nil
        }
        selected = window
        window.orderFrontRegardless()
        window.trail.showSelection(stroke.box, morphingFrom: stroke.lasso, processing: processing)
        hideIdleWindows()
        return Selection(rect: stroke.box.offsetBy(dx: window.frame.minX, dy: window.frame.minY), screen: screen)
    }

    /// Frames `rect` (global Cocoa coordinates) without a lasso, as if the frame burst
    /// out of `point`. Used when a whole window is captured with a double-tap.
    func select(rect: CGRect, from point: CGPoint, processing: Bool = true) -> Selection? {
        syncWindows()
        guard let window = window(at: point), let screen = window.screen ?? Geo.screen(containing: point) else { return nil }
        let box = rect.offsetBy(dx: -window.frame.minX, dy: -window.frame.minY)
            .intersection(window.trail.bounds).insetBy(dx: 3, dy: 3).integral
        guard box.width > 20, box.height > 20 else { return nil }

        hideGeneration += 1
        drawing = nil
        selected = window
        window.orderFrontRegardless()
        let origin = local(point, in: window)
        let seed = (0...24).map { step -> CGPoint in
            let angle = CGFloat(step) / 24 * 2 * .pi
            return CGPoint(x: origin.x + 14 * cos(angle), y: origin.y + 14 * sin(angle))
        }
        window.trail.showSelection(box, morphingFrom: seed, processing: processing)
        return Selection(rect: box.offsetBy(dx: window.frame.minX, dy: window.frame.minY), screen: screen)
    }

    /// Keeps the active selection overlay visible directly underneath `panelWindowNumber`.
    func keepSelectionVisible(below panelWindowNumber: Int? = nil) {
        guard let window = selected else { return }
        hideGeneration += 1
        if let panelWindowNumber {
            window.order(.below, relativeTo: panelWindowNumber)
        } else {
            window.orderFrontRegardless()
        }
    }

    /// Trigger key released without a lasso, or Esc.
    func cancel() {
        drawing?.trail.cancelStroke()
        drawing = nil
        disarm()
        hideIdleWindows()
    }

    func setProcessing(_ processing: Bool) {
        selected?.trail.setProcessing(processing)
    }

    func dismissSelection() {
        selected?.trail.clearSelection(animated: true)
        selected = nil
        hideIdleWindows()
    }

    private func disarm() {
        for window in windows.values { window.trail.setArmed(false, dotAt: nil) }
    }

    private func hideIdleWindows() {
        hideGeneration += 1
        let generation = hideGeneration
        // Give the fade-outs time to finish before taking windows off screen.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) { [weak self] in
            guard let self, self.hideGeneration == generation else { return }
            for window in self.windows.values where window !== self.selected && window !== self.drawing {
                window.orderOut(nil)
            }
        }
    }

    // Debug access for the scripted demo.
    var debugSelectedView: NSView? { selected?.trail }
    var debugDrawingView: NSView? { drawing?.trail }
}

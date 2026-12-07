import AppKit
import Carbon.HIToolbox
import CoreGraphics

/// Screen coordinates come in two flavours: Quartz (origin top-left of the primary
/// display, used by CGEvent) and Cocoa (origin bottom-left, used by NSScreen/NSWindow).
enum Geo {
    static var primaryHeight: CGFloat { NSScreen.screens.first?.frame.height ?? 0 }

    static func cocoa(fromQuartz p: CGPoint) -> CGPoint {
        CGPoint(x: p.x, y: primaryHeight - p.y)
    }

    static func screen(containing p: CGPoint) -> NSScreen? {
        NSScreen.screens.first { NSMouseInRect(p, $0.frame, false) } ?? NSScreen.main
    }
}

/// The key that is held to draw. It is looked up by the character it types, so it
/// follows the label on the keyboard whatever layout is active.
enum TriggerKey {
    static let character = "§"
    /// kVK_ISO_Section: the key below Esc on ISO keyboards.
    private static let fallback = CGKeyCode(kVK_ISO_Section)

    static func currentKeycode() -> CGKeyCode {
        guard let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
              let property = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return fallback }
        let data = unsafeBitCast(property, to: CFData.self) as Data
        let keyboardType = UInt32(LMGetKbdType())
        return data.withUnsafeBytes { raw -> CGKeyCode in
            guard let layout = raw.bindMemory(to: UCKeyboardLayout.self).baseAddress else { return fallback }
            for code in UInt16(0)..<128 {
                var deadKeys: UInt32 = 0
                var length = 0
                var chars = [UniChar](repeating: 0, count: 4)
                let status = UCKeyTranslate(layout, code, UInt16(kUCKeyActionDown), 0, keyboardType,
                                            OptionBits(kUCKeyTranslateNoDeadKeysBit), &deadKeys, chars.count, &length, &chars)
                if status == noErr, length > 0, String(utf16CodeUnits: chars, count: length) == character {
                    return CGKeyCode(code)
                }
            }
            return fallback
        }
    }
}

/// Global listener for the hold-§ gesture.
///
/// One session-level event tap drives the whole interaction. While § is held the
/// pointer itself is the pen: just move it around something, no click needed, and
/// let go of the key to send the lasso to Claude.
///
/// § is an ordinary typing key, so the tap is careful to keep it usable:
/// - a quick tap (no pointer movement) still types §,
/// - typing straight on ("§a") emits both characters in order,
/// - with Shift, ⌘, ⌃ or ⌥ held the key is left completely alone.
final class EventTap {
    enum Phase {
        case idle
        case armed        // § held, pointer has not moved yet
        case drawing      // drawing a lasso
        case draining     // gesture ended with the mouse button down; swallow until it comes up
        case suppressed   // § is still held but this press is over (cancelled, or already typed)
    }

    private(set) var phase: Phase = .idle
    private var port: CFMachPort?
    private var source: CFRunLoopSource?
    private var triggerKeycode = EventTap.resolveKeycode()
    /// A released tap that is waiting to see whether a second tap follows.
    private var pendingTap: DispatchWorkItem?
    private var triggerHeld = false
    private var triggerDownEvent: CGEvent?
    private var armLocation: CGPoint = .zero
    private var layoutObserver: NSObjectProtocol?
    private var settingsObserver: NSObjectProtocol?

    private static let doubleTapInterval: TimeInterval = 0.26

    /// The key chosen in Settings, or by default whichever key types §.
    private static func resolveKeycode() -> CGKeyCode {
        let custom = AppSettings.shared.triggerKeycode
        return custom >= 0 ? CGKeyCode(custom) : TriggerKey.currentKeycode()
    }

    /// Marks events we re-post ourselves so the tap lets them through.
    private static let passthroughTag: Int64 = 0x4332_5321
    private static let escapeKeycode: Int64 = 53

    /// How far the pointer has to travel with § held before ink appears.
    private static let hoverStartDistance: CGFloat = 10

    // All points are global Cocoa coordinates.
    var onArm: ((CGPoint) -> Void)?
    var onPointerMove: ((CGPoint) -> Void)?
    var onBegin: ((CGPoint) -> Void)?
    var onDrag: ((CGPoint) -> Void)?
    var onFinish: (() -> Void)?
    var onCancel: (() -> Void)?
    /// The trigger key was tapped twice in quick succession.
    var onDoubleTap: ((CGPoint) -> Void)?
    /// A normal click while nothing is going on (used to dismiss the popover).
    var onIdleMouseDown: ((CGPoint) -> Void)?
    /// Escape pressed while idle. Return true to swallow it.
    var onEscape: (() -> Bool)?

    var isRunning: Bool {
        guard let port else { return false }
        return CGEvent.tapIsEnabled(tap: port)
    }

    /// Requires Accessibility permission; returns false until it is granted.
    @discardableResult
    func start() -> Bool {
        if isRunning { return true }
        stop()

        let types: [CGEventType] = [.keyDown, .keyUp, .leftMouseDown, .leftMouseUp, .leftMouseDragged, .mouseMoved]
        let mask = types.reduce(CGEventMask(0)) { $0 | (CGEventMask(1) << CGEventMask($1.rawValue)) }

        let callback: CGEventTapCallBack = { _, type, event, refcon in
            guard let refcon else { return Unmanaged.passUnretained(event) }
            let tap = Unmanaged<EventTap>.fromOpaque(refcon).takeUnretainedValue()
            return tap.handle(type, event) ? nil : Unmanaged.passUnretained(event)
        }

        guard let port = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: callback,
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else { return false }

        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, port, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: port, enable: true)
        self.port = port
        self.source = source

        // § sits on a different key in other layouts; follow the user when they switch.
        if layoutObserver == nil {
            layoutObserver = DistributedNotificationCenter.default().addObserver(
                forName: NSNotification.Name(kTISNotifySelectedKeyboardInputSourceChanged as String),
                object: nil, queue: .main
            ) { [weak self] _ in self?.triggerKeycode = Self.resolveKeycode() }
        }
        if settingsObserver == nil {
            settingsObserver = NotificationCenter.default.addObserver(forName: .settingsChanged, object: nil, queue: .main) {
                [weak self] _ in self?.triggerKeycode = Self.resolveKeycode()
            }
        }
        return true
    }

    func stop() {
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        if let port { CGEvent.tapEnable(tap: port, enable: false) }
        source = nil
        port = nil
        phase = .idle
        triggerHeld = false
        flushPendingTap()
    }

    /// Returns true when the event should be swallowed.
    private func handle(_ type: CGEventType, _ event: CGEvent) -> Bool {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            // The system switched us off (slow callback or secure input). Recover cleanly.
            if phase == .armed || phase == .drawing { onCancel?() }
            phase = .idle
            triggerHeld = false
            if let port { CGEvent.tapEnable(tap: port, enable: true) }
            return false
        }

        if event.getIntegerValueField(.eventSourceUserData) == Self.passthroughTag { return false }

        switch type {
        case .keyDown: return handleKeyDown(event)
        case .keyUp: return handleKeyUp(event)
        case .leftMouseDown: return handleMouseDown(event)
        case .leftMouseDragged: return handleMouseDragged(event)
        case .leftMouseUp: return handleMouseUp(event)
        case .mouseMoved: return handleMouseMoved(event)
        default: return false
        }
    }

    private var buttonIsDown: Bool {
        CGEventSource.buttonState(.combinedSessionState, button: .left)
    }

    // MARK: Keyboard

    private func handleKeyDown(_ event: CGEvent) -> Bool {
        let keycode = event.getIntegerValueField(.keyboardEventKeycode)

        if keycode == Int64(triggerKeycode) {
            if triggerHeld { return true }   // auto-repeat while we own the press
            let modified = !event.flags.intersection([.maskShift, .maskCommand, .maskControl, .maskAlternate]).isEmpty
            let isRepeat = event.getIntegerValueField(.keyboardEventAutorepeat) != 0
            guard phase == .idle, !modified, !isRepeat, !buttonIsDown else {
                flushPendingTap()
                return false
            }
            if pendingTap != nil {
                // Second tap in quick succession: capture the window under the pointer.
                pendingTap?.cancel()
                pendingTap = nil
                triggerDownEvent = nil
                triggerHeld = true
                phase = .suppressed
                onDoubleTap?(Geo.cocoa(fromQuartz: event.location))
                return true
            }
            triggerHeld = true
            triggerDownEvent = event.copy()
            phase = .armed
            armLocation = event.location
            onArm?(Geo.cocoa(fromQuartz: event.location))
            return true
        }

        if pendingTap != nil {
            // Typing went on after a single tap: emit the held-back character first, then this key.
            flushPendingTap()
            repost(event.copy())
            return true
        }

        switch phase {
        case .armed:
            phase = .suppressed
            onCancel?()
            if keycode == Self.escapeKeycode { return true }
            // The user is simply typing: emit the § we were holding back, then this key, in order.
            typeTrigger()
            repost(event.copy())
            return true
        case .drawing:
            if keycode == Self.escapeKeycode {
                phase = buttonIsDown ? .draining : .suppressed
                onCancel?()
            }
            return true   // other keys are ignored while the pen is down
        case .draining:
            return true
        case .idle, .suppressed:
            if keycode == Self.escapeKeycode { return onEscape?() ?? false }
            return false
        }
    }

    private func handleKeyUp(_ event: CGEvent) -> Bool {
        guard event.getIntegerValueField(.keyboardEventKeycode) == Int64(triggerKeycode), triggerHeld else { return false }
        triggerHeld = false
        switch phase {
        case .armed:
            // A plain tap: give the keystroke back, unless a second tap turns it into a double-tap.
            phase = .idle
            onCancel?()
            if AppSettings.shared.doubleTapCapturesWindow {
                let work = DispatchWorkItem { [weak self] in
                    self?.pendingTap = nil
                    self?.typeTrigger()
                }
                pendingTap = work
                DispatchQueue.main.asyncAfter(deadline: .now() + Self.doubleTapInterval, execute: work)
            } else {
                typeTrigger()
            }
        case .drawing:
            phase = buttonIsDown ? .draining : .idle
            triggerDownEvent = nil
            onFinish?()
        case .suppressed:
            phase = .idle
            triggerDownEvent = nil
        case .draining, .idle:
            triggerDownEvent = nil
        }
        return true
    }

    /// Types a tap that was being held back for a possible double-tap.
    private func flushPendingTap() {
        guard let work = pendingTap else { return }
        work.cancel()
        pendingTap = nil
        typeTrigger()
    }

    /// Types the § that was swallowed when the key went down.
    private func typeTrigger() {
        let down = triggerDownEvent ?? CGEvent(keyboardEventSource: nil, virtualKey: triggerKeycode, keyDown: true)
        triggerDownEvent = nil
        repost(down)
        repost(CGEvent(keyboardEventSource: nil, virtualKey: triggerKeycode, keyDown: false))
    }

    private func repost(_ event: CGEvent?) {
        guard let event else { return }
        event.setIntegerValueField(.eventSourceUserData, value: Self.passthroughTag)
        event.post(tap: .cgSessionEventTap)
    }

    // MARK: Pointer

    private func handleMouseMoved(_ event: CGEvent) -> Bool {
        switch phase {
        case .armed:
            let p = event.location
            onPointerMove?(Geo.cocoa(fromQuartz: p))
            if hypot(p.x - armLocation.x, p.y - armLocation.y) > Self.hoverStartDistance {
                phase = .drawing
                triggerDownEvent = nil
                onBegin?(Geo.cocoa(fromQuartz: armLocation))
                onDrag?(Geo.cocoa(fromQuartz: p))
            }
            return false
        case .drawing:
            onDrag?(Geo.cocoa(fromQuartz: event.location))
            // Keep hover highlights and tooltips from changing what is about to be captured.
            return true
        default:
            return false
        }
    }

    private func handleMouseDown(_ event: CGEvent) -> Bool {
        switch phase {
        case .armed:
            // Pressing the trackpad works as well; it just starts the line right away.
            phase = .drawing
            triggerDownEvent = nil
            onBegin?(Geo.cocoa(fromQuartz: event.location))
            return true
        case .drawing, .draining:
            return true
        case .idle:
            flushPendingTap()
            onIdleMouseDown?(Geo.cocoa(fromQuartz: event.location))
            return false
        case .suppressed:
            return false
        }
    }

    private func handleMouseDragged(_ event: CGEvent) -> Bool {
        switch phase {
        case .drawing:
            onDrag?(Geo.cocoa(fromQuartz: event.location))
            return true
        case .draining:
            return true
        default:
            return false
        }
    }

    private func handleMouseUp(_ event: CGEvent) -> Bool {
        switch phase {
        case .drawing:
            return true   // only letting go of § ends the lasso
        case .draining:
            phase = triggerHeld ? .suppressed : .idle
            return true
        default:
            return false
        }
    }
}

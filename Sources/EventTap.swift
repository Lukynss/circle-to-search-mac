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

/// Global listener for the hold-trigger gesture (single key or modifier+key combo),
/// Shift-rectangle mode, manual region/OCR capture, and popover dismissal.
final class EventTap {
    enum Phase {
        case idle
        case armed          // trigger held (or manual capture armed), pointer has not moved yet
        case drawing        // drawing a lasso or rectangle
        case draining       // gesture ended with the mouse button down; swallow until it comes up
        case suppressed     // trigger is still held but this press is over
    }

    private(set) var phase: Phase = .idle
    private var port: CFMachPort?
    private var source: CFRunLoopSource?
    private var triggerKeycode = EventTap.resolveKeycode()
    private var triggerModifiers = EventTap.resolveModifiers()
    private var isPausedForRecording = false
    private var manualCaptureMode = false
    private var manualRectangleMode = false
    private var pendingTap: DispatchWorkItem?
    private var triggerHeld = false
    private var triggerDownEvent: CGEvent?
    private var armLocation: CGPoint = .zero
    private var layoutObserver: NSObjectProtocol?
    private var settingsObserver: NSObjectProtocol?
    private var recordingObserver: NSObjectProtocol?
    private var sleepObserver: NSObjectProtocol?
    private var sessionResignObserver: NSObjectProtocol?

    private static let doubleTapInterval: TimeInterval = 0.26
    private static let relevantModifiers: CGEventFlags = [.maskShift, .maskCommand, .maskControl, .maskAlternate]
    private static let passthroughTag: Int64 = 0x4332_5321
    private static let escapeKeycode: Int64 = 53
    private static let hoverStartDistance: CGFloat = 10

    private static func resolveKeycode() -> CGKeyCode {
        let custom = AppSettings.shared.triggerKeycode
        return custom >= 0 ? CGKeyCode(custom) : TriggerKey.currentKeycode()
    }

    private static func resolveModifiers() -> CGEventFlags {
        CGEventFlags(rawValue: AppSettings.shared.triggerModifiers).intersection(relevantModifiers)
    }

    // All points are global Cocoa coordinates.
    var onArm: ((CGPoint) -> Void)?
    var onPointerMove: ((CGPoint) -> Void)?
    var onBegin: ((CGPoint, Bool) -> Void)?   // (point, isRectangle)
    var onDrag: ((CGPoint, Bool) -> Void)?    // (point, isRectangle)
    var onFinish: (() -> Void)?
    var onCancel: (() -> Void)?
    var onDoubleTap: ((CGPoint) -> Void)?
    var onIdleMouseDown: ((CGPoint) -> Void)?
    var onEscape: (() -> Bool)?

    var isRunning: Bool {
        guard let port else { return false }
        return CGEvent.tapIsEnabled(tap: port)
    }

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

        if layoutObserver == nil {
            layoutObserver = DistributedNotificationCenter.default().addObserver(
                forName: NSNotification.Name(kTISNotifySelectedKeyboardInputSourceChanged as String),
                object: nil, queue: .main
            ) { [weak self] _ in self?.triggerKeycode = Self.resolveKeycode() }
        }
        if settingsObserver == nil {
            settingsObserver = NotificationCenter.default.addObserver(forName: .settingsChanged, object: nil, queue: .main) { [weak self] _ in
                self?.triggerKeycode = Self.resolveKeycode()
                self?.triggerModifiers = Self.resolveModifiers()
            }
        }
        if recordingObserver == nil {
            recordingObserver = NotificationCenter.default.addObserver(forName: .keyRecordingStateChanged, object: nil, queue: .main) { [weak self] note in
                guard let self else { return }
                self.isPausedForRecording = (note.object as? Bool) ?? false
                if self.isPausedForRecording { self.resetGestureState() }
            }
        }
        if sleepObserver == nil {
            sleepObserver = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
                self?.resetGestureState()
            }
        }
        if sessionResignObserver == nil {
            sessionResignObserver = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.sessionDidResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
                self?.resetGestureState()
            }
        }
        return true
    }

    private func resetGestureState() {
        let wasActive = (phase == .armed || phase == .drawing)
        phase = .idle
        triggerHeld = false
        triggerDownEvent = nil
        manualCaptureMode = false
        flushPendingTap()
        if wasActive { onCancel?() }
    }

    func stop() {
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        if let port { CGEvent.tapEnable(tap: port, enable: false) }
        source = nil
        port = nil
        phase = .idle
        triggerHeld = false
        manualCaptureMode = false
        flushPendingTap()
    }

    /// Starts an interactive click-and-drag capture from the menu bar (no trigger key needed).
    func startManualCapture(rectangle: Bool) {
        guard isRunning else { return }
        flushPendingTap()
        manualCaptureMode = true
        manualRectangleMode = rectangle
        triggerHeld = false
        phase = .armed
        let cocoaLoc = NSEvent.mouseLocation
        armLocation = CGPoint(x: cocoaLoc.x, y: Geo.primaryHeight - cocoaLoc.y)
        onArm?(cocoaLoc)
    }

    /// Returns true when the event should be swallowed.
    private func handle(_ type: CGEventType, _ event: CGEvent) -> Bool {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if phase == .armed || phase == .drawing { onCancel?() }
            phase = .idle
            triggerHeld = false
            manualCaptureMode = false
            if let port { CGEvent.tapEnable(tap: port, enable: true) }
            return false
        }

        if isPausedForRecording { return false }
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

    private func wantsRectangle(_ event: CGEvent) -> Bool {
        if manualCaptureMode { return manualRectangleMode }
        // Holding Shift during a draw switches to crisp rectangle mode (unless Shift is part of trigger).
        if triggerModifiers.contains(.maskShift) { return false }
        return event.flags.contains(.maskShift)
    }

    // MARK: Keyboard

    private func handleKeyDown(_ event: CGEvent) -> Bool {
        let keycode = event.getIntegerValueField(.keyboardEventKeycode)

        if manualCaptureMode {
            if keycode == Self.escapeKeycode {
                manualCaptureMode = false
                phase = buttonIsDown ? .draining : .idle
                onCancel?()
            }
            return true
        }

        if keycode == Int64(triggerKeycode) {
            let isRepeat = event.getIntegerValueField(.keyboardEventAutorepeat) != 0
            if triggerHeld {
                if isRepeat { return true }
                // A fresh non-repeat keyDown while triggerHeld is true means macOS dropped the
                // previous keyUp (e.g. Secure Input / Touch ID / lock screen). Self-heal cleanly.
                resetGestureState()
            }
            let mods = event.flags.intersection(Self.relevantModifiers)
            let modifiersMatch = (mods == triggerModifiers)
            guard phase == .idle, modifiersMatch, !isRepeat, !buttonIsDown else {
                flushPendingTap()
                return false
            }
            if pendingTap != nil {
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
            flushPendingTap()
            repost(event.copy())
            return true
        }

        switch phase {
        case .armed:
            phase = .suppressed
            onCancel?()
            if keycode == Self.escapeKeycode { return true }
            if triggerModifiers.isEmpty {
                typeTrigger()
                repost(event.copy())
                return true
            }
            return false
        case .drawing:
            if keycode == Self.escapeKeycode {
                phase = buttonIsDown ? .draining : .suppressed
                onCancel?()
            }
            return true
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
            phase = .idle
            onCancel?()
            if AppSettings.shared.doubleTapCapturesWindow {
                let work = DispatchWorkItem { [weak self] in
                    self?.pendingTap = nil
                    if self?.triggerModifiers.isEmpty == true { self?.typeTrigger() }
                }
                pendingTap = work
                DispatchQueue.main.asyncAfter(deadline: .now() + Self.doubleTapInterval, execute: work)
            } else if triggerModifiers.isEmpty {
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

    private func flushPendingTap() {
        guard let work = pendingTap else { return }
        work.cancel()
        pendingTap = nil
        if triggerModifiers.isEmpty { typeTrigger() }
    }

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
            if !manualCaptureMode && hypot(p.x - armLocation.x, p.y - armLocation.y) > Self.hoverStartDistance {
                let rectMode = wantsRectangle(event)
                phase = .drawing
                triggerDownEvent = nil
                onBegin?(Geo.cocoa(fromQuartz: armLocation), rectMode)
                onDrag?(Geo.cocoa(fromQuartz: p), rectMode)
            }
            return manualCaptureMode
        case .drawing:
            onDrag?(Geo.cocoa(fromQuartz: event.location), wantsRectangle(event))
            return true
        default:
            return false
        }
    }

    private func handleMouseDown(_ event: CGEvent) -> Bool {
        switch phase {
        case .armed:
            phase = .drawing
            triggerDownEvent = nil
            onBegin?(Geo.cocoa(fromQuartz: event.location), wantsRectangle(event))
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
            onDrag?(Geo.cocoa(fromQuartz: event.location), wantsRectangle(event))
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
            if manualCaptureMode {
                manualCaptureMode = false
                phase = .idle
                onFinish?()
            }
            return true
        case .draining:
            phase = triggerHeld ? .suppressed : .idle
            return true
        default:
            return false
        }
    }
}

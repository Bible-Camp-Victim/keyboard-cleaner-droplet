//
//  InputLock.swift
//  KeyboardCleaner
//
//  Holds back the keyboard, and the trackpad and mouse when asked, until a
//  mouse or trackpad button has been held down for a set time.
//

import CoreGraphics
import Foundation

/// One lock, from `start()` until it lets go.
///
/// Everything that decides when the lock ends (the hold, the timer, a stop)
/// runs on the lock's own thread and run loop, never the main one: the Mac's
/// input must come back even if the app that hosts the lock is busy drawing.
final class InputLock: @unchecked Sendable {
    struct Options: Sendable {
        /// Clicks, scrolling, gestures and pointer movement are held back
        /// too. The keyboard always is.
        var blocksPointer = true
        /// How long a button is held to unlock.
        var holdSeconds = 3.0
        /// Lets go by itself after this long; `nil` never does.
        var autoUnlockAfter: Double?
    }

    enum Reason: Sendable {
        /// A button was held for the whole time.
        case hold
        /// The timer ran out.
        case timer
        /// `stop()` was called.
        case stopped
        /// The lock could not be put in place (no Accessibility trust).
        case failed
    }

    enum Event: Sendable {
        case holdBegan
        case holdCancelled
        case unlocked(Reason)
    }

    private let options: Options
    private let onEvent: @Sendable (Event) -> Void

    private let lock = NSLock()
    private var runLoop: CFRunLoop?
    private var stopRequested = false
    private var blockedKeyCount = 0

    // Touched on the lock's own thread only.
    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private var holdTimer: CFRunLoopTimer?
    private var autoTimer: CFRunLoopTimer?
    private var drainTimer: CFRunLoopTimer?
    private var holdOrigin: CGPoint?
    private var isFinished = false
    /// Keys and modifiers that were already down when the lock went on.
    /// Their release is let through, so nothing is left held down in the
    /// app that saw the press.
    private var keysDownAtStart: Set<Int64> = []
    private var modifiersDownAtStart: CGEventFlags = []
    private static let modifiers: CGEventFlags = [.maskShift, .maskControl, .maskAlternate, .maskCommand, .maskSecondaryFn]

    /// `onEvent` runs on the lock's thread; hop to the main actor in it.
    init(options: Options, onEvent: @escaping @Sendable (Event) -> Void) {
        self.options = options
        self.onEvent = onEvent
    }

    /// Key presses held back so far.
    var blockedKeys: Int {
        lock.lock()
        defer { lock.unlock() }
        return blockedKeyCount
    }

    func start() {
        let thread = Thread { [self] in run() }
        thread.name = "Keyboard Cleaner lock"
        thread.qualityOfService = .userInteractive
        thread.start()
    }

    /// Lets go. Safe from any thread, before, during and after `start()`.
    func stop() {
        lock.lock()
        stopRequested = true
        let runLoop = runLoop
        lock.unlock()
        guard let runLoop else { return }
        CFRunLoopPerformBlock(runLoop, CFRunLoopMode.commonModes.rawValue) { [self] in
            finish(.stopped)
        }
        CFRunLoopWakeUp(runLoop)
    }

    // MARK: The lock's thread

    private func run() {
        let info = Unmanaged.passRetained(self)
        defer { info.release() }
        // droppykit-lint: allow event-tap: the lock must hold back every key and click; no DroppyKit API blocks input. Own thread, only while the user has the lock on, torn down in deactivate(). Agreed with the Droppy developer in the Discord #droplets thread https://discord.com/channels/1475948418986672158/1557733873109176330/threads/1577950111168991392
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: Self.eventsOfInterest(blocksPointer: options.blocksPointer),
            callback: { _, type, event, info in
                guard let info else { return Unmanaged.passUnretained(event) }
                let lock = Unmanaged<InputLock>.fromOpaque(info).takeUnretainedValue()
                return lock.handle(type, event)
            },
            userInfo: info.toOpaque()
        ) else {
            onEvent(.unlocked(.failed))
            return
        }
        let source = CFMachPortCreateRunLoopSource(nil, tap, 0)
        self.tap = tap
        self.source = source

        lock.lock()
        if stopRequested {
            lock.unlock()
            CFMachPortInvalidate(tap)
            onEvent(.unlocked(.stopped))
            return
        }
        runLoop = CFRunLoopGetCurrent()
        lock.unlock()

        keysDownAtStart = Set((0..<128).filter { CGEventSource.keyState(.combinedSessionState, key: CGKeyCode($0)) }.map(Int64.init))
        modifiersDownAtStart = CGEventSource.flagsState(.combinedSessionState).intersection(Self.modifiers)
        CFRunLoopAddSource(CFRunLoopGetCurrent(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        if let after = options.autoUnlockAfter, after > 0 {
            autoTimer = timer(after: after) { [self] in finish(.timer) }
        }

        CFRunLoopRun() // Returns once tearDown() has stopped it.

        CGEvent.tapEnable(tap: tap, enable: false)
        CFRunLoopSourceInvalidate(source)
        CFMachPortInvalidate(tap)
        lock.lock()
        runLoop = nil
        lock.unlock()
    }

    private func timer(after seconds: Double, _ fire: @escaping () -> Void) -> CFRunLoopTimer? {
        let timer = CFRunLoopTimerCreateWithHandler(nil, CFAbsoluteTimeGetCurrent() + seconds, 0, 0, 0) { _ in fire() }
        CFRunLoopAddTimer(CFRunLoopGetCurrent(), timer, .commonModes)
        return timer
    }

    /// Only what the lock acts on. Pointer movement, scrolling and gestures
    /// are asked for when they are held back, and otherwise never come by.
    static func eventsOfInterest(blocksPointer: Bool) -> CGEventMask {
        var types: [CGEventType] = [
            .keyDown, .keyUp, .flagsChanged,
            // The hold to unlock, whether or not the pointer is locked.
            .leftMouseDown, .leftMouseUp, .leftMouseDragged,
            .rightMouseDown, .rightMouseUp, .rightMouseDragged,
            .otherMouseDown, .otherMouseUp, .otherMouseDragged
        ]
        if blocksPointer {
            types += [.mouseMoved, .scrollWheel, .tabletPointer, .tabletProximity]
        }
        var mask = types.reduce(CGEventMask(0)) { $0 | (1 << CGEventMask($1.rawValue)) }
        mask |= 1 << CGEventMask(systemDefined)
        if blocksPointer {
            // CGEventType has no names for these: rotate, begin and end
            // gesture, gesture, magnify, swipe, smart magnify, Quick Look,
            // pressure and direct touch, numbered as in NSEvent.EventType.
            for type in [18, 19, 20, 29, 30, 31, 32, 33, 34, 37] as [CGEventMask] { mask |= 1 << type }
        }
        return mask
    }

    /// `NSEvent.EventType.systemDefined`, which CGEventType does not name.
    private static let systemDefined: UInt32 = 14
    /// The field `NSEvent.subtype` reads. Taken from the event itself, as
    /// NSEvent is not made for use off the main thread.
    private static let subtypeField = CGEventField(rawValue: 99)

    /// Media, volume and brightness keys (subtype 8) are held back like any
    /// key, and the extra mouse button events (subtype 7) go with the
    /// pointer. Every other system-defined event is somebody else's.
    private func holdsBackSystemDefined(_ event: CGEvent) -> Bool {
        guard let field = Self.subtypeField else { return false }
        switch event.getIntegerValueField(field) {
        case 8: return true
        case 7: return options.blocksPointer
        default: return false
        }
    }

    func handle(_ type: CGEventType, _ event: CGEvent) -> Unmanaged<CGEvent>? {
        let pass = Unmanaged.passUnretained(event)
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap, !isFinished { CGEvent.tapEnable(tap: tap, enable: true) }
            return pass
        }
        if isFinished {
            // Let go already; only the release of the button that was held
            // is still kept from whatever is under the pointer.
            switch type {
            case .leftMouseUp, .rightMouseUp, .otherMouseUp:
                tearDown()
                return nil
            case .leftMouseDragged, .rightMouseDragged, .otherMouseDragged:
                return nil
            default:
                return pass
            }
        }
        switch type {
        case .keyDown:
            if event.getIntegerValueField(.keyboardEventAutorepeat) == 0 {
                lock.lock()
                blockedKeyCount += 1
                lock.unlock()
            }
            return nil
        case .keyUp:
            return keysDownAtStart.remove(event.getIntegerValueField(.keyboardEventKeycode)) != nil ? pass : nil
        case .flagsChanged:
            // Only a release of a modifier that was down before the lock.
            let now = event.flags.intersection(Self.modifiers)
            if !modifiersDownAtStart.isEmpty, now.isSubset(of: modifiersDownAtStart), now != modifiersDownAtStart {
                modifiersDownAtStart = now
                return pass
            }
            return nil
        case .leftMouseDown, .rightMouseDown, .otherMouseDown:
            beginHold(at: event.location)
        case .leftMouseUp, .rightMouseUp, .otherMouseUp:
            cancelHold()
        case .leftMouseDragged, .rightMouseDragged, .otherMouseDragged:
            // A wipe across the trackpad with a finger pressed moves the
            // pointer; a hold to unlock does not.
            if let origin = holdOrigin {
                let location = event.location
                if abs(location.x - origin.x) > 16 || abs(location.y - origin.y) > 16 { cancelHold() }
            }
        default:
            if type.rawValue == Self.systemDefined { return holdsBackSystemDefined(event) ? nil : pass }
        }
        return options.blocksPointer ? nil : pass
    }

    private func beginHold(at point: CGPoint) {
        cancelHold(quietly: true)
        holdOrigin = point
        holdTimer = timer(after: options.holdSeconds) { [self] in finish(.hold) }
        onEvent(.holdBegan)
    }

    private func cancelHold(quietly: Bool = false) {
        guard holdOrigin != nil else { return }
        holdOrigin = nil
        if let holdTimer { CFRunLoopTimerInvalidate(holdTimer) }
        holdTimer = nil
        if !quietly { onEvent(.holdCancelled) }
    }

    private func finish(_ reason: Reason) {
        guard !isFinished else { return }
        isFinished = true
        for timer in [holdTimer, autoTimer] {
            if let timer { CFRunLoopTimerInvalidate(timer) }
        }
        holdTimer = nil
        autoTimer = nil
        let buttonIsDown = holdOrigin != nil
        holdOrigin = nil
        onEvent(.unlocked(reason))
        if options.blocksPointer, buttonIsDown {
            // Wait for the button to come up, but not for long.
            drainTimer = timer(after: 4) { [self] in tearDown() }
        } else {
            tearDown()
        }
    }

    private func tearDown() {
        if let drainTimer { CFRunLoopTimerInvalidate(drainTimer) }
        drainTimer = nil
        if let tap { CGEvent.tapEnable(tap: tap, enable: false) }
        CFRunLoopStop(CFRunLoopGetCurrent())
    }
}

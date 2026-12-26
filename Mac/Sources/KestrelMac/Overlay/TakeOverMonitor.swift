import Carbon
import CoreGraphics
import Foundation

/// Pure state machine for Esc-twice-to-end and physical mouse take-over.
struct TakeOverDetector: Sendable {
    enum Action: Equatable, Sendable {
        case none
        case endCall
        case pauseTakeOver
    }

    enum Input: Equatable, Sendable {
        case keyDown(keyCode: UInt16, isRepeat: Bool, userData: Int64)
        case mouseMoved(CGPoint, userData: Int64)
        case mouseClick(userData: Int64, onOverlay: Bool = false)
    }

    let escapeWindow: TimeInterval
    let moveWindow: TimeInterval
    let moveThreshold: CGFloat

    private var lastEscapeTime: TimeInterval?
    private var samples: [(time: TimeInterval, point: CGPoint)] = []

    init(escapeWindow: TimeInterval = 1.0, moveWindow: TimeInterval = 0.3, moveThreshold: CGFloat = 40.0) {
        self.escapeWindow = escapeWindow
        self.moveWindow = moveWindow
        self.moveThreshold = moveThreshold
    }

    mutating func reset() {
        lastEscapeTime = nil
        samples.removeAll()
    }

    mutating func clearMovement() {
        samples.removeAll()
    }

    mutating func handle(_ input: Input, at now: TimeInterval, phase: CallState.Phase) -> Action {
        let live: Bool = switch phase { case .idle, .failed: false; default: true }
        guard live else {
            reset()
            return .none
        }

        switch input {
        case .keyDown(let keyCode, let isRepeat, let userData):
            guard userData != kestrelEventMark else { return .none }
            // Physical typing never pauses Kestrel; only two physical Escape presses within 1s end the call.
            guard keyCode == UInt16(kVK_Escape), !isRepeat else { return .none }
            if let prev = lastEscapeTime, now >= prev, (now - prev) <= escapeWindow {
                reset()
                return .endCall
            }
            lastEscapeTime = now
            return .none

        case .mouseClick(let userData, let onOverlay):
            guard userData != kestrelEventMark, !onOverlay else { return .none }
            guard phase == .acting else { return .none }
            samples.removeAll()
            return .pauseTakeOver

        case .mouseMoved(let point, let userData):
            guard userData != kestrelEventMark else { return .none }
            guard phase == .acting else {
                samples.removeAll()
                return .none
            }
            samples.removeAll { now - $0.time > moveWindow }
            samples.append((now, point))
            // Deliberate movement: net displacement > 40 pt from any sample in the last 0.3 s.
            for sample in samples {
                let distance = hypot(point.x - sample.point.x, point.y - sample.point.y)
                if distance > moveThreshold {
                    samples.removeAll()
                    return .pauseTakeOver
                }
            }
            return .none
        }
    }
}

/// Listen-only CGEventTap installed only while a call is live, so idle CPU stays at 0%.
@MainActor
final class TakeOverMonitor {
    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private var detector = TakeOverDetector()
    private let currentPhase: @MainActor () -> CallState.Phase
    var isOverlayPoint: (@MainActor (CGPoint) -> Bool)?
    var onEndCall: (() -> Void)?
    var onTakeOver: (() -> Void)?

    init(currentPhase: @escaping @MainActor () -> CallState.Phase) {
        self.currentPhase = currentPhase
    }

    deinit {
        if let source {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
        }
        if let tap {
            CGEvent.tapEnable(tap: tap, enable: false)
            CFMachPortInvalidate(tap)
        }
    }

    var isRunning: Bool { tap != nil }

    @discardableResult
    func start() -> Bool {
        guard tap == nil else { return true }
        detector.reset()
        let mask: CGEventMask =
            (1 << CGEventType.keyDown.rawValue) |
            (1 << CGEventType.mouseMoved.rawValue) |
            (1 << CGEventType.leftMouseDown.rawValue) |
            (1 << CGEventType.rightMouseDown.rawValue) |
            (1 << CGEventType.otherMouseDown.rawValue) |
            (1 << CGEventType.leftMouseDragged.rawValue) |
            (1 << CGEventType.rightMouseDragged.rawValue)

        let refcon = UnsafeMutableRawPointer(Unmanaged.passUnretained(self).toOpaque())
        guard let port = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .listenOnly,
            eventsOfInterest: mask,
            callback: { _, type, event, userInfo -> Unmanaged<CGEvent>? in
                guard let userInfo else { return Unmanaged.passUnretained(event) }
                let monitor = Unmanaged<TakeOverMonitor>.fromOpaque(userInfo).takeUnretainedValue()
                monitor.handleTapEvent(type: type, event: event)
                return Unmanaged.passUnretained(event)
            },
            userInfo: refcon
        ) else {
            return false
        }

        let runLoopSource = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, port, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), runLoopSource, .commonModes)
        CGEvent.tapEnable(tap: port, enable: true)
        self.tap = port
        self.source = runLoopSource
        return true
    }

    func stop() {
        detector.reset()
        if let source {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
            self.source = nil
        }
        if let tap {
            CGEvent.tapEnable(tap: tap, enable: false)
            CFMachPortInvalidate(tap)
            self.tap = nil
        }
    }

    func clearMovement() {
        detector.clearMovement()
    }

    private func handleTapEvent(type: CGEventType, event: CGEvent) {
        // Re-enable immediately if macOS disables the tap due to timeout or user input.
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            return
        }

        let userData = event.getIntegerValueField(.eventSourceUserData)
        let input: TakeOverDetector.Input?
        switch type {
        case .keyDown:
            let code = UInt16(event.getIntegerValueField(.keyboardEventKeycode))
            let isRepeat = event.getIntegerValueField(.keyboardEventAutorepeat) != 0
            input = .keyDown(keyCode: code, isRepeat: isRepeat, userData: userData)
        case .mouseMoved, .leftMouseDragged, .rightMouseDragged:
            input = .mouseMoved(event.location, userData: userData)
        case .leftMouseDown, .rightMouseDown, .otherMouseDown:
            input = .mouseClick(userData: userData, onOverlay: isOverlayPoint?(event.location) ?? false)
        default:
            input = nil
        }

        guard let input else { return }
        let now = ProcessInfo.processInfo.systemUptime
        let action = detector.handle(input, at: now, phase: currentPhase())
        switch action {
        case .none: break
        case .endCall: onEndCall?()
        case .pauseTakeOver: onTakeOver?()
        }
    }
}

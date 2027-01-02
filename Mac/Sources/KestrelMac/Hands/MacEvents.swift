import Carbon.HIToolbox
import CoreGraphics
import Foundation

/// Posts marked CGEvents (mouse, keyboard, unicode, scroll, drag) and always releases held input on cancel.
enum MacEvents {
    private static let sinkLock = NSLock()
    /// Test-only interceptor for marked CGEvents so unit tests can inspect every event without moving the real pointer.
    private static var eventSink: ((CGEvent) -> Void)?

    static func withEventSink<T>(_ sink: @escaping (CGEvent) -> Void, body: () async throws -> T) async rethrows -> T {
        sinkLock.withLock { eventSink = sink }
        defer { sinkLock.withLock { eventSink = nil } }
        return try await body()
    }

    private static func makeSource() -> CGEventSource? {
        let src = CGEventSource(stateID: .privateState)
        src?.userData = kestrelEventMark
        return src
    }

    private static func markAndPost(_ event: CGEvent) {
        event.setIntegerValueField(.eventSourceUserData, value: kestrelEventMark)
        if let sink = sinkLock.withLock({ eventSink }) {
            sink(event)
            return
        }
        event.post(tap: .cghidEventTap)
    }

    private static func sleepMs(_ ms: UInt64) async -> Bool {
        guard !Task.isCancelled else { return false }
        try? await Task.sleep(nanoseconds: ms * 1_000_000)
        return !Task.isCancelled
    }

    /// Splits text into line segments and small UTF-16 chunks that never split a grapheme or surrogate pair.
    static func unicodeChunks(_ line: String, maxUTF16: Int = 8) -> [[UniChar]] {
        var chunks = [[UniChar]]()
        var current = [UniChar]()
        for ch in line {
            let units = Array(String(ch).utf16)
            if !current.isEmpty && current.count + units.count > maxUTF16 {
                chunks.append(current)
                current = []
            }
            if units.count > maxUTF16 {
                // Single long grapheme (e.g. ZWJ emoji sequence): send intact up to CGEvent's 20-unit cap.
                if units.count <= 20 {
                    chunks.append(units)
                } else {
                    for scalar in ch.unicodeScalars {
                        chunks.append(Array(String(scalar).utf16))
                    }
                }
            } else {
                current.append(contentsOf: units)
            }
        }
        if !current.isEmpty { chunks.append(current) }
        return chunks
    }

    static func move(to point: CGPoint) {
        guard let ev = CGEvent(mouseEventSource: makeSource(), mouseType: .mouseMoved, mouseCursorPosition: point, mouseButton: .left) else { return }
        markAndPost(ev)
    }

    /// `free` is asked while the pointer settles, so it costs no time of its own. Nothing is pressed when it says no.
    static func click(at point: CGPoint, kind: MacStep.Click, free: @escaping @Sendable () async -> Bool = { true }) async -> MacAim.Posted {
        guard !Task.isCancelled, let src = makeSource() else { return .none }
        move(to: point)
        async let clear = free()
        guard await sleepMs(10), await clear, !Task.isCancelled else { return .none }

        let button: CGMouseButton = (kind == .right) ? .right : .left
        let downType: CGEventType = (kind == .right) ? .rightMouseDown : .leftMouseDown
        let upType: CGEventType = (kind == .right) ? .rightMouseUp : .leftMouseUp
        let taps = (kind == .double) ? 2 : 1

        // Once the button is down it is always let go, so a click that is cancelled then still happens.
        var posted = MacAim.Posted.none
        var held = false
        var lastClickState: Int64 = 1
        defer {
            if held, let up = CGEvent(mouseEventSource: src, mouseType: upType, mouseCursorPosition: point, mouseButton: button) {
                up.setIntegerValueField(.mouseEventClickState, value: lastClickState)
                markAndPost(up)
            }
        }

        for tap in 1...taps {
            guard !Task.isCancelled else { return posted }
            lastClickState = Int64(tap)
            guard let down = CGEvent(mouseEventSource: src, mouseType: downType, mouseCursorPosition: point, mouseButton: button),
                  let up = CGEvent(mouseEventSource: src, mouseType: upType, mouseCursorPosition: point, mouseButton: button) else {
                return posted
            }
            down.setIntegerValueField(.mouseEventClickState, value: lastClickState)
            up.setIntegerValueField(.mouseEventClickState, value: lastClickState)
            held = true
            posted = .some
            markAndPost(down)
            let ok = await sleepMs(14)
            held = false
            markAndPost(up)
            guard ok else { return posted }
            if tap < taps {
                guard await sleepMs(28) else { return posted }
            }
        }
        return .all
    }

    static func pressChord(_ chord: MacKeys.Chord, times: Int = 1) async -> MacAim.Posted {
        guard !Task.isCancelled, let src = makeSource() else { return .none }
        var posted = MacAim.Posted.none
        var keyHeld = false
        defer {
            if keyHeld, let up = CGEvent(keyboardEventSource: src, virtualKey: chord.keyCode, keyDown: false) {
                up.flags = []
                markAndPost(up)
            }
        }
        for i in 0..<max(1, times) {
            guard !Task.isCancelled else { return posted }
            guard let down = CGEvent(keyboardEventSource: src, virtualKey: chord.keyCode, keyDown: true),
                  let up = CGEvent(keyboardEventSource: src, virtualKey: chord.keyCode, keyDown: false) else {
                return posted
            }
            down.flags = chord.flags
            up.flags = chord.flags
            keyHeld = true
            posted = .some
            markAndPost(down)
            let ok = await sleepMs(14)
            keyHeld = false
            markAndPost(up)
            guard ok else { return posted }
            if i + 1 < times {
                guard await sleepMs(22) else { return posted }
            }
        }
        return .all
    }

    static func pressReturn() async -> MacAim.Posted {
        await pressChord(MacKeys.Chord(keyCode: CGKeyCode(kVK_Return), flags: []))
    }

    /// The keys for short plain text, or nil when some of it has no key on this layout.
    static func keys(for text: String, layout: MacKeys.LayoutMap) -> [(char: Character, chord: MacKeys.Chord)]? {
        guard !text.isEmpty, text.count <= 60, text.allSatisfy({ $0.isASCII && !$0.isNewline }) else { return nil }
        var keys = [(char: Character, chord: MacKeys.Chord)]()
        for char in text {
            guard let entry = layout.chars[char] else { return nil }
            keys.append((char, MacKeys.Chord(keyCode: entry.keyCode, flags: entry.flags)))
        }
        return keys
    }

    /// Presses each character's own key. Calculator and other apps without a text field
    /// go by the key and ignore text sent without one.
    static func pressKeys(_ keys: [(char: Character, chord: MacKeys.Chord)]) async -> Bool {
        guard let src = makeSource() else { return false }
        for (char, chord) in keys {
            guard !Task.isCancelled,
                  let down = CGEvent(keyboardEventSource: src, virtualKey: chord.keyCode, keyDown: true),
                  let up = CGEvent(keyboardEventSource: src, virtualKey: chord.keyCode, keyDown: false) else { return false }
            let units = Array(String(char).utf16)
            for event in [down, up] {
                event.flags = chord.flags
                // Keeps accents out of it on layouts where this key waits for a second one.
                event.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units)
            }
            markAndPost(down)
            let ok = await sleepMs(10)
            markAndPost(up)
            guard ok, await sleepMs(12) else { return false }
        }
        return true
    }

    /// Types arbitrary Unicode (any language and emoji) in small UTF-16 chunks, sending Return for newlines.
    static func typeUnicode(_ text: String) async -> Bool {
        guard !Task.isCancelled, let src = makeSource() else { return false }
        let normalized = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        let lines = normalized.split(separator: "\n", omittingEmptySubsequences: false)
        var keyHeld = false
        defer {
            if keyHeld, let up = CGEvent(keyboardEventSource: src, virtualKey: 0, keyDown: false) {
                up.flags = []
                markAndPost(up)
            }
        }
        for (lineIndex, lineSub) in lines.enumerated() {
            if lineIndex > 0 {
                guard await pressReturn() == .all else { return false }
                guard await sleepMs(12) else { return false }
            }
            let chunks = unicodeChunks(String(lineSub), maxUTF16: 8)
            for chunk in chunks {
                guard !Task.isCancelled else { return false }
                guard let down = CGEvent(keyboardEventSource: src, virtualKey: 0, keyDown: true),
                      let up = CGEvent(keyboardEventSource: src, virtualKey: 0, keyDown: false) else {
                    return false
                }
                down.flags = []
                up.flags = []
                chunk.withUnsafeBufferPointer { buf in
                    guard let base = buf.baseAddress else { return }
                    down.keyboardSetUnicodeString(stringLength: buf.count, unicodeString: base)
                    up.keyboardSetUnicodeString(stringLength: buf.count, unicodeString: base)
                }
                keyHeld = true
                markAndPost(down)
                let ok = await sleepMs(6)
                keyHeld = false
                markAndPost(up)
                guard ok else { return false }
                guard await sleepMs(10) else { return false }
            }
        }
        return true
    }

    /// Smooth pixel scroll at `point`.
    static func scroll(way: MacStep.Way, far: MacStep.Far, at point: CGPoint) async -> Bool {
        guard !Task.isCancelled, let src = makeSource() else { return false }
        move(to: point)
        guard await sleepMs(10) else { return false }

        let total: Int32
        let steps: Int
        switch far {
        case .little: total = 180; steps = 6
        case .half: total = 480; steps = 10
        case .page: total = 860; steps = 14
        case .end: total = 3600; steps = 24
        }

        // Negative vertical wheel scrolls the viewport down (revealing content below);
        // negative horizontal wheel scrolls the viewport right.
        let signY: Int32 = (way == .down) ? -1 : (way == .up ? 1 : 0)
        let signX: Int32 = (way == .right) ? -1 : (way == .left ? 1 : 0)
        let perStep = max(Int32(1), total / Int32(steps))

        for _ in 0..<steps {
            guard !Task.isCancelled else { return false }
            guard let ev = CGEvent(
                scrollWheelEvent2Source: src,
                units: .pixel,
                wheelCount: 2,
                wheel1: signY * perStep,
                wheel2: signX * perStep,
                wheel3: 0
            ) else { return false }
            markAndPost(ev)
            guard await sleepMs(10) else { return false }
        }
        return true
    }

    /// Drags with interpolated intermediate points and a short hold so Finder accepts drops reliably.
    static func drag(from start: CGPoint, to end: CGPoint, onProgress: (@MainActor (CGPoint) -> Void)? = nil) async -> Bool {
        guard !Task.isCancelled, let src = makeSource() else { return false }
        move(to: start)
        guard await sleepMs(15) else { return false }

        var held = false
        var current = start
        defer {
            if held, let up = CGEvent(mouseEventSource: src, mouseType: .leftMouseUp, mouseCursorPosition: current, mouseButton: .left) {
                up.setIntegerValueField(.mouseEventClickState, value: 1)
                markAndPost(up)
            }
        }

        guard let down = CGEvent(mouseEventSource: src, mouseType: .leftMouseDown, mouseCursorPosition: start, mouseButton: .left) else {
            return false
        }
        down.setIntegerValueField(.mouseEventClickState, value: 1)
        held = true
        markAndPost(down)
        // Brief hold lets Finder start a drag instead of interpreting it as a quick click.
        guard await sleepMs(75) else { return false }

        let distance = hypot(end.x - start.x, end.y - start.y)
        let steps = max(14, min(32, Int((distance / 18).rounded())))
        for i in 1...steps {
            guard !Task.isCancelled else { return false }
            let t = CGFloat(i) / CGFloat(steps)
            current = CGPoint(x: start.x + (end.x - start.x) * t, y: start.y + (end.y - start.y) * t)
            if i == steps / 2 || i == steps, let onProgress {
                await onProgress(current)
            }
            guard let dragEv = CGEvent(mouseEventSource: src, mouseType: .leftMouseDragged, mouseCursorPosition: current, mouseButton: .left) else {
                return false
            }
            markAndPost(dragEv)
            guard await sleepMs(12) else { return false }
        }

        // Hold over the drop target briefly so Finder highlights destination folders.
        guard await sleepMs(90) else { return false }
        guard let up = CGEvent(mouseEventSource: src, mouseType: .leftMouseUp, mouseCursorPosition: end, mouseButton: .left) else {
            return false
        }
        up.setIntegerValueField(.mouseEventClickState, value: 1)
        held = false
        markAndPost(up)
        return true
    }
}

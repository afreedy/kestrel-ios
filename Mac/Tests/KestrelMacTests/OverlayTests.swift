import AppKit
import Carbon
import Foundation
import Testing
@testable import KestrelMac

@Suite struct OverlayGeometryTests {
    @Test func respectsMenuBarAndNotch() {
        // 1512x982 notched MacBook display: menu bar 37pt, notch 38pt.
        let notched = DisplayFrame(
            id: "built-in",
            frame: CGRect(x: 0, y: 0, width: 1512, height: 982),
            visibleFrame: CGRect(x: 0, y: 65, width: 1512, height: 880), // maxY = 945
            safeAreaTop: 38 // frame.maxY - 38 = 944
        )
        let size = CGSize(width: 344, height: 60)
        let origin = OverlayPlacement.defaultOrigin(in: notched, size: size, topMargin: 10)
        // safeTopY = min(945, 944) = 944 -> top edge at 934 -> origin.y = 874.
        #expect(origin == CGPoint(x: 584, y: 874))
        #expect(origin.y + size.height <= notched.safeTopY)
    }

    @Test func clampsDraggedOriginInsideSafeArea() {
        let display = DisplayFrame(
            id: "main",
            frame: CGRect(x: 0, y: 0, width: 1440, height: 900),
            visibleFrame: CGRect(x: 0, y: 50, width: 1440, height: 825), // maxY = 875
            safeAreaTop: 32 // frame.maxY - 32 = 868
        )
        let size = CGSize(width: 344, height: 60)
        // Dragged above notch and off right edge.
        let clamped = OverlayPlacement.clamp(origin: CGPoint(x: 1400, y: 890), size: size, in: display, margin: 8)
        #expect(clamped == CGPoint(x: 1088, y: 800))

        // Dragged below Dock and off left edge.
        let clampedLow = OverlayPlacement.clamp(origin: CGPoint(x: -50, y: 10), size: size, in: display, margin: 8)
        #expect(clampedLow == CGPoint(x: 8, y: 58))
    }

    @Test func preservesPositionPerDisplayAndKeepsTopPinnedWhenGrowing() {
        let suite = "kestrel.test.placement.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let leftDisplay = DisplayFrame(
            id: "disp-A",
            frame: CGRect(x: 0, y: 0, width: 1440, height: 900),
            visibleFrame: CGRect(x: 0, y: 40, width: 1440, height: 835),
            safeAreaTop: 0
        )
        let rightDisplay = DisplayFrame(
            id: "disp-B",
            frame: CGRect(x: 1440, y: 0, width: 1920, height: 1080),
            visibleFrame: CGRect(x: 1440, y: 40, width: 1920, height: 1015),
            safeAreaTop: 0
        )

        let compact = CGSize(width: 344, height: 60)
        let dragged = CGPoint(x: 120, y: 760) // top edge = 820, midX = 292
        OverlayPlacement.save(origin: dragged, size: compact, in: leftDisplay, defaults: defaults)

        // Growing vertically keeps top edge pinned at 820.
        let grown = CGSize(width: 376, height: 150)
        let restored = OverlayPlacement.restoredOrigin(for: grown, in: leftDisplay, defaults: defaults)
        #expect(restored.y + grown.height == 820)
        #expect(restored == CGPoint(x: 104, y: 670))

        // Second display still uses its own default top-center.
        let rightDefault = OverlayPlacement.restoredOrigin(for: compact, in: rightDisplay, defaults: defaults)
        #expect(rightDefault == OverlayPlacement.defaultOrigin(in: rightDisplay, size: compact))
    }

    @Test func convertsMultiDisplayCGPointsToAppKit() {
        // Primary display 1440x900 at CG (0, 0), AppKit (0, 0, 1440, 900).
        let primaryH: CGFloat = 900
        let primary = DisplayFrame(id: "p", frame: CGRect(x: 0, y: 0, width: 1440, height: 900), visibleFrame: CGRect(x: 0, y: 0, width: 1440, height: 875), safeAreaTop: 0)
        // Secondary display to the right, top-aligned: CG (1440, 0, 1920, 1080) -> AppKit (1440, -180, 1920, 1080).
        let right = DisplayFrame(id: "r", frame: CGRect(x: 1440, y: -180, width: 1920, height: 1080), visibleFrame: CGRect(x: 1440, y: -180, width: 1920, height: 1055), safeAreaTop: 0)
        // Secondary display above primary: CG (0, -1080, 1920, 1080) -> AppKit (0, 900, 1920, 1080).
        let above = DisplayFrame(id: "a", frame: CGRect(x: 0, y: 900, width: 1920, height: 1080), visibleFrame: CGRect(x: 0, y: 900, width: 1920, height: 1055), safeAreaTop: 0)

        let displays = [primary, right, above]

        // Primary top-left -> AppKit (0, 900)
        #expect(DisplayCoordinates.appKitPoint(fromCGTopLeft: CGPoint(x: 100, y: 50), primaryHeight: primaryH) == CGPoint(x: 100, y: 850))
        // Right display lower point (cgY = 1000 > primaryH) -> AppKit y = -100
        let rightCG = CGPoint(x: 2000, y: 1000)
        #expect(DisplayCoordinates.appKitPoint(fromCGTopLeft: rightCG, primaryHeight: primaryH) == CGPoint(x: 2000, y: -100))
        #expect(DisplayCoordinates.display(containingCGPoint: rightCG, displays: displays, primaryHeight: primaryH)?.id == "r")

        // Above display (negative cgY = -500) -> AppKit y = 1400
        let aboveCG = CGPoint(x: 500, y: -500)
        #expect(DisplayCoordinates.appKitPoint(fromCGTopLeft: aboveCG, primaryHeight: primaryH) == CGPoint(x: 500, y: 1400))
        #expect(DisplayCoordinates.display(containingCGPoint: aboveCG, displays: displays, primaryHeight: primaryH)?.id == "a")

        // Round trip
        let back = DisplayCoordinates.cgTopLeftPoint(fromAppKit: DisplayCoordinates.appKitPoint(fromCGTopLeft: aboveCG, primaryHeight: primaryH), primaryHeight: primaryH)
        #expect(back == aboveCG)
    }
}

@Suite struct OverlayHotKeyTests {
    @Test func defaultShortcutIsControlOptionK() {
        #expect(HotKeySpec.default.displayString == "⌃⌥K")
        #expect(HotKeySpec.default.validationError == nil)
        #expect(HotKeySpec.default.keyCode == UInt32(kVK_ANSI_K))
        #expect(HotKeySpec.default.carbonModifiers == UInt32(controlKey | optionKey))
    }

    @Test func parsesWordsAndSymbols() {
        #expect(HotKeySpec.parse("ctrl+opt+k") == HotKeySpec.default)
        #expect(HotKeySpec.parse("⌃⌥K") == HotKeySpec.default)
        #expect(HotKeySpec.parse("cmd+shift+space")?.displayString == "⇧⌘Space")
        #expect(HotKeySpec.parse("f12")?.validationError == nil)
        #expect(HotKeySpec.parse("") == nil)
        #expect(HotKeySpec.parse("notamod+k") == nil)
    }

    @Test func refusesUnsafeShortcuts() {
        // Bare letter without main modifier
        let bareK = HotKeySpec(keyCode: UInt32(kVK_ANSI_K), carbonModifiers: 0)
        #expect(bareK.validationError != nil)
        // Shift-only letter
        let shiftK = HotKeySpec(keyCode: UInt32(kVK_ANSI_K), carbonModifiers: UInt32(shiftKey))
        #expect(shiftK.validationError != nil)
        // Bare Escape
        let bareEsc = HotKeySpec(keyCode: UInt32(kVK_Escape), carbonModifiers: 0)
        #expect(bareEsc.validationError != nil)
        // System Cmd+Q and Cmd+Space
        #expect(HotKeySpec.parse("cmd+q")?.validationError != nil)
        #expect(HotKeySpec.parse("cmd+space")?.validationError != nil)
        // Valid Control+Shift+K
        #expect(HotKeySpec.parse("ctrl+shift+k")?.validationError == nil)
    }

    @Test @MainActor func managerKeepsOldShortcutOnRefusal() {
        let suite = "kestrel.test.hotkey.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let manager = HotKeyManager(defaults: defaults)
        #expect(manager.current == .default)
        let bad = HotKeySpec(keyCode: UInt32(kVK_ANSI_A), carbonModifiers: 0)
        let result = manager.update(to: bad)
        if case .refused(let message) = result {
            #expect(message.contains("⌃⌥K"))
        } else {
            Issue.record("Expected refusal for bare A key")
        }
        #expect(manager.current == .default)
    }
}

@Suite struct OverlayTakeOverTests {
    @Test func escapeTwiceWithinOneSecondEndsCall() {
        var detector = TakeOverDetector()
        #expect(detector.handle(.keyDown(keyCode: UInt16(kVK_Escape), isRepeat: false, userData: 0), at: 10.0, phase: .listening) == .none)
        // Autorepeat should not count as a second press.
        #expect(detector.handle(.keyDown(keyCode: UInt16(kVK_Escape), isRepeat: true, userData: 0), at: 10.2, phase: .listening) == .none)
        // Second press within 1.0s ends call.
        #expect(detector.handle(.keyDown(keyCode: UInt16(kVK_Escape), isRepeat: false, userData: 0), at: 10.7, phase: .acting) == .endCall)

        // Presses more than 1.0s apart do not end call.
        #expect(detector.handle(.keyDown(keyCode: UInt16(kVK_Escape), isRepeat: false, userData: 0), at: 20.0, phase: .listening) == .none)
        #expect(detector.handle(.keyDown(keyCode: UInt16(kVK_Escape), isRepeat: false, userData: 0), at: 21.15, phase: .listening) == .none)
        // A quick follow-up after the second one does end call.
        #expect(detector.handle(.keyDown(keyCode: UInt16(kVK_Escape), isRepeat: false, userData: 0), at: 21.6, phase: .listening) == .endCall)
    }

    @Test func ignoresKestrelMarkedEvents() {
        var detector = TakeOverDetector()
        #expect(detector.handle(.keyDown(keyCode: UInt16(kVK_Escape), isRepeat: false, userData: kestrelEventMark), at: 1.0, phase: .acting) == .none)
        #expect(detector.handle(.keyDown(keyCode: UInt16(kVK_Escape), isRepeat: false, userData: kestrelEventMark), at: 1.2, phase: .acting) == .none)
        #expect(detector.handle(.mouseClick(userData: kestrelEventMark), at: 1.3, phase: .acting) == .none)
        #expect(detector.handle(.mouseMoved(CGPoint(x: 0, y: 0), userData: kestrelEventMark), at: 1.4, phase: .acting) == .none)
        #expect(detector.handle(.mouseMoved(CGPoint(x: 200, y: 200), userData: kestrelEventMark), at: 1.5, phase: .acting) == .none)
    }

    @Test func physicalTypingNeverPauses() {
        var detector = TakeOverDetector()
        for code in [UInt16(kVK_ANSI_H), UInt16(kVK_ANSI_I), UInt16(kVK_Return), UInt16(kVK_Space)] {
            #expect(detector.handle(.keyDown(keyCode: code, isRepeat: false, userData: 0), at: 5.0, phase: .acting) == .none)
        }
    }

    @Test func deliberateMouseMoveAndClickDuringActingPause() {
        var detector = TakeOverDetector()

        // Small jitter (<40pt) does not pause.
        #expect(detector.handle(.mouseMoved(CGPoint(x: 100, y: 100), userData: 0), at: 1.0, phase: .acting) == .none)
        #expect(detector.handle(.mouseMoved(CGPoint(x: 120, y: 110), userData: 0), at: 1.1, phase: .acting) == .none)

        // Slow drift >0.3s apart resets the window and does not pause.
        #expect(detector.handle(.mouseMoved(CGPoint(x: 145, y: 110), userData: 0), at: 1.5, phase: .acting) == .none)

        // Deliberate move (>40pt within 0.3s) during .acting pauses.
        #expect(detector.handle(.mouseMoved(CGPoint(x: 200, y: 110), userData: 0), at: 1.65, phase: .acting) == .pauseTakeOver)

        // Moving the mouse while NOT acting (e.g. listening) never pauses.
        #expect(detector.handle(.mouseMoved(CGPoint(x: 200, y: 110), userData: 0), at: 2.0, phase: .listening) == .none)
        #expect(detector.handle(.mouseMoved(CGPoint(x: 400, y: 110), userData: 0), at: 2.05, phase: .listening) == .none)

        // Physical click during .acting pauses immediately, but not during .listening.
        #expect(detector.handle(.mouseClick(userData: 0), at: 3.0, phase: .listening) == .none)
        #expect(detector.handle(.mouseClick(userData: 0), at: 3.1, phase: .acting) == .pauseTakeOver)

        // Physical click on the overlay's own buttons during .acting does not trigger take-over.
        #expect(detector.handle(.mouseClick(userData: 0, onOverlay: true), at: 3.2, phase: .acting) == .none)
    }
}

@Suite struct OverlayFixesAndAskTests {
    @Test func parsesLaunchOptionsForAskAndShowInCaptures() {
        let opts = LaunchOptions.parse(["Kestrel", "--show-in-captures", "--ask", "Open Notes"])
        #expect(opts.showInCaptures == true)
        #expect(opts.askText == "Open Notes")
        #expect(opts.demo == false)

        let eq = LaunchOptions.parse(["Kestrel", "--demo", "--ask=Check weather", "--demo-phase=long-reply"])
        #expect(eq.demo == true)
        #expect(eq.askText == "Check weather")
        #expect(eq.demoPhase == "long-reply")
    }

    @Test @MainActor func showInCapturesOverrideDoesNotPersistToDefaults() {
        let suite = "kestrel.test.captures.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let state = CallState()
        let withOverride = OverlayController(
            state: state,
            defaults: defaults,
            showInCapturesOverride: true,
            onToggleMute: {},
            onTogglePause: {},
            onEnd: {},
            onSendDraft: { _ in }
        )
        #expect(withOverride.panel.sharingType == .readOnly)
        #expect(defaults.object(forKey: "showInCaptures") == nil)

        let withoutOverride = OverlayController(
            state: state,
            defaults: defaults,
            showInCapturesOverride: false,
            onToggleMute: {},
            onTogglePause: {},
            onEnd: {},
            onSendDraft: { _ in }
        )
        #expect(withoutOverride.panel.sharingType == .none)
    }

    @Test @MainActor func silentVoiceDisablesSpeechWithoutChangingSpeakDefault() {
        let suite = "kestrel.test.silent.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: "speak")

        let voice = SilentVoice()
        #expect(voice.enabled == false)
        voice.enabled = true
        #expect(voice.enabled == false)
        voice.say("Hello")
        #expect(voice.isSpeaking == false)
        #expect(defaults.bool(forKey: "speak") == true)
    }

    @Test @MainActor func askSessionLogsChangesAndQuitsWhenRequestEnds() {
        var lines = [String]()
        var exitCode: Int32?
        let session = AskSession(
            prompt: "What is on screen?",
            output: { lines.append($0) },
            onFinish: { exitCode = $0 }
        )

        session.observe(phase: .starting, step: "", reply: "")
        session.observe(phase: .listening, step: "", reply: "")
        #expect(exitCode == nil)

        session.markSent()
        session.observe(phase: .thinking, step: "Looking at the screen", reply: "")
        session.observe(phase: .acting, step: "Click Notes", reply: "")
        session.observe(phase: .acting, step: "Click Notes", reply: "") // deduplicated
        session.observe(phase: .listening, step: "", reply: "Notes is open.")

        #expect(exitCode == 0)
        #expect(lines == [
            "phase: starting",
            "phase: listening",
            "step: Looking at the screen",
            "phase: thinking",
            "step: Click Notes",
            "phase: acting",
            "reply: Notes is open.",
            "phase: listening",
        ])
    }

    @Test @MainActor func askSessionExitsNonZeroOnFailure() {
        var lines = [String]()
        var exitCode: Int32?
        let session = AskSession(
            prompt: "Open Notes",
            output: { lines.append($0) },
            onFinish: { exitCode = $0 }
        )

        session.observe(phase: .starting, step: "", reply: "")
        session.observe(phase: .failed("Microphone access is off."), step: "", reply: "Microphone access is off.")

        #expect(exitCode == 1)
        #expect(lines.contains("phase: failed: Microphone access is off."))
    }

    @Test @MainActor func hotKeyManagerKeepsOldShortcutWhenOSRefusesNewOne() {
        let suite = "kestrel.test.hotkey.refuse.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        var releasedCount = 0
        var activeKeys = Set<UInt32>()
        let refusedKey = UInt32(kVK_ANSI_L)

        let manager = HotKeyManager(defaults: defaults, installCarbonHandler: false) { keyCode, _, _ in
            if keyCode == refusedKey { return nil }
            activeKeys.insert(keyCode)
            return HotKeyToken {
                releasedCount += 1
                activeKeys.remove(keyCode)
            }
        }

        #expect(manager.registerCurrent() == true)
        #expect(manager.current == .default)
        #expect(activeKeys.contains(UInt32(kVK_ANSI_K)))

        // Simulate OS refusing Ctrl+Opt+L.
        let refused = HotKeySpec(keyCode: refusedKey, carbonModifiers: UInt32(controlKey | optionKey))
        let result = manager.update(to: refused)
        if case .refused(let reason) = result {
            #expect(reason.contains("⌃⌥K"))
        } else {
            Issue.record("Expected OS refusal for refusedKey")
        }
        #expect(manager.current == .default)
        #expect(activeKeys.contains(UInt32(kVK_ANSI_K)))
        #expect(releasedCount == 0)

        // Simulate recording mode cancelled / refused restores the old shortcut.
        manager.beginRecording()
        #expect(manager.isRegistered == false)
        _ = manager.update(to: refused)
        #expect(manager.isRegistered == true)
        #expect(manager.current == .default)
        #expect(HotKeySpec.load(from: defaults) == .default)
    }

    @Test @MainActor func fakeCallPreservesMutedStateOnStart() async {
        let state = CallState()
        state.muted = true
        let call = FakeCall(state: state, pinnedPhase: "listening")
        await call.start()
        #expect(state.muted == true)
        call.hangUp()
    }
}

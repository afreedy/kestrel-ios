import os
import AppKit
import CoreGraphics
import CoreText
import Foundation
import Testing
@testable import KestrelMac

@Suite struct AppListTests {
    @Test func readsOnceAndNoticesWhatMovedOrArrived() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("kestrel-apps-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let old = folder.appendingPathComponent("Notes.app"), new = folder.appendingPathComponent("Moved.app")
        try Data().write(to: old)
        let reads = OSAllocatedUnfairLock(initialState: 0)
        let apps = MacApps {
            reads.withLock { $0 += 1 }
            return FileManager.default.fileExists(atPath: old.path) ? [("notes", old)] : [("notes", new)]
        }
        #expect(apps.find("notes") == old && apps.find("notes") == old)
        #expect(apps.find("nothing") == nil && apps.find("nothing") == nil)
        #expect(reads.withLock { $0 } == 1)
        try FileManager.default.moveItem(at: old, to: new)
        #expect(apps.find("notes") == new && reads.withLock { $0 } == 2)
        #expect(MacApps.shared.find(MacApps.plain("TextEdit.app"))?.lastPathComponent == "TextEdit.app")
    }
}

@Suite struct HandsFinderTests {
    @Test func doesNotHideMenuBarOrTabs() {
        let items = [
            ScreenItem(words: "File", box: CGRect(x: 0.04, y: 0.005, width: 0.03, height: 0.02), control: true),
            ScreenItem(words: "Docs Tab", box: CGRect(x: 0.15, y: 0.03, width: 0.10, height: 0.025), control: true),
        ]
        #expect(MacFinder.find("File", in: items) == .one(items[0]))
        #expect(MacFinder.find("Docs Tab", in: items) == .one(items[1]))
        #expect(MacFinder.shows("File", in: items))
    }

    @Test func matchOrderExactAlikePrefix() {
        let exact = ScreenItem(words: "Save", box: CGRect(x: 0.1, y: 0.2, width: 0.05, height: 0.03), control: true)
        let prefix = ScreenItem(words: "Save As", box: CGRect(x: 0.2, y: 0.2, width: 0.07, height: 0.03), control: true)
        #expect(MacFinder.find("Save", in: [prefix, exact]) == .one(exact))

        // Look-alike: 0 vs O, 1 vs l, 5 vs S.
        let alikeItem = ScreenItem(words: "5ave Flle", box: CGRect(x: 0.3, y: 0.3, width: 0.08, height: 0.03))
        #expect(MacFinder.find("Save File", in: [alikeItem]) == .one(alikeItem))

        // Prefix >= 60% on a word boundary matches, < 60% or mid-word does not.
        let exportPDF = ScreenItem(words: "Export as PDF", box: CGRect(x: 0.3, y: 0.4, width: 0.12, height: 0.03), control: true)
        #expect(MacFinder.find("Export as", in: [exportPDF]) == .one(exportPDF))
        #expect(MacFinder.find("Export", in: [exportPDF]) == .none)

        let playlists = ScreenItem(words: "Playlists", box: CGRect(x: 0.3, y: 0.5, width: 0.08, height: 0.03))
        #expect(MacFinder.find("Play", in: [playlists]) == .none)
    }

    @Test func prefersControlsAndDedupesSameThing() {
        let ctrl = ScreenItem(words: "Submit", box: CGRect(x: 0.40, y: 0.50, width: 0.08, height: 0.04), control: true)
        let ocr = ScreenItem(words: "Submit", box: CGRect(x: 0.41, y: 0.51, width: 0.06, height: 0.02), control: false)
        let merged = MacFinder.merge(controls: [ctrl], ocr: [ocr])
        #expect(merged.count == 1)
        #expect(merged[0].control == true)
        #expect(MacFinder.find("Submit", in: [ocr, ctrl]) == .one(ctrl))

        // Adjacent static <label> next to an <input> prefers the interactive control.
        let label = ScreenItem(words: "Test Note", box: CGRect(x: 0.04, y: 0.24, width: 0.05, height: 0.02), control: false)
        let input = ScreenItem(words: "Test Note", box: CGRect(x: 0.16, y: 0.24, width: 0.15, height: 0.03), control: true)
        #expect(MacFinder.find("Test Note", in: [label, input]) == .one(input))
    }

    @Test func disambiguatesWithAtOrReturnsSeveralWithLocations() {
        let a = ScreenItem(words: "Close", box: CGRect(x: 0.05, y: 0.10, width: 0.06, height: 0.03), control: true)
        let b = ScreenItem(words: "Close", box: CGRect(x: 0.85, y: 0.85, width: 0.06, height: 0.03), control: true)
        let ambiguous = MacFinder.find("Close", in: [a, b])
        guard case .several(let list) = ambiguous else {
            Issue.record("Expected .several")
            return
        }
        #expect(list.count == 2)
        let msg = MacFinder.describeMultiple("Close", matches: list)
        #expect(msg.contains("2"))
        #expect(msg.contains("top left"))
        #expect(msg.contains("bottom right"))

        #expect(MacFinder.find("Close", in: [a, b], near: CGPoint(x: 0.87, y: 0.86)) == .one(b))
        // Midpoint between both is still ambiguous — never guess.
        if case .several = MacFinder.find("Close", in: [a, b], near: CGPoint(x: 0.45, y: 0.47)) {} else {
            Issue.record("Expected midpoint to stay ambiguous")
        }
    }

    @Test func symbolLabelsAndMultilingualShows() {
        let times = ScreenItem(words: "×", box: CGRect(x: 0.5, y: 0.5, width: 0.04, height: 0.04), control: true)
        let minus = ScreenItem(words: "−", box: CGRect(x: 0.6, y: 0.5, width: 0.04, height: 0.04), control: true)
        #expect(MacFinder.find("×", in: [times, minus]) == .one(times))
        #expect(MacFinder.find("*", in: [times, minus]) == .one(times))
        #expect(MacFinder.find("-", in: [times, minus]) == .one(minus))

        let mixed = ScreenItem(words: "Hello 🚀 你好世界", box: CGRect(x: 0.2, y: 0.3, width: 0.3, height: 0.05))
        #expect(MacFinder.shows("Hello", in: [mixed]))
        #expect(MacFinder.shows("你好", in: [mixed]))
        #expect(MacFinder.shows("🚀", in: [mixed]))
        #expect(!MacFinder.shows("Hel", in: [mixed]))
    }

    @Test func menuTitleMatchingIgnoresCaseAndEllipsis() {
        #expect(MacFinder.menuMatches("export as pdf...", "Export as PDF…"))
        #expect(MacFinder.menuMatches("Export as PDF…", "export as pdf..."))
        #expect(MacFinder.menuMatches("  format ", "Format"))
        #expect(!MacFinder.menuMatches("Save", "Save As…"))
    }

    @Test func matchesThousandsFormattedNumbersAndNamedOperatorControls() {
        let display = ScreenItem(words: "1,363", box: CGRect(x: 0.5, y: 0.3, width: 0.1, height: 0.04))
        #expect(MacFinder.shows("1363", in: [display]))
        #expect(MacFinder.shows("1,363", in: [display]))
        // Commas followed by spaces or between words still separate tokens.
        #expect(MacFinder.plain("1, 2, 3") == "1 2 3")
        #expect(MacFinder.plain("foo,bar") == "foo bar")

        let multiply = ScreenItem(words: "Multiply", box: CGRect(x: 0.6, y: 0.4, width: 0.04, height: 0.04), control: true)
        let equals = ScreenItem(words: "Equals", box: CGRect(x: 0.6, y: 0.5, width: 0.04, height: 0.04), control: true)
        let staticMultiply = ScreenItem(words: "Multiply", box: CGRect(x: 0.2, y: 0.2, width: 0.08, height: 0.03), control: false)
        #expect(MacFinder.find("×", in: [multiply, equals]) == .one(multiply))
        #expect(MacFinder.find("*", in: [multiply, equals]) == .one(multiply))
        #expect(MacFinder.find("=", in: [multiply, equals]) == .one(equals))
        // Non-control text "Multiply" should not be matched by symbol fallback.
        #expect(MacFinder.find("×", in: [staticMultiply]) == .none)
    }
}

@Suite struct HandsKeysTests {
    @Test func parsesChordsAndSpecialKeys() {
        let layout = MacKeys.LayoutMap.usFallback
        let cmdShiftN = try? MacKeys.parse("cmd+shift+n", layout: layout).get()
        #expect(cmdShiftN?.keyCode == 45)
        #expect(cmdShiftN?.flags == [.maskCommand, .maskShift])

        #expect((try? MacKeys.parse("esc", layout: layout).get())?.keyCode == 53)
        #expect((try? MacKeys.parse("return", layout: layout).get())?.keyCode == 36)
        #expect((try? MacKeys.parse("tab", layout: layout).get())?.keyCode == 48)
        #expect((try? MacKeys.parse("space", layout: layout).get())?.keyCode == 49)
        #expect((try? MacKeys.parse("delete", layout: layout).get())?.keyCode == 51)
        #expect((try? MacKeys.parse("up", layout: layout).get())?.keyCode == 126)
        #expect((try? MacKeys.parse("f12", layout: layout).get())?.keyCode == 111)

        // Literal "+" in "cmd++" adds shift on US layout.
        let zoomIn = try? MacKeys.parse("cmd++", layout: layout).get()
        #expect(zoomIn?.keyCode == 24)
        #expect(zoomIn?.flags.contains(.maskCommand) == true)
        #expect(zoomIn?.flags.contains(.maskShift) == true)
    }

    @Test func refusesUnknownKeysAndBareModifiers() {
        let layout = MacKeys.LayoutMap.usFallback
        for bad in ["", "cmd", "cmd+shift", "cmd+foobar", "banana", "ctrl+wat+a"] {
            if case .success = MacKeys.parse(bad, layout: layout) {
                Issue.record("Expected failure for \(bad)")
            }
        }
    }

    @Test @MainActor func currentKeyboardLayoutMapsLettersDigitsPunctuation() {
        let layout = MacKeys.LayoutMap.current()
        for ch in ["a", "z", "0", "9", "-", "="] {
            if case .failure(let err) = MacKeys.parse(ch, layout: layout) {
                Issue.record("Failed to map \(ch): \(err.why)")
            }
        }
    }
}

@Suite struct HandsScreenAndUnicodeTests {
    @Test func handlesNegativeOriginDisplaysAndRetinaFractions() {
        let leftDisplay = MacScreen.DisplayInfo(id: 2, bounds: CGRect(x: -1920, y: -200, width: 1920, height: 1080), scale: 2)
        let mainDisplay = MacScreen.DisplayInfo(id: 1, bounds: CGRect(x: 0, y: 0, width: 1440, height: 900), scale: 2)

        let windowOnLeft = CGRect(x: -1500, y: 0, width: 800, height: 600)
        #expect(MacScreen.chooseDisplay(for: windowOnLeft, fallbackPoint: nil, displays: [mainDisplay, leftDisplay]) == leftDisplay)

        let axButton = CGRect(x: -960, y: 340, width: 192, height: 54)
        let frac = MacScreen.toFraction(axButton, on: leftDisplay.bounds)
        #expect(frac != nil)
        if let frac {
            #expect(abs(frac.minX - 0.5) < 0.0001)
            #expect(abs(frac.minY - 0.5) < 0.0001)
            #expect(abs(frac.width - 0.1) < 0.0001)
            #expect(abs(frac.height - 0.05) < 0.0001)
            let roundTrip = MacScreen.toGlobal(CGPoint(x: frac.minX, y: frac.minY), on: leftDisplay.bounds)
            #expect(abs(roundTrip.x - (-960)) < 0.01)
            #expect(abs(roundTrip.y - 340) < 0.01)
        }

        // Offscreen and zero-size nodes are rejected.
        #expect(MacScreen.toFraction(CGRect(x: 100, y: 100, width: 50, height: 50), on: leftDisplay.bounds) == nil)
        #expect(MacScreen.toFraction(CGRect(x: -500, y: 100, width: 0, height: 20), on: leftDisplay.bounds) == nil)
    }

    @Test func clipsAXNodesToEnclosingWindowAndScrollArea() {
        let winClip = CGRect(x: 160, y: 140, width: 860, height: 480)
        // Finder column scrolled off the right edge of the window (even though on the display).
        let scrolledOff = CGRect(x: 1260, y: 245, width: 132, height: 22)
        #expect(MacAX.clipFrame(scrolledOff, to: winClip) == nil)

        // Small button barely peeking (3 px inside clip) is rejected.
        let peeking = CGRect(x: 1017, y: 245, width: 80, height: 24)
        #expect(MacAX.clipFrame(peeking, to: winClip) == nil)

        // Visible button inside window keeps its frame.
        let inside = CGRect(x: 220, y: 245, width: 100, height: 24)
        #expect(MacAX.clipFrame(inside, to: winClip) == inside)

        // Tall scrollable text area is clipped to the visible viewport so its midpoint stays inside.
        let tallDoc = CGRect(x: 180, y: 160, width: 500, height: 3000)
        let clipped = MacAX.clipFrame(tallDoc, to: winClip)
        #expect(clipped == CGRect(x: 180, y: 160, width: 500, height: 460))
    }

    /// Apple's precise reader finds nothing in a virtual Mac, such as the ones GitHub runs checks on.
    static let realMac: Bool = {
        var virtual: Int32 = 0, size = MemoryLayout<Int32>.size
        return sysctlbyname("kern.hv_vmm_present", &virtual, &size, nil, 0) != 0 || virtual == 0
    }()

    @Test(.enabled(if: realMac, "needs a real Mac")) func accurateOCRReadsTextPromptlyWithoutStalling() {
        let width = 400, height = 120
        let cs = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            Issue.record("Failed to create CGContext")
            return
        }
        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let attr = NSAttributedString(
            string: "Kestrel 1363",
            attributes: [.font: NSFont.systemFont(ofSize: 36, weight: .bold), .foregroundColor: NSColor.black]
        )
        let line = CTLineCreateWithAttributedString(attr)
        ctx.textPosition = CGPoint(x: 24, y: 45)
        CTLineDraw(line, ctx)
        guard let img = ctx.makeImage() else {
            Issue.record("Failed to create CGImage")
            return
        }
        // The first read on a Mac also prepares the reader, which can take half a minute.
        _ = MacScreen.readTextAccurate(img)
        let t0 = ProcessInfo.processInfo.systemUptime
        let items = MacScreen.readTextAccurate(img)
        let elapsed = ProcessInfo.processInfo.systemUptime - t0
        #expect(MacFinder.shows("Kestrel 1363", in: items))
        #expect(elapsed < 2.0)
    }

    @Test func unicodeChunksKeepSurrogatePairsIntact() {
        let sample = "Hello 🌍🚀👨‍👩‍👧‍👦 你好世界!"
        let chunks = MacEvents.unicodeChunks(sample, maxUTF16: 8)
        let rebuilt = chunks.map { String(utf16CodeUnits: $0, count: $0.count) }.joined()
        #expect(rebuilt == sample)
        for chunk in chunks {
            #expect(chunk.count <= 20)
            // Every chunk must decode cleanly without dangling surrogates.
            #expect(String(utf16CodeUnits: chunk, count: chunk.count).utf16.count == chunk.count)
        }
    }

    @Test func detectsSecureFieldsByRoleSubroleOrDescription() {
        #expect(MacAX.isSecureRole(role: "AXSecureTextField", subrole: nil, roleDescription: nil))
        #expect(MacAX.isSecureRole(role: "AXTextField", subrole: "AXSecureTextField", roleDescription: nil))
        #expect(MacAX.isSecureRole(role: "AXTextField", subrole: nil, roleDescription: "secure text field"))
        #expect(MacAX.isSecureRole(role: "AXTextField", subrole: nil, roleDescription: "Password Field"))
        #expect(!MacAX.isSecureRole(role: "AXTextField", subrole: "AXSearchField", roleDescription: "search text field"))
        #expect(!MacAX.isSecureRole(role: "AXButton", subrole: nil, roleDescription: "password button"))
    }
}

@Suite(.serialized) struct HandsEventsSafetyTests {
    @Test func everyPostedEventCarriesKestrelEventMark() async {
        let lock = NSLock()
        var captured: [(type: CGEventType, userData: Int64)] = []
        await MacEvents.withEventSink({ ev in
            lock.withLock {
                captured.append((ev.type, ev.getIntegerValueField(.eventSourceUserData)))
            }
        }) {
            MacEvents.move(to: CGPoint(x: 100, y: 100))
            _ = await MacEvents.click(at: CGPoint(x: 120, y: 120), kind: .left)
            _ = await MacEvents.click(at: CGPoint(x: 130, y: 130), kind: .right)
            _ = await MacEvents.click(at: CGPoint(x: 140, y: 140), kind: .double)
            _ = await MacEvents.pressChord(MacKeys.Chord(keyCode: 0, flags: .maskCommand))
            _ = await MacEvents.typeUnicode("Hi 🚀\n你")
            _ = await MacEvents.scroll(way: .down, far: .little, at: CGPoint(x: 200, y: 200))
            _ = await MacEvents.drag(from: CGPoint(x: 100, y: 100), to: CGPoint(x: 220, y: 100))
        }
        let events = lock.withLock { captured }
        #expect(events.count >= 30)
        #expect(events.allSatisfy { $0.userData == kestrelEventMark })
        #expect(events.contains { $0.type == .leftMouseDown })
        #expect(events.contains { $0.type == .leftMouseUp })
        #expect(events.contains { $0.type == .rightMouseDown })
        #expect(events.contains { $0.type == .rightMouseUp })
        #expect(events.contains { $0.type == .leftMouseDragged })
        #expect(events.contains { $0.type == .keyDown })
        #expect(events.contains { $0.type == .keyUp })
        #expect(events.contains { $0.type == .scrollWheel })
    }

    @Test func cancellingMidDragAlwaysReleasesMouseButton() async {
        let lock = NSLock()
        var types: [CGEventType] = []
        var marks: [Int64] = []
        let finished = await MacEvents.withEventSink({ ev in
            lock.withLock {
                types.append(ev.type)
                marks.append(ev.getIntegerValueField(.eventSourceUserData))
            }
        }) {
            let dragTask = Task {
                await MacEvents.drag(from: CGPoint(x: 100, y: 100), to: CGPoint(x: 500, y: 100))
            }
            // Wait until leftMouseDown has been posted, then cancel mid-drag.
            try? await Task.sleep(nanoseconds: 130_000_000)
            dragTask.cancel()
            return await dragTask.value
        }
        let recorded = lock.withLock { types }
        let recordedMarks = lock.withLock { marks }
        #expect(finished == false)
        #expect(recorded.contains(.leftMouseDown))
        #expect(recorded.last == .leftMouseUp)
        #expect(recordedMarks.allSatisfy { $0 == kestrelEventMark })
    }

    /// Calculator ignored "47*29=" sent as text without its keys.
    @Test func shortTextOutsideAFieldPressesRealKeys() async throws {
        let layout = MacKeys.LayoutMap(chars: [
            "4": .init(keyCode: 21, flags: []), "7": .init(keyCode: 26, flags: []),
            "*": .init(keyCode: 28, flags: .maskShift), "=": .init(keyCode: 24, flags: []),
        ])
        let keys = try #require(MacEvents.keys(for: "47*=", layout: layout))
        #expect(keys.map(\.chord.keyCode) == [21, 26, 28, 24])
        #expect(MacEvents.keys(for: "4a", layout: layout) == nil)
        #expect(MacEvents.keys(for: "4\n7", layout: layout) == nil)
        #expect(MacEvents.keys(for: "你", layout: layout) == nil)
        let lock = NSLock()
        var codes = [Int64](), marked = true, shifted = [Bool]()
        let sent = await MacEvents.withEventSink({ event in
            lock.withLock {
                marked = marked && event.getIntegerValueField(.eventSourceUserData) == kestrelEventMark
                guard event.type == .keyDown else { return }
                codes.append(event.getIntegerValueField(.keyboardEventKeycode))
                shifted.append(event.flags.contains(.maskShift))
            }
        }) { await MacEvents.pressKeys(keys) }
        #expect(sent)
        #expect(marked)
        #expect(codes == [21, 26, 28, 24])
        #expect(shifted == [false, false, true, false])
    }

    /// A new copy of the app once made a request wait 30 seconds for the first precise read.
    @Test func nobodyWaitsForTheFirstPreciseRead() async throws {
        let gate = DispatchSemaphore(value: 0)
        let precise = PreciseText { _, _ in
            gate.wait()
            gate.signal()
            return [ScreenItem(words: "Ready", box: .zero)]
        }
        let context = try #require(CGContext(data: nil, width: 4, height: 4, bitsPerComponent: 8, bytesPerRow: 0,
                                             space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let image = try #require(context.makeImage())
        let early = await precise.read(image, nonASCII: false)
        #expect(early == nil)
        gate.signal()
        for _ in 0..<200 where !precise.isReady(nonASCII: true) { try await Task.sleep(for: .milliseconds(10)) }
        let later = await precise.read(image, nonASCII: false)
        #expect(later?.first?.words == "Ready")
    }

    /// Preparing takes two seconds of processor time, so a launch does it only for a new copy of the app.
    @Test func aCopyOfTheAppIsPreparedOnce() async throws {
        let name = "kestrel-prepare-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let reads = OSAllocatedUnfairLock(initialState: 0)
        func launch(_ copy: String) async throws {
            let precise = PreciseText { _, _ in reads.withLock { $0 += 1 }; return [] }
            precise.prepare(defaults: defaults, copy: copy)
            try await Task.sleep(for: .milliseconds(200))
        }
        try await launch("one")
        #expect(reads.withLock { $0 } == 2)
        try await launch("one")
        #expect(reads.withLock { $0 } == 2)
        try await launch("two")
        #expect(reads.withLock { $0 } == 4)
    }

    @Test func stalledPreciseReadAfterWarmupDoesNotBlockTheNextAction() async throws {
        let gate = DispatchSemaphore(value: 0), hang = OSAllocatedUnfairLock(initialState: false)
        let precise = PreciseText(limit: 0.1) { _, _ in
            if hang.withLock({ $0 }) { _ = gate.wait(timeout: .now() + 2) }
            return [ScreenItem(words: "Ready", box: .zero)]
        }
        precise.warm()
        for _ in 0..<200 where !precise.isReady(nonASCII: true) { try await Task.sleep(for: .milliseconds(10)) }
        try #require(precise.isReady(nonASCII: true))
        let image = try #require(CGContext(data: nil, width: 4, height: 4, bitsPerComponent: 8, bytesPerRow: 0,
                                           space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)?.makeImage())
        hang.withLock { $0 = true }
        defer { gate.signal(); gate.signal() }
        let first = await precise.read(image, nonASCII: false)
        let next = await precise.read(image, nonASCII: false)
        #expect(first?.isEmpty == true && next?.isEmpty == true)
    }

    @Test func aHangingQuickReadHoldsNobodyUp() async throws {
        let gate = DispatchSemaphore(value: 0), hang = OSAllocatedUnfairLock(initialState: true)
        let quick = QuickText(limit: 0.1) { _ in
            if hang.withLock({ $0 }) { gate.wait() }
            return [ScreenItem(words: "Ready", box: .zero)]
        }
        let image = try #require(CGContext(data: nil, width: 4, height: 4, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                           bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)?.makeImage())
        let start = ProcessInfo.processInfo.systemUptime
        let first = await quick.read(image), second = await quick.read(image)
        #expect(first.isEmpty && second.isEmpty)
        #expect(ProcessInfo.processInfo.systemUptime - start < 1.5)
        hang.withLock { $0 = false }
        gate.signal()
        var later = [ScreenItem]()
        for _ in 0..<200 where later.isEmpty { try await Task.sleep(for: .milliseconds(10)); later = await quick.read(image) }
        #expect(later.first?.words == "Ready", "back to normal once it is through")
        // Many ordinary reads leave nothing behind that would turn it off.
        try await Task.sleep(for: .milliseconds(250))
        for _ in 0..<20 { #expect(await quick.read(image).count == 1) }
    }
}

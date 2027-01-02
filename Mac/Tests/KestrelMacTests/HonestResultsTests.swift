import CoreGraphics
import Foundation
import Testing
@testable import KestrelMac

/// Rewriting a selection often only takes words away, so nothing in the field is new.
@Test func aShorterSelectionCountsAsTyped() {
    #expect(StepVerify.verifyTyping(before: "It was a very good day.", typed: "good", after: "It was a good day.", replace: false) == .verified)
    #expect(StepVerify.verifyTyping(before: "We met on Friday at noon to talk.", typed: "We met Friday.", after: "We met Friday.", replace: false) == .verified)
}

@Suite struct HonestResultsTests {
    private func item(_ words: String, x: Double = 0.2, y: Double = 0.3, control: Bool = false, on: Bool? = nil, picked: Bool = false) -> ScreenItem {
        ScreenItem(words: words, box: CGRect(x: x, y: y, width: 0.2, height: 0.04), control: control, on: on, picked: picked)
    }

    // MARK: Item 6 — Count typed text only if it is NEW

    @Test func typingAlreadyPresentTextDoesNotClaimDid() {
        // Old MacBody returned .did whenever `val.contains(text)`.
        #expect(StepVerify.verifyTyping(before: "hello", typed: "hello", after: "hello", replace: false) == .unchecked)
        #expect(StepVerify.verifyTyping(before: "buy milk today", typed: "milk", after: "buy milk today", replace: false) == .unchecked)
        // Whitespace-only normalization on existing text is also stale, not verified.
        #expect(StepVerify.verifyTyping(before: "hello   ", typed: "world", after: "hello", replace: false) == .unchecked)
    }

    @Test func repeatedTextInsertionAndSelectionsVerifyAsNew() {
        // Repeated text newly appended.
        #expect(StepVerify.verifyTyping(before: "hello", typed: "hello", after: "hellohello", replace: false) == .verified)
        #expect(StepVerify.verifyTyping(before: "hello ", typed: "hello", after: "hello hello", replace: false) == .verified)
        // Inserted between existing text (including cyclic overlap "ab" + "ba" -> "abab").
        #expect(StepVerify.verifyTyping(before: "foo bar", typed: "baz ", after: "foo baz bar", replace: false) == .verified)
        #expect(StepVerify.verifyTyping(before: "ab", typed: "ba", after: "abab", replace: false) == .verified)
        #expect(StepVerify.verifyTyping(before: "hello", typed: "hello", after: "hehellollo", replace: false) == .verified)
        // Selection replacement (whole field selected, e.g. address bar).
        #expect(StepVerify.verifyTyping(before: "https://example.com", typed: "example", after: "example", replace: false) == .verified)
        #expect(StepVerify.verifyTyping(before: "hello world", typed: "hello", after: "hello", replace: false) == .verified)
        // Partial selection overlapping typed text.
        #expect(StepVerify.verifyTyping(before: "hello world", typed: "worldwide", after: "hello worldwide", replace: false) == .verified)
        #expect(StepVerify.verifyTyping(before: "foo bar foo", typed: "foo", after: "foo foo", replace: false) == .verified)
        // Placeholder replaced by typed text.
        #expect(StepVerify.verifyTyping(before: "Search...", typed: "milk", after: "milk", replace: false) == .verified)
    }

    @Test func replaceModeHandlesSuccessStaleAndFailedSelectAll() {
        #expect(StepVerify.verifyTyping(before: "old query", typed: "new query", after: "new query", replace: true) == .verified)
        // Replacing text with identical text cannot prove it was replaced vs untouched.
        #expect(StepVerify.verifyTyping(before: "same", typed: "same", after: "same", replace: true) == .unchecked)
        // Clearing with replace: true and empty text.
        #expect(StepVerify.verifyTyping(before: "old", typed: "", after: "", replace: true) == .verified)
        #expect(StepVerify.verifyTyping(before: "old", typed: "", after: "old", replace: true) == .unchecked)
        // Cmd+A failed and appended/prepended to old text -> positive mismatch!
        #expect(StepVerify.verifyTyping(before: "apples", typed: "oranges", after: "applesoranges", replace: true) == .mismatch)
        #expect(StepVerify.verifyTyping(before: "apples", typed: "oranges", after: "orangesapples", replace: true) == .mismatch)
    }

    // MARK: Item 7 — Stop on clear mismatch before Return; allow legitimate changes

    @Test func allowsLegitimateTransformationsWithoutMismatch() {
        // Capitalisation, smart quotes, smart dashes, ellipsis, trimmed whitespace, newlines.
        #expect(StepVerify.verifyTyping(before: "", typed: "hello", after: "Hello", replace: false) == .verified)
        #expect(StepVerify.verifyTyping(before: "", typed: "don't -- wait...", after: "don\u{2019}t \u{2014} wait\u{2026}", replace: false) == .verified)
        #expect(StepVerify.verifyTyping(before: "", typed: "  milk  ", after: "milk", replace: false) == .verified)
        #expect(StepVerify.verifyTyping(before: "", typed: "line 1\nline 2", after: "line 1 line 2", replace: false) == .verified)
        #expect(StepVerify.verifyTyping(before: "", typed: "cafe", after: "caf\u{00E9}", replace: false) == .verified)

        // Numbers, currency, phones, dates, times, URLs.
        #expect(StepVerify.verifyTyping(before: "", typed: "5551234567", after: "(555) 123-4567", replace: false) == .verified)
        #expect(StepVerify.verifyTyping(before: "", typed: "5551234567", after: "+1 (555) 123-4567", replace: false) == .verified)
        #expect(StepVerify.verifyTyping(before: "", typed: "1000", after: "$1,000.00", replace: false) == .verified)
        #expect(StepVerify.verifyTyping(before: "1234", typed: "56", after: "$123,456.00", replace: false) == .verified)
        #expect(StepVerify.verifyTyping(before: "555", typed: "1234567", after: "(555) 123-4567", replace: false) == .verified)
        #expect(StepVerify.verifyTyping(before: "", typed: "1/2/2026", after: "01/02/2026", replace: false) == .verified)
        #expect(StepVerify.verifyTyping(before: "", typed: "1/2/2026", after: "Jan 2, 2026", replace: false) == .verified)
        #expect(StepVerify.verifyTyping(before: "", typed: "9:30", after: "09:30 AM", replace: false) == .verified)
        #expect(StepVerify.verifyTyping(before: "", typed: "example.com", after: "https://example.com/", replace: false) == .verified)

        // Autocomplete suffixes.
        #expect(StepVerify.verifyTyping(before: "", typed: "git", after: "github.com", replace: false) == .verified)
        #expect(StepVerify.verifyTyping(before: "https://old.com", typed: "git", after: "github.com", replace: true) == .verified)

        // Autocorrect and length limits must NOT be mismatches.
        let autocorrect = StepVerify.verifyTyping(before: "", typed: "teh", after: "the", replace: false)
        #expect(autocorrect != .mismatch)
        #expect(StepVerify.verifyTyping(before: "", typed: "recieve", after: "receive", replace: false) != .mismatch)
        #expect(StepVerify.verifyTyping(before: "", typed: "definately", after: "definitely", replace: false) != .mismatch)
        #expect(StepVerify.verifyTyping(before: "", typed: "1234567890", after: "12345", replace: false) == .plausible)
        #expect(StepVerify.verifyTyping(before: "hi", typed: " there friend", after: "hi th", replace: false) == .plausible)
    }

    @Test func detectsClearMismatchesAndLeavesUnreadableFieldsUnchecked() {
        // Positive evidence of mismatch.
        #expect(StepVerify.verifyTyping(before: "", typed: "milk", after: "asdf", replace: false) == .mismatch)
        #expect(StepVerify.verifyTyping(before: "", typed: "san francisco", after: "ncisco", replace: false) == .mismatch)
        #expect(StepVerify.verifyTyping(before: "", typed: "2026", after: "2027", replace: false) == .mismatch)
        #expect(StepVerify.verifyTyping(before: "hello", typed: "hello", after: "helloxyz", replace: false) == .mismatch)
        #expect(StepVerify.verifyTyping(before: "hello", typed: "world", after: "hello bananas", replace: false) == .mismatch)

        // Unreadable, empty-reporting, masked, or stale fields are NEVER mismatches.
        #expect(StepVerify.verifyTyping(before: nil, typed: "milk", after: "something", replace: false) == .unchecked)
        #expect(StepVerify.verifyTyping(before: "", typed: "milk", after: nil, replace: false) == .unchecked)
        #expect(StepVerify.verifyTyping(before: "", typed: "milk", after: "", replace: false) == .unchecked)
        #expect(StepVerify.verifyTyping(before: "old", typed: "milk", after: "old", replace: false) == .unchecked)
        #expect(StepVerify.verifyTyping(before: "", typed: "secret", after: "\u{2022}\u{2022}\u{2022}\u{2022}\u{2022}\u{2022}", replace: false) == .unchecked)
    }

    @Test func finishTypeReadsBackBeforeReturnAndSkipsReturnOnMismatch() async {
        // Normal submit: readBefore -> sendText -> readAfter -> pressReturn.
        var order = [String]()
        var typeCount = 0
        var returnCount = 0
        let ok = await StepVerify.finishType(
            text: "swift",
            replace: false,
            submit: true,
            readBefore: { order.append("before"); return .init(value: "") },
            prepareReplace: { true },
            clearEmpty: { true },
            sendText: { typeCount += 1; order.append("type"); return true },
            readAfter: { order.append("after"); return .init(value: "swift") },
            pressReturn: { returnCount += 1; order.append("return"); return true },
            sleepMs: { _ in }
        )
        #expect(order == ["before", "type", "after", "return"])
        #expect(typeCount == 1 && returnCount == 1)
        if case .did(let note) = ok { #expect(note.contains("swift")) } else { Issue.record("Expected .did, got \(ok)") }

        // Mismatch: returns .unsure, NEVER presses Return, NEVER retypes.
        var mismatchReturn = false
        var mismatchTypes = 0
        let bad = await StepVerify.finishType(
            text: "swift",
            replace: false,
            submit: true,
            readBefore: { .init(value: "") },
            prepareReplace: { true },
            clearEmpty: { true },
            sendText: { mismatchTypes += 1; return true },
            readAfter: { .init(value: "wrongtext") },
            pressReturn: { mismatchReturn = true; return true },
            sleepMs: { _ in }
        )
        #expect(!mismatchReturn)
        #expect(mismatchTypes == 1)
        if case .unsure(let note) = bad { #expect(note.contains("wrongtext")) } else { Issue.record("Expected .unsure, got \(bad)") }

        // Slow update: 1st read is stale, 2nd read has text -> verifies cleanly and presses Return.
        var reads = 0
        var slowReturn = false
        let slow = await StepVerify.finishType(
            text: "swift",
            replace: false,
            submit: true,
            readBefore: { .init(value: "old ") },
            prepareReplace: { true },
            clearEmpty: { true },
            sendText: { true },
            readAfter: { reads += 1; return .init(value: reads == 1 ? "old " : "old swift") },
            pressReturn: { slowReturn = true; return true },
            sleepMs: { _ in }
        )
        #expect(slowReturn && reads == 2)
        if case .did = slow {} else { Issue.record("Expected slow update to verify as .did, got \(slow)") }

        // Secure field discovered on readAfter: stays .sent, never logs value, still presses Return.
        var secureReturn = false
        let sec = await StepVerify.finishType(
            text: "abc",
            replace: false,
            submit: true,
            readBefore: { .init(value: "") },
            prepareReplace: { true },
            clearEmpty: { true },
            sendText: { true },
            readAfter: { .init(value: "supersecret", secure: true) },
            pressReturn: { secureReturn = true; return true },
            sleepMs: { _ in }
        )
        #expect(secureReturn)
        if case .sent(let note) = sec { #expect(!note.contains("supersecret")) } else { Issue.record("Expected .sent for secure field, got \(sec)") }

        // Unreadable field (nil): stays .sent, still presses Return.
        var nilReturn = false
        let unreadable = await StepVerify.finishType(
            text: "hello",
            replace: false,
            submit: true,
            readBefore: { .init(value: nil) },
            prepareReplace: { true },
            clearEmpty: { true },
            sendText: { true },
            readAfter: { .init(value: nil) },
            pressReturn: { nilReturn = true; return true },
            sleepMs: { _ in }
        )
        #expect(nilReturn)
        if case .sent = unreadable {} else { Issue.record("Expected .sent for unreadable field, got \(unreadable)") }
    }

    // MARK: Item 8 — Pre-existing expect text

    @Test func preExistingExpectIsNotCountedAsProofExceptLegitimateCases() {
        let baseline = [
            item("General", control: true),
            item("Wi-Fi", control: true, on: true),
            item("Settings"),
        ]
        // Text already on screen before a click/type/keys is NOT proof.
        let already = StepVerify.preExistingExpect(
            check: .shows("General"),
            acts: true,
            opens: false,
            baseline: baseline,
            shows: MacFinder.shows
        )
        #expect(already != nil)
        #expect(already?.contains("General") == true)

        // New text not on screen before the action runs normally.
        #expect(StepVerify.preExistingExpect(
            check: .shows("About"),
            acts: true,
            opens: false,
            baseline: baseline,
            shows: MacFinder.shows
        ) == nil)

        // Legitimate pre-existing cases stay allowed (return nil).
        #expect(StepVerify.preExistingExpect(check: .on("Wi-Fi"), acts: true, opens: false, baseline: baseline, shows: MacFinder.shows) == nil)
        #expect(StepVerify.preExistingExpect(check: .off("Wi-Fi"), acts: true, opens: false, baseline: baseline, shows: MacFinder.shows) == nil)
        #expect(StepVerify.preExistingExpect(check: .shows("Settings"), acts: true, opens: true, baseline: baseline, shows: MacFinder.shows) == nil)
        #expect(StepVerify.preExistingExpect(check: .shows("Settings"), acts: false, opens: false, baseline: baseline, shows: MacFinder.shows) == nil)
        #expect(StepVerify.preExistingExpect(check: .gone("Cancel"), acts: true, opens: false, baseline: baseline, shows: MacFinder.shows) == nil)
    }

    // MARK: Latency budget — normal-path read/sleep/look/turn counts do not grow

    @Test func normalPathReadSleepAndBoundedFailureCounts() async {
        // 1. Fast non-submit typing: 1 before, 1 after, 1 send, 0 sleeps.
        var beforeReads = 0, afterReads = 0, sends = 0, returns = 0
        var sleeps = [UInt64]()
        let fast = await StepVerify.finishType(
            text: "hello",
            replace: false,
            submit: false,
            readBefore: { beforeReads += 1; return .init(value: "") },
            prepareReplace: { true },
            clearEmpty: { true },
            sendText: { sends += 1; return true },
            readAfter: { afterReads += 1; return .init(value: "hello") },
            pressReturn: { returns += 1; return true },
            sleepMs: { sleeps.append($0) }
        )
        #expect(fast == .did("Typed. Field reads: hello"))
        #expect(beforeReads == 1 && afterReads == 1 && sends == 1 && returns == 0 && sleeps.isEmpty)

        // 2. Fast submit typing: only the existing 25ms pre-Return beat (0ms added).
        sleeps = []
        let fastSubmit = await StepVerify.finishType(
            text: "hello",
            replace: false,
            submit: true,
            readBefore: { .init(value: "") },
            prepareReplace: { true },
            clearEmpty: { true },
            sendText: { true },
            readAfter: { .init(value: "hello") },
            pressReturn: { true },
            sleepMs: { sleeps.append($0) }
        )
        #expect(fastSubmit == .did("Typed. Field reads: hello"))
        #expect(sleeps.reduce(0, +) == 25)

        // 3. Slow 1-retry submit (15ms): absorbs into the 25ms pre-Return beat (still 25ms total).
        sleeps = []
        var attempt = 0
        let slowSubmit = await StepVerify.finishType(
            text: "hello",
            replace: false,
            submit: true,
            readBefore: { .init(value: "") },
            prepareReplace: { true },
            clearEmpty: { true },
            sendText: { true },
            readAfter: { attempt += 1; return .init(value: attempt == 1 ? "" : "hello") },
            pressReturn: { true },
            sleepMs: { sleeps.append($0) }
        )
        #expect(slowSubmit == .did("Typed. Field reads: hello"))
        #expect(sleeps == [15, 10])

        // 4. Failure path (mismatch): bounded 40ms confirm, 0 Returns, 1 send.
        sleeps = []
        var mismatchReturns = 0
        let bad = await StepVerify.finishType(
            text: "hello",
            replace: false,
            submit: true,
            readBefore: { .init(value: "") },
            prepareReplace: { true },
            clearEmpty: { true },
            sendText: { true },
            readAfter: { .init(value: "wrong") },
            pressReturn: { mismatchReturns += 1; return true },
            sleepMs: { sleeps.append($0) }
        )
        if case .unsure = bad {} else { Issue.record("Expected .unsure, got \(bad)") }
        #expect(mismatchReturns == 0 && sleeps == [15, 25])

        // 5. Unproven stale field: bounded 75ms total (15 + 25 + 35), returns .sent.
        sleeps = []
        let stale = await StepVerify.finishType(
            text: "hello",
            replace: false,
            submit: false,
            readBefore: { .init(value: "old") },
            prepareReplace: { true },
            clearEmpty: { true },
            sendText: { true },
            readAfter: { .init(value: "old") },
            pressReturn: { true },
            sleepMs: { sleeps.append($0) }
        )
        if case .sent = stale {} else { Issue.record("Expected .sent, got \(stale)") }
        #expect(sleeps == [15, 25, 35])

        // 6. Pure-function local CPU latency is sub-millisecond (well under 10ms median / 30ms p95).
        let baseline = (0..<80).map { item("Control \($0)", control: true) }
        var samplesMs = [Double]()
        samplesMs.reserveCapacity(200)
        for _ in 0..<200 {
            let t0 = ProcessInfo.processInfo.systemUptime
            _ = StepVerify.verifyTyping(before: "hello ", typed: "world", after: "hello world", replace: false)
            _ = StepVerify.preExistingExpect(check: .shows("NewPage"), acts: true, opens: false, baseline: baseline, shows: MacFinder.shows)
            samplesMs.append((ProcessInfo.processInfo.systemUptime - t0) * 1000)
        }
        samplesMs.sort()
        let medianMs = samplesMs[samplesMs.count / 2]
        let p95Ms = samplesMs[Int(Double(samplesMs.count - 1) * 0.95)]
        #expect(medianMs < 10.0 && p95Ms < 30.0)
    }

    @Test @MainActor func normalVerifiedMacCallUsesSingleLookAndSingleModelTurn() async {
        final class CountingBody: MacBodyControl {
            var onPoint: ((CGPoint, MacPointing) -> Void)?
            var lookCount = 0
            var ran = [MacStep]()
            private static let blank: CGImage = {
                let cs = CGColorSpace(name: CGColorSpace.sRGB)!
                let ctx = CGContext(data: nil, width: 64, height: 48, bitsPerComponent: 8, bytesPerRow: 64 * 4, space: cs, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
                ctx.setFillColor(red: 0.2, green: 0.3, blue: 0.4, alpha: 1)
                ctx.fill(CGRect(x: 0, y: 0, width: 64, height: 48))
                return ctx.makeImage()!
            }()
            func look() async throws -> MacLook {
                lookCount += 1
                return MacLook(
                    image: Self.blank,
                    items: [ScreenItem(words: "Search", box: CGRect(x: 0.2, y: 0.2, width: 0.3, height: 0.05), control: true)],
                    display: CGRect(x: 0, y: 0, width: 1440, height: 900),
                    app: "Safari",
                    window: "Start",
                    focus: nil
                )
            }
            func run(_ step: MacStep) async -> MacOutcome {
                ran.append(step)
                return .did("ok")
            }
        }
        final class CountingBrain: MacBrainServing, @unchecked Sendable {
            private let lock = NSLock()
            var turnCount = 0
            func warm(rules: String) async {}
            func ask(_ turn: ModelTurn) -> AsyncThrowingStream<String, Error> {
                lock.withLock { turnCount += 1 }
                return AsyncThrowingStream { feed in
                    feed.yield(#"{"do":"type","into":"Search","text":"swift","submit":true,"expect":"Results"}"# + "\n")
                    feed.yield(#"{"do":"done","text":"Done."}"# + "\n")
                    feed.finish()
                }
            }
            func models() async -> [ModelChoice] { [] }
            func memory(_ ask: SharedMemory.Ask) async throws -> SharedMemory.Reply { .init(on: true, facts: []) }
            func explain(_ error: Error) -> String { error.localizedDescription }
            func close() {}
        }
        final class QuietEars: MacEarsListening, @unchecked Sendable {
            var muted = false
            var onLevel: (@Sendable (Double) -> Void)?
            var lastLoud = 0.0
            func prewarm() async {}
            func open() async throws -> AsyncThrowingStream<MacHeard, Error> {
                AsyncThrowingStream { _ in }
            }
            func expect(_ names: [String]) {}
            func pushReference(_ samples: [Float], sampleRate: Double) {}
            func clearReference() {}
            func close() {}
        }
        @MainActor final class QuietVoice: MacVoiceSpeaking {
            var enabled = false
            var isSpeaking = false
            var onSpeakingChange: ((Bool) -> Void)?
            func say(_ text: String) {}
            func stop() {}
        }

        let body = CountingBody(), brain = CountingBrain(), state = CallState()
        let call = MacCall(body: body, state: state, brain: brain, ears: QuietEars(), voice: QuietVoice())
        await call.start()
        defer { call.hangUp() }
        // Let startup prewarm finish so the warm look is reused (verifies warm sessions stay warm).
        let warmDeadline = ProcessInfo.processInfo.systemUptime + 1.0
        while body.lookCount == 0 && ProcessInfo.processInfo.systemUptime < warmDeadline {
            try? await Task.sleep(for: .milliseconds(5))
        }
        try? await Task.sleep(for: .milliseconds(10))
        call.say("Search for swift")
        let deadline = ProcessInfo.processInfo.systemUptime + 2.0
        while state.reply != "Done." && ProcessInfo.processInfo.systemUptime < deadline {
            try? await Task.sleep(for: .milliseconds(10))
        }
        #expect(state.reply == "Done.")
        #expect(body.lookCount == 1)
        #expect(brain.turnCount == 1)
        #expect(body.ran.count == 1)
    }
}

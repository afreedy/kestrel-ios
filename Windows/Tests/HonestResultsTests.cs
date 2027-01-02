using Kestrel;
namespace Kestrel.Tests;

public class HonestResultsTests
{
    static ScreenItem Item(string words, double x = 0.2, double y = 0.3, bool control = false, bool? on = null) =>
        new(words, new(x, y, 0.2, 0.04), control, on);

    // MARK: Item 6 — Count typed text only if it is NEW

    [Fact]
    public void TypingAlreadyPresentTextDoesNotClaimDid()
    {
        Assert.Equal(TypingVerdict.Unchecked, StepVerify.VerifyTyping("hello", "hello", "hello", replace: false));
        Assert.Equal(TypingVerdict.Unchecked, StepVerify.VerifyTyping("buy milk today", "milk", "buy milk today", replace: false));
        Assert.Equal(TypingVerdict.Unchecked, StepVerify.VerifyTyping("hello   ", "world", "hello", replace: false));
    }

    [Fact]
    public void RepeatedTextInsertionAndSelectionsVerifyAsNew()
    {
        Assert.Equal(TypingVerdict.Verified, StepVerify.VerifyTyping("hello", "hello", "hellohello", replace: false));
        Assert.Equal(TypingVerdict.Verified, StepVerify.VerifyTyping("hello ", "hello", "hello hello", replace: false));
        Assert.Equal(TypingVerdict.Verified, StepVerify.VerifyTyping("foo bar", "baz ", "foo baz bar", replace: false));
        Assert.Equal(TypingVerdict.Verified, StepVerify.VerifyTyping("ab", "ba", "abab", replace: false));
        Assert.Equal(TypingVerdict.Verified, StepVerify.VerifyTyping("hello", "hello", "hehellollo", replace: false));
        Assert.Equal(TypingVerdict.Verified, StepVerify.VerifyTyping("https://example.com", "example", "example", replace: false));
        Assert.Equal(TypingVerdict.Verified, StepVerify.VerifyTyping("hello world", "hello", "hello", replace: false));
        Assert.Equal(TypingVerdict.Verified, StepVerify.VerifyTyping("hello world", "worldwide", "hello worldwide", replace: false));
        Assert.Equal(TypingVerdict.Verified, StepVerify.VerifyTyping("foo bar foo", "foo", "foo foo", replace: false));
        Assert.Equal(TypingVerdict.Verified, StepVerify.VerifyTyping("Search...", "milk", "milk", replace: false));
    }

    [Fact]
    public void ReplaceModeHandlesSuccessStaleAndFailedSelectAll()
    {
        Assert.Equal(TypingVerdict.Verified, StepVerify.VerifyTyping("old query", "new query", "new query", replace: true));
        Assert.Equal(TypingVerdict.Unchecked, StepVerify.VerifyTyping("same", "same", "same", replace: true));
        Assert.Equal(TypingVerdict.Verified, StepVerify.VerifyTyping("old", "", "", replace: true));
        Assert.Equal(TypingVerdict.Unchecked, StepVerify.VerifyTyping("old", "", "old", replace: true));
        Assert.Equal(TypingVerdict.Mismatch, StepVerify.VerifyTyping("apples", "oranges", "applesoranges", replace: true));
        Assert.Equal(TypingVerdict.Mismatch, StepVerify.VerifyTyping("apples", "oranges", "orangesapples", replace: true));
    }

    // MARK: Item 7 — Stop on clear mismatch before Enter; allow legitimate changes

    [Fact]
    public void AllowsLegitimateTransformationsWithoutMismatch()
    {
        Assert.Equal(TypingVerdict.Verified, StepVerify.VerifyTyping("", "hello", "Hello", replace: false));
        Assert.Equal(TypingVerdict.Verified, StepVerify.VerifyTyping("", "don't -- wait...", "don\u2019t \u2014 wait\u2026", replace: false));
        Assert.Equal(TypingVerdict.Verified, StepVerify.VerifyTyping("", "  milk  ", "milk", replace: false));
        Assert.Equal(TypingVerdict.Verified, StepVerify.VerifyTyping("", "line 1\nline 2", "line 1 line 2", replace: false));
        Assert.Equal(TypingVerdict.Verified, StepVerify.VerifyTyping("", "cafe", "caf\u00E9", replace: false));

        Assert.Equal(TypingVerdict.Verified, StepVerify.VerifyTyping("", "5551234567", "(555) 123-4567", replace: false));
        Assert.Equal(TypingVerdict.Verified, StepVerify.VerifyTyping("", "5551234567", "+1 (555) 123-4567", replace: false));
        Assert.Equal(TypingVerdict.Verified, StepVerify.VerifyTyping("", "1000", "$1,000.00", replace: false));
        Assert.Equal(TypingVerdict.Verified, StepVerify.VerifyTyping("1234", "56", "$123,456.00", replace: false));
        Assert.Equal(TypingVerdict.Verified, StepVerify.VerifyTyping("555", "1234567", "(555) 123-4567", replace: false));
        Assert.Equal(TypingVerdict.Verified, StepVerify.VerifyTyping("", "1/2/2026", "01/02/2026", replace: false));
        Assert.Equal(TypingVerdict.Verified, StepVerify.VerifyTyping("", "1/2/2026", "Jan 2, 2026", replace: false));
        Assert.Equal(TypingVerdict.Verified, StepVerify.VerifyTyping("", "9:30", "09:30 AM", replace: false));
        Assert.Equal(TypingVerdict.Verified, StepVerify.VerifyTyping("", "example.com", "https://example.com/", replace: false));

        Assert.Equal(TypingVerdict.Verified, StepVerify.VerifyTyping("", "git", "github.com", replace: false));
        Assert.Equal(TypingVerdict.Verified, StepVerify.VerifyTyping("https://old.com", "git", "github.com", replace: true));

        Assert.NotEqual(TypingVerdict.Mismatch, StepVerify.VerifyTyping("", "teh", "the", replace: false));
        Assert.NotEqual(TypingVerdict.Mismatch, StepVerify.VerifyTyping("", "recieve", "receive", replace: false));
        Assert.NotEqual(TypingVerdict.Mismatch, StepVerify.VerifyTyping("", "definately", "definitely", replace: false));
        Assert.Equal(TypingVerdict.Plausible, StepVerify.VerifyTyping("", "1234567890", "12345", replace: false));
        Assert.Equal(TypingVerdict.Plausible, StepVerify.VerifyTyping("hi", " there friend", "hi th", replace: false));
    }

    [Fact]
    public void DetectsClearMismatchesAndLeavesUnreadableFieldsUnchecked()
    {
        Assert.Equal(TypingVerdict.Mismatch, StepVerify.VerifyTyping("", "milk", "asdf", replace: false));
        Assert.Equal(TypingVerdict.Mismatch, StepVerify.VerifyTyping("", "san francisco", "ncisco", replace: false));
        Assert.Equal(TypingVerdict.Mismatch, StepVerify.VerifyTyping("", "2026", "2027", replace: false));
        Assert.Equal(TypingVerdict.Mismatch, StepVerify.VerifyTyping("hello", "hello", "helloxyz", replace: false));
        Assert.Equal(TypingVerdict.Mismatch, StepVerify.VerifyTyping("hello", "world", "hello bananas", replace: false));

        Assert.Equal(TypingVerdict.Unchecked, StepVerify.VerifyTyping(null, "milk", "something", replace: false));
        Assert.Equal(TypingVerdict.Unchecked, StepVerify.VerifyTyping("", "milk", null, replace: false));
        Assert.Equal(TypingVerdict.Unchecked, StepVerify.VerifyTyping("", "milk", "", replace: false));
        Assert.Equal(TypingVerdict.Unchecked, StepVerify.VerifyTyping("old", "milk", "old", replace: false));
        Assert.Equal(TypingVerdict.Unchecked, StepVerify.VerifyTyping("", "secret", "\u2022\u2022\u2022\u2022\u2022\u2022", replace: false));
    }

    [Fact]
    public async Task FinishTypeReadsBackBeforeEnterAndSkipsEnterOnMismatch()
    {
        var order = new List<string>();
        int typeCalls = 0, returnCalls = 0;
        var ok = await StepVerify.FinishTypeAsync(
            text: "swift",
            replace: false,
            submit: true,
            readBefore: () => { order.Add("before"); return Task.FromResult(new FieldSnapshot("")); },
            prepareReplace: () => Task.CompletedTask,
            clearEmpty: () => Task.CompletedTask,
            sendText: () => { typeCalls++; order.Add("type"); return Task.CompletedTask; },
            readAfter: () => { order.Add("after"); return Task.FromResult(new FieldSnapshot("swift")); },
            pressReturn: () => { returnCalls++; order.Add("return"); return Task.CompletedTask; },
            delayMs: _ => Task.CompletedTask,
            stop: CancellationToken.None
        );
        Assert.Equal(["before", "type", "after", "return"], order);
        Assert.Equal(1, typeCalls);
        Assert.Equal(1, returnCalls);
        Assert.Equal(Ended.Did, ok.Kind);
        Assert.Contains("swift", ok.Note);

        // Clear mismatch: stops with Unsure, never presses Enter, never retypes.
        bool returnCalled = false;
        int mismatchTypes = 0;
        var bad = await StepVerify.FinishTypeAsync(
            text: "swift",
            replace: false,
            submit: true,
            readBefore: () => Task.FromResult(new FieldSnapshot("")),
            prepareReplace: () => Task.CompletedTask,
            clearEmpty: () => Task.CompletedTask,
            sendText: () => { mismatchTypes++; return Task.CompletedTask; },
            readAfter: () => Task.FromResult(new FieldSnapshot("wrongtext")),
            pressReturn: () => { returnCalled = true; return Task.CompletedTask; },
            delayMs: _ => Task.CompletedTask,
            stop: CancellationToken.None
        );
        Assert.False(returnCalled);
        Assert.Equal(1, mismatchTypes);
        Assert.Equal(Ended.Unsure, bad.Kind);
        Assert.Contains("wrongtext", bad.Note);

        // Slow update: 1st read stale, 2nd read updated -> verifies as Did and presses Enter.
        int reads = 0;
        bool slowReturn = false;
        var slow = await StepVerify.FinishTypeAsync(
            text: "swift",
            replace: false,
            submit: true,
            readBefore: () => Task.FromResult(new FieldSnapshot("old ")),
            prepareReplace: () => Task.CompletedTask,
            clearEmpty: () => Task.CompletedTask,
            sendText: () => Task.CompletedTask,
            readAfter: () => Task.FromResult(new FieldSnapshot(++reads == 1 ? "old " : "old swift")),
            pressReturn: () => { slowReturn = true; return Task.CompletedTask; },
            delayMs: _ => Task.CompletedTask,
            stop: CancellationToken.None
        );
        Assert.True(slowReturn);
        Assert.Equal(2, reads);
        Assert.Equal(Ended.Did, slow.Kind);

        // Secure field on readAfter: stays Sent, never logs secret, presses Enter.
        bool secretReturn = false;
        var sec = await StepVerify.FinishTypeAsync(
            text: "abc",
            replace: false,
            submit: true,
            readBefore: () => Task.FromResult(new FieldSnapshot("")),
            prepareReplace: () => Task.CompletedTask,
            clearEmpty: () => Task.CompletedTask,
            sendText: () => Task.CompletedTask,
            readAfter: () => Task.FromResult(new FieldSnapshot("supersecret", Secret: true)),
            pressReturn: () => { secretReturn = true; return Task.CompletedTask; },
            delayMs: _ => Task.CompletedTask,
            stop: CancellationToken.None
        );
        Assert.True(secretReturn);
        Assert.Equal(Ended.Sent, sec.Kind);
        Assert.DoesNotContain("supersecret", sec.Note);

        // Unreadable field (null): stays Sent, presses Enter.
        bool nilReturn = false;
        var unreadable = await StepVerify.FinishTypeAsync(
            text: "hello",
            replace: false,
            submit: true,
            readBefore: () => Task.FromResult(new FieldSnapshot(null)),
            prepareReplace: () => Task.CompletedTask,
            clearEmpty: () => Task.CompletedTask,
            sendText: () => Task.CompletedTask,
            readAfter: () => Task.FromResult(new FieldSnapshot(null)),
            pressReturn: () => { nilReturn = true; return Task.CompletedTask; },
            delayMs: _ => Task.CompletedTask,
            stop: CancellationToken.None
        );
        Assert.True(nilReturn);
        Assert.Equal(Ended.Sent, unreadable.Kind);
    }

    // MARK: Item 8 — Pre-existing expect text

    [Fact]
    public void PreExistingExpectIsNotCountedAsProofExceptLegitimateCases()
    {
        ScreenItem[] baseline =
        [
            Item("General", control: true),
            Item("Wi-Fi", control: true, on: true),
            Item("Settings"),
        ];

        var already = StepVerify.PreExistingExpect(new Check(Shown.Shows, "General"), acts: true, opens: false, baseline);
        Assert.NotNull(already);
        Assert.Contains("General", already);

        Assert.Null(StepVerify.PreExistingExpect(new Check(Shown.Shows, "About"), acts: true, opens: false, baseline));
        Assert.Null(StepVerify.PreExistingExpect(new Check(Shown.On, "Wi-Fi"), acts: true, opens: false, baseline));
        Assert.Null(StepVerify.PreExistingExpect(new Check(Shown.Off, "Wi-Fi"), acts: true, opens: false, baseline));
        Assert.Null(StepVerify.PreExistingExpect(new Check(Shown.Shows, "Settings"), acts: true, opens: true, baseline));
        Assert.Null(StepVerify.PreExistingExpect(new Check(Shown.Shows, "Settings"), acts: false, opens: false, baseline));
        Assert.Null(StepVerify.PreExistingExpect(new Check(Shown.Gone, "Cancel"), acts: true, opens: false, baseline));
    }

    // MARK: Latency budget — normal-path read/delay/look/turn counts do not grow

    sealed class CountingBody : IBody
    {
        public int Looks;
        public readonly List<string> Ran = [];
        public void ClearDrawings() { }
        public Action<Spot, Pointing>? OnPoint { get; set; }
        public Task<Look> LookAsync(CancellationToken stop)
        {
            Looks++;
            return Task.FromResult(new Look(
                new(96, 48, new byte[96 * 48 * 4]),
                [new("Search", new(0.1, 0.1, 0.3, 0.05), Control: true)],
                new(0, 0, 96, 48),
                "Edge",
                "Start",
                null
            ));
        }
        public Task<Outcome> RunAsync(Step step, CancellationToken stop)
        {
            Ran.Add(step.Line);
            return Task.FromResult(Outcome.Did("ok"));
        }
    }

    [Fact]
    public async Task NormalPathReadDelayAndBoundedFailureCounts()
    {
        // 1. Fast non-submit typing: 1 before, 1 after, 1 send, 0 delays.
        int beforeReads = 0, afterReads = 0, sends = 0, returns = 0;
        var delays = new List<int>();
        var fast = await StepVerify.FinishTypeAsync(
            text: "hello",
            replace: false,
            submit: false,
            readBefore: () => { beforeReads++; return Task.FromResult(new FieldSnapshot("")); },
            prepareReplace: () => Task.CompletedTask,
            clearEmpty: () => Task.CompletedTask,
            sendText: () => { sends++; return Task.CompletedTask; },
            readAfter: () => { afterReads++; return Task.FromResult(new FieldSnapshot("hello")); },
            pressReturn: () => { returns++; return Task.CompletedTask; },
            delayMs: ms => { delays.Add(ms); return Task.CompletedTask; },
            stop: CancellationToken.None
        );
        Assert.Equal(Ended.Did, fast.Kind);
        Assert.Equal(1, beforeReads);
        Assert.Equal(1, afterReads);
        Assert.Equal(1, sends);
        Assert.Equal(0, returns);
        Assert.Empty(delays);

        // 2. Fast submit typing: matches Windows's existing 30ms pre-Enter beat (0ms added).
        delays.Clear();
        var fastSubmit = await StepVerify.FinishTypeAsync(
            text: "hello",
            replace: false,
            submit: true,
            readBefore: () => Task.FromResult(new FieldSnapshot("")),
            prepareReplace: () => Task.CompletedTask,
            clearEmpty: () => Task.CompletedTask,
            sendText: () => Task.CompletedTask,
            readAfter: () => Task.FromResult(new FieldSnapshot("hello")),
            pressReturn: () => Task.CompletedTask,
            delayMs: ms => { delays.Add(ms); return Task.CompletedTask; },
            stop: CancellationToken.None
        );
        Assert.Equal(Ended.Did, fastSubmit.Kind);
        Assert.Equal(30, delays.Sum());

        // 3. Slow 1-retry submit (15ms): absorbs into the 30ms pre-Enter beat (still 30ms total).
        delays.Clear();
        int attempt = 0;
        var slowSubmit = await StepVerify.FinishTypeAsync(
            text: "hello",
            replace: false,
            submit: true,
            readBefore: () => Task.FromResult(new FieldSnapshot("")),
            prepareReplace: () => Task.CompletedTask,
            clearEmpty: () => Task.CompletedTask,
            sendText: () => Task.CompletedTask,
            readAfter: () => Task.FromResult(new FieldSnapshot(++attempt == 1 ? "" : "hello")),
            pressReturn: () => Task.CompletedTask,
            delayMs: ms => { delays.Add(ms); return Task.CompletedTask; },
            stop: CancellationToken.None
        );
        Assert.Equal(Ended.Did, slowSubmit.Kind);
        Assert.Equal([15, 15], delays);

        // 4. Failure path (mismatch): bounded 40ms confirm, 0 Enters.
        delays.Clear();
        int mismatchEnters = 0;
        var bad = await StepVerify.FinishTypeAsync(
            text: "hello",
            replace: false,
            submit: true,
            readBefore: () => Task.FromResult(new FieldSnapshot("")),
            prepareReplace: () => Task.CompletedTask,
            clearEmpty: () => Task.CompletedTask,
            sendText: () => Task.CompletedTask,
            readAfter: () => Task.FromResult(new FieldSnapshot("wrong")),
            pressReturn: () => { mismatchEnters++; return Task.CompletedTask; },
            delayMs: ms => { delays.Add(ms); return Task.CompletedTask; },
            stop: CancellationToken.None
        );
        Assert.Equal(Ended.Unsure, bad.Kind);
        Assert.Equal(0, mismatchEnters);
        Assert.Equal([15, 25], delays);

        // 5. Unproven stale field: bounded 75ms total (15 + 25 + 35), returns Sent.
        delays.Clear();
        var stale = await StepVerify.FinishTypeAsync(
            text: "hello",
            replace: false,
            submit: false,
            readBefore: () => Task.FromResult(new FieldSnapshot("old")),
            prepareReplace: () => Task.CompletedTask,
            clearEmpty: () => Task.CompletedTask,
            sendText: () => Task.CompletedTask,
            readAfter: () => Task.FromResult(new FieldSnapshot("old")),
            pressReturn: () => Task.CompletedTask,
            delayMs: ms => { delays.Add(ms); return Task.CompletedTask; },
            stop: CancellationToken.None
        );
        Assert.Equal(Ended.Sent, stale.Kind);
        Assert.Equal([15, 25, 35], delays);

        // 6. Pure-function local CPU latency is sub-millisecond (well under 10ms median / 30ms p95).
        var baseline = Enumerable.Range(0, 80).Select(i => Item($"Control {i}", control: true)).ToArray();
        var samplesMs = new double[200];
        var sw = System.Diagnostics.Stopwatch.StartNew();
        for (int i = 0; i < samplesMs.Length; i++)
        {
            double t0 = sw.Elapsed.TotalMilliseconds;
            _ = StepVerify.VerifyTyping("hello ", "world", "hello world", replace: false);
            _ = StepVerify.PreExistingExpect(new Check(Shown.Shows, "NewPage"), acts: true, opens: false, baseline);
            samplesMs[i] = sw.Elapsed.TotalMilliseconds - t0;
        }
        Array.Sort(samplesMs);
        Assert.True(samplesMs[samplesMs.Length / 2] < 10.0);
        Assert.True(samplesMs[(int)((samplesMs.Length - 1) * 0.95)] < 30.0);
    }

    [Fact]
    public void NormalVerifiedWindowsCallUsesSingleLookAndSingleModelTurn() => Pump.Run(async () =>
    {
        var body = new CountingBody();
        var state = new CallState();
        var ears = new FakeEars();
        var brain = new FakeBrain("{\"do\":\"type\",\"into\":\"Search\",\"text\":\"dotnet\",\"submit\":true,\"expect\":\"Results\"}\n{\"do\":\"done\",\"text\":\"Done.\"}");
        // The look from the start is only good for 0.8 s, and a slow machine can take longer than that to get here.
        var call = new Call(body, state, brain, ears, new SilentVoice(), _ => [1], clock: () => 1000);
        await call.StartAsync();
        ears.Say("Search for dotnet");
        var deadline = DateTime.UtcNow.AddSeconds(5);
        while (state.Reply != "Done." && DateTime.UtcNow < deadline) await Task.Delay(5);
        Assert.Equal("Done.", state.Reply);
        Assert.Equal(1, body.Looks);
        Assert.Single(brain.Turns);
        Assert.Single(body.Ran);
        call.HangUp();
    });
}

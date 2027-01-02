using System.Collections.Concurrent;
using System.Runtime.CompilerServices;
using System.Threading.Channels;
using Kestrel;
namespace Kestrel.Tests;

/// <summary>One thread that a call lives on, as in the app.</summary>
sealed class Pump : SynchronizationContext
{
    readonly BlockingCollection<(SendOrPostCallback, object?)> queue = [];
    public override void Post(SendOrPostCallback d, object? state) => queue.Add((d, state));
    public static void Run(Func<Task> test)
    {
        var before = Current; var pump = new Pump(); SetSynchronizationContext(pump);
        try
        {
            var task = test(); var late = DateTime.UtcNow.AddSeconds(15);
            while (!task.IsCompleted) { if (DateTime.UtcNow > late) throw new TimeoutException(); if (pump.queue.TryTake(out var next, 20)) next.Item1(next.Item2); }
            task.GetAwaiter().GetResult();
        }
        finally { SetSynchronizationContext(before); }
    }
}
sealed class FakeBody : IBody
{
    public void ClearDrawings() { }
    public Action<Spot, Pointing>? OnPoint { get; set; }
    public readonly List<Look> Used = []; public void Use(Look look) => Used.Add(look);
    public readonly List<string> Ran = []; public Func<Step, CancellationToken, Task<Outcome>> Do = (_, _) => Task.FromResult(Outcome.Did("ok")); int looks;
    /// <summary>Otherwise every look shows another page.</summary>
    public bool Still;
    public Task<Look> LookAsync(CancellationToken stop) { if (!Still) looks++; return Task.FromResult(new Look(new(96, 48, new byte[96 * 48 * 4]), [new($"Page {looks}", new(0.1, 0.1, 0.1, 0.05))], new(0, 0, 96, 48), "Notepad", "Untitled", null)); }
    public Task<Outcome> RunAsync(Step step, CancellationToken stop) { Ran.Add(step.Line); return Do(step, stop); }
}
/// <summary>A screen that only changes when a step changes it.</summary>
sealed class StillBody(Outcome outcome, bool changes) : IBody
{
    public int Looks; int page; public void ClearDrawings() { }
    public Action<Spot, Pointing>? OnPoint { get; set; }
    public Task<Look> LookAsync(CancellationToken stop) { Looks++; return Task.FromResult(new Look(new(96, 48, new byte[96 * 48 * 4]), [new($"Page {page}", new(0.1, 0.1, 0.1, 0.05))], new(0, 0, 96, 48), "Notepad", "Untitled", null)); }
    public Task<Outcome> RunAsync(Step step, CancellationToken stop) { if (changes) page++; return Task.FromResult(outcome); }
}
sealed class FakeBrain(params object[] plans) : IBrain
{
    readonly Queue<object> plans = new(plans); public readonly List<ModelTurn> Turns = [];
    public void NewSession() { }
    public Task WarmAsync(string rules) => Task.CompletedTask;
    public async IAsyncEnumerable<string> AskAsync(ModelTurn turn, [EnumeratorCancellation] CancellationToken stop)
    {
        object plan; lock (Turns) { Turns.Add(turn); plan = plans.Count > 0 ? plans.Dequeue() : """{"do":"done","text":"out of plans"}"""; }
        await Task.Yield(); if (plan is Exception e) throw e;
        foreach (var line in ((string)plan).Split('\n')) { stop.ThrowIfCancellationRequested(); yield return line + "\n"; }
    }
    public string Explain(Exception error) => Brain.Told(error);
    public void Close() { }
    public Func<string, string?> Memory = _ => null; public Task<string?> MemoryAsync(string ask) => Task.FromResult(Memory(ask));
}
sealed class LateVoice : IVoice
{
    public bool Enabled => true;
    public bool IsSpeaking { get; private set; }
    public Action<bool>? OnSpeakingChange { get; set; }
    public void Say(string text) => Set(true);
    public void Stop() => Set(false);
    public void Set(bool on) { if (IsSpeaking == on) return; IsSpeaking = on; OnSpeakingChange?.Invoke(on); }
}
sealed class FakeEars : IEars
{
    public Channel<Heard> Words = Channel.CreateUnbounded<Heard>(); public string? Refuse;
    public bool Muted { get; set; }
    public Action<double>? OnLevel { get; set; }
    public Task PrewarmAsync() => Task.CompletedTask;
    public Task<ChannelReader<Heard>> OpenAsync() => Refuse is { } why ? throw new EarsRefused(why) : Task.FromResult(Words.Reader);
    public void Close() { }
    public void Say(string words, bool final = true) => Words.Writer.TryWrite(new(words, final));
}

public class CallTests
{
    sealed class Set
    {
        public readonly CallState State = new(); public readonly FakeBody Body = new(); public readonly FakeEars Ears = new(); public readonly FakeBrain Brain; public readonly Call Call;
        public Set(params object[] plans) { Brain = new(plans); Call = new(Body, State, Brain, Ears, new SilentVoice(), _ => [1]); }
    }
    static async Task Until(Func<bool> done) { var late = DateTime.UtcNow.AddSeconds(8); while (!done()) { if (DateTime.UtcNow > late) throw new TimeoutException("It never came to that."); await Task.Delay(5); } }

    /// <summary>The screen went on after the early plan's picture. Its numbers still mean that picture.</summary>
    [Fact] public void AnEarlyPlanIsAimedByItsOwnPicture() => Pump.Run(async () =>
    {
        var s = new Set("{\"do\":\"click\",\"n\":1}\n{\"do\":\"look\"}", "{\"do\":\"done\",\"text\":\"Saved.\"}");
        await s.Call.StartAsync();
        s.Ears.Words.Writer.TryWrite(new("save it", false, true));
        await Until(() => s.Brain.Turns.Count == 1);
        var page = System.Text.RegularExpressions.Regex.Match(s.Brain.Turns[0].Messages[^1].Text, "1 (Page \\d+)").Groups[1].Value;
        s.Ears.Say("save it");
        await Until(() => s.State.Reply == "Saved.");
        Assert.Equal(page, s.Body.Used[0].Items[0].Words); Assert.NotEqual(page, s.Body.Used[^1].Items[0].Words);
        Assert.Contains($"\"on\":\"{page}\"", s.Body.Ran[0]);
        s.Call.HangUp();
    });
    [Fact] public void LocalInkSkipsBothPlans() => Pump.Run(async () =>
    {
        var set = new Set();
        await set.Call.StartAsync();
        set.Ears.Words.Writer.TryWrite(new("Circle File", false, true));
        set.Ears.Say("Circle File");
        await Until(() => set.State.Steps == 1);
        set.Call.Say("Clear drawings");
        await Until(() => set.State.Steps == 2);
        Assert.Empty(set.Brain.Turns);
        Assert.Equal(2, set.Body.Ran.Count);
        set.Call.HangUp();
    });

    [Fact] public void SunNeedsAnAreaAndNeverClicks() => Pump.Run(async () =>
    {
        var region = """{"do":"draw","shape":"circle","from":[350,260],"to":[394,320]}""";
        var set = new Set("""{"do":"click","on":"Sun"}""", region + "\n" + """{"do":"done"}""");
        await set.Call.StartAsync();
        set.Call.Say("circle the sun image");
        await Until(() => set.State.Steps == 1 && set.State.Phase == Phase.Listening);
        Assert.Equal(region, Assert.Single(set.Body.Ran));
        Assert.Equal(2, set.Brain.Turns.Count);
        Assert.Contains("thumbnail", set.Brain.Turns[0].Messages[^1].Text);
        set.Call.HangUp();
    });

    [Fact] public void MissedLabelGetsVisualFallback() => Pump.Run(async () =>
    {
        var set = new Set("""{"do":"draw","shape":"highlight","from":[10,20],"to":[40,50]}""" + "\n" + """{"do":"done"}""");
        set.Body.Do = (s, _) => Task.FromResult(s.Act is Act.Draw { Source: null } ? Outcome.Held("Missing") : Outcome.Did("Drawn"));
        await set.Call.StartAsync();
        set.Call.Say("highlight File");
        await Until(() => set.Body.Ran.Count == 2);
        Assert.Single(set.Brain.Turns);
        set.Call.HangUp();
    });

    [Fact] public void NoFalseSuccessForSketch() => Pump.Run(async () =>
    {
        var set = new Set("""{"do":"done","text":"Drawn!"}""", """{"do":"answer","text":"Drawn!"}""");
        await set.Call.StartAsync();
        set.Call.Say("sketch a cat");
        await Until(() => set.State.Reply.Length != 0);
        Assert.Contains("couldn’t draw", set.State.Reply);
        Assert.Equal(2, set.Brain.Turns.Count);
        Assert.Empty(set.Body.Ran);
        set.Call.HangUp();
    });

    [Fact] public void RemembersForEveryDevice() => Pump.Run(async () =>
    {
        var asks = new List<string>(); var set = new Set("""{"do":"remember","text":"The owner's sister is called Mei."}""" + "\n" + """{"do":"done","text":"I'll remember that."}""");
        set.Brain.Memory = ask => { asks.Add(ask); return """{"on":true,"facts":[{"id":"a1","text":"The owner likes tea."}]}"""; };
        await set.Call.StartAsync(); set.Call.Say("my sister is called Mei"); await Until(() => set.State.Reply.Length > 0);
        Assert.Contains("[a1] The owner likes tea.", set.Brain.Turns[^1].Messages[^1].Text); Assert.Contains("MEMORY", set.Brain.Turns[^1].Rules);
        Assert.Contains(asks, a => a.Contains("\"add\":[{") && a.Contains("The owner's sister is called Mei.")); Assert.Empty(set.Body.Ran); Assert.Equal("I'll remember that.", set.State.Reply);
    });
    [Fact] public async Task MemorySaysWhenItIsOffAndRepeatsNothing()
    {
        var on = false; var notes = new Notes(_ => Task.FromResult<string?>(on ? """{"on":true,"facts":[]}""" : """{"on":false}"""));
        Assert.Equal(Notes.Off, await notes.RememberAsync("x")); Assert.Contains(Notes.Off, notes.News([]));
        on = true; Assert.Null(await notes.RememberAsync("x")); var news = notes.News([]); Assert.Contains("Nothing is saved yet.", news);
        Assert.DoesNotContain("Today is", notes.News([new(true, "hi" + news + "\nThe screen")])); Assert.Equal("Nothing saved has that id.", await notes.ForgetAsync("zz"));
        Assert.NotNull(await new Notes(_ => throw new BrainFault("service")).RememberAsync("x"));
    }
    [Fact] public void DoesWhatWasSaid() => Pump.Run(async () =>
    {
        var s = new Set("{\"do\":\"open\",\"app\":\"Notepad\"}\n{\"do\":\"look\"}", "{\"do\":\"done\",\"text\":\"Notepad is open.\"}");
        await s.Call.StartAsync(); Assert.Equal(Phase.Listening, s.State.Phase);
        s.Ears.Say("open notepad"); await Until(() => s.State.Reply == "Notepad is open." && s.State.Phase == Phase.Listening);
        Assert.Single(s.Body.Ran); Assert.Equal(2, s.Brain.Turns.Count); Assert.Contains("open notepad", s.Brain.Turns[0].Messages[^1].Text); Assert.NotNull(s.Brain.Turns[0].Messages[^1].Image);
    });
    [Fact] public void KnowsTheTimeWhereItsOwnerIs()
    {
        Assert.Equal("\nLocal time: 08:05 (Asia/Singapore, UTC+8).", Notes.Clock(new(2026, 12, 28, 8, 5, 0, TimeSpan.FromHours(8)), "Asia/Singapore"));
        Assert.EndsWith("UTC-3:30).", Notes.Clock(new(2026, 12, 28, 8, 5, 0, TimeSpan.FromMinutes(-210)), "x")); Assert.EndsWith("UTC).", Notes.Clock(new(2026, 12, 28, 8, 5, 0, TimeSpan.Zero), "x"));
    }
    [Fact] public void AQuestionMidTaskIsAnsweredAndTheTaskGoesOn() => Pump.Run(async () =>
    {
        var s = new Set("{\"do\":\"keys\",\"keys\":\"a\"}\n{\"do\":\"keys\",\"keys\":\"b\"}", "{\"do\":\"say\",\"text\":\"Typing.\"}\n{\"do\":\"keys\",\"keys\":\"b\"}\n{\"do\":\"done\",\"text\":\"Typed.\"}");
        s.Body.Do = async (_, _) => { await Task.Delay(80); return Outcome.Did(""); };
        await s.Call.StartAsync(); s.Call.Say("type"); await Until(() => s.Body.Ran.Count == 1);
        s.Ears.Say("what are you doing"); await Until(() => s.State.Reply == "Typed.");
        Assert.Equal(2, s.Brain.Turns.Count); Assert.Equal(2, s.Body.Ran.Count); Assert.Contains("then plan what is left of that request", s.Brain.Turns[1].Messages[^1].Text);
    });
    [Fact] public void AQuestionWhileWaitingDoesNotStartTheTaskAgain() => Pump.Run(async () =>
    {
        var s = new Set("{\"do\":\"keys\",\"keys\":\"a\"}\n{\"do\":\"keys\",\"keys\":\"b\"}", "{\"do\":\"say\",\"text\":\"I typed a.\"}\n{\"do\":\"ignore\"}", "{\"do\":\"keys\",\"keys\":\"b\"}\n{\"do\":\"done\",\"text\":\"Typed.\"}");
        s.Body.Do = async (_, _) => { await Task.Delay(80); return Outcome.Did(""); };
        await s.Call.StartAsync(); s.Call.Say("type"); await Until(() => s.Body.Ran.Count == 1);
        s.Ears.Say("wait"); await Until(() => s.State.Phase == Phase.Paused); s.Ears.Say("what did you do so far");
        await Until(() => s.State.Reply == "I typed a." && s.State.Phase == Phase.Paused); await Task.Delay(120); Assert.Single(s.Body.Ran); Assert.Equal(2, s.Brain.Turns.Count);
        s.Ears.Say("continue"); await Until(() => s.State.Reply == "Typed."); Assert.Contains("You answered that. Carry on with", s.Brain.Turns[2].Messages[^1].Text);
    });
    [Fact] public void StopsAPlanAtTheFirstSurprise() => Pump.Run(async () =>
    {
        var s = new Set("{\"do\":\"click\",\"on\":\"Send\"}\n{\"do\":\"keys\",\"keys\":\"enter\"}", """{"do":"answer","text":"No such button."}""") { Body = { Do = (_, _) => Task.FromResult(Outcome.Held("\"Send\" wasn't found on the screen.")) } };
        await s.Call.StartAsync(); s.Call.Say("send it"); await Until(() => s.State.Reply == "No such button.");
        Assert.Single(s.Body.Ran); Assert.Contains("wasn't found", s.Brain.Turns[1].Messages[^1].Text);
    });
    [Fact] public void StopEndsTheWork() => Pump.Run(async () =>
    {
        var s = new Set("{\"do\":\"wait\",\"for\":\"x\"}\n{\"do\":\"keys\",\"keys\":\"enter\"}") { Body = { Do = async (_, stop) => { await Task.Delay(5000, stop); return Outcome.Did(""); } } };
        await s.Call.StartAsync(); s.Call.Say("wait for x"); await Until(() => s.State.Phase == Phase.Acting);
        s.Ears.Say("stop", false); await Until(() => s.State.Phase == Phase.Listening); Assert.Single(s.Body.Ran); Assert.Equal("Stopped.", s.State.Reply); Assert.True(s.State.Live);
    });
    [Fact] public void HoldsBetweenSteps() => Pump.Run(async () =>
    {
        var go = new TaskCompletionSource();
        var s = new Set("{\"do\":\"keys\",\"keys\":\"a\"}\n{\"do\":\"keys\",\"keys\":\"b\"}\n{\"do\":\"done\",\"text\":\"Typed.\"}"); s.Body.Do = async (_, _) => { await go.Task; return Outcome.Did(""); };
        await s.Call.StartAsync(); s.Call.Say("type"); await Until(() => s.State.Phase == Phase.Acting);
        s.Call.Pause(); go.SetResult(); await Task.Delay(120); Assert.Single(s.Body.Ran); Assert.Equal(Phase.Paused, s.State.Phase);
        s.Call.Resume(); await Until(() => s.State.Reply == "Typed."); Assert.Equal(2, s.Body.Ran.Count);
    });
    [Fact] public void NothingIsSentWhileTheTextFieldIsOpen() => Pump.Run(async () =>
    {
        var s = new Set("{\"do\":\"keys\",\"keys\":\"a\"}\n{\"do\":\"keys\",\"keys\":\"b\"}\n{\"do\":\"done\",\"text\":\"Typed.\"}"); s.Body.Do = (_, _) => { if (s.Body.Ran.Count == 1) s.Call.Composing = true; return Task.FromResult(Outcome.Did("")); };
        await s.Call.StartAsync(); s.Call.Say("type"); await Until(() => s.Body.Ran.Count == 1); await Task.Delay(120); Assert.Single(s.Body.Ran);
        s.Call.Composing = false; await Until(() => s.State.Reply == "Typed."); Assert.Equal(2, s.Body.Ran.Count); Assert.Single(s.Brain.Turns);
    });
    [Fact] public void WhatWasTypedReplacesTheStepThatWaitedForIt() => Pump.Run(async () =>
    {
        var s = new Set("{\"do\":\"keys\",\"keys\":\"a\"}\n{\"do\":\"keys\",\"keys\":\"b\"}", "{\"do\":\"answer\",\"text\":\"The other one.\"}"); s.Body.Do = (_, _) => { if (s.Body.Ran.Count == 1) s.Call.Composing = true; return Task.FromResult(Outcome.Did("")); };
        await s.Call.StartAsync(); s.Call.Say("type"); await Until(() => s.Body.Ran.Count == 1);
        s.Call.Say("no, the other one"); s.Call.Composing = false; await Until(() => s.State.Reply == "The other one."); Assert.Single(s.Body.Ran);
    });
    [Fact] public void TypedCallsWorkWithoutAMicrophone() => Pump.Run(async () =>
    {
        var s = new Set("{\"do\":\"answer\",\"text\":\"It says Untitled.\"}") { Ears = { Refuse = "There is no microphone." } };
        await s.Call.StartAsync(); Assert.True(s.State.Muted); Assert.True(s.State.Live); s.Call.Say("what does it say"); await Until(() => s.State.Reply == "It says Untitled.");
    });
    [Fact] public void ALateVoiceIsStillItsOwn() => Pump.Run(async () =>
    {
        double now = 0; var state = new CallState(); var ears = new FakeEars(); var voice = new LateVoice(); var brain = new FakeBrain("{\"do\":\"ask\",\"text\":\"Twelve times what number?\"}", """{"do":"answer","text":"108"}""");
        var call = new Call(new FakeBody(), state, brain, ears, voice, _ => [1], () => now);
        await call.StartAsync(); call.Say("work it out"); await Until(() => state.Phase == Phase.Speaking);
        // It took six seconds to begin, then the microphone hears it.
        now = 6; ears.Say("twelve times what", false); ears.Say("twelve times what number"); await Task.Delay(60); now = 8; voice.Set(false); now = 9; ears.Say("times what number"); await Task.Delay(60);
        Assert.Single(brain.Turns); Assert.Equal(Phase.Listening, state.Phase);
        ears.Say("times nine"); await Until(() => brain.Turns.Count == 2);
    });
    [Fact] public void SaysWhySomethingFailed() => Pump.Run(async () =>
    {
        var s = new Set(new BrainFault("allowance")); await s.Call.StartAsync(); s.Call.Say("hi"); await Until(() => s.State.Phase == Phase.Failed); Assert.Equal(Brain.Told(new BrainFault("allowance")), s.State.Trouble);
    });
    [Fact] public void OnlyOneRecoveryTurn() => Pump.Run(async () =>
    {
        const string click = """{"do":"click","on":"Missing"}""";
        var s = new Set(click, click, click, """{"do":"answer","text":"Not there"}""");
        s.Body.Do = (_, _) => Task.FromResult(Outcome.Held("Missing"));
        await s.Call.StartAsync(); s.Call.Say("find it"); await Until(() => s.State.Reply == "Not there");
        Assert.Equal(new[] { false, false, true, false }, s.Brain.Turns.Select(t => t.Harder));
        s.Call.HangUp();
    });
    [Fact] public void ProofSurvivesLook() => Pump.Run(async () =>
    {
        foreach (var (result, count) in new[] { (Outcome.Sent(""), 3), (Outcome.Did(""), 2) })
        {
            var s = new Set("{\"do\":\"click\",\"on\":\"Save\"}\n{\"do\":\"look\"}", """{"do":"done","text":"Saved"}""", """{"do":"done","text":"Couldn’t confirm"}""");
            s.Body.Still = true; s.Body.Do = (_, _) => Task.FromResult(result);
            await s.Call.StartAsync(); s.Call.Say("save"); await Until(() => s.State.Reply.Length > 0);
            Assert.Equal(count, s.Brain.Turns.Count); Assert.Equal(count, s.Body.Used.Count); Assert.Single(s.Body.Ran);
            s.Call.HangUp();
        }
    });
    [Fact] public void DoneIsOnlySaidAfterSomethingWasSeen() => Pump.Run(async () =>
    {
        foreach (var (outcome, changes, asked, looks) in new[] { (Outcome.Sent(""), false, 2, 3), (Outcome.Sent(""), true, 1, 2), (Outcome.Did("Saved."), false, 1, 1) })
        {
            var state = new CallState(); var brain = new FakeBrain("{\"do\":\"keys\",\"keys\":\"ctrl+s\"}\n{\"do\":\"done\",\"text\":\"It is saved.\"}", "{\"do\":\"done\",\"text\":\"I couldn't see a change.\"}");
            var body = new StillBody(outcome, changes);
            var call = new Call(body, state, brain, new FakeEars(), new LateVoice(), _ => [1]);
            await call.StartAsync(); call.Say("save it"); await Until(() => state.Reply.Length > 0);
            Assert.Equal(looks, body.Looks); Assert.Equal(asked, brain.Turns.Count); Assert.Equal(asked == 2 ? "I couldn't see a change." : "It is saved.", state.Reply);
            if (asked == 2) Assert.Contains("Nothing shows that the last step did anything", brain.Turns[1].Messages[^1].Text);
            call.HangUp();
        }
    });
    [Fact] public void OnlyAGoodbyeHangsUp() => Pump.Run(async () =>
    {
        var s = new Set("{\"do\":\"hangup\",\"heard\":\"goodbye\"}", "{\"do\":\"done\",\"text\":\"Done.\"}", "{\"do\":\"hangup\",\"heard\":\"goodbye\"}");
        await s.Call.StartAsync(); s.Call.Say("open notepad"); await Until(() => s.State.Reply == "Done." && s.State.Phase == Phase.Listening); s.Call.Say("goodbye"); await Until(() => s.State.Phase == Phase.Idle);
    });
}

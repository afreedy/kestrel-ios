using System.Diagnostics;
using System.Threading.Channels;
namespace Kestrel;

/// <summary>One call: words, a look, a streamed plan, its steps, and a new plan after any
/// surprise. Everything here runs on one thread.</summary>
public sealed class Call(IBody body, CallState state, IBrain brain, IEars ears, IVoice voice, Func<Frame, byte[]?> photo, Func<double>? clock = null, SkillDesk? skills = null, GuideDesk? guides = null)
{
    /// <summary>Timings and outcomes for --ask. Not set in ordinary use.</summary>
    public static Action<string>? OnNote;

    static readonly ModelTurn.Message dropped = new(false, """{"do":"say","text":"I stopped there, because the owner said something new."}""");
    readonly Func<double> clock = clock ?? (() => Stopwatch.GetTimestamp() / (double)Stopwatch.Frequency);
    double Now => clock();

    sealed class Job { public required CancellationTokenSource Stop; public Task Task = Task.CompletedTask; }

    bool active, paused, earsRefused; Phase phaseHeld = Phase.Thinking; int epoch;
    string? pendingTyped; double heldUntil; TaskCompletionSource released = new();
    Job? work; EarlyPlan? early; CancellationTokenSource live = new();
    List<ModelTurn.Message> history = []; List<string> job = [];
    readonly Notes notes = new(brain.MemoryAsync);
    /// <summary>Where things normally are in Windows. Without a file nothing is kept.</summary>
    readonly GuideDesk guides = guides ?? new();
    /// <summary>What Kestrel learned to do, here or on another device. Only a desk that is kept has its tasks reviewed.</summary>
    readonly SkillDesk skills = skills ?? new(_ => Task.FromResult<string?>(null)); readonly bool reviews = skills is not null; string front = "";
    readonly List<Echo> spoken = []; (Steer Steer, double At)? steered; EndGuard ends = new();
    (double At, Look Look)? prewarmed; int lookEpoch;

    public IReadOnlyList<ModelTurn.Message> History => history;
    bool Held => paused || composing || Now < heldUntil;
    bool composing;
    /// <summary>The owner has the text field open. Nothing is sent meanwhile, or their keys and Kestrel's would mix.</summary>
    public bool Composing { get => composing; set { composing = value; if (!value) Release(); } }

    public bool Muted
    {
        get => state.Muted;
        set { bool now = earsRefused || value; state.Muted = now; ears.Muted = now; if (now) state.Level = 0; }
    }

    // MARK: Start and end

    public async Task StartAsync()
    {
        if (active) return;
        active = true; paused = earsRefused = false; int mine = ++epoch;
        live = new(); heldUntil = 0; history = []; job = []; spoken.Clear(); steered = null; ends = new(); prewarmed = null;
        int startLook = ++lookEpoch;
        brain.NewSession();
        state.Heard = state.Step = state.Reply = state.Trouble = ""; state.Steps = 0; state.Level = 0; state.Pointer = null;
        state.Phase = Phase.Starting;

        var home = SynchronizationContext.Current ?? throw new InvalidOperationException("A call needs a thread of its own.");
        body.OnPoint = (point, kind) => home.Post(_ => { if (active && epoch == mine) { state.Pointing = kind; state.Pointer = point; } }, null);
        ears.Muted = state.Muted;
        ears.OnLevel = level => { if (active && epoch == mine) state.Level = state.Muted ? 0 : level; };
        voice.OnSpeakingChange = speaking =>
        {
            if (!active || epoch != mine) return;
            if (!speaking) foreach (var s in spoken) s.Sounding(Now);
            if (speaking) { if (work is null && !paused && !Failed) state.Phase = Phase.Speaking; }
            else if (state.Phase == Phase.Speaking) state.Phase = Phase.Listening;
        };

        // The model gets ready and the screen is seen while the microphone opens.
        _ = Warm(mine, startLook);
        if (pendingTyped is { } queued) { pendingTyped = null; Say(queued); }
        try
        {
            var stream = await ears.OpenAsync();
            if (!active || epoch != mine) { ears.Close(); return; }
            Settle();
            _ = Listen(stream, mine);
        }
        catch (Exception e) when (e is not OperationCanceledException)
        {
            if (!active || epoch != mine) return;
            if (e is EarsRefused)
            {
                // The call goes on for typed requests.
                earsRefused = true; ears.Close(); state.Muted = true; state.Level = 0;
                if (state.Reply.Length == 0) state.Reply = e.Message;
                Settle();
            }
            else Fail(e is Trouble ? e.Message : "The microphone couldn’t start.");
        }
    }
    void Settle() { if (work is null && !paused && !Failed) state.Phase = voice.IsSpeaking ? Phase.Speaking : Phase.Listening; }
    async Task Warm(int mine, int startLook)
    {
        _ = brain.WarmAsync(Prompt.Rules); _ = ears.PrewarmAsync();
        try
        {
            var look = await body.LookAsync(live.Token);
            if (active && epoch == mine && lookEpoch == startLook) prewarmed = (Now, look);
        }
        catch (Exception e) when (e is OperationCanceledException or Trouble) { }
    }

    public void HangUp() { Shut(); state.Phase = Phase.Idle; state.Heard = ""; }
    void Shut()
    {
        active = paused = composing = earsRefused = false; epoch++; pendingTyped = null; heldUntil = 0;
        Release();
        live.Cancel(); early?.Cancel(); early = null; work?.Stop.Cancel(); work = null;
        body.OnPoint = null; ears.OnLevel = null; ears.Close(); voice.OnSpeakingChange = null; voice.Stop(); brain.Close();
        body.ClearDrawings();
        spoken.Clear(); job = []; prewarmed = null;
        state.Step = ""; state.Level = 0; state.Pointer = null;
    }
    void Fail(string message) { Shut(); state.Reply = state.Trouble = message; state.Phase = Phase.Failed; }
    bool Failed => state.Phase == Phase.Failed;

    /// <summary>Typed instead of said.</summary>
    public void Say(string text)
    {
        var words = text.Trim();
        if (words.Length is 0 or > 4000) return;
        if (!active) { if (state.Phase == Phase.Starting) pendingTyped = words; return; }
        state.Heard = words;
        if (Steering.Read(words) is { } word && Steer(word)) return;
        voice.Stop(); spoken.Clear(); ends.Moved();
        Begin(words);
    }
    public void Pause()
    {
        if (!active) return;
        if (work is not null) Steer(Kestrel.Steer.Wait);
        else { paused = true; voice.Stop(); state.Phase = Phase.Paused; }
    }
    public void Resume()
    {
        if (!active) return;
        if (work is not null) Steer(Kestrel.Steer.GoOn);
        else if (paused) { paused = false; Release(); state.Phase = Phase.Listening; }
    }

    // MARK: Listening

    async Task Listen(ChannelReader<Heard> stream, int mine)
    {
        try
        {
            await foreach (var heard in stream.ReadAllAsync()) { if (!active || epoch != mine) return; Hear(heard); }
            if (active && epoch == mine) Fail("Listening stopped unexpectedly.");
        }
        catch (Exception e) when (active && epoch == mine) { Fail(e is Trouble ? e.Message : "Listening stopped working."); }
        catch (Exception) { }
    }
    void Hear(Heard heard)
    {
        if (voice.IsSpeaking) foreach (var s in spoken) s.Sounding(Now);
        spoken.RemoveAll(s => s.Over(Now));
        var words = spoken.Select(s => s.After(heard.Text)).FirstOrDefault(w => w is not null) ?? heard.Text;
        if (!words.Any(char.IsLetterOrDigit)) return;
        if (work is null && spoken.Count > 0 && spoken.All(s => s.Stopped(words))) { voice.Stop(); return; }
        if (spoken.Any(s => heard.Final ? s.Matches(words) || s.Murmurs(words, Now) : s.MatchesInterim(words))) return;

        state.Heard = words;
        var word = Steering.Read(words);
        if (!heard.Final)
        {
            // "Stop" works before the sentence is over.
            bool again(Steer s) { if (steered is { } b && b.Steer == s && Now - b.At <= 2.5) return true; steered = (s, Now); return false; }
            if (work is not null && word is Kestrel.Steer.Stop or Kestrel.Steer.Wait && work is not null) { if (!again(word.Value)) { spoken.Clear(); voice.Stop(); Steer(word.Value); } return; }
            if (work is null && spoken.Count > 0 && word is Kestrel.Steer.Stop) { if (!again(word.Value)) { spoken.Clear(); voice.Stop(); } return; }
            if (paused && word is Kestrel.Steer.GoOn) { if (!again(word.Value)) Steer(word.Value); return; }
            if (spoken.Count > 0 && spoken.All(s => s.Interrupted(words))) { spoken.Clear(); voice.Stop(); }
            if (heard.Pause) { if (work is not null) heldUntil = Now + 1.5; PlanEarly(words); }
            return;
        }
        if (steered is { } before) { steered = null; if (word == before.Steer && Now - before.At < 3) return; }
        if (word is { } said && Steer(said)) return;
        spoken.Clear(); voice.Stop(); ends.Moved();
        Begin(words);
    }

    // MARK: Steering

    bool Steer(Steer word)
    {
        if (work is not { } before)
        {
            if (word != Kestrel.Steer.GoOn || !paused) return false;
            paused = false; Release(); state.Phase = Phase.Listening;
            return true;
        }
        heldUntil = 0;
        switch (word)
        {
            case Kestrel.Steer.Wait:
                voice.Stop();
                if (state.Phase != Phase.Paused) phaseHeld = state.Phase;
                paused = true; state.Phase = Phase.Paused;
                break;
            case Kestrel.Steer.GoOn:
                paused = false; Release();
                if (state.Phase == Phase.Paused) state.Phase = phaseHeld;
                break;
            case Kestrel.Steer.Stop:
                voice.Stop(); early?.Cancel(); early = null; before.Stop.Cancel(); job = []; paused = false; Release();
                state.Step = ""; state.Pointer = null; body.ClearDrawings();
                var closing = new Job { Stop = new() }; work = closing;
                closing.Task = finish();
                async Task finish()
                {
                    await Quiet(before.Task);
                    if (closing.Stop.IsCancellationRequested || work != closing) return;
                    work = null;
                    if (active) state.Phase = voice.IsSpeaking ? Phase.Speaking : Phase.Listening;
                }
                Tell("Stopped.");
                break;
        }
        return true;
    }
    static async Task Quiet(Task task) { try { await task; } catch (OperationCanceledException) { } }
    void Release() { var old = released; released = new(TaskCreationOptions.RunContinuationsAsynchronously); old.TrySetResult(); }
    /// <summary>Waits while its owner holds it. Whether it had to.</summary>
    async Task<bool> Waited(CancellationToken stop)
    {
        if (!Held) return false;
        while (active && Held)
        {
            var go = released.Task;
            if (paused || composing) await go.WaitAsync(stop); else await Task.WhenAny(go, Task.Delay(TimeSpan.FromSeconds(Math.Max(0.01, heldUntil - Now)), stop));
            stop.ThrowIfCancellationRequested();
        }
        return true;
    }

    // MARK: Planning before the sentence is over

    sealed record Ready(Channel<string> Lines, PlanReader Reader, CancellationTokenSource Stop, Look Look, string Text, ScreenList List);
    sealed record EarlyPlan(string Words, int Known, double At, CancellationTokenSource Stop, Task<Ready?> Prepared) { public void Cancel() => Stop.Cancel(); }

    static string Plain(string text)
    {
        var words = Steering.Words(text);
        while (words.Count > 1 && words[0] is "hey" or "ok" or "okay" or "please" or "now" or "kestrel" && words.Count > 1) words.RemoveAt(0);
        while (words.Count > 1 && words[^1] is "please" or "now" or "thanks" && words.Count > 1) words.RemoveAt(words.Count - 1);
        return string.Concat(words);
    }
    void PlanEarly(string words)
    {
        var plain = Plain(words);
        if (!active || plain.Length == 0 || early?.Words == plain || Steering.Read(words) is not null) return;
        early?.Cancel();
        if (DrawingRequest.From(words).Direct is not null || work is null && skills.Ready(words, front) is not null) { early = null; return; }
        List<string> during = work is null ? [] : job; bool waiting = paused; var before = history.ToList();
        if (before.Count > 0 && before[^1].Owner) before.Add(dropped);
        var stop = CancellationTokenSource.CreateLinkedTokenSource(live.Token);
        early = new(plain, before.Count, Now, stop, prepare());
        async Task<Ready?> prepare()
        {
            try
            {
                var news = notes.RefreshAsync(); var look = await body.LookAsync(stop.Token); var image = await Task.Run(() => photo(look.Image), stop.Token); await news;
                if (image is null) return null;
                var text = Prompt.Asked(words, during, waiting) + (DrawingRequest.From(words).Guidance ? "" : Known(words, look.App, [], [])) + notes.News(before) + "\n" + Prompt.Context(look, true);
                var list = new ScreenList(look);
                return Ask([.. before, new(true, text + list.Told(), image)], look, text, list, stop);
            }
            catch (Exception e) when (e is OperationCanceledException or Trouble) { return null; }
        }
    }
    /// <summary>Lines are kept as they come, so a slow step never holds up the reading.</summary>
    Ready Ask(IReadOnlyList<ModelTurn.Message> messages, Look look, string text, ScreenList list, CancellationTokenSource stop, bool harder = false)
    {
        var lines = Channel.CreateUnbounded<string>(); var reader = new PlanReader();
        _ = Task.Run(async () =>
        {
            try
            {
                await foreach (var piece in brain.AskAsync(new(Prompt.Rules, messages, Harder: harder), stop.Token)) foreach (var line in reader.Add(piece)) lines.Writer.TryWrite(line);
                foreach (var line in reader.Finish()) lines.Writer.TryWrite(line);
                lines.Writer.TryComplete();
            }
            catch (Exception e) { lines.Writer.TryComplete(e); }
        });
        return new(lines, reader, stop, look, text, list);
    }
    /// <summary>What was learned, and where the guide says it is when nobody did it here before. What was given is added to the lists.</summary>
    string Known(string words, string app, List<string> offered, List<Guide> guided)
    {
        var learned = skills.Hints(words, app); var guide = guides.Hints(words, app, known: skills.Proven(learned.Given, words));
        offered.AddRange(learned.Given); guided.AddRange(guide.Given);
        return learned.Text + guide.Text;
    }
    async Task<Ready?> TakeEarly(string words)
    {
        if (early is not { } kept) return null;
        early = null;
        int expected = history.Count > 0 && history[^1].Owner ? history.Count + 1 : history.Count;
        if (kept.Words != Plain(words) || kept.Known != expected) { kept.Cancel(); return null; }
        var ready = await kept.Prepared;
        if (ready is not null) OnNote?.Invoke($"plan started {(Now - kept.At) * 1000:0} ms early");
        return ready;
    }

    // MARK: The request

    void Begin(string words)
    {
        var before = work; before?.Stop.Cancel();
        body.ClearDrawings();
        List<string> unfinished = before is null ? [] : job; bool wasPaused = paused;
        heldUntil = 0; Release();
        job = [.. unfinished.Append(words).TakeLast(4)];
        state.Step = "";
        var mine = new Job { Stop = CancellationTokenSource.CreateLinkedTokenSource(live.Token) }; work = mine;
        mine.Task = run();
        async Task run()
        {
            // A step under way is finished first.
            if (before is not null) await Quiet(before.Task);
            var stop = mine.Stop.Token;
            if (stop.IsCancellationRequested || !active) return;
            paused = false;
            try { await Serve(words, unfinished, wasPaused, stop); }
            catch (OperationCanceledException) { return; }
            catch (Exception e) { OnNote?.Invoke(e.ToString()); if (work == mine) Fail("Something went wrong in Kestrel."); return; }
            if (stop.IsCancellationRequested || work != mine) return;
            work = null; job = []; state.Step = ""; state.Pointer = null;
            if (active) state.Phase = voice.IsSpeaking ? Phase.Speaking : paused ? Phase.Paused : Phase.Listening;
        }
    }

    async Task Serve(string words, List<string> during, bool wasPaused, CancellationToken stop)
    {
        var did = new List<SkillDesk.Did>(); var offered = new List<string>(); var guided = new List<Guide>(); var looked = new List<(string Label, bool Verified, bool Missing)>(); var ending = SkillDesk.End.Stopped; bool whole0 = during.Count == 0; string? study = null;
        var text = Prompt.Asked(words, during, wasPaused); bool kept = false, answered = false; ModelTurn.Message? request = null;
        try
        {
            var drawing = DrawingRequest.From(words);
            bool marked = false, corrected = false;
            if (drawing.Direct is { } direct)
            {
                early?.Cancel(); early = null;
                state.Phase = Phase.Acting; state.Step = direct.Told!;
                var began = Now;
                var result = await body.RunAsync(direct, stop);
                stop.ThrowIfCancellationRequested();
                OnNote?.Invoke($"Local ink {result.Kind} in {(Now - began) * 1000:0} ms");
                if (result.Fine) { state.Steps++; return; }
                prewarmed = null; lookEpoch++;
            }
            var proof = new FinishProof(words);
            var all = new List<(Step Step, Outcome Outcome)>();
            if (whole0 && !drawing.Guidance && drawing.Shape is null)
            {
                study = SkillDesk.Study(words, [front], front);
                if (study is null && skills.Ready(words, front) is { } command)
                {
                    early?.Cancel(); early = null;
                    for (int i = 0; i < command.Lines.Count; i++)
                    {
                        await Waited(stop); if (!active) return;
                        var step = Step.Read(command.Lines[i]); state.Phase = Phase.Acting; state.Step = step.Told ?? "";
                        bool commits = SkillSteps.Body(step.Line) is { } body0 && SkillSteps.Commits(body0);
                        var result = commits && !SkillDesk.Cleared(command.Lines, i, words, (await body.LookAsync(stop)).Items.Select(t => t.Words)) ? Outcome.Held("What this is about isn't on the screen. Check it first.") : await body.RunAsync(step, stop);
                        all.Add((step, result)); prewarmed = null; lookEpoch++;
                        stop.ThrowIfCancellationRequested();
                        if (!result.Fine) break;
                        state.Steps++;
                    }
                    bool worked = all.Count == command.Lines.Count && all[^1].Outcome.Fine;
                    // Sent without being seen to work counts neither for nor against it.
                    if (!worked || all.Last(a => a.Step.Acts).Outcome.Verified) skills.Ran(command, worked);
                    // Only what was seen to work became a route, so it ends without the model.
                    if (worked) { history.Add(new(true, Prompt.Asked(words))); history.Add(new(false, """{"do":"done"}""")); history = ModelTurn.Shortened(history, null); return; }
                    text += "\nA saved route was tried. " + Prompt.Report(all); proof.Note(all);
                }
            }
            (Look Look, byte[] Outline)? before = null;
            int strikes = 0, blanks = 0; var headway = new Headway(Now, words); var trail = new Trail(); List<string> lastSteps = [];
            var ready = await TakeEarly(words);
            early?.Cancel(); early = null;
            if (!drawing.Guidance)
            {
                skills.Sync(); text += Known(words, front, offered, guided);
                if (study is not null) { text += SkillDesk.Studying(study); ready?.Stop.Cancel(); ready = null; }
            }
            if (ready is null) { await notes.RefreshAsync(); text += notes.News(history); }

            while (active)
            {
                stop.ThrowIfCancellationRequested();
                if (await Waited(stop)) headway.Rested(Now);
                if (!active) return;
                if (headway.Verdict(Now) is { } why) { answered = true; Tell(why); return; }
                // The last step stays readable until the next one.
                state.Phase = Phase.Thinking;

                var plan = ready; ready = null;
                if (plan is null)
                {
                    if (await Capture(!kept, stop) is not { } look) { answered = true; return; }
                    var image = await Task.Run(() => photo(look.Image), stop);
                    if (image is null) { answered = true; Fail("I couldn’t read the screen."); return; }
                    var sentText = text + "\n" + Prompt.Context(look, !kept);
                    // The list goes with this picture only, so the history keeps the words without it.
                    var list = new ScreenList(look);
                    plan = Ask([.. history, new(true, sentText + list.Told(), image)], look, sentText, list, CancellationTokenSource.CreateLinkedTokenSource(live.Token), headway.TakeHarder());
                }
                else { lookEpoch++; prewarmed = null; }
                // An early plan goes with the picture it was made from, not with the newest one.
                body.Use(plan.Look);
                var picture = plan.Look.Image; front = plan.Look.App;
                var outline = await Task.Run(() => Patch.Outline(picture), stop);
                bool newPlace = trail.Leads(plan.Look, outline, lastSteps);

                double asking = Now; bool first = true, whole = false, over = false;
                var trace = new List<(Step Step, Outcome Outcome)>(); var wrote = new List<string>();
                try
                {
                    await foreach (var raw in plan.Lines.Reader.ReadAllAsync(stop))
                    {
                        // Lines that are already here come without asking whether the owner said something new.
                        stop.ThrowIfCancellationRequested();
                        if (first) { first = false; OnNote?.Invoke($"first line after {(Now - asking) * 1000:0} ms"); }
                        wrote.Add(raw);
                        Step step;
                        try { step = plan.List.Named(Step.Read(raw)); }
                        catch (Refused e) { trace.Add((new(new Act.LookAgain(), null, raw), Outcome.Held(e.Message))); break; }
                        if (drawing.Guidance && (step.Acts || step.Act is Act.Remember or Act.Forget or Act.Learn))
                        {
                            trace.Add((step, Outcome.Held("Only draw or explain. Leave the app untouched.")));
                            break;
                        }
                        if (step.Act is Act.Draw draw)
                        {
                            if (!marked && drawing.Shape is "circle" or "highlight" &&
                                (draw.Ink.Area is null || draw.Ink.Shape != drawing.Shape))
                            {
                                trace.Add((step, Outcome.Held(drawing.Instruction)));
                                break;
                            }
                            step = step with { Act = draw with { Source = picture } };
                        }
                        if (step.Act is Act.Say && drawing.Shape != null && !marked) continue;
                        if (step.Act is Act.Say say) { Tell(say.Text); trace.Add((step, Outcome.Did(""))); continue; }
                        if (step.Ends || step.Act is Act.LookAgain) { trace.Add((step, Outcome.Did(""))); whole = true; break; }
                        if (study is not null && SkillDesk.StudyHolds(raw) is { } why0) { trace.Add((step, Outcome.Held(why0))); break; }
                        // Being held never interrupts a step, only what comes after it.
                        if (await Waited(stop)) headway.Rested(Now);
                        if (!active) return;
                        state.Phase = Phase.Acting; state.Step = step.Told ?? "";
                        double began = Now; var outcome = step.Act switch
                        {
                            Act.Remember a => await notes.RememberAsync(a.Text) is { } trouble ? Outcome.Held(trouble) : Outcome.Did(""),
                            Act.Forget a => await notes.ForgetAsync(a.Id) is { } trouble ? Outcome.Held(trouble) : Outcome.Did(""),
                            Act.Learn a => skills.Learn(a.Line) is { } trouble ? Outcome.Held(trouble) : Outcome.Did(""),
                            _ => await body.RunAsync(step, stop),
                        };
                        if (step.Act is Act.Open opened && outcome.Fine) front = opened.App;
                        if (step.Label is { } label) looked.Add((label, outcome.Verified, !outcome.Fine && outcome.Note.Contains(Finder.Missing)));
                        did.Add(new(step.Line, step.Acts, outcome.Fine, outcome.Verified, outcome.Note, front));
                        OnNote?.Invoke($"{outcome.Kind} in {(Now - began) * 1000:0} ms: {raw}{(outcome.Note.Length > 0 ? "  · " + outcome.Note : "")}");
                        if (step.Acts || step.Told is not null) state.Steps++;
                        if (outcome.Fine && step.Act is Act.Draw { Ink.Shape: not "label" }) marked = true;
                        if (outcome.Fine && step.Act is Act.Clear) marked = false;
                        trace.Add((step, outcome));
                        if (!outcome.Fine || trace.Count >= 90) break;
                    }
                    strikes = 0;
                }
                catch (Exception e) when (e is not OperationCanceledException && active && !stop.IsCancellationRequested)
                {
                    over = true; strikes++;
                    if (trace.Count == 0)
                    {
                        if (e is BrainFault { Fatal: true } || strikes > 2) { answered = true; Fail(brain.Explain(e)); return; }
                        await Task.Delay(300, stop);
                        continue;
                    }
                }
                finally
                {
                    // A finished plan's last words are let through, so the session can go on.
                    if (whole && !stop.IsCancellationRequested) plan.Stop.CancelAfter(2000); else if (!over) plan.Stop.Cancel();
                }
                stop.ThrowIfCancellationRequested();
                if (!active) return;
                kept = true; history.Add(new(true, plan.Text)); request ??= history[^1];

                if (drawing.Shape != null && !marked && trace.LastOrDefault().Step?.Act is not Act.Ask)
                {
                    history.Add(new(false, wrote.Count == 0 ? """{"do":"look"}""" : string.Join("\n", wrote)));
                    if (corrected) { answered = true; Tell("I couldn’t draw that. Can you describe it another way?", true); return; }
                    corrected = true;
                    text = "No ink appeared. " + trace.LastOrDefault().Outcome.Note + " " + drawing.Instruction;
                    continue;
                }
                if (wrote.Count == 0)
                {
                    var said = plan.Reader.Stray.Trim();
                    history.Add(new(false, said.Length == 0 ? """{"do":"look"}""" : said));
                    if (said.Length > 0) { answered = true; Tell(said); return; }
                    text = "That wasn't a plan. Answer with one JSON object on each line.";
                    if (++blanks > 3) { answered = true; Tell("I couldn’t work that out."); return; }
                    continue;
                }
                blanks = 0;
                history.Add(new(false, string.Join("\n", wrote)));
                history = ModelTurn.Shortened(history, request);
                lastSteps = [.. trace.Where(t => t.Step.Acts && t.Outcome.Fine).Select(t => t.Step.Line)];
                headway.Turn(newPlace, Now);
                proof.Note(trace);
                bool input = trace.Any(t => t.Step.Acts);
                if (input) before = (plan.Look, outline);

                var end = trace.LastOrDefault().Step;
                bool missing = end?.Act is Act.Done && end.Line.Contains("\"saved\"") &&
                    await FinishProof.Missing(SkillSteps.Body(end.Line)?.The("saved"));
                if (end?.Act is Act.Done && proof.Pending && before is { } was && !await Same(was, input ? null : plan.Look, stop)) proof.Changed();
                stop.ThrowIfCancellationRequested();
                switch (end?.Act)
                {
                    case Act.Done done when proof.NeedsLook(done.Text, input ? null : plan.Look, missing):
                        text = Prompt.Report(trace[..^1]) + (missing ? " The named file is missing." : "") + Prompt.Unseen;
                        continue;
                    case Act.Done when proof.Conflict:
                        answered = true; Tell("I couldn’t confirm that it’s finished."); return;
                    case Act.Done done: answered = true; ending = trace.LastOrDefault(t => t.Step.Acts) is { Step: not null, Outcome.Fine: false } ? SkillDesk.End.Stopped : SkillDesk.End.Done; if (done.Text.Length > 0) Tell(done.Text); return;
                    case Act.Answer when trace.Any(t => t.Step.Acts):
                        // An answer is only good from a picture it has seen.
                        text = Prompt.Report(trace[..^1]) + " Your answer wasn't given, because you hadn't seen this picture yet. Read it now.";
                        continue;
                    case Act.Answer answer: answered = true; ending = SkillDesk.End.Answered; Tell(answer.Text); return;
                    case Act.Ask ask: answered = true; Tell(ask.Text, true); return;
                    case Act.Ignore when during.Count > 0:
                        text = Prompt.CarryOn(during, trace.Any(t => t.Step.Act is Act.Say)); request = null; during = [];
                        if (wasPaused) { paused = true; state.Phase = Phase.Paused; }
                        continue;
                    case Act.Ignore: answered = true; return;
                    case Act.HangUp bye:
                        if (Steering.Farewell(bye.Heard, words) && ends.MayHangUp()) { answered = true; HangUp(); return; }
                        text = "The owner didn't ask to end the call.";
                        continue;
                }
                var lastInput = trace.LastOrDefault(t => t.Step.Acts || t.Step.Act is Act.Wait or Act.Draw || !t.Outcome.Fine);
                headway.Observe(Headway.LoopKey(lastInput.Step), outline, trace.Any(t => !t.Outcome.Fine));
                bool sent = trace.Any(t => t.Step.Acts);
                text = Prompt.Report(trace, sent && lastSteps.Count == 0) + (headway.Harder ? Prompt.Careful : "");
                if (!drawing.Guidance && trace.LastOrDefault(t => t.Step.Acts) is { Step: { } last } act)
                {
                    var more = skills.Hints(act.Outcome.Fine ? words : $"{words} {last.Told}", front, offered, !act.Outcome.Fine); offered.AddRange(more.Given);
                    if (more.Text.Length > 0) text = more.Text[1..] + "\n" + text;
                    // The words of the step that failed may be what the guide calls something else.
                    if (!act.Outcome.Fine)
                    {
                        var guide = guides.Hints($"{words} {last.Label}", front, guided); guided.AddRange(guide.Given);
                        if (guide.Text.Length > 0) text = guide.Text[1..] + "\n" + text;
                    }
                }
            }
        }
        finally
        {
            if (kept && !answered) history.Add(dropped);
            // What the steps teach is written down however this ends.
            if (did.Count > 0) { guides.Learn(guided, looked, ending is not SkillDesk.End.Stopped); skills.Finish(words, did, ending, offered, whole0 && study is null); if (reviews) skills.ReviewAll(turn => brain.AskAsync(turn, default)); }
        }
    }

    /// <summary>Whether the screen still is what it was, in the picture and in its list.</summary>
    async Task<bool> Same((Look Look, byte[] Outline) was, Look? now, CancellationToken stop)
    {
        try { now ??= await body.LookAsync(stop); } catch (Exception e) when (e is not OperationCanceledException) { return true; }
        return now.App == was.Look.App && now.Window == was.Look.Window && now.Focus == was.Look.Focus && now.Items.SequenceEqual(was.Look.Items) && !await Task.Run(() => Patch.Differs(was.Outline, Patch.Outline(now.Image)), stop);
    }
    async Task<Look?> Capture(bool allowPrewarmed, CancellationToken stop)
    {
        lookEpoch++; var had = prewarmed; prewarmed = null;
        if (allowPrewarmed && had is { } fresh && Now - fresh.At < 0.8) return fresh.Look;
        for (int attempt = 0; ; attempt++)
        {
            double start = Now;
            try { var look = await body.LookAsync(stop); OnNote?.Invoke($"look {(Now - start) * 1000:0} ms, {look.Items.Count} items, {look.App}"); return look; }
            catch (Exception e) when (e is not OperationCanceledException)
            {
                if (!active) return null;
                if (attempt == 0) { await Task.Delay(100, stop); continue; }
                Fail(e is Trouble ? e.Message : "I couldn’t see the screen.");
                return null;
            }
        }
    }

    void Tell(string words, bool question = false)
    {
        var told = Step.Cut(words, 2048);
        ends.Said(question || told.EndsWith('?'));
        state.Reply = told;
        if (voice.Enabled) { spoken.Add(new(told, Now)); voice.Say(told); }
    }

    /// <summary>A model may not hang up right after asking something.</summary>
    sealed class EndGuard
    {
        bool waiting; int refused;
        public void Said(bool question) => waiting = question;
        public void Moved() { waiting = false; refused = 0; }
        public bool MayHangUp() => !waiting || refused++ >= 2;
    }
}

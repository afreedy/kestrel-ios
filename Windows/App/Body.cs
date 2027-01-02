using System.Diagnostics;
namespace Kestrel;

/// <summary>Eyes and hands of Kestrel for Windows.</summary>
sealed class Body : IBody
{
    readonly DrawingOverlay overlay = new();
    // Speculative and final captures can finish in either order. Bind ink to the
    // exact frame the planner received, without retaining old screen images.
    sealed record Scene(Front Front, Box Bounds, Box[] Secrets, Seen Seen);
    readonly System.Runtime.CompilerServices.ConditionalWeakTable<Frame, Scene> scenes = new();
    public void ClearDrawings() => overlay.Clear();

    public Action<Spot, Pointing>? OnPoint { get; set; }
    /// <summary>Lets the overlay get out of the way of a click.</summary>
    public Action<Spot>? BeforeClick;

    sealed record Front(nint Window, uint Process, string App, string Title, Screen.Display Display);
    sealed record Aim(Spot Fraction, Spot Global, string? Label, Controls.Node? Node, Front Front, Box? Region = null);
    sealed record Seen(Frame Image, Screen.Display Display, List<Controls.Node> Nodes, IReadOnlyList<ScreenItem> Baseline, nint Window);
    Seen? last;
    (IReadOnlyList<ScreenItem> Items, nint Window)? recentScreen;
    (IReadOnlyList<ScreenItem> Items, nint Window)? lastFoundScreen;
    string? lastBeforeTypedValue;
    public void Use(Look look)
    {
        if (scenes.TryGetValue(look.Image, out var scene))
        {
            last = scene.Seen;
            recentScreen = (scene.Seen.Baseline, scene.Seen.Window);
        }
    }

    static List<ScreenItem> WithTitle(IEnumerable<ScreenItem> items, string title, string? focused = null)
    {
        var all = items.ToList();
        if (!string.IsNullOrWhiteSpace(title)) all.Add(new(title, new(0, 0, 1, 0.01)));
        if (!string.IsNullOrWhiteSpace(focused)) all.Add(new(focused, new(0, 0, 1, 0.01)));
        return all;
    }

    static Front Now()
    {
        nint w = Apps.Front();
        return new(w, Native.ProcessOf(w), Apps.NameOf(w), Native.Title(w), Screen.Of(w));
    }
    static Spot Global(Spot f, Box d) => new(d.X + f.X * d.W, d.Y + f.Y * d.H);

    /// <summary>The front window, its menus and popups, and the taskbar.</summary>
    static List<nint> Around(Front front)
    {
        var all = new List<nint> { front.Window };
        Native.EnumWindows((w, _) =>
        {
            if (w == front.Window) return true;
            if (!Native.Shown(w)) return true;
            var kind = Native.ClassName(w);
            if (kind == "#32768" || Native.ProcessOf(w) == front.Process && ((long)Native.GetWindowLong(w, -20) & 0x20) == 0 && Native.Title(w).Length == 0 | kind.Contains("Popup") && Native.Bounds(w) is { W: > 8, H: > 8 }) all.Add(w);
            return all.Count < 8;
        }, 0);
        if (Native.FindWindowW("Shell_TrayWnd", null) is not 0 and var bar && Native.Shown(bar)) all.Add(bar);
        return all;
    }

    // MARK: Eyes

    public async Task<Look> LookAsync(CancellationToken stop)
    {
        var front = Now(); var d = front.Display.Bounds;
        var bounds = Native.Bounds(front.Window);
        var nodes = Controls.Walk(Around(front), d, 700, stop); var focus = Controls.Focused(front.Process, d); var selected = Controls.Selected(front.Window);
        var image = await Task.Run(() => Screen.Capture(d), stop);
        // The app describes itself live. Another picture once it has shows what moved meanwhile.
        // Reading the text takes longer than that, so nothing waits for it.
        var after = Task.Run(async () => await nodes is null ? null : Screen.Capture(d), stop);
        var read = await Task.Run(() => Screen.Read(image), stop);
        var said = await nodes; var found = said is null ? [] : Standing(said, image, await after);
        var merged = Finder.Merge(found.Select(n => n.Item), read);
        var at = await focus;
        var baseline = WithTitle(merged, front.Title, at.Secret ? null : at.Value);
        var seen = new Seen(image, front.Display, found, baseline, front.Window);
        scenes.Add(image, new(front, bounds, [.. (said ?? []).Where(n => n.Secret).Select(n => n.Item.Box)], seen));
        recentScreen = (baseline, front.Window);
        return new(image, merged, d, front.App, front.Title, at.Known ? at.Label ?? at.Role : null, Apps.Siblings(front.Window),
            said is null ? Said.None : found.Count < said.Count || said.Count >= Controls.Most ? Said.Some : Said.All) { Selection = await selected, Open = Apps.OpenBesides(front.Window), Place = Screen.Place(front.Display) };
    }
    /// <summary>The controls whose place looks the same on both pictures. The others belong to another moment.</summary>
    static List<Controls.Node> Standing(List<Controls.Node> nodes, Frame old, Frame? now) =>
        now is null || !Patch.Differs(Patch.Outline(old), Patch.Outline(now)) ? nodes : [.. nodes.Where(n => Patch.Change(old, now, n.Item.Middle) is <= 34)];

    // MARK: Hands

    public async Task<Outcome> RunAsync(Step step, CancellationToken stop)
    {
        if (step.Act is Act.Clear) { ClearDrawings(); return Outcome.Did("Cleared."); }
        if (step.Acts) ClearDrawings();
        // Off the call's own thread, so listening and the overlay never wait for a step.
        return await Task.Run(async () =>
        {
            try { return await Do(step, stop); }
            catch (Refused e) { return Outcome.Held(e.Message); }
            catch (Trouble e) { return step.Acts ? Outcome.Unsure(e.Message) : Outcome.Held(e.Message); }
        }, stop);
    }
    async Task<Outcome> Do(Step step, CancellationToken stop)
    {
        double limit = step.Act is Act.Open or Act.Url ? 6 : 2.5; bool check = step.Check is not null;
        lastFoundScreen = null;
        lastBeforeTypedValue = null;
        Front? activeFront = null;
        if (step.Act is Act.Click or Act.Set or Act.Type or Act.Keys or Act.Menu or Act.Scroll or Act.Drag)
        {
            var front = Now();
            // Something Kestrel put in front of it, such as its text field, gives the keys back.
            if (Native.GetForegroundWindow() is var w && w != front.Window && front.Window != 0 && Native.ProcessOf(w) == Environment.ProcessId) Apps.Activate(front.Window);
            if (Native.Elevated(front.Process) && !Environment.IsPrivilegedProcess) return Outcome.Held($"\"{front.App}\" runs as administrator, so Windows doesn't let me use it. The owner has to do this part.");
            activeFront = front;
        }
        bool isOpen = step.Act is Act.Open;
        string? preExisting = null;
        if (step.Acts && !isOpen && step.Check is { Kind: Shown.Shows })
        {
            var baseline = BaselineItems(activeFront ?? Now());
            preExisting = StepVerify.PreExistingExpect(step.Check, step.Acts, isOpen, baseline);
        }
        bool willCheck = check && preExisting is null;
        Outcome did;
        switch (step.Act)
        {
            case Act.Draw a: return await Draw(a, stop);
            case Act.Open a: did = await Apps.Open(a.App, stop); break;
            case Act.Url a: did = await Apps.OpenUrl(a.Address, stop); break;
            case Act.Click a: did = await Click(a, willCheck, stop); break;
            case Act.Set a: did = await Set(a, stop); break;
            case Act.Type a:
                did = await Type(a, willCheck, stop);
                if (!did.Fine) { recentScreen = null; return did; }
                break;
            case Act.Keys a:
                await Input.Chord(Chords.Read(a.Chord), a.Times, stop);
                if (!willCheck) await Task.Delay(70, stop);
                did = Outcome.Sent($"Pressed {a.Chord}."); break;
            case Act.Menu a: did = await Menu(a.Path, stop); break;
            case Act.Scroll a:
                var f = Now(); var area = Native.Bounds(f.Window).Shared(f.Display.Bounds) ?? f.Display.Bounds;
                var at = a.At is { } p ? Global(p, f.Display.Bounds) : area.Middle;
                BeforeClick?.Invoke(at);
                await Input.Scroll(a.Way, a.Far, at, stop);
                if (!willCheck) await Task.Delay(120, stop);
                did = Outcome.Sent($"Scrolled {a.Way.ToString().ToLowerInvariant()}."); break;
            case Act.Drag a:
                var from = await Find(a.From, stop); var to = await Find(a.To, stop);
                OnPoint?.Invoke(from.Global, Pointing.Drag); BeforeClick?.Invoke(from.Global); BeforeClick?.Invoke(to.Global);
                await Input.Drag(from.Global, to.Global, s => OnPoint?.Invoke(s, Pointing.Drag), stop);
                if (!willCheck) await Task.Delay(100, stop);
                did = Outcome.Sent("Dragged."); break;
            case Act.Wait { For: { } words } a:
                return await Holds(new(Shown.Shows, words), a.Seconds, stop) ? Outcome.Did($"\"{words}\" appeared.") : Outcome.Held($"\"{words}\" didn't appear within {a.Seconds:0}s.");
            case Act.Wait a: await Task.Delay(TimeSpan.FromSeconds(a.Seconds), stop); did = Outcome.Did(""); break;
            default: did = Outcome.Did(""); break;
        }
        if (step.Acts) recentScreen = null;
        if (preExisting is null && step.Acts && !isOpen && step.Check is { Kind: Shown.Shows })
        {
            List<ScreenItem>? extra = lastFoundScreen?.Items.ToList();
            if (!string.IsNullOrWhiteSpace(lastBeforeTypedValue))
            {
                extra ??= [];
                extra.Add(new(lastBeforeTypedValue, new(0, 0, 1, 0.01)));
            }
            preExisting = StepVerify.PreExistingExpect(step.Check, step.Acts, isOpen, extra);
            if (preExisting is not null && willCheck && did.Kind != Ended.Did) await Task.Delay(60, stop);
        }
        if (step.Check is not { } expected || did.Kind == Ended.Held) return did;
        if (preExisting is not null)
        {
            if (did.Kind is Ended.Unsure or Ended.Already) return did;
            return Outcome.Sent(StepVerify.JoinNote(did.Note, preExisting));
        }
        // What it was meant to lead to says more than whether the click was answered.
        if (await Holds(expected, limit, stop)) return did.Kind is Ended.Unsure or Ended.Sent ? Outcome.Did(did.Note) : did;
        var told = expected.Kind switch { Shown.Shows => $"\"{expected.Words}\" on screen", Shown.Gone => $"\"{expected.Words}\" gone", Shown.On => $"\"{expected.Words}\" on", _ => $"\"{expected.Words}\" off" };
        return Outcome.Unsure($"Sent, but {told} didn't come true.");
    }

    async Task<Outcome> Click(Act.Click a, bool check, CancellationToken stop)
    {
        var aim = await Find(a.On, stop);
        if (aim.Node is { Enabled: false } off) return Outcome.Held($"\"{off.Item.Words}\" is disabled.");
        OnPoint?.Invoke(aim.Global, Pointing.Press); BeforeClick?.Invoke(aim.Global);
        if (Cover(aim) is { } cover) return Covered(aim, cover);
        await Input.Click(aim.Global, a.Kind, stop);
        if (!check) await Task.Delay(60, stop);
        return Outcome.Sent($"Clicked {aim.Label ?? "there"}.");
    }
    async Task<Outcome> Set(Act.Set a, CancellationToken stop)
    {
        var aim = await Find(a.On, stop, toggles: true); var label = aim.Label ?? a.On.Words ?? "control"; var word = a.To ? "on" : "off";
        if (aim.Node is not { } node || (Controls.State(node) ?? node.Item.On) is not { } now) return Outcome.Held($"Couldn't read whether \"{label}\" is on or off. If the picture shows it, click it.");
        if (now == a.To) return Outcome.Already($"\"{label}\" was already {word}.");
        if (!node.Enabled) return Outcome.Held($"\"{label}\" is disabled.");
        OnPoint?.Invoke(aim.Global, Pointing.Press);
        if (await Controls.Flip(node, a.To) == Pressed.No) { BeforeClick?.Invoke(aim.Global); if (Cover(aim) is { } cover) return Covered(aim, cover); await Input.Click(aim.Global, ClickKind.Left, stop); }
        // Never twice: a second one would undo the first.
        for (var time = Stopwatch.StartNew(); time.ElapsedMilliseconds < 2000; await Task.Delay(40, stop)) if (Controls.State(node) == a.To) return Outcome.Did($"\"{label}\" is now {word}.");
        if (a.On.Words is { } words && await Holds(new(a.To ? Shown.On : Shown.Off, words), 0.8, stop)) return Outcome.Did($"\"{label}\" is now {word}.");
        return Outcome.Unsure($"Switched \"{label}\", but it doesn't read as {word}.");
    }

    async Task<Outcome> Type(Act.Type a, bool check, CancellationToken stop)
    {
        var front = Now(); var d = front.Display.Bounds; bool asKeys = false;
        if (a.Into is { } into)
        {
            // Read while the field is being found, so it costs no time of its own.
            var had = Controls.Holder(); var aim = await Find(into, stop, fields: true); var before = await Task.WhenAny(had, Task.Delay(100, stop)) == had ? await had : null;
            if (aim.Node?.Secret == true) return Outcome.Held("Won't type into a password field.");
            OnPoint?.Invoke(aim.Global, Pointing.Type); BeforeClick?.Invoke(aim.Global);
            if (Cover(aim) is { } cover) return Covered(aim, cover);
            await Input.Click(aim.Global, ClickKind.Left, stop);
            Controls.Focus focus; bool near = false, lands = false, elsewhere = false, field = aim.Node?.Type is Controls.Edit or Controls.ComboBox or Controls.Document;
            var time = Stopwatch.StartNew();
            do
            {
                await Task.Delay(30, stop);
                focus = await Controls.Focused(front.Process, d); near = focus.Box?.Grow(0.04).Has(aim.Fraction) == true;
                var now = new Aiming.Focus(focus.Editable, focus.Box, Controls.Same(focus.Element, aim.Node?.Element), before is not null && focus.Element is not null && !Controls.Same(focus.Element, before));
                // Without knowing what had the keys before, a field elsewhere proves nothing.
                lands = Aiming.Lands(now, aim.Fraction, field) || before is null && focus.Editable; elsewhere = !lands && Aiming.Elsewhere(now, aim.Fraction, field);
            } while (!focus.Secret && !lands && time.ElapsedMilliseconds < 450);
            if (focus.Secret) return Outcome.Held("Won't type into a password field.");
            if (elsewhere) return Outcome.Held($"Clicked \"{aim.Label ?? "field"}\", but the keys still go to {(focus.Label is { } other ? $"\"{other}\"" : "another field")}. Nothing was typed.");
            if (focus.Known && !near && !focus.Editable) return Outcome.Held($"Clicked \"{aim.Label ?? "field"}\", but focus is on {focus.Label ?? focus.Role} instead of a text field.");
        }
        else
        {
            var focus = await Controls.Focused(front.Process, d);
            if (focus.Secret) return Outcome.Held("Won't type into a password field.");
            asKeys = !focus.Editable && !a.Replace;
            OnPoint?.Invoke(Global(focus.Box?.Middle ?? new(0.5, 0.5), d), Pointing.Type);
        }
        string? beforeValueForBaseline = null;
        var outcome = await StepVerify.FinishTypeAsync(
            text: a.Text,
            replace: a.Replace,
            submit: a.Submit,
            readBefore: async () =>
            {
                var focused = await Controls.Focused(front.Process, d);
                if (!focused.Secret) beforeValueForBaseline = focused.Value;
                return new FieldSnapshot(focused.Value, focused.Secret);
            },
            prepareReplace: async () =>
            {
                await Input.Chord(new(Chords.Mods.Ctrl, 0, 'a'), 1, stop);
                await Task.Delay(30, stop);
            },
            clearEmpty: () => Input.Chord(new(Chords.Mods.None, 0x08, null), 1, stop),
            sendText: () => Input.Type(a.Text, asKeys, stop),
            readAfter: async () =>
            {
                var focused = await Controls.Focused(front.Process, d);
                return new FieldSnapshot(focused.Value, focused.Secret);
            },
            pressReturn: () => Input.Return(stop),
            delayMs: ms => Task.Delay(ms, stop),
            stop: stop
        );
        if (!string.IsNullOrEmpty(beforeValueForBaseline)) lastBeforeTypedValue = beforeValueForBaseline;
        if (!check && outcome.Fine && (a.Submit || outcome.Kind != Ended.Did)) await Task.Delay(60, stop);
        return outcome;
    }

    async Task<Outcome> Menu(IReadOnlyList<string> path, CancellationToken stop)
    {
        List<string> offered = [];
        for (int i = 0; i < path.Count; i++)
        {
            var wanted = Finder.MenuTitle(path[i]); Controls.Node? found = null; var time = Stopwatch.StartNew(); Front front;
            do
            {
                front = Now(); var windows = Around(front).Where(w => Native.ClassName(w) != "Shell_TrayWnd").ToList();
                // What was opened last is in front of what was there before.
                var nodes = (await Controls.Walk(windows, front.Display.Bounds, 900, stop) ?? []).Where(n => n.Type is Controls.MenuItem or Controls.Button or Controls.Split or Controls.ListItem or Controls.TabItem).ToList();
                offered = [.. nodes.Where(n => n.Type == Controls.MenuItem).Select(n => n.Item.Words).Distinct().Take(14)];
                found = nodes.Where(n => Finder.MenuTitle(n.Item.Words) == wanted).OrderBy(n => n.Type == Controls.MenuItem ? 0 : 1).ThenByDescending(n => i > 0 ? n.Item.Box.Y : -n.Item.Box.Y).FirstOrDefault();
                if (found is null) await Task.Delay(60, stop);
            } while (found is null && time.ElapsedMilliseconds < (i == 0 ? 700 : 1500));
            if (found is null || !found.Enabled)
            {
                for (int n = 0; n < i; n++) await Input.Chord(new(Chords.Mods.None, 0x1B, null), 1, stop);
                return Outcome.Held(found is not null ? $"\"{path[i]}\" is disabled." : $"There is no menu item \"{path[i]}\"." + (offered.Count > 0 ? $" There is {string.Join(", ", offered)}." : " This app shows no menu bar. Use keys or click."));
            }
            var at = Global(found.Item.Middle, front.Display.Bounds);
            OnPoint?.Invoke(at, Pointing.Press);
            var chosen = await Controls.Choose(found, i == path.Count - 1);
            if (chosen == Pressed.No) { BeforeClick?.Invoke(at); await Input.Click(at, ClickKind.Left, stop); }
            else if (chosen == Pressed.Maybe && i == path.Count - 1) return Outcome.Unsure($"\"{path[i]}\" gave an error when it was chosen. It may have worked.");
            await Task.Delay(80, stop);
        }
        return Outcome.Sent($"Chose {path[^1]}.");
    }

    async Task<Outcome> Draw(Act.Draw draw, CancellationToken stop)
    {
        var ink = draw.Ink;
        var front = Now();
        var bounds = Native.Bounds(front.Window);
        if (ink.On is { } target)
        {
            var aim = await Find(target, stop, marking: true);
            if (aim.Front != front || aim.Region is null || aim.Node?.Secret == true)
                return Outcome.Held("That target moved or is private.");
            ink = ink with { Area = aim.Region };
        }
        else
        {
            if (draw.Source is not { } source || !scenes.TryGetValue(source, out var seen)
                || seen.Front != front || bounds != seen.Bounds)
                return Outcome.Held("The window changed. Look again.");
            if (ink.Area != null || ink.Points != null)
            {
                var at = ink.Area?.Middle ?? ink.Points![^1];
                if (Patch.Change(source, Screen.Capture(front.Display.Bounds), at) is not <= 34)
                    return Outcome.Held("The screen changed there. Look again.");
            }
            if (seen.Secrets.Any(secret => ink.Intersects(secret))) return Outcome.Held("That field is private.");
        }
        return await overlay.Dispatcher.InvokeAsync(() =>
        {
            stop.ThrowIfCancellationRequested();
            if (Apps.Front() != front.Window || Native.Bounds(front.Window) != bounds || Screen.Of(front.Window) != front.Display)
                return Outcome.Held("The window moved. Look again.");
            return overlay.Add(ink, front.Display, front.Window) ? Outcome.Did("Drawn.") : Outcome.Held("Couldn't display ink.");
        });
    }

    /// <summary>The window that would take the click instead. Null unless that is certain.</summary>
    static string? Cover(Aim aim)
    {
        if (aim.Node is null || Native.At(aim.Global) is not { Window: not 0 } at || at.Window == aim.Front.Window || at.Owner == aim.Front.Window) return null;
        uint process = Native.ProcessOf(at.Window);
        if (process == 0 || process == aim.Front.Process || process == Environment.ProcessId || Around(aim.Front).Contains(at.Window)) return null;
        return Native.Title(at.Window) is { Length: > 0 } title ? $"\"{Step.Cut(title, 80)}\"" : Apps.NameOf(at.Window) is { Length: > 0 } app ? app : "another window";
    }
    static Outcome Covered(Aim aim, string cover) => Outcome.Held($"\"{aim.Label ?? "That"}\" is covered by {cover}. Nothing was clicked.");

    // MARK: Finding

    static Controls.Node? Under(ScreenItem item, List<Controls.Node> nodes) => nodes.FirstOrDefault(n => ReferenceEquals(n.Item, item)) ?? nodes.Where(n => n.Item.Control && n.Item.Box.Grow(0.005).Has(item.Middle)).MinBy(n => n.Item.Box.W * n.Item.Box.H);

    async Task<Aim> Find(Target target, CancellationToken stop, bool toggles = false, bool fields = false, bool marking = false)
    {
        var front = Now(); var d = front.Display.Bounds;
        if (target.Words is not { } words)
        {
            // A place alone is only good while it still looks as it did on the picture.
            if (last is not { } seen || target.Spot is not { } spot) throw new Refused("Look at the screen before using a position without words.");
            var fresh = Screen.Capture(seen.Display.Bounds);
            if (Patch.Change(seen.Image, fresh, spot) is not <= 34) throw new Refused("The screen changed there since the last look. Look again.");
            var node = seen.Nodes.Where(n => n.Item.Control && n.Item.Box.Has(spot)).MinBy(n => n.Item.Box.W * n.Item.Box.H);
            return new(spot, Global(spot, seen.Display.Bounds), node?.Item.Words, node, front);
        }
        var nodes = await Controls.Walk(Around(front), d, 600, stop) ?? [];
        var controls = nodes.Select(n => n.Item).ToList();
        var baseline = recentScreen is { } prev && prev.Window == front.Window
            ? WithTitle(prev.Items.Concat(controls), front.Title)
            : WithTitle(controls, front.Title);
        lastFoundScreen = (baseline, front.Window);
        Aim of(ScreenItem item)
        {
            if (marking && nodes.Any(n => n.Secret && n.Item.Box.Shared(item.Box) != null))
                throw new Refused("That field is private.");
            return new(item.Middle, Global(item.Middle, d), item.Words, Under(item, nodes), front, item.Box);
        }
        // A switch rather than the row it is in, and a field rather than its label.
        foreach (var some in new[] { toggles ? nodes.Where(n => n.Item.On is not null) : null, fields ? nodes.Where(n => n.Type is Controls.Edit or Controls.ComboBox or Controls.Document) : null })
            if (some is not null && Finder.Find(words, some.Select(n => n.Item), target.Spot).One is { } right) return of(right);
        var found = Finder.Find(words, controls, target.Spot);
        if (found.One is { } sure && (sure.Control || marking)) return of(sure);

        var image = await Task.Run(() => Screen.Capture(d), stop);
        foreach (var closely in new[] { false, true })
        {
            var merged = Finder.Merge(controls, await Screen.Read(image, closely));
            lastFoundScreen = (WithTitle(merged, front.Title), front.Window);
            found = Finder.Find(words, merged, target.Spot);
            if (!found.None) break;
        }
        if (found.One is { } one) return of(one);
        // No words there to find it by, such as an icon. Where the model saw it is good while that part looks the same.
        if (found.None && !marking && target.Spot is { } place && last is { } then && then.Display == front.Display && Patch.Change(then.Image, image, place) is <= 34)
        {
            var node = then.Nodes.Where(n => n.Item.Control && n.Item.Box.Has(place)).MinBy(n => n.Item.Box.W * n.Item.Box.H);
            return new(place, Global(place, d), node?.Item.Words, node, front);
        }
        throw new Refused(found.None ? Finder.NotThere(words, controls) : Finder.Several(words, found.Items));
    }

    // MARK: Checking

    IReadOnlyList<ScreenItem>? BaselineItems(Front front)
    {
        if (recentScreen is { } cached && cached.Window == front.Window && cached.Items.Count > 0)
            return cached.Items;
        return string.IsNullOrWhiteSpace(front.Title) ? null : [new(front.Title, new(0, 0, 1, 0.01))];
    }

    async Task<bool> Holds(Check check, double seconds, CancellationToken stop)
    {
        var time = Stopwatch.StartNew(); bool closely = false;
        while (true)
        {
            var front = Now(); var d = front.Display.Bounds; var items = (await Controls.Walk(Around(front), d, 450, stop) ?? []).Select(n => n.Item).ToList();
            // The window's title often says it first.
            items.Add(new(front.Title, new(0, 0, 1, 0.01)));
            recentScreen = (items, front.Window);
            switch (check.Kind)
            {
                case Shown.On or Shown.Off:
                    var wanted = Finder.Alike(Finder.Plain(check.Words)); bool on = check.Kind == Shown.On;
                    if (items.Any(i => Finder.Alike(Finder.Plain(i.Words)) == wanted && (i.On == on || on && i.Picked))) return true;
                    break;
                case Shown.Shows:
                    // What was just typed is in its field before a picture shows it.
                    if (await Controls.Focused(front.Process, d) is { Secret: false, Value: { Length: > 0 } typed }) items.Add(new(typed, new(0, 0, 1, 0.01)));
                    recentScreen = (items, front.Window);
                    if (Finder.Shows(check.Words, items)) return true;
                    var image = Screen.Capture(d);
                    var fast = await Screen.Read(image);
                    if (fast.Count > 0) recentScreen = (WithTitle(Finder.Merge(items, fast), front.Title), front.Window);
                    if (Finder.Shows(check.Words, fast)) return true;
                    if (!closely && seconds - time.Elapsed.TotalSeconds < 1)
                    {
                        closely = true;
                        var acc = await Screen.Read(image, true);
                        if (acc.Count > 0) recentScreen = (WithTitle(Finder.Merge(items, acc), front.Title), front.Window);
                        if (Finder.Shows(check.Words, acc)) return true;
                    }
                    break;
                default:
                    if (!Finder.Shows(check.Words, items))
                    {
                        var fastGone = await Screen.Read(Screen.Capture(d));
                        if (fastGone.Count > 0) recentScreen = (WithTitle(Finder.Merge(items, fastGone), front.Title), front.Window);
                        if (!Finder.Shows(check.Words, fastGone))
                        {
                            // Once more, or a page between two others would count.
                            await Task.Delay(80, stop);
                            if (await Screen.Read(Screen.Capture(d)) is { Count: > 0 } again)
                            {
                                recentScreen = (WithTitle(Finder.Merge(items, again), front.Title), front.Window);
                                if (!Finder.Shows(check.Words, again)) return true;
                            }
                        }
                    }
                    break;
            }
            if (time.Elapsed.TotalSeconds >= seconds) return false;
            await Task.Delay(50, stop);
        }
    }
}

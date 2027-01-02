using System.Diagnostics;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Media;
using System.Windows.Threading;
namespace Kestrel;

/// <summary>The paper windows: Settings and Setup.</summary>
abstract class PaperWindow : Window
{
    protected readonly StackPanel Page = new() { Margin = new(24, 18, 24, 24) };
    protected PaperWindow(string title, double width)
    {
        ThemeMode = ThemeMode.Light; Title = title; Width = width; SizeToContent = SizeToContent.Height; ResizeMode = ResizeMode.CanMinimize; WindowStartupLocation = WindowStartupLocation.CenterScreen; Background = Kit.Brush(Kit.Paper); FontFamily = Kit.Plain; UseLayoutRounding = true;
        Icon = Kit.Picture("kestrel.ico"); MaxHeight = SystemParameters.WorkArea.Height - 20;
        Content = new Border { Background = Kit.Brush(Kit.Paper), Child = new ScrollViewer { Content = Page, VerticalScrollBarVisibility = ScrollBarVisibility.Auto, Focusable = false } };
        PreviewKeyDown += (_, e) => { if (e.Key == Key.Escape && !Busy) { Close(); e.Handled = true; } };
    }
    protected virtual bool Busy => false;
    protected void Head(string text) => Page.Children.Add(Kit.Text(text, 28, Kit.Ink, Kit.Serif));
    protected StackPanel Card(string? title)
    {
        if (title is not null) { var t = Kit.Text(title, 18, Kit.Ink, Kit.Serif); t.Margin = new(0, 18, 0, 8); Page.Children.Add(t); }
        var inside = new StackPanel(); Page.Children.Add(new Border { Background = Kit.Brush(Colors.White, 0.62), BorderBrush = Kit.Brush(Kit.Ink, 0.10), BorderThickness = new(1), CornerRadius = new(14), Padding = new(14), Child = inside, Margin = new(0, title is null ? 18 : 0, 0, 0) });
        return inside;
    }
    protected static UIElement Line() => new Border { Height = 1, Background = Kit.Brush(Kit.Ink, 0.10), Margin = new(0, 10, 0, 10) };
    protected static (Grid Row, TextBlock Note, ContentControl Side) Row(string title, string note)
    {
        var grid = new Grid(); grid.ColumnDefinitions.Add(new()); grid.ColumnDefinitions.Add(new() { Width = GridLength.Auto });
        var words = new StackPanel { VerticalAlignment = VerticalAlignment.Center, Margin = new(0, 0, 12, 0) }; words.Children.Add(Kit.Text(title, 13.5, Kit.Ink, weight: FontWeights.SemiBold)); var n = Kit.Text(note, 12, Kit.Detail); n.Margin = new(0, 2, 0, 0); words.Children.Add(n);
        var side = new ContentControl { VerticalAlignment = VerticalAlignment.Center, Focusable = false }; Grid.SetColumn(side, 1); grid.Children.Add(words); grid.Children.Add(side); return (grid, n, side);
    }
    internal static UIElement Rule() => Line();
    internal static (Grid Row, TextBlock Note, ContentControl Side) Line2(string title, string note) => Row(title, note);
    protected static ComboBox Pick(string name, IEnumerable<(string Id, string Text)> all, string now, double width, Action<string> act)
    {
        var box = new ComboBox { Width = width, DisplayMemberPath = "Value", SelectedValuePath = "Key", ItemsSource = all.Select(a => KeyValuePair.Create(a.Id, a.Text)).ToList(), SelectedValue = now }; AutomationProperties.SetName(box, name);
        box.SelectionChanged += (_, _) => { if (box.SelectedValue is string id) act(id); }; return box;
    }
}

/// <summary>The services Kestrel can plan with, each with its own sign-in. Setup and Settings both show them.</summary>
sealed class SignInRows : StackPanel
{
    static readonly (string Maker, string Name, string Plan)[] services = [("claude", "Claude Code", "Use your Claude plan."), ("codex", "Codex", "Use your ChatGPT plan."), ("antigravity", "Antigravity", "Use your Google account.")];
    readonly Brain brain; readonly bool manages; readonly Action<List<Account>> changed; readonly DispatcherTimer timer = new() { Interval = TimeSpan.FromSeconds(1) };
    List<Account> accounts = []; Brain.SignIn? now; bool working, asking; string? trouble;
    /// <summary>Settings also takes accounts off and adds more.</summary>
    public SignInRows(Brain brain, bool manages, Action<List<Account>> changed)
    {
        (this.brain, this.manages, this.changed) = (brain, manages, changed); timer.Tick += async (_, _) => await Ask(); Unloaded += (_, _) => timer.Stop();
        Loaded += async (_, _) => { await Ask(); await Look(); }; Draw();
    }
    bool Going => now?.Step is "installing" or "browser";
    async Task Ask()
    {
        if (asking || working) return; asking = true;
        try { var next = await brain.SignInAsync(); if (!working && next != now) { now = next; if (now?.Step == "done") { await brain.CancelSignInAsync(); now = null; await Look(); } Draw(); } } catch (BrainFault) { }
        asking = false;
    }
    async Task Look()
    {
        try { accounts = await brain.AccountsAsync(); changed(accounts); } catch (BrainFault e) { trouble = Brain.Told(e); }
        Draw();
    }
    async void Run(Func<Task> work)
    {
        if (working) return; working = true; trouble = null; Draw();
        try { await work(); } catch (BrainFault e) { trouble = e.Code is "node" or "bridge" ? Brain.Told(e) : "Couldn’t do that. Try again."; }
        working = false; Draw();
    }
    void Draw()
    {
        if (Going) timer.Start(); else timer.Stop();
        Children.Clear();
        foreach (var (maker, name, plan) in services)
        {
            if (Children.Count > 0) Children.Add(PaperWindow.Rule());
            var mine = accounts.Where(a => a.Maker == maker).ToList(); var step = now?.Maker == maker ? now.Step : null;
            var row = PaperWindow.Line2(name, step switch
            {
                "installing" => "Getting it from its maker. This can take a minute or two…", "browser" => "Finish signing in in your browser.",
                "noinstall" => "It couldn’t be installed. Check your connection and try again.", "nosignin" => "The sign-in didn’t finish. Try again.",
                _ => mine.Count == 1 && manages ? "1 account" : mine.Count > 1 ? $"{mine.Count} accounts" : mine.Count == 1 && mine[0].Email.Length > 0 ? mine[0].Email : plan,
            });
            if (step is "noinstall" or "nosignin") row.Note.Foreground = Kit.Brush(Kit.Danger);
            var side = new StackPanel { Orientation = Orientation.Horizontal, IsEnabled = !working }; void add(Button b, string says) { AutomationProperties.SetName(b, says); if (side.Children.Count > 0) b.Margin = new(8, 0, 0, 0); side.Children.Add(b); }
            void begin() => Run(async () => now = await brain.SignInAsync(maker));
            if (step is "installing" or "browser")
            {
                if (now!.Url is { } page && page.StartsWith("https://", StringComparison.Ordinal)) add(Kit.Quiet("Open page", () => { try { Process.Start(new ProcessStartInfo(page) { UseShellExecute = true })?.Dispose(); } catch (System.ComponentModel.Win32Exception) { } }), $"Open the {name} sign-in page");
                add(Kit.Quiet("Cancel", () => Run(async () => { await brain.CancelSignInAsync(); now = null; })), $"Cancel {name} sign-in");
            }
            else if (mine.Count == 0) { var b = Kit.Pill("Sign in", Kit.Action, 1, Colors.White, begin); b.IsEnabled = !Going; add(b, $"Sign in to {name}"); }
            else if (manages) { var b = Kit.Quiet("Add account", begin); b.IsEnabled = !Going; add(b, $"Add another {name} account"); }
            else { var t = Kit.Text("\u2713  Signed in", 12.5, Kit.Good, weight: FontWeights.SemiBold); side.Children.Add(t); }
            row.Side.Content = side; Children.Add(row.Row);
            if (!manages) continue;
            foreach (var one in mine)
            {
                var r = PaperWindow.Line2(one.Email.Length > 0 ? one.Email : one.Name, one.Plan.Length > 0 ? one.Plan : "Signed in"); r.Row.Margin = new(0, 8, 0, 0);
                var off = Kit.Quiet("Sign out", () => Run(async () => { await brain.SignOutAsync(one); await Look(); })); off.IsEnabled = !working; AutomationProperties.SetName(off, $"Sign out {(one.Email.Length > 0 ? one.Email : name)}"); r.Side.Content = off; Children.Add(r.Row);
            }
        }
        if (trouble is not null) { var t = Kit.Text(trouble, 12, Kit.Danger); t.Margin = new(0, 8, 0, 0); Children.Add(t); }
    }
}

sealed class SettingsWindow : PaperWindow
{
    readonly Settings settings; readonly Brain brain; readonly SkillDesk skills; readonly HotKey hotKey; readonly ModelStore models; readonly Voice voice; readonly PhoneLink phone; readonly Updates updates; readonly Action<string?> renew; readonly Func<bool> inCall; readonly Action setup;
    readonly StackPanel ai, speech, devices, memory, learned, fresh; bool code; PeerState? peer; string peerNote = ""; bool joining; readonly ContentControl shortcut = new() { Focusable = false }; readonly TextBlock shortcutNote; List<ModelChoice> choices = []; List<Account> accounts = []; bool loading, recording; int asked;
    protected override bool Busy => recording;

    public SettingsWindow(Settings settings, Brain brain, SkillDesk skills, HotKey hotKey, ModelStore models, Voice voice, PhoneLink phone, Updates updates, Action<string?> renew, Func<bool> inCall, Action setup) : base("Kestrel Settings", 516)
    {
        (this.settings, this.brain, this.skills, this.hotKey, this.models, this.voice, this.phone, this.updates, this.renew, this.inCall, this.setup) = (settings, brain, skills, hotKey, models, voice, phone, updates, renew, inCall, setup);
        Head("Settings");
        var keys = Card("Shortcut"); var row = Row("Start or end a call", "Press once to start, again to end."); row.Side.Content = shortcut; keys.Children.Add(row.Row);
        shortcutNote = Kit.Text("", 12, Kit.Danger); shortcutNote.Margin = new(0, 6, 0, 0); shortcutNote.Visibility = Visibility.Collapsed; keys.Children.Add(shortcutNote); Shortcut();
        Card("AI accounts").Children.Add(new SignInRows(brain, true, all => { settings.Signed(all); accounts = all; Load(); }));
        ai = Card("AI model"); speech = Card("Voice & startup"); devices = Card("iPhone & iPad"); memory = Card("Shared memory"); learned = Card("Learned skills"); fresh = Card("Updates"); Ai(); Speech(); Devices(); Memory(); Learned(); _ = Peer(); Fresh();
        var foot = new DockPanel { Margin = new(0, 18, 0, 0), LastChildFill = false }; var check = Kit.Quiet("Check setup…", setup); foot.Children.Add(check);
        var credit = Kit.Text("Photo: American Kestrel, CC BY 2.0", 11, Kit.Detail); credit.VerticalAlignment = VerticalAlignment.Center; DockPanel.SetDock(credit, Dock.Right); foot.Children.Add(credit); Page.Children.Add(foot);
        void changed() => Speech(); void linked() => Dispatcher.BeginInvoke(Devices); void renewed() => Dispatcher.BeginInvoke(Fresh); models.Voices.Changed += changed; models.Careful.Changed += changed; phone.Changed += linked; updates.Changed += renewed; Closed += (_, _) => { models.Voices.Changed -= changed; models.Careful.Changed -= changed; phone.Changed -= linked; updates.Changed -= renewed; if (recording) hotKey.Register(); };
        PreviewKeyDown += Record; Load();
    }

    // MARK: Shortcut

    void Shortcut(string? note = null)
    {
        var panel = new StackPanel { Orientation = Orientation.Horizontal };
        var b = Kit.Pill(recording ? "Press shortcut…" : hotKey.Label, recording ? Kit.Action : Kit.Ink, recording ? 1 : 0.09, recording ? Colors.White : Kit.Ink, () => { recording = !recording; if (recording) hotKey.Unregister(); else hotKey.Register(); Shortcut(); }, 13);
        AutomationProperties.SetName(b, recording ? "Recording shortcut. Press a key combination, or Escape to cancel." : $"Shortcut {hotKey.Label}. Press to change."); panel.Children.Add(b);
        if (!hotKey.Usual && !recording) { var r = Kit.Quiet("Reset", () => Shortcut(hotKey.Change(HotKey.UsualKeys.Mods, HotKey.UsualKeys.Key))); r.Margin = new(8, 0, 0, 0); panel.Children.Add(r); }
        shortcut.Content = panel; shortcutNote.Text = note ?? ""; shortcutNote.Visibility = note is null ? Visibility.Collapsed : Visibility.Visible; if (recording) b.Focus();
    }
    void Record(object sender, KeyEventArgs e)
    {
        if (!recording) return;
        e.Handled = true; var key = e.Key == Key.System ? e.SystemKey : e.Key;
        if (key is Key.LeftCtrl or Key.RightCtrl or Key.LeftAlt or Key.RightAlt or Key.LeftShift or Key.RightShift or Key.LWin or Key.RWin) return;
        var held = Keyboard.Modifiers; uint mods = (held.HasFlag(ModifierKeys.Alt) ? 1u : 0) | (held.HasFlag(ModifierKeys.Control) ? 2u : 0) | (held.HasFlag(ModifierKeys.Shift) ? 4u : 0) | (held.HasFlag(ModifierKeys.Windows) ? 8u : 0);
        recording = false;
        if (key == Key.Escape && mods == 0) { hotKey.Register(); Shortcut(); return; }
        Shortcut(hotKey.Change(mods, (uint)KeyInterop.VirtualKeyFromKey(key)));
    }

    // MARK: Model and accounts

    async void Load()
    {
        int mine = ++asked; loading = true; Ai();
        var list = brain.ModelsAsync(); var signed = brain.AccountsAsync();
        try { choices = await list; } catch (Exception e) when (e is BrainFault or OperationCanceledException) { choices = []; }
        try { accounts = await signed; } catch (Exception e) when (e is BrainFault or OperationCanceledException) { }
        if (mine != asked) return;
        loading = false;
        App.Settle(settings, choices, accounts);
        if (choices.FirstOrDefault(c => c.Id == settings.Model) is { Fast: false } && settings.Fast) settings.Fast = false;
        Ai();
    }
    void Ai()
    {
        ai.Children.Clear(); var row = Row("Model", choices.Count > 0 ? "Plans what to do on this PC." : loading ? "Loading models…" : "Sign in to a service above first."); ai.Children.Add(row.Row);
        if (choices.Count > 0)
        {
            var all = choices.Select(c => (c.Id, c.Maker.Length > 0 && !c.Name.Contains(c.Maker, StringComparison.OrdinalIgnoreCase) ? $"{c.Name} · {c.Maker}" : c.Name)).ToList();
            if (choices.All(c => c.Id != settings.Model)) all.Insert(0, (settings.Model, "Not available now"));
            row.Side.Content = Pick("Model", all, settings.Model, 230, id => { settings.Model = id; if (choices.FirstOrDefault(c => c.Id == id) is { } c) { if (settings.Effort.Length > 0 && !c.Efforts.Contains(settings.Effort)) settings.Effort = ""; if (settings.Fast && !c.Fast) settings.Fast = false; } Dispatcher.BeginInvoke(Ai); });
        }
        else { var b = Kit.Quiet(loading ? "Loading…" : "Refresh", Load); b.IsEnabled = !loading; row.Side.Content = b; }
        foreach (var group in accounts.GroupBy(a => a.Maker))
        {
            var kept = settings.AccountOf(group.Key); var one = kept is null ? group.First() : group.FirstOrDefault(a => a.Id == kept);
            // Only with something to choose.
            if (one is not null && group.Count() < 2) continue;
            var service = group.First().Service; ai.Children.Add(Line()); var r = Row($"{service} account", one is null ? "The one you picked is signed out." : one.Email.Length > 0 ? one.Email : $"Used for {service} models."); if (one is null) r.Note.Foreground = Kit.Brush(Kit.Danger); ai.Children.Add(r.Row);
            r.Side.Content = Pick($"{service} account", group.Select(a => (a.Id, a.Plan.Length > 0 ? $"{a.Name} · {a.Plan}" : a.Name)), one?.Id ?? "", 230, id => { settings.UseAccount(group.Key, id); Switched(group.Key); });
        }
        var current = choices.FirstOrDefault(c => c.Id == settings.Model);
        if (current is { Efforts.Count: > 0 })
        {
            ai.Children.Add(Line()); var r = Row("Thinking effort", "Lower is faster for quick actions."); ai.Children.Add(r.Row);
            r.Side.Content = Pick("Thinking effort", current.Efforts.Prepend("").Select(e => (e, ModelChoice.Level(e))), settings.Effort, 160, e => settings.Effort = e);
        }
        if (current is { Fast: true })
        {
            ai.Children.Add(Line()); var r = Row("Mode", "Fast answers sooner and may use more allowance."); ai.Children.Add(r.Row);
            r.Side.Content = Pick("Mode", [("normal", ModelChoice.Speed(false)), ("fast", ModelChoice.Speed(true))], settings.Fast ? "fast" : "normal", 160, m => settings.Fast = m == "fast");
        }
    }
    /// <summary>Another plan can come with other models.</summary>
    async void Switched(string maker)
    {
        int mine = ++asked; Dispatcher.InvokeAsync(Ai).GetAwaiter();
        try { var list = await brain.ModelsAsync(); if (mine != asked) return; choices = list; } catch (Exception e) when (e is BrainFault or OperationCanceledException) { return; }
        if (settings.Model.StartsWith(maker + ":") && choices.All(c => c.Id != settings.Model) && choices.FirstOrDefault(c => c.Id.StartsWith(maker + ":")) is { } first) settings.Model = first.Id;
        if (choices.FirstOrDefault(c => c.Id == settings.Model) is { Fast: false } && settings.Fast) settings.Fast = false;
        Ai();
    }

    // MARK: iPhone and iPad

    void Devices()
    {
        devices.Children.Clear(); var now = phone.Now;
        var use = Row("Use this PC’s AI on your iPhone and iPad", now.State switch { PhoneLink.State.Starting => "Starting… If Windows asks, choose Allow.", PhoneLink.State.On => now.Away?.State == "on" ? "Ready while this PC is awake and online." : "Ready while this PC is awake and on the same Wi-Fi.", PhoneLink.State.Failed => now.Trouble!, _ => "Kestrel on your iPhone or iPad plans with the account you’re signed in to here." });
        if (now.State == PhoneLink.State.Failed) use.Note.Foreground = Kit.Brush(Kit.Danger);
        use.Side.Content = Kit.Toggle("Use this PC’s AI on your iPhone and iPad", settings.Phone, on => { settings.Phone = on; code = false; if (!on) phone.Away(false); phone.Set(on); Dispatcher.BeginInvoke(Devices); }); devices.Children.Add(use.Row);
        if (now.State != PhoneLink.State.On) return; var link = now.Link;
        devices.Children.Add(Line()); var app = Row("1. Get Kestrel on it", "Paste this into Claude Code or Codex on this PC. It installs the app and tells you what to tap."); devices.Children.Add(app.Row); app.Side.Content = Copy("Copy prompt", AgentPrompt);
        devices.Children.Add(Line()); var pair = Row("2. Connect it", link is null ? now.Trouble ?? "Shows a code to scan with the iPhone or iPad. It works once." : "Point the camera at this, then open it in Kestrel. It works once, for a few minutes."); devices.Children.Add(pair.Row);
        var both = new StackPanel { Orientation = Orientation.Horizontal }; both.Children.Add(Kit.Quiet(code && link is not null ? "Hide code" : "Show code", () => { code = !(code && link is not null); if (code) phone.Code(); Devices(); }));
        if (code && link is not null) { var copy = Copy("Copy link", link); copy.Margin = new(8, 0, 0, 0); both.Children.Add(copy); }
        pair.Side.Content = both;
        if (now.Away is { } away)
        {
            devices.Children.Add(Line()); var far = Row("3. Use it away from home", AwayWords(away.State)); devices.Children.Add(far.Row); if (away.State is "failed" or "missing") far.Note.Foreground = Kit.Brush(Kit.Danger);
            var side = new StackPanel { Orientation = Orientation.Horizontal };
            if (away.Url is { } page && page.StartsWith("https://", StringComparison.Ordinal)) { var go = Kit.Quiet(away.State == "allow" ? "Allow" : "Sign in", () => { try { Process.Start(new ProcessStartInfo(page) { UseShellExecute = true }); } catch (System.ComponentModel.Win32Exception) { } }); go.Margin = new(0, 0, 8, 0); side.Children.Add(go); }
            var turn = Kit.Toggle("Use it away from home", away.On, phone.Away); turn.IsEnabled = !away.Fixed; side.Children.Add(turn); far.Side.Content = side;
        }
        foreach (var one in now.Devices ?? []) { devices.Children.Add(Line()); var r = Row(one.Name, "Can use the AI on this PC."); r.Side.Content = Kit.Quiet("Remove", () => phone.Remove(one.Id)); AutomationProperties.SetName((UIElement)r.Side.Content, $"Remove {one.Name}"); devices.Children.Add(r.Row); }
        if (!code || link is null) return;
        using var data = QRCoder.QRCodeGenerator.GenerateQrCode(link, QRCoder.QRCodeGenerator.ECCLevel.M); using var png = new System.IO.MemoryStream(new QRCoder.PngByteQRCode(data).GetGraphic(8));
        var picture = new Image { Source = System.Windows.Media.Imaging.BitmapFrame.Create(png, System.Windows.Media.Imaging.BitmapCreateOptions.None, System.Windows.Media.Imaging.BitmapCacheOption.OnLoad), Width = 250, Height = 250, Margin = new(0, 12, 0, 2) }; AutomationProperties.SetName(picture, "Pairing code"); devices.Children.Insert(devices.Children.IndexOf(pair.Row) + 1, picture);
        // It opens at the bottom of the page.
        Dispatcher.InvokeAsync(picture.BringIntoView, DispatcherPriority.Background);
    }

    static string AwayWords(string state) => state switch
    {
        "starting" => "Starting… If Windows asks, choose Allow.",
        "signin" => "Sign in to Tailscale, or make a free account. Then come back here.",
        "allow" => "One more page: allow Funnel, which gives this PC its address.",
        "approve" => "Whoever runs your Tailscale network has to let this PC in.",
        "on" => "On. Open Kestrel on the iPhone or iPad once on this Wi-Fi, then it works on any network.",
        "failed" => "Couldn’t reach Tailscale. Trying again…",
        "missing" => "Part of Kestrel is missing. Install it again.",
        _ => "Optional. Gives this PC an internet address through a free Tailscale account. Only devices you connected get an answer.",
    };
    /// <summary>What an agent on this PC is told. The steps are in the guide, so they can change without a new Kestrel.</summary>
    const string AgentPrompt = "Install Kestrel on my iPhone or iPad from this Windows PC. Follow https://github.com/afreedy/kestrel-ios/blob/main/Docs/InstallWithAgent.md exactly. Do every step you can yourself, and stop and tell me when something needs my hands or my Apple account. Never ask me for my Apple password.";
    static Button Copy(string name, string text)
    {
        Button copy = null!; copy = Kit.Quiet(name, () => { try { Clipboard.SetDataObject(new DataObject(DataFormats.UnicodeText, text), true); copy.Content = "Copied"; } catch (System.Runtime.InteropServices.ExternalException) { copy.Content = "Try again"; } }); return copy;
    }
    void Memory()
    {
        memory.Children.Clear(); var r = Row("Remember across your devices", "Facts you tell Kestrel go to the AI you chose with each request. Your iPhone and iPad also share what they learn here.");
        r.Side.Content = Kit.Toggle("Shared memory", Settings.SharedMemory, on => { Settings.SharedMemory = on; Dispatcher.BeginInvoke(Memory); }); memory.Children.Add(r.Row);
    }

    // MARK: Learned skills

    void Learned()
    {
        learned.Children.Clear(); var share = Row("Share skills between your devices", "After each task Kestrel writes down what worked.");
        share.Side.Content = Kit.Toggle("Share skills", Settings.SkillSync, on => { Settings.SkillSync = on; skills.Sync(); }); learned.Children.Add(share.Row); learned.Children.Add(Line());
        var other = Row("Join your Mac", joining ? "Connecting…" : peerNote.Length > 0 ? peerNote : peer?.Linked == true ? peer.Trouble switch { "" => "This PC shares skills with your other computer.", "key" => "Your other computer took this PC off. Paste a new link.", "off" => "Sharing is turned off on your other computer.", _ => "Your other computer can’t be reached. Skills are shared when it’s back." } : "On the Mac, open Kestrel Settings, iPhone & iPad, and copy a link. Then paste it here.");
        var button = peer?.Linked == true && peer.Trouble != "key" ? Kit.Quiet("Leave", () => _ = Peer(off: true)) : Kit.Quiet("Paste link", () => { string link = ""; try { link = Clipboard.GetText(); } catch (System.Runtime.InteropServices.ExternalException) { } _ = Peer(link); });
        button.IsEnabled = !joining; other.Side.Content = button; learned.Children.Add(other.Row); learned.Children.Add(Line());
        var all = skills.Skills; learned.Children.Add(Kit.Text(all.Count == 0 ? "Nothing yet. Skills appear here after your first task." : $"{all.Count} {(all.Count == 1 ? "skill" : "skills")}. {(skills.Waiting > 0 ? $"{skills.Waiting} still to review. " : "")}{skills.Receipts.LastOrDefault()?.Text}", 12, Kit.Detail));
        foreach (var skill in all.Take(8))
        {
            var r = Row(System.Text.RegularExpressions.Regex.Replace(skill.Goal, @"\{\d\}", "…"), skill.App.Length == 0 ? "Any app" : skill.App); var forget = Kit.Quiet("Forget", () => { skills.Forget(skill.Id); Learned(); });
            AutomationProperties.SetName(forget, $"Forget {skill.Goal}"); r.Side.Content = forget; learned.Children.Add(r.Row);
        }
    }
    async Task Peer(string? link = null, bool off = false)
    {
        joining = link is not null; peerNote = ""; Learned();
        try { peer = await brain.PeerAsync(link, off); skills.Sync(); await skills.Synced; }
        catch (BrainFault e) { if (link is not null) peerNote = e.Code switch { "link" => "That isn’t a Kestrel link. Copy it again on your Mac.", "unreachable" => "Couldn’t reach your Mac. Both need the same Wi-Fi.", "key" => "That link was used or ran out. Copy a new one.", _ => "Couldn’t join. Try again." }; }
        joining = false; Learned();
    }

    // MARK: Voice

    void Speech()
    {
        speech.Children.Clear(); var say = Row("Speak replies", "Read answers aloud when Kestrel responds."); say.Side.Content = Kit.Toggle("Speak replies", settings.Speak, on => { settings.Speak = on; if (on) models.Voices.Get(); Dispatcher.BeginInvoke(Speech); }); speech.Children.Add(say.Row);
        if (settings.Speak)
        {
            var pack = models.Voices; speech.Children.Add(Line());
            var who = Row("Who speaks", pack.Now switch { Pack.State.Ready => "Made on this PC. Nothing is sent away.", Pack.State.Loading => $"Getting the voices… {pack.Share:P0}", Pack.State.Failed => "The voices couldn’t be downloaded. The Windows voice speaks meanwhile.", _ => $"The voices are a {pack.Bytes / 1e6:0} MB download." }); speech.Children.Add(who.Row);
            if (pack.Ready) who.Side.Content = Pick("Who speaks", Phonon.Speakers.Select(s => (s.Id, $"{s.Name} · {s.About}")), settings.Speaker, 230, id => { settings.Speaker = id; if (!inCall()) voice.Preview(); });
            else if (pack.Now != Pack.State.Loading) who.Side.Content = Kit.Quiet(pack.Now == Pack.State.Failed ? "Try again" : "Download", pack.Get);
        }
        var twice = models.Careful; speech.Children.Add(Line());
        var ear = Row("Listen twice", !settings.Careful ? "Hears each sentence again to get more words right." : twice.Now switch { Pack.State.Ready => "Hears each sentence again to get more words right.", Pack.State.Loading => $"Getting the speech files… {twice.Share:P0} of {twice.Bytes / 1e6:0} MB", Pack.State.Failed => "The speech files couldn’t be downloaded.", _ => $"Gets more words right. It is a {twice.Bytes / 1e6:0} MB download and uses about 1 GB of memory during calls." }); speech.Children.Add(ear.Row);
        if (settings.Careful && twice.Now is Pack.State.None or Pack.State.Failed) ear.Side.Content = Kit.Quiet(twice.Now == Pack.State.Failed ? "Try again" : "Download", twice.Get);
        else ear.Side.Content = Kit.Toggle("Listen twice", settings.Careful, on => { settings.Careful = on; Dispatcher.BeginInvoke(Speech); });
        speech.Children.Add(Line()); var login = Row("Open at login", "Keep Kestrel ready in the notification area."); login.Side.Content = Kit.Toggle("Open at login", Settings.AtLogin, on => Settings.AtLogin = on); speech.Children.Add(login.Row);
    }

    // MARK: Updates

    void Fresh()
    {
        fresh.Children.Clear(); var now = updates.Now;
        var row = Row($"Kestrel {typeof(SettingsWindow).Assembly.GetName().Version?.ToString(2)} ({updates.Build})", !updates.Possible ? "You built this copy yourself, so it stays as it is." : now.State switch
        {
            Updates.State.Checking => "Looking for a new version…", Updates.State.Newest => "This is the newest version.", Updates.State.Offered => $"Kestrel {now.Version} is out.", Updates.State.Getting => $"Getting Kestrel {now.Version}… {now.Share:P0}",
            Updates.State.Ready => settings.Updates ? $"Kestrel {now.Version} starts once you’re not using it." : $"Kestrel {now.Version} is ready.", Updates.State.Stuck => now.Why!, _ => "Installed on this PC.",
        });
        fresh.Children.Add(row.Row); if (!updates.Possible) return;
        row.Side.Content = now.State switch
        {
            Updates.State.Checking or Updates.State.Getting => null, Updates.State.Ready => Kit.Quiet("Restart to update", () => renew("settings")), Updates.State.Offered => Kit.Quiet("Update", async () => { await updates.Take(); if (updates.Now.State == Updates.State.Ready) renew("settings"); }),
            _ => Kit.Quiet(now.State == Updates.State.Stuck ? "Try again" : "Check now", () => _ = updates.Check(settings.Updates)),
        };
        fresh.Children.Add(Line()); var self = Row("Update by itself", "Gets new versions from GitHub and starts again when you’re not using Kestrel."); self.Side.Content = Kit.Toggle("Update by itself", settings.Updates, on => { settings.Updates = on; if (on) _ = updates.Check(true); Dispatcher.BeginInvoke(Fresh); }); fresh.Children.Add(self.Row);
    }
}

/// <summary>What Kestrel needs on this PC, and whether it is there.</summary>
sealed class SetupWindow : PaperWindow
{
    readonly Brain brain; readonly ModelStore models; readonly StackPanel card; readonly TextBlock sum; readonly Button done; readonly DispatcherTimer timer = new() { Interval = TimeSpan.FromSeconds(2) };
    List<Account>? accounts; string shown = "";
    public SetupWindow(Settings settings, Brain brain, ModelStore models, string shortcut, Action finished) : base("Kestrel Setup", 486)
    {
        (this.brain, this.models) = (brain, models); Head("Set up Kestrel");
        var intro = Kit.Text($"Kestrel listens, sees the screen and acts for you. Press {shortcut} any time to start or end a call. Your AI sees the whole screen while it lasts, notifications too, and Kestrel can send, buy and delete without asking you again.", 13, Kit.Detail); intro.Margin = new(0, 6, 0, 0); Page.Children.Add(intro);
        card = Card(null); Card("Your AI").Children.Add(new SignInRows(brain, false, async all =>
        {
            settings.Signed(all); accounts = all; Draw();
            try { App.Settle(settings, await brain.ModelsAsync(), all); } catch (Exception e) when (e is BrainFault or OperationCanceledException) { }
        }));
        var foot = new DockPanel { Margin = new(0, 18, 0, 0), LastChildFill = false }; done = Kit.Primary("Continue", () => { finished(); Close(); }); done.IsDefault = true; DockPanel.SetDock(done, Dock.Right); foot.Children.Add(done);
        sum = Kit.Text("", 12, Kit.Detail); sum.VerticalAlignment = VerticalAlignment.Center; foot.Children.Add(sum); Page.Children.Add(foot);
        models.Hearing.Get(); models.Voices.Get(); if (settings.Careful && ModelStore.Roomy) models.Careful.Get(); Draw();
        void changed() => Draw(); models.Hearing.Changed += changed; models.Voices.Changed += changed; models.Careful.Changed += changed; timer.Tick += (_, _) => Draw(); timer.Start();
        Closed += (_, _) => { timer.Stop(); models.Hearing.Changed -= changed; models.Voices.Changed -= changed; models.Careful.Changed -= changed; };
    }
    static bool? Microphone()
    {
        try { return Windows.Security.Authorization.AppCapabilityAccess.AppCapability.Create("microphone").CheckAccess() == Windows.Security.Authorization.AppCapabilityAccess.AppCapabilityAccessStatus.Allowed; } catch (Exception e) when (e is System.Runtime.InteropServices.COMException or InvalidOperationException or UnauthorizedAccessException) { return null; }
    }
    static void Open(string what) { try { Process.Start(new ProcessStartInfo(what) { UseShellExecute = true })?.Dispose(); } catch (System.ComponentModel.Win32Exception) { } }
    void Draw()
    {
        bool? mic = Microphone(); bool node = App.Node() is not null; bool signed = accounts is { Count: > 0 };
        var now = $"{mic} {node} {accounts?.Count} {models.Hearing.Now} {models.Hearing.Share:P0} {models.Voices.Now} {models.Voices.Share:P0} {models.Careful.Now} {models.Careful.Share:P0}"; if (now == shown) return; shown = now;
        card.Children.Clear();
        void add(string title, string note, bool ok, string okText, string? button, Action? act)
        {
            if (card.Children.Count > 0) card.Children.Add(Line()); var r = Row(title, note);
            if (ok) { var t = Kit.Text("\u2713  " + okText, 12.5, Kit.Good, weight: FontWeights.SemiBold); AutomationProperties.SetName(t, $"{title}: {okText}"); r.Side.Content = t; } else if (button is not null) r.Side.Content = Kit.Pill(button, Kit.Action, 1, Colors.White, act!);
            card.Children.Add(r.Row);
        }
        void pack(string title, string note, Pack p) => add(title, p.Now switch { Pack.State.Loading => $"Downloading… {p.Share:P0} of {p.Bytes / 1e6:0} MB", Pack.State.Failed => "The download didn’t finish.", _ => note }, p.Ready, "Ready", p.Now is Pack.State.Failed or Pack.State.None ? "Try again" : null, p.Get);
        add("Microphone", "Hear your voice during a call.", mic != false, "Allowed", "Open Settings", () => Open("ms-settings:privacy-microphone"));
        pack("Listening", "Turns what you say into text on this PC.", models.Hearing); if (models.Careful.Now is Pack.State.Loading or Pack.State.Ready) pack("Listening twice", "Hears each sentence again to get more words right. You don’t have to wait for it.", models.Careful);
        pack("Voices", "Reads answers aloud on this PC.", models.Voices);
        if (!node) add("Node.js", "Part of Kestrel is missing. Install it again.", false, "", null, null);
        bool all = mic != false && node && signed && models.Hearing.Ready && models.Voices.Ready;
        sum.Text = all ? "Everything is ready." : "You can finish these later from the tray icon."; sum.Foreground = Kit.Brush(all ? Kit.Good : Kit.Detail); done.Content = all ? "Done" : "Continue";
    }
}

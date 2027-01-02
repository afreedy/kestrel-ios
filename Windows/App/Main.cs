using System.Diagnostics;
using System.IO;
using System.Runtime.InteropServices;
using System.Text;
using System.Threading.Channels;
using System.Windows;
using System.Windows.Interop;
using System.Windows.Threading;
using Microsoft.Win32;
using Forms = System.Windows.Forms;
namespace Kestrel;

/// <summary>The shortcut that works in every app.</summary>
sealed class HotKey : IDisposable
{
    public static readonly (uint Mods, uint Key) UsualKeys = (3, 0x4B);
    readonly Settings settings; readonly HwndSource source; bool on;
    public event Action? Changed;
    public HotKey(Settings settings, Action pressed)
    {
        this.settings = settings; source = new(new HwndSourceParameters("Kestrel shortcut") { ParentWindow = -3, WindowStyle = 0 });
        source.AddHook((nint _, int message, nint _, nint _, ref bool handled) => { if (message == 0x312) { handled = true; pressed(); } return 0; });
    }
    public bool Register() { Unregister(); var (m, k) = settings.HotKey; return on = Native.RegisterHotKey(source.Handle, 1, m | 0x4000, k); }
    public void Unregister() { if (on) Native.UnregisterHotKey(source.Handle, 1); on = false; }
    public bool Usual => settings.HotKey == UsualKeys;
    /// <summary>Says why when it can't be used.</summary>
    public string? Change(uint mods, uint key)
    {
        var old = settings.HotKey; bool function = key is >= 0x70 and <= 0x87;
        if ((mods & ~4u) == 0 && !function) { Register(); return "Add Ctrl, Alt or the Windows key."; }
        settings.HotKey = (mods, key);
        if (Register()) { Changed?.Invoke(); return null; }
        settings.HotKey = old; Register(); return "Another app or Windows already uses that one.";
    }
    public string Label
    {
        get
        {
            var (m, k) = settings.HotKey; var name = System.Windows.Input.KeyInterop.KeyFromVirtualKey((int)k) switch { >= System.Windows.Input.Key.D0 and <= System.Windows.Input.Key.D9 => ((char)k).ToString(), var other => other.ToString() };
            return string.Join("+", new[] { (m & 2) != 0 ? "Ctrl" : null, (m & 1) != 0 ? "Alt" : null, (m & 4) != 0 ? "Shift" : null, (m & 8) != 0 ? "Win" : null, name }.Where(s => s is not null));
        }
    }
    public void Dispose() { Unregister(); source.Dispose(); }
}

/// <summary>Ears for a typed run. The microphone stays off.</summary>
sealed class NoEars : IEars
{
    public bool Muted { get; set; }
    public Action<double>? OnLevel { get; set; }
    Channel<Heard> none = Channel.CreateUnbounded<Heard>();
    public Task PrewarmAsync() => Task.CompletedTask;
    public Task<ChannelReader<Heard>> OpenAsync() { none = Channel.CreateUnbounded<Heard>(); return Task.FromResult(none.Reader); }
    public void Close() => none.Writer.TryComplete();
}

/// <summary>The tray icon, the overlay, the pointer, the shortcut and the call between them.</summary>
sealed class App : Application
{
    sealed record Flags(bool Demo, string? Phase, bool DemoTyping, bool Idle, bool FirstRun, bool Settings, bool InCaptures, string? Ask, string? Log)
    {
        public static Flags Read(string[] a)
        {
            string? value(string name) { for (int i = 0; i < a.Length; i++) { if (a[i] == name && i + 1 < a.Length) return a[i + 1]; if (a[i].StartsWith(name + "=")) return a[i][(name.Length + 1)..]; } return null; }
            var phase = value("--demo-phase");
            return new(a.Contains("--demo") || phase is not null, phase, a.Contains("--demo-typing"), a.Contains("--idle"), a.Contains("--first-run"), a.Contains("--settings"), a.Contains("--show-in-captures"), value("--ask"), value("--log"));
        }
    }
    static StreamWriter? log; static readonly long began = Stopwatch.GetTimestamp();
    /// <summary>Only with --log. What is on the screen or typed is only written there.</summary>
    public static void Note(string line) { var l = log; if (l is not null) lock (l) l.WriteLine($"{Stopwatch.GetElapsedTime(began).TotalSeconds,6:0.00} {line}"); }

    readonly Flags flags; readonly Settings settings = new(); readonly CallState state = new(); ModelStore models = null!;
    /// <summary>Windows doesn't say which version every app has, so its own stands in.</summary>
    SkillDesk skills = null!; readonly GuideDesk guides = new(file: Path.Combine(Settings.Root, "guides.json"));
    Brain brain = null!; Ears ears = null!; Voice voice = null!; Overlay overlay = null!; Pointer pointer = null!; Hooks hooks = null!; HotKey hotKey = null!; Body body = null!; Call? call; Task start = Task.CompletedTask; Demo? demo;
    PhoneLink phone = null!; readonly Announce announce = new();
    Forms.NotifyIcon? tray; Forms.ToolStripMenuItem? toggleItem, updateItem; Updates updates = null!; readonly DispatcherTimer round = new() { Interval = TimeSpan.FromMinutes(1) }; DateTime looked; SettingsWindow? settingsWindow; SetupWindow? setupWindow;
    App(Flags flags) => this.flags = flags;

    [STAThread]
    static int Main(string[] args)
    {
        var flags = Flags.Read(args); if (flags.Log is { } path) log = new(path, false, new UTF8Encoding(false)) { AutoFlush = true };
        AppDomain.CurrentDomain.UnhandledException += (_, e) => Note("crash: " + e.ExceptionObject);
        if (args.Contains("--check-settings")) { Apps.CheckSettings().GetAwaiter().GetResult(); return 0; }
        using var once = new Mutex(true, "Local\\Kestrel", out bool first); using var knock = new EventWaitHandle(false, EventResetMode.AutoReset, "Local\\Kestrel.Open");
        if (!first && flags.Ask is null && !flags.Demo) { knock.Set(); return 0; }
        var app = new App(flags) { ShutdownMode = ShutdownMode.OnExplicitShutdown }; app.DispatcherUnhandledException += (_, e) => Note("crash: " + e.Exception);
        if (first && flags.Ask is null && !flags.Demo) ThreadPool.RegisterWaitForSingleObject(knock, (_, _) => app.Dispatcher.BeginInvoke(app.OpenSettings), null, -1, false);
        return app.Run();
    }

    /// <summary>Node, which runs the link to the AI.</summary>
    public static string? Node() => new[] { Path.Combine(AppContext.BaseDirectory, "node.exe") }.Concat((Environment.GetEnvironmentVariable("PATH") ?? "").Split(';').Where(p => p.Length > 0).Select(p => Path.Combine(p.Trim('"'), "node.exe")))
        .Append(Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles), "nodejs", "node.exe")).FirstOrDefault(File.Exists);
    /// <summary>The model to begin with, from whichever account there is.</summary>
    /// <summary>Uses a model from a service that is signed in, when the one in use isn't.</summary>
    public static void Settle(Settings settings, List<ModelChoice> all, IReadOnlyCollection<Account> signed)
    {
        var open = all.Where(c => signed.Any(a => c.Id.StartsWith(a.Maker + ":", StringComparison.Ordinal))).ToList();
        if (open.Count > 0 && (!settings.ModelPicked || !signed.Any(a => settings.Model.StartsWith(a.Maker + ":", StringComparison.Ordinal)))) settings.Model = Usual(open);
    }
    public static string Usual(List<ModelChoice> all) => (all.FirstOrDefault(c => c.Id == "claude:sonnet") ?? all.FirstOrDefault(c => c.Id == Kestrel.Settings.UsualModel) ?? all.FirstOrDefault(c => c.Id.Contains("astra") || c.Id.Contains("sonnet")) ?? all[0]).Id;

    protected override void OnStartup(StartupEventArgs e)
    {
        base.OnStartup(e); SynchronizationContext.SetSynchronizationContext(new DispatcherSynchronizationContext(Dispatcher)); Native.timeBeginPeriod(1);
        // Made here, because it reports back to this thread.
        models = new(Path.Combine(Kestrel.Settings.Root, "Models")); brain = new(settings, Path.Combine(AppContext.BaseDirectory, "Bridge", "pc.mjs"), Node); skills = new(brain.SkillsAsync, System.IO.Path.Combine(Settings.Root, "skills.json"), _ => Environment.OSVersion.Version.Build.ToString()); phone = new(Path.Combine(AppContext.BaseDirectory, "Bridge", "mac.mjs"), Node); ears = new(models, settings); voice = new(settings, models, ears); body = new();
        overlay = new(state, settings, flags.InCaptures, ToggleMute, TogglePause, EndCall, SendTyped); pointer = new(flags.InCaptures);
        overlay.OnTyping = Typing; unused.Tick += (_, _) => { if (overlay.Empty && state.Phase is Phase.Thinking or Phase.Acting) overlay.SetTyping(false); };
        body.BeforeClick = overlay.StepAside;
        hooks = new(() => state.Phase, overlay.Covers, body.ClearDrawings, a => { if (a == TakeOver.Action.End) EndCall(); else if (state.Phase == Phase.Acting && call is not null) { overlay.TookOver = true; Note("take-over"); call.Pause(); } });
        hotKey = new(settings, ToggleCall); hotKey.Changed += Titles; state.Changed += Apply;
        if (log is not null) Call.OnNote = l => Note("  " + l);
        if (flags.Ask is { } ask) { Ask(ask); return; }
        updates = new(AppContext.BaseDirectory, Path.Combine(Kestrel.Settings.Root, "Update"), Build, Environment.GetEnvironmentVariable("KESTREL_UPDATES") is { Length: > 0 } at ? new(at) : null);
        Tray();
        if (flags.Demo) { demo = new(state); overlay.Appear(); demo.Run(flags.Phase, p => pointer.To(p, state.Pointing)); if (flags.DemoTyping) overlay.SetTyping(true); return; }
        if (!hotKey.Register()) tray!.ShowBalloonTip(5000, "Kestrel", $"Another app uses {hotKey.Label}. Pick another shortcut in Settings.", Forms.ToolTipIcon.Info);
        Apps.Warm(); models.Hearing.Changed += Prewarm; Prewarm(); if (settings.Speak && settings.SetUp) models.Voices.Get(); if (settings.SetUp) { models.Hearing.Get(); if (settings.Careful && ModelStore.Roomy) models.Careful.Get(); }
        if (flags.FirstRun) OpenSetup(); else if (flags.Settings) OpenSettings(); else if (!flags.Idle && !settings.SetUp) OpenSetup();
        phone.Changed += () => Dispatcher.BeginInvoke(() => { Note($"phone: {phone.Now.State}"); announce.Say(phone.Now.Tag, phone.Now.Port); }); phone.Set(settings.Phone);
        PickModel(); updates.Tidy(); updates.Changed += () => Dispatcher.BeginInvoke(() => { Note($"update: {updates.Now}"); Titles(); }); round.Tick += (_, _) => Round(); round.Start();
    }
    /// <summary>The number behind the plus. A copy built from source has none, and stays as it is.</summary>
    static int Build => int.TryParse(System.Reflection.Assembly.GetExecutingAssembly().GetCustomAttributes(false).OfType<System.Reflection.AssemblyInformationalVersionAttribute>().FirstOrDefault()?.InformationalVersion.Split('+').ElementAtOrDefault(1), out int n) ? n : 0;
    static string Shell => Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.System), "WindowsPowerShell", "v1.0", "powershell.exe");
    /// <summary>Looks a few times a day, and starts the new one while nobody uses Kestrel, here or from a phone.</summary>
    void Round()
    {
        if (!settings.Updates) return;
        if (updates.Now.State == Updates.State.Ready) { if (!state.Live && !overlay.Up && settingsWindow is null && setupWindow is null && Native.Untouched > TimeSpan.FromMinutes(5) && DateTime.UtcNow - phone.Used > TimeSpan.FromMinutes(10)) Renew("idle"); }
        else if (DateTime.UtcNow - looked > (updates.Offline ? TimeSpan.FromMinutes(15) : TimeSpan.FromHours(6))) { looked = DateTime.UtcNow; _ = updates.Check(true); }
    }
    async void Renew(string? open) { round.Stop(); if (await updates.Swap(open, Shell, Environment.ProcessId)) { EndCall(); Shutdown(); } else round.Start(); }
    void Prewarm() { if (models.Hearing.Ready) _ = ears.PrewarmAsync(); }
    async void PickModel()
    {
        if (settings.ModelPicked) return;
        try { if (await brain.ModelsAsync() is { Count: > 0 } all && !settings.ModelPicked) settings.Model = Usual(all); } catch (Exception e) when (e is BrainFault or OperationCanceledException) { }
    }
    protected override void OnExit(ExitEventArgs e)
    {
        hooks?.Stop(); hotKey?.Dispose(); call?.HangUp(); if (tray is not null) { tray.Visible = false; tray.Dispose(); } brain?.Dispose(); announce.Dispose(); phone?.Dispose(); base.OnExit(e);
    }

    // MARK: Tray

    void Tray()
    {
        toggleItem = new("Start call", null, (_, _) => ToggleCall()); var menu = new Forms.ContextMenuStrip(); menu.Items.Add(toggleItem);
        menu.Items.Add("Type a request…", null, (_, _) => { if (!state.Live) StartCall(); overlay.SetTyping(true); }); menu.Items.Add(new Forms.ToolStripSeparator());
        menu.Items.Add("Settings…", null, (_, _) => OpenSettings()); menu.Items.Add("Setup…", null, (_, _) => OpenSetup());
        if (updates.Possible) menu.Items.Add(updateItem = new("Check for updates…", null, (_, _) => { if (updates.Now.State == Updates.State.Ready) Renew("settings"); else { OpenSettings(); _ = updates.Check(settings.Updates); } }));
        menu.Items.Add(new Forms.ToolStripSeparator());
        menu.Items.Add("Quit Kestrel", null, (_, _) => { EndCall(); if (settings.Updates && updates.Now.State == Updates.State.Ready) Renew(null); else Shutdown(); });
        tray = new() { ContextMenuStrip = menu, Icon = TrayIcon(), Visible = true }; tray.MouseClick += (_, e) => { if (e.Button == Forms.MouseButtons.Left) ToggleCall(); };
        SystemEvents.UserPreferenceChanged += (_, _) => Dispatcher.BeginInvoke(() => { if (tray is not null) tray.Icon = TrayIcon(); }); Titles();
    }
    /// <summary>The bird's outline, light on a dark taskbar and dark on a light one.</summary>
    static System.Drawing.Icon TrayIcon()
    {
        using var k = Registry.CurrentUser.OpenSubKey(@"Software\Microsoft\Windows\CurrentVersion\Themes\Personalize"); bool light = k?.GetValue("SystemUsesLightTheme") is 1;
        using var stream = GetResourceStream(new Uri("pack://application:,,,/Assets/tray.png")).Stream; using var bird = new System.Drawing.Bitmap(stream); using var page = new System.Drawing.Bitmap(48, 48);
        for (int y = 0; y < bird.Height; y++) for (int x = 0; x < bird.Width && x < 48; x++) if (bird.GetPixel(x, y).A is > 0 and var a) page.SetPixel(x, y + (48 - bird.Height) / 2, light ? System.Drawing.Color.FromArgb(a, 20, 38, 54) : System.Drawing.Color.FromArgb(a, 255, 255, 255));
        return System.Drawing.Icon.FromHandle(page.GetHicon());
    }
    void Titles()
    {
        if (toggleItem is null) return; if (updateItem is not null) updateItem.Text = updates.Now.State == Updates.State.Ready ? "Restart to update" : "Check for updates…"; bool live = state.Live || overlay.Up; toggleItem.Text = $"{(live ? "End" : "Start")} call ({hotKey.Label})"; tray!.Text = live ? $"Kestrel: in a call ({hotKey.Label})" : $"Kestrel ({hotKey.Label})";
    }

    // MARK: The call

    void Apply()
    {
        // They said it instead.
        if (state.Heard != heardLast) { heardLast = state.Heard; if (heardLast.Length > 0 && overlay.Typing && overlay.Empty) overlay.SetTyping(false); }
        overlay.Refresh(); session?.See(state); if (session is null && log is not null) Watch(); Titles(); if (demo is not null) return;
        switch (state.Phase)
        {
            // It may have ended by itself, on a spoken goodbye.
            case Phase.Idle: call = null; voice.Rest(); _ = Tidy(); hooks.Stop(); pointer.To(null, default); overlay.Disappear(); break;
            case Phase.Failed: voice.Rest(); _ = Tidy(); hooks.Stop(); pointer.To(null, default); overlay.Appear(); break;
            default:
                overlay.Appear(); hooks.Start(); if (state.Phase != Phase.Paused && overlay.TookOver) { overlay.TookOver = false; overlay.Refresh(); }
                pointer.To(state.Pointer, state.Pointing); break;
        }
    }
    CancellationTokenSource? tidying;
    /// <summary>A call leaves a hundred megabytes of screen pictures behind. An app that then does nothing would keep them for good.</summary>
    async Task Tidy()
    {
        tidying?.Cancel(); var mine = tidying = new(); try { await Task.Delay(TimeSpan.FromMinutes(1), mine.Token); } catch (OperationCanceledException) { return; }
        if (!state.Live) await Task.Run(() => GC.Collect(GC.MaxGeneration, GCCollectionMode.Aggressive, true, true));
    }
    (Phase, string, string, string) watched;
    void Watch() { var now = (state.Phase, state.Heard, state.Step, state.Reply); if (now == watched) return; watched = now; Note($"{now.Phase} | heard: {now.Heard} | step: {now.Step} | reply: {now.Reply}"); }
    void ToggleCall() { if (state.Live || overlay.Up) EndCall(); else StartCall(); }
    void StartCall(bool muted = false)
    {
        if (state.Phase == Phase.Failed) { call?.HangUp(); call = null; }
        if (call is not null) return;
        tidying?.Cancel(); voice.Stop(); if (session is null) voice.Warm();
        state.Muted = muted; overlay.TookOver = false; bool ask = session is not null;
        call = new(body, state, brain, ask ? new NoEars() : ears, ask ? new SilentVoice() : voice, Screen.Photo, null, skills, guides); start = call.StartAsync();
    }
    void EndCall() { var c = call; call = null; hooks.Stop(); overlay.SetTyping(false); c?.HangUp(); state.Phase = Phase.Idle; state.Pointer = null; }
    void ToggleMute() { if (state.Live && call is not null) call.Muted = !state.Muted; }
    void TogglePause()
    {
        if (call is null) return; overlay.TookOver = false;
        if (state.Phase == Phase.Paused) { hooks.ClearMovement(); call.Resume(); } else if (state.Live) call.Pause();
    }
    async void SendTyped(string text)
    {
        sending = true; overlay.SetTyping(false); sending = false; if (call is null || !state.Live) StartCall();
        // A typed request doesn't wait for the microphone.
        await Dispatcher.Yield(); call?.Say(text);
        // Opened again for another one by now, perhaps.
        if (call is not null) call.Composing = overlay.Typing;
    }
    /// <summary>An empty text field nobody uses doesn't hold up a task for longer than this.</summary>
    readonly DispatcherTimer unused = new() { Interval = TimeSpan.FromSeconds(10) }; bool sending; string heardLast = "";
    void Typing(bool open)
    {
        unused.Stop(); if (open) unused.Start();
        // What was typed comes before the steps that waited for it, so SendTyped lets go after it.
        if (call is not null && (open || !sending)) call.Composing = open;
    }
    void OpenSettings() { if (settingsWindow is null) { settingsWindow = new(settings, brain, skills, hotKey, models, voice, phone, updates, Renew, () => state.Live, OpenSetup); settingsWindow.Closed += (_, _) => settingsWindow = null; settingsWindow.Show(); } settingsWindow.WindowState = WindowState.Normal; Front(settingsWindow); }
    void OpenSetup() { if (setupWindow is null) { setupWindow = new(settings, brain, models, hotKey.Label, () => settings.SetUp = true); setupWindow.Closed += (_, _) => setupWindow = null; setupWindow.Show(); } setupWindow.WindowState = WindowState.Normal; Front(setupWindow); }
    static void Front(Window w) { w.Activate(); Apps.Activate(new WindowInteropHelper(w).Handle); }

    // MARK: --ask

    sealed class Session(Action<int> finished)
    {
        Phase? phase; string step = "", reply = ""; public bool Sent; bool worked, over;
        public void See(CallState s)
        {
            if (over) return;
            if (s.Step.Trim() is { Length: > 0 } st && st != step) Note("step: " + (step = st));
            if (s.Reply.Trim() is { Length: > 0 } r && r != reply) { reply = r; if (Sent) worked = true; Note("reply: " + r); }
            if (s.Phase != phase) { phase = s.Phase; Note("phase: " + phase + (phase == Phase.Failed ? " " + s.Trouble : "")); }
            if (Sent && s.Phase is Phase.Thinking or Phase.Acting or Phase.Speaking) worked = true;
            if (s.Phase == Phase.Failed) End(1); else if (Sent && (s.Phase == Phase.Idle || s.Phase == Phase.Listening && worked)) End(0);
        }
        void End(int code) { over = true; Note($"exit: {code}"); finished(code); }
    }
    Session? session;
    async void Ask(string text)
    {
        session = new(code => Dispatcher.BeginInvoke(() => { EndCall(); Shutdown(code); }));
        StartCall(true); await start; if (!state.Live) return; session.Sent = true; call!.Say(text);
    }
}

/// <summary>Every state of the overlay without a microphone or an account.</summary>
sealed class Demo(CallState state)
{
    readonly (string Name, Phase Phase, string Heard, string Step, string Reply, double Seconds)[] scenes =
    [
        ("starting", Phase.Starting, "", "", "", 1.2), ("listening", Phase.Listening, "", "", "", 2.5), ("heard", Phase.Listening, "Open Notepad and write a shopping list", "", "", 2.5), ("thinking", Phase.Thinking, "Open Notepad and write a shopping list", "", "", 1.8),
        ("acting", Phase.Acting, "", "Typing the list", "", 3), ("paused", Phase.Paused, "", "", "", 2.5), ("speaking", Phase.Speaking, "", "", "Done. Milk, eggs and bread are on the list.", 3), ("failed", Phase.Failed, "", "", "", 3),
    ];
    public async void Run(string? only, Action<Spot?> point)
    {
        var d = Screen.At(0, 0); var rnd = new Random(1);
        while (true) foreach (var s in scenes)
        {
            if (only is not null && s.Name != only) continue;
            state.Heard = s.Heard; state.Step = s.Step; state.Reply = s.Reply; state.Trouble = s.Phase == Phase.Failed ? "The microphone stopped working." : ""; state.Phase = s.Phase; state.Pointing = Pointing.Press; state.Pointer = null;
            point(s.Phase == Phase.Acting ? new(d.Bounds.MidX, d.Bounds.MidY) : null);
            for (double t = 0; t < s.Seconds; t += 0.1) { state.Level = s.Name is "listening" or "heard" ? rnd.NextDouble() : 0; if (s.Phase == Phase.Acting && t % 1 < 0.1) { state.Steps++; } await Task.Delay(100); }
        }
    }
}

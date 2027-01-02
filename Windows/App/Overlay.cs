using System.Diagnostics;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Interop;
using System.Windows.Media;
using System.Windows.Media.Animation;
using System.Windows.Media.Effects;
using System.Windows.Media.Imaging;
namespace Kestrel;

/// <summary>The capsule of sky with the bird, one thing to read and four buttons. The window is
/// larger than the capsule and clear around it, where clicks go through.</summary>
sealed class Overlay : Window
{
    const double Compact = 352, Expanded = 384, Bar = 62, Side = 12, Room = 420;
    readonly CallState state; readonly Settings settings; readonly bool inCaptures; readonly Action toggleMute, togglePause, end; readonly Action<string> send;
    readonly Border capsule = new(), rim = new(); readonly Grid layers = new(); readonly Border sky = new(); readonly Rectangle2 scrim = new(); readonly StackPanel stack = new(); readonly Bird bird;
    readonly TextBlock label, hint; readonly ContentControl body = new() { Focusable = false }; readonly Border typingBar; readonly TextBox field; readonly Button mute, pause, keyboard, close, sendButton; readonly TextBlock placeholder;
    (string Kind, string Text) shown; nint before; bool visible, dragged; double corner = 30;
    public bool Typing { get; private set; }
    /// <summary>Told when the text field opens or closes.</summary>
    public Action<bool>? OnTyping { get; set; }
    public bool Empty => this.field.Text.Length == 0;
    public bool TookOver { get; set; }
    public bool Up => visible;
    nint Handle => new WindowInteropHelper(this).Handle;
    sealed class Rectangle2 : Border { }

    public Overlay(CallState state, Settings settings, bool inCaptures, Action toggleMute, Action togglePause, Action end, Action<string> send)
    {
        (this.state, this.settings, this.inCaptures, this.toggleMute, this.togglePause, this.end, this.send) = (state, settings, inCaptures, toggleMute, togglePause, end, send);
        Title = "Kestrel"; WindowStyle = WindowStyle.None; AllowsTransparency = true; Background = null; ResizeMode = ResizeMode.NoResize; ShowInTaskbar = false; ShowActivated = false; Topmost = true;
        Width = Expanded + Side * 2; Height = Room; UseLayoutRounding = true; WindowStartupLocation = WindowStartupLocation.Manual;

        var picture = Kit.Picture("sky.jpg"); sky.Background = new ImageBrush(picture) { Stretch = Stretch.UniformToFill }; RenderOptions.SetBitmapScalingMode(sky, BitmapScalingMode.HighQuality);
        bird = new Bird { HorizontalAlignment = HorizontalAlignment.Left, VerticalAlignment = VerticalAlignment.Top, IsHitTestVisible = false };
        label = Kit.Text("", 13, Colors.White, Kit.Inter, FontWeights.SemiBold); label.Effect = Shade(); hint = Kit.Text("", 11, Colors.White); hint.Opacity = 0.85;
        var words = new StackPanel { VerticalAlignment = VerticalAlignment.Center }; words.Children.Add(label); words.Children.Add(hint);
        mute = Round("\uE720", "Mute microphone", toggleMute); pause = Round("\uE769", "Pause", togglePause); keyboard = Round("\uE92E", "Type a request", () => SetTyping(!Typing)); close = Round("\uE711", "End call", end);
        var buttons = new StackPanel { Orientation = Orientation.Horizontal, VerticalAlignment = VerticalAlignment.Center, Margin = new(0, 0, 12, 0) };
        foreach (var b in new[] { mute, pause, keyboard, close }) { if (buttons.Children.Count > 0) b.Margin = new(6, 0, 0, 0); buttons.Children.Add(b); }
        var bar = new Grid { Height = Bar, Background = Brushes.Transparent }; bar.ColumnDefinitions.Add(new() { Width = new(108) }); bar.ColumnDefinitions.Add(new()); bar.ColumnDefinitions.Add(new() { Width = GridLength.Auto });
        Grid.SetColumn(words, 1); Grid.SetColumn(buttons, 2); bar.Children.Add(words); bar.Children.Add(buttons);

        field = new TextBox { BorderThickness = new(0), Background = null, FontFamily = Kit.Plain, FontSize = 13.5, Foreground = Kit.Brush(Kit.Ink), CaretBrush = Kit.Brush(Kit.Ink), VerticalContentAlignment = VerticalAlignment.Center, MaxLength = 4000, FocusVisualStyle = null };
        AutomationProperties.SetName(field, "Request text");
        placeholder = Kit.Text("Type a request…", 13.5, Kit.Detail); placeholder.IsHitTestVisible = false; placeholder.VerticalAlignment = VerticalAlignment.Center; placeholder.Margin = new(3, 0, 0, 0);
        sendButton = Round("\uE74A", "Send request", Submit); sendButton.Width = sendButton.Height = 26; sendButton.Background = Kit.Brush(Kit.Ink); sendButton.Foreground = Kit.Brush(Kit.Paper);
        field.TextChanged += (_, _) => { bool some = field.Text.Trim().Length > 0; placeholder.Visibility = field.Text.Length > 0 ? Visibility.Collapsed : Visibility.Visible; sendButton.IsEnabled = some; };
        field.PreviewKeyDown += (_, e) => { if (e.Key == Key.Enter) { Submit(); e.Handled = true; } else if (e.Key == Key.Escape) { SetTyping(false); e.Handled = true; } };
        sendButton.IsEnabled = false;
        var row = new Grid(); row.ColumnDefinitions.Add(new()); row.ColumnDefinitions.Add(new() { Width = GridLength.Auto }); Grid.SetColumn(sendButton, 1); row.Children.Add(field); row.Children.Add(placeholder); row.Children.Add(sendButton);
        typingBar = new Border { Background = Kit.Brush(Kit.Paper), CornerRadius = new(19), Height = 38, Padding = new(11, 0, 6, 0), Margin = new(12, 0, 12, 12), Child = row, Visibility = Visibility.Collapsed };

        stack.Children.Add(bar); stack.Children.Add(body); stack.Children.Add(typingBar);
        layers.Children.Add(sky); var stage = new Canvas { IsHitTestVisible = false }; stage.Children.Add(bird); layers.Children.Add(stage); layers.Children.Add(scrim); layers.Children.Add(stack);
        capsule.Child = layers; capsule.Width = Compact; capsule.Background = Kit.Brush(Kit.Sky); capsule.HorizontalAlignment = HorizontalAlignment.Center; capsule.VerticalAlignment = VerticalAlignment.Top;
        rim.BorderBrush = Kit.Brush(Colors.White, SystemParameters.HighContrast ? 0.65 : 0.28); rim.BorderThickness = new(1); rim.IsHitTestVisible = false; layers.Children.Add(rim);
        capsule.SizeChanged += (_, _) => Shape(); capsule.MouseLeftButtonDown += Drag;
        AutomationProperties.SetName(this, "Kestrel"); AutomationProperties.SetLiveSetting(label, AutomationLiveSetting.Polite);
        var holder = new Grid { Margin = new(Side, 0, Side, 0) }; holder.Children.Add(capsule); Content = holder; Opacity = 0;
        Refresh();
        SourceInitialized += (_, _) => Kit.Float(this, false, inCaptures);
    }
    static DropShadowEffect Shade() => new() { BlurRadius = 3, ShadowDepth = 1, Direction = 270, Color = Kit.Ink, Opacity = 0.5 };

    static Button Round(string icon, string name, Action act)
    {
        var b = Kit.Pill(icon, Kit.Ink, 0.56, Colors.White, act, 12.5); b.FontFamily = Kit.Icons; b.FontWeight = FontWeights.Normal; b.Width = b.Height = 28; b.Padding = new(0); Label(b, name); return b;
    }
    static void Label(Button b, string name) { AutomationProperties.SetName(b, name); b.ToolTip = name; }
    static void Paint(Button b, bool active) { b.Background = Kit.Brush(active ? Kit.Paper : Kit.Ink, active ? 1 : 0.56); b.Foreground = Kit.Brush(active ? Kit.Ink : Colors.White); }

    void Shape()
    {
        capsule.CornerRadius = rim.CornerRadius = new(corner);
        layers.Clip = new RectangleGeometry(new Rect(0, 0, capsule.ActualWidth, capsule.ActualHeight), corner, corner);
    }

    // MARK: What it says

    (string Kind, string Text) Wanted()
    {
        string heard = state.Heard.Trim(), step = state.Step.Trim(), reply = state.Reply.Trim();
        return state.Phase switch
        {
            Phase.Failed => ("failed", state.Trouble.Length > 0 ? state.Trouble : "Something went wrong."),
            Phase.Paused => ("paused", TookOver ? "Paused. You have the mouse." : "Paused."),
            // Until the first step, what is being worked on.
            Phase.Thinking or Phase.Acting => step.Length > 0 ? ("step", step) : heard.Length > 0 ? ("heard", heard) : default,
            Phase.Listening => heard.Length > 0 ? ("heard", heard) : reply.Length > 0 ? ("reply", reply) : default,
            Phase.Speaking => reply.Length > 0 ? ("reply", reply) : default,
            _ => default,
        };
    }
    public void Refresh()
    {
        var phase = state.Phase; bool failed = phase == Phase.Failed; var wanted = Wanted(); bool open = wanted.Kind is not null || Typing;
        label.Text = phase switch { Phase.Idle => "Ready", Phase.Starting => "Starting", Phase.Listening => state.Muted ? "Muted" : "Listening", Phase.Thinking or Phase.Acting when Typing => "Waiting for you", Phase.Thinking => "Thinking", Phase.Acting => "Working", Phase.Paused => "Paused", Phase.Speaking => "Speaking", _ => "Stopped" };
        hint.Text = phase == Phase.Starting ? "Getting ready" : phase == Phase.Listening && !state.Muted && !open ? "Speak or type" : ""; hint.Visibility = hint.Text.Length > 0 ? Visibility.Visible : Visibility.Collapsed;
        mute.Content = state.Muted ? "\uEC54" : "\uE720"; Label(mute, state.Muted ? "Unmute microphone" : "Mute microphone"); Paint(mute, state.Muted); mute.IsEnabled = !failed;
        pause.Content = phase == Phase.Paused ? "\uE768" : "\uE769"; Label(pause, phase == Phase.Paused ? "Continue" : "Pause"); Paint(pause, phase == Phase.Paused); pause.IsEnabled = !failed;
        Paint(keyboard, Typing); Label(keyboard, Typing ? "Close text field" : "Type a request"); close.Background = Kit.Brush(Kit.Danger, 0.88);
        bird.Set(phase switch { Phase.Starting or Phase.Listening => BirdMood.Listening, Phase.Thinking or Phase.Acting => BirdMood.Working, Phase.Speaking => BirdMood.Done, Phase.Failed => BirdMood.Low, _ => BirdMood.Ready }, state.Steps, () => state.Muted ? 0 : state.Level);

        if (wanted != shown)
        {
            bool fresh = wanted.Kind != shown.Kind; shown = wanted; body.Content = wanted.Kind is null ? null : Block(wanted.Kind, wanted.Text);
            if (fresh && Kit.Moves && wanted.Kind is not null) body.BeginAnimation(OpacityProperty, new DoubleAnimation(0, 1, TimeSpan.FromSeconds(0.24)) { FillBehavior = FillBehavior.Stop });
        }
        typingBar.Visibility = Typing ? Visibility.Visible : Visibility.Collapsed;
        if (body.Content is FrameworkElement f) f.Margin = new(16, 0, 16, Typing ? 8 : 13);
        double width = open ? Expanded : Compact; corner = open ? 24 : 30; Shape();
        if (Kit.Moves && visible) capsule.BeginAnimation(WidthProperty, new DoubleAnimation(width, TimeSpan.FromSeconds(0.2)) { EasingFunction = new CubicEase { EasingMode = EasingMode.EaseOut } });
        else { capsule.BeginAnimation(WidthProperty, null); capsule.Width = width; }
        // The sky stays bright behind the bird and gets deeper where there is something to read.
        bool strong = SystemParameters.HighContrast; double[] a = strong ? [0.38, open ? 0.56 : 0.48, 0.72] : open ? [0.08, 0.24, 0.46] : [0.08, 0.11, 0.16];
        scrim.Background = new LinearGradientBrush([new(Kit.Brush(Kit.Ink, a[0]).Color, 0), new(Kit.Brush(Kit.Ink, a[1]).Color, 0.36), new(Kit.Brush(Kit.Ink, a[2]).Color, 1)], 90);
    }
    FrameworkElement Block(string kind, string text)
    {
        var panel = new StackPanel(); panel.Children.Add(new Border { Height = 1, Background = Kit.Brush(Colors.White, 0.16), Margin = new(0, 0, 0, 8) });
        if (kind == "paused")
        {
            var row = new DockPanel { LastChildFill = true }; var go = Kit.Pill("Continue", Kit.Paper, 1, Kit.Ink, togglePause); DockPanel.SetDock(go, Dock.Right); row.Children.Add(go);
            var t = Kit.Text(text, 13.5, Colors.White, weight: FontWeights.Medium); t.VerticalAlignment = VerticalAlignment.Center; row.Children.Add(t); panel.Children.Add(row); return panel;
        }
        var words = kind is "heard" or "reply" ? Kit.Text(text, 16, Colors.White, Kit.Serif) : Kit.Text(text, kind == "step" ? 13.5 : 13, Colors.White, weight: FontWeights.Medium);
        words.Effect = Shade(); if (kind is "heard" or "reply") words.LineHeight = 22;
        FrameworkElement copy = words;
        if (kind != "failed")
        {
            // About four lines, then it scrolls under a soft edge.
            var scroll = new ScrollViewer { Content = words, MaxHeight = 98, VerticalScrollBarVisibility = ScrollBarVisibility.Hidden, Focusable = false };
            scroll.ScrollChanged += (_, _) => { bool more = scroll.VerticalOffset < scroll.ScrollableHeight - 1; scroll.OpacityMask = more ? new LinearGradientBrush([new(Colors.Black, 0), new(Colors.Black, 0.78), new(Colors.Transparent, 1)], 90) : null; };
            copy = scroll;
        }
        if (kind == "step")
        {
            var row = new DockPanel(); var dot = new System.Windows.Shapes.Ellipse { Width = 6, Height = 6, Fill = Kit.Brush(Kit.Paper), Margin = new(0, 7, 7, 0), VerticalAlignment = VerticalAlignment.Top };
            row.Children.Add(dot); row.Children.Add(copy); copy = row;
        }
        AutomationProperties.SetName(words, kind switch { "heard" => "Heard: ", "step" => "Current step: ", "reply" => "Kestrel says: ", _ => "Error: " } + text);
        panel.Children.Add(copy); return panel;
    }

    // MARK: Typing

    public void SetTyping(bool on)
    {
        if (Typing == on) return;
        if (on) Controls.Hold(Apps.Front());
        Typing = on; long style = (long)Native.GetWindowLong(Handle, -20);
        Native.SetWindowLong(Handle, -20, (nint)(on ? style & ~0x08000000L : style | 0x08000000L));
        Refresh();
        if (on)
        {
            before = Native.GetForegroundWindow(); Appear(); UpdateLayout();
            Apps.Activate(Handle); Activate(); field.Focus(); Keyboard.Focus(field);
        }
        else
        {
            field.Clear(); Keyboard.ClearFocus();
            // The keyboard goes back to where it was.
            if (Native.GetForegroundWindow() == Handle && before != 0 && Native.IsWindow(before)) Apps.Activate(before);
        }
        OnTyping?.Invoke(on);
    }
    void Submit() { var text = field.Text.Trim(); if (text.Length == 0) return; field.Clear(); send(text); }

    // MARK: Place

    Screen.Display Here() => Screen.Of(visible ? Handle : Native.GetForegroundWindow() is not 0 and var w ? w : Handle);
    static string PlaceKey(Screen.Display d) => $"{d.Bounds.X:0},{d.Bounds.Y:0},{d.Bounds.W:0}x{d.Bounds.H:0}";
    void Move(double centerX, double top, Screen.Display d)
    {
        double s = d.Scale, half = Expanded / 2 * s, tall = Math.Max(Bar, capsule.ActualHeight) * s, edge = 8 * s;
        centerX = Math.Clamp(centerX, d.Work.X + half + edge, Math.Max(d.Work.X + half + edge, d.Work.Right - half - edge)); top = Math.Clamp(top, d.Work.Y + edge, Math.Max(d.Work.Y + edge, d.Work.Bottom - tall - edge));
        Native.SetWindowPos(Handle, -1, (int)Math.Round(centerX - Width / 2 * s), (int)Math.Round(top), 0, 0, 0x0001 | 0x0010);
    }
    void Settle()
    {
        var d = Here(); var kept = settings.PlaceOn(PlaceKey(d));
        // Twice, because the first move may be what brings it to another display's scale.
        for (int i = 0; i < 2; i++) if (kept is [var x, var y]) Move(d.Bounds.X + x, d.Work.Y + y, d); else Move(d.Work.MidX, d.Work.Y + 10 * d.Scale, d);
    }
    void Drag(object sender, MouseButtonEventArgs e)
    {
        for (var o = e.OriginalSource as DependencyObject; o is not null; o = o is Visual ? VisualTreeHelper.GetParent(o) : null) if (o is Button or TextBox) return;
        Native.GetCursorPos(out var from); Native.GetWindowRect(Handle, out var at); dragged = false; capsule.CaptureMouse();
        void move(object s, MouseEventArgs a)
        {
            Native.GetCursorPos(out var now); if (!dragged && Math.Abs(now.X - from.X) + Math.Abs(now.Y - from.Y) < 4) return;
            dragged = true; var d = Screen.At(now.X, now.Y); Move((at.Left + at.Right) / 2.0 + now.X - from.X, at.Top + now.Y - from.Y, d);
        }
        void up(object s, EventArgs a)
        {
            capsule.MouseMove -= move; capsule.LostMouseCapture -= up; capsule.MouseLeftButtonUp -= drop;
            if (dragged) { var d = Screen.Of(Handle); Native.GetWindowRect(Handle, out var r); settings.Place(PlaceKey(d), (r.Left + r.Right) / 2.0 - d.Bounds.X, r.Top - d.Work.Y); }
        }
        void drop(object s, MouseButtonEventArgs a) => capsule.ReleaseMouseCapture();
        capsule.MouseMove += move; capsule.LostMouseCapture += up; capsule.MouseLeftButtonUp += drop;
    }
    /// <summary>Where the capsule is, in screen pixels. Read from other threads.</summary>
    Box? area;
    public bool Covers(Spot p) => area?.Has(p) == true;
    void Track() { if (visible && PresentationSource.FromVisual(capsule) is not null) { var a = capsule.PointToScreen(new(0, 0)); var b = capsule.PointToScreen(new(capsule.ActualWidth, capsule.ActualHeight)); area = new(a.X, a.Y, b.X - a.X, b.Y - a.Y); } else area = null; }

    int through;
    /// <summary>Kestrel's own click on something behind it goes through. Called from any thread.</summary>
    public void StepAside(Spot p)
    {
        if (!Covers(p)) return;
        nint h = handle; int mine = Interlocked.Increment(ref through); Native.SetWindowLong(h, -20, (nint)((long)Native.GetWindowLong(h, -20) | 0x20));
        _ = Task.Delay(400).ContinueWith(_ => { if (mine == through) Native.SetWindowLong(h, -20, (nint)((long)Native.GetWindowLong(h, -20) & ~0x20L)); });
    }
    nint handle;

    public void Appear()
    {
        if (visible) return;
        visible = true; Show(); handle = Handle; UpdateLayout(); Settle(); bird.Run(true); LayoutUpdated += OnLayout; LocationChanged += OnLayout; Track();
        BeginAnimation(OpacityProperty, Kit.Moves ? new DoubleAnimation(1, TimeSpan.FromSeconds(0.28)) : null); if (!Kit.Moves) Opacity = 1;
    }
    void OnLayout(object? s, EventArgs e) => Track();
    public void Disappear()
    {
        if (!visible) return;
        if (Typing) SetTyping(false);
        visible = false; area = null; LayoutUpdated -= OnLayout; LocationChanged -= OnLayout;
        void gone() { if (visible) return; bird.Run(false); Hide(); }
        if (!Kit.Moves) { gone(); return; }
        var fade = new DoubleAnimation(0, TimeSpan.FromSeconds(0.22)); fade.Completed += (_, _) => gone(); BeginAnimation(OpacityProperty, fade);
    }
}

/// <summary>The photographed kestrel, bent by its rig, in the left of the capsule.</summary>
sealed class Bird : Image
{
    const double W = 140, H = 92; static readonly Spot center = new(58, 35);
    readonly BirdFlight flight = new(); readonly BirdPainter painter; WriteableBitmap? page; byte[] pixels = [], drawn = []; double density, last; int steps; Func<double> level = () => 0; bool running, busy, stale = true;
    public Bird()
    {
        var photo = new FormatConvertedBitmap(Kit.Picture("bird.png"), PixelFormats.Pbgra32, null, 0); var data = new byte[photo.PixelWidth * photo.PixelHeight * 4]; photo.CopyPixels(data, photo.PixelWidth * 4, 0);
        painter = new(photo.PixelWidth, photo.PixelHeight, data); Width = W; Height = H; Stretch = Stretch.Fill;
    }
    public void Set(BirdMood mood, int count, Func<double> loud) { if (flight.Mood != mood) stale = true; flight.Mood = mood; if (count > steps) flight.Step(); steps = count; level = loud; }
    public void Run(bool on) { if (running == on) return; running = on; last = 0; stale = true; if (on) CompositionTarget.Rendering += Tick; else CompositionTarget.Rendering -= Tick; }
    void Tick(object? s, EventArgs e)
    {
        double now = Stopwatch.GetTimestamp() / (double)Stopwatch.Frequency; bool still = !Kit.Moves;
        // Gliding is slow enough for half as many pictures.
        if (busy || still && !stale || last > 0 && now - last < (flight.Mood == BirdMood.Ready ? 0.031 : 0.0155)) return;
        double scale = VisualTreeHelper.GetDpi(this).DpiScaleX; int w = (int)(W * scale), h = (int)(H * scale);
        if (page is null || density != scale) { density = scale; page = new(w, h, 96, 96, PixelFormats.Pbgra32, null); Source = page; pixels = new byte[w * h * 4]; }
        var frame = still ? flight.Still() : flight.Advance(last == 0 ? 1 / 60.0 : now - last, level()); last = now; stale = false; busy = true; var into = pixels; var on = page;
        // Drawing leaves the interface's own thread free.
        Task.Run(() => painter.Draw(frame, flight, still, center, 86, 48, scale, into, w, h)).ContinueWith(_ => Dispatcher.BeginInvoke(() => { busy = false; if (page == on) on.WritePixels(new(0, 0, w, h), into, w * 4, 0); }));
    }
}

/// <summary>Kestrel's own pointer, which shows where it clicks.</summary>
sealed class Pointer : Window
{
    const double Size = 92, Hot = 30; readonly Canvas2 canvas = new(); readonly bool inCaptures; Spot? target, now; Pointing kind; double pulse; bool pressing, ticking;
    public Pointer(bool inCaptures)
    {
        this.inCaptures = inCaptures; Title = "Kestrel pointer"; WindowStyle = WindowStyle.None; AllowsTransparency = true; Background = null; ResizeMode = ResizeMode.NoResize; ShowInTaskbar = false; ShowActivated = false; Topmost = true; IsHitTestVisible = false;
        Width = Height = Size; Content = canvas; WindowStartupLocation = WindowStartupLocation.Manual; Left = Top = -200; SourceInitialized += (_, _) => Kit.Float(this, true, inCaptures);
    }
    public void To(Spot? point, Pointing how)
    {
        if (point is not { } p) { if (target is null) return; target = now = null; pressing = false; pulse = 0; Tick(false); Hide(); return; }
        bool press = how == Pointing.Press && (kind != Pointing.Press || target != p); kind = how; target = p; canvas.Kind = how;
        if (!IsVisible) Show();
        if (now is null || !Kit.Moves) { now = p; Place(); }
        if (press) { pulse = Kit.Moves ? 0.01 : 0.55; pressing = Kit.Moves; } else if (how != Pointing.Press) { pulse = 0; pressing = false; }
        canvas.Pulse = pulse; canvas.InvalidateVisual(); if (Kit.Moves) Tick(true);
    }
    void Place()
    {
        if (now is not { } p) return; double s = Screen.At((int)p.X, (int)p.Y).Scale;
        Native.SetWindowPos(new WindowInteropHelper(this).Handle, -1, (int)Math.Round(p.X - Hot * s), (int)Math.Round(p.Y - Hot * s), 0, 0, 0x0001 | 0x0010);
    }
    void Tick(bool on) { if (on == ticking) return; ticking = on; if (on) CompositionTarget.Rendering += Move; else CompositionTarget.Rendering -= Move; }
    void Move(object? s, EventArgs e)
    {
        bool more = false;
        if (target is { } t && now is { } n)
        {
            double dx = t.X - n.X, dy = t.Y - n.Y;
            if (dx * dx + dy * dy > 0.25) { now = new(n.X + dx * 0.28, n.Y + dy * 0.28); more = true; Place(); } else if (n != t) { now = t; Place(); }
        }
        if (pressing) { pulse += 0.055; if (pulse >= 1) { pulse = kind == Pointing.Press ? 1 : 0; pressing = false; } else more = true; canvas.Pulse = pulse; canvas.InvalidateVisual(); }
        if (!more) Tick(false);
    }
    sealed class Canvas2 : FrameworkElement
    {
        public Pointing Kind; public double Pulse;
        static readonly Geometry dart = Geometry.Parse("M30,30 L32,50 L37.5,44.5 L46.5,43.5 Z"), shade = Geometry.Parse("M30,32 L32,52 L37.5,46.5 L46.5,45.5 Z");
        protected override void OnRender(DrawingContext d)
        {
            var tip = new Point(Hot, Hot); Pen pen(Color c, double a, double w) => new(Kit.Brush(c, a), w) { LineJoin = PenLineJoin.Round };
            if (Kind == Pointing.Press && Pulse > 0)
            {
                double t = Math.Min(1, Pulse), r = 7 + t * 17, a = (1 - t * 0.72) * 0.65;
                d.DrawEllipse(Kit.Brush(Kit.Action, a * 0.28), pen(Kit.Paper, a, 2.4), tip, r, r); d.DrawEllipse(null, pen(Kit.Action, a * 0.95, 1.4), tip, r - 1.2, r - 1.2);
            }
            else if (Kind is Pointing.Drag or Pointing.Type) { double r = Kind == Pointing.Drag ? 11 : 9; d.DrawEllipse(null, pen(Kit.Action, 0.55, 1.8), tip, r, r); }
            for (int i = 4; i > 0; i--) d.DrawGeometry(null, pen(Kit.Ink, 0.07, i * 2), shade);
            d.DrawGeometry(Kit.Brush(Kit.Action), pen(Kit.Paper, 1, 1.8), dart);
            foreach (var (x, y, r, a) in new[] { (47.5, 50.5, 2.2, 0.88), (52.5, 54.5, 1.6, 0.56) }) { d.DrawEllipse(Kit.Brush(Kit.Paper, a), null, new(x, y), r + 0.7, r + 0.7); d.DrawEllipse(Kit.Brush(Kit.Action, a), null, new(x, y), r, r); }
        }
    }
}

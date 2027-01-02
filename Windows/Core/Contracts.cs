namespace Kestrel;

/// <summary>Set as the extra info of every input Kestrel sends, so its own clicks
/// are never mistaken for the owner taking over.</summary>
public static class Mark { public const long Value = 0x4B455354; }

public readonly record struct Spot(double X, double Y);

/// <summary>A box as left, top, width and height.</summary>
public readonly record struct Box(double X, double Y, double W, double H)
{
    public double Right => X + W;
    public double Bottom => Y + H;
    public double MidX => X + W / 2;
    public double MidY => Y + H / 2;
    public Spot Middle => new(MidX, MidY);
    public Box Grow(double by) => new(X - by, Y - by, W + 2 * by, H + 2 * by);
    public bool Has(Spot p) => p.X >= X && p.X < Right && p.Y >= Y && p.Y < Bottom;
    public Box? Shared(Box o)
    {
        double l = Math.Max(X, o.X), t = Math.Max(Y, o.Y), r = Math.Min(Right, o.Right), b = Math.Min(Bottom, o.Bottom);
        return r > l && b > t ? new Box(l, t, r - l, b - t) : null;
    }
}

/// <summary>Something on the screen with words. Boxes are fractions of the display from its top left corner.</summary>
public sealed record ScreenItem(string Words, Box Box, bool Control = false, bool? On = null, bool Picked = false)
{
    public Spot Middle => Box.Middle;
}

/// <summary>A picture of a display, four bytes a pixel: blue, green, red and nothing.</summary>
public sealed record Frame(int Width, int Height, byte[] Pixels) { public int Stride => Width * 4; }

/// <summary>One look at the display Kestrel is working on. Others are the titles of the app's other windows.</summary>
public sealed record Look(Frame Image, IReadOnlyList<ScreenItem> Items, Box Display, string App, string? Window, string? Focus, IReadOnlyList<string>? Others = null, Said Described = Said.All)
{
    /// <summary>What the owner selected in the app, unless it is a password.</summary>
    public string? Selection { get; init; }
    /// <summary>The other apps that are open.</summary>
    public IReadOnlyList<string> Open { get; init; } = [];
    /// <summary>Which display this is, when there are several.</summary>
    public string? Place { get; init; }
}

/// <summary>How much an app said about its controls at the moment of the picture.</summary>
public enum Said { All, Some, None }

public enum Ended { Did, Already, Held, Unsure, Sent }

/// <summary>What came of one step. Did means the PC itself showed it. Sent means nothing
/// was there to check it by. Held means nothing was sent. Unsure means it was sent, and
/// the screen isn't what was expected.</summary>
public readonly record struct Outcome(Ended Kind, string Note)
{
    public static Outcome Did(string note) => new(Ended.Did, note);
    public static Outcome Sent(string note) => new(Ended.Sent, note);
    public static Outcome Already(string note) => new(Ended.Already, note);
    public static Outcome Held(string note) => new(Ended.Held, note);
    public static Outcome Unsure(string note) => new(Ended.Unsure, note);
    /// <summary>The plan goes on.</summary>
    public bool Fine => Kind is Ended.Did or Ended.Already or Ended.Sent;
    /// <summary>Seen to have worked. Only this teaches Kestrel anything.</summary>
    public bool Verified => Kind is Ended.Did or Ended.Already;
}

public enum Pointing { Move, Press, Drag, Type }

/// <summary>Eyes and hands.</summary>
public interface IBody
{
    void ClearDrawings();
    Task<Look> LookAsync(CancellationToken stop);
    /// <summary>The look the next steps were planned from. Another one may have been taken since.</summary>
    void Use(Look look) { }
    /// <summary>Runs one step and its check. Stops quickly when cancelled.</summary>
    Task<Outcome> RunAsync(Step step, CancellationToken stop);
    /// <summary>Where Kestrel's pointer is going, in screen pixels, before each click.</summary>
    Action<Spot, Pointing>? OnPoint { get; set; }
}

/// <summary>One update from speech recognition. Pause means the owner may be finished.</summary>
public readonly record struct Heard(string Text, bool Final, bool Pause = false);

public interface IEars
{
    bool Muted { get; set; }
    Action<double>? OnLevel { get; set; }
    Task PrewarmAsync();
    /// <summary>Starts listening. The reader ends with an error when listening breaks.</summary>
    Task<System.Threading.Channels.ChannelReader<Heard>> OpenAsync();
    void Close();
}

/// <summary>Ears that can't be used. Typed requests still work.</summary>
public sealed class EarsRefused(string message) : Exception(message);
/// <summary>Something went wrong, in words for the owner.</summary>
public sealed class Trouble(string message) : Exception(message);

public interface IVoice
{
    bool Enabled { get; }
    bool IsSpeaking { get; }
    Action<bool>? OnSpeakingChange { get; set; }
    void Say(string text);
    void Stop();
}

public sealed class SilentVoice : IVoice
{
    public bool Enabled => false;
    public bool IsSpeaking => false;
    public Action<bool>? OnSpeakingChange { get; set; }
    public void Say(string text) { }
    public void Stop() { }
}

public enum Phase { Idle, Starting, Listening, Thinking, Acting, Paused, Speaking, Failed }

/// <summary>What the overlay shows. The call writes it, the overlay only reads it.</summary>
public sealed class CallState
{
    public event Action? Changed;
    Phase phase; string heard = "", step = "", reply = "", trouble = ""; int steps; double level; bool muted; Spot? pointer; Pointing pointing;
    void Set<T>(ref T field, T value) { if (EqualityComparer<T>.Default.Equals(field, value)) return; field = value; Changed?.Invoke(); }
    public Phase Phase { get => phase; set => Set(ref phase, value); }
    /// <summary>What went wrong, when the phase is Failed.</summary>
    public string Trouble { get => trouble; set => Set(ref trouble, value); }
    public string Heard { get => heard; set => Set(ref heard, value); }
    public string Step { get => step; set => Set(ref step, value); }
    public string Reply { get => reply; set => Set(ref reply, value); }
    /// <summary>Goes up with every finished step. The bird flicks its wings.</summary>
    public int Steps { get => steps; set => Set(ref steps, value); }
    /// <summary>How loud the owner is, 0 to 1. Read every frame, so it doesn't announce itself.</summary>
    public double Level { get => level; set => level = value; }
    public bool Muted { get => muted; set => Set(ref muted, value); }
    public Spot? Pointer { get => pointer; set => Set(ref pointer, value); }
    public Pointing Pointing { get => pointing; set => Set(ref pointing, value); }
    public bool Live => phase is not (Phase.Idle or Phase.Failed);
}

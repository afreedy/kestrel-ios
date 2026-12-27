namespace Kestrel;

/// <summary>Reads key chords such as "ctrl+shift+n". Letters are looked up on the layout by whoever presses them.</summary>
public static class Chords
{
    [Flags] public enum Mods { None = 0, Ctrl = 1, Alt = 2, Shift = 4, Win = 8 }
    /// <summary>A named key by its Windows code, or one character.</summary>
    public sealed record Chord(Mods Mods, ushort Code, char? Char);

    static readonly Dictionary<string, Mods> mods = new()
    {
        ["ctrl"] = Mods.Ctrl, ["control"] = Mods.Ctrl, ["shift"] = Mods.Shift, ["alt"] = Mods.Alt, ["win"] = Mods.Win, ["windows"] = Mods.Win, ["super"] = Mods.Win, ["meta"] = Mods.Win,
        // Models that think of a Mac mean these.
        ["cmd"] = Mods.Ctrl, ["command"] = Mods.Ctrl, ["option"] = Mods.Alt, ["opt"] = Mods.Alt,
    };
    static readonly Dictionary<string, ushort> named = Names();
    static Dictionary<string, ushort> Names()
    {
        var all = new Dictionary<string, ushort>
        {
            ["return"] = 0x0D, ["enter"] = 0x0D, ["tab"] = 0x09, ["space"] = 0x20, ["spacebar"] = 0x20, ["backspace"] = 0x08, ["delete"] = 0x2E, ["del"] = 0x2E, ["forwarddelete"] = 0x2E,
            ["esc"] = 0x1B, ["escape"] = 0x1B, ["left"] = 0x25, ["up"] = 0x26, ["right"] = 0x27, ["down"] = 0x28, ["arrowleft"] = 0x25, ["arrowup"] = 0x26, ["arrowright"] = 0x27, ["arrowdown"] = 0x28,
            ["home"] = 0x24, ["end"] = 0x23, ["pageup"] = 0x21, ["pgup"] = 0x21, ["pagedown"] = 0x22, ["pgdn"] = 0x22, ["insert"] = 0x2D, ["ins"] = 0x2D, ["printscreen"] = 0x2C, ["prtsc"] = 0x2C,
            ["menu"] = 0x5D, ["apps"] = 0x5D, ["capslock"] = 0x14, ["pause"] = 0x13,
            ["volumeup"] = 0xAF, ["volumedown"] = 0xAE, ["volumemute"] = 0xAD, ["mute"] = 0xAD, ["playpause"] = 0xB3, ["nexttrack"] = 0xB0, ["previoustrack"] = 0xB1,
        };
        for (ushort i = 1; i <= 24; i++) all[$"f{i}"] = (ushort)(0x6F + i);
        return all;
    }

    public static Chord Read(string raw)
    {
        var tokens = Split(raw);
        if (tokens.Count == 0) throw new Refused("No key was given.");
        var held = Mods.None;
        foreach (var token in tokens[..^1]) held |= mods.TryGetValue(token.ToLowerInvariant(), out var mod) ? mod : throw new Refused($"Unknown modifier \"{token}\" in \"{raw}\".");
        var key = tokens[^1]; var low = key.ToLowerInvariant();
        // The Windows key alone opens Start.
        if (tokens.Count == 1 && low is "win" or "windows" or "super" or "meta") return new(held, 0x5B, null);
        if (tokens.Count == 1 && low == "alt") return new(held, 0x12, null);
        if (mods.ContainsKey(low)) throw new Refused($"Modifier \"{key}\" needs a key to press.");
        if (low is "plus" or "minus") return new(held, 0, low == "plus" ? '+' : '-');
        if (named.TryGetValue(low.Replace(" ", ""), out var code)) return new(held, code, null);
        return key.Length == 1 ? new(held, 0, key[0]) : throw new Refused($"Unknown key \"{key}\".");
    }

    /// <summary>"ctrl++" and "+" mean the plus key itself.</summary>
    public static List<string> Split(string raw)
    {
        var s = raw.Trim();
        if (s.Length == 0) return [];
        if (s == "+") return ["+"];
        bool plus = s.EndsWith("++") || s.EndsWith('+');
        var parts = s.Split('+', StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries).ToList();
        if (plus) parts.Add("+");
        return parts;
    }
}

/// <summary>Esc twice ends the call. Moving the mouse on purpose, or clicking, takes over.</summary>
public sealed class TakeOver(double escapeWindow = 1.0, double moveWindow = 0.3, double moveThreshold = 40)
{
    public enum Action { None, End, Pause }
    double? escape; readonly List<(double At, Spot Point)> samples = [];
    public void Reset() { escape = null; samples.Clear(); }
    public void ClearMovement() => samples.Clear();
    static bool Live(Phase p) => p is not (Phase.Idle or Phase.Failed);

    public Action EscapeDown(double now, Phase phase)
    {
        if (!Live(phase)) { Reset(); return Action.None; }
        if (escape is { } before && now >= before && now - before <= escapeWindow) { Reset(); return Action.End; }
        escape = now;
        return Action.None;
    }
    public Action Click(bool onOverlay, Phase phase)
    {
        if (phase != Phase.Acting || onOverlay) return Action.None;
        samples.Clear();
        return Action.Pause;
    }
    /// <summary>Points at 96 to the inch, so a dense screen doesn't make it jumpy.</summary>
    public Action Move(Spot point, double now, Phase phase)
    {
        if (phase != Phase.Acting) { samples.Clear(); return Action.None; }
        samples.RemoveAll(s => now - s.At > moveWindow);
        samples.Add((now, point));
        if (!samples.Any(s => double.Hypot(point.X - s.Point.X, point.Y - s.Point.Y) > moveThreshold)) return Action.None;
        samples.Clear();
        return Action.Pause;
    }
}

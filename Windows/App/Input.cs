using System.Runtime.InteropServices;
namespace Kestrel;

/// <summary>Sends marked clicks and keys, and always lets go of what it holds.</summary>
static class Input
{
    const uint Moved = 1, LeftDown = 2, LeftUp = 4, RightDown = 8, RightUp = 16, Wheel = 0x800, HWheel = 0x1000, Everywhere = 0x4000, Absolute = 0x8000;
    const uint KeyExtended = 1, KeyUp = 2, KeyUnicode = 4;
    static Native.INPUT Mouse(uint flags, int data = 0, int x = 0, int y = 0) => new() { Type = 0, Mouse = new() { Flags = flags, Data = data, X = x, Y = y, Extra = (nuint)Mark.Value } };
    static Native.INPUT Key(ushort vk, ushort scan, uint flags) => new() { Type = 1, Key = new() { Vk = vk, Scan = scan, Flags = flags, Extra = (nuint)Mark.Value } };
    static void Send(params Native.INPUT[] all) { if (Native.SendInput((uint)all.Length, all, Marshal.SizeOf<Native.INPUT>()) != all.Length) throw new Trouble("Windows didn’t let me use the mouse or keyboard here."); }

    static Native.INPUT To(Spot p)
    {
        int l = Native.GetSystemMetrics(76), t = Native.GetSystemMetrics(77), w = Native.GetSystemMetrics(78), h = Native.GetSystemMetrics(79);
        return Mouse(Moved | Absolute | Everywhere, 0, (int)Math.Ceiling((p.X - l) * 65536 / w), (int)Math.Ceiling((p.Y - t) * 65536 / h));
    }

    public static async Task Click(Spot at, ClickKind kind, CancellationToken stop)
    {
        Send(To(at)); await Task.Delay(10, stop);
        var (down, up) = kind == ClickKind.Right ? (RightDown, RightUp) : (LeftDown, LeftUp);
        for (int i = 0; i < (kind == ClickKind.Double ? 2 : 1); i++)
        {
            if (i > 0) await Task.Delay(30);
            Send(Mouse(down)); try { await Task.Delay(15); } finally { Send(Mouse(up)); }
        }
    }
    public static async Task Scroll(Way way, Far far, Spot at, CancellationToken stop)
    {
        Send(To(at)); await Task.Delay(10, stop);
        int notches = far switch { Far.Little => 2, Far.Half => 5, Far.Page => 9, _ => 60 };
        int amount = way is Way.Up or Way.Right ? 120 : -120;
        for (int i = 0; i < notches; i++) { Send(Mouse(way is Way.Up or Way.Down ? Wheel : HWheel, amount)); await Task.Delay(far == Far.End ? 6 : 14, stop); }
    }
    public static async Task Drag(Spot from, Spot to, Action<Spot> passing, CancellationToken stop)
    {
        Send(To(from)); await Task.Delay(20, stop);
        Send(Mouse(LeftDown));
        try
        {
            // Held a moment first, or it is taken for a click.
            await Task.Delay(90, stop);
            int steps = Math.Clamp((int)(double.Hypot(to.X - from.X, to.Y - from.Y) / 18), 14, 32);
            for (int i = 1; i <= steps; i++)
            {
                double t = (double)i / steps; var at = new Spot(from.X + (to.X - from.X) * t, from.Y + (to.Y - from.Y) * t);
                if (i == steps / 2 || i == steps) passing(at);
                Send(To(at)); await Task.Delay(12, stop);
            }
            await Task.Delay(100, stop);
        }
        finally { Send(Mouse(LeftUp)); }
    }

    static bool Extended(ushort vk) => vk is >= 0x21 and <= 0x28 or 0x2C or 0x2D or 0x2E or 0x5B or 0x5C or 0x5D or 0x6F or (>= 0xAD and <= 0xB7);
    static Native.INPUT Press(ushort vk, bool down, nint layout) => Key(vk, (ushort)Native.MapVirtualKeyExW(vk, 0, layout), (down ? 0 : KeyUp) | (Extended(vk) ? KeyExtended : 0));
    static nint Layout() => Native.GetKeyboardLayout(Native.GetWindowThreadProcessId(Native.GetForegroundWindow(), out _));

    /// <summary>The key and the modifiers for a character on the layout in use.</summary>
    static (ushort Vk, Chords.Mods Mods)? Find(char c, nint layout)
    {
        short s = Native.VkKeyScanExW(c, layout);
        if (s == -1) return null;
        return ((ushort)(s & 0xFF), ((s & 0x100) != 0 ? Chords.Mods.Shift : 0) | ((s & 0x200) != 0 ? Chords.Mods.Ctrl : 0) | ((s & 0x400) != 0 ? Chords.Mods.Alt : 0));
    }
    public static async Task Chord(Chords.Chord chord, int times, CancellationToken stop)
    {
        nint layout = Layout(); ushort vk = chord.Code; var mods = chord.Mods;
        if (chord.Char is { } c) { var found = Find(c, layout) ?? throw new Refused($"There is no \"{c}\" key on this keyboard."); vk = found.Vk; mods |= found.Mods; }
        ushort[] held = [.. new[] { (Chords.Mods.Win, (ushort)0x5B), (Chords.Mods.Ctrl, (ushort)0x11), (Chords.Mods.Alt, (ushort)0x12), (Chords.Mods.Shift, (ushort)0x10) }.Where(m => mods.HasFlag(m.Item1)).Select(m => m.Item2)];
        for (int i = 0; i < times; i++)
        {
            if (i > 0) await Task.Delay(20, stop);
            stop.ThrowIfCancellationRequested();
            Send([.. held.Select(k => Press(k, true, layout)), Press(vk, true, layout)]);
            try { await Task.Delay(15); } finally { Send([Press(vk, false, layout), .. held.Reverse().Select(k => Press(k, false, layout))]); }
        }
    }
    public static Task Return(CancellationToken stop) => Chord(new(Chords.Mods.None, 0x0D, null), 1, stop);

    /// <summary>Any language and emoji. New lines are the Enter key.</summary>
    public static async Task Type(string text, bool asKeys, CancellationToken stop)
    {
        nint layout = Layout();
        // Calculator and other apps without a text field go by the key.
        if (asKeys && text.Length <= 60 && text.All(c => c is >= ' ' and < (char)127) && text.All(c => Find(c, layout) is not null))
        {
            foreach (var c in text) { await Chord(new(Chords.Mods.None, 0, c), 1, stop); await Task.Delay(8, stop); }
            return;
        }
        var lines = text.Replace("\r\n", "\n").Replace('\r', '\n').Split('\n');
        for (int n = 0; n < lines.Length; n++)
        {
            if (n > 0) { await Return(stop); await Task.Delay(12, stop); }
            for (int at = 0; at < lines[n].Length;)
            {
                int end = Math.Min(lines[n].Length, at + 12); if (end < lines[n].Length && char.IsHighSurrogate(lines[n][end - 1])) end++;
                stop.ThrowIfCancellationRequested();
                Send([.. lines[n][at..end].SelectMany(c => c == '\t' ? new[] { Press(9, true, layout), Press(9, false, layout) } : [Key(0, c, KeyUnicode), Key(0, c, KeyUnicode | KeyUp)])]);
                at = end;
                await Task.Delay(8, stop);
            }
        }
    }
    /// <summary>Windows lets an app bring a window forward only if it had the last input.
    /// This key does nothing anywhere.</summary>
    public static void Nudge() => Send(Key(0xE8, 0, 0), Key(0xE8, 0, KeyUp));
}

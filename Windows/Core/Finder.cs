using System.Globalization;
using System.Text;
namespace Kestrel;

/// <summary>Finds one thing on the screen by its words, or says that it can't. A guess
/// between two buttons is worse than asking again.</summary>
public static class Finder
{
    public readonly record struct Found(IReadOnlyList<ScreenItem> Items)
    {
        public ScreenItem? One => Items.Count == 1 ? Items[0] : null;
        public bool None => Items.Count == 0;
    }

    /// <summary>No case, accents or full-width letters.</summary>
    public static string Fold(string text)
    {
        var flat = text.Normalize(NormalizationForm.FormKD);
        var kept = new StringBuilder(flat.Length);
        foreach (var c in flat) if (CharUnicodeInfo.GetUnicodeCategory(c) != UnicodeCategory.NonSpacingMark) kept.Append(char.ToLowerInvariant(c));
        // Put Hangul and the like back together.
        return kept.ToString().Normalize(NormalizationForm.FormC);
    }
    public static string Plain(string text)
    {
        var s = Fold(text); var kept = new StringBuilder(s.Length);
        for (int i = 0; i < s.Length; i++)
        {
            var c = s[i];
            if (char.IsLetterOrDigit(c) || char.IsSurrogate(c)) kept.Append(c);
            else if (c is '\'' or '’') { }
            // "1,363" is one number.
            else if (c == ',' && i > 0 && i + 1 < s.Length && char.IsDigit(s[i - 1]) && char.IsDigit(s[i + 1])) { }
            else kept.Append(' ');
        }
        return string.Join(" ", kept.ToString().Split(' ', StringSplitOptions.RemoveEmptyEntries));
    }
    /// <summary>Reading a picture mixes these up.</summary>
    public static string Alike(string text) => string.Concat(text.Select(c => c switch { '0' => 'o', '1' or 'i' or '|' => 'l', '5' => 's', _ => c }));
    public static string Symbol(string text) => text.Trim().Replace("…", "...") switch { "−" or "–" or "—" => "-", "×" or "*" => "×", "÷" or "/" => "÷", var t => t };
    /// <summary>Menu titles ignore case, "…", the shortcut behind a tab and the underlined letter.</summary>
    public static string MenuTitle(string text) => Fold(text.Split('\t')[0].Replace("&", "")).Trim().TrimEnd('.', '…').Trim();

    /// <summary>What Windows calls these on buttons, such as in Calculator.</summary>
    static readonly Dictionary<string, string[]> spoken = new() { ["+"] = ["plus", "add"], ["-"] = ["minus", "subtract"], ["×"] = ["multiply by", "multiply"], ["÷"] = ["divide by", "divide"], ["="] = ["equals"], ["%"] = ["percent"] };
    static readonly string[] digits = ["zero", "one", "two", "three", "four", "five", "six", "seven", "eight", "nine"];

    /// <summary>Said when nothing on the screen has those words.</summary>
    public const string Missing = "wasn't found on the screen";
    public static string NotThere(string words, IEnumerable<ScreenItem> items)
    {
        var wanted = SkillText.Terms(words);
        var close = items.Where(i => i.Words.Length <= 60).Select(i => (i.Words, Alike: SkillText.Alike(wanted, SkillText.Terms(i.Words)))).Where(i => i.Alike >= 0.5).OrderByDescending(i => i.Alike).Select(i => i.Words).Distinct().Take(3).ToList();
        return $"\"{words}\" {Missing}." + (close.Count == 0 ? "" : " Close to it: " + string.Join(", ", close.Select(c => $"\"{c}\"")) + ".");
    }

    /// <summary>The whole label, then letters that look alike, then nearly all of it from the start.</summary>
    public static Found Find(string words, IEnumerable<ScreenItem> items, Spot? near = null)
    {
        var trimmed = words.Trim();
        if (trimmed.Length == 0) return new([]);
        var all = items.ToList(); var wanted = Plain(trimmed);
        if (wanted.Length == 0)
        {
            var sign = Symbol(trimmed);
            foreach (var hits in new[] { all.Where(i => i.Words.Trim() == trimmed), all.Where(i => Symbol(i.Words) == sign), spoken.TryGetValue(sign, out var names) ? all.Where(i => i.Control && names.Contains(Plain(i.Words))) : [] })
                if (hits.ToList() is { Count: > 0 } some) return Pick(some, near);
            return new([]);
        }
        var ready = all.Select(i => (Item: i, Label: Plain(i.Words))).ToList(); var like = Alike(wanted);
        foreach (var test in new Func<string, bool>[] {
            l => l == wanted, l => Alike(l) == like,
            l => wanted.Length >= 0.6 * l.Length && (l.StartsWith(wanted + " ") || Unspaced(wanted) && l.StartsWith(wanted)) })
            if (ready.Where(r => test(r.Label)).Select(r => r.Item).ToList() is { Count: > 0 } hits) return Pick(hits, near);
        // Calculator calls its keys by name.
        if (wanted.Length == 1 && char.IsAsciiDigit(wanted[0]) && ready.Where(r => r.Item.Control && r.Label == digits[wanted[0] - '0']).Select(r => r.Item).ToList() is { Count: > 0 } keys) return Pick(keys, near);
        return new([]);
    }

    /// <summary>Controls and words read off the picture, without saying the same thing twice.</summary>
    public static List<ScreenItem> Merge(IEnumerable<ScreenItem> controls, IEnumerable<ScreenItem> read)
    {
        var kept = new List<(ScreenItem Item, string Text)>();
        foreach (var item in controls.Concat(read).OrderBy(Rank))
        {
            var text = Plain(item.Words);
            if (!kept.Any(k => Overlaps(k.Item.Box, item.Box) && (text.Length > 0 && k.Text.Length > 0 ? k.Text == text || Alike(k.Text) == Alike(text) : Symbol(k.Item.Words) == Symbol(item.Words)))) kept.Add((item, text));
        }
        return [.. kept.Select(k => k.Item)];
    }

    /// <summary>For a check, whole words anywhere on a line are enough.</summary>
    public static bool Shows(string words, IEnumerable<ScreenItem> items)
    {
        var trimmed = words.Trim();
        if (trimmed.Length == 0) return false;
        var wanted = Plain(trimmed);
        bool signs = trimmed.Any(c => !char.IsLetterOrDigit(c) && !char.IsWhiteSpace(c) && !char.IsPunctuation(c) && !char.IsSurrogate(c));
        if (wanted.Length == 0 || signs)
        {
            var lower = trimmed.ToLowerInvariant();
            if (items.Any(i => i.Words.ToLowerInvariant().Contains(lower))) return true;
            return wanted.Length == 0 && items.Any(i => Symbol(i.Words).Contains(Symbol(trimmed)));
        }
        var like = $" {Alike(wanted)} "; bool unspaced = Unspaced(wanted);
        return items.Select(i => Plain(i.Words)).Any(line => unspaced ? line.Replace(" ", "").Contains(wanted.Replace(" ", "")) : $" {line} ".Contains($" {wanted} ") || Alike($" {line} ").Contains(like));
    }

    public static string Region(Box box)
    {
        if (box.MidY > 0.955) return "taskbar";
        var v = box.MidY < 0.33 ? "top" : box.MidY > 0.67 ? "bottom" : "middle"; var h = box.MidX < 0.33 ? "left" : box.MidX > 0.67 ? "right" : "center";
        return (v, h) switch { ("middle", "center") => "center", ("middle", _) => h, (_, "center") => v, _ => $"{v} {h}" };
    }
    public static string Several(string words, IReadOnlyList<ScreenItem> matches) =>
        $"There are {matches.Count} of \"{words}\" on the screen ({string.Join(", ", matches.Take(5).Select(m => Region(m.Box)))}{(matches.Count > 5 ? ", …" : "")}). Say which with \"at\".";

    static Found Pick(List<ScreenItem> hits, Spot? near)
    {
        var kept = new List<ScreenItem>();
        foreach (var hit in hits.OrderBy(Rank)) if (!kept.Any(k => Overlaps(k.Box, hit.Box))) kept.Add(hit);
        if (kept.Count <= 1) return new(kept);
        ScreenItem? inside() => near is { } p && kept.Where(k => k.Box.Grow(0.004).Has(p)).ToList() is [var one] ? one : null;
        if (inside() is { } first) return new([first]);
        // The field rather than the label beside it.
        if (kept.Where(k => k.Control).ToList() is { Count: > 0 } controls) kept = controls;
        if (kept.Count == 1 || near is not { } spot) return new(kept);
        if (inside() is { } second) return new([second]);
        var ranked = kept.Select(k =>
        {
            double dx = Math.Max(Math.Max(k.Box.X - spot.X, 0), spot.X - k.Box.Right), dy = Math.Max(Math.Max(k.Box.Y - spot.Y, 0), spot.Y - k.Box.Bottom);
            double middle = double.Hypot(k.Middle.X - spot.X, k.Middle.Y - spot.Y);
            return (Item: k, Away: Math.Min(double.Hypot(dx, dy) + middle * 0.15, middle));
        }).OrderBy(r => r.Away).ToList();
        return ranked[0].Away < 0.14 && ranked[1].Away > ranked[0].Away * 1.8 ? new([ranked[0].Item]) : new(kept);
    }
    static int Rank(ScreenItem i) => i.On is not null ? 0 : i.Control ? 1 : 2;
    static bool Overlaps(Box a, Box b)
    {
        if (a.Grow(0.006).Has(b.Middle) || b.Grow(0.006).Has(a.Middle)) return true;
        double least = Math.Min(a.W * a.H, b.W * b.H);
        return a.Shared(b) is { } both && least > 0 && both.W * both.H / least > 0.45;
    }
    static bool Unspaced(string text) => text.Any(c => c is >= '\u4E00' and <= '\u9FFF' or >= '\u3400' and <= '\u4DBF' or >= '\u3040' and <= '\u30FF' or >= '\uAC00' and <= '\uD7AF' or >= '\u0E00' and <= '\u0E7F');
}

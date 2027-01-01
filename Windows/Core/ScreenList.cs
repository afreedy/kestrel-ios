namespace Kestrel;

/// <summary>What is on one picture, numbered, so a model can name a thing instead of a place.
/// It goes with its picture and isn't kept in the history of the call. The same as in iOS/App/Planner/ScreenList.swift.</summary>
public sealed class ScreenList
{
    /// <summary>The bridge knows this line too, to leave the list out when it compares two turns.</summary>
    public const string Title = "CONTROLS ON THIS PICTURE";
    public IReadOnlyList<ScreenItem> Items { get; }

    public ScreenList(IEnumerable<ScreenItem> all, int most = 90)
    {
        static string clean(string words) { var one = string.Join(' ', words.Split((char[]?)null, StringSplitOptions.RemoveEmptyEntries)); return one.Length <= 60 ? one : one[..(char.IsHighSurrogate(one[59]) ? 59 : 60)]; }
        static bool same(Box a, Box b) => Math.Abs(a.MidX - b.MidX) < 0.01 && Math.Abs(a.MidY - b.MidY) < 0.01;
        var kept = new List<ScreenItem>();
        var usable = all.Select(i => i with { Words = clean(i.Words) }).Where(i => i.Words.Length > 0 && i.Box is { W: > 0, H: > 0 } && i.Box.MidX is >= 0 and <= 1 && i.Box.MidY is >= 0 and <= 1).ToList();
        // A window or a list around everything isn't a thing to click.
        foreach (var item in usable.Where(i => i.Control && (i.On is not null || i.Box.W * i.Box.H < 0.4)))
            if (!kept.Any(k => k.On == item.On && Finder.Plain(k.Words) == Finder.Plain(item.Words) && same(k.Box, item.Box))) kept.Add(item);
        var described = kept.Select(k => (k.Box, Label: $" {Finder.Plain(k.Words)} ")).ToList();
        // Words read off a control that is listed already say nothing new.
        foreach (var item in usable.Where(i => !i.Control))
        {
            var name = $" {Finder.Plain(item.Words)} ";
            if (!described.Any(c => c.Box.Grow(0.01).Has(item.Middle) && (c.Label.Contains(name) || c.Label.Length > 2 && name.Contains(c.Label)))) kept.Add(item);
        }
        static int rank(ScreenItem i) => i.On is not null ? 0 : i.Control ? 1 : i.Words.Length < 32 ? 2 : 3;
        if (kept.Count > most) kept = [.. kept.OrderBy(rank).Take(most)];
        Items = [.. kept.OrderBy(i => (int)(i.Box.MidY * 60)).ThenBy(i => i.Box.MidX)];
    }

    public string Told() => Items.Count == 0 ? "" : $"\n{Title} (number, label, middle)\n" + string.Join('\n', Items.Select((item, i) =>
        $"{i + 1} {item.Words}{(item.On is { } on ? on ? " [on]" : " [off]" : item.Picked ? " [chosen]" : "")} {(int)(item.Middle.X * 1000)},{(int)(item.Middle.Y * 1000)}"));

    /// <summary>What a number stands for. When the words beside it are another single thing on the list, those count.</summary>
    Target? Resolve(Target? asked)
    {
        if (asked?.Number is not { } number) return asked;
        if (number > Items.Count) return asked.Words is null && asked.Spot is null ? throw new Refused($"There is no number {number} on that picture.") : asked with { Number = null };
        var item = Items[number - 1];
        if (asked.Words is { } words && Finder.Plain(words) is { Length: > 0 } wanted && wanted != Finder.Plain(item.Words) && Items.Where(i => Finder.Plain(i.Words) == wanted).ToList() is [var meant]) item = meant;
        return new(item.Words, item.Middle);
    }

    /// <summary>The step with the label of the number it names, which is all that is worth keeping: a number means nothing on another picture.</summary>
    public Step Named(Step step)
    {
        static bool numbered(Target? t) => t?.Number is not null;
        var (act, key, label) = step.Act switch
        {
            Act.Click c when numbered(c.On) && Resolve(c.On) is { } t => ((Act)(c with { On = t }), "on", t.Words),
            Act.Set s when numbered(s.On) && Resolve(s.On) is { } t => (s with { On = t }, "on", t.Words),
            Act.Type y when numbered(y.Into) && Resolve(y.Into) is { } t => (y with { Into = t }, "into", t.Words),
            _ => (step.Act, "", null),
        };
        if (label is null) return step with { Act = act };
        var body = System.Text.Json.Nodes.JsonNode.Parse(step.Line)!.AsObject(); body[key] = label;
        return step with { Act = act, Line = body.ToJsonString(Skill.Names) };
    }
}

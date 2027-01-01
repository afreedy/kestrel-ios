namespace Kestrel;

/// <summary>What is on one picture, numbered, so a model can name a thing instead of a place.
/// It goes with its picture and isn't kept in the history of the call. The same as in iOS/App/Planner/ScreenList.swift.</summary>
public sealed class ScreenList
{
    /// <summary>The bridge knows this line too, to leave the list out when it compares two turns.</summary>
    public const string Title = "CONTROLS ON THIS PICTURE";
    public IReadOnlyList<ScreenItem> Items { get; }
    /// <summary>How many more there were than fit.</summary>
    public int Left { get; }
    /// <summary>How much the app said about its controls on this same picture.</summary>
    public Said Described { get; }

    public ScreenList(Look look) : this(look.Items, look.Described) { }
    public ScreenList(IEnumerable<ScreenItem> all, Said said = Said.All, int most = 90)
    {
        Described = said;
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
        Left = Math.Max(0, kept.Count - most);
        if (Left > 0) kept = [.. kept.OrderBy(rank).Take(most)];
        Items = [.. kept.OrderBy(i => (int)(i.Box.MidY * 60)).ThenBy(i => i.Box.MidX)];
    }

    public string Told() => Items.Count == 0 ? Gaps.Length == 0 ? "" : $"\n{Title}: none could be read.{Gaps}" : $"\n{Title} (number, label, middle)\n" + string.Join('\n', Items.Select((item, i) =>
        $"{i + 1} {item.Words}{(item.On is { } on ? on ? " [on]" : " [off]" : item.Picked ? " [chosen]" : "")} {(int)(item.Middle.X * 1000)},{(int)(item.Middle.Y * 1000)}")) + Gaps;
    /// <summary>What the model can't know from the list itself.</summary>
    string Gaps => (Left > 0 ? $"\nNot all of it: {Left} more didn't fit." : "") + Described switch
    {
        Said.All => "",
        Said.None => "\nNot all of it: the system didn't describe its controls in time, so icons and switches may be missing. Go by the picture.",
        _ => "\nNot all of it: the system described only some of its controls, so icons and switches may be missing. Go by the picture.",
    };

    /// <summary>What a numbered target stands for, by the one rule of ScreenList.swift: the number counts when the label
    /// agrees, a label that one other thing has counts more, and when nothing settles it nothing is touched.
    /// Null when the number says nothing, and the words or the place have to do.</summary>
    ScreenItem? Pick(Target asked)
    {
        int number = asked.Number!.Value; var item = number <= Items.Count ? Items[number - 1] : null;
        if (asked.Words is not { } words || Finder.Plain(words) is not { Length: > 0 } wanted)
            return item is null && asked.Spot is null ? throw new Refused($"There is no number {number} on that picture.") : item;
        if (item is not null && Finder.Plain(item.Words) == wanted) return item;
        var named = Items.Select((i, at) => (Item: i, Number: at + 1)).Where(i => Finder.Plain(i.Item.Words) == wanted).ToList();
        if (named.Count == 1) return named[0].Item;
        bool holds(ScreenItem i) => asked.Spot is { } spot && i.Box.Grow(0.005).Has(spot);
        if (named.Select(n => n.Item).FirstOrDefault(holds) is { } under) return under;
        if (item is null) return null;
        if (named.Count == 0 && Near(words, item.Words) || holds(item)) return item;
        throw new Refused($"Number {number} is \"{item.Words}\", not \"{words}\"." + (named.Count == 0 ? "" : $" Numbers {string.Join(" and ", named.Select(n => n.Number))} are."));
    }
    static readonly HashSet<string> no = ["dont", "don", "not", "never", "without"], looks = ["icon", "symbol", "logo"];
    /// <summary>Two names for one thing: part of its label, much the same words, or what an icon looks like.</summary>
    public static bool Near(string words, string label)
    {
        var a = Finder.Plain(words).Split(' ', StringSplitOptions.RemoveEmptyEntries); var b = Finder.Plain(label).Split(' ', StringSplitOptions.RemoveEmptyEntries);
        // Nothing to compare it with, such as a label that is only a symbol.
        if (a.Length == 0 || b.Length == 0) return true;
        // A plus is read off the picture as 十. One such character is a drawing, not another name.
        if (label.Length == 1 && !char.IsAscii(label[0]) && words.Length > 1) return true;
        if (a.Any(no.Contains) != b.Any(no.Contains)) return false;
        if (a.Any(looks.Contains)) return true;
        string x = $" {string.Join(' ', a)} ", y = $" {string.Join(' ', b)} ";
        return x.Contains(y, StringComparison.Ordinal) || y.Contains(x, StringComparison.Ordinal) || SkillText.Alike(SkillText.Terms(words), SkillText.Terms(label)) >= 0.5;
    }
    Target Resolve(Target? asked) => Pick(asked!) is { } item ? new(item.Words, item.Middle) : asked! with { Number = null };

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

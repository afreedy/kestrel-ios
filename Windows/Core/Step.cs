using System.Text.Json;
namespace Kestrel;

/// <summary>Words on the screen, a place on the picture as fractions, or both.</summary>
public sealed record Target(string? Words, Spot? Spot = null);
public enum Shown { Shows, Gone, On, Off }
public sealed record Check(Shown Kind, string Words);
public enum ClickKind { Left, Right, Double }
public enum Way { Up, Down, Left, Right }
public enum Far { Little, Half, Page, End }

public abstract record Act
{
    public sealed record Draw(Ink Ink, Frame? Source = null) : Act;
    public sealed record Clear : Act;
    public sealed record Open(string App) : Act;
    public sealed record Url(Uri Address) : Act;
    public sealed record Click(Target On, ClickKind Kind) : Act;
    /// <summary>A checkbox or switch, left alone if it is already right.</summary>
    public sealed record Set(Target On, bool To) : Act;
    /// <summary>Replace clears what the field held first.</summary>
    public sealed record Type(string Text, Target? Into, bool Submit, bool Replace) : Act;
    public sealed record Keys(string Chord, int Times) : Act;
    public sealed record Menu(IReadOnlyList<string> Path) : Act;
    public sealed record Scroll(Way Way, Far Far, Spot? At) : Act;
    public sealed record Drag(Target From, Target To) : Act;
    public sealed record Wait(string? For, double Seconds) : Act;
    public sealed record LookAgain : Act;
    public sealed record Say(string Text) : Act;
    /// <summary>For every device its owner has. Nothing on the screen changes.</summary>
    public sealed record Remember(string Text) : Act;
    public sealed record Forget(string Id) : Act;
    /// <summary>A skill for every device, as the line it was written in.</summary>
    public sealed record Learn(string Line) : Act;
    // These end a request.
    public sealed record Ask(string Text) : Act;
    public sealed record Answer(string Text) : Act;
    public sealed record Done(string Text) : Act;
    public sealed record Ignore : Act;
    public sealed record HangUp(string Heard) : Act;
}

public sealed class Refused(string why) : Exception(why);

/// <summary>One line of a plan for a PC.</summary>
public sealed record Step(Act Act, Check? Check = null, string Line = "")
{
    public bool Ends => Act is Act.Ask or Act.Answer or Act.Done or Act.Ignore or Act.HangUp;
    public bool Acts => Act is Act.Open or Act.Url or Act.Click or Act.Set or Act.Type or Act.Keys or Act.Menu or Act.Scroll or Act.Drag;

    public static Step Read(string line)
    {
        JsonElement body;
        try { using var doc = JsonDocument.Parse(line); body = doc.RootElement.Clone(); } catch (JsonException) { throw new Refused("That line isn't one JSON object."); }
        if (body.ValueKind != JsonValueKind.Object) throw new Refused("That line isn't one JSON object.");

        JsonElement? field(string key) => body.TryGetProperty(key, out var v) && v.ValueKind != JsonValueKind.Null ? v : null;
        string? raw(string key) => field(key) is { ValueKind: JsonValueKind.String } v ? v.GetString() : null;
        string? words(string key) => raw(key)?.Trim() is { Length: > 0 } text ? text : null;
        double? number(string key) => field(key) is { ValueKind: JsonValueKind.Number } v ? v.GetDouble() : null;
        bool flag(string key) => field(key) is { ValueKind: JsonValueKind.True };
        Spot? spot(string key)
        {
            if (field(key) is not { } value) return null;
            if (value.ValueKind != JsonValueKind.Array || value.GetArrayLength() != 2 || value.EnumerateArray().Any(n => n.ValueKind != JsonValueKind.Number)) throw new Refused($"{key} must be [x, y].");
            double x = value[0].GetDouble(), y = value[1].GetDouble();
            if (x is not (>= 0 and <= 1000) || y is not (>= 0 and <= 1000)) throw new Refused($"{key} must be on the picture, 0 to 1000.");
            return new Spot(Math.Min(x / 1000, 0.999), Math.Min(y / 1000, 0.999));
        }
        Target target(string key)
        {
            var found = new Target(words(key), spot("at"));
            return found.Words is null && found.Spot is null ? throw new Refused($"Say what to use with \"{key}\", \"at\" or both.") : found;
        }
        // An end of a drag: a label or a place.
        Target end(string key) => words(key) is { } label ? new Target(label) : spot(key) is { } place ? new Target(null, place) : throw new Refused("drag needs from and to.");
        string told() => Cut(words("text") ?? throw new Refused("There was no text."), 4000);
        T one<T>(string? name, T usual, string why) where T : struct, Enum
            => name is null ? usual : name == name.ToLowerInvariant() && !char.IsAsciiDigit(name[0]) && Enum.TryParse<T>(name, true, out var v) ? v : throw new Refused(why);
        const string scrolls = "way is up, down, left or right. far is little, half, page or end.";

        Act act;
        switch (words("do"))
        {
            case "draw": act = new Act.Draw(Ink.Read(body)); break;
            case "clear": act = new Act.Clear(); break;
            case "open":
                if (words("app") is not { Length: <= 120 } app || app.Contains('/') || app.Contains('\\')) throw new Refused("Give the app's name.");
                act = new Act.Open(app); break;
            case "url":
                var text = words("url") ?? "";
                if (!Uri.TryCreate(text.Contains("://") ? text : "https://" + text, UriKind.Absolute, out var url) || url.Scheme is not ("http" or "https") || url.Host.Length == 0) throw new Refused("url must be a web address.");
                act = new Act.Url(url); break;
            case "click" when words("set") is { } state:
                if (state is not ("on" or "off")) throw new Refused("set is on or off.");
                act = new Act.Set(target("on"), state == "on"); break;
            case "click": act = new Act.Click(target("on"), one(words("kind"), ClickKind.Left, "kind is left, right or double.")); break;
            case "type":
                var typed = raw("text") ?? "";
                if (typed.Length > 20_000 || typed.Length == 0 && !flag("submit") && !flag("replace")) throw new Refused("There was no text, or too much.");
                var into = new Target(words("into"), spot("at"));
                act = new Act.Type(typed, into.Words is null && into.Spot is null ? null : into, flag("submit"), flag("replace")); break;
            case "keys":
                if (words("keys") is not { Length: <= 60 } keys) throw new Refused("Give keys, such as ctrl+n.");
                act = new Act.Keys(keys.ToLowerInvariant(), (int)Math.Clamp(number("times") ?? 1, 1, 60)); break;
            case "menu":
                if (field("path") is not { ValueKind: JsonValueKind.Array } path || path.GetArrayLength() is < 1 or > 5 || path.EnumerateArray().Any(p => p.ValueKind != JsonValueKind.String || p.GetString()!.Length == 0)) throw new Refused("path is a list such as [\"File\",\"New\"].");
                act = new Act.Menu([.. path.EnumerateArray().Select(p => p.GetString()!)]); break;
            case "scroll": act = new Act.Scroll(one(words("way"), Way.Down, scrolls), one(words("far"), Far.Half, scrolls), spot("at")); break;
            case "drag": act = new Act.Drag(end("from"), end("to")); break;
            case "wait": act = new Act.Wait(words("for"), Math.Clamp(number("seconds") ?? 3, 0.2, 30)); break;
            case "look": act = new Act.LookAgain(); break;
            case "say": act = new Act.Say(told()); break;
            case "remember": act = new Act.Remember(Cut(told(), 500)); break;
            case "forget": act = new Act.Forget(words("id") ?? throw new Refused("Give the id of the fact, or \"all\".")); break;
            case "learn": act = words("goal") is null || words("how") is null ? throw new Refused("learn needs a goal and how.") : new Act.Learn(line); break;
            case "ask": act = new Act.Ask(told()); break;
            case "answer": act = new Act.Answer(told()); break;
            case "done": act = new Act.Done(Cut(words("text") ?? "", 4000)); break;
            case "ignore": act = new Act.Ignore(); break;
            case "hangup": act = new Act.HangUp(words("heard") ?? ""); break;
            default: throw new Refused("There is no such step.");
        }

        Check? check = null;
        if (field("expect") is { } expected)
        {
            if (expected.ValueKind == JsonValueKind.String) { if (expected.GetString() is { Length: > 0 } shows) check = new(Shown.Shows, shows); }
            else if (expected.ValueKind == JsonValueKind.Object && expected.EnumerateObject().ToList() is [{ Value.ValueKind: JsonValueKind.String } only] && only.Value.GetString() is { Length: > 0 } what)
                check = new(only.Name switch { "shows" => Shown.Shows, "gone" => Shown.Gone, "on" => Shown.On, "off" => Shown.Off, _ => throw new Refused("expect is shows, gone, on or off.") }, what);
            else throw new Refused("expect is text, or one of shows, gone, on and off.");
        }
        return new Step(act, check, line);
    }

    /// <summary>At most so many characters, never half of an emoji.</summary>
    public static string Cut(string text, int most) => text.Length <= most ? text : text[..(char.IsHighSurrogate(text[most - 1]) ? most - 1 : most)];

    /// <summary>The step as its owner reads it. Null when there is nothing to watch.</summary>
    public string? Told
    {
        get
        {
            static string named(string verb, Target t) => t.Words is { } w ? $"{verb} {w}" : $"{verb} here";
            return Act switch
            {
                Act.Draw a => $"Draw {a.Ink.Shape}",
                Act.Clear => "Clear drawings",
                Act.Remember => "Remember that",
                Act.Forget => "Forget that",
                Act.Learn => "Learn that",
                Act.Open a => $"Open {a.App}",
                Act.Url a => $"Open {a.Address.Host}",
                Act.Click a => named(a.Kind switch { ClickKind.Left => "Click", ClickKind.Right => "Right-click", _ => "Double-click" }, a.On),
                Act.Set a => named(a.To ? "Turn on" : "Turn off", a.On),
                Act.Type a => a.Text.Length == 0 ? "Press Enter" : $"Type “{(a.Text.Length > 40 ? Cut(a.Text, 38) + "…" : a.Text)}”",
                Act.Keys a => $"Press {a.Chord}",
                Act.Menu a => $"Choose {a.Path[^1]}",
                Act.Scroll a => $"Scroll {a.Way.ToString().ToLowerInvariant()}",
                Act.Drag => "Drag",
                Act.Wait { For: { } w } => $"Wait for {w}",
                _ => null,
            };
        }
    }
}

/// <summary>Cuts a stream into lines. Models like to wrap JSON in a code fence, and some
/// send a sentence first. Neither may cost the plan.</summary>
public sealed class PlanReader
{
    string rest = "";
    public string Stray { get; private set; } = "";
    public List<string> Add(string text)
    {
        rest += text;
        var lines = new List<string>();
        for (int end; (end = rest.IndexOfAny(['\n', '\r'])) >= 0; rest = rest[(end + 1)..]) Keep(rest[..end], lines);
        // A whole object needs no newline to be acted on.
        if (Whole(rest)) { Keep(rest, lines); rest = ""; }
        return lines;
    }
    public List<string> Finish() { var lines = new List<string>(); Keep(rest, lines); rest = ""; return lines; }
    void Keep(string raw, List<string> lines)
    {
        var line = raw.Trim();
        if (line.Length == 0 || line.StartsWith("```")) return;
        if (line[0] == '{') lines.Add(line); else if (Stray.Length < 2000) Stray += (Stray.Length == 0 ? "" : " ") + line;
    }
    static bool Whole(string text)
    {
        text = text.Trim();
        if (text.Length < 2 || text[0] != '{' || text[^1] != '}') return false;
        try { using var _ = JsonDocument.Parse(text); return true; } catch (JsonException) { return false; }
    }
}

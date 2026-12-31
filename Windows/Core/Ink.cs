using System.Globalization;
using System.Text.Json;

namespace Kestrel;

/// <summary>Ink lives in display fractions. Only bounded absolute paths reach the renderer.</summary>
public sealed record Ink(string Shape, Target? On = null, Box? Area = null, Spot[]? Points = null,
                         string? Text = null, List<Ink.Segment>? Path = null)
{
    public sealed record Segment(char Kind, Spot End, Spot A = default, Spot B = default);

    public bool Intersects(Box field)
    {
        if (Area is { } area) return field.Shared(area) != null;
        if (Text != null) return field.Has(Points![0]);
        var points = Points ?? Path!.SelectMany(s => s.Kind == 'M' ? new[] { s.End } : new[] { s.End, s.A, s.B }).ToArray();
        var left = points.Min(p => p.X); var top = points.Min(p => p.Y);
        return new Box(left, top, points.Max(p => p.X) - left, points.Max(p => p.Y) - top)
            .Grow(0.001).Shared(field) != null;
    }

    public static Ink Read(JsonElement body)
    {
        JsonElement field(string key) => body.TryGetProperty(key, out var v) ? v : default;
        string? text(string key) => field(key) is { ValueKind: JsonValueKind.String } v ? v.GetString()?.Trim() : null;
        static double coordinate(JsonElement v) => v.ValueKind == JsonValueKind.Number && v.GetDouble() is >= 0 and <= 1000
            ? v.GetDouble() / 1000 : throw new Refused("Use picture coordinates from 0 to 1000.");
        static Spot point(JsonElement v) => v.ValueKind == JsonValueKind.Array && v.GetArrayLength() == 2
            ? new(coordinate(v[0]), coordinate(v[1])) : throw new Refused("Use [x,y].");
        var shape = text("shape");
        switch (shape)
        {
            case "circle" or "highlight":
                if (text("on") is { Length: > 0 and <= 120 } name)
                    return new(shape, On: new(name, field("at").ValueKind == JsonValueKind.Undefined ? null : point(field("at"))));
                var a = point(field("from")); var b = point(field("to"));
                if (b.X <= a.X || b.Y <= a.Y) throw new Refused("Use the top left and bottom right of the target.");
                return new(shape, Area: new(a.X, a.Y, b.X - a.X, b.Y - a.Y));
            case "arrow":
                var start = point(field("from")); var end = point(field("to"));
                if (start == end) throw new Refused("Give the arrow a length.");
                return new(shape, Points: [start, end]);
            case "pen" when field("points") is { ValueKind: JsonValueKind.Array } points && points.GetArrayLength() is >= 2 and <= 80:
                var line = points.EnumerateArray().Select(point).ToArray();
                if (line.All(p => p == line[0])) throw new Refused("Give the stroke a length.");
                return new(shape, Points: line);
            case "label" when text("text") is { Length: > 0 and <= 80 } label && !label.Any(char.IsControl):
                return new(shape, Points: [point(field("at"))], Text: label);
            case "sketch" when text("path") is { Length: <= 16000 } path:
                return new(shape, Path: Parse(path));
            default: throw new Refused("Use circle, highlight, arrow, pen, label or sketch with its required fields.");
        }
    }

    static List<Segment> Parse(string path)
    {
        var invalid = new Refused("Use up to 512 absolute M L H V Q C Z commands in the 0–1000 grid.");
        int i = 0;
        void skip() { while (i < path.Length && (char.IsWhiteSpace(path[i]) || path[i] == ',')) i++; }
        double number()
        {
            skip(); int begin = i;
            while (i < path.Length && (char.IsAsciiDigit(path[i]) || path[i] == '.')) i++;
            if (!double.TryParse(path.AsSpan(begin, i - begin), NumberStyles.AllowDecimalPoint, CultureInfo.InvariantCulture, out double n)
                || n is not (>= 0 and <= 1000)) throw invalid;
            return n / 1000;
        }
        Spot point() => new(number(), number());
        List<Segment> parts = [];
        Spot current = default, origin = default;
        char op = ' '; bool visible = false;
        while (true)
        {
            skip();
            if (i == path.Length) break;
            if (char.IsAsciiLetter(path[i])) op = path[i++];
            if (parts.Count >= 512 || parts.Count == 0 && op != 'M') throw invalid;
            Spot a = current, b = current;
            Spot end;
            switch (op)
            {
                case 'M': origin = end = point(); break;
                case 'L': end = point(); break;
                case 'H': end = new(number(), current.Y); break;
                case 'V': end = new(current.X, number()); break;
                case 'Q': a = point(); end = point(); break;
                case 'C': a = point(); b = point(); end = point(); break;
                case 'Z': end = origin; break;
                default: throw invalid;
            }
            parts.Add(new(op, end, a, b));
            visible |= op != 'M' && (end != current || a != current || b != current);
            current = end;
            if (op == 'M') op = 'L';
            else if (op == 'Z') op = ' ';
        }
        return visible ? parts : throw invalid;
    }
}

public sealed record DrawingRequest(string? Shape, bool Guidance, Step? Direct)
{
    static readonly HashSet<string> visual = new(("image images picture pictures photo photos thumbnail thumbnails icon icons logo avatar graphic illustration emoji symbol object person face chart graph drawing screenshot and then here there this that on in where which every biggest largest smallest first second last").Split(' '));

    public static DrawingRequest From(string words)
    {
        var parts = Steering.Words(words);
        while (parts.Count > 1 && parts[0] is "hey" or "ok" or "okay" or "please" or "kestrel") parts.RemoveAt(0);
        var s = string.Join(" ", parts);
        if (s is "clear drawings" or "clear annotations" or "erase drawings" or "erase annotations")
            return new(null, true, new(new Act.Clear()));
        if (s.StartsWith("draw a circle around ")) return new("circle", true, null);
        if (parts.Count >= 2 && parts[0] is "circle" or "highlight")
        {
            var shape = parts[0]; parts.RemoveAt(0);
            if (parts[0] == "the") parts.RemoveAt(0);
            if (parts.Count > 1 && parts[^1] == "button") parts.RemoveAt(parts.Count - 1);
            var name = string.Join(" ", parts);
            bool local = !words.Contains('?') && parts.Count is >= 1 and <= 5 && name.Length <= 80 && !parts.Any(visual.Contains);
            return new(shape, true, local ? new(new Act.Draw(new(shape, On: new(name)))) : null);
        }
        if (parts.Count >= 2 && parts[0] is "draw" or "sketch" or "doodle" &&
            (parts.Contains("screen") || !parts.Any(p => p is "in" or "into" or "inside" or "onto")))
            return new("sketch", true, null);
        string[] guidance = ["annotate ", "mark ", "point to ", "point out ", "show me where ", "show where ", "show me how ", "teach me ", "walk me through ", "guide me ", "where do i click", "where should i click"];
        return new(null, guidance.Any(s.StartsWith), null);
    }

    public string Instruction => Shape == "sketch"
        ? "Draw the requested subject on screen using draw with shape sketch and one compact path. Include connected outlines, curves and interior details. Respect aspect ratio and placement. Use M for each new stroke. Finish with done."
        : $"Locate the picture by appearance. Use draw with shape {Shape} and from/to corners in 0–1000 coordinates. Surround the thumbnail itself, excluding the filename. Never use on for a visual description. Finish with done or ask if uncertain.";
}

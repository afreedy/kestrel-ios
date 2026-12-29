using System.Globalization;
using System.Text;
namespace Kestrel;

/// <summary>Puts names back that speech recognition wrote down by ear: "Lozada" for Lazada, "X code" for
/// Xcode. It compares what was written with the names on this PC by how they sound, and changes nothing
/// unless one name fits clearly best. The Mac and iPhone do the same in NameRepair.swift.</summary>
public sealed class NameRepair
{
    sealed record Name(string Text, string Plain, string Sound, int Words, bool Everyday);
    readonly List<Name> names = []; readonly HashSet<string> known = [];
    public static NameRepair None { get; } = new([]);

    public NameRepair(IEnumerable<string> all)
    {
        foreach (var raw in all)
        {
            var text = raw.Trim(); var plain = Plain(text); int words = Spans(text).Count;
            // Two letters sound like too much else, and nobody says a name of five words.
            if (plain.Length < 3 || words is < 1 or > 4 || !known.Add(plain)) continue;
            names.Add(new(text, plain, Sound(plain), words, everyday.Contains(plain)));
            if (names.Count == 1500) break;
        }
    }

    /// <summary>Someone is being addressed or an app opened, so a name comes next.</summary>
    static readonly HashSet<string> calls = ["open", "launch", "quit", "message", "text", "call", "email", "whatsapp", "tell", "ask"];
    /// <summary>A name often follows these, but so does much else.</summary>
    static readonly HashSet<string> leads = ["to", "on", "in", "from", "with", "using", "via", "at", "close", "start", "send"];
    /// <summary>Apps named with an ordinary word. In the middle of a sentence it is more likely that word, or one like it.</summary>
    static readonly HashSet<string> everyday = ["books", "calculator", "calendar", "camera", "clock", "compass", "contacts", "files", "fitness", "health", "home", "journal", "magnifier", "mail", "maps", "measure", "messages", "music", "news",
        "notes", "passwords", "phone", "photos", "podcasts", "preview", "reminders", "settings", "shortcuts", "stocks", "tips", "translate", "wallet", "watch", "weather", "word", "excel", "paint", "teams", "threads", "signal", "zoom", "grab",
        "things", "bear", "steam", "slack", "outlook", "terminal", "freeform", "messenger", "games", "store", "chess", "dictionary", "stickies", "automator", "console"];
    /// <summary>No name is heard as one of these.</summary>
    static readonly HashSet<string> plainWords = ["a", "an", "the", "my", "your", "his", "her", "our", "their", "it", "its", "this", "that", "these", "those", "me", "him", "them", "us", "you", "i", "we", "they", "he", "she",
        "and", "or", "but", "then", "if", "so", "to", "on", "in", "of", "for", "from", "with", "at", "by", "up", "down", "off", "out", "is", "are", "was", "be", "do", "does", "did", "not", "no", "yes",
        "saying", "say", "says", "about", "as", "than", "whether", "like", "all", "some", "any", "one", "two", "new", "next", "last", "first", "second", "what", "when", "where", "who", "how", "why", "there", "here", "now", "today", "tomorrow", "please", "app", "page", "tab", "window"];

    public string Fix(string text)
    {
        if (names.Count == 0 || text.Length is 0 or > 2000) return text;
        var spans = Spans(text); var heard = spans.Select(s => Plain(text[s.From..s.To])).ToArray();
        var done = new StringBuilder(); int from = 0;
        for (int i = 0; i < spans.Count;)
        {
            if (Best(heard, spans, text, i) is not { } fit) { i++; continue; }
            done.Append(text, from, spans[i].From - from).Append(fit.Text); from = spans[i + fit.Count - 1].To; i += fit.Count;
        }
        return done.Append(text, from, text.Length - from).ToString();
    }

    (string Text, int Count)? Best(string[] heard, List<(int From, int To)> spans, string text, int i)
    {
        var before = i > 0 ? heard[i - 1] : ""; double limit = calls.Contains(before) ? 0.30 : leads.Contains(before) ? 0.20 : 0.10, best = double.PositiveInfinity, second = double.PositiveInfinity;
        Name? top = null; int wide = 0;
        for (int count = 1; count <= Math.Min(4, spans.Count - i); count++)
        {
            // A name doesn't run over the end of a sentence.
            if (count > 1 && text[spans[i + count - 2].To..spans[i + count - 1].From].AsSpan().IndexOfAny(".?!") >= 0) break;
            var part = heard[i..(i + count)]; var plain = string.Concat(part);
            // Already a name, or the start of a longer one that is written right.
            if (known.Contains(plain))
            {
                var exact = names.First(n => n.Plain == plain); if (count == 1 && exact.Words == 1) return null;
                return text[spans[i].From..spans[i + count - 1].To] == exact.Text ? null : (exact.Text, count);
            }
            if (part.Any(plainWords.Contains)) { if (count == 1) return null; continue; }
            if (plain.Length < 4) continue;
            var sound = Sound(plain);
            foreach (var name in names)
            {
                if (Math.Abs(name.Words - count) > 2 || limit < 0.3 && name.Everyday) continue;
                double lengthy = Math.Max(sound.Length, name.Sound.Length);
                if (Math.Abs(sound.Length - name.Sound.Length) > lengthy * 0.4) continue;
                double off = Distance(sound, name.Sound) / lengthy;
                // "Deliver" isn't Deliveroo, and "message" isn't Messages: one goes on where the other is whole.
                if (off > 0 && (name.Plain.StartsWith(plain, StringComparison.Ordinal) || plain.StartsWith(name.Plain, StringComparison.Ordinal))) continue;
                // Short names have little to go by.
                if (off > (lengthy < 5 ? limit * 0.5 : limit)) continue;
                if (off < best) { if (top is not null && top != name) second = best; top = name; wide = count; best = off; }
                else if (top != name) second = Math.Min(second, off);
            }
        }
        // Two names that fit about as well are a guess.
        return top is not null && second - best >= 0.05 ? (top.Text, wide) : null;
    }

    static string Plain(string text)
    {
        var s = new StringBuilder();
        // A broken character in a file's name can't be taken apart.
        try { text = text.Normalize(NormalizationForm.FormKD); } catch (ArgumentException) { }
        foreach (var c in text) if (char.IsLetterOrDigit(c) && CharUnicodeInfo.GetUnicodeCategory(c) != UnicodeCategory.NonSpacingMark) s.Append(char.ToLowerInvariant(c));
        return s.ToString();
    }
    static List<(int From, int To)> Spans(string text)
    {
        var all = new List<(int, int)>(); int start = -1;
        for (int i = 0; i <= text.Length; i++)
        {
            bool inside = i < text.Length && (char.IsLetterOrDigit(text[i]) || text[i] is '\'' or '’' && start >= 0);
            if (inside) { if (start < 0) start = i; } else if (start >= 0) { all.Add((start, i)); start = -1; }
        }
        return all;
    }

    static bool Vowel(char c) => c is 'a' or 'e' or 'i' or 'o' or 'u';
    /// <summary>Letters that sound alike become one: "ck", "q" and hard "c" are all a "k".</summary>
    static string Sound(string s)
    {
        var all = new StringBuilder(); void add(char c) { if (all.Length == 0 || all[^1] != c) all.Append(c); }
        for (int i = 0; i < s.Length; i++)
        {
            char c = s[i], next = i + 1 < s.Length ? s[i + 1] : ' ';
            switch (c, next)
            {
                case ('p', 'h'): add('f'); i++; break;
                case ('c', 'h') or ('s', 'h'): add('j'); i++; break;
                case ('w', 'h'): add('w'); i++; break;
                case ('c', 'k'): add('k'); i++; break;
                case ('g', 'h'): i++; break;
                case ('c', 'e' or 'i' or 'y'): add('s'); break;
                case ('c' or 'q', _): add('k'); break;
                case ('x', _): add('k'); add('s'); break;
                case ('z', _): add('s'); break;
                // At the end of a syllable these only colour the vowel.
                case ('w' or 'y' or 'h', _): if (Vowel(next) && (i == 0 || !Vowel(s[i - 1]))) add(c); else if (c == 'y' && i > 0) add('i'); break;
                default: add(c); break;
            }
        }
        return all.ToString();
    }
    static bool Pair(char a, char b) => (a, b) is ('g', 'k') or ('k', 'g') or ('b', 'p') or ('p', 'b') or ('d', 't') or ('t', 'd') or ('v', 'f') or ('f', 'v') or ('m', 'n') or ('n', 'm') or ('s', 'j') or ('j', 's');
    /// <summary>Edit distance where a wrong vowel or a voiced consonant counts for less.</summary>
    static double Distance(string a, string b)
    {
        Span<double> row = stackalloc double[b.Length + 1]; row[0] = 0;
        for (int j = 0; j < b.Length; j++) row[j + 1] = row[j] + (Vowel(b[j]) ? 0.5 : 1);
        foreach (var x in a)
        {
            double diagonal = row[0], gone = Vowel(x) ? 0.5 : 1; row[0] += gone;
            for (int j = 0; j < b.Length; j++)
            {
                char y = b[j]; double swap = x == y ? 0 : Vowel(x) && Vowel(y) ? 0.35 : Pair(x, y) ? 0.5 : 1.2;
                double value = Math.Min(Math.Min(diagonal + swap, row[j + 1] + gone), row[j] + (Vowel(y) ? 0.5 : 1));
                diagonal = row[j + 1]; row[j + 1] = value;
            }
        }
        return row[b.Length];
    }
}

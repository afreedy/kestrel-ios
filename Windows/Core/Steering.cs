using System.Text;
using System.Text.RegularExpressions;
namespace Kestrel;

/// <summary>Words that hold, resume or drop the task under way. They need no model, so
/// they work at once. English only. Anything longer goes to the model.</summary>
public enum Steer { Stop, Wait, GoOn }

public static class Steering
{
    static readonly HashSet<string> before = ["kestrel", "hey", "ok", "okay", "no", "please", "actually", "oh", "um", "uh", "now", "just", "yes", "yeah"];
    static readonly HashSet<string> after = ["please", "now", "kestrel", "thanks"];

    public static Steer? Read(string text)
    {
        var plain = Words(text);
        while (plain.Count > 1 && before.Contains(plain[0])) plain.RemoveAt(0);
        while (plain.Count > 1 && after.Contains(plain[^1])) plain.RemoveAt(plain.Count - 1);
        return string.Join(" ", plain) switch
        {
            "stop" or "stop it" or "stop that" or "stop stop" or "cancel" or "cancel it" or "cancel that" or "never mind" or "nevermind" or "forget it" or "forget that" => Steer.Stop,
            "wait" or "wait wait" or "wait a second" or "wait a sec" or "wait a minute" or "wait a moment" or "hold on" or "hold on a second" or "hold it" or "hang on" or "pause" or "pause it" or "one second" or "one moment" => Steer.Wait,
            "continue" or "go on" or "carry on" or "keep going" or "resume" or "go ahead" or "unpause" => Steer.GoOn,
            _ => null,
        };
    }
    public static List<string> Words(string text)
    {
        var words = new List<string>(); var word = new StringBuilder();
        foreach (var c in text.ToLowerInvariant())
        {
            if (c is '\'' or '’') continue;
            if (char.IsLetterOrDigit(c)) word.Append(c);
            else if (word.Length > 0) { words.Add(word.ToString()); word.Clear(); }
        }
        if (word.Length > 0) words.Add(word.ToString());
        return words;
    }
    /// <summary>A model once ended a call because it was done. The words it names have to
    /// be what its owner just said, and a goodbye is short.</summary>
    public static bool Farewell(string quoted, string heard)
    {
        static string plain(string t) => string.Join(" ", string.Concat(t.ToLowerInvariant().Where(c => char.IsLetterOrDigit(c) || c == ' ')).Split(' ', StringSplitOptions.RemoveEmptyEntries));
        string q = plain(quoted), h = plain(heard);
        return q.Length > 0 && h.Contains(q) && h.Length <= 60 && q.Length * 2 >= h.Length;
    }
}

/// <summary>Whether a request still gets anywhere. One that does may take as many steps
/// as it needs. Only a long time without any change ends it.</summary>
public sealed class Headway(double now, string request = "")
{
    readonly bool repeating = Steering.Words(request).Any(w => w is "game" or "games" or "keypad" or "stepper");
    readonly List<(string Key, byte[] Picture)> recent = [];
    int misses;
    bool recovering;
    public bool Harder { get; private set; }
    public bool TakeHarder() { bool next = Harder; Harder = false; return next; }
    public static string? LoopKey(Step? step) => step?.Act switch
    {
        Act.Scroll or Act.Wait or Act.Keys or Act.Type or Act.Drag or Act.Draw => null,
        Act.Click when step.Label is not { Length: > 1 } || step.Label.ToLowerInvariant() is
            "next" or "previous" or "next page" or "previous page" or "increment" or "decrement"
            or "increase" or "decrease" or "plus" or "minus" or "jump" or "fire" or "shoot" or "up" or "down" or "left" or "right" or "pageup" or "pagedown" => null,
        _ => step?.Label ?? step?.Line ?? "look",
    };
    public void Observe(string? key, byte[] outline, bool missed)
    {
        misses = missed ? misses + 1 : 0;
        bool loop = false;
        if (!repeating && key != null && outline.Length > 0)
        {
            recent.Add((key, outline));
            if (recent.Count > 4) recent.RemoveAt(0);
            bool Same(int a, int b) => !Patch.Differs(recent[a].Picture, recent[b].Picture);
            int n = recent.Count;
            loop = n >= 2 && Same(n-1, n-2) && (recent[^2].Key == key || n >= 3 && Same(n-2, n-3))
                || n == 4 && recent[0].Key == recent[2].Key && recent[1].Key == key && Same(0, 2) && Same(1, 3);
        }
        else recent.Clear();
        bool stuck = loop || misses >= 2 || !repeating && key != null && Stalled;
        Harder = stuck && !recovering;
        recovering = stuck;
    }
    /// <summary>Far beyond any real request. It only keeps a runaway from using up a plan.</summary>
    public const int Most = 400;
    int turns, idle; double since = now;
    /// <summary>Answers in a row that changed nothing.</summary>
    public bool Stalled => idle >= 5;
    public void Turn(bool moved, double now) { turns++; if (moved) { idle = 0; since = now; } else idle++; }
    /// <summary>Waiting for its owner isn't being stuck.</summary>
    public void Rested(double now) => since = now;
    /// <summary>Why to stop, for its owner. Null while it is worth going on.</summary>
    public string? Verdict(double now) =>
        idle >= 12 && now - since > 60 ? "I got stuck on this screen, so I stopped."
        : turns >= Most ? "This went on for very long, so I stopped. Say continue and I’ll carry on." : null;
}

/// <summary>What was on the screen during one request. A click that works isn't yet progress:
/// it has to lead somewhere this request hasn't been.</summary>
public sealed partial class Trail
{
    /// <summary>Moving pictures always look new. The same steps may go on that long with nothing else new.</summary>
    public const int Patience = 40;
    readonly HashSet<string> words = [], done = []; readonly List<byte[]> seen = []; int onlyPicture;

    public bool Leads(Look look, byte[] outline, IReadOnlyList<string> steps)
    {
        bool fresh = false;
        foreach (var word in Words(look)) fresh |= words.Add(word);
        bool picture = !seen.Any(s => !Patch.Differs(s, outline));
        if (picture) seen.Add(outline);
        bool other = steps.Count > 0 && done.Add(string.Join("\n", steps));
        if (fresh || picture && other) { onlyPicture = 0; return true; }
        return picture && ++onlyPicture <= Patience;
    }
    static IEnumerable<string> Words(Look look) =>
        new[] { $"app {look.App}", $"window {Untimed(look.Window ?? "")}", $"focus {look.Focus}" }
            .Concat(look.Items.Select(i => $"{Untimed(i.Words)} {i.On} {i.Picked}"));
    /// <summary>A clock or a playing video says something new every second.</summary>
    static string Untimed(string text) => Clock().Replace(text, "");
    [GeneratedRegex(@"\d{1,2}(:\d{2})+")] private static partial Regex Clock();
}

/// <summary>Replies are read out loud, and the microphone hears them too. What it hears is
/// the reply again, word after word. An answer only shares some of them: "book the later
/// one" isn't "Should I book the earlier or the later one?"</summary>
public sealed class Echo
{
    readonly List<string> reply; double until, silent;
    public Echo(string text, double now)
    {
        reply = Steering.Words(text);
        // A voice needs about 0.4 s for a word. What it heard is written down a moment later.
        silent = now + 1.2 + 0.45 * reply.Count;
        until = now + 3.5 + 0.5 * reply.Count;
    }
    /// <summary>It is still being read out, however long that took to begin.</summary>
    public void Sounding(double now) { silent = Math.Max(silent, now + 1.2); until = Math.Max(until, now + 3.5); }
    public bool Over(double now) => now > until;
    public bool Matches(string text)
    {
        var heard = Steering.Words(text);
        if (!(heard.Count >= 3 || heard.Count == reply.Count && heard.Count > 1) || Steering.Read(string.Join(" ", heard)) is not null) return false;
        // The longest stretch that is in both, in the same order.
        int best = 0; var row = new int[reply.Count + 1];
        foreach (var word in heard)
        {
            var next = new int[row.Length];
            for (int n = 0; n < reply.Count; n++) { next[n + 1] = word == reply[n] ? row[n] + 1 : 0; best = Math.Max(best, next[n + 1]); }
            row = next;
        }
        if (best >= heard.Count * 0.8) return true;
        // A longer stretch is still the reply with a word or two misheard in the middle.
        return heard.Count >= 6 && InOrder(heard) >= heard.Count * 0.75;
    }
    /// <summary>How many of these words the reply has too, in the same order.</summary>
    int InOrder(List<string> heard)
    {
        var row = new int[reply.Count + 1];
        foreach (var word in heard)
        {
            var next = new int[row.Length];
            for (int n = 0; n < reply.Count; n++) next[n + 1] = word == reply[n] ? row[n] + 1 : Math.Max(row[n + 1], next[n]);
            row = next;
        }
        return row[^1];
    }
    /// <summary>A word or two of the reply, while it is still being read out. After that the
    /// same words can be an answer to it.</summary>
    public bool Murmurs(string text, double now)
    {
        var heard = Steering.Words(text);
        // While it sounds, one word in four may be misheard.
        if (now < silent && heard.Count >= 3 && heard.Count <= reply.Count + 1 && InOrder(heard) >= heard.Count * 0.75) return true;
        if (now >= silent || heard.Count is 0 or >= 3 || heard.Count > reply.Count || Steering.Read(string.Join(" ", heard)) is not null) return false;
        return Enumerable.Range(0, reply.Count - heard.Count + 1).Any(at => reply.Skip(at).Take(heard.Count).SequenceEqual(heard));
    }
    /// <summary>What its owner said right behind the reply, when both were written down as
    /// one sentence. Null when there is no reply in front of it, or nothing behind.</summary>
    public string? After(string heard)
    {
        if (reply.Count < 2) return null;
        // Like Steering.Words, with where each word ends.
        var words = new List<string>(); var ends = new List<int>(); var word = new StringBuilder();
        for (int i = 0; i <= heard.Length; i++)
        {
            char c = i < heard.Length ? heard[i] : ' ';
            if (char.IsLetterOrDigit(c)) { word.Append(char.ToLowerInvariant(c)); continue; }
            if (c is '\'' or '’') continue;
            if (word.Length > 0) { words.Add(word.ToString()); ends.Add(i); word.Clear(); }
        }
        if (words.Count <= 2) return null;
        string rest(int cut) => string.Concat(heard[ends[cut - 1]..].SkipWhile(c => !char.IsLetterOrDigit(c)));
        for (int cut = 2; cut < words.Count; cut++)
        {
            if (words[cut - 2] != reply[^2] || words[cut - 1] != reply[^1]) continue;
            if (InOrder(words[..cut]) >= cut * 0.7) return rest(cut);
        }
        // Its owner spoke over the last words, so those are missing.
        for (int start = 0; start < reply.Count; start++)
        {
            int run = 0;
            while (start + run < reply.Count && run < words.Count && reply[start + run] == words[run]) run++;
            if (run >= 3 && (run >= 5 || run * 3 >= reply.Count * 2) && words.Count - run >= 3) return rest(run);
        }
        return null;
    }
    /// <summary>Whether its owner talks over the reply. What was heard grows with a long
    /// reply, and so do the misheard words in it. Only the newest ones count.</summary>
    public bool Interrupted(string heard)
    {
        var newest = Steering.Words(heard).TakeLast(8).ToList();
        return newest.Count(w => !reply.Contains(w)) >= Math.Max(3, (newest.Count + 1) / 2);
    }
    /// <summary>"Stop" said over the reply is written down behind it, as if it were part of it.</summary>
    public bool Stopped(string heard) => Steering.Words(heard).LastOrDefault() == "stop" && !reply.Contains("stop");
    /// <summary>The first words of the reply, half heard, must not interrupt it.</summary>
    public bool MatchesInterim(string heard)
    {
        var words = Steering.Words(heard);
        if (words.Count == 0 || reply.Count == 0 || Steering.Read(string.Join(" ", words)) is not null) return false;
        if (Matches(heard)) return true;
        if (words.Count > 4) return false;
        static bool alike(string h, string r) => h == r || h.Length >= 3 && r.Length >= 3 && (r.StartsWith(h) || h.StartsWith(r));
        for (int start = 0; start + words.Count <= reply.Count; start++)
            if (words.Select((w, j) => alike(w, reply[start + j])).All(x => x)) return true;
        if (words.Count > 3) return false;
        int hits = words.Count(w => reply.Take(6).Any(r => alike(w, r)));
        return hits >= 1 && hits * 2 >= words.Count;
    }
}

/// <summary>Only the last physical action can settle an outstanding input.</summary>
public sealed class FinishProof(string words)
{
    readonly string request = string.Join(" ", Steering.Words(words));
    bool? shown;
    bool remembered, checkedOnce, pending;
    /// <summary>The last input was sent, and nothing has shown yet whether it worked.</summary>
    public bool Pending => pending && !checkedOnce;
    /// <summary>The screen looks different since that input, which is enough without asking the model again.</summary>
    public void Changed() { if (pending) { shown = true; pending = false; } }
    string? opened;

    public void Note(IEnumerable<(Step Step, Outcome Outcome)> trace)
    {
        foreach (var (step, outcome) in trace)
        {
            if (step.Acts)
            {
                opened = null; pending = step.Act is not Act.Open && outcome.Fine && !outcome.Verified;
                shown = step.Act is Act.Open open
                    ? outcome.Fine && shown != false && OpenOnly(open.App)
                    : outcome.Verified;
            }
            else if (outcome.Verified && step.Act is Act.Remember or Act.Forget or Act.Learn or Act.Draw or Act.Clear)
                remembered = true;
        }
    }

    bool OpenOnly(string app)
    {
        string name = string.Join(" ", Steering.Words(app));
        string goal = Regex.Replace(request, @"^(please |can you |could you |just )+|( please| instead| for me| app)+$", "");
        if (!new[] { "open ", "open up ", "launch ", "switch to ", "go to " }.Any(v => goal == v + name)) return false;
        opened = name;
        return true;
    }

    // Only an explicit local drive path. File.Exists would turn access
    // denied into false evidence. Ignore unavailable or slow locations.
    public static async Task<bool> Missing(string? path)
    {
        if (!OperatingSystem.IsWindows() || path == null || path.Length < 4 || !char.IsAsciiLetter(path[0]) ||
            path[1] != ':' || path[2] != '\\' || path.Contains('/') || path.Split('\\').Contains("..")) return false;
        try
        {
            await Task.Run(() => File.GetAttributes(path)).WaitAsync(TimeSpan.FromMilliseconds(20));
        }
        catch (FileNotFoundException) { return true; }
        catch (DirectoryNotFoundException) { return true; }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException or TimeoutException or ArgumentException or NotSupportedException) { }
        return false;
    }

    public bool Conflict { get; private set; }
    public bool NeedsLook(string reply, Look? fresh, bool missing = false)
    {
        Conflict = missing || fresh != null && (shown != null || !remembered) && Leftover(fresh);
        if (checkedOnce) return false;
        bool satisfied = shown ?? (remembered || fresh != null && OpenOnly(fresh.App) || Steering.Words(reply).Contains("already"));
        checkedOnce = !satisfied || Conflict;
        return checkedOnce;
    }

    bool Leftover(Look look)
    {
        string front = string.Join(" ", Steering.Words(look.App));
        if (opened != null && front.Length > 0 && !front.Contains(opened) && !opened.Contains(front)) return true;
        bool saving = request.Split(' ').Contains("save");
        if (saving && look.Window is { } title && (title.EndsWith(" - Unsaved") ||
            title.StartsWith('*') && title.EndsWith(" - Notepad"))) return true;
        var buttons = look.Items.Where(i => i.Control).Select(i => i.Words).ToHashSet();
        return buttons.Contains("Allow") && buttons.Overlaps(["Don’t Allow", "Don't Allow"])
            || saving && buttons.IsSupersetOf(["Save", "Cancel"]) &&
                (look.Window == "Save As" || buttons.Overlaps(["Save As", "Save As:", "Don’t Save", "Don't Save"]));
    }
}

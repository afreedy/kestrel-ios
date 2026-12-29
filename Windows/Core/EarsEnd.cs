namespace Kestrel;

/// <summary>Decides when somebody is done talking, by the silence and by whether the
/// words sound finished.</summary>
public struct EarsEnd
{
    public enum Sounds { Command, Short, Complete, Neutral, Unfinished }
    double since, grace; double? began;
    /// <summary>The careful version of these words is there and sounds whole, so less silence will do.</summary>
    public bool Sure;
    public void Begin(double now) { since = now; began = null; grace = 0.6; }
    /// <summary>There were no words in what was heard.</summary>
    public void Nothing(double now) { since = now; began = null; grace = 0; }

    static readonly HashSet<string> front = ["kestrel", "hey", "ok", "okay", "please", "now", "just", "um", "uh"], back = ["please", "now", "kestrel", "thanks"];
    static readonly HashSet<string> commands = ["stop", "stop it", "stop that", "cancel", "cancel it", "never mind", "nevermind", "forget it",
        "wait", "wait a second", "wait a sec", "hold on", "hang on", "pause", "pause it", "continue", "go on", "carry on", "keep going", "resume", "go ahead", "unpause",
        "scroll down", "scroll up", "close tab", "new tab", "go back"];

    public static Sounds Classify(string text)
    {
        var trimmed = text.Trim();
        if (trimmed.Length == 0) return Sounds.Neutral;
        if (Hanging(trimmed)) return Sounds.Unfinished;
        var words = Steering.Words(trimmed);
        if (words.Count == 0) return Sounds.Neutral;
        var core = words.ToList();
        while (core.Count > 1 && front.Contains(core[0])) core.RemoveAt(0);
        while (core.Count > 1 && back.Contains(core[^1])) core.RemoveAt(core.Count - 1);
        var joined = string.Join(" ", core);
        if (commands.Contains(joined)) return Sounds.Command;
        if (core[0] is "open" or "launch" or "click" or "press" or "select" or "close" && core.Count is 2 or 3) return Sounds.Short;
        if (core.Count is >= 3 and <= 5 && new[] { "turn on ", "turn off ", "switch on ", "switch off ", "enable ", "disable " }.Any(joined.StartsWith)) return Sounds.Short;
        if (trimmed[^1] is '?' or '.' or '!') return words.Count >= 2 ? Sounds.Complete : Sounds.Neutral;
        return words.Count >= 4 ? Sounds.Complete : Sounds.Neutral;
    }
    static (double Quiet, double Settle, double Written, double PauseQuiet, double PauseWritten) Gaps(string text) => Classify(text) switch
    {
        Sounds.Command => (0.16, 0.07, 0.55, 0.08, 0.16),
        Sounds.Short => (0.50, 0.07, 0.75, 0.08, 0.16),
        Sounds.Complete => (0.55, 0.10, 0.75, 0.10, 0.20),
        Sounds.Neutral => (0.45, 0.14, 1.05, 0.12, 0.25),
        _ => (0.90, 0.16, 1.65, 0.30, 0.55),
    };
    /// <summary>Quiet is when the last loud sound was, written when the words last changed.</summary>
    public bool Ends(double quiet, double written, double now, string text)
    {
        var t = Gaps(text); if (Sure && Classify(text) is (Sounds.Short or Sounds.Complete)) t.Quiet -= 0.12;
        // Over music it never gets quiet, so words that stopped coming end it too. While somebody
        // is still loud that takes longer: the recognizer writes in bursts.
        if (written > since && (text.Length > 0 || written > since + grace) && now - written >= t.Written + (now - quiet < 0.25 ? 1.2 : 0)) return true;
        if (quiet <= since) return false;
        began ??= quiet;
        bool settled = written <= since || now - written >= t.Settle;
        return now - quiet >= t.Quiet && settled || now - began >= 20;
    }
    public readonly bool Pausing(double quiet, double written, double now, string text)
    {
        var t = Gaps(text);
        if (quiet > since && now - quiet >= t.PauseQuiet && (written <= since || now - written >= 0.06)) return true;
        return written > since && (text.Length > 0 || written > since + grace) && now - quiet >= 0.06 && now - written >= t.PauseWritten;
    }

    static readonly HashSet<string> wantsMore = ["open", "tap", "click", "set", "search", "find", "text", "call", "send", "add", "remind", "change", "enable", "disable"],
        alone = [.. wantsMore, "press", "select", "turn", "switch", "go", "show", "tell"],
        joins = ["and", "then", "the", "a", "an", "to", "in", "on", "my", "with", "for", "of", "or", "um", "uh", "into", "from", "at", "about"];
    public static bool Hanging(string text)
    {
        var words = new string([.. text.ToLowerInvariant().Select(c => char.IsLetter(c) ? c : ' ')]).Split(' ', StringSplitOptions.RemoveEmptyEntries);
        string last = words.LastOrDefault() ?? "", before = words.Length > 1 ? words[^2] : "";
        if (last == "on") return before is not ("it" or "this" or "that" or "them" or "i" or "am" or "is" or "hold" or "hang" or "go" or "carry");
        if (last == "off") return words.Length <= 2 && before is "turn" or "switch";
        if (last == "me") return before is "tell" or "show" or "remind" or "send" or "give";
        return words.Length == 1 && alone.Contains(last) || wantsMore.Contains(last) || joins.Contains(last);
    }
}

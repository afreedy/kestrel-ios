using System.Globalization;
using System.Text;
namespace Kestrel;

public enum TypingVerdict
{
    /// <summary>Typed text is confirmed as newly present in the field.</summary>
    Verified,
    /// <summary>Legitimate partial/autocorrected change (e.g. autocorrect, length limit): stay Sent.</summary>
    Plausible,
    /// <summary>Field is unreadable, secure, masked, empty-reporting, or stale/unchanged: stay Sent.</summary>
    Unchecked,
    /// <summary>Positive evidence that the field changed to text that clearly does not match what was typed.</summary>
    Mismatch,
}

public readonly record struct FieldSnapshot(string? Value, bool Secret = false);

/// <summary>Pure verification helpers for honest step outcomes on Windows:
/// new typed text vs pre-existing text, mismatch detection before Enter, and pre-existing expect checks.</summary>
public static class StepVerify
{
    enum MatchKind { Exact, Plausible, Mismatch }

    static readonly HashSet<char> maskChars = ['\u2022', '\u25CF', '\u25E6', '*', '\u2217', '\u00B7'];
    static readonly HashSet<char> numericStrip = [' ', ',', '_', '$', '\u20AC', '\u00A3', '\u00A5', '\u20B9', '\u20A9', '\u00A2', '%'];
    static readonly Dictionary<string, int> monthNumbers = new()
    {
        ["jan"] = 1, ["january"] = 1, ["feb"] = 2, ["february"] = 2, ["mar"] = 3, ["march"] = 3,
        ["apr"] = 4, ["april"] = 4, ["may"] = 5, ["jun"] = 6, ["june"] = 6,
        ["jul"] = 7, ["july"] = 7, ["aug"] = 8, ["august"] = 8, ["sep"] = 9, ["sept"] = 9, ["september"] = 9,
        ["oct"] = 10, ["october"] = 10, ["nov"] = 11, ["november"] = 11, ["dec"] = 12, ["december"] = 12,
    };
    static readonly HashSet<string> dateNoiseWords =
    [
        "am", "pm", "mon", "monday", "tue", "tues", "tuesday", "wed", "wednesday",
        "thu", "thur", "thurs", "thursday", "fri", "friday", "sat", "saturday", "sun", "sunday",
    ];

    public static string Normalize(string text)
    {
        var sb = new StringBuilder(text.Length);
        bool lastDash = false;
        foreach (var ch in text)
        {
            switch (ch)
            {
                case '\r' or '\n':
                    sb.Append(' '); lastDash = false; break;
                case '\u2018' or '\u2019' or '\u201A' or '\u201B':
                    sb.Append('\''); lastDash = false; break;
                case '\u201C' or '\u201D' or '\u201E' or '\u201F':
                    sb.Append('"'); lastDash = false; break;
                case '-' or '\u2011' or '\u2013' or '\u2014' or '\u2212':
                    if (!lastDash) sb.Append('-');
                    lastDash = true; break;
                case '\u2026':
                    sb.Append("..."); lastDash = false; break;
                case '\u00A0' or '\u2007' or '\u202F':
                    sb.Append(' '); lastDash = false; break;
                default:
                    sb.Append(ch); lastDash = false; break;
            }
        }
        var folded = Finder.Fold(sb.ToString());
        return string.Join(" ", folded.Split((char[]?)null, StringSplitOptions.RemoveEmptyEntries));
    }

    static string StripWhitespace(string text) => string.Concat(text.Where(c => !char.IsWhiteSpace(c)));
    static string Alnum(string text) => string.Concat(Normalize(text).Where(c => char.IsLetterOrDigit(c) || char.IsSurrogate(c)));
    static string Digits(string text) => string.Concat(Finder.Fold(text).Where(char.IsAsciiDigit));

    public static bool IsMasked(string text)
    {
        var trimmed = text.Trim();
        return trimmed.Length > 0 && trimmed.All(maskChars.Contains);
    }

    public static string? Snippet(string? value, int maxLength = 200)
    {
        if (string.IsNullOrEmpty(value) || IsMasked(value)) return null;
        if (value.Length <= maxLength) return value;
        return Step.Cut(value[^maxLength..], maxLength);
    }

    public static string JoinNote(string a, string b)
    {
        var first = a.Trim();
        var second = b.Trim();
        if (first.Length == 0) return second;
        if (second.Length == 0) return first;
        return first + " " + second;
    }

    public static TypingVerdict VerifyTyping(string? before, string typed, string? after, bool replace)
    {
        if (typed.Length == 0)
        {
            if (replace && after is { Length: 0 } && before is { Length: > 0 }) return TypingVerdict.Verified;
            return TypingVerdict.Unchecked;
        }
        if (string.IsNullOrEmpty(after)) return TypingVerdict.Unchecked;
        if (IsMasked(after) && !IsMasked(typed)) return TypingVerdict.Unchecked;
        if (string.IsNullOrWhiteSpace(typed))
            return before is not null && after != before ? TypingVerdict.Verified : TypingVerdict.Unchecked;
        if (string.IsNullOrWhiteSpace(after)) return TypingVerdict.Unchecked;
        if (before is null) return TypingVerdict.Unchecked;
        if (after == before) return TypingVerdict.Unchecked;

        var normBefore = Normalize(before);
        var normTyped = Normalize(typed);
        var normAfter = Normalize(after);
        if (normAfter == normBefore)
            return after.Trim() == typed.Trim() ? TypingVerdict.Verified : TypingVerdict.Unchecked;

        if (replace)
        {
            if (IsFailedReplace(normBefore, normTyped, normAfter, typed)) return TypingVerdict.Mismatch;
            return ToVerdict(MatchText(typed, after));
        }

        if (FitsAsEdit(before, typed, after)) return TypingVerdict.Verified;
        if (FitsAsEdit(normBefore, normTyped, normAfter)) return TypingVerdict.Verified;
        var bAlnum = Alnum(before); var tAlnum = Alnum(typed); var aAlnum = Alnum(after);
        if (tAlnum.Length > 0 && aAlnum != bAlnum && FitsAsEdit(bAlnum, tAlnum, aAlnum))
            return TypingVerdict.Verified;

        int p = CommonPrefixCount(normBefore, normAfter);
        int maxS = Math.Max(0, Math.Min(normBefore.Length, normAfter.Length) - p);
        int s = Math.Min(CommonSuffixCount(normBefore, normAfter), maxS);
        var delta = p <= normAfter.Length - s ? normAfter[p..(normAfter.Length - s)] : "";

        if (delta.Length > 0)
        {
            var m = MatchText(typed, delta);
            if (m == MatchKind.Exact) return TypingVerdict.Verified;
            if (m == MatchKind.Plausible) return TypingVerdict.Plausible;
        }

        if (p + s < normBefore.Length)
        {
            var whole = MatchText(typed, after);
            if (whole == MatchKind.Exact) return TypingVerdict.Verified;
            if (whole == MatchKind.Plausible) return TypingVerdict.Plausible;

            int left = p;
            while (left > 0 && normAfter[left - 1] != ' ') left--;
            int right = normAfter.Length - s;
            while (right < normAfter.Length && normAfter[right] != ' ') right++;
            if (left < p || right > normAfter.Length - s)
            {
                var expMatch = MatchText(typed, normAfter[left..right]);
                if (expMatch == MatchKind.Exact) return TypingVerdict.Verified;
                if (expMatch == MatchKind.Plausible) return TypingVerdict.Plausible;
            }

            if (delta.Length > 0 && normAfter.EndsWith(normTyped, StringComparison.Ordinal))
            {
                var rem = normAfter[..^normTyped.Length].Trim();
                if (rem.Length > 0 && MatchText(before, rem) != MatchKind.Mismatch) return TypingVerdict.Plausible;
            }
        }

        if (before.Length > 0 && NumericOrDateMatch(before + typed, after)) return TypingVerdict.Verified;

        return TypingVerdict.Mismatch;
    }

    static bool IsFailedReplace(string normBefore, string normTyped, string normAfter, string typed)
    {
        if (normBefore.Length < 2 || normTyped.Contains(normBefore, StringComparison.Ordinal) || IsSchemeOrSymbol(normBefore))
            return false;
        if (normAfter.StartsWith(normBefore, StringComparison.Ordinal) && normAfter.Length > normBefore.Length)
        {
            var rest = normAfter[normBefore.Length..].Trim();
            if (rest.Length > 0 && MatchText(typed, rest) != MatchKind.Mismatch) return true;
        }
        if (normAfter.EndsWith(normBefore, StringComparison.Ordinal) && normAfter.Length > normBefore.Length)
        {
            var rest = normAfter[..^normBefore.Length].Trim();
            if (rest.Length > 0 && MatchText(typed, rest) != MatchKind.Mismatch) return true;
        }
        if (normAfter.Length >= normBefore.Length + normTyped.Length && FitsAsEdit(normBefore, normTyped, normAfter))
            return true;
        return false;
    }

    static bool IsSchemeOrSymbol(string norm) =>
        norm is "http://" or "https://" or "www." || !norm.Any(char.IsLetterOrDigit);

    static TypingVerdict ToVerdict(MatchKind kind) => kind switch
    {
        MatchKind.Exact => TypingVerdict.Verified,
        MatchKind.Plausible => TypingVerdict.Plausible,
        _ => TypingVerdict.Mismatch,
    };

    static MatchKind MatchText(string typed, string actual)
    {
        var t = Normalize(typed); var a = Normalize(actual);
        if (t.Length == 0 || a.Length == 0) return MatchKind.Mismatch;
        if (a == t) return MatchKind.Exact;
        if (StripWhitespace(a) == StripWhitespace(t)) return MatchKind.Exact;
        var tAlnum = Alnum(t); var aAlnum = Alnum(a);
        if (tAlnum.Length > 0 && aAlnum == tAlnum) return MatchKind.Exact;
        if (NumericOrDateMatch(typed, actual)) return MatchKind.Exact;

        if (a.StartsWith(t, StringComparison.Ordinal)) return MatchKind.Exact;
        var aNoScheme = StripUrlPrefix(a);
        var tNoSlash = t.TrimEnd('/');
        var aNoSlash = aNoScheme.TrimEnd('/');
        if (aNoScheme != a && (aNoSlash == tNoSlash || aNoScheme.StartsWith(t, StringComparison.Ordinal))) return MatchKind.Exact;
        if (tAlnum.Length >= 2 && aAlnum.StartsWith(tAlnum, StringComparison.Ordinal)) return MatchKind.Exact;

        if (t.StartsWith(a, StringComparison.Ordinal)) return MatchKind.Plausible;
        if (aAlnum.Length > 0 && tAlnum.StartsWith(aAlnum, StringComparison.Ordinal) && a.Length <= t.Length + 4) return MatchKind.Plausible;

        if (t.Any(char.IsLetter))
        {
            int maxLen = Math.Max(t.Length, a.Length), minLen = Math.Min(t.Length, a.Length);
            if (maxLen <= 200)
            {
                if (maxLen >= 3 && minLen * 2 >= maxLen)
                {
                    int dist = DamerauLevenshtein(t, a);
                    int limit = Math.Max(1, (int)(maxLen * 0.30));
                    if (dist <= limit) return MatchKind.Plausible;
                }
                if (a.Length > t.Length && t.Length >= 4)
                {
                    int dist = DamerauLevenshtein(t, a[..t.Length]);
                    if (dist <= Math.Max(1, (int)(t.Length * 0.25))) return MatchKind.Plausible;
                }
            }
            else
            {
                var tWords = SplitWords(t);
                var aWords = SplitWords(a).ToHashSet(StringComparer.Ordinal);
                if (tWords.Count > 0 && (double)tWords.Count(aWords.Contains) / tWords.Count >= 0.70)
                    return MatchKind.Plausible;
            }
        }
        return MatchKind.Mismatch;
    }

    static List<string> SplitWords(string text)
    {
        var list = new List<string>();
        int start = -1;
        for (int i = 0; i <= text.Length; i++)
        {
            bool word = i < text.Length && char.IsLetterOrDigit(text[i]);
            if (word && start < 0) start = i;
            else if (!word && start >= 0) { list.Add(text[start..i]); start = -1; }
        }
        return list;
    }

    static string StripUrlPrefix(string text)
    {
        var s = text;
        if (s.StartsWith("https://", StringComparison.Ordinal)) s = s[8..];
        else if (s.StartsWith("http://", StringComparison.Ordinal)) s = s[7..];
        if (s.StartsWith("www.", StringComparison.Ordinal)) s = s[4..];
        return s;
    }

    static double? ParseNumeric(string text)
    {
        if (text.Any(char.IsLetter)) return null;
        var cleaned = string.Concat(text.Where(c => !numericStrip.Contains(c)));
        if (cleaned.Length == 0 || !cleaned.Any(char.IsDigit)) return null;
        return double.TryParse(cleaned, NumberStyles.Float, CultureInfo.InvariantCulture, out var value) ? value : null;
    }

    static List<int>? DateTimeGroups(string text)
    {
        var tokens = SplitWords(text);
        if (tokens.Count == 0) return null;
        var groups = new List<int>();
        bool isPM = false, isAM = false;
        foreach (var tok in tokens)
        {
            if (tok == "pm") { isPM = true; continue; }
            if (tok == "am") { isAM = true; continue; }
            if (monthNumbers.TryGetValue(tok, out int m)) { groups.Add(m); continue; }
            if (dateNoiseWords.Contains(tok)) continue;
            var raw = tok;
            foreach (var suffix in new[] { "st", "nd", "rd", "th" })
                if (raw.EndsWith(suffix, StringComparison.Ordinal) && raw.Length > suffix.Length && raw[..^suffix.Length].All(char.IsAsciiDigit))
                { raw = raw[..^suffix.Length]; break; }
            if (!int.TryParse(raw, NumberStyles.Integer, CultureInfo.InvariantCulture, out int n)) return null;
            groups.Add(n);
        }
        if (groups.Count is < 2 or > 4) return null;
        if (isPM && groups[0] is >= 1 and <= 11) groups[0] += 12;
        if (isAM && groups[0] == 12) groups[0] = 0;
        return groups;
    }

    static bool NumericOrDateMatch(string typed, string actual)
    {
        var t = Normalize(typed); var a = Normalize(actual);
        if (t.Length == 0 || a.Length == 0) return false;
        if (ParseNumeric(t) is { } tv && ParseNumeric(a) is { } av && Math.Abs(tv - av) <= 1e-6) return true;
        var td = Digits(t); var ad = Digits(a);
        if (!t.Any(char.IsLetter) && !a.Any(char.IsLetter) && td.Length >= 4)
        {
            if (td == ad) return true;
            if (td.Length >= 7 && ad.EndsWith(td, StringComparison.Ordinal) && ad.Length - td.Length <= 4) return true;
        }
        if (DateTimeGroups(t) is { } tg && DateTimeGroups(a) is { } ag)
        {
            if (tg.Order().SequenceEqual(ag.Order())) return true;
            if (tg.Count == 2 && ag.Count == 2 && tg[1] == ag[1] && Math.Abs(tg[0] - ag[0]) == 12) return true;
        }
        return false;
    }

    static bool FitsAsEdit(string before, string typed, string after)
    {
        if (typed.Length == 0 || before == after || after.Length < typed.Length || after.Length - typed.Length > before.Length)
            return false;
        int p = CommonPrefixCount(before, after);
        int s = CommonSuffixCount(before, after);
        int low = Math.Max(0, after.Length - s - typed.Length);
        int high = Math.Min(p, after.Length - typed.Length);
        for (int start = low; start <= high; start++)
            if (after.AsSpan(start, typed.Length).SequenceEqual(typed)) return true;
        return false;
    }

    static int CommonPrefixCount(string a, string b)
    {
        int limit = Math.Min(a.Length, b.Length), i = 0;
        while (i < limit && a[i] == b[i]) i++;
        return i;
    }

    static int CommonSuffixCount(string a, string b)
    {
        int limit = Math.Min(a.Length, b.Length), i = 0;
        while (i < limit && a[a.Length - 1 - i] == b[b.Length - 1 - i]) i++;
        return i;
    }

    static int DamerauLevenshtein(string a, string b)
    {
        int n = a.Length, m = b.Length;
        if (n == 0) return m;
        if (m == 0) return n;
        var prev2 = new int[m + 1];
        var prev1 = Enumerable.Range(0, m + 1).ToArray();
        var curr = new int[m + 1];
        for (int i = 1; i <= n; i++)
        {
            curr[0] = i;
            for (int j = 1; j <= m; j++)
            {
                int cost = a[i - 1] == b[j - 1] ? 0 : 1;
                int best = Math.Min(Math.Min(prev1[j] + 1, curr[j - 1] + 1), prev1[j - 1] + cost);
                if (i > 1 && j > 1 && a[i - 1] == b[j - 2] && a[i - 2] == b[j - 1])
                    best = Math.Min(best, prev2[j - 2] + 1);
                curr[j] = best;
            }
            (prev2, prev1, curr) = (prev1, curr, prev2);
        }
        return prev1[m];
    }

    // MARK: Post-focus typing + read-back-before-Enter flow (Windows)

    public static async Task<Outcome> FinishTypeAsync(
        string text,
        bool replace,
        bool submit,
        Func<Task<FieldSnapshot>> readBefore,
        Func<Task> prepareReplace,
        Func<Task> clearEmpty,
        Func<Task> sendText,
        Func<Task<FieldSnapshot>> readAfter,
        Func<Task> pressReturn,
        Func<int, Task> delayMs,
        CancellationToken stop)
    {
        if (text.Length == 0 && !replace)
        {
            if (submit)
            {
                await pressReturn();
                return Outcome.Sent("Pressed Enter.");
            }
            return Outcome.Sent("Typed.");
        }

        var before = await readBefore();
        if (before.Secret) return Outcome.Held("Won't type into a password field.");

        if (replace)
        {
            await prepareReplace();
            if (text.Length == 0) await clearEmpty();
        }

        if (text.Length > 0)
        {
            try { await sendText(); }
            catch (OperationCanceledException) { return Outcome.Unsure("Typing was interrupted. Part of the text may have been entered."); }
        }

        // Read back BEFORE Enter can take the text away, even when `expect` is present.
        var after = await readAfter();
        TypingVerdict verdict;
        int sleptMs = 0;

        if (after.Secret)
        {
            verdict = TypingVerdict.Unchecked;
            after = new(null, Secret: true);
        }
        else if (before.Value is null)
        {
            verdict = TypingVerdict.Unchecked;
        }
        else
        {
            verdict = VerifyTyping(before.Value, text, after.Value, replace);
            if (verdict != TypingVerdict.Verified && !stop.IsCancellationRequested)
            {
                string? previous = after.Value;
                int stable = 0;
                foreach (int delay in new[] { 15, 25, 35 })
                {
                    await delayMs(delay);
                    sleptMs += delay;
                    if (stop.IsCancellationRequested) break;
                    after = await readAfter();
                    if (after.Secret)
                    {
                        verdict = TypingVerdict.Unchecked;
                        after = new(null, Secret: true);
                        break;
                    }
                    verdict = VerifyTyping(before.Value, text, after.Value, replace);
                    if (verdict == TypingVerdict.Verified) break;
                    if (after.Value == previous)
                    {
                        stable++;
                        if (verdict == TypingVerdict.Plausible && stable >= 1) break;
                        if (verdict == TypingVerdict.Mismatch && stable >= 2) break;
                    }
                    else
                    {
                        previous = after.Value;
                        stable = 0;
                    }
                }
                if (verdict == TypingVerdict.Mismatch && stable == 0 && !after.Secret && !stop.IsCancellationRequested)
                {
                    await delayMs(35);
                    sleptMs += 35;
                    after = await readAfter();
                    if (after.Secret)
                    {
                        verdict = TypingVerdict.Unchecked;
                        after = new(null, Secret: true);
                    }
                    else
                    {
                        verdict = VerifyTyping(before.Value, text, after.Value, replace);
                        if (verdict == TypingVerdict.Mismatch && after.Value != previous)
                            verdict = TypingVerdict.Unchecked;
                    }
                }
            }
        }

        var safeSnippet = after.Secret ? null : Snippet(after.Value);
        if (verdict == TypingVerdict.Mismatch)
            return Outcome.Unsure(safeSnippet is not null ? $"Typed text didn't match. Field reads: {safeSnippet}" : "Typed text didn't match.");

        if (submit)
        {
            if (sleptMs < 30) await delayMs(30 - sleptMs);
            await pressReturn();
        }

        if (verdict == TypingVerdict.Verified)
        {
            if (text.Length == 0 && replace) return Outcome.Did("Cleared field.");
            return Outcome.Did(safeSnippet is not null ? $"Typed. Field reads: {safeSnippet}" : "Typed.");
        }
        if (text.Length == 0 && replace)
            return Outcome.Sent(safeSnippet is not null ? $"Tried to clear field. Field reads: {safeSnippet}" : "Tried to clear field.");
        return Outcome.Sent(safeSnippet is not null ? $"Typed. Field reads: {safeSnippet}" : "Typed.");
    }

    // MARK: Pre-existing expect baseline (Item 8)

    public static string? PreExistingExpect(Check? check, bool acts, bool opens, IReadOnlyList<ScreenItem>? baseline)
    {
        if (!acts || opens || check is not { Kind: Shown.Shows } shows || baseline is not { Count: > 0 })
            return null;
        return Finder.Shows(shows.Words, baseline) ? $"\"{shows.Words}\" was already on screen before this step." : null;
    }
}

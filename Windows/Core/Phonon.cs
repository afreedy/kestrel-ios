using System.Runtime.CompilerServices;
using System.Runtime.InteropServices;
using System.Text;
using System.Text.Json;
using System.Text.RegularExpressions;
using Microsoft.ML.OnnxRuntime;
namespace Kestrel;

/// <summary>Takes out the marks an answer has for the eye.</summary>
public static partial class SpokenText
{
    public static string Plain(string text) => Marks().Replace(Links().Replace(text, "$1"), "").Trim();
    [GeneratedRegex(@"\[([^\]]+)\]\([^)\s]+\)")] private static partial Regex Links();
    [GeneratedRegex("[*_`#“”\"]+")] private static partial Regex Marks();
    /// <summary>The voice takes about 50 tokens at a time, so an answer is read sentence by sentence.</summary>
    public static List<string> Sentences(string text)
    {
        var parts = new List<string>();
        foreach (var line in Plain(text).Split('\n', StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries))
            foreach (var sentence in Ends().Split(line))
            {
                var rest = sentence.Trim();
                while (rest.Length > 200)
                {
                    int cut = rest.LastIndexOfAny([',', ';', ':'], 200); if (cut < 60) cut = rest.LastIndexOf(' ', 200); if (cut < 1) cut = 200;
                    parts.Add(rest[..(cut + (rest[cut] == ' ' ? 0 : 1))].Trim()); rest = rest[(cut + 1)..].Trim();
                }
                // A word or two alone sound odd, so they join what came before.
                if (rest.Length == 0) continue;
                if (parts.Count > 0 && rest.Length < 12 && parts[^1].Length + rest.Length < 180) parts[^1] += " " + rest; else parts.Add(rest);
            }
        return parts;
    }
    [GeneratedRegex(@"(?<=[.!?…][""')\]]?)\s+(?=[\p{Lu}\p{N}""'(])")] private static partial Regex Ends();
}

/// <summary>Gradium's Phonon voices (Apache 2.0), on this PC alone. One frame is 80 ms of sound.</summary>
public sealed partial class Phonon : IDisposable
{
    public sealed record Speaker(string Id, string Name, string About, string File);
    /// <summary>The same eight as on the iPhone and the Mac.</summary>
    public static readonly IReadOnlyList<Speaker> Speakers =
    [
        new("zoey", "Zoey", "American, upbeat", "NbpkqMVS3CJeq2j8"), new("harper", "Harper", "American, confident", "4SZHfMpw-p46Ywgs"), new("juniper", "Juniper", "American, cheerful", "NIWIOv5vTi5eRMj8"),
        new("easton", "Easton", "American, punchy", "LMDIYE0Oa377Qh6Z"), new("miles", "Miles", "American, deep", "d9XCyhjo4JhkHF1d"),
        new("maeve", "Maeve", "British, sparky", "6PWnV0Nq4wu7RVBT"), new("imogen", "Imogen", "British, bubbly", "gDT1nz7Ie36ZhL-C"), new("hugh", "Hugh", "British, soft", "YyKcxPG7iIgS3jsK"),
    ];
    public const int Rate = 24_000;
    const int Latent = 32, VoiceDim = 512;

    readonly InferenceSession flow, mimi; readonly UnigramTokenizer tokenizer; readonly string folder;
    readonly SemaphoreSlim gate = new(1, 1); string? readyFor; List<OrtValue>? ready;

    public Phonon(string folder)
    {
        this.folder = folder;
        using var options = new SessionOptions { IntraOpNumThreads = 4, GraphOptimizationLevel = GraphOptimizationLevel.ORT_ENABLE_ALL };
        // Threads that spin between frames would eat the battery.
        options.AddSessionConfigEntry("session.intra_op.allow_spinning", "0");
        flow = new(Path.Combine(folder, "flow_lm_q4.onnx"), options); mimi = new(Path.Combine(folder, "mimi_decoder.onnx"), options);
        tokenizer = new(Path.Combine(folder, "tokenizer.json"));
    }

    public string Describe() => string.Join("\n", new[] { flow, mimi }.SelectMany(s => s.InputMetadata.Select(m => $"in {m.Key} {m.Value.ElementType} [{string.Join(",", m.Value.Dimensions)}] {string.Join(",", m.Value.SymbolicDimensions)}").Concat(s.OutputMetadata.Select(m => $"out {m.Key} [{string.Join(",", m.Value.Dimensions)}]"))));

    static OrtValue Floats(float[] data, params long[] shape) => OrtValue.CreateTensorValueFromMemory(data, shape);
    static OrtValue Longs(long[] data, params long[] shape) => OrtValue.CreateTensorValueFromMemory(data, shape);
    /// <summary>Nothing said yet: every past is empty, and sound states are zeros.</summary>
    static List<OrtValue> Empty(InferenceSession of, IReadOnlyList<string> names) => [.. names.Select(name =>
    {
        var m = of.InputMetadata[name]; long[] shape = [.. m.Dimensions.Select((d, i) => d >= 0 ? d : i == 0 ? 1L : 0L)];
        long size = shape.Aggregate(1L, (a, b) => a * b);
        return m.ElementType == typeof(long) ? Longs(new long[size], shape) : Floats(new float[size], shape);
    })];
    static readonly string[] flowInputs = ["text_ids", "voice_latents", "latent", "noise", "num_speakers", "duration_delta"];
    List<string> FlowStates => field ??= [.. flow.InputMetadata.Keys.Except(flowInputs)];
    List<string> MimiStates => field ??= [.. mimi.InputMetadata.Keys.Where(k => k != "latent")];
    /// <summary>The output that carries a state on.</summary>
    static string Next(string state) => state.Replace("past_key_values", "present").Replace("past_", "present_");

    (float[] Latent, float Eos, List<OrtValue> State) Flow(List<OrtValue> past, long[]? text = null, float[]? voice = null, float[]? latent = null, float[]? noise = null)
    {
        using var ids = Longs(text ?? [], 1, text?.Length ?? 0); using var v = Floats(voice ?? [], 1, VoiceDim, (voice?.Length ?? 0) / VoiceDim);
        using var l = Floats(latent ?? [], 1, (latent?.Length ?? 0) / Latent, Latent); using var z = Floats(noise ?? new float[Latent], 1, Latent);
        using var who = Longs([1], 1); using var pace = Floats([0], 1); using var run = new RunOptions();
        var outputs = flow.Run(run, [.. flowInputs, .. FlowStates], [ids, v, l, z, who, pace, .. past], [.. new[] { "latent_out", "eos_logit" }, .. FlowStates.Select(s => Next(s))]);
        using var a = outputs[0]; using var b = outputs[1];
        return (a.GetTensorDataAsSpan<float>().ToArray(), b.GetTensorDataAsSpan<float>()[0], [.. outputs.Skip(2)]);
    }
    static void Drop(IEnumerable<OrtValue> values) { foreach (var v in values) v.Dispose(); }

    List<OrtValue> Voice(string speaker)
    {
        if (readyFor == speaker && ready is not null) return ready;
        var bytes = File.ReadAllBytes(Path.Combine(folder, "voices", (Speakers.FirstOrDefault(s => s.Id == speaker) ?? Speakers[0]).File + ".bin"));
        var empty = Empty(flow, FlowStates); var state = Flow(empty, voice: MemoryMarshal.Cast<byte, float>(bytes).ToArray()).State;
        Drop(empty); if (ready is not null) Drop(ready);
        readyFor = speaker;
        return ready = state;
    }
    /// <summary>Gets a voice ready before its first answer.</summary>
    public void Load(string speaker) { gate.Wait(); try { Voice(speaker); } finally { gate.Release(); } }

    /// <summary>Sound for one sentence, a frame at a time. One sentence after another.</summary>
    public IEnumerable<float[]> Speak(string sentence, string speaker, CancellationToken stop)
    {
        var ids = tokenizer.Encode(sentence);
        if (ids.Length == 0) yield break;
        gate.Wait(stop);
        List<OrtValue> state = [], codec = [];
        try
        {
            state = Flow(Voice(speaker), text: ids).State; codec = Empty(mimi, MimiStates);
            // Not a number marks the start.
            var latent = new float[Latent]; Array.Fill(latent, float.NaN); int? left = null; int words = sentence.Split(' ').Length;
            for (int frame = 0; frame < Math.Ceiling((ids.Length / 3.0 + 2) * 12.5) && !stop.IsCancellationRequested; frame++)
            {
                var noise = new float[Latent];
                for (int i = 0; i < Latent; i++) noise[i] = (float)(Math.Sqrt(-2 * Math.Log(1 - Random.Shared.NextDouble())) * Math.Cos(2 * Math.PI * Random.Shared.NextDouble()) * Math.Sqrt(0.3));
                var step = Flow(state, latent: latent, noise: noise);
                Drop(state); state = step.State; latent = step.Latent;
                using var l = Floats(latent, 1, 1, Latent); using var run = new RunOptions();
                var outputs = mimi.Run(run, ["latent", .. MimiStates], [l, .. codec], [.. new[] { "audio" }, .. MimiStates.Select(s => Next(s))]);
                Drop(codec); codec = [.. outputs.Skip(1)];
                float[] sound; using (var audio = outputs[0]) sound = audio.GetTensorDataAsSpan<float>().ToArray();
                yield return sound;
                if (left is null && step.Eos > 4) left = words <= 4 ? 3 : 1;
                if (left is not null && left-- == 0) break;
            }
        }
        finally { Drop(state); Drop(codec); gate.Release(); }
    }
    public void Dispose() { gate.Wait(); if (ready is not null) Drop(ready); flow.Dispose(); mimi.Dispose(); }
}

/// <summary>The voice's own tokenizer, read from its tokenizer.json: a list of rewrites, then the
/// likeliest way to cut the words into pieces.</summary>
public sealed class UnigramTokenizer
{
    readonly List<(Regex From, string To)> rewrites = []; readonly Dictionary<string, (int Id, double Score)> pieces = []; readonly int longest; readonly double unknown;
    public UnigramTokenizer(string file)
    {
        using var doc = JsonDocument.Parse(File.ReadAllBytes(file)); var root = doc.RootElement;
        foreach (var n in root.GetProperty("normalizer").GetProperty("normalizers").EnumerateArray())
            switch (n.GetProperty("type").GetString())
            {
                case "Replace":
                    var p = n.GetProperty("pattern");
                    var from = p.TryGetProperty("Regex", out var r) ? Net(r.GetString()!) : Regex.Escape(p.GetProperty("String").GetString()!);
                    rewrites.Add((new Regex(from, RegexOptions.CultureInvariant), n.GetProperty("content").GetString()!.Replace("$", "$$"))); break;
                case "Strip": rewrites.Add((new Regex(@"^\s+|\s+$"), "")); break;
                case "Prepend": break;
                default: throw new InvalidDataException("The voice's tokenizer has a rule this version doesn't know.");
            }
        int id = 0; double least = 0;
        foreach (var v in root.GetProperty("model").GetProperty("vocab").EnumerateArray()) { double score = v[1].GetDouble(); pieces.TryAdd(v[0].GetString()!, (id++, score)); least = Math.Min(least, score); }
        longest = pieces.Keys.Max(k => k.Length); unknown = least - 10;
    }
    /// <summary>.NET counts in halves of an emoji and calls letters by another name.</summary>
    static string Net(string regex) => regex.Replace(@"\p{Alphabetic}", @"\p{L}").Replace(@"\p{N}", @"\p{N}").Replace("\U0001F000-\U0001FAFF", @"\uD83C-\uD83E\uDC00-\uDFFF");

    public string Normalize(string text) { foreach (var (from, to) in rewrites) text = from.Replace(text, to); return text; }
    public long[] Encode(string text)
    {
        var plain = Normalize(text);
        if (plain.Length == 0) return [];
        var ids = new List<long>();
        foreach (var word in plain.Split(' ', StringSplitOptions.RemoveEmptyEntries)) Cut("▁" + word, ids);
        return [.. ids];
    }
    void Cut(string word, List<long> ids)
    {
        var best = new double[word.Length + 1]; var from = new int[word.Length + 1]; Array.Fill(best, double.NegativeInfinity); best[0] = 0;
        for (int start = 0; start < word.Length; start++)
        {
            if (double.IsNegativeInfinity(best[start])) continue;
            int one = char.IsHighSurrogate(word[start]) && start + 1 < word.Length ? 2 : 1;
            for (int n = 1; n <= Math.Min(longest, word.Length - start); n++)
            {
                double score = pieces.TryGetValue(word.Substring(start, n), out var p) ? p.Score : n == one ? unknown : double.NegativeInfinity;
                if (best[start] + score > best[start + n]) { best[start + n] = best[start] + score; from[start + n] = start; }
            }
        }
        var cuts = new List<string>();
        for (int at = word.Length; at > 0; at = from[at]) cuts.Insert(0, word[from[at]..at]);
        foreach (var piece in cuts)
            if (pieces.TryGetValue(piece, out var p)) ids.Add(p.Id);
            else foreach (var b in Encoding.UTF8.GetBytes(piece)) ids.Add(pieces.TryGetValue($"<0x{b:X2}>", out var q) ? q.Id : 0);
    }
}

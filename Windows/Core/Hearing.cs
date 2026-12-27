using System.Diagnostics;
using System.Threading.Channels;
using SherpaOnnx;
namespace Kestrel;

/// <summary>Turns 16 kHz sound into words as it is spoken. Sound never leaves the PC.</summary>
public interface IRecognizer
{
    void Feed(float[] samples);
    string Text { get; }
    /// <summary>The last words need a little silence behind them.</summary>
    string Finish();
    void Reset();
}

public sealed class SherpaRecognizer : IRecognizer, IDisposable
{
    readonly OnlineRecognizer recognizer; OnlineStream stream; string text = "";
    public SherpaRecognizer(string folder)
    {
        var c = new OnlineRecognizerConfig();
        string file(string part) => Directory.GetFiles(folder, part + "*.onnx")[0];
        c.FeatConfig.SampleRate = 16_000; c.FeatConfig.FeatureDim = 80;
        c.ModelConfig.Transducer.Encoder = file("encoder"); c.ModelConfig.Transducer.Decoder = file("decoder"); c.ModelConfig.Transducer.Joiner = file("joiner");
        c.ModelConfig.Tokens = Path.Combine(folder, "tokens.txt"); c.ModelConfig.Provider = "cpu";
        // Two would spin while they wait for sound, which took most of a processor.
        c.ModelConfig.NumThreads = 1;
        c.DecodingMethod = "greedy_search"; c.EnableEndpoint = 0;
        recognizer = new(c); stream = recognizer.CreateStream();
    }
    public string Text => text;
    public void Feed(float[] samples)
    {
        stream.AcceptWaveform(16_000, samples);
        while (recognizer.IsReady(stream)) recognizer.Decode(stream);
        text = recognizer.GetResult(stream).Text.Trim();
    }
    public string Finish() { Feed(new float[19_200]); return text; }
    public void Reset() { stream.Dispose(); stream = recognizer.CreateStream(); text = ""; }
    public void Dispose() { stream.Dispose(); recognizer.Dispose(); }
}

/// <summary>Sound in, sentences out: the echo of Kestrel's own voice taken out, silence held
/// back, and the end of a sentence judged by its words as well as the silence.</summary>
public sealed class Hearing(IRecognizer recognizer, Func<double>? clock = null)
{
    readonly Func<double> clock = clock ?? (() => Stopwatch.GetTimestamp() / (double)Stopwatch.Frequency);
    readonly VoiceActivityGate gate = new(); readonly Channel<Heard> said = Channel.CreateUnbounded<Heard>();
    readonly Channel<short[]> sound = Channel.CreateUnbounded<short[]>(new() { SingleReader = true });
    readonly List<short> rest = []; EarsEnd end; double loud, written, smooth, ambient, levelAt; int ambientFrames, voiced; string text = "", hinted = "";
    volatile bool closed, muted;
    readonly Rumble rumble = new();
    public EchoCanceller Echo { get; } = new();
    public Action<double>? OnLevel { get; set; }
    public ChannelReader<Heard> Said => said.Reader;
    public bool Muted { get => muted; set { muted = value; if (value) { smooth = 0; OnLevel?.Invoke(0); } } }

    public void Start() { end.Begin(clock()); _ = Task.Factory.StartNew(Run, TaskCreationOptions.LongRunning); }
    /// <summary>16 kHz mono, in pieces of any size.</summary>
    public void Push(ReadOnlySpan<short> samples)
    {
        if (closed || muted) { Echo.Skip(rest.Count + samples.Length); rest.Clear(); return; }
        rest.AddRange(samples);
        while (rest.Count >= 320) { sound.Writer.TryWrite(Copy(rest, 320)); rest.RemoveRange(0, 320); }
    }
    static short[] Copy(List<short> from, int count) { var a = new short[count]; from.CopyTo(0, a, 0, count); return a; }
    public void Close(Exception? why = null) { closed = true; sound.Writer.TryComplete(); said.Writer.TryComplete(why); }

    async Task Run()
    {
        try
        {
            while (!closed)
            {
                // The words may be done while no more sound comes.
                using (var wait = new CancellationTokenSource(30))
                    try { if (!await sound.Reader.WaitToReadAsync(wait.Token)) break; } catch (OperationCanceledException) { }
                while (sound.Reader.TryRead(out var frame)) Take(frame);
                Judge();
            }
        }
        catch (Exception e) { said.Writer.TryComplete(new Trouble("Listening stopped working. " + e.GetType().Name)); }
    }
    /// <summary>One frame at a time by the caller's own clock, for tests.</summary>
    public void Step(short[] pcm) { Take(pcm); Judge(); }
    void Take(short[] pcm)
    {
        double now = clock(), sq = 0, sum = 0; int peak = 0;
        var floats = Array.ConvertAll(pcm, s => s / 32768f); rumble.Clean(floats);
        var echo = Echo.Process(floats, now); pcm = Array.ConvertAll(floats, f => (short)Math.Clamp(f * 32768f, -32768, 32767));
        foreach (var s in pcm) { int m = Math.Abs((int)s); sum += m; peak = Math.Max(peak, m); sq += (double)s * s; }
        double rms = Math.Sqrt(sq / pcm.Length) / 32768, mean = sum / pcm.Length, crest = peak / Math.Max(1, mean);
        double scaled = Math.Clamp((rms - 0.004) * 5.5, 0, 1);
        smooth = scaled > smooth ? smooth * 0.4 + scaled * 0.6 : smooth * 0.78 + scaled * 0.22;
        // The steady sound of the room or of music.
        if (ambientFrames < 15) ambient += (rms - ambient) / ++ambientFrames;
        else if (rms < ambient) ambient = ambient * 0.85 + rms * 0.15;
        else if (rms < ambient * 1.45) ambient = Math.Min(0.2, ambient * 0.992 + rms * 0.008);
        if (now - levelAt >= 0.04) { levelAt = now; OnLevel?.Invoke(smooth); }

        // Speech over music stands out from it, though the gate alone would take it for noise.
        bool over = !(echo.Active && !echo.DoubleTalk) && ambient >= 0.015 && mean > 240 && peak > 850 && (rms > ambient * 1.12 || crest > 2.35);
        var (pass, speech) = gate.Process(pcm, echo, over);
        bool voice = ambient >= 0.015 ? (speech || over) && (rms > ambient * 1.15 || crest > 2.35) : speech;
        voiced = voice ? voiced + 1 : 0;
        if (voiced >= 3) loud = now;
        foreach (var part in pass) recognizer.Feed(Array.ConvertAll(part, s => s / 32768f));
        if (pass.Count > 0 && recognizer.Text != text) { text = recognizer.Text; written = now; if (text.Length > 0) said.Writer.TryWrite(new(text, false)); }
    }
    void Judge()
    {
        double now = clock();
        if (end.Ends(loud, written, now, text))
        {
            var whole = recognizer.Finish(); recognizer.Reset();
            now = clock();
            if (whole.Any(char.IsLetterOrDigit)) { said.Writer.TryWrite(new(whole, true)); end.Begin(now); } else end.Nothing(now);
            text = hinted = "";
        }
        else if (text.Length > 0 && hinted != text && end.Pausing(loud, written, now, text)) { hinted = text; said.Writer.TryWrite(new(text, false, true)); }
    }
}

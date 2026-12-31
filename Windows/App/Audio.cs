using System.Diagnostics;
using System.IO;
using System.Runtime.InteropServices;
using System.Threading.Channels;
using NAudio.CoreAudioApi;
using NAudio.Wave;
using Windows.Media.SpeechSynthesis;
namespace Kestrel;

/// <summary>The microphone and the recognizer behind it.</summary>
sealed class Ears(ModelStore models, Settings settings) : IEars
{
    ParakeetRewriter? careful; Task? loading; CancellationTokenSource? rest; NameRepair names = NameRepair.None;
    SherpaRecognizer? recognizer; readonly Lock gate = new(); WasapiCapture? mic; Hearing? hearing; Action<double>? level; bool muted; int run; readonly List<double> restarts = [];
    static double Now => Stopwatch.GetTimestamp() / (double)Stopwatch.Frequency;
    /// <summary>Kestrel's own voice, so that it can be taken out of what is heard.</summary>
    public void Reference(ReadOnlySpan<float> samples, double rate) => hearing?.Echo.Push(samples, rate, Now);

    public bool Muted { get => muted; set { muted = value; if (hearing is { } h) h.Muted = value; } }
    public Action<double>? OnLevel { get => level; set => level = value; }
    public Task PrewarmAsync() => models.Hearing.Ready ? Task.Run(Recognizer) : Task.CompletedTask;
    SherpaRecognizer Recognizer() { lock (gate) return recognizer ??= Prepared.Recognizer(models.Hearing.Folder, App.Note); }

    /// <summary>It takes a second or two to load, so a call begins without it.</summary>
    void Warm()
    {
        rest?.Cancel(); rest = null;
        if (!settings.Careful || !models.Careful.Ready || careful is not null || loading is { IsCompleted: false }) return;
        loading = Task.Run(() => { try { careful = new(models.Careful.Folder); App.Note("careful listening is ready"); } catch (Exception e) { App.Note("careful listening: " + e.Message); } });
    }
    /// <summary>It holds most of a gigabyte, which is given back when no call follows.</summary>
    async void Cool()
    {
        var mine = rest = new(); try { await Task.Delay(TimeSpan.FromMinutes(10), mine.Token); } catch (OperationCanceledException) { return; }
        var old = careful; careful = null; old?.Dispose();
    }

    public async Task<ChannelReader<Heard>> OpenAsync()
    {
        if (!models.Hearing.Ready) { models.Hearing.Get(); throw new EarsRefused("I can’t listen yet, because the speech files are still on their way. You can type meanwhile."); }
        Warm(); _ = Task.Run(() => { var all = new NameRepair(Apps.Names()); names = all; if (hearing is { } h) h.Names = all; });
        int mine = ++run; var words = await Task.Run(Recognizer);
        if (mine != run) throw new OperationCanceledException();
        words.Reset();
        var h = hearing = new Hearing(words, null, () => settings.Careful ? careful : null, SpeechSense.Load()) { Names = names, Muted = muted, OnLevel = l => level?.Invoke(l) };
        await Task.Run(() => Open(h, mine));
        h.Start();
        return h.Said;
    }
    void Open(Hearing into, int mine)
    {
        try
        {
            using var devices = new MMDeviceEnumerator();
            if (!devices.HasDefaultAudioEndpoint(DataFlow.Capture, Role.Console)) throw new EarsRefused("There is no microphone. You can type instead.");
            // Windows turns whatever the microphone gives into this.
            var m = mic = new WasapiCapture(devices.GetDefaultAudioEndpoint(DataFlow.Capture, Role.Console), true, 20) { WaveFormat = new(16_000, 16, 1) };
            m.DataAvailable += (_, e) => into.Push(MemoryMarshal.Cast<byte, short>(e.Buffer.AsSpan(0, e.BytesRecorded)));
            m.RecordingStopped += (_, e) => { if (mine == run && mic == m) _ = Task.Run(() => Again(into, mine)); };
            m.StartRecording();
        }
        catch (Exception e) when (e is UnauthorizedAccessException or COMException { HResult: unchecked((int)0x80070005) }) { throw new EarsRefused("The microphone is turned off for Kestrel. Turn it on in Settings, Privacy & security, Microphone. You can type meanwhile."); }
        catch (Exception e) when (e is COMException or InvalidOperationException or ArgumentException) { throw new Trouble("The microphone couldn’t start. Another app may be using it."); }
    }
    /// <summary>A headset came or went. The usual microphone takes over.</summary>
    void Again(Hearing into, int mine)
    {
        restarts.RemoveAll(t => Now - t > 4);
        if (restarts.Count >= 3) { into.Close(new Trouble("The microphone stopped working.")); return; }
        restarts.Add(Now); Thread.Sleep(250);
        if (mine != run) return;
        try { Open(into, mine); } catch (Exception e) when (e is Trouble or EarsRefused) { into.Close(new Trouble(e.Message)); }
    }
    public void Close()
    {
        run++; var m = mic; mic = null; hearing?.Close(); hearing = null; if (careful is not null || loading is not null) Cool();
        if (m is not null) Task.Run(() => { try { m.StopRecording(); m.Dispose(); } catch (COMException) { } });
    }
}

/// <summary>The speaker. Windows can take seconds to open one, so it stays open for the whole call
/// and plays silence in between.</summary>
sealed class Speaker(Action<float[], bool> played) : IWaveProvider
{
    readonly Queue<float[]> queue = new(); readonly Lock gate = new(); WasapiOut? output; int at, tries; long taken; bool all = true, wanted, opening; double emptySince, triedAt;
    static double Now => Stopwatch.GetTimestamp() / (double)Stopwatch.Frequency;
    public WaveFormat WaveFormat { get; } = WaveFormat.CreateIeeeFloatWaveFormat(Phonon.Rate, 1);
    /// <summary>There is no sound to be had now.</summary>
    public bool Stuck { get; private set; }
    /// <summary>Seconds of this answer that were really heard, less what the speaker still holds.</summary>
    public double Heard { get { lock (gate) return Math.Max(0, (double)taken / Phonon.Rate - 0.08); } }
    public bool Finished { get { lock (gate) return all && queue.Count == 0 && Now - emptySince > 0.14; } }

    /// <summary>A new answer. What was left of the last one is dropped.</summary>
    public void Begin() { lock (gate) { queue.Clear(); at = 0; taken = 0; all = false; emptySince = Now; } if (Stuck) { Stuck = false; tries = 0; } Open(); }
    public void Play(float[] samples) { if (samples.Length > 0) lock (gate) queue.Enqueue(samples); }
    /// <summary>Nothing more is coming.</summary>
    public void End() { lock (gate) { all = true; emptySince = Now; } }
    public void Hush() { lock (gate) { queue.Clear(); at = 0; all = true; } }
    public void Open() { wanted = true; lock (gate) { if (output is not null || opening) return; opening = true; } Task.Run(Start); }
    public void Close() { wanted = false; Hush(); WasapiOut? o; lock (gate) { o = output; output = null; } Drop(o); }
    static void Drop(WasapiOut? o) { if (o is not null) Task.Run(() => { try { o.Stop(); o.Dispose(); } catch (COMException) { } }); }

    void Start()
    {
        WasapiOut? o = null;
        try
        {
            // A headset that comes or goes breaks the sound once or twice. More than that is something else.
            if (Now - triedAt > 10) tries = 0;
            triedAt = Now; if (++tries > 4) { Stuck = true; return; }
            var mine = o = new WasapiOut(AudioClientShareMode.Shared, true, 60);
            o.PlaybackStopped += (_, e) =>
            {
                lock (gate) { if (output != mine) return; output = null; }
                if (e.Exception is not null) App.Note("sound stopped: " + e.Exception.Message);
                // On another thread: this one belongs to the output that just broke.
                Drop(mine); if (wanted) Open();
            };
            o.Init(this); lock (gate) output = o; o.Play();
        }
        catch (Exception e) when (e is COMException or InvalidOperationException or NotSupportedException or ArgumentException) { App.Note("no sound: " + e.Message); lock (gate) output = null; Drop(o); Stuck = true; }
        finally { lock (gate) opening = false; if (!wanted) Close(); }
    }
    public int Read(byte[] buffer, int offset, int count)
    {
        var into = MemoryMarshal.Cast<byte, float>(buffer.AsSpan(offset, count)); int n = 0;
        lock (gate)
        {
            while (n < into.Length && queue.TryPeek(out var piece))
            {
                int take = Math.Min(into.Length - n, piece.Length - at); piece.AsSpan(at, take).CopyTo(into[n..]); n += take; at += take;
                if (at == piece.Length) { queue.Dequeue(); at = 0; }
            }
            taken += n; if (n > 0) emptySince = Now;
        }
        into[n..].Clear();
        // The silence counts too, or what is heard couldn't be matched with it.
        played(into.ToArray(), n > 0);
        return count;
    }
}

/// <summary>Reads answers out with the voice its owner picked. Until its files are there, and for
/// other languages, Windows' own voice speaks.</summary>
sealed class Voice : IVoice
{
    readonly Settings settings; readonly ModelStore models; readonly Ears? ears; readonly Speaker speaker; readonly Lock loading = new();
    Phonon? phonon; CancellationTokenSource? turn, idle; bool speaking, inCall; double said;
    public Voice(Settings settings, ModelStore models, Ears? ears)
    {
        (this.settings, this.models, this.ears) = (settings, models, ears);
        speaker = new((samples, voice) => { if (voice && said > 0) { App.Note($"  voice heard after {(Clock - said) * 1000:0} ms"); said = 0; } ears?.Reference(samples, Phonon.Rate); });
    }
    static double Clock => Stopwatch.GetTimestamp() / (double)Stopwatch.Frequency;
    public bool Enabled => settings.Speak;
    public Action<bool>? OnSpeakingChange { get; set; }
    public bool IsSpeaking { get => speaking; private set { if (speaking == value) return; speaking = value; OnSpeakingChange?.Invoke(value); } }

    Phonon Neural() { lock (loading) return phonon ??= new(models.Voices.Folder); }
    /// <summary>A call begins: the voice loads and the speaker opens before the first answer needs them.</summary>
    public void Warm()
    {
        idle?.Cancel(); inCall = true; if (!Enabled) return;
        speaker.Open(); if (models.Voices.Ready) Task.Run(() => Neural().Load(settings.Speaker));
    }
    /// <summary>The call is over.</summary>
    public void Rest() { inCall = false; Stop(); speaker.Close(); Cool(); }
    /// <summary>It holds over a hundred megabytes, given back when nothing was said for a while. The next call loads it as it begins.</summary>
    async void Cool()
    {
        idle?.Cancel(); if (phonon is null) return;
        var mine = idle = new(); try { await Task.Delay(TimeSpan.FromMinutes(5), mine.Token); } catch (OperationCanceledException) { return; }
        if (inCall || speaking) return;
        Phonon? old; lock (loading) { old = phonon; phonon = null; } old?.Dispose(); App.Note("the voice rests");
    }

    public void Say(string text) { if (Enabled && text.Trim().Length > 0) _ = Read(SpokenText.Plain(text)); }
    /// <summary>Lets its owner hear the one they picked.</summary>
    public void Preview() { if (models.Voices.Ready) _ = Read($"Hi, I’m {Phonon.Speakers.First(s => s.Id == settings.Speaker).Name}. I’ll read the answers to you."); }
    public void Stop() { Hush(); IsSpeaking = false; }
    void Hush() { turn?.Cancel(); turn = null; speaker.Hush(); }

    async Task Read(string text)
    {
        Hush(); idle?.Cancel();
        var mine = turn = new(); var stop = mine.Token; IsSpeaking = true; said = Clock;
        try
        {
            string left = text;
            if (models.Voices.Ready && English(text)) left = await Sentences(text, stop);
            if (left.Length > 0 && !speaker.Stuck && !stop.IsCancellationRequested) await Basic(left, stop);
        }
        catch (OperationCanceledException) { }
        catch (Exception e) when (e is Microsoft.ML.OnnxRuntime.OnnxRuntimeException or IOException or COMException or InvalidDataException) { App.Note("voice: " + e.Message); }
        if (turn == mine) { speaker.Hush(); IsSpeaking = false; if (!inCall) { speaker.Close(); Cool(); } }
    }
    static bool English(string text) { int letters = text.Count(char.IsLetter); return letters == 0 || text.Count(c => char.IsLetter(c) && c > 0x24F) * 5 < letters; }
    async Task Played(CancellationToken stop) { speaker.End(); while (!speaker.Finished && !speaker.Stuck) await Task.Delay(40, stop); }

    /// <summary>What is left to say when it can't go on.</summary>
    async Task<string> Sentences(string text, CancellationToken stop)
    {
        var parts = SpokenText.Sentences(text); int done = 0; var who = settings.Speaker; speaker.Begin();
        try
        {
            await Task.Run(() =>
            {
                double made = 0; var voice = Neural(); var start = new List<float>();
                foreach (var part in parts)
                {
                    foreach (var piece in voice.Speak(part, who, stop))
                    {
                        stop.ThrowIfCancellationRequested(); made += piece.Length;
                        // A short start in hand, so it doesn't stutter.
                        if (made < Phonon.Rate * 0.24) { start.AddRange(piece); continue; }
                        if (start.Count > 0) { speaker.Play([.. start]); start.Clear(); }
                        speaker.Play(piece);
                    }
                    done++;
                }
                speaker.Play([.. start]);
            }, stop);
        }
        catch (Exception e) when (e is Microsoft.ML.OnnxRuntime.OnnxRuntimeException or IOException or InvalidDataException) { App.Note("voice: " + e.Message); }
        await Played(stop);
        return string.Join(" ", parts.Skip(done));
    }
    async Task Basic(string text, CancellationToken stop)
    {
        using var synth = new SpeechSynthesizer(); using var stream = await synth.SynthesizeTextToStreamAsync(text);
        stop.ThrowIfCancellationRequested();
        using var wav = new WaveFileReader(stream.AsStreamForRead()); var samples = wav.ToSampleProvider(); int channels = wav.WaveFormat.Channels; var all = new List<float>(); var buffer = new float[wav.WaveFormat.SampleRate * channels];
        for (int n; (n = samples.Read(buffer, 0, buffer.Length)) > 0;) for (int i = 0; i < n; i += channels) all.Add(buffer[i]);
        // To the speaker's own rate.
        double step = (double)wav.WaveFormat.SampleRate / Phonon.Rate; var even = new float[Math.Max(0, (int)((all.Count - 1) / step))];
        for (int i = 0; i < even.Length; i++) { double at = i * step; int k = (int)at; even[i] = (float)(all[k] + (all[k + 1] - all[k]) * (at - k)); }
        speaker.Begin(); speaker.Play(even); await Played(stop);
    }
}

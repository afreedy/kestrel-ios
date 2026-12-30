using System.Numerics.Tensors;
namespace Kestrel;

/// <summary>Takes away what is below a voice. Laptop microphones can have a rumble there that is
/// louder than anybody speaking.</summary>
public sealed class Rumble(double cutoff = 160)
{
    readonly double[] state = new double[8];
    readonly double k = Math.Tan(Math.PI * cutoff / 16_000);
    public void Clean(Span<float> x)
    {
        // Two of the usual second-order filters, one after the other.
        for (int stage = 0; stage < 2; stage++)
        {
            double q = stage == 0 ? 0.541 : 1.307, norm = 1 / (1 + k / q + k * k), a1 = 2 * (k * k - 1) * norm, a2 = (1 - k / q + k * k) * norm; int s = stage * 4;
            for (int i = 0; i < x.Length; i++)
            {
                double y = (x[i] - 2 * state[s] + state[s + 1]) * norm - a1 * state[s + 2] - a2 * state[s + 3];
                state[s + 1] = state[s]; state[s] = x[i]; state[s + 3] = state[s + 2]; state[s + 2] = y; x[i] = (float)y;
            }
        }
    }
}

/// <summary>Takes Kestrel's own voice out of what the microphone hears, so it doesn't answer
/// itself and its owner can still talk over it. 16 kHz, mono. Both sides are counted in samples:
/// sound comes in uneven pieces, and a clock would put them in the wrong place.</summary>
public sealed class EchoCanceller
{
    const int Rate = 16_000, Taps = 320, Early = 48, Ring = 1 << 16, Mask = Ring - 1, MaxLag = 9_600, Block = 6_400;
    readonly Lock gate = new(); readonly Rumble rumble = new();
    readonly float[] played = new float[Ring], heard = new float[Ring], weights = new float[Taps];
    // How the played sound goes with itself, and with what was heard. The best filter follows from these.
    readonly double[] self = new double[Taps], cross = new double[Taps];
    long playedCount, heardCount, offset, moved; double phase, lastLoud = -9; float previous, lastHeard, lastClean; bool locked, sure; int since, sounding, talk, misses, learned;
    double noise = 0.01, leak = 1;

    /// <summary>Active while a reply plays. DoubleTalk when its owner speaks over it. Learning while the
    /// voice can't be taken away yet.</summary>
    public readonly record struct Result(bool Active, bool DoubleTalk, bool Learning = false);
    public bool IsActive(double now) { lock (gate) return now - lastLoud < 0.45; }
    public bool Locked => locked;

    /// <summary>Everything the speaker gets, silence too.</summary>
    public void Push(ReadOnlySpan<float> samples, double rate, double now)
    {
        if (samples.IsEmpty || rate <= 0) return;
        var own = new List<float>(samples.Length); double step = rate / Rate;
        lock (gate)
        {
            // Where the last piece ended, this one goes on.
            for (; phase < samples.Length; phase += step) { int i = (int)phase; float a = i == 0 ? previous : samples[i - 1]; own.Add(a + (samples[i] - a) * (float)(phase - i)); }
            phase -= samples.Length; previous = samples[^1];
            var x = System.Runtime.InteropServices.CollectionsMarshal.AsSpan(own); if (Rms(x) > 0.002f) lastLoud = now; rumble.Clean(x);
            foreach (var v in x) played[playedCount++ & Mask] = v;
        }
    }
    /// <summary>Sound that came in but wasn't listened to.</summary>
    public void Skip(int samples) { lock (gate) heardCount += samples; }
    static float Rms(ReadOnlySpan<float> x) => x.IsEmpty ? 0 : MathF.Sqrt(TensorPrimitives.SumOfSquares(x) / x.Length);
    /// <summary>From one sample to the next. That evens out a voice, which is mostly its low part.</summary>
    static float[] Steps(ReadOnlySpan<float> x, float before) { var d = new float[x.Length]; for (int i = 0; i < d.Length; i++) { d[i] = x[i] - before; before = x[i]; } return d; }
    float Played(long at) => at < 0 || at >= playedCount ? 0 : played[at & Mask];

    /// <summary>Cleans the frame in place. Every frame goes through here, so the count stays right.</summary>
    public Result Process(Span<float> mic, double now)
    {
        lock (gate)
        {
            int n = mic.Length; long first = heardCount; foreach (var v in mic) heard[heardCount++ & Mask] = v;
            var steps = Steps(mic, lastHeard); lastHeard = mic[^1]; double before = Rms(steps);
            if (now - lastLoud >= 0.45) { noise = before < noise ? noise * 0.8 + before * 0.2 : noise * 0.995 + Math.Min(before, noise * 3) * 0.005; since = sounding = talk = 0; lastClean = mic[^1]; return default; }
            sounding++;
            if (++since >= (locked ? 25 : 5)) { since = 0; Search(); }
            if (!locked)
            {
                // Nothing of it comes back, as with headphones. Then all there is belongs to the owner.
                bool alone = sounding > 45;
                talk = alone && before > noise * 2 ? talk + 1 : 0; lastClean = mic[^1];
                return new(!alone, talk >= 3, !alone);
            }
            // Newest first, as the filter wants it.
            long last = first + n - 1 + offset + Early; var x = new float[Taps + n]; for (int i = 0; i < x.Length; i++) x[i] = Played(last - i);
            var dx = new float[Taps + n - 1]; for (int i = 0; i < dx.Length; i++) dx[i] = x[i] - x[i + 1];
            var back = (float[])steps.Clone(); Array.Reverse(back);
            // Learning goes on while its owner speaks, but slowly: that part has nothing to do with the voice.
            double weight = talk >= 2 ? 0.15 : 1; var newest = dx.AsSpan(0, n - 1);
            for (int k = 0; k < Taps; k++)
            {
                self[k] = self[k] * 0.998 + weight * TensorPrimitives.Dot<float>(newest, dx.AsSpan(k, n - 1));
                cross[k] = cross[k] * 0.998 + weight * TensorPrimitives.Dot<float>(back.AsSpan(0, n - 1), dx.AsSpan(k, n - 1));
            }
            if (++learned % 4 == 0 || learned < 12) Solve();
            var echo = new float[n]; var clean = new float[n];
            for (int i = 0; i < n; i++) { echo[i] = TensorPrimitives.Dot<float>(weights, x.AsSpan(n - 1 - i, Taps)); clean[i] = mic[i] - echo[i]; }
            double after = Rms(Steps(clean, lastClean)), own = Rms(Steps(echo, echo[0])); lastClean = clean[^1];
            if (after < noise) noise = noise * 0.9 + after * 0.1;
            // What is left counts as its owner only when the voice can't explain it.
            // It has to have shown first that it can take the voice away.
            sure |= learned > 25 && leak < 0.5 || learned > 90; bool owner = sure && after > noise * 1.8 && after > own * Math.Max(0.35, leak * 1.7);
            talk = owner ? Math.Min(6, talk + 1) : Math.Max(0, talk - 1);
            if (talk < 2 && own > noise) leak = leak * 0.85 + Math.Min(1, after / own) * 0.15;
            if (sure) clean.CopyTo(mic); else mic.Clear();
            return new(true, talk >= 3, !sure);
        }
    }
    /// <summary>Levinson's way to the filter that explains the most of what was heard.</summary>
    void Solve()
    {
        double r0 = self[0] * 1.001 + 1e-6; var a = new double[Taps]; var w = new double[Taps]; var t = new double[Taps]; a[0] = 1; double error = r0; w[0] = cross[0] / r0;
        for (int m = 1; m < Taps; m++)
        {
            double k = 0, q = cross[m]; for (int i = 0; i < m; i++) { k += a[i] * self[m - i]; q -= w[i] * self[m - i]; }
            k = -k / error; for (int i = 0; i <= m; i++) t[i] = a[i] + k * a[m - i]; (a, t) = (t, a);
            error *= 1 - k * k; if (error <= r0 * 1e-9) return;
            q /= error; for (int i = 0; i <= m; i++) w[i] += q * a[m - i];
        }
        for (int i = 0; i < Taps; i++) weights[i] = (float)w[i];
    }
    /// <summary>Finds the place in what was played that sounds like what was heard.</summary>
    void Search()
    {
        if (heardCount < Block || playedCount < Block) return;
        long from = heardCount - Block, start = playedCount - Block - MaxLag; var h = new float[Block]; for (int i = 0; i < Block; i++) h[i] = heard[from + i & Mask]; h = Steps(h, h[0]);
        var p = new float[Block + MaxLag]; for (int i = 0; i < p.Length; i++) p[i] = Played(start + i); p = Steps(p, p[0]);
        float mine = MathF.Sqrt(TensorPrimitives.SumOfSquares<float>(h)), best = 0; int found = 0;
        for (int l = 0; l < MaxLag; l++)
        {
            var part = p.AsSpan(l, Block); float size = MathF.Sqrt(TensorPrimitives.SumOfSquares<float>(part)); if (size < 0.05f) continue;
            float score = MathF.Abs(TensorPrimitives.Dot<float>(h, part)) / (mine * size + 1e-6f); if (score > best) { best = score; found = l; }
        }
        long place = start + found - from;
        if (best > (locked ? 0.25f : 0.15f))
        {
            misses = 0;
            // One odd match is no reason to start over.
            if (!locked || Math.Abs(place - offset) > 40 && Math.Abs(place - moved) < 8) { offset = place; Array.Clear(weights); Array.Clear(self); Array.Clear(cross); learned = 0; leak = 1; sure = false; locked = true; }
            moved = place;
        }
        else if (locked && best < 0.05f && ++misses > 6) { locked = false; misses = 0; }
    }
}

/// <summary>Lets sound through to the recognizer only while somebody speaks, with the
/// 300 ms before, so first syllables aren't lost. With a <see cref="SpeechSense"/> it only opens for
/// a voice, however loud something else is, and hands on 200 ms more, as being sure takes longer.</summary>
public sealed class VoiceActivityGate(int preRoll = 15, int hangover = 26, SpeechSense? sense = null)
{
    bool open; readonly Queue<short[]> before = new(); int onset, left, measured; double noise;
    public void Reset() { open = false; before.Clear(); onset = left = 0; sense?.Reset(); }
    /// <summary>Whether what came in last may be a voice. Always true without a sense.</summary>
    public bool Voice => sense is null || (open ? sense.GoesOn : sense.Starts);

    /// <summary>What to hand on, which is nothing during silence, and whether this frame is speech.</summary>
    public (List<short[]> Pass, bool Speech) Process(short[] pcm, EchoCanceller.Result echo, bool force)
    {
        long sum = 0; int peak = 0, crossings = 0; bool sign = pcm[0] >= 0;
        foreach (var s in pcm) { int m = Math.Abs((int)s); sum += m; peak = Math.Max(peak, m); if (s >= 0 != sign) { crossings++; sign = !sign; } }
        double mean = (double)sum / pcm.Length, zcr = (double)crossings / pcm.Length;
        bool onlyEcho = echo.Active && !echo.DoubleTalk;
        // The room's own noise: down fast, up slowly, and never up while somebody speaks.
        if (measured < 20) { measured++; noise += (mean - noise) / measured; }
        else if (!open && !onlyEcho) noise = mean < noise ? noise * 0.82 + mean * 0.18 : Math.Min(noise * 1.003, mean);
        else if (mean < noise) noise = noise * 0.85 + mean * 0.15;
        double peakGate = Math.Clamp(noise * 2.2, 130, 4_200);
        bool speech = echo.Active ? echo.DoubleTalk : mean > Math.Clamp(noise * 1.18, 26, 1_350) && peak > peakGate && zcr is >= 0.008 and <= 0.65, sure = false;
        if (sense is not null) { sense.Hear(pcm); sure = sense.Starts; if (!(open ? sense.GoesOn : sure)) speech = force = false; }

        if (open)
        {
            if (speech || force) { left = hangover; return ([pcm], speech); }
            // What was let in just before a reply mustn't let the reply in.
            if (left-- > 0) return ([echo.Learning ? new short[pcm.Length] : pcm], false);
            open = false; onset = 0;
        }
        else if (speech || force)
        {
            if (++onset >= 2 || sure || peak > peakGate * 1.35 || echo.DoubleTalk || force)
            {
                open = true; onset = 0; left = hangover;
                var batch = before.Append(pcm).ToList(); before.Clear();
                return (batch, speech);
            }
        }
        else onset = 0;
        if (before.Count >= preRoll + (sense is null ? 0 : 10)) before.Dequeue();
        before.Enqueue(pcm);
        return ([], false);
    }
}

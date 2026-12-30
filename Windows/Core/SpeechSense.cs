using System.Numerics.Tensors;
using System.Runtime.InteropServices;
namespace Kestrel;

/// <summary>Tells a voice from other sounds. A click, a hum or an empty room can be as loud as a word,
/// and a recognizer that is given one writes "no" or "yeah". This is Silero VAD 6 for 16 kHz (MIT, see
/// NOTICE), worked out here 32 ms at a time. SpeechSense.bin has its numbers as 32-bit floats, in the
/// order they are read below. The same as SpeechSense.swift.</summary>
public sealed class SpeechSense
{
    const int Count = 309_633, Window = 512;
    sealed record Layer(float[] Weight, float[] Bias, int Inputs, int Outputs, int Stride);
    sealed class Net
    {
        public readonly float[] Basis, FromInput, FromState, GateBias, Last; public readonly Layer[] Layers; public readonly float LastBias;
        public Net(float[] all)
        {
            int at = 0; float[] next(int size) => all[at..(at += size)];
            Basis = next(258 * 256);
            Layers = [.. new[] { (129, 128, 1), (128, 64, 2), (64, 64, 2), (64, 128, 1) }.Select(l => new Layer(next(l.Item2 * l.Item1 * 3), next(l.Item2), l.Item1, l.Item2, l.Item3))];
            FromInput = next(512 * 128); FromState = next(512 * 128); GateBias = next(512); TensorPrimitives.Add(GateBias, next(512), GateBias); Last = next(128); LastBias = next(1)[0];
        }
    }
    static readonly Lazy<Net?> shared = new(() =>
    {
        using var file = typeof(SpeechSense).Assembly.GetManifestResourceStream("SpeechSense.bin"); if (file is null || file.Length != Count * 4) return null;
        var all = new float[Count]; file.ReadExactly(MemoryMarshal.AsBytes(all.AsSpan())); return new(all);
    });
    readonly Net net; readonly float[] before = new float[64], state = new float[128], cell = new float[128]; readonly List<float> waiting = []; readonly List<float> chances = [];
    SpeechSense(Net net) => this.net = net;
    /// <summary>Null when its numbers aren't there. The gate then goes by loudness alone.</summary>
    public static SpeechSense? Load() => shared.Value is { } net ? new(net) : null;

    /// <summary>Three of the last six answers, so about a tenth of a second of voice.</summary>
    public bool Starts => chances.Count(c => c > 0.5f) >= 3;
    /// <summary>Easier to meet, or soft ends of words would be lost.</summary>
    public bool GoesOn => chances.TakeLast(2).Any(c => c > 0.35f);
    public void Reset() { Array.Clear(before); Array.Clear(state); Array.Clear(cell); waiting.Clear(); chances.Clear(); }
    public void Hear(short[] pcm)
    {
        foreach (var s in pcm) waiting.Add(s / 32768f);
        while (waiting.Count >= Window) { if (chances.Count == 6) chances.RemoveAt(0); chances.Add(Chance(CollectionsMarshal.AsSpan(waiting)[..Window])); waiting.RemoveRange(0, Window); }
    }

    /// <summary>How likely the next 512 samples are to have a voice in them.</summary>
    public float Chance(ReadOnlySpan<float> sound)
    {
        var input = new float[640]; before.CopyTo(input, 0); sound.CopyTo(input.AsSpan(64)); Array.Copy(input, 512, before, 0, 64);
        // Mirrored at the end, without the last sample itself.
        for (int i = 0; i < 64; i++) input[576 + i] = input[574 - i];
        // Four spectra of 129 bands.
        var values = new float[129 * 4]; int length = 4;
        for (int t = 0; t < 4; t++)
            for (int band = 0; band < 129; band++)
            {
                var part = input.AsSpan(t * 128, 256); float a = TensorPrimitives.Dot(net.Basis.AsSpan(band * 256, 256), part), b = TensorPrimitives.Dot(net.Basis.AsSpan((band + 129) * 256, 256), part);
                values[band * 4 + t] = MathF.Sqrt(a * a + b * b);
            }
        foreach (var layer in net.Layers)
        {
            int steps = (length - 1) / layer.Stride + 1, size = layer.Inputs * 3; var made = new float[layer.Outputs * steps]; var patch = new float[size];
            for (int step = 0; step < steps; step++)
            {
                for (int i = 0; i < layer.Inputs; i++) for (int k = 0; k < 3; k++) { int t = step * layer.Stride + k - 1; patch[i * 3 + k] = t >= 0 && t < length ? values[i * length + t] : 0; }
                for (int o = 0; o < layer.Outputs; o++) made[o * steps + step] = MathF.Max(0, TensorPrimitives.Dot(layer.Weight.AsSpan(o * size, size), patch) + layer.Bias[o]);
            }
            values = made; length = steps;
        }
        // One LSTM step. Its gates come as input, forget, new, output.
        var gates = new float[512]; for (int i = 0; i < 512; i++) gates[i] = net.GateBias[i] + TensorPrimitives.Dot(net.FromInput.AsSpan(i * 128, 128), values) + TensorPrimitives.Dot(net.FromState.AsSpan(i * 128, 128), state);
        static float open(float x) => 1 / (1 + MathF.Exp(-x)); float sum = net.LastBias;
        for (int i = 0; i < 128; i++) { cell[i] = open(gates[128 + i]) * cell[i] + open(gates[i]) * MathF.Tanh(gates[256 + i]); state[i] = open(gates[384 + i]) * MathF.Tanh(cell[i]); sum += MathF.Max(0, state[i]) * net.Last[i]; }
        return open(sum);
    }
}

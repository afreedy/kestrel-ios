using Kestrel;
using Xunit;

public class EchoTests
{
    /// <summary>A voice through a speaker and a rumbling room: how loud what's left is, and whether it was taken for the owner.</summary>
    static (double Heard, double Left, int Owner) Run(bool owner)
    {
        var random = new Random(4); const int rate = 16_000, delay = 3_300; int length = rate * 6;
        double Noise() => random.NextDouble() * 2 - 1;
        float[] Voice(double pitch) { var v = new float[length]; double a = 0, b = 0; for (int i = 0; i < length; i++) { double on = Math.Max(0, Math.Sin(i * 2 * Math.PI * 3 / rate)); a = a * 0.7 + Noise() * 0.3; b = Math.Sin(i * 2 * Math.PI * pitch / rate); v[i] = (float)((a + b * 0.3) * on * 0.3); } return v; }
        var played = Voice(180); var mine = Voice(240); var echo = new EchoCanceller(); var rumble = new Rumble(); double heard = 0, left = 0; int counted = 0;
        for (int f = 0; f + 320 <= length; f += 320)
        {
            double now = f / (double)rate; echo.Push(played.AsSpan(f, 320), rate, now); var mic = new float[320];
            for (int i = 0; i < 320; i++)
            {
                int at = f + i; float P(int back) => at - delay - back < 0 ? 0 : played[at - delay - back];
                mic[i] = P(0) * 0.5f - P(9) * 0.25f + P(60) * 0.1f + (float)(0.3 * Math.Sin(at * 2 * Math.PI * 45 / rate) + Noise() * 0.004) + (owner && f > rate * 4 ? mine[at] * 0.6f : 0);
            }
            rumble.Clean(mic); bool late = f > rate * 3; if (late) foreach (var x in mic) heard += x * x;
            var result = echo.Process(mic, now); if (late) foreach (var x in mic) left += x * x; if (result.DoubleTalk) counted++;
        }
        return (heard, left, counted);
    }
    [Fact] public void ItsOwnVoiceGoesAwayUnderARumble() { var (heard, left, owner) = Run(false); Assert.Equal(0, owner); Assert.True(left < heard / 50, $"{left} of {heard}"); }
    [Fact] public void ItsOwnerIsStillHeardOverIt() => Assert.True(Run(true).Owner > 20);
}

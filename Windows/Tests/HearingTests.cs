using Kestrel;
namespace Kestrel.Tests;

public class HearingTests
{
    [Theory] [InlineData("Open Lozada.", "Open Lazada.")] [InlineData("open X code", "open Xcode")] [InlineData("Turn on dark mode.", "Turn on dark mode.")] [InlineData("I took a note about the shop.", "I took a note about the shop.")] [InlineData("", "")]
    public void PutsNamesBack(string said, string right) => Assert.Equal(right, new NameRepair(["Lazada", "Xcode", "Shopee", "WhatsApp", "Notes"]).Fix(said));

    [Fact] public void TakesNamesInAnyScript()
    {
        var mixed = new NameRepair(["微信", "Pokémon GO", "Яндекс", "카카오톡", "Ghgh", "😀😀😀", "Lazada", "ß", "\ud800abc"]); Assert.Equal("Open Lazada.", mixed.Fix("Open Lozada.")); Assert.Equal("打开微信", mixed.Fix("打开微信"));
        var luck = new Random(1); string anything(int most) => string.Concat(Enumerable.Range(0, luck.Next(most)).Select(_ => luck.Next(5) == 0 ? ' ' : (char)luck.Next(1, new[] { 0x7F, 0x250, 0x3000, 0xFFFF }[luck.Next(4)])));
        for (int i = 0; i < 400; i++) { var odd = new NameRepair(Enumerable.Range(0, 20).Select(_ => anything(12))); for (int k = 0; k < 5; k++) odd.Fix("open " + anything(30)); }
    }

    sealed class Quick(string words) : IRecognizer { bool fed; public void Feed(float[] s) => fed = true; public string Text => fed ? words : ""; public string Finish() => Text; public void Reset() => fed = false; }
    sealed class Careful(Func<float[], string> write) : IRewriter { public int Times; public string Write(float[] s) { Times++; return write(s); } }

    /// <summary>A second of a voice, then quiet until the sentence is over.</summary>
    static Heard? Say(Hearing h, ref double now, double wait = 0)
    {
        for (int i = 0; i < 150; i++, now += 0.02)
        {
            var pcm = new short[320]; if (i < 50) for (int n = 0; n < 320; n++) pcm[n] = (short)(9000 * Math.Sin(2 * Math.PI * 180 * n / 16000) + 5000 * Math.Sin(2 * Math.PI * 900 * n / 16000));
            h.Step(pcm); if (wait > 0 && i > 50) Thread.Sleep(TimeSpan.FromSeconds(wait));
            while (h.Said.TryRead(out var heard)) if (heard.Final) return heard;
        }
        return null;
    }
    [Fact] public void TakesTheCarefulVersion()
    {
        // A busy build machine can take longer than the usual patience to start it.
        double now = 0; var better = new Careful(_ => "Open Lazada and find a lamp."); var h = new Hearing(new Quick("open lozada and find a lump"), () => now, () => better) { Names = new(["Lazada"]), Patience = TimeSpan.FromSeconds(30) };
        Assert.Equal("Open Lazada and find a lamp.", Say(h, ref now, 0.002)?.Text); Assert.Equal(1, better.Times);
    }
    [Fact] public void KeepsTheQuickVersionWhenTheOtherIsNoBetter()
    {
        foreach (var write in new Func<float[], string>[] { _ => "", _ => "lamp", _ => throw new InvalidOperationException() })
        {
            double now = 0; Assert.Equal("open the shop and find a lamp", Say(new(new Quick("open the shop and find a lamp"), () => now, () => new Careful(write)), ref now, 0.002)?.Text);
        }
        double later = 0; Assert.Equal("open the shop and find a lamp", Say(new(new Quick("open the shop and find a lamp"), () => later, () => null), ref later)?.Text);
    }
    [Fact] public void DoesNotWaitForASlowOne()
    {
        double now = 0; var h = new Hearing(new Quick("open the shop and find a lamp"), () => now, () => new Careful(_ => { Thread.Sleep(2000); return "too late for this sentence now"; })) { Patience = TimeSpan.FromMilliseconds(50) };
        Assert.Equal("open the shop and find a lamp", Say(h, ref now)?.Text);
    }
    [Fact] public void StopIsNotHeardTwice()
    {
        double now = 0; var better = new Careful(_ => "Shop."); Assert.Equal("stop", Say(new(new Quick("stop"), () => now, () => better), ref now)?.Text); Assert.Equal(0, better.Times);
    }
    /// <summary>The expected numbers come from Silero's own model, given the same sound.</summary>
    [Fact] public void TheSenseMatchesSilero()
    {
        var sense = SpeechSense.Load()!; float[] expected = [0.7742f, 0.8084f, 0.6163f, 0.3282f, 0.3087f, 0.3346f, 0.3055f, 0.6446f];
        var sound = Enumerable.Range(0, 4096).Select(i => { double t = i / 16000.0; return (float)(Enumerable.Range(1, 12).Sum(h => Math.Sin(2 * Math.PI * 130 * h * t) / h) * 0.1 * (0.6 + 0.4 * Math.Sin(2 * Math.PI * 4 * t))); }).ToArray();
        for (int n = 0; n < 8; n++) Assert.Equal(expected[n], sense.Chance(sound.AsSpan(n * 512, 512)), 0.01f);
    }
    [Fact] public void LoudNoiseIsNoVoice()
    {
        var luck = new Random(3); double now = 0; var h = new Hearing(new Quick("no"), () => now, null, SpeechSense.Load()); var heard = new List<Heard>();
        foreach (var fade in new[] { 0.01, 0.05, 1.0 })
            for (int i = 0; i < 150; i++, now += 0.02)
            {
                var pcm = new short[320]; if (i >= 50) for (int n = 0; n < 320; n++) pcm[n] = (short)((luck.NextDouble() * 2 - 1) * 9000 * Math.Exp(-((i - 50) * 320 + n) / 16000.0 / fade));
                h.Step(pcm); while (h.Said.TryRead(out var one)) heard.Add(one);
            }
        Assert.Empty(heard);
    }
    [Fact] public void NeedsLessQuietWhenSure()
    {
        var sure = new EarsEnd(); sure.Begin(0); sure.Sure = true; var unsure = new EarsEnd(); unsure.Begin(0);
        Assert.True(sure.Ends(5, 5, 5.45, "Open the shop.")); Assert.False(unsure.Ends(5, 5, 5.45, "Open the shop."));
    }
}

// Has the voices read requests and the speech model write them down again, through the same
// gate and endpointing a call uses.  Check <phonon folder> <speech folder>...
using System.Diagnostics;
using Kestrel;

string[] lines = ["Open Notepad and type hello world.", "What's the weather in Singapore tomorrow?", "Turn off Bluetooth.", "Search YouTube for lofi music and play the first one.", "Stop.", "Close this tab and go back to my email."];
using var phonon = new Phonon(args[0]);
if (args.Contains("--describe")) Console.WriteLine(phonon.Describe());
var clock = Stopwatch.StartNew();
phonon.Load("zoey"); Console.WriteLine($"voice ready {clock.ElapsedMilliseconds} ms");
var clips = new List<float[]>();
for (int n = 0; n < lines.Length; n++)
{
    clock.Restart(); double first = 0; var all = new List<float>();
    foreach (var piece in phonon.Speak(lines[n], Phonon.Speakers[n % 8].Id, default)) { if (first == 0) first = clock.Elapsed.TotalMilliseconds; all.AddRange(piece); }
    Console.WriteLine($"{Phonon.Speakers[n % 8].Name,-8} {all.Count / 24000.0:0.00} s of sound in {clock.ElapsedMilliseconds} ms, first after {first:0} ms");
    // Down to 16 kHz.
    clips.Add([.. Enumerable.Range(0, all.Count * 2 / 3).Select(i => { double at = i * 1.5; int a = (int)at; return all[a] + (all[Math.Min(all.Count - 1, a + 1)] - all[a]) * (float)(at - a); })]);
}
if (args.FirstOrDefault(a => a.StartsWith("--save=")) is { } save) Wav.Save(save[7..], clips);
foreach (var folder in args.Skip(1).Where(a => !a.StartsWith("--")))
{
    clock.Restart(); using var recognizer = new SherpaRecognizer(folder);
    Console.WriteLine($"\n{Path.GetFileName(folder)} ready {clock.ElapsedMilliseconds} ms");
    clock.Restart(); recognizer.Feed(clips.SelectMany(c => c).ToArray()); recognizer.Reset();
    Console.WriteLine($"{clock.Elapsed.TotalSeconds / (clips.Sum(c => c.Length) / 16000.0):0.000} of real time");
    foreach (var clip in clips) { recognizer.Feed(clip); Console.WriteLine("  whole: " + recognizer.Finish()); recognizer.Reset(); }
    double now = 0, spoke = 0; var hearing = new Hearing(recognizer, () => now, null, SpeechSense.Load());
    void play(float[] clip, bool quiet)
    {
        for (int at = 0; at + 320 <= clip.Length; at += 320)
        {
            var part = clip[at..(at + 320)]; now += 0.02;
            if (!quiet && part.Max(MathF.Abs) > 0.02f) spoke = now;
            hearing.Step(Array.ConvertAll(part, f => (short)Math.Clamp(f * 32767 + Random.Shared.Next(-8, 9), -32768, 32767)));
            while (hearing.Said.TryRead(out var h)) if (h.Final || args.Contains("--all")) Console.WriteLine($"  {now,6:0.00}  {(now - spoke) * 1000,5:0} ms after{(h.Final ? " FINAL" : h.Pause ? " pause" : "")}: {h.Text}");
        }
    }
    play(new float[16000], true);
    foreach (var clip in clips) { play(clip, false); play(new float[24000], true); }
}

static class Wav
{
    public static void Save(string file, List<float[]> clips)
    {
        var all = clips.SelectMany(c => c.Concat(new float[8000])).ToArray(); using var w = new BinaryWriter(File.Create(file));
        w.Write("RIFF"u8); w.Write(36 + all.Length * 2); w.Write("WAVEfmt "u8); w.Write(16); w.Write((short)1); w.Write((short)1); w.Write(16000); w.Write(32000); w.Write((short)2); w.Write((short)16); w.Write("data"u8); w.Write(all.Length * 2);
        foreach (var f in all) w.Write((short)Math.Clamp(f * 32767, -32768, 32767));
    }
}

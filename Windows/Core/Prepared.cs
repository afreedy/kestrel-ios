using System.Security.Cryptography;
using Microsoft.ML.OnnxRuntime;
namespace Kestrel;

/// <summary>The recognizer opens its big file twice and works out the same shortcuts each time, which takes
/// seconds. A copy with the shortcuts already in it is made once and used from then on.</summary>
public static class Prepared
{
    const string Big = "encoder.onnx";
    /// <summary>Another version of the runtime makes its own.</summary>
    static string Place(string folder) => Path.Combine(folder, "Prepared-" + typeof(InferenceSession).Assembly.GetName().Version);
    /// <summary>Which file it was made from, and exactly what was made.</summary>
    static string Stamp(string folder, string place) { using var made = File.OpenRead(Path.Combine(place, Big)); return $"{new FileInfo(Path.Combine(folder, Big)).Length} {Convert.ToHexStringLower(SHA256.HashData(made))}"; }

    public static SherpaRecognizer Recognizer(string folder, Action<string>? note = null)
    {
        var place = Place(folder);
        if (Good(folder, place))
            // The library says nothing about a file it can't read. It only fails once it is given sound.
            try { var quick = new SherpaRecognizer(folder, Path.Combine(place, Big)); quick.Feed(new float[8_000]); quick.Reset(); return quick; } catch (Exception e) { note?.Invoke("prepared hearing: " + e.Message); Drop(place); }
        var plain = new SherpaRecognizer(folder);
        _ = Task.Run(() => { try { Make(folder); } catch (Exception e) when (e is OnnxRuntimeException or IOException or UnauthorizedAccessException) { note?.Invoke("prepared hearing: " + e.Message); } });
        return plain;
    }
    /// <summary>The stamp is written last, so half a copy or a damaged one is never used.</summary>
    static bool Good(string folder, string place)
    {
        try { return File.ReadAllText(Path.Combine(place, "made")) == Stamp(folder, place); } catch (Exception e) when (e is IOException or UnauthorizedAccessException) { return false; }
    }
    public static void Make(string folder)
    {
        var place = Place(folder); if (Good(folder, place)) return;
        foreach (var old in Directory.GetDirectories(folder, "Prepared-*")) Drop(old);
        Directory.CreateDirectory(place); var fresh = Path.Combine(place, Big);
        // Anything beyond this would only suit the processor it was made on.
        using (var options = new SessionOptions { GraphOptimizationLevel = GraphOptimizationLevel.ORT_ENABLE_EXTENDED, IntraOpNumThreads = 1, OptimizedModelFilePath = fresh })
        using (new InferenceSession(Path.Combine(folder, Big), options)) { }
        File.WriteAllText(Path.Combine(place, "made"), Stamp(folder, place));
    }
    static void Drop(string place) { try { Directory.Delete(place, true); } catch (Exception e) when (e is IOException or UnauthorizedAccessException) { } }
}

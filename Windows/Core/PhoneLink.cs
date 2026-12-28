using System.Diagnostics;
using System.Text;
using System.Text.Json;
namespace Kestrel;

/// <summary>Lets an iPhone or iPad plan with the AI signed in on this PC, through Bridge/mac.mjs.
/// It runs while this is on, is started again if it stops, and ends with Kestrel.</summary>
public sealed class PhoneLink(string script, Func<string?> node) : IDisposable
{
    public enum State { Off, Starting, On, Failed }
    /// <summary>The link holds the key to the bridge. It belongs on the owner's screen and clipboard only, never in a log.</summary>
    public sealed record Shown(State State, string? Link = null, string? Tag = null, int Port = 0, string? Trouble = null);

    readonly Lock gate = new(); CancellationTokenSource? running;
    public Shown Now { get; private set; } = new(State.Off);
    /// <summary>Comes from any thread.</summary>
    public event Action? Changed;
    public IReadOnlyDictionary<string, string> Environment { get; init; } = new Dictionary<string, string>();
    public TimeSpan Again { get; init; } = TimeSpan.FromSeconds(5);

    public void Set(bool on)
    {
        CancellationTokenSource? mine = null;
        lock (gate)
        {
            if (on == running is not null) return;
            if (on) mine = running = new(); else { running!.Cancel(); running = null; }
        }
        if (mine is null) { Say(new(State.Off), null); return; }
        Say(new(State.Starting), mine); _ = Task.Run(() => Keep(mine));
    }
    void Say(Shown now, CancellationTokenSource? from) { lock (gate) { if (from != running || Now == now) return; Now = now; } Changed?.Invoke(); }

    async Task Keep(CancellationTokenSource mine)
    {
        while (!mine.IsCancellationRequested)
        {
            string code; try { code = await Run(mine); } catch (Exception e) when (e is IOException or InvalidOperationException or System.ComponentModel.Win32Exception) { code = "service"; }
            if (mine.IsCancellationRequested) return;
            Say(new(State.Failed, Trouble: Told(code)), mine);
            try { await Task.Delay(Again, mine.Token); } catch (OperationCanceledException) { return; }
        }
    }
    async Task<string> Run(CancellationTokenSource mine)
    {
        if (!File.Exists(script)) return "bridge";
        if (node() is not { } runner) return "node";
        var start = new ProcessStartInfo(runner)
        {
            RedirectStandardInput = true, RedirectStandardOutput = true, RedirectStandardError = true, UseShellExecute = false, CreateNoWindow = true,
            StandardOutputEncoding = Encoding.UTF8, WorkingDirectory = Path.GetDirectoryName(script)!,
        };
        start.ArgumentList.Add(script); start.ArgumentList.Add("--app"); start.Environment["KESTREL_FOR"] = "phone";
        foreach (var (name, value) in Environment) start.Environment[name] = value;
        using var process = Process.Start(start)!; process.ErrorDataReceived += (_, _) => { }; process.BeginErrorReadLine();
        // It ends itself and what it started once its input closes.
        using var stop = mine.Token.Register(() => { try { process.StandardInput.Close(); } catch (Exception e) when (e is IOException or InvalidOperationException) { } });
        var code = "service";
        while (await process.StandardOutput.ReadLineAsync() is { } line)
        {
            try
            {
                using var said = JsonDocument.Parse(line); var all = said.RootElement;
                if (all.TryGetProperty("error", out var error)) code = error.GetString() ?? code;
                else if (all.TryGetProperty("link", out var link)) Say(new(State.On, link.GetString(), all.GetProperty("tag").GetString(), all.GetProperty("port").GetInt32()), mine);
            }
            catch (Exception e) when (e is JsonException or InvalidOperationException or KeyNotFoundException) { }
        }
        return code;
    }
    static string Told(string code) => code switch
    {
        "node" => "Kestrel needs Node.js for this. Install it from nodejs.org.",
        "bridge" => "Part of Kestrel is missing. Install it again.",
        "network" => "Connect this PC to Wi-Fi first.",
        "port" => "Another app is using the connection Kestrel needs. Trying again…",
        _ => "The connection stopped. Trying again…",
    };
    public void Dispose() => Set(false);
}

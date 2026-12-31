using System.Diagnostics;
using System.Text;
using System.Text.Json;
namespace Kestrel;

/// <summary>Lets an iPhone or iPad plan with the AI signed in on this PC, through Bridge/mac.mjs.
/// It runs while this is on, is started again if it stops, and ends with Kestrel.</summary>
public sealed class PhoneLink(string script, Func<string?> node) : IDisposable
{
    public enum State { Off, Starting, On, Failed }
    public sealed record Device(string Id, string Name);
    /// <summary>Whether paired devices reach this PC from any network. State is what Bridge/away.mjs says, Url a page the owner has to open for it.</summary>
    public sealed record AwayNow(bool On, string State, string? Url = null, bool Fixed = false);
    /// <summary>Link is there while a code can be used: once, for a few minutes. It lets a device in, so it belongs
    /// on the owner's screen and clipboard only, never in a log.</summary>
    public sealed record Shown(State State, string? Link = null, string? Tag = null, int Port = 0, string? Trouble = null, IReadOnlyList<Device>? Devices = null, AwayNow? Away = null);

    readonly Lock gate = new(); CancellationTokenSource? running; StreamWriter? orders;
    public Shown Now { get; private set; } = new(State.Off);
    /// <summary>Comes from any thread.</summary>
    public event Action? Changed;
    public IReadOnlyDictionary<string, string> Environment { get; init; } = new Dictionary<string, string>();
    /// <summary>When something was last planned for a phone.</summary>
    public DateTime Used { get; private set; }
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
    /// <summary>Asks for a code. It comes as Now.Link.</summary>
    public void Code() => Order("{\"do\":\"code\"}");
    /// <summary>That device can't ask this PC any more. The others can.</summary>
    public void Remove(string id) => Order(JsonSerializer.Serialize(new { @do = "remove", id }));
    /// <summary>Gives this PC an internet address, or takes it away.</summary>
    public void Away(bool on) => Order(on ? "{\"do\":\"away\",\"on\":true}" : "{\"do\":\"away\",\"on\":false}");
    void Order(string line) { lock (gate) try { orders?.WriteLine(line); orders?.Flush(); } catch (Exception e) when (e is IOException or InvalidOperationException) { } }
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
        foreach (var flag in Brain.Lean) start.ArgumentList.Add(flag);
        start.ArgumentList.Add(script); start.ArgumentList.Add("--app"); start.Environment["KESTREL_FOR"] = "phone";
        foreach (var (name, value) in Environment) start.Environment[name] = value;
        using var process = Process.Start(start)!; process.ErrorDataReceived += (_, _) => { }; process.BeginErrorReadLine();
        lock (gate) if (running == mine) orders = process.StandardInput;
        // It ends itself and what it started once its input closes.
        using var stop = mine.Token.Register(() => { lock (gate) if (orders == process.StandardInput) orders = null; try { process.StandardInput.Close(); } catch (Exception e) when (e is IOException or InvalidOperationException) { } });
        var code = "service";
        while (await process.StandardOutput.ReadLineAsync() is { } line)
        {
            try
            {
                using var said = JsonDocument.Parse(line); var all = said.RootElement;
                if (all.TryGetProperty("error", out var error)) code = error.GetString() ?? code;
                else if (all.TryGetProperty("ready", out _)) Say(new(State.On, null, all.GetProperty("tag").GetString(), all.GetProperty("port").GetInt32()), mine);
                else if (all.TryGetProperty("used", out _)) Used = DateTime.UtcNow;
                else if (all.TryGetProperty("link", out var link)) Say(Now with { Link = link.GetString(), Trouble = null }, mine);
                // Whoever just came in used the code up.
                else if (all.TryGetProperty("devices", out var list)) Say(Now with { Link = null, Devices = [.. list.EnumerateArray().Select(d => new Device(d.GetProperty("id").GetString()!, d.GetProperty("name").GetString()!))] }, mine);
                else if (all.TryGetProperty("away", out var away)) Say(Now with { Away = new(away.GetProperty("on").GetBoolean(), away.GetProperty("state").GetString()!, away.TryGetProperty("url", out var page) ? page.GetString() : null, away.TryGetProperty("fixed", out var set) && set.GetBoolean()) }, mine);
                else if (all.TryGetProperty("trouble", out var trouble)) Say(Now with { Trouble = trouble.GetString() == "network" ? Told("network") : "The code couldn’t be made. Try again." }, mine);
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

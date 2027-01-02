using System.Diagnostics;
using System.Runtime.CompilerServices;
using System.Text;
using System.Text.Encodings.Web;
using System.Text.Json;
using System.Text.Json.Nodes;
using System.Threading.Channels;
namespace Kestrel;

/// <summary>A question to a model with all that was said before it in this call.</summary>
public sealed record ModelTurn(string Rules, IReadOnlyList<ModelTurn.Message> Messages, string? Session = null, bool Harder = false)
{
    public sealed record Message(bool Owner, string Text, byte[]? Image = null);

    /// <summary>Drops a block of old turns once there are more than 60, so that the start stays
    /// the same for a while and is read from the cache. The request itself always stays.</summary>
    public static List<Message> Shortened(List<Message> all, Message? request)
    {
        if (all.Count <= 60) return all;
        var rest = all.TakeLast(40).SkipWhile(m => !m.Owner).ToList();
        if (rest.Count % 2 == 1 && rest.Count > 2) rest = [.. rest.Skip(1).SkipWhile(m => !m.Owner)];
        return request is null || rest.Contains(request) ? rest : [request, new(false, """{"do":"look"}"""), .. rest];
    }
}

public sealed record ModelChoice(string Id, string Name, string Maker, IReadOnlyList<string> Efforts, bool Fast = false)
{
    public static string Level(string effort) => effort switch { "" => "Default", "xhigh" => "Extra high", _ => char.ToUpperInvariant(effort[0]) + effort[1..] };
    public static string Speed(bool fast) => fast ? "Fast" : "Normal";
}
public sealed record Account(string Maker, string Service, string Id, string Name, string Email, string Plan);

/// <summary>What the owner picked. Read again for every request, so a new choice counts from the next step.</summary>
public interface IChoices
{
    string Model { get; }
    /// <summary>Empty for the model's own.</summary>
    string Effort { get; }
    /// <summary>True to request the provider's fast / priority tier when supported.</summary>
    bool Fast => false;
    IReadOnlyDictionary<string, string> Accounts { get; }
}

/// <summary>Code is allowance, key, account, busy, model, service, slow, node or bridge.</summary>
public sealed class BrainFault(string code) : Exception(code)
{
    public string Code => Message;
    /// <summary>Asking again wouldn't help.</summary>
    public bool Fatal => Code is "allowance" or "key" or "account" or "model" or "slow" or "node" or "bridge";
}

/// <summary>Whether this PC shares skills with another computer, when it last did, and what is in the way.</summary>
public sealed record PeerState(bool Linked, long At, string Trouble);

public interface IBrain
{
    void NewSession();
    Task WarmAsync(string rules);
    IAsyncEnumerable<string> AskAsync(ModelTurn turn, CancellationToken stop);
    string Explain(Exception error);
    void Close();
    /// <summary>One exchange with the owner's shared memory, or null when there is none.</summary>
    Task<string?> MemoryAsync(string ask) => Task.FromResult<string?>(null);
    Task<string?> SkillsAsync(string ask) => Task.FromResult<string?>(null);
}

/// <summary>Plans with the Codex, Claude Code or Antigravity its owner is signed in to, through
/// Bridge/pc.mjs. It talks to that over its input and output, so no port is opened.</summary>
public sealed class Brain(IChoices choices, string script, Func<string?> node) : IBrain, IDisposable
{
    sealed record Link(Process Process, StreamWriter Input);
    readonly Lock gate = new();
    readonly Dictionary<long, Channel<JsonElement>> waiting = [];
    readonly SemaphoreSlim writing = new(1, 1);
    Link? link; long next; string session = Guid.NewGuid().ToString(); CancellationTokenSource? resting; bool calling, signing;
    /// <summary>A slow model may take this long for its first words, and this long between them.</summary>
    public TimeSpan Patience { get; init; } = TimeSpan.FromSeconds(75);
    /// <summary>The bridge stays for a while after a call, or after Settings asked it something, so the next one starts sooner.</summary>
    public TimeSpan Rest { get; init; } = TimeSpan.FromSeconds(90);

    static readonly JsonSerializerOptions compact = new() { Encoder = JavaScriptEncoder.UnsafeRelaxedJsonEscaping };

    public void NewSession() { lock (gate) { session = Guid.NewGuid().ToString(); calling = true; } }

    /// <summary>Node keeps less memory for itself this way, and plans just as fast.</summary>
    public static readonly string[] Lean = ["--max-semi-space-size=1", "--optimize-for-size"];

    Link Ensure()
    {
        lock (gate)
        {
            resting?.Cancel(); resting = null;
            if (link is { Process.HasExited: false }) return link;
            if (!File.Exists(script)) throw new BrainFault("bridge");
            var start = new ProcessStartInfo(node() ?? throw new BrainFault("node"))
            {
                RedirectStandardInput = true, RedirectStandardOutput = true, RedirectStandardError = true, UseShellExecute = false, CreateNoWindow = true,
                StandardInputEncoding = new UTF8Encoding(false), StandardOutputEncoding = Encoding.UTF8, WorkingDirectory = Path.GetDirectoryName(script)!,
            };
            foreach (var flag in Lean) start.ArgumentList.Add(flag);
            start.ArgumentList.Add(script);
            Process process;
            try { process = Process.Start(start)!; } catch (Exception e) when (e is System.ComponentModel.Win32Exception or InvalidOperationException) { throw new BrainFault("node"); }
            process.ErrorDataReceived += (_, _) => { };
            process.BeginErrorReadLine();
            var made = link = new Link(process, process.StandardInput);
            _ = Task.Run(() => Read(made));
            return made;
        }
    }
    async Task Read(Link from)
    {
        try
        {
            while (await from.Process.StandardOutput.ReadLineAsync() is { } line)
            {
                JsonElement said;
                try { using var doc = JsonDocument.Parse(line); said = doc.RootElement.Clone(); } catch (JsonException) { continue; }
                if (!said.TryGetProperty("id", out var id) || !id.TryGetInt64(out var n)) continue;
                lock (gate) if (waiting.TryGetValue(n, out var reader)) reader.Writer.TryWrite(said);
            }
        }
        catch (Exception e) when (e is IOException or ObjectDisposedException or InvalidOperationException) { }
        lock (gate)
        {
            if (link != from) return;
            link = null;
            foreach (var one in waiting.Values) one.Writer.TryComplete(new BrainFault("service"));
        }
    }
    async Task Send(Link to, JsonObject body)
    {
        await writing.WaitAsync();
        try { await to.Input.WriteLineAsync(body.ToJsonString(compact)); await to.Input.FlushAsync(); }
        catch (Exception e) when (e is IOException or ObjectDisposedException or InvalidOperationException) { throw new BrainFault("service"); }
        finally { writing.Release(); }
    }
    async IAsyncEnumerable<JsonElement> Request(JsonObject body, [EnumeratorCancellation] CancellationToken stop)
    {
        var to = Ensure(); var answers = Channel.CreateUnbounded<JsonElement>(); long id; bool over = false;
        lock (gate) { id = ++next; waiting[id] = answers; }
        body["id"] = id;
        if (choices.Accounts is { Count: > 0 } picked) body["accounts"] = new JsonObject(picked.Select(p => KeyValuePair.Create(p.Key, (JsonNode?)p.Value)));
        try
        {
            await Send(to, body);
            while (true)
            {
                JsonElement said;
                using (var late = CancellationTokenSource.CreateLinkedTokenSource(stop))
                {
                    late.CancelAfter(Patience);
                    try { said = await answers.Reader.ReadAsync(late.Token); }
                    catch (OperationCanceledException) when (!stop.IsCancellationRequested) { throw new BrainFault("slow"); }
                    catch (ChannelClosedException e) { throw e.InnerException as BrainFault ?? new BrainFault("service"); }
                }
                if (said.TryGetProperty("error", out var error)) { over = true; throw new BrainFault(error.GetString() ?? "service"); }
                if (said.TryGetProperty("done", out _)) { over = true; yield break; }
                yield return said;
            }
        }
        finally
        {
            lock (gate) { waiting.Remove(id); if (!calling && waiting.Count == 0) Settle(); }
            if (!over) _ = Task.Run(async () => { try { await Send(to, new JsonObject { ["id"] = id, ["kind"] = "cancel" }); } catch (BrainFault) { } });
        }
    }

    JsonObject About(string kind, string rules)
    {
        var body = new JsonObject { ["kind"] = kind, ["model"] = choices.Model, ["rules"] = rules };
        if (choices.Effort.Length > 0) body["effort"] = choices.Effort;
        if (choices.Fast) body["fast"] = true;
        return body;
    }
    public async Task WarmAsync(string rules)
    {
        try { await foreach (var _ in Request(About("warm", rules), default)) { } } catch (BrainFault) { }
    }
    public async IAsyncEnumerable<string> AskAsync(ModelTurn turn, [EnumeratorCancellation] CancellationToken stop)
    {
        var body = About("plan", turn.Rules); string mine;
        lock (gate) mine = turn.Session ?? session;
        body["session"] = mine;
        if (turn.Harder) body["harder"] = true;
        body["messages"] = new JsonArray([.. turn.Messages.Select(m =>
        {
            var one = new JsonObject { ["owner"] = m.Owner, ["text"] = m.Text };
            if (m.Image is not null) one["image"] = Convert.ToBase64String(m.Image);
            return (JsonNode)one;
        })]);
        bool any = false;
        await foreach (var said in Request(body, stop))
            if (said.TryGetProperty("text", out var text) && text.GetString() is { Length: > 0 } words) { any = true; yield return words; }
        if (!any) throw new BrainFault("service");
    }
    public Task<string?> MemoryAsync(string ask) => Text(new() { ["kind"] = "memory", ["text"] = ask });
    public Task<string?> SkillsAsync(string ask) => Text(new() { ["kind"] = "skills", ["text"] = ask });
    /// <summary>Joins the computer with the main copy of the skills, leaves it, or asks how that is going.</summary>
    public async Task<PeerState?> PeerAsync(string? link = null, bool off = false)
    {
        var body = new JsonObject { ["kind"] = "peer" };
        if (off) body["off"] = true; else if (link is not null) body["link"] = link;
        return await Text(body) is { } text ? System.Text.Json.JsonSerializer.Deserialize<PeerState>(text, Skill.Names) : null;
    }
    async Task<string?> Text(JsonObject body)
    {
        await foreach (var said in Request(body, default))
            if (said.TryGetProperty("text", out var text)) return text.GetString();
        return null;
    }
    public async Task<List<ModelChoice>> ModelsAsync()
    {
        var found = new List<ModelChoice>();
        await foreach (var said in Request(new JsonObject { ["kind"] = "models" }, default))
            if (said.TryGetProperty("choices", out var list))
                foreach (var one in list.EnumerateArray())
                    found.Add(new(Text(one, "id"), Text(one, "name"), Text(one, "maker"), one.TryGetProperty("efforts", out var e) ? [.. e.EnumerateArray().Select(x => x.GetString()!)] : [], one.TryGetProperty("fast", out var f) && f.ValueKind == JsonValueKind.True));
        return found;
    }
    public async Task<List<Account>> AccountsAsync()
    {
        var found = new List<Account>();
        await foreach (var said in Request(new JsonObject { ["kind"] = "accounts" }, default))
            if (said.TryGetProperty("accounts", out var list))
                foreach (var a in list.EnumerateArray()) found.Add(new(Text(a, "maker"), Text(a, "service"), Text(a, "id"), Text(a, "name"), Text(a, "email"), Text(a, "plan")));
        return found;
    }
    /// <summary>How a sign-in is going. Step is installing, browser, done, noinstall or nosignin.</summary>
    public sealed record SignIn(string Maker, string Step, string? Url = null);
    /// <summary>Starts signing in to a service, or says how that is going.</summary>
    public Task<SignIn?> SignInAsync(string? maker = null) => Sign(maker is null ? new() : new JsonObject { ["maker"] = maker });
    public Task<SignIn?> CancelSignInAsync() => Sign(new JsonObject { ["cancel"] = true });
    async Task<SignIn?> Sign(JsonObject body)
    {
        body["kind"] = "signin"; SignIn? now = null;
        await foreach (var said in Request(body, default))
            if (said.TryGetProperty("signin", out var one) && one.ValueKind == JsonValueKind.Object) now = new(Text(one, "maker"), Text(one, "step"), Text(one, "url") is { Length: > 0 } url ? url : null);
        lock (gate) signing = now?.Step is "installing" or "browser";
        return now;
    }
    public async Task SignOutAsync(Account account) { await foreach (var _ in Request(new JsonObject { ["kind"] = "signout", ["maker"] = account.Maker, ["account"] = account.Id }, default)) { } }
    static string Text(JsonElement of, string key) => of.TryGetProperty(key, out var v) && v.ValueKind == JsonValueKind.String ? v.GetString()! : "";

    public string Explain(Exception error) => Told(error);
    /// <summary>One plain sentence for everything that can go wrong. Never any of the internals.</summary>
    public static string Told(Exception error) => (error as BrainFault)?.Code switch
    {
        "node" => "Kestrel needs Node.js to reach your AI. Install it from nodejs.org, then start again.",
        "bridge" => "Part of Kestrel is missing. Install it again.",
        "allowance" => "Your AI allowance has run out for now.",
        "account" => "That AI account is signed out. Sign in again in Settings.",
        "key" => "You’re signed out of that AI. Sign in again in Settings, or pick another model there.",
        "model" => "That model isn’t available to you. Pick another one in Settings.",
        "busy" => "The AI service is busy right now. Try again in a moment.",
        "slow" => "The model took too long to answer, so I stopped.",
        _ => "The model couldn’t plan that right now.",
    };

    public void Close()
    {
        lock (gate) { calling = false; Settle(); }
    }
    void Settle()
    {
        resting?.Cancel(); var mine = resting = new CancellationTokenSource();
        _ = Task.Delay(Rest, mine.Token).ContinueWith(_ => { bool ask; lock (gate) { if (resting != mine || waiting.Count > 0) return; ask = signing && link is not null; if (!ask) End(); } if (ask) _ = StillSigning(); }, TaskContinuationOptions.OnlyOnRanToCompletion);
    }
    /// <summary>A sign-in goes on in the browser after its window here was closed. Asking how it is going begins another rest.</summary>
    async Task StillSigning() { try { await SignInAsync(); } catch (BrainFault) { lock (gate) signing = false; } }
    void End()
    {
        var old = link; link = null;
        // It ends itself and what it started once its input closes.
        try { old?.Input.Close(); } catch (IOException) { }
    }
    public void Dispose() { lock (gate) { resting?.Cancel(); End(); } }
}

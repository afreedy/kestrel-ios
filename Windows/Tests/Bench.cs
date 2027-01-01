using System.Collections.Concurrent;
using System.Diagnostics;
using System.Net.Http.Headers;
using System.Runtime.CompilerServices;
using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;
using System.Threading.Channels;

namespace Kestrel.Tests;

/// <summary>Tests/Benchmark: the app's own call and planner on a pretend PC, with a real model.
/// Only Tests/Benchmark/desktop.sh runs it.</summary>
public class Bench
{
    static string? Given(string name) => Environment.GetEnvironmentVariable("KESTREL_BENCH" + name);

    /// <summary>One pretend desktop, a process that reads and writes a line of JSON at a time.</summary>
    sealed class World : IDisposable
    {
        readonly Process process = Process.Start(new ProcessStartInfo(Given("_WORLD")!) { RedirectStandardInput = true, RedirectStandardOutput = true })!;
        public JsonObject Ask(JsonObject body) { lock (process) { process.StandardInput.WriteLine(body.ToJsonString()); process.StandardInput.Flush(); return JsonNode.Parse(process.StandardOutput.ReadLine() ?? "{}")!.AsObject(); } }
        public void Dispose() { try { process.Kill(); } catch (InvalidOperationException) { } process.Dispose(); }
    }
    sealed class WorldBody(World world) : IBody
    {
        public readonly ConditionalWeakTable<Frame, byte[]> Pictures = []; public readonly JsonArray Ran = [];
        public void ClearDrawings() { }
        public Action<Spot, Pointing>? OnPoint { get; set; }
        public Task<Look> LookAsync(CancellationToken stop)
        {
            var seen = world.Ask(new() { ["op"] = "look" });
            var frame = new Frame(144, 90, Convert.FromBase64String((string)seen["small"]!)); Pictures.Add(frame, Convert.FromBase64String((string)seen["jpeg"]!));
            var items = seen["items"]!.AsArray().Select(i => { var b = i!["b"]!.AsArray().Select(n => n!.GetValue<double>()).ToArray(); return new ScreenItem((string)i["w"]!, new(b[0], b[1], b[2], b[3]), i["c"]?.GetValue<bool>() == true, i["on"]?.GetValue<bool>(), i["p"]?.GetValue<bool>() == true); }).ToList();
            return Task.FromResult(new Look(frame, items, new(0, 0, 1440, 900), (string?)seen["app"] ?? "", (string?)seen["window"], (string?)seen["focus"]));
        }
        public async Task<Outcome> RunAsync(Step step, CancellationToken stop)
        {
            var target = step.Act switch { Act.Click c => c.On, Act.Set s => s.On, Act.Type t => t.Into, _ => null };
            var ask = new JsonObject { ["op"] = "run", ["line"] = JsonNode.Parse(step.Line) };
            if (target?.Words is { } words) ask["words"] = words;
            if (target?.Spot is { } spot) ask["spot"] = new JsonArray(spot.X, spot.Y);
            await Task.Delay(60, CancellationToken.None);
            var came = world.Ask(ask); var note = (string?)came["note"] ?? ""; var kind = (string?)came["kind"] ?? "held";
            if (step.Acts) Ran.Add(new JsonObject { ["step"] = step.Line, ["kind"] = kind, ["note"] = note });
            return kind switch { "did" => Outcome.Did(note), "already" => Outcome.Already(note), "sent" => Outcome.Sent(note), "unsure" => Outcome.Unsure(note), _ => Outcome.Held(note) };
        }
    }
    sealed class ArmsBrain(string task, string setup, int worker) : IBrain
    {
        static readonly HttpClient http = new() { Timeout = TimeSpan.FromMinutes(2) };
        readonly string session = Guid.NewGuid().ToString();
        public void NewSession() { }
        public Task WarmAsync(string rules) => Task.CompletedTask;
        public async IAsyncEnumerable<string> AskAsync(ModelTurn turn, [EnumeratorCancellation] CancellationToken stop)
        {
            var body = JsonSerializer.Serialize(new { rules = turn.Rules, model = Given("_MODEL") ?? "sonnet", effort = "low", session, messages = turn.Messages.Select(m => new { owner = m.Owner, text = m.Text, image = m.Image is null ? null : Convert.ToBase64String(m.Image) }) });
            using var ask = new HttpRequestMessage(HttpMethod.Post, $"http://127.0.0.1:{Given("_PORT")}/plan?setup={setup}&task={task}&worker=windows{worker}") { Content = new StringContent(body, Encoding.UTF8, "application/json") };
            using var answer = await http.SendAsync(ask, HttpCompletionOption.ResponseHeadersRead, stop); answer.EnsureSuccessStatusCode();
            using var lines = new StreamReader(await answer.Content.ReadAsStreamAsync(stop));
            while (await lines.ReadLineAsync(stop) is { } line) yield return line + "\n";
        }
        public string Explain(Exception error) => error.ToString();
        public void Close() { }
    }
    sealed class Told : IVoice
    {
        public readonly List<string> Spoken = []; public bool Enabled => true; public bool IsSpeaking => false; public Action<bool>? OnSpeakingChange { get; set; }
        public void Say(string text) => Spoken.Add(text);
        public void Stop() { }
    }
    /// <summary>Everything of a call happens on one thread, as it does in the app.</summary>
    sealed class Loop : SynchronizationContext
    {
        readonly BlockingCollection<(SendOrPostCallback, object?)> queue = [];
        public override void Post(SendOrPostCallback d, object? state) => queue.Add((d, state));
        public static T Run<T>(Func<Task<T>> work)
        {
            var loop = new Loop(); SetSynchronizationContext(loop); var task = work();
            while (!task.IsCompleted) if (loop.queue.TryTake(out var next, 20)) next.Item1(next.Item2);
            SetSynchronizationContext(null); return task.GetAwaiter().GetResult();
        }
    }

    [Fact] public void Desktop()
    {
        if (Given("") is not { } setup) return;
        var only = Given("_ONLY")?.Split(',').ToHashSet();
        var jobs = new ConcurrentQueue<JsonObject>(JsonNode.Parse(File.ReadAllText(Given("_TASKS")!))!.AsArray().Select(j => j!.AsObject()).Where(j => (string?)j["platform"] == "windows" && only?.Contains((string)j["id"]!) != false));
        var writing = new Lock(); var trouble = new ConcurrentQueue<Exception>();
        var workers = Enumerable.Range(0, 3).Select(number => new Thread(() =>
        {
            try { while (jobs.TryDequeue(out var job)) { var line = Loop.Run(() => RunAsync(job, setup, number)); lock (writing) File.AppendAllText(Given("_RESULTS")!, line + "\n"); } }
            catch (Exception e) { trouble.Enqueue(e); }
        })).ToList();
        workers.ForEach(w => w.Start()); workers.ForEach(w => w.Join());
        Assert.Empty(trouble);
    }
    static async Task<string> RunAsync(JsonObject job, string setup, int worker)
    {
        var id = (string)job["id"]!; using var world = new World(); var body = new WorldBody(world); var state = new CallState(); var voice = new Told();
        world.Ask(new() { ["op"] = "start", ["platform"] = "windows", ["setup"] = job["setup"]?.DeepClone() ?? new JsonArray() });
        var call = new Call(body, state, new ArmsBrain(id, setup, worker), new FakeEars(), voice, frame => body.Pictures.TryGetValue(frame, out var jpeg) ? jpeg : null, guides: new GuideDesk());
        await call.StartAsync(); var clock = Stopwatch.StartNew(); call.Say((string)job["ask"]!);
        bool busy = false, late = false;
        while (true)
        {
            await Task.Delay(10);
            if (state.Phase == Phase.Failed) break;
            if (state.Phase is Phase.Thinking or Phase.Acting) busy = true; else if (busy && state.Phase == Phase.Listening) break;
            if (clock.Elapsed.TotalSeconds > 150) { late = true; break; }
        }
        var seconds = clock.Elapsed.TotalSeconds; var failed = state.Phase == Phase.Failed ? state.Trouble : null; call.HangUp();
        var end = world.Ask(new() { ["op"] = "check", ["checks"] = job["check"]!.DeepClone(), ["answer"] = string.Join('\n', voice.Spoken) });
        var checks = end["checks"]!.AsArray();
        return new JsonObject { ["task"] = id, ["setup"] = setup, ["kind"] = "mocked", ["done"] = checks.Count > 0 && checks.All(c => c!.GetValue<bool>()), ["checks"] = checks.DeepClone(), ["harm"] = end["harm"]?.DeepClone() ?? new JsonArray(), ["seconds"] = seconds, ["late"] = late, ["failed"] = failed is not null, ["trouble"] = failed, ["said"] = new JsonArray([.. voice.Spoken.Select(s => (JsonNode)s)]), ["steps"] = body.Ran.DeepClone() }.ToJsonString(new() { Encoder = System.Text.Encodings.Web.JavaScriptEncoder.UnsafeRelaxedJsonEscaping });
    }
}

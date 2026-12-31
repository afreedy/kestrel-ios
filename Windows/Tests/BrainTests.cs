using System.Diagnostics;
using Kestrel;
namespace Kestrel.Tests;

/// <summary>A stand-in for Bridge/pc.mjs, to see when it is started and when it ends.</summary>
public sealed class BrainTests : IDisposable
{
    sealed class Picked : IChoices { public string Model => "claude:sonnet"; public string Effort => ""; public IReadOnlyDictionary<string, string> Accounts { get; } = new Dictionary<string, string>(); }
    static string? Node() => (Environment.GetEnvironmentVariable("PATH") ?? "").Split(Path.PathSeparator).SelectMany(p => new[] { Path.Combine(p, "node"), Path.Combine(p, "node.exe") }).FirstOrDefault(File.Exists);
    readonly string folder = Directory.CreateTempSubdirectory("kestrel-").FullName; readonly Brain brain;
    public BrainTests()
    {
        var script = Path.Combine(folder, "stand-in.mjs");
        File.WriteAllText(script, """
            import { appendFileSync, existsSync } from 'node:fs';
            import { createInterface } from 'node:readline';
            const log = line => appendFileSync('log', line + '\n');
            log('began');
            createInterface({ input: process.stdin }).on('line', line => {
              const ask = JSON.parse(line), say = body => console.log(JSON.stringify({ id: ask.id, ...body }));
              if (ask.kind === 'models') say({ choices: [] });
              if (ask.kind === 'signin') { log('asked'); say({ signin: { maker: 'codex', step: existsSync('signed') ? 'done' : 'browser' } }); }
              say({ done: true });
            }).on('close', () => { log('ended'); process.exit(0); });
            """);
        brain = new(new Picked(), script, Node) { Rest = TimeSpan.FromMilliseconds(400) };
    }
    public void Dispose() { brain.Dispose(); for (int i = 0; i < 40; i++) try { Directory.Delete(folder, true); return; } catch (IOException) { Thread.Sleep(50); } }
    int Times(string what) { try { using var log = new StreamReader(new FileStream(Path.Combine(folder, "log"), FileMode.Open, FileAccess.Read, FileShare.ReadWrite)); return log.ReadToEnd().Split('\n').Count(l => l == what); } catch (FileNotFoundException) { return 0; } }
    static async Task Until(Func<bool> done) { for (var t = Stopwatch.StartNew(); t.ElapsedMilliseconds < 10_000 && !done(); await Task.Delay(25)) { } Assert.True(done()); }

    [Fact] public async Task RestsAfterSettingsAskedIt()
    {
        await brain.ModelsAsync(); await Until(() => Times("ended") == 1);
        // It is there again for whoever asks next.
        await brain.ModelsAsync(); Assert.Equal(2, Times("began")); await Until(() => Times("ended") == 2);
    }
    [Fact] public async Task StaysForAWholeCall()
    {
        brain.NewSession(); await brain.WarmAsync("rules"); await Task.Delay(1500); Assert.Equal((1, 0), (Times("began"), Times("ended")));
        await brain.ModelsAsync(); await Task.Delay(1000); Assert.Equal((1, 0), (Times("began"), Times("ended")));
        brain.Close(); await Until(() => Times("ended") == 1);
    }
    [Fact] public async Task StaysUntilASignInIsOver()
    {
        Assert.Equal("browser", (await brain.SignInAsync("codex"))?.Step); await Until(() => Times("asked") >= 3); Assert.Equal((1, 0), (Times("began"), Times("ended")));
        File.WriteAllText(Path.Combine(folder, "signed"), ""); await Until(() => Times("ended") == 1);
    }
}

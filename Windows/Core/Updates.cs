using System.Diagnostics;
using System.IO.Compression;
using System.Net.Http;
using System.Security.Cryptography;
namespace Kestrel;

/// <summary>Keeps Kestrel up to date. It looks for a new release a few times a day, gets it, and starts again with it
/// once nobody is using Kestrel, or when its owner says so.</summary>
/// <param name="here">The folder Kestrel runs from.</param>
/// <param name="kept">A folder of its own for the script that swaps the two.</param>
/// <param name="build">The build that is running. 0 is one built from source, which stays as it is.</param>
public sealed class Updates(string here, string kept, int build, Uri? feed = null, string key = NewRelease.Key)
{
    public enum State { Resting, Checking, Newest, Offered, Getting, Ready, Stuck }
    public sealed record Shown(State State, string? Version = null, double Share = 0, string? Why = null);
    readonly string here = Path.TrimEndingDirectorySeparator(here); readonly Uri feed = feed ?? new(NewRelease.Feed); readonly SemaphoreSlim one = new(1, 1); NewRelease? offered;
    static readonly HttpClient web = new(new SocketsHttpHandler { PooledConnectionLifetime = TimeSpan.FromMinutes(5), ConnectTimeout = TimeSpan.FromSeconds(20) }) { Timeout = Timeout.InfiniteTimeSpan };
    public bool Possible => build > 0;
    public int Build => build;
    public Shown Now { get; private set; } = new(State.Resting);
    /// <summary>GitHub couldn't be reached, so it is worth trying again sooner.</summary>
    public bool Offline { get; private set; }
    /// <summary>Comes from any thread.</summary>
    public event Action? Changed;
    string Fresh => here + ".new";
    void Say(Shown now) { Now = now; Changed?.Invoke(); }

    /// <summary>Clears away what the last update left.</summary>
    public void Tidy() { foreach (var old in new[] { here + ".old", Fresh }) try { if (Directory.Exists(old)) Directory.Delete(old, true); } catch (Exception e) when (e is IOException or UnauthorizedAccessException) { } }

    /// <summary>Looks for a new release, and gets it when asked to.</summary>
    public async Task Check(bool get)
    {
        if (!Possible || Now.State == State.Ready || !one.Wait(0)) return;
        try
        {
            Say(new(State.Checking)); byte[] data;
            try { using var late = new CancellationTokenSource(TimeSpan.FromSeconds(20)); using var answer = await web.GetAsync(feed, late.Token); answer.EnsureSuccessStatusCode(); data = await answer.Content.ReadAsByteArrayAsync(late.Token); Offline = false; }
            catch (Exception e) when (e is HttpRequestException or OperationCanceledException or IOException) { Offline = true; Say(new(State.Stuck, Why: "Couldn’t look for updates. Check the internet connection.")); return; }
            if (NewRelease.Read(data, key) is not { } release) { Say(new(State.Stuck, Why: "The update didn’t come from Kestrel, so it wasn’t used.")); return; }
            if (release.Build <= build || release.Windows is null) { Say(new(State.Newest)); return; }
            offered = release; Say(new(State.Offered, release.Version)); if (get) await Get(release);
        }
        finally { one.Release(); }
    }
    /// <summary>Gets the one that was offered.</summary>
    public async Task Take() { if (offered is not { } it || !one.Wait(0)) return; try { await Get(it); } finally { one.Release(); } }

    async Task Get(NewRelease release)
    {
        var file = release.Windows!; var zip = Path.Combine(kept, "Kestrel-Windows.zip"); Say(new(State.Getting, release.Version));
        try
        {
            Directory.CreateDirectory(kept); Tidy();
            using (var answer = await web.GetAsync(file.Url, HttpCompletionOption.ResponseHeadersRead))
            {
                answer.EnsureSuccessStatusCode(); using var sum = IncrementalHash.CreateHash(HashAlgorithmName.SHA256); long done = 0; double told = 0; var buffer = new byte[1 << 17];
                await using (var from = await answer.Content.ReadAsStreamAsync()) await using (var to = System.IO.File.Create(zip))
                    while (true)
                    {
                        using var late = new CancellationTokenSource(TimeSpan.FromSeconds(60)); int n = await from.ReadAsync(buffer, late.Token); if (n == 0) break;
                        if ((done += n) > file.Size) throw new InvalidDataException();
                        sum.AppendData(buffer, 0, n); await to.WriteAsync(buffer.AsMemory(0, n));
                        if ((double)done / file.Size - told >= 0.01) { told = (double)done / file.Size; Say(new(State.Getting, release.Version, told)); }
                    }
                if (done != file.Size || Convert.ToHexStringLower(sum.GetHashAndReset()) != file.Sha256) throw new InvalidDataException();
            }
            await Task.Run(() => Unpack(zip)); Say(new(State.Ready, release.Version));
        }
        catch (InvalidDataException) { Tidy(); Say(new(State.Stuck, Why: "The download was damaged. Try again.")); }
        catch (UnauthorizedAccessException) { Tidy(); Say(new(State.Stuck, Why: "Kestrel can’t change the folder it is in. Install it again with Install.ps1.")); }
        catch (Exception e) when (e is HttpRequestException or OperationCanceledException or IOException) { Tidy(); Say(new(State.Stuck, Why: "The update couldn’t be downloaded. Try again.")); }
        finally { try { System.IO.File.Delete(zip); } catch (Exception e) when (e is IOException or UnauthorizedAccessException) { } }
    }
    /// <summary>Next to the folder it replaces, so that swapping them is only a new name for each.</summary>
    void Unpack(string zip)
    {
        var out_ = Fresh + ".part"; if (Directory.Exists(out_)) Directory.Delete(out_, true);
        ZipFile.ExtractToDirectory(zip, out_); var inside = Path.Combine(out_, "Kestrel-Windows");
        if (!System.IO.File.Exists(Path.Combine(inside, "Kestrel.exe"))) { Directory.Delete(out_, true); throw new InvalidDataException(); }
        Directory.Move(inside, Fresh); Directory.Delete(out_, true);
    }

    /// <summary>Starts the script that waits for Kestrel to close, swaps the folders and opens the new one. When this
    /// gives true, Kestrel has to close now. Open is a flag without its dashes: PowerShell takes those for its own.</summary>
    public async Task<bool> Swap(string? open, string shell, int process)
    {
        if (Now.State != State.Ready) return false;
        var script = Path.Combine(kept, "swap.ps1"); var began = Path.Combine(kept, "began");
        try
        {
            System.IO.File.Delete(began); System.IO.File.WriteAllText(script, Script);
            var start = new ProcessStartInfo(shell) { UseShellExecute = false, CreateNoWindow = true, WorkingDirectory = kept };
            foreach (var a in new[] { "-NoProfile", "-NonInteractive", "-ExecutionPolicy", "Bypass", "-File", script, $"{process}", here, began, open ?? "none" }) start.ArgumentList.Add(a);
            using var run = Process.Start(start)!;
            // Some PCs don't allow scripts. Kestrel must not close then, because nothing would open it again.
            for (int i = 0; i < 100 && !System.IO.File.Exists(began) && !run.HasExited; i++) await Task.Delay(100);
            if (System.IO.File.Exists(began)) return true;
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException or System.ComponentModel.Win32Exception) { }
        Say(new(State.Stuck, Why: "Windows didn’t let Kestrel update itself. Download the new version and run Install.ps1.")); return false;
    }
    /// <summary>If the new folder can't take its place, the old one comes back.</summary>
    const string Script = """
        param([int]$process, [string]$here, [string]$began, [string]$open)
        $ErrorActionPreference = 'Stop'
        Set-Content -LiteralPath $began -Value 1
        try { Wait-Process -Id $process -Timeout 30 } catch { }
        $inside = $here + [IO.Path]::DirectorySeparatorChar
        Get-Process -Name Kestrel, node, kestrel-away -ErrorAction SilentlyContinue | Where-Object { $_.Path -and $_.Path.StartsWith($inside, 'OrdinalIgnoreCase') } | Stop-Process -Force -ErrorAction SilentlyContinue
        $new = "$here.new"; $old = "$here.old"
        if (Test-Path -LiteralPath $old) { Remove-Item -LiteralPath $old -Recurse -Force -ErrorAction SilentlyContinue }
        for ($i = 0; $i -lt 60; $i++) { try { [IO.Directory]::Move($here, $old); break } catch { Start-Sleep -Milliseconds 250 } }
        if (Test-Path -LiteralPath $old) {
          for ($i = 0; $i -lt 20; $i++) { try { [IO.Directory]::Move($new, $here); break } catch { Start-Sleep -Milliseconds 250 } }
          if (-not (Test-Path -LiteralPath $here)) { [IO.Directory]::Move($old, $here) }
        }
        if ($open -ne 'none') { Start-Process -FilePath (Join-Path $here 'Kestrel.exe') -ArgumentList "--$open" -WorkingDirectory $here }
        """;
}

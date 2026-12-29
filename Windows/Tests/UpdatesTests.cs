using System.Diagnostics;
using System.IO.Compression;
using System.Net;
using System.Net.Sockets;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using Kestrel;
namespace Kestrel.Tests;

/// <summary>A release served on this computer and signed with a key made here.</summary>
public sealed class UpdatesTests : IDisposable
{
    readonly string folder = Directory.CreateTempSubdirectory("kestrel-update-").FullName; readonly ECDsa key = ECDsa.Create(ECCurve.NamedCurves.nistP256); readonly HttpListener web = new(); readonly string at;
    readonly Dictionary<string, byte[]> files = []; string Here => Path.Combine(folder, "Programs", "Kestrel"); string Public => Convert.ToBase64String(key.ExportSubjectPublicKeyInfo());
    public UpdatesTests()
    {
        using (var l = new TcpListener(IPAddress.Loopback, 0)) { l.Start(); at = $"http://127.0.0.1:{((IPEndPoint)l.LocalEndpoint).Port}/"; }
        web.Prefixes.Add(at); web.Start(); _ = Task.Run(Serve); Directory.CreateDirectory(Here); File.WriteAllText(Path.Combine(Here, "Kestrel.exe"), "old");
        using var made = new MemoryStream(); using (var zip = new ZipArchive(made, ZipArchiveMode.Create, true)) foreach (var (name, text) in new[] { ("Kestrel.exe", "#!/bin/sh\necho \"$@\" > \"$0.ran\"\n"), ("Bridge/pc.mjs", "new") }) { using var w = new StreamWriter(zip.CreateEntry("Kestrel-Windows/" + name).Open()); w.Write(text); }
        files["app.zip"] = made.ToArray(); Offer(60);
    }
    async Task Serve() { try { while (true) { var c = await web.GetContextAsync(); if (files.TryGetValue(c.Request.Url!.AbsolutePath[1..], out var f)) await c.Response.OutputStream.WriteAsync(f); else c.Response.StatusCode = 404; c.Response.Close(); } } catch (Exception e) when (e is HttpListenerException or ObjectDisposedException) { } }
    void Offer(int build, string? sum = null, ECDsa? by = null)
    {
        var zip = files["app.zip"]; var release = JsonSerializer.Serialize(new { build, version = "1.0 alpha 9", windows = new { url = at + "app.zip", sha256 = sum ?? Convert.ToHexStringLower(SHA256.HashData(zip)), size = zip.Length } });
        files["update.json"] = JsonSerializer.SerializeToUtf8Bytes(new { release, signature = (by ?? key).SignData(Encoding.UTF8.GetBytes(release), HashAlgorithmName.SHA256, DSASignatureFormat.Rfc3279DerSequence) });
    }
    Updates Make(int build = 57) => new(Here + Path.DirectorySeparatorChar, Path.Combine(folder, "kept"), build, new(at + "update.json"), Public);
    public void Dispose() { web.Close(); key.Dispose(); Directory.Delete(folder, true); }

    [Fact] public async Task GetsANewOneAndPutsItBesideTheOld()
    {
        var u = Make(); await u.Check(false); Assert.Equal(new(Updates.State.Offered, "1.0 alpha 9"), u.Now); Assert.False(Directory.Exists(Here + ".new"));
        await u.Take(); Assert.Equal(new(Updates.State.Ready, "1.0 alpha 9"), u.Now); Assert.Equal("new", File.ReadAllText(Path.Combine(Here + ".new", "Bridge", "pc.mjs"))); Assert.Equal("old", File.ReadAllText(Path.Combine(Here, "Kestrel.exe")));
    }
    [Fact] public async Task RefusesWhatIsOldForeignOrDamaged()
    {
        var u = Make(60); await u.Check(true); Assert.Equal(Updates.State.Newest, u.Now.State);
        var built = Make(0); await built.Check(true); Assert.Equal(Updates.State.Resting, built.Now.State);
        u = Make(); using (var other = ECDsa.Create(ECCurve.NamedCurves.nistP256)) Offer(60, by: other); await u.Check(true); Assert.Contains("didn’t come from Kestrel", u.Now.Why);
        Offer(60, new string('0', 64)); await u.Check(true); Assert.Contains("damaged", u.Now.Why); Assert.False(Directory.Exists(Here + ".new"));
        files.Remove("update.json"); await u.Check(true); Assert.Contains("internet", u.Now.Why); Assert.Equal("old", File.ReadAllText(Path.Combine(Here, "Kestrel.exe")));
    }
    [Fact] public async Task StaysOpenWhenScriptsAreNotAllowed()
    {
        var u = Make(); await u.Check(true); Assert.False(await u.Swap("idle", "/usr/bin/false", Environment.ProcessId)); Assert.Equal(Updates.State.Stuck, u.Now.State);
    }
    /// <summary>The script itself, where there is a PowerShell to run it. KESTREL_PWSH names one that isn't on the path.</summary>
    [Fact] public async Task SwapsTheFoldersOnceKestrelHasClosed()
    {
        var shell = Environment.GetEnvironmentVariable("KESTREL_PWSH") ?? (Environment.GetEnvironmentVariable("PATH") ?? "").Split(Path.PathSeparator).SelectMany(p => new[] { "pwsh", "powershell.exe" }.Select(n => Path.Combine(p, n))).FirstOrDefault(File.Exists);
        if (shell is null || OperatingSystem.IsWindows()) return;
        var u = Make(); await u.Check(true); File.SetUnixFileMode(Path.Combine(Here + ".new", "Kestrel.exe"), (UnixFileMode)0b111_101_101);
        using var kestrel = Process.Start("/bin/sleep", "30"); Assert.True(await u.Swap("idle", shell, kestrel.Id)); await Task.Delay(500);
        Assert.Equal("old", File.ReadAllText(Path.Combine(Here, "Kestrel.exe"))); kestrel.Kill(); kestrel.WaitForExit();
        for (int i = 0; i < 100 && !File.Exists(Path.Combine(Here, "Kestrel.exe.ran")); i++) await Task.Delay(100);
        Assert.Equal("--idle\n", File.ReadAllText(Path.Combine(Here, "Kestrel.exe.ran"))); Assert.Equal("new", File.ReadAllText(Path.Combine(Here, "Bridge", "pc.mjs"))); Assert.Equal("old", File.ReadAllText(Path.Combine(Here + ".old", "Kestrel.exe")));
        Make().Tidy(); Assert.False(Directory.Exists(Here + ".old"));
    }
}

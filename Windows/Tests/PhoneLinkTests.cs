using System.Net;
using System.Net.Sockets;
using Kestrel;
namespace Kestrel.Tests;

/// <summary>The real Bridge/mac.mjs on an unused port, with a key of its own.</summary>
public class PhoneLinkTests
{
    static string? Node() => (Environment.GetEnvironmentVariable("PATH") ?? "").Split(Path.PathSeparator).SelectMany(p => new[] { Path.Combine(p, "node"), Path.Combine(p, "node.exe") }).FirstOrDefault(File.Exists);
    static string Script() { var at = AppContext.BaseDirectory; while (!File.Exists(Path.Combine(at, "Bridge", "mac.mjs"))) at = Path.GetDirectoryName(at)!; return Path.Combine(at, "Bridge", "mac.mjs"); }
    static int Spare() { using var l = new TcpListener(IPAddress.Loopback, 0); l.Start(); return ((IPEndPoint)l.LocalEndpoint).Port; }
    static async Task Until(Func<bool> done) { for (int i = 0; i < 100 && !done(); i++) await Task.Delay(50); Assert.True(done()); }
    static bool Answers(int port) { try { using var c = new TcpClient(); c.Connect(IPAddress.Loopback, port); return true; } catch (SocketException) { return false; } }

    [Fact] public async Task RunsWhileItIsOn()
    {
        var folder = Directory.CreateTempSubdirectory("kestrel-").FullName; int port = Spare();
        try
        {
            using var phone = new PhoneLink(Script(), Node) { Environment = new Dictionary<string, string> { ["KESTREL_BRIDGE_FOLDER"] = folder, ["PORT"] = $"{port}", ["HOST_NAME"] = "10.0.0.9" } };
            phone.Set(true); await Until(() => phone.Now is { State: PhoneLink.State.On, Devices.Count: 0, Away: not null }); Assert.Null(phone.Now.Link); Assert.Equal(new(false, "off"), phone.Now.Away);
            phone.Code(); await Until(() => phone.Now.Link is not null); Assert.StartsWith($"mobiledive://mac?h=10.0.0.9&p={port}&k=", phone.Now.Link); Assert.Equal(16, phone.Now.Tag!.Length); Assert.True(Answers(port));
            phone.Set(false); Assert.Equal(new(PhoneLink.State.Off), phone.Now); await Until(() => !Answers(port));
        }
        finally { Directory.Delete(folder, true); }
    }
    /// <summary>A stand-in for kestrel-away, so nothing goes to Tailscale.</summary>
    [Fact] public async Task AsksTheOwnerToSignInAndThenHasAnAddress()
    {
        if (OperatingSystem.IsWindows()) return;
        var folder = Directory.CreateTempSubdirectory("kestrel-").FullName; var away = Path.Combine(folder, "stand-in"); var signed = Path.Combine(folder, "signed");
        File.WriteAllText(away, $"#!/bin/sh\necho '{{\"state\":\"signin\",\"url\":\"https://login.tailscale.com/a/1\"}}'\nwhile [ ! -e '{signed}' ]; do sleep 0.05; done\necho '{{\"state\":\"on\",\"name\":\"a.ts.net\"}}'\nread line\n"); File.SetUnixFileMode(away, UnixFileMode.UserRead | UnixFileMode.UserWrite | UnixFileMode.UserExecute);
        try
        {
            using var phone = new PhoneLink(Script(), Node) { Environment = new Dictionary<string, string> { ["KESTREL_BRIDGE_FOLDER"] = folder, ["PORT"] = $"{Spare()}", ["HOST_NAME"] = "10.0.0.9", ["KESTREL_AWAY_BIN"] = away } };
            phone.Set(true); await Until(() => phone.Now.Away is not null); phone.Away(true);
            await Until(() => phone.Now.Away is { On: true, State: "signin", Url: "https://login.tailscale.com/a/1" });
            File.WriteAllText(signed, ""); await Until(() => phone.Now.Away is { State: "on", Url: null });
            phone.Code(); await Until(() => phone.Now.Link is not null); Assert.EndsWith("&a=a.ts.net", phone.Now.Link);
            phone.Away(false); await Until(() => phone.Now.Away is { On: false, State: "off" });
        }
        finally { Directory.Delete(folder, true); }
    }
    [Fact] public async Task SaysWhatIsInTheWayAndTriesAgain()
    {
        string? node = null; var folder = Directory.CreateTempSubdirectory("kestrel-").FullName; using var taken = new TcpListener(IPAddress.IPv6Any, 0); taken.Server.DualMode = true; taken.Start();
        try
        {
            using var phone = new PhoneLink(Script(), () => node) { Again = TimeSpan.FromMilliseconds(100), Environment = new Dictionary<string, string> { ["KESTREL_BRIDGE_FOLDER"] = folder, ["PORT"] = $"{((IPEndPoint)taken.LocalEndpoint).Port}", ["HOST_NAME"] = "127.0.0.1" } };
            phone.Set(true); await Until(() => phone.Now.Trouble?.Contains("Node.js") == true);
            node = Node(); await Until(() => phone.Now.Trouble?.Contains("Another app") == true);
            taken.Stop(); await Until(() => phone.Now.State == PhoneLink.State.On);
        }
        finally { Directory.Delete(folder, true); }
    }
}

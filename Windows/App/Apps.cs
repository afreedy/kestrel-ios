using System.Diagnostics;
using System.IO;
namespace Kestrel;

/// <summary>Finds apps by the names people use and brings them to the front.</summary>
static class Apps
{
    static readonly uint self = (uint)Environment.ProcessId;
    static readonly Dictionary<string, string> names = new(StringComparer.OrdinalIgnoreCase);
    static List<(string Name, string Path)>? installed; static DateTime listed; static readonly Lock gate = new();
    static readonly Dictionary<string, string> also = new()
    {
        ["vs code"] = "visual studio code", ["vscode"] = "visual studio code", ["edge"] = "microsoft edge", ["chrome"] = "google chrome", ["explorer"] = "file explorer", ["files"] = "file explorer", ["windows explorer"] = "file explorer",
        ["finder"] = "file explorer", ["windows settings"] = "settings", ["system settings"] = "settings", ["cmd"] = "command prompt", ["ms paint"] = "paint", ["browser"] = "",
    };

    /// <summary>The window its owner works in. Kestrel's own never counts.</summary>
    public static nint Front()
    {
        nint front = Native.GetForegroundWindow();
        if (front != 0 && Native.ProcessOf(front) != self && !Native.IsIconic(front) && Native.ClassName(front) != "Shell_TrayWnd") return front;
        for (nint w = front != 0 ? front : Native.GetWindow(Native.GetForegroundWindow(), 0); w != 0; w = Native.GetWindow(w, 2))
            if (Native.ProcessOf(w) != self && Native.Shown(w) && !Native.IsIconic(w) && Native.Title(w).Length > 0 && ((long)Native.GetWindowLong(w, -20) & 0x80) == 0) return w;
        return Native.FindWindowW("Progman", null);
    }
    public static string NameOf(nint window)
    {
        var kind = Native.ClassName(window);
        if (kind is "Progman" or "WorkerW") return "Desktop";
        if (kind is "Shell_TrayWnd") return "Taskbar";
        if (Native.ExePath(Native.ProcessOf(window)) is not { } path) return Native.Title(window);
        var file = Path.GetFileNameWithoutExtension(path).ToLowerInvariant();
        // Store apps all run inside this one.
        if (file == "applicationframehost") return Native.Title(window);
        if (file is "searchhost" or "startmenuexperiencehost") return "Start menu";
        if (file == "explorer") return "File Explorer";
        lock (names)
        {
            if (names.TryGetValue(path, out var known)) return known;
            string? said = null;
            try { var v = FileVersionInfo.GetVersionInfo(path); said = v.FileDescription is { Length: > 0 } d ? d : v.ProductName; } catch (IOException) { }
            if (said?.EndsWith(".exe", StringComparison.OrdinalIgnoreCase) == true) said = said[..^4];
            return names[path] = said is { Length: > 0 and < 60 } ? said.Trim() : Path.GetFileNameWithoutExtension(path);
        }
    }
    public static List<nint> Windows()
    {
        var all = new List<nint>();
        Native.EnumWindows((w, _) => { if (Native.Shown(w) && Native.ProcessOf(w) != self && Native.Title(w).Length > 0 && ((long)Native.GetWindowLong(w, -20) & 0x80) == 0 && Native.ClassName(w) is not ("Progman" or "WorkerW" or "Shell_TrayWnd")) all.Add(w); return true; }, 0);
        return all;
    }

    /// <summary>The other apps with a window.</summary>
    public static List<string> OpenBesides(nint front)
    {
        var name = NameOf(front);
        return [.. Windows().Select(NameOf).Where(n => n.Length > 0 && n != name).Distinct().Take(15).Select(n => Step.Cut(n, 40))];
    }
    /// <summary>Titles of the same app's other windows.</summary>
    public static List<string> Siblings(nint window)
    {
        uint process = Native.ProcessOf(window); var path = Native.ExePath(process);
        if (path is null || path.EndsWith("ApplicationFrameHost.exe", StringComparison.OrdinalIgnoreCase)) return [];
        return [.. Windows().Where(w => w != window && (Native.ProcessOf(w) == process || Native.ExePath(Native.ProcessOf(w)) == path)).Select(Native.Title)];
    }

    public static bool Activate(nint window)
    {
        if (Native.IsIconic(window)) Native.ShowWindow(window, 9);
        if (Native.GetForegroundWindow() == window) return true;
        try { Input.Nudge(); } catch (Trouble) { }
        if (Native.SetForegroundWindow(window) && Native.GetForegroundWindow() == window) return true;
        uint other = Native.GetWindowThreadProcessId(Native.GetForegroundWindow(), out _), mine = Native.GetCurrentThreadId();
        Native.AttachThreadInput(mine, other, true);
        Native.BringWindowToTop(window); Native.SetForegroundWindow(window);
        Native.AttachThreadInput(mine, other, false);
        return Native.GetForegroundWindow() == window;
    }

    /// <summary>What the Start menu lists, with how to start each.</summary>
    static List<(string Name, string Path)> Installed()
    {
        lock (gate)
        {
            if (installed is not null && DateTime.UtcNow - listed < TimeSpan.FromMinutes(2)) return installed;
            var found = new List<(string, string)>();
            // The shell's objects want a thread of their own kind.
            var thread = new Thread(() =>
            {
                try
                {
                    dynamic shell = Activator.CreateInstance(Type.GetTypeFromProgID("Shell.Application")!)!;
                    foreach (dynamic item in shell.NameSpace("shell:AppsFolder").Items()) found.Add(((string)item.Name, (string)item.Path));
                }
                catch (Exception e) when (e is System.Runtime.InteropServices.COMException or Microsoft.CSharp.RuntimeBinder.RuntimeBinderException) { }
            });
            thread.SetApartmentState(ApartmentState.STA); thread.Start(); thread.Join(8000);
            listed = DateTime.UtcNow;
            return installed = found;
        }
    }
    /// <summary>What they are called, for hearing those names right.</summary>
    public static List<string> Names() => [.. Installed().Select(a => a.Name).Where(n => !n.Contains("uninstall", StringComparison.OrdinalIgnoreCase)).Distinct()];
    public static void Warm() => Task.Run(Installed);

    /// <summary>Lower is better. Null when it isn't the one.</summary>
    static int? Fit(string name, string wanted)
    {
        var plain = Finder.Plain(name);
        if (plain.Length == 0 || plain.Contains("uninstall")) return null;
        if (plain == wanted) return 0;
        if ($" {plain} ".Contains($" {wanted} ")) return 10 + plain.Length - wanted.Length;
        if (wanted.Length >= 4 && plain.Replace(" ", "") == wanted.Replace(" ", "")) return 1;
        return null;
    }
    static T? Best<T>(IEnumerable<T> all, Func<T, string> name, string wanted) where T : struct =>
        all.Select(x => (Item: x, Fit: Fit(name(x), wanted))).Where(x => x.Fit is not null).OrderBy(x => x.Fit).Select(x => (T?)x.Item).FirstOrDefault();

    public static async Task<Outcome> Open(string query, CancellationToken stop)
    {
        var wanted = Finder.Plain(query.EndsWith(".exe", StringComparison.OrdinalIgnoreCase) ? query[..^4] : query);
        if (wanted.EndsWith(" app")) wanted = wanted[..^4];
        if (also.TryGetValue(wanted, out var real)) wanted = real;
        if (wanted.Length == 0) wanted = Finder.Plain(BrowserName());
        if (Best(Windows(), NameOf, wanted) is { } open && Activate(open)) return Outcome.Did($"Opened {NameOf(open)}.");

        if (Windows().FirstOrDefault(w => Finder.Plain(Native.Title(w)) == wanted) is not 0 and var titled && Activate(titled)) return Outcome.Did($"Opened {Native.Title(titled)}.");

        var all = await Task.Run(Installed, stop);
        if (Best(all, a => a.Name, wanted) is not { } app)
        {
            if (Best(Windows(), Native.Title, wanted) is { } near && Activate(near)) return Outcome.Did($"Opened {Native.Title(near)}.");
            var like = all.Where(a => wanted.Split(' ').Any(w => w.Length > 2 && Finder.Plain(a.Name).Contains(w))).Select(a => a.Name).Take(5).ToList();
            return Outcome.Held($"No app found named \"{query}\"." + (like.Count > 0 ? $" There is {string.Join(", ", like)}." : ""));
        }
        nint before = Native.GetForegroundWindow(); var had = Windows().ToHashSet();
        try { using var _ = Process.Start(new ProcessStartInfo("explorer.exe", $"\"shell:AppsFolder\\{app.Path}\"") { UseShellExecute = false }); }
        catch (System.ComponentModel.Win32Exception) { return Outcome.Held($"Couldn't open \"{query}\"."); }
        var name = Finder.Plain(app.Name);
        bool came = await Until(6, stop, () =>
        {
            nint now = Native.GetForegroundWindow();
            if (now != before && now != 0 && Native.ProcessOf(now) != self && Native.Title(now).Length > 0 && (!had.Contains(now) || Fit(NameOf(now), name) is not null)) return true;
            // It may open behind the others.
            if (Windows().FirstOrDefault(w => !had.Contains(w)) is not 0 and var fresh && fresh != now) return Activate(fresh);
            return false;
        });
        if (came) await Ready(stop);
        return came ? Outcome.Did($"Opened {app.Name}.") : Outcome.Unsure($"Started \"{app.Name}\", but it didn't come to the front.");
    }
    /// <summary>A window comes up before the app behind it takes keys. Once its controls are there and stay, it does.</summary>
    static async Task Ready(CancellationToken stop)
    {
        int before = 0;
        for (var time = Stopwatch.StartNew(); time.ElapsedMilliseconds < 1800; await Task.Delay(70, stop))
        {
            nint w = Native.GetForegroundWindow(); int now = (await Controls.Walk([w], Screen.Of(w).Bounds, 600, stop))?.Count ?? 0;
            // The title bar alone has about four.
            if (now > 5 && now == before) return;
            before = now;
        }
    }
    static string BrowserName()
    {
        try { return Native.BrowserPath() is { } p && FileVersionInfo.GetVersionInfo(p).FileDescription is { Length: > 0 } d ? d : "Microsoft Edge"; } catch (IOException) { return "Microsoft Edge"; }
    }
    public static async Task<Outcome> OpenUrl(Uri url, CancellationToken stop)
    {
        // A page of Settings opens in Settings, not in the browser.
        bool settings = url.Scheme == "ms-settings"; var browser = settings ? null : Native.BrowserPath(); nint before = Native.GetForegroundWindow(); var title = Native.Title(before);
        try { using var _ = Process.Start(new ProcessStartInfo(url.AbsoluteUri) { UseShellExecute = true }); }
        catch (System.ComponentModel.Win32Exception) { return Outcome.Held("Couldn't open the address."); }
        bool its(nint w) => settings ? Path.GetFileName(Native.ExePath(Native.ProcessOf(w)) ?? "").ToLowerInvariant() is "systemsettings.exe" or "applicationframehost.exe" : browser is null || string.Equals(Native.ExePath(Native.ProcessOf(w)), browser, StringComparison.OrdinalIgnoreCase);
        var began = Stopwatch.StartNew();
        bool ok = await Until(6, stop, () =>
        {
            nint now = Native.GetForegroundWindow();
            // A new tab changes the title. The same page again doesn't.
            if (now != 0 && its(now) && (now != before || Native.Title(now) != title || began.ElapsedMilliseconds > 900)) return true;
            return began.ElapsedMilliseconds > 1500 && Windows().FirstOrDefault(its) is not 0 and var w && Activate(w);
        });
        if (ok && settings) return await Landed(url.AbsoluteUri, its, stop);
        // The browser is in front. Whether it shows that page, only a check can tell.
        return ok ? Outcome.Sent($"Opened {url.AbsoluteUri}.") : Outcome.Unsure(settings ? "Opened that page, but Settings didn't come to the front." : "Opened the address, but the browser didn't come to the front.");
    }
    /// <summary>Settings is in front. Now its page has to be the one that was asked for.</summary>
    static async Task<Outcome> Landed(string address, Func<nint, bool> isSettings, CancellationToken stop)
    {
        var time = Stopwatch.StartNew(); (SettingsPages.Landed Where, string? Shown) now = default; string? last = null; long since = 0;
        while (true)
        {
            nint w = Native.GetForegroundWindow();
            if (w == 0 || !isSettings(w)) return Outcome.Unsure("Settings lost focus before the page could be checked.");
            var nodes = await Controls.Walk([w], Native.Bounds(w), 600, stop) ?? [];
            if (Native.GetForegroundWindow() != w) return Outcome.Unsure("The foreground window changed during the page check.");
            now = SettingsPages.Read(address, [.. nodes.Select(n => n.Item)]);
            if (now.Where == SettingsPages.Landed.There) return Outcome.Did($"Settings shows {now.Shown}.");
            if (now.Shown != last) { last = now.Shown; since = time.ElapsedMilliseconds; }
            // A page with a name nobody knows won't get one by waiting.
            if (time.ElapsedMilliseconds > 2500 || now.Where == SettingsPages.Landed.Unknown && last is not null && time.ElapsedMilliseconds - since > 600) break;
            await Task.Delay(80, stop);
        }
        return now.Where == SettingsPages.Landed.Elsewhere
            ? Outcome.Unsure($"Settings shows \"{now.Shown}\" instead. This PC may not have that page.")
            : Outcome.Sent(now.Shown is { } shown ? $"Settings shows \"{shown}\". Whether that is the right page wasn't checked." : "Settings is open, but which page it shows couldn't be read.");
    }
    /// <summary>With --check-settings: opens every page the guides know, and writes down what came.</summary>
    public static async Task CheckSettings()
    {
        foreach (var address in GuideDesk.Packed().Select(g => g.Open).OfType<string>().Append("ms-settings:no-such-page"))
        {
            var time = Stopwatch.StartNew(); var outcome = await OpenUrl(new(address), default); var took = time.ElapsedMilliseconds;
            // The foreground may have changed. Never dump unrelated window titles or controls.
            App.Note($"{address} | {outcome.Kind} | {outcome.Note} | {took} ms");
        }
    }
    static async Task<bool> Until(double seconds, CancellationToken stop, Func<bool> done)
    {
        var time = Stopwatch.StartNew();
        while (time.Elapsed.TotalSeconds < seconds) { if (done()) return true; await Task.Delay(35, stop); }
        return done();
    }
}

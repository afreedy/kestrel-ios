namespace Kestrel;

/// <summary>Which page of Settings an address is for, and which one is there. That Settings is in
/// front says little: for an address this PC doesn't have, it stays on the page it was on.</summary>
public static class SettingsPages
{
    public enum Landed { Unknown, There, Elsewhere }

    /// <summary>What the page calls itself, in English, where that isn't what the guide calls it.
    /// With the page above it where two share a name.</summary>
    static readonly Dictionary<string, string[]> titles = new()
    {
        ["ms-settings:network-status"] = ["Network & internet"], ["ms-settings:powersleep"] = ["Power", "Power & battery"], ["ms-settings:batterysaver"] = ["Power & battery", "Battery saver"],
        ["ms-settings:startupapps"] = ["Startup"], ["ms-settings:speech"] = ["Time & language/Speech"],
        ["ms-settings:easeofaccess-speechrecognition"] = ["Accessibility/Speech"], ["ms-settings:easeofaccess-mousepointer"] = ["Mouse pointer and touch"],
        ["ms-settings:easeofaccess-audio"] = ["Audio"], ["ms-settings:easeofaccess-keyboard"] = ["Accessibility/Keyboard"],
        ["ms-settings:privacy-location"] = ["Location"], ["ms-settings:privacy-webcam"] = ["Camera"], ["ms-settings:privacy-microphone"] = ["Microphone"],
    };
    static readonly string[] sections = ["Home", "System", "Bluetooth & devices", "Network & internet", "Personalization", "Apps", "Accounts", "Time & language", "Gaming", "Accessibility", "Privacy & security", "Windows Update"];
    static readonly Lazy<ILookup<string, string>> named = new(() => GuideDesk.Packed().Where(g => g.Open is not null).ToLookup(g => g.Open!, g => g.Goal));
    /// <summary>Every page this knows by name. Another name can be this very page in another language or version.</summary>
    static readonly Lazy<HashSet<string>> known = new(() => [.. named.Value.SelectMany(g => g).Concat(titles.Values.SelectMany(t => t).Select(t => t.Split('/')[^1])).Concat(sections).Select(Finder.Plain)]);

    public static IReadOnlyList<string> Expected(string address) => titles.TryGetValue(address, out var some) && some.Any(t => t.Contains('/')) ? some : [.. named.Value[address], .. some ?? []];

    /// <summary>The names in the first row under the title bar, from the section to the page itself.
    /// The boxes are fractions of the window, and the list on the left isn't the page.</summary>
    public static List<string> Trail(IReadOnlyList<ScreenItem> items)
    {
        double bar = items.Where(i => i.Box.Y < 0.02 && i.Box.H < 0.1).Select(i => i.Box.Y + i.Box.H).DefaultIfEmpty(0).Max();
        var page = items.Where(i => i.Box.X > 0.2 && i.Box.Y >= bar && i.Box.MidY < 0.25).ToList();
        if (page.Count == 0) return [];
        double row = page.MinBy(i => i.Box.Y)!.Box.MidY;
        return [.. page.Where(i => Math.Abs(i.Box.MidY - row) < 0.02).OrderBy(i => i.Box.X).Select(i => i.Words).Distinct()];
    }

    public static (Landed Where, string? Shown) Read(string address, IReadOnlyList<ScreenItem> items)
    {
        var trail = Trail(items); if (trail.Count == 0) return (Landed.Unknown, null);
        string shown = trail[^1], page = Finder.Plain(shown);
        bool there = false;
        foreach (var target in Expected(address))
        {
            var parts = target.Split('/');
            if (Finder.Plain(parts[^1]) != page) continue;
            // A collapsed breadcrumb cannot distinguish the two Speech pages.
            if (parts.Length > 1)
            {
                if (trail.Count == 1 || Finder.Plain(trail[^2]) == "more") return (Landed.Unknown, shown);
                if (Finder.Plain(trail[^2]) != Finder.Plain(parts[0])) continue;
            }
            there = true;
            break;
        }
        return (there ? Landed.There : known.Value.Contains(page) ? Landed.Elsewhere : Landed.Unknown, shown);
    }
}

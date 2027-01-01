namespace Kestrel;

/// <summary>Which page of Settings an address is for, and which one is there. That Settings is in
/// front says little: for an address this PC doesn't have, it opens on another page.</summary>
public static class SettingsPages
{
    public enum Landed { Unknown, There, Home, Elsewhere }

    /// <summary>What the heading says, in English, where it isn't what the guide calls the page.</summary>
    static readonly Dictionary<string, string[]> titles = [];

    public static string[] Expected(string address) => titles.TryGetValue(address, out var some) ? some : GuideDesk.Packed().Where(g => g.Open == address).Select(g => g.Goal).ToArray();

    /// <summary>The heading at the top of the page, as fractions of the window. The list on the left isn't the page.</summary>
    public static string? Heading(IEnumerable<ScreenItem> items) =>
        items.Where(i => i.Box.MidY < 0.3 && i.Box.X > 0.2).OrderByDescending(i => i.Box.H).ThenByDescending(i => i.Box.X).FirstOrDefault()?.Words;

    public static (Landed Where, string? Shown) Read(string address, IEnumerable<ScreenItem> items)
    {
        if (Heading(items) is not { } shown) return (Landed.Unknown, null);
        var wanted = Expected(address);
        if (wanted.Any(w => Finder.Plain(w) == Finder.Plain(shown))) return (Landed.There, shown);
        return (wanted.Length == 0 ? Landed.Unknown : Finder.Plain(shown) == "home" ? Landed.Home : Landed.Elsewhere, shown);
    }
}

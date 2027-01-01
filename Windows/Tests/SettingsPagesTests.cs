namespace Kestrel.Tests;

/// <summary>The rows are what Settings showed on a real Windows, in the places it showed them.</summary>
public class SettingsPagesTests
{
    static ScreenItem At(string words, double x, double y, double w, double h) => new(words, new(x, y, w, h));
    static readonly ScreenItem[] around = [At("Minimize Settings", 0.827, 0.002, 0.057, 0.05), At("Close Settings", 0.941, 0.002, 0.057, 0.05), At("Search box, Find a setting", 0.236, 0.014, 0.529, 0.05), At("Back", 0.006, 0.011, 0.05, 0.057), At("System", 0.021, 0.227, 0.349, 0.057), At("Bluetooth & devices", 0.021, 0.29, 0.349, 0.057)];
    static IReadOnlyList<ScreenItem> Page(params string[] trail) => [.. around, .. trail.SelectMany((t, i) => new[] { At(t, 0.405 + i * 0.18, 0.082, 0.16, 0.069), At(t, 0.406 + i * 0.18, 0.087, 0.15, 0.06) }), At("A long note about what this page is for", 0.408, 0.177, 0.561, 0.09)];

    [Theory]
    [InlineData("ms-settings:network-vpn", "Network & internet", "VPN")]
    [InlineData("ms-settings:bluetooth", "Bluetooth & devices")]
    [InlineData("ms-settings:autoplay", "Bluetooth & devices", "AutoPlay")]
    [InlineData("ms-settings:startupapps", "Apps", "Startup")]
    [InlineData("ms-settings:otherusers", "Accounts", "Other Users")]
    [InlineData("ms-settings:easeofaccess-mousepointer", "More", "Mouse pointer and touch")]
    [InlineData("ms-settings:easeofaccess-speechrecognition", "Accessibility", "Speech")]
    public void ReadsThePageFromTheEndOfItsTrail(string address, params string[] trail) => Assert.Equal((SettingsPages.Landed.There, trail[^1]), SettingsPages.Read(address, Page(trail)));

    // An address the PC doesn't have leaves Settings on the page it was on.
    [Theory]
    [InlineData("ms-settings:clipboard", "System", "Multitasking")]
    [InlineData("ms-settings:gaming-gamemode", "Time & language", "Speech")]
    [InlineData("ms-settings:easeofaccess-speechrecognition", "Time & language", "Speech")]
    [InlineData("ms-settings:network-wifi", "System")]
    [InlineData("ms-settings:network-vpn", "Network & internet")]
    [InlineData("ms-settings:no-such-page", "System", "For developers")]
    [InlineData("ms-settings:sound", "Home")]
    public void AnotherPageIsNotTheOneAskedFor(string address, params string[] trail) => Assert.Equal((SettingsPages.Landed.Elsewhere, trail[^1]), SettingsPages.Read(address, Page(trail)));

    [Theory]
    [InlineData("ms-settings:speech", "Speech")]
    [InlineData("ms-settings:easeofaccess-speechrecognition", "More", "Speech")]
    [InlineData("ms-settings:easeofaccess-keyboard", "Keyboard")]
    public void MissingSectionCannotProveAnAmbiguousPage(string address, params string[] trail) =>
        Assert.Equal((SettingsPages.Landed.Unknown, trail[^1]), SettingsPages.Read(address, Page(trail)));

    [Fact] public void AnotherLanguageIsUnknownRatherThanWrong()
    {
        Assert.Equal(SettingsPages.Landed.Unknown, SettingsPages.Read("ms-settings:sound", Page("System", "Töne")).Where);
        Assert.Equal((SettingsPages.Landed.Unknown, null), SettingsPages.Read("ms-settings:sound", around));
        Assert.Equal((SettingsPages.Landed.Unknown, null), SettingsPages.Read("ms-settings:sound", []));
    }
    [Fact] public void EveryAddressInTheGuidesHasAName() => Assert.All(GuideDesk.Packed().Select(g => g.Open).OfType<string>().Where(o => o.StartsWith("ms-settings:")), a => Assert.NotEmpty(SettingsPages.Expected(a)));
}

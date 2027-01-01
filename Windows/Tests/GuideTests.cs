using System.Runtime.CompilerServices;
using System.Text.Json;
using Kestrel;
namespace Kestrel.Tests;

public class GuideTests
{
    static string Root([CallerFilePath] string here = "") => Path.GetFullPath(Path.Combine(Path.GetDirectoryName(here)!, "..", ".."));
    sealed record Pack(List<Guide> Guides);
    static ScreenItem Item(string words, double x, double y, bool control = true, bool? on = null) => new(words, new(x, y, 0.1, 0.02), control, on);

    /// <summary>The same requests and the same results as Guides.swift.</summary>
    [Fact] public void FindsWhatTheOthersFind()
    {
        using var told = JsonDocument.Parse(File.ReadAllText(Path.Combine(Root(), "Tests", "Learn", "guides.json")));
        foreach (var (set, least) in new[] { ("iphone", 32), ("ipad", 9), ("windows", 19), ("mac", 5), ("fresh_iphone", 18), ("fresh_windows", 12), ("unseen_iphone", 15), ("unseen_windows", 6) })
        {
            var index = new GuideIndex(JsonSerializer.Deserialize<Pack>(File.ReadAllText(Path.Combine(Root(), "iOS", "App", "Guides", $"guides-{set.Split('_')[^1]}.json")), Skill.Names)!.Guides);
            int found = 0;
            foreach (var pair in told.RootElement.GetProperty(set).EnumerateArray())
            {
                string request = pair[0].GetString()!, want = pair[1].GetString()!; var names = index.Find(request).Select(f => f.Guide.Goal).ToList();
                if (want.Length == 0) Assert.True(names.Count == 0, $"{set}: {request} -> {string.Join(", ", names)}"); else if (names.Contains(want)) found++;
            }
            Assert.True(found >= least, $"{set}: {found} of {least}");
        }
    }
    [Fact] public void ComesWithTheAppAndOpensOnlySettings()
    {
        var packed = GuideDesk.Packed();
        Assert.True(packed.Count > 60);
        foreach (var guide in packed.Where(g => g.Open is not null)) Assert.IsType<Act.Url>(Step.Read($$"""{"do":"url","url":"{{guide.Open}}"}""").Act);
        foreach (var bad in (string[])["ms-settings:", "ms-settings:a b", "ms-settings:x?y=1", "ms-settings://host/x", "file:///c:/x", "ms-word:x"]) Assert.Throws<Refused>(() => Step.Read($$"""{"do":"url","url":"{{bad}}"}"""));
        Assert.Contains("\"url\":\"ms-settings:colors\"", new GuideDesk().Hints("turn on dark mode").Text);
        Assert.Contains("WHAT TO GO BY", Prompt.Rules);
    }
    [Fact] public void LeavesOutWhatFailedHere()
    {
        var file = Path.Combine(Path.GetTempPath(), Guid.NewGuid() + ".json"); Guide guide = new() { Goal = "Night light", Path = ["Display", "Night light"] };
        try
        {
            var desk = new GuideDesk([guide], file, "1"); var given = desk.Hints("night light").Given;
            Assert.Single(given); Assert.Empty(desk.Hints("night light", known: true).Given);
            for (int i = 0; i < 2; i++) desk.Learn(given, [("Display", false, true)], false);
            Assert.Empty(new GuideDesk([guide], file, "1").Hints("night light").Given);
            Assert.Single(new GuideDesk([guide], file, "2").Hints("night light").Given);
        }
        finally { File.Delete(file); }
    }
    [Fact] public void ANumberBecomesItsLabel()
    {
        var list = new ScreenList([Item("Delete", 0.1, 0.2), Item("Delete", 0.1, 0.5), Item("Save", 0.5, 0.8), Item("Save", 0.5, 0.8, false), Item("Wi-Fi", 0.5, 0.9, on: true), new("Window", new(0, 0, 1, 1), true)]);
        Assert.Equal("\nCONTROLS ON THIS PICTURE (number, label, middle)\n1 Delete 150,210\n2 Delete 150,510\n3 Save 550,810\n4 Wi-Fi [on] 550,910", list.Told().Replace("809", "810").Replace("209", "210").Replace("909", "910"));
        var step = list.Named(Step.Read("""{"do":"click","n":2}"""));
        var on = Assert.IsType<Act.Click>(step.Act).On;
        Assert.Equal("Delete", on.Words); Assert.Equal(0.51, on.Spot!.Value.Y, 3); Assert.Contains("\"on\":\"Delete\"", step.Line);
        Assert.Throws<Refused>(() => list.Named(Step.Read("""{"do":"click","n":9}""")));
        Assert.Equal("Save", Assert.IsType<Act.Click>(list.Named(Step.Read("""{"do":"click","n":9,"on":"Save"}""")).Act).On.Words);
        Assert.Equal("Save", Assert.IsType<Act.Click>(list.Named(Step.Read("""{"do":"click","n":1,"on":"Save"}""")).Act).On.Words);
    }
    /// <summary>The same cases as in Tests/Flight/Plan.swift: one rule for a click, a switch and a field.</summary>
    [Fact] public void ANumberAndALabelThatDisagree()
    {
        var list = new ScreenList([Item("Edit", 0.1, 0.1), Item("Alarm", 0.1, 0.2, on: false), Item("Alarm", 0.1, 0.3, on: false), Item("Snooze", 0.1, 0.4, on: false), Item("Don't Save", 0.1, 0.5), Item("Row", 0.1, 0.6), Item("Row", 0.1, 0.7)]);
        foreach (var kind in (string[])["click", "set", "type"])
        {
            Target aim(string target)
            {
                var line = kind switch { "set" => "{\"do\":\"click\"," + target + ",\"set\":\"on\"}", "type" => "{\"do\":\"type\",\"text\":\"x\",\"into\":{" + target + "}}", _ => "{\"do\":\"click\"," + target + "}" };
                if (kind == "type") line = "{\"do\":\"type\",\"text\":\"x\"," + target.Replace("\"on\"", "\"into\"") + "}";
                return list.Named(Step.Read(line)).Act switch { Act.Click c => c.On, Act.Set s => s.On, Act.Type t => t.Into!, _ => throw new InvalidOperationException() };
            }
            Assert.Equal("Number 2 is \"Alarm\", not \"Delete all\".", Assert.Throws<Refused>(() => aim("\"n\":2,\"on\":\"Delete all\"")).Message);
            Assert.True(ScreenList.Near("Add", "十")); Assert.False(ScreenList.Near("Add", "9")); Assert.False(ScreenList.Near("八", "十"));
            Assert.EndsWith("Numbers 6 and 7 are.", Assert.Throws<Refused>(() => aim("\"n\":2,\"on\":\"Row\"")).Message);
            Assert.Throws<Refused>(() => aim("\"n\":5,\"on\":\"Save\""));
            Assert.Equal("Snooze", aim("\"n\":1,\"on\":\"Snooze\"").Words);
            Assert.Equal(0.31, aim("\"n\":3,\"on\":\"Alarm\"").Spot!.Value.Y, 2);
            Assert.Equal(0.31, aim("\"n\":3,\"on\":\"bell icon\"").Spot!.Value.Y, 2);
            Assert.Equal("Edit", aim("\"n\":1,\"on\":\"Edit list\"").Words);
            Assert.Null(aim("\"n\":3,\"on\":\"Alarm\"").Number);
        }
    }
    [Fact] public void TheListSaysWhatItLacks()
    {
        var many = new ScreenList(Enumerable.Range(0, 120).Select(i => Item($"Row {i}", 0.1, i / 130.0)));
        Assert.Equal(90, many.Items.Count); Assert.EndsWith("\nNot all of it: 30 more didn't fit.", many.Told());
        Assert.Contains("didn't describe its controls in time", new ScreenList([Item("Save", 0.1, 0.1, false)], Said.None).Told());
        Assert.Contains("only some of its controls", new ScreenList([Item("Save", 0.1, 0.1)], Said.Some).Told());
        Assert.Contains("none could be read", new ScreenList([], Said.None).Told());
        Assert.Equal("", new ScreenList([]).Told());
        Assert.DoesNotContain("it isn't there: choose", Prompt.Rules); Assert.Contains("can be incomplete", Prompt.Rules); Assert.Contains("For what you see but isn't listed", Prompt.Rules);
    }
}

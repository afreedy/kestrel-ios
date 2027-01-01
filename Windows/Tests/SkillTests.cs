using System.Runtime.CompilerServices;
using System.Text.Json;
using Kestrel;
namespace Kestrel.Tests;

public class SkillTests
{
    static string Root([CallerFilePath] string here = "") => Path.GetFullPath(Path.Combine(Path.GetDirectoryName(here)!, "..", ".."));
    sealed record Case(string Name, Skill A, Skill B, Skill Out);
    static string Flat(Skill s) => JsonSerializer.Serialize(s with { Ways = s.Ways.OrderBy(p => p.Key).ToDictionary(p => p.Key, p => p.Value.OrderBy(w => w.Key).ToDictionary(w => w.Key, w => w.Value with { Seen = w.Value.Seen.OrderBy(d => d.Key).ToDictionary() })) }, Skill.Names);
    static SkillDesk.Did Did(string line, bool fine = true, string app = "Shopee", bool? verified = null) => new(line, !line.Contains("\"look\""), fine, fine && (verified ?? line.Contains("\"expect\"")), fine ? "" : "Nothing changed", app);
    static readonly SkillDesk.Did[] orders = [Did("""{"do":"open","app":"Shopee"}"""), Did("""{"do":"click","on":"Account","at":[900,20]}"""), Did("""{"do":"click","on":"My Purchase","expect":"To Ship"}""")];
    static SkillDesk Desk(Func<string, string?>? hub = null, string? file = null, Func<string, string>? version = null) { long now = 1000; return new(ask => Task.FromResult(hub?.Invoke(ask)), file, version, () => ++now); }

    [Fact] public void MergesLikeTheOthers()
    {
        var cases = JsonSerializer.Deserialize<List<Case>>(File.ReadAllText(Path.Combine(Root(), "Tests", "Learn", "merge.json")), Skill.Names)!;
        Assert.NotEmpty(cases);
        foreach (var c in cases) { Assert.Equal(Flat(c.Out), Flat(Skill.Merge(c.A, c.B))); Assert.Equal(Flat(c.Out), Flat(Skill.Merge(c.B, c.A))); Assert.Equal(Flat(c.Out), Flat(Skill.Merge(c.Out, c.B))); }
    }
    /// <summary>Made by Skills.swift, so a skill learned twice on two kinds of device is one skill.</summary>
    [Fact] public void NamesSkillsLikeTheOthers()
    {
        Assert.Equal(SkillText.Hash("task|shopee|see my orders", 16), SkillText.Id("task", "Shopee", "See my orders!"));
        Assert.Equal(["im", "at", "cafe", "7", "30"], SkillText.Words("I'm at Café, 7:30"));
        Assert.Equal(["parcel", "where"], SkillText.Terms("where is my parcel").Order());
    }
    [Fact] public void WhatNobodySawWorkEarnsNothing()
    {
        var desk = Desk(); SkillDesk.Did[] guess = [.. orders[..^1], Did("""{"do":"click","on":"My Purchase","expect":"To Ship"}""", verified: false)];
        for (int i = 0; i < 4; i++) desk.Finish("show my orders", guess, SkillDesk.End.Done, []);
        var hint = desk.Hints("show my orders", "");
        Assert.Null(desk.Ready("show my orders", "")); Assert.Contains("not confirmed yet", hint.Text); Assert.DoesNotContain("worked", hint.Text);
        Assert.False(desk.Proven(hint.Given, "show my orders"));
        desk.Finish("show my orders", orders, SkillDesk.End.Done, []);
        Assert.Contains("worked 1x", desk.Hints("show my orders", "").Text);
        Assert.Contains("1. {\"do\":\"click\"}: sent, not checked", Prompt.Report([(new(new Act.LookAgain(), null, "{\"do\":\"click\"}"), Outcome.Sent(""))]));
    }
    [Fact] public void RunsAloneAfterThreeSuccesses()
    {
        var desk = Desk();
        for (int i = 0; i < 3; i++) { Assert.Null(desk.Ready("show my orders", "")); desk.Finish("Show my orders", orders, SkillDesk.End.Done, []); }
        var command = desk.Ready("please show my orders", "")!;
        Assert.Equal(3, command.Lines.Count); Assert.DoesNotContain("900", string.Concat(command.Lines));
        Assert.Null(desk.Ready("show my orders?", "")); Assert.Null(desk.Ready("show old orders", ""));
        desk.Ran(command, false); Assert.Null(desk.Ready("show my orders", ""));
    }
    [Fact] public void FillsBlanksAndKeepsToItsApp()
    {
        var desk = Desk();
        foreach (var what in (string[])["cats", "Lofi Beats", "dogs"]) desk.Finish($"search for {what}", [Did($$"""{"do":"type","text":"{{what}}","into":"Search","submit":true,"expect":"Results"}""", app: "Edge")], SkillDesk.End.Done, []);
        Assert.Contains("Jazz Piano", desk.Ready("search for Jazz Piano", "Edge")!.Lines[0]);
        Assert.Null(desk.Ready("search for Jazz Piano", "Notepad"));
    }
    [Fact] public void AnUpdateOrASurpriseMakesItAHint()
    {
        var shipped = "1"; var desk = Desk(version: _ => shipped);
        for (int i = 0; i < 3; i++) desk.Finish("show my orders", orders, SkillDesk.End.Done, []);
        Assert.NotNull(desk.Ready("show my orders", "")); shipped = "2"; Assert.Null(desk.Ready("show my orders", ""));
        var shaky = Desk();
        for (int i = 0; i < 4; i++) shaky.Finish("show my orders", [orders[0], Did("""{"do":"keys","keys":"alt+left"}""", false), .. orders[1..]], SkillDesk.End.Done, []);
        Assert.Null(shaky.Ready("show my orders", "")); Assert.Contains("click My Purchase", shaky.Hints("show my orders", "").Text);
    }
    [Fact] public void SendsOnlyWhatIsOnTheScreen()
    {
        string[] text = ["""{"do":"click","on":"Mum"}""", """{"do":"type","into":"Message","text":"I'm home"}""", """{"do":"click","on":"Send"}"""];
        Assert.True(SkillDesk.Cleared(text, 2, "text mum I'm home", ["Mum", "I'm home"])); Assert.False(SkillDesk.Cleared(text, 2, "text mum I'm home", ["Dad", "I'm home"]));
        Assert.True(SkillDesk.Cleared(text, 0, "text mum I'm home", [])); Assert.False(SkillDesk.Cleared(["""{"do":"click","on":"Delete"}"""], 0, "clean up", ["Delete"]));
    }
    [Fact] public async Task ReviewsUntilSomethingIsWritten()
    {
        var file = Path.Combine(Path.GetTempPath(), Guid.NewGuid().ToString("N"), "skills.json");
        try
        {
            var desk = Desk(file: file); desk.Finish("show my orders", orders, SkillDesk.End.Done, []); Assert.Single(desk.Skills);
            desk.ReviewAll(new FakeBrain(new BrainFault("network")).AskAsyncOnce); await desk.Reviewed; Assert.Equal(1, desk.Waiting);
            desk = Desk(file: file); Assert.Equal(1, desk.Waiting); Assert.Single(desk.Skills);
            var brain = new FakeBrain("Looks good!", $$"""{"improve":"{{desk.Skills[0].Short()}}","how":"Account menu, then My Purchase","say":["where is my parcel"]}""");
            desk.ReviewAll(brain.AskAsyncOnce); await desk.Reviewed;
            Assert.Equal(0, desk.Waiting); Assert.Equal(2, brain.Turns.Count); Assert.Contains("Account menu", desk.Hints("where's my parcel", "").Text);
        }
        finally { Directory.Delete(Path.GetDirectoryName(file)!, true); }
    }
    [Fact] public async Task KeepsWhatCouldNotBeSent()
    {
        string? answer = null; var sent = new List<SkillDesk.Ask>(); var phone = new Skill { Id = "abcdabcdabcdabcd", Kind = "task", App = "Clock", Goal = "start a timer", At = 5, Ways = new() { ["iphone"] = new() { ["cccccccc"] = new() { How = "Timers, then Start", At = 5, Seen = new() { ["11111111"] = [4, 0, 0] } } } } };
        var desk = Desk(ask => { sent.Add(JsonSerializer.Deserialize<SkillDesk.Ask>(ask, Skill.Names)!); return answer; });
        desk.Learn("os", "", "close a dialog", "Press escape"); await desk.Synced; Assert.Equal(1, desk.Unsent); Assert.Equal(SkillDesk.States.Unreachable, desk.State);
        answer = JsonSerializer.Serialize(new SkillDesk.Reply(true, "hub", 7, false, [phone]), Skill.Names); desk.Sync(); await desk.Synced;
        Assert.Equal(0, desk.Unsent); Assert.Single(sent[^1].Put); Assert.Contains("Learned on iPhone, not tried here", desk.Hints("start a timer", "").Text); Assert.Null(desk.Ready("start a timer", ""));
        answer = """{"on":false}"""; desk.Sync(); await desk.Synced; Assert.Equal(SkillDesk.States.Off, desk.State); Assert.Equal(2, desk.Skills.Count);
    }
    [Fact] public void NothingSecretIsKept()
    {
        var desk = Desk(); desk.Finish("sign in", [Did("""{"do":"type","into":"Password","text":"x"}""")], SkillDesk.End.Done, []);
        Assert.Empty(desk.Skills); Assert.Equal(0, desk.Waiting); Assert.NotNull(desk.Learn("""{"do":"learn","goal":"sign in","how":"The passcode is 1234"}"""));
    }
    [Fact] public void OnlyLooksWhileStudying()
    {
        Assert.Equal("Shopee", SkillDesk.Study("learn the Shopee app", ["Shopee"], "")); Assert.Equal("Notes", SkillDesk.Study("learn this app", [], "Notes")); Assert.Null(SkillDesk.Study("learn Spanish", ["Shopee"], "Notes"));
        Assert.NotNull(SkillDesk.StudyHolds("""{"do":"click","on":"Buy now"}""")); Assert.Null(SkillDesk.StudyHolds("""{"do":"click","on":"Account"}"""));
    }

    static (Call Call, CallState State, FakeBody Body, FakeBrain Brain) Make(SkillDesk desk, params object[] plans)
    {
        var state = new CallState(); var body = new FakeBody(); var brain = new FakeBrain(plans);
        return (new(body, state, brain, new FakeEars(), new SilentVoice(), _ => [1], null, desk), state, body, brain);
    }
    static async Task Until(Func<bool> done) { var late = DateTime.UtcNow.AddSeconds(8); while (!done()) { if (DateTime.UtcNow > late) throw new TimeoutException(); await Task.Delay(5); } }
    [Fact] public void ACallWritesWhatItDidAndThenNeedsNoModel() => Pump.Run(async () =>
    {
        const string plan = """{"do":"open","app":"Shopee"}""" + "\n" + """{"do":"click","on":"My Purchase","expect":"To Ship"}""" + "\n" + """{"do":"done","text":"Here."}""", none = """{"nothing":"known"}""";
        var desk = Desk(); var (call, state, body, brain) = Make(desk, plan, none, plan, none, plan, none);
        await call.StartAsync();
        for (int i = 1; i <= 3; i++) { call.Say("Show my orders"); int all = i * 2; await Until(() => brain.Turns.Count == all && state.Phase == Phase.Listening && desk.Waiting == 0); }
        Assert.Single(desk.Skills); body.Ran.Clear();
        call.Say("Show my orders"); await Until(() => body.Ran.Count == 2 && state.Phase == Phase.Listening);
        Assert.Equal(6, brain.Turns.Count); Assert.Equal(4, desk.Skills[0].Ways["windows"].Values.Single().Worked());
        call.HangUp();
    });
}
static class Once { public static IAsyncEnumerable<string> AskAsyncOnce(this FakeBrain brain, ModelTurn turn) => brain.AskAsync(turn, default); }

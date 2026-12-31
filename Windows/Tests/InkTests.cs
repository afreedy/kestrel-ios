using Kestrel;
namespace Kestrel.Tests;

public class InkTests
{
    [Fact] public void CurvesCloseAndLift()
    {
        var step = Step.Read("""{"do":"draw","shape":"sketch","path":"M0,0 20 10 H30 V40 Q100 200 300 400 C500 500 800 700 900 800 Z M500 500 L1000 1000"}""");
        Assert.False(step.Acts);
        var path = Assert.IsType<Act.Draw>(step.Act).Ink.Path!;
        Assert.Equal("MLHVQCZML", string.Concat(path.Select(p => p.Kind)));
        Assert.Equal(new Spot(.03, .04), path[3].End);
        Assert.Equal(new Spot(.8, .7), path[5].B);
        Assert.Equal(new Spot(0, 0), path[6].End);
        Assert.Equal(new Spot(1, 1), path[^1].End);
    }

    [Theory]
    [InlineData("M1 1")]
    [InlineData("M1 1L1 1Z")]
    [InlineData("M0 0 Q1 2 3")]
    [InlineData("M0 0L1001 4")]
    [InlineData("M0 0L-1 4")]
    [InlineData("L0 0L2 3")]
    [InlineData("M0 0L2 3<script>")]
    [InlineData("M0 0L2 3Z4 4")]
    [InlineData("M0 0LNaN 3")]
    [InlineData("M0 0l2 2")]
    public void BadPaths(string path) => Assert.Throws<Refused>(() => ReadPath(path));

    static Step ReadPath(string path) => Step.Read(System.Text.Json.JsonSerializer.Serialize(new { @do = "draw", shape = "sketch", path }));
    [Fact] public void Limits()
    {
        var path = "M0 0" + string.Concat(Enumerable.Repeat("L10 20", 511));
        ReadPath(path);
        Assert.Throws<Refused>(() => ReadPath(path + "L1 2"));
        Assert.Throws<Refused>(() => ReadPath("M0 0" + new string(' ', 16000) + "L1 2"));
    }

    [Fact] public void KeepInputSeparate()
    {
        Assert.Null(DrawingRequest.From("draw a boat in Paint").Shape);
        Assert.True(DrawingRequest.From("show me where to click").Guidance);
        Assert.IsType<Act.Clear>(DrawingRequest.From("clear drawings").Direct!.Act);
        Assert.Throws<Refused>(() => Step.Read("""{"do":"draw","shape":"circle","from":[90,40],"to":[20,40]}"""));
        var arrow = Assert.IsType<Act.Draw>(Step.Read("""{"do":"draw","shape":"arrow","from":[0,0],"to":[500,500]}""").Act);
        Assert.True(arrow.Ink.Intersects(new(.4, .4, .1, .1)));
        Assert.False(arrow.Ink.Intersects(new(.6, .6, .1, .1)));
    }
}

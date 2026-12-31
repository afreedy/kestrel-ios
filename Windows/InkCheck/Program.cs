using System.Diagnostics;
using System.Windows;
using System.Windows.Media;
using System.Windows.Media.Imaging;
using Kestrel;

// Render the production visual on a transparent bitmap. Works on a Windows
// runner without a desktop, a microphone, a model or any personal screen data.
static class Program
{
    [STAThread]
    static void Main()
    {
        _ = new Application();
        Check("""{"do":"draw","shape":"circle","from":[250,250],"to":[750,750]}""", 400, 100);
        Check("""{"do":"draw","shape":"highlight","from":[250,250],"to":[750,750]}""", 200, 200);
        Check("""{"do":"draw","shape":"arrow","from":[100,100],"to":[900,900]}""", 400, 200);
        Check("""{"do":"draw","shape":"pen","points":[[100,500],[500,500],[500,900]]}""", 350, 200);
        Check("""{"do":"draw","shape":"label","at":[500,500],"text":"File"}""", 406, 212);
        Check("""{"do":"draw","shape":"sketch","path":"M100 300 Q500 100 900 300 M100 500 C300 900 700 900 900 500"}""", 400, 320);
    }

    static void Check(string json, int x, int y)
    {
        var watch = Stopwatch.StartNew();
        var ink = ((Act.Draw)Step.Read(json).Act).Ink;
        var stroke = new DrawingOverlay.Stroke(ink);
        stroke.Measure(new Size(800, 400));
        stroke.Arrange(new Rect(0, 0, 800, 400));
        var image = new RenderTargetBitmap(800, 400, 96, 96, PixelFormats.Pbgra32);
        image.Render(stroke);
        var bgra = new byte[4];
        image.CopyPixels(new Int32Rect(x, y, 1, 1), bgra, 4, 0);
        if (bgra[3] < 200 || bgra[0] <= bgra[1] || bgra[1] <= bgra[2])
            throw new Exception($"Missing blue {ink.Shape} at {x},{y}.");
        image.CopyPixels(new Int32Rect(0, 0, 1, 1), bgra, 4, 0);
        if (bgra[3] != 0) throw new Exception("Opaque background.");
        Console.WriteLine($"{ink.Shape} parsed and rendered offscreen in {watch.Elapsed.TotalMilliseconds:F2} ms");
    }
}

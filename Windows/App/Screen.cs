using System.Runtime.InteropServices.WindowsRuntime;
using Windows.Globalization;
using Windows.Graphics.Imaging;
using Windows.Media.Ocr;
using Windows.Storage.Streams;
namespace Kestrel;

/// <summary>Pictures of a display and the words on them. Nothing is sent anywhere from here.</summary>
static class Screen
{
    public sealed record Display(nint Monitor, Box Bounds, Box Work, double Scale);

    public static Display Of(nint window) => Describe(Native.MonitorFromWindow(window, 1));
    public static Display At(int x, int y) => Describe(Native.MonitorFromPoint(new() { X = x, Y = y }, 2));
    static Display Describe(nint monitor)
    {
        var info = new Native.MONITORINFO { Size = System.Runtime.InteropServices.Marshal.SizeOf<Native.MONITORINFO>() };
        Native.GetMonitorInfoW(monitor, ref info);
        return new(monitor, info.Monitor.Box, info.Work.Box, Native.GetDpiForMonitor(monitor, 0, out var dpi, out _) == 0 ? dpi / 96.0 : 1);
    }

    /// <summary>Which display this is. Null when there is only one.</summary>
    public static string? Place(Display display)
    {
        int all = Native.GetSystemMetrics(80); if (all < 2) return null;
        var info = new Native.MONITORINFO { Size = System.Runtime.InteropServices.Marshal.SizeOf<Native.MONITORINFO>() };
        bool main = Native.GetMonitorInfoW(display.Monitor, ref info) && (info.Flags & 1) != 0;
        return $"{(main ? "the main one" : "not the main one")} of {all}. The others aren't in the picture";
    }

    public static Frame Capture(Box area)
    {
        int w = (int)area.W, h = (int)area.H; nint screen = Native.GetDC(0), memory = Native.CreateCompatibleDC(screen), bitmap = 0, before = 0;
        try
        {
            var info = new Native.BITMAPINFO { Size = 40, Width = w, Height = -h, Planes = 1, Bits = 32 };
            bitmap = Native.CreateDIBSection(screen, ref info, 0, out nint bits, 0, 0);
            if (bitmap == 0) throw new Trouble("I couldn’t see the screen.");
            before = Native.SelectObject(memory, bitmap);
            // Fails on the lock screen and on an administrator prompt.
            if (!Native.BitBlt(memory, 0, 0, w, h, screen, (int)area.X, (int)area.Y, 0x00CC0020)) throw new Trouble("I couldn’t see the screen. It may be locked.");
            var pixels = GC.AllocateUninitializedArray<byte>(w * h * 4);
            System.Runtime.InteropServices.Marshal.Copy(bits, pixels, 0, pixels.Length);
            return new(w, h, pixels);
        }
        finally { if (before != 0) Native.SelectObject(memory, before); if (bitmap != 0) Native.DeleteObject(bitmap); Native.DeleteDC(memory); Native.ReleaseDC(0, screen); }
    }

    /// <summary>A JPEG small enough to be quick and sharp enough to read.</summary>
    public static byte[]? Photo(Frame f)
    {
        double scale = Math.Min(1, (double)Prompt.PhotoMaxSide / Math.Max(f.Width, f.Height));
        using var stream = new InMemoryRandomAccessStream();
        var quality = new BitmapPropertySet { { "ImageQuality", new BitmapTypedValue(Prompt.PhotoQuality / 100f, Windows.Foundation.PropertyType.Single) } };
        var encoder = BitmapEncoder.CreateAsync(BitmapEncoder.JpegEncoderId, stream, quality).AsTask().GetAwaiter().GetResult();
        encoder.SetPixelData(BitmapPixelFormat.Bgra8, BitmapAlphaMode.Ignore, (uint)f.Width, (uint)f.Height, 96, 96, f.Pixels);
        encoder.BitmapTransform.ScaledWidth = (uint)Math.Round(f.Width * scale); encoder.BitmapTransform.ScaledHeight = (uint)Math.Round(f.Height * scale);
        encoder.BitmapTransform.InterpolationMode = BitmapInterpolationMode.Fant;
        encoder.FlushAsync().AsTask().GetAwaiter().GetResult();
        var bytes = new byte[stream.Size];
        stream.Seek(0); stream.ReadAsync(bytes.AsBuffer(), (uint)bytes.Length, InputStreamOptions.None).AsTask().GetAwaiter().GetResult();
        return bytes;
    }

    static readonly OcrEngine? engine = OcrEngine.TryCreateFromUserProfileLanguages() ?? OcrEngine.TryCreateFromLanguage(new Language("en-US"));
    static readonly SemaphoreSlim reading = new(1, 1);

    /// <summary>The words on a picture. Twice the size takes longer and finds small print.</summary>
    public static async Task<List<ScreenItem>> Read(Frame f, bool closely = false)
    {
        if (engine is null) return [];
        using var picture = new SoftwareBitmap(BitmapPixelFormat.Bgra8, f.Width, f.Height, BitmapAlphaMode.Ignore);
        picture.CopyFromBuffer(f.Pixels.AsBuffer());
        var used = picture;
        try
        {
            if (closely && Math.Max(f.Width, f.Height) * 2 <= OcrEngine.MaxImageDimension) used = await Doubled(f);
            await reading.WaitAsync();
            OcrResult found;
            try { found = await engine.RecognizeAsync(used); } finally { reading.Release(); }
            double w = used.PixelWidth, h = used.PixelHeight;
            return [.. found.Lines.SelectMany(line => Phrases(line.Words.Select(x => (x.Text, x.BoundingRect)).ToList())).Select(p => new ScreenItem(p.Text, new(p.Box.X / w, p.Box.Y / h, p.Box.W / w, p.Box.H / h)))];
        }
        finally { if (used != picture) used.Dispose(); }
    }
    static async Task<SoftwareBitmap> Doubled(Frame f)
    {
        using var stream = new InMemoryRandomAccessStream();
        var encoder = await BitmapEncoder.CreateAsync(BitmapEncoder.BmpEncoderId, stream);
        encoder.SetPixelData(BitmapPixelFormat.Bgra8, BitmapAlphaMode.Ignore, (uint)f.Width, (uint)f.Height, 96, 96, f.Pixels);
        encoder.BitmapTransform.ScaledWidth = (uint)f.Width * 2; encoder.BitmapTransform.ScaledHeight = (uint)f.Height * 2; encoder.BitmapTransform.InterpolationMode = BitmapInterpolationMode.Cubic;
        await encoder.FlushAsync();
        return await (await BitmapDecoder.CreateAsync(stream)).GetSoftwareBitmapAsync(BitmapPixelFormat.Bgra8, BitmapAlphaMode.Ignore);
    }
    /// <summary>A row of buttons is read as one line. A wide gap means another thing.</summary>
    static IEnumerable<(string Text, Box Box)> Phrases(List<(string Text, Windows.Foundation.Rect Box)> words)
    {
        for (int start = 0, i = 1; i <= words.Count; i++)
        {
            if (i < words.Count && words[i].Box.X - words[i - 1].Box.Right < 1.1 * Math.Max(words[i].Box.Height, words[i - 1].Box.Height)) continue;
            var part = words[start..i]; start = i;
            double l = part.Min(p => p.Box.X), t = part.Min(p => p.Box.Y);
            yield return (string.Join(" ", part.Select(p => p.Text)), new(l, t, part.Max(p => p.Box.Right) - l, part.Max(p => p.Box.Bottom) - t));
        }
    }
}

namespace Kestrel;

/// <summary>Small comparisons of pictures.</summary>
public static class Patch
{
    /// <summary>Gray values of a part of the picture, averaged down to so many cells.</summary>
    static byte[] Gray(Frame f, int left, int top, int wide, int tall, int columns, int rows)
    {
        var cells = new byte[columns * rows];
        for (int r = 0; r < rows; r++) for (int c = 0; c < columns; c++)
        {
            int x0 = left + wide * c / columns, x1 = Math.Max(x0 + 1, left + wide * (c + 1) / columns);
            int y0 = top + tall * r / rows, y1 = Math.Max(y0 + 1, top + tall * (r + 1) / rows);
            // Every third pixel is plenty for an average.
            int stepX = Math.Max(1, (x1 - x0) / 8), stepY = Math.Max(1, (y1 - y0) / 8); long sum = 0; int n = 0;
            for (int y = y0; y < y1 && y < f.Height; y += stepY) for (int x = x0; x < x1 && x < f.Width; x += stepX)
            {
                int at = y * f.Stride + x * 4;
                sum += f.Pixels[at] * 29 + f.Pixels[at + 1] * 150 + f.Pixels[at + 2] * 77; n++;
            }
            cells[r * columns + c] = (byte)(n == 0 ? 0 : sum / n >> 8);
        }
        return cells;
    }
    /// <summary>How different one spot is, from 0 to 255. Null when the pictures don't match in size.</summary>
    public static double? Change(Frame old, Frame now, Spot at)
    {
        if (old.Width != now.Width || old.Height != now.Height) return null;
        byte[] cut(Frame f)
        {
            int w = Math.Max(8, (int)(f.Width * 0.14)), h = Math.Max(8, (int)(f.Height * 0.05));
            int x = Math.Clamp((int)(at.X * f.Width) - w / 2, 0, Math.Max(0, f.Width - w)), y = Math.Clamp((int)(at.Y * f.Height) - h / 2, 0, Math.Max(0, f.Height - h));
            return Gray(f, x, y, Math.Min(w, f.Width), Math.Min(h, f.Height), 16, 12);
        }
        return cut(old).Zip(cut(now), (a, b) => (double)Math.Abs(a - b)).Average();
    }
    /// <summary>The picture in 96 by 48 grays, without the bottom of the screen: the taskbar has a clock.</summary>
    public static byte[] Outline(Frame f) => Gray(f, 0, 0, f.Width, (int)(f.Height * 0.95), 96, 48);
    public static bool Differs(byte[] a, byte[] b)
    {
        if (a.Length != b.Length) return true;
        int cells = 0;
        for (int i = 0; i < a.Length; i++) if (Math.Abs(a[i] - b[i]) > 10 && ++cells >= 3) return true;
        return false;
    }
}

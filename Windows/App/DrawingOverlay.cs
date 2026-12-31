using System.Globalization;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Interop;
using System.Windows.Media;
using System.Windows.Media.Animation;
using System.Windows.Threading;

namespace Kestrel;

/// <summary>One nonactivating surface on the display being explained. Keep the
/// vectors in WPF's retained scene, with no frame callback or idle watcher.</summary>
sealed class DrawingOverlay : DispatcherObject
{
    Window? surface;
    readonly Grid marks = new() { IsHitTestVisible = false };
    readonly DispatcherTimer watch = new() { Interval = TimeSpan.FromMilliseconds(150) };
    nint owner;
    Box bounds;
    Screen.Display? display;
    long expires;

    public DrawingOverlay()
    {
        watch.Tick += (_, _) =>
        {
            if (Environment.TickCount64 >= expires || Apps.Front() != owner ||
                Native.Bounds(owner) != bounds || Screen.Of(owner) != display) Clear();
        };
    }

    public void Clear()
    {
        if (!CheckAccess()) { Dispatcher.BeginInvoke(Clear); return; }
        watch.Stop();
        marks.Children.Clear();
        surface?.Hide();
        expires = 0;
    }

    public bool Add(Ink ink, Screen.Display screen, nint window)
    {
        if (surface == null)
        {
            var w = new Window
            {
                Title = "Kestrel drawings", WindowStyle = WindowStyle.None, AllowsTransparency = true,
                Background = null, ResizeMode = ResizeMode.NoResize, ShowInTaskbar = false,
                ShowActivated = false, Topmost = true, IsHitTestVisible = false, Content = marks,
                WindowStartupLocation = WindowStartupLocation.Manual, Width = 1, Height = 1
            };
            w.SourceInitialized += (_, _) => Kit.Float(w, true, false);
            surface = w;
        }
        var rect = Native.Bounds(window);
        if (owner != window || display != screen || rect != bounds) Clear();
        owner = window; display = screen; bounds = rect;
        if (!surface.IsVisible)
        {
            surface.Show();
            var d = screen.Bounds;
            var handle = new WindowInteropHelper(surface).Handle;
            // Twice, because the first move may be what brings it to another display's scale.
            if (!Native.SetWindowPos(handle, -1, (int)d.X, (int)d.Y, (int)d.W, (int)d.H, 0x0010)
                || !Native.SetWindowPos(handle, -1, (int)d.X, (int)d.Y, (int)d.W, (int)d.H, 0x0010))
            {
                Clear();
                return false;
            }
        }
        if (marks.Children.Count >= 16) marks.Children.RemoveAt(0);
        var mark = new Stroke(ink);
        marks.Children.Add(mark);
        if (Kit.Moves) mark.BeginAnimation(UIElement.OpacityProperty, new DoubleAnimation(0.45, 1, TimeSpan.FromMilliseconds(140)) { FillBehavior = FillBehavior.Stop });
        expires = Math.Max(expires, Environment.TickCount64 + (ink.Shape == "sketch" ? 15000 : 6000));
        watch.Start();
        return true;
    }

    internal sealed class Stroke(Ink ink) : FrameworkElement
    {
        static Pen PenFor(Brush brush, double width)
        {
            var pen = new Pen(brush, width) { StartLineCap = PenLineCap.Round, EndLineCap = PenLineCap.Round, LineJoin = PenLineJoin.Round };
            pen.Freeze();
            return pen;
        }
        static readonly Pen edge = PenFor(Brushes.White, 5.5), blue = PenFor(Kit.Brush(Kit.Action), 3);

        protected override void OnRender(DrawingContext d)
        {
            Point p(Spot at) => new(at.X * ActualWidth, at.Y * ActualHeight);
            Geometry geometry;
            if (ink.Area is { } area)
            {
                var rect = new Rect(p(new(area.X, area.Y)), p(new(area.Right, area.Bottom)));
                if (ink.On != null)
                {
                    if (ink.Shape == "circle") rect.Inflate(Math.Max(8, rect.Width * 0.22), Math.Max(8, rect.Height * 0.22));
                    else rect.Inflate(5, 4);
                    var inset = new Rect(3, 3, Math.Max(1, ActualWidth - 6), Math.Max(1, ActualHeight - 6));
                    rect.Intersect(inset);
                    if (rect.IsEmpty) return;
                }
                geometry = ink.Shape == "circle" ? new EllipseGeometry(rect) : new RectangleGeometry(rect, 6, 6);
            }
            else if (ink.Text is { } text)
            {
                var at = p(ink.Points![0]);
                var label = new FormattedText(text, CultureInfo.CurrentCulture, FlowDirection.LeftToRight,
                    new Typeface("Segoe UI Semibold"), 16, Brushes.White, VisualTreeHelper.GetDpi(this).PixelsPerDip)
                    { MaxTextWidth = Math.Max(1, Math.Min(360, ActualWidth - 24)) };
                var r = new Rect(Math.Clamp(at.X, 0, Math.Max(0, ActualWidth - label.Width - 20)),
                    Math.Clamp(at.Y, 0, Math.Max(0, ActualHeight - label.Height - 12)), label.Width + 20, label.Height + 12);
                d.DrawRoundedRectangle(blue.Brush, new Pen(Brushes.White, 1.5), r, 7, 7);
                d.DrawText(label, new(r.X + 10, r.Y + 6));
                return;
            }
            else
            {
                var path = new StreamGeometry();
                using (var g = path.Open())
                {
                    if (ink.Path is { } parts)
                    {
                        foreach (var s in parts)
                            switch (s.Kind)
                            {
                                case 'M': g.BeginFigure(p(s.End), false, false); break;
                                case 'C': g.BezierTo(p(s.A), p(s.B), p(s.End), true, false); break;
                                case 'Q': g.QuadraticBezierTo(p(s.A), p(s.End), true, false); break;
                                default: g.LineTo(p(s.End), true, false); break;
                            }
                    }
                    else
                    {
                        var points = ink.Points!;
                        g.BeginFigure(p(points[0]), false, false);
                        foreach (var at in points.Skip(1)) g.LineTo(p(at), true, false);
                        if (ink.Shape == "arrow")
                        {
                            var tip = p(points[1]); var v = tip - p(points[0]);
                            if (v.Length == 0) return;
                            v.Normalize(); var normal = new Vector(-v.Y, v.X);
                            g.BeginFigure(tip - v * 15 + normal * 8, false, false);
                            g.LineTo(tip, true, false);
                            g.LineTo(tip - v * 15 - normal * 8, true, false);
                        }
                    }
                }
                geometry = path;
            }
            geometry.Freeze();
            d.DrawGeometry(ink.Shape == "highlight" ? Kit.Brush(Kit.Action, 0.22) : null, edge, geometry);
            d.DrawGeometry(null, blue, geometry);
        }
    }
}

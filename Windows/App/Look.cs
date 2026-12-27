using System.Windows;
using System.Windows.Controls;
using System.Windows.Interop;
using System.Windows.Markup;
using System.Windows.Media;
using System.Windows.Media.Imaging;
namespace Kestrel;

/// <summary>Kestrel's colors, letters and controls.</summary>
static class Kit
{
    static Color C(double r, double g, double b) => Color.FromRgb((byte)Math.Round(r * 255), (byte)Math.Round(g * 255), (byte)Math.Round(b * 255));
    public static readonly Color Ink = C(0.078, 0.149, 0.212), Paper = C(0.969, 0.957, 0.918), Detail = C(0.290, 0.345, 0.392), Action = C(0.043, 0.345, 0.812), Good = C(0.255, 0.353, 0.129), Sky = C(0.36, 0.48, 0.67), Danger = C(0.78, 0.22, 0.19);
    public static SolidColorBrush Brush(Color c, double alpha = 1) { var b = new SolidColorBrush(Color.FromArgb((byte)Math.Round(alpha * 255), c.R, c.G, c.B)); b.Freeze(); return b; }
    static readonly Uri assets = new("pack://application:,,,/Assets/");
    public static readonly FontFamily Serif = new(assets, "./#Kestrel RobotoSerif 14pt, ./#Kestrel RobotoSerif"), Inter = new(assets, "./#Kestrel Inter"), Plain = new("Segoe UI Variable Text, Segoe UI"), Icons = new("Segoe Fluent Icons, Segoe MDL2 Assets");
    public static BitmapFrame Picture(string name) => BitmapFrame.Create(new Uri(assets, name), BitmapCreateOptions.None, BitmapCacheOption.OnLoad);

    public static TextBlock Text(string text, double size, Color color, FontFamily? family = null, FontWeight? weight = null) =>
        new() { Text = text, FontSize = size, Foreground = Brush(color), FontFamily = family ?? Plain, FontWeight = weight ?? FontWeights.Normal, TextWrapping = TextWrapping.Wrap };

    static ControlTemplate Template(string xaml) => (ControlTemplate)XamlReader.Parse(xaml.Replace("<ControlTemplate ", "<ControlTemplate xmlns='http://schemas.microsoft.com/winfx/2006/xaml/presentation' xmlns:x='http://schemas.microsoft.com/winfx/2006/xaml' "));
    static readonly Lazy<ControlTemplate> pill = new(() => Template("""
        <ControlTemplate TargetType='Button'><Border x:Name='b' Background='{TemplateBinding Background}' CornerRadius='16' BorderThickness='1.5' BorderBrush='Transparent' Padding='{TemplateBinding Padding}'><ContentPresenter HorizontalAlignment='Center' VerticalAlignment='Center'/></Border>
        <ControlTemplate.Triggers><Trigger Property='IsMouseOver' Value='True'><Setter TargetName='b' Property='Opacity' Value='.88'/></Trigger><Trigger Property='IsPressed' Value='True'><Setter TargetName='b' Property='Opacity' Value='.72'/></Trigger><Trigger Property='IsEnabled' Value='False'><Setter TargetName='b' Property='Opacity' Value='.45'/></Trigger><Trigger Property='IsKeyboardFocused' Value='True'><Setter TargetName='b' Property='BorderBrush' Value='#0B58CF'/></Trigger></ControlTemplate.Triggers></ControlTemplate>
        """));
    static readonly Lazy<ControlTemplate> toggle = new(() => Template("""
        <ControlTemplate TargetType='CheckBox'><Border x:Name='b' Width='42' Height='24' CornerRadius='12' Background='#40142636' BorderThickness='1.5' BorderBrush='Transparent'><Ellipse x:Name='k' Width='17' Height='17' Fill='White' HorizontalAlignment='Left' Margin='2,0'/></Border>
        <ControlTemplate.Triggers><Trigger Property='IsChecked' Value='True'><Setter TargetName='b' Property='Background' Value='#415A21'/><Setter TargetName='k' Property='HorizontalAlignment' Value='Right'/></Trigger><Trigger Property='IsKeyboardFocused' Value='True'><Setter TargetName='b' Property='BorderBrush' Value='#0B58CF'/></Trigger></ControlTemplate.Triggers></ControlTemplate>
        """));
    public static Button Pill(string text, Color back, double alpha, Color front, Action act, double size = 12.5)
    {
        var b = new Button { Content = text, Template = pill.Value, Background = Brush(back, alpha), Foreground = Brush(front), FontFamily = Inter, FontWeight = FontWeights.SemiBold, FontSize = size, Padding = new(13, 5, 13, 6), Cursor = System.Windows.Input.Cursors.Hand, FocusVisualStyle = null, VerticalAlignment = VerticalAlignment.Center };
        b.Click += (_, _) => act(); return b;
    }
    public static Button Quiet(string text, Action act) => Pill(text, Ink, 0.09, Ink, act);
    public static Button Primary(string text, Action act) { var b = Pill(text, Ink, 1, Paper, act, 13); b.Padding = new(18, 7, 18, 8); return b; }
    public static CheckBox Toggle(string name, bool on, Action<bool> act)
    {
        var c = new CheckBox { Template = toggle.Value, MinWidth = 0, MinHeight = 0, Padding = new(0), IsChecked = on, FocusVisualStyle = null, VerticalAlignment = VerticalAlignment.Center, Cursor = System.Windows.Input.Cursors.Hand };
        System.Windows.Automation.AutomationProperties.SetName(c, name);
        c.Checked += (_, _) => act(true); c.Unchecked += (_, _) => act(false); return c;
    }
    public static bool Moves => SystemParameters.ClientAreaAnimation;

    /// <summary>A window that never takes the keyboard and isn't in Alt+Tab.</summary>
    public static void Float(Window w, bool through, bool inCaptures)
    {
        nint h = new WindowInteropHelper(w).Handle; long now = (long)Native.GetWindowLong(h, -20) | 0x80 | 0x08000000 | (through ? 0x20L : 0L);
        Native.SetWindowLong(h, -20, (nint)now);
        // Kestrel must not see itself on its own pictures.
        if (!inCaptures && !Native.SetWindowDisplayAffinity(h, 0x11)) App.Note($"capture exclusion failed: {System.Runtime.InteropServices.Marshal.GetLastWin32Error()}");
    }
}

using System.Runtime.InteropServices;
using System.Text;
namespace Kestrel;

/// <summary>The parts of Windows .NET doesn't wrap.</summary>
static partial class Native
{
    [StructLayout(LayoutKind.Sequential)] public struct POINT { public int X, Y; }
    [StructLayout(LayoutKind.Sequential)] public struct RECT { public int Left, Top, Right, Bottom; public readonly Box Box => new(Left, Top, Right - Left, Bottom - Top); }
    [StructLayout(LayoutKind.Sequential)] public struct MONITORINFO { public int Size; public RECT Monitor, Work; public uint Flags; }
    [StructLayout(LayoutKind.Sequential)] public struct MOUSEINPUT { public int X, Y, Data; public uint Flags, Time; public nuint Extra; }
    [StructLayout(LayoutKind.Sequential)] public struct KEYBDINPUT { public ushort Vk, Scan; public uint Flags, Time; public nuint Extra; }
    [StructLayout(LayoutKind.Explicit)] public struct INPUT { [FieldOffset(0)] public uint Type; [FieldOffset(8)] public MOUSEINPUT Mouse; [FieldOffset(8)] public KEYBDINPUT Key; }
    [StructLayout(LayoutKind.Sequential)] public struct MSLLHOOK { public POINT Point; public uint Data, Flags, Time; public nuint Extra; }
    [StructLayout(LayoutKind.Sequential)] public struct KBDLLHOOK { public uint Vk, Scan, Flags, Time; public nuint Extra; }
    [StructLayout(LayoutKind.Sequential)] public struct MSG { public nint Window; public uint Message; public nint W, L; public uint Time; public POINT Point; }
    [StructLayout(LayoutKind.Sequential)] public struct BITMAPINFO { public int Size, Width, Height; public short Planes, Bits; public int Compression, ImageSize, XPels, YPels, Used, Important, Color; }
    public delegate bool EnumProc(nint window, nint data);
    public delegate nint HookProc(int code, nint w, nint l);

    [DllImport("user32")] public static extern nint GetForegroundWindow();
    [DllImport("user32")] public static extern bool SetForegroundWindow(nint window);
    [DllImport("user32")] public static extern bool BringWindowToTop(nint window);
    [DllImport("user32")] public static extern bool ShowWindow(nint window, int how);
    [DllImport("user32")] public static extern bool IsIconic(nint window);
    [DllImport("user32")] public static extern bool IsWindowVisible(nint window);
    [DllImport("user32")] public static extern bool IsWindow(nint window);
    [DllImport("user32")] public static extern bool EnumWindows(EnumProc each, nint data);
    [DllImport("user32")] public static extern uint GetWindowThreadProcessId(nint window, out uint process);
    [DllImport("user32")] public static extern bool AttachThreadInput(uint from, uint to, bool attach);
    [DllImport("kernel32")] public static extern uint GetCurrentThreadId();
    [DllImport("user32", CharSet = CharSet.Unicode)] static extern int GetWindowTextW(nint window, StringBuilder text, int most);
    [DllImport("user32", CharSet = CharSet.Unicode)] static extern int GetClassNameW(nint window, StringBuilder text, int most);
    [DllImport("user32", CharSet = CharSet.Unicode)] public static extern nint FindWindowW(string name, string? title);
    [DllImport("user32")] public static extern bool GetWindowRect(nint window, out RECT rect);
    [StructLayout(LayoutKind.Sequential)] struct LASTINPUT { public uint Size, Time; }
    [DllImport("user32")] static extern bool GetLastInputInfo(ref LASTINPUT info);
    /// <summary>Since the keyboard or mouse was last touched.</summary>
    public static TimeSpan Untouched { get { var i = new LASTINPUT { Size = 8 }; return GetLastInputInfo(ref i) ? TimeSpan.FromMilliseconds(unchecked((uint)Environment.TickCount - i.Time)) : TimeSpan.Zero; } }
    [DllImport("user32")] public static extern nint GetWindow(nint window, uint which);
    [DllImport("user32")] static extern nint WindowFromPoint(POINT point);
    [DllImport("user32")] static extern nint GetAncestor(nint window, uint which);
    /// <summary>The window a click there would reach, and the one that owns it.</summary>
    public static (nint Window, nint Owner) At(Spot p) { nint w = WindowFromPoint(new() { X = (int)p.X, Y = (int)p.Y }); return (GetAncestor(w, 2), GetAncestor(w, 3)); }
    [DllImport("dwmapi")] static extern int DwmGetWindowAttribute(nint window, int what, out int value, int size);
    [DllImport("dwmapi")] static extern int DwmGetWindowAttribute(nint window, int what, out RECT value, int size);
    [DllImport("user32", EntryPoint = "GetWindowLongPtrW")] public static extern nint GetWindowLong(nint window, int what);
    [DllImport("user32", EntryPoint = "SetWindowLongPtrW")] public static extern nint SetWindowLong(nint window, int what, nint value);
    [DllImport("user32")] public static extern bool SetWindowPos(nint window, nint after, int x, int y, int w, int h, uint flags);
    [DllImport("user32", SetLastError = true)] public static extern bool SetWindowDisplayAffinity(nint window, uint how);
    [DllImport("user32")] public static extern nint MonitorFromWindow(nint window, uint how);
    [DllImport("user32")] public static extern nint MonitorFromPoint(POINT point, uint how);
    [DllImport("user32")] public static extern bool GetMonitorInfoW(nint monitor, ref MONITORINFO info);
    [DllImport("shcore")] public static extern int GetDpiForMonitor(nint monitor, int type, out uint x, out uint y);
    [DllImport("user32")] public static extern bool GetCursorPos(out POINT point);
    [DllImport("user32")] public static extern int GetSystemMetrics(int what);
    [DllImport("user32", SetLastError = true)] public static extern uint SendInput(uint count, INPUT[] inputs, int size);
    [DllImport("user32")] public static extern short VkKeyScanExW(char c, nint layout);
    [DllImport("user32")] public static extern nint GetKeyboardLayout(uint thread);
    [DllImport("user32")] public static extern uint MapVirtualKeyExW(uint code, uint how, nint layout);
    [DllImport("user32")] public static extern bool RegisterHotKey(nint window, int id, uint mods, uint vk);
    [DllImport("user32")] public static extern bool UnregisterHotKey(nint window, int id);
    [DllImport("user32", SetLastError = true)] public static extern nint SetWindowsHookExW(int kind, HookProc proc, nint module, uint thread);
    [DllImport("user32")] public static extern bool UnhookWindowsHookEx(nint hook);
    [DllImport("user32")] public static extern nint CallNextHookEx(nint hook, int code, nint w, nint l);
    [DllImport("user32")] public static extern int GetMessageW(out MSG message, nint window, uint min, uint max);
    [DllImport("user32")] public static extern bool PostThreadMessageW(uint thread, uint message, nint w, nint l);
    [DllImport("kernel32", CharSet = CharSet.Unicode)] public static extern nint GetModuleHandleW(string? name);
    [DllImport("user32")] public static extern nint GetDC(nint window);
    [DllImport("user32")] public static extern int ReleaseDC(nint window, nint dc);
    [DllImport("gdi32")] public static extern nint CreateCompatibleDC(nint dc);
    [DllImport("gdi32")] public static extern bool DeleteDC(nint dc);
    [DllImport("gdi32")] public static extern nint CreateDIBSection(nint dc, ref BITMAPINFO info, uint usage, out nint bits, nint section, uint offset);
    [DllImport("gdi32")] public static extern nint SelectObject(nint dc, nint thing);
    [DllImport("gdi32")] public static extern bool DeleteObject(nint thing);
    [DllImport("gdi32", SetLastError = true)] public static extern bool BitBlt(nint to, int x, int y, int w, int h, nint from, int fx, int fy, uint how);
    [DllImport("kernel32")] public static extern nint OpenProcess(uint access, bool inherit, uint id);
    [DllImport("kernel32")] public static extern bool CloseHandle(nint handle);
    [DllImport("advapi32", SetLastError = true)] public static extern bool OpenProcessToken(nint process, uint access, out nint token);
    [DllImport("advapi32")] public static extern bool GetTokenInformation(nint token, int what, out int value, int size, out int used);
    [DllImport("kernel32", CharSet = CharSet.Unicode)] static extern bool QueryFullProcessImageNameW(nint process, uint flags, StringBuilder name, ref int size);
    [DllImport("shlwapi", CharSet = CharSet.Unicode)] static extern int AssocQueryStringW(uint flags, int what, string about, string? extra, StringBuilder? result, ref int size);
    [DllImport("winmm")] public static extern uint timeBeginPeriod(uint ms);

    public static string Title(nint window) { var t = new StringBuilder(512); GetWindowTextW(window, t, t.Capacity); return t.ToString(); }
    public static string ClassName(nint window) { var t = new StringBuilder(256); GetClassNameW(window, t, t.Capacity); return t.ToString(); }
    public static uint ProcessOf(nint window) { GetWindowThreadProcessId(window, out var id); return id; }
    /// <summary>Store apps leave invisible windows about.</summary>
    public static bool Shown(nint window) => IsWindowVisible(window) && (DwmGetWindowAttribute(window, 14, out int cloaked, 4) != 0 || cloaked == 0);
    /// <summary>Without the invisible border for resizing.</summary>
    public static Box Bounds(nint window) => DwmGetWindowAttribute(window, 9, out RECT r, Marshal.SizeOf<RECT>()) == 0 || GetWindowRect(window, out r) ? r.Box : default;
    public static string? ExePath(uint process)
    {
        nint h = OpenProcess(0x1000, false, process); if (h == 0) return null;
        try { int size = 1024; var name = new StringBuilder(size); return QueryFullProcessImageNameW(h, 0, name, ref size) ? name.ToString() : null; } finally { CloseHandle(h); }
    }
    /// <summary>Windows drops input from an ordinary app to one that runs as administrator.</summary>
    public static bool Elevated(uint process)
    {
        nint h = OpenProcess(0x1000, false, process); if (h == 0) return false;
        try
        {
            if (!OpenProcessToken(h, 8, out var token)) return Marshal.GetLastWin32Error() == 5;
            try { return GetTokenInformation(token, 20, out int up, 4, out _) && up != 0; } finally { CloseHandle(token); }
        }
        finally { CloseHandle(h); }
    }
    public static string? BrowserPath()
    {
        int size = 1024; var path = new StringBuilder(size);
        return AssocQueryStringW(0x1000, 2, "https", "open", path, ref size) == 0 ? path.ToString() : null;
    }
}

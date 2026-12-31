using System.Diagnostics;
using System.Runtime.InteropServices;
namespace Kestrel;

/// <summary>Notices its owner's own mouse and Esc key during a call. Off at any other time.</summary>
sealed class Hooks(Func<Phase> phase, Func<Spot, bool> onOverlay, Action clear, Action<TakeOver.Action> act) : IDisposable
{
    readonly TakeOver watch = new(); readonly SynchronizationContext home = SynchronizationContext.Current!;
    uint thread; Native.HookProc? mouse, keys; bool escapeDown;
    static double Now => Stopwatch.GetTimestamp() / (double)Stopwatch.Frequency;
    public bool Running => thread != 0;

    public void Start()
    {
        if (Running) return;
        watch.Reset(); var ready = new ManualResetEventSlim();
        // Windows gives up on a hook whose thread is busy, so this one does nothing else.
        var t = new Thread(() =>
        {
            mouse = OnMouse; keys = OnKey; nint module = Native.GetModuleHandleW(null);
            nint a = Native.SetWindowsHookExW(14, mouse, module, 0), b = Native.SetWindowsHookExW(13, keys, module, 0);
            thread = Native.GetCurrentThreadId(); ready.Set();
            while (Native.GetMessageW(out _, 0, 0, 0) > 0) { }
            Native.UnhookWindowsHookEx(a); Native.UnhookWindowsHookEx(b);
        }) { IsBackground = true, Priority = ThreadPriority.AboveNormal };
        t.Start(); ready.Wait(2000);
    }
    public void Stop() { if (thread != 0) Native.PostThreadMessageW(thread, 0x12, 0, 0); thread = 0; }
    public void ClearMovement() => watch.ClearMovement();
    public void Dispose() => Stop();

    void Tell(Func<TakeOver.Action> judge) => home.Post(_ => { if (Running && judge() is not TakeOver.Action.None and var a) act(a); }, null);
    double lastMove;
    nint OnMouse(int code, nint w, nint l)
    {
        if (code >= 0)
        {
            var m = Marshal.PtrToStructure<Native.MSLLHOOK>(l); double now = Now; var at = new Spot(m.Point.X, m.Point.Y);
            if (m.Extra != (nuint)Mark.Value)
            {
                if (w == 0x200) { if (now - lastMove > 0.015) { lastMove = now; double scale = Screen.At(m.Point.X, m.Point.Y).Scale; Tell(() => watch.Move(new(at.X / scale, at.Y / scale), now, phase())); } }
                else if (w is 0x201 or 0x204 or 0x207) Tell(() => { clear(); return watch.Click(onOverlay(at), phase()); });
                else if (w is 0x20A or 0x20E) home.Post(_ => clear(), null);
            }
        }
        return Native.CallNextHookEx(0, code, w, l);
    }
    nint OnKey(int code, nint w, nint l)
    {
        if (code >= 0)
        {
            var k = Marshal.PtrToStructure<Native.KBDLLHOOK>(l);
            if (k.Vk == 0x1B && k.Extra != (nuint)Mark.Value)
            {
                bool down = w is 0x100 or 0x104; double now = Now;
                // Holding it down repeats it.
                if (down && !escapeDown) Tell(() => watch.EscapeDown(now, phase()));
                escapeDown = down;
            }
        }
        return Native.CallNextHookEx(0, code, w, l);
    }
}

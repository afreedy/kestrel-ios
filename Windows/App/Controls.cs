using System.Runtime.InteropServices;
using Interop.UIAutomationClient;
namespace Kestrel;

/// <summary>What apps say about their own controls, through UI Automation.</summary>
static class Controls
{
    public sealed record Node(ScreenItem Item, IUIAutomationElement Element, int Type, bool Enabled, bool Secret);
    public sealed record Focus(bool Known, bool Editable, bool Secret, string? Role, string? Label, Box? Box, string? Value, IUIAutomationElement? Element = null);

    // UIA_…PropertyId, …PatternId and …ControlTypeId.
    const int Name = 30005, Rect = 30001, Kind = 30003, Enabled = 30010, Offscreen = 30022, Password = 30019, Help = 30013, HasToggle = 30041, ToggleIs = 30086, HasSelect = 30036, SelectedIs = 30079;
    const int InvokeId = 10000, ValueId = 10002, ExpandId = 10005, SelectId = 10010, ToggleId = 10015, TextId = 10014;
    public const int Button = 50000, CheckBox = 50002, ComboBox = 50003, Edit = 50004, Link = 50005, ListItem = 50007, MenuItem = 50011, Radio = 50013, Slider = 50015, Spinner = 50016, TabItem = 50019, Text = 50020, TreeItem = 50024, DataItem = 50029, Document = 50030, Split = 50031;
    static readonly HashSet<int> usable = [Button, CheckBox, ComboBox, Edit, Link, ListItem, MenuItem, Radio, Slider, Spinner, TabItem, TreeItem, DataItem, Split];

    static readonly CUIAutomation8 uia = Make();
    static readonly IUIAutomationCacheRequest wanted = Wanted();
    static readonly IUIAutomationCondition seen = uia.CreateAndCondition(uia.ControlViewCondition, uia.CreatePropertyCondition(Offscreen, false));
    static readonly SemaphoreSlim walking = new(2, 2);
    static CUIAutomation8 Make()
    {
        var made = new CUIAutomation8();
        // An app that hangs mustn't hang Kestrel.
        ((IUIAutomation2)made).ConnectionTimeout = 700; ((IUIAutomation2)made).TransactionTimeout = 1500;
        return made;
    }
    static IUIAutomationCacheRequest Wanted()
    {
        var r = uia.CreateCacheRequest();
        foreach (var p in new[] { Name, Rect, Kind, Enabled, Password, Help, HasToggle, ToggleIs, HasSelect, SelectedIs }) r.AddProperty(p);
        r.TreeScope = TreeScope.TreeScope_Element;
        return r;
    }

    /// <summary>Everything with a name in these windows. Null when they take longer than there is.</summary>
    public static async Task<List<Node>?> Walk(IReadOnlyList<nint> windows, Box display, int budgetMs, CancellationToken stop)
    {
        if (!await walking.WaitAsync(Math.Min(budgetMs, 150), stop)) return null;
        var work = Task.Run(() => { try { return windows.SelectMany(w => One(w, display)).ToList(); } finally { walking.Release(); } }, CancellationToken.None);
        return await Task.WhenAny(work, Task.Delay(budgetMs, stop)) == work ? await work : null;
    }
    /// <summary>More than this in one window isn't read.</summary>
    public const int Most = 3000;
    static List<Node> One(nint window, Box display)
    {
        var nodes = new List<Node>();
        try
        {
            var all = uia.ElementFromHandle(window).FindAllBuildCache(TreeScope.TreeScope_Subtree, seen, wanted);
            for (int i = 0, n = Math.Min(all.Length, Most); i < n; i++) if (Read(all.GetElement(i), display) is { } node) nodes.Add(node);
        }
        catch (Exception e) when (Gone(e)) { }
        return nodes;
    }
    static Node? Read(IUIAutomationElement e, Box display)
    {
        int type = e.CachedControlType;
        if (type != Text && !usable.Contains(type)) return null;
        var name = (e.CachedName ?? "").Trim();
        if (name.Length == 0) name = (e.CachedHelpText ?? "").Trim();
        if (name.Length == 0) return null;
        var r = e.CachedBoundingRectangle;
        if (new Box(r.left, r.top, r.right - r.left, r.bottom - r.top).Shared(display) is not { W: > 2, H: > 2 } box) return null;
        bool toggles = e.GetCachedPropertyValue(HasToggle) is true, picks = e.GetCachedPropertyValue(HasSelect) is true, picked = picks && e.GetCachedPropertyValue(SelectedIs) is true;
        bool? on = toggles ? e.GetCachedPropertyValue(ToggleIs) is int s && s != 2 ? s == 1 : null : type == Radio && picks ? picked : null;
        var item = new ScreenItem(name.Length > 300 ? name[..300] : name, new((box.X - display.X) / display.W, (box.Y - display.Y) / display.H, box.W / display.W, box.H / display.H), type != Text, on, picked);
        return new(item, e, type, e.CachedIsEnabled != 0, e.CachedIsPassword != 0);
    }
    static bool Gone(Exception e) => e is COMException or InvalidOperationException or TimeoutException or UnauthorizedAccessException or InvalidCastException;
    static T? Try<T>(Func<T?> read) { try { return read(); } catch (Exception e) when (Gone(e)) { return default; } }

    /// <summary>On, off, or not known.</summary>
    public static bool? State(Node node) => Try(() =>
        node.Element.GetCurrentPattern(ToggleId) is IUIAutomationTogglePattern t ? t.CurrentToggleState switch { ToggleState.ToggleState_On => true, ToggleState.ToggleState_Off => false, _ => (bool?)null }
        : node.Element.GetCurrentPattern(SelectId) is IUIAutomationSelectionItemPattern s ? s.CurrentIsSelected != 0 : null);

    /// <summary>Asks the control to change itself. Only No leaves it to the mouse.</summary>
    public static Task<Pressed> Flip(Node node, bool to) => Task.Run(() => Aiming.Press(() =>
        node.Element.GetCurrentPattern(ToggleId) is IUIAutomationTogglePattern t ? t.Toggle
        : to && node.Element.GetCurrentPattern(SelectId) is IUIAutomationSelectionItemPattern s ? s.Select : null, Gone));
    /// <summary>Opens or chooses a menu item without the mouse. Only No leaves it to the mouse.</summary>
    public static async Task<Pressed> Choose(Node node, bool last)
    {
        var work = Task.Run(() => Aiming.Press(() =>
            !last && node.Element.GetCurrentPattern(ExpandId) is IUIAutomationExpandCollapsePattern x ? x.Expand
            : node.Element.GetCurrentPattern(InvokeId) is IUIAutomationInvokePattern i ? i.Invoke : null, Gone));
        // An item that opens a dialog may not answer until the dialog closes.
        return await Task.WhenAny(work, Task.Delay(500)) != work ? Pressed.Yes : await work;
    }
    public static bool Same(IUIAutomationElement? a, IUIAutomationElement? b) => a is not null && b is not null && Try(() => uia.CompareElements(a, b) != 0);
    /// <summary>What has the keys, without reading anything in it.</summary>
    public static Task<IUIAutomationElement?> Holder() => Task.Run(() => Try(() => uia.GetFocusedElement()));

    static (nint Window, IUIAutomationElement Element)? held;
    /// <summary>Remembers what had the keys, right before Kestrel's own text field takes them.</summary>
    public static void Hold(nint window)
    {
        held = null;
        var work = Task.Run(() => Try(() => uia.GetFocusedElement() is { } e && e.CurrentProcessId != Environment.ProcessId ? e : null));
        if (work.Wait(60) && work.Result is { } e) held = (window, e);
    }
    /// <summary>What the owner selected there. Never a password, and only the start of something long.</summary>
    public static async Task<string?> Selected(nint window)
    {
        var work = Task.Run(() => Try(() =>
        {
            var e = uia.GetFocusedElement();
            // The owner is typing to Kestrel. What they selected is still in the app behind it.
            if (e is null || e.CurrentProcessId == Environment.ProcessId) e = held is { } h && h.Window == window ? h.Element : null;
            if (e is null || e.CurrentIsPassword != 0 || e.GetCurrentPattern(TextId) is not IUIAutomationTextPattern t) return null;
            return t.GetSelection() is { Length: > 0 } all ? all.GetElement(0).GetText(Prompt.MostSelected + 1)?.Trim() : null;
        }));
        return await Task.WhenAny(work, Task.Delay(150)) == work ? await work : null;
    }

    public static async Task<Focus> Focused(uint process, Box display)
    {
        var work = Task.Run(() => Try(() =>
        {
            var e = uia.GetFocusedElement(); if (e is null) return null;
            int type = e.CurrentControlType; bool secret = e.CurrentIsPassword != 0;
            var value = e.GetCurrentPattern(ValueId) as IUIAutomationValuePattern; bool locked = value is not null && value.CurrentIsReadOnly != 0;
            bool editable = !secret && type switch { Edit => !locked, Document => value is null ? e.GetCurrentPattern(TextId) is not null && e.CurrentIsKeyboardFocusable != 0 : !locked, ComboBox or Spinner => value is not null && !locked, _ => value is not null && !locked && e.GetCurrentPattern(TextId) is not null };
            var r = e.CurrentBoundingRectangle; string label = (e.CurrentName ?? "").Trim(), role = e.CurrentLocalizedControlType ?? "control";
            Box? box = new Box(r.left, r.top, r.right - r.left, r.bottom - r.top).Shared(display) is { } b ? new((b.X - display.X) / display.W, (b.Y - display.Y) / display.H, b.W / display.W, b.H / display.H) : null;
            return new Focus(true, editable, secret, role, label.Length > 0 ? Step.Cut(label, 120) : null, box, secret || value is null ? null : value.CurrentValue, e);
        }));
        var none = new Focus(false, false, false, null, null, null, null);
        return await Task.WhenAny(work, Task.Delay(500)) == work ? await work ?? none : none;
    }
}

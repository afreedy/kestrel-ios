namespace Kestrel;

/// <summary>Whether asking a control to change itself did it. Maybe is never tried another way, or it could happen twice.</summary>
public enum Pressed { No, Yes, Maybe }

/// <summary>Whether input lands where it was aimed. No screen in here, so tests can cover it.</summary>
public static class Aiming
{
    /// <summary>Finds the way to press first. Trouble then means nothing was sent. Trouble after that says nothing.</summary>
    public static Pressed Press(Func<Action?> find, Func<Exception, bool> expected)
    {
        Action? press;
        try { press = find(); } catch (Exception e) when (expected(e)) { return Pressed.No; }
        if (press is null) return Pressed.No;
        try { press(); return Pressed.Yes; } catch (Exception e) when (expected(e)) { return Pressed.Maybe; }
    }

    /// <summary>The focused control after a click on a field. Moved: something else had the keys before.</summary>
    public readonly record struct Focus(bool Editable, Box? Box, bool Target = false, bool Moved = false);

    /// <summary>Typing belongs here. False while focus may still be on its way.
    /// `field` when what was clicked is known to take text, rather than a label or a word on screen.</summary>
    public static bool Lands(Focus focus, Spot at, bool field)
    {
        if (focus.Target || focus.Box?.Has(at) == true && (focus.Editable || !field)) return true;
        return focus.Editable && !Elsewhere(focus, at, field);
    }
    /// <summary>Another field on screen still has the keys, so the click didn't take.
    /// Some editors take keys through a tiny field off to the side, which is no evidence of that.</summary>
    public static bool Elsewhere(Focus focus, Spot from, bool field) =>
        focus is { Editable: true, Target: false, Moved: false, Box: { W: > 0.012, H: > 0.008 } box } && !box.Has(from) && (field || !box.Grow(0.04).Has(from));
}

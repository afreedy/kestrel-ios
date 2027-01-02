import CoreGraphics

/// Whether input would land where it was aimed. No screen in here, so tests can cover it.
enum MacAim {
    /// How much of an event sequence had gone out when it ended.
    enum Posted: Equatable, Sendable { case all, some, none }

    /// The focused element after a click on a field.
    struct Focus: Equatable {
        var editable: Bool
        var box: CGRect?
        /// It is the very element that was clicked.
        var target = false
        /// Something else had the keys before the click.
        var moved = false
    }

    /// Typing belongs here. False while focus may still be on its way.
    /// `field` is there when what was clicked is known to take text, rather than a label or a word on screen.
    static func lands(_ focus: Focus, at spot: CGPoint, field: Bool) -> Bool {
        if focus.target { return true }
        if let box = focus.box, box.contains(spot), focus.editable || !field { return true }
        guard focus.editable else { return false }
        return !elsewhere(focus, from: spot, field: field)
    }

    /// Another field on screen still has the keys, so the click didn't take.
    /// Editors such as Google Docs take keys through a tiny field off to the side, which is no evidence of that.
    static func elsewhere(_ focus: Focus, from spot: CGPoint, field: Bool) -> Bool {
        guard focus.editable, !focus.target, !focus.moved, let box = focus.box,
              box.width > 0.012, box.height > 0.008, !box.contains(spot) else { return false }
        return field || !near(box, spot)
    }

    static func near(_ box: CGRect, _ spot: CGPoint) -> Bool { box.insetBy(dx: -0.04, dy: -0.04).contains(spot) }
}

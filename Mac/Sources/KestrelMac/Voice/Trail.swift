import Foundation

/// What was on the screen during one request. A click that works isn't yet progress:
/// it has to lead somewhere this request hasn't been.
struct Trail {
    /// Moving pictures always look new. The same steps may go on that long with nothing else new.
    static let patience = 40
    private var words = Set<String>(), pictures = [[UInt8]](), done = Set<String>(), onlyPicture = 0

    /// Whether this screen shows anything new. `steps` are what was just done to get here.
    mutating func leads(to look: MacLook, outline: [UInt8], after steps: [String]) -> Bool {
        var fresh = false
        for word in Self.words(look) where words.insert(word).inserted { fresh = true }
        let picture = !pictures.contains { !ScreenPatch.differs($0, outline) }
        if picture { pictures.append(outline) }
        let other = !steps.isEmpty && done.insert(steps.joined(separator: "\n")).inserted
        if fresh || (picture && other) { onlyPicture = 0; return true }
        guard picture else { return false }
        onlyPicture += 1
        return onlyPicture <= Self.patience
    }

    private static func words(_ look: MacLook) -> [String] {
        ["app \(look.app)", "window \(untimed(look.window ?? ""))", "focus \(look.focus ?? "")"]
            + look.items.map { "\(untimed($0.words)) \($0.on.map(String.init) ?? "") \($0.picked)" }
    }
    /// A clock or a playing video says something new every second.
    private static func untimed(_ text: String) -> String {
        text.replacing(#/\d{1,2}(:\d{2})+/#, with: "")
    }
}

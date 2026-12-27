import Foundation

/// Only whole, explicit requests can enter this path.
enum MacCommand {
    case step(MacStep)
    case browserKeys(String)
    case repeatScroll(MacStep.Far?)

    static func read(_ words: String) -> MacCommand? {
        guard !words.contains("?") else { return nil }
        let words = RouteMemory.key(words)
        let shortcuts = [
            "open a new tab": "cmd+t", "open new tab": "cmd+t", "reopen closed tab": "cmd+shift+t",
            "focus address bar": "cmd+l", "go to address bar": "cmd+l", "refresh page": "cmd+r",
            "switch to next tab": "ctrl+tab", "switch to previous tab": "ctrl+shift+tab",
            "new tab": "cmd+t", "next tab": "ctrl+tab", "previous tab": "ctrl+shift+tab",
            "go back": "cmd+[", "go forward": "cmd+]", "reload": "cmd+r",
            "reload page": "cmd+r", "find": "cmd+f", "find on this page": "cmd+f",
        ]
        if let chord = shortcuts[words] { return .browserKeys(chord) }
        if let scroll = PhoneMove.scrollCommand(words), let way = MacStep.Way(rawValue: scroll.way) {
            return .step(MacStep(act: .scroll(way, MacStep.Far(rawValue: scroll.far) ?? .half, at: nil)))
        }
        switch words {
        case "scroll again", "another page", "scroll another page", "one more page": return .repeatScroll(.page)
        case "a little more", "scroll a little more": return .repeatScroll(.little)
        default: break
        }
        if case .open(let name) = PhoneMove.instant(words) {
            return .step(MacStep(act: .open(name)))
        }
        if let direct = PlanExecutor.directStep(words), case .tap(let target) = direct.act,
           let label = target.words, RouteMemory.safeLabel(label) {
            return .step(MacStep(act: .click(.init(words: label), .left)))
        }
        return nil
    }
}

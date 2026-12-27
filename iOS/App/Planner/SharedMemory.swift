import Foundation

enum SharedMemory {
    static let unavailable = "I couldn’t confirm that shared memory request. Check that the Mac bridge is running with shared memory enabled."
    static let unpaired = "Pair with your Mac bridge to use shared memory."

    static func matches(_ words: String) -> Bool {
        let text = words.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.range(of: #"^(remember that\b|my name is\b|(?:today|yesterday) i\b|what(?: is|'s|’s|s) my name[.!?]*$|what did i do (?:today|yesterday|two days ago|on \d{4}-\d{2}-\d{2})[.!?]*$|what do you remember(?: about\b|[.!?]*$)|forget (?:my name|all my shared memories)[.!?]*$)"#,
                          options: [.regularExpression, .caseInsensitive]) != nil
    }

    static func reply(to words: String, through pair: MacPair) async throws -> String {
        let turn = ModelTurn(rules: "", messages: [.init(owner: true, words)])
        var reply: String?
        for try await answer in MacLink.ask(pair, kind: "memory", turn, model: "", effort: nil) {
            if case .text(let text) = answer { reply = text }
        }
        return reply ?? unavailable
    }
}

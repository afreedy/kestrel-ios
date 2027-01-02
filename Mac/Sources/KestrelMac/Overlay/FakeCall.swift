import AppKit
import Foundation

/// Demo `MacCallControl` shipped for `--demo`, walking through all phases of `CallState`.
@MainActor
final class FakeCall: MacCallControl {
    private let state: CallState
    private let pinnedPhase: String?
    private var scriptTask: Task<Void, Never>?
    private var resumeContinuation: CheckedContinuation<Void, Never>?

    var muted: Bool {
        get { state.muted }
        set {
            state.muted = newValue
            if newValue { state.level = 0 }
        }
    }

    init(state: CallState, pinnedPhase: String? = nil) {
        self.state = state
        self.pinnedPhase = pinnedPhase
    }

    func start() async {
        scriptTask?.cancel()
        state.steps = 0
        state.heard = ""
        state.step = ""
        state.reply = ""
        state.pointer = nil
        state.pointing = .move

        if let pinnedPhase {
            applyPinnedPhase(pinnedPhase)
            return
        }

        scriptTask = Task { @MainActor [weak self] in
            await self?.runWalkthrough()
        }
    }

    func hangUp() {
        scriptTask?.cancel()
        scriptTask = nil
        resumeContinuation?.resume()
        resumeContinuation = nil
        state.phase = .idle
        state.level = 0
        state.heard = ""
        state.step = ""
        state.reply = ""
        state.pointer = nil
    }

    func say(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        scriptTask?.cancel()
        scriptTask = Task { @MainActor [weak self] in
            guard let self else { return }
            self.state.heard = trimmed
            self.state.reply = ""
            self.state.phase = .thinking
            self.state.step = "Understanding “\(trimmed.prefix(34))”"
            try? await Task.sleep(for: .milliseconds(900))
            guard !Task.isCancelled else { return }
            self.state.phase = .acting
            self.state.step = "Working on “\(trimmed.prefix(32))”"
            self.state.steps += 1
            let anchor = self.demoScreenAnchor()
            self.state.pointing = .move
            self.state.pointer = CGPoint(x: anchor.x + 60, y: anchor.y + 40)
            try? await Task.sleep(for: .milliseconds(650))
            guard !Task.isCancelled else { return }
            self.state.pointing = .press
            try? await Task.sleep(for: .milliseconds(550))
            guard !Task.isCancelled else { return }
            self.state.pointer = nil
            self.state.phase = .speaking
            self.state.step = ""
            self.state.reply = "Done. I handled “\(trimmed)”."
            try? await Task.sleep(for: .seconds(2.2))
            guard !Task.isCancelled else { return }
            self.state.phase = .listening
            self.state.heard = ""
        }
    }

    func pause() {
        guard state.live else { return }
        state.phase = .paused
        state.pointer = nil
        state.level = 0
    }

    func resume() {
        guard state.phase == .paused else { return }
        state.phase = .acting
        resumeContinuation?.resume()
        resumeContinuation = nil
    }

    private func waitIfPaused() async {
        guard state.phase == .paused else { return }
        await withCheckedContinuation { cont in
            resumeContinuation = cont
        }
    }

    private func demoScreenAnchor() -> CGPoint {
        let frame = NSScreen.main?.frame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        return CGPoint(x: frame.midX, y: frame.height * 0.36)
    }

    private func runWalkthrough() async {
        let anchor = demoScreenAnchor()

        // 1. Starting
        state.phase = .starting
        try? await Task.sleep(for: .milliseconds(900))
        guard !Task.isCancelled else { return }

        // 2. Listening with live voice level + transcript
        state.phase = .listening
        let phrases = [
            "Open Notes",
            "Open Notes and start",
            "Open Notes and start a grocery list with milk, eggs, and coffee",
        ]
        for (i, phrase) in phrases.enumerated() {
            state.heard = phrase
            for tick in 0..<8 {
                guard !Task.isCancelled else { return }
                await waitIfPaused()
                state.level = state.muted ? 0 : (0.35 + 0.55 * abs(sin(Double(i * 8 + tick) * 0.55)))
                try? await Task.sleep(for: .milliseconds(110))
            }
        }
        state.level = 0

        // 3. Thinking
        await waitIfPaused()
        guard !Task.isCancelled else { return }
        state.phase = .thinking
        state.heard = ""
        state.step = "Looking at the screen"
        try? await Task.sleep(for: .milliseconds(1200))
        guard !Task.isCancelled else { return }

        // 4. Acting with pointer gliding + press ring + step flicks
        await waitIfPaused()
        state.phase = .acting
        state.step = "Click New Note"
        state.steps += 1
        state.pointing = .move
        state.pointer = CGPoint(x: anchor.x - 140, y: anchor.y + 40)
        try? await Task.sleep(for: .milliseconds(800))
        guard !Task.isCancelled else { return }

        await waitIfPaused()
        state.pointing = .press
        state.pointer = CGPoint(x: anchor.x - 20, y: anchor.y + 110)
        try? await Task.sleep(for: .milliseconds(900))
        guard !Task.isCancelled else { return }

        await waitIfPaused()
        state.step = "Type “Milk, eggs, coffee”"
        state.steps += 1
        state.pointing = .type
        state.pointer = CGPoint(x: anchor.x + 110, y: anchor.y + 140)
        try? await Task.sleep(for: .milliseconds(1200))
        guard !Task.isCancelled else { return }

        // 5. Paused briefly
        state.pointer = nil
        state.phase = .paused
        try? await Task.sleep(for: .milliseconds(1800))
        guard !Task.isCancelled else { return }

        // 6. Speaking multi-line reply (bird brakes)
        state.phase = .speaking
        state.step = ""
        state.reply = "Done. I created a new note called Grocery list with milk, eggs, and coffee. Would you like me to add anything else, or share it with your family list?"
        try? await Task.sleep(for: .seconds(3.5))
        guard !Task.isCancelled else { return }

        // 7. Back to listening ready for next request
        state.phase = .listening
        state.heard = ""
        while !Task.isCancelled {
            state.level = state.muted ? 0 : 0.12
            try? await Task.sleep(for: .milliseconds(500))
        }
    }

    private func applyPinnedPhase(_ name: String) {
        let anchor = demoScreenAnchor()
        switch name.lowercased() {
        case "starting":
            state.phase = .starting
        case "listening":
            state.phase = .listening
            state.level = 0.68
            state.heard = "Open Notes and start a grocery list with milk, eggs, and coffee"
        case "compact":
            state.phase = .listening
            state.level = 0.45
            state.heard = ""
        case "thinking":
            state.phase = .thinking
            state.heard = "Open Notes and start a shopping list"
        case "acting":
            state.phase = .acting
            state.step = "Click New Note"
            state.steps = 2
            state.pointing = .press
            state.pointer = CGPoint(x: anchor.x, y: anchor.y + 40)
        case "paused":
            state.phase = .paused
        case "speaking":
            state.phase = .speaking
            state.reply = "Done. I created a new note called Grocery list with milk, eggs, and coffee. Would you like me to add anything else?"
        case "long", "long-reply":
            state.phase = .speaking
            state.reply = "Done. I created a new note called Grocery list with milk, eggs, sourdough bread, and coffee beans. I also pinned it to the top of your Notes folder so it is easy to find on your iPhone later. Would you like me to share it with your family list so everyone can check items off at the store?"
        case "failed":
            state.phase = .failed("Screen Recording permission is off. Turn it on in Settings.")
        default:
            state.phase = .listening
        }
    }

    nonisolated static let demoAccounts: [MacAccount] = [
        MacAccount(maker: "codex", service: "Codex", account: "main", name: "Personal", email: "me@example.com", plan: "Plus"),
        MacAccount(maker: "codex", service: "Codex", account: "work", name: "Work", email: "me@work.example", plan: "Team"),
    ]

    nonisolated static let demoModels: [ModelChoice] = [
        ModelChoice(id: "claude:sonnet", name: "Claude Sonnet", maker: "Claude", efforts: ["low", "medium", "high"]),
        ModelChoice(id: "codex:gpt-5", name: "GPT-5", maker: "Codex", efforts: ["none", "low", "medium", "high"], fast: true),
        ModelChoice(id: "gemini-3.6-flash", name: "Gemini Flash", maker: "Google", efforts: ["minimal", "low", "medium"]),
    ]
}

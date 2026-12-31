import Foundation

/// A single-use, expiring task package that moves an active task between the owner's
/// paired Kestrel devices (iPhone/iPad <-> Mac). Moves the task's intent, progress,
/// uncertainties, and useful details — never screenshots or passwords.
struct TaskHandoff: Codable, Equatable, Sendable {
    static let currentVersion = 1
    static let defaultTTLSeconds = 600

    enum Target: String, Codable, Equatable, Sendable {
        case mac, phone, ipad, windows

        var displayName: String {
            switch self {
            case .mac: "Mac"
            case .phone: "iPhone"
            case .ipad: "iPad"
            case .windows: "PC"
            }
        }

        static func parse(_ raw: String?, default fallback: Target = .mac) -> Target? {
            guard let cleaned = raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !cleaned.isEmpty else {
                return fallback
            }
            switch cleaned {
            case "mac", "macbook", "computer", "desktop", "laptop": return .mac
            case "phone", "iphone", "mobile": return .phone
            case "ipad", "tablet": return .ipad
            case "windows", "pc": return .windows
            default: return nil
            }
        }
    }

    enum StepStatus: String, Codable, Equatable, Sendable {
        case done, notDone, unsure
    }

    struct StepRecord: Codable, Equatable, Sendable {
        var action: String
        var status: StepStatus
        var note: String?
    }

    struct Exchange: Codable, Equatable, Sendable {
        var owner: Bool
        var text: String
    }

    /// What the planner emits in a `{"do":"handoff", ...}` step before the device
    /// merges deterministic execution history and metadata.
    struct Draft: Equatable, Sendable {
        var target: Target = .mac
        var summary: String
        var goal: String
        var done: [String] = []
        var left: [String] = []
        var unsure: [String] = []
        var details: [String] = []
        var caveat: String? = nil
    }

    var version: Int = TaskHandoff.currentVersion
    var id: String
    var sourceDevice: String
    var sourceApp: String?
    var target: Target
    var createdAt: Int
    var expiresAt: Int
    var originalRequest: String
    var summary: String
    var goal: String
    var done: [String]
    var left: [String]
    var unsure: [String]
    var details: [String]
    var caveat: String?
    var recordedSteps: [StepRecord]
    var conversation: [Exchange]

    /// Prompt rules for the iPhone/iPad planner so natural phrasing ("continue on my Mac",
    /// "finish this on my laptop", "do this on my Mac") packages the active task cleanly.
    static let rules = """
        DEVICE HANDOFF
        {"do":"handoff","target":"mac","summary":"Find the 9:40 flight and fill in the booking form.","goal":"Find the 9:40 flight to Tokyo and fill in passenger details","done":["Searched SIN to NRT"],"left":["Open the booking page on Mac","Fill in passenger details"],"unsure":[],"details":["URL: https://example.com/flight","Flight: SQ638 09:40"],"caveat":"The unsaved draft on this device won't carry over."}
        - Use handoff when the owner asks to continue, finish, move, or do a task on their Mac or computer (for example "continue on my Mac", "finish this on my Mac", "hand this off to my Mac", or "do this on my Mac").
        - Put completed steps in "done", remaining steps in "left", and any step whose outcome is uncertain in "unsure". Include useful visible details from the screen or conversation (URLs, names, dates, search queries, choices) in "details" so the Mac can pick up without repeating questions. Put anything stuck on this device (an unsaved draft or a phone-only app) in "caveat".
        - Never put passwords, passcodes, card numbers, or verification codes in a handoff.
        - Emit handoff as the final line of your plan with no actions after it.
        """

    /// Prompt rules for the Mac planner so natural phrasing ("continue on my phone",
    /// "finish this on my iPhone", "hand this off to my iPad") packages the active task cleanly.
    static let macRules = """
        DEVICE HANDOFF
        {"do":"handoff","target":"phone","summary":"Finish messaging Alex about dinner at 7:30.","goal":"Open Messages on iPhone and send Alex the dinner time 7:30 at Ramen House","done":["Checked calendar for Friday evening"],"left":["Open Messages on iPhone","Send Alex the dinner time"],"unsure":[],"details":["Contact: Alex","Time: Friday 7:30 PM","Place: Ramen House"],"caveat":"Any unsaved draft in a Mac app won't carry over."}
        - Use handoff when the owner asks to continue, finish, move, or do a task on their iPhone, phone, or iPad (for example "continue on my phone", "finish this on my iPhone", "hand this off to my iPad", or "do this on my phone"). Set "target" to "phone" for iPhone/phone or "ipad" for iPad.
        - Put completed steps in "done", remaining steps in "left", and any step whose outcome is uncertain in "unsure". Include useful visible details from the screen or conversation (URLs, names, dates, search queries, choices) in "details" so the iPhone or iPad can pick up without repeating questions. Put anything stuck on this Mac (a local file, unsaved draft, or Mac-only app) in "caveat".
        - Never put passwords, passcodes, card numbers, or verification codes in a handoff.
        - Emit handoff as the final line of your plan with no actions after it.
        """

    /// Matches a pure, unambiguous continuation handoff utterance (e.g. "continue on my Mac",
    /// "finish this on my iPhone", "switch to my iPad") so active tasks swap in milliseconds
    /// without waiting for an LLM roundtrip. Any request with extra task instructions (like
    /// "continue on my Mac and fill in my details") returns nil and flows through the planner.
    static func directTarget(for raw: String) -> Target? {
        guard !raw.contains("?") else { return nil }
        var words = raw.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
        guard !words.isEmpty else { return nil }

        let leading: Set<String> = ["hey", "ok", "okay", "please", "kestrel", "now", "just", "actually"]
        while words.count > 1, let first = words.first, leading.contains(first) { words.removeFirst() }
        if words.count > 2, (words[0] == "can" || words[0] == "could"), words[1] == "you" {
            words.removeFirst(2)
        }
        while words.count > 1, let first = words.first, leading.contains(first) { words.removeFirst() }

        let trailing: Set<String> = ["please", "now", "thanks", "instead"]
        while words.count > 1, let last = words.last, trailing.contains(last) { words.removeLast() }
        if words.count > 2, words.suffix(2) == ["for", "me"] || words.suffix(2) == ["thank", "you"] {
            words.removeLast(2)
        }
        while words.count > 1, let last = words.last, trailing.contains(last) { words.removeLast() }

        guard words.count >= 3, let deviceWord = words.last, let target = Target.parse(deviceWord, default: .mac) else {
            return nil
        }
        // Only match explicit device nouns at the end.
        let validDeviceWords: Set<String> = ["mac", "macbook", "computer", "desktop", "laptop", "phone", "iphone", "mobile", "ipad", "tablet", "windows", "pc"]
        guard validDeviceWords.contains(deviceWord) else { return nil }
        words.removeLast()

        if let poss = words.last, poss == "my" || poss == "the" { words.removeLast() }
        guard let prep = words.last, prep == "on" || prep == "to" else { return nil }
        words.removeLast()
        if words.last == "over" { words.removeLast() }

        let prefix = words.joined(separator: " ")
        let allowed: Set<String> = [
            "continue", "continue this", "continue it", "continue that", "continue the task", "continue this task",
            "finish", "finish this", "finish it", "finish that", "finish the task", "finish this task",
            "hand", "hand off", "hand this", "hand this off", "hand it", "hand it off", "hand that", "hand that off",
            "handoff", "handoff this", "handoff it", "handoff that",
            "move", "move this", "move it", "move that", "move the task", "move this task",
            "switch", "switch this", "switch it", "switch that",
            "transfer", "transfer this", "transfer it", "transfer that",
            "pass", "pass this", "pass it", "pass that",
            "send", "send this", "send it", "send that",
            "take", "take this", "take it", "take that", "take over",
            "pick up", "pick this up", "pick it up", "pick that up",
            "carry on", "keep going", "go on",
            "do this", "do it", "do that",
        ]
        return allowed.contains(prefix) ? target : nil
    }

    /// Synthesizes a structured handoff draft deterministically from active session context
    /// so pure handoff commands transfer without an extra LLM turn.
    static func directDraft(
        target: Target,
        requests: [String],
        history: [ModelTurn.Message],
        recordedSteps: [StepRecord],
        details: [String] = []
    ) -> Draft {
        let priorRequests = cleanList(requests, maxItems: 6, itemLimit: 260)
        let lastOwnerTurn = history.reversed()
            .first(where: { $0.owner })
            .map { cleanExchangeText($0.text, owner: true) }
            .flatMap { $0.isEmpty ? nil : $0 }
        let goal = priorRequests.last ?? lastOwnerTurn ?? "Continue the current task"
        let summary = sanitize(goal, limit: 200)
        let done = cleanList(recordedSteps.filter { $0.status == .done }.suffix(10).map(\.action))
        let unsure = cleanList(recordedSteps.filter { $0.status == .unsure }.map { step in
            step.note.map { "\(step.action) (\($0))" } ?? step.action
        })
        return Draft(
            target: target,
            summary: summary,
            goal: goal,
            done: done,
            left: ["Continue from where the previous device left off on \(target.displayName)"],
            unsure: unsure,
            details: cleanList(details, maxItems: 10, itemLimit: 320),
            caveat: nil
        )
    }

    static func sanitize(_ text: String, limit: Int) -> String {
        let stripped = text.unicodeScalars.filter { scalar in
            scalar == "\n" || scalar == "\t" || scalar.value >= 0x20
        }
        let cleaned = String(String.UnicodeScalarView(stripped))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard cleaned.count > limit else { return cleaned }
        return String(cleaned.prefix(limit))
    }

    private static func cleanList(_ items: [String], maxItems: Int = 20, itemLimit: Int = 260) -> [String] {
        var seen = Set<String>()
        var out = [String]()
        for item in items {
            let cleaned = sanitize(item, limit: itemLimit)
            guard !cleaned.isEmpty else { continue }
            let key = cleaned.lowercased()
            if seen.insert(key).inserted {
                out.append(cleaned)
                if out.count >= maxItems { break }
            }
        }
        return out
    }

    /// Strips prompt scaffolding (screen markers, injected memory lists, navigation hints)
    /// so only the owner's actual words and concise outcomes travel across devices.
    static func cleanExchangeText(_ raw: String, owner: Bool) -> String {
        var text = raw
        if owner {
            for marker in ["\nToday is ", "\nVerified navigation", "\nThe screen now"] {
                if let range = text.range(of: marker) {
                    text = String(text[..<range.lowerBound])
                }
            }
            if text.hasPrefix("The owner says: ") {
                text = String(text.dropFirst("The owner says: ".count))
            }
        } else {
            // Keep human-readable lines from JSON plan turns instead of raw coordinates.
            let lines = text.split(whereSeparator: \.isNewline).compactMap { rawLine -> String? in
                let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
                guard trimmed.hasPrefix("{"),
                      let obj = (try? JSONSerialization.jsonObject(with: Data(trimmed.utf8))) as? [String: Any],
                      let act = obj["do"] as? String else {
                    return trimmed.isEmpty ? nil : trimmed
                }
                switch act {
                case "done", "answer", "ask", "say":
                    let words = (obj["text"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    return words.isEmpty ? nil : "\(act): \(words)"
                case "open":
                    return (obj["app"] as? String).map { "open \($0)" }
                case "url":
                    return (obj["url"] as? String).map { "open \($0)" }
                case "tap", "click":
                    return (obj["on"] as? String).map { "\(act) \($0)" }
                case "type":
                    return (obj["text"] as? String).map { "type \"\($0.prefix(60))\"" }
                case "keys":
                    return (obj["keys"] as? String).map { "press \($0)" }
                case "menu":
                    return (obj["path"] as? [String]).flatMap(\.last).map { "choose \($0)" }
                default:
                    return nil
                }
            }
            if !lines.isEmpty { text = lines.joined(separator: "; ") }
        }
        return sanitize(text, limit: 800)
    }

    /// Builds a complete handoff package by combining the planner's structured summary
    /// with deterministic ground-truth requests, text-only history, and step outcomes.
    static func build(
        from draft: Draft,
        sourceDevice: String,
        sourceApp: String? = nil,
        requests: [String],
        history: [ModelTurn.Message],
        recordedSteps: [StepRecord],
        now: Date = Date(),
        ttlSeconds: Int = TaskHandoff.defaultTTLSeconds,
        id: String = UUID().uuidString.lowercased()
    ) -> TaskHandoff {
        let createdAt = Int(now.timeIntervalSince1970)
        let expiresAt = createdAt + max(30, min(ttlSeconds, defaultTTLSeconds))

        let ownerRequests = cleanList(requests, maxItems: 6, itemLimit: 300)
        let fallbackGoal = sanitize(draft.goal.isEmpty ? draft.summary : draft.goal, limit: 500)
        let originalRequest = sanitize(
            ownerRequests.isEmpty ? fallbackGoal : ownerRequests.joined(separator: " -> "),
            limit: 1000
        )
        let summary = sanitize(draft.summary.isEmpty ? fallbackGoal : draft.summary, limit: 280)
        let goal = fallbackGoal.isEmpty ? summary : fallbackGoal

        let sanitizedSteps: [StepRecord] = recordedSteps.suffix(30).compactMap { rec in
            let action = sanitize(rec.action, limit: 220)
            guard !action.isEmpty else { return nil }
            let note = rec.note.map { sanitize($0, limit: 220) }
            return StepRecord(action: action, status: rec.status, note: note?.isEmpty == true ? nil : note)
        }

        // Guarantee every deterministic `.unsure` step is surfaced to the destination,
        // even if the planner omitted it from `draft.unsure`.
        var mergedUnsure = draft.unsure
        for step in sanitizedSteps where step.status == .unsure {
            let line = step.note.map { "\(step.action) (\($0))" } ?? step.action
            mergedUnsure.append(line)
        }

        let exchanges: [Exchange] = history.suffix(16).compactMap { msg in
            let cleaned = cleanExchangeText(msg.text, owner: msg.owner)
            guard !cleaned.isEmpty else { return nil }
            return Exchange(owner: msg.owner, text: cleaned)
        }.suffix(10)

        let cleanSourceApp = sourceApp.map { sanitize($0, limit: 120) }
        let cleanCaveat = draft.caveat.map { sanitize($0, limit: 360) }

        return TaskHandoff(
            version: currentVersion,
            id: id,
            sourceDevice: sanitize(sourceDevice, limit: 60).isEmpty ? "iPhone" : sanitize(sourceDevice, limit: 60),
            sourceApp: cleanSourceApp?.isEmpty == true ? nil : cleanSourceApp,
            target: draft.target,
            createdAt: createdAt,
            expiresAt: expiresAt,
            originalRequest: originalRequest.isEmpty ? summary : originalRequest,
            summary: summary.isEmpty ? originalRequest : summary,
            goal: goal.isEmpty ? originalRequest : goal,
            done: cleanList(draft.done),
            left: cleanList(draft.left),
            unsure: cleanList(mergedUnsure),
            details: cleanList(draft.details, maxItems: 20, itemLimit: 360),
            caveat: cleanCaveat?.isEmpty == true ? nil : cleanCaveat,
            recordedSteps: sanitizedSteps,
            conversation: Array(exchanges)
        )
    }

    /// Brief spoken/overlay greeting when the receiving device takes over.
    var pickupAnnouncement: String {
        let brief = Self.sanitize(summary.isEmpty ? goal : summary, limit: 200)
        guard !brief.isEmpty else { return "Picking up your task from your \(sourceDevice)." }
        return "Picking up from your \(sourceDevice). \(brief)"
    }

    /// Structured continuation prompt fed to the receiving Mac planner along with
    /// the Mac's own fresh screen picture.
    func continuationPrompt() -> String {
        var lines = [String]()
        lines.append("HANDOFF FROM \(sourceDevice.uppercased())")
        lines.append("The owner moved this task from their \(sourceDevice) to this \(target.displayName). The \(sourceDevice) has stopped, and you now own the task.")
        lines.append("Owner's request: \(originalRequest)")
        if !goal.isEmpty && goal.caseInsensitiveCompare(originalRequest) != .orderedSame {
            lines.append("Goal: \(goal)")
        }
        if let sourceApp, !sourceApp.isEmpty {
            lines.append("Source app on \(sourceDevice): \(sourceApp)")
        }
        if !done.isEmpty {
            lines.append("Already completed on \(sourceDevice):")
            for item in done { lines.append("- \(item)") }
        }
        let deterministicUnsure = recordedSteps.filter { $0.status == .unsure }.map { step in
            step.note.map { "\(step.action) — \($0)" } ?? step.action
        }
        let allUnsure = Self.cleanList(unsure + deterministicUnsure)
        if !allUnsure.isEmpty {
            lines.append("UNCERTAIN STEPS (verify on this \(target.displayName) BEFORE repeating or submitting):")
            for item in allUnsure { lines.append("- \(item)") }
        }
        if !left.isEmpty {
            lines.append("Remaining steps:")
            for item in left { lines.append("- \(item)") }
        }
        if !details.isEmpty {
            lines.append("Useful details carried over:")
            for item in details { lines.append("- \(item)") }
        }
        if let caveat, !caveat.isEmpty {
            lines.append("Caveat from \(sourceDevice): \(caveat)")
        }
        let nonUnsureTrace = recordedSteps.filter { $0.status != .unsure }.suffix(8)
        if !nonUnsureTrace.isEmpty {
            lines.append("Recent step log on \(sourceDevice):")
            for step in nonUnsureTrace {
                let tag = step.status == .done ? "ok" : "not done"
                lines.append("- \(step.action): \(tag)\(step.note.map { " (\($0))" } ?? "")")
            }
        }
        if !conversation.isEmpty {
            lines.append("Recent conversation (text only):")
            for turn in conversation.suffix(8) {
                lines.append("\(turn.owner ? "Owner" : "Kestrel"): \(turn.text)")
            }
        }
        lines.append("Handoff rules: Inspect the current \(target.displayName) screen below, open the right app or web page here, and finish what is left without asking the owner to repeat themselves. Never repeat an already-confirmed side effect. Check any uncertain steps first. If something stayed behind on the \(sourceDevice) and cannot be recreated here, explain honestly using ask or done.")
        return lines.joined(separator: "\n")
    }
}

struct HandoffResponse: Codable, Equatable, Sendable {
    var ok: Bool
    var status: String?
    var reason: String?
    var target: String?
    var id: String?

    /// Plain-English explanation shown/spoken on the source device after a handoff attempt.
    var userMessage: String { userMessage(for: .mac) }

    func userMessage(for destination: TaskHandoff.Target) -> String {
        let deviceName = destination.displayName
        if ok {
            if status == "launched" {
                return "Opening Kestrel on your \(deviceName)."
            }
            if status == "queued_locked" {
                return "Your \(deviceName) is locked. Unlock and open Kestrel there to pick it up."
            }
            if status == "queued" {
                return "Ready on your \(deviceName). Open Kestrel there to pick it up."
            }
            return target.map { "Handed off to \($0)." } ?? "Handed off to your \(deviceName)."
        }
        switch reason {
        case "disabled":
            if destination == .mac {
                return "Device handoff is off on your Mac. Turn it on in Kestrel Settings there, so I stayed here."
            }
            return "Device handoff is off. Turn on Device handoff in Kestrel Settings first."
        case "no_devices":
            return "No iPhone or iPad is paired to this Mac yet. Pair one in Settings first."
        case "locked":
            return "Your \(deviceName) is locked, so I stayed here."
        case "busy":
            return "Kestrel is already busy on your \(deviceName), so I stayed here."
        case "permissions":
            return "Kestrel on your \(deviceName) needs Screen Recording and Accessibility permissions before taking over, so I stayed here."
        case "unavailable":
            return "Kestrel isn’t open on your \(deviceName) right now, so I stayed here."
        case "unpaired":
            return "This device isn’t paired to a Mac yet. Pair it in Settings first."
        case "timeout", "unreachable":
            return "Your \(deviceName) didn’t answer in time, so I stayed here."
        case "unsupported", "forbidden":
            return "Handoff to that device isn’t supported yet, so I stayed here."
        default:
            return "Couldn’t hand that off to your \(deviceName), so I stayed here."
        }
    }
}

struct HandoffStatus: Codable, Equatable, Sendable {
    var enabled: Bool
    var watcherReady: Bool
    var pending: Int
    var queued: Int?
}

struct HandoffPendingResponse: Codable, Equatable, Sendable {
    var ok: Bool
    var reason: String?
    var handoff: TaskHandoff?
}

struct HandoffClaimResponse: Codable, Equatable, Sendable {
    var ok: Bool
    var status: String?
    var reason: String?
    var id: String?
    var target: String?
    var handoff: TaskHandoff?
}

struct HandoffEvent: Codable, Equatable, Sendable {
    var event: String
    var enabled: Bool?
    var id: String?
    var target: String?
    var handoff: TaskHandoff?
}

/// Encrypted transport helpers for `Bridge/handoff.mjs` over `MacLink`.
enum HandoffClient {
    private struct SendRequest: Encodable {
        let op = "send"
        let handoff: TaskHandoff
    }
    private struct StatusRequest: Encodable {
        let op = "status"
    }
    private struct PendingRequest: Encodable {
        let op = "pending"
        let target: TaskHandoff.Target
    }
    private struct ClaimRequest: Encodable {
        let op = "claim"
        let id: String?
        let target: TaskHandoff.Target
    }
    private struct CancelRequest: Encodable {
        let op = "cancel"
        let id: String?
        let target: TaskHandoff.Target?
    }
    private struct ReplyRequest: Encodable {
        let id: String
        let accept: Bool
        let reason: String?
        let target: String?
    }

    static func send(_ handoff: TaskHandoff, through pair: MacPair) async throws -> HandoffResponse {
        let payload = String(decoding: try JSONEncoder().encode(SendRequest(handoff: handoff)), as: UTF8.self)
        let turn = ModelTurn(rules: "", messages: [.init(owner: true, payload)])
        for try await answer in MacLink.ask(pair, kind: "handoff", turn, model: "", effort: nil) {
            if case .text(let json) = answer {
                return try JSONDecoder().decode(HandoffResponse.self, from: Data(json.utf8))
            }
        }
        throw ProviderFault(kind: .service, code: "handoff")
    }

    static func status(through pair: MacPair) async throws -> HandoffStatus {
        let payload = String(decoding: try JSONEncoder().encode(StatusRequest()), as: UTF8.self)
        let turn = ModelTurn(rules: "", messages: [.init(owner: true, payload)])
        for try await answer in MacLink.ask(pair, kind: "handoff", turn, model: "", effort: nil) {
            if case .text(let json) = answer {
                return try JSONDecoder().decode(HandoffStatus.self, from: Data(json.utf8))
            }
        }
        throw ProviderFault(kind: .service, code: "handoff-status")
    }

    static func pending(for target: TaskHandoff.Target, through pair: MacPair) async throws -> HandoffPendingResponse {
        let payload = String(decoding: try JSONEncoder().encode(PendingRequest(target: target)), as: UTF8.self)
        let turn = ModelTurn(rules: "", messages: [.init(owner: true, payload)])
        for try await answer in MacLink.ask(pair, kind: "handoff", turn, model: "", effort: nil) {
            if case .text(let json) = answer {
                return try JSONDecoder().decode(HandoffPendingResponse.self, from: Data(json.utf8))
            }
        }
        throw ProviderFault(kind: .service, code: "handoff-pending")
    }

    static func claim(id: String? = nil, target: TaskHandoff.Target, through pair: MacPair) async throws -> HandoffClaimResponse {
        let payload = String(decoding: try JSONEncoder().encode(ClaimRequest(id: id, target: target)), as: UTF8.self)
        let turn = ModelTurn(rules: "", messages: [.init(owner: true, payload)])
        for try await answer in MacLink.ask(pair, kind: "handoff", turn, model: "", effort: nil) {
            if case .text(let json) = answer {
                return try JSONDecoder().decode(HandoffClaimResponse.self, from: Data(json.utf8))
            }
        }
        throw ProviderFault(kind: .service, code: "handoff-claim")
    }

    static func cancel(id: String? = nil, target: TaskHandoff.Target? = nil, through pair: MacPair) async throws -> HandoffResponse {
        let payload = String(decoding: try JSONEncoder().encode(CancelRequest(id: id, target: target)), as: UTF8.self)
        let turn = ModelTurn(rules: "", messages: [.init(owner: true, payload)])
        for try await answer in MacLink.ask(pair, kind: "handoff", turn, model: "", effort: nil) {
            if case .text(let json) = answer {
                return try JSONDecoder().decode(HandoffResponse.self, from: Data(json.utf8))
            }
        }
        throw ProviderFault(kind: .service, code: "handoff-cancel")
    }

    static func watch(through pair: MacPair) -> AsyncThrowingStream<HandoffEvent, Error> {
        let answers = MacLink.ask(pair, kind: "handoff-watch", nil, model: "", effort: nil)
        return AsyncThrowingStream { feed in
            let work = Task {
                do {
                    for try await answer in answers {
                        if case .text(let json) = answer,
                           let event = try? JSONDecoder().decode(HandoffEvent.self, from: Data(json.utf8)) {
                            feed.yield(event)
                        }
                    }
                    feed.finish()
                } catch {
                    feed.finish(throwing: error)
                }
            }
            feed.onTermination = { _ in work.cancel() }
        }
    }

    static func reply(id: String, accept: Bool, reason: String? = nil, target: String? = nil, through pair: MacPair) async throws -> HandoffResponse {
        let payload = String(decoding: try JSONEncoder().encode(ReplyRequest(id: id, accept: accept, reason: reason, target: target)), as: UTF8.self)
        let turn = ModelTurn(rules: "", messages: [.init(owner: true, payload)])
        for try await answer in MacLink.ask(pair, kind: "handoff-reply", turn, model: "", effort: nil) {
            if case .text(let json) = answer {
                return try JSONDecoder().decode(HandoffResponse.self, from: Data(json.utf8))
            }
        }
        throw ProviderFault(kind: .service, code: "handoff-reply")
    }
}

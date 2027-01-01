import CoreGraphics
import Foundation

/// One line of a plan. A model writes plain text, one JSON object to a line, so
/// any service that streams text can run the phone. Nothing here is specific to
/// one maker's tool calls.
struct PlanStep: Equatable, Sendable {
    /// Where to act: words on the screen, a place on the picture, or both.
    struct Target: Equatable, Sendable {
        var words: String?
        /// Fractions of the screen. Only good on the picture the model saw.
        var spot: CGPoint?
        /// Its number in the list that came with that picture.
        var number: Int?
    }
    enum Check: Equatable, Sendable {
        case shows(String), gone(String), on(String), off(String)
        var words: String {
            switch self { case .shows(let w), .gone(let w), .on(let w), .off(let w): w }
        }
    }
    /// "Turn off all my alarms", as one instruction.
    struct Sweep: Equatable, Sendable {
        var on: Bool
        var only: String?
        var skip = [String]()
    }
    enum Act: Equatable, Sendable {
        case open(String)
        case tap(Target)
        /// A switch, which is left alone if it is already right.
        case set(Target, Bool)
        case hold(Target, Double)
        case type(String, submit: Bool, into: Target?)
        /// Scrolls, drags and buttons. None depends on a label.
        case move([Gesture])
        case wait(String?, Double)
        case all(Sweep)
        /// Needs to see the screen before it can go on.
        case look
        case say(String)
        case remember(String), forget(String)
        /// A skill for every device, as the line it was written in.
        case learn(String)
        // These end a request.
        case ask(String), answer(String), done(String), ignore, hangUp(String), handoff(TaskHandoff.Draft)
    }
    var act: Act
    var check: Check?
    /// The line as the model wrote it, for its own history.
    var line = ""
    var replay = false

    var ends: Bool {
        switch act { case .ask, .answer, .done, .ignore, .hangUp, .handoff: true; default: false }
    }
    /// Whether it can touch the phone.
    var acts: Bool {
        switch act { case .open, .tap, .set, .hold, .type, .move, .all: true; default: false }
    }

    /// Whether it opens an app, or a page of Settings, by name. That may already be in front.
    var opens: Bool {
        switch act {
        case .open: true
        case .move(let gestures): if case .page? = gestures.first, gestures.count == 1 { true } else { false }
        default: false
        }
    }

    struct Refused: Error, Equatable { let why: String }

    /// `size` is what the model counts in: pixels of the picture or thousandths.
    static func read(_ line: String, size: (Double, Double) = (1000, 1000)) throws -> PlanStep {
        guard let body = (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any] else { throw Refused(why: "That line isn't one JSON object.") }
        func words(_ key: String) -> String? {
            guard let text = (body[key] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
            return text
        }
        func number(_ key: String) -> Double? { (body[key] as? NSNumber)?.doubleValue }
        func spot(_ key: String) throws -> CGPoint? {
            guard let value = body[key], !(value is NSNull) else { return nil }
            guard let pair = value as? [NSNumber], pair.count == 2 else { throw Refused(why: "\(key) must be [x, y].") }
            let x = pair[0].doubleValue, y = pair[1].doubleValue
            guard x.isFinite, y.isFinite, (0...size.0).contains(x), (0...size.1).contains(y) else { throw Refused(why: "\(key) must be on the picture.") }
            return CGPoint(x: min(x / size.0, 0.999), y: min(y / size.1, 0.999))
        }
        func listed() throws -> Int? {
            guard let value = body["n"], !(value is NSNull) else { return nil }
            guard let number = (value as? NSNumber)?.intValue ?? (value as? String).flatMap({ Int($0) }), number > 0 else { throw Refused(why: "n is a number from the list of controls.") }
            return number
        }
        func target(_ key: String = "on") throws -> Target {
            let found = Target(words: words(key), spot: try spot("at"), number: try listed())
            guard found.words != nil || found.spot != nil || found.number != nil else { throw Refused(why: "Say what to touch with \"\(key)\", \"n\" or \"at\".") }
            return found
        }
        /// The wording and limits of these are shared with the other brain.
        func moves(_ name: String, _ fields: [String: Any]) throws -> [Gesture] {
            let json = String(decoding: try JSONSerialization.data(withJSONObject: fields), as: UTF8.self)
            switch PhoneMove.read(name, json) {
            case .gestures(let steps): return steps
            case .refused(let why): throw Refused(why: why)
            default: throw Refused(why: "That isn't possible.")
            }
        }
        func thousandths(_ point: CGPoint) -> (Double, Double) { (Double(point.x) * 1000, Double(point.y) * 1000) }

        let act: Act
        switch words("do") ?? "" {
        case "open":
            guard let app = words("app"), LaunchName.valid(app) else { throw Refused(why: "Give the app's name as it is on the Home Screen.") }
            act = .open(app)
        case "tap":
            if let state = words("set") {
                guard ["on", "off"].contains(state) else { throw Refused(why: "set is on or off.") }
                act = .set(try target(), state == "on")
            } else { act = .tap(try target()) }
        case "hold": act = .hold(try target(), min(max(number("seconds") ?? 0, Gesture.press), 5))
        case "type":
            let text = body["text"] as? String ?? "", submit = body["submit"] as? Bool == true
            guard !text.isEmpty || submit else { throw Refused(why: "There was no text.") }
            guard PhoneMove.typing(text) != nil else { throw Refused(why: TypingLayout.current.refusal(PhoneMove.plain(text))) }
            let into = Target(words: words("into"), spot: try spot("at"), number: try listed())
            act = .type(text, submit: submit, into: into == Target() ? nil : into)
        case "scroll":
            var fields: [String: Any] = ["direction": words("way") ?? "down", "amount": words("far") ?? "half"]
            if let at = try spot("at") { (fields["x"], fields["y"]) = thousandths(at) }
            act = .move(try moves("scroll", fields))
        case "swipe":
            var fields = [String: Any]()
            if let duration = number("duration") { fields["duration"] = duration }
            if let from = try spot("from"), let to = try spot("to") {
                let a = thousandths(from), b = thousandths(to)
                fields["from_x"] = a.0; fields["from_y"] = a.1; fields["to_x"] = b.0; fields["to_y"] = b.1
            } else {
                fields["direction"] = words("way") ?? ""
                if let at = try spot("at") { (fields["x"], fields["y"]) = thousandths(at) }
            }
            act = .move(try moves("swipe", fields))
        case "drag":
            guard let from = try spot("from"), let to = try spot("to") else { throw Refused(why: "drag needs from and to.") }
            let a = thousandths(from), b = thousandths(to)
            var fields: [String: Any] = ["from_x": a.0, "from_y": a.1, "to_x": b.0, "to_y": b.1]
            if body["fast"] as? Bool == true { fields["fast"] = true }
            act = .move(try moves("drag", fields))
        case "press": act = .move(try moves("press", ["button": words("key") ?? "", "times": Int(min(max(number("times") ?? 1, 1), 60))]))
        case "wait": act = .wait(words("for"), min(max(number("seconds") ?? 2, 0.3), 10))
        case "all":
            guard let state = words("set"), ["on", "off"].contains(state) else { throw Refused(why: "all needs set, on or off.") }
            act = .all(Sweep(on: state == "on", only: words("only"), skip: (body["skip"] as? [String] ?? []).prefix(20).map { $0 }))
        case "look": act = .look
        case "say": act = .say(try told())
        case "remember": act = .remember(try told())
        case "forget":
            guard let id = words("id") else { throw Refused(why: "Give the id of the saved fact, or all.") }
            act = .forget(id)
        case "learn":
            guard words("goal") != nil, words("how") != nil else { throw Refused(why: "learn needs a goal and how.") }
            act = .learn(line)
        case "ask": act = .ask(try told())
        case "answer": act = .answer(try told())
        case "done": act = .done(String((words("text") ?? "").prefix(2048)))
        case "ignore": act = .ignore
        case "hangup": act = .hangUp(words("heard") ?? "")
        case "handoff":
            guard let target = TaskHandoff.Target.parse(words("target")) else {
                throw Refused(why: "handoff target must be mac, phone, ipad or windows.")
            }
            func list(_ key: String) -> [String] {
                (body[key] as? [String] ?? []).compactMap {
                    let clean = $0.trimmingCharacters(in: .whitespacesAndNewlines)
                    return clean.isEmpty ? nil : String(clean.prefix(320))
                }.prefix(20).map { $0 }
            }
            let summary = words("summary") ?? words("goal")
            let goal = words("goal") ?? summary
            guard let summary, let goal else { throw Refused(why: "handoff needs summary or goal.") }
            act = .handoff(TaskHandoff.Draft(
                target: target,
                summary: String(summary.prefix(280)),
                goal: String(goal.prefix(500)),
                done: list("done"),
                left: list("left"),
                unsure: list("unsure"),
                details: list("details"),
                caveat: words("caveat").map { String($0.prefix(360)) }
            ))
        default: throw Refused(why: "There is no such step.")
        }
        func told() throws -> String {
            guard let text = words("text") else { throw Refused(why: "There was no text.") }
            return String(text.prefix(2048))
        }
        var check: Check?
        if let expected = body["expect"], !(expected is NSNull) {
            if let text = expected as? String { check = text.isEmpty ? nil : .shows(text) } else if let fields = expected as? [String: String], fields.count == 1, let (kind, text) = fields.first, !text.isEmpty {
                switch kind {
                case "shows": check = .shows(text)
                case "gone": check = .gone(text)
                case "on": check = .on(text)
                case "off": check = .off(text)
                default: throw Refused(why: "expect is shows, gone, on or off.")
                }
            } else { throw Refused(why: "expect is text, or one of shows, gone, on and off.") }
        }
        return PlanStep(act: act, check: check, line: line, replay: body["replay"] as? Bool == true)
    }
}

/// Cuts a stream into lines. Models like to wrap JSON in a code fence, and some
/// send a sentence first. Neither may cost the plan.
struct PlanReader {
    private var rest = ""
    private(set) var stray = ""
    mutating func add(_ text: String) -> [String] {
        rest += text
        var lines = [String]()
        while let end = rest.firstIndex(where: \.isNewline) {
            keep(String(rest[..<end]), &lines)
            rest = String(rest[rest.index(after: end)...])
        }
        // A whole object needs no newline to be acted on.
        if Self.whole(rest) { keep(rest, &lines); rest = "" }
        return lines
    }
    mutating func finish() -> [String] {
        var lines = [String]()
        keep(rest, &lines)
        rest = ""
        return lines
    }
    private mutating func keep(_ raw: String, _ lines: inout [String]) {
        let line = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !line.isEmpty, !line.hasPrefix("```") else { return }
        if line.hasPrefix("{") { lines.append(line) } else if stray.count < 2000 { stray += (stray.isEmpty ? "" : " ") + line }
    }
    private static func whole(_ text: String) -> Bool {
        let text = text.trimmingCharacters(in: .whitespaces)
        guard text.hasPrefix("{"), text.hasSuffix("}") else { return false }
        return (try? JSONSerialization.jsonObject(with: Data(text.utf8))) is [String: Any]
    }
}

extension PlanStep {
    /// The words of what it touches.
    var label: String? {
        switch act {
        case .tap(let target), .set(let target, _), .hold(let target, _): target.words
        case .type(_, _, let into): into?.words
        default: nil
        }
    }
    /// The step as its owner reads it. Nil when there is nothing to watch.
    var told: String? {
        func named(_ target: Target, _ verb: String) -> String { target.words.map { "\(verb) \($0)" } ?? "\(verb) the screen" }
        switch act {
        case .open(let app): return "Open \(app)"
        case .tap(let target): return named(target, "Tap")
        case .hold(let target, _): return named(target, "Hold")
        case .set(let target, let on): return named(target, on ? "Turn on" : "Turn off")
        case .type(let text, _, _): return text.isEmpty ? "Press return" : "Type “\(text.count > 40 ? text.prefix(38) + "…" : text)”"
        case .move(let gestures):
            switch gestures.first {
            case .home: return "Go to the Home Screen"
            case let .drag(x, y, u, v, d) where d < 0.15:
                if abs(v - y) >= abs(u - x) { return v < y ? "Swipe up" : "Swipe down" }
                return u < x ? "Swipe left" : "Swipe right"
            case .drag: return "Move the page"
            case .spotlight: return "Open Search"
            case .switcher: return "Show open apps"
            case .page(let address): return SettingsAddress.all.first { $0.address == address }.map { "Open \($0.names[0].capitalized) settings" } ?? "Open Settings"
            default: return "Press a key"
            }
        case .wait(let words, _): return words.map { "Wait for \($0)" }
        case .all(let sweep): return "Turn \(sweep.on ? "on" : "off") every \(sweep.only ?? "switch")"
        case .remember: return "Remember that"
        case .forget: return "Forget that"
        case .learn: return "Learn that"
        case .handoff(let draft): return "Hand off to \(draft.target.displayName)"
        case .look, .say, .ask, .answer, .done, .ignore, .hangUp: return nil
        }
    }
}

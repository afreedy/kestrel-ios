import CoreFoundation
import CoreGraphics
import Foundation

/// One line of a plan for a Mac. Targets and checks are the iPhone's own.
struct MacStep: Equatable, Sendable {
    typealias Target = PlanStep.Target
    typealias Check = PlanStep.Check
    typealias Refused = PlanStep.Refused
    enum Click: String, Sendable { case left, right, double }
    enum Way: String, Sendable { case up, down, left, right }
    enum Far: String, Sendable { case little, half, page, end }
    enum Act: Equatable, Sendable {
        case open(String)
        case url(URL)
        case click(Target, Click)
        /// A checkbox or switch, left alone if it is already right.
        case set(Target, Bool)
        /// `replace` clears what the field held first.
        case type(String, into: Target?, submit: Bool, replace: Bool)
        /// Such as "cmd+shift+n".
        case keys(String, times: Int)
        /// A menu bar path, such as ["File", "Export as PDF…"].
        case menu([String])
        case scroll(Way, Far, at: CGPoint?)
        case drag(from: Target, to: Target)
        case wait(String?, Double)
        case look
        case draw(MacDrawing), clearDrawings
        case say(String)
        case remember(String), forget(String)
        /// A skill for every device, as the line it was written in.
        case learn(String)
        // These end a request.
        case ask(String), answer(String), done(String), ignore, hangUp(String), handoff(TaskHandoff.Draft)
    }
    var act: Act
    var check: Check?
    var line = ""
    var replay = false

    var ends: Bool { switch act { case .ask, .answer, .done, .ignore, .hangUp, .handoff: true; default: false } }
    var acts: Bool { switch act { case .open, .url, .click, .set, .type, .keys, .menu, .scroll, .drag: true; default: false } }

    var draws: Bool {
        switch act { case .draw, .clearDrawings: true; default: false }
    }

    static func read(_ line: String) throws -> MacStep {
        guard let body = (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any] else { throw Refused(why: "That line isn't one JSON object.") }
        func words(_ key: String) -> String? {
            guard let text = (body[key] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
            return text
        }
        func number(_ key: String) -> Double? { (body[key] as? NSNumber)?.doubleValue }
        func flag(_ key: String) -> Bool { body[key] as? Bool == true }
        func spot(_ value: Any?, _ key: String) throws -> CGPoint? {
            guard let value, !(value is NSNull) else { return nil }
            guard let pair = value as? [NSNumber], pair.count == 2 else { throw Refused(why: "\(key) must be [x, y].") }
            let x = pair[0].doubleValue, y = pair[1].doubleValue
            guard x.isFinite, y.isFinite, (0...1000).contains(x), (0...1000).contains(y) else { throw Refused(why: "\(key) must be on the picture, 0 to 1000.") }
            return CGPoint(x: min(x / 1000, 0.999), y: min(y / 1000, 0.999))
        }
        func listed() throws -> Int? {
            guard let value = body["n"], !(value is NSNull) else { return nil }
            guard let number = (value as? NSNumber)?.intValue ?? (value as? String).flatMap({ Int($0) }), number > 0 else { throw Refused(why: "n is a number from the list of controls.") }
            return number
        }
        func target(_ key: String) throws -> Target {
            let found = Target(words: words(key), spot: try spot(body["at"], "at"), number: try listed())
            guard found.words != nil || found.spot != nil || found.number != nil else { throw Refused(why: "Say what to use with \"\(key)\", \"n\" or \"at\".") }
            return found
        }
        /// An end of a drag: a label or a place.
        func end(_ key: String) throws -> Target {
            if let label = words(key) { return Target(words: label) }
            guard let place = try spot(body[key], key) else { throw Refused(why: "drag needs from and to.") }
            return Target(spot: place)
        }
        func told() throws -> String {
            guard let text = words("text") else { throw Refused(why: "There was no text.") }
            return String(text.prefix(4000))
        }
        func drawingPoint(_ value: Any?, _ key: String) throws -> CGPoint {
            guard let pair = value as? [NSNumber], pair.count == 2,
                  pair.allSatisfy({ CFGetTypeID($0) != CFBooleanGetTypeID() }),
                  let point = try spot(pair, key) else {
                throw Refused(why: "Drawing \(key) must be [x, y] on the current picture.")
            }
            return point
        }
        let act: Act
        switch words("do") ?? "" {
        case "open":
            guard let app = words("app"), app.count <= 120, !app.contains("/") else { throw Refused(why: "Give the app's name.") }
            act = .open(app)
        case "url":
            // A page of System Settings. It only opens; it changes nothing by itself.
            if let text = words("url"), text.range(of: #"^x-apple\.systempreferences:[A-Za-z0-9.-]{3,80}(\?[A-Za-z0-9_-]{1,80})?$"#, options: .regularExpression) != nil, let page = URL(string: text) {
                act = .url(page)
                break
            }
            guard let text = words("url"), !text.lowercased().hasPrefix("x-apple"), let url = URL(string: text.contains("://") ? text : "https://" + text), ["http", "https"].contains(url.scheme?.lowercased()), url.host() != nil else { throw Refused(why: "url must be a web address.") }
            act = .url(url)
        case "click":
            if let state = words("set") {
                guard ["on", "off"].contains(state) else { throw Refused(why: "set is on or off.") }
                act = .set(try target("on"), state == "on")
            } else {
                guard let kind = Click(rawValue: words("kind") ?? "left") else { throw Refused(why: "kind is left, right or double.") }
                act = .click(try target("on"), kind)
            }
        case "type":
            let text = body["text"] as? String ?? ""
            guard text.count <= 20_000, !text.isEmpty || flag("submit") || flag("replace") else { throw Refused(why: "There was no text, or too much.") }
            let into = Target(words: words("into"), spot: try spot(body["at"], "at"), number: try listed())
            act = .type(text, into: into == Target() ? nil : into, submit: flag("submit"), replace: flag("replace"))
        case "keys":
            guard let keys = words("keys"), keys.count <= 60 else { throw Refused(why: "Give keys, such as cmd+n.") }
            act = .keys(keys.lowercased(), times: Int(min(max(number("times") ?? 1, 1), 60)))
        case "menu":
            guard let path = body["path"] as? [String], (1...5).contains(path.count), path.allSatisfy({ !$0.isEmpty }) else { throw Refused(why: "path is a list such as [\"File\",\"New\"].") }
            act = .menu(path)
        case "scroll":
            guard let way = Way(rawValue: words("way") ?? "down"), let far = Far(rawValue: words("far") ?? "half") else { throw Refused(why: "way is up, down, left or right. far is little, half, page or end.") }
            act = .scroll(way, far, at: try spot(body["at"], "at"))
        case "drag": act = .drag(from: try end("from"), to: try end("to"))
        case "wait": act = .wait(words("for"), min(max(number("seconds") ?? 3, 0.2), 30))
        case "draw":
            guard let shape = words("shape").flatMap(MacDrawing.Shape.init(rawValue:)) else {
                throw Refused(why: "Draw a circle, highlight, arrow, pen stroke, sketch or label.")
            }
            switch shape {
            case .circle, .highlight:
                if let label = words("on") {
                    guard label.count <= 120 else { throw Refused(why: "Use a short target label.") }
                    let hint = try body["at"].map { try drawingPoint($0, "at") }
                    act = .draw(.target(shape, Target(words: label, spot: hint)))
                } else {
                    let a = try drawingPoint(body["from"], "from")
                    let b = try drawingPoint(body["to"], "to")
                    guard b.x > a.x, b.y > a.y else { throw Refused(why: "Draw from top left to bottom right.") }
                    act = .draw(.area(shape, CGRect(x: a.x, y: a.y, width: b.x - a.x, height: b.y - a.y)))
                }
            case .arrow, .pen:
                let points: [CGPoint]
                if shape == .arrow {
                    points = try [drawingPoint(body["from"], "from"), drawingPoint(body["to"], "to")]
                } else {
                    guard let raw = body["points"] as? [Any], (2...80).contains(raw.count) else {
                        throw Refused(why: "A pen stroke takes 2 to 80 points.")
                    }
                    points = try raw.map { try drawingPoint($0, "point") }
                }
                guard points.dropFirst().contains(where: { $0 != points.first }) else {
                    throw Refused(why: "A stroke needs two distinct points.")
                }
                act = .draw(.path(shape, points))
            case .sketch:
                guard let path = words("path") else { throw Refused(why: "A sketch needs a path.") }
                act = .draw(.sketch(try MacSketch(path)))
            case .label:
                guard let text = words("text"), text.count <= 80,
                      !text.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else {
                    throw Refused(why: "A label needs up to 80 characters on one line.")
                }
                act = .draw(.label(text, try drawingPoint(body["at"], "at")))
            }
        case "clear": act = .clearDrawings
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
        case "done": act = .done(String((words("text") ?? "").prefix(4000)))
        case "ignore": act = .ignore
        case "hangup": act = .hangUp(words("heard") ?? "")
        case "handoff":
            guard let target = TaskHandoff.Target.parse(words("target"), default: .phone) else {
                throw Refused(why: "handoff target must be phone, ipad, mac or windows.")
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
        var check: Check?
        if let expected = body["expect"], !(expected is NSNull) {
            if let text = expected as? String { check = text.isEmpty ? nil : .shows(text) }
            else if let fields = expected as? [String: String], fields.count == 1, let (kind, text) = fields.first, !text.isEmpty {
                switch kind {
                case "shows": check = .shows(text)
                case "gone": check = .gone(text)
                case "on": check = .on(text)
                case "off": check = .off(text)
                default: throw Refused(why: "expect is shows, gone, on or off.")
                }
            } else { throw Refused(why: "expect is text, or one of shows, gone, on and off.") }
        }
        let step = MacStep(act: act, check: check, line: line, replay: body["replay"] as? Bool == true)
        if step.draws {
            guard check == nil else { throw Refused(why: "Drawings don't change the target app.") }
            return MacStep(act: act, line: line)
        }
        return step
    }

    /// The step as its owner reads it. Nil when there is nothing to watch.
    var told: String? {
        func named(_ verb: String, _ t: Target) -> String { t.words.map { "\(verb) \($0)" } ?? "\(verb) here" }
        switch act {
        case .open(let app): return "Open \(app)"
        case .url(let url): return "Open \(url.host() ?? "a page")"
        case .click(let t, let kind): return named(kind == .left ? "Click" : kind == .right ? "Right-click" : "Double-click", t)
        case .set(let t, let on): return named(on ? "Turn on" : "Turn off", t)
        case .type(let text, _, _, _): return text.isEmpty ? "Press Return" : "Type “\(text.count > 40 ? text.prefix(38) + "…" : text)”"
        case .keys(let keys, _): return "Press \(keys)"
        case .menu(let path): return "Choose \(path.last ?? "")"
        case .scroll(let way, _, _): return "Scroll \(way.rawValue)"
        case .drag: return "Drag"
        case .wait(let words, _): return words.map { "Wait for \($0)" }
        case .draw(let mark): return mark.shape.rawValue.capitalized
        case .clearDrawings: return "Clear drawings"
        case .remember: return "Remember that"
        case .forget: return "Forget that"
        case .learn: return "Learn that"
        case .handoff(let draft): return "Hand off to \(draft.target.displayName)"
        case .look, .say, .ask, .answer, .done, .ignore, .hangUp: return nil
        }
    }
}

extension MacStep {
    /// The words of what it touches, or the address it opens.
    var label: String? {
        switch act {
        case .click(let target, _), .set(let target, _): target.words
        case .type(_, let into, _, _): into?.words
        case .url(let url): url.absoluteString
        case .menu(let path): path.last
        default: nil
        }
    }
    /// The step with what its number stands for, which is all the Mac needs: it looks for the label again before it clicks.
    func named(by list: ScreenList) throws -> MacStep {
        var step = self, key = "on"
        let found: Target?
        switch act {
        case .click(let target, let kind): found = try list.resolve(target); if let found { step.act = .click(found, kind) }
        case .set(let target, let on): found = try list.resolve(target); if let found { step.act = .set(found, on) }
        case .type(let text, let into?, let submit, let replace): found = try list.resolve(into); key = "into"; if let found { step.act = .type(text, into: found, submit: submit, replace: replace) }
        default: return self
        }
        if let words = found?.words, var body = SkillSteps.object(line) { body[key] = words; step.line = SkillSteps.line(body) }
        return step
    }
}

import CoreGraphics
import Foundation

/// What is on one picture, numbered. A model that names a number can't miss, and
/// one that reads the real labels doesn't have to remember them.
/// It goes with its picture and isn't kept in the history of the call.
struct ScreenList: Equatable, Sendable {
    /// The bridge knows this line too, to leave the list out when it compares two turns.
    static let title = "CONTROLS ON THIS PICTURE"
    private(set) var items = [ScreenItem]()
    /// Only what was read off the picture, so what its owner can see.
    private(set) var read = [ScreenItem]()
    /// How many more there were than fit.
    private(set) var left = 0
    /// How much the system said about its controls on this same picture.
    enum Told: Sendable { case all, some, none }
    private(set) var described = Told.all

    init() {}
    /// `controls` is nil when the system didn't answer in time, or spoke of another moment.
    init(controls known: [ScreenItem]?, text: [ScreenItem], top: Double, most: Int = 60) {
        described = known == nil ? .none : .all
        let controls = known ?? []
        func clean(_ item: ScreenItem) -> ScreenItem? {
            var item = item
            item.words = String(item.words.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).joined(separator: " ").prefix(60))
            guard !item.words.isEmpty, item.box.width > 0, item.box.height > 0, item.box.midY > top,
                  (0...1).contains(item.box.midX), (0...1).contains(item.box.midY) else { return nil }
            return item
        }
        read = text.compactMap(clean)
        var kept = [ScreenItem]()
        // A page or a list around everything isn't a thing to tap.
        for item in controls.compactMap(clean) where item.on != nil || item.box.width * item.box.height < 0.4 {
            let name = ScreenFinder.plain(item.words)
            if !kept.contains(where: { $0.on == item.on && ScreenFinder.plain($0.words) == name && Self.same($0.box, item.box) }) { kept.append(item) }
        }
        let listed = kept
        for item in read {
            let name = " " + ScreenFinder.plain(item.words) + " "
            // Read off a control that is listed already.
            let known = listed.contains { control in
                guard control.box.insetBy(dx: -0.01, dy: -0.01).contains(item.middle) else { return false }
                let label = " " + ScreenFinder.plain(control.words) + " "
                return label.contains(name) || name.contains(label) && label.count > 2
            }
            if !known { kept.append(item) }
        }
        // A keyboard is typed on, not read.
        let keys = kept.filter { $0.words.count == 1 && $0.words.first?.isLetter == true }.count
        if keys > 14 { kept.removeAll { $0.words.count == 1 && $0.words.first?.isLetter == true } }
        left = max(0, kept.count - most)
        if left > 0 {
            func rank(_ item: ScreenItem) -> Int { item.on != nil ? 0 : item.control ? 1 : item.words.count < 32 ? 2 : 3 }
            kept = Array(kept.enumerated().sorted { (rank($0.element), $0.offset) < (rank($1.element), $1.offset) }.prefix(most).map(\.element))
        }
        // As it is read: down the page, and along each row.
        items = kept.sorted { a, b in
            let (x, y) = (Int(a.box.midY * 60), Int(b.box.midY * 60))
            return x == y ? a.box.midX < b.box.midX : x < y
        }
    }
    /// The same list, when the system ran out of time or some of it belonged to another moment.
    func partial() -> ScreenList { var list = self; if list.described == .all { list.described = .some }; return list }
    private static func same(_ a: CGRect, _ b: CGRect) -> Bool { abs(a.midX - b.midX) < 0.01 && abs(a.midY - b.midY) < 0.01 }

    subscript(number: Int) -> ScreenItem? { items.indices.contains(number - 1) ? items[number - 1] : nil }

    /// `size` is what the model counts places in.
    func told(size: CGSize = CGSize(width: 1000, height: 1000)) -> String {
        let gaps = self.gaps
        guard !items.isEmpty else { return gaps.isEmpty ? "" : "\n\(Self.title): none could be read." + gaps }
        return "\n\(Self.title) (number, label, middle)\n" + items.enumerated().map { index, item in
            let state = item.on.map { $0 ? " [on]" : " [off]" } ?? (item.picked ? " [chosen]" : "")
            return "\(index + 1) \(item.words)\(state) \(Int(item.middle.x * size.width)),\(Int(item.middle.y * size.height))"
        }.joined(separator: "\n") + gaps
    }
    /// What the model can't know from the list itself.
    private var gaps: String {
        (left > 0 ? "\nNot all of it: \(left) more didn't fit." : "")
            + (described == .all ? "" : "\nNot all of it: the system " + (described == .none ? "didn't describe its controls in time" : "described only some of its controls")
                + ", so icons and switches may be missing. Go by the picture.")
    }

    /// What a numbered target stands for. Taps, switches, holds and fields all go by
    /// this one rule. The number counts when the label agrees with it. A label that
    /// one other listed thing has counts more than the number. When they disagree
    /// and nothing settles it, nothing is touched.
    /// Nil when the number says nothing, and the words or the place have to do.
    func pick(_ asked: PlanStep.Target) throws -> ScreenItem? {
        guard let number = asked.number else { return nil }
        let item = self[number]
        guard let words = asked.words, !ScreenFinder.plain(words).isEmpty else {
            guard item != nil || asked.spot != nil else { throw PlanStep.Refused(why: "There is no number \(number) on that picture.") }
            return item
        }
        let wanted = ScreenFinder.plain(words)
        if let item, ScreenFinder.plain(item.words) == wanted { return item }
        let named = items.enumerated().filter { ScreenFinder.plain($0.element.words) == wanted }
        if named.count == 1 { return named[0].element }
        func holds(_ spot: CGPoint?, _ item: ScreenItem) -> Bool { spot.map(item.box.insetBy(dx: -0.005, dy: -0.005).contains) == true }
        if let under = named.first(where: { holds(asked.spot, $0.element) }) { return under.element }
        guard let item else { return nil }
        if named.isEmpty, Self.near(words, item.words) || holds(asked.spot, item) { return item }
        throw PlanStep.Refused(why: "Number \(number) is \"\(item.words)\", not \"\(words)\"." + (named.isEmpty ? "" : " Numbers \(named.map { String($0.offset + 1) }.joined(separator: " and ")) are."))
    }
    /// The same as a target without its number, or nil when it has none.
    func resolve(_ asked: PlanStep.Target) throws -> PlanStep.Target? {
        guard asked.number != nil else { return nil }
        return try pick(asked).map { .init(words: $0.words, spot: $0.press(pad: DeviceForm.pad)) } ?? .init(words: asked.words, spot: asked.spot)
    }
    /// Two names for one thing: part of its label, much the same words, or what an icon looks like.
    static func near(_ words: String, _ label: String) -> Bool {
        let a = ScreenFinder.plain(words).split(separator: " ").map(String.init), b = ScreenFinder.plain(label).split(separator: " ").map(String.init)
        // Nothing to compare it with, such as a label that is only a symbol.
        guard !a.isEmpty, !b.isEmpty else { return true }
        // A plus is read off the picture as 十. One such character is a drawing, not another name.
        if label.count == 1, label.first?.isASCII == false, words.count > 1 { return true }
        let no: Set<String> = ["dont", "don", "not", "never", "without"]
        guard a.contains(where: no.contains) == b.contains(where: no.contains) else { return false }
        if a.contains(where: ["icon", "symbol", "logo"].contains) { return true }
        let (x, y) = (" " + a.joined(separator: " ") + " ", " " + b.joined(separator: " ") + " ")
        return x.contains(y) || y.contains(x) || SkillText.alike(SkillText.terms(words), SkillText.terms(label)) >= 0.5
    }
    /// The one listed thing with exactly this label.
    func exactly(_ words: String) -> ScreenItem? {
        let wanted = ScreenFinder.plain(words)
        guard !wanted.isEmpty else { return nil }
        let hits = items.filter { ScreenFinder.plain($0.words) == wanted }
        return hits.count == 1 ? hits[0] : nil
    }
    /// A place that lies on other words than the ones it is meant to be, while
    /// those are somewhere else on the picture: the model looked one row off.
    /// An icon has no words to see, so a place on one is always taken as it is.
    func misplaced(_ spot: CGPoint, for words: String) -> ScreenItem? {
        guard let meant = exactly(words), !meant.box.insetBy(dx: -0.03, dy: -0.02).contains(spot),
              let under = read.first(where: { $0.box.insetBy(dx: -0.005, dy: -0.005).contains(spot) }) else { return nil }
        let wanted = " " + ScreenFinder.plain(words) + " ", found = " " + ScreenFinder.plain(under.words) + " "
        guard found.count > 3, !found.contains(wanted), !wanted.contains(found) else { return nil }
        // On one line with it: the value at the end of a row opens the same row.
        return abs(meant.middle.y - spot.y) < 0.02 ? nil : meant
    }
    /// Labels that share a word with one that isn't there.
    static func close(to words: String, in items: [ScreenItem]) -> [String] {
        let wanted = SkillText.terms(words)
        var found = [(String, Double)]()
        for item in items where item.words.count <= 60 {
            let alike = SkillText.alike(wanted, SkillText.terms(item.words))
            if alike >= 0.5, !found.contains(where: { $0.0 == item.words }) { found.append((item.words, alike)) }
        }
        return found.sorted { $0.1 > $1.1 }.prefix(3).map(\.0)
    }
}

extension PlanStep {
    /// The step with the label of the number it names, which is all that is worth
    /// keeping: a number means nothing on another picture.
    func named(by list: ScreenList) -> PlanStep {
        func filled(_ target: Target) -> Target? {
            guard target.number != nil, let item = try? list.pick(target) else { return nil }
            // The name it was given is kept where it says the same.
            if let words = target.words, ScreenFinder.plain(words) == ScreenFinder.plain(item.words)
                || (" " + ScreenFinder.plain(item.words) + " ").contains(" " + ScreenFinder.plain(words) + " ") { return nil }
            return Target(words: item.words, spot: target.spot, number: list.items.firstIndex(of: item).map { $0 + 1 })
        }
        var step = self, key = "on"
        let label: String?
        switch act {
        case .tap(let target): guard let full = filled(target) else { return self }; step.act = .tap(full); label = full.words
        case .set(let target, let on): guard let full = filled(target) else { return self }; step.act = .set(full, on); label = full.words
        case .hold(let target, let time): guard let full = filled(target) else { return self }; step.act = .hold(full, time); label = full.words
        case .type(let text, let submit, let into?): guard let full = filled(into) else { return self }; step.act = .type(text, submit: submit, into: full); label = full.words; key = "into"
        default: return self
        }
        if var body = SkillSteps.object(line) { body[key] = label; step.line = SkillSteps.line(body) }
        return step
    }
}

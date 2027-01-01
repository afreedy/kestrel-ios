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

    init() {}
    init(controls: [ScreenItem], text: [ScreenItem], top: Double, most: Int = 60) {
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
        let described = kept
        for item in read {
            let name = " " + ScreenFinder.plain(item.words) + " "
            // Read off a control that is listed already.
            let known = described.contains { control in
                guard control.box.insetBy(dx: -0.01, dy: -0.01).contains(item.middle) else { return false }
                let label = " " + ScreenFinder.plain(control.words) + " "
                return label.contains(name) || name.contains(label) && label.count > 2
            }
            if !known { kept.append(item) }
        }
        // A keyboard is typed on, not read.
        let keys = kept.filter { $0.words.count == 1 && $0.words.first?.isLetter == true }.count
        if keys > 14 { kept.removeAll { $0.words.count == 1 && $0.words.first?.isLetter == true } }
        if kept.count > most {
            func rank(_ item: ScreenItem) -> Int { item.on != nil ? 0 : item.control ? 1 : item.words.count < 32 ? 2 : 3 }
            kept = Array(kept.enumerated().sorted { (rank($0.element), $0.offset) < (rank($1.element), $1.offset) }.prefix(most).map(\.element))
        }
        // As it is read: down the page, and along each row.
        items = kept.sorted { a, b in
            let (x, y) = (Int(a.box.midY * 60), Int(b.box.midY * 60))
            return x == y ? a.box.midX < b.box.midX : x < y
        }
    }
    private static func same(_ a: CGRect, _ b: CGRect) -> Bool { abs(a.midX - b.midX) < 0.01 && abs(a.midY - b.midY) < 0.01 }

    subscript(number: Int) -> ScreenItem? { items.indices.contains(number - 1) ? items[number - 1] : nil }

    /// `size` is what the model counts places in.
    func told(size: CGSize = CGSize(width: 1000, height: 1000)) -> String {
        guard !items.isEmpty else { return "" }
        return "\n\(Self.title) (number, label, middle)\n" + items.enumerated().map { index, item in
            let state = item.on.map { $0 ? " [on]" : " [off]" } ?? (item.picked ? " [chosen]" : "")
            return "\(index + 1) \(item.words)\(state) \(Int(item.middle.x * size.width)),\(Int(item.middle.y * size.height))"
        }.joined(separator: "\n")
    }

    /// What a numbered target stands for, or nil when it has no number. Two that
    /// disagree: the label counts if it is there. An icon is often called something else.
    func resolve(_ asked: PlanStep.Target) throws -> PlanStep.Target? {
        guard let number = asked.number else { return nil }
        guard let item = self[number] else {
            guard asked.words != nil || asked.spot != nil else { throw PlanStep.Refused(why: "There is no number \(number) on that picture.") }
            return .init(words: asked.words, spot: asked.spot)
        }
        let meant = asked.words.flatMap { ScreenFinder.plain($0) == ScreenFinder.plain(item.words) ? nil : exactly($0) } ?? item
        return .init(words: meant.words, spot: meant.press(pad: DeviceForm.pad))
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
            guard let number = target.number, target.words == nil, let item = list[number] else { return nil }
            return Target(words: item.words, spot: target.spot, number: number)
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

import CoreGraphics
import Foundation

/// Finds Mac screen items by words without hiding the menu bar or browser tabs.
enum MacFinder {
    enum Found: Equatable {
        case one(ScreenItem)
        case none
        case several([ScreenItem])
    }

    /// Said when nothing on the screen has those words.
    static let missing = "wasn't found on the screen"
    static func notThere(_ words: String, in items: [ScreenItem]) -> String {
        let close = ScreenList.close(to: words, in: items)
        return "\"\(words)\" \(missing)." + (close.isEmpty ? "" : " Close to it: " + close.map { "\"\($0)\"" }.joined(separator: ", ") + ".")
    }

    static func plain(_ text: String) -> String {
        let folded = text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
        let chars = Array(folded)
        var out = ""
        out.reserveCapacity(chars.count)
        for i in chars.indices {
            let c = chars[i]
            if c.isLetter || c.isNumber {
                out.append(c)
            } else if c == "'" || c == "\u{2019}" {
                continue
            } else if c == ",", i > 0, i + 1 < chars.count, chars[i - 1].isNumber, chars[i + 1].isNumber {
                // Keep thousands-grouped numbers like "1,363" intact as "1363".
                continue
            } else {
                out.append(" ")
            }
        }
        return out.split(separator: " ").joined(separator: " ")
    }

    /// Characters OCR and UI fonts commonly confuse.
    static func alike(_ text: String) -> String {
        String(text.map { ["0": "o", "1": "l", "i": "l", "|": "l", "5": "s"][$0] ?? $0 })
    }

    /// Normalizes typography for symbol-only labels like "−" vs "-" or "×" vs "*".
    static func symbol(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "\u{2026}", with: "...")
        switch trimmed {
        case "\u{2212}", "\u{2013}", "\u{2014}": return "-"
        case "\u{00D7}", "*": return "×"
        case "\u{00F7}", "/": return "÷"
        default: return trimmed
        }
    }

    /// Menu titles ignore case and treat "…" and "..." as the same.
    static func menuTitle(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "\u{2026}", with: "...")
            .folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
    }

    static func menuMatches(_ wanted: String, _ title: String) -> Bool {
        menuTitle(wanted) == menuTitle(title)
    }

    /// Spoken AX names macOS uses on operator buttons (e.g. Calculator labels "×" as "Multiply").
    private static let symbolControlNames: [String: String] = [
        "+": "add",
        "-": "subtract",
        "×": "multiply",
        "÷": "divide",
        "=": "equals",
        "%": "percent",
    ]

    /// Exact match, then look-alike characters, then a word-boundary prefix of at least 60%.
    static func find(_ words: String, in items: [ScreenItem], near spot: CGPoint? = nil) -> Found {
        let trimmed = words.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .none }
        let wanted = plain(trimmed)
        guard !wanted.isEmpty else {
            // Labels like "+", "×", "=" have no letters or digits.
            let exact = items.filter { $0.words.trimmingCharacters(in: .whitespacesAndNewlines) == trimmed }
            if !exact.isEmpty { return pick(exact, near: spot) }
            let wantedSym = symbol(trimmed)
            let sym = items.filter { symbol($0.words) == wantedSym }
            if !sym.isEmpty { return pick(sym, near: spot) }
            if let altName = symbolControlNames[wantedSym] {
                let named = items.filter { $0.control && plain($0.words) == altName }
                if !named.isEmpty { return pick(named, near: spot) }
            }
            return .none
        }
        let prepared = items.map { ($0, plain($0.words)) }
        let wantedAlike = alike(wanted)
        let passes: [(String) -> Bool] = [
            { $0 == wanted },
            { alike($0) == wantedAlike },
            { label in
                guard Double(wanted.count) >= 0.6 * Double(label.count) else { return false }
                if label.hasPrefix(wanted + " ") { return true }
                // Non-space scripts (CJK) don't separate words with spaces.
                return hasNonSpaceScript(wanted) && label.hasPrefix(wanted)
            },
        ]
        for test in passes {
            let hits = prepared.filter { test($0.1) }.map(\.0)
            if !hits.isEmpty { return pick(hits, near: spot) }
        }
        return .none
    }

    /// Merges controls and OCR items, preferring controls and dropping duplicates of the same thing.
    static func merge(controls: [ScreenItem], ocr: [ScreenItem]) -> [ScreenItem] {
        var kept = [ScreenItem]()
        let ordered = (controls + ocr).sorted { priority($0) < priority($1) }
        for item in ordered {
            let text = plain(item.words)
            let dup = kept.contains { existing in
                guard overlaps(existing.box, item.box) else { return false }
                let existingText = plain(existing.words)
                if !text.isEmpty && !existingText.isEmpty {
                    return existingText == text || alike(existingText) == alike(text)
                }
                return symbol(existing.words) == symbol(item.words)
            }
            if !dup { kept.append(item) }
        }
        return kept
    }

    /// For checks and wait-for: whole words anywhere on a line (or substring for CJK / symbols).
    static func shows(_ words: String, in items: [ScreenItem]) -> Bool {
        let trimmed = words.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        let wanted = plain(trimmed)
        let hasExtraSymbols = trimmed.unicodeScalars.contains { scalar in
            !Character(scalar).isLetter && !Character(scalar).isNumber && !Character(scalar).isWhitespace && !scalar.properties.isGeneralCategoryPunctuation
        }
        if wanted.isEmpty || hasExtraSymbols {
            let lower = trimmed.folding(options: [.caseInsensitive, .widthInsensitive], locale: nil)
            if items.contains(where: { $0.words.folding(options: [.caseInsensitive, .widthInsensitive], locale: nil).contains(lower) }) {
                return true
            }
            if wanted.isEmpty {
                let sym = symbol(trimmed)
                return items.contains { symbol($0.words).contains(sym) }
            }
            return false
        }
        let wantedAlike = alike(wanted)
        let nonSpace = hasNonSpaceScript(wanted)
        for item in items {
            let line = plain(item.words)
            guard !line.isEmpty else { continue }
            if nonSpace {
                if line.contains(wanted) { return true }
            } else {
                let padded = " " + line + " "
                if padded.contains(" " + wanted + " ") || alike(padded).contains(" " + wantedAlike + " ") {
                    return true
                }
            }
        }
        return false
    }

    /// Plain-language region on the display so `.held` tells the caller roughly where matches sit.
    static func region(_ box: CGRect) -> String {
        if box.midY < 0.035 { return "menu bar" }
        let v = box.midY < 0.33 ? "top" : box.midY > 0.67 ? "bottom" : "middle"
        let h = box.midX < 0.33 ? "left" : box.midX > 0.67 ? "right" : "center"
        if v == "middle" && h == "center" { return "center" }
        if v == "middle" { return h }
        if h == "center" { return v }
        return "\(v) \(h)"
    }

    static func describeMultiple(_ words: String, matches: [ScreenItem]) -> String {
        let spots = matches.prefix(5).map { region($0.box) }.joined(separator: ", ")
        let extra = matches.count > 5 ? ", …" : ""
        return "There are \(matches.count) of \"\(words)\" on the screen (\(spots)\(extra)). Say which with \"at\"."
    }

    private static func pick(_ hits: [ScreenItem], near spot: CGPoint?) -> Found {
        var kept = [ScreenItem]()
        for hit in hits.sorted(by: { priority($0) < priority($1) }) {
            if !kept.contains(where: { overlaps($0.box, hit.box) }) {
                kept.append(hit)
            }
        }
        guard let first = kept.first else { return .none }
        if kept.count == 1 { return .one(first) }
        // Prefer interactive controls over non-control labels/OCR text (e.g. <label> next to <input>).
        if let spot {
            let containing = kept.filter { $0.box.insetBy(dx: -0.004, dy: -0.004).contains(spot) }
            if containing.count == 1 { return .one(containing[0]) }
        }
        let controls = kept.filter(\.control)
        if !controls.isEmpty {
            kept = controls
            if kept.count == 1 { return .one(kept[0]) }
        }
        guard let spot else { return .several(kept) }
        // If `at` lands directly inside a single control's box, pick it without guessing.
        let containing = kept.filter { $0.box.insetBy(dx: -0.004, dy: -0.004).contains(spot) }
        if containing.count == 1 { return .one(containing[0]) }
        let ranked = kept.map { item -> (ScreenItem, Double) in
            let dx = max(item.box.minX - spot.x, 0, spot.x - item.box.maxX)
            let dy = max(item.box.minY - spot.y, 0, spot.y - item.box.maxY)
            let edgeDist = hypot(dx, dy)
            let centerDist = hypot(item.middle.x - spot.x, item.middle.y - spot.y)
            return (item, min(edgeDist + centerDist * 0.15, centerDist))
        }.sorted { $0.1 < $1.1 }
        if ranked[0].1 < 0.14, ranked[1].1 > ranked[0].1 * 1.8 {
            return .one(ranked[0].0)
        }
        return .several(kept)
    }

    private static func priority(_ item: ScreenItem) -> Int {
        if item.on != nil { return 0 }
        if item.control { return 1 }
        return 2
    }

    private static func overlaps(_ a: CGRect, _ b: CGRect) -> Bool {
        let pad: CGFloat = 0.006
        if a.insetBy(dx: -pad, dy: -pad).contains(CGPoint(x: b.midX, y: b.midY)) { return true }
        if b.insetBy(dx: -pad, dy: -pad).contains(CGPoint(x: a.midX, y: a.midY)) { return true }
        let inter = a.intersection(b)
        guard !inter.isNull else { return false }
        let minArea = min(a.width * a.height, b.width * b.height)
        return minArea > 0 && (inter.width * inter.height) / minArea > 0.45
    }

    private static func hasNonSpaceScript(_ text: String) -> Bool {
        text.unicodeScalars.contains { s in
            let v = s.value
            return (0x4E00...0x9FFF).contains(v) || (0x3400...0x4DBF).contains(v) ||
                (0x3040...0x30FF).contains(v) || (0xAC00...0xD7AF).contains(v) ||
                (0x0E00...0x0E7F).contains(v)
        }
    }
}

private extension Unicode.Scalar.Properties {
    var isGeneralCategoryPunctuation: Bool {
        switch generalCategory {
        case .connectorPunctuation, .dashPunctuation, .openPunctuation,
             .closePunctuation, .initialPunctuation, .finalPunctuation, .otherPunctuation:
            return true
        default:
            return false
        }
    }
}

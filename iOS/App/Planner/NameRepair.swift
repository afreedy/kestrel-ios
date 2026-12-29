import Foundation

/// Puts names back that speech recognition wrote down by ear: "Lozada" for Lazada,
/// "X code" for Xcode. Apple's most accurate recognizer takes no list of names, so
/// this compares what it wrote with the names on this device by how they sound.
/// Everything happens here. It changes nothing unless one name fits clearly best.
struct NameRepair: Sendable {
    private struct Name: Sendable { let text: String, plain: String, sound: [UInt8], words: Int, everyday: Bool }
    private let names: [Name]
    private let known: Set<String>

    init(_ all: [String]) {
        var seen = Set<String>(), out = [Name]()
        for text in all.lazy.map({ $0.trimmingCharacters(in: .whitespacesAndNewlines) }) {
            let plain = Self.plain(text), words = Self.words(text).count
            // Two letters sound like too much else, and nobody says a name of five words.
            guard plain.utf8.count >= 3, (1...4).contains(words), seen.insert(plain).inserted else { continue }
            out.append(Name(text: text, plain: plain, sound: Self.sound(plain), words: words, everyday: Self.everyday.contains(plain)))
            if out.count == 1500 { break }
        }
        names = out
        known = seen
    }
    var isEmpty: Bool { names.isEmpty }

    /// Someone is being addressed or an app opened, so a name comes next.
    private static let calls: Set<String> = ["open", "launch", "quit", "message", "text", "call", "email", "whatsapp", "tell", "ask"]
    /// A name often follows these, but so does much else.
    private static let leads: Set<String> = ["to", "on", "in", "from", "with", "using", "via", "at", "close", "start", "send"]
    /// Apps named with an ordinary word. In the middle of a sentence it is more likely that word, or one like it.
    private static let everyday: Set<String> = ["books", "calculator", "calendar", "camera", "clock", "compass", "contacts", "files", "fitness", "health", "home", "journal", "magnifier", "mail", "maps", "measure", "messages", "music", "news",
        "notes", "passwords", "phone", "photos", "podcasts", "preview", "reminders", "settings", "shortcuts", "stocks", "tips", "translate", "wallet", "watch", "weather", "word", "excel", "paint", "teams", "threads", "signal", "zoom", "grab",
        "things", "bear", "steam", "slack", "outlook", "terminal", "freeform", "messenger", "games", "store", "chess", "dictionary", "stickies", "automator", "console"]
    /// No name is heard as one of these.
    private static let plainWords: Set<String> = ["a", "an", "the", "my", "your", "his", "her", "our", "their", "it", "its", "this", "that", "these", "those", "me", "him", "them", "us", "you", "i", "we", "they", "he", "she",
        "and", "or", "but", "then", "if", "so", "to", "on", "in", "of", "for", "from", "with", "at", "by", "up", "down", "off", "out", "is", "are", "was", "be", "do", "does", "did", "not", "no", "yes",
        "saying", "say", "says", "about", "as", "than", "whether", "like", "all", "some", "any", "one", "two", "new", "next", "last", "first", "second", "what", "when", "where", "who", "how", "why", "there", "here", "now", "today", "tomorrow", "please", "app", "page", "tab", "window"]

    func fix(_ text: String) -> String {
        guard !names.isEmpty, !text.isEmpty, text.utf8.count < 2000 else { return text }
        let spans = Self.spans(text)
        guard !spans.isEmpty else { return text }
        let heard = spans.map { Self.plain(String(text[$0])) }
        var out = "", from = text.startIndex, i = 0
        while i < spans.count {
            guard let (name, count) = best(heard, spans, text, at: i) else { i += 1; continue }
            out += text[from..<spans[i].lowerBound]
            out += name
            from = spans[i + count - 1].upperBound
            i += count
        }
        return out + text[from...]
    }

    /// Two versions of the same words. `other` was written by a recognizer that was told
    /// these names, so where it has one, that is what was said.
    func merge(_ text: String, with other: String) -> String {
        guard !names.isEmpty else { return text }
        let spans = Self.spans(text), a = spans.map { Self.plain(String(text[$0])) }, b = Self.words(other).map(Self.plain)
        guard !a.isEmpty, !b.isEmpty, a.count * b.count < 40_000 else { return text }
        // Words both have, in order.
        var table = [[Int]](repeating: [Int](repeating: 0, count: b.count + 1), count: a.count + 1)
        for i in a.indices.reversed() { for j in b.indices.reversed() { table[i][j] = a[i] == b[j] ? table[i + 1][j + 1] + 1 : max(table[i + 1][j], table[i][j + 1]) } }
        var gaps = [(Range<Int>, Range<Int>)](), i = 0, j = 0, fromA = 0, fromB = 0
        while i < a.count, j < b.count {
            if a[i] == b[j] {
                if i > fromA, j > fromB { gaps.append((fromA..<i, fromB..<j)) }
                i += 1; j += 1; fromA = i; fromB = j
            } else if table[i + 1][j] >= table[i][j + 1] { i += 1 } else { j += 1 }
        }
        if a.count > fromA, b.count > fromB { gaps.append((fromA..<a.count, fromB..<b.count)) }
        var out = text
        for (mine, theirs) in gaps.reversed() where mine.count <= 4 {
            guard let name = names.first(where: { $0.plain == b[theirs].joined() }),
                  !known.contains(a[mine].joined()) else { continue }
            let sound = Self.sound(a[mine].joined())
            guard Self.distance(sound, name.sound) / Double(max(sound.count, name.sound.count, 1)) <= 0.55 else { continue }
            out.replaceSubrange(spans[mine.lowerBound].lowerBound..<spans[mine.upperBound - 1].upperBound, with: name.text)
        }
        return out
    }

    private func best(_ heard: [String], _ spans: [Range<String.Index>], _ text: String, at i: Int) -> (String, Int)? {
        let before = i > 0 ? heard[i - 1] : ""
        let limit = Self.calls.contains(before) ? 0.30 : Self.leads.contains(before) ? 0.20 : 0.10
        var top: (name: Name, count: Int, off: Double)?, second = Double.infinity
        for count in 1...min(4, spans.count - i) {
            let part = heard[i..<(i + count)]
            // A name doesn't run over the end of a sentence.
            if count > 1, text[spans[i + count - 2].upperBound..<spans[i + count - 1].lowerBound].contains(where: { ".?!".contains($0) }) { break }
            let plain = part.joined()
            // Already a name, or the start of a longer one that is written right.
            if known.contains(plain) {
                guard let exact = names.first(where: { $0.plain == plain }), count > 1 || exact.words > 1 else { return nil }
                let written = String(text[spans[i].lowerBound..<spans[i + count - 1].upperBound])
                return written == exact.text ? nil : (exact.text, count)
            }
            if part.contains(where: Self.plainWords.contains) { if count == 1 { return nil }; continue }
            guard plain.utf8.count >= 4 else { continue }
            let sound = Self.sound(plain)
            for name in names where abs(name.words - count) <= 2 && (limit >= 0.3 || !name.everyday) {
                let long = Double(max(sound.count, name.sound.count))
                guard Double(abs(sound.count - name.sound.count)) <= long * 0.4 else { continue }
                let off = Self.distance(sound, name.sound) / long
                // "Deliver" isn't Deliveroo, and "message" isn't Messages: one goes on where the other is whole.
                guard off == 0 || !(name.plain.hasPrefix(plain) || plain.hasPrefix(name.plain)) else { continue }
                // Short names have little to go by.
                guard off <= (long < 5 ? limit * 0.5 : limit) else { continue }
                if off < top?.off ?? .infinity {
                    if let old = top, old.name.plain != name.plain { second = old.off }
                    top = (name, count, off)
                } else if name.plain != top?.name.plain { second = min(second, off) }
            }
        }
        // Two names that fit about as well are a guess.
        guard let top, second - top.off >= 0.05 else { return nil }
        return (top.name.text, top.count)
    }

    // MARK: How it sounds

    static func plain(_ text: String) -> String {
        String(text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil).filter { $0.isLetter || $0.isNumber })
    }
    private static func spans(_ text: String) -> [Range<String.Index>] {
        var out = [Range<String.Index>](), start: String.Index?
        for i in text.indices {
            let c = text[i], inside = c.isLetter || c.isNumber || ((c == "'" || c == "’") && start != nil)
            if inside { if start == nil { start = i } } else if let s = start { out.append(s..<i); start = nil }
        }
        if let s = start { out.append(s..<text.endIndex) }
        return out
    }
    private static func words(_ text: String) -> [String] { spans(text).map { String(text[$0]) } }

    /// Letters that sound alike become one: "ck", "q" and hard "c" are all a "k".
    static func sound(_ plain: String) -> [UInt8] {
        let s = Array(plain.utf8)
        var out = [UInt8]()
        func add(_ b: UInt8) { if out.last != b { out.append(b) } }
        func add(_ c: Unicode.Scalar) { add(UInt8(ascii: c)) }
        var i = 0
        while i < s.count {
            let c = Character(UnicodeScalar(s[i])), next = i + 1 < s.count ? Character(UnicodeScalar(s[i + 1])) : " "
            switch (c, next) {
            case ("p", "h"): add("f"); i += 1
            case ("c", "h"), ("s", "h"): add("j"); i += 1
            case ("w", "h"): add("w"); i += 1
            case ("c", "k"): add("k"); i += 1
            case ("g", "h"): i += 1
            case ("c", "e"), ("c", "i"), ("c", "y"): add("s")
            case ("c", _), ("q", _): add("k")
            case ("x", _): add("k"); add("s")
            case ("z", _): add("s")
            // At the end of a syllable these only colour the vowel.
            case ("w", _), ("y", _), ("h", _):
                let vowel = "aeiou".contains(next)
                if vowel, i == 0 || !"aeiou".contains(Character(UnicodeScalar(s[i - 1]))) { add(s[i]) } else if c == "y", i > 0 { add("i") }
            // Also part of a letter that isn't English, such as in 微信.
            default: add(s[i])
            }
            i += 1
        }
        return out
    }
    private static let pairs: [UInt8: UInt8] = Dictionary(uniqueKeysWithValues: ["gk", "bp", "dt", "vf", "mn", "sj"].flatMap { p in
        let b = Array(p.utf8); return [(b[0], b[1]), (b[1], b[0])]
    })
    private static func vowel(_ b: UInt8) -> Bool { b == 97 || b == 101 || b == 105 || b == 111 || b == 117 }
    /// Edit distance where a wrong vowel or a voiced consonant counts for less.
    static func distance(_ a: [UInt8], _ b: [UInt8]) -> Double {
        var row = [0.0]
        for y in b { row.append(row.last! + (vowel(y) ? 0.5 : 1)) }
        for x in a {
            var diagonal = row[0]
            let gone = vowel(x) ? 0.5 : 1.0
            row[0] += gone
            for j in b.indices {
                let y = b[j], swap = x == y ? 0 : vowel(x) && vowel(y) ? 0.35 : pairs[x] == y ? 0.5 : 1.2
                let value = min(diagonal + swap, row[j + 1] + gone, row[j] + (vowel(y) ? 0.5 : 1))
                diagonal = row[j + 1]
                row[j + 1] = value
            }
        }
        return row[b.count]
    }
}

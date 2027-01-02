import CoreGraphics
import Foundation

/// Pure verification helpers for honest step outcomes across iOS and Mac:
/// - New typed text vs pre-existing text and positive mismatch detection before Return
/// - Pre-existing `expect` baseline checks
/// - Legitimate no-visible-change tap detection on iOS
enum StepVerify {
    enum TypingVerdict: Equatable, Sendable {
        /// Typed text is confirmed as newly present in the field.
        case verified
        /// Legitimate partial/autocorrected change (e.g. autocorrect, length limit): stay `sent`, do not stop.
        case plausible
        /// Field is unreadable, secure, masked, empty-reporting, or stale/unchanged: stay `sent`, do not stop.
        case unchecked
        /// Positive evidence that the field changed to text that clearly does not match what was typed.
        case mismatch
    }

    struct FieldSnapshot: Equatable, Sendable {
        var value: String?
        var secure: Bool = false
    }

    enum TypeStepResult: Equatable, Sendable {
        case did(String), sent(String), held(String), unsure(String)
    }

    private enum MatchKind { case exact, plausible, mismatch }

    // MARK: Typing verification (Items 6 & 7)

    static func normalize(_ text: String) -> String {
        var mapped = ""
        mapped.reserveCapacity(text.count)
        var lastWasDash = false
        for ch in text {
            switch ch {
            case "\r\n", "\r", "\n":
                mapped.append(" ")
                lastWasDash = false
            case "\u{2018}", "\u{2019}", "\u{201A}", "\u{201B}":
                mapped.append("'")
                lastWasDash = false
            case "\u{201C}", "\u{201D}", "\u{201E}", "\u{201F}":
                mapped.append("\"")
                lastWasDash = false
            case "-", "\u{2011}", "\u{2013}", "\u{2014}", "\u{2212}":
                if !lastWasDash { mapped.append("-") }
                lastWasDash = true
            case "\u{2026}":
                mapped.append("...")
                lastWasDash = false
            case "\u{00A0}", "\u{2007}", "\u{202F}":
                mapped.append(" ")
                lastWasDash = false
            default:
                mapped.append(ch)
                lastWasDash = false
            }
        }
        let folded = mapped.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
        return folded.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    }

    private static func stripWhitespace(_ text: String) -> String {
        String(text.filter { !$0.isWhitespace })
    }

    private static func alnum(_ text: String) -> String {
        String(normalize(text).filter { $0.isLetter || $0.isNumber })
    }

    private static func digits(_ text: String) -> String {
        String(text.folding(options: [.widthInsensitive], locale: nil).filter { $0.isASCII && $0.isNumber })
    }

    static func isMasked(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        let maskChars: Set<Character> = ["\u{2022}", "\u{25CF}", "\u{25E6}", "*", "\u{2217}", "\u{00B7}"]
        return trimmed.allSatisfy { maskChars.contains($0) }
    }

    static func snippet(_ value: String?, maxLength: Int = 200) -> String? {
        guard let value, !value.isEmpty, !isMasked(value) else { return nil }
        if value.count <= maxLength { return value }
        return String(value.prefix(maxLength)) + "…"
    }

    static func joinNote(_ a: String, _ b: String) -> String {
        let first = a.trimmingCharacters(in: .whitespacesAndNewlines)
        let second = b.trimmingCharacters(in: .whitespacesAndNewlines)
        if first.isEmpty { return second }
        if second.isEmpty { return first }
        return first + " " + second
    }

    static func verifyTyping(before: String?, typed: String, after: String?, replace: Bool) -> TypingVerdict {
        if typed.isEmpty {
            if replace, let after, after.isEmpty, let before, !before.isEmpty { return .verified }
            return .unchecked
        }
        guard let after, !after.isEmpty else { return .unchecked }
        if isMasked(after) && !isMasked(typed) { return .unchecked }
        if typed.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            guard let before else { return .unchecked }
            return after != before ? .verified : .unchecked
        }
        if after.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return .unchecked }
        guard let before else { return .unchecked }
        if after == before { return .unchecked }

        let normBefore = normalize(before)
        let normTyped = normalize(typed)
        let normAfter = normalize(after)
        if normAfter == normBefore {
            return after.trimmingCharacters(in: .whitespacesAndNewlines) == typed.trimmingCharacters(in: .whitespacesAndNewlines)
                ? .verified : .unchecked
        }

        if replace {
            if isFailedReplace(normBefore: normBefore, normTyped: normTyped, normAfter: normAfter, typed: typed) {
                return .mismatch
            }
            return toVerdict(matchText(typed: typed, actual: after))
        }

        // Insertion or selection replacement: check raw, normalized, and alnum representations.
        if fitsAsEdit(before: Array(before), typed: Array(typed), after: Array(after)) { return .verified }
        let bChars = Array(normBefore), tChars = Array(normTyped), aChars = Array(normAfter)
        if fitsAsEdit(before: bChars, typed: tChars, after: aChars) { return .verified }
        let bAlnum = alnum(before), tAlnum = alnum(typed), aAlnum = alnum(after)
        if !tAlnum.isEmpty, aAlnum != bAlnum,
           fitsAsEdit(before: Array(bAlnum), typed: Array(tAlnum), after: Array(aAlnum)) {
            return .verified
        }

        // Extract the minimal changed slice between normBefore and normAfter.
        let p = commonPrefixCount(bChars, aChars)
        let maxS = max(0, min(bChars.count, aChars.count) - p)
        let s = min(commonSuffixCount(bChars, aChars), maxS)
        let delta = p <= aChars.count - s ? String(aChars[p..<(aChars.count - s)]) : ""

        if !delta.isEmpty {
            let m = matchText(typed: typed, actual: delta)
            if m == .exact { return .verified }
            if m == .plausible { return .plausible }
        }

        // Whole-field replacement or partial selection overlap only when `before` was actually modified/replaced.
        if p + s < bChars.count {
            let whole = matchText(typed: typed, actual: after)
            if whole == .exact { return .verified }
            if whole == .plausible { return .plausible }

            // Word-expanded delta handles selections overlapping typed text with autocorrect/autocomplete.
            var left = p
            while left > 0, aChars[left - 1] != " " { left -= 1 }
            var right = aChars.count - s
            while right < aChars.count, aChars[right] != " " { right += 1 }
            if left < p || right > aChars.count - s {
                let expanded = String(aChars[left..<right])
                let expMatch = matchText(typed: typed, actual: expanded)
                if expMatch == .exact { return .verified }
                if expMatch == .plausible { return .plausible }
            }

            // Typing appended after an earlier word that got autocorrected at the same time.
            if !delta.isEmpty, normAfter.hasSuffix(normTyped) {
                let rem = String(normAfter.dropLast(normTyped.count)).trimmingCharacters(in: .whitespacesAndNewlines)
                if !rem.isEmpty, matchText(typed: before, actual: rem) != .mismatch { return .plausible }
            }
        }

        // Whole-field numeric/currency reformat (e.g. "1234" + "56" -> "$123,456.00").
        if !before.isEmpty, numericOrDateMatch(typed: before + typed, actual: after) { return .verified }

        return .mismatch
    }

    private static func isFailedReplace(normBefore: String, normTyped: String, normAfter: String, typed: String) -> Bool {
        guard normBefore.count >= 2, !normTyped.contains(normBefore), !isSchemeOrSymbol(normBefore) else { return false }
        if normAfter.hasPrefix(normBefore), normAfter.count > normBefore.count {
            let rest = String(normAfter.dropFirst(normBefore.count)).trimmingCharacters(in: .whitespacesAndNewlines)
            if !rest.isEmpty, matchText(typed: typed, actual: rest) != .mismatch { return true }
        }
        if normAfter.hasSuffix(normBefore), normAfter.count > normBefore.count {
            let rest = String(normAfter.dropLast(normBefore.count)).trimmingCharacters(in: .whitespacesAndNewlines)
            if !rest.isEmpty, matchText(typed: typed, actual: rest) != .mismatch { return true }
        }
        let bChars = Array(normBefore), tChars = Array(normTyped), aChars = Array(normAfter)
        if aChars.count >= bChars.count + tChars.count, fitsAsEdit(before: bChars, typed: tChars, after: aChars) {
            return true
        }
        return false
    }

    private static func isSchemeOrSymbol(_ norm: String) -> Bool {
        if ["http://", "https://", "www."].contains(norm) { return true }
        return !norm.contains(where: { $0.isLetter || $0.isNumber })
    }

    private static func toVerdict(_ kind: MatchKind) -> TypingVerdict {
        switch kind {
        case .exact: .verified
        case .plausible: .plausible
        case .mismatch: .mismatch
        }
    }

    private static func matchText(typed: String, actual: String) -> MatchKind {
        let t = normalize(typed), a = normalize(actual)
        guard !t.isEmpty, !a.isEmpty else { return .mismatch }
        if a == t { return .exact }
        if stripWhitespace(a) == stripWhitespace(t) { return .exact }
        let tAlnum = alnum(t), aAlnum = alnum(a)
        if !tAlnum.isEmpty, aAlnum == tAlnum { return .exact }
        if numericOrDateMatch(typed: typed, actual: actual) { return .exact }

        // Autocomplete suffix and URL auto-prefixing.
        if a.hasPrefix(t) { return .exact }
        let aNoScheme = stripURLPrefix(a)
        let tNoSlash = t.hasSuffix("/") ? String(t.dropLast()) : t
        let aNoSlash = aNoScheme.hasSuffix("/") ? String(aNoScheme.dropLast()) : aNoScheme
        if aNoScheme != a, aNoSlash == tNoSlash || aNoScheme.hasPrefix(t) { return .exact }
        if !tAlnum.isEmpty, tAlnum.count >= 2, aAlnum.hasPrefix(tAlnum) { return .exact }

        // Fields with a length limit or single-line fields taking the first line.
        if t.hasPrefix(a) { return .plausible }
        if !aAlnum.isEmpty, tAlnum.hasPrefix(aAlnum), a.count <= t.count + 4 { return .plausible }

        // Spell autocorrect tolerance (never apply fuzzy edits to pure numbers/codes without letters).
        if t.contains(where: \.isLetter) {
            let tChars = Array(t), aChars = Array(a)
            let maxLen = max(tChars.count, aChars.count)
            let minLen = min(tChars.count, aChars.count)
            if maxLen <= 200 {
                if maxLen >= 3, minLen * 2 >= maxLen {
                    let dist = damerauLevenshtein(tChars, aChars)
                    let limit = max(1, Int(Double(maxLen) * 0.30))
                    if dist <= limit { return .plausible }
                }
                // Autocorrect combined with autocomplete suffix.
                if aChars.count > tChars.count, tChars.count >= 4 {
                    let dist = damerauLevenshtein(tChars, Array(aChars.prefix(tChars.count)))
                    if dist <= max(1, Int(Double(tChars.count) * 0.25)) { return .plausible }
                }
            } else {
                let tWords = t.split { !$0.isLetter && !$0.isNumber }.map(String.init)
                let aWords = Set(a.split { !$0.isLetter && !$0.isNumber }.map(String.init))
                if !tWords.isEmpty {
                    let hits = tWords.filter { aWords.contains($0) }.count
                    if Double(hits) / Double(tWords.count) >= 0.70 { return .plausible }
                }
            }
        }
        return .mismatch
    }

    private static func stripURLPrefix(_ text: String) -> String {
        var s = text
        for prefix in ["https://", "http://"] where s.hasPrefix(prefix) {
            s = String(s.dropFirst(prefix.count))
            break
        }
        if s.hasPrefix("www.") { s = String(s.dropFirst(4)) }
        return s
    }

    private static func parseNumeric(_ text: String) -> Double? {
        guard !text.contains(where: \.isLetter) else { return nil }
        let strip: Set<Character> = [" ", ",", "_", "$", "\u{20AC}", "\u{00A3}", "\u{00A5}", "\u{20B9}", "\u{20A9}", "\u{00A2}", "%"]
        let cleaned = String(text.filter { !strip.contains($0) })
        guard !cleaned.isEmpty, cleaned.contains(where: \.isNumber) else { return nil }
        return Double(cleaned)
    }

    private static let monthNumbers: [String: Int] = [
        "jan": 1, "january": 1, "feb": 2, "february": 2, "mar": 3, "march": 3,
        "apr": 4, "april": 4, "may": 5, "jun": 6, "june": 6,
        "jul": 7, "july": 7, "aug": 8, "august": 8, "sep": 9, "sept": 9, "september": 9,
        "oct": 10, "october": 10, "nov": 11, "november": 11, "dec": 12, "december": 12,
    ]
    private static let dateNoiseWords: Set<String> = [
        "am", "pm", "mon", "monday", "tue", "tues", "tuesday", "wed", "wednesday",
        "thu", "thur", "thurs", "thursday", "fri", "friday", "sat", "saturday", "sun", "sunday",
    ]

    private static func dateTimeGroups(_ text: String) -> [Int]? {
        let tokens = text.split { !$0.isLetter && !$0.isNumber }.map(String.init)
        guard !tokens.isEmpty else { return nil }
        var groups = [Int]()
        var isPM = false, isAM = false
        for tok in tokens {
            if tok == "pm" { isPM = true; continue }
            if tok == "am" { isAM = true; continue }
            if let m = monthNumbers[tok] { groups.append(m); continue }
            if dateNoiseWords.contains(tok) { continue }
            var raw = tok
            for suffix in ["st", "nd", "rd", "th"] where raw.hasSuffix(suffix) && raw.count > suffix.count {
                let head = String(raw.dropLast(suffix.count))
                if head.allSatisfy(\.isNumber) { raw = head; break }
            }
            guard let n = Int(raw) else { return nil }
            groups.append(n)
        }
        guard (2...4).contains(groups.count) else { return nil }
        if isPM, let first = groups.first, (1...11).contains(first) { groups[0] = first + 12 }
        if isAM, let first = groups.first, first == 12 { groups[0] = 0 }
        return groups
    }

    private static func numericOrDateMatch(typed: String, actual: String) -> Bool {
        let t = normalize(typed), a = normalize(actual)
        guard !t.isEmpty, !a.isEmpty else { return false }
        if let tv = parseNumeric(t), let av = parseNumeric(a), abs(tv - av) <= 1e-6 { return true }
        let td = digits(t), ad = digits(a)
        if !t.contains(where: \.isLetter), !a.contains(where: \.isLetter), td.count >= 4 {
            if td == ad { return true }
            if td.count >= 7, ad.hasSuffix(td), ad.count - td.count <= 4 { return true }
        }
        if let tg = dateTimeGroups(t), let ag = dateTimeGroups(a) {
            if tg.sorted() == ag.sorted() { return true }
            // Allow 12h/24h conversion when typed had no AM/PM (e.g. "9:30" vs "09:30 AM", "2:30" vs "14:30").
            if tg.count == 2, ag.count == 2, tg[1] == ag[1], abs(tg[0] - ag[0]) == 12 { return true }
        }
        return false
    }

    /// True iff `after` equals `before` with some contiguous substring (empty for insert, whole for select-all)
    /// replaced by `typed`, while `after != before`.
    private static func fitsAsEdit(before: [Character], typed: [Character], after: [Character]) -> Bool {
        guard !typed.isEmpty, before != after, after.count >= typed.count,
              after.count - typed.count <= before.count else { return false }
        let p = commonPrefixCount(before, after)
        let s = commonSuffixCount(before, after)
        let low = max(0, after.count - s - typed.count)
        let high = min(p, after.count - typed.count)
        guard low <= high else { return false }
        for start in low...high {
            if after[start..<(start + typed.count)].elementsEqual(typed) { return true }
        }
        return false
    }

    private static func commonPrefixCount(_ a: [Character], _ b: [Character]) -> Int {
        let limit = min(a.count, b.count)
        var i = 0
        while i < limit, a[i] == b[i] { i += 1 }
        return i
    }

    private static func commonSuffixCount(_ a: [Character], _ b: [Character]) -> Int {
        let limit = min(a.count, b.count)
        var i = 0
        while i < limit, a[a.count - 1 - i] == b[b.count - 1 - i] { i += 1 }
        return i
    }

    private static func damerauLevenshtein(_ a: [Character], _ b: [Character]) -> Int {
        let n = a.count, m = b.count
        if n == 0 { return m }
        if m == 0 { return n }
        var prev2 = [Int](repeating: 0, count: m + 1)
        var prev1 = Array(0...m)
        var curr = [Int](repeating: 0, count: m + 1)
        for i in 1...n {
            curr[0] = i
            for j in 1...m {
                let cost = a[i - 1] == b[j - 1] ? 0 : 1
                var best = min(prev1[j] + 1, curr[j - 1] + 1, prev1[j - 1] + cost)
                if i > 1, j > 1, a[i - 1] == b[j - 2], a[i - 2] == b[j - 1] {
                    best = min(best, prev2[j - 2] + 1)
                }
                curr[j] = best
            }
            prev2 = prev1
            prev1 = curr
        }
        return prev1[m]
    }

    // MARK: Post-focus typing + read-back-before-Return flow (Mac)

    static func finishType(
        text: String,
        replace: Bool,
        submit: Bool,
        readBefore: () async -> FieldSnapshot,
        prepareReplace: () async -> Bool,
        clearEmpty: () async -> Bool,
        sendText: () async -> Bool,
        readAfter: () async -> FieldSnapshot,
        pressReturn: () async -> Bool,
        sleepMs: (UInt64) async -> Void,
        isCancelled: () -> Bool = { Task.isCancelled }
    ) async -> TypeStepResult {
        if text.isEmpty && !replace {
            if submit {
                guard await pressReturn() else { return .unsure("Cancelled before pressing Return.") }
                return .sent("Pressed Return.")
            }
            return .sent("Typed.")
        }

        let before = await readBefore()
        if before.secure {
            return .held("Won't type into a password field.")
        }

        if replace {
            guard await prepareReplace() else { return .held("Cancelled while selecting text.") }
            if text.isEmpty {
                guard await clearEmpty() else { return .unsure("Selected text, then cancelled before clearing.") }
            }
        }

        if !text.isEmpty {
            guard await sendText() else {
                return .unsure("Typing was interrupted; part of the text may have been entered.")
            }
        }

        // Read back BEFORE pressing Return. Zero extra sleep on the fast path when attempt 0 already verifies.
        var after = await readAfter()
        var verdict: TypingVerdict
        var sleptMs: UInt64 = 0

        if after.secure {
            verdict = .unchecked
            after.value = nil
        } else if before.value == nil {
            // Without a pre-typing baseline we can neither prove newness nor claim mismatch.
            verdict = .unchecked
        } else {
            verdict = verifyTyping(before: before.value, typed: text, after: after.value, replace: replace)
            if verdict != .verified && !isCancelled() {
                var previous = after.value
                var stable = 0
                for delay: UInt64 in [15, 25, 35] {
                    await sleepMs(delay)
                    sleptMs += delay
                    if isCancelled() { break }
                    after = await readAfter()
                    if after.secure {
                        verdict = .unchecked
                        after.value = nil
                        break
                    }
                    verdict = verifyTyping(before: before.value, typed: text, after: after.value, replace: replace)
                    if verdict == .verified { break }
                    if after.value == previous {
                        stable += 1
                        if verdict == .plausible && stable >= 1 { break }
                        if verdict == .mismatch && stable >= 2 { break }
                    } else {
                        previous = after.value
                        stable = 0
                    }
                }
                // Still actively changing on the final read: slow streaming update, not a mismatch.
                if verdict == .mismatch && stable == 0 && !after.secure && !isCancelled() {
                    await sleepMs(35)
                    sleptMs += 35
                    after = await readAfter()
                    if after.secure {
                        verdict = .unchecked
                        after.value = nil
                    } else {
                        verdict = verifyTyping(before: before.value, typed: text, after: after.value, replace: replace)
                        if verdict == .mismatch && after.value != previous {
                            verdict = .unchecked
                        }
                    }
                }
            }
        }

        let safeSnippet = after.secure ? nil : snippet(after.value)
        if verdict == .mismatch {
            // Stop and replan: never press Return and never retype automatically.
            return .unsure(safeSnippet.map { "Typed text didn't match. Field reads: \($0)" } ?? "Typed text didn't match.")
        }

        if submit {
            if sleptMs < 25 { await sleepMs(25 - sleptMs) }
            guard await pressReturn() else {
                return .unsure("Typed text, then cancelled before pressing Return.")
            }
        }

        if verdict == .verified {
            if text.isEmpty && replace { return .did("Cleared field.") }
            return .did(safeSnippet.map { "Typed. Field reads: \($0)" } ?? "Typed.")
        }
        if text.isEmpty && replace {
            return .sent(safeSnippet.map { "Tried to clear field. Field reads: \($0)" } ?? "Tried to clear field.")
        }
        return .sent(safeSnippet.map { "Typed. Field reads: \($0)" } ?? "Typed.")
    }

    // MARK: Pre-existing expect baseline (Item 8)

    static func preExistingExpect(
        check: PlanStep.Check?,
        acts: Bool,
        opens: Bool,
        baseline: [ScreenItem]?,
        shows: (String, [ScreenItem]) -> Bool
    ) -> String? {
        guard acts, !opens, case .shows(let words)? = check,
              let baseline, !baseline.isEmpty else { return nil }
        guard shows(words, baseline) else { return nil }
        return "\"\(words)\" was already on screen before this step."
    }

    // MARK: iOS dead-tap exceptions (Item 9)

    private static let silentTapLabels: Set<String> = [
        "copy", "copy link", "copy text", "copy address", "copy url", "copy code",
        "copy image", "copy message", "copy all", "copy phone number", "copy email",
        "play", "pause", "play pause", "mute", "unmute", "speak", "pronounce",
        "listen", "read aloud", "volume up", "volume down", "refresh", "reload", "sync",
    ]

    static func tapMayNotChangeScreen(label: String?, picked: Bool) -> Bool {
        if picked { return true }
        guard let label else { return false }
        let clean = normalize(label)
        guard !clean.isEmpty else { return false }
        return silentTapLabels.contains(clean) || clean.hasPrefix("copy ")
    }

    static func isKeypadLabel(_ label: String?) -> Bool {
        guard let raw = label?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return false }
        if raw.count == 1, let c = raw.first {
            return (c.isASCII && c.isNumber) || "+-−×÷*/=.%#".contains(c)
        }
        let upper = raw.uppercased()
        return upper == "AC" || upper == "C" || raw == "\u{232B}"
    }
}

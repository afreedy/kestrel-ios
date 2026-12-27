import CryptoKit
import Foundation

/// Requests that went right, as the steps that did them. Asked again in the same
/// words, they need no model. Every step is still checked on the screen, and a
/// surprise hands over to the model. Kept on this phone only.
struct RouteMemory: Codable, Equatable {
    struct Route: Codable, Equatable { var lines: [String]; var used: Date; var failures = 0 }
    private(set) var routes = [String: Route]()
    static let most = 100

    static func key(_ request: String) -> String {
        var text = ScreenFinder.plain(request)
        var changed = true
        while changed {
            changed = false
            for prefix in ["kestrel ", "hey ", "okay ", "ok ", "please ", "can you ", "could you ", "would you ", "just ", "now ", "go ahead and "]
            where text.hasPrefix(prefix) && text.count > prefix.count {
                text.removeFirst(prefix.count)
                changed = true
            }
            for suffix in [" please", " now", " for me", " thanks", " thank you"]
            where text.hasSuffix(suffix) && text.count > suffix.count {
                text.removeLast(suffix.count)
                changed = true
            }
        }
        for (synonym, canonical) in [
            ("switch on ", "turn on "), ("enable ", "turn on "), ("activate ", "turn on "),
            ("switch off ", "turn off "), ("disable ", "turn off "), ("deactivate ", "turn off "),
            ("launch ", "open "), ("switch to ", "open "),
        ] where text.hasPrefix(synonym) {
            text = canonical + text.dropFirst(synonym.count)
            break
        }
        if ["show storage", "show iphone storage", "show ipad storage"].contains(text) { return "show device storage" }
        return text
    }

    static func safeLabel(_ label: String) -> Bool {
        let blocked: Set<String> = [
            "buy", "purchase", "pay", "payment", "send", "submit", "share", "publish",
            "post", "delete", "erase", "remove", "empty", "reset", "transfer",
            "allow", "approve", "authorize", "confirm", "password", "passcode", "install",
        ]
        let words = ScreenFinder.plain(label).split(separator: " ")
        return !words.isEmpty && words.count <= 8 && !words.contains { blocked.contains(String($0)) }
    }

    /// Learn inside system settings only. Its labels and checks describe UI, not documents.
    static func settingsApp(_ app: String) -> Bool {
        ["settings", "system settings", "system preferences"].contains(ScreenFinder.plain(app))
    }

    /// Index by the normalized request without retaining the owner's wording.
    private static func fingerprint(_ key: String) -> String {
        "v2:" + SHA256.hash(data: Data(key.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    mutating func store(_ request: String, lines: [String], at date: Date = Date()) {
        let key = Self.key(request)
        guard !request.contains("?"), !key.isEmpty, key.count <= 200, Self.safeLabel(key) else { return }
        let cleaned = lines.compactMap(Self.withoutScreenData)
        guard cleaned.count == lines.count else { return }
        routes[Self.fingerprint(key)] = Route(lines: cleaned, used: date)
        while routes.count > Self.most, let old = routes.min(by: { $0.value.used < $1.value.used })?.key { routes[old] = nil }
    }

    func savedLines(_ request: String) -> [String]? {
        guard !request.contains("?"), !routes.isEmpty, let route = routes[Self.fingerprint(Self.key(request))] else { return nil }
        let result = route.lines.compactMap(Self.withoutScreenData)
        return result.count == route.lines.count ? result : nil
    }

    private static func withoutScreenData(_ line: String) -> String? {
        guard let original = (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any],
              let act = original["do"] as? String else { return nil }
        let allowed: Set<String> = ["do", "app", "on", "kind", "set", "expect", "for", "seconds"]
        let body = act == "done" ? ["do": act] : original.filter { allowed.contains($0.key) }
        guard let data = try? JSONSerialization.data(withJSONObject: body, options: [.sortedKeys]) else { return nil }
        return String(decoding: data, as: UTF8.self)
    }

    /// Only a route that works from any screen, finds everything by its words and
    /// leaves nothing to judge. Typed text is never kept.
    static func keeps(_ steps: [PlanStep], outcomes: [PlanExecutor.Outcome]) -> Bool {
        guard steps.count == outcomes.count, outcomes.allSatisfy(\.fine), steps.count > 1, steps.count <= 24,
              case .open = steps.first?.act, case .done = steps.last?.act else { return false }
        return steps.allSatisfy { step in
            switch step.act {
            case .open, .done, .all: true
            case .tap(let target): target.words != nil && step.check != nil
            case .set(let target, _): target.words != nil
            case .wait(let words, _): words != nil
            default: false
            }
        }
    }
    mutating func learn(_ request: String, _ steps: [PlanStep], outcomes: [PlanExecutor.Outcome], at date: Date = Date()) {
        guard Self.keeps(steps, outcomes: outcomes), Self.replayable(steps) else { return }
        store(request, lines: steps.map(\.line), at: date)
    }
    private static func replayable(_ steps: [PlanStep]) -> Bool {
        guard (3...24).contains(steps.count), case .open(let app) = steps.first?.act, settingsApp(app), case .done = steps.last?.act else { return false }
        return steps.dropFirst().dropLast().allSatisfy { step in
            guard step.check.map({ safeLabel($0.words) }) != false else { return false }
            switch step.act {
            case .tap(let target): return target.words.map(safeLabel) == true && step.check != nil
            case .set(let target, _): return target.words.map(safeLabel) == true
            case .wait(let words, _): return words.map(safeLabel) == true
            default: return false
            }
        }
    }
    /// Places on an old picture mean nothing now, so they are dropped.
    func recall(_ request: String) -> [PlanStep]? {
        guard let lines = savedLines(request) else { return nil }
        let steps = lines.compactMap { try? PlanStep.read($0) }
        return steps.count == lines.count && Self.replayable(steps) ? steps : nil
    }
    // First-use navigation only. Check each page through the same executor as a learned route.
    static func settingsNavigation(_ request: String) -> [PlanStep]? {
        guard !request.contains("?") else { return nil }
        let name = key(request)
        guard let verb = ["open ", "show ", "go to "].first(where: { name.hasPrefix($0) }) else { return nil }
        let path: [(String, String)]
        switch name.dropFirst(verb.count) {
        case "general settings", "settings general": path = [("General", "Software Update")]
        case "about settings", "settings general about": path = [("General", "Software Update"), ("About", "Model Name")]
        case "accessibility settings": path = [("Accessibility", "VoiceOver")]
        case "battery settings": path = [("Battery", "Low Power Mode")]
        default: return nil
        }
        let lines = [#"{"do":"open","app":"Settings","expect":"\#(path[0].0)"}"#] +
            path.map { label, check in #"{"do":"tap","on":"\#(label)","expect":"\#(check)"}"# } +
            [#"{"do":"done"}"#]
        return try? lines.map { try PlanStep.read($0) }
    }
    mutating func result(_ request: String, worked: Bool, at date: Date = Date()) {
        let key = Self.fingerprint(Self.key(request))
        guard var route = routes[key] else { return }
        route.failures = worked ? 0 : route.failures + 1
        route.used = date
        routes[key] = route.failures >= 2 ? nil : route
    }

    private static var file: URL {
        #if os(macOS)
        URL.applicationSupportDirectory.appending(path: "Kestrel/routes.json")
        #else
        URL.applicationSupportDirectory.appending(path: "routes.json")
        #endif
    }
    static func load() -> Self {
        guard let data = try? Data(contentsOf: file), var memory = try? JSONDecoder().decode(Self.self, from: data) else { return Self() }
        // Existing saved workflows used plain normalized keys. Read them in
        // place until the next save, which writes only the fingerprints.
        for key in memory.routes.keys.filter({ !$0.hasPrefix("v2:") }) {
            guard let old = memory.routes.removeValue(forKey: key) else { continue }
            let updated = fingerprint(Self.key(key))
            if memory.routes[updated] == nil { memory.routes[updated] = old }
        }
        return memory
    }
    func save(to destination: URL = Self.file) {
        try? FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        #if os(iOS)
        let options: Data.WritingOptions = [.atomic, .completeFileProtectionUntilFirstUserAuthentication]
        #else
        let options: Data.WritingOptions = [.atomic]
        #endif
        if let data = try? JSONEncoder().encode(self) { try? data.write(to: destination, options: options) }
    }
}

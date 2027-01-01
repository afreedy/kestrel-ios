import CryptoKit
import Foundation

/// Guarded routes for exact repeats, alongside a graph for new requests.
struct RouteMemory: Codable, Equatable {
    struct Route: Codable, Equatable {
        var lines: [String]
        var used: Date
        var failures = 0
        var guidance: [String]? = nil
        /// When it was worked out. The newest one wins between devices.
        var learned: Date? = nil
    }
    private(set) var routes = [String: Route]()
    private var navigation: NavigationMemory?
    var map: NavigationMemory {
        get { navigation ?? NavigationMemory() }
        set { navigation = newValue }
    }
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

    private static let blocked: Set<String> = [
        "buy", "purchase", "pay", "payment", "send", "submit", "share", "publish",
        "post", "delete", "erase", "remove", "empty", "reset", "transfer",
        "allow", "approve", "authorize", "confirm", "password", "passcode", "install",
        "checkout", "subscribe", "forward", "logout", "unlock", "otp", "credential",
    ]

    private static func safeWords(_ text: String, limit: Int) -> Bool {
        guard text.count <= limit, !text.contains(where: \.isNewline) else { return false }
        let words = ScreenFinder.plain(text)
        let sensitive = ["sign in", "sign out", "log in", "log out", "credit card", "verification code"]
        return !words.isEmpty && !words.split(separator: " ").contains { blocked.contains(String($0)) }
            && !sensitive.contains { (" " + words + " ").contains(" " + $0 + " ") }
    }

    static func safeLabel(_ label: String) -> Bool {
        safeWords(label, limit: 100) && ScreenFinder.plain(label).split(separator: " ").count <= 8
    }

    /// Older Settings routes predate the explicit replay marker.
    static func settingsApp(_ app: String) -> Bool {
        ["settings", "system settings", "system preferences"].contains(ScreenFinder.plain(app))
    }

    /// Index by the normalized request without retaining the owner's wording.
    private static func fingerprint(_ key: String) -> String {
        "v2:" + SHA256.hash(data: Data(key.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    mutating func store(_ request: String, lines: [String], replay: Bool = true, at date: Date = Date()) {
        let key = Self.key(request)
        guard !request.contains("?"), Self.safeWords(key, limit: 200) else { return }
        guard replay else { return }
        let cleaned = lines.compactMap(Self.withoutScreenData)
        guard cleaned.count == lines.count, !cleaned.isEmpty else { return }
        routes[Self.fingerprint(key)] = Route(lines: cleaned, used: date, learned: date)
        trim()
    }

    /// What another device could use. How often it failed here says nothing about there.
    var shared: [String: Route] {
        routes.filter { $0.value.learned != nil && !$0.value.lines.isEmpty }.mapValues { route in
            var route = route
            // Older builds use this field to recognize a shareable workflow.
            route.guidance = route.lines
            route.failures = 0
            return route
        }
    }
    /// Takes what another device worked out since. It goes through the same
    /// checks as if it had been learned here.
    mutating func merge(_ others: [String: Route]) {
        for (key, other) in others {
            guard let learned = other.learned,
                  routes[key].map({ ($0.learned ?? $0.used) < learned }) != false else { continue }
            let lines = other.lines.compactMap(Self.withoutScreenData)
            let steps = lines.compactMap { try? PlanStep.read($0) }
            guard steps.count == lines.count, lines.count == other.lines.count, Self.replayable(steps) else { continue }
            routes[key] = Route(lines: lines, used: learned, learned: learned)
        }
        trim()
    }
    private mutating func trim() {
        while routes.count > Self.most, let old = routes.min(by: { $0.value.used < $1.value.used })?.key { routes[old] = nil }
    }

    private func route(_ request: String) -> Route? {
        guard !request.contains("?") else { return nil }
        return routes[Self.fingerprint(Self.key(request))]
    }

    func savedLines(_ request: String) -> [String]? {
        guard let route = route(request), !route.lines.isEmpty else { return nil }
        let result = route.lines.compactMap(Self.withoutScreenData)
        return result.count == route.lines.count ? result : nil
    }

    private static func object(_ line: String) -> [String: Any]? {
        (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any]
    }

    private static func json(_ body: [String: Any]) -> String? {
        guard let data = try? JSONSerialization.data(withJSONObject: body, options: [.sortedKeys]) else { return nil }
        return String(decoding: data, as: UTF8.self)
    }

    private static func withoutScreenData(_ line: String) -> String? {
        guard let original = object(line), let act = original["do"] as? String else { return nil }
        let allowed: Set<String> = ["do", "app", "on", "kind", "set", "expect", "for", "seconds", "path", "replay"]
        return json(act == "done" ? ["do": act] : original.filter { allowed.contains($0.key) })
    }

    mutating func learn(_ request: String, _ steps: [PlanStep], outcomes: [PlanExecutor.Outcome], at date: Date = Date()) {
        guard steps.count == outcomes.count, case .done = steps.last?.act,
              zip(steps, outcomes).contains(where: { $0.0.acts && $0.1.fine }) else { return }
        let confirmed = zip(steps, outcomes).filter { $0.1.fine }.map { $0.0.line }
        // Opening the app is shown by what comes after it. Every other step has to have been seen to work.
        let shown = outcomes.allSatisfy(\.fine) && zip(steps, outcomes).dropFirst().allSatisfy { !$0.0.acts || $0.1.verified }
        store(request, lines: confirmed, replay: shown && Self.replayable(steps), at: date)
    }

    private static func replayable(_ steps: [PlanStep]) -> Bool {
        guard (3...24).contains(steps.count), case .open(let app) = steps.first?.act, safeLabel(app),
              case .done = steps.last?.act else { return false }
        let settings = settingsApp(app)
        guard let first = steps.first, settings || (first.replay && first.check.map { safeLabel($0.words) } == true) else { return false }
        return steps.dropFirst().dropLast().allSatisfy { step in
            guard (settings || step.replay), step.check.map({ safeLabel($0.words) }) != false else { return false }
            switch step.act {
            case .tap(let target): return target.words.map(safeLabel) == true && step.check != nil
            case .set(let target, _): return target.words.map(safeLabel) == true
            case .wait(let words, _): return words.map(safeLabel) == true
            default: return false
            }
        }
    }

    func recall(_ request: String) -> [PlanStep]? {
        guard let lines = savedLines(request) else { return nil }
        let steps = lines.compactMap { try? PlanStep.read($0) }
        return steps.count == lines.count && Self.replayable(steps) ? steps : nil
    }
    /// Pages of Settings that iOS opens by address, so a first request needs no
    /// model. The page is checked like a learned route's.
    static func settingsNavigation(_ request: String) -> [PlanStep]? {
        guard !request.contains("?") else { return nil }
        var name = key(request)
        guard let verb = ["open ", "show me ", "show ", "go to ", "take me to "].first(where: { name.hasPrefix($0) }) else { return nil }
        name.removeFirst(verb.count)
        for word in ["the ", "my "] where name.hasPrefix(word) { name.removeFirst(word.count) }
        if name.hasPrefix("settings ") { name.removeFirst(9) }
        else if name.hasSuffix(" in settings") { name.removeLast(12) }
        else if name.hasSuffix(" settings") { name.removeLast(9) }
        else { return nil }
        guard let page = SettingsAddress.all.first(where: { $0.names.contains { ScreenFinder.plain($0) == name } }),
              let done = try? PlanStep.read(#"{"do":"done"}"#) else { return nil }
        // Written the way a model would, for the history it reads later.
        let line = #"{"do":"open","app":"Settings","expect":"\#(page.shows)"}"#
        return [PlanStep(act: .move([.page(page.address)]), check: .shows(page.shows), line: line), done]
    }
    mutating func result(_ request: String, worked: Bool, at date: Date = Date()) {
        let key = Self.fingerprint(Self.key(request))
        guard var route = routes[key] else { return }
        route.failures = worked ? 0 : route.failures + 1
        route.used = date
        if route.failures >= 2 { route.lines = [] }
        routes[key] = route
    }

    static var file: URL {
        #if os(macOS)
        URL.applicationSupportDirectory.appending(path: "Kestrel/routes.json")
        #else
        URL.applicationSupportDirectory.appending(path: "routes.json")
        #endif
    }
    static func load(from source: URL = file) -> Self {
        guard let data = try? Data(contentsOf: source), var memory = try? JSONDecoder().decode(Self.self, from: data) else { return Self() }
        // Existing saved workflows used plain normalized keys. Read them in
        // place until the next save, which writes only the fingerprints.
        for key in memory.routes.keys.filter({ !$0.hasPrefix("v2:") }) {
            guard let old = memory.routes.removeValue(forKey: key) else { continue }
            let updated = fingerprint(Self.key(key))
            if memory.routes[updated] == nil { memory.routes[updated] = old }
        }
        // Workflows from before guidance were kept as the model wrote them, with its
        // replies and places on the screen. Only Settings routes from then can run.
        memory.routes = memory.routes.compactMapValues { route in
            var route = route
            let lines = route.lines.compactMap(withoutScreenData)
            route.lines = lines.count == route.lines.count ? lines : []
            guard !route.lines.isEmpty || route.failures >= 2 else { return nil }
            if route.learned == nil {
                guard let app = route.lines.first.flatMap(object)?["app"] as? String, settingsApp(app) else { return nil }
            }
            route.guidance = nil
            return route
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

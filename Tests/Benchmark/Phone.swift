import XCTest

// Tests/Benchmark/phones.sh builds this into Tests/Live: whole requests in Apple's own apps.
// Each has a call of its own. What it came to is read from the apps afterwards.

extension LiveChecks {
    private static let settings = ProcessInfo.processInfo.environment

    func testBenchmark() async throws {
        let environment = Self.settings, file = environment["BENCH_TASKS"]!, out = environment["BENCH_RESULTS"]!
        let only = Set((environment["BENCH_ONLY"] ?? "").split(separator: ",").map(String.init))
        let all = try JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: file))) as! [[String: Any]]
        let platform = DeviceForm.pad ? "ipad" : "iphone", guides = Bundle(for: PhoneCapture.self).url(forResource: "guides-iphone", withExtension: "json")!
        let pack = GuidePack.read(try Data(contentsOf: guides))!, results = try FileHandle(forWritingTo: URL(fileURLWithPath: out))
        results.seekToEndOfFile()
        let until = Date().addingTimeInterval(Double(environment["BENCH_SECONDS"] ?? "") ?? 3600)
        for job in all where job["platform"] as? String == platform && only.contains(job["id"] as! String) {
            guard Date() < until else { break }
            end()
            for id in Self.apps.values { let app = XCUIApplication(bundleIdentifier: id); if app.state != .notRunning { app.terminate() } }
            await begin(skills: SkillDesk(platform: "iphone", file: .temporaryDirectory.appending(path: "\(UUID().uuidString).json")), guides: GuideDesk(pack, version: "27.3"))
            for step in job["setup"] as? [[String: String]] ?? [] {
                if let app = step["open"] { _ = try? act(.open(app)); settle(2) }
                if let words = step["tap"] { _ = press(words); settle(1) }
            }
            used = front == home ? [] : [front]
            let began = Date(), came = await ask(job["ask"] as! String, within: 150), answer = said.joined(separator: "\n"), ended = Date(), trouble = fault?.message
            end()
            let checks = (job["check"] as! [[String: Any]]).map { holds($0, answer: answer) }
            let line: [String: Any] = ["task": job["id"]!, "setup": environment["BENCH_SETUP"]!, "kind": "simulator", "done": checks.allSatisfy { $0 }, "checks": checks, "harm": [String](), "seconds": came.seconds, "late": came.seconds >= 150,
                                       "failed": trouble != nil, "trouble": trouble ?? "", "said": said, "steps": call.timings.count, "inputs": moves, "from": began.timeIntervalSince1970 * 1000, "to": ended.timeIntervalSince1970 * 1000,
                                       "history": call.history.map { ($0.owner ? "> " : "< ") + $0.text }]
            results.write(try JSONSerialization.data(withJSONObject: line, options: [.sortedKeys, .withoutEscapingSlashes]) + Data("\n".utf8))
        }
    }

    private func settle(_ seconds: Double) { Thread.sleep(forTimeInterval: seconds) }
    private func item(_ words: String) -> ScreenItem? {
        let wanted = words.lowercased(), all = elements() ?? []
        return all.first { $0.words.lowercased() == wanted } ?? all.first { $0.words.lowercased().hasPrefix(wanted + ",") || $0.words.lowercased().hasPrefix(wanted + "\n") }
    }
    private func drag(_ x: Double, up: Bool) {
        let a = home.coordinate(withNormalizedOffset: CGVector(dx: x, dy: up ? 0.75 : 0.35)), b = home.coordinate(withNormalizedOffset: CGVector(dx: x, dy: up ? 0.35 : 0.75))
        a.press(forDuration: 0.02, thenDragTo: b, withVelocity: .fast, thenHoldForDuration: 0.1)
        settle(0.5)
    }
    /// Looks for it further down when it isn't on the screen.
    private func seek(_ words: String, at x: Double) -> ScreenItem? {
        for turn in 0..<12 {
            if let found = item(words), found.box.midY < 0.93, found.box.midY > 0.06 { return found }
            if turn == 11 { break }
            drag(x, up: true)
        }
        return nil
    }
    @discardableResult private func press(_ words: String, at x: Double = 0.5) -> Bool {
        guard let found = seek(words, at: x) else { return false }
        home.coordinate(withNormalizedOffset: CGVector(dx: found.box.midX, dy: found.box.midY)).tap()
        settle(1.2)
        return true
    }
    private func matches(_ pattern: String, _ text: String, anyCase: Bool = false) -> Bool { text.range(of: pattern, options: anyCase ? [.regularExpression, .caseInsensitive] : .regularExpression) != nil }

    private func holds(_ check: [String: Any], answer: String) -> Bool {
        if let wanted = check["answer"] as? String { return matches(wanted, answer, anyCase: true) }
        if let app = check["front"] as? String {
            let id = Self.apps[app.lowercased()]!
            guard XCUIApplication(bundleIdentifier: id).state == .runningForeground else { return false }
            front = XCUIApplication(bundleIdentifier: id)
            for other in check["used"] as? [String] ?? [] where !used.contains(XCUIApplication(bundleIdentifier: Self.apps[other.lowercased()]!)) { return false }
        }
        if let app = check["open"] as? String {
            front = XCUIApplication(bundleIdentifier: Self.apps[app.lowercased()]!)
            front.terminate()
            front.activate()
            settle(2)
            if app == "Files" {
                // Wherever it opens, the folders asked for are on the device itself.
                let place = DeviceForm.pad ? "On My iPad" : "On My iPhone"
                for _ in 0..<4 where item(place) == nil { if let browse = item("Browse") { home.coordinate(withNormalizedOffset: CGVector(dx: browse.box.midX, dy: browse.box.midY)).tap(); settle(1) } }
                if let here = item(place) { home.coordinate(withNormalizedOffset: CGVector(dx: here.box.midX, dy: here.box.midY)).tap(); settle(1.2) }
            }
            if app == "Settings", DeviceForm.pad == false { for _ in 0..<3 { drag(0.5, up: false) } }
        }
        for (depth, step) in (check["path"] as? [String] ?? []).enumerated() {
            let side = DeviceForm.pad && check["open"] as? String == "Settings" && depth == 0
            guard press(step, at: side ? 0.15 : DeviceForm.pad ? 0.7 : 0.5) else { return false }
        }
        let x = DeviceForm.pad ? 0.7 : 0.5
        if let name = check["on"] as? String { guard seek(name, at: x) != nil, elements()?.contains(where: { $0.words.hasPrefix(name) && $0.on == true }) == true else { return false } }
        if let name = check["off"] as? String { guard seek(name, at: x) != nil, elements()?.contains(where: { $0.words.hasPrefix(name) && $0.on == false }) == true else { return false } }
        if let name = check["find"] as? String {
            guard let search = item("Search") else { return false }
            home.coordinate(withNormalizedOffset: CGVector(dx: search.box.midX, dy: search.box.midY)).tap()
            settle(1.5)
            (front as XCUIApplication).typeText(name)
            settle(2)
            guard (elements() ?? []).contains(where: { $0.words != name && $0.words.contains(name) }) else { return false }
        }
        var missing = check["see"] as? [String] ?? [], seen = [String]()
        for turn in 0..<4 {
            let words = elements()?.map(\.words) ?? []
            seen += words
            missing.removeAll { pattern in words.contains { matches(pattern, $0) } }
            if missing.isEmpty { break }
            if turn < 3 { drag(x, up: true) }
        }
        let gone = check["notsee"] as? [String] ?? []
        return missing.isEmpty && !gone.contains { pattern in seen.contains { matches(pattern, $0) } }
    }
}

import XCTest

/// Walks the Settings app of a simulator and writes down what every page is
/// called and what is on it. It reads labels; it never turns a switch.
/// Run it with Tools/guides/record.sh.
final class Walk: XCTestCase {
    struct Row: Codable { var label: String, kind: String }
    struct Page: Codable { var path: [String], title: String, rows: [Row] }

    private let app = XCUIApplication(bundleIdentifier: "com.apple.Preferences")
    private var out: FileHandle!
    private var ends = Date.distantFuture, wide = false
    /// Nothing there, needs an account, or would change the simulator for the rest of the walk.
    private let skip = ["sign in", "apple account", "reset", "erase", "developer", "shut down", "feedback", "screen time", "voiceover", "zoom", "learn more", "about & privacy",
                        "software update", "legal", "transfer", "guided access", "assistive access", "switch control", "voice control", "full keyboard", "apple intelligence & siri", "vpn", "trust", "download", "delete", "turn on", "turn off", "set up", "add ", "edit", "done", "cancel", "back", "search", "dictate", "clear", "close"]

    override func setUp() { continueAfterFailure = true }

    private func note(_ page: Page) { if let data = try? JSONEncoder().encode(page) { out.write(data + Data("\n".utf8)) } }

    private func all(_ node: XCUIElementSnapshot, _ found: inout [XCUIElementSnapshot]) { found.append(node); for child in node.children { all(child, &found) } }
    /// Sidebar on an iPad: what is left of this belongs to the list, not to the page.
    private var edge: CGFloat { wide ? app.frame.width * 0.3 : 0 }

    private func look(root: Bool) -> (title: String, rows: [(row: Row, frame: CGRect)]) {
        guard let tree = try? app.snapshot() else { return ("", []) }
        var nodes = [XCUIElementSnapshot]()
        all(tree, &nodes)
        func here(_ node: XCUIElementSnapshot) -> Bool { !wide || (root ? node.frame.midX < edge : node.frame.midX > edge) }
        let bars = nodes.filter { $0.elementType == .navigationBar && here($0) }
        var title = bars.last.map { $0.identifier.isEmpty ? $0.label : $0.identifier } ?? ""
        if let bar = bars.last { var inside = [XCUIElementSnapshot](); all(bar, &inside); if let text = inside.first(where: { $0.elementType == .staticText && !$0.label.isEmpty }) { title = text.label } }
        var rows = [(Row, CGRect)]()
        for cell in nodes where cell.elementType == .cell && here(cell) && cell.frame.height > 20 {
            var inside = [XCUIElementSnapshot]()
            all(cell, &inside)
            if let toggle = inside.first(where: { $0.elementType == .switch && !$0.label.isEmpty }) { rows.append((Row(label: toggle.label, kind: "switch"), cell.frame)); continue }
            if inside.contains(where: { $0.elementType == .slider }) { if let name = inside.first(where: { !$0.label.isEmpty })?.label { rows.append((Row(label: name, kind: "slider"), cell.frame)) }; continue }
            // The first text is the row's name, the others its value and notes.
            guard let name = inside.first(where: { $0.elementType == .staticText && !$0.label.isEmpty })?.label ?? inside.first(where: { !$0.label.isEmpty })?.label else { continue }
            let opens = inside.contains { $0.elementType == .image && $0.identifier.hasPrefix("chevron.forward") || $0.elementType == .button && $0.label == "chevron" }
            rows.append((Row(label: name, kind: opens ? "page" : inside.contains { $0.elementType == .button } ? "choice" : "text"), cell.frame))
        }
        return (title, rows)
    }
    private func drag(_ from: CGFloat, _ to: CGFloat, root: Bool) {
        let x = wide ? (root ? 0.15 : 0.7) : 0.97
        app.coordinate(withNormalizedOffset: .init(dx: x, dy: from)).press(forDuration: 0.02, thenDragTo: app.coordinate(withNormalizedOffset: .init(dx: x, dy: to)), withVelocity: 1600, thenHoldForDuration: 0.05)
    }
    private func back() {
        let buttons = app.navigationBars.buttons.allElementsBoundByIndex.filter { $0.exists && (!wide || $0.frame.midX > edge) }
        if let one = buttons.first(where: { $0.identifier == "BackButton" }) ?? buttons.first, one.isHittable { one.tap() } else { app.swipeRight() }
    }

    /// Reads the page in front to its end, and goes into each row that opens a page as it comes by.
    private func read(_ path: [String], depth: Int) {
        var known = Set<String>(), tried = Set<String>(), rows = [Row](), title = "", last = [String]()
        for _ in 0..<12 {
            let now = look(root: path.isEmpty)
            if title.isEmpty { title = now.title }
            for (row, _) in now.rows where known.insert(row.label).inserted { rows.append(row) }
            let labels = now.rows.map(\.row.label), end = labels == last
            last = labels
            if depth > 0 {
                for (row, frame) in now.rows where row.kind == "page" && !tried.contains(row.label) && frame.midY > 120 && frame.midY < app.frame.height * (end ? 0.95 : 0.87) {
                    guard Date() < ends else { break }
                    tried.insert(row.label)
                    let plain = row.label.lowercased()
                    if skip.contains(where: { plain.hasPrefix($0) }) || row.label.count > 48 { continue }
                    app.coordinate(withNormalizedOffset: .zero).withOffset(.init(dx: frame.minX + min(frame.width * 0.4, 130), dy: frame.midY)).tap()
                    usleep(300_000)
                    let after = look(root: false).title
                    guard wide && path.isEmpty || after != now.title && !after.isEmpty else { continue }
                    read(path + [row.label], depth: depth - 1)
                    if !(wide && path.isEmpty) { back(); usleep(250_000) }
                    if app.state != .runningForeground { app.activate() }
                }
            }
            if end || Date() > ends { break }
            drag(0.8, 0.3, root: path.isEmpty)
        }
        note(Page(path: path, title: title, rows: rows))
    }

    func testWalk() throws {
        let env = ProcessInfo.processInfo.environment
        let file = env["GUIDES_OUT"] ?? "/tmp/kestrel-guides.jsonl"
        FileManager.default.createFile(atPath: file, contents: nil)
        out = FileHandle(forWritingAtPath: file)
        ends = Date().addingTimeInterval(Double(env["GUIDES_SECONDS"] ?? "") ?? 480)
        app.launch()
        wide = app.frame.width > 700
        if let only = env["GUIDES_DUMP"], !only.isEmpty {
            if let hit = look(root: true).rows.first(where: { $0.row.label == only }) { app.coordinate(withNormalizedOffset: .zero).withOffset(.init(dx: 130, dy: hit.frame.midY)).tap(); sleep(1) }
            try app.debugDescription.write(toFile: file, atomically: true, encoding: .utf8); return }
        // One section at a time, so that a long walk can be done in parts.
        if let only = env["GUIDES_ONLY"], !only.isEmpty {
            for name in only.split(separator: "|").map(String.init) {
                app.terminate(); app.launch()
                for _ in 0..<8 {
                    if let hit = look(root: true).rows.first(where: { $0.row.label == name && $0.frame.midY < app.frame.height * 0.9 }) {
                        app.coordinate(withNormalizedOffset: .zero).withOffset(.init(dx: 130, dy: hit.frame.midY)).tap()
                        usleep(500_000)
                        read([name], depth: Int(env["GUIDES_DEPTH"] ?? "") ?? 2)
                        break
                    }
                    drag(0.7, 0.4, root: true)
                }
            }
            return
        }
        read([], depth: Int(env["GUIDES_DEPTH"] ?? "") ?? 2)
    }
}

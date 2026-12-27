import Foundation

/// A graph of app navigation, independent of the request that taught it.
struct NavigationMemory: Codable, Equatable {
    enum App: Int, CaseIterable {
        // The app and label indices are part of the sync format. Append to both lists.
        case clock = 0, settings, macClock, macSettings

        var name: String {
            switch self {
            case .clock, .macClock: "Clock"
            case .settings: "Settings"
            case .macSettings: "System Settings"
            }
        }

        private var bundle: String {
            switch self {
            case .clock: "com.apple.mobiletimer"
            case .settings: "com.apple.Preferences"
            case .macClock: "com.apple.clock"
            case .macSettings: "com.apple.systempreferences"
            }
        }

        static func foreground(_ bundle: String?, mac: Bool = false) -> App? {
            guard let bundle else { return nil }
            return allCases.first { $0.mac == mac && $0.bundle.caseInsensitiveCompare(bundle) == .orderedSame }
        }

        var mac: Bool { self == .macClock || self == .macSettings }

        // Only app chrome may be persisted. The model and screen can suggest
        // these labels but cannot add text to the vocabulary.
        var labels: [String] {
            switch self {
            case .clock, .macClock:
                ["World Clock", "Alarm", "Alarms", "Stopwatch", "Timers", "Timer",
                 "Start", "Lap", "Reset", "When Timer Ends"]
            case .settings:
                ["General", "About", "Software Update", "Model Name", "Accessibility", "VoiceOver",
                 "Battery", "Low Power Mode", "Display & Brightness", "Appearance", "Text Size",
                 "iPhone Storage", "iPad Storage", "Storage", "Sounds & Haptics", "Ringtone",
                 "Privacy & Security", "Location Services", "Wi-Fi", "Bluetooth", "Notifications"]
            case .macSettings:
                ["General", "About", "Software Update", "Storage", "Accessibility", "VoiceOver",
                 "Battery", "Low Power Mode", "Displays", "Appearance", "Sound", "Output", "Input",
                 "Privacy & Security", "Location Services", "Wi-Fi", "Bluetooth", "Notifications",
                 "System Report", "Resolution"]
            }
        }

        func label(_ text: String?) -> Int? {
            guard let text else { return nil }
            return labels.firstIndex { ScreenFinder.plain($0) == ScreenFinder.plain(text) }
        }

        /// Too ordinary to say which app a request is for. "A note about cats"
        /// has nothing to do with Settings.
        private static let everyday: Set<String> = ["general", "about", "start", "reset", "storage", "appearance",
                                                    "sound", "output", "input", "resolution"]
        func distinct(_ index: Int) -> Bool { !Self.everyday.contains(ScreenFinder.plain(labels[index])) }

        func isControl(_ index: Int) -> Bool {
            guard labels.indices.contains(index) else { return false }
            switch self {
            case .clock, .macClock: return index < 6
            case .settings, .macSettings: return !["Low Power Mode", "Model Name"].contains(labels[index])
            }
        }
    }

    /// A nil source and control mean that opening the app showed this page.
    /// All values that cross the bridge are indices into the fixed vocabulary.
    struct Edge: Codable, Hashable {
        let app: Int
        var from: Int? = nil
        var control: Int? = nil
        let to: Int

        var valid: Bool {
            guard let app = App(rawValue: app), app.labels.indices.contains(to) else { return false }
            if let from, let control {
                return from != to && app.labels.indices.contains(from) && app.isControl(control)
            }
            return from == nil && control == nil
        }
    }

    /// Only a successful screen check can anchor the next edge. A move that
    /// couldn't be checked breaks the chain, even if part of it was sent.
    struct Cursor {
        enum Action {
            case open(String), select(String), anchor(String), changed, other
        }
        private var app: App?
        private var page: Int?

        mutating func observe(_ action: Action, in foreground: App?, showing label: String?, worked: Bool) -> Edge? {
            defer { app = foreground }
            if app != foreground { page = nil }
            guard let foreground else { page = nil; return nil }
            switch action {
            case .open(let name):
                let destination = foreground.label(label)
                page = worked ? destination : nil
                guard let page, ScreenFinder.plain(foreground.name) == ScreenFinder.plain(name) else { return nil }
                return Edge(app: foreground.rawValue, to: page)
            case .select(let text):
                let origin = page, destination = foreground.label(label)
                page = worked ? destination : nil
                guard let origin, let destination, let control = foreground.label(text) else { return nil }
                let edge = Edge(app: foreground.rawValue, from: origin, control: control, to: destination)
                return edge.valid ? edge : nil
            case .anchor(let text):
                page = worked ? foreground.label(text) : nil
            case .changed:
                page = nil
            case .other:
                break
            }
            return nil
        }
    }

    private struct Entry: Codable, Equatable {
        let edge: Edge
        var failures = 0
    }

    private var entries: [Entry] = []
    private static let limit = 160

    var shared: [Edge] {
        entries.map(\.edge).filter { $0.valid && App(rawValue: $0.app)?.mac == false }
    }

    @discardableResult mutating func merge(_ incoming: [Edge]) -> Bool {
        var seen = Set(entries.map(\.edge))
        let added = incoming.prefix(Self.limit).filter {
            $0.valid && App(rawValue: $0.app)?.mac == false && seen.insert($0).inserted
        }.map { Entry(edge: $0) }
        guard !added.isEmpty else { return false }
        // Receiving an existing edge never resets the device's failure count.
        entries = Array((entries + added).suffix(Self.limit))
        return true
    }

    /// Stale steps are suppressed here. A later successful run can relearn one.
    @discardableResult mutating func record(_ edge: Edge, worked: Bool) -> Bool {
        guard edge.valid else { return false }
        if let index = entries.firstIndex(where: { $0.edge == edge }) {
            if worked {
                guard entries[index].failures > 0 else { return false }
                entries[index].failures = 0
            } else {
                guard entries[index].failures < 2 else { return false }
                entries[index].failures += 1
            }
        } else {
            guard worked else { return false }
            entries.append(Entry(edge: edge))
            entries = Array(entries.suffix(Self.limit))
        }
        return true
    }

    func relevant(to request: String, foreground: App?, mac: Bool = false) -> [Edge] {
        let request = " " + ScreenFinder.plain(request) + " "
        func mentions(_ label: String) -> Bool { request.contains(" " + ScreenFinder.plain(label) + " ") }
        let apps = App.allCases.filter { $0.mac == mac }
        let named = apps.filter { mentions($0.name) }
        let relevant = entries.reversed().filter { entry in
            let edge = entry.edge
            guard entry.failures < 2, edge.valid, let app = App(rawValue: edge.app), apps.contains(app) else { return false }
            if !named.isEmpty { return named.contains(app) }
            return app == foreground || [edge.from, edge.control, edge.to].compactMap { $0 }.contains { app.distinct($0) && mentions(app.labels[$0]) }
        }.map(\.edge)
        // Include the adjacent moves, so an unfamiliar request can use the
        // path to a known control instead of getting just that control.
        let appsFound = Set(relevant.map(\.app))
        let neighbors = entries.reversed().filter {
            $0.failures < 2 && $0.edge.valid && appsFound.contains($0.edge.app)
        }.map(\.edge)
        var seen = Set<Edge>()
        return Array((relevant + neighbors).filter { seen.insert($0).inserted }.prefix(12))
    }

    static func context(_ edges: [Edge]) -> String {
        let lines = edges.compactMap { edge -> String? in
            guard edge.valid, let app = App(rawValue: edge.app) else { return nil }
            let labels = app.labels
            if let from = edge.from, let control = edge.control {
                return "\(app.name) | when “\(labels[from])” is visible, \(app.mac ? "click" : "tap") “\(labels[control])” and expect “\(labels[edge.to])”."
            }
            return "\(app.name) | opening previously showed “\(labels[edge.to])”."
        }
        guard !lines.isEmpty else { return "" }
        return "\nVerified app navigation from previous runs. Combine these steps when useful. Check the visible page, use each destination as expect, and plan only what the owner just asked for.\n" + lines.joined(separator: "\n")
    }
}

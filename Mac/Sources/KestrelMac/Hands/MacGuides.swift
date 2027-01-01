import AppKit
import ApplicationServices

/// Where things are on this Mac, from the Mac itself: the words System Settings
/// searches, and the menus of the app in front. Both are read on this Mac, always
/// fit its version, and nothing of them is shipped with Kestrel.
enum MacGuides {
    /// Every setting System Settings can find, as its own search lists them.
    static func settings(in folder: URL = URL(fileURLWithPath: "/System/Library/ExtensionKit/Extensions"),
                         languages: [String] = ["en"]) -> [Guide] {
        struct Terms: Decodable { struct One: Decodable { var title: String?, index: String? }; var localizableStrings: [One]? }
        let files = FileManager.default
        var found = [Guide](), seen = Set<String>()
        for pane in ((try? files.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []).sorted(by: { $0.path < $1.path }) where pane.pathExtension == "appex" {
            let inside = pane.appending(path: "Contents/Resources")
            guard let info = NSDictionary(contentsOf: pane.appending(path: "Contents/Info.plist")), let id = info["CFBundleIdentifier"] as? String,
                  (info["EXAppExtensionAttributes"] as? [String: Any])?["EXExtensionPointIdentifier"] as? String == "com.apple.Settings.extension.ui" else { continue }
            let language = languages.first { files.fileExists(atPath: inside.appending(path: "\($0).lproj").path) } ?? languages.first ?? "en"
            let lists = ((try? files.contentsOfDirectory(at: inside.appending(path: "\(language).lproj"), includingPropertiesForKeys: nil)) ?? []).filter { $0.pathExtension == "searchTerms" }
            let names = (NSDictionary(contentsOf: inside.appending(path: "InfoPlist.loctable"))?[language] as? [String: Any])
            let name = names?["CFBundleDisplayName"] as? String ?? names?["CFBundleName"] as? String ?? known[id] ?? spaced(info["CFBundleDisplayName"] as? String ?? pane.deletingPathExtension().lastPathComponent)
            // macOS writes Wi-Fi with a hyphen of its own.
            let usual = name.replacingOccurrences(of: "\u{2011}", with: "-")
            if seen.insert(name).inserted { found.append(Guide(goal: name, app: "System Settings", kind: "page", say: panes[usual], open: "x-apple.systempreferences:\(id)")) }
            for list in lists {
                guard let data = try? Data(contentsOf: list), let parts = try? PropertyListDecoder().decode([String: Terms].self, from: data) else { continue }
                for (anchor, terms) in parts.sorted(by: { $0.key < $1.key }) {
                    for one in terms.localizableStrings ?? [] {
                        guard let title = one.title?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty, title.count <= 80, seen.insert(name + title).inserted else { continue }
                        // Long lists, such as every keyboard language, would match anything.
                        let say = (one.index ?? "").split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.prefix(24)
                        let plain = anchor.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_" || $0 == "-") }
                        found.append(Guide(goal: title, app: "System Settings", path: [name], words: Array(say), open: "x-apple.systempreferences:\(id)" + (plain ? "?\(anchor)" : "")))
                    }
                }
            }
        }
        return found
    }
    /// Other words for whole panes, some of which the system has no search words for.
    private static let panes: [String: [String]] = [
        "Wi-Fi": ["join a wireless network", "connect to wifi", "get online", "office wifi"], "Bluetooth": ["pair headphones", "connect airpods", "bluetooth device"],
        "Wallpaper": ["desktop picture", "change my background", "desktop background"], "Screen Saver": ["screensaver"], "Appearance": ["dark mode", "dark theme", "light mode", "accent colour"],
        "Desktop & Dock": ["make the dock smaller", "dock size", "hide the dock", "hot corners", "mission control", "default web browser", "stage manager"],
        "Menu Bar": ["hide the menu bar", "menu bar icons", "control center"], "Trackpad": ["scroll the other way", "natural scrolling", "tap to click", "trackpad gestures", "trackpad speed"],
        "Mouse": ["mouse speed", "pointer speed", "scroll direction"], "Notifications": ["stop an app sending alerts", "mute notifications"], "Focus": ["do not disturb", "focus mode", "quiet hours"],
        "Storage": ["free up space", "disk full", "what is taking up space"], "Software Update": ["update macos", "update my mac", "latest version", "install an update"],
        "Battery": ["low power mode", "save battery", "battery percentage", "energy"], "Displays": ["screen resolution", "second monitor", "external display", "night shift"],
        "Sound": ["speaker output", "choose microphone", "alert sound"], "Language & Region": ["change language", "temperature unit", "celsius"], "Internet Accounts": ["add a mail account", "add an email account"],
        "Login Items": ["apps that open at login", "start automatically"], "Users & Groups": ["add a user", "new user account", "automatic login"], "Touch ID & Password": ["change my password", "add a fingerprint"],
        "Sharing": ["share my screen", "file sharing", "computer name", "remote login"], "Time Machine": ["back up my mac", "backup"], "Accessibility": ["bigger text", "reduce motion", "stop animations"],
        "Printers & Scanners": ["add a printer", "scanner"], "Privacy & Security": ["app permissions", "which apps can use my camera", "allow an app"],
    ]
    private static let known = ["com.apple.Battery-Settings.extension": "Battery"]
    private static func spaced(_ name: String) -> String {
        name.replacingOccurrences(of: "Extension", with: "").replacingOccurrences(of: "Settings", with: "").replacingOccurrences(of: "([a-z])([A-Z])", with: "$1 $2", options: .regularExpression).trimmingCharacters(in: .whitespaces)
    }

    /// Menus that list what its owner did or has, rather than what the app can do.
    private static let personal: Set<String> = ["apple", "history", "bookmarks", "window", "services", "open recent", "recent items", "recent", "favorites", "favourites", "mailbox", "profiles", "tab", "develop"]
    /// What the menus of an app offer. Only titles are read, and nothing opens.
    static func menus(pid: pid_t, app name: String, most: Int = 500, within limit: Double = 0.6) -> [Guide] {
        let end = ProcessInfo.processInfo.systemUptime + limit, app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.25)
        func list(_ of: AXUIElement) -> [AXUIElement] {
            var value: CFTypeRef?
            return AXUIElementCopyAttributeValue(of, kAXChildrenAttribute as CFString, &value) == .success ? value as? [AXUIElement] ?? [] : []
        }
        func title(_ of: AXUIElement) -> String {
            var value: CFTypeRef?
            return AXUIElementCopyAttributeValue(of, kAXTitleAttribute as CFString, &value) == .success ? (value as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines) : ""
        }
        var bar: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXMenuBarAttribute as CFString, &bar) == .success, let bar, CFGetTypeID(bar) == AXUIElementGetTypeID() else { return [] }
        var found = [Guide]()
        func walk(_ item: AXUIElement, _ path: [String]) {
            guard path.count < 4, found.count < most, ProcessInfo.processInfo.systemUptime < end else { return }
            for sub in list(item) {
                for entry in list(sub) {
                    let words = title(entry)
                    guard !words.isEmpty, words.count <= 60, !personal.contains(words.lowercased()), found.count < most, ProcessInfo.processInfo.systemUptime < end else { continue }
                    let before = found.count
                    walk(entry, path + [words])
                    if found.count == before { found.append(menu(path + [words], in: name)) }
                }
            }
        }
        for top in list(bar as! AXUIElement).dropFirst() {
            let words = title(top)
            if !words.isEmpty, !personal.contains(words.lowercased()) { walk(top, [words]) }
        }
        return found
    }
    static func menu(_ path: [String], in app: String) -> Guide {
        let list = (try? JSONSerialization.data(withJSONObject: path, options: .withoutEscapingSlashes)).map { String(decoding: $0, as: UTF8.self) } ?? "[]"
        return Guide(goal: path.last ?? "", app: app, path: path, kind: "menu", how: "{\"do\":\"menu\",\"path\":\(list)}")
    }
}

/// The guide to this Mac. Settings are read once. Menus are read when an app
/// first comes to the front, beside the call, and again after it was updated.
@MainActor final class MacGuideDesk {
    let desk: GuideDesk
    private var settings = [Guide](), cards = [Guide](), menus = [String: [Guide]](), order = [String](), reading = Set<String>(), shown = "", turn = 0, loading: Task<Void, Never>?

    init(desk: GuideDesk) { self.desk = desk }
    static let live: MacGuideDesk = {
        let version = ProcessInfo.processInfo.operatingSystemVersion
        return MacGuideDesk(desk: .kept(GuidePack(system: "this Mac", version: "", guides: []), version: "\(version.majorVersion).\(version.minorVersion)"))
    }()

    /// Made beside the call: a thousand guides take a moment to sort.
    private func sort() {
        turn += 1
        let mine = turn, all = cards + settings + (menus[shown] ?? [])
        Task { [weak self] in
            let index = await Task.detached(priority: .utility) { GuideIndex(all) }.value
            guard let self, turn == mine else { return }
            desk.use(index)
        }
    }
    func prepare() {
        guard loading == nil else { return }
        loading = Task { [weak self] in
            let read = await Task.detached(priority: .utility) { (MacGuides.settings(), GuidePack.named("mac").guides) }.value
            guard let self else { return }
            (settings, cards) = read
            sort()
        }
    }
    /// The app in front now. Its menus are there for the next request if they aren't yet.
    func front(_ name: String, pid: pid_t, version: String) {
        prepare()
        let key = "\(name)|\(version)"
        guard !name.isEmpty, key != shown else { return }
        shown = key
        sort()
        guard menus[key] == nil, reading.insert(key).inserted else { return }
        Task { [weak self] in
            let read = await Task.detached(priority: .utility) { MacGuides.menus(pid: pid, app: name) }.value
            guard let self else { return }
            reading.remove(key)
            guard !read.isEmpty else { return }
            menus[key] = read
            order.append(key)
            if order.count > 12 { menus[order.removeFirst()] = nil }
            if shown == key { sort() }
        }
    }
}

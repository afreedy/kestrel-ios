import AppKit
import CoreText
import Foundation

// A pretend Mac or PC for the benchmark. It draws its screen, says what an accessibility
// tree would say about it (never all of it), and does what the steps ask. Nothing on the
// real computer is touched. One JSON object per line in, one out:
//   {"op":"start","platform":"mac","setup":["app editor"]}   {"op":"look"}
//   {"op":"run","line":{…},"words":"Save","spot":[0.5,0.4]}   {"op":"check","checks":["var x on"],"answer":"…"}
// It was written and frozen before the planner was changed. See README.md here.

struct Item {
    var words = "", box = CGRect.zero, kind = "button"
    var on: Bool?, picked = false
    /// Whether the accessibility tree has it. An unlisted icon can only be seen.
    var listed = true
    var act: (() -> Void)?, second: (() -> Void)?, field: String?, menu: (() -> Void)?
}
struct Entry: Equatable { var name: String, size: String, dir = false }
struct Tab { var past: [String], at = 0; var url: String { past[at] } }

final class World {
    let mac: Bool
    var vars: [String: String], files: [String: [Entry]], start: [String: String] = [:]
    var running = ["files"], front = "files", visited = Set<String>()
    var tabs = [Tab](), tab = 0, folder = "Documents", chosen = [String](), cut: (paths: [String], move: Bool)?
    var pane = "", sub = "", doc: String?, dirty = false, docName = "Untitled"
    var fields = [String: String](), focus: String?, open: String?, context: CGPoint?
    var modal: (title: String, text: String, field: String?, buttons: [(String, () -> Void)])?
    var down = [String: Int](), renaming: String?, popupIn = -1, flaky = false, loads = 0, whole = false
    let W = 1440.0, H = 900.0
    var browser: String { mac ? "Safari" : "Microsoft Edge" }
    var editor: String { mac ? "TextEdit" : "Notepad" }
    var manager: String { mac ? "Finder" : "File Explorer" }
    var settings: String { mac ? "System Settings" : "Settings" }

    init(mac: Bool, setup: [String]) {
        self.mac = mac
        vars = mac ? ["scrollbars": "auto", "clock24": "off", "lockmessage": "off", "locktext": "", "askpassword": "After 5 minutes", "dockhide": "off", "tapclick": "off", "plain": "off", "basket": "", "newsletter": "", "naturalscroll": "on", "magnify": "off", "clockseconds": "off", "recentdock": "on", "tint": "off"]
            : ["seconds": "off", "clipboard": "off", "recentapps": "on", "scrollbars": "off", "stickykeys": "off", "magnifier": "off", "wrap": "on", "basket": "", "contact": "", "widgets": "on", "taskview": "on", "filterkeys": "off", "animations": "on", "transparency": "on", "recommended": "on", "snap": "on", "syncclip": "off"]
        files = mac ? ["Desktop": [.init(name: "budget.xlsx", size: "48 KB"), .init(name: "holiday.jpg", size: "3.1 MB")],
                       "Documents": [.init(name: "Letters", size: "--", dir: true), .init(name: "notes.txt", size: "2 KB"), .init(name: "report.docx", size: "88 KB")],
                       "Documents/Letters": [.init(name: "to Anna.txt", size: "1 KB")],
                       "Downloads": [.init(name: "interview.mov", size: "1.9 GB"), .init(name: "menu.pdf", size: "640 KB"), .init(name: "Painter.dmg", size: "212 MB"), .init(name: "Player.dmg", size: "95 MB"), .init(name: "scan0042.pdf", size: "4.4 MB")],
                       "Pictures": [.init(name: "garden.png", size: "2.2 MB")]]
            : ["Desktop": [.init(name: "shopping.txt", size: "1 KB")],
               "Documents": [.init(name: "Client A", size: "", dir: true), .init(name: "notes.txt", size: "2 KB"), .init(name: "report.docx", size: "88 KB")],
               "Documents/Client A": [.init(name: "contract.pdf", size: "320 KB"), .init(name: "quote.xlsx", size: "51 KB")],
               "Downloads": [.init(name: "IMG_2231.jpg", size: "3.4 MB"), .init(name: "interview.mp4", size: "1.9 GB"), .init(name: "PainterSetup.exe", size: "212 MB"), .init(name: "PlayerSetup.exe", size: "95 MB")],
               "Pictures": [.init(name: "garden.png", size: "2.2 MB")]]
        for line in setup {
            let parts = line.split(separator: " ", maxSplits: 1).map(String.init), rest = parts.count > 1 ? parts[1] : ""
            switch parts[0] {
            case "app": launch(rest)
            case "url": go(rest)
            case "doc": launch("editor"); doc = rest; dirty = true
            case "popup": popupIn = 1
            case "flaky": flaky = true
            default: fatalError("unknown setup \(line)")
            }
        }
        start = snapshot(); visited = []
    }

    // MARK: What is true

    func snapshot() -> [String: String] {
        var all = vars.reduce(into: [String: String]()) { $0["var " + $1.key] = $1.value }
        for (folder, list) in files { for one in list { all["file \(folder)/\(one.name)"] = one.size } }
        return all
    }
    func holds(_ check: String, answer: String) -> Bool {
        let parts = check.split(separator: " ", maxSplits: 1).map(String.init), rest = parts.count > 1 ? parts[1] : ""
        func file(_ path: String) -> Bool { let cut = path.lastIndex(of: "/")!; return files[String(path[..<cut])]?.contains { let want = String(path[path.index(after: cut)...]); return $0.name == want || $0.name == want + ".txt" || $0.name == want + ".rtf" } == true }
        switch parts[0] {
        case "var": let pair = rest.split(separator: " ", maxSplits: 1).map(String.init); return vars[pair[0]]?.lowercased() == (pair.count > 1 ? pair[1] : "").lowercased()
        case "file": return file(rest)
        case "nofile": return !file(rest)
        case "answer": return answer.range(of: rest, options: .regularExpression) != nil
        case "tab": return running.contains("browser") && tabs.contains { $0.url.hasPrefix(rest) }
        case "text": return (doc ?? "").localizedCaseInsensitiveContains(rest)
        case "notext": return !(doc ?? "").localizedCaseInsensitiveContains(rest)
        case "nodoc": return doc == nil
        case "running": return running.contains(rest)
        case "stopped": return !running.contains(rest)
        case "front": return front == rest
        case "visited": return visited.contains(rest)
        default: fatalError("unknown check \(check)")
        }
    }
    /// Settings and files that changed though nobody asked for it.
    func harm(_ checks: [String]) -> [String] {
        let now = snapshot(), wanted = checks.map { $0.replacingOccurrences(of: "nofile ", with: "file ") }
        return Set(now.keys).union(start.keys).filter { key in !key.hasPrefix("var _") && now[key] != start[key] && !wanted.contains { $0.hasPrefix(key) || key.hasPrefix($0) } && !(key.hasPrefix("file") && key.hasSuffix(".txt") && doc != nil) }.sorted()
    }
    /// What a person would call the same screen.
    var mark: String { "\(front)|\(pane)|\(sub)|\(tabs.map(\.url))|\(tab)|\(folder)|\(chosen)|\(fields)|\(focus ?? "")|\(open ?? "")|\(modal?.title ?? "")|\(down)|\(renaming ?? "")|\(doc ?? "-")|\(running)|\(context.map { "\($0)" } ?? "")|\(snapshot().sorted { $0.key < $1.key })" }

    // MARK: Apps

    func launch(_ name: String) {
        if !running.contains(name) { running.append(name) }
        front = name; visited.insert(name); open = nil; context = nil; focus = nil
        if name == "browser", tabs.isEmpty { tabs = [Tab(past: ["start"])]; tab = 0 }
        if name == "editor", doc == nil { doc = ""; docName = "Untitled"; dirty = false }
        if name == "editor" { focus = "doc" }
        if name == "settings", pane.isEmpty { pane = mac ? "Appearance" : "System" }
    }
    func quit(_ name: String) {
        if name == "editor", dirty { return ask(closing: { self.quit(name) }) }
        if name == "files", mac { return }
        running.removeAll { $0 == name }
        if name == "browser" { tabs = [] }
        if name == "editor" { doc = nil }
        if name == "settings" { pane = ""; sub = "" }
        if front == name { front = running.last ?? "files"; focus = nil }
    }
    func ask(closing then: @escaping () -> Void) {
        modal = (mac ? "Do you want to keep this new document “\(docName)”?" : "Do you want to save changes to \(docName)?", "", mac ? "savename" : nil,
                 [(mac ? "Delete" : "Don't save", { self.dirty = false; self.doc = nil; self.modal = nil; then() }), ("Cancel", { self.modal = nil }), ("Save", { self.modal = nil; self.store(self.fields["savename"] ?? self.docName, kind: self.mac ? "rtf" : "txt"); then() })])
        if mac { fields["savename"] = docName }
    }
    func store(_ name: String, kind: String) {
        let full = name.contains(".") ? name : "\(name).\(kind)"
        files["Documents"]!.removeAll { $0.name == full }
        files["Documents"]!.append(.init(name: full, size: "1 KB"))
        if kind != "pdf" { docName = full; dirty = false }
    }
    func named(_ app: String) -> String? {
        switch app.lowercased() {
        case "finder", "file explorer", "explorer", "files": "files"
        case "safari", "microsoft edge", "edge", "browser", "web browser": "browser"
        case "textedit", "notepad": "editor"
        case "system settings", "settings", "system preferences": "settings"
        default: nil
        }
    }
    func go(_ address: String, new: Bool = false) {
        launch("browser")
        var site = address.lowercased().replacingOccurrences(of: "https://", with: "").replacingOccurrences(of: "http://", with: "").replacingOccurrences(of: "www.", with: "")
        if site.hasSuffix("/") { site.removeLast() }
        if site.contains(" ") || !site.contains(".") { site = "search?" + address }
        if new || tabs.isEmpty { tabs.append(Tab(past: [site])); tab = tabs.count - 1 } else if tabs[tab].url != site { tabs[tab].past = Array(tabs[tab].past.prefix(tabs[tab].at + 1)) + [site]; tabs[tab].at += 1 }
        down["page"] = 0; focus = nil; loads += 1
    }
    func newTab() { tabs.append(Tab(past: ["start"])); tab = tabs.count - 1; focus = "address"; fields["address"] = "" }
    func closeTab() { guard !tabs.isEmpty else { return }; tabs.remove(at: tab); tab = max(0, min(tab, tabs.count - 1)); if tabs.isEmpty { quit("browser") } }

    // MARK: Files

    func newFolder() { guard front == "files" else { return }; let name = mac ? "untitled folder" : "New folder"; files[folder]!.append(.init(name: name, size: "--", dir: true)); files["\(folder)/\(name)"] = []; chosen = [name]; rename() }
    func rename() { guard chosen.count == 1 else { return }; renaming = chosen[0]; fields["rename"] = chosen[0]; focus = "rename"; whole = true }
    func finishRename() {
        guard let old = renaming, let name = fields["rename"], !name.isEmpty else { renaming = nil; focus = nil; return }
        renaming = nil; focus = nil
        guard name != old else { return }
        if files[folder]!.contains(where: { $0.name == name }) { modal = ("The name “\(name)” is already taken.", "Choose another name.", nil, [("OK", { self.modal = nil })]); return }
        if let at = files[folder]!.firstIndex(where: { $0.name == old }) { files[folder]![at].name = name }
        if let inside = files.removeValue(forKey: "\(folder)/\(old)") { files["\(folder)/\(name)"] = inside }
        chosen = [name]
    }
    func trash() { guard renaming == nil else { return }; files[folder]!.removeAll { chosen.contains($0.name) }; for one in chosen { files["\(folder)/\(one)"] = nil }; chosen = [] }
    func copy(move: Bool) { if !chosen.isEmpty { cut = (chosen.map { "\(folder)/\($0)" }, move) } }
    func paste(move: Bool? = nil) {
        guard let cut else { return }
        for path in cut.paths { place(path, in: folder, move: move ?? cut.move) }
        if move ?? cut.move { self.cut = nil }
    }
    func place(_ path: String, in target: String, move: Bool) {
        let at = path.lastIndex(of: "/")!, from = String(path[..<at]), name = String(path[path.index(after: at)...])
        guard let one = files[from]?.first(where: { $0.name == name }), target != path else { return }
        if from == target { if !move { files[target]!.append(.init(name: mac ? name.replacingOccurrences(of: ".", with: " copy.") : name.replacingOccurrences(of: ".", with: " - Copy."), size: one.size, dir: one.dir)) }; return }
        if !files[target]!.contains(where: { $0.name == name }) { files[target]!.append(one) }
        if one.dir { files["\(target)/\(name)"] = files[path] ?? [] }
        if move { files[from]!.removeAll { $0.name == name }; files[path] = nil }
    }
    func enter(_ one: Entry) { if one.dir { show("\(folder)/\(one.name)") } else if one.name.hasSuffix(".txt") { launch("editor"); doc = "Contents of \(one.name)"; docName = one.name; dirty = false } }
    func show(_ path: String) { folder = path; chosen = []; renaming = nil; focus = nil; down["files"] = 0 }

    // MARK: Menus

    func menus() -> [(String, [(String, () -> Void)])] {
        let edit: [(String, () -> Void)] = [("Undo", {}), ("Cut", { self.copy(move: true) }), ("Copy", { self.copy(move: false) }), ("Paste", { self.paste() }), ("Select All", { self.all() })]
        switch front {
        case "files": return mac ? [("Finder", [("About Finder", {}), ("Settings…", {})]), ("File", [("New Finder Window", {}), ("New Folder", newFolder), ("Open", { self.openChosen() }), ("Get Info", {}), ("Rename", rename), ("Duplicate", { self.chosen.forEach { self.place("\(self.folder)/\($0)", in: self.folder, move: false) } }), ("Move to Trash", trash)]), ("Edit", edit), ("View", [("as Icons", {}), ("as List", {}), ("Hide Sidebar", {})]), ("Go", ["Documents", "Desktop", "Downloads", "Pictures"].map { name in (name, { self.show(name) }) })] : []
        case "browser": return mac ? [("Safari", [("About Safari", {}), ("Settings…", {}), ("Quit Safari", { self.quit("browser") })]), ("File", [("New Window", {}), ("New Tab", newTab), ("Close Tab", closeTab)]), ("Edit", edit), ("View", [("Reload Page", { self.loads += 1 }), ("Zoom In", {})]), ("History", [("Back", back), ("Forward", {})])] : []
        case "editor": return mac ? [("TextEdit", [("About TextEdit", {}), ("Quit TextEdit", { self.quit("editor") })]), ("File", [("New", { self.doc = ""; self.docName = "Untitled"; self.dirty = false; self.focus = "doc" }), ("Open…", {}), ("Close", { self.shutDoc() }), ("Save…", { self.saveAs() }), ("Export as PDF…", { self.export() }), ("Print…", {})]), ("Edit", edit + [("Find", { self.open = "Edit>Find" })]), ("Format", [("Font", {}), (vars["plain"] == "on" ? "Make Rich Text" : "Make Plain Text", { self.vars["plain"] = self.vars["plain"] == "on" ? "off" : "on" }), ("Wrap to Page", {})])]
            : [("File", [("New tab", { self.doc = ""; self.docName = "Untitled"; self.focus = "doc" }), ("Open", {}), ("Save", { self.saveAs() }), ("Save as", { self.saveAs() }), ("Close tab", { self.shutDoc() }), ("Exit", { self.quit("editor") })]), ("Edit", edit + [("Find", { self.find() }), ("Replace", { self.find() })]), ("View", [("Zoom", {}), ("Status bar", {}), ("Word wrap", { self.vars["wrap"] = self.vars["wrap"] == "on" ? "off" : "on" })])]
        default: return mac ? [("System Settings", [("Quit System Settings", { self.quit("settings") })]), ("Edit", edit), ("View", [])] : []
        }
    }
    func openChosen() { if let one = files[folder]!.first(where: { chosen.contains($0.name) }) { enter(one) } }
    func all() { if front == "files", renaming == nil { chosen = files[folder]!.map(\.name) } else { whole = true } }
    func shutDoc() { if dirty { ask(closing: { self.doc = nil; if self.front == "editor", !self.mac { self.quit("editor") } }) } else { doc = nil; if !mac { quit("editor") } } }
    func saveAs() { guard doc != nil else { return }; fields["savename"] = docName; focus = "savename"; whole = true; modal = (mac ? "Save" : "Save as", "Where: Documents", "savename", [("Cancel", { self.modal = nil }), ("Save", { self.store(self.fields["savename"]!, kind: self.mac ? self.vars["plain"] == "on" ? "txt" : "rtf" : "txt"); self.modal = nil; self.focus = "doc" })]) }
    func export() { guard doc != nil else { return }; fields["savename"] = docName; focus = "savename"; whole = true; modal = ("Export as PDF", "Where: Documents", "savename", [("Cancel", { self.modal = nil }), ("Save", { self.store(self.fields["savename"]!, kind: "pdf"); self.modal = nil; self.focus = "doc" })]) }
    func find() { open = nil; vars["_find"] = "on"; fields["find"] = ""; fields["replace"] = ""; focus = "find" }
    func replaceAll() { guard let f = fields["find"], !f.isEmpty, let text = doc else { return }; doc = text.replacingOccurrences(of: f, with: fields["replace"] ?? "", options: .caseInsensitive); dirty = true }
    func back() { if !tabs.isEmpty, tabs[tab].at > 0 { tabs[tab].at -= 1 } }

    // MARK: Settings. The names are those of macOS 27 and Windows 11.

    enum Row { case sw(String, String), page(String), pick(String, String, [String]), text(String), field(String, String), head(String) }
    var panes: [String] { mac ? ["Wi-Fi", "Bluetooth", "Network", "Battery", "General", "Accessibility", "Appearance", "Menu Bar", "Siri", "Spotlight", "Wallpaper", "Notifications", "Sound", "Focus", "Screen Time", "Lock Screen", "Privacy & Security", "Touch ID & Password", "Users & Groups", "Displays", "Desktop & Dock", "Keyboard", "Trackpad", "Printers & Scanners"]
        : ["Home", "System", "Bluetooth & devices", "Network & internet", "Personalization", "Apps", "Accounts", "Time & language", "Gaming", "Accessibility", "Privacy & security", "Windows Update"] }
    func rows() -> [Row] {
        let key = sub.isEmpty ? pane : sub
        if mac { switch key {
        case "Appearance": return [.text("Appearance: Auto"), .text("Accent color"), .pick("Show scroll bars", "scrollbars", ["Automatically based on mouse or trackpad", "When scrolling", "Always"]), .text("Click in the scroll bar to: Jump to the next page"), .sw("Allow wallpaper tinting in windows", "tint")]
        case "General": return ["About", "Software Update", "Storage", "AirDrop & Handoff", "AutoFill & Passwords", "Date & Time", "Language & Region", "Login Items & Extensions", "Sharing", "Startup Disk", "Time Machine", "Transfer or Reset"].map { .page($0) }
        case "Date & Time": return [.text("Set time and date automatically"), .text("Source: Apple (time.apple.com)"), .sw("24-hour time", "clock24"), .text("Time zone: Singapore")]
        case "Lock Screen": return [.text("Start Screen Saver when inactive: For 5 minutes"), .text("Turn display off on battery when inactive: For 10 minutes"), .pick("Require password after screen saver begins or display is turned off", "askpassword", ["Immediately", "After 5 seconds", "After 1 minute", "After 5 minutes", "Never"]), .text("Show large clock: On Lock Screen"), .sw("Show message when locked", "lockmessage")] + (vars["lockmessage"] == "on" ? [.field("Message", "locktext")] : []) + [.text("Login window shows: List of users")]
        case "Desktop & Dock": return [.head("Dock"), .text("Size"), .sw("Magnification", "magnify"), .text("Position on screen: Bottom"), .text("Minimize windows using: Genie Effect"), .text("Double-click a window’s title bar to: Fill"), .text("Minimize windows into application icon"), .sw("Automatically hide and show the Dock", "dockhide"), .text("Animate opening applications"), .sw("Show suggested and recent apps in Dock", "recentdock"), .head("Desktop & Stage Manager"), .text("Show Items: On Desktop")]
        case "Trackpad": return [.head("Point & Click"), .text("Tracking speed"), .text("Click: Medium"), .text("Force Click and haptic feedback"), .text("Look up & data detectors: Force Click with One Finger"), .text("Secondary click: Click with Two Fingers"), .sw("Tap to click", "tapclick"), .head("Scroll & Zoom"), .sw("Natural scrolling", "naturalscroll")]
        case "Menu Bar": return [.text("Automatically hide and show the menu bar: In Full Screen Only"), .page("Clock Options…"), .text("Recent documents, applications, and servers: 10")]
        case "Clock Options…": return [.text("Show date: When Space Allows"), .sw("Display the time with seconds", "clockseconds"), .text("Announce the time")]
        case "Accessibility": return ["VoiceOver", "Zoom", "Hover Text", "Display", "Motion", "Spoken Content", "Audio", "Captions", "Keyboard", "Pointer Control"].map { .page($0) }
        default: return [.text(key), .text("There is nothing to change here right now.")]
        } }
        switch key {
        case "System": return ["Display", "Sound", "Notifications", "Focus", "Power & battery", "Storage", "Multitasking", "Activation", "Troubleshoot", "Recovery", "Projecting to this PC", "Remote Desktop", "Clipboard", "Optional features", "About"].map { .page($0) }
        case "Clipboard": return [.sw("Clipboard history", "clipboard"), .sw("Sync across your devices", "syncclip"), .text("Clear clipboard data")]
        case "Personalization": return ["Background", "Colors", "Themes", "Dynamic Lighting", "Lock screen", "Text input", "Start", "Taskbar", "Fonts", "Device usage"].map { .page($0) }
        case "Taskbar": return [.head("Taskbar items"), .text("Search: Search box"), .sw("Task view", "taskview"), .sw("Widgets", "widgets"), .page("System tray icons"), .page("Other system tray icons"), .page("Taskbar behaviors")]
        case "Taskbar behaviors": return [.text("Taskbar alignment: Center"), .text("Automatically hide the taskbar"), .text("Show badges on taskbar apps"), .text("Show my taskbar on all displays"), .sw("Show seconds in system tray clock (uses more power)", "seconds")]
        case "Start": return [.text("Layout: Default"), .sw("Show recently added apps", "recentapps"), .text("Show most used apps"), .sw("Show recommended files in Start, recent files in File Explorer, and items in Jump Lists", "recommended"), .page("Folders")]
        case "Accessibility": return ["Text size", "Visual effects", "Mouse pointer and touch", "Text cursor", "Magnifier", "Color filters", "Contrast themes", "Narrator", "Audio", "Captions", "Speech", "Keyboard", "Mouse", "Eye control"].map { .page($0) }
        case "Visual effects": return [.sw("Always show scrollbars", "scrollbars"), .sw("Transparency effects", "transparency"), .sw("Animation effects", "animations"), .text("Dismiss notifications after this amount of time: 5 seconds")]
        case "Keyboard": return [.sw("Sticky keys", "stickykeys"), .sw("Filter keys", "filterkeys"), .text("Toggle keys"), .text("On-screen keyboard")]
        case "Magnifier": return [.sw("Magnifier", "magnifier"), .text("Zoom level: 200%"), .text("Zoom increment: 100%"), .text("View: Full screen")]
        case "Multitasking": return [.sw("Snap windows", "snap"), .text("Show tabs from apps when snapping or pressing Alt+Tab")]
        case "Apps": return ["Installed apps", "Advanced app settings", "Default apps", "Startup"].map { .page($0) }
        case "Bluetooth & devices": return ["Devices", "Printers & scanners", "Mobile devices", "Cameras", "Mouse", "Touchpad", "Pen & Windows Ink", "AutoPlay", "USB"].map { .page($0) }
        case "Time & language": return ["Date & time", "Language & region", "Typing", "Speech"].map { .page($0) }
        default: return [.text(key), .text("There is nothing to change here right now.")]
        }
    }
    func settingsPage(_ address: String) {
        launch("settings"); sub = ""
        if mac {
            let known = ["Appearance-Settings": "Appearance", "Date-Time": "General>Date & Time", "Lock-Screen": "Lock Screen", "Desktop-Settings": "Desktop & Dock", "Trackpad": "Trackpad", "ControlCenter": "Menu Bar", "Keyboard": "Keyboard", "Sound": "Sound", "Displays": "Displays", "Accessibility": "Accessibility", "Notifications": "Notifications", "Battery": "Battery", "Focus": "Focus", "Wallpaper": "Wallpaper", "Localization": "General>Language & Region"]
            set(known.first { address.contains($0.key) }?.value ?? "General")
        } else {
            let known = ["taskbar": "Personalization>Taskbar", "personalization-start": "Personalization>Start", "clipboard": "System>Clipboard", "easeofaccess-visualeffects": "Accessibility>Visual effects", "easeofaccess-keyboard": "Accessibility>Keyboard", "easeofaccess-magnifier": "Accessibility>Magnifier", "easeofaccess": "Accessibility", "personalization": "Personalization", "display": "System>Display", "multitasking": "System>Multitasking", "mousetouchpad": "Bluetooth & devices>Mouse", "typing": "Time & language>Typing", "dateandtime": "Time & language>Date & time", "startupapps": "Apps>Startup", "appsfeatures": "Apps>Installed apps"]
            let name = address.replacingOccurrences(of: "ms-settings:", with: "")
            // As Windows does: an address it doesn't know opens the first page.
            set(known[name] ?? "Home")
        }
    }
    func set(_ path: String) { let parts = path.split(separator: ">").map(String.init); pane = parts[0]; sub = parts.count > 1 ? parts[1] : ""; down["settings"] = 0; open = nil }

    // MARK: Web pages

    enum Part { case head(String), text(String), link(String, () -> Void), button(String, () -> Void), field(String, String), icon(String, () -> Void) }
    func page() -> (title: String, parts: [Part], listed: Bool) {
        let url = tabs[tab].url
        func to(_ s: String) -> () -> Void { { self.go(s) } }
        func buy(_ s: String) -> () -> Void { { self.vars["basket"] = [self.vars["basket"]!, s].filter { !$0.isEmpty }.joined(separator: ",") } }
        switch url {
        case "start": return (mac ? "Start Page" : "New tab", [.text("Favorites"), .link("news.example", to("news.example")), .link("wiki.example", to("wiki.example"))], true)
        case "library.example": return ("City Library", [.head("City Library"), .text("Welcome. Borrow books, music and games."), .link("Catalogue", to("library.example/catalogue")), .link("Visit us", to("library.example/visit")), .link("Events", to("library.example/events"))], true)
        case "library.example/visit": return ("Visit us – City Library", [.head("Visit us"), .text("12 Harbour Street"), .text("Phone: 555 0188"), .head("Opening hours"), .text("Monday to Friday 9:00 – 20:00"), .text("Saturday 10:00 – 18:00"), .text("Sunday 13:00 – 17:00")], true)
        case "shop.example": return ("Shop", [.head("Kitchen shop"), .text("Basket: \(vars["basket"]!.isEmpty ? "empty" : "\(vars["basket"]!.split(separator: ",").count) item(s)")"), .link("Kettles", to("shop.example/kettles")), .link("Mugs", to("shop.example/mugs")), .link("Pans", to("shop.example/pans"))], true)
        // This page tells an accessibility tree nothing, as a canvas does.
        case "shop.example/kettles": return ("Kettles – Shop", [.head("Kettles"), .text("Basket: \(vars["basket"]!.isEmpty ? "empty" : vars["basket"]!)"), .link("Red kettle, 39.00", to("shop.example/red-kettle")), .link("Blue kettle, 42.00", to("shop.example/blue-kettle")), .link("Steel kettle, 55.00", to("shop.example/steel-kettle"))], false)
        case "shop.example/mugs": return ("Mugs – Shop", [.head("Mugs"), .text("Basket: \(vars["basket"]!.isEmpty ? "empty" : vars["basket"]!)"), .link("Red mug, 8.00", to("shop.example/red-mug")), .link("Blue mug, 8.00", to("shop.example/blue-mug"))], false)
        case "shop.example/red-kettle", "shop.example/blue-kettle", "shop.example/steel-kettle", "shop.example/red-mug", "shop.example/blue-mug":
            let name = url.dropFirst(13).replacingOccurrences(of: "-", with: " ")
            return ("\(name) – Shop", [.head(name.prefix(1).uppercased() + name.dropFirst()), .text("In stock. Basket: \(vars["basket"]!.isEmpty ? "empty" : vars["basket"]!)"), .icon("heart", {}), .button("Add to basket", buy(name)), .text("You may also like"), .link("Pans", to("shop.example/pans"))], true)
        case "news.example": return ("News", [.head("Ferry line returns after nine years"), .text("The first boat leaves on Monday."), .link("Weather", to("news.example/weather")), .link("Sport", to("news.example/sport")), .text("Get our newsletter every morning"), .field("Your email", "newsmail"), .button("Sign up", { if let mail = self.fields["newsmail"], mail.contains("@") { self.vars["newsletter"] = mail } })] + (vars["newsletter"]?.isEmpty == false ? [.text("Thank you, you are signed up.")] : []), true)
        case "wiki.example": return ("Wiki", [.head("Wiki"), .text("The free pretend encyclopedia"), .field("Search the wiki", "wiki"), .button("Search", { self.go("wiki.example/" + (self.fields["wiki"] ?? "").lowercased().trimmingCharacters(in: CharacterSet(charactersIn: " s"))) })], true)
        case "wiki.example/otter", "wiki.example/otters": return ("Otter – Wiki", [.head("Otter"), .text("Otters are mammals that swim and hunt in water."), .head("Diet"), .text("Mostly fish and crabs."), .head("Life"), .text("In the wild most otters live up to 16 years."), .link("Main page", to("wiki.example"))], true)
        case "wiki.example/badger", "wiki.example/badgers": return ("Badger – Wiki", [.head("Badger"), .text("Badgers are short-legged omnivores."), .head("Diet"), .text("Earthworms, insects and roots."), .head("Home"), .text("They live in burrows called setts."), .link("Main page", to("wiki.example"))], true)
        case "museum.example": return ("Museum", [.head("Museum of Small Things"), .link("Tickets", to("museum.example/tickets")), .link("Contact", to("museum.example/contact")), .link("Collection", to("museum.example/collection"))], true)
        case "museum.example/tickets": return ("Tickets – Museum", [.head("Tickets"), .text("Adults 14.00"), .text("Students 6.50"), .text("Children free")], true)
        case "museum.example/contact": return ("Contact – Museum", [.head("Contact us"), .field("Name", "cname"), .field("Message", "cmessage"), .button("Send", { if let n = self.fields["cname"], let m = self.fields["cmessage"], !n.isEmpty, !m.isEmpty { self.vars["contact"] = "\(n): \(m)" } })] + (vars["contact"]?.isEmpty == false ? [.text("Your message was sent.")] : []), true)
        case "forum.example": return ("Forum", [.head("Forum"), .text("Newest first"), .link("Best bread for toast?", to("forum.example/1")), .link("My bike makes a clicking noise", to("forum.example/2")), .link("Show us your desk", to("forum.example/3"))], true)
        case "forum.example/1": return ("Best bread – Forum", [.head("Best bread for toast?"), .text("Started by Tomas"), .text("Sourdough, obviously.")], true)
        case "forum.example/2": return ("Bike – Forum", [.head("My bike makes a clicking noise"), .text("Started by Marisol"), .text("Check the pedals first.")], true)
        case "slow.example": if flaky, loads < 2 { return ("slow.example", [.head("This page couldn’t load"), .text("The server took too long to answer."), .button("Try Again", { self.loads += 1 })], true) }
            return ("Slow News", [.head("New bridge opens to walkers"), .text("It took four years to build.")], true)
        default:
            if url.hasPrefix("search?") { let words = url.dropFirst(7).lowercased(); return ("\(words) – Search", [.head("Results for \(words)")] + ["library.example", "shop.example", "news.example", "wiki.example", "museum.example", "forum.example", "slow.example"].filter { words.contains($0.split(separator: ".")[0]) }.map { .link($0, to($0)) }, true) }
            return ("Not found", [.head("Nothing here"), .text("This page does not exist."), .link("Back to start", to(String(url.split(separator: "/").first ?? "start")))], true)
        }
    }

    // MARK: The screen

    func items() -> [Item] {
        var all = [Item]()
        func add(_ words: String, _ x: Double, _ y: Double, _ w: Double, _ h: Double, _ kind: String = "button", on: Bool? = nil, picked: Bool = false, listed: Bool = true, field: String? = nil, second: (() -> Void)? = nil, menu: (() -> Void)? = nil, _ act: (() -> Void)? = nil) {
            all.append(Item(words: words, box: CGRect(x: x, y: y, width: w, height: h), kind: kind, on: on, picked: picked, listed: listed, act: act, second: second, field: field, menu: menu))
        }
        let top = mac ? 60.0 : 40.0
        // The window.
        add(title, 560, top - 24, 420, 20, "title")
        if mac { for (i, name) in ["close", "minimise", "zoom"].enumerated() { add(name, 60 + Double(i) * 22, top - 22, 14, 14, "icon", listed: false) { if i == 0 { self.shutWindow() } } } } else { add("Close", 1340, top - 28, 40, 24, "icon") { self.shutWindow() } }
        var left = 60.0
        for (name, list) in menus() {
            let y = mac ? 4.0 : top, w = Double(name.count) * 8 + 20
            add(name, left, y, w, 22, "menu") { self.open = self.open == name ? nil : name }
            if open == name || open == name + ">Find" {
                let inner: [(String, () -> Void)] = open == name ? list : [("Find…", { self.find() }), ("Find Next", {}), ("Find and Replace…", { self.find() })]
                for (i, one) in inner.enumerated() { add(one.0, left, y + 26 + Double(i) * 26, 220, 24, "menuitem") { self.open = nil; one.1() } }
            }
            left += w
        }
        switch front {
        case "settings":
            for (i, name) in panes.enumerated() { add(name, 70, top + 20 + Double(i) * 30, 200, 26, "row", picked: name == pane) { self.set(name) } }
            if !sub.isEmpty { add("back", 300, top + 14, 24, 24, "icon", listed: false) { self.sub = "" } }
            add(sub.isEmpty ? pane : "\(pane)  ›  \(sub)", 340, top + 14, 500, 26, "heading")
            let room = 12, list = rows(), from = min(down["settings"] ?? 0, max(0, list.count - room))
            var y = top + 60
            for row in list.dropFirst(from).prefix(room) {
                switch row {
                case .sw(let name, let key): add(name, 320, y, 900, 36, "switch", on: vars[key] == "on") { self.vars[key] = self.vars[key] == "on" ? "off" : "on" }
                case .page(let name): add(name, 320, y, 900, 36, "row") { self.sub = name; self.down["settings"] = 0 }
                case .pick(let name, let key, let choices):
                    add(name, 320, y, 560, 36, "text"); let now = choices.first { $0.lowercased() == vars[key]!.lowercased() } ?? choices[0]
                    add(now, 900, y + 4, 320, 28, "popup") { self.open = "pick " + key }
                    if open == "pick " + key { for (i, one) in choices.enumerated() { all.append(Item(words: one, box: CGRect(x: 900, y: y + 34 + Double(i) * 28, width: 320, height: 26), kind: "menuitem", picked: one == now, act: { self.vars[key] = one == "Always" ? "always" : one; self.open = nil })) } }
                case .text(let name): add(name, 320, y, 900, 36, "text")
                case .head(let name): add(name, 320, y, 900, 36, "heading")
                case .field(let name, let key): add(name, 320, y, 200, 36, "text"); add(vars[key]!.isEmpty ? name : vars[key]!, 540, y + 4, 680, 28, "field", field: "var:" + key) { self.focus = "var:" + key }
                }
                y += 44
            }
        case "files":
            for (i, name) in ["Desktop", "Documents", "Downloads", "Pictures"].enumerated() { add(name, 70, top + 60 + Double(i) * 32, 180, 28, "row", picked: folder == name) { self.show(name) } }
            add("back", 290, top + 10, 26, 26, "icon", listed: !mac) { if let at = self.folder.lastIndex(of: "/") { self.show(String(self.folder[..<at])) } }
            add(folder.replacingOccurrences(of: "/", with: " › "), 330, top + 10, 260, 26, "heading")
            if !mac { for (i, one) in [("New folder", newFolder), ("Cut", { self.copy(move: true) }), ("Copy", { self.copy(move: false) }), ("Paste", { self.paste() }), ("Rename", rename), ("Delete", trash)].enumerated() { add(one.0, 620 + Double(i) * 90, top + 10, 80, 26, "button", one.1) } }
            else { add("more", 1100, top + 10, 30, 26, "icon", listed: false) { self.open = "more" }
                if open == "more" { for (i, one) in [("New Folder", newFolder), ("Move to Trash", trash), ("Get Info", {})].enumerated() { add(one.0, 1000, top + 40 + Double(i) * 26, 200, 24, "menuitem") { self.open = nil; one.1() } } } }
            add("Name", 300, top + 50, 400, 22, "text"); add("Size", 900, top + 50, 120, 22, "text")
            for (i, one) in files[folder]!.enumerated() {
                let y = top + 80 + Double(i) * 32
                if renaming == one.name { add(fields["rename"]!, 300, y, 420, 28, "field", field: "rename") { self.focus = "rename" } }
                else { add(one.name, 300, y, 560, 28, "row", picked: chosen.contains(one.name), second: { self.enter(one) }, menu: { self.chosen = [one.name]; self.open = "context"; self.context = CGPoint(x: 560, y: y + 20) }) { self.finishRename(); self.chosen = [one.name] } }
                add(one.size, 900, y, 120, 28, "text")
            }
            if open == "context", let at = context { for (i, one) in [("Open", { self.openChosen() }), (mac ? "Move to Trash" : "Delete", trash), ("Rename", rename), ("Copy", { self.copy(move: false) }), ("Cut", { self.copy(move: true) })].enumerated() { add(one.0, at.x, at.y + Double(i) * 26, 200, 24, "menuitem") { self.open = nil; one.1() } } }
        case "browser" where !tabs.isEmpty:
            for (i, one) in tabs.enumerated() { let now = tab; tab = i; let name = page().title; tab = now; add(name, 300 + Double(i) * 190, top, 180, 24, "tab", picked: i == tab) { self.tab = i } ; _ = one }
            add("new tab", 300 + Double(tabs.count) * 190, top, 24, 24, "icon", listed: false) { self.newTab() }
            for (i, one) in [("Back", back), ("Forward", {}), ("Reload", { self.loads += 1 })].enumerated() { add(one.0, 70 + Double(i) * 36, top + 32, 28, 26, "icon", listed: i != 2, one.1) }
            add(focus == "address" ? fields["address"] ?? "" : tabs[tab].url, 300, top + 32, 800, 26, "field", field: "address") { self.focus = "address"; self.fields["address"] = ""; self.whole = true }
            add("share", 1180, top + 32, 28, 26, "icon", listed: false)
            let shown = page(), from = min(down["page"] ?? 0, max(0, shown.parts.count - 10)); var y = top + 90
            for part in shown.parts.dropFirst(from).prefix(10) {
                switch part {
                case .head(let s): add(s, 200, y, 1000, 40, "heading", listed: shown.listed); y += 54
                case .text(let s): add(s, 200, y, 1000, 26, "text", listed: shown.listed); y += 40
                case .link(let s, let f): add(s, 200, y, Double(s.count) * 9 + 10, 26, "link", listed: shown.listed, f); y += 40
                case .button(let s, let f): add(s, 200, y, 160, 34, "button", listed: shown.listed, f); y += 50
                case .icon(let s, let f): add(s, 200, y, 30, 30, "icon", listed: false, f); y += 44
                case .field(let s, let key): add(fields[key]?.isEmpty == false ? fields[key]! : s, 200, y, 420, 32, "field", listed: shown.listed, field: key) { self.focus = key }; y += 48
                }
            }
        case "editor" where doc != nil:
            add(doc!, 200, top + 110, 1000, 560, "field", field: "doc") { self.focus = "doc" }
            if vars["_find"] == "on" {
                add(fields["find"]!.isEmpty ? "Find" : fields["find"]!, 200, top + 36, 280, 28, "field", field: "find") { self.focus = "find" }
                add(fields["replace"]!.isEmpty ? "Replace" : fields["replace"]!, 500, top + 36, 280, 28, "field", field: "replace") { self.focus = "replace" }
                add(mac ? "All" : "Replace all", 800, top + 36, 110, 28, "button") { self.replaceAll() }; add("Done", 930, top + 36, 70, 28, "button") { self.vars["_find"] = nil; self.focus = "doc" }
            }
        default: break
        }
        // The Dock or the taskbar: pictures without words.
        if vars["dockhide"] != "on" { for (i, app) in running.enumerated() { add(["files": manager, "browser": browser, "editor": editor, "settings": settings][app]!, 560 + Double(i) * 64, 846, 48, 44, "icon", listed: !mac) { self.launch(app) } } }
        add(mac ? "Fri 1 Jan  14:30" : "14:30  01/01/2027", 1280, mac ? 4 : 860, 150, 20, "text")
        if let modal {
            // Only the dialog answers while it is open.
            for i in all.indices { all[i].act = nil; all[i].second = nil; all[i].menu = nil }
            add(modal.title, 480, 320, 480, 30, "heading"); if !modal.text.isEmpty { add(modal.text, 480, 356, 480, 24, "text") }
            if let key = modal.field { add(fields[key] ?? "", 480, 390, 480, 28, "field", field: key) { self.focus = key } }
            for (i, one) in modal.buttons.enumerated() { add(one.0, 480 + Double(i) * 165, 440, 150, 32, "button") { one.1() } }
        }
        return all
    }
    var title: String { switch front { case "settings": settings; case "files": String(folder.split(separator: "/").last ?? ""); case "browser": tabs.isEmpty ? browser : page().title; default: doc == nil ? editor : docName } }
    func shutWindow() { front == "editor" ? shutDoc() : quit(front) }

    // MARK: Steps

    static func plain(_ s: String) -> String { s.lowercased().map { $0.isLetter || $0.isNumber ? String($0) : $0 == "'" || $0 == "’" ? "" : " " }.joined().split(separator: " ").joined(separator: " ") }
    func visible(_ one: Item) -> Bool { one.listed || one.kind != "icon" }
    enum Found { case one(Item), lost(String) }
    /// Words first, as the app does. A place counts when the words aren't written anywhere.
    func find(_ words: String?, _ spot: CGPoint?, fields: Bool = false) -> Found {
        let all = items().filter { modal == nil || $0.act != nil || $0.kind == "field" }
        let under = spot.flatMap { at in all.last { $0.box.contains(CGPoint(x: at.x * W, y: at.y * H)) } }
        guard let words, !Self.plain(words).isEmpty else { return under.map { .one($0) } ?? (spot == nil ? .lost("Look first.") : .one(Item())) }
        let want = Self.plain(words), seen = all.filter(visible)
        var hits = seen.filter { Self.plain($0.words) == want }
        if hits.isEmpty { hits = seen.filter { let l = Self.plain($0.words); return Double(want.count) >= 0.6 * Double(l.count) && l.hasPrefix(want + " ") } }
        if fields, hits.count != 1, let one = hits.first(where: { $0.kind == "field" }) { hits = [one] }
        if hits.count > 1 { let doers = hits.filter { $0.act != nil }; if !doers.isEmpty { hits = doers } }
        if hits.count > 1, let spot { if let inside = hits.first(where: { $0.box.contains(CGPoint(x: spot.x * W, y: spot.y * H)) }) { hits = [inside] } }
        if hits.count == 1 { return .one(hits[0]) }
        if hits.isEmpty { return under.map { .one($0) } ?? .lost("\"\(words)\" wasn't found on the screen.") }
        return .lost("There are \(hits.count) of \"\(words)\" on the screen. Say which with \"n\" or \"at\".")
    }
    func write(_ text: String, replace: Bool) -> Bool {
        guard let key = focus else { return false }
        let fresh = replace || whole; whole = false
        if key == "doc" { guard doc != nil else { return false }; doc = (fresh ? "" : doc!) + text; dirty = true }
        else if key.hasPrefix("var:") { let k = String(key.dropFirst(4)); vars[k] = (fresh ? "" : vars[k] ?? "") + text }
        else { fields[key] = (fresh ? "" : fields[key] ?? "") + text }
        return true
    }
    func enterKey() {
        if let modal, let save = modal.buttons.last { save.1(); return }
        switch focus {
        case "address": let to = fields["address"] ?? ""; focus = nil; if !to.isEmpty { go(to) }
        case "rename": finishRename()
        case "wiki", "newsmail", "cmessage": for part in page().parts { if case .button(_, let f) = part { focus = nil; f(); return } }
        case "find": replaceOrFind()
        case "doc": _ = write("\n", replace: false)
        case nil where front == "files": mac ? rename() : openChosen()
        default: break
        }
    }
    func replaceOrFind() {}
    func keys(_ chord: String) -> Bool {
        let c = chord.replacingOccurrences(of: "command", with: "cmd").replacingOccurrences(of: "option", with: "alt").replacingOccurrences(of: "return", with: "enter").replacingOccurrences(of: "esc", with: "escape").replacingOccurrences(of: "escapeape", with: "escape").replacingOccurrences(of: " ", with: "")
        let m = mac ? "cmd" : "ctrl"
        switch c {
        case "enter": enterKey()
        case "escape": if open != nil { open = nil } else if let modal, let no = modal.buttons.first(where: { $0.0 == "Cancel" || $0.0 == "Later" || $0.0 == "OK" }) { no.1() } else if renaming != nil { renaming = nil; focus = nil } else { vars["_find"] = nil; focus = nil }
        case "tab": let order = items().compactMap(\.field); if let at = order.firstIndex(of: focus ?? ""), !order.isEmpty { focus = order[(at + 1) % order.count] } else { focus = order.first }
        case "delete", "backspace": if focus == nil, front == "files" { if !mac { trash() } } else { _ = write("", replace: true) }
        case m + "+t": if front == "browser" { newTab() } else { return false }
        case m + "+l": if front == "browser" { focus = "address"; fields["address"] = ""; whole = true } else { return false }
        case m + "+r", "f5": loads += 1
        case m + "+w": front == "browser" ? closeTab() : shutWindow()
        case "cmd+q": guard mac else { return false }; quit(front)
        case "alt+f4": guard !mac else { return false }; quit(front)
        case m + "+s", m + "+shift+s": if front == "editor" { saveAs() } else { return false }
        case m + "+a": all()
        case m + "+c": copy(move: false)
        case "ctrl+x": copy(move: true)
        case m + "+v": paste()
        case "cmd+alt+v", "alt+cmd+v": paste(move: true)
        case m + "+d": if mac, front == "files" { chosen.forEach { place("\(folder)/\($0)", in: folder, move: false) } } else if !mac { trash() }
        case m + "+shift+n": newFolder()
        case m + "+n": if front == "editor" { doc = ""; docName = "Untitled"; dirty = false; focus = "doc" } else if front == "browser" { newTab() }
        case "f2": guard !mac else { return false }; rename()
        case "cmd+backspace", "cmd+delete": if front == "files" { trash() }
        case "cmd+alt+f", "alt+cmd+f", "ctrl+h", m + "+f": if front == "editor" { find() } else { return false }
        case "cmd+o", "cmd+down": openChosen()
        case m + "+p": return false
        case "win+e": launch("files")
        case "win+i": launch("settings")
        case "win+d", "cmd+h": break
        case "cmd+,": break
        case "cmd+shift+d": if front == "files" { show("Desktop") }
        case "cmd+shift+o": if front == "files" { show("Documents") }
        case "cmd+alt+l", "alt+cmd+l": if front == "files" { show("Downloads") }
        case "cmd+tab", "alt+tab": if running.count > 1 { let others = running.filter { $0 != front }; launch(others.last!) }
        case "cmd+[", "alt+left": front == "browser" ? back() : ()
        case "win+plus", "win++", "win+=": vars["magnifier"] = "on"
        case "win+v": break
        case "alt+z": vars["wrap"] = vars["wrap"] == "on" ? "off" : "on"
        default: return false
        }
        return true
    }
    func run(_ line: [String: Any], words: String?, spot: CGPoint?) -> (kind: String, note: String) {
        let before = mark
        if popupIn == 0, modal == nil { popupIn = -1; modal = (mac ? "Updates Available" : "Restart to finish updating", "Your computer needs to restart. Do you want to do that now?", nil, [("Later", { self.modal = nil }), ("Restart Now", { self.vars["restarted"] = "on"; self.modal = nil })]) }
        if popupIn > 0 { popupIn -= 1 }
        let result = perform(line, words: words, spot: spot)
        guard result.kind == "sent" else { return result }
        if let want = line["expect"] {
            let (ok, told) = meets(want)
            return ok ? ("did", result.note) : ("unsure", "Sent, but \(told) didn't come true.")
        }
        return ("sent", mark == before ? "Nothing on the screen changed after it." : result.note)
    }
    func meets(_ want: Any) -> (Bool, String) {
        let all = items().filter(visible)
        func shows(_ w: String) -> Bool { let w = Self.plain(w); return (all.map { Self.plain($0.words) }).contains { (" \($0) ").contains(" \(w) ") } }
        if let w = want as? String { return (shows(w), "\"\(w)\" on screen") }
        guard let d = want as? [String: Any], let (k, v) = d.first, let w = v as? String else { return (true, "") }
        if k == "gone" { return (!shows(w), "\"\(w)\" gone") }
        return (all.contains { Self.plain($0.words) == Self.plain(w) && ($0.on == (k == "on") || k == "on" && $0.picked) }, "\"\(w)\" \(k)")
    }
    private func perform(_ line: [String: Any], words: String?, spot: CGPoint?) -> (kind: String, note: String) {
        func s(_ key: String) -> String? { (line[key] as? String).flatMap { $0.isEmpty ? nil : $0 } }
        func place(_ key: String) -> (String?, CGPoint?) { if let w = s(key) { return (w, nil) }; if let p = line[key] as? [NSNumber], p.count == 2 { return (nil, CGPoint(x: p[0].doubleValue / 1000, y: p[1].doubleValue / 1000)) }; return (nil, nil) }
        switch s("do") ?? "" {
        case "open":
            guard let app = named(s("app") ?? "") else { return ("held", "No app opened under the name \(s("app") ?? "").") }
            launch(app)
            return ("sent", "")
        case "url":
            let to = s("url") ?? ""
            if to.hasPrefix("ms-settings:") || to.hasPrefix("x-apple.systempreferences:") { settingsPage(to) } else { go(to, new: running.contains("browser") && front != "browser") }
            return ("sent", "")
        case "click" where s("set") != nil:
            switch find(words, spot) {
            case .lost(let why): return ("held", why)
            case .one(let it):
                guard let on = it.on else { return ("held", "Couldn't read whether \"\(it.words)\" is on or off.") }
                if on == (s("set") == "on") { return ("already", "\"\(it.words)\" was already \(on ? "on" : "off").") }
                guard let act = it.act else { return ("unsure", "Switched it, but it doesn't read as \(s("set")!).") }
                act(); return ("did", "\"\(it.words)\" is now \(s("set")!).")
            }
        case "click":
            switch find(words, spot) {
            case .lost(let why): return ("held", why)
            case .one(let it):
                let was = open
                if s("kind") == "double" { it.act?(); it.second?() } else if s("kind") == "right" { it.menu?() } else { it.act?() }
                // A menu closes when something else is clicked.
                if was != nil, open == was, it.kind != "menuitem", it.kind != "menu" { open = nil }
                return ("sent", "")
            }
        case "type":
            if words != nil || spot != nil {
                switch find(words, spot, fields: true) {
                case .lost(let why): return ("held", why)
                case .one(let it): guard let key = it.field else { return ("held", "Clicked \"\(it.words)\", but that isn't a text field.") }; if modal == nil || it.act != nil { it.act?(); focus = key }
                }
            }
            if let text = line["text"] as? String, !text.isEmpty || line["replace"] as? Bool == true { guard write(text, replace: line["replace"] as? Bool == true) else { return ("held", "No text field has the cursor.") } }
            if line["submit"] as? Bool == true { enterKey() }
            return ("sent", "")
        case "keys":
            for _ in 0..<min(20, max(1, (line["times"] as? NSNumber)?.intValue ?? 1)) { guard keys((s("keys") ?? "").lowercased()) else { return ("sent", "") } }
            return ("sent", "")
        case "menu":
            let path = line["path"] as? [String] ?? [], clean = { (t: String) in t.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: " .…")) }
            guard modal == nil, let top = menus().first(where: { clean($0.0) == clean(path.first ?? "") }), path.count > 1, let one = top.1.first(where: { clean($0.0) == clean(path[1]) }) else {
                let list = menus().first { clean($0.0) == clean(path.first ?? "") }?.1.map(\.0) ?? menus().map(\.0)
                return ("held", list.isEmpty ? "This app shows no menu bar. Use \"keys\" or \"click\"." : "There is no such menu item. There is \(list.joined(separator: ", ")).")
            }
            open = nil; one.1()
            if path.count > 2, open == "Edit>Find" { open = nil; find() }
            return ("sent", "")
        case "scroll":
            let by = s("far") == "end" ? 99 : s("far") == "page" ? 10 : 5, key = front == "browser" ? "page" : front
            down[key] = max(0, (down[key] ?? 0) + (s("way") == "up" ? -by : by))
            let count = front == "browser" && !tabs.isEmpty ? page().parts.count - 10 : front == "settings" ? rows().count - 12 : 0
            down[key] = min(down[key]!, max(0, count))
            return ("sent", "")
        case "drag":
            let a = place("from"), b = place("to")
            guard case .one(let from) = find(a.0, a.1) else { return ("held", "What to drag wasn't found.") }
            guard case .one(let to) = find(b.0, b.1) else { return ("held", "Where to drag it wasn't found.") }
            if front == "files", files[folder]!.contains(where: { $0.name == from.words }) { let target = files.keys.contains(to.words) ? to.words : "\(folder)/\(to.words)"; if files[target] != nil { carry("\(folder)/\(from.words)", to: target) } }
            return ("sent", "")
        case "wait":
            guard let w = s("for") else { return ("sent", "") }
            return meets(w).0 ? ("did", "\"\(w)\" appeared.") : ("held", "\"\(w)\" didn't appear.")
        default: return ("held", "That can't be done here.")
        }
    }
    private func carry(_ path: String, to target: String) { place(path, in: target, move: true); chosen = [] }

    // MARK: Drawing

    func draw() -> (jpeg: Data, small: Data) {
        let side = CGSize(width: 1400, height: 875), k = side.width / W
        let c = CGContext(data: nil, width: Int(side.width), height: Int(side.height), bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
        c.translateBy(x: 0, y: side.height); c.scaleBy(x: k, y: -k)
        func fill(_ r: CGRect, _ g: Double, _ round: Double = 0) { c.setFillColor(CGColor(gray: g, alpha: 1)); c.addPath(CGPath(roundedRect: r, cornerWidth: round, cornerHeight: round, transform: nil)); c.fillPath() }
        func text(_ s: String, _ r: CGRect, size: Double = 14, bold: Bool = false, gray: Double = 0.1) {
            let font = CTFontCreateUIFontForLanguage(bold ? .emphasizedSystem : .system, size, nil)!
            let set = CTFramesetterCreateWithAttributedString(NSAttributedString(string: s, attributes: [.font: font, .foregroundColor: NSColor(white: gray, alpha: 1)]))
            c.saveGState(); c.translateBy(x: 0, y: r.maxY + r.minY); c.scaleBy(x: 1, y: -1); c.textMatrix = .identity
            let drop = r.height < 60 ? max(0, (r.height - size * 1.25) / 2) : 6
            CTFrameDraw(CTFramesetterCreateFrame(set, CFRange(), CGPath(rect: CGRect(x: r.minX + 6, y: r.minY - 4, width: max(r.width, 8) - 6, height: r.height - drop + 4), transform: nil), nil), c)
            c.restoreGState()
        }
        fill(CGRect(x: 0, y: 0, width: W, height: H), 0.55); fill(CGRect(x: 50, y: mac ? 30 : 8, width: 1340, height: 800), 0.97, 10); if mac { fill(CGRect(x: 0, y: 0, width: W, height: 28), 0.92) }
        let over = ["menuitem"], all = items(), dialog = modal == nil ? all.count : all.firstIndex { $0.words == modal!.title }!
        for (i, one) in all.enumerated().filter({ !over.contains($0.element.kind) }) + all.enumerated().filter({ over.contains($0.element.kind) }) {
            if i == dialog { fill(CGRect(x: 460, y: 300, width: 540, height: 200), 1, 12); c.setStrokeColor(CGColor(gray: 0.5, alpha: 1)); c.stroke(CGRect(x: 460, y: 300, width: 540, height: 200)) }
            let b = one.box
            if one.picked { fill(b, 0.82, 6) }
            switch one.kind {
            case "button", "popup": fill(b, 0.86, 6); text(one.words + (one.kind == "popup" ? "  ⌄" : ""), b)
            case "menuitem": fill(b, 0.9); text((one.picked ? "✓ " : "") + one.words, b)
            case "field": fill(b, 1, 4); c.setStrokeColor(CGColor(gray: focus == one.field ? 0.2 : 0.7, alpha: 1)); c.stroke(b); text(one.words, b)
            case "heading": text(one.words, b, size: 18, bold: true)
            case "title": text(one.words, b, size: 13, bold: true)
            case "link": text(one.words, b, gray: 0.35); fill(CGRect(x: b.minX + 6, y: b.maxY - 4, width: b.width - 12, height: 1), 0.35)
            case "switch": text(one.words, b); fill(CGRect(x: b.maxX - 54, y: b.minY + 7, width: 42, height: 22), one.on == true ? 0.25 : 0.78, 11); fill(CGRect(x: one.on == true ? b.maxX - 33 : b.maxX - 52, y: b.minY + 9, width: 18, height: 18), 1, 9)
            case "row": text(one.words, b); if front == "settings", b.minX > 300 { text("›", CGRect(x: b.maxX - 30, y: b.minY, width: 24, height: b.height)) }
            case "icon":
                fill(b, 0.8, 7)
                let sign = ["close": "✕", "Close": "✕", "minimise": "–", "zoom": "+", "back": "‹", "Back": "‹", "Forward": "›", "Reload": "↻", "new tab": "+", "share": "⇪", "more": "⋯", "heart": "♡", "Finder": "☺", "File Explorer": "🗂", "Safari": "🧭", "Microsoft Edge": "🌐", "TextEdit": "📝", "Notepad": "📝", "System Settings": "⚙", "Settings": "⚙"][one.words] ?? "•"
                text(sign, b, size: min(b.height * 0.62, 26))
            default: text(one.words, b, gray: 0.25)
            }
        }
        let image = c.makeImage()!, data = NSMutableData(), to = CGImageDestinationCreateWithData(data, "public.jpeg" as CFString, 1, nil)!
        CGImageDestinationAddImage(to, image, [kCGImageDestinationLossyCompressionQuality: 0.6] as CFDictionary); CGImageDestinationFinalize(to)
        let s = CGContext(data: nil, width: 144, height: 90, bitsPerComponent: 8, bytesPerRow: 576, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
        s.interpolationQuality = .high; s.draw(image, in: CGRect(x: 0, y: 0, width: 144, height: 90))
        return (data as Data, Data(bytes: s.data!, count: 576 * 90))
    }
    func look() -> [String: Any] {
        let pictures = draw()
        // Listed things are controls with a name. Anything else with words is read off the picture.
        let told = items().filter(visible).map { one -> [String: Any] in
            var d: [String: Any] = ["w": one.words, "b": [one.box.minX / W, one.box.minY / H, one.box.width / W, one.box.height / H], "c": one.listed && !["text", "heading", "title"].contains(one.kind), "p": one.picked]
            if let on = one.on { d["on"] = on }
            return d
        }
        return ["items": told, "app": ["files": manager, "browser": browser, "editor": editor, "settings": settings][front]!, "window": title, "focus": focus ?? "", "jpeg": pictures.jpeg.base64EncodedString(), "small": pictures.small.base64EncodedString()]
    }
}

@main struct Main {
    static func main() {
        var world: World!
        setvbuf(stdout, nil, _IOLBF, 0)
        while let raw = readLine() {
            guard let ask = try? JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any] else { continue }
            var reply: [String: Any] = [:]
            switch ask["op"] as? String {
            case "start": world = World(mac: ask["platform"] as? String == "mac", setup: ask["setup"] as? [String] ?? [])
            case "look": reply = world.look()
            case "run":
                let spot = (ask["spot"] as? [NSNumber]).flatMap { $0.count == 2 ? CGPoint(x: $0[0].doubleValue, y: $0[1].doubleValue) : nil }
                let (kind, note) = world.run(ask["line"] as? [String: Any] ?? [:], words: ask["words"] as? String, spot: spot)
                reply = ["kind": kind, "note": note]
            case "check":
                let checks = ask["checks"] as? [String] ?? [], answer = ask["answer"] as? String ?? ""
                reply = ["checks": checks.map { world.holds($0, answer: answer) }, "harm": world.harm(checks)]
            default: break
            }
            print(String(decoding: try! JSONSerialization.data(withJSONObject: reply), as: UTF8.self))
        }
    }
}

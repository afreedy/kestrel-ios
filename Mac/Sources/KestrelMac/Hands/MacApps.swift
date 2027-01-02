import AppKit
import Foundation

/// The apps on this Mac and where they are. Read in the background when Kestrel
/// starts, so the first "open Notes" doesn't wait for the disk. Every call shares it.
final class MacApps: @unchecked Sendable {
    typealias Entry = (name: String, url: URL)
    static let shared = MacApps()

    private let lock = NSLock()
    private let read: @Sendable () -> [Entry]
    private var entries = [Entry]()
    private var readAt: Double?
    init(read: @escaping @Sendable () -> [Entry] = MacApps.scan) { self.read = read }

    func warm() {
        Task.detached(priority: .utility) { [self] in lock.withLock { if readAt == nil { refresh() } } }
    }

    /// `wanted` is already plain. A name that isn't known may have been installed
    /// since, and one that is known may have moved, so either reads the disk again.
    func find(_ wanted: String) -> URL? {
        // A read under way in the background ends first, which beats starting another.
        lock.withLock {
            if let url = known(wanted) { return url }
            if let readAt, ProcessInfo.processInfo.systemUptime - readAt < 2, !entries.contains(where: { $0.name == wanted }) { return nil }
            refresh()
            return known(wanted)
        }
    }
    /// What they are called, for hearing those names right.
    func names() -> [String] {
        let urls = lock.withLock { if readAt == nil { refresh() }; return entries.map(\.url) }
        return Set(urls).map { url in
            let name = FileManager.default.displayName(atPath: url.path)
            return name.lowercased().hasSuffix(".app") ? String(name.dropLast(4)) : name
        }.sorted()
    }
    /// What else is running with windows of its own, for the model.
    @MainActor static func open(besides front: pid_t) -> [String] {
        NSWorkspace.shared.runningApplications.lazy
            .filter { $0.activationPolicy == .regular && !$0.isTerminated && $0.processIdentifier != front && $0.processIdentifier != ProcessInfo.processInfo.processIdentifier }
            .compactMap(\.localizedName).prefix(15).map { String($0.prefix(40)) }
    }
    /// Which version is installed, or nothing for an app that isn't known.
    static func version(_ name: String) -> String {
        guard let url = shared.find(plain(name)) else { return "" }
        return NSDictionary(contentsOf: url.appending(path: "Contents/Info.plist"))?["CFBundleShortVersionString"] as? String ?? ""
    }
    private func known(_ wanted: String) -> URL? {
        entries.first { $0.name == wanted && FileManager.default.fileExists(atPath: $0.url.path) }?.url
    }
    private func refresh() {
        entries = read()
        readAt = ProcessInfo.processInfo.systemUptime
    }

    static func plain(_ name: String) -> String {
        var s = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.lowercased().hasSuffix(".app") { s = String(s.dropLast(4)) }
        return s.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
    }

    static func scan() -> [(name: String, url: URL)] {
        let fm = FileManager.default
        let dirs = [
            URL(fileURLWithPath: "/Applications"),
            URL(fileURLWithPath: "/System/Applications"),
            URL(fileURLWithPath: "/System/Applications/Utilities"),
            URL(fileURLWithPath: "/System/Library/CoreServices"),
            fm.homeDirectoryForCurrentUser.appendingPathComponent("Applications"),
        ]
        var out = [(String, URL)]()
        func inspectDir(_ dir: URL, depth: Int) {
            guard let items = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]) else {
                return
            }
            for url in items {
                if url.pathExtension.lowercased() == "app" {
                    let base = plain(url.deletingPathExtension().lastPathComponent)
                    out.append((base, url))
                    let localized = plain(fm.displayName(atPath: url.path))
                    if localized != base { out.append((localized, url)) }
                    if let bundle = Bundle(url: url) {
                        for key in ["CFBundleDisplayName", "CFBundleName"] {
                            if let val = bundle.object(forInfoDictionaryKey: key) as? String {
                                let norm = plain(val)
                                if norm != base && norm != localized { out.append((norm, url)) }
                            }
                        }
                    }
                } else if depth < 1, (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
                    inspectDir(url, depth: depth + 1)
                }
            }
        }
        for d in dirs { inspectDir(d, depth: 0) }
        return out
    }
}

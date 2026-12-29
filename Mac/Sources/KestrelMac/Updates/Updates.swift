import AppKit
import Observation

/// Keeps Kestrel up to date. It looks for a new release a few times a day, gets it, and
/// starts again with it once nobody is using Kestrel, or when the owner says so.
@MainActor
@Observable
final class Updates {
    enum State: Equatable {
        case resting, checking, newest
        /// There is a new one, and the owner decides about getting it.
        case offered(NewRelease)
        case getting(String, Double)
        case ready(String)
        case stuck(String)
    }
    static let shared = Updates()
    static let key = "updatesItself"

    private(set) var state = State.resting
    var automatic: Bool {
        didSet {
            UserDefaults.standard.set(automatic, forKey: Self.key)
            if automatic { Task { await check() } }
        }
    }
    /// Only public copies update themselves. One built from source stays as it was built.
    let possible: Bool
    /// Whether Kestrel is in use: a call, an open window, or a phone planning through this Mac.
    @ObservationIgnored var inUse: () async -> Bool = { false }
    @ObservationIgnored private let feed: URL
    @ObservationIgnored private var fresh: URL?
    @ObservationIgnored private var working = false
    /// GitHub couldn't be reached, so it tries again sooner.
    @ObservationIgnored private var offline = false
    @ObservationIgnored private var round: Task<Void, Never>?

    private init() {
        let info = Bundle.main.infoDictionary
        possible = info?["KestrelUpdates"] as? Bool == true
        automatic = UserDefaults.standard.object(forKey: Self.key) as? Bool ?? true
        // For trying an update out before it is released. It has to be signed all the same.
        feed = ProcessInfo.processInfo.environment["KESTREL_UPDATES"].flatMap(URL.init(string:)) ?? NewRelease.feed
    }
    static var tried: Bool { ProcessInfo.processInfo.environment["KESTREL_UPDATES"] != nil }

    func start() {
        guard possible, round == nil else { return }
        round = Task { [weak self] in
            // Not in the way of the start.
            try? await Task.sleep(for: .seconds(Self.tried ? 2 : 20))
            var looked = ContinuousClock.now - .seconds(86_400)
            while let self, !Task.isCancelled {
                if self.automatic, self.fresh == nil, ContinuousClock.now - looked > .seconds(self.offline ? 900 : 6 * 3600) {
                    looked = .now
                    await self.check()
                }
                if self.automatic, self.fresh != nil, Self.away > (Self.tried ? 0 : 300), await !self.inUse() { self.restart() }
                try? await Task.sleep(for: .seconds(60))
            }
        }
    }
    /// Seconds since the owner last touched the keyboard, mouse or trackpad.
    private static var away: Double { CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!) }

    /// Looks for a new release, and gets it if updates are automatic.
    func check() async {
        guard possible, !working, fresh == nil else { return }
        working = true
        defer { working = false }
        state = .checking
        let data = try? await NewRelease.fetch(feed)
        offline = data == nil
        guard let data else { state = .stuck("Couldn’t look for updates. Check the internet connection."); return }
        guard let new = NewRelease.read(data) else { state = .stuck("The update didn’t come from Kestrel, so it wasn’t used."); return }
        guard new.build > NewRelease.own, new.mac != nil else { state = .newest; return }
        if automatic { await get(new) } else { state = .offered(new) }
    }
    /// Gets the one that was offered and starts it.
    func take(_ new: NewRelease) async {
        guard !working else { return }
        working = true
        await get(new)
        working = false
        if fresh != nil { restart(asked: true) }
    }
    private func get(_ new: NewRelease) async {
        guard let file = new.mac else { return }
        if let trouble = MacUpdate.trouble() { state = .stuck(trouble); return }
        state = .getting(new.version, 0)
        do {
            let image = try await MacUpdate.download(file) { share in
                Task { @MainActor [weak self] in if case .getting = self?.state { self?.state = .getting(new.version, share) } }
            }
            fresh = try await Task.detached(priority: .utility) { try MacUpdate.unpack(image, build: new.build) }.value
            state = .ready(new.version)
        } catch {
            let why = switch error as? MacUpdate.Fault {
            case .damaged: "The download was damaged. Try again."
            case .foreign: "The update didn’t come from Kestrel, so it wasn’t used."
            default: "The update couldn’t be downloaded. Try again."
            }
            state = .stuck(why)
        }
    }

    /// Puts the new app in place of this one and opens it.
    func restart(asked: Bool = false) {
        guard place() else { return }
        MacUpdate.reopen((Self.tried ? CommandLine.arguments.dropFirst().filter { $0 != "--settings" && $0 != "--idle" } : []) + [asked ? "--settings" : "--idle"])
        NSApp.terminate(nil)
    }
    /// Kestrel is closing anyway, so the next start is the new one.
    func leave() { if automatic { _ = place() } }
    private func place() -> Bool {
        guard let new = fresh else { return false }
        fresh = nil
        do { try MacUpdate.swap(new); return true } catch {
            state = .stuck("macOS didn’t let Kestrel replace itself. Download the new version and drag it to Applications.")
            return false
        }
    }
}

import Foundation
import os

/// Streams plans from the owner's local Claude Code, Codex, or Antigravity via Bridge/mac.mjs.
protocol MacBrainServing: AnyObject, Sendable {
    func warm(rules: String) async
    func ask(_ turn: ModelTurn) -> AsyncThrowingStream<String, Error>
    func memory(_ ask: SharedMemory.Ask) async throws -> SharedMemory.Reply
    func sendHandoff(_ handoff: TaskHandoff) async throws -> HandoffResponse
    /// The owner may be about to move the task to this device.
    func prepareHandoff(to target: TaskHandoff.Target)
    func models() async -> [ModelChoice]
    func explain(_ error: Error) -> String
    func close()
}

extension MacBrainServing {
    func prepareHandoff(to target: TaskHandoff.Target) {}
    func sendHandoff(_ handoff: TaskHandoff) async throws -> HandoffResponse {
        HandoffResponse(ok: false, reason: "unavailable", id: handoff.id)
    }
}

/// Faults raised before the bridge protocol itself is reached.
enum MacBrainFault: Error, Equatable, Sendable {
    case noNode
    case noBridge
    case noKey
    case startFailed
}

enum MacMemoryFault: Error {
    case off
}

enum MacHandoffFault: Error {
    case off
}

/// Talks to the local bridge using the sealed MacLink channel.
/// Starts `node Bridge/mac.mjs --app` only when nothing answers on the port, and
/// stops only a child process that this instance started. The app keeps that child
/// for a while after a call, so the next one doesn't start it and sign in again.
final class MacBrain: MacBrainServing, @unchecked Sendable {
    static let defaultModel = "claude:sonnet"
    static let defaultEffort = "low"
    static let defaultFast = false
    static let defaultPort: UInt16 = 8765

    private static let log = Logger(subsystem: "KestrelMac", category: "brain")

    private let defaults: UserDefaults
    private let port: UInt16
    private var ownedPort: UInt16?
    private let keyFile: URL
    private let bridgeScriptOverride: URL?
    private let nodeOverride: URL?
    private let hostMemory: Bool
    private let idleLife: Double
    private let mobileWake: any MobileWaking

    private let lock = NSLock()
    private var sessionID = UUID().uuidString
    private var child: Process?
    /// The child's input. It ends when this app does, however that happens, and the bridge with it.
    private var lifeline: Pipe?
    /// One told to stop, which still answers for a moment.
    private var leaving: Process?
    private var ensureTask: Task<MacPair, Error>?
    private var closed = false
    /// Ends the kept bridge once nothing has used it for `idleLife`.
    private var idle: (id: UUID, task: Task<Void, Never>)?
    private var handoffWatchTask: Task<Void, Never>?
    private var canAcceptHandoffHandler: (@MainActor (TaskHandoff) -> HandoffDecision)?
    private var onClaimedHandoffHandler: (@MainActor (TaskHandoff) -> Void)?

    enum HandoffDecision: Equatable, Sendable {
        case accept(target: String)
        case reject(reason: String)
    }

    init(
        defaults: UserDefaults = .standard,
        port: UInt16 = MacBrain.defaultPort,
        keyFile: URL? = nil,
        bridgeScript: URL? = nil,
        nodePath: URL? = nil,
        hostMemory: Bool = false,
        idleLife: Double = 600,
        mobileWake: any MobileWaking = NoopMobileWake()
    ) {
        self.defaults = defaults
        self.port = port
        self.keyFile = keyFile ?? FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Mobile Dive/bridge.json")
        self.bridgeScriptOverride = bridgeScript
        self.nodeOverride = nodePath
        self.hostMemory = hostMemory
        self.idleLife = idleLife
        self.mobileWake = mobileWake
    }

    deinit {
        idle?.task.cancel()
        handoffWatchTask?.cancel()
        stopOwnedChild()
    }

    var model: String {
        let raw = defaults.string(forKey: "model")?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return raw.isEmpty ? Self.defaultModel : raw
    }

    var effort: String? {
        guard let raw = defaults.string(forKey: "effort")?.trimmingCharacters(in: .whitespacesAndNewlines) else {
            return Self.defaultEffort
        }
        return raw.isEmpty || raw == "default" ? nil : raw
    }

    var fast: Bool {
        defaults.object(forKey: "fast") as? Bool ?? Self.defaultFast
    }

    /// Exposed for tests/diagnostics: true only when this instance spawned and owns the running bridge child.
    var ownsChildProcess: Bool { lock.withLock { child?.isRunning ?? false } }

    /// As if it crashed.
    func killChildForTest() { lock.withLock { child?.processIdentifier }.map { _ = kill($0, SIGKILL) } }

    /// Starts a fresh per-call session id so a new call doesn't inherit a prior call's thread.
    func resetSession() {
        lock.withLock {
            sessionID = UUID().uuidString
            closed = false
            idle?.task.cancel()
            idle = nil
        }
    }

    func warm(rules: String) async {
        do {
            let pair = try await ensureBridge()
            await MacLink.warm(pair, model: model, effort: effort, fast: fast, rules: rules)
        } catch {
            Self.log.notice("warm skipped: \(self.faultCode(error), privacy: .public)")
        }
    }

    func ask(_ turn: ModelTurn) -> AsyncThrowingStream<String, Error> {
        let session = turn.session ?? lock.withLock { sessionID }
        let stamped = ModelTurn(rules: turn.rules, messages: turn.messages, session: session, harder: turn.harder)
        let chosenModel = model
        let chosenEffort = effort
        let chosenFast = fast
        return AsyncThrowingStream { feed in
            let task = Task { [weak self] in
                guard let self else { feed.finish(); return }
                do {
                    let pair = try await self.ensureBridge()
                    let answers = MacLink.ask(pair, kind: "plan", stamped, model: chosenModel, effort: chosenEffort, fast: chosenFast)
                    var gotText = false
                    for try await answer in answers {
                        if case .text(let text) = answer {
                            gotText = true
                            feed.yield(text)
                        }
                    }
                    guard gotText else { throw ProviderFault(kind: .service, code: "empty") }
                    feed.finish()
                } catch {
                    feed.finish(throwing: error)
                }
            }
            feed.onTermination = { _ in task.cancel() }
        }
    }

    func memory(_ ask: SharedMemory.Ask) async throws -> SharedMemory.Reply {
        try await SharedMemory.ask(ask, through: ensureBridge())
    }

    /// Sends what was learned here to the main copy, which this Mac keeps, and brings back the rest.
    func skills(_ words: String) async throws -> String {
        let turn = ModelTurn(rules: "", messages: [.init(owner: true, words)])
        for try await answer in MacLink.ask(try await ensureBridge(), kind: "skills", turn, model: "", effort: nil) { if case .text(let json) = answer { return json } }
        throw ProviderFault(kind: .service, code: "skills")
    }
    /// What was learned here, for Settings.
    @MainActor var desk: SkillDesk?
    private var skillSetting: URL { keyFile.deletingLastPathComponent().appendingPathComponent("skill-sync") }
    /// On unless it was turned off. The bridge reads the same file.
    var skillSyncEnabled: Bool { (try? String(contentsOf: skillSetting, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines) != "off" }
    func setSkillSync(_ enabled: Bool) throws {
        try FileManager.default.createDirectory(at: skillSetting.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data((enabled ? "on" : "off").utf8).write(to: skillSetting, options: .atomic)
    }

    private var memorySetting: URL {
        keyFile.deletingLastPathComponent().appendingPathComponent("shared-memory")
    }

    var sharedMemoryEnabled: Bool {
        (try? String(contentsOf: memorySetting, encoding: .utf8)) == "on"
    }

    func setSharedMemory(_ enabled: Bool) async throws {
        if !enabled {
            try Data("off".utf8).write(to: memorySetting, options: .atomic)
            return
        }
        lock.withLock { closed = false }
        try Data("on".utf8).write(to: memorySetting, options: .atomic)
        do {
            guard try await memory(.init()).on else { throw MacMemoryFault.off }
        } catch {
            try Data("off".utf8).write(to: memorySetting, options: .atomic)
            throw error
        }
    }

    private var phonesSetting: URL {
        keyFile.deletingLastPathComponent().appendingPathComponent("phones")
    }

    /// Whether iPhones and iPads may plan through this Mac. The bridge then runs as long as the app does.
    var phonesEnabled: Bool {
        (try? String(contentsOf: phonesSetting, encoding: .utf8)) == "on"
    }

    func setPhones(_ enabled: Bool) async throws {
        // Shared memory can keep the bridge running. Nobody needs the internet address then.
        if !enabled, phonesEnabled { _ = try? await away(false) }
        try Data((enabled ? "on" : "off").utf8).write(to: phonesSetting, options: .atomic)
        guard enabled else {
            if !stays { rest() }
            return
        }
        lock.withLock { closed = false }
        do { _ = try await ensureBridge() } catch {
            try Data("off".utf8).write(to: phonesSetting, options: .atomic)
            throw error
        }
    }

    private var handoffSetting: URL {
        keyFile.deletingLastPathComponent().appendingPathComponent("handoff")
    }

    /// Whether tasks may move between this Mac and paired iPhones or iPads. Off by default.
    var handoffEnabled: Bool {
        (try? String(contentsOf: handoffSetting, encoding: .utf8))?
            .trimmingCharacters(in: .whitespacesAndNewlines) == "on"
    }

    func setHandoff(_ enabled: Bool) async throws {
        let folder = handoffSetting.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        if !enabled {
            try Data("off".utf8).write(to: handoffSetting, options: .atomic)
            stopHandoffWatcher()
            if !stays { rest() }
            return
        }
        lock.withLock { closed = false }
        try Data("on".utf8).write(to: handoffSetting, options: .atomic)
        do {
            let pair = try await ensureBridge()
            guard try await HandoffClient.status(through: pair).enabled else { throw MacHandoffFault.off }
            startHandoffWatcher()
            mobileWake.warm()
        } catch {
            try? Data("off".utf8).write(to: handoffSetting, options: .atomic)
            stopHandoffWatcher()
            throw error
        }
    }

    func setHandoffHandlers(
        canAccept: (@MainActor (TaskHandoff) -> HandoffDecision)?,
        onClaimed: (@MainActor (TaskHandoff) -> Void)?
    ) {
        lock.withLock {
            canAcceptHandoffHandler = canAccept
            onClaimedHandoffHandler = onClaimed
        }
    }

    func handoffStatus() async throws -> HandoffStatus {
        try await HandoffClient.status(through: ensureBridge())
    }

    func prepareHandoff(to target: TaskHandoff.Target) {
        guard handoffEnabled else { return }
        mobileWake.reach(target: target)
    }

    func sendHandoff(_ handoff: TaskHandoff) async throws -> HandoffResponse {
        guard handoffEnabled else { return HandoffResponse(ok: false, reason: "disabled", id: handoff.id) }
        let response = try await HandoffClient.send(handoff, through: ensureBridge())
        guard response.ok, handoff.target == .phone || handoff.target == .ipad else { return response }
        switch await mobileWake.wake(target: handoff.target, handoffID: handoff.id) {
        case .launched(let deviceName):
            return HandoffResponse(
                ok: true,
                status: "launched",
                target: deviceName ?? handoff.target.displayName,
                id: response.id ?? handoff.id
            )
        case .locked:
            return HandoffResponse(
                ok: true,
                status: "queued_locked",
                target: response.target ?? handoff.target.rawValue,
                id: response.id ?? handoff.id
            )
        case .unavailable:
            return response
        }
    }

    /// Something other than a call needs the bridge.
    private var stays: Bool { sharedMemoryEnabled || phonesEnabled || handoffEnabled }

    func startHost() async {
        guard stays else { return }
        do {
            _ = try await ensureBridge()
            if handoffEnabled {
                startHandoffWatcher()
                mobileWake.warm()
            }
        } catch {
            Self.log.notice("bridge host failed: \(self.faultCode(error), privacy: .public)")
        }
    }

    func startHandoffWatcher() {
        let task = Task { [weak self] in
            var backoff = 0.1
            while !Task.isCancelled {
                guard let self, self.handoffEnabled, !self.lock.withLock({ self.closed }) else { return }
                do {
                    let pair = try await self.ensureBridge()
                    for try await event in HandoffClient.watch(through: pair) {
                        guard !Task.isCancelled else { return }
                        if event.event == "ready" {
                            backoff = 0.1
                        } else if event.event == "incoming", let handoff = event.handoff {
                            Task { [weak self] in
                                await self?.handleIncomingHandoff(handoff, pair: pair)
                            }
                        } else if event.event == "active" {
                            // A phone is at work. Its task may come here next.
                            Task { [weak self] in await self?.warm(rules: MacPrompt.rules()) }
                        }
                    }
                } catch {
                    if Task.isCancelled { return }
                    Self.log.notice("handoff watch interrupted: \(self.faultCode(error), privacy: .public)")
                }
                guard !Task.isCancelled, self.handoffEnabled, !self.lock.withLock({ self.closed }) else { return }
                try? await Task.sleep(for: .seconds(backoff))
                backoff = min(backoff * 2, 5.0)
            }
        }
        let previous: Task<Void, Never>? = lock.withLock {
            let old = handoffWatchTask
            handoffWatchTask = task
            return old
        }
        previous?.cancel()
    }

    func stopHandoffWatcher() {
        let previous: Task<Void, Never>? = lock.withLock {
            let old = handoffWatchTask
            handoffWatchTask = nil
            return old
        }
        previous?.cancel()
    }

    private func handleIncomingHandoff(_ handoff: TaskHandoff, pair: MacPair) async {
        guard handoffEnabled else {
            _ = try? await HandoffClient.reply(id: handoff.id, accept: false, reason: "disabled", through: pair)
            return
        }
        let (canAccept, onClaimed) = lock.withLock { (canAcceptHandoffHandler, onClaimedHandoffHandler) }
        let decision: HandoffDecision = await MainActor.run {
            canAccept?(handoff) ?? .reject(reason: "unavailable")
        }
        switch decision {
        case .accept(let target):
            do {
                let confirmed = try await HandoffClient.reply(id: handoff.id, accept: true, target: target, through: pair)
                if confirmed.ok {
                    await MainActor.run { onClaimed?(handoff) }
                }
            } catch {
                Self.log.notice("handoff ack failed: \(self.faultCode(error), privacy: .public)")
            }
        case .reject(let reason):
            _ = try? await HandoffClient.reply(id: handoff.id, accept: false, reason: reason, through: pair)
        }
    }

    /// An iPhone or iPad with a key of its own.
    struct Device: Decodable, Identifiable, Equatable { let id, name: String }
    /// How a sign-in is going. `step` is installing, browser, done, noinstall or nosignin.
    struct SignIn: Decodable, Equatable, Sendable { var maker: String, step: String, url: String? }
    /// Whether paired devices reach this Mac from any network, and what the owner still has to do for it.
    struct Away: Decodable, Equatable {
        var on = false, state = "off"
        var url: String?, name: String?, fixed: Bool?
    }
    private struct Desk: Decodable { var link: String?; var devices: [Device]?; var away: Away?; var signin: SignIn?; var quiet: Double? }

    /// Only the app on this Mac may ask the bridge these.
    private func desk(_ kind: String, _ words: String = "") async throws -> Desk {
        lock.withLock { closed = false }
        let turn = ModelTurn(rules: "", messages: [.init(owner: true, words)])
        for try await answer in MacLink.ask(try await ensureBridge(), kind: kind, turn, model: "", effort: nil) {
            if case .text(let json) = answer { return try JSONDecoder().decode(Desk.self, from: Data(json.utf8)) }
        }
        throw ProviderFault(kind: .service, code: kind)
    }

    /// A link that pairs one device, once, within ten minutes. It works like a password until then.
    func pairingLink() async throws -> String {
        guard let link = try await desk("code").link else { throw ProviderFault(kind: .service, code: "code") }
        return link
    }
    /// Whether nobody has had anything planned through this Mac for ten minutes.
    func quiet() async -> Bool {
        guard stays else { return true }
        return (try? await desk("devices"))?.quiet ?? .infinity > 600
    }
    func devices() async throws -> [Device] { try await desk("devices").devices ?? [] }
    /// Starts signing in to `maker`, or says how that is going.
    func signIn(_ maker: String?) async throws -> SignIn? {
        try await desk("signin", maker.map { "{\"maker\":\"\($0)\"}" } ?? "").signin
    }
    func cancelSignIn() async throws { _ = try await desk("signin", "{\"cancel\":true}") }
    func signOut(_ account: MacAccount) async throws {
        _ = try await desk("signout", String(decoding: try JSONEncoder().encode(["maker": account.maker, "account": account.account]), as: UTF8.self))
    }
    /// A model from a service that is signed in, when the one in use isn't.
    func settle(on list: [MacAccount]) async {
        guard !list.isEmpty, !list.contains(where: { model.hasPrefix($0.maker + ":") }), let best = AccountDesk.usual(await models(), for: list) else { return }
        defaults.set(best, forKey: "model")
    }
    func away(_ enabled: Bool? = nil) async throws -> Away {
        guard let away = try await desk("away", enabled.map { $0 ? "on" : "off" } ?? "").away else { throw ProviderFault(kind: .service, code: "away") }
        return away
    }
    func remove(_ device: Device) async throws -> [Device] { try await desk("remove", device.id).devices ?? [] }

    /// Lists available models from the local bridge for the settings window.
    func models() async -> [ModelChoice] {
        if hostMemory { lock.withLock { closed = false } }
        do {
            let pair = try await ensureBridge()
            for try await answer in MacLink.ask(pair, kind: "models", nil, model: "", effort: nil) {
                if case .models(let list) = answer {
                    ModelChoice.keep(list, .mac)
                    return list
                }
            }
            return ModelChoice.known(.mac)
        } catch {
            Self.log.notice("models failed: \(self.faultCode(error), privacy: .public)")
            return ModelChoice.known(.mac)
        }
    }

    /// Every sign-in the bridge finds on this Mac. Empty when it can't say.
    func accounts() async -> [MacAccount]? {
        if hostMemory { lock.withLock { closed = false } }
        do {
            let pair = try await ensureBridge()
            for try await answer in MacLink.ask(pair, kind: "accounts", nil, model: "", effort: nil) {
                if case .accounts(let list) = answer { return list }
            }
        } catch {
            Self.log.notice("accounts failed: \(self.faultCode(error), privacy: .public)")
        }
        return nil
    }

    func close() {
        guard hostMemory else { shutdown(); return }
        MacLink.closeIdle()
        if !stays { rest() }
    }

    /// Counts down from now. Whatever uses the bridge before then starts it over,
    /// and a call stops it.
    private func rest() {
        let id = UUID(), life = idleLife
        let task = Task { [weak self] in
            try? await Task.sleep(for: .seconds(life))
            guard !Task.isCancelled, let self else { return }
            let over = self.lock.withLock { () -> Bool in
                guard self.idle?.id == id else { return false }
                self.idle = nil
                return true
            }
            if over, !self.stays { self.stopOwnedChild() }
        }
        lock.withLock {
            idle?.task.cancel()
            idle = (id, task)
        }
    }

    func shutdown() {
        let (pending, watcher) = lock.withLock { () -> (Task<MacPair, Error>?, Task<Void, Never>?) in
            closed = true
            idle?.task.cancel()
            idle = nil
            let t = ensureTask
            ensureTask = nil
            let w = handoffWatchTask
            handoffWatchTask = nil
            return (t, w)
        }
        watcher?.cancel()
        pending?.cancel()
        MacLink.closeIdle()
        stopOwnedChild()
    }

    /// One plain sentence for every bridge or provider failure. Never mentions keys or raw internals.
    func explain(_ error: Error) -> String {
        Self.explainFault(error)
    }

    static func explainFault(_ error: Error) -> String {
        if let local = error as? MacBrainFault {
            switch local {
            case .noNode: return "Part of Kestrel is missing. Download it again."
            case .noBridge: return "Kestrel couldn’t find the local bridge script."
            case .noKey: return "The local bridge key is missing or unreadable."
            case .startFailed: return "The local bridge couldn’t start on this Mac."
            }
        }
        if let fault = error as? ProviderFault {
            switch fault.kind {
            case .allowance: return "Your AI allowance has run out for now."
            case .key where fault.code == "mac-account": return "That AI account is signed out. Pick another in Settings or sign in again."
            case .key: return "The local bridge didn’t accept the key."
            case .model: return "That model isn’t available through the local bridge. Choose another one."
            case .busy: return "The AI service is busy right now. Try again in a moment."
            case .unreachable: return "Couldn’t reach the local bridge on this Mac."
            case .service where fault.code == "mac-slow": return "The model took too long to answer, so I stopped."
            case .request, .service: return "The model couldn’t plan that right now."
            }
        }
        return "Couldn’t reach the local bridge on this Mac."
    }

    // MARK: Bridge lifecycle

    /// Ensures a bridge is listening on `port` and returns a `MacPair` built from bridge.json.
    /// Single-flight so concurrent warm/ask calls never spawn two child processes.
    private func ensureBridge() async throws -> MacPair {
        if lock.withLock({ idle != nil }) { rest() }
        let task: Task<MacPair, Error> = lock.withLock {
            if let existing = ensureTask { return existing }
            let created = Task<MacPair, Error> { [weak self] in
                guard let self else { throw CancellationError() }
                defer { self.lock.withLock { self.ensureTask = nil } }
                return try await self.connectOrLaunch()
            }
            ensureTask = created
            return created
        }
        return try await task.value
    }

    private func connectOrLaunch() async throws -> MacPair {
        if let old = lock.withLock({ leaving }) {
            let limit = ProcessInfo.processInfo.systemUptime + 2
            while old.isRunning, ProcessInfo.processInfo.systemUptime < limit { try await Task.sleep(for: .milliseconds(20)) }
            lock.withLock { if leaving === old { leaving = nil } }
        }
        if let running = lock.withLock({ child?.isRunning == true ? ownedPort : nil }),
           await Self.portAnswers(running) {
            return try readPair(port: running)
        }
        var selected = port
        if await Self.portAnswers(port) {
            // A different assistant can own 8765. Check the bridge's sealed greeting
            // before reusing that listener. Explicit custom ports remain pinned.
            if port != Self.defaultPort { return try readPair(port: port) }
            if let pair = try? readPair(port: port), await Self.portAnswers(port, greeting: pair.greeting) {
                return pair
            }
            selected = 18765
            if await Self.portAnswers(selected) {
                guard let pair = try? readPair(port: selected),
                      await Self.portAnswers(selected, greeting: pair.greeting) else {
                    throw MacBrainFault.startFailed
                }
                return pair
            }
        }
        try Task.checkCancellation()
        try startOwnedBridge(port: selected)
        let deadline = ProcessInfo.processInfo.systemUptime + 6.0
        while ProcessInfo.processInfo.systemUptime < deadline {
            try Task.checkCancellation()
            if await Self.portAnswers(selected), let pair = try? readPair(port: selected) {
                return pair
            }
            let alive = lock.withLock { child?.isRunning ?? false }
            if !alive {
                stopOwnedChild()
                // Another bridge might have raced us onto the port.
                if let pair = try? readPair(port: selected), await Self.portAnswers(selected, greeting: pair.greeting) { return pair }
                throw MacBrainFault.startFailed
            }
            try await Task.sleep(for: .milliseconds(10))
        }
        stopOwnedChild()
        throw ProviderFault(kind: .unreachable, code: "mac")
    }

    private func readPair(port: UInt16) throws -> MacPair {
        guard let data = try? Data(contentsOf: keyFile),
              let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let rawKey = json["key"] as? String,
              let keyBytes = Data(base64URL: rawKey), keyBytes.count == 32 else {
            throw MacBrainFault.noKey
        }
        // Build MacPair from the standard loopback link without ever logging the key.
        let link = "mobiledive://mac?h=127.0.0.1&p=\(port)&k=\(rawKey)"
        do {
            return try MacPair(link)
        } catch {
            throw MacBrainFault.noKey
        }
    }

    private func startOwnedBridge(port: UInt16) throws {
        guard !lock.withLock({ closed }) else { throw CancellationError() }
        guard let script = bridgeScriptOverride ?? Self.findBridgeScript() else {
            throw MacBrainFault.noBridge
        }
        guard let node = nodeOverride ?? Self.findNode(),
              FileManager.default.isExecutableFile(atPath: node.path) else {
            throw MacBrainFault.noNode
        }
        let process = Process()
        process.executableURL = node
        // Pictures pass through it. These keep it from holding on to old ones.
        process.arguments = ["--max-semi-space-size=1", "--optimize-for-size", script.path, "--app"]
        process.currentDirectoryURL = script.deletingLastPathComponent().deletingLastPathComponent()
        var env = ProcessInfo.processInfo.environment
        env["PORT"] = String(port)
        env["KESTREL_BRIDGE_FOLDER"] = keyFile.deletingLastPathComponent().path
        // The shell can take most of a second to say where Claude Code and the others are. Phones and
        // shared memory don't need them, so the bridge starts without it and is told as soon as it's known.
        let known = Self.shellAnswered.withLock { $0 }
        env["PATH"] = Self.searchPath(node: node, shell: known ?? "")
        env["KESTREL_PATH"] = known == nil ? "later" : nil
        // Only what the owner signed in to in Kestrel, never what else is on this Mac.
        if env["KESTREL_ACCOUNTS"] == nil { env["KESTREL_ACCOUNTS"] = "own" }
        // Loopback works even without Wi-Fi (Bridge/mac.mjs otherwise exits when no en* IPv4 exists).
        if env["HOST_NAME"] == nil { env["HOST_NAME"] = "127.0.0.1" }
        process.environment = env
        let lifeline = Pipe()
        process.standardInput = lifeline
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        process.terminationHandler = { [weak self] ended in
            guard let self, self.lock.withLock({ self.child === ended && !self.closed }), self.stays else { return }
            // A phone can't start it again, so this does.
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(3))
                await self?.startHost()
            }
        }
        do {
            try process.run()
        } catch {
            throw MacBrainFault.startFailed
        }
        let shouldTerminate = lock.withLock { () -> Bool in
            if closed { return true }
            ownedPort = port
            child = process
            self.lifeline = lifeline
            return false
        }
        if shouldTerminate {
            process.terminate()
            throw CancellationError()
        }
        if known == nil {
            Task.detached(priority: .userInitiated) {
                let order = try? JSONSerialization.data(withJSONObject: ["do": "path", "path": Self.searchPath(node: node)])
                // A bridge that has ended by now is no reason to end the app.
                let input = lifeline.fileHandleForWriting
                _ = fcntl(input.fileDescriptor, F_SETNOSIGPIPE, 1)
                if let order { try? input.write(contentsOf: order + Data([10])) }
            }
        }
        Self.log.info("started owned bridge on port \(port, privacy: .public)")
    }

    private func stopOwnedChild() {
        let proc: Process? = lock.withLock {
            defer { child = nil; lifeline = nil }
            if let child { leaving = child }
            return child
        }
        guard let proc, proc.isRunning else { return }
        Self.log.info("stopping owned bridge")
        proc.terminate()
    }

    // MARK: Discovery

    /// Looks in the app bundle's Resources/Bridge first, then walks up from cwd/bundle/source to the repo.
    static func findBridgeScript() -> URL? {
        let fm = FileManager.default
        if let bundled = Bundle.main.resourceURL?.appendingPathComponent("Bridge/mac.mjs"),
           fm.fileExists(atPath: bundled.path) {
            return bundled
        }
        var roots = [URL]()
        roots.append(URL(fileURLWithPath: fm.currentDirectoryPath))
        roots.append(Bundle.main.bundleURL)
        #if DEBUG
        // Never in a release: it would carry the folders of whoever built it.
        roots.append(URL(fileURLWithPath: #filePath).deletingLastPathComponent())
        #endif
        for start in roots {
            var dir = start.standardizedFileURL
            for _ in 0..<8 {
                let candidate = dir.appendingPathComponent("Bridge/mac.mjs")
                if fm.fileExists(atPath: candidate.path) { return candidate }
                let parent = dir.deletingLastPathComponent()
                if parent.path == dir.path { break }
                dir = parent
            }
        }
        return nil
    }

    /// Asks the shell early, so a planner doesn't wait for it later.
    static func warmPath() { Task.detached(priority: .userInitiated) { _ = shellPath } }
    /// An app opened from Finder gets a bare PATH, without the folders Claude Code, Codex and
    /// Antigravity are installed in. The owner's shell knows them. Asked once.
    /// fnm, nvm and others are set up in .zshrc or .bashrc, which only an interactive shell
    /// reads. That can be slow or stuck, so the plain login one is there if it is.
    static let shellPath: String = {
        let path = [askShell("-ilc", for: 5), askShell("-lc", for: 2)].filter { !$0.isEmpty }.joined(separator: ":")
        shellAnswered.withLock { $0 = path }
        return path
    }()
    /// `shellPath`, for those who won't wait for it.
    private static let shellAnswered = OSAllocatedUnfairLock<String?>(initialState: nil)
    private static func askShell(_ flags: String, for seconds: Double) -> String {
        let probe = Process(), over = DispatchSemaphore(value: 0)
        // A file, not a pipe: something the shell leaves running would hold a pipe open for good.
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("kestrel-path-\(UUID().uuidString)")
        guard FileManager.default.createFile(atPath: file.path, contents: nil), let out = try? FileHandle(forWritingTo: file) else { return "" }
        defer { try? out.close(); try? FileManager.default.removeItem(at: file) }
        probe.executableURL = URL(fileURLWithPath: ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh")
        probe.arguments = [flags, "printf '\\n<path>%s</path>\\n' \"$PATH\""]
        probe.standardOutput = out
        probe.standardError = FileHandle.nullDevice
        probe.standardInput = FileHandle.nullDevice
        probe.terminationHandler = { _ in over.signal() }
        guard (try? probe.run()) != nil else { return "" }
        if over.wait(timeout: .now() + seconds) == .timedOut { kill(probe.processIdentifier, SIGKILL); return "" }
        guard let said = try? String(contentsOf: file, encoding: .utf8), let start = said.range(of: "<path>", options: .backwards),
              let end = said.range(of: "</path>", range: start.upperBound..<said.endIndex) else { return "" }
        return String(said[start.upperBound..<end.lowerBound])
    }
    /// Every folder once, the owner's own first. Kestrel's Node comes last, for tools that need one and have none.
    static func searchPath(node: URL, shell: String = shellPath, now: String = ProcessInfo.processInfo.environment["PATH"] ?? "") -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let all = [shell, now].flatMap { $0.split(separator: ":").map(String.init) }
            + ["\(home)/.local/bin", "/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin", node.deletingLastPathComponent().path]
        var seen = Set<String>()
        return all.filter { $0.hasPrefix("/") && seen.insert($0).inserted }.joined(separator: ":")
    }

    /// The one inside the app, then common install locations, then the user's login shell PATH.
    static func findNode() -> URL? {
        let fm = FileManager.default
        if let bundled = Bundle.main.url(forAuxiliaryExecutable: "node"), fm.isExecutableFile(atPath: bundled.path) { return bundled }
        let home = fm.homeDirectoryForCurrentUser.path
        let direct = [
            "/opt/homebrew/bin/node",
            "/usr/local/bin/node",
            "\(home)/.local/bin/node",
        ]
        for path in direct where fm.isExecutableFile(atPath: path) {
            return URL(fileURLWithPath: path)
        }
        if let pathEnv = ProcessInfo.processInfo.environment["PATH"] {
            for dir in pathEnv.split(separator: ":") {
                let path = "\(dir)/node"
                if fm.isExecutableFile(atPath: path) { return URL(fileURLWithPath: path) }
            }
        }
        // Login shell covers fnm, nvm, volta, asdf, mise and custom profiles.
        let shell = ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh"
        let probe = Process()
        probe.executableURL = URL(fileURLWithPath: shell)
        probe.arguments = ["-lc", "command -v node"]
        let pipe = Pipe()
        probe.standardOutput = pipe
        probe.standardError = FileHandle.nullDevice
        probe.standardInput = FileHandle.nullDevice
        guard (try? probe.run()) != nil else { return nil }
        probe.waitUntilExit()
        guard probe.terminationStatus == 0 else { return nil }
        let out = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            .split(whereSeparator: \.isNewline)
            .last
            .map(String.init)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !out.isEmpty, fm.isExecutableFile(atPath: out) else { return nil }
        return URL(fileURLWithPath: out)
    }

    /// Fast loopback TCP probe so we never disturb an already-running bridge.
    static func portAnswers(_ port: UInt16, greeting: Data? = nil) async -> Bool {
        await Task.detached(priority: .userInitiated) {
            let fd = socket(AF_INET, SOCK_STREAM, 0)
            guard fd >= 0 else { return false }
            defer { Darwin.close(fd) }
            let flags = fcntl(fd, F_GETFL, 0)
            _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)
            var addr = sockaddr_in()
            addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            addr.sin_family = sa_family_t(AF_INET)
            addr.sin_port = port.bigEndian
            addr.sin_addr.s_addr = inet_addr("127.0.0.1")
            let res = withUnsafePointer(to: &addr) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
            guard res == 0 || errno == EINPROGRESS else { return false }
            var pfd = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
            guard Darwin.poll(&pfd, 1, 250) > 0, (pfd.revents & Int16(POLLOUT)) != 0 else { return false }
            var soErr: Int32 = 0
            var len = socklen_t(MemoryLayout<Int32>.size)
            guard getsockopt(fd, SOL_SOCKET, SO_ERROR, &soErr, &len) == 0 else { return false }
            guard soErr == 0 else { return false }
            guard let greeting else { return true }
            // The bridge speaks first. Never send a request to identify a listener.
            let deadline = ProcessInfo.processInfo.systemUptime + 0.35
            var bytes = [UInt8](repeating: 0, count: 2048)
            var used = 0
            while used < bytes.count {
                let remaining = deadline - ProcessInfo.processInfo.systemUptime
                guard remaining > 0 else { return false }
                pfd.events = Int16(POLLIN)
                guard Darwin.poll(&pfd, 1, Int32(remaining * 1000)) > 0 else { return false }
                let count = bytes.withUnsafeMutableBytes { buffer in
                    recv(fd, buffer.baseAddress!.advanced(by: used), buffer.count - used, 0)
                }
                guard count > 0 else { return false }
                used += count
                if let end = bytes.prefix(used).firstIndex(of: 10) {
                    let line = String(decoding: bytes[..<end], as: UTF8.self)
                    return (try? MacSeal.open(line, key: greeting, about: "here")) != nil
                }
            }
            return false
        }.value
    }

    private func faultCode(_ error: Error) -> String {
        if let f = error as? ProviderFault { return f.code }
        if let b = error as? MacBrainFault { return "\(b)" }
        return "other"
    }
}

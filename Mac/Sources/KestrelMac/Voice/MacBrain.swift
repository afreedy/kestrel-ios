import Foundation
import os

/// Streams plans from the owner's local Claude Code, Codex, or Antigravity via Bridge/mac.mjs.
protocol MacBrainServing: AnyObject, Sendable {
    func warm(rules: String) async
    func ask(_ turn: ModelTurn) -> AsyncThrowingStream<String, Error>
    func memory(_ ask: SharedMemory.Ask) async throws -> SharedMemory.Reply
    func models() async -> [ModelChoice]
    func explain(_ error: Error) -> String
    func close()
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
    case network
}

/// Talks to the local bridge over 127.0.0.1:8765 using the sealed MacLink channel.
/// Starts `node Bridge/mac.mjs --quiet` only when nothing answers on the port, and
/// stops only a child process that this instance started. The app keeps that child
/// for a while after a call, so the next one doesn't start it and sign in again.
final class MacBrain: MacBrainServing, @unchecked Sendable {
    static let defaultModel = "claude:sonnet"
    static let defaultEffort = "low"
    static let defaultPort: UInt16 = 8765

    private static let log = Logger(subsystem: "KestrelMac", category: "brain")

    private let defaults: UserDefaults
    private let port: UInt16
    private let keyFile: URL
    private let bridgeScriptOverride: URL?
    private let nodeOverride: URL?
    private let hostMemory: Bool
    private let idleLife: Double

    private let lock = NSLock()
    private var sessionID = UUID().uuidString
    private var child: Process?
    private var ensureTask: Task<MacPair, Error>?
    private var closed = false
    /// Ends the kept bridge once nothing has used it for `idleLife`.
    private var idle: (id: UUID, task: Task<Void, Never>)?

    init(
        defaults: UserDefaults = .standard,
        port: UInt16 = MacBrain.defaultPort,
        keyFile: URL? = nil,
        bridgeScript: URL? = nil,
        nodePath: URL? = nil,
        hostMemory: Bool = false,
        idleLife: Double = 600
    ) {
        self.defaults = defaults
        self.port = port
        self.keyFile = keyFile ?? FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Mobile Dive/bridge.json")
        self.bridgeScriptOverride = bridgeScript
        self.nodeOverride = nodePath
        self.hostMemory = hostMemory
        self.idleLife = idleLife
    }

    deinit {
        idle?.task.cancel()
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

    /// Exposed for tests/diagnostics: true only when this instance spawned and owns the running bridge child.
    var ownsChildProcess: Bool { lock.withLock { child?.isRunning ?? false } }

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
            await MacLink.warm(pair, model: model, effort: effort, rules: rules)
        } catch {
            Self.log.notice("warm skipped: \(self.faultCode(error), privacy: .public)")
        }
    }

    func ask(_ turn: ModelTurn) -> AsyncThrowingStream<String, Error> {
        let session = turn.session ?? lock.withLock { sessionID }
        let stamped = ModelTurn(rules: turn.rules, messages: turn.messages, session: session)
        let chosenModel = model
        let chosenEffort = effort
        return AsyncThrowingStream { feed in
            let task = Task { [weak self] in
                guard let self else { feed.finish(); return }
                do {
                    let pair = try await self.ensureBridge()
                    let answers = MacLink.ask(pair, kind: "plan", stamped, model: chosenModel, effort: chosenEffort)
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

    func startMemoryHost() async {
        guard sharedMemoryEnabled else { return }
        do { _ = try await ensureBridge() }
        catch { Self.log.notice("shared memory host failed: \(self.faultCode(error), privacy: .public)") }
    }

    func memoryPairingLink() async throws -> String {
        lock.withLock { closed = false }
        let pair = try await ensureBridge()
        let status = try await SharedMemory.ask(.init(), through: pair)
        guard status.on else { throw MacMemoryFault.off }
        guard let host = status.host, !host.isEmpty else { throw MacMemoryFault.network }
        let key = pair.key.base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
        var link = URLComponents()
        link.scheme = "mobiledive"
        link.host = "mac"
        link.queryItems = [.init(name: "h", value: host), .init(name: "p", value: String(pair.port)), .init(name: "k", value: key)]
        if let away = status.away, MacPair.place(away) != nil {
            link.queryItems?.append(.init(name: "a", value: away))
        }
        guard let url = link.string else { throw MacMemoryFault.network }
        return url
    }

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
    func accounts() async -> [MacAccount] {
        if hostMemory { lock.withLock { closed = false } }
        do {
            let pair = try await ensureBridge()
            for try await answer in MacLink.ask(pair, kind: "accounts", nil, model: "", effort: nil) {
                if case .accounts(let list) = answer { return list }
            }
        } catch {
            Self.log.notice("accounts failed: \(self.faultCode(error), privacy: .public)")
        }
        return []
    }

    func close() {
        guard hostMemory else { shutdown(); return }
        MacLink.closeIdle()
        if !sharedMemoryEnabled { rest() }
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
            if over, !self.sharedMemoryEnabled { self.stopOwnedChild() }
        }
        lock.withLock {
            idle?.task.cancel()
            idle = (id, task)
        }
    }

    func shutdown() {
        let pending = lock.withLock { () -> Task<MacPair, Error>? in
            closed = true
            idle?.task.cancel()
            idle = nil
            let t = ensureTask
            ensureTask = nil
            return t
        }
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
            case .noNode: return "Node.js isn’t installed, so Kestrel can’t start the local bridge."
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
        if await Self.portAnswers(port) {
            return try readPair()
        }
        try startOwnedBridge()
        let deadline = ProcessInfo.processInfo.systemUptime + 6.0
        while ProcessInfo.processInfo.systemUptime < deadline {
            try Task.checkCancellation()
            if await Self.portAnswers(port), let pair = try? readPair() {
                return pair
            }
            let alive = lock.withLock { child?.isRunning ?? false }
            if !alive {
                stopOwnedChild()
                // Another bridge might have raced us onto the port.
                if await Self.portAnswers(port) { return try readPair() }
                throw MacBrainFault.startFailed
            }
            try await Task.sleep(for: .milliseconds(100))
        }
        stopOwnedChild()
        throw ProviderFault(kind: .unreachable, code: "mac")
    }

    private func readPair() throws -> MacPair {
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

    private func startOwnedBridge() throws {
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
        process.arguments = [script.path, "--quiet"]
        process.currentDirectoryURL = script.deletingLastPathComponent().deletingLastPathComponent()
        var env = ProcessInfo.processInfo.environment
        env["PORT"] = String(port)
        env["KESTREL_BRIDGE_FOLDER"] = keyFile.deletingLastPathComponent().path
        // Loopback works even without Wi-Fi (Bridge/mac.mjs otherwise exits when no en* IPv4 exists).
        if env["HOST_NAME"] == nil { env["HOST_NAME"] = "127.0.0.1" }
        process.environment = env
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            throw MacBrainFault.startFailed
        }
        let shouldTerminate = lock.withLock { () -> Bool in
            if closed { return true }
            child = process
            return false
        }
        if shouldTerminate {
            process.terminate()
            throw CancellationError()
        }
        Self.log.info("started owned bridge on port \(self.port, privacy: .public)")
    }

    private func stopOwnedChild() {
        let proc: Process? = lock.withLock {
            defer { child = nil }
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
        roots.append(URL(fileURLWithPath: #filePath).deletingLastPathComponent())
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

    /// Searches common install locations first, then falls back to the user's login shell PATH.
    static func findNode() -> URL? {
        let fm = FileManager.default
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
    static func portAnswers(_ port: UInt16) async -> Bool {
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
            if res == 0 { return true }
            guard errno == EINPROGRESS else { return false }
            var pfd = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
            guard Darwin.poll(&pfd, 1, 250) > 0, (pfd.revents & Int16(POLLOUT)) != 0 else { return false }
            var soErr: Int32 = 0
            var len = socklen_t(MemoryLayout<Int32>.size)
            guard getsockopt(fd, SOL_SOCKET, SO_ERROR, &soErr, &len) == 0 else { return false }
            return soErr == 0
        }.value
    }

    private func faultCode(_ error: Error) -> String {
        if let f = error as? ProviderFault { return f.code }
        if let b = error as? MacBrainFault { return "\(b)" }
        return "other"
    }
}

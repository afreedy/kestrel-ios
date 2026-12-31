import Foundation
import os

/// Outcome of trying to automatically wake Kestrel on a paired iPhone or iPad from this Mac.
enum MobileWakeResult: Equatable, Sendable {
    case launched(deviceName: String?)
    case locked
    case unavailable
}

/// Seam for waking Kestrel on a paired iPhone or iPad during Mac -> iOS handoff.
protocol MobileWaking: Sendable {
    func warm()
    /// Opens the way to a device that may be woken in a moment.
    func reach(target: TaskHandoff.Target)
    func wake(target: TaskHandoff.Target, handoffID: String) async -> MobileWakeResult
}

extension MobileWaking {
    func reach(target: TaskHandoff.Target) {}
}

/// No-op wake used in unit/integration tests so test runs never launch apps on physical devices.
struct NoopMobileWake: MobileWaking {
    func warm() {}
    func wake(target: TaskHandoff.Target, handoffID: String) async -> MobileWakeResult { .unavailable }
}

/// Uses Apple's CoreDevice `devicectl` (when available on this Mac) to automatically
/// launch Kestrel in the foreground on a paired physical iPhone or iPad over Wi-Fi or USB,
/// passing `mobiledive://handoff?id=<id>` so pickup happens with zero taps.
final class DevicectlWake: MobileWaking, @unchecked Sendable {
    struct Device: Codable, Equatable, Sendable {
        let udid: String
        let name: String
        let target: TaskHandoff.Target
        let wired: Bool
        let connected: Bool
    }

    private struct CachedEndpoint: Codable, Sendable {
        let device: Device
        let bundleID: String
    }

    private static let log = Logger(subsystem: "KestrelMac", category: "handoff-wake")
    private static let xcrunURL = URL(fileURLWithPath: "/usr/bin/xcrun")
    private static let cacheKey = "handoff.wakeCache.v1"

    private let defaults: UserDefaults
    private let cache: OSAllocatedUnfairLock<[TaskHandoff.Target: CachedEndpoint]>
    private let reached = OSAllocatedUnfairLock<[TaskHandoff.Target: Double]>(initialState: [:])
    private let toolCheck = OSAllocatedUnfairLock<Bool?>(initialState: nil)

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let loaded: [TaskHandoff.Target: CachedEndpoint] = defaults.data(forKey: Self.cacheKey)
            .flatMap { try? JSONDecoder().decode([String: CachedEndpoint].self, from: $0) }
            .map { dict in
                var out = [TaskHandoff.Target: CachedEndpoint]()
                for (raw, value) in dict {
                    if let target = TaskHandoff.Target(rawValue: raw) { out[target] = value }
                }
                return out
            } ?? [:]
        self.cache = OSAllocatedUnfairLock(initialState: loaded)
    }

    func warm() {
        Task.detached(priority: .utility) { [self] in
            guard self.hasDevicectl() else { return }
            guard let listData = self.runDevicectlJSON(["list", "devices", "--timeout", "5"], timeout: 6.0).json else {
                return
            }
            let targets: [TaskHandoff.Target] = [.phone, .ipad]
            await withTaskGroup(of: Void.self) { group in
                for target in targets {
                    let devices = Self.parseDevices(listData, target: target)
                    guard !devices.isEmpty else { continue }
                    group.addTask { [self] in
                        _ = self.resolveBundle(from: devices, for: target)
                    }
                }
            }
        }
    }

    /// The first contact with a device takes over a second and is kept for about ten. Asking whether
    /// it is locked opens that connection and changes nothing on it.
    func reach(target: TaskHandoff.Target) {
        guard let known = cache.withLock({ $0[target] }) else { return }
        let now = ProcessInfo.processInfo.systemUptime
        let due = reached.withLock { last -> Bool in
            guard now - (last[target] ?? -.infinity) > 8 else { return false }
            last[target] = now
            return true
        }
        guard due else { return }
        Task.detached(priority: .userInitiated) { [self] in
            guard hasDevicectl() else { return }
            _ = runDevicectlJSON(["device", "info", "lockState", "--timeout", "5", "--device", known.device.udid], timeout: 6.0)
        }
    }

    func wake(target: TaskHandoff.Target, handoffID: String) async -> MobileWakeResult {
        guard target == .phone || target == .ipad else { return .unavailable }
        guard Self.isSafeID(handoffID) else { return .unavailable }
        return await Task.detached(priority: .userInitiated) { [self] in
            guard self.hasDevicectl() else { return .unavailable }
            if let cached = self.cache.withLock({ $0[target] }) {
                let first = self.launch(cached, handoffID: handoffID)
                switch first {
                case .launched, .locked:
                    return first
                case .unavailable:
                    // Device or bundle ID may have changed; refresh once and retry.
                    break
                }
            }
            guard let discovered = self.refresh(for: target) else { return .unavailable }
            return self.launch(discovered, handoffID: handoffID)
        }.value
    }

    // MARK: Pure parsers (unit-tested offline)

    static func isSafeID(_ id: String) -> Bool {
        guard (1...64).contains(id.count) else { return false }
        return id.unicodeScalars.allSatisfy { scalar in
            (scalar >= "a" && scalar <= "z") ||
            (scalar >= "A" && scalar <= "Z") ||
            (scalar >= "0" && scalar <= "9") ||
            scalar == "-"
        }
    }

    static func parseDevices(_ data: Data, target: TaskHandoff.Target) -> [Device] {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let result = root["result"] as? [String: Any],
              let devices = result["devices"] as? [[String: Any]] else { return [] }
        let wantedType = target == .ipad ? "iPad" : "iPhone"
        var found = [Device]()
        for entry in devices {
            let hw = entry["hardwareProperties"] as? [String: Any] ?? [:]
            let conn = entry["connectionProperties"] as? [String: Any] ?? [:]
            let props = entry["deviceProperties"] as? [String: Any] ?? [:]

            guard (hw["platform"] as? String) == "iOS" else { continue }
            guard (hw["deviceType"] as? String) == wantedType else { continue }
            guard (conn["pairingState"] as? String) == "paired" else { continue }
            let transport = conn["transportType"] as? String ?? ""
            guard transport != "sameMachine" else { continue }
            if let boot = props["bootState"] as? String, boot == "shutdown" { continue }

            let udid = (hw["udid"] as? String) ?? (entry["identifier"] as? String) ?? ""
            guard !udid.isEmpty else { continue }
            let name = (props["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? wantedType
            let tunnel = conn["tunnelState"] as? String ?? ""
            found.append(Device(
                udid: udid,
                name: name.isEmpty ? wantedType : name,
                target: target,
                wired: transport == "wired",
                connected: tunnel == "connected"
            ))
        }
        return found.sorted { lhs, rhs in
            if lhs.wired != rhs.wired { return lhs.wired }
            if lhs.connected != rhs.connected { return lhs.connected }
            return lhs.name < rhs.name
        }
    }

    static func parseKestrelBundleID(_ data: Data) -> String? {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let result = root["result"] as? [String: Any],
              let apps = result["apps"] as? [[String: Any]] else { return nil }

        struct Candidate {
            let bundleID: String
            let rank: Int
        }
        var best: Candidate?
        for app in apps {
            guard let bid = app["bundleIdentifier"] as? String, !bid.isEmpty else { continue }
            let lower = bid.lowercased()
            let name = (app["name"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let rank: Int
            if name == "kestrel" && (lower.contains("kestrel") || lower.contains("mobiledive")) {
                rank = 1
            } else if lower.hasPrefix("io.github.afreedy.kestrel") || lower.hasPrefix("io.github.afreedy.mobiledive") || lower.hasPrefix("dev.mobiledive.") {
                rank = 2
            } else if name == "kestrel" {
                rank = 3
            } else {
                continue
            }
            if best == nil || rank < best!.rank {
                best = Candidate(bundleID: bid, rank: rank)
            }
        }
        return best?.bundleID
    }

    static func classifyLaunchFailure(jsonData: Data, stderr: String) -> MobileWakeResult {
        let jsonText = String(decoding: jsonData, as: UTF8.self)
        let combined = (jsonText + "\n" + stderr).lowercased()
        if combined.contains("locked") || combined.contains("passcode") || combined.contains("unlock the device") {
            return .locked
        }
        return .unavailable
    }

    // MARK: Process execution (file-backed JSON output to avoid pipe deadlocks)

    private func hasDevicectl() -> Bool {
        if let known = toolCheck.withLock({ $0 }) { return known }
        guard FileManager.default.isExecutableFile(atPath: Self.xcrunURL.path) else {
            toolCheck.withLock { $0 = false }
            return false
        }
        let res = runProcess(arguments: ["--find", "devicectl"], timeout: 3.0)
        let ok = res.status == 0
        toolCheck.withLock { $0 = ok }
        return ok
    }

    private func refresh(for target: TaskHandoff.Target) -> CachedEndpoint? {
        guard let listData = runDevicectlJSON(["list", "devices", "--timeout", "5"], timeout: 6.0).json else {
            return nil
        }
        return resolveBundle(from: Self.parseDevices(listData, target: target), for: target)
    }

    private func resolveBundle(from devices: [Device], for target: TaskHandoff.Target) -> CachedEndpoint? {
        for device in devices {
            let appsRes = runDevicectlJSON(["device", "info", "apps", "--timeout", "8", "--device", device.udid], timeout: 9.0)
            if let appsData = appsRes.json, let bundleID = Self.parseKestrelBundleID(appsData) {
                let endpoint = CachedEndpoint(device: device, bundleID: bundleID)
                let snapshot = cache.withLock { map -> [String: CachedEndpoint] in
                    map[target] = endpoint
                    return Dictionary(uniqueKeysWithValues: map.map { ($0.key.rawValue, $0.value) })
                }
                if let data = try? JSONEncoder().encode(snapshot) {
                    defaults.set(data, forKey: Self.cacheKey)
                }
                Self.log.info("cached \(target.rawValue, privacy: .public) app \(bundleID, privacy: .public)")
                return endpoint
            }
        }
        return nil
    }

    private func launch(_ endpoint: CachedEndpoint, handoffID: String) -> MobileWakeResult {
        let url = "mobiledive://handoff?id=\(handoffID)"
        let res = runDevicectlJSON([
            "device", "process", "launch",
            "--timeout", "10",
            "--device", endpoint.device.udid,
            "--activate",
            "--payload-url", url,
            endpoint.bundleID,
        ], timeout: 12.0)

        if res.status == 0,
           let data = res.json,
           let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
           let info = root["info"] as? [String: Any],
           (info["outcome"] as? String) == "success" {
            Self.log.info("woke \(endpoint.device.target.rawValue, privacy: .public) for handoff \(handoffID, privacy: .public)")
            return .launched(deviceName: endpoint.device.name)
        }
        let result = Self.classifyLaunchFailure(jsonData: res.json ?? Data(), stderr: res.stderr)
        Self.log.notice("wake \(endpoint.device.target.rawValue, privacy: .public) result=\(String(describing: result), privacy: .public) status=\(res.status, privacy: .public)")
        return result
    }

    private func runDevicectlJSON(_ args: [String], timeout: Double) -> (status: Int32, json: Data?, stderr: String) {
        let tempDir = FileManager.default.temporaryDirectory
        let jsonFile = tempDir.appendingPathComponent("kestrel-devicectl-\(UUID().uuidString).json")
        let errFile = tempDir.appendingPathComponent("kestrel-devicectl-\(UUID().uuidString).err")
        defer {
            try? FileManager.default.removeItem(at: jsonFile)
            try? FileManager.default.removeItem(at: errFile)
        }
        let fullArgs = ["devicectl"] + args + ["--json-output", jsonFile.path]
        let status = runProcess(arguments: fullArgs, stderrFile: errFile, timeout: timeout).status
        let json = try? Data(contentsOf: jsonFile)
        let stderr = (try? String(contentsOf: errFile, encoding: .utf8)) ?? ""
        return (status, json, stderr)
    }

    private func runProcess(arguments: [String], stderrFile: URL? = nil, timeout: Double) -> (status: Int32, timedOut: Bool) {
        let process = Process()
        process.executableURL = Self.xcrunURL
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        var errHandle: FileHandle?
        if let stderrFile {
            FileManager.default.createFile(atPath: stderrFile.path, contents: nil)
            errHandle = try? FileHandle(forWritingTo: stderrFile)
            process.standardError = errHandle ?? FileHandle.nullDevice
        } else {
            process.standardError = FileHandle.nullDevice
        }
        defer { try? errHandle?.close() }

        let done = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in done.signal() }
        do {
            try process.run()
        } catch {
            return (-1, false)
        }
        if done.wait(timeout: .now() + timeout) == .timedOut {
            kill(process.processIdentifier, SIGKILL)
            _ = done.wait(timeout: .now() + 1.0)
            return (-1, true)
        }
        return (process.terminationStatus, false)
    }
}

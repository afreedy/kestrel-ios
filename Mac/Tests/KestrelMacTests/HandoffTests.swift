import CoreGraphics
import Foundation
import os
import Testing
@testable import KestrelMac

@MainActor private final class HandoffFakeBody: MacBodyControl {
    var onPoint: ((CGPoint, MacPointing) -> Void)?
    var ran = [MacStep]()
    var nextOutcome: ((MacStep) -> MacOutcome)?
    var acceptsLocalCommands = true

    static func makeLook(app: String = "Finder", window: String? = "Desktop") -> MacLook {
        let cs = CGColorSpace(name: CGColorSpace.sRGB)!
        let ctx = CGContext(data: nil, width: 120, height: 80, bitsPerComponent: 8, bytesPerRow: 120 * 4, space: cs, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        ctx.setFillColor(red: 0.25, green: 0.35, blue: 0.45, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: 120, height: 80))
        return MacLook(image: ctx.makeImage()!, items: [], display: CGRect(x: 0, y: 0, width: 1440, height: 900), app: app, window: window, focus: nil)
    }

    func look() async throws -> MacLook { Self.makeLook() }
    func run(_ step: MacStep) async -> MacOutcome {
        ran.append(step)
        return nextOutcome?(step) ?? .did("ok")
    }
}

private final class HandoffFakeBrain: MacBrainServing, @unchecked Sendable {
    private let lock = NSLock()
    var turns = [ModelTurn]()
    var sentHandoffs = [TaskHandoff]()
    var handoffReply: ((TaskHandoff) -> HandoffResponse)?
    var handler: ((ModelTurn, Int) -> AsyncThrowingStream<String, Error>)?

    func warm(rules: String) async {}

    func ask(_ turn: ModelTurn) -> AsyncThrowingStream<String, Error> {
        let (index, fn) = lock.withLock { () -> (Int, ((ModelTurn, Int) -> AsyncThrowingStream<String, Error>)?) in
            let idx = turns.count
            turns.append(turn)
            return (idx, handler)
        }
        if let fn { return fn(turn, index) }
        return AsyncThrowingStream { feed in
            feed.yield(#"{"do":"open","app":"Safari"}"# + "\n")
            feed.yield(#"{"do":"click","on":"Search","expect":"Flights"}"# + "\n")
            feed.yield(#"{"do":"done","text":"Opened Safari and continued your flight search."}"# + "\n")
            feed.finish()
        }
    }

    func sendHandoff(_ handoff: TaskHandoff) async throws -> HandoffResponse {
        let reply = lock.withLock { () -> ((TaskHandoff) -> HandoffResponse)? in
            sentHandoffs.append(handoff)
            return handoffReply
        }
        return reply?(handoff) ?? HandoffResponse(ok: true, status: "queued", target: handoff.target.rawValue, id: handoff.id)
    }

    func memory(_ ask: SharedMemory.Ask) async throws -> SharedMemory.Reply { .init(on: true, facts: []) }
    func models() async -> [ModelChoice] { [] }
    func explain(_ error: Error) -> String { MacBrain.explainFault(error) }
    func close() {}
}

private final class HandoffFakeEars: MacEarsListening, @unchecked Sendable {
    private let lock = NSLock()
    private var _muted = false
    private var _onLevel: (@Sendable (Double) -> Void)?
    private var feed: AsyncThrowingStream<MacHeard, Error>.Continuation?
    var muted: Bool {
        get { lock.withLock { _muted } }
        set { lock.withLock { _muted = newValue } }
    }
    var onLevel: (@Sendable (Double) -> Void)? {
        get { lock.withLock { _onLevel } }
        set { lock.withLock { _onLevel = newValue } }
    }
    var lastLoud = 0.0
    func prewarm() async {}
    func open() async throws -> AsyncThrowingStream<MacHeard, Error> {
        AsyncThrowingStream { cont in lock.withLock { self.feed = cont } }
    }
    func expect(_ names: [String]) {}
    func pushReference(_ samples: [Float], sampleRate: Double) {}
    func clearReference() {}
    func close() {
        let cont = lock.withLock { () -> AsyncThrowingStream<MacHeard, Error>.Continuation? in
            defer { feed = nil }
            return feed
        }
        cont?.finish()
    }
}

@MainActor private final class HandoffFakeVoice: MacVoiceSpeaking {
    var enabled = true
    var isSpeaking = false
    var onSpeakingChange: ((Bool) -> Void)?
    var spoken = [String]()
    func say(_ text: String) {
        guard enabled else { return }
        spoken.append(text)
    }
    func stop() {}
}

@MainActor private func waitFor(timeout: Double = 10, _ predicate: @escaping @MainActor () -> Bool) async -> Bool {
    let deadline = ProcessInfo.processInfo.systemUptime + timeout
    while ProcessInfo.processInfo.systemUptime < deadline {
        if predicate() { return true }
        try? await Task.sleep(for: .milliseconds(15))
    }
    return predicate()
}

private func unusedLocalPort() throws -> UInt16 {
    let fd = socket(AF_INET, SOCK_STREAM, 0)
    try #require(fd >= 0)
    defer { Darwin.close(fd) }
    var addr = sockaddr_in()
    addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
    addr.sin_family = sa_family_t(AF_INET)
    addr.sin_port = 0
    addr.sin_addr.s_addr = inet_addr("127.0.0.1")
    let bound = withUnsafePointer(to: &addr) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
            Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
        }
    }
    try #require(bound == 0)
    var len = socklen_t(MemoryLayout<sockaddr_in>.size)
    _ = withUnsafeMutablePointer(to: &addr) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
            Darwin.getsockname(fd, $0, &len)
        }
    }
    return UInt16(bigEndian: addr.sin_port)
}

@Suite @MainActor struct HandoffTests {
    private func sampleHandoff() -> TaskHandoff {
        let draft = TaskHandoff.Draft(
            target: .mac,
            summary: "Find the 9:40 Singapore Airlines flight and fill in the booking form.",
            goal: "Open SQ638 booking and fill in passenger details",
            done: ["Searched SIN to NRT for Friday"],
            left: ["Open the booking page on Mac", "Fill in passenger details"],
            unsure: [],
            details: ["URL: https://example.com/sq638", "Flight: SQ638 09:40"],
            caveat: "Unsaved note on iPhone did not transfer."
        )
        return TaskHandoff.build(
            from: draft,
            sourceDevice: "iPhone",
            sourceApp: "com.apple.mobilesafari",
            requests: ["Find the 9:40 flight to Tokyo", "Continue on my Mac and fill in my details"],
            history: [
                .init(owner: true, "The owner says: Find the 9:40 flight to Tokyo\nToday is Thursday. Saved facts about the owner, replacing any earlier list:\n[1] Secret\nThe screen now:", image: Data([1, 2, 3])),
                .init(owner: false, #"{"do":"done","text":"Found SQ638 at 09:40."}"#),
            ],
            recordedSteps: [
                .init(action: "Open Safari", status: .done),
                .init(action: "Tap Continue", status: .unsure, note: "SENT, NOT CONFIRMED"),
            ]
        )
    }

    @Test func taskHandoffMergesUncertainStepsAndStripsBoilerplate() {
        let handoff = sampleHandoff()
        #expect(handoff.version == 1)
        #expect(handoff.target == .mac)
        #expect(handoff.expiresAt == handoff.createdAt + TaskHandoff.defaultTTLSeconds)
        #expect(handoff.unsure.contains { $0.contains("Tap Continue") })
        #expect(handoff.conversation.count == 2)
        #expect(!handoff.conversation[0].text.contains("Saved facts"))
        #expect(!handoff.conversation[0].text.contains("The screen now"))
        #expect(handoff.conversation[0].text == "Find the 9:40 flight to Tokyo")

        let prompt = handoff.continuationPrompt()
        #expect(prompt.contains("HANDOFF FROM IPHONE"))
        #expect(prompt.contains("UNCERTAIN STEPS"))
        #expect(prompt.contains("Tap Continue"))
        #expect(prompt.contains("https://example.com/sq638"))
        #expect(prompt.contains("Unsaved note on iPhone did not transfer."))
    }

    @Test func macCallContinuesHandoffWithFreshScreenAndWithoutPollutingRecipes() async throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("kestrel-handoff-call-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let recipeFile = tempDir.appendingPathComponent("routes.json")

        let state = CallState()
        let brain = HandoffFakeBrain()
        let body = HandoffFakeBody()
        let voice = HandoffFakeVoice()
        let call = MacCall(body: body, state: state, brain: brain, ears: HandoffFakeEars(), voice: voice, recipeFile: recipeFile)
        await call.start()
        defer { call.hangUp() }

        let handoff = sampleHandoff()
        call.continueHandoff(handoff)

        #expect(await waitFor(timeout: 3) { !body.ran.isEmpty && state.reply.contains("Opened Safari") })
        #expect(voice.spoken.first?.contains("Picking up from your iPhone") == true)
        #expect(state.heard.contains("From iPhone:"))
        #expect(brain.turns.count == 1)
        let sent = try #require(brain.turns.first?.messages.last)
        #expect(sent.image != nil, "Mac must take its own fresh screenshot")
        #expect(sent.text.contains("HANDOFF FROM IPHONE"))
        #expect(sent.text.contains("UNCERTAIN STEPS"))
        #expect(sent.text.contains("Tap Continue"))
        #expect(!FileManager.default.fileExists(atPath: recipeFile.path), "Handoff prompts must not pollute RouteMemory")
    }

    @Test func macCallAcceptsQueuedHandoffWhileStarting() async {
        let state = CallState()
        let brain = HandoffFakeBrain()
        let body = HandoffFakeBody()
        let voice = HandoffFakeVoice()
        let call = MacCall(body: body, state: state, brain: brain, ears: HandoffFakeEars(), voice: voice)

        state.phase = .starting
        call.continueHandoff(sampleHandoff())
        await call.start()
        defer { call.hangUp() }

        #expect(await waitFor(timeout: 3) { !body.ran.isEmpty && state.reply.contains("Opened Safari") })
    }

    @Test func appCoreRefusesHandoffWhenLockedBusyOrMissingPermissions() {
        let handoff = sampleHandoff()
        let state = CallState()

        var locked = true
        var permitted = true
        let core = AppCore(
            state: state,
            makeCall: { FakeCall(state: $0, pinnedPhase: "listening") },
            isScreenLocked: { locked },
            hasHandoffPermissions: { permitted }
        )

        #expect(core.evaluateIncomingHandoff(handoff) == .reject(reason: "locked"))

        locked = false
        permitted = false
        #expect(core.evaluateIncomingHandoff(handoff) == .reject(reason: "permissions"))

        permitted = true
        state.phase = .acting
        #expect(core.evaluateIncomingHandoff(handoff) == .reject(reason: "busy"))

        state.phase = .idle
        if case .accept(let target) = core.evaluateIncomingHandoff(handoff) {
            #expect(!target.isEmpty)
        } else {
            Issue.record("Expected AppCore to accept handoff when unlocked, idle, and permitted")
        }
    }

    @Test func macBrainEndToEndPhoneToMacClaimAndRejectOverRealBridge() async throws {
        let port = try unusedLocalPort()
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("kestrel-handoff-e2e-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let keyFile = tempDir.appendingPathComponent("bridge.json")
        let brain = MacBrain(port: port, keyFile: keyFile, hostMemory: true, idleLife: 60)
        defer { brain.shutdown() }

        // 1. Off by default.
        #expect(brain.handoffEnabled == false)

        // Pair a simulated iPhone through the real bridge.
        try await brain.setPhones(true)
        let pairingLink = try await brain.pairingLink()
        let phonePair = try await MacPair(pairingLink).traded(id: "iphone-test-1", name: "Test iPhone")

        // 2. While handoff is off, paired phone gets reason == "disabled".
        let offRes = try await HandoffClient.send(sampleHandoff(), through: phonePair)
        #expect(offRes.ok == false)
        #expect(offRes.reason == "disabled")

        // 3. Turn handoff on and wire acceptance handlers.
        var decision: MacBrain.HandoffDecision = .accept(target: "Lab Mac")
        var claimed = [TaskHandoff]()
        brain.setHandoffHandlers(
            canAccept: { _ in decision },
            onClaimed: { handoff in claimed.append(handoff) }
        )
        try await brain.setHandoff(true)
        #expect(brain.handoffEnabled == true)

        // Wait until the bridge sees the Mac watcher connected.
        var watcherReady = false
        for _ in 0..<50 {
            if (try? await brain.handoffStatus().watcherReady) == true {
                watcherReady = true
                break
            }
            try? await Task.sleep(for: .milliseconds(30))
        }
        #expect(watcherReady, "MacBrain handoff watcher should connect to the bridge")

        // 4. Send handoff from the paired iPhone -> Mac claims it atomically.
        let incoming = sampleHandoff()
        let okRes = try await HandoffClient.send(incoming, through: phonePair)
        #expect(okRes.ok == true)
        #expect(okRes.status == "claimed")
        #expect(okRes.target == "Lab Mac")
        #expect(await waitFor(timeout: 2) { claimed.count == 1 })
        #expect(claimed.first?.id == incoming.id)

        // 5. Replaying the same handoff id is refused (single-use).
        let replayRes = try await HandoffClient.send(incoming, through: phonePair)
        #expect(replayRes.ok == false)
        #expect(replayRes.reason == "consumed")

        // 6. Locked rejection notifies phone and does NOT invoke onClaimed.
        decision = .reject(reason: "locked")
        let lockedRes = try await HandoffClient.send(sampleHandoff(), through: phonePair)
        #expect(lockedRes.ok == false)
        #expect(lockedRes.reason == "locked")
        #expect(claimed.count == 1)

        // 7. Turning handoff off stops accepting further handoffs.
        try await brain.setHandoff(false)
        #expect(brain.handoffEnabled == false)
        let afterOff = try await HandoffClient.send(sampleHandoff(), through: phonePair)
        #expect(afterOff.ok == false)
        #expect(afterOff.reason == "disabled")
    }

    @Test func macStepAndPromptSupportPhoneAndIpadHandoff() throws {
        let toPhone = try MacStep.read(#"{"do":"handoff","target":"phone","summary":"Text Alex about dinner","goal":"Send Alex 7:30 in Messages","done":["Checked calendar"],"left":["Open Messages","Send text"],"details":["Contact: Alex"]}"#)
        #expect(toPhone.ends && !toPhone.acts)
        #expect(toPhone.told == "Hand off to iPhone")
        guard case .handoff(let phoneDraft) = toPhone.act else {
            Issue.record("Expected .handoff step")
            return
        }
        #expect(phoneDraft.target == .phone)
        #expect(phoneDraft.details == ["Contact: Alex"])

        let toIpad = try MacStep.read(#"{"do":"handoff","target":"ipad","summary":"Continue reading notes"}"#)
        #expect(toIpad.told == "Hand off to iPad")
        if case .handoff(let ipadDraft) = toIpad.act {
            #expect(ipadDraft.target == .ipad)
        } else {
            Issue.record("Expected .handoff step for iPad")
        }

        // Omitting target on Mac defaults to .phone (never back to .mac).
        let defaultTarget = try MacStep.read(#"{"do":"handoff","summary":"Continue on mobile"}"#)
        if case .handoff(let fallbackDraft) = defaultTarget.act {
            #expect(fallbackDraft.target == .phone)
        } else {
            Issue.record("Expected .handoff default target")
        }

        #expect(throws: MacStep.Refused.self) {
            _ = try MacStep.read(#"{"do":"handoff"}"#)
        }
        #expect(throws: MacStep.Refused.self) {
            _ = try MacStep.read(#"{"do":"handoff","target":"fridge","summary":"x"}"#)
        }
        #expect(MacPrompt.rules().contains("DEVICE HANDOFF"))
        #expect(MacPrompt.rules().contains(#""target":"phone""#))
    }

    @Test func macCallHandsOffToPhonePreservingUncertainStepsAndStaysOnFailure() async throws {
        let state = CallState()
        let brain = HandoffFakeBrain()
        let body = HandoffFakeBody()
        let voice = HandoffFakeVoice()
        body.acceptsLocalCommands = false
        body.nextOutcome = { step in
            if case .click = step.act { return .unsure("Sent, but Submit wasn't confirmed.") }
            return .did("ok")
        }

        brain.handler = { _, index in
            AsyncThrowingStream { feed in
                if index == 0 {
                    feed.yield(#"{"do":"click","on":"Submit","expect":"Sent"}"# + "\n")
                } else {
                    feed.yield(#"{"do":"handoff","target":"phone","summary":"Finish messaging Alex","goal":"Open Messages and confirm with Alex","done":["Checked calendar"],"left":["Open Messages on iPhone"],"details":["Contact: Alex"]}"# + "\n")
                }
                feed.finish()
            }
        }
        // First attempt: handoff disabled -> Mac explains and keeps the call alive.
        brain.handoffReply = { HandoffResponse(ok: false, reason: "disabled", id: $0.id) }

        let call = MacCall(body: body, state: state, brain: brain, ears: HandoffFakeEars(), voice: voice, handoffCloseDelay: 0)
        await call.start()
        defer { call.hangUp() }

        call.say("Submit this form and continue on my phone")
        #expect(await waitFor(timeout: 3) { state.reply.contains("Turn on Device handoff") })
        #expect(state.phase != .idle, "Failed handoff must keep the Mac call active")
        #expect(brain.sentHandoffs.count == 1)

        // Second attempt: handoff succeeds -> queues package with deterministic .unsure step and closes Mac call.
        brain.handoffReply = { HandoffResponse(ok: true, status: "queued", target: $0.target.rawValue, id: $0.id) }
        call.say("Try handing off to my phone again")
        #expect(await waitFor(timeout: 3) { state.phase == .idle && state.reply.contains("Ready on your iPhone") })
        #expect(brain.sentHandoffs.count == 2)
        let queued = try #require(brain.sentHandoffs.last)
        #expect(queued.sourceDevice == "Mac")
        #expect(queued.target == .phone)
        #expect(queued.unsure.contains { $0.contains("Click Submit") }, "Deterministic uncertain Mac step must carry over")
        #expect(voice.spoken.last?.contains("Ready on your iPhone") == true)
    }

    @Test func macBrainEndToEndMacToPhoneQueuePendingClaimAndIpadIsolationOverRealBridge() async throws {
        let port = try unusedLocalPort()
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("kestrel-handoff-m2p-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let keyFile = tempDir.appendingPathComponent("bridge.json")
        let brain = MacBrain(port: port, keyFile: keyFile, hostMemory: true, idleLife: 60)
        defer { brain.shutdown() }

        func makeMacToDevice(_ target: TaskHandoff.Target) -> TaskHandoff {
            TaskHandoff.build(
                from: TaskHandoff.Draft(
                    target: target,
                    summary: "Finish booking dinner on \(target.displayName)",
                    goal: "Open Messages and text Alex dinner is at 7:30",
                    done: ["Checked Calendar on Mac"],
                    left: ["Send message to Alex"],
                    details: ["Contact: Alex", "Time: 7:30 PM"]
                ),
                sourceDevice: "Mac",
                sourceApp: "com.apple.iCal",
                requests: ["Check Friday evening", "Continue on my \(target.displayName)"],
                history: [.init(owner: true, "The owner says: Check Friday evening\nThe screen now:")],
                recordedSteps: [.init(action: "Open Calendar", status: .done)]
            )
        }

        // 1. Handoff off -> MacBrain refuses locally.
        let disabledRes = try await brain.sendHandoff(makeMacToDevice(.phone))
        #expect(disabledRes.ok == false)
        #expect(disabledRes.reason == "disabled")

        // 2. Handoff on, but no paired devices yet -> bridge returns no_devices.
        try await brain.setHandoff(true)
        let noDevicesRes = try await brain.sendHandoff(makeMacToDevice(.phone))
        #expect(noDevicesRes.ok == false)
        #expect(noDevicesRes.reason == "no_devices")

        // 3. Pair an iPhone -> Mac queues handoff for iPhone.
        let pairingLink = try await brain.pairingLink()
        let phonePair = try await MacPair(pairingLink).traded(id: "iphone-m2p-1", name: "Test iPhone")

        let toPhone = makeMacToDevice(.phone)
        let queuedRes = try await brain.sendHandoff(toPhone)
        #expect(queuedRes.ok == true)
        #expect(queuedRes.status == "queued")
        #expect(queuedRes.target == "phone")

        // 4. Strict iPad vs iPhone isolation: iPad sees nothing; iPhone sees it non-destructively.
        let ipadPeek = try await HandoffClient.pending(for: .ipad, through: phonePair)
        #expect(ipadPeek.ok == true)
        #expect(ipadPeek.handoff == nil)

        let peek1 = try await HandoffClient.pending(for: .phone, through: phonePair)
        let peek2 = try await HandoffClient.pending(for: .phone, through: phonePair)
        #expect(peek1.ok == true)
        #expect(peek1.handoff?.id == toPhone.id)
        #expect(peek2.handoff?.id == toPhone.id)

        // 5. Atomic single-use claim by iPhone returns full handoff; replay fails with consumed.
        let claimed = try await HandoffClient.claim(id: toPhone.id, target: .phone, through: phonePair)
        #expect(claimed.ok == true)
        #expect(claimed.status == "claimed")
        #expect(claimed.handoff?.goal == toPhone.goal)
        #expect(claimed.handoff?.details == toPhone.details)

        let replay = try await HandoffClient.claim(id: toPhone.id, target: .phone, through: phonePair)
        #expect(replay.ok == false)
        #expect(replay.reason == "consumed")

        let afterClaimPeek = try await HandoffClient.pending(for: .phone, through: phonePair)
        #expect(afterClaimPeek.handoff == nil)

        // 6. Queue another handoff and cancel/dismiss it from iPhone.
        let second = makeMacToDevice(.phone)
        #expect((try await brain.sendHandoff(second)).ok == true)
        let cancelled = try await HandoffClient.cancel(id: second.id, target: .phone, through: phonePair)
        #expect(cancelled.ok == true)
        #expect((try await HandoffClient.pending(for: .phone, through: phonePair)).handoff == nil)
    }

    @Test func devicectlWakeParsersFilterPhysicalDevicesAndPickKestrelBundle() throws {
        let devicesJSON = Data("""
        {
          "result": {
            "devices": [
              {
                "identifier": "sim-1",
                "hardwareProperties": { "platform": "iOS", "deviceType": "iPhone", "udid": "SIM-UDID" },
                "connectionProperties": { "pairingState": "paired", "transportType": "sameMachine", "tunnelState": "disconnected" },
                "deviceProperties": { "name": "iPhone Sim", "bootState": "booted" }
              },
              {
                "identifier": "wifi-phone",
                "hardwareProperties": { "platform": "iOS", "deviceType": "iPhone", "udid": "WIFI-PHONE" },
                "connectionProperties": { "pairingState": "paired", "transportType": "localNetwork", "tunnelState": "disconnected" },
                "deviceProperties": { "name": "My iPhone", "bootState": "booted" }
              },
              {
                "identifier": "usb-phone",
                "hardwareProperties": { "platform": "iOS", "deviceType": "iPhone", "udid": "USB-PHONE" },
                "connectionProperties": { "pairingState": "paired", "transportType": "wired", "tunnelState": "connected" },
                "deviceProperties": { "name": "Work iPhone", "bootState": "booted" }
              },
              {
                "identifier": "wifi-ipad",
                "hardwareProperties": { "platform": "iOS", "deviceType": "iPad", "udid": "WIFI-IPAD" },
                "connectionProperties": { "pairingState": "paired", "transportType": "localNetwork", "tunnelState": "disconnected" },
                "deviceProperties": { "name": "My iPad", "bootState": "booted" }
              }
            ]
          }
        }
        """.utf8)

        let phones = DevicectlWake.parseDevices(devicesJSON, target: .phone)
        #expect(phones.map(\.udid) == ["USB-PHONE", "WIFI-PHONE"])
        let ipads = DevicectlWake.parseDevices(devicesJSON, target: .ipad)
        #expect(ipads.map(\.udid) == ["WIFI-IPAD"])

        let appsJSON = Data("""
        {
          "result": {
            "apps": [
              { "name": "Notes", "bundleIdentifier": "com.apple.mobilenotes" },
              { "name": "Kestrel", "bundleIdentifier": "io.github.afreedy.kestrel.TEAM123" }
            ]
          }
        }
        """.utf8)
        #expect(DevicectlWake.parseKestrelBundleID(appsJSON) == "io.github.afreedy.kestrel.TEAM123")
        #expect(DevicectlWake.isSafeID("abc-123-DEF"))
        #expect(!DevicectlWake.isSafeID("bad id & rm"))
        #expect(DevicectlWake.classifyLaunchFailure(jsonData: Data(), stderr: "The device is locked.") == .locked)
        #expect(DevicectlWake.classifyLaunchFailure(jsonData: Data(), stderr: "Timed out connecting") == .unavailable)
    }

    @Test func macBrainSendHandoffWakesPairedMobileDeviceWhenAvailable() async throws {
        final class FakeWake: MobileWaking, @unchecked Sendable {
            private let lock = NSLock()
            var warmed = false
            var calls = [(TaskHandoff.Target, String)]()
            var next: MobileWakeResult = .launched(deviceName: "Test iPhone")

            func warm() { lock.withLock { warmed = true } }
            func wake(target: TaskHandoff.Target, handoffID: String) async -> MobileWakeResult {
                lock.withLock {
                    calls.append((target, handoffID))
                    return next
                }
            }
        }

        let port = try unusedLocalPort()
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("kestrel-handoff-wake-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let wake = FakeWake()
        let brain = MacBrain(port: port, keyFile: tempDir.appendingPathComponent("bridge.json"), hostMemory: true, idleLife: 60, mobileWake: wake)
        defer { brain.shutdown() }

        try await brain.setHandoff(true)
        #expect(wake.warmed)
        let pairingLink = try await brain.pairingLink()
        _ = try await MacPair(pairingLink).traded(id: "iphone-wake-1", name: "Test iPhone")

        func pkg(_ target: TaskHandoff.Target = .phone) -> TaskHandoff {
            TaskHandoff.build(
                from: TaskHandoff.Draft(target: target, summary: "Continue on iPhone", goal: "Continue on iPhone"),
                sourceDevice: "Mac",
                requests: ["Continue on my iPhone"],
                history: [],
                recordedSteps: []
            )
        }

        let first = pkg()
        let launchedRes = try await brain.sendHandoff(first)
        #expect(launchedRes.ok == true)
        #expect(launchedRes.status == "launched")
        #expect(launchedRes.userMessage(for: .phone) == "Opening Kestrel on your iPhone.")
        #expect(wake.calls.count == 1 && wake.calls[0].0 == .phone && wake.calls[0].1 == first.id)

        wake.next = .locked
        let lockedRes = try await brain.sendHandoff(pkg())
        #expect(lockedRes.ok == true)
        #expect(lockedRes.status == "queued_locked")
        #expect(lockedRes.userMessage(for: .phone).contains("locked"))

        wake.next = .unavailable
        let fallbackRes = try await brain.sendHandoff(pkg(.ipad))
        #expect(fallbackRes.ok == true)
        #expect(fallbackRes.status == "queued")
        #expect(fallbackRes.userMessage(for: .ipad).contains("Ready on your iPad"))
    }

    @Test func macCallDirectHandoffSkipsLLMWhenContextExistsAndUsesLLMWhenCold() async throws {
        let state = CallState()
        let brain = HandoffFakeBrain()
        let body = HandoffFakeBody()
        let voice = HandoffFakeVoice()
        body.acceptsLocalCommands = false

        let call = MacCall(body: body, state: state, brain: brain, ears: HandoffFakeEars(), voice: voice, handoffCloseDelay: 0)
        await call.start()
        defer { call.hangUp() }

        // Turn 1: do real work in the call so active context exists.
        call.say("Open Safari and find flights to Tokyo")
        #expect(await waitFor(timeout: 3) { state.reply.contains("Opened Safari") })
        #expect(brain.turns.count == 1)

        // Turn 2: pure handoff phrase with existing context -> ZERO extra LLM turn!
        brain.handoffReply = { HandoffResponse(ok: true, status: "launched", target: "iPhone", id: $0.id) }
        call.say("Continue this on my iPhone")
        #expect(await waitFor(timeout: 3) { state.phase == .idle && state.reply.contains("Opening Kestrel on your iPhone") })
        #expect(brain.turns.count == 1, "Pure handoff during an active task must bypass the LLM")
        let pkg = try #require(brain.sentHandoffs.last)
        #expect(pkg.target == .phone)
        #expect(pkg.goal == "Open Safari and find flights to Tokyo")

        // Brand-new call with no prior context: pure handoff phrase still calls LLM to read the screen.
        let coldState = CallState()
        let coldBrain = HandoffFakeBrain()
        coldBrain.handler = { _, _ in
            AsyncThrowingStream { feed in
                feed.yield(#"{"do":"handoff","target":"phone","summary":"Continue reading article","goal":"Open current article on iPhone"}"# + "\n")
                feed.finish()
            }
        }
        let coldCall = MacCall(body: HandoffFakeBody(), state: coldState, brain: coldBrain, ears: HandoffFakeEars(), voice: HandoffFakeVoice(), handoffCloseDelay: 0)
        await coldCall.start()
        defer { coldCall.hangUp() }
        coldCall.say("Continue on my phone")
        #expect(await waitFor(timeout: 3) { coldState.phase == .idle && coldBrain.sentHandoffs.count == 1 })
        #expect(coldBrain.turns.count == 1, "Cold call handoff must inspect screen via LLM")
    }

    /// Every half-heard sentence starts a plan that is then dropped. That used to close the
    /// connection the handoff watcher is on.
    @Test func aDroppedRequestLeavesTheSharedConnectionAlone() async throws {
        let port = try unusedLocalPort()
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("kestrel-handoff-cut-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let brain = MacBrain(port: port, keyFile: tempDir.appendingPathComponent("bridge.json"), hostMemory: true, idleLife: 60)
        defer { brain.shutdown() }
        try await brain.setPhones(true)
        try Data("on".utf8).write(to: tempDir.appendingPathComponent("handoff"))
        let json = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: tempDir.appendingPathComponent("bridge.json"))) as? [String: Any])
        let own = try MacPair("mobiledive://mac?h=127.0.0.1&p=\(port)&k=\(try #require(json["key"] as? String))")
        // Watches as the app does, and never answers, so a request to this Mac stays open.
        let incoming = OSAllocatedUnfairLock(initialState: 0), cut = OSAllocatedUnfairLock(initialState: false), ready = OSAllocatedUnfairLock(initialState: false)
        let watching = Task {
            do {
                for try await event in HandoffClient.watch(through: own) {
                    if event.event == "ready" { ready.withLock { $0 = true } }
                    if event.event == "incoming" { incoming.withLock { $0 += 1 } }
                }
            } catch { if !Task.isCancelled { cut.withLock { $0 = true } } }
        }
        defer { watching.cancel() }
        #expect(await waitFor(timeout: 5) { ready.withLock { $0 } })

        for turn in 1...3 {
            let handoff = sampleHandoff()
            let dropped = Task { try await HandoffClient.send(handoff, through: own) }
            #expect(await waitFor(timeout: 3) { incoming.withLock { $0 } == turn })
            dropped.cancel()
            _ = try? await dropped.value
            try await Task.sleep(for: .milliseconds(120))
            #expect(!cut.withLock { $0 }, "the watcher was cut off by request \(turn)")
        }
    }

    @Test func aTaskThatCameFromThePhoneGoesOnToTheIpadWithEverything() async throws {
        let state = CallState(), brain = HandoffFakeBrain(), body = HandoffFakeBody()
        body.acceptsLocalCommands = false
        let call = MacCall(body: body, state: state, brain: brain, ears: HandoffFakeEars(), voice: HandoffFakeVoice(), handoffCloseDelay: 0)
        await call.start()
        defer { call.hangUp() }
        call.continueHandoff(sampleHandoff())
        #expect(await waitFor(timeout: 3) { state.reply.contains("Opened Safari") })
        call.say("Can you move this to my iPad and text Alex the time?")
        #expect(await waitFor(timeout: 3) { brain.sentHandoffs.count == 1 })
        #expect(brain.turns.count == 1, "no model turn just to leave")
        let sent = try #require(brain.sentHandoffs.first)
        #expect(sent.target == .ipad)
        #expect(sent.requests == ["Find the 9:40 flight to Tokyo", "fill in my details", "text Alex the time?"])
        #expect(sent.unsure.contains { $0.hasPrefix("On iPhone: Tap Continue") })
        #expect(sent.details.contains("Flight: SQ638 09:40"))
        #expect(sent.conversation.contains { $0.text.contains("Found SQ638") })
    }

    @Test func aRefusedHandoffGoesBackToTheTaskItInterrupted() async throws {
        let state = CallState(), brain = HandoffFakeBrain(), body = HandoffFakeBody()
        body.acceptsLocalCommands = false
        brain.handoffReply = { HandoffResponse(ok: false, reason: "no_devices", id: $0.id) }
        brain.handler = { _, index in
            AsyncThrowingStream { feed in
                // The first is still thinking when the owner speaks.
                guard index > 0 else { return }
                feed.yield(#"{"do":"keys","keys":"cmd+s","expect":"Saved"}"# + "\n")
                feed.yield(#"{"do":"done","text":"Report finished."}"# + "\n")
                feed.finish()
            }
        }
        let call = MacCall(body: body, state: state, brain: brain, ears: HandoffFakeEars(), voice: HandoffFakeVoice(), handoffCloseDelay: 0)
        await call.start()
        defer { call.hangUp() }
        call.say("Finish the sales report")
        #expect(await waitFor(timeout: 3) { brain.turns.count == 1 })
        call.say("Continue on my iPhone")
        #expect(await waitFor(timeout: 3) { state.reply == "Report finished." })
        #expect(brain.sentHandoffs.first?.left == ["Finish: Finish the sales report"])
        #expect(brain.turns.last?.messages.last?.text.contains("Finish the sales report") == true)
    }
}

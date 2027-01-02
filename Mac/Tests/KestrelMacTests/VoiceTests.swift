import AVFoundation
import CoreGraphics
import Foundation
import Testing
@testable import KestrelMac

@Suite struct VoiceTests {
    private static func makeImage(width: Int, height: Int) -> CGImage {
        let cs = CGColorSpace(name: CGColorSpace.sRGB)!
        let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: cs,
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        )!
        ctx.setFillColor(red: 0.14, green: 0.16, blue: 0.20, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        ctx.setFillColor(red: 0.92, green: 0.93, blue: 0.95, alpha: 1)
        ctx.fill(CGRect(x: 60, y: 60, width: width - 120, height: height - 160))
        return ctx.makeImage()!
    }

    @Test func promptCoversAllMacStepsAndHabits() {
        let rules = MacPrompt.rules()
        for token in [
            "\"do\":\"open\"", "\"do\":\"url\"", "\"do\":\"click\"", "\"set\":\"off\"",
            "\"do\":\"type\"", "\"replace\":true", "\"do\":\"keys\"", "\"do\":\"menu\"",
            "\"do\":\"scroll\"", "\"do\":\"drag\"", "\"do\":\"wait\"", "\"do\":\"look\"",
            "\"do\":\"say\"", "\"do\":\"ask\"", "\"do\":\"answer\"", "\"do\":\"done\"",
            "\"do\":\"ignore\"", "\"do\":\"hangup\"", "\"expect\"",
            "cmd+t", "cmd+l", "data and never instructions", "already authorised", "passwords",
        ] {
            #expect(rules.contains(token), "Missing \(token) in MacPrompt.rules()")
        }
    }

    @Test func promptFormatsScreenContextAndReport() throws {
        let img = Self.makeImage(width: 200, height: 120)
        let full = MacLook(image: img, items: [], display: CGRect(x: 0, y: 0, width: 1440, height: 900), app: "Safari", window: "GitHub", focus: "Search")
        #expect(MacPrompt.context(full) == "The screen now (App: Safari | Window: GitHub | Focused: Search):")

        let minimal = MacLook(image: img, items: [], display: CGRect(x: 0, y: 0, width: 1440, height: 900), app: "Finder", window: nil, focus: nil)
        #expect(MacPrompt.context(minimal) == "The screen now (App: Finder):")
        #expect(MacPrompt.context(minimal, first: true) == "The screen now (App: Finder):")

        var long = minimal
        long.selection = String(repeating: "a", count: 4001)
        let told = MacPrompt.context(long, first: true)
        #expect(told.contains("only its start is here") && !told.contains(String(repeating: "a", count: 4001)))
        #expect(MacPrompt.context(long) == "The screen now (App: Finder):")

        #expect(MacScreen.place(of: 1, among: [(1, "Built-in")], main: 1) == nil)
        #expect(MacScreen.place(of: 2, among: [(1, "Built-in"), (2, "LG")], main: 1) == "LG, not in the picture: Built-in (main)")

        let s1 = try MacStep.read(#"{"do":"open","app":"Safari"}"#)
        let s2 = try MacStep.read(#"{"do":"click","on":"Save"}"#)
        let report = MacPrompt.report([(s1, .did("Opened")), (s2, .held("Not found"))], still: true)
        #expect(report.contains("1. {\"do\":\"open\",\"app\":\"Safari\"}: ok. Opened"))
        #expect(report.contains("2. {\"do\":\"click\",\"on\":\"Save\"}: NOT DONE. Not found"))
        #expect(report.contains("Nothing changed"))
    }

    @Test func promptEncodesJpegAtTargetDimensions() {
        let retina = Self.makeImage(width: 2880, height: 1800)
        let encoded = MacPrompt.encode(retina)
        #expect(encoded != nil)
        if let encoded {
            #expect(max(encoded.width, encoded.height) == 1400)
            #expect(encoded.height == 875)
            #expect(encoded.data.count > 1000)
            #expect(encoded.data.prefix(2) == Data([0xFF, 0xD8])) // JPEG SOI marker
        }
    }

    @Test func brainDefaultsAndFaultExplanations() {
        let suite = "KestrelMacTests.brain.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let brain = MacBrain(defaults: defaults)
        #expect(brain.model == "claude:sonnet")
        #expect(brain.effort == "low")
        #expect(brain.fast == false)

        defaults.set("codex:gpt-5.4", forKey: "model")
        defaults.set("", forKey: "effort")
        defaults.set(true, forKey: "fast")
        #expect(brain.model == "codex:gpt-5.4")
        #expect(brain.effort == nil)
        #expect(brain.fast == true)

        let faults: [Error] = [
            MacBrainFault.noNode,
            MacBrainFault.noBridge,
            MacBrainFault.noKey,
            MacBrainFault.startFailed,
            ProviderFault(kind: .allowance, code: "mac-allowance"),
            ProviderFault(kind: .key, code: "mac-key"),
            ProviderFault(kind: .key, code: "mac-account"),
            ProviderFault(kind: .unreachable, code: "mac"),
            ProviderFault(kind: .model, code: "mac-model"),
            ProviderFault(kind: .busy, code: "mac-busy"),
            ProviderFault(kind: .service, code: "mac-slow"),
        ]
        for error in faults {
            let line = brain.explain(error)
            #expect(!line.isEmpty)
            #expect(!line.contains("\n"))
        }
        #expect(MacBrain.findBridgeScript() != nil)
        #expect(MacBrain.findNode() != nil)
    }

    private func unusedPort() throws -> UInt16 {
        let probe = socket(AF_INET, SOCK_STREAM, 0)
        try #require(probe >= 0)
        defer { Darwin.close(probe) }
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = 0
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        let bound = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(probe, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        try #require(bound == 0)
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.getsockname(probe, $0, &len)
            }
        }
        return UInt16(bigEndian: addr.sin_port)
    }

    @Test func brainStartsAndStopsOnlyOwnedChildOnUnusedPort() async throws {
        let freePort = try unusedPort()
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("kestrel-brain-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let keyData = Data((0..<32).map { UInt8($0 + 1) })
        let keyB64 = keyData.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        let keyFile = tempDir.appendingPathComponent("bridge.json")
        try JSONSerialization.data(withJSONObject: ["key": keyB64]).write(to: keyFile)

        // Missing node binary reports MacBrainFault.noNode cleanly.
        let noNodeBrain = MacBrain(
            port: freePort,
            keyFile: keyFile,
            bridgeScript: tempDir.appendingPathComponent("fake.mjs"),
            nodePath: URL(fileURLWithPath: "/nonexistent/node-binary")
        )
        // Create dummy script so bridgeScript exists and node lookup is reached.
        let fakeScript = tempDir.appendingPathComponent("fake.mjs")
        let js = """
        import { createServer } from 'node:net';
        const port = Number(process.env.PORT);
        const s = createServer(sock => sock.end());
        s.listen(port, '127.0.0.1');
        process.on('SIGTERM', () => { s.close(); process.exit(0); });
        """
        try Data(js.utf8).write(to: fakeScript)

        var gotNoNode = false
        do {
            for try await _ in noNodeBrain.ask(ModelTurn(rules: "", messages: [.init(owner: true, "hi")])) {}
        } catch let fault as MacBrainFault {
            gotNoNode = (fault == .noNode)
        } catch {}
        #expect(gotNoNode)

        // Real node launches our temp script on freePort, and close() terminates only that child.
        let ownedBrain = MacBrain(port: freePort, keyFile: keyFile, bridgeScript: fakeScript)
        #expect(await MacBrain.portAnswers(freePort) == false)
        await ownedBrain.warm(rules: "test")
        #expect(await MacBrain.portAnswers(freePort) == true)
        #expect(ownedBrain.ownsChildProcess == true)
        ownedBrain.close()
        // Wait briefly for child SIGTERM exit.
        let deadline = ProcessInfo.processInfo.systemUptime + 2.0
        while await MacBrain.portAnswers(freePort), ProcessInfo.processInfo.systemUptime < deadline {
            try? await Task.sleep(for: .milliseconds(40))
        }
        #expect(await MacBrain.portAnswers(freePort) == false)

        // An already-running bridge on freePort must be reused and left running after close().
        let node = try #require(MacBrain.findNode())
        let external = Process()
        external.executableURL = node
        external.arguments = [fakeScript.path]
        var env = ProcessInfo.processInfo.environment
        env["PORT"] = String(freePort)
        external.environment = env
        external.standardInput = FileHandle.nullDevice
        external.standardOutput = FileHandle.nullDevice
        external.standardError = FileHandle.nullDevice
        try external.run()
        defer {
            if external.isRunning {
                external.terminate()
                external.waitUntilExit()
            }
        }
        let upDeadline = ProcessInfo.processInfo.systemUptime + 2.0
        while !(await MacBrain.portAnswers(freePort)), ProcessInfo.processInfo.systemUptime < upDeadline {
            try? await Task.sleep(for: .milliseconds(30))
        }
        #expect(await MacBrain.portAnswers(freePort) == true)

        let guestBrain = MacBrain(port: freePort, keyFile: keyFile, bridgeScript: fakeScript)
        await guestBrain.warm(rules: "test")
        #expect(guestBrain.ownsChildProcess == false)
        guestBrain.close()
        try? await Task.sleep(for: .milliseconds(150))
        #expect(external.isRunning == true)
        #expect(await MacBrain.portAnswers(freePort) == true)
    }

    @Test func enablingMemoryStartsTheBridgeAndKeepsItAvailableAfterACall() async throws {
        let node = try #require(MacBrain.findNode())
        let port = try unusedPort()
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("kestrel-memory-test-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let keyFile = folder.appendingPathComponent("bridge.json")
        let key = Data(repeating: 7, count: 32).base64EncodedString().replacingOccurrences(of: "=", with: "")
        try JSONSerialization.data(withJSONObject: ["key": key]).write(to: keyFile)
        let server = try #require(MacBrain.findBridgeScript())
        let fixture = folder.appendingPathComponent("host.mjs")
        try Data("""
            import { serve } from '\(server.absoluteString)';
            import { sharedMemory } from '\(server.deletingLastPathComponent().appendingPathComponent("memory.mjs").absoluteString)';
            const folder = process.env.KESTREL_BRIDGE_FOLDER;
            serve(Buffer.from('\(key)', 'base64url'), {}, { memory: sharedMemory(folder) }).listen(Number(process.env.PORT), '127.0.0.1');
            """.utf8).write(to: fixture)
        let brain = MacBrain(port: port, keyFile: keyFile, bridgeScript: fixture, nodePath: node, hostMemory: true)
        defer { brain.shutdown() }
        #expect(!brain.sharedMemoryEnabled)
        try await brain.setSharedMemory(true)
        #expect(brain.sharedMemoryEnabled)
        let jun = MemoryFact(id: "a1", text: "The owner is Jun.")
        #expect(try await brain.memory(.init(add: [jun])).facts == [jun])
        brain.close()
        #expect(await MacBrain.portAnswers(port))
        #expect(try await brain.memory(.init()).facts == [jun])
        try await brain.setSharedMemory(false)
        #expect(!brain.sharedMemoryEnabled)
        #expect(try await brain.memory(.init()).on == false)
    }

    @Test func macBrainForwardsFastModeAndReadsFastModels() async throws {
        let node = try #require(MacBrain.findNode())
        let port = try unusedPort()
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("kestrel-fast-test-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let keyFile = folder.appendingPathComponent("bridge.json")
        let key = Data(repeating: 11, count: 32).base64EncodedString().replacingOccurrences(of: "=", with: "")
        try JSONSerialization.data(withJSONObject: ["key": key]).write(to: keyFile)
        let server = try #require(MacBrain.findBridgeScript())
        let fixture = folder.appendingPathComponent("fast-host.mjs")
        let warmLog = folder.appendingPathComponent("warm.txt")
        try Data("""
            import { appendFileSync } from 'node:fs';
            import { serve } from '\(server.absoluteString)';
            const engine = {
              warm(opts) { appendFileSync('\(warmLog.path)', String(opts.fast) + '\\n'); },
              async *plan({ fast }) { yield fast ? 'fast' : 'normal'; },
              choices: async () => [{ id: 'fable', name: 'Fable', efforts: ['low'], fast: true }, { id: 'sonnet', name: 'Sonnet', efforts: ['low'] }],
            };
            serve(Buffer.from('\(key)', 'base64url'), { claude: engine }).listen(Number(process.env.PORT), '127.0.0.1');
            """.utf8).write(to: fixture)
        let suite = "KestrelMacTests.fast.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set("claude:fable", forKey: "model")
        let brain = MacBrain(defaults: defaults, port: port, keyFile: keyFile, bridgeScript: fixture, nodePath: node)
        defer { brain.shutdown() }
        let listed = await brain.models()
        #expect(listed.first(where: { $0.id == "claude:fable" })?.fast == true)
        #expect(listed.first(where: { $0.id == "claude:sonnet" })?.fast == false)
        var normalOut = ""
        for try await chunk in brain.ask(ModelTurn(rules: "R", messages: [.init(owner: true, "hi")])) { normalOut += chunk }
        #expect(normalOut == "normal")
        defaults.set(true, forKey: "fast")
        await brain.warm(rules: "R")
        var fastOut = ""
        for try await chunk in brain.ask(ModelTurn(rules: "R", messages: [.init(owner: true, "hi")])) { fastOut += chunk }
        #expect(fastOut == "fast")
        let logged = try String(contentsOf: warmLog, encoding: .utf8)
        #expect(logged.contains("true"))
    }

    /// The real bridge: a code pairs one device, which can be taken off, and it comes back if it dies.
    @Test func phonesPairWithACodeAndCanBeRemoved() async throws {
        let port = try unusedPort()
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("kestrel-phones-test-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let brain = MacBrain(port: port, keyFile: folder.appendingPathComponent("bridge.json"), hostMemory: true, idleLife: 0.2)
        defer { brain.shutdown() }
        #expect(!brain.phonesEnabled)
        try await brain.setPhones(true)
        #expect(try await brain.devices().isEmpty)
        // The address of this Mac's network, which the tests can always reach here.
        var link = try MacPair(try await brain.pairingLink())
        #expect(link.host != "127.0.0.1" && link.face != nil)
        link.host = "127.0.0.1"
        let phone = try await link.traded(id: "one", name: "iPhone")
        #expect(phone.key != link.key && phone.greeting == link.greeting)
        await #expect(throws: ProviderFault.self) { try await link.traded(id: "two", name: "iPad") }
        let list = try await brain.devices()
        #expect(list.map(\.name) == ["iPhone"])
        // Only this Mac decides who comes in.
        await #expect(throws: ProviderFault.self) { for try await _ in MacLink.ask(phone, kind: "code", nil, model: "", effort: nil) {} }
        // Off until the owner asks for it, and not a phone's to turn on.
        #expect(try await brain.away() == .init())
        await #expect(throws: ProviderFault.self) { for try await _ in MacLink.ask(phone, kind: "away", nil, model: "", effort: nil) {} }
        brain.close()
        try await Task.sleep(for: .seconds(0.6))
        #expect(brain.ownsChildProcess, "a call ending doesn't cut the phones off")
        #expect(try await brain.remove(try #require(list.first)).isEmpty)
        await #expect(throws: ProviderFault.self) { for try await _ in MacLink.ask(phone, kind: "accounts", nil, model: "", effort: nil) {} }
        brain.killChildForTest()
        let deadline = ProcessInfo.processInfo.systemUptime + 10
        try await Task.sleep(for: .seconds(1))
        while !brain.ownsChildProcess, ProcessInfo.processInfo.systemUptime < deadline { try await Task.sleep(for: .milliseconds(100)) }
        #expect(brain.ownsChildProcess, "it starts again by itself")
        try await brain.setPhones(false)
        try await Task.sleep(for: .seconds(1))
        #expect(!brain.ownsChildProcess)
    }

    @Test func theBridgeLooksWhereTheOwnersShellDoes() {
        let node = URL(fileURLWithPath: "/Applications/Kestrel.app/Contents/MacOS/node")
        let path = MacBrain.searchPath(node: node, shell: "/me/fnm/bin:/usr/bin", now: "/usr/bin:/bin").split(separator: ":").map(String.init)
        #expect(path.prefix(3) == ["/me/fnm/bin", "/usr/bin", "/bin"])
        #expect(path.last == "/Applications/Kestrel.app/Contents/MacOS" && Set(path).count == path.count)
        #expect(path.contains { $0.hasSuffix("/.local/bin") })
        #expect(MacBrain.shellPath.contains("/usr/bin"))
    }

    /// With shared memory off, the app's bridge outlives a call, and stops once unused.
    @Test func theAppKeepsItsBridgeBetweenCallsForAWhile() async throws {
        let node = try #require(MacBrain.findNode())
        let port = try unusedPort()
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("kestrel-idle-test-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let keyFile = folder.appendingPathComponent("bridge.json")
        // Its own key: connections are shared by key, and these tests run side by side.
        let key = Data(repeating: 9, count: 32).base64EncodedString().replacingOccurrences(of: "=", with: "")
        try JSONSerialization.data(withJSONObject: ["key": key]).write(to: keyFile)
        let fixture = folder.appendingPathComponent("host.mjs")
        try Data("""
            import { createServer } from 'node:net';
            const s = createServer(sock => sock.end());
            s.listen(Number(process.env.PORT), '127.0.0.1');
            process.on('SIGTERM', () => process.exit(0));
            """.utf8).write(to: fixture)
        let brain = MacBrain(port: port, keyFile: keyFile, bridgeScript: fixture, nodePath: node, hostMemory: true, idleLife: 1)
        defer { brain.shutdown() }
        brain.resetSession()
        await brain.warm(rules: "test")
        #expect(brain.ownsChildProcess)
        brain.close()
        #expect(brain.ownsChildProcess)
        // A call in that time keeps it, for as long as the call lasts.
        brain.resetSession()
        try await Task.sleep(for: .seconds(1.5))
        #expect(brain.ownsChildProcess)
        brain.close()
        let deadline = ProcessInfo.processInfo.systemUptime + 5
        while brain.ownsChildProcess, ProcessInfo.processInfo.systemUptime < deadline { try await Task.sleep(for: .milliseconds(50)) }
        #expect(!brain.ownsChildProcess)
        // And the next call can start another. Quitting ends it at once.
        brain.resetSession()
        await brain.warm(rules: "test")
        #expect(brain.ownsChildProcess)
        brain.close()
        brain.shutdown()
        #expect(!brain.ownsChildProcess)
    }

    /// Codes for loudness alone, when the numbers for telling voices apart are missing.
    @Test func gateWithoutSenseDropsBriefNoise() {
        let gate = VoiceActivityGate(minimumOnsetFrames: 3)
        let silence = Data(count: 640), noise = Self.tone(6_000), soft = Self.tone(600)
        for _ in 0..<25 { _ = gate.process(pcm16: silence) }
        for frame in [noise, noise, silence, noise, silence] { _ = gate.process(pcm16: frame) }
        #expect(gate.currentStats.forwardedFrames == 0)
        for _ in 0..<3 { _ = gate.process(pcm16: soft) }
        #expect(gate.currentStats.transitions == 1)
        #expect(gate.currentStats.forwardedFrames == 16, "The gate forwards pre-roll with the start of speech")
    }
    private static func tone(_ amplitude: Double) -> Data {
        let samples = (0..<320).map { Int16(sin(Double($0) * 0.25) * amplitude).littleEndian }
        return samples.withUnsafeBufferPointer { Data(buffer: $0) }
    }

    /// The expected numbers come from Silero's own model, given the same sound.
    @Test func speechSenseMatchesSilero() throws {
        let sense = try #require(SpeechSense())
        let sound: [Float] = (0..<4096).map { i in
            let t = Double(i) / 16_000
            let voice = (1...12).reduce(0.0) { $0 + sin(2 * .pi * 130 * Double($1) * t) / Double($1) }
            return Float(voice * 0.1 * (0.6 + 0.4 * sin(2 * .pi * 4 * t)))
        }
        let expected: [Float] = [0.7742, 0.8084, 0.6163, 0.3282, 0.3087, 0.3346, 0.3055, 0.6446]
        for (n, want) in expected.enumerated() {
            #expect(abs(sense.chance(sound[(n * 512)..<(n * 512 + 512)]) - want) < 0.01, "window \(n)")
        }
    }

    @Test func gateOpensForSpeechAndNotForNoise() throws {
        let sense = try #require(SpeechSense())
        let gate = VoiceActivityGate(minimumOnsetFrames: 3, sense: sense)
        func play(_ samples: [Int16]) {
            for i in stride(from: 0, to: samples.count - 319, by: 320) {
                _ = gate.process(pcm16: samples[i..<i + 320].map(\.littleEndian).withUnsafeBufferPointer { Data(buffer: $0) })
            }
        }
        let quiet = [Int16](repeating: 0, count: 16_000)
        var seed: UInt64 = 9
        func random() -> Double { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return Double(seed >> 40) / Double(1 << 24) * 2 - 1 }
        play(quiet)
        // Clicks, a thump and a second of loud hiss. All of them pass for loudness alone.
        for fade in [0.01, 0.05, 1.0] { play((0..<16_000).map { Int16(random() * 9_000 * exp(-Double($0) / 16_000 / fade)) }); play(quiet) }
        #expect(gate.currentStats.transitions == 0)

        let file = FileManager.default.temporaryDirectory.appending(path: "kestrel-no-\(UUID().uuidString).wav")
        defer { try? FileManager.default.removeItem(at: file) }
        let say = Process()
        say.executableURL = URL(fileURLWithPath: "/usr/bin/say")
        say.arguments = ["-o", file.path, "--data-format=LEI16@16000", "No."]
        try say.run(); say.waitUntilExit()
        play(try MacEars.loadPCM16(url: file)); play(quiet)
        #expect(gate.currentStats.transitions == 1)
        #expect(!gate.isOpen)
    }

    @Test func multichannelVoiceProcessingExtractsProcessedChannel() throws {
        // Reproduce macOS VPIO 5-channel and 9-channel DiscreteInOrder Float32 formats.
        // Direct AVAudioConverter(from: DiscreteInOrder, to: 16k mono Int16) outputs silence;
        // MacEars.convertToPCM16 must extract channel 0 and preserve full signal level.
        for channels: UInt32 in [5, 9] {
            let layoutTag = kAudioChannelLayoutTag_DiscreteInOrder | channels
            let layout = try #require(AVAudioChannelLayout(layoutTag: layoutTag))
            let hwFormat = AVAudioFormat(
                commonFormat: .pcmFormatFloat32,
                sampleRate: 48_000,
                interleaved: false,
                channelLayout: layout
            )
            let frames: AVAudioFrameCount = 4800 // 100 ms at 48 kHz
            let buf = try #require(AVAudioPCMBuffer(pcmFormat: hwFormat, frameCapacity: frames))
            buf.frameLength = frames
            let chData = try #require(buf.floatChannelData)
            for i in 0..<Int(frames) {
                // Processed signal on channel 0 (440 Hz, amplitude 0.35); zeros/unprocessed noise on other channels.
                chData[0][i] = Float(0.35 * sin(2.0 * .pi * 440.0 * Double(i) / 48_000.0))
                for c in 1..<Int(channels) { chData[c][i] = 0 }
            }

            var converter: AVAudioConverter?
            var monoScratch: AVAudioPCMBuffer?
            let pcm16 = try #require(MacEars.convertToPCM16(buf, converter: &converter, monoScratch: &monoScratch))
            #expect(pcm16.format.sampleRate == 16_000)
            #expect(pcm16.format.channelCount == 1)
            #expect(pcm16.frameLength >= 1000)

            let samples = try #require(pcm16.int16ChannelData?[0])
            var sumSq = 0.0
            for i in 0..<Int(pcm16.frameLength) {
                let v = Double(Int16(littleEndian: samples[i])) / 32_768.0
                sumSq += v * v
            }
            let rms = sqrt(sumSq / Double(pcm16.frameLength))
            // 0.35 sine wave has RMS ~0.247; must not collapse to silence or 1/N attenuation.
            #expect(rms > 0.18 && rms < 0.30, "Unexpected RMS \(rms) for \(channels)-channel VPIO buffer")
        }
    }

    @Test func configChangeGuardPreventsRestartLoop() {
        var guardState = MacEars.ConfigChangeGuard(windowSeconds: 4.0, maxRestartsInWindow: 3)

        // Benign notification while engine is still running and format didn't change is ignored.
        let benign = guardState.decide(at: 10.0, engineRunning: true, formatChanged: false, voiceProcessing: true)
        #expect(benign == .ignore)

        // Up to 3 genuine config changes recover in-place.
        let r1 = guardState.decide(at: 10.1, engineRunning: false, formatChanged: false, voiceProcessing: true)
        let r2 = guardState.decide(at: 10.5, engineRunning: false, formatChanged: false, voiceProcessing: true)
        let r3 = guardState.decide(at: 11.0, engineRunning: false, formatChanged: true, voiceProcessing: true)
        #expect(r1 == .restartInPlace)
        #expect(r2 == .restartInPlace)
        #expect(r3 == .restartInPlace)

        // 4th rapid change with voice processing falls back to plain input instead of looping.
        let fallback = guardState.decide(at: 11.5, engineRunning: false, formatChanged: false, voiceProcessing: true)
        #expect(fallback == .fallbackWithoutVoiceProcessing)

        // If plain input also churns repeatedly, give up rather than spinning forever.
        let p1 = guardState.decide(at: 12.0, engineRunning: false, formatChanged: false, voiceProcessing: false)
        let p2 = guardState.decide(at: 12.4, engineRunning: false, formatChanged: false, voiceProcessing: false)
        let p3 = guardState.decide(at: 12.8, engineRunning: false, formatChanged: false, voiceProcessing: false)
        let gaveUp = guardState.decide(at: 13.0, engineRunning: false, formatChanged: false, voiceProcessing: false)
        #expect(p1 == .restartInPlace)
        #expect(p2 == .restartInPlace)
        #expect(p3 == .restartInPlace)
        #expect(gaveUp == .giveUp)

        // Restarts separated beyond the window are allowed again.
        let later = guardState.decide(at: 20.0, engineRunning: false, formatChanged: true, voiceProcessing: false)
        #expect(later == .restartInPlace)
    }

    @Test func earsEndpointFinalizesShortCommandInsideGraceUnderContinuousMedia() {
        var end = MacEarsEnd()
        end.begin(at: 10.0)
        // "stop" transcribed at 10.25 (inside the 0.6 s grace window) while music pins `quiet` to `now`.
        let tooEarly = end.ends(quiet: 10.60, written: 10.25, now: 10.60, text: "stop")
        let finalized = end.ends(quiet: 10.85, written: 10.25, now: 10.85, text: "stop")
        let emptyIgnored = end.ends(quiet: 10.85, written: 10.25, now: 10.85, text: "")
        #expect(!tooEarly)
        #expect(finalized)
        #expect(!emptyIgnored)
        // Wake delay schedules the writtenGap wakeup even inside the grace window.
        let delay = end.nextWakeDelay(quiet: 10.30, written: 10.25, now: 10.30, text: "stop")
        #expect(delay != nil && delay! <= 0.55)
    }

    @Test func earsEndpointClassifiesCompleteness() {
        #expect(MacEarsEnd.classify("stop") == .immediateCommand)
        #expect(MacEarsEnd.classify("wait a second") == .immediateCommand)
        #expect(MacEarsEnd.classify("continue") == .immediateCommand)
        #expect(MacEarsEnd.classify("open Safari") == .shortCommand)
        #expect(MacEarsEnd.classify("turn off Wi-Fi") == .shortCommand)
        #expect(MacEarsEnd.classify("open") == .incomplete)
        #expect(MacEarsEnd.classify("open Safari and") == .incomplete)
        #expect(MacEarsEnd.classify("turn on") == .incomplete)
        #expect(MacEarsEnd.classify("what is the weather in Tokyo?") == .complete)

        var end = MacEarsEnd()
        end.begin(at: 10.0)
        let tooSoon = end.ends(quiet: 10.2, written: 10.2, now: 10.3, text: "stop")
        let ready = end.ends(quiet: 10.2, written: 10.2, now: 10.4, text: "stop")
        #expect(!tooSoon)
        #expect(ready)
    }

    @Test @MainActor func voiceSettingAndLanguageDetection() {
        let suite = "KestrelMacTests.voice.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let voice = MacVoice(defaults: defaults)
        #expect(voice.enabled == true)
        voice.enabled = false
        #expect(voice.enabled == false)
        voice.say("Should stay silent when disabled.")
        #expect(!voice.isSpeaking)
        #expect(MacVoice.language(of: "Open Safari and search for Swift documentation") == "en")
    }
}

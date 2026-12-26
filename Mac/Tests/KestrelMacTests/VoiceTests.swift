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

        defaults.set("codex:gpt-5.4", forKey: "model")
        defaults.set("", forKey: "effort")
        #expect(brain.model == "codex:gpt-5.4")
        #expect(brain.effort == nil)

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

    @Test func brainStartsAndStopsOnlyOwnedChildOnUnusedPort() async throws {
        // Reserve an ephemeral free loopback port without touching port 8765.
        let probe = socket(AF_INET, SOCK_STREAM, 0)
        #expect(probe >= 0)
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
        #expect(bound == 0)
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.getsockname(probe, $0, &len)
            }
        }
        let freePort = UInt16(bigEndian: addr.sin_port)
        Darwin.close(probe)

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
        ownedBrain.close()
        // Wait briefly for child SIGTERM exit.
        let deadline = ProcessInfo.processInfo.systemUptime + 2.0
        while await MacBrain.portAnswers(freePort), ProcessInfo.processInfo.systemUptime < deadline {
            try? await Task.sleep(for: .milliseconds(40))
        }
        #expect(await MacBrain.portAnswers(freePort) == false)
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

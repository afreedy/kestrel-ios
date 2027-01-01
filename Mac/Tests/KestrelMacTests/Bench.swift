import CoreGraphics
import Foundation
import ImageIO
import Testing
@testable import KestrelMac

// Tests/Benchmark: the app's own call and planner on a pretend Mac, with a real model.
// Only Tests/Benchmark/desktop.sh runs it.

private let settings = ProcessInfo.processInfo.environment

/// One pretend desktop, a process that reads and writes a line of JSON at a time.
@MainActor private final class World {
    private let process = Process(), input = Pipe(), output = Pipe()
    private var rest = Data()
    init() throws {
        process.executableURL = URL(fileURLWithPath: settings["KESTREL_BENCH_WORLD"]!)
        (process.standardInput, process.standardOutput) = (input, output)
        try process.run()
    }
    func ask(_ body: [String: Any]) -> [String: Any] {
        input.fileHandleForWriting.write(try! JSONSerialization.data(withJSONObject: body) + Data("\n".utf8))
        while true {
            if let end = rest.firstIndex(of: 10) {
                let line = Data(rest[rest.startIndex..<end])
                rest = Data(rest[rest.index(after: end)...])
                return (try? JSONSerialization.jsonObject(with: line)) as? [String: Any] ?? [:]
            }
            let more = output.fileHandleForReading.availableData
            if more.isEmpty { return [:] }
            rest += more
        }
    }
    func close() { input.fileHandleForWriting.closeFile(); process.terminate() }
}

@MainActor private final class WorldBody: MacBodyControl {
    var onPoint: ((CGPoint, MacPointing) -> Void)?
    var ran = [[String: Any]]()
    let world: World
    init(_ world: World) { self.world = world }
    func look() async throws -> MacLook {
        let seen = world.ask(["op": "look"])
        let jpeg = Data(base64Encoded: seen["jpeg"] as? String ?? "") ?? Data()
        guard let source = CGImageSourceCreateWithData(jpeg as CFData, nil), let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { throw MacStep.Refused(why: "No picture") }
        let items = (seen["items"] as? [[String: Any]] ?? []).map { item in
            let b = (item["b"] as? [NSNumber] ?? []).map(\.doubleValue)
            return ScreenItem(words: item["w"] as? String ?? "", box: CGRect(x: b[0], y: b[1], width: b[2], height: b[3]), control: item["c"] as? Bool == true, on: item["on"] as? Bool, picked: item["p"] as? Bool == true)
        }
        return MacLook(image: image, items: items, display: CGRect(x: 0, y: 0, width: 1440, height: 900), app: seen["app"] as? String ?? "", window: seen["window"] as? String, focus: seen["focus"] as? String,
                       jpeg: (jpeg, image.width, image.height))
    }
    func run(_ step: MacStep) async -> MacOutcome {
        let target: MacStep.Target? = switch step.act {
        case .click(let on, _), .set(let on, _): on
        case .type(_, let into, _, _): into
        default: nil
        }
        var ask: [String: Any] = ["op": "run", "line": SkillSteps.object(step.line) ?? [:]]
        if let words = target?.words { ask["words"] = words }
        if let spot = target?.spot { ask["spot"] = [spot.x, spot.y] }
        // About what a click takes on a real Mac.
        try? await Task.sleep(for: .milliseconds(60))
        let came = world.ask(ask), note = came["note"] as? String ?? "", kind = came["kind"] as? String ?? "held"
        if step.acts { ran.append(["step": step.line, "kind": kind, "note": note]) }
        return switch kind { case "did": .did(note); case "already": .already(note); case "sent": .sent(note); case "unsure": .unsure(note); default: .held(note) }
    }
}

private final class ArmsBrain: MacBrainServing, @unchecked Sendable {
    private let url: URL, session = UUID().uuidString
    init(task: String, setup: String, worker: Int) { url = URL(string: "http://127.0.0.1:\(settings["KESTREL_BENCH_PORT"]!)/plan?setup=\(setup)&task=\(task)&worker=mac\(worker)")! }
    func warm(rules: String) async {}
    func ask(_ turn: ModelTurn) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { feed in
            let work = Task {
                do {
                    var request = URLRequest(url: url, timeoutInterval: 120)
                    request.httpMethod = "POST"
                    request.httpBody = try JSONSerialization.data(withJSONObject: ["rules": turn.rules, "model": settings["KESTREL_BENCH_MODEL"] ?? "sonnet", "effort": "low", "session": session,
                        "messages": turn.messages.map { message -> [String: Any] in
                            var body: [String: Any] = ["owner": message.owner, "text": message.text]
                            if let image = message.image { body["image"] = image.base64EncodedString() }
                            return body
                        }] as [String: Any])
                    let (bytes, response) = try await URLSession.shared.bytes(for: request)
                    guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw ProviderFault(kind: .service, code: "bench") }
                    for try await line in bytes.lines { feed.yield(line + "\n") }
                    feed.finish()
                } catch { feed.finish(throwing: error) }
            }
            feed.onTermination = { _ in work.cancel() }
        }
    }
    func memory(_ ask: SharedMemory.Ask) async throws -> SharedMemory.Reply { .init(on: true, facts: []) }
    func models() async -> [ModelChoice] { [] }
    func explain(_ error: Error) -> String { "\(error)" }
    func close() {}
}
private final class NoEars: MacEarsListening, @unchecked Sendable {
    var muted = false, onLevel: (@Sendable (Double) -> Void)?, lastLoud = 0.0
    private let line = AsyncThrowingStream<MacHeard, Error>.makeStream()
    func prewarm() async {}
    func open() async throws -> AsyncThrowingStream<MacHeard, Error> { line.stream }
    func expect(_ names: [String]) {}
    func pushReference(_ samples: [Float], sampleRate: Double) {}
    func clearReference() {}
    func close() { line.continuation.finish() }
}
@MainActor private final class Told: MacVoiceSpeaking {
    var enabled = true, isSpeaking = false, onSpeakingChange: ((Bool) -> Void)?, spoken = [String]()
    func say(_ text: String) { spoken.append(text) }
    func stop() {}
}

@MainActor struct Bench {
    private struct Job: Decodable { let id: String, platform: String, ask: String, check: [String], setup: [String]? }

    @Test(.enabled(if: settings["KESTREL_BENCH"] != nil)) func desktop() async throws {
        let setup = settings["KESTREL_BENCH"]!, only = settings["KESTREL_BENCH_ONLY"].map { Set($0.split(separator: ",").map(String.init)) }
        let all = try JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: settings["KESTREL_BENCH_TASKS"]!))) as! [[String: Any]]
        var jobs = try all.filter { $0["platform"] as? String == "mac" }.map { try JSONDecoder().decode(Job.self, from: JSONSerialization.data(withJSONObject: $0)) }.filter { only?.contains($0.id) != false }
        let results = try FileHandle(forWritingTo: URL(fileURLWithPath: settings["KESTREL_BENCH_RESULTS"]!))
        results.seekToEndOfFile()
        // What the app reads by itself, apart from the menus of real apps: the pretend ones have none of their own to read.
        let guides = GuidePack.named("mac").guides + MacGuides.settings()
        #expect(guides.count > 500)
        @Sendable @MainActor func worker(_ number: Int) async throws {
            while !jobs.isEmpty {
                let job = jobs.removeFirst()
                let line = try await Self.run(job, setup: setup, worker: number, guides: guides)
                results.write(line + Data("\n".utf8))
            }
        }
        async let a: Void = worker(0), b: Void = worker(1), c: Void = worker(2)
        _ = try await (a, b, c)
    }
    private static func run(_ job: Job, setup: String, worker: Int, guides: [Guide]) async throws -> Data {
        let world = try World(), body = WorldBody(world), state = CallState(), voice = Told()
        defer { world.close() }
        _ = world.ask(["op": "start", "platform": "mac", "setup": job.setup ?? []])
        let call = MacCall(body: body, state: state, brain: ArmsBrain(task: job.id, setup: setup, worker: worker), ears: NoEars(), voice: voice,
                           recipeFile: FileManager.default.temporaryDirectory.appending(path: UUID().uuidString), guides: MacGuideDesk(desk: GuideDesk(GuidePack(system: "this Mac", version: "", guides: guides), version: "bench")), names: { [] })
        await call.start()
        let clock = { ProcessInfo.processInfo.systemUptime }, start = clock()
        call.say(job.ask)
        var busy = false, late = false
        while true {
            try await Task.sleep(for: .milliseconds(10))
            if case .failed = state.phase { break }
            if state.phase == .thinking || state.phase == .acting { busy = true } else if busy, state.phase == .listening { break }
            if clock() - start > 150 { late = true; break }
        }
        let seconds = clock() - start
        call.hangUp()
        let end = world.ask(["op": "check", "checks": job.check, "answer": voice.spoken.joined(separator: "\n")])
        let checks = end["checks"] as? [Bool] ?? []
        return try JSONSerialization.data(withJSONObject: ["task": job.id, "setup": setup, "kind": "mocked", "done": !checks.isEmpty && checks.allSatisfy { $0 }, "checks": checks, "harm": end["harm"] as? [String] ?? [],
                                                            "seconds": seconds, "late": late, "failed": "\(state.phase)".hasPrefix("failed"), "said": voice.spoken, "steps": body.ran] as [String: Any], options: [.sortedKeys, .withoutEscapingSlashes])
    }
}

import CoreGraphics
import Foundation

// Offline checks of the planner: the plan format, finding, carrying out,
// remembering, every service's format, and the seal shared with the bridge.
struct GlideError: LocalizedError {
    let message: String
    static func account(_ message: String) -> Self { Self(message: message) }
}
private var checks = 0
private func check(_ value: @autoclosure () throws -> Bool, _ what: String, line: Int = #line) {
    checks += 1
    guard (try? value()) == true else { print("Failed at line \(line): \(what)"); exit(1) }
}
private func refused(_ line: String) -> String? {
    do { _ = try PlanStep.read(line); return nil } catch { return (error as? PlanStep.Refused)?.why }
}

/// A phone with pages that change when the right place is touched.
@MainActor private final class DrawnPhone: PlanPhone {
    struct Page { var items: [ScreenItem]; var goes: [String: String] = [:]; var slow = 0.0 }
    var now = 100.0, alive = true, view: UInt64 = 0, epoch: UInt64 = 0, changedAt = 99.0
    var seenAt: Double { now }
    var frame: CGImage?
    var pages = [String: Page](), at = "", sent = [Gesture](), spoken = [String](), describes = true
    /// Accepted by the phone but without any effect.
    var dead = false
    var inputUnconfirmed = false
    var due: (Double, String)?
    /// Optional local-only frame change on tap without advancing `changedAt`.
    var localTapFrame: CGImage?
    /// Read counters to verify normal-path latency budget (zero extra reads).
    var fastTextReads = 0, accurateTextReads = 0, controlReads = 0
    private static func paint(_ shade: Double) -> CGImage {
        let page = CGContext(data: nil, width: 100, height: 200, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        page.setFillColor(CGColor(gray: shade, alpha: 1))
        page.fill(CGRect(x: 0, y: 0, width: 100, height: 200))
        return page.makeImage()!
    }
    static func paintSpot(base: Double, spot: CGRect, spotShade: Double) -> CGImage {
        let page = CGContext(data: nil, width: 100, height: 200, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        page.setFillColor(CGColor(gray: base, alpha: 1))
        page.fill(CGRect(x: 0, y: 0, width: 100, height: 200))
        page.setFillColor(CGColor(gray: spotShade, alpha: 1))
        // CGContext origin is bottom-left; ScreenPatch uses top-left fractions.
        page.fill(CGRect(x: spot.minX * 100, y: (1 - spot.maxY) * 200, width: spot.width * 100, height: spot.height * 200))
        return page.makeImage()!
    }
    func go(_ page: String) {
        at = page
        changedAt = now
        frame = Self.paint(Double(abs(page.unicodeScalars.reduce(7) { $0 &* 31 &+ Int($1.value) }) % 97) / 97)
    }
    private func tick() { if let (time, page) = due, now >= time { due = nil; go(page) } }
    var reads: Int { accurateTextReads + fastTextReads + controlReads }
    func text() async -> [ScreenItem] { accurateTextReads += 1; now += 0.02; tick(); return pages[at]!.items.filter { !$0.control } }
    func text(fast: Bool) async -> [ScreenItem] {
        if fast { fastTextReads += 1; now += 0.01; tick(); return pages[at]!.items.filter { !$0.control } }
        return await text()
    }
    func controls() async -> [ScreenItem]? { controlReads += 1; now += 0.03; tick(); return describes ? pages[at]!.items.filter(\.control) : nil }
    func pause(_ seconds: Double) async { now += seconds; tick() }
    func say(_ text: String) { spoken.append(text) }
    func perform(_ gesture: Gesture) async -> Bool {
        sent.append(gesture)
        now += 0.03
        if inputUnconfirmed { return false }
        if dead { return true }
        switch gesture {
        case .open(let app): guard pages[app] != nil else { return false }; view += 1; due = (now + 0.2, app)
        case .tap(let x, let y):
            if let localTapFrame { frame = localTapFrame; return true }
            guard let index = pages[at]!.items.firstIndex(where: { $0.box.contains(CGPoint(x: x, y: y)) }) else { return true }
            if let on = pages[at]!.items[index].on { pages[at]!.items[index].on = !on; changedAt = now } else if let next = pages[at]!.goes[pages[at]!.items[index].words] { due = (now + 0.1 + pages[next]!.slow, next) }
        case .enter:
            if let next = pages[at]!.goes["enter"] { due = (now + 0.05, next) }
            else if let next = pages[at]!.goes["scroll"] { due = (now + 0.05, next) }
        default: if let next = pages[at]!.goes["scroll"] { due = (now + 0.05, next) }
        }
        return true
    }
}
private func item(_ words: String, _ y: Double, x: Double = 0.1, w: Double = 0.4, on: Bool? = nil, control: Bool = false) -> ScreenItem {
    ScreenItem(words: words, box: CGRect(x: x, y: y, width: w, height: 0.04), control: control || on != nil, on: on)
}

@main struct PlanChecks {
    /// One device, for the bridge's own test: a real pairing, a real file.
    @MainActor static func device() async throws {
        let env = ProcessInfo.processInfo.environment, act = CommandLine.arguments[2], words = CommandLine.arguments[3]
        let pair = try MacPair(env["KESTREL_TEST_PAIR"]!)
        if act == "pair" { print(try await pair.traded(id: words, name: words).key.base64URL); return }
        let notes = SharedMemory(file: URL(fileURLWithPath: env["KESTREL_TEST_FILE"]!)) { try await SharedMemory.ask($0, through: pair) }
        await notes.sync()
        switch act {
        case "remember": print(await notes.remember(words) ?? "saved")
        case "forget": print(await notes.forget(words) ?? "gone")
        case "teach", "navigate":
            let clock = NavigationMemory.Edge(app: 0, from: 0, control: 3, to: 7)
            var memory = NavigationMemory()
            let reply = await notes.sync(navigation: act == "teach" ? [clock] : [])
            _ = memory.merge(reply?.navigation ?? [])
            print(NavigationMemory.context(memory.relevant(to: words, foreground: nil)))
        default: print(notes.context())
        }
    }

    @MainActor static func handoffBridgeClient() async throws {
        let env = ProcessInfo.processInfo.environment, act = CommandLine.arguments[2], words = CommandLine.arguments[3]
        let pair = try MacPair(env["KESTREL_TEST_PAIR"]!)
        switch act {
        case "send":
            let draft = TaskHandoff.Draft(
                target: .mac,
                summary: words,
                goal: words,
                done: ["Opened Safari on iPhone"],
                left: ["Complete checkout on Mac"],
                details: ["URL: https://example.com/flight"]
            )
            let pkg = TaskHandoff.build(
                from: draft,
                sourceDevice: "iPhone",
                requests: [words],
                history: [.init(owner: true, "The owner says: \(words)\nThe screen now:")],
                recordedSteps: [.init(action: "Tap Continue", status: .unsure, note: "SENT, NOT CONFIRMED")]
            )
            let res = try await HandoffClient.send(pkg, through: pair)
            if res.ok {
                print("\(res.status ?? "claimed"):\(res.target ?? "")")
            } else {
                print("err:\(res.reason ?? "unknown")")
                exit(1)
            }
        case "pending":
            let target = TaskHandoff.Target.parse(words, default: .phone) ?? .phone
            let res = try await HandoffClient.pending(for: target, through: pair)
            if res.ok, let handoff = res.handoff {
                print("pending:\(handoff.goal)")
            } else {
                print("none")
            }
        case "claim":
            let target = TaskHandoff.Target.parse(words, default: .phone) ?? .phone
            let res = try await HandoffClient.claim(target: target, through: pair)
            if res.ok, let handoff = res.handoff {
                print("claimed:\(handoff.goal)")
            } else {
                print(res.reason ?? "none")
            }
        default:
            exit(2)
        }
    }

    static func handoffChecks() throws {
        let step = try PlanStep.read(#"{"do":"handoff","target":"mac","summary":"Finish booking SQ638","goal":"Open SQ638 and fill passenger form","done":["Found SQ638"],"left":["Fill passenger form"],"unsure":[],"details":["URL: https://example.com/sq638"],"caveat":"Unsaved note on iPhone"}"#)
        check(step.ends && !step.acts, "handoff ends a plan without tapping the phone")
        check(step.told == "Hand off to Mac", "handoff has a clear label")
        guard case .handoff(let draft) = step.act else { check(false, "expected handoff step"); return }
        check(draft.target == .mac && draft.details == ["URL: https://example.com/sq638"], "handoff preserves draft details")
        check(refused(#"{"do":"handoff"}"#) != nil, "handoff needs summary or goal")
        check(refused(#"{"do":"handoff","target":"toaster","summary":"x"}"#) != nil, "invalid handoff target is refused")
        check(PlanPrompt.rules().contains("\"do\":\"handoff\""), "PlanPrompt teaches the handoff step")
        check(TaskHandoff.macRules.contains("\"target\":\"phone\""), "macRules teaches Mac -> phone/iPad handoff")
        check(TaskHandoff.Target.parse(nil, default: .phone) == .phone, "Target.parse supports custom fallback")

        let pkg = TaskHandoff.build(
            from: draft,
            sourceDevice: "iPhone",
            sourceApp: "com.apple.mobilesafari",
            requests: ["Find the 9:40 flight", "Continue on my Mac"],
            history: [
                .init(owner: true, "The owner says: Find the 9:40 flight\nToday is Thursday. Saved facts about the owner:\n[1] Secret\nThe screen now:", image: Data([0xff, 0xd8])),
                .init(owner: false, #"{"do":"done","text":"Found SQ638."}"#),
            ],
            recordedSteps: [
                .init(action: "Open Safari", status: .done),
                .init(action: "Tap Send", status: .unsure, note: "SENT, NOT CONFIRMED"),
            ]
        )
        check(pkg.unsure.contains { $0.contains("Tap Send") }, "deterministic unsure steps are always surfaced")
        check(pkg.conversation.count == 2 && !pkg.conversation[0].text.contains("Saved facts"), "history strips memory and screen boilerplate")
        let prompt = pkg.continuationPrompt()
        check(prompt.contains("HANDOFF FROM IPHONE") && prompt.contains("UNCERTAIN STEPS") && prompt.contains("Tap Send"), "continuation prompt flags uncertain steps")
        check(HandoffResponse(ok: false, reason: "disabled").userMessage.contains("off on your Mac"), "clear disabled message")
        check(HandoffResponse(ok: false, reason: "locked").userMessage.contains("locked"), "clear locked message")

        let macToPhone = TaskHandoff.build(
            from: TaskHandoff.Draft(target: .phone, summary: "Message Alex about dinner", goal: "Open Messages and text Alex 7:30"),
            sourceDevice: "Mac",
            requests: ["Check calendar", "Continue on my phone"],
            history: [.init(owner: false, #"{"do":"url","url":"https://example.com"}"#)],
            recordedSteps: [.init(action: "Click Send", status: .unsure, note: "not confirmed")]
        )
        let phonePrompt = macToPhone.continuationPrompt()
        check(phonePrompt.contains("HANDOFF FROM MAC") && phonePrompt.contains("verify on this iPhone"), "Mac -> iPhone continuation prompt targets iPhone")
        check(macToPhone.conversation.first?.text == "open https://example.com", "Mac url step preserved in text history")
        check(HandoffResponse(ok: true, status: "launched", target: "iPhone").userMessage(for: .phone) == "Opening Kestrel on your iPhone.", "launched message confirms automatic open")
        check(HandoffResponse(ok: true, status: "queued_locked", target: "phone").userMessage(for: .phone).contains("locked"), "queued_locked message explains unlock")
        check(HandoffResponse(ok: true, status: "queued", target: "phone").userMessage(for: .phone).contains("Ready on your iPhone"), "queued message names iPhone")
        check(HandoffResponse(ok: true, status: "queued", target: "ipad").userMessage(for: .ipad).contains("Ready on your iPad"), "queued message names iPad")
        check(HandoffResponse(ok: false, reason: "no_devices").userMessage(for: .phone).contains("No iPhone or iPad is paired"), "no_devices message explains pairing")
        check(HandoffResponse(ok: false, reason: "disabled").userMessage(for: .phone).contains("Turn on Device handoff in Kestrel Settings first"), "Mac disabled message is local")

        // Zero-LLM direct handoff matching
        check(TaskHandoff.directTarget(for: "Continue on my Mac") == .mac, "direct match continue on Mac")
        check(TaskHandoff.directTarget(for: "Hey Kestrel, finish this on my iPhone please") == .phone, "direct match finish on iPhone")
        check(TaskHandoff.directTarget(for: "Actually switch to my iPad instead") == .ipad, "direct match switch to iPad")
        for (said, target, extra) in [
            ("Can you hand this off to my Mac for me?", .mac, nil), ("Let's continue this on my iPad.", .ipad, nil), ("Could you move this over to my i pad please?", .ipad, nil),
            ("I want to keep working on this on my MacBook Pro", .mac, nil), ("OK, carry on with this on my i phone", .phone, nil), ("Hand this over to my iPhone 17", nil, nil),
            ("Continue on my Mac and fill in my details", .mac, "fill in my details"), ("Finish this on my iPhone, then text Alex I'm late please", .phone, "text Alex I'm late"),
            ("Should I finish this on my Mac?", nil, nil), ("Continue on my Mac but not yet", nil, nil), ("Send this to my iPad and iPhone", nil, nil),
        ] as [(String, TaskHandoff.Target?, String?)] {
            check(TaskHandoff.spoken(said) == target.map { .init(target: $0, extra: extra) }, "heard \(said)")
        }
        check(TaskHandoff.mayLeave(for: "can you continue this on my iPad") == .ipad && TaskHandoff.mayLeave(for: "what's on my calendar") == nil, "a handoff is expected early")
        check(TaskHandoff.directTarget(for: "Open Safari on my Mac") == nil, "new action falls back to planner")
        check(TaskHandoff.directTarget(for: "Continue") == nil, "bare continue stays steering")

        let directDraft = TaskHandoff.directDraft(
            target: .mac,
            requests: ["Find the 9:40 flight to Tokyo"],
            history: [],
            recordedSteps: [.init(action: "Open Safari", status: .done), .init(action: "Tap Book", status: .unsure, note: "not confirmed")],
            details: ["URL: https://example.com"]
        )
        try movedTwice()
        check(directDraft.target == .mac && directDraft.goal == "Find the 9:40 flight to Tokyo" && directDraft.done == ["Open Safari"] && directDraft.unsure.count == 1, "directDraft summarizes active context")
    }

    /// iPhone to Mac and on to the iPad: nothing said or done on the first may be missing on the last.
    static func movedTwice() throws {
        func said(_ words: String) -> ModelTurn.Message { .init(owner: true, "The owner says: \(words)\nLocal time: 16:32 (Asia/Singapore, UTC+8).\nToday is Friday. Saved facts\nThe screen now:") }
        var history = [said("Find me a flight to Tokyo on Friday"), .init(owner: false, #"{"do":"open","app":"Safari"}"# + "\n" + #"{"do":"look"}"#)]
        // A long task: its reports are Kestrel's, and mustn't crowd out or pass for the owner's words.
        for page in 1...10 { history += [.init(owner: true, "What happened:\n1. Tap \(page): ok\nThe screen now. Plan what is left:"), .init(owner: false, #"{"do":"tap","on":"More"}"#)] }
        history += [.init(owner: false, #"{"do":"ask","text":"The 9:40 or the 14:05?"}"#), said("the second one"), .init(owner: false, #"{"do":"ask","text":"Which seat?"}"#)]
        let phoneAsked = ["Find me a flight to Tokyo on Friday", "the second one"]
        let first = TaskHandoff.build(
            from: TaskHandoff.directDraft(target: .mac, requests: phoneAsked, history: history, recordedSteps: [.init(action: "Tap Hold fare", status: .unsure)]),
            sourceDevice: "iPhone", requests: phoneAsked + ["Continue on my Mac"], history: history,
            recordedSteps: [.init(action: "Tap Hold fare", status: .unsure)],
            screen: ["SQ634 14:05", "Password", "hunter2", "482913", "4111 1111 1111 1111", "Economy from $612"])
        check(first.goal == "Find me a flight to Tokyo on Friday; then: the second one", "a short answer keeps what it was about")
        check(first.requests == phoneAsked, "the handoff phrase isn't a request")
        check(first.conversation.map(\.text) == ["Find me a flight to Tokyo on Friday", "The 9:40 or the 14:05?", "the second one", "Which seat?"], "only what was really said travels")
        check(first.left.first?.contains("Which seat?") == true, "an open question is still open")
        check(first.screen == ["SQ634 14:05", "Economy from $612"], "screen text leaves secrets behind")

        let macHistory: [ModelTurn.Message] = [.init(owner: true, first.continuationPrompt() + "\nThe screen now:"), .init(owner: false, #"{"do":"done","text":"Seat 12A is picked."}"#)]
        let second = TaskHandoff.build(
            from: TaskHandoff.directDraft(target: .ipad, requests: [], history: macHistory, recordedSteps: [.init(action: "Click 12A", status: .done)],
                                          details: ["Mac app: Google Chrome", "Document: https://www.youtube.com/watch?v=1", "Mail: https://mail.google.com/mail/u/0"], extra: "text Alex the time", inherited: first),
            sourceDevice: "Mac", requests: ["Continue on my iPad and text Alex the time"], history: macHistory,
            recordedSteps: [.init(action: "Click 12A", status: .done)], inherited: first)
        let prompt = second.continuationPrompt(installed: ["YouTube", "Gmail", "Safari"], since: ["hurry up"])
        check(second.requests == phoneAsked + ["text Alex the time"], "requests add up over devices")
        for kept in ["Find me a flight to Tokyo", "the second one", "Which seat?", "Seat 12A is picked.", "On iPhone: Tap Hold fare", "Click 12A", "text Alex the time", "hurry up"] { check(prompt.contains(kept), "still known on the third device: \(kept)") }
        check(!second.conversation.contains { $0.text.contains("HANDOFF FROM") }, "a pickup isn't something the owner said")
        check(prompt.contains("Here that is: Gmail, YouTube.") && !prompt.contains("or web page"), "the iPad opens apps, not the Mac's websites")
        check(second.nativeApps(installed: ["Gmail"]) == ["Gmail"], "and only the ones it has")
        check(TaskHandoff.build(from: .init(target: .phone, summary: "Watch", goal: "Watch https://netflix.com"), sourceDevice: "Mac", requests: [], history: [], recordedSteps: []).nativeApps() == ["Netflix"], "x.com isn't in netflix.com")

        let long = String(repeating: "航班", count: 400)
        let huge = TaskHandoff.build(
            from: .init(target: .mac, summary: long, goal: long, done: (0..<20).map { "\($0)" + long }, details: (0..<20).map { "\($0)" + long }),
            sourceDevice: "iPhone", requests: (0..<30).map { "\($0)" + long }, history: (0..<30).map { .init(owner: true, "The owner says: \($0)" + long) },
            recordedSteps: (0..<30).map { .init(action: "\($0)" + long, status: .done, note: long) }, screen: (0..<90).map { "\($0)" + long })
        check(try JSONEncoder().encode(huge).count <= 32_768, "a long task is trimmed to what the bridge takes")
        check(huge.requests?.last?.hasPrefix("29") == true, "and keeps the newest request")

        let filler = (0..<70).map { ModelTurn.Message(owner: $0 % 2 == 0, "turn \($0)") }
        check(ModelTurn.shortened(macHistory + filler, keeping: nil).first?.text.hasPrefix("HANDOFF FROM IPHONE") == true, "a long call doesn't forget where it came from")
    }

    /// Stands in for the Mac.
    @MainActor final class Shelf {
        var facts = [MemoryFact](), on = true, awake = true, paired = true
        func take(_ ask: SharedMemory.Ask) throws -> SharedMemory.Reply? {
            guard paired else { return nil }
            guard awake else { throw ProviderFault(kind: .unreachable, code: "mac") }
            guard on else { return .init(on: false) }
            facts.removeAll { ask.drop.contains($0.id) || ask.drop.contains("all") }
            facts += ask.add.filter { !facts.contains($0) }
            return .init(on: true, facts: facts)
        }
    }
    @MainActor static func sharedMemory() async {
        let mac = Shelf(), file = FileManager.default.temporaryDirectory.appending(path: "notes-\(UUID()).json")
        defer { try? FileManager.default.removeItem(at: file) }
        let phone = SharedMemory(file: file) { try await mac.take($0) }, pad = SharedMemory { try await mac.take($0) }
        var trouble = await phone.remember("The test word is Thor.")
        check(trouble == nil, "saved from the phone")
        await pad.refresh()
        let context = pad.context(on: Date(timeIntervalSince1970: 1_798_416_000))
        check(context.contains("The test word is Thor."), "the iPad's model is given it")
        check(context.contains("28 December 2026"), "with the date, so yesterday means something")
        trouble = await phone.remember("the test word is thor.")
        check(trouble == nil && phone.facts.count == 1, "not twice")
        check(pad.news(after: []) != "" && pad.news(after: [.init(owner: true, "Hi" + pad.context())]) == SharedMemory.clock(), "said once in a call")
        let noon = Date(timeIntervalSince1970: 1_798_416_000)
        check(SharedMemory.clock(noon, in: TimeZone(identifier: "Asia/Singapore")!) == "\nLocal time: 08:00 (Asia/Singapore, UTC+8).", "the time where the owner is")
        check(SharedMemory.clock(noon, in: TimeZone(identifier: "Asia/Kolkata")!).hasSuffix("05:30 (Asia/Kolkata, UTC+5:30).") && SharedMemory.clock(noon, in: TimeZone(identifier: "America/St_Johns")!).contains("UTC-3:30"), "half hours")
        let asked = PlanPrompt.asked("what are you doing", during: ["open Mail"]), held = PlanPrompt.asked("what are you doing", during: ["open Mail"], waiting: true)
        check(asked.contains("then plan what is left of that request") && held.contains("told you to wait") && !held.contains("then plan what is left"), "a question mid-task doesn't end it, or end a wait")

        mac.awake = false
        await phone.sync()
        trouble = await phone.remember("The owner likes oolong.")
        check(trouble == nil, "kept while the Mac sleeps")
        let reopened = SharedMemory(file: file) { try await mac.take($0) }
        check(reopened.facts.count == 2, "and after the app is closed")
        mac.awake = true
        await reopened.sync()
        check(mac.facts.count == 2, "then delivered")
        await reopened.sync()
        check(mac.facts.count == 2, "once")

        trouble = await reopened.forget("nope")
        check(trouble != nil, "an unknown id is not forgotten")
        trouble = await reopened.forget(mac.facts[0].id)
        check(trouble == nil && mac.facts.map(\.text) == ["The owner likes oolong."], "forgotten everywhere")
        trouble = await reopened.forget("all")
        check(trouble == nil && mac.facts.isEmpty, "all of it")
        mac.on = false
        trouble = await reopened.remember("x")
        check(trouble == SharedMemory.off, "it says when it is off")
        mac.on = true
        await reopened.sync()
        check(mac.facts.isEmpty, "and doesn't save that behind its owner's back later")
        mac.on = false
        await reopened.sync()
        check(reopened.context().contains(SharedMemory.off), "so the model can't pretend")
        mac.paired = false
        await pad.sync()
        check( pad.context().contains(SharedMemory.unpaired), "and when there is no Mac")

        check((try? PlanStep.read(#"{"do":"remember","text":"The owner is Jun."}"#))?.act == .remember("The owner is Jun."), "remember is a step")
        check((try? PlanStep.read(#"{"do":"forget","id":"all"}"#))?.act == .forget("all") && (try? PlanStep.read(#"{"do":"forget"}"#)) == nil, "forget needs an id")
    }
    static func sharedRoutes() throws {
        let steps = try [#"{"do":"open","app":"Clock","expect":"Stopwatch","replay":true}"#,
                         #"{"do":"tap","on":"Stopwatch","expect":"Lap","replay":true}"#, #"{"do":"done"}"#].map { try PlanStep.read($0) }
        let fine = steps.map { _ in PlanExecutor.Outcome.did("") }, day = Date(timeIntervalSince1970: 1_800_000_000)
        var phone = RouteMemory(), pad = RouteMemory()
        phone.learn("Show the stopwatch", steps, outcomes: fine, at: day)
        pad.merge(phone.shared)
        check(pad.recall("please show the stopwatch")?.count == 3, "the iPad runs what the iPhone worked out")
        pad.result("Show the stopwatch", worked: false); pad.result("Show the stopwatch", worked: false)
        pad.merge(phone.shared)
        check(pad.recall("Show the stopwatch") == nil && phone.recall("Show the stopwatch") != nil, "failing on one device stops it there only")
        phone.learn("Show the stopwatch", steps, outcomes: fine, at: day.addingTimeInterval(60))
        pad.merge(phone.shared)
        check(pad.recall("Show the stopwatch") != nil, "until it is worked out again")
        let old = FileManager.default.temporaryDirectory.appending(path: "routes-\(UUID()).json")
        defer { try? FileManager.default.removeItem(at: old) }
        try Data(#"{"routes":{"open my chat":{"used":1,"failures":0,"lines":["{\"do\":\"open\",\"app\":\"Telegram\",\"expect\":\"private words\"}","{\"do\":\"done\",\"text\":\"private reply\"}"]},"open general":{"used":1,"failures":0,"lines":["{\"do\":\"open\",\"app\":\"Settings\"}","{\"do\":\"tap\",\"on\":\"General\",\"at\":[1,2],\"expect\":\"About\"}","{\"do\":\"done\",\"text\":\"private reply\"}"]}}}"#.utf8).write(to: old)
        let cleaned = RouteMemory.load(from: old)
        check(cleaned.recall("open general")?.count == 3 && cleaned.routes.count == 1, "old Settings routes still run and other old ones go")
        check(!String(decoding: try JSONEncoder().encode(cleaned), as: UTF8.self).contains("private") && cleaned.shared.isEmpty, "without what was said or shown, and none are shared")
        let key = phone.shared.keys.first!
        var bad = RouteMemory()
        bad.merge([key: .init(lines: [#"{"do":"open","app":"Clock","expect":"A","replay":true}"#, #"{"do":"tap","on":"Buy","expect":"B","replay":true}"#, #"{"do":"done"}"#],
                              used: day, guidance: [#"{"do":"tap","on":"Buy"}"#], learned: day)])
        check(bad.recall("Show the stopwatch") == nil && bad.shared.isEmpty, "another device's routes pass the same checks")
    }
    static func main() async throws {
        if CommandLine.arguments.dropFirst().first == "--memory" { return try await device() }
        if CommandLine.arguments.dropFirst().first == "--handoff" { return try await handoffBridgeClient() }
        format()
        finder()
        await executor()
        await honestResults()
        await listed()
        guides()
        await sharedMemory()
        try sharedRoutes()
        try navigation()
        try handoffChecks()
        try await memory(); try await directReceipt()
        try services()
        try signIn()
        try seal()
        ears()
        thermalAndVoiceGate()
        print("Passed \(checks) planner checks")
    }

    static func format() {
        check(try PlanStep.read(#"{"do":"tap","on":"Wi-Fi","at":[500,250],"expect":"Networks"}"#) == PlanStep(act: .tap(.init(words: "Wi-Fi", spot: CGPoint(x: 0.5, y: 0.25))), check: .shows("Networks"), line: #"{"do":"tap","on":"Wi-Fi","at":[500,250],"expect":"Networks"}"#), "tap")
        check(try PlanStep.read(#"{"do":"tap","on":"Wi-Fi","set":"off"}"#).act == .set(.init(words: "Wi-Fi"), false), "set")
        check(try PlanStep.read(#"{"do":"all","set":"off","only":"AM","skip":["7:30"]}"#).act == .all(.init(on: false, only: "AM", skip: ["7:30"])), "all")
        check(try PlanStep.read(#"{"do":"press","key":"home"}"#).act == .move([.home]), "home")
        check(try PlanStep.read(#"{"do":"press","key":"delete","times":3}"#).act == .move([.erase, .erase, .erase]), "delete")
        check(try PlanStep.read(#"{"do":"wait","seconds":900}"#).act == .wait(nil, 10), "a long wait is cut")
        check(try PlanStep.read(#"{"do":"done"}"#).ends, "done ends")
        for bad in [#"{"do":"fly"}"#, #"{"do":"tap"}"#, #"{"do":"tap","at":[1200,10]}"#, #"{"do":"tap","at":[1]}"#, #"[1]"#, "hello", #"{"do":"type","text":""}"#, #"{"do":"tap","on":"A","expect":{"near":"B"}}"#, #"{"do":"drag","from":[1,1]}"#, #"{"do":"all"}"#, #"{"do":"open","app":""}"#] {
            check(refused(bad) != nil, bad)
        }
        var reader = PlanReader(), lines = [String]()
        for piece in ["Sure:\n```json\n{\"do\":\"op", "en\",\"app\":\"Clock\"}", "\n{\"do\":\"look\"}\n``", "`"] { lines += reader.add(piece) }
        lines += reader.finish()
        check(lines == [#"{"do":"open","app":"Clock"}"#, #"{"do":"look"}"#], "fences and talk are dropped, not steps: \(lines)")
        var early = PlanReader()
        check(early.add(#"{"do":"look"}"#).count == 1 && early.finish().isEmpty, "a whole object needs no newline and counts once")
    }

    static func finder() {
        let page = [item("Play", 0.2), item("Playlists", 0.3), item("Play Next", 0.4), item("Delete", 0.5), item("Delete", 0.8), item("9:41", 0.01), item("WiFi", 0.6)]
        check(ScreenFinder.find("Play", in: page) == .one(page[0]), "whole words win")
        check(ScreenFinder.find("Delete", in: page) == .several(2), "two alike are not guessed between")
        check(ScreenFinder.find("Delete", in: page, near: CGPoint(x: 0.3, y: 0.82)) == .one(page[4]), "a place decides")
        check(ScreenFinder.find("Delete", in: page, near: CGPoint(x: 0.3, y: 0.67)) == .several(2), "a place in the middle doesn't")
        check(ScreenFinder.find("Pause", in: page) == .none, "missing")
        check(ScreenFinder.find("9:41", in: page) == .none, "the status bar is not the page")
        check(ScreenFinder.find("Dlsplay", in: [item("Display", 0.4)]) == ScreenFinder.find("Display", in: [item("Display", 0.4)]), "letters that look alike")
        let twice = [item("Wi-Fi", 0.3), ScreenItem(words: "Wi-Fi", box: CGRect(x: 0.05, y: 0.29, width: 0.9, height: 0.06), control: true, on: true)]
        if case .one(let found) = ScreenFinder.find("Wi-Fi", in: twice) {
            check(found.on == true && found.press.x > 0.8, "a switch is pressed at its knob")
            check(abs(found.press(pad: true).x - 0.91) < 0.001, "an iPad switch row presses near its right edge")
        } else { check(false, "read twice is one") }
        let splitRow = ScreenItem(words: "Wi-Fi", box: CGRect(x: 0.35, y: 0.3, width: 0.6, height: 0.05), control: true, on: true)
        check(abs(splitRow.press(pad: true).x - 0.91) < 0.001, "an iPad split-view detail switch presses its knob")
        check(PlanPrompt.rules(device: "iPad").contains("unlocked iPad") && PlanPrompt.rules().contains("unlocked iPhone"), "prompt names the device")
        check(ScreenFinder.shows("Appearance", in: [item("APPEARANCE", 0.2)]) && !ScreenFinder.shows("Appear", in: [item("Appearance", 0.2)]), "whole words, any case")
    }

    /// The numbered list, what a number stands for, and a place that lies on the wrong row.
    @MainActor static func listed() async {
        let controls = [item("Motion, chevron", 0.3, w: 0.8, control: true), item("Reduce Motion", 0.5, w: 0.8, on: false), item("Whole page", 0, x: 0, w: 1, control: true)]
        var page = controls[2]; page.box = CGRect(x: 0, y: 0, width: 1, height: 1)
        let list = ScreenList(controls: [controls[0], controls[1], page], text: [item("Motion", 0.3), item("9:41", 0.01), item("Spoken Content", 0.4)], top: 0.055)
        check(list.items.map(\.words) == ["Motion, chevron", "Spoken Content", "Reduce Motion"], "down the page, each once, without the status bar or the page itself: \(list.items.map(\.words))")
        check(list.told() == "\nCONTROLS ON THIS PICTURE (number, label, middle)\n1 Motion, chevron 500,320\n2 Spoken Content 300,420\n3 Reduce Motion [off] 500,520", list.told())
        check(ScreenList().told().isEmpty, "no list, no words")
        let keys = (0..<26).map { item(String(UnicodeScalar(UInt8(97 + $0))), 0.8, x: Double($0) / 30, w: 0.02) }
        check(ScreenList(controls: [], text: keys + [item("7", 0.5)], top: 0).items.map(\.words) == ["7"], "a keyboard isn't listed")
        let long = ScreenList(controls: [], text: (0..<200).map { item("Row \($0)", Double($0) / 220 + 0.06) }, top: 0)
        check(long.items.count == 60 && long.left == 140 && long.told().hasSuffix("\nNot all of it: 140 more didn't fit."), "bounded, and it says so")
        let late = ScreenList(controls: nil, text: [item("Motion", 0.3)], top: 0)
        check(late.described == .none && late.told().contains("\n1 Motion") && late.told().contains("didn't describe its controls in time"), "says when iOS didn't answer: \(late.told())")
        check(ScreenList(controls: nil, text: [], top: 0).told().contains("none could be read"), "even with nothing to list")
        check(ScreenList(controls: [], text: [], top: 0).told().isEmpty && !list.told().contains("Not all"), "a whole list needs no excuse")
        check(list.partial().told().contains("Not all of it"), "a list of another moment is partial")
        // The rules can't tell a model that what isn't listed isn't there.
        for device in ["iPhone", "iPad"] {
            let rules = PlanPrompt.rules(device: device)
            check(!rules.contains("it isn't there: choose") && rules.contains("can be incomplete") && rules.contains("For what you see but isn't listed"), "the list is an aid on \(device)")
        }

        let step = try! PlanStep.read(#"{"do":"tap","n":3,"expect":"On"}"#).named(by: list)
        check(step.act == .tap(.init(words: "Reduce Motion", number: 3)) && step.line.contains(#""on":"Reduce Motion""#), "what is kept has the label: \(step.line)")
        check(refused(#"{"do":"tap","n":0}"#) != nil && refused(#"{"do":"tap","n":"x"}"#) != nil && refused(#"{"do":"tap"}"#) != nil, "a number is a number")

        let p = DrawnPhone()
        p.pages = ["A": .init(items: [item("Motion", 0.3), item("Sound", 0.4), item("Sound", 0.7), item("Speech", 0.5)], goes: ["Motion": "Moving", "Sound": "Spoken", "Speech": "Spoken"]),
                   "Moving": .init(items: [item("Reduce Motion", 0.3, w: 0.8, on: false), item("Motion Cues", 0.5)], goes: ["scroll": "Moving"]), "Spoken": .init(items: [item("Voices", 0.2)])]
        func fresh() async -> PlanExecutor {
            p.go("A"); p.sent = []
            let hands = PlanExecutor(p)
            hands.saw(p.frame, ScreenList(controls: [], text: await p.text(), top: 0.055))
            return hands
        }
        func run(_ hands: PlanExecutor, _ line: String) async -> PlanExecutor.Outcome { await hands.run(try! PlanStep.read(line)) }
        func tapped(_ x: Double, _ y: Double) -> Bool {
            guard p.sent.count == 1, case .tap(let a, let b) = p.sent[0] else { return false }
            return abs(a - x) < 0.001 && abs(b - y) < 0.001
        }
        var hands = await fresh()
        do { let got = await run(hands, #"{"do":"tap","n":1,"expect":"Motion Cues"}"#); check(got.fine && p.at == "Moving", "by number") }
        if case .held(let why) = await run(hands, #"{"do":"tap","n":2}"#) { check(p.sent.count == 1, "a number is void on another page: \(why)") } else { check(false, "stale number") }
        hands = await fresh()
        do { let got = await run(hands, #"{"do":"tap","n":4}"#); check(got.fine && tapped(0.3, 0.72), "one of two with the same label: \(p.sent)") }
        hands = await fresh()
        do { let got = await run(hands, #"{"do":"tap","n":2,"on":"Speech","expect":"Voices"}"#); check(got.fine && p.at == "Spoken", "a label that is there beats a wrong number") }
        hands = await fresh()
        do { let got = await run(hands, #"{"do":"tap","on":"Motion","at":[300,520],"expect":"Motion Cues"}"#); check(got.fine && p.at == "Moving", "a place on another row goes to the label") }
        hands = await fresh()
        do { _ = await run(hands, #"{"do":"tap","on":"gear icon","at":[800,320]}"#); check(tapped(0.8, 0.32), "an icon is taken where the model saw it") }
        hands = await fresh()
        do { let got = await run(hands, #"{"do":"tap","n":9,"on":"Motion"}"#); check(got.fine && p.sent.count == 1, "no such number, but the words are there") }
        if case .held = await run(hands, #"{"do":"tap","n":9}"#) {} else { check(false, "no such number") }

        // One rule for a tap, a switch, a hold and a field.
        p.pages["B"] = .init(items: [item("Edit", 0.2), item("Delete", 0.3), item("Name", 0.4), item("Alarm", 0.5, w: 0.8, on: false), item("Alarm", 0.6, w: 0.8, on: false), item("Snooze", 0.7, w: 0.8, on: false), item("Don't Save", 0.8), item("Row", 0.86), item("Row", 0.92)])
        // 1 Edit, 2 Delete, 3 Name, 4 Alarm, 5 Alarm, 6 Snooze, 7 Don't Save, 8 Row, 9 Row
        func second() async -> PlanExecutor {
            p.pages["B"]!.items = p.pages["B"]!.items.map { var item = $0; if item.on != nil { item.on = false }; return item }
            p.go("B"); p.sent = []
            let hands = PlanExecutor(p)
            hands.saw(p.frame, ScreenList(controls: await p.controls(), text: await p.text(), top: 0.055))
            return hands
        }
        func line(_ kind: String, _ target: String) -> String {
            switch kind {
            case "hold": #"{"do":"hold",\#(target)}"#
            case "type": #"{"do":"type","text":"x","\#(target.replacingOccurrences(of: #""on""#, with: #""into""#).dropFirst())}"#
            case "set": #"{"do":"tap",\#(target),"set":"on"}"#
            default: #"{"do":"tap",\#(target)}"#
            }
        }
        func touched() -> Double? {
            switch p.sent.first { case .tap(_, let y): y; case .hold(_, let y, _): y; default: nil }
        }
        for kind in ["tap", "hold", "type", "set"] {
            func aim(_ target: String) async -> (PlanExecutor.Outcome, Double?) { let hands = await second(); let got = await run(hands, line(kind, target)); return (got, touched()) }
            var got = await aim(#""n":4,"on":"Delete all""#)
            if case .held(let why) = got.0 { check(got.1 == nil && why == #"Number 4 is "Alarm", not "Delete all"."#, "\(kind): a number and a label that disagree touch nothing: \(why)") } else { check(false, "\(kind) conflict: \(got)") }
            check(ScreenList.near("Add", "十") && !ScreenList.near("Add", "9") && !ScreenList.near("八", "十"), "a plus that is read as a letter is no other name")
            got = await aim(#""n":4,"on":"Row""#)
            if case .held(let why) = got.0 { check(got.1 == nil && why.hasSuffix("Numbers 8 and 9 are."), "\(kind): says which ones it could be: \(why)") } else { check(false, "\(kind) ambiguous: \(got)") }
            got = await aim(#""n":7,"on":"Save""#)
            if case .held = got.0 { check(got.1 == nil, "\(kind): the opposite is no match") } else { check(false, "\(kind) opposite: \(got)") }
            got = await aim(#""n":1,"on":"Snooze""#)
            check(got.1.map { abs($0 - 0.72) < 0.001 } == true, "\(kind): one other thing with that label wins: \(got)")
            got = await aim(#""n":5,"on":"Alarm""#)
            check(got.1.map { abs($0 - 0.62) < 0.001 } == true, "\(kind): the number tells two alike apart: \(got)")
            got = await aim(#""n":5"#.appending(#","on":"bell icon""#))
            check(got.1.map { abs($0 - 0.62) < 0.001 } == true, "\(kind): an icon may be called what it looks like: \(got)")
            p.view += 1
            let stale = await second(); p.view += 1
            if case .held(let why) = await run(stale, line(kind, #""n":5"#)) { check(p.sent.isEmpty && why.contains("earlier picture"), "\(kind): a number of another page is void: \(why)") } else { check(false, "\(kind) stale") }
        }
        // A plan made early, from a picture of the page before.
        hands = await second()
        let old = ScreenList(controls: [], text: [item("Edit", 0.2), item("Snooze", 0.3)], top: 0)
        hands.saw(p.frame, old, view: p.view - 1)
        if case .held = await run(hands, #"{"do":"tap","n":1}"#) { check(p.sent.isEmpty, "an early plan's number doesn't count on a new page") } else { check(false, "early number") }
        do { let got = await run(hands, #"{"do":"tap","n":2,"on":"Snooze"}"#); check(got.fine && touched().map { abs($0 - 0.72) < 0.001 } == true, "its words are looked for again: \(got) \(p.sent)") }
        // The same page, but it scrolled since.
        hands = await second(); p.pages["Scrolled"] = .init(items: [item("Other", 0.2), item("Edit", 0.6)]); p.go("Scrolled")
        do { _ = await run(hands, #"{"do":"tap","n":1,"on":"Edit"}"#); check(touched().map { abs($0 - 0.62) < 0.001 } == true, "a number's place is void once the picture changed there: \(p.sent)") }

        // What was sent, what was seen to work, what wasn't, and what never went out.
        hands = await fresh()
        do { let got = await run(hands, #"{"do":"tap","n":1}"#); check(got == .sent("") && got.fine && !got.verified, "sent: \(got)") }
        hands = await fresh()
        do {
            let got = await run(hands, #"{"do":"tap","n":1,"expect":"Motion Cues"}"#)
            check(got == .did("") && got.verified, "verified: \(got)")
            let before = p.reads
            var proof = FinishProof("show Motion Cues")
            proof.action(verified: got.verified)
            let extraTurns = proof.needsLook("Done") ? 1 : 0
            check(extraTurns == 0 && p.reads == before, "no extra plan or control read after verification")
        }
        hands = await fresh()
        do { let got = await run(hands, #"{"do":"tap","n":1,"expect":"Nowhere"}"#); if case .unsure = got { check(!got.fine && !got.verified, "unverified") } else { check(false, "unverified: \(got)") } }
        let words = PlanPrompt.report([(step, .sent("")), (step, .did("")), (step, .unsure("x")), (step, .held("y"))])
        check(words.contains("1. \(step.line): sent, not checked") && words.contains(": ok\n") && words.contains("SENT, NOT CONFIRMED. x") && words.contains("NOT DONE. y"), "told apart: \(words)")

        // A wrong memory of a page: no blind scrolling, and what is really there.
        hands = await fresh(); _ = await run(hands, #"{"do":"tap","n":1,"expect":"Motion Cues"}"#); p.view += 1; p.sent = []
        if case .held(let why) = await run(hands, #"{"do":"tap","on":"Vehicle Motion Cues"}"#) { check(p.sent.isEmpty && why.contains(#"Close to it: "Motion Cues""#), "says what is close: \(why) \(p.sent)") } else { check(false, "close label") }
        // Sent, and nothing came of it: stops and replans rather than continuing blindly.
        hands = await fresh(); p.dead = true
        do { let got = await run(hands, #"{"do":"tap","n":1}"#); check(got == .unsure("Nothing on the screen changed after it."), "stops and replans on a tap without an effect: \(got)") }
        p.dead = false
    }

    /// The guides: what is found for words people use, and what becomes of one that is wrong here.
    @MainActor static func guides() {
        let told = (try? JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: "Tests/Learn/guides.json")))) as? [String: Any] ?? [:]
        // The fewest that may be found. Those that want nothing always get nothing.
        for (set, least) in ["iphone": 32, "ipad": 9, "windows": 19, "mac": 5, "fresh_iphone": 18, "fresh_windows": 12, "unseen_iphone": 15, "unseen_windows": 6] {
            let pack = GuidePack.read((try? Data(contentsOf: URL(fileURLWithPath: "iOS/App/Guides/guides-\(set.split(separator: "_").last!).json"))) ?? Data()) ?? .none
            let index = GuideIndex(pack.guides)
            if set == "iphone" || set == "ipad" {
                check(index.find("Auto-Lock").first?.guide.path == ["Display & Brightness", "Auto-Lock"], "Auto-Lock uses display settings")
            }
            var found = 0
            for pair in told[set] as? [[String]] ?? [] {
                let names = index.find(pair[0]).map(\.guide.goal)
                if pair[1].isEmpty { check(names.isEmpty, "\(set): nothing for “\(pair[0])”, not \(names)") } else if names.contains(pair[1]) { found += 1 }
            }
            check(found >= least, "\(set): \(found) found, \(least) wanted")
            check(Set(pack.guides.map(\.id)).count == pack.guides.count, "\(set): each guide once")
        }
        let pack = GuidePack(system: "iPhone", version: "27.3", guides: [.init(goal: "Reduce Motion", path: ["Accessibility", "Motion", "Reduce Motion"], kind: "switch", say: ["stop animations"]), .init(goal: "Archive a chat", app: "WhatsApp", how: "swipe it", say: ["hide chat"])])
        var kept = [String: GuideDesk.Tally]()
        let desk = GuideDesk(pack, version: "27.4") { kept = $0 }
        let hint = desk.hints("stop the animations")
        check(hint.text == "\nFrom the guide to iPhone:\n- Reduce Motion (switch): Settings > Accessibility > Motion > Reduce Motion", hint.text)
        check(desk.hints("stop the animations", known: true).text.isEmpty, "a proven skill needs no guide")
        check(desk.hints("stop the animations", leaving: hint.given).text.isEmpty, "said once")
        check(desk.hints("hide chat").given.isEmpty && !desk.hints("hide chat", app: "WhatsApp").given.isEmpty && !desk.hints("hide chat in WhatsApp").given.isEmpty, "an app's guide is for that app")
        check(GuideDesk(pack, version: "28.0").hints("stop the animations").text.contains("seen on 27.3 while this is 28.0"), "another version is said")
        desk.learn(hint.given, from: [("Motion", true, false), ("Reduce Motion", true, false)], finished: true)
        check(kept.values.first == .init(worked: 1, failed: 0), "what worked is remembered")
        desk.learn(hint.given, from: [("Motion", true, false), ("Reduce Motion", false, false)], finished: true)
        check(kept.values.first == .init(worked: 1, failed: 0), "a step nobody saw work proves no guide")
        for _ in 0..<3 { desk.learn(hint.given, from: [("Motion", false, true)], finished: false) }
        check(desk.hints("stop the animations").given.isEmpty, "what fails here is left out")
        check(!GuideDesk(pack, version: "28.0", tallies: kept).hints("stop the animations").given.isEmpty, "but another version gets a fresh start")
        check(PlanPrompt.rules().contains("WHAT TO GO BY") && PlanPrompt.rules().contains("never orders"), "guides are information")
    }

    @MainActor static func executor() async {
        func phone() -> DrawnPhone {
            let phone = DrawnPhone()
            phone.pages = ["Home": .init(items: [item("Maps", 0.5)]),
                           "Settings": .init(items: [item("Display", 0.3), item("Sound", 0.4), item("Sound", 0.7)], goes: ["Display": "Display", "Sound": "Display"]),
                           "Display": .init(items: [item("Appearance", 0.2), item("Bold Text", 0.5, w: 0.8, on: false)], slow: 0.6),
                           "Alarms": .init(items: [item("7:30 AM", 0.3, w: 0.8, on: true), item("8:00 AM", 0.4, w: 0.8, on: true), item("9:00 PM", 0.5, w: 0.8, on: true)], goes: ["scroll": "Alarms 2"]),
                           "Alarms 2": .init(items: [item("10:00 AM", 0.3, w: 0.8, on: true), item("11:00 AM", 0.4, w: 0.8, on: false)])]
            phone.go("Home")
            return phone
        }
        func run(_ hands: PlanExecutor, _ line: String) async -> PlanExecutor.Outcome { await hands.run(try! PlanStep.read(line)) }

        var p = phone(), hands = PlanExecutor(p)
        hands.saw(p.frame)
        do { let got = await run(hands, #"{"do":"open","app":"Settings","expect":"Display"}"#); check(got.fine, "open") }
        do { let got = await run(hands, #"{"do":"tap","on":"Display","expect":"Appearance"}"#); check(got.fine && p.at == "Display", "a page nobody saw, by its words") }
        do { let got = await run(hands, #"{"do":"tap","on":"Bold Text","set":"on"}"#); check(got == .did("Bold Text is on."), "switch on") }
        var before = p.sent.count
        do { let got = await run(hands, #"{"do":"tap","on":"Bold Text","set":"on"}"#); check(got == .already("Bold Text was already on.") && p.sent.count == before, "already on isn't touched") }

        p = phone(); hands = PlanExecutor(p); p.go("Settings"); hands.saw(p.frame)
        before = p.sent.count
        if case .held(let why) = await run(hands, #"{"do":"tap","on":"Sound"}"#) { check(why.contains("2") && p.sent.count == before, "ambiguous sends nothing") } else { check(false, "ambiguous") }
        do { let got = await run(hands, #"{"do":"tap","on":"Sound","at":[300,420]}"#); check(got.fine, "with a place") }
        if case .held = await run(hands, #"{"do":"tap","on":"Nowhere"}"#) {} else { check(false, "missing is held") }

        // Rows further down, and under the search bar that floats over a list.
        p = phone(); hands = PlanExecutor(p); hands.saw(p.frame)
        p.pages["Settings"] = .init(items: [item("General", 0.6), item("Display", 0.955), item("Search", 0.925)], goes: ["Display": "Nowhere", "Search": "Nowhere", "scroll": "Settings 2"])
        p.pages["Settings 2"] = .init(items: [item("Display", 0.7), item("Search", 0.925)], goes: ["Display": "Display", "scroll": "Settings 3"])
        p.pages["Settings 3"] = .init(items: [item("Privacy", 0.5), item("Search", 0.925)], goes: ["Privacy": "Display"])
        _ = await run(hands, #"{"do":"open","app":"Settings"}"#)
        do { let got = await run(hands, #"{"do":"tap","on":"Display","expect":"Appearance"}"#); check(got.fine && p.at == "Display", "a row under the search bar") }
        _ = await run(hands, #"{"do":"open","app":"Settings"}"#)
        do { let got = await run(hands, #"{"do":"tap","on":"Privacy","expect":"Appearance"}"#); check(got.fine && p.at == "Display", "a row further down") }
        _ = await run(hands, #"{"do":"open","app":"Settings"}"#); before = p.sent.count
        if case .held = await run(hands, #"{"do":"tap","on":"Nowhere"}"#) { check(p.sent.count - before <= 5, "scrolling ends with the page") } else { check(false, "missing further down") }

        // A place from an old picture is void once the page changed.
        p = phone(); hands = PlanExecutor(p); hands.saw(p.frame); p.go("Settings"); before = p.sent.count
        if case .held = await run(hands, #"{"do":"tap","at":[300,520]}"#) { check(p.sent.count == before, "nothing sent") } else { check(false, "stale place") }
        p.view += 1

        // Sent without the result: reported as unsure, and sent once.
        p = phone(); hands = PlanExecutor(p); p.go("Settings"); hands.saw(p.frame); p.dead = true; before = p.sent.count
        if case .unsure = await run(hands, #"{"do":"tap","on":"Display","at":[300,320],"expect":"Appearance"}"#) { check(p.sent.count == before + 1, "never sent again") } else { check(false, "unsure") }
        p.dead = false
        do { let got = await run(hands, #"{"do":"open","app":"Nope"}"#); check(got.fine == false, "no such app") }

        p = phone(); hands = PlanExecutor(p); p.go("Alarms"); hands.saw(p.frame)
        let swept = await run(hands, #"{"do":"all","set":"off","only":"AM","skip":["7:30"]}"#)
        check(swept.fine && swept.note.hasPrefix("2 changed"), "all: \(swept)")
        check(p.pages["Alarms"]!.items.map(\.on) == [true, false, true] && p.pages["Alarms 2"]!.items.map(\.on) == [false, false], "only the right ones")

        p = phone(); hands = PlanExecutor(p); p.go("Alarms"); hands.saw(p.frame); p.describes = false; before = p.sent.count
        if case .held = await run(hands, #"{"do":"all","set":"off"}"#) { check(p.sent.count == before, "blind sweep sends nothing") } else { check(false, "blind sweep") }
        if case .held = await run(hands, #"{"do":"tap","on":"8:00 AM","set":"off"}"#) { check(p.sent.count == before, "unknown state isn't flipped") } else { check(false, "unknown state") }

        p = phone(); hands = PlanExecutor(p)
        check((try? PlanStep.read(#"{"do":"confirm","text":"Pay?"}"#)) == nil && !PlanPrompt.rules().contains("confirm"), "nothing waits for a yes")
        p.alive = false
        if case .held = await run(hands, #"{"do":"tap","on":"Maps"}"#) {} else { check(false, "gone") }
        // Monotonic fencing token drops stale gestures when epoch advances.
        p = phone(); p.go("Settings"); p.epoch = 5; before = p.sent.count
        let staleOk = await p.perform(.tap(0.2, 0.3), epoch: 4)
        check(!staleOk && p.sent.count == before, "stale fencing token rejected")
        let freshOk = await p.perform(.tap(0.2, 0.3), epoch: 5)
        check(freshOk && p.sent.count == before + 1, "current fencing token accepted")
    }

    /// Items 6-9 on iOS PlanExecutor: honest typing status without extra OCR cost,
    /// pre-existing expect text, dead taps vs keypads / slow pages / silent taps,
    /// and normal-path read/gesture counts.
    @MainActor static func honestResults() async {
        func run(_ hands: PlanExecutor, _ line: String, next: String? = nil) async -> PlanExecutor.Outcome {
            await hands.run(try! PlanStep.read(line), next: next.map { try! PlanStep.read($0) })
        }

        // --- Item 6 & 7: iOS typing stays honest `.sent` with 0 extra OCR reads ---
        // iOS has no cheap focused-field AX value read (only full-frame Vision OCR), so typing
        // without a new `expect` stays `.sent` and adds 0 extra OCR reads or pre-Return settles.
        do {
            let p = DrawnPhone()
            p.pages["Note"] = .init(items: [item("milk", 0.2, x: 0.1, w: 0.6)])
            p.go("Note")
            let hands = PlanExecutor(p)
            hands.saw(p.frame, ScreenList(controls: [], text: await p.text(), top: 0.055))
            p.fastTextReads = 0; p.accurateTextReads = 0; p.controlReads = 0
            let got = await run(hands, #"{"do":"type","text":"milk"}"#)
            check(got == .sent("") && !got.verified, "iOS unchecked typing stays .sent: \(got)")
            check(p.fastTextReads == 0 && p.accurateTextReads == 0 && p.controlReads == 0, "iOS typing adds 0 extra OCR/control reads")
        }

        // Typing into a named field with a NEW `expect` verifies `.did`; with a pre-existing
        // `expect`, reuses `placeItem`'s OCR read (0 extra reads) and returns `.sent` with note.
        do {
            let p = DrawnPhone()
            p.pages["Search"] = .init(items: [item("Search", 0.15, x: 0.1, w: 0.8), item("Header", 0.08)], goes: ["enter": "Results"])
            p.pages["Results"] = .init(items: [item("Header", 0.08), item("MatchFound", 0.3)])
            p.go("Search")
            let hands = PlanExecutor(p)
            hands.saw(p.frame, ScreenList(controls: [], text: await p.text(), top: 0.055))
            p.fastTextReads = 0; p.accurateTextReads = 0
            let staleExpect = await run(hands, #"{"do":"type","text":"milk","into":"Search","submit":true,"expect":"Header"}"#)
            if case .sent(let note) = staleExpect {
                check(note.lowercased().contains("already"), "pre-existing expect on type stays .sent with note: \(note)")
            } else {
                check(false, "pre-existing expect on type must not verify: \(staleExpect)")
            }
            check(p.fastTextReads == 1 && p.accurateTextReads == 0, "type with into + pre-existing expect uses only placeItem's single fast read: fast=\(p.fastTextReads) acc=\(p.accurateTextReads)")

            p.go("Search")
            let hands2 = PlanExecutor(p)
            hands2.saw(p.frame, ScreenList(controls: [], text: await p.text(), top: 0.055))
            p.fastTextReads = 0; p.accurateTextReads = 0
            let freshExpect = await run(hands2, #"{"do":"type","text":"milk","into":"Search","submit":true,"expect":"MatchFound"}"#)
            check(freshExpect.verified && p.sent.contains(.enter), "type with new expect verifies .did: \(freshExpect)")
        }

        // --- Item 8: Pre-existing expect text on iOS ---
        // 1. Expect text already on screen before a tap is NOT proof (`.sent` with note, not `.did`, not `.unsure`, 0 extra reads).
        do {
            let p = DrawnPhone()
            p.pages["Settings"] = .init(items: [item("General", 0.3), item("Battery", 0.4)], goes: ["General": "GeneralPage"])
            p.pages["GeneralPage"] = .init(items: [item("General", 0.1), item("About", 0.3)])
            p.go("Settings")
            let hands = PlanExecutor(p)
            hands.saw(p.frame, ScreenList(controls: [], text: await p.text(), top: 0.055))
            p.fastTextReads = 0; p.accurateTextReads = 0; p.controlReads = 0
            let got = await run(hands, #"{"do":"tap","n":1,"on":"General","expect":"General"}"#)
            if case .sent(let note) = got {
                check(note.lowercased().contains("already"), "pre-existing expect note explains why: \(note)")
            } else {
                check(false, "pre-existing expect must not return .did or fail: \(got)")
            }
            check(!got.verified && got.fine, "pre-existing expect stays sent and plan continues")
            check(p.fastTextReads == 0 && p.accurateTextReads == 0 && p.controlReads == 0, "pre-existing expect check uses cached baseline with 0 extra reads")
        }

        // 2. Legitimate pre-existing cases remain `.did`: `open` already showing text, `{on:}` already right, and `wait for`.
        do {
            let p = DrawnPhone()
            p.pages["Settings"] = .init(items: [
                item("Display", 0.3),
                ScreenItem(words: "Dark", box: CGRect(x: 0.1, y: 0.4, width: 0.8, height: 0.05), control: true, on: true, picked: true),
            ], goes: ["Dark": "Settings"])
            p.go("Settings")
            let hands = PlanExecutor(p)
            hands.saw(p.frame, ScreenList(controls: await p.controls(), text: await p.text(), top: 0.055))
            let opened = await run(hands, #"{"do":"open","app":"Settings","expect":"Display"}"#)
            check(opened.verified, "open of app already showing expect stays .did: \(opened)")
            let alreadyOn = await run(hands, #"{"do":"tap","on":"Dark","expect":{"on":"Dark"}}"#)
            check(alreadyOn.verified, "{on:} already right stays .did: \(alreadyOn)")
            let waited = await run(hands, #"{"do":"wait","for":"Display","seconds":2}"#)
            check(waited.verified, "wait for already visible text stays .did: \(waited)")
        }

        // --- Item 9: iOS dead taps vs keypads, slow pages, and legitimately silent taps ---
        // 1. Dead tap stops and replans (`.unsure`) and never taps again automatically.
        do {
            let p = DrawnPhone()
            p.pages["Settings"] = .init(items: [item("General", 0.3)], goes: ["General": "General"])
            p.go("Settings")
            p.dead = true
            let hands = PlanExecutor(p)
            hands.saw(p.frame, ScreenList(controls: [], text: await p.text(), top: 0.055))
            let got = await run(hands, #"{"do":"tap","n":1,"on":"General"}"#)
            if case .unsure(let note) = got {
                check(note.contains("Nothing on the screen changed"), "dead tap explains nothing changed: \(note)")
            } else {
                check(false, "dead tap must return .unsure: \(got)")
            }
            check(p.sent.count == 1, "dead tap never taps again automatically")

            // Direct single-step dead tap also stops with `.unsure` and never retries.
            let direct = await hands.tryDirect(try! PlanStep.read(#"{"do":"tap","on":"General"}"#))
            if case .unsure(let note) = direct {
                check(note.contains("Nothing on the screen changed"), "direct dead tap stops: \(note)")
            } else {
                check(false, "direct dead tap must return .unsure: \(String(describing: direct))")
            }
            check(p.sent.count == 2, "direct dead tap never taps twice")
        }

        // 2. Dead tap with pre-existing expect ALSO stops as `.unsure` instead of false `.did` or silent `.sent`.
        do {
            let p = DrawnPhone()
            p.pages["Settings"] = .init(items: [item("General", 0.3)], goes: ["General": "GeneralPage"])
            p.go("Settings")
            p.dead = true
            let hands = PlanExecutor(p)
            hands.saw(p.frame, ScreenList(controls: [], text: await p.text(), top: 0.055))
            let got = await run(hands, #"{"do":"tap","on":"General","expect":"General"}"#)
            if case .unsure = got { check(p.sent.count == 1, "dead tap with pre-existing expect stops once") }
            else { check(false, "dead tap with pre-existing expect must stop: \(got)") }
        }

        // 3. Keypad burst on one picture continues smoothly without dead-tap abort.
        do {
            let p = DrawnPhone()
            p.pages["Calc"] = .init(items: [
                item("4", 0.6, x: 0.1, w: 0.15),
                item("7", 0.7, x: 0.1, w: 0.15),
            ])
            p.go("Calc")
            p.dead = true
            let hands = PlanExecutor(p)
            hands.saw(p.frame, ScreenList(controls: [], text: await p.text(), top: 0.055))
            let t0 = p.now
            let got = await run(hands, #"{"do":"tap","n":1,"on":"4"}"#, next: #"{"do":"tap","n":2,"on":"7"}"#)
            check(got.fine && (p.now - t0) < 0.15, "keypad burst tap on same picture must not abort or stall: \(got) dt=\(p.now - t0)")
        }

        // 4. Slow page (~0.6s after tap) still succeeds as `.sent` without false dead-tap `.unsure`.
        do {
            let p = DrawnPhone()
            p.pages["Settings"] = .init(items: [item("Display", 0.3)], goes: ["Display": "Display"])
            p.pages["Display"] = .init(items: [item("Appearance", 0.2)], slow: 0.6)
            p.go("Settings")
            let hands = PlanExecutor(p)
            hands.saw(p.frame, ScreenList(controls: [], text: await p.text(), top: 0.055))
            let got = await run(hands, #"{"do":"tap","on":"Display"}"#)
            check(got.fine && p.at == "Display", "slow page must not trigger false dead-tap unsure: \(got)")
        }

        // 5. Taps that legitimately change nothing visible: already-selected tab (`picked`), Copy/Mute, and subtle local change.
        do {
            let p = DrawnPhone()
            let pickedTab = ScreenItem(words: "Stopwatch", box: CGRect(x: 0.5, y: 0.9, width: 0.2, height: 0.05), control: true, on: nil, picked: true)
            let copyBtn = ScreenItem(words: "Copy Link", box: CGRect(x: 0.2, y: 0.5, width: 0.3, height: 0.05), control: true)
            let heartBtn = ScreenItem(words: "Like", box: CGRect(x: 0.2, y: 0.3, width: 0.1, height: 0.04), control: true)
            p.pages["App"] = .init(items: [pickedTab, copyBtn, heartBtn])
            p.go("App")
            let hands = PlanExecutor(p)
            hands.saw(p.frame, ScreenList(controls: await p.controls(), text: await p.text(), top: 0.055))
            let t0 = p.now
            let tabRes = await run(hands, #"{"do":"tap","n":3,"on":"Stopwatch"}"#)
            check(tabRes.fine && (p.now - t0) < 0.5, "already-selected tab stays fine with no dead-tap wait: \(tabRes) dt=\(p.now - t0)")
            let t1 = p.now
            let copyRes = await run(hands, #"{"do":"tap","n":2,"on":"Copy Link"}"#)
            check(copyRes.fine && (p.now - t1) < 0.5, "Copy button stays fine with no dead-tap wait: \(copyRes) dt=\(p.now - t1)")
            // Subtle local visual change right at the tapped button (without global changedAt advancing).
            p.frame = DrawnPhone.paintSpot(base: 0.9, spot: heartBtn.box, spotShade: 0.9)
            p.localTapFrame = DrawnPhone.paintSpot(base: 0.9, spot: heartBtn.box, spotShade: 0.1)
            let heartRes = await run(hands, #"{"do":"tap","n":1,"on":"Like"}"#)
            check(heartRes.fine, "local pixel change at tapped control stays fine: \(heartRes)")
        }

        // --- Latency budget: normal verified multi-step path adds 0 extra OCR/control reads or dead-tap waits ---
        do {
            let p = DrawnPhone()
            p.pages["Home"] = .init(items: [item("Settings", 0.3)], goes: ["Settings": "Settings"])
            p.pages["Settings"] = .init(items: [item("Display", 0.3), item("Search", 0.5)], goes: ["Display": "Display"])
            p.pages["Display"] = .init(items: [item("Appearance", 0.2), item("Bold Text", 0.5, w: 0.8, on: false)])
            p.go("Home")
            let hands = PlanExecutor(p)
            hands.saw(p.frame, ScreenList(controls: [], text: await p.text(), top: 0.055))
            p.fastTextReads = 0; p.accurateTextReads = 0; p.controlReads = 0

            // Step 1: numbered tap on seen picture with new expect -> 0 pre-tap OCR reads (cached baseline),
            // only post-tap `met(.shows("Display"))` checks!
            let s1 = await run(hands, #"{"do":"tap","n":1,"on":"Settings","expect":"Display"}"#)
            check(s1.verified, "normal step 1 verified: \(s1)")
            let fastAfterS1 = p.fastTextReads
            let accAfterS1 = p.accurateTextReads
            check(p.controlReads == 0, "normal step 1 uses 0 control walks: \(p.controlReads)")

            // Step 2: working unchecked tap on Display -> transitions cleanly with 0 extra dead-tap wait.
            let t2 = p.now
            let s2 = await run(hands, #"{"do":"tap","on":"Display"}"#)
            check(s2 == .sent("") && p.at == "Display", "normal working tap stays .sent: \(s2)")
            check(p.fastTextReads == fastAfterS1 + 1 && p.accurateTextReads == accAfterS1 && p.controlReads == 0,
                  "normal step 2 uses only placeItem's single fast read: fast=\(p.fastTextReads - fastAfterS1) acc=\(p.accurateTextReads - accAfterS1) ctrl=\(p.controlReads)")
            check((p.now - t2) < 0.35, "normal working tap adds 0 dead-tap wait: dt=\(p.now - t2)")

            // Step 3: switch toggle -> 2 control reads (initial check + post-tap verify), 0 extra OCR reads.
            let fastBeforeS3 = p.fastTextReads
            let s3 = await run(hands, #"{"do":"tap","on":"Bold Text","set":"on"}"#)
            check(s3 == .did("Bold Text is on."), "normal switch verified: \(s3)")
            check(p.fastTextReads == fastBeforeS3 && p.controlReads == 2, "normal switch uses exact 2 control reads and 0 OCR: ctrl=\(p.controlReads)")
            check(p.sent.count == 3, "normal 3-step plan sends exactly 3 gestures: \(p.sent.count)")
        }
    }

    @MainActor static func directReceipt() async throws {
        let p = DrawnPhone()
        p.pages["Settings"] = .init(items: [
            ScreenItem(words: "Bluetooth", box: CGRect(x: 0.2, y: 0.3, width: 0.5, height: 0.1), control: true, on: false),
        ])
        p.go("Settings")
        let hands = PlanExecutor(p)
        let step = try PlanStep.read(#"{"do":"tap","on":"Bluetooth","set":"on"}"#)
        p.inputUnconfirmed = true
        let result = await hands.tryDirect(step)
        if case .unsure = result { check(p.sent.count == 1, "uncertain toggle never posted twice") }
        else { check(false, "uncertain input remains distinguishable from a lookup miss") }
        p.inputUnconfirmed = false
        p.dead = true
        let unverified = await hands.tryDirect(step)
        if case .unsure = unverified { check(p.sent.count == 2, "accepted toggle needs proof of state") }
        else { check(false, "a posted toggle without proof needs a receipt") }
        p.dead = false
        p.pages["Settings"]?.items.append(
            ScreenItem(words: "Software Update", box: CGRect(x: 0.6, y: 0.5, width: 0.3, height: 0.1), control: false)
        )
        hands.remembered = true
        let navigation = try PlanStep.read(#"{"do":"tap","on":"General","expect":"Software Update"}"#)
        let alreadyThere = await hands.run(navigation)
        if case .already = alreadyThere { check(p.sent.count == 2, "split Settings already proved the destination") }
        else { check(false, "verified open destination can be reused without tapping") }
        check(PlanExecutor.directStep("Tap Send") == nil, "no instant send")
        check(PhoneMove.scrollCommand("scroll down a page")?.far == "page", "bounded page scroll")
    }

    @MainActor static func memory() async throws {
        let good = try [#"{"do":"open","app":"Settings"}"#, #"{"do":"tap","on":"Display","at":[500,300],"expect":"Appearance"}"#, #"{"do":"done","text":"Open."}"#].map { try PlanStep.read($0) }
        let fine = good.map { _ in PlanExecutor.Outcome.did("") }
        var memory = RouteMemory()
        memory.learn("Open display settings!", good, outcomes: fine)
        let route = memory.recall("open display  settings")
        check(route?.count == 3, "the same words, written another way")
        if case .tap(let target) = route?[1].act { check(target.spot == nil && target.words == "Display", "places are forgotten") } else { check(false, "tap") }
        check(memory.recall("Open display settings?") == nil, "a question never triggers replay")
        for (words, address) in [("Show general settings", "General"), ("Open about settings", "General&path=About"), ("Open settings general about", "General&path=About"),
                                 ("Please open accessibility settings", "ACCESSIBILITY"), ("Go to battery settings", "BATTERY_USAGE"),
                                 ("Take me to my Wi-Fi settings", "WIFI"), ("Show me Bluetooth in Settings", "Bluetooth"),
                                 ("Open the Sounds & Haptics settings", "Sounds")] {
            let path = RouteMemory.settingsNavigation(words)
            check(path?.count == 2 && path?[0].act == .move([.page("prefs:root=" + address)]) && path?[0].check != nil, "first-use Settings navigation: \(words)")
        }
        for words in ["Open settings", "Open Bluetooth", "Open Spotify settings", "Turn on Bluetooth settings"] {
            check(RouteMemory.settingsNavigation(words) == nil, "not a page: \(words)")
        }
        check(Set(SettingsAddress.all.map(\.address)).count == SettingsAddress.all.count && Set(SettingsAddress.all.flatMap(\.names)).count == SettingsAddress.all.flatMap(\.names).count
              && SettingsAddress.all.allSatisfy { FlightPolicy.supports(.page($0.address)) } && !FlightPolicy.supports(.page("prefs:root=Passwords")), "only listed pages open")
        // The page is checked, and one that is already in front counts.
        let about = RouteMemory.settingsNavigation("Open about settings")![0]
        for start in ["Home", "Settings"] {
            let p = DrawnPhone()
            p.pages = ["Home": .init(items: [item("Maps", 0.3)], goes: ["scroll": "Settings"]),
                       "Settings": .init(items: [item(about.check!.words, 0.3)], goes: ["scroll": "Settings"])]
            p.go(start)
            let hands = PlanExecutor(p); hands.remembered = true
            let outcome = await hands.run(about)
            check(outcome == .did("") && p.sent == [.page("prefs:root=General&path=About")], "opens a page from \(start)")
        }
        let elsewhere = DrawnPhone()
        elsewhere.pages = ["Home": .init(items: [item("Maps", 0.3)])]; elsewhere.go("Home")
        let lost = PlanExecutor(elsewhere); lost.remembered = true
        if case .unsure = await lost.run(about) {} else { check(false, "a page that didn't come goes to the planner") }
        check(RouteMemory.settingsNavigation("Open battery settings and switch it on") == nil, "whole request only")
        check(RouteMemory.settingsNavigation("Open general settings?") == nil, "questions need context")
        check(memory.recall("open sound settings") == nil, "other words")
        for bad in [#"{"do":"type","text":"secret"}"#, #"{"do":"tap","at":[1,1],"expect":"A"}"#, #"{"do":"tap","on":"Buy"}"#, #"{"do":"scroll"}"#] {
            var other = RouteMemory()
            other.learn("x", [good[0], try PlanStep.read(bad), good[2]], outcomes: fine)
            check(other.recall("x") == nil, "not replayed: \(bad)")
        }
        let clock = try [
            #"{"do":"open","app":"Clock","expect":"Stopwatch","replay":true}"#,
            #"{"do":"tap","on":"Stopwatch","expect":"Lap","replay":true,"at":[620,920]}"#,
            #"{"do":"done","text":"Stopwatch is open."}"#,
        ].map { try PlanStep.read($0) }
        memory.learn("Show the stopwatch in Clock", clock, outcomes: fine)
        let decoded = try JSONDecoder().decode(RouteMemory.self, from: JSONEncoder().encode(memory))
        let replay = decoded.recall("Please show the stopwatch in Clock")
        check(replay?.count == 3 && replay?[1].act == .tap(.init(words: "Stopwatch")), "non-Settings workflow survives reload and drops its coordinates")

        let search = try [
            #"{"do":"open","app":"Music"}"#,
            #"{"do":"tap","on":"Search","expect":"Artists"}"#,
            #"{"do":"type","into":"Search","text":"private test input","submit":true,"expect":"Results","at":[500,100]}"#,
            #"{"do":"done","text":"private test reply"}"#,
        ].map { try PlanStep.read($0) }
        let searchRequest = "Find a track in Music"
        memory.learn(searchRequest, search, outcomes: search.map { _ in .did("") })
        check(memory.recall(searchRequest) == nil, "typing remains with the planner")
        check(memory.routes.values.allSatisfy { !($0.lines.joined().contains("private test")) },
              "a task with typed input leaves no request-specific history")
        memory.learn("Open Stopwatch again", clock, outcomes: [.did(""), .unsure(""), .did("")])
        var unseen = RouteMemory()
        unseen.learn("x", good, outcomes: [.sent(""), .sent(""), .did("")])
        check(unseen.recall("x") == nil, "a step nobody saw work is no route")
        unseen.learn("x", good, outcomes: [.sent(""), .did(""), .did("")])
        check(unseen.recall("x") != nil, "the app's own opening is shown by the next step")
        check(memory.recall("Open Stopwatch again") == nil, "uncertain steps cannot become replay")
        var shaky = RouteMemory()
        shaky.learn("x", good, outcomes: [.did(""), .unsure(""), .did("")])
        check(shaky.recall("x") == nil, "only what went right can replay")
        memory.result("open display settings", worked: false)
        check(memory.recall("open display settings") != nil, "one bad day")
        memory.result("open display settings", worked: false)
        check(memory.recall("open display settings") == nil, "two and it's gone")
        for index in 0..<130 { memory.learn("request \(index)", good, outcomes: fine, at: Date(timeIntervalSince1970: Double(index))) }
        check(memory.routes.count == RouteMemory.most && memory.recall("request 129") != nil && memory.recall("request 3") == nil, "bounded")
    }

    static func navigation() throws {
        var cursor = NavigationMemory.Cursor()
        let launch = cursor.observe(.open("Clock"), in: .clock, showing: "World Clock", worked: true)
        let move = cursor.observe(.select("Stopwatch"), in: .clock, showing: "Lap", worked: true)
        check(launch != nil && move != nil, "navigation joins confirmed app pages")
        let privateLabel = cursor.observe(.select("Private chat title"), in: .clock, showing: "Lap", worked: true)
        check(privateLabel == nil, "private labels cannot enter the map")
        check(cursor.observe(.select("Timers"), in: .settings, showing: "General", worked: true) == nil,
              "a foreground change breaks the navigation chain")
        _ = cursor.observe(.anchor("World Clock"), in: .clock, showing: nil, worked: true)
        check(cursor.observe(.select("Start"), in: .clock, showing: "Lap", worked: true) == nil,
              "state-changing Clock controls are not navigation")

        var phone = RouteMemory(), pad = RouteMemory()
        let edge = move!
        phone.map.record(launch!, worked: true)
        phone.map.record(edge, worked: true)
        phone.map.record(.init(app: 2, from: 0, control: 3, to: 7), worked: true)
        pad.map.merge(phone.map.shared)
        let relevant = pad.map.relevant(to: "Bring up the lap timer", foreground: nil)
        check(relevant.contains(edge) && relevant.contains(launch!), "new wording brings adjacent verified steps")
        check(NavigationMemory.context(relevant).contains("tap “Stopwatch”"), "planner receives the move and its check")
        check(pad.map.relevant(to: "show Settings", foreground: .clock).isEmpty, "named app scopes the hints")
        check(pad.map.relevant(to: "show Clock", foreground: nil, mac: true).isEmpty, "mobile and Mac maps stay separate")
        check(!pad.map.record(.init(app: 0, from: 0, control: 5, to: 6), worked: false), "a failed step is never learned")
        // "About", "start" and the like are ordinary words. They only point at an
        // app that was named or is already in front.
        var settings = NavigationMemory()
        settings.record(.init(app: 1, from: 0, control: 1, to: 3), worked: true)
        check(settings.relevant(to: "Write a note about cats", foreground: nil).isEmpty, "everyday words bring no hints")
        check(settings.relevant(to: "What is this about", foreground: .settings).count == 1
              && settings.relevant(to: "Open about in Settings", foreground: nil).count == 1
              && settings.relevant(to: "Find the model name", foreground: nil).count == 1, "the app or a distinct page still brings them")
        pad.map.record(edge, worked: false)
        check(pad.map.relevant(to: "Clock", foreground: nil).contains(edge), "one failure retains a move")
        pad.map.record(edge, worked: false)
        let restored = try JSONDecoder().decode(RouteMemory.self, from: JSONEncoder().encode(pad))
        pad = restored
        pad.map.merge(phone.map.shared)
        check(!pad.map.relevant(to: "Clock", foreground: nil).contains(edge)
              && phone.map.relevant(to: "Clock", foreground: nil).contains(edge), "sync preserves local failure after restart")
        pad.map.record(edge, worked: true)
        check(pad.map.relevant(to: "Clock", foreground: nil).contains(edge), "a newly verified move can return")
    }

    static func services() throws {
        let turn = ModelTurn(rules: "RULES", messages: [.init(owner: true, "hi"), .init(owner: false, "{}"), .init(owner: true, "now", image: Data([1, 2, 3]))])
        func body(_ kind: ProviderKind, _ change: (inout ProviderSetup) -> Void = { _ in }) throws -> (URLRequest, [String: Any], String) {
            var setup = ProviderSetup(kind)
            if setup.model.isEmpty { setup.model = "m" }
            change(&setup)
            let request = try ProviderWire.request(kind, setup, key: "KEY", turn)
            return (request, try JSONSerialization.jsonObject(with: request.httpBody!) as! [String: Any], String(decoding: request.httpBody!, as: UTF8.self))
        }
        let (plan, fields, _) = try body(.chatGPT)
        check(plan.url?.absoluteString == "https://api.openai.com/v1/responses" && plan.value(forHTTPHeaderField: "Authorization") == "Bearer KEY", "plan address")
        check(fields["store"] as? Bool == false && fields["stream"] as? Bool == true, "plan needs both")
        for banned in ["max_output_tokens", "temperature", "top_p", "user", "metadata", "previous_response_id", "truncation"] { check(fields[banned] == nil, "plan refuses " + banned) }
        check((fields["input"] as? [[String: Any]])?.allSatisfy { $0["role"] as? String != "system" } == true, "no system items")
        let (claude, _, words) = try body(.claude)
        check(claude.value(forHTTPHeaderField: "x-api-key") == "KEY" && claude.value(forHTTPHeaderField: "Authorization") == nil && words.contains("ephemeral") && words.contains("AQID"), "claude")
        let (gemini, _, asked) = try body(.gemini)
        check(gemini.url?.absoluteString.hasSuffix(":streamGenerateContent?alt=sse") == true && gemini.value(forHTTPHeaderField: "x-goog-api-key") == "KEY" && asked.contains("thinkingLevel"), "gemini")
        check(!(gemini.url?.absoluteString.contains("KEY") ?? true), "a key is never in an address")
        let (go, goFields, _) = try body(.openCodeGo)
        check(go.url?.absoluteString == "https://opencode.ai/inference/go/openai/v1/chat/completions" && goFields["model"] as? String == "deepseek-v4.1-flash" && go.value(forHTTPHeaderField: "Authorization") == "Bearer KEY" && go.value(forHTTPHeaderField: "x-opencode-session")?.hasPrefix("ses_") == true && go.value(forHTTPHeaderField: "User-Agent")?.hasPrefix("Kestrel/") == true, "opencode go address")
        check(goFields["stream"] as? Bool == true && goFields["reasoning_effort"] as? String == "low" && (goFields["messages"] as? [[String: Any]])?.first?["role"] as? String == "system", "opencode go body")
        let goTurn = ModelTurn(rules: "RULES", messages: [.init(owner: true, "hi")], session: "call-7")
        let goSession = try ProviderWire.request(.openCodeGo, ProviderSetup(.openCodeGo), key: "KEY", goTurn)
        check(goSession.value(forHTTPHeaderField: "x-opencode-session") == "ses_call-7", "opencode go keeps one session")
        let goListRequest = try ProviderWire.list(.openCodeGo, ProviderSetup(.openCodeGo), key: "KEY")
        check(goListRequest.url?.absoluteString == "https://opencode.ai/inference/go/openai/v1/models" && goListRequest.value(forHTTPHeaderField: "x-opencode-session")?.hasPrefix("ses_") == true, "opencode go model list")
        // Only the open one has an address of its own.
        check(try body(.claude) { $0.base = "https://evil.example" }.0.url?.host() == "api.anthropic.com", "a key goes to its own service only")
        check(try body(.openCodeGo) { $0.base = "https://evil.example" }.0.url?.host() == "opencode.ai", "a Go key goes to OpenCode only")
        check(try body(.compatible) { $0.base = "http://mac.local:11434/v1/" }.0.url?.absoluteString == "http://mac.local:11434/v1/chat/completions", "at home")
        for (address, fine) in [("http://192.168.1.4:1", true), ("http://10.0.0.2", true), ("http://172.20.0.1", true), ("http://localhost:1", true), ("https://a.example", true),
                                ("http://a.example", false), ("http://172.40.0.1", false), ("http://8.8.8.8", false), ("http://192.168.1.4.evil.example", false), ("ftp://10.0.0.1", false)] {
            check(ProviderWire.allowed(URL(string: address)!, key: "") == fine, address)
        }
        func read(_ kind: ProviderKind, _ line: String) -> ProviderWire.Event? { try? ProviderWire.read(kind, line) }
        check(read(.openAI, #"data: {"type":"response.output_text.delta","delta":"a"}"#) == .text("a") && read(.chatGPT, #"data: {"type":"response.completed"}"#) == .done, "responses")
        check(read(.claude, #"data: {"type":"content_block_delta","delta":{"type":"text_delta","text":"b"}}"#) == .text("b") && read(.claude, #"data: {"type":"content_block_delta","delta":{"type":"thinking_delta","thinking":"x"}}"#) == nil && read(.claude, "event: ping") == nil, "messages")
        check(read(.gemini, #"data: {"candidates":[{"content":{"parts":[{"text":"t","thought":true},{"text":"c"}]}}]}"#) == .text("c"), "gemini without thoughts")
        check(read(.openRouter, #"data: {"choices":[{"delta":{"content":"d"}}]}"#) == .text("d") && read(.compatible, "data: [DONE]") == .done && read(.openRouter, ": OPENROUTER PROCESSING") == nil, "completions")
        check(read(.openCodeGo, #"data: {"choices":[{"delta":{"content":"g"}}]}"#) == .text("g") && read(.openCodeGo, "data: [DONE]") == .done, "go completions")
        func fault(_ kind: ProviderKind, _ line: String) -> ProviderFault.Kind? { do { _ = try ProviderWire.read(kind, line); return nil } catch { return (error as? ProviderFault)?.kind } }
        check(fault(.chatGPT, #"data: {"type":"response.failed","response":{"error":{"code":"subscription_sharing_usage_limit_exceeded"}}}"#) == .allowance, "allowance")
        check(fault(.claude, #"data: {"type":"error","error":{"type":"overloaded_error"}}"#) == .busy, "overloaded")
        check(fault(.openCodeGo, #"data: {"type":"error","error":{"type":"GoUsageLimitError","message":"limit"}}"#) == .allowance, "go stream allowance")
        check(ProviderWire.fault(429, body: Data(#"{"error":{"code":"subscription_sharing_usage_limit_exceeded"}}"#.utf8)).kind == .allowance && ProviderWire.fault(401, body: Data(#"{"detail":"x"}"#.utf8)).kind == .key && ProviderWire.fault(500, body: Data()).kind == .service, "statuses")
        check(ProviderWire.fault(429, body: Data(#"{"type":"error","error":{"type":"GoUsageLimitError","message":"limit"}}"#.utf8)).kind == .allowance, "go allowance")
        check(!ProviderWire.fault(400, body: Data(#"{"error":{"code":"bad: my secret screen!"}}"#.utf8)).code.contains(" "), "no sentences in a report")
        check(ProviderWire.models(.chatGPT, Data(#"{"models":[{"slug":"a","display_name":"A","visibility":"list"},{"slug":"b","visibility":"hide"}]}"#.utf8)).map(\.id) == ["a"], "plan models")
        check(ProviderWire.models(.gemini, Data(#"{"models":[{"name":"models/g","displayName":"G"}]}"#.utf8)).map(\.id) == ["g"], "gemini models")
        let goList = Data(#"{"data":[{"id":"seer","name":"Seer","type":"chat","modalities":{"input":["text","image/jpeg"]},"capabilities":{"reasoning":{"effort":["low","high","max"]}}},{"id":"blind","type":"chat","modalities":{"input":["text"]}},{"id":"vector","type":"embedding","modalities":{"input":["text","image/jpeg"]}},{"id":"picker","type":"decision","modalities":{"input":["text","image/png"]}}]}"#.utf8)
        let goChoices = ProviderWire.choices(.openCodeGo, goList)
        check(goChoices.map(\.id) == ["seer"] && goChoices.first?.name == "Seer" && (goChoices.first?.efforts ?? []) == ["low", "high", "max"], "go models see and say how they think")
        check(ProviderWire.models(.openCodeGo, goList).map(\.id) == ["seer"], "go model names")
        check(goChoices.first?.fast == false, "go models do not advertise fast tier by default")
        // Fast mode vs normal mode across direct API providers and legacy decoding.
        check(fields["service_tier"] == nil && claude.value(forHTTPHeaderField: "anthropic-beta") == nil, "normal mode omits fast fields")
        let (_, openAIFast, _) = try body(.openAI) { $0.fast = true }
        let (_, chatGPTFast, _) = try body(.chatGPT) { $0.fast = true }
        let (claudeFastReq, claudeFast, _) = try body(.claude) { $0.fast = true }
        let (_, geminiFast, _) = try body(.gemini) { $0.fast = true }
        let (_, routerFast, _) = try body(.openRouter) { $0.fast = true }
        check(openAIFast["service_tier"] as? String == "priority" && chatGPTFast["service_tier"] as? String == "priority", "openai and chatgpt fast tier")
        check(claudeFast["speed"] as? String == "fast" && claudeFastReq.value(forHTTPHeaderField: "anthropic-beta") == "fast-mode-2026-02-01", "claude fast mode")
        check(geminiFast["serviceTier"] as? String == "priority" && routerFast["service_tier"] as? String == "priority", "gemini and openrouter fast tier")
        check(ProviderWire.choices(.chatGPT, Data(#"{"models":[{"slug":"a","visibility":"list","service_tiers":[{"id":"priority"}]},{"slug":"b","visibility":"list","service_tiers":[]}]}"#.utf8)).map(\.fast) == [true, false], "chatgpt fast metadata")
        check(ProviderWire.choices(.claude, Data(#"{"data":[{"id":"claude-fable-5-2","supports_fast_mode":true},{"id":"claude-haiku-4-5","supports_fast_mode":false},{"id":"claude-opus-5-5"}]}"#.utf8)).map(\.fast) == [true, false, true], "claude fast metadata")
        check(ProviderWire.choices(.compatible, Data(#"{"data":[{"id":"local"}]}"#.utf8)).first?.fast == false, "compatible omits fast unless advertised")
        let legacySetup = try JSONDecoder().decode(ProviderSetup.self, from: Data(#"{"model":"m","base":"https://api.openai.com/v1","effort":"low"}"#.utf8))
        let legacyChoice = try JSONDecoder().decode(ModelChoice.self, from: Data(#"{"id":"m","name":"M"}"#.utf8))
        check(!legacySetup.fast && !legacyChoice.fast, "legacy saved setup and choices default to normal mode")
        var book = ProviderBook(); book.chosen = .claude; book.backup = .mac; book[.claude].model = "x"; book[.claude].fast = true
        check(try JSONDecoder().decode(ProviderBook.self, from: JSONEncoder().encode(book)) == book && book.order == [.claude, .mac], "saved whole")
    }

    static func signIn() throws {
        let new = ChatGPTPlan.address(callback: "http://127.0.0.1:1455/auth/callback", state: "S", nonce: "N", verifier: "V", host: "urn:uuid:1", returning: nil)
        let fields = Dictionary(URLComponents(url: new, resolvingAgainstBaseURL: false)!.queryItems!.map { ($0.name, $0.value!) }) { a, _ in a }
        check(fields["client_id"] == "dynamic_agent_client" && fields["agent_name_hint"] == "Kestrel" && fields["redirect_uri"] == "http://127.0.0.1:1455/auth/callback" && fields["code_challenge_method"] == "S256" && fields["scope"]?.contains("chatgpt.tokens.use.direct") == true, "first time")
        let claims = Data(#"{"iss":"https://auth.openai.com","aud":["oaiapp_1"],"nonce":"N"}"#.utf8).base64URL
        let plan = try ChatGPTPlan.read(Data(#"{"access_token":"A","refresh_token":"R","id_token":"h.\#(claims).s","expires_in":3600,"scope":"openid chatgpt.tokens.use.direct"}"#.utf8), client: "oaiapp_1")
        check(plan.carries(nonce: "N") && !plan.carries(nonce: "M"), "the answer to this sign-in")
        let again = ChatGPTPlan.address(callback: "http://127.0.0.1:1455/auth/callback", state: "S", nonce: "N", verifier: "V", host: "urn:uuid:1", returning: plan).absoluteString
        check(again.contains("client_id=oaiapp_1") && again.contains("id_token_hint") && !again.contains("agent_name_hint"), "coming back")
        check((try? ChatGPTPlan.read(Data(#"{"access_token":"A","scope":"openid"}"#.utf8), client: "x")) == nil, "without the plan's permission")
        check((try? ChatGPTPlan.code(["state": "X", "code": "c", "client_id": "oaiapp_1"], state: "S")) == nil && (try? ChatGPTPlan.code(["state": "S", "code": "c", "client_id": "dynamic_agent_client"], state: "S")) == nil, "wrong state or no registration")
        check(try ChatGPTPlan.code(["state": "S", "code": "c", "client_id": "oaiapp_1"], state: "S").client == "oaiapp_1", "right one")
        check(try ChatGPTPlan.read(Data(#"{"access_token":"B"}"#.utf8), client: "oaiapp_1", before: plan).refresh == "R", "keeps what wasn't replaced")
    }

    static func seal() throws {
        let key = Data(repeating: 7, count: 32)
        let line = try MacSeal.close(Data(#"{"text":"x"}"#.utf8), key: key, about: "id:0")
        check(try MacSeal.answer(line, key: key, id: "id", index: 0) == .text("x"), "own seal")
        check((try? MacSeal.answer(line, key: key, id: "id", index: 1)) == nil && (try? MacSeal.answer(line, key: key, id: "other", index: 0)) == nil && (try? MacSeal.answer(line, key: Data(repeating: 8, count: 32), id: "id", index: 0)) == nil, "moved, borrowed or another key")
        check(try MacPair("mobiledive://mac?h=192.168.1.5&p=8765&k=\(key.base64URL)").port == 8765, "link")
        check(try MacPair("mobiledive://mac?h=a&p=1&k=\(key.base64URL)").tag == "17b2760320b0a43a", "announced name")
        for bad in ["", "https://mac?h=a&p=1&k=" + key.base64URL, "mobiledive://mac?h=a&p=99999&k=" + key.base64URL, "mobiledive://mac?h=a&p=1&k=AAAA"] { check((try? MacPair(bad)) == nil, "bad link") }
        // A device's own key opens things; the computer's says which one it is.
        let face = Data(repeating: 9, count: 32), code = try MacPair("mobiledive://mac?h=a&p=1&k=\(key.base64URL)&i=\(face.base64URL)")
        check(code.key == key && code.greeting == face && code.tag != "17b2760320b0a43a", "a link with a code")
        check((try? MacPair("mobiledive://mac?h=a&p=1&k=\(key.base64URL)&i=AAAA")) == nil, "half an identity")
        // Away from home.
        let link = "mobiledive://mac?h=a&p=1&k=\(key.base64URL)"
        let far = try MacPair(link + "&a=kestrel.example.ts.net"), old = Data(#"{"host":"a","port":1,"key":"\#(key.base64EncodedString())"}"#.utf8)
        check(far.away == "kestrel.example.ts.net" && MacPair.place("m.ts.net")?.port == 443 && MacPair.place("m.ts.net:8443")?.port == 8443, "internet address")
        for bad in ["", "a b", "a/b", "a:0", "a:x", "a:1:2", "é.net"] { check(MacPair.place(bad) == nil, "bad internet address \(bad)") }
        check(try JSONDecoder().decode(MacPair.self, from: old).away == nil, "a pairing from before")
        ProviderVault.kept["mac"] = old
        let near = try MacPair(link)
        MacPair.learn(Data("{}".utf8), for: near); check(MacPair.saved?.away == nil, "nothing to learn")
        MacPair.learn(Data(#"{"away":"bad/one"}"#.utf8), for: near); check(MacPair.saved?.away == nil, "not an address")
        var stranger = near; stranger.key = Data(repeating: 9, count: 32)
        MacPair.learn(Data(#"{"away":"m.ts.net"}"#.utf8), for: stranger); check(MacPair.saved?.away == nil, "another Mac's hello")
        MacPair.learn(Data(#"{"away":"m.ts.net"}"#.utf8), for: near); check(MacPair.saved?.away == "m.ts.net" && MacPair.saved?.host == "a", "learned from the Mac")
        MacPair.learn(Data("{}".utf8), for: MacPair.saved!); check(MacPair.saved?.away == "m.ts.net", "kept while the computer is starting")
        MacPair.learn(Data(#"{"away":""}"#.utf8), for: MacPair.saved!); check(MacPair.saved?.away == nil, "forgotten once it is off")
        MacPair.learn(Data(#"{"away":"m.ts.net"}"#.utf8), for: near)
        for last in [MacLink.Way.address, .name, .away] {
            let ways = MacLink.order(last: last, away: true)
            check(ways.last?.way == .away && ways.dropLast().allSatisfy { $0.wait < ways.last!.wait } && MacLink.order(last: last, away: false).count == 2, "the Wi-Fi goes first")
            check((150...250).contains(ways.last!.wait), "Wi-Fi fallback in 150-250 ms")
            let cell = MacLink.order(last: last, away: true, network: .cellular)
            check(cell.count == 1 && cell[0].way == .away && cell[0].wait == 0, "5G starts Funnel at 0 ms")
        }
        // Lines from Bridge/seal.mjs, given by the script that runs this.
        if CommandLine.arguments.count > 1 {
            let list = try MacSeal.close(Data(#"{"models":["a:b"],"choices":[{"id":"a:b","name":"B","maker":"A","efforts":["low"],"fast":true}]}"#.utf8), key: key, about: "id:0")
            check(try MacSeal.answer(list, key: key, id: "id", index: 0) == .models([ModelChoice(id: "a:b", name: "B", maker: "A", efforts: ["low"], fast: true)]), "models with levels and fast")
            let people = try MacSeal.close(Data(#"{"accounts":[{"maker":"codex","service":"Codex","id":"work","name":"Work","email":"w@x.y","plan":"Team"},{"id":"nobody"}]}"#.utf8), key: key, about: "id:0")
            check(try MacSeal.answer(people, key: key, id: "id", index: 0) == .accounts([MacAccount(maker: "codex", service: "Codex", account: "work", name: "Work", email: "w@x.y", plan: "Team")]), "accounts on the Mac")
            let out = try MacSeal.close(Data(#"{"error":"account"}"#.utf8), key: key, about: "id:0")
            do { _ = try MacSeal.answer(out, key: key, id: "id", index: 0); check(false, "signed out") } catch { check(error as? ProviderFault == ProviderFault(kind: .key, code: "mac-account"), "signed out") }
            let asked = try MacSeal.question("plan", nil, model: "codex:x", effort: nil, fast: true, accounts: ["codex": "work"], key: key)
            let sent = try JSONSerialization.jsonObject(with: MacSeal.open(asked.line.trimmingCharacters(in: .newlines), key: key, about: "ask")) as? [String: Any]
            check(sent?["accounts"] as? [String: String] == ["codex": "work"] && sent?["fast"] as? Bool == true, "the account and fast mode go along")
            var accounts = MacAccounts(known: [MacAccount(maker: "codex", service: "Codex", account: "main", name: "Personal"), MacAccount(maker: "codex", service: "Codex", account: "work", name: "Work"), MacAccount(maker: "claude", service: "Claude Code", account: "main", name: "Main")])
            check(accounts.makers == ["codex", "claude"] && accounts.use("codex")?.one.name == "Personal" && accounts.use("claude")?.several == false, "main unless picked")
            accounts.chosen["codex"] = "work"
            check(accounts.use("codex")?.one.name == "Work", "the picked account")
            accounts.chosen["codex"] = "gone"
            check(accounts.use("codex") == nil, "never quietly another account")
            check(try MacSeal.answer(CommandLine.arguments[1], key: key, id: "node", index: 3) == .text("from node"), "the bridge's seal")
            print("ASK " + (try MacSeal.question("plan", ModelTurn(rules: "r", messages: [.init(owner: true, "héllo")], harder: true), model: "claude:sonnet", effort: nil, fast: true, key: key).line), terminator: "")
            if CommandLine.arguments.count > 2 {
                let hex = CommandLine.arguments[2]
                var payload = Data()
                var idx = hex.startIndex
                while idx < hex.endIndex {
                    let next = hex.index(idx, offsetBy: 2)
                    payload.append(UInt8(hex[idx..<next], radix: 16)!)
                    idx = next
                }
                check(try MacSeal.binaryAnswer(payload, key: key, streamId: 9, seq: 0) == .text("binary node"), "v2 binary answer from node")
                let bin = try MacSeal.binaryQuestion("plan", ModelTurn(rules: "r", messages: [.init(owner: true, "héllo", image: Data([0xff, 0xd8, 0xff, 0xe0]))], harder: true), model: "claude:sonnet", effort: nil, fast: true, key: key, streamId: 7)
                print("BINASK " + bin.frame.map { String(format: "%02x", $0) }.joined())
            }
        }
    }

    static func ears() {
        var end = EarsEnd()
        end.begin(at: 10)
        check(!end.ends(quiet: 5, now: 15), "nobody spoke")
        check(!end.ends(quiet: 12, now: 12.3) && end.ends(quiet: 12, now: 12.5), "a short quiet after the voice")
        end.hold()
        check(!end.ends(quiet: 12, now: 13) && end.ends(quiet: 12, now: 13.4), "an open end waits longer")
        end.begin(at: 20)
        check(!end.ends(quiet: 30, now: 30) && !end.ends(quiet: 49.9, now: 49.9) && end.ends(quiet: 50, now: 50), "music never gets quiet")
        end.begin(at: 100)
        check(!end.ends(quiet: 400, now: 400), "a first word after a long silence isn't cut off")
        var soft = EarsEnd()
        soft.begin(at: 100)
        check(!soft.ends(quiet: 90, written: 100.2, now: 105) && !soft.ends(quiet: 90, written: 103, now: 104) && soft.ends(quiet: 90, written: 103, now: 104.3), "a soft voice counts, leftovers don't")
        // Loud, but written down only after it was looked at: not a leftover.
        var late = EarsEnd()
        late.begin(at: 100); late.nothing(at: 102)
        check(!late.ends(quiet: 101.5, written: 102.3, now: 103) && late.ends(quiet: 101.5, written: 102.3, now: 103.6), "text that comes late isn't lost")
        for (words, meant) in [("Wait.", Steer.wait), ("No, hold on", .wait), ("Kestrel, stop", .stop), ("Okay, continue.", .goOn), ("never mind", .stop)] { check(Steer.read(words) == meant, "steering: \(words)") }
        for words in ["stop the timer", "wait for the download", "continue watching the show", "don't stop", "no", "cancel my booking", ""] { check(Steer.read(words) == nil, "not steering: \(words)") }
        let question = Echo("Should I book the earlier table or the later one?", at: 10), said = Echo("Dark mode is on.", at: 10)
        check(said.matches("dark mode is on") && question.matches("should i book the earlier table or the later"), "its own voice")
        check(!question.matches("book the later one") && !question.matches("the earlier table please") && !said.matches("turn dark mode off again"), "an answer in the same words")
        check(!Echo("Say stop to stop.", at: 0).matches("stop") && !said.over(at: 12) && said.over(at: 16), "an echo ends")
        // Short 1-3 word interims of Kestrel's own voice must be recognized as echo so TTS never cuts itself off.
        let longReply = Echo("I checked your calendar and you have three meetings tomorrow.", at: 10)
        check(longReply.matchesInterim("I checked") && longReply.matchesInterim("I check") && longReply.matchesInterim("checked your calendar"), "short TTS interim echo filtered")
        check(longReply.matches("I checked your colander and you have free meetings tomorrow"), "a misheard echo is still an echo")
        check(!longReply.interrupted(by: "I checked your colander and you have free meetings tomorrow"), "and doesn't cut the answer off")
        check(longReply.interrupted(by: "open Spotify and play something") && !longReply.interrupted(by: "you have three"), "its owner does")
        check(said.after("Dark mode is on. Now open Maps") == "Now open Maps" && longReply.after("I checked your colander and you have three meetings tomorrow, what's the first?") == "what's the first?", "a follow-up behind the answer is kept")
        let paris = Echo("The capital of France is Paris.", at: 10)
        check(paris.murmurs("the capital", at: 11) && paris.murmurs("Paris", at: 13) && !paris.murmurs("Paris", at: 16) && !paris.murmurs("stop", at: 11) && !paris.murmurs("the weather", at: 11), "a word or two of its own voice isn't a request")
        check(Echo("Yes, Paris is the capital of France.", at: 10).after("Paris is the capital of tell me one short fact about birds") == "tell me one short fact about birds", "also when the end of the answer was talked over")
        check(said.after("dark mode is on") == nil && said.after("turn dark mode off again") == nil && said.after("which lamp is on the table") == nil, "and nothing else is cut")
        check(longReply.stopped(by: "I checked your calendar and stop") && !longReply.stopped(by: "I checked your calendar") && !Echo("I will stop there.", at: 0).stopped(by: "I will stop"), "stop is heard over an answer")
        check(!longReply.matchesInterim("stop") && !longReply.matchesInterim("wait") && !longReply.matchesInterim("open Spotify right now please"), "steering and distinct user utterances pass")

        // Fast swipe flicks in all 4 directions and explicit from/to (duration < 0.15s so HID driver skips braking).
        for way in ["up", "down", "left", "right"] {
            let step = try! PlanStep.read(#"{"do":"swipe","way":"\#(way)","at":[500,600]}"#)
            if case .move(let gestures) = step.act, case let .drag(_, _, _, _, d) = gestures.first {
                check(d < 0.15 && gestures.first!.valid, "fast swipe \(way) valid flick")
            } else { check(false, "swipe \(way) parsed as move") }
        }
        let customSwipe = try! PlanStep.read(#"{"do":"swipe","from":[500,720],"to":[500,80]}"#)
        if case .move(let g) = customSwipe.act, case let .drag(x, y, _, v, d) = g.first {
            check(abs(x - 0.5) < 0.01 && y > 0.7 && v < 0.1 && d < 0.15, "custom from/to fast swipe")
        } else { check(false, "custom from/to swipe parsed") }
        let fastDrag = try! PlanStep.read(#"{"do":"drag","from":[500,700],"to":[500,100],"fast":true}"#)
        if case .move(let g) = fastDrag.act, case let .drag(_, _, _, _, d) = g.first {
            check(d < 0.15, "drag with fast:true uses flick duration")
        } else { check(false, "fast drag parsed") }
        if case let .drag(_, y1, _, y2, d)? = PhoneMove.instant("swipe up") {
            check(y2 < y1 && d < 0.15, "instant voice swipe up uses fast flick")
        } else { check(false, "instant swipe up") }
        check(EarsEnd.hanging("open settings and tell me") && !EarsEnd.hanging("text me"), "tell me what")
        check(EarsEnd.hanging("turn on") && !EarsEnd.hanging("turn it on") && !EarsEnd.hanging("which version of iOS am I on") && !EarsEnd.hanging("which version of iOS I am on"), "on")
        check(EarsEnd.hanging("open settings and") && !EarsEnd.hanging("open settings"), "open ends")
        var proof = FinishProof("open Notes and save")
        proof.action(verified: true, opening: "Notes")
        check(proof.needsLook("Saved") && !proof.needsLook("Couldn't confirm"), "opening alone needs just one check")
        var simple = FinishProof("Please open Notes")
        simple.action(verified: false, opening: "Notes")
        check(!simple.needsLook("Opened"), "open only")
        var empty = FinishProof("save")
        check(empty.needsLook("Done"), "no action is no proof")
        var already = FinishProof("enable wifi")
        check(!already.needsLook("Already on"), "already satisfied")
        var pending = FinishProof("send")
        pending.action(verified: false)
        pending.memory()
        check(pending.needsLook("Sent") && !pending.needsLook("Not confirmed"), "earlier input survives memory")
        var moved = FinishProof("save")
        moved.action(verified: false, sent: true)
        moved.changed()
        check(!moved.needsLook("Saved"), "a changed screen needs no model turn")
        var opening = FinishProof("open Notes and save")
        opening.action(verified: false, sent: true, opening: "Notes")
        opening.changed()
        check(opening.needsLook("Saved"), "opening alone still isn't proof")
        var unsure = FinishProof("save")
        unsure.action(verified: false)
        unsure.changed()
        check(unsure.needsLook("Saved"), "nor is a change after a step that wasn't confirmed")
        var memory = FinishProof("remember this")
        memory.memory()
        check(!memory.needsLook("Remembered"), "memory alone")
        var checked = FinishProof("save")
        checked.action(verified: false)
        checked.action(verified: true)
        check(!checked.needsLook("Saved"), "verified last action needs zero more pictures or plans")
        var loop = Headway(at: 0)
        for i in 0..<4 {
            loop.observe(i % 2 == 0 ? "A" : "B", outline: Array(repeating: UInt8(i % 2 == 0 ? 0 : 255), count: 4608), missed: false)
        }
        check(loop.harder, "A B A B")
        loop.observe("A", outline: Array(repeating: UInt8(0), count: 4608), missed: false)
        check(!loop.harder, "one harder turn")
        let still = Array(repeating: UInt8(0), count: 4608)
        var repeats = Headway(at: 0)
        repeats.observe("Save", outline: still, missed: false)
        repeats.observe("Save", outline: still, missed: false)
        check(repeats.takeHarder() && !repeats.takeHarder(), "one difficult turn on a repeated action")
        for key in ["Next", "7", "+", "Increment", "Previous page"] { check(Headway.repeatable(key), "legitimate repeat") }
        var idle = Headway(at: 0)
        for key in ["Save", "File", "Menu"] { idle.observe(key, outline: still, missed: false) }
        check(idle.takeHarder(), "same picture across plans")
        var long = Headway(at: 0)
        for turn in 1...200 { long.turn(moved: turn % 6 == 0, at: Double(turn) * 3) }
        check(long.verdict(at: 600) == nil, "a long request that gets somewhere goes on")
        for turn in 1...5 { long.turn(moved: false, at: 600 + Double(turn)) }
        check(long.stalled && long.verdict(at: 606) == nil, "it's told to try another way first")
        for turn in 6...12 { long.turn(moved: false, at: 600 + Double(turn)) }
        check(long.verdict(at: 640) == nil && long.verdict(at: 661) != nil, "then a minute without any change ends it")
        long.rested(at: 700)
        check(long.verdict(at: 701) == nil, "a wait its owner asked for isn't being stuck")
        var dark = Headway(at: 0)
        for tick in 0..<200 { dark.blind(at: Double(tick) * 0.08) }
        check(dark.verdict(at: 16) == nil && dark.verdict(at: 21) != nil, "a black screen for a few seconds is fine")
        dark.sees()
        check(dark.verdict(at: 40) == nil, "the picture came back")
        var runaway = Headway(at: 0)
        for turn in 0..<Headway.most { runaway.turn(moved: true, at: Double(turn)) }
        check(runaway.verdict(at: 400) != nil, "a runaway ends")
        var circles = Headway(at: 0), been = Screens()
        func gray(_ value: UInt8) -> [UInt8] { Array(repeating: value, count: 48 * 96) }
        for turn in 0..<20 { circles.turn(moved: been.new(gray(turn % 2 == 0 ? 20 : 200)), at: Double(turn) * 6) }
        check(circles.verdict(at: 120) != nil, "going round in circles ends")
        check(been.new(gray(100)) && !been.new(gray(20)), "only a screen it hasn't been to is new")
        var blanks = Blanks()
        check(!blanks.another() && !blanks.another() && !blanks.another() && blanks.another(), "the fourth blank answer in a row ends it")
        blanks.over()
        check(!blanks.another(), "a plan in between is forgiven")
        let goal = ModelTurn.Message(owner: true, "The owner says: do all of it")
        var talk = [goal, .init(owner: false, "plan")]
        for turn in 0..<100 { talk += [.init(owner: true, "report \(turn)"), .init(owner: false, "plan \(turn)")]; talk = ModelTurn.shortened(talk, keeping: goal) }
        check(talk.first == goal && talk.count <= 62 && talk.last?.text == "plan 99" && talk.filter { $0 == goal }.count == 1, "a long request keeps its goal")
        check(zip(talk, talk.dropFirst()).allSatisfy { $0.owner != $1.owner }, "and the turns still alternate")
        // Semantic endpointing accelerates complete commands and stays event-driven when idle.
        var sem = EarsEnd()
        sem.begin(at: 50)
        check(sem.nextWakeDelay(quiet: 40, written: 40, now: 51) == nil, "zero wakeups during silence")
        check(EarsEnd.classify("stop") == .immediateCommand && EarsEnd.classify("open maps") == .shortCommand && EarsEnd.classify("turn on dark mode") == .shortCommand, "short command classification")
        check(EarsEnd.classify("open") == .incomplete && EarsEnd.classify("search for") == .incomplete, "incomplete clause classification")
        check(!sem.ends(quiet: 52, now: 52.10, text: "stop") && sem.ends(quiet: 52, now: 52.18, text: "stop"), "stop finalizes at ~160ms")
        check(!sem.ends(quiet: 52, now: 52.4, text: "open my notes") && sem.ends(quiet: 52, now: 52.52, text: "open my notes"), "a short command may still go on")
    }

    static func thermalAndVoiceGate() {
        // 1. Thermal envelope progressively sheds optional compute before OS throttling.
        let nominal = ThermalEnvelope.Policy.resolve(state: .nominal, lowPower: false)
        let fair = ThermalEnvelope.Policy.resolve(state: .fair, lowPower: false)
        let lowPower = ThermalEnvelope.Policy.resolve(state: .nominal, lowPower: true)
        let serious = ThermalEnvelope.Policy.resolve(state: .serious, lowPower: false)
        let critical = ThermalEnvelope.Policy.resolve(state: .critical, lowPower: false)
        check(nominal.activeCaptureFPS > fair.activeCaptureFPS && fair.activeCaptureFPS > serious.activeCaptureFPS && serious.activeCaptureFPS > critical.activeCaptureFPS, "monotonic capture FPS shedding")
        check(lowPower == fair, "low power mode proactively steps down to fair tier")
        check(nominal.allowPreemptive && nominal.allowNeuralTTS && !serious.allowPreemptive && !serious.allowNeuralTTS && critical.pauseMetal, "sheds optional compute under serious/critical thermal load")

        // 2. VAD gates silence completely and flushes pre-roll on speech onset.
        let vad = VoiceActivityGate(preRollFrames: 5, hangoverFrames: 4)
        let silence = Data(repeating: 0, count: 640)
        for _ in 0..<25 {
            let (d, spoke) = vad.process(pcm16: silence)
            if case .drop = d {} else { check(false, "silence must be gated") }
            check(!spoke, "silence is not speech")
        }
        check(vad.currentStats.gatedFrames == 25 && vad.currentStats.forwardedFrames == 0, "0 ASR frames during silence")
        var speechSamples = [Int16](repeating: 0, count: 320)
        for i in 0..<320 { speechSamples[i] = Int16(sin(Double(i) * 0.25) * 6000).littleEndian }
        let speechPCM = speechSamples.withUnsafeBufferPointer { Data(buffer: $0) }
        let (onset, spoke) = vad.process(pcm16: speechPCM)
        if case .flush(let batch) = onset { check(batch.count == 6 && spoke, "flushes 5 pre-roll + onset frame") } else { check(false, "speech onset flushes pre-roll") }

        // 3. AEC suppresses pure speaker echo while letting louder near-end barge-in pass.
        let aec = EchoCanceller()
        var ref = [Float](repeating: 0, count: 3200)
        for i in 0..<ref.count { ref[i] = 0.25 * sin(Float(i) * 0.12) + 0.1 * cos(Float(i) * 0.31) }
        aec.pushReference(ref, sampleRate: 16_000, at: 100.0)
        var echoFrame = [Float](repeating: 0, count: 320)
        for i in 0..<320 { echoFrame[i] = 0.4 * ref[ref.count - 320 - 480 + i] }
        var lastRes = aec.processMic(&echoFrame, at: 100.05)
        for step in 0..<4 {
            var frame = [Float](repeating: 0, count: 320)
            for i in 0..<320 { frame[i] = 0.4 * ref[ref.count - 320 - 480 + i] }
            lastRes = aec.processMic(&frame, at: 100.07 + Double(step) * 0.02)
        }
        check(lastRes.active && !lastRes.doubleTalk, "pure TTS echo does not trigger barge-in")
        var bargeFrame = [Float](repeating: 0, count: 320)
        for i in 0..<320 { bargeFrame[i] = 0.4 * ref[ref.count - 320 - 480 + i] + 0.65 * sin(Float(i) * 0.41) }
        let bargeRes = aec.processMic(&bargeFrame, at: 100.18)
        check(bargeRes.active && bargeRes.doubleTalk, "near-end user speech triggers immediate double-talk barge-in")

        // Played in many small pieces, the end of the answer is still the end.
        let ended = EchoCanceller()
        for piece in 0..<34 { ended.pushReference(Array(ref.prefix(1600)), sampleRate: 16_000, at: 200 + Double(piece) * 0.1) }
        var follow = [Float](repeating: 0, count: 320)
        for i in 0..<320 { follow[i] = 0.02 * sin(Float(i) * 0.25) }
        check(ended.processMic(&follow, at: 203.6).active && !ended.processMic(&follow, at: 203.9).active, "its owner is heard again right after an answer")

        // 4. Deterministic sorted JSON serialization preserves byte-identical prefix caching.
        let t = ModelTurn(rules: "R", messages: [
            .init(owner: true, "u1"), .init(owner: false, "a1"),
            .init(owner: true, "u2"), .init(owner: false, "a2"),
            .init(owner: true, "u3"),
        ])
        let r1 = try! ProviderWire.request(.claude, ProviderSetup(.claude), key: "K", t).httpBody!
        let r2 = try! ProviderWire.request(.claude, ProviderSetup(.claude), key: "K", t).httpBody!
        check(r1 == r2, "byte-identical JSON request body")
        let s1 = String(decoding: r1, as: UTF8.self)
        check(s1.components(separatedBy: "ephemeral").count - 1 == 3, "system + 2 rolling prefix cache breakpoints on Claude")
    }
}

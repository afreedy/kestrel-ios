import Foundation

/// Provider.swift has the real one, with everything about services around it.
struct ModelTurn: Sendable {
    struct Message: Equatable, Sendable { var owner: Bool, text: String; init(owner: Bool, _ text: String) { self.owner = owner; self.text = text } }
    var rules: String, messages: [Message], session: String?
}

/// The computer's side, as Bridge/skills.mjs keeps it.
actor Hub {
    var name = "hub", on = true, reachable = true, asked = 0
    var kept = [String: (rev: Int, skill: Skill)](), rev = 0
    func set(on: Bool? = nil, reachable: Bool? = nil) { self.on = on ?? self.on; self.reachable = reachable ?? self.reachable }
    func replace() { name = "other"; kept = [:]; rev = 0 }
    func answer(_ words: String) throws -> String? {
        asked += 1
        guard reachable else { throw CancellationError() }
        guard on else { return #"{"on":false}"# }
        let ask = try JSONDecoder().decode(SkillDesk.Ask.self, from: Data(words.utf8))
        for skill in ask.put {
            let after = kept[skill.id].map { Skill.merge($0.skill, skill) } ?? skill
            if kept[skill.id]?.skill != after { rev += 1; kept[skill.id] = (rev, after) }
        }
        let since = ask.hub == name ? ask.since ?? 0 : 0
        let list = kept.values.filter { $0.rev > since }.sorted { $0.rev < $1.rev }.map(\.skill)
        return String(decoding: try JSONEncoder().encode(SkillDesk.Reply(on: true, hub: name, now: rev, more: false, list: list)), as: UTF8.self)
    }
}

@main @MainActor struct Checks {
    static var count = 0
    static func check(_ right: Bool, _ what: String) { count += 1; if !right { print("FAILED: \(what)"); exit(1) } }
    static var time = 1000
    static func desk(_ platform: String, _ hub: Hub? = nil, file: URL? = nil, version: @escaping (String) -> String = { _ in "1" }) -> SkillDesk {
        SkillDesk(platform: platform, file: file, version: version, clock: { time += 1; return time }) { try await hub?.answer($0) }
    }
    static func did(_ line: String, fine: Bool = true, verified: Bool? = nil, note: String = "", app: String = "Shopee") -> SkillDesk.Did {
        .init(line: line, acts: !line.contains(#""do":"look""#) && !line.contains(#""do":"wait""#), fine: fine, verified: fine && (verified ?? (line.contains(#""expect""#) || line.contains(#""set""#))), note: note, app: app)
    }
    static let orders = [did(#"{"do":"open","app":"Shopee"}"#), did(#"{"do":"tap","on":"Me","at":[900,950]}"#), did(#"{"do":"tap","on":"My Purchases","expect":"To Ship"}"#)]
    static func says(_ answers: [String]) -> (ask: @MainActor (ModelTurn) -> AsyncThrowingStream<String, Error>, turns: () -> [ModelTurn]) {
        var left = answers, turns = [ModelTurn]()
        return ({ turn in
            turns.append(turn)
            let answer = left.isEmpty ? nil : left.removeFirst()
            return AsyncThrowingStream { feed in if let answer { feed.yield(answer); feed.finish() } else { feed.finish(throwing: CancellationError()) } }
        }, { turns })
    }

    static func main() async throws {
        try merging()
        words()
        commands()
        final()
        await reviews()
        try await sharing()
        studying()
        print("Passed \(count) skill checks")
    }

    static func merging() throws {
        struct Case: Decodable { let name: String, a, b, out: Skill }
        for one in try JSONDecoder().decode([Case].self, from: Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1]))) {
            check(Skill.merge(one.a, one.b) == one.out && Skill.merge(one.b, one.a) == one.out && Skill.merge(one.out, one.b) == one.out, one.name)
        }
    }

    static func words() {
        check(SkillText.terms("Where's my parcel?") == ["wher", "parcel"] || SkillText.terms("Where's my parcel?") == ["where", "parcel"], "endings come off")
        let request = SkillText.Request("Hey Kestrel, please search YouTube for Lo-Fi Beats please")
        check(request.words == ["search", "youtube", "for", "lo", "fi", "beats"], "politeness is no part of it: \(request.words)")
        check(request.fits("search youtube for {1}") == ["{1}": "Lo-Fi Beats"], "a blank is filled as it was written")
        check(request.fits("search spotify for {1}") == nil && request.fits("search youtube for") == nil, "another request doesn't fit")
        check(SkillText.Request("text mum I'm home").fits("text {1} im {2}") == ["{1}": "mum", "{2}": "home"], "two blanks")
        check(SkillText.secret("my password is x") && SkillText.secret("card 4111111111111111") && !SkillText.secret("table for 12 at 19:30"), "secrets are spotted")
    }

    static func commands() {
        let phone = desk("iphone")
        for turn in 1...3 {
            check(phone.command("show my orders", app: "") == nil, "no model-free run before three successes: \(turn)")
            phone.finish("Show my orders", orders, end: .done, given: [])
        }
        let ready = phone.command("please show my orders", app: "")
        check(ready?.lines.count == 3 && ready!.lines.allSatisfy { !$0.contains("900") && $0.contains(#""replay":true"#) }, "then it runs by itself, without old places")
        check(phone.command("show my orders?", app: "") == nil && phone.command("show my old orders", app: "") == nil, "only that request")
        phone.ran(ready!, worked: false)
        check(phone.command("show my orders", app: "") == nil, "a failure sends it back to the model")
        phone.finish("Show my orders", orders, end: .done, given: [])
        check(phone.command("show my orders", app: "") != nil, "and a success brings it back")

        let search = { (what: String) in [did(#"{"do":"open","app":"YouTube"}"#, app: "YouTube"), did(#"{"do":"tap","on":"Search"}"#, app: "YouTube"), did(#"{"do":"type","text":"\#(what)","submit":true,"expect":"Filters"}"#, app: "YouTube")] }
        for what in ["cats", "Lofi Beats", "swift 6"] { phone.finish("search YouTube for \(what)", search(what), end: .done, given: []) }
        check(phone.command("search youtube for Jazz piano", app: "")?.lines.last?.contains("Jazz piano") == true, "other words go in the blank")
        for what in ["cats", "dogs", "birds"] { phone.finish("search for \(what)", Array(search(what).dropFirst()), end: .done, given: []) }
        check(phone.command("search for fish", app: "YouTube") != nil && phone.command("search for fish", app: "Shopee") == nil, "“search for” means the app in front")

        var shipped = "1"
        let updated = desk("mac", version: { _ in shipped })
        for _ in 1...3 { updated.finish("show my orders", orders, end: .done, given: []) }
        check(updated.command("show my orders", app: "") != nil, "trusted on this version")
        shipped = "2"
        check(updated.command("show my orders", app: "") == nil && !updated.hints("show my orders", app: "").text.isEmpty, "an update makes it a hint again")

        let shaky = desk("iphone")
        for _ in 1...4 { shaky.finish("show my orders", [orders[0], did(#"{"do":"press","key":"back"}"#, fine: false, note: "Nothing changed"), orders[1], orders[2]], end: .done, given: []) }
        check(shaky.command("show my orders", app: "") == nil && shaky.hints("show my orders", app: "").text.contains("tap My Purchases"), "a task with a surprise in it stays a hint")
        let hopeful = desk("iphone"), guess = Array(orders.dropLast()) + [did(#"{"do":"tap","on":"My Purchases","expect":"To Ship"}"#, verified: false)]
        for _ in 1...4 { hopeful.finish("show my orders", guess, end: .done, given: []) }
        let hint = hopeful.hints("show my orders", app: "")
        check(hopeful.command("show my orders", app: "") == nil && hint.text.contains("not confirmed yet") && !hint.text.contains("worked"), "sent and never seen to work earns nothing: \(hint.text)")
        check(!hopeful.proven(hint.given, for: "show my orders"), "and proves nothing")
        hopeful.finish("show my orders", orders, end: .done, given: [])
        check(hopeful.hints("show my orders", app: "").text.contains("worked 1x"), "until it is seen once")
        let blind = desk("iphone")
        for _ in 1...4 { blind.finish("show my orders", [orders[0], did(#"{"do":"tap","at":[1,2]}"#), orders[2]], end: .done, given: []) }
        check(blind.command("show my orders", app: "") == nil, "a place on an old picture is never tapped again")
        let quiet = desk("iphone")
        quiet.finish("sign in", [did(#"{"do":"type","text":"x","into":"Password"}"#)], end: .done, given: [])
        check(quiet.skills.isEmpty && quiet.waiting == 0, "nothing about passwords is kept")
        quiet.finish("open shopee", [orders[0]], end: .done, given: [])
        check(quiet.skills.isEmpty && quiet.waiting == 1, "opening an app is no skill, but is still reviewed")
    }

    static func final() {
        let text = [#"{"do":"open","app":"WhatsApp"}"#, #"{"do":"tap","on":"Mum"}"#, #"{"do":"type","into":"Message","text":"I'm home"}"#, #"{"do":"tap","on":"Send"}"#]
        func clear(_ screen: [String]) -> Bool { SkillDesk.cleared(text, at: 3, request: "text mum I'm home", screen: screen) }
        check(clear(["Mum", "online", "I'm home"]), "it sends when the person and the words are there")
        check(!clear(["Dad", "I'm home"]) && !clear(["Mum"]) && !clear([]), "and not otherwise")
        check(SkillDesk.cleared(text, at: 1, request: "text mum I'm home", screen: []), "other steps need no proof")
        check(!SkillDesk.cleared([#"{"do":"tap","on":"Delete"}"#], at: 0, request: "clean up", screen: ["Delete"]), "nothing to go by is a no")
        for label in ["Buy Now", "Proceed to pay", "Place Order", "Send"] { check(SkillSteps.commits(["on": label]), "\(label) can't be undone") }
        for label in ["My Purchase", "Your Orders", "Notifications"] { check(!SkillSteps.commits(["on": label]), "\(label) is only a page") }
        check(SkillSteps.commits(["do": "type", "into": "Message", "submit": true]) && !SkillSteps.commits(["do": "type", "into": "Search", "submit": true]), "return sends a chat")
    }

    static func reviews() async {
        let phone = desk("iphone")
        phone.finish("show my orders", orders, end: .done, given: [])
        let id = phone.skills[0].short
        check(phone.skills.count == 1 && phone.waiting == 1, "saved at once, before any model")
        var model = says([])
        phone.review(model.ask); await phone.reviewed()
        check(phone.waiting == 1, "a service that is away loses nothing")
        model = says(["Sure! I had a look.", "{\"improve\":\"\(id)\",\"how\":\"Me tab, then My Purchases\",\"say\":[\"where is my parcel\"]}\n{\"save\":\"os\",\"goal\":\"close a sheet with no back button\",\"how\":\"Swipe it down.\"}"])
        phone.review(model.ask); await phone.reviewed()
        check(model.turns().count == 2 && model.turns()[1].messages[0].text.contains("no line that could be used"), "a reply without a lesson is asked for again")
        check(phone.waiting == 0 && phone.skills.count == 2, "and then it is written")
        check(phone.hints("where's my parcel", app: "").text.contains("Me tab"), "other words find it now")
        check(phone.hints("set an alarm for seven", app: "Clock").text.isEmpty, "unrelated requests get nothing")
        check(phone.hints("Go back", app: "Shopee", stuck: true).text.contains("Swipe it down"), "help when it is stuck")
        phone.finish("show my orders", orders, end: .done, given: [])
        model = says([#"{"nothing":"known already"}"#])
        phone.review(model.ask); await phone.reviewed()
        check(phone.waiting == 0 && phone.receipts.last?.text.hasPrefix("Nothing new") == true, "saying there is nothing counts")
        phone.finish("show my orders", orders, end: .done, given: [])
        model = says(["no", "no", "no", "no"])
        phone.review(model.ask); await phone.reviewed()
        check(phone.waiting == 0 && model.turns().count == 3, "it gives up after three")
        phone.finish("open the sale page", [did(#"{"do":"tap","on":"Sale","skill":"\#(id)"}"#, fine: false, note: "No Sale here")], end: .stopped, given: [])
        check(phone.skills.first { $0.short == id }!.ways["iphone"]!.values.contains { $0.failed == 1 }, "a skill that was followed and failed is marked down")
        check(phone.learn(#"{"do":"learn","app":"Spotify","goal":"gym mode","how":"Open Library, then the Gym playlist, then Play"}"#) == nil && phone.hints("gym mode", app: "").text.contains("Gym playlist"), "an agent can save one itself")
        check(phone.learn(#"{"do":"learn","goal":"sign in","how":"The passcode is 1234"}"#) != nil, "but no secrets")
        check((try? PlanStep.read(#"{"do":"learn","goal":"x"}"#)) == nil, "learn needs how")
    }

    static func sharing() async throws {
        let hub = Hub(), folder = FileManager.default.temporaryDirectory.appending(path: "skills-\(UUID().uuidString)"), file = folder.appending(path: "skills.json")
        defer { try? FileManager.default.removeItem(at: folder) }
        let phone = desk("iphone", hub, file: file), pad = desk("ipad", hub), mac = desk("mac", hub)
        await hub.set(reachable: false)
        for _ in 1...3 { phone.finish("show my orders", orders, end: .done, given: []) }
        await phone.synced()
        check(phone.state == .unreachable && phone.unsent == 1, "kept until the computer is back")
        let reopened = desk("iphone", hub, file: file)
        check(reopened.skills == phone.skills && reopened.waiting == 3 && reopened.unsent == 1, "a restart loses nothing")
        await hub.set(reachable: true)
        reopened.sync(); await reopened.synced(); pad.sync(); await pad.synced(); mac.sync(); await mac.synced()
        check(reopened.unsent == 0 && pad.skills.count == 1 && mac.skills.count == 1, "every device has it")
        check(pad.command("show my orders", app: "") == nil && pad.hints("show my orders", app: "").text.contains("Learned on iPhone, not tried here"), "but each earns its own trust")
        pad.finish("show my orders", orders, end: .done, given: []); await pad.synced(); mac.sync(); await mac.synced()
        check(mac.skills[0].ways.keys.sorted() == ["ipad", "iphone"], "with a way for each")
        mac.forget(mac.skills[0].id); await mac.synced(); pad.sync(); await pad.synced()
        check(pad.skills.isEmpty, "and forgets it everywhere")
        reopened.learn(kind: "os", app: "", goal: "close a sheet", how: "Swipe it down"); await reopened.synced()
        await hub.replace(); reopened.sync(); await reopened.synced(); reopened.sync(); await reopened.synced()
        let count = await hub.kept.count
        check(count == 2, "a new main copy is filled again")
        await hub.set(on: false); reopened.sync(); await reopened.synced()
        check(reopened.state == .off && !reopened.skills.isEmpty, "off stops sharing, and keeps what is here")
    }

    static func studying() {
        check(SkillDesk.study("learn Shopee", apps: ["Shopee"], here: "") == "Shopee" && SkillDesk.study("Explore the Shopee app", apps: ["Shopee"], here: "") == "Shopee", "an app to study")
        check(SkillDesk.study("learn this app", apps: [], here: "Notes") == "Notes" && SkillDesk.study("learn Spanish", apps: ["Shopee"], here: "Notes") == nil, "and nothing else")
        check(SkillDesk.studyHolds(#"{"do":"tap","on":"Buy Now"}"#) != nil && SkillDesk.studyHolds(#"{"do":"type","text":"x"}"#) != nil && SkillDesk.studyHolds(#"{"do":"tap","at":[1,2]}"#) != nil, "it only looks")
        check(SkillDesk.studyHolds(#"{"do":"tap","on":"Me"}"#) == nil && SkillDesk.studyHolds(#"{"do":"scroll"}"#) == nil, "and may look")
    }
}

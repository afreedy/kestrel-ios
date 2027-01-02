import CoreGraphics
import Foundation

/// The phone as a plan sees it. The live one is `PlanCall`; tests use a drawn one.
@MainActor protocol PlanPhone: AnyObject {
    var now: Double { get }
    var alive: Bool { get }
    var frame: CGImage? { get }
    /// Goes up when another app or page comes to the front.
    var view: UInt64 { get }
    /// Monotonic fencing token incremented on barge-in, steer stop/wait, view change, or fence().
    var epoch: UInt64 { get }
    var inputUnconfirmed: Bool { get }
    /// When the picture last looked different, and when one last arrived.
    var changedAt: Double { get }
    var seenAt: Double { get }
    /// Text on the newest picture. Kept until the picture changes.
    func prepareText()
    func text() async -> [ScreenItem]
    /// Faster two-tier OCR lookup; falls back to `text()` for test doubles.
    func text(fast: Bool) async -> [ScreenItem]
    /// Controls as iOS describes them. Nil when it doesn't answer in time.
    func controls() async -> [ScreenItem]?
    func perform(_ gesture: Gesture) async -> Bool
    /// Epoch-fenced gesture delivery; stale tokens are dropped before touching the phone.
    func perform(_ gesture: Gesture, epoch: UInt64) async -> Bool
    /// Event-driven wait until either a newer screen frame arrives or `deadline` elapses.
    func waitFrame(until deadline: Double) async
    func pause(_ seconds: Double) async
    func say(_ text: String)
}

extension PlanPhone {
    var epoch: UInt64 { 0 }
    var inputUnconfirmed: Bool { false }
    func prepareText() {}
    func text(fast: Bool) async -> [ScreenItem] { await text() }
    func perform(_ gesture: Gesture, epoch: UInt64) async -> Bool {
        guard self.epoch == epoch else { return false }
        return await perform(gesture)
    }
    func waitFrame(until deadline: Double) async {
        let rem = deadline - now
        await pause(min(0.015, max(0.005, rem)))
    }
}

/// Carries out a plan as it arrives. It goes on by itself while the screen is
/// what the plan expected, and stops at the first surprise. A step that may have
/// reached the phone is never sent again.
@MainActor final class PlanExecutor {
    enum Outcome: Equatable, Sendable {
        /// Done, and the screen or the switch itself showed it.
        case did(String), already(String)
        /// It reached the phone. Nothing was there to check it by.
        case sent(String)
        /// Nothing was sent for this step.
        case held(String)
        /// It was sent, and the screen isn't what was expected.
        case unsure(String)
        /// The plan goes on.
        var fine: Bool { switch self { case .did, .already, .sent: true; default: false } }
        /// Seen to have worked. Only this teaches Kestrel anything.
        var verified: Bool { switch self { case .did, .already: true; default: false } }
        var note: String { switch self { case .did(let n), .already(let n), .sent(let n), .held(let n), .unsure(let n): n } }
    }
    private unowned let phone: any PlanPhone
    /// The picture the model saw, and the app or page it was of.
    private var picture: (image: CGImage, view: UInt64)?
    /// What was on it, by number.
    private var list = ScreenList()
    /// Latest known screen items and the frame revision they came from, for zero-cost `expect` baselines.
    private var lastScreen: (items: [ScreenItem], changedAt: Double, view: UInt64)?
    /// Something changed the page since that picture, so its places are void.
    private var left = false
    private(set) var acted = false
    private var inputUnconfirmed = false
    /// A remembered route. Nobody looked at the screen before it, so a step that
    /// looks done already goes back to the model instead.
    var remembered = false
    /// Said when nothing on the page has those words.
    nonisolated static let missing = "isn't on the screen"
    init(_ phone: any PlanPhone) { self.phone = phone }

    /// `view` is the page the picture was taken of, which may not be in front anymore.
    func saw(_ image: CGImage?, _ list: ScreenList = ScreenList(), view: UInt64? = nil) {
        picture = image.map { ($0, view ?? phone.view) }
        self.list = image == nil ? ScreenList() : list
        let initial = list.items + list.read
        lastScreen = image != nil && !initial.isEmpty ? (initial, phone.changedAt, view ?? phone.view) : nil
        left = false
        acted = false
    }

    private func cachedBaseline() -> [ScreenItem]? {
        guard let cached = lastScreen, cached.view == phone.view, !cached.items.isEmpty else { return nil }
        if cached.changedAt == phone.changedAt || (!left && !acted) {
            return cached.items
        }
        return nil
    }

    func run(_ step: PlanStep, next: PlanStep? = nil) async -> Outcome {
        guard phone.alive else { return .held("The phone can't be reached right now.") }
        inputUnconfirmed = false
        let before = phone.now, shown = step.check == nil ? nil : phone.frame
        let exactLabel = remembered && step.replay
        if remembered, let check = step.check, step.acts {
            // An app may well open where its owner left it.
            if step.opens {
                // Opening establishes the app for the rest of the recipe.
            } else if case .tap = step.act, case .shows(let words) = check {
                // iPad Settings can already show this destination beside
                // its sidebar. Use the same check that would follow the tap.
                let token = phone.epoch
                if await holds(check), token == phone.epoch, !Task.isCancelled {
                    return .already("The screen already shows \(words).")
                }
            } else if await holds(check) { return .held("The screen already showed \(check.words).") }
        }
        var preExistingNote: String?
        if !remembered, step.acts, !step.opens, case .shows? = step.check {
            preExistingNote = StepVerify.preExistingExpect(
                check: step.check, acts: step.acts, opens: step.opens, baseline: cachedBaseline(), shows: ScreenFinder.shows
            )
        }
        /// Consecutive same-screen actions (keypad taps, multiple toggles, tap-then-type)
        /// skip full page-transition settles to maximize verified action chunking speed.
        let sameScreenBurstNext: Bool = {
            guard (step.check == nil || preExistingNote != nil), let upcoming = next?.act else { return false }
            switch upcoming {
            case .tap(let target):
                if target.spot != nil || target.number != nil { return true }
                if case .tap(let current) = step.act {
                    return StepVerify.isKeypadLabel(current.words) && StepVerify.isKeypadLabel(target.words)
                }
                return false
            case .type(_, _, let into): return into == nil || into?.spot != nil || into?.number != nil
            case .set(let target, _): return target.words != nil
            case .move(let gestures):
                return !gestures.isEmpty && gestures.allSatisfy {
                    if case .enter = $0 { return true }
                    if case .erase = $0 { return true }
                    return false
                }
            default: return false
            }
        }()
        let token = phone.epoch
        var inputAfter: Double?
        switch step.act {
        case .open(let app):
            inputAfter = phone.now
            guard await send([.open(app)], epoch: token) else { return deliveryFailure("No app opened under the name \(app).") }
            left = true
            // When an explicit check follows, let event-driven `met(check)` detect the new page immediately.
            if step.check == nil { await settle(since: before, least: 0.18, most: 1.6, rest: 0.09) }
        case .tap(let target):
            let startView = phone.view
            let beforeFrame = phone.frame
            let tapped: Placed
            let beforeChangedAt: Double
            switch await placeItem(target, exact: exactLabel) {
            case .failure(let why): return .held(why.why)
            case .success(let found):
                tapped = found
                if preExistingNote == nil, !remembered, let items = found.screenItems {
                    preExistingNote = StepVerify.preExistingExpect(
                        check: step.check, acts: true, opens: false, baseline: items, shows: ScreenFinder.shows
                    )
                }
                beforeChangedAt = phone.changedAt
                inputAfter = phone.now
                guard await send([.tap(found.spot.x, found.spot.y)], epoch: token) else { return deliveryFailure("The tap didn't arrive.") }
            }
            let effectiveCheck = preExistingNote == nil ? step.check : nil
            let tapAt = inputAfter ?? before
            if sameScreenBurstNext && effectiveCheck == nil {
                await settle(since: tapAt, least: 0.02, most: 0.05, rest: 0.02)
            } else if effectiveCheck == nil {
                await settle(since: tapAt, least: 0.07, most: 0.8, rest: 0.09)
                if phone.view == startView, phone.seenAt > tapAt, phone.changedAt <= beforeChangedAt {
                    let allowSilent = StepVerify.tapMayNotChangeScreen(
                        label: tapped.item?.words ?? target.words,
                        picked: tapped.item?.picked == true
                    )
                    if !allowSilent {
                        // Give slow pages the full settle window before declaring a dead tap; wakes immediately on frame arrival.
                        let deadDeadline = tapAt + 0.85
                        while phone.alive, !Task.isCancelled, phone.now < deadDeadline,
                              phone.view == startView, phone.changedAt <= beforeChangedAt {
                            await phone.waitFrame(until: deadDeadline)
                        }
                        if phone.view == startView, phone.seenAt > tapAt, phone.changedAt <= beforeChangedAt {
                            let localChanged: Bool = {
                                guard let beforeFrame, let afterFrame = phone.frame, beforeFrame !== afterFrame,
                                      let diff = ScreenPatch.change(beforeFrame, afterFrame, x: tapped.spot.x, y: tapped.spot.y) else { return false }
                                return diff > 2.5
                            }()
                            if !localChanged {
                                return .unsure("Nothing on the screen changed after it.")
                            }
                        } else if phone.changedAt > beforeChangedAt {
                            await settle(since: phone.changedAt, least: 0.05, most: 0.35, rest: 0.09)
                        }
                    }
                }
            }
        case .hold(let target, let seconds):
            switch await place(target) {
            case .failure(let why): return .held(why.why)
            case .success(let spot): guard await send([.hold(spot.x, spot.y, seconds)], epoch: token) else { return deliveryFailure("It didn't arrive.") }
            }
            await settle(since: before, least: 0.07, most: 0.85, rest: 0.09)
        case .set(let target, let on): return await flip(target, on: on, epoch: token)
        case .type(let text, let submit, let into):
            if let into {
                switch await placeItem(into) {
                case .failure(let why): return .held(why.why)
                case .success(let found):
                    if preExistingNote == nil, !remembered, let items = found.screenItems {
                        preExistingNote = StepVerify.preExistingExpect(
                            check: step.check, acts: true, opens: false, baseline: items, shows: ScreenFinder.shows
                        )
                    }
                    guard await send([.tap(found.spot.x, found.spot.y)], epoch: token) else { return deliveryFailure("The field wasn't tapped.") }
                }
                await settle(since: before, least: 0.10, most: 0.40, rest: 0.07)
            }
            guard let strokes = PhoneMove.typing(text) else { return .held("The keyboard doesn't have those characters.") }
            for (index, stroke) in (strokes + (submit ? [.enter] : [])).enumerated() {
                guard await send([stroke], epoch: token) else {
                    return index == 0 && into == nil ? deliveryFailure("The text didn't arrive.") : .unsure("Only part of the text may have arrived. Look before typing more.")
                }
            }
            if submit { left = true }
            let effectiveCheck = preExistingNote == nil ? step.check : nil
            await settle(since: phone.now - 0.01, least: 0.04, most: submit && effectiveCheck == nil ? 1.3 : 0.30, rest: 0.07)
        case .move(let gestures) where step.opens:
            inputAfter = phone.now
            guard await send(gestures, epoch: token) else { return deliveryFailure("That page didn't open.") }
            left = true
        case .move(let gestures):
            for (index, gesture) in gestures.enumerated() {
                guard await send([gesture], epoch: token) else { return index == 0 ? deliveryFailure("It didn't arrive.") : .unsure("Only \(index) of \(gestures.count) arrived.") }
            }
            left = true
            let burstMove: Bool = {
                guard (step.check == nil || preExistingNote != nil), case .move = next?.act else { return false }
                return true
            }()
            if burstMove {
                await settle(since: before, least: 0.14, most: 0.35, rest: 0.08)
            } else {
                await settle(since: before, least: 0.08, most: 0.75, rest: 0.09)
            }
        case .wait(let words, let seconds):
            if let words {
                guard await met(.shows(words), within: seconds) else { return .held("\(words) didn't appear in \(Int(seconds.rounded())) seconds.") }
            } else { await phone.pause(seconds) }
            left = true
        case .all(let sweep): return await sweepAll(sweep, epoch: token)
        case .say(let text): phone.say(text)
        // The call itself does the remembering and device handoff.
        case .look, .remember, .forget, .learn, .ask, .answer, .done, .ignore, .hangUp, .handoff: break
        }
        if let preExistingNote {
            return .sent(preExistingNote)
        }
        if let check = step.check {
            if !exactLabel, case .on(let words) = check, case .tap(let target) = step.act, target.words == words,
               await chosen(words, since: before, shown: shown) {
                return .sent("The screen changed. iOS doesn't say whether \"\(words)\" is on.")
            }
            var limit = 2.5
            if step.opens { limit = 5 }
            guard await met(check, within: limit, resting: true, after: inputAfter) else {
                let why = "It was sent, but \(describe(check)) didn't come true."
                return step.acts ? .unsure(why) : .held(why)
            }
            // Wait for any in-flight navigation push/sheet animation to land before the
            // next chunked step taps, so iOS doesn't drop touches on a sliding view.
            if case .shows = check, next?.acts == true {
                await settle(since: max(before, phone.changedAt - 0.001), least: 0.06, most: 0.35, rest: 0.10)
            }
            return .did("")
        }
        return step.acts ? .sent("") : .did("")
    }

    /// Parses an unambiguous single-step on-screen command ("tap General",
    /// "turn off Wi-Fi") that can be executed locally without calling a model.
    nonisolated static func directStep(_ words: String) -> PlanStep? {
        guard !words.contains("?") else { return nil }
        var plain = words.lowercased().filter { $0.isLetter || $0.isNumber || $0 == " " || $0 == "&" || $0 == "-" }
            .split(separator: " ").joined(separator: " ")
        var changed = true
        while changed {
            changed = false
            for extra in ["kestrel ", "hey ", "okay ", "ok ", "please ", "can you ", "could you ", "just ", "now "]
            where plain.hasPrefix(extra) && plain.count > extra.count { plain.removeFirst(extra.count); changed = true }
            for extra in [" please", " now", " for me", " button", " toggle", " switch"]
            where plain.hasSuffix(extra) && plain.count > extra.count { plain.removeLast(extra.count); changed = true }
        }
        let blocked: Set<String> = ["and", "then", "after", "before", "in", "into", "from", "with", "to", "at", "for"]
        func cleanTarget(_ raw: String) -> String? {
            var target = raw
            if target.hasPrefix("the ") { target.removeFirst(4) }
            let parts = target.split(separator: " ").map(String.init)
            guard (1...4).contains(parts.count), !parts.contains(where: { blocked.contains($0) }) else { return nil }
            return target
        }
        for verb in ["tap ", "click ", "hit ", "select ", "press "] where plain.hasPrefix(verb) {
            guard let target = cleanTarget(String(plain.dropFirst(verb.count))),
                  !["home", "back", "return", "enter", "delete", "search", "spotlight"].contains(target), RouteMemory.safeLabel(target) else { return nil }
            return PlanStep(act: .tap(.init(words: target)))
        }
        for verb in ["turn on ", "enable ", "switch on "] where plain.hasPrefix(verb) {
            guard let target = cleanTarget(String(plain.dropFirst(verb.count))), RouteMemory.safeLabel(target) else { return nil }
            return PlanStep(act: .set(.init(words: target), true))
        }
        for verb in ["turn off ", "disable ", "switch off "] where plain.hasPrefix(verb) {
            guard let target = cleanTarget(String(plain.dropFirst(verb.count))), RouteMemory.safeLabel(target) else { return nil }
            return PlanStep(act: .set(.init(words: target), false))
        }
        return nil
    }

    /// Tries a direct single-step command ONLY against what is already
    /// unambiguously visible on the current screen (no scrolling, no guessing).
    /// Returns nil without touching the phone if it isn't right here, so the
    /// caller can hand it to the model seamlessly.
    func tryDirect(_ step: PlanStep) async -> Outcome? {
        guard phone.alive else { return nil }
        inputUnconfirmed = false
        let token = phone.epoch
        let revision = phone.changedAt
        switch step.act {
        case .tap(let target):
            guard let words = target.words else { return nil }
            var items = await phone.text(fast: true)
            var found = ScreenFinder.find(words, in: items)
            if found == .none {
                async let accurate = phone.text(fast: false)
                async let known = phone.controls()
                items = await accurate + (await known ?? [])
                found = ScreenFinder.find(words, in: items)
            }
            guard case .one(let item) = found, ScreenFinder.plain(item.words) == ScreenFinder.plain(words),
                  revision == phone.changedAt else { return nil }
            let startView = phone.view
            let beforeFrame = phone.frame
            let beforeChangedAt = phone.changedAt
            let before = phone.now
            let spot = item.press(pad: DeviceForm.pad)
            guard await send([.tap(spot.x, spot.y)], epoch: token) else {
                return inputUnconfirmed ? deliveryFailure("The tap did not confirm.") : nil
            }
            await settle(since: before, least: 0.08, most: 0.6, rest: 0.08)
            if phone.view == startView, phone.seenAt > before, phone.changedAt <= beforeChangedAt,
               !StepVerify.tapMayNotChangeScreen(label: item.words, picked: item.picked) {
                let deadDeadline = before + 0.85
                while phone.alive, !Task.isCancelled, phone.now < deadDeadline,
                      phone.view == startView, phone.changedAt <= beforeChangedAt {
                    await phone.waitFrame(until: deadDeadline)
                }
                if phone.view == startView, phone.seenAt > before, phone.changedAt <= beforeChangedAt {
                    let localChanged: Bool = {
                        guard let beforeFrame, let afterFrame = phone.frame, beforeFrame !== afterFrame,
                              let diff = ScreenPatch.change(beforeFrame, afterFrame, x: spot.x, y: spot.y) else { return false }
                        return diff > 2.5
                    }()
                    if !localChanged { return .unsure("Nothing on the screen changed after it.") }
                }
            }
            return .sent("")
        case .set(let target, let on):
            guard let words = target.words, let found = toggle(words, in: await phone.controls()),
                  revision == phone.changedAt, token == phone.epoch else { return nil }
            if found.on == on { return .already("\(words) was already \(on ? "on" : "off").") }
            let spot = found.press(pad: DeviceForm.pad)
            guard await send([.tap(spot.x, spot.y)], epoch: token) else {
                return inputUnconfirmed ? deliveryFailure("The tap did not confirm.") : nil
            }
            return await met(on ? .on(words) : .off(words), within: 2, y: found.box.midY) ? .did("\(words) is \(on ? "on" : "off").")
                : .unsure("\(words) was tapped, but it doesn't read as \(on ? "on" : "off").")
        default:
            return nil
        }
    }
    private func describe(_ check: PlanStep.Check) -> String {
        switch check {
        case .shows(let w): "\"\(w)\" on screen"
        case .gone(let w): "\"\(w)\" gone"
        case .on(let w): "\"\(w)\" on"
        case .off(let w): "\"\(w)\" off"
        }
    }

    /// iOS describes switches, but not every choice, such as a picture with a
    /// tick below it. Waiting for a state that never comes and asking the model
    /// again cost seconds. The choice was there, was tapped, and the page is
    /// another one now that it has come to rest.
    private func chosen(_ words: String, since: Double, shown: CGImage?) async -> Bool {
        guard let shown else { return false }
        await settle(since: since, least: 0.12, most: 1.0, rest: 0.12)
        guard phone.alive, !Task.isCancelled, !(await holds(.on(words))), let known = await phone.controls(), let after = phone.frame else { return false }
        let named = known.filter { ScreenFinder.plain($0.words) == ScreenFinder.plain(words) }
        guard !named.isEmpty, named.allSatisfy({ $0.on == nil }) else { return false }
        return ScreenPatch.differs(ScreenPatch.outline(shown), ScreenPatch.outline(after))
    }

    // MARK: Acting

    private func deliveryFailure(_ note: String) -> Outcome {
        inputUnconfirmed ? .unsure("The input may have been sent. Check the current screen before acting again.") : .held(note)
    }

    private func send(_ gestures: [Gesture], epoch: UInt64? = nil) async -> Bool {
        let token = epoch ?? phone.epoch
        for gesture in gestures {
            guard phone.alive, !Task.isCancelled, phone.epoch == token else { return false }
            acted = true
            guard await phone.perform(gesture, epoch: token) else {
                inputUnconfirmed = phone.inputUnconfirmed
                return false
            }
        }
        return true
    }

    private struct Lost: Error { let why: String }
    /// What a step points at, by its number, its words and its place together.
    private func meaning(_ asked: PlanStep.Target) -> Result<(target: PlanStep.Target, item: ScreenItem?), Lost> {
        let current = !left && picture?.view == phone.view
        if let number = asked.number {
            guard current else {
                guard asked.words != nil else { return .failure(Lost(why: "Number \(number) was on an earlier picture. Use its words, or look.")) }
                return .success((.init(words: asked.words, spot: asked.spot), nil))
            }
            do {
                if let item = try list.pick(asked) { return .success((.init(words: item.words, spot: item.press(pad: DeviceForm.pad)), item)) }
            } catch { return .failure(Lost(why: (error as? PlanStep.Refused)?.why ?? "It couldn't be read.")) }
            return .success((.init(words: asked.words, spot: asked.spot), nil))
        }
        if current, let words = asked.words, let spot = asked.spot, let item = list.misplaced(spot, for: words) {
            return .success((.init(words: words, spot: item.press(pad: DeviceForm.pad)), nil))
        }
        return .success((asked, nil))
    }
    private struct Placed {
        var spot: CGPoint
        var item: ScreenItem?
        var screenItems: [ScreenItem]?
    }
    /// A place on the picture counts while that part still looks the same. After
    /// that, or on a page the model hasn't seen, only words can find it.
    private func place(_ asked: PlanStep.Target, exact: Bool = false) async -> Result<CGPoint, Lost> {
        await placeItem(asked, exact: exact).map(\.spot)
    }
    private func placeItem(_ asked: PlanStep.Target, exact: Bool = false) async -> Result<Placed, Lost> {
        let target: PlanStep.Target
        let meantItem: ScreenItem?
        switch meaning(asked) {
        case .failure(let why): return .failure(why)
        case .success(let meant):
            target = meant.target
            meantItem = meant.item
        }
        if let spot = target.spot, !left, let picture, picture.view == phone.view, let frame = phone.frame,
           let change = ScreenPatch.change(picture.image, frame, x: spot.x, y: spot.y), change <= 34 {
            let item = meantItem ?? list.items.first(where: { $0.box.insetBy(dx: -0.01, dy: -0.01).contains(spot) })
            return .success(Placed(spot: spot, item: item, screenItems: nil))
        }
        guard let words = target.words else { return .failure(Lost(why: "The screen changed there before the tap. Look at the new screen.")) }
        var start = phone.now, end = start + 2.5
        var several = 0, described = false, pages = 0, lifted = false, last = "", looks = 0
        var close = [String]()
        /// The edge of a page, where no wheel or slider is in the way.
        func further(_ far: Double) async -> Bool {
            let from = phone.now
            guard await send([.drag(0.94, 0.72, 0.94, 0.72 - far, 0.25)]) else { return false }
            await settle(since: from, least: 0.26, most: 1.0, rest: 0.09)
            start = phone.now; end = start + 2.5; described = false; looks = 0
            return true
        }
        var preparedText = false
        repeat {
            // Something found in the middle of an animation isn't there anymore
            // when the finger comes down. A page that never rests can't hold it up.
            if phone.now - phone.changedAt < 0.08, phone.now - start < 1.2 {
                // Start one fast read during the wait. The live phone shares it
                // only while the view and frame still match.
                if !preparedText {
                    preparedText = true
                    phone.prepareText()
                }
                await phone.waitFrame(until: max(phone.now + 0.005, min(phone.changedAt + 0.08, start + 1.2)))
                continue
            }
            // Tier 1: ~7x faster OCR first.
            var items = await phone.text(fast: true)
            if !items.isEmpty { lastScreen = (items, phone.changedAt, phone.view) }
            var found = ScreenFinder.find(words, in: items, near: left ? nil : target.spot, exact: exact)
            var named = words
            if !exact, found == .none, let other = ScreenFinder.renamed(words) {
                let again = ScreenFinder.find(other, in: items, near: left ? nil : target.spot, exact: exact)
                if again != .none { found = again; named = other }
            }
            // Tier 2: If fast OCR missed or saw duplicates, run accurate OCR and
            // iOS accessibility controls in parallel instead of serially.
            if exact || found == .none || several > 0 {
                let needControls = exact || !described || phone.changedAt > end - 2.5
                async let accurate = phone.text(fast: false)
                async let known: [ScreenItem]? = needControls ? phone.controls() : nil
                let accurateItems = await accurate
                let controlItems = await known
                if needControls, controlItems != nil { described = true }
                items = accurateItems + (controlItems ?? [])
                if !items.isEmpty { lastScreen = (items, phone.changedAt, phone.view) }
                found = ScreenFinder.find(named, in: items, near: left ? nil : target.spot, exact: exact)
                if !exact, found == .none, let other = ScreenFinder.renamed(words) { found = ScreenFinder.find(other, in: items, near: left ? nil : target.spot, exact: exact) }
                if found == .none { looks += 1 }
            }
            switch found {
            case .one(let item):
                // The search bar at the bottom of a list floats over its rows.
                if left, !lifted, item.box.midY > 0.9, ScreenFinder.plain(words) != "search",
                   items.contains(where: { $0.box.midY > 0.9 && ScreenFinder.plain($0.words) == "search" }) {
                    lifted = true
                    guard await further(0.2) else { break }
                    continue
                }
                return .success(Placed(spot: item.press(pad: DeviceForm.pad), item: item, screenItems: items))
            case .several(let count): several = count
            case .none: several = 0
            }
            if several > 0, phone.now - phone.changedAt > 0.25 { break }
            if several == 0 { close = ScreenList.close(to: words, in: items) }
            // On a page nobody has looked at yet, it may be further down. A model that
            // has the name wrong gains nothing from five pages of scrolling, and one
            // that sees a label much like it can choose at once. A route that worked
            // before has the name right.
            if left, several == 0, close.isEmpty || remembered, pages < (remembered ? 5 : 2), phone.now - max(phone.changedAt, start) > 0.25 {
                let shown = items.filter { !$0.control }.map { ScreenFinder.plain($0.words) }.joined(separator: "|")
                if shown == last { break }
                last = shown
                pages += 1
                guard await further(0.42) else { break }
                continue
            }
            // Read twice with care on a page at rest, it isn't there. The model can go on sooner.
            if several == 0, looks >= 2, phone.now - max(phone.changedAt, start) > 0.7 { break }
            await phone.waitFrame(until: min(end, phone.now + 0.06))
        } while phone.now < end && phone.alive && !Task.isCancelled
        return .failure(Lost(why: several > 0 ? "There are \(several) of \"\(words)\" on the screen. Say which by its number, or a place on the new picture." : "\"\(words)\" \(Self.missing)." + (pages > 0 ? " Scrolled down \(pages == 1 ? "once" : "\(pages) times") to look for it." : "") + (close.isEmpty ? "" : " Close to it: " + close.map { "\"\($0)\"" }.joined(separator: ", ") + ".")))
    }

    private func toggle(_ words: String, in items: [ScreenItem]?, y: Double? = nil) -> ScreenItem? {
        let named = (items ?? []).filter { $0.on != nil && ScreenFinder.plain($0.words) == ScreenFinder.plain(words) }
        guard let y else { return named.count == 1 ? named[0] : nil }
        return named.min { abs($0.box.midY - y) < abs($1.box.midY - y) }.flatMap { abs($0.box.midY - y) < 0.05 ? $0 : nil }
    }
    private func flip(_ asked: PlanStep.Target, on: Bool, epoch: UInt64) async -> Outcome {
        let target: PlanStep.Target
        switch meaning(asked) {
        case .failure(let why): return .held(why.why)
        case .success(let meant):
            target = meant.target
            // There may be several switches with one label.
            if let item = meant.item, let found = toggle(item.words, in: await phone.controls(), y: item.box.midY) { return await flip(found, item.words, on: on, epoch: epoch) }
        }
        guard let words = target.words, let found = toggle(words, in: await phone.controls()) else {
            // Without its state, tapping could turn it the wrong way.
            guard !remembered, let spot = target.spot else { return .held("Couldn't read whether \"\(target.words ?? "it")\" is on. Look at the screen.") }
            guard case .success(let at) = await place(.init(words: nil, spot: spot)) else { return .held("The screen changed there. Look at the new screen.") }
            guard await send([.tap(at.x, at.y)], epoch: epoch) else { return deliveryFailure("The tap didn't arrive.") }
            await settle(since: phone.now - 0.01, least: 0.15, most: 0.8)
            return .unsure("It was tapped, but its state can't be read. Check it on the new picture.")
        }
        return await flip(found, words, on: on, epoch: epoch)
    }
    private func flip(_ found: ScreenItem, _ words: String, on: Bool, epoch: UInt64) async -> Outcome {
        if found.on == on { return .already("\(words) was already \(on ? "on" : "off").") }
        let spot = found.press(pad: DeviceForm.pad)
        guard await send([.tap(spot.x, spot.y)], epoch: epoch) else { return deliveryFailure("The tap didn't arrive.") }
        return await met(on ? .on(words) : .off(words), within: 2, y: found.box.midY) ? .did("\(words) is \(on ? "on" : "off").")
            : .unsure("\(words) was tapped, but it doesn't read as \(on ? "on" : "off").")
    }
    /// Every matching switch in a list, scrolling as it goes. Bounded, and honest
    /// about whether it reached the end.
    private func sweepAll(_ sweep: PlanStep.Sweep, epoch: UInt64) async -> Outcome {
        var changed = 0, right = Set<String>(), last = [ScreenItem](), any = false
        func wanted(_ item: ScreenItem) -> Bool {
            guard item.on != nil, item.box.midY > 0.08, item.box.midY < 0.93 else { return false }
            if sweep.skip.contains(where: { ScreenFinder.shows($0, in: [item]) }) { return false }
            return sweep.only.map { ScreenFinder.shows($0, in: [item]) } ?? true
        }
        for page in 0..<17 {
            guard phone.epoch == epoch else { return changed == 0 ? .held("Stopped.") : .unsure("\(changed) changed before interruption.") }
            guard var items = await phone.controls() else {
                return changed == 0 ? .held("iOS didn't describe the switches here. Do them one at a time.") : .unsure("\(changed) changed, then iOS stopped describing the switches.")
            }
            if page > 0, items == last { return any ? .did("\(changed) changed, \(right.count) already \(sweep.on ? "on" : "off"). Reached the end of the list.") : .held("There are no such switches here.") }
            last = items
            while let next = items.first(where: { wanted($0) && $0.on != sweep.on }) {
                any = true
                guard changed < 32 else { return .unsure("32 changed. There may be more.") }
                let spot = next.press(pad: DeviceForm.pad)
                guard await send([.tap(spot.x, spot.y)], epoch: epoch) else { return .unsure("\(changed) changed, then a tap didn't arrive.") }
                guard await met(sweep.on ? .on(next.words) : .off(next.words), within: 2, y: next.box.midY) else {
                    return .unsure("\(changed) changed. \(next.words) was tapped, but doesn't read as \(sweep.on ? "on" : "off").")
                }
                changed += 1
                left = true
                guard let again = await phone.controls() else { return .unsure("\(changed) changed, then iOS stopped describing the switches.") }
                items = again
                last = again
            }
            for item in items where wanted(item) { any = true; right.insert(item.words + "|\(page)") }
            let start = phone.now
            guard await send([.drag(0.5, 0.72, 0.5, 0.36, 0.3)], epoch: epoch) else { return .unsure("\(changed) changed, then a scroll didn't arrive.") }
            left = true
            await settle(since: start, least: 0.3, most: 1.2)
        }
        return .unsure("\(changed) changed. The list goes on.")
    }

    // MARK: Checking

    private func holds(_ check: PlanStep.Check, y: Double? = nil) async -> Bool {
        switch check {
        case .shows(let words):
            let fastItems = await phone.text(fast: true)
            if !fastItems.isEmpty { lastScreen = (fastItems, phone.changedAt, phone.view) }
            if ScreenFinder.shows(words, in: fastItems) { return true }
            let items = await phone.text(fast: false)
            if !items.isEmpty { lastScreen = (items, phone.changedAt, phone.view) }
            return ScreenFinder.shows(words, in: items)
        case .gone(let words):
            let fastItems = await phone.text(fast: true)
            if !fastItems.isEmpty { lastScreen = (fastItems, phone.changedAt, phone.view) }
            if ScreenFinder.shows(words, in: fastItems) { return false }
            let items = await phone.text(fast: false)
            if !items.isEmpty { lastScreen = (items, phone.changedAt, phone.view) }
            // An empty reading proves nothing.
            return !items.isEmpty && !ScreenFinder.shows(words, in: items)
        case .on(let words):
            let known = await phone.controls()
            if known?.contains(where: { $0.picked && ScreenFinder.plain($0.words) == ScreenFinder.plain(words) }) == true { return true }
            return toggle(words, in: known, y: y)?.on == true
        case .off(let words): return toggle(words, in: await phone.controls(), y: y)?.on == false
        }
    }
    func met(_ check: PlanStep.Check, within limit: Double, y: Double? = nil, resting: Bool = false, after: Double? = nil) async -> Bool {
        let start = phone.now, end = phone.now + limit
        while phone.alive, !Task.isCancelled {
            if after.map({ phone.seenAt > $0 }) != false, await holds(check, y: y) {
                if case .gone = check {
                    // Words can vanish for a moment in the middle of an animation.
                    await phone.pause(0.10)
                    guard await holds(check) else { continue }
                }
                return true
            }
            if phone.now >= end { return false }
            // A page that has long come to rest won't turn into another one.
            if resting, phone.now - max(phone.changedAt, start) > 0.95, phone.seenAt > start { return false }
            await phone.waitFrame(until: min(end, phone.now + 0.08))
        }
        return false
    }
    /// Event-driven settle: sleeps directly to the exact rest/most deadline and wakes
    /// immediately on frame arrival instead of 12 ms polling.
    func settle(since: Double, least: Double, most: Double, rest: Double = 0.12) async {
        while phone.alive, !Task.isCancelled {
            let now = phone.now
            let spent = now - since
            if spent >= most { return }
            let still = now - phone.changedAt >= rest && phone.seenAt > since
            if spent >= least, still, phone.changedAt >= since || spent >= least + 0.25 { return }
            let needLeast = since + least
            let needRest = phone.changedAt + rest
            let needNoMove = phone.changedAt < since ? since + least + 0.25 : 0
            let nextTarget = min(since + most, max(now + 0.005, max(needLeast, max(needRest, needNoMove))))
            await phone.waitFrame(until: nextTarget)
        }
    }
}

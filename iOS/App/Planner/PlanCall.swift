import CoreGraphics
import Foundation

/// A call where the phone listens and checks for itself, and a model of its
/// owner's choice writes whole plans. One answer can carry a request over many
/// pages, so most of the waiting between steps is gone.
@MainActor final class PlanCall: PhoneCall, PlanPhone {
    private let microphone = LiveVoice(rate: 16_000)
    var voice: any VoiceInput { microphone }
    private(set) var counters = [String: Int]()
    private(set) var errors = 0
    private(set) var mayRejoin = true
    #if DEBUG
    var checkingLocalCommands = false
    /// A check has its request already. The room must not add to it.
    var deaf = false
    private(set) var commandCheckFailure: String?
    func prepareCommandCheck() {
        checkingLocalCommands = true
        memory = RouteMemory()
    }
    #endif
    private let line: ModelLine
    /// What the owner told Kestrel, here or on another device.
    private let notes: SharedMemory
    /// What Kestrel learned to do, here or on another device.
    private let skills: SkillDesk
    /// Where things are in this system.
    private let guides: GuideDesk
    private let sendHandoff: @Sendable (TaskHandoff) async -> HandoffResponse
    private let claimHandoff: @Sendable (String?) async -> TaskHandoff?
    private static let liveHandoff: @Sendable (TaskHandoff) async -> HandoffResponse = { package in
        guard let pair = MacPair.saved else {
            return HandoffResponse(ok: false, reason: "unpaired", id: package.id)
        }
        do {
            return try await HandoffClient.send(package, through: pair)
        } catch {
            let reason = (error as? ProviderFault)?.code == "mac-slow" ? "timeout" : "unreachable"
            return HandoffResponse(ok: false, reason: reason, id: package.id)
        }
    }
    private static let liveClaimHandoff: @Sendable (String?) async -> TaskHandoff? = { id in
        guard let pair = MacPair.saved else { return nil }
        let target: TaskHandoff.Target = DeviceForm.pad ? .ipad : .phone, token = UUID().uuidString
        // Going Home can cut the connection just then. The token gets the same answer again, so a
        // claim that did arrive isn't lost with its reply.
        for attempt in 0..<3 {
            do { return try await HandoffClient.claim(id: id, target: target, token: token, through: pair).handoff }
            catch { if id == nil || Task.isCancelled { return nil } }
            try? await Task.sleep(for: .milliseconds(250 * (attempt + 1)))
        }
        return nil
    }
    init(
        book: ProviderBook = .saved,
        notes: SharedMemory = .phone,
        skills: SkillDesk = .phone,
        guides: GuideDesk = .phone,
        sendHandoff: @escaping @Sendable (TaskHandoff) async -> HandoffResponse = PlanCall.liveHandoff,
        claimHandoff: @escaping @Sendable (String?) async -> TaskHandoff? = PlanCall.liveClaimHandoff
    ) {
        line = ModelLine(book)
        self.notes = notes
        self.skills = skills
        self.guides = guides
        self.sendHandoff = sendHandoff
        self.claimHandoff = claimHandoff
    }

    var valid: (() -> Bool)?
    var clear: (() -> Bool)?
    var perform: ((Gesture) async throws -> Bool)?
    private(set) var inputUnconfirmed = false
    private var instantEnabled: Bool { RouterSetup.saved.instant }
    private var lastScroll: (way: String, view: UInt64, at: Double)?
    private let repeatScroll: Set<String> = [
        "another page", "one more page", "scroll another page", "a little more", "scroll a little more", "scroll again",
    ]

    private func localScroll(_ words: String) -> (way: String, far: String)? {
        guard !words.contains("?") else { return nil }
        let key = RouteMemory.key(words)
        if let scroll = PhoneMove.scrollCommand(key) { return scroll }
        guard repeatScroll.contains(key), let lastScroll, lastScroll.view == view,
              now - lastScroll.at < 15 else { return nil }
        return (lastScroll.way, key.contains("little") ? "little" : key == "scroll again" ? "half" : "page")
    }
    var onConnected: (() async throws -> Void)?
    var onAnswer: ((String) -> Void)?
    var onAsk: ((OwnerAsk) async -> Bool)?
    var onAsked: ((OwnerAsk) -> Void)?
    var onStep: ((SessionStep) -> Void)?
    var onFrame: (() -> Void)?
    var onError: ((FlightFault?) -> Void)?
    var onHangup: (() -> Void)?
    var onTrouble: ((String) -> Void)?
    /// Controls as iOS describes them, beside the picture.
    var elements: (() async -> [ScreenItem]?)?
    var foregroundBundle: (() -> String?)?

    /// What the apps are called, so their names are heard right.
    var names: (() async -> [String])?
    private func learnNames(_ ears: LocalEars) {
        Task { [weak self] in
            for _ in 0..<20 {
                guard let self, active else { return }
                let known = await names?() ?? []
                if !known.isEmpty { installed = known }
                if !known.isEmpty { ears.expect(known + (await PeopleNames.all())); return }
                await pause(1)
            }
        }
    }

    /// The request and its steps, for the owner to watch.
    var onDive: ((DiveLog) -> Void)?
    private var dive = DiveLog() { didSet { if dive != oldValue { onDive?(dive) } } }
    /// What is being said right now, as it is written down.
    var onHeard: ((String) -> Void)?
    /// The app itself is in the way. Nothing else can be seen or touched then.
    var onInFront: (() -> Void)?
    /// Owner interrupted while Kestrel was speaking or acting.
    var onBargeIn: (() -> Void)?
    private func run(_ step: PlanStep, _ hands: PlanExecutor, next: PlanStep? = nil) async -> PlanExecutor.Outcome {
        let told = step.told
        if let told { dive.start(told) }
        let start = now
        let outcome: PlanExecutor.Outcome = switch step.act {
        case .remember(let fact): await notes.remember(fact).map { .held($0) } ?? .did("")
        case .forget(let id): await notes.forget(id).map { .held($0) } ?? .did("")
        case .learn(let raw): skills.learn(raw).map { .held($0) } ?? .did("")
        default: await hands.run(step, next: next)
        }
        // Where the time goes, for the report: the steps here and the model below.
        counters["stepMS", default: 0] += Int((now - start) * 1000)
        counters["steps", default: 0] += 1
        recordStep(step, outcome)
        note(Self.kind(step.act) + (step.check == nil ? "" : "+check") + (outcome.fine ? "" : " failed"), since: start)
        if told != nil { dive.end(fine: outcome.fine) }
        return outcome
    }

    private func recordStep(_ step: PlanStep, _ outcome: PlanExecutor.Outcome) {
        guard step.acts, let label = step.told else { return }
        let status: TaskHandoff.StepStatus = switch outcome {
        case .did, .already, .sent: .done
        case .held: .notDone
        case .unsure: .unsure
        }
        // Older devices know only those three, so the rest is said in words.
        let detail = outcome.note.isEmpty && !outcome.verified && outcome.fine ? "Sent, not checked." : outcome.note.trimmingCharacters(in: .whitespacesAndNewlines)
        recentSteps.append(.init(action: label, status: status, note: detail.isEmpty ? nil : detail))
        if recentSteps.count > 30 { recentSteps.removeFirst(recentSteps.count - 30) }
    }

    private var capture: PhoneCapture?
    private var ears: LocalEars?
    private var active = false
    var now: Double { LinkBox.clock }
    var alive: Bool { active && valid?() == true }
    private(set) var view: UInt64 = 0
    private(set) var epoch: UInt64 = 0
    private(set) var changedAt = 0.0, seenAt = 0.0
    private var seen = [UInt8]()
    private var frameWaiters = [(id: UInt64, cont: CheckedContinuation<Void, Never>)]()
    private var unheldWaiters = [(id: UInt64, cont: CheckedContinuation<Void, Never>)]()
    private var nextWaitID: UInt64 = 1
    /// One look: a picture, what was on that very picture, and the page it was of.
    private struct Sight {
        let full: CGImage, small: Data, list: ScreenList
        /// The page, and the moment the screen last looked different.
        let view: UInt64, at: Double
        let side: Int, quality: Double, taken: Double
    }
    private var lastSight: Sight?
    /// The newest picture that `changedAt` speaks of, and the page in front when it came.
    private var seenFrame: CGImage?, seenView: UInt64 = 0
    private var pump: Task<Void, Never>?
    private var ends = CallLine()

    /// Said, planned and done, in words. Only the newest picture is ever sent.
    private(set) var history = [ModelTurn.Message]()
    /// Deterministic step log and verbatim requests kept for task handoff.
    private var recentSteps = [TaskHandoff.StepRecord]()
    private var sessionRequests = [String]()
    private var selectedHandoffID: String?
    /// The handoff this call picked up. It goes along when the task moves again.
    private var inherited: TaskHandoff?
    /// What the apps here are called, once known.
    private var installed = [String]()
    private var memory = RouteMemory.load()
    private var hasContext: Bool { !history.isEmpty || !recentSteps.isEmpty || !sessionRequests.isEmpty || inherited != nil }
    private var work: Task<Void, Never>?
    private var workedAt = 0.0, ignored = false
    /// A task that was told to wait can be forgotten like any other call.
    var busyAt: Double { work == nil || dive.paused ? workedAt : now }
    private var ahead: (app: String, done: Task<Bool, Never>)?
    private var quietAt = 0.0
    private(set) var timings = [String]()

    // MARK: Line

    func prepareHandoff(_ handoff: TaskHandoff) {
        selectedHandoffID = handoff.id
    }

    func prepareHandoff(id: String) {
        selectedHandoffID = id
    }

    func continueHandoff(_ handoff: TaskHandoff) {
        // Opening Kestrel again for the same task mustn't start it over.
        guard active, inherited?.id != handoff.id else { return }
        // The owner may have started talking first. That belongs to the task, and is no reason to drop it.
        let since = sessionRequests + job.filter { !sessionRequests.contains($0) }
        inherited = handoff
        let label = handoff.summary.isEmpty ? handoff.goal : handoff.summary
        onHeard?("From \(handoff.sourceDevice): \(label)")
        spoken.removeAll()
        ends.moved()
        quietAt = now
        tell(handoff.pickupAnnouncement)
        begin(handoff.goal, promptOverride: handoff.continuationPrompt(installed: installed, since: since), canActLocally: false)
    }

    /// Pre-warms on-device speech recognition and (when allowed) the chosen
    /// model/Mac bridge while the owner is dismissing the sharing panel.
    func prewarm(folds: Bool = false, network: Bool = true) {
        Task { await LocalEars.prewarm() }
        if network { line.prewarm(rules: PlanPrompt.rules(folds: folds, device: DeviceForm.name)) }
    }

    func connect(account: GlideAccount, capture: PhoneCapture, earlier: String?) async throws {
        guard line.book.order.contains(where: { ProviderVault.ready($0, line.book) }) else { throw GlideError.account("Connect \(line.book.chosen.name) first.") }
        self.capture = capture
        line.prewarm(rules: PlanPrompt.rules(folds: capture.pose?.folds == true, device: DeviceForm.name))
        var greeted = false, failures = 0
        while true {
            let ears = LocalEars(microphone)
            self.ears = ears
            do {
                let words = try await ears.open()
                if !greeted {
                    greeted = true
                    active = true
                    shareRoutes()
                    // A still screen sends no pictures, and then nothing runs.
                    let (pictures, came) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
                    capture.watch { came.yield(()) }
                    came.yield(())
                    pump = Task { [weak self] in
                        for await _ in pictures {
                            guard let self, active else { return }
                            await follow()
                            // Between requests a few looks a second are plenty; SCStream
                            // pacing already lowers delivery rate when idle.
                            if work == nil { await waitFrame(until: now + 0.20) }
                        }
                    }
                    capture.setCaptureActive(false)
                    try await onConnected?()
                    if earlier == nil {
                        let requestedID = selectedHandoffID
                        selectedHandoffID = nil
                        Task { @MainActor [weak self] in
                            guard let self, self.active else { return }
                            if requestedID != nil { Task { [weak self] in if let known = await self?.names?(), !known.isEmpty { self?.installed = known } } }
                            if let claimed = await self.claimHandoff(requestedID) {
                                guard self.active else { return }
                                self.continueHandoff(claimed)
                            } else if requestedID != nil {
                                guard self.active, self.work == nil else { return }
                                self.tell("I couldn’t get that task from your Mac. It may have expired.")
                            }
                        }
                    }
                }
                learnNames(ears)
                for try await heard in words {
                    guard active else { return }
                    failures = 0
                    listen(heard)
                }
                if !active { return }
                throw URLError(.networkConnectionLost)
            } catch {
                ears.close()
                if !active, greeted { return }
                if error is CancellationError || error is GlideError { throw error }
                failures += 1
                errors += 1
                if !greeted || failures > 4 { throw error is FlightFault ? error : FlightFault.service("Speech on this \(DeviceForm.name) stopped working.", by: "Apple") }
                onTrouble?("ears \(failures)")
                try await Task.sleep(for: .milliseconds(200 * failures * failures))
            }
        }
    }
    func close() {
        active = false
        routeSync?.cancel(); routeSync = nil
        epoch &+= 1
        wakeFrameWaiters()
        wakeUnheldWaiters()
        microphone.stop()
        pump?.cancel(); pump = nil
        work?.cancel(); work = nil
        ears?.close(); ears = nil
        early?.cancel(); early = nil
        capture = nil
        reading = nil
        fastReading = nil
        cachedControls = nil
        lastSight = nil
        seenFrame = nil
        recentSteps.removeAll()
        sessionRequests.removeAll()
        selectedHandoffID = nil
        inherited = nil
        line.close()
    }
    func resume(after previous: any PhoneCall) {
        let prior = previous as? PlanCall
        history = prior?.history ?? []
        recentSteps = prior?.recentSteps ?? []
        sessionRequests = prior?.sessionRequests ?? []
        inherited = prior?.inherited
    }

    // MARK: From FlightLive

    func arm() { if alive { microphone.enabled = true } }
    func changeView(_ revision: UInt64, after time: Double) {
        view = revision
        reading = nil
        fastReading = nil
        lastSight = nil
        early?.cancel(); early = nil
        epoch &+= 1
        wakeFrameWaiters()
    }
    func fence() {
        epoch &+= 1
        early?.cancel(); early = nil
        wakeFrameWaiters()
        wakeUnheldWaiters()
    }
    func say(_ text: String) -> Bool {
        let words = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard active, !words.isEmpty, words.utf8.count <= 4000 else { return false }
        if let word = Steer.read(words), steer(word) { return true }
        quietAt = now
        let canActLocally = !ends.waiting
        ends.moved()
        begin(words, canActLocally: canActLocally)
        return true
    }
    /// The planner never waits for a yes. Only Skydive's own calls do.
    func answer(_ id: UUID, _ yes: Bool) {}

    // MARK: Listening

    /// Tracks a steering command already acted on from an interim ASR hypothesis
    /// so the matching final hypothesis does not execute twice.
    private var interimSteered: (steer: Steer, at: Double)?

    private func listen(_ heard: LocalEars.Words) {
        #if DEBUG
        guard !deaf else { return }
        #endif
        spoken.removeAll { $0.over(at: now) }
        // Said right behind an answer, both can be written down as one sentence.
        let behind = spoken.lazy.compactMap { $0.after(heard.text) }.first
        if behind != nil, heard.final { counters["behindEcho", default: 0] += 1 }
        let words = behind ?? heard.text
        guard words.contains(where: { $0.isLetter || $0.isNumber }) else { return }
        if work == nil, !spoken.isEmpty, spoken.allSatisfy({ $0.stopped(by: words) }) {
            // The reply stays known, as the rest of it can still be written down.
            onBargeIn?()
            return
        }
        if echoes(words, interim: !heard.final) { counters["echo", default: 0] += heard.final ? 1 : 0; return }
        onHeard?(words)
        guard heard.final else {
            let interimSteer = Steer.read(words)
            // Immediate barge-in on interim steering commands with monotonic fencing:
            // never wait for ASR finalization timers when the owner says stop/wait/continue.
            if let interimSteer {
                if work != nil, interimSteer == .stop || interimSteer == .wait {
                    if interimSteered?.steer != interimSteer || now - (interimSteered?.at ?? 0) > 2.5 {
                        counters["bargeIn", default: 0] += 1
                        interimSteered = (interimSteer, now)
                        spoken.removeAll()
                        onBargeIn?()
                        _ = steer(interimSteer)
                    }
                    return
                }
                if work == nil, !spoken.isEmpty, interimSteer == .stop {
                    if interimSteered?.steer != .stop || now - (interimSteered?.at ?? 0) > 2.5 {
                        counters["bargeIn", default: 0] += 1
                        interimSteered = (.stop, now)
                        spoken.removeAll()
                        onBargeIn?()
                    }
                    return
                }
                if dive.paused, interimSteer == .goOn {
                    if interimSteered?.steer != .goOn || now - (interimSteered?.at ?? 0) > 2.5 {
                        counters["bargeIn", default: 0] += 1
                        interimSteered = (.goOn, now)
                        _ = steer(.goOn)
                    }
                    return
                }
            }
            // A misheard echo has a few odd words too, so only several that Kestrel
            // didn't say cut off its answer. A whole sentence from its owner always does.
            if !spoken.isEmpty, spoken.allSatisfy({ $0.interrupted(by: words) }) {
                spoken.removeAll()
                onBargeIn?()
            }
            // Hold taps briefly when the owner pauses mid-utterance during an active task.
            if work != nil, heard.pause { heldUntil = now + 1.5; epoch &+= 1 }
            if heard.pause { plan(early: words); return }
            // Opening an app changes nothing, so it needn't wait for the rest.
            if instantEnabled, ThermalEnvelope.shared.policy.allowOpenAhead,
               ahead == nil, work == nil, alive, let app = PhoneMove.opening(words) { open(ahead: app) }
            return
        }
        quietAt = microphone.lastLoud
        counters["heard", default: 0] += 1
        let finalSteer = Steer.read(words)
        if let prev = interimSteered {
            interimSteered = nil
            if finalSteer == prev.steer && now - prev.at < 3.0 {
                // Already executed immediately on interim hypothesis.
                return
            }
        }
        if let word = finalSteer, steer(word) { return }
        spoken.removeAll()
        onBargeIn?()
        defer { ahead = nil }
        let canActLocally = !ends.waiting
        ends.moved()
        begin(words, canActLocally: canActLocally)
    }
    private var spoken = [Echo]()
    private func echoes(_ heard: String, interim: Bool = false) -> Bool {
        spoken.removeAll { $0.over(at: now) }
        return spoken.contains { interim ? $0.matchesInterim(heard) : $0.matches(heard) || $0.murmurs(heard, at: now) }
    }

    // MARK: Steering

    /// Until then nothing is sent, because its owner is saying something.
    private var heldUntil = 0.0
    private var held: Bool { dive.paused || now < heldUntil }
    /// Only while there is a task. Otherwise the word is a request like any other.
    @discardableResult func steer(_ word: Steer) -> Bool {
        guard let before = work else { return false }
        counters["steered", default: 0] += 1
        heldUntil = 0
        switch word {
        case .wait:
            epoch &+= 1
            onBargeIn?()
            workedAt = now
            dive.paused = true
        case .goOn:
            dive.paused = false
            wakeUnheldWaiters()
        case .stop:
            epoch &+= 1
            onBargeIn?()
            early?.cancel(); early = nil
            before.cancel()
            job = []
            dive.paused = false
            dive.over = true
            wakeUnheldWaiters()
            capture?.setCaptureActive(false)
            // A step that is on its way still ends before anything else starts.
            work = Task { [weak self] in
                await before.value
                guard let self, !Task.isCancelled else { return }
                workedAt = now
                work = nil
            }
            tell("Stopped.")
        }
        return true
    }
    func holdOrGoOn() { steer(dive.paused ? .goOn : .wait) }
    /// Event-driven wait while paused or briefly held (no 30 ms polling).
    private func waited() async -> Bool {
        guard held else { return false }
        while active, held, !Task.isCancelled {
            let timeout: Double? = dive.paused ? nil : max(0.01, heldUntil - now)
            await waitUnheld(timeout: timeout)
        }
        return true
    }

    private func wakeFrameWaiters() {
        let ready = frameWaiters
        frameWaiters.removeAll(keepingCapacity: true)
        for entry in ready { entry.cont.resume() }
    }

    private func wakeUnheldWaiters() {
        let ready = unheldWaiters
        unheldWaiters.removeAll(keepingCapacity: true)
        for entry in ready { entry.cont.resume() }
    }

    func waitFrame(until deadline: Double) async {
        let rem = deadline - now
        guard active, rem > 0, !Task.isCancelled else { return }
        let waitID = nextWaitID
        nextWaitID &+= 1
        var timer: Task<Void, Never>?
        await withTaskCancellationHandler {
            await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
                if !active || Task.isCancelled || now >= deadline { cont.resume(); return }
                frameWaiters.append((waitID, cont))
                timer = Task { @MainActor [weak self] in
                    try? await Task.sleep(for: .seconds(rem))
                    guard let self, let idx = self.frameWaiters.firstIndex(where: { $0.id == waitID }) else { return }
                    self.frameWaiters.remove(at: idx).cont.resume()
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                guard let self, let idx = self.frameWaiters.firstIndex(where: { $0.id == waitID }) else { return }
                self.frameWaiters.remove(at: idx).cont.resume()
            }
        }
        timer?.cancel()
    }

    private func waitUnheld(timeout: Double?) async {
        guard active, held, !Task.isCancelled else { return }
        let waitID = nextWaitID
        nextWaitID &+= 1
        var timer: Task<Void, Never>?
        await withTaskCancellationHandler {
            await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
                if !active || !held || Task.isCancelled { cont.resume(); return }
                unheldWaiters.append((waitID, cont))
                if let timeout {
                    timer = Task { @MainActor [weak self] in
                        try? await Task.sleep(for: .seconds(timeout))
                        guard let self, let idx = self.unheldWaiters.firstIndex(where: { $0.id == waitID }) else { return }
                        self.unheldWaiters.remove(at: idx).cont.resume()
                    }
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                guard let self, let idx = self.unheldWaiters.firstIndex(where: { $0.id == waitID }) else { return }
                self.unheldWaiters.remove(at: idx).cont.resume()
            }
        }
        timer?.cancel()
    }

    private static func plain(_ text: String) -> String {
        var words = text.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
        while let first = words.first, words.count > 1, ["hey", "ok", "okay", "please", "now", "kestrel"].contains(first) { words.removeFirst() }
        while let last = words.last, words.count > 1, ["please", "now", "thanks"].contains(last) { words.removeLast() }
        return words.joined()
    }

    /// Hardened preemptive plan: starts model prefill AND eagerly drains streamed
    /// lines into a `PlanLineQueue` on the first speech pause, overlapping both
    /// end-of-speech and screen settle tails with model TTFT.
    private struct EarlyPlan {
        let words: String
        let known: Int
        let startedAt: Double
        let prepared: Task<(queue: PlanLineQueue, producer: Task<Void, Never>, sight: Sight, promptText: String)?, Never>
        func cancel() {
            prepared.cancel()
            let t = prepared
            Task { if let ready = await t.value { ready.producer.cancel() } }
        }
    }
    private var early: EarlyPlan?
    private func plan(early words: String) {
        #if DEBUG
        guard !checkingLocalCommands else { return }
        #endif
        guard ThermalEnvelope.shared.policy.allowPreemptive,
              alive, ahead == nil, early?.words != Self.plain(words),
              Steer.read(words) == nil, PhoneMove.opening(words) == nil else { return }
        if work == nil, memory.recall(words) != nil || skills.command(words, app: appName) != nil || (instantEnabled && RouteMemory.settingsNavigation(words) != nil) {
            early?.cancel(); early = nil
            return
        }
        if TaskHandoff.directTarget(for: words) == .mac, hasContext {
            early?.cancel(); early = nil
            return
        }
        if work == nil, instantEnabled {
            if PhoneMove.instant(words) != nil || repeatScroll.contains(RouteMemory.key(words)) {
                early?.cancel(); early = nil
                return
            }
            if let direct = PlanExecutor.directStep(words) {
                early?.cancel(); early = nil
                let revision = changedAt
                Task { [weak self] in
                    guard let self, self.changedAt == revision else { return }
                    if case .tap = direct.act { _ = await self.text(fast: true) }
                    if case .set = direct.act { _ = await self.controls() }
                }
                return
            }
        }
        early?.cancel()
        counters["early", default: 0] += 1
        // A task under way will have been stopped by the time this counts.
        let during = work == nil ? [] : job
        var before = history
        if before.last?.owner == true { before.append(Self.dropped) }
        let asked = PlanPrompt.asked(words, during: during, waiting: dive.paused)
        let startedAt = now
        let prepared = Task { @MainActor [weak self] () -> (queue: PlanLineQueue, producer: Task<Void, Never>, sight: Sight, promptText: String)? in
            guard let self else { return nil }
            async let news: Void = self.notes.refresh()
            let sight = await self.sight()
            await news
            guard let sight, !Task.isCancelled else { return nil }
            let hints = during.isEmpty ? self.navigationHints(words) : []
            let learned = self.skills.hints(words, app: self.appName)
            let guide = self.guides.hints(words, app: self.appName, known: self.skills.proven(learned.given, for: words))
            let promptText = asked + NavigationMemory.context(hints) + learned.text + guide.text + self.notes.news(after: before) + "\nThe screen now:"
            let turn = ModelTurn(rules: PlanPrompt.rules(folds: self.capture?.pose?.folds == true, device: DeviceForm.name),
                                 messages: before + [.init(owner: true, promptText + sight.list.told(), image: sight.small)])
            let stream = self.line.ask(turn)
            let queue = PlanLineQueue()
            let producer = Task {
                var reader = PlanReader()
                do {
                    for try await piece in stream {
                        for raw in reader.add(piece) { await queue.push(raw) }
                    }
                    for raw in reader.finish() { await queue.push(raw) }
                    await queue.finish(stray: reader.stray, error: nil)
                } catch {
                    await queue.finish(stray: reader.stray, error: error)
                }
            }
            return (queue, producer, sight, promptText)
        }
        early = EarlyPlan(words: Self.plain(words), known: before.count, startedAt: startedAt, prepared: prepared)
    }
    private static let dropped = ModelTurn.Message(owner: false, #"{"do":"say","text":"I stopped there, because the owner said something new."}"#)
    /// The early answer to exactly these words, once, if nothing was done since.
    private func takeEarly(_ words: String) async -> (queue: PlanLineQueue, producer: Task<Void, Never>, sight: Sight, promptText: String)? {
        guard let kept = early else { return nil }
        early = nil
        let expected = history.last?.owner == true ? history.count + 1 : history.count
        guard kept.words == Self.plain(words), kept.known == expected,
              let ready = await kept.prepared.value else { counters["earlyMissed", default: 0] += 1; kept.cancel(); return nil }
        counters["earlyUsed", default: 0] += 1
        note("early saved", since: kept.startedAt)
        return ready
    }

    private func open(ahead app: String) {
        counters["ahead", default: 0] += 1
        ahead = (app, Task { [weak self] in await self?.perform(.open(app)) == true })
    }
    /// The request being worked on, and what was heard since it began.
    private var job = [String]()
    private func begin(_ words: String, promptOverride: String? = nil, canActLocally: Bool = true) {
        epoch &+= 1
        work?.cancel()
        if promptOverride != nil { early?.cancel(); early = nil }
        let before = work, ahead = promptOverride == nil ? ahead : nil, unfinished = work == nil ? [] : job, waiting = dive.paused
        heldUntil = 0
        wakeUnheldWaiters()
        capture?.setCaptureActive(true)
        wakeFrameWaiters() // Interrupt the idle capture delay immediately.
        job = Array((unfinished + [words]).suffix(4))
        work = Task { [weak self] in
            // A step under way ends before the next request starts.
            await before?.value
            guard !Task.isCancelled, let self else { return }
            ignored = false
            dive.paused = false
            if !alive, unfinished.isEmpty { dive = DiveLog(asked: words) }
            guard await outside(after: 0) else { return blind() }
            await follow()
            await serve(words, promptOverride: promptOverride, ahead: ahead, during: unfinished, waiting: waiting, canActLocally: canActLocally)
            guard !Task.isCancelled else { return }
            if ignored { dive = DiveLog() } else { workedAt = now; dive.over = true }
            work = nil
            capture?.setCaptureActive(false)
        }
    }

    /// True once another app is in front. Event-driven frame/foreground waiting (no 15 ms polling).
    private func outside(after patience: Double) async -> Bool {
        guard !alive else { return true }
        early?.cancel(); early = nil
        counters["inFront", default: 0] += 1
        let leave = now + patience, end = leave + 6
        var asked = false
        while active, !Task.isCancelled, now < end {
            if alive {
                // The next picture has to be of that app, without the way there.
                let since = now
                if (capture?.lastFrameAt ?? 0) < since + 0.12 {
                    _ = await capture?.waitForFrame(after: since + 0.12, timeout: 0.8)
                }
                await follow()
                return alive
            }
            if !asked, now >= leave { asked = true; onInFront?() }
            let nextStep = !asked ? min(leave, end) : min(end, now + 0.08)
            await waitFrame(until: nextStep)
        }
        return false
    }
    /// Never ends a request without a word.
    private func blind() {
        guard active, !Task.isCancelled else { return }
        tell("I couldn’t get back to your screen, so I stopped.")
        dive.over = true
        work = nil
    }

    // MARK: Working

    /// How long its owner can watch the app during a task before it goes on.
    private static let look = 6.0
    private func noteProof(_ trace: Trace, in proof: inout FinishProof) {
        for (step, outcome) in trace {
            switch step.act {
            case .open(let name) where outcome.fine: proof.action(verified: outcome.verified, opening: name)
            case .remember, .forget, .learn: if outcome.verified { proof.memory() }
            default: if step.acts { proof.action(verified: outcome.verified, sent: outcome.fine && !outcome.verified) }
            }
        }
    }

    private typealias Trace = [(step: PlanStep, outcome: PlanExecutor.Outcome)]

    private func saveMemory() {
        #if DEBUG
        guard !checkingLocalCommands else { return }
        #endif
        memory.save()
    }

    /// Workflows learned here go to the owner's other iPhone and iPad, and theirs come here.
    private var routeSync: Task<Void, Never>?
    private var routeSyncAt = -3.0
    private func shareRoutes(afterLearning: Bool = false) {
        #if DEBUG
        guard !checkingLocalCommands else { return }
        #endif
        guard active, afterLearning || now - routeSyncAt >= 3 else { return }
        routeSyncAt = now
        let before = routeSync
        routeSync = Task { [weak self] in
            await before?.value
            guard let self, active, !Task.isCancelled,
                  let others = await notes.sync(memory.shared, navigation: memory.map.shared),
                  active, !Task.isCancelled else { return }
            let routes = memory.routes
            memory.merge(others.routes ?? [:])
            let learned = memory.map.merge(others.navigation ?? [])
            if learned || memory.routes != routes { saveMemory() }
        }
    }

    /// What the app in front is called, as far as Kestrel has opened it before.
    private var appName: String { skills.name(foregroundBundle?()) }
    private var learns: Bool {
        #if DEBUG
        !checkingLocalCommands
        #else
        true
        #endif
    }

    private var navigationApp: NavigationMemory.App? { .foreground(foregroundBundle?()) }

    private func navigationHints(_ words: String) -> [NavigationMemory.Edge] {
        memory.map.relevant(to: words, foreground: navigationApp)
    }

    private func studied(_ words: String) async -> String? {
        guard learns, let verb = SkillText.words(words).first(where: { !["please", "kestrel", "hey", "ok", "okay"].contains($0) }), ["learn", "explore", "study", "get"].contains(verb) else { return nil }
        return SkillDesk.study(words, apps: await names?() ?? [], here: appName)
    }

    private func rememberLocal(_ words: String) {
        history += [.init(owner: true, PlanPrompt.asked(words)), .init(owner: false, #"{"do":"done"}"#)]
        history = ModelTurn.shortened(history, keeping: nil)
    }

    private func serve(_ words: String, promptOverride: String? = nil, ahead: (app: String, done: Task<Bool, Never>)?, during unfinished: [String], waiting: Bool, canActLocally: Bool) async {
        // Someone talking in the room mustn't end a request that is under way.
        var during = unfinished
        if during.isEmpty { dive = DiveLog(asked: words) }
        if promptOverride == nil,
           let spoken = TaskHandoff.spoken(words),
           spoken.target == .mac,
           hasContext {
            early?.cancel(); early = nil
            let draft = TaskHandoff.directDraft(
                target: .mac,
                requests: sessionRequests + during,
                history: history,
                recordedSteps: recentSteps,
                unfinished: during,
                extra: spoken.extra,
                inherited: inherited
            )
            if await executeHandoff(draft, words: words, during: during) || during.isEmpty { return }
            // It stays here, so what it was in the middle of goes on.
            guard active, !Task.isCancelled else { return }
            await serve(during.last ?? words, promptOverride: PlanPrompt.carryOn(during), ahead: nil, during: during, waiting: false, canActLocally: false)
            return
        }
        // A task from another device brings its own requests along.
        if promptOverride == nil, sessionRequests.last != words {
            sessionRequests.append(words)
            if sessionRequests.count > 12 { sessionRequests.remove(at: 1) }
        }
        let hands = PlanExecutor(self), started = quietAt > 0 ? quietAt : now
        var all: Trace = []
        var navigator = NavigationMemory.Cursor()
        var navigationChanged = false
        // What the steps teach is written down however this ends.
        var did = [SkillDesk.Did](), offered = [String](), guided = [Guide](), ending = SkillDesk.End.stopped, app = appName
        var looked = [(label: String, verified: Bool, missing: Bool)]()
        let study = during.isEmpty && canActLocally ? await studied(words) : nil
        defer {
            if learns, !did.isEmpty {
                guides.learn(guided, from: looked, finished: ending != .stopped)
                skills.finish(words, did, end: ending, given: offered, whole: unfinished.isEmpty && canActLocally && study == nil)
                skills.reviewAll(line.book)
            }
        }
        defer { if navigationChanged { shareRoutes(afterLearning: true) } }
        let scroll = localScroll(words)
        lastScroll = nil
        let standalone = during.isEmpty && canActLocally && ahead == nil
        let instant = instantEnabled
        var command: SkillDesk.Command?
        var route = standalone ? memory.recall(words) ?? (instant ? RouteMemory.settingsNavigation(words) : nil) : nil
        if standalone, learns, study == nil, route == nil, let found = skills.command(words, app: app) {
            let steps = (found.lines + [#"{"do":"done"}"#]).compactMap { try? PlanStep.read($0) }
            if steps.count == found.lines.count + 1 { command = found; route = steps }
        }
        // A page name like "open general settings" is not an app name.
        if instant, standalone, route == nil,
           let gesture = scroll.map(PhoneMove.scrollGesture) ?? PhoneMove.instant(words) {
            early?.cancel(); early = nil
            let step = PlanStep(act: { if case .open(let app) = gesture { .open(app) } else { .move([gesture]) } }())
            if await perform(gesture) {
                dive = DiveLog(asked: words)
                dive.start(step.told ?? words)
                dive.end(fine: true)
                recordStep(step, .sent(""))
                counters["instant", default: 0] += 1
                lastScroll = scroll.map { ($0.way, view, now) }
                rememberLocal(words)
                onStep?(.success)
                return
            }
            if inputUnconfirmed {
                recordStep(step, .unsure("The input may have been sent."))
                tell("The input may have been sent. Check the screen before repeating it.")
                return
            }
        } else if instant, standalone, route == nil, !words.contains("?"), repeatScroll.contains(RouteMemory.key(words)) {
            tell("There is no recent scroll here.")
            return
        }
        // Unambiguous single-step on-screen command ("tap General", "turn off Wi-Fi")
        // executes locally in <100ms when already visible on this screen, with zero LLM call.
        if instant, standalone, route == nil,
           let direct = PlanExecutor.directStep(words) {
            hands.saw(frame)
            if let outcome = await hands.tryDirect(direct) {
                recordStep(direct, outcome)
                if case .unsure = outcome {
                    all.append((direct, outcome))
                } else if outcome.fine {
                    dive = DiveLog(asked: words)
                    if let told = direct.told { dive.start(told); dive.end(fine: true) }
                    counters["direct", default: 0] += 1
                    rememberLocal(words)
                    note("direct", since: started)
                    onStep?(.success)
                    if !outcome.note.isEmpty { tell(outcome.note) }
                    return
                }
            }
        }
        lastScroll = nil
        var opened: String?
        if let ahead, await ahead.done.value { opened = ahead.app; dive.start("Open \(ahead.app)"); dive.end(fine: true) }
        var text = promptOverride ?? PlanPrompt.asked(words, opened: opened, during: during, waiting: waiting), kept = false, answered = false
        if !all.isEmpty { text += "\n" + PlanPrompt.report(all) + " Check the result. Never repeat sent input." }
        defer {
            // The owner said something else. What was sent before still counts.
            if kept, !answered { history.append(Self.dropped) }
        }
        /// A question was answered beside the task, which stays the one its owner watches.
        var aside = false
        var request: ModelTurn.Message?
        func keep(_ message: String) {
            kept = true
            history.append(.init(owner: true, message))
            if request == nil { request = history.last }
        }

        var notesApplied = route != nil
        var notesTask: Task<Void, Never>?
        if route == nil {
            shareRoutes()
            if promptOverride != nil {
                // Overlap shared memory refresh with the first handoff screenshot.
                notesTask = Task { await self.notes.refresh() }
            } else {
                await notes.refresh()
                if during.isEmpty {
                    let edges = navigationHints(words)
                    counters["navigationHints", default: 0] += edges.count
                    text += NavigationMemory.context(edges)
                }
                text += notes.news(after: history)
                notesApplied = true
            }
            if learns {
                skills.sync()
                let found = skills.hints(words, app: app)
                text += found.text
                offered += found.given
                counters["skillHints", default: 0] += found.given.count
                let guide = guides.hints(words, app: app, known: skills.proven(found.given, for: words))
                text += guide.text
                guided += guide.given
                counters["guideHints", default: 0] += guide.given.count
            }
            if let study { text += SkillDesk.studying(study) }
        }
        defer { notesTask?.cancel() }
        var proof = FinishProof(words)
        if let opened { proof.action(verified: true, opening: opened) }
        noteProof(all, in: &proof)
        if let route {
            guard await outside(after: Self.look), !Task.isCancelled else { return blind() }
            counters["recalled", default: 0] += 1
            hands.remembered = true
            dive = DiveLog(asked: words)
            hands.saw(nil)
            for (index, step) in route.enumerated() {
                // Only what was seen to work became a route, so it ends without the model.
                if case .done(let said) = step.act {
                    keep(text)
                    history.append(.init(owner: false, route.map(\.line).joined(separator: "\n")))
                    answered = true
                    // Sent without being seen to work counts neither for nor against it.
                    let shown = all.last { $0.step.acts }?.outcome.verified == true
                    if let command { if shown { skills.ran(command, worked: true) }; counters["commands", default: 0] += 1 } else if shown { memory.result(words, worked: true); saveMemory() }
                    note("recalled \(route.count) steps", since: started)
                    onStep?(.success)
                    if !said.isEmpty { tell(said) }
                    return
                }
                if let command, !SkillDesk.cleared(command.lines, at: index, request: words, screen: SkillSteps.object(step.line).map(SkillSteps.commits) == true ? await self.text().map(\.words) : []) {
                    all.append((step, .held("What this is about isn't on the screen. Check it first.")))
                    break
                }
                let outcome = await run(step, hands)
                guard !Task.isCancelled else { return }
                all.append((step, outcome))
                if !outcome.fine {
                    #if DEBUG
                    if checkingLocalCommands { commandCheckFailure = outcome.note }
                    #endif
                    break
                }
            }
            hands.remembered = false
            noteProof(all, in: &proof)
            if alive { if let command { skills.ran(command, worked: false) } else { memory.result(words, worked: false); saveMemory() } }
            text += "\nKestrel started from what worked last time. " + PlanPrompt.report(all) + notes.news(after: history)
            all.append((PlanStep(act: .look), .held("")))
        }

        #if DEBUG
        if checkingLocalCommands { return }
        #endif
        var strikes = 0, steps = 0, headway = Headway(at: now, request: words), blanks = Blanks(), screens = Screens()
        var ready = promptOverride == nil && opened == nil && all.isEmpty ? await takeEarly(words) : nil
        early?.cancel(); early = nil
        while !Task.isCancelled {
            if await waited() { headway.rested(at: now) }
            if let why = headway.verdict(at: now) { answered = true; tell(why); return }
            if !alive { ready?.producer.cancel(); ready = nil }
            guard await outside(after: Self.look), !Task.isCancelled else { answered = true; return blind() }
            // A picture of a moving page would be out of date before it arrives.
            let given = ready
            ready = nil
            // An early plan goes with the picture it was made from, not with the newest one.
            var sight = given?.sight
            if given == nil {
                let skipInitialSettle = promptOverride != nil && !kept
                if !skipInitialSettle, !(now - changedAt >= 0.085 && seenAt >= changedAt) {
                    // Encode during the remaining settle interval. Only reuse it
                    // if the same screen is still current when the wait ends.
                    let revision = changedAt, token = epoch
                    let prepared = ThermalEnvelope.shared.policy.allowPreemptive ? Task { await self.sight() } : nil
                    await hands.settle(since: revision - 0.001, least: 0, most: 0.38, rest: 0.085)
                    if revision == changedAt, token == epoch {
                        if let ready = await prepared?.value, ready.at == changedAt, token == epoch { sight = ready }
                    } else { prepared?.cancel() }
                }
                guard alive, !Task.isCancelled else { continue }
                if sight == nil { sight = await self.sight() }
                if sight == nil { headway.blind(at: now); await waitFrame(until: now + 0.08); continue }
                if let notesTask, !notesApplied {
                    await notesTask.value
                    notesApplied = true
                    text += notes.news(after: history)
                }
            }
            headway.sees()
            let list = sight?.list ?? ScreenList()
            counters["listed", default: 0] += list.items.count
            hands.saw(sight?.full, list, view: sight?.view)
            let outline = sight.map { ScreenPatch.outline($0.full) } ?? []
            let unseen = screens.new(outline)
            let asking = now
            // Keep the exact sent prompt text byte-identical in history so automatic
            // prefix caching hits 100% on subsequent turns across all providers.
            let sentPrompt = given?.promptText ?? (text + (kept ? "" : "\nThe screen now:"))
            var trace: Trace = [], wrote = [String](), first = 0.0, stop = false, whole = false, stray = ""
            func act(_ raw: String, nextRaw: String?) async {
                guard !stop, !Task.isCancelled else { return }
                if first == 0 {
                    first = now
                    note("first step", since: asking)
                    counters["modelMS", default: 0] += Int((now - asking) * 1000)
                    counters["turns", default: 0] += 1
                }
                wrote.append(raw)
                let step: PlanStep
                do { step = try PlanStep.read(raw).named(by: list) } catch {
                    trace.append((PlanStep(act: .look, line: raw), .held((error as? PlanStep.Refused)?.why ?? "It couldn't be read.")))
                    stop = true
                    return
                }
                guard active, !Task.isCancelled else { stop = true; return }
                steps += 1
                if !during.isEmpty, trace.isEmpty, case .say = step.act { aside = true }
                if !during.isEmpty, !aside, dive.asked != words, step.act != .ignore { dive = DiveLog(asked: words) }
                counters[Self.kind(step.act), default: 0] += 1
                if case .look = step.act { stop = true; whole = true }
                if step.ends { trace.append((step, .did(""))); stop = true; whole = true; return }
                let upcoming = nextRaw.flatMap { try? PlanStep.read($0) }
                let before = view, bundle = foregroundBundle?()
                if study != nil, let why = SkillDesk.studyHolds(raw) {
                    trace.append((step, .held(why)))
                    stop = true
                    return
                }
                let outcome = await run(step, hands, next: upcoming)
                if case .open(let name) = step.act, outcome.fine {
                    app = name
                    // It can still be the last app that is named here for a moment.
                    if let now = foregroundBundle?(), now != bundle { skills.opened(name, as: now) }
                } else if !appName.isEmpty { app = appName }
                did.append(.init(line: step.line, acts: step.acts, fine: outcome.fine, verified: outcome.verified, note: outcome.note, app: app))
                if canActLocally, during.isEmpty, active, !Task.isCancelled {
                    let action: NavigationMemory.Cursor.Action = switch step.act {
                    case .open(let app): .open(app)
                    case .tap(let target) where before == view && step.replay:
                        target.words.map { .select($0) } ?? .changed
                    case .wait(let label?, _): .anchor(label)
                    default: step.acts ? .changed : .other
                    }
                    let label = if case .shows(let words) = step.check { words } else { nil as String? }
                    if let edge = navigator.observe(action, in: navigationApp, showing: label, worked: outcome.verified),
                       outcome.verified || !outcome.fine, memory.map.record(edge, worked: outcome.verified) {
                        navigationChanged = true
                        counters["navigationUpdates", default: 0] += 1
                        saveMemory()
                    }
                }
                if let label = step.label { looked.append((label, outcome.verified, !outcome.fine && outcome.note.contains(PlanExecutor.missing))) }
                trace.append((step, outcome))
                if !outcome.fine || trace.count >= 90 { stop = true }
            }
            do {
                // Reuse the already-streaming preemptive queue when available, or start a fresh stream.
                let queue: PlanLineQueue
                let producer: Task<Void, Never>
                if let given {
                    queue = given.queue
                    producer = given.producer
                } else {
                    let turn = ModelTurn(rules: PlanPrompt.rules(folds: capture?.pose?.folds == true, device: DeviceForm.name),
                                         messages: history + [.init(owner: true, sentPrompt + list.told(), image: sight?.small)], harder: headway.takeHarder())
                    let answer = line.ask(turn)
                    let q = PlanLineQueue()
                    queue = q
                    producer = Task {
                        var reader = PlanReader()
                        do {
                            for try await piece in answer {
                                for raw in reader.add(piece) { await q.push(raw) }
                            }
                            for raw in reader.finish() { await q.push(raw) }
                            await q.finish(stray: reader.stray, error: nil)
                        } catch {
                            await q.finish(stray: reader.stray, error: error)
                        }
                    }
                }
                defer {
                    // After the last step only the goodbye is missing. Hearing it keeps the
                    // session for the next plan. Cancelling mid-stream sends an in-band cancel
                    // frame over the multiplexed Mac bridge without tearing down the socket.
                    if whole, !Task.isCancelled { Task { try? await Task.sleep(for: .seconds(2)); producer.cancel() } } else { producer.cancel() }
                }
                while let raw = try await queue.pop() {
                    let peek = await queue.peek()
                    await act(raw, nextRaw: peek)
                    if stop || Task.isCancelled { break }
                }
                stray = await queue.strayText()
                strikes = 0
            } catch {
                guard active, !Task.isCancelled, !(error is CancellationError) else { return }
                errors += 1
                strikes += 1
                let fault = error as? ProviderFault ?? ProviderFault(kind: .service, code: "unknown")
                onTrouble?("plan \(fault.code)")
                if fault.code == "mac-slow" { answered = true; tell("Your computer didn’t answer, so I stopped."); return }
                if trace.isEmpty {
                    if strikes > 3 || [.key, .allowance, .model, .request].contains(fault.kind) {
                        answered = true
                        if [.key, .allowance].contains(fault.kind) { mayRejoin = false }
                        onError?(Self.explain(fault, line.book.chosen))
                        return
                    }
                    continue
                }
            }
            guard active, !Task.isCancelled else { return }
            keep(sentPrompt)
            if wrote.isEmpty {
                // Some models forget the format. Their words are still an answer.
                let said = stray
                history.append(.init(owner: false, said.isEmpty ? #"{"do":"look"}"# : said))
                answered = !said.isEmpty
                if answered { tell(said); return }
                text = "That wasn't a plan. Answer with one JSON object on each line. The screen now:"
                if blanks.another() { answered = true; tell("I couldn’t work that out."); return }
                continue
            }
            history.append(.init(owner: false, wrote.joined(separator: "\n")))
            history = ModelTurn.shortened(history, keeping: request)
            blanks.over()
            noteProof(trace, in: &proof)
            headway.turn(moved: unseen && changedAt >= asking && trace.contains { $0.step.acts && $0.outcome.fine }, at: now)
            all += trace
            if trace.contains(where: { $0.step.acts && $0.outcome.fine }) { onStep?(trace.allSatisfy(\.outcome.fine) ? .success : .failed) }
            if let last = trace.last, last.step.ends {
                switch last.step.act {
                case .done(let said):
                    if changedAt >= actedAt { proof.changed() }
                    let leftover = !trace.contains { $0.step.acts } && proof.leftover(list.items, app: appName)
                    if proof.needsLook(said, front: appName, leftover: leftover) {
                        text = PlanPrompt.report(Array(trace.dropLast()), compact: true) + PlanPrompt.unseen
                        continue
                    }
                    if leftover {
                        answered = true
                        tell("I couldn’t confirm that it’s finished.")
                        return
                    }
                    answered = true
                    ending = .done
                    let kept = all.filter { if case .look = $0.step.act { !$0.outcome.fine } else { true } }
                    // Half a request, or two mixed together, is no route to repeat.
                    if canActLocally, unfinished.isEmpty {
                        let before = memory.routes
                        memory.learn(words, kept.map(\.step), outcomes: kept.map(\.outcome))
                        if before != memory.routes {
                            saveMemory()
                            if !navigationChanged { shareRoutes(afterLearning: true) }
                        }
                    }
                    note("done in \(steps) steps", since: started)
                    if !said.isEmpty { tell(said) }
                    return
                case .answer(let said):
                    guard !trace.contains(where: \.step.acts) else {
                        text = PlanPrompt.report(Array(trace.dropLast()), compact: true) + " Your answer wasn't given, because you hadn't seen this picture yet. Read it now."
                        continue
                    }
                    answered = true
                    ending = .answered
                    tell(said)
                    return
                case .ask(let said): answered = true; tell(said, question: true); return
                case .ignore:
                    guard during.isEmpty else {
                        counters["overheard", default: 0] += 1
                        text = PlanPrompt.carryOn(during, answered: aside)
                        request = nil
                        during = []
                        // It was told to wait, and still is.
                        if waiting { dive.paused = true }
                        continue
                    }
                    answered = true; ignored = true; return
                case .hangUp(let quoted):
                    if PhoneMove.farewell(quoted, heard: words), ends.mayHangUp() { answered = true; onHangup?(); return }
                    text = "The owner didn't ask to end the call. The screen now:"
                    continue
                case .handoff(let draft):
                    answered = true
                    await executeHandoff(draft, words: words, during: during)
                    return
                default: break
                }
            }
            let input = trace.last { $0.step.acts || !$0.outcome.fine || $0.step.isWait }
            let key = input == nil ? "look" : input?.step.loopKey
            headway.observe(key, outline: outline, missed: trace.contains { !$0.outcome.fine })
            let sent = trace.last { $0.step.acts } != nil, still = sent && changedAt < asking
            text = PlanPrompt.report(trace, still: still, compact: true) + (headway.harder ? PlanPrompt.careful : "")
            if learns, let last = trace.last(where: { $0.step.acts }) {
                text += DeviceHabits.hint(last.step.line, fine: last.outcome.fine, still: still, platform: skills.platform)
                let more = skills.hints(last.outcome.fine ? words : "\(words) \(last.step.told ?? "")", app: app, leaving: Set(offered), stuck: !last.outcome.fine)
                offered += more.given
                if !more.text.isEmpty { text = more.text.dropFirst() + "\n" + text }
                // The words of the step that failed may be what the guide calls something else.
                if !last.outcome.fine {
                    let guide = guides.hints("\(words) \(last.step.label ?? "")", app: app, leaving: guided)
                    guided += guide.given
                    counters["guideHints", default: 0] += guide.given.count
                    if !guide.text.isEmpty { text = guide.text.dropFirst() + "\n" + text }
                }
            }
        }
    }

    /// The words on the screen, for the device taking over. A handoff doesn't wait long for them.
    private func screenWords() async -> [String] {
        guard alive else { return [] }
        let read = Task { await text(fast: true).map(\.words) }
        // Whichever is first. A task group would wait for the reading even after its time is up.
        let (first, came) = AsyncStream<[String]>.makeStream()
        Task { came.yield(await read.value); came.finish() }
        let late = Task { try? await Task.sleep(for: .milliseconds(250)); came.yield([]); came.finish() }
        defer { late.cancel() }
        for await words in first { return words }
        return []
    }

    /// Whether another device has the task now.
    @discardableResult private func executeHandoff(_ draft: TaskHandoff.Draft, words: String, during: [String]) async -> Bool {
        let title = "Hand off to \(draft.target.displayName)"
        dive.start(title)
        let package = TaskHandoff.build(
            from: draft,
            sourceDevice: DeviceForm.name,
            sourceApp: foregroundBundle?(),
            requests: sessionRequests + during + [words],
            history: history,
            recordedSteps: recentSteps,
            screen: await screenWords(),
            inherited: inherited
        )
        let result = await sendHandoff(package)
        guard active, !Task.isCancelled else { return result.ok }
        dive.end(fine: result.ok)
        if result.ok {
            counters["handoff", default: 0] += 1
            recentSteps.removeAll()
            sessionRequests.removeAll()
            tell(result.userMessage(for: draft.target))
            await pause(SpeechChoice.aloud ? 1.4 : 0.25)
            guard active, !Task.isCancelled else { return true }
            onHangup?()
        } else {
            tell(result.userMessage(for: draft.target))
        }
        return result.ok
    }
    private var actedAt = 0.0

    static func explain(_ fault: ProviderFault, _ kind: ProviderKind) -> FlightFault {
        switch fault.kind {
        case .key where fault.code == "mac-account": .account("That account is signed out on your computer. Pick another under Your AI.", at: kind.name)
        case .key: kind == .mac ? .account("Your computer didn’t accept this \(DeviceForm.name). Pair it again.", at: kind.name) : .account("\(kind.name) needs you to connect again.", at: kind.name)
        case .allowance: .service("Your \(kind.name) allowance has run out for now.", by: kind.name)
        case .model: .service("\(kind.name) can’t use that model. Choose another one.", by: kind.name)
        case .unreachable where fault.code == "mac-denied": .service("Kestrel isn’t allowed to reach your computer. Turn on Local Network for it in Settings, Privacy & Security.", by: kind.name)
        case .unreachable: .service(kind == .mac ? MacPair.saved?.away == nil ? "Couldn’t reach your computer. Both need the same Wi-Fi." : "Couldn’t reach your computer. Check that it’s awake, online and running the bridge." : "Couldn’t reach \(kind.name).", by: kind.name)
        default: FlightFault.service("\(kind.name) couldn’t plan that.", by: kind.name).traced(fault.code)
        }
    }
    private static func kind(_ act: PlanStep.Act) -> String {
        switch act {
        case .open: "open"; case .tap: "tap"; case .set: "set"; case .hold: "hold"; case .type: "type"; case .move: "move"; case .wait: "wait"
        case .all: "all"; case .look: "look"; case .say: "say"; case .remember: "remember"; case .forget: "forget"; case .learn: "learn"; case .ask: "ask"; case .answer: "answer"
        case .done: "done"; case .ignore: "ignore"; case .hangUp: "hangup"; case .handoff: "handoff"
        }
    }
    private func note(_ what: String, since: Double) {
        timings.append(String(format: "%@ %.2fs", what, now - since))
        if timings.count > 200 { timings.removeFirst(100) }
    }
    private func tell(_ words: String, question: Bool = false) {
        ends.said(words, question: question || words.hasSuffix("?"))
        if SpeechChoice.aloud {
            spoken.append(Echo(words, at: now))
        }
        onAnswer?(String(words.prefix(2048)))
    }

    // MARK: The phone

    var frame: CGImage? { capture?.latestFrame }
    private var reading: (at: Double, taken: Double, image: CGImage, work: Task<[ScreenItem], Never>)?
    private var fastReading: (at: Double, taken: Double, image: CGImage, work: Task<[ScreenItem], Never>)?
    private var cachedControls: (at: Double, view: UInt64, taken: Double, items: [ScreenItem])?
    private var readingControls: (at: Double, view: UInt64, id: UInt64, work: Task<[ScreenItem]?, Never>)?
    private var controlReadID: UInt64 = 0

    func prepareText() {
        guard ThermalEnvelope.shared.policy.allowPreemptive else { return }
        let token = epoch
        Task { [weak self] in
            guard let self, self.alive, self.epoch == token else { return }
            _ = await self.text(fast: true)
        }
    }
    func text() async -> [ScreenItem] { await text(fast: ThermalEnvelope.shared.policy.preferFastOCR) }
    func text(fast: Bool) async -> [ScreenItem] {
        guard let image = frame else { return [] }
        if fast {
            if let fastReading, fastReading.at == changedAt, now - fastReading.taken < 0.8 { return await fastReading.work.value }
            // If accurate OCR for this exact frame already finished or is running, reuse it.
            if let reading, reading.at == changedAt, now - reading.taken < 0.8 { return await reading.work.value }
            let work = Task.detached(priority: .userInitiated) { ScreenText.read(image, fast: true) }
            fastReading = (changedAt, now, image, work)
            return await work.value
        }
        if let reading, reading.at == changedAt, now - reading.taken < 0.8 { return await reading.work.value }
        let work = Task.detached(priority: .userInitiated) { ScreenText.read(image, fast: false) }
        reading = (changedAt, now, image, work)
        return await work.value
    }
    /// The words on exactly this picture.
    private func words(on image: CGImage, fast: Bool) async -> [ScreenItem] {
        if let reading, reading.image === image { return await reading.work.value }
        if fast, let fastReading, fastReading.image === image { return await fastReading.work.value }
        let work = Task.detached(priority: .userInitiated) { ScreenText.read(image, fast: fast) }
        if image === frame { if fast { fastReading = (changedAt, now, image, work) } else { reading = (changedAt, now, image, work) } }
        return await work.value
    }
    func controls() async -> [ScreenItem]? {
        if let cached = cachedControls, cached.at == changedAt, cached.view == view, now - cached.taken < 1.5 {
            return cached.items
        }
        let at = changedAt, v = view
        let pending: (at: Double, view: UInt64, id: UInt64, work: Task<[ScreenItem]?, Never>)
        if let readingControls {
            guard readingControls.at == at, readingControls.view == v, readingControls.id == controlReadID else { return nil }
            pending = readingControls
        } else {
            controlReadID &+= 1
            pending = (at, v, controlReadID, Task { await elements?() })
            readingControls = pending
        }
        let items = await pending.work.value
        guard pending.id == controlReadID, at == changedAt, v == view else {
            if readingControls?.id == pending.id { readingControls = nil }
            return nil
        }
        if readingControls?.id == pending.id { readingControls = nil }
        if let items { cachedControls = (at, v, now, items) }
        return items
    }
    func pause(_ seconds: Double) async { try? await Task.sleep(for: .seconds(seconds)) }
    func say(_ text: String) { tell(text) }
    func perform(_ gesture: Gesture) async -> Bool { await perform(gesture, epoch: epoch) }
    func perform(_ gesture: Gesture, epoch expected: UInt64) async -> Bool {
        inputUnconfirmed = false
        // Reject stale gestures immediately if barge-in, stop, pause, or view change occurred.
        guard epoch == expected || gesture.navigation else { counters["fenced", default: 0] += 1; return false }
        // After a wait, a place on the old picture means nothing. An app still opens.
        if await waited(), !gesture.navigation { return false }
        guard epoch == expected || gesture.navigation else { counters["fenced", default: 0] += 1; return false }
        if !gesture.navigation {
            // Nothing was sent yet, so waiting for a repair is safe.
            let limit = now + 6
            while alive, clear?() == false, now < limit, !Task.isCancelled {
                guard epoch == expected else { counters["fenced", default: 0] += 1; return false }
                try? await Task.sleep(for: .milliseconds(60))
            }
        }
        // Its owner may have spoken up or steered during that.
        guard (!held && epoch == expected) || gesture.navigation else { counters["fenced", default: 0] += 1; return false }
        guard gesture.valid, alive, !Task.isCancelled, let perform else { return false }
        actedAt = now
        cachedControls = nil
        reading = nil
        fastReading = nil
        lastSight = nil
        controlReadID &+= 1
        do {
            if try await perform(gesture) { return true }
        } catch is UnconfirmedInput {
            inputUnconfirmed = true
        } catch {}
        counters["undelivered", default: 0] += 1
        return false
    }
    private func follow() async {
        guard let capture, capture.lastFrameAt != seenAt, let image = capture.latestFrame else { return }
        let at = capture.lastFrameAt, page = view
        let next = await Task.detached(priority: .userInitiated) { ScreenPatch.outline(image) }.value
        // The capture pump and a new request can finish out of order.
        guard active, at > seenAt, !next.isEmpty else { return }
        seenAt = at
        seenFrame = image
        seenView = page
        onFrame?()
        if ScreenPatch.differs(seen, next) {
            changedAt = at
            seen = next
            lastSight = nil
        }
        wakeFrameWaiters()
    }
    /// Takes one look. The words are read off the picture itself. iOS describes its
    /// controls live, so those count only while the screen still is that picture.
    /// Reading the picture is quick and always answers. iOS may be slow, so it isn't waited for long.
    private func sight() async -> Sight? {
        await follow()
        // Another page came to the front, and its first picture is on its way.
        let limit = now + 0.15
        while seenView != view, now < limit, alive, !Task.isCancelled { await waitFrame(until: limit); await follow() }
        // No newer picture came, so this is what the page looks like.
        seenView = view
        let policy = ThermalEnvelope.shared.policy
        let side = policy.photoMaxSide, quality = policy.photoQuality, started = now
        let at = changedAt, page = view, token = epoch
        if let kept = lastSight, kept.at == at, kept.view == page, kept.side == side, kept.quality == quality, started - kept.taken < 1.5 { return kept }
        guard let image = seenFrame, ScreenFrame.hasContrast(image) else { return nil }
        async let photo = Task.detached(priority: .userInitiated) { ScreenPatch.photo(image, tall: side, quality: quality) }.value
        let known = Task { await controls() }
        let read = await words(on: image, fast: policy.preferFastOCR)
        let (first, came) = AsyncStream<[ScreenItem]?>.makeStream()
        Task { came.yield(await known.value); came.finish() }
        let late = Task { try? await Task.sleep(for: .milliseconds(Int(max(0.06, 0.32 - (now - started)) * 1000))); came.yield(nil); came.finish() }
        defer { late.cancel() }
        var described: [ScreenItem]?
        for await items in first { described = items; break }
        counters["listMS", default: 0] += Int((now - started) * 1000)
        guard let small = await photo?.data else { return nil }
        await follow()
        guard active, token == epoch, !Task.isCancelled else { return nil }
        if at != changedAt { described = nil }
        if described == nil { counters["partLists", default: 0] += 1 }
        counters["pictures", default: 0] += 1
        let sight = Sight(full: image, small: small, list: ScreenList(controls: described, text: read, top: DeviceForm.pad ? 0.026 : 0.055),
                          view: page, at: at, side: side, quality: quality, taken: now)
        if at == changedAt { lastSight = sight }
        return sight
    }
}

/// Buffers streamed plan lines concurrently so step execution never stalls the
/// network reader and `PlanExecutor` can peek at the next queued step.
private actor PlanLineQueue {
    private var items = [String]()
    private var head = 0
    private var done = false
    private var failure: Error?
    private var stray = ""
    private var waiter: CheckedContinuation<String?, Error>?

    func push(_ line: String) {
        if let waiter {
            self.waiter = nil
            waiter.resume(returning: line)
        } else {
            items.append(line)
        }
    }

    func finish(stray: String, error: Error?) {
        self.stray = stray
        self.failure = error
        self.done = true
        if let waiter {
            self.waiter = nil
            if let error { waiter.resume(throwing: error) } else { waiter.resume(returning: nil) }
        }
    }

    func peek() -> String? {
        head < items.count ? items[head] : nil
    }

    func strayText() -> String { stray }

    func pop() async throws -> String? {
        if head < items.count {
            let line = items[head]
            head += 1
            if head > 32, head * 2 >= items.count {
                items.removeFirst(head)
                head = 0
            }
            return line
        }
        if done {
            if let failure { throw failure }
            return nil
        }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                if head < items.count {
                    let line = items[head]
                    head += 1
                    continuation.resume(returning: line)
                } else if done {
                    if let failure { continuation.resume(throwing: failure) } else { continuation.resume(returning: nil) }
                } else {
                    waiter = continuation
                }
            }
        } onCancel: {
            Task { await self.cancelWaiter() }
        }
    }

    private func cancelWaiter() {
        if let waiter {
            self.waiter = nil
            waiter.resume(throwing: CancellationError())
        }
    }
}

private extension PlanStep {
    var isWait: Bool { if case .wait = act { true } else { false } }
    var loopKey: String? {
        switch act {
        case .move, .wait, .type: return nil
        case .tap: guard let label, !Headway.repeatable(label) else { return nil }
        default: break
        }
        return label ?? line
    }
}

import CoreGraphics
import AppKit
import Foundation
import os

/// Ears, voice and brain for Kestrel on Mac.
/// Ported from iOS `PlanCall`: words -> look -> streamed plan -> step execution -> replan on surprise.
@MainActor final class MacCall: MacCallControl {
    private static let log = Logger(subsystem: "KestrelMac", category: "call")

    /// Timings and outcomes for `--ask`. Not set in ordinary use.
    static var onNote: ((String) -> Void)?

    private let body: any MacBodyControl
    let state: CallState
    private let brain: any MacBrainServing
    private let ears: any MacEarsListening
    private let voice: any MacVoiceSpeaking
    private let clock: () -> Double
    private let rulesProvider: () -> String
    private let handoffCloseDelay: Double

    private var active = false
    private var paused = false
    /// What it was doing when it was told to wait.
    private var phaseHeld = CallState.Phase.thinking
    private var earsRefused = false
    private var callEpoch: UInt64 = 0
    private var pendingTyped: String?
    private var pendingHandoff: TaskHandoff?
    private var heldUntil = 0.0
    private var held: Bool { paused || composing || now < heldUntil }
    var composing = false { didSet { if oldValue, !composing { wakeUnheldWaiters() } } }
    private var unheldWaiters = [(id: UInt64, cont: CheckedContinuation<Void, Never>)]()
    private var nextWaitID: UInt64 = 1

    private var earsTask: Task<Void, Never>?
    private var warmTask: Task<Void, Never>?
    private var work: Task<Void, Never>?
    private var early: EarlyPlan?

    /// Conversation history across requests within one call (text only; only the newest turn carries a picture).
    private(set) var history = [ModelTurn.Message]()
    /// Deterministic step outcomes and recent requests carried into device handoffs.
    private var recentSteps = [TaskHandoff.StepRecord]()
    private var sessionRequests = [String]()
    /// The handoff this call picked up. It goes along when the task moves again.
    private var inherited: TaskHandoff?
    private var hasContext: Bool { !history.isEmpty || !recentSteps.isEmpty || !sessionRequests.isEmpty || inherited != nil }
    private var job = [String]()
    private var recipes: RouteMemory
    private let recipeFile: URL
    /// What apps and people are called, so their names are heard right.
    private let names: @Sendable () async -> [String]
    /// What the owner told Kestrel, here or on another device.
    private let notes: SharedMemory
    /// What Kestrel learned to do, here or on another device.
    private let skills: SkillDesk
    private let guides: MacGuideDesk
    /// Off in tests, which have a pretend Mac.
    private let readsMac: Bool
    /// Only a desk that is kept has its tasks reviewed.
    private let reviews: Bool
    private var lastScroll: (way: MacStep.Way, token: String, at: Double)?
    private var spoken = [Echo]()
    private var interimSteered: (steer: Steer, at: Double)?
    private var ends = EndGuard()
    private var prewarmedLook: (at: Double, look: MacLook)?
    private var lookEpoch: UInt64 = 0

    private var now: Double { clock() }

    init(
        body: any MacBodyControl,
        state: CallState,
        brain: (any MacBrainServing)? = nil,
        ears: (any MacEarsListening)? = nil,
        voice: (any MacVoiceSpeaking)? = nil,
        clock: @escaping () -> Double = { ProcessInfo.processInfo.systemUptime },
        rules: @escaping () -> String = { MacPrompt.rules() },
        recipeFile: URL = RouteMemory.file,
        skills: SkillDesk? = nil,
        guides: MacGuideDesk? = nil,
        handoffCloseDelay: Double = 2.0,
        names: @escaping @Sendable () async -> [String] = {
            let apps = await Task.detached(priority: .userInitiated) { MacApps.shared.names() }.value
            return apps + (await PeopleNames.all())
        }
    ) {
        self.body = body
        self.state = state
        let brain = brain ?? MacBrain()
        self.brain = brain
        self.notes = SharedMemory { try await brain.memory($0) }
        self.ears = ears ?? MacEars()
        self.voice = voice ?? MacVoice()
        self.clock = clock
        self.rulesProvider = rules
        self.handoffCloseDelay = handoffCloseDelay
        self.recipeFile = recipeFile
        self.reviews = skills != nil
        self.skills = skills ?? SkillDesk(platform: "mac")
        self.guides = guides ?? MacGuideDesk(desk: GuideDesk(.none, version: ""))
        readsMac = guides != nil
        self.names = names
        self.recipes = RouteMemory.load(from: recipeFile)
    }

    var muted: Bool {
        get { state.muted }
        set {
            let effective = earsRefused ? true : newValue
            state.muted = effective
            ears.muted = effective
            if effective { state.level = 0 }
        }
    }

    // MARK: MacCallControl

    func start() async {
        guard !active else { return }
        active = true
        paused = false
        earsRefused = false
        callEpoch &+= 1
        let myEpoch = callEpoch
        heldUntil = 0
        history = []
        recentSteps = []
        sessionRequests = []
        inherited = nil
        lastScroll = nil
        job = []
        spoken = []
        interimSteered = nil
        ends = EndGuard()
        prewarmedLook = nil
        lookEpoch &+= 1
        let startEpoch = lookEpoch
        if let macBrain = brain as? MacBrain { macBrain.resetSession() }

        state.phase = .starting
        state.heard = ""
        state.step = ""
        state.reply = ""
        state.steps = 0
        state.level = 0
        state.pointer = nil

        body.onPoint = { [weak self] point, kind in
            Task { @MainActor [weak self] in
                guard let self, self.active, self.callEpoch == myEpoch else { return }
                self.state.pointer = point
                self.state.pointing = kind
            }
        }
        ears.muted = state.muted
        ears.onLevel = { [weak self] level in
            Task { @MainActor [weak self] in
                guard let self, self.active, self.callEpoch == myEpoch else { return }
                self.state.level = self.state.muted ? 0 : level
            }
        }
        voice.onSpeakingChange = { [weak self] speaking in
            guard let self, self.active, self.callEpoch == myEpoch else { return }
            if speaking {
                if self.work == nil, !self.paused, !self.isFailed { self.state.phase = .speaking }
            } else if self.state.phase == .speaking {
                self.state.phase = .listening
            }
        }

        // Warm the model and take an initial look concurrently while opening ears.
        // Skip duplicate look/warm when a handoff or typed request is already queued
        // so serve() owns the single capture without contending on CPU.
        let rules = rulesProvider()
        let immediateWork = pendingHandoff != nil || pendingTyped != nil
        warmTask?.cancel()
        warmTask = Task { [weak self] in
            guard let self else { return }
            if immediateWork {
                await self.ears.prewarm()
                return
            }
            self.readFront()
            async let warmModel: Void = self.brain.warm(rules: rules)
            async let warmEars: Void = self.ears.prewarm()
            async let firstLook: MacLook? = try? await self.body.planningLook()
            let (_, _, look) = await (warmModel, warmEars, firstLook)
            if let look, self.active, self.callEpoch == myEpoch, self.lookEpoch == startEpoch {
                self.prewarmedLook = (self.now, look)
            }
        }

        Task { [weak self, names] in
            let known = await names()
            guard let self, self.active, self.callEpoch == myEpoch, !known.isEmpty else { return }
            self.ears.expect(known)
        }

        if let queued = pendingHandoff {
            pendingHandoff = nil
            continueHandoff(queued)
            await Task.yield()
        } else if let queued = pendingTyped {
            pendingTyped = nil
            say(queued)
            await Task.yield()
        }

        do {
            let stream = try await ears.open()
            guard active, callEpoch == myEpoch else { ears.close(); return }
            if work == nil, !paused, !isFailed {
                state.phase = voice.isSpeaking ? .speaking : .listening
            }
            earsTask = Task { [weak self] in
                await self?.readEars(stream, epoch: myEpoch)
            }
        } catch {
            guard active, callEpoch == myEpoch else { return }
            let message = (error as? LocalizedError)?.errorDescription ?? "Microphone or speech recognition couldn’t start."
            // When microphone or speech permission is refused, keep the call live in muted
            // text-only mode so typed requests still work.
            if let earsFailure = error as? MacEars.Failure,
               earsFailure == .micDenied || earsFailure == .speechDenied {
                earsRefused = true
                ears.close()
                state.muted = true
                state.level = 0
                if state.reply.isEmpty { state.reply = message }
                if work == nil, !paused, !isFailed {
                    state.phase = voice.isSpeaking ? .speaking : .listening
                }
                return
            }
            fail(message)
        }
    }

    func hangUp() {
        active = false
        paused = false
        composing = false
        earsRefused = false
        callEpoch &+= 1
        pendingTyped = nil
        pendingHandoff = nil
        heldUntil = 0
        wakeUnheldWaiters()
        warmTask?.cancel(); warmTask = nil
        earsTask?.cancel(); earsTask = nil
        early?.cancel(); early = nil
        work?.cancel(); work = nil
        body.onPoint = nil
        body.clearDrawings()
        ears.onLevel = nil
        ears.close()
        voice.onSpeakingChange = nil
        voice.stop()
        brain.close()
        spoken.removeAll()
        job.removeAll()
        recentSteps.removeAll()
        sessionRequests.removeAll()
        prewarmedLook = nil
        state.phase = .idle
        state.heard = ""
        state.step = ""
        state.level = 0
        state.pointer = nil
    }

    func say(_ text: String) {
        let words = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !words.isEmpty, words.utf8.count <= 4000 else { return }
        if !active {
            // AppCore.sendTyped can call say() right after scheduling Task { await call.start() }.
            if state.phase == .starting { pendingTyped = words }
            return
        }
        state.heard = words
        if let word = Steer.read(words), steer(word) { return }
        voice.stop()
        spoken.removeAll()
        let canActLocally = !ends.waiting
        ends.moved()
        begin(words, canActLocally: canActLocally)
    }

    func continueHandoff(_ handoff: TaskHandoff) {
        if !active {
            if state.phase == .starting { pendingHandoff = handoff }
            return
        }
        guard inherited?.id != handoff.id else { return }
        let since = sessionRequests + job.filter { !sessionRequests.contains($0) }
        inherited = handoff
        let label = handoff.summary.isEmpty ? handoff.goal : handoff.summary
        state.heard = "From \(handoff.sourceDevice): \(label)"
        voice.stop()
        spoken.removeAll()
        ends.moved()
        tell(handoff.pickupAnnouncement)
        begin(handoff.goal, promptOverride: handoff.continuationPrompt(since: since), canActLocally: false)
    }

    func pause() {
        guard active else { return }
        if work != nil {
            _ = steer(.wait)
        } else {
            paused = true
            voice.stop()
            state.phase = .paused
        }
    }

    func resume() {
        guard active else { return }
        if work != nil {
            _ = steer(.goOn)
        } else if paused {
            paused = false
            wakeUnheldWaiters()
            state.phase = .listening
        }
    }

    // MARK: Listening & barge-in

    private func readEars(_ stream: AsyncThrowingStream<MacHeard, Error>, epoch: UInt64) async {
        do {
            for try await heard in stream {
                guard active, callEpoch == epoch, !Task.isCancelled else { return }
                listen(heard)
            }
            if active, callEpoch == epoch, !Task.isCancelled {
                fail("Speech recognition stopped unexpectedly.")
            }
        } catch {
            if !active || callEpoch != epoch || Task.isCancelled || error is CancellationError { return }
            let message = (error as? LocalizedError)?.errorDescription ?? "Speech recognition stopped working."
            fail(message)
        }
    }

    private func listen(_ heard: MacHeard) {
        spoken.removeAll { $0.over(at: now) }
        let behind = spoken.lazy.compactMap { $0.after(heard.text) }.first
        let words = behind ?? heard.text
        guard words.contains(where: { $0.isLetter || $0.isNumber }) else { return }

        if work == nil, !spoken.isEmpty, spoken.allSatisfy({ $0.stopped(by: words) }) {
            voice.stop()
            return
        }
        if echoes(words, interim: !heard.final) { return }

        // The words are shown once the sentence is whole. Until then they still change.
        if heard.final { state.heard = words } else if work == nil { state.heard = "" }
        guard heard.final else {
            // Immediate steering from interim words without waiting for finalization or the model.
            if let interimSteer = Steer.read(words) {
                if work != nil, interimSteer == .stop || interimSteer == .wait {
                    if interimSteered?.steer != interimSteer || now - (interimSteered?.at ?? 0) > 2.5 {
                        interimSteered = (interimSteer, now)
                        spoken.removeAll()
                        voice.stop()
                        _ = steer(interimSteer)
                    }
                    return
                }
                if work == nil, !spoken.isEmpty, interimSteer == .stop {
                    if interimSteered?.steer != .stop || now - (interimSteered?.at ?? 0) > 2.5 {
                        interimSteered = (.stop, now)
                        spoken.removeAll()
                        voice.stop()
                    }
                    return
                }
                if paused, interimSteer == .goOn {
                    if interimSteered?.steer != .goOn || now - (interimSteered?.at ?? 0) > 2.5 {
                        interimSteered = (.goOn, now)
                        _ = steer(.goOn)
                    }
                    return
                }
            }
            if !spoken.isEmpty, spoken.allSatisfy({ $0.interrupted(by: words) }) {
                spoken.removeAll()
                voice.stop()
            }
            // Opening the way to the phone takes a second. The rest of the sentence covers it.
            if let target = TaskHandoff.mayLeave(for: words) { brain.prepareHandoff(to: target) }
            if work != nil, heard.pause { heldUntil = now + 1.5 }
            if heard.pause { planEarly(words) }
            return
        }

        let finalSteer = Steer.read(words)
        if let prev = interimSteered {
            interimSteered = nil
            if finalSteer == prev.steer, now - prev.at < 3.0 { return }
        }
        if let word = finalSteer, steer(word) { return }
        spoken.removeAll()
        voice.stop()
        let canActLocally = !ends.waiting
        ends.moved()
        begin(words, canActLocally: canActLocally)
    }

    private func echoes(_ heard: String, interim: Bool) -> Bool {
        spoken.removeAll { $0.over(at: now) }
        return spoken.contains { interim ? $0.matchesInterim(heard) : $0.matches(heard) || $0.murmurs(heard, at: now) }
    }

    // MARK: Steering & pause

    @discardableResult private func steer(_ word: Steer) -> Bool {
        guard let before = work else {
            if word == .goOn, paused {
                paused = false
                wakeUnheldWaiters()
                state.phase = .listening
                return true
            }
            return false
        }
        heldUntil = 0
        switch word {
        case .wait:
            voice.stop()
            if state.phase != .paused { phaseHeld = state.phase }
            paused = true
            state.phase = .paused
        case .goOn:
            paused = false
            wakeUnheldWaiters()
            if state.phase == .paused { state.phase = phaseHeld }
        case .stop:
            voice.stop()
            early?.cancel(); early = nil
            before.cancel()
            job = []
            paused = false
            wakeUnheldWaiters()
            state.step = ""
            state.pointer = nil
            body.clearDrawings()
            work = Task { [weak self] in
                await before.value
                guard let self, !Task.isCancelled else { return }
                self.work = nil
                if self.active, !self.isFailed {
                    self.state.phase = self.voice.isSpeaking ? .speaking : .listening
                }
            }
            tell("Stopped.")
        }
        return true
    }

    private func waited() async -> Bool {
        guard held else { return false }
        while active, held, !Task.isCancelled {
            let timeout: Double? = paused || composing ? nil : max(0.01, heldUntil - now)
            await waitUnheld(timeout: timeout)
        }
        return true
    }

    private func wakeUnheldWaiters() {
        let ready = unheldWaiters
        unheldWaiters.removeAll(keepingCapacity: true)
        for entry in ready { entry.cont.resume() }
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

    // MARK: Preemptive look + plan on first speech pause

    private struct EarlyPlan {
        let words: String
        let known: Int
        let startedAt: Double
        let prepared: Task<(queue: PlanLineQueue, producer: Task<Void, Never>, look: MacLook, promptText: String)?, Never>

        func cancel() {
            prepared.cancel()
            let t = prepared
            Task { if let ready = await t.value { ready.producer.cancel() } }
        }
    }

    private static func plain(_ text: String) -> String {
        var words = text.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
        while let first = words.first, words.count > 1, ["hey", "ok", "okay", "please", "now", "kestrel"].contains(first) { words.removeFirst() }
        while let last = words.last, words.count > 1, ["please", "now", "thanks"].contains(last) { words.removeLast() }
        return words.joined()
    }

    private var navigationApp: NavigationMemory.App? { .foreground(body.foregroundBundle, mac: true) }

    private var appName: String { skills.name(body.foregroundBundle) }

    /// What was learned, and where the guide says it is when nobody did it here before.
    private func known(_ words: String, app: String) -> (text: String, offered: [String], guided: [Guide]) {
        let learned = skills.hints(words, app: app)
        let guide = guides.desk.hints(words, app: app, known: skills.proven(learned.given, for: words))
        return (learned.text + guide.text, learned.given, guide.given)
    }
    /// Menus are read beside the call, so a request never waits for them.
    private func readFront() {
        guard readsMac, let app = NSWorkspace.shared.frontmostApplication, app.processIdentifier != ProcessInfo.processInfo.processIdentifier, let name = app.localizedName else { return }
        guides.front(name, pid: app.processIdentifier, version: app.bundleURL.flatMap { Bundle(url: $0)?.infoDictionary?["CFBundleShortVersionString"] as? String } ?? "")
    }

    private func navigationHints(_ words: String) -> String {
        let edges = recipes.map.relevant(to: words, foreground: navigationApp, mac: true)
        Self.onNote?("Navigation hints: \(edges.count)")
        return NavigationMemory.context(edges)
    }

    private func planEarly(_ words: String) {
        let normalized = Self.plain(words)
        guard active, !normalized.isEmpty, early?.words != normalized, Steer.read(words) == nil else { return }
        if body.acceptsLocalCommands, MacDrawing.direct(words) != nil {
            early?.cancel(); early = nil
            return
        }
        if let target = TaskHandoff.directTarget(for: words), target == .phone || target == .ipad, hasContext {
            early?.cancel(); early = nil
            return
        }
        if work == nil, !ends.waiting, body.acceptsLocalCommands,
           !MacDrawing.guidanceOnly(words),
           MacCommand.read(words) != nil || MacRecipes.recall(words, from: recipes) != nil || skills.command(words, app: appName) != nil {
            early?.cancel(); early = nil
            return
        }
        early?.cancel()
        readFront()
        let guidance = MacDrawing.guidanceOnly(words)
        let during = work == nil || guidance ? [] : job, waiting = paused
        var before = history
        if before.last?.owner == true { before.append(Self.dropped) }
        let rules = rulesProvider()
        let startedAt = now
        let prepared = Task { @MainActor [weak self] () -> (queue: PlanLineQueue, producer: Task<Void, Never>, look: MacLook, promptText: String)? in
            guard let self, self.active, !Task.isCancelled else { return nil }
            async let news: Void = self.notes.refresh()
            guard let look = try? await self.body.planningLook(), !Task.isCancelled else { return nil }
            guard let encoded = await self.encode(look), !Task.isCancelled else { return nil }
            await news
            let hints = during.isEmpty && !guidance ? self.navigationHints(words) : ""
            let list = look.list
            let learned = guidance ? "" : self.known(words, app: look.app).text
            let promptText = MacPrompt.asked(words, during: during, waiting: waiting) + hints + learned + self.notes.news(after: before) + "\n" + MacPrompt.context(look, first: true)
            let turn = ModelTurn(rules: rules, messages: before + [.init(owner: true, promptText + list.told(), image: encoded.data)])
            let stream = self.brain.ask(turn)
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
            return (queue, producer, look, promptText)
        }
        early = EarlyPlan(words: normalized, known: before.count, startedAt: startedAt, prepared: prepared)
    }

    private func takeEarly(_ words: String) async -> (queue: PlanLineQueue, producer: Task<Void, Never>, look: MacLook, promptText: String)? {
        guard let kept = early else { return nil }
        early = nil
        let expected = history.last?.owner == true ? history.count + 1 : history.count
        guard kept.words == Self.plain(words), kept.known == expected,
              let ready = await kept.prepared.value else {
            kept.cancel()
            return nil
        }
        let savedMS = Int((now - kept.startedAt) * 1000)
        Self.log.info("early_plan_reused saved_ms=\(savedMS, privacy: .public)")
        return ready
    }

    // MARK: Request execution loop

    private static let dropped = ModelTurn.Message(owner: false, #"{"do":"say","text":"I stopped there, because the owner said something new."}"#)
    /// Whether the screen still is what it was, in the picture and in its list.
    private func sameAs(_ was: (look: MacLook, outline: [UInt8]), _ now: MacLook?) async -> Bool {
        var now = now
        if now == nil { now = try? await body.planningLook() }
        guard let now else { return true }
        return now.app == was.look.app && now.window == was.look.window && now.focus == was.look.focus && now.items == was.look.items
            && !ScreenPatch.differs(was.outline, now.outline ?? ScreenPatch.outline(now.image))
    }
    private func noteProof(_ trace: Trace, in proof: inout FinishProof) {
        for (step, outcome) in trace {
            switch step.act {
            case .open(let name) where outcome.fine: proof.action(verified: outcome.verified, opening: name)
            case .remember, .forget, .learn, .draw, .clearDrawings: if outcome.verified { proof.memory() }
            default: if step.acts { proof.action(verified: outcome.verified, sent: outcome.fine && !outcome.verified) }
            }
        }
    }

    private typealias Trace = [(step: MacStep, outcome: MacOutcome)]

    private func begin(_ words: String, promptOverride: String? = nil, canActLocally: Bool) {
        work?.cancel()
        let before = work
        let unfinished = work == nil ? [] : job
        let wasPaused = paused
        heldUntil = 0
        wakeUnheldWaiters()
        job = Array((unfinished + [words]).suffix(4))

        state.step = ""
        work = Task { [weak self] in
            // Let any in-flight step finish cleanly before starting the next request.
            await before?.value
            guard !Task.isCancelled, let self, self.active else { return }
            self.paused = false
            self.body.clearDrawings()
            await self.serve(words, promptOverride: promptOverride, during: unfinished, wasPaused: wasPaused, canActLocally: canActLocally)
            guard !Task.isCancelled else { return }
            self.work = nil
            self.job.removeAll()
            self.state.step = ""
            self.state.pointer = nil
            if self.active, !self.isFailed {
                self.state.phase = self.voice.isSpeaking ? .speaking : (self.paused ? .paused : .listening)
            }
        }
    }

    private func local(_ command: MacCommand) async -> MacOutcome {
        _ = await waited()
        guard active, !Task.isCancelled else { return .held("Cancelled.") }
        let resolved: MacCommand
        let foreground = body.foregroundToken
        if case .repeatScroll(let far) = command {
            guard let lastScroll, foreground == lastScroll.token, now - lastScroll.at < 15 else {
                return .held("There is no recent scroll here.")
            }
            resolved = .step(MacStep(act: .scroll(lastScroll.way, far ?? .half, at: nil)))
        } else {
            resolved = command
        }
        lastScroll = nil
        state.phase = .acting
        if case .step(let step) = resolved {
            state.step = step.told ?? ""
        }
        let result = await body.runLocal(resolved)
        if case .step(let step) = resolved { recordStep(step, result) }
        if case .held = result {} else {
            lookEpoch &+= 1
            prewarmedLook = nil
        }
        if result.fine {
            if case .step(let step) = resolved, case .scroll(let way, _, _) = step.act,
               let foreground, foreground == body.foregroundToken {
                lastScroll = (way, foreground, now)
            } else { lastScroll = nil }
            state.steps += 1
        }
        return result
    }

    private func studied(_ words: String) async -> String? {
        guard let verb = SkillText.Request(words).words.first, ["learn", "explore", "study", "get"].contains(verb) else { return nil }
        return SkillDesk.study(words, apps: await names(), here: appName)
    }

    private func recordStep(_ step: MacStep, _ outcome: MacOutcome) {
        guard step.acts, let label = step.told else { return }
        let status: TaskHandoff.StepStatus = switch outcome {
        case .did, .already, .sent: .done
        case .held: .notDone
        case .unsure: .unsure
        }
        // Older devices know only those three, so the rest is said in words.
        let detail = [outcome.note.trimmingCharacters(in: .whitespacesAndNewlines), outcome.fine && !outcome.verified ? "Sent, not checked." : ""].filter { !$0.isEmpty }.joined(separator: " ")
        recentSteps.append(.init(action: label, status: status, note: detail.isEmpty ? nil : detail))
        if recentSteps.count > 30 { recentSteps.removeFirst(recentSteps.count - 30) }
    }

    private func recordLocal(_ words: String) {
        history += [.init(owner: true, MacPrompt.asked(words)), .init(owner: false, #"{"do":"done"}"#)]
        history = ModelTurn.shortened(history, keeping: nil)
    }

    private func serve(_ words: String, promptOverride: String? = nil, during unfinished: [String], wasPaused: Bool, canActLocally: Bool) async {
        if promptOverride == nil,
           let spoken = TaskHandoff.spoken(words),
           spoken.target == .phone || spoken.target == .ipad,
           hasContext {
            early?.cancel(); early = nil
            brain.prepareHandoff(to: spoken.target)
            let draft = TaskHandoff.directDraft(
                target: spoken.target,
                requests: sessionRequests + unfinished,
                history: history,
                recordedSteps: recentSteps,
                details: body.handoffContextDetails,
                unfinished: unfinished,
                extra: spoken.extra,
                inherited: inherited
            )
            if await executeHandoff(draft, words: words, during: unfinished) || unfinished.isEmpty { return }
            // It stays here, so what it was in the middle of goes on.
            guard active, !Task.isCancelled else { return }
            await serve(unfinished.last ?? words, promptOverride: MacPrompt.carryOn(unfinished), during: unfinished, wasPaused: false, canActLocally: false)
            return
        }
        // A task from another device brings its own requests along.
        if promptOverride == nil, sessionRequests.last != words {
            sessionRequests.append(words)
            if sessionRequests.count > 12 { sessionRequests.remove(at: 1) }
        }
        let guidance = promptOverride == nil && MacDrawing.guidanceOnly(words)
        let requestedShape = promptOverride == nil ? MacDrawing.requestedShape(words) : nil
        // Explicit drawing commands work even as a follow-up or interruption.
        if promptOverride == nil, body.acceptsLocalCommands, let draw = MacDrawing.direct(words) {
            early?.cancel(); early = nil
            state.phase = .acting
            state.step = draw.told ?? ""
            let outcome = await body.run(draw)
            guard active, !Task.isCancelled else { return }
            if outcome.fine {
                state.steps += 1
                recordLocal(words)
                return
            }
            guard requestedShape != nil else { tell(outcome.note); return }
            // An unmatched label may be a description. Re-read the current display.
            prewarmedLook = nil
            lookEpoch &+= 1
        }
        var during = guidance ? [] : unfinished
        var text = promptOverride ?? MacPrompt.asked(words, during: during, waiting: wasPaused)
        var completed = Trace()
        var navigator = NavigationMemory.Cursor()
        let standalone = !guidance && canActLocally && unfinished.isEmpty && body.acceptsLocalCommands
        // What the steps teach is written down however this ends.
        var did = [SkillDesk.Did](), offered = [String](), guided = [Guide](), ending = SkillDesk.End.stopped, app = appName
        var looked = [(label: String, verified: Bool, missing: Bool)]()
        let study = standalone ? await studied(words) : nil
        defer {
            if !did.isEmpty {
                guides.desk.learn(guided, from: looked, finished: ending != .stopped)
                skills.finish(words, did, end: ending, given: offered, whole: standalone && study == nil)
                let brain = brain
                if reviews { skills.review { brain.ask($0) } }
            }
        }
        var command: SkillDesk.Command?
        var route = standalone ? MacRecipes.recall(words, from: recipes) : nil
        if standalone, study == nil, route == nil, let found = skills.command(words, app: app) {
            let steps = (found.lines + [#"{"do":"done"}"#]).compactMap { try? MacStep.read($0) }
            if steps.count == found.lines.count + 1 { command = found; route = steps }
        }
        if route == nil, standalone, let command = MacCommand.read(words) {
            early?.cancel(); early = nil
            switch await local(command) {
            case .did, .already, .sent: recordLocal(words); return
            case .unsure(let receipt): tell(receipt); return
            case .held(let why):
                if case .repeatScroll = command { tell(why); return }
            }
        }
        lastScroll = nil
        var proof = FinishProof(words)
        if standalone, route == nil { text += navigationHints(words) }
        if let route {
            early?.cancel(); early = nil
            var foreground: String?
            for (index, step) in route.enumerated() {
                // Only what was seen to work became a route, so it ends without the model.
                if case .done = step.act {
                    // Sent without being seen to work counts neither for nor against it.
                    if completed.last(where: { $0.step.acts })?.outcome.verified == true {
                        if let command { skills.ran(command, worked: true) } else { recipes.result(words, worked: true); recipes.save(to: recipeFile) }
                    }
                    recordLocal(words)
                    return
                }
                _ = await waited()
                guard active, !Task.isCancelled else { return }
                state.phase = .acting
                state.step = step.told ?? ""
                let outcome: MacOutcome
                if let foreground, body.foregroundToken != foreground {
                    outcome = .held("The foreground app changed during replay.")
                } else if let command, SkillSteps.object(step.line).map(SkillSteps.commits) == true,
                          !SkillDesk.cleared(command.lines, at: index, request: words, screen: (try? await body.look())?.items.map(\.words) ?? []) {
                    outcome = .held("What this is about isn't on the screen. Check it first.")
                } else {
                    outcome = await body.runLocal(.step(step))
                }
                if case .open = step.act { foreground = body.foregroundToken }
                lookEpoch &+= 1
                prewarmedLook = nil
                guard active, !Task.isCancelled else { return }
                recordStep(step, outcome)
                completed.append((step, outcome))
                if !outcome.fine { break }
                state.steps += 1
            }
            if completed.last?.outcome.fine == false {
                noteProof(completed, in: &proof)
                if let command { skills.ran(command, worked: false) } else { recipes.result(words, worked: false); recipes.save(to: recipeFile) }
            }
            text += "\nA saved route was tried. " + MacPrompt.report(completed, still: false)
        }
        if !guidance {
            skills.sync()
            let found = known(words, app: app)
            text += found.text
            offered += found.offered
            guided += found.guided
            if let study { text += SkillDesk.studying(study) }
        }
        var kept = false, answered = false
        defer {
            if kept, !answered { history.append(Self.dropped) }
        }
        var request: ModelTurn.Message?
        func keep(_ message: String) {
            kept = true
            history.append(.init(owner: true, message))
            if request == nil { request = history.last }
        }

        var visualRetries = 0, before: (look: MacLook, outline: [UInt8])?
        var marked = false
        var strikes = 0, blanks = Blanks()
        var headway = Headway(at: now, request: words), trail = Trail(), lastSteps = [String]()
        var ready = await takeEarly(words)
        early?.cancel(); early = nil
        // Overlap shared memory refresh with the first screen capture so handoffs and fresh turns don't wait serially.
        var notesApplied = ready != nil
        let notesTask: Task<Void, Never>? = ready == nil ? Task { await self.notes.refresh() } : nil
        defer { notesTask?.cancel() }

        while active, !Task.isCancelled {
            if await waited() { headway.rested(at: now) }
            guard active, !Task.isCancelled else { return }
            if let why = headway.verdict(at: now) {
                answered = true
                tell(why)
                return
            }

            // The last step stays readable until the next one.
            state.phase = .thinking

            let given = ready
            ready = nil
            let look: MacLook
            let jpegData: Data?
            if let given {
                look = given.look
                jpegData = nil
                lookEpoch &+= 1
                prewarmedLook = nil
            } else {
                guard let captured = await captureLook(allowPrewarmed: !kept) else { return }
                look = captured
                let encodeStart = now
                guard let encoded = await encode(look) else {
                    answered = true
                    fail("Couldn’t read the screen picture.")
                    return
                }
                let encodeMS = Int((now - encodeStart) * 1000)
                Self.log.info("jpeg_encode ms=\(encodeMS, privacy: .public) bytes=\(encoded.data.count, privacy: .public) size=\(encoded.width, privacy: .public)x\(encoded.height, privacy: .public)")
                jpegData = encoded.data
                if let notesTask, !notesApplied {
                    await notesTask.value
                    notesApplied = true
                    text += notes.news(after: history)
                }
            }
            headway.sees()
            body.use(look)

            let outline = look.outline ?? ScreenPatch.outline(look.image)
            let somewhereNew = trail.leads(to: look, outline: outline, after: lastSteps)

            let asking = now
            // It goes with this picture only, so the history keeps the words without it.
            let list = look.list
            let sentPrompt = given?.promptText ?? (text + "\n" + MacPrompt.context(look, first: !kept))
            var trace: Trace = []
            var wrote = [String]()
            var firstLineAt = 0.0
            var stop = false
            var whole = false
            var stray = ""

            func handleLine(_ raw: String) async {
                guard !stop, !Task.isCancelled else { return }
                if firstLineAt == 0 {
                    firstLineAt = now
                    let ttftMS = Int((firstLineAt - asking) * 1000)
                    Self.log.info("first_plan_line ms=\(ttftMS, privacy: .public)")
                    Self.onNote?("first line after \(ttftMS) ms")
                }
                wrote.append(raw)
                let step: MacStep
                do {
                    step = try MacStep.read(raw).named(by: list)
                } catch {
                    let reason = (error as? MacStep.Refused)?.why ?? "It couldn't be read."
                    trace.append((MacStep(act: .look, line: raw), .held(reason)))
                    stop = true
                    return
                }
                guard active, !Task.isCancelled else { stop = true; return }
                if let requestedShape, case .draw(let drawing) = step.act, !marked, requestedShape != .sketch {
                    guard case .area(let shape, _) = drawing, shape == requestedShape else {
                        trace.append((step, .held(MacDrawing.visualInstruction(requestedShape))))
                        stop = true
                        return
                    }
                }
                if guidance, step.acts {
                    trace.append((step, .held("This request is for guidance. Draw on the current picture or explain the next step.")))
                    stop = true
                    return
                }
                if case .look = step.act {
                    trace.append((step, .did("")))
                    stop = true
                    whole = true
                    return
                }
                if case .say(let update) = step.act {
                    tell(update)
                    trace.append((step, .did("")))
                    return
                }
                if step.ends {
                    trace.append((step, .did("")))
                    stop = true
                    whole = true
                    return
                }
                // Respect pause/speech hold between steps so pause() never interrupts mid-action.
                if await waited() { headway.rested(at: now) }
                guard active, !Task.isCancelled else { stop = true; return }

                state.phase = .acting
                state.step = step.told ?? ""
                let stepStart = now
                let before = body.foregroundToken
                if study != nil, let why = SkillDesk.studyHolds(raw) {
                    trace.append((step, .held(why)))
                    stop = true
                    return
                }
                let outcome: MacOutcome = switch step.act {
                case .draw(let drawing): await body.annotate(drawing, in: look)
                case .remember(let fact): await notes.remember(fact).map { .held($0) } ?? .did("")
                case .forget(let id): await notes.forget(id).map { .held($0) } ?? .did("")
                case .learn(let line): skills.learn(line).map { .held($0) } ?? .did("")
                default: await body.run(step)
                }
                recordStep(step, outcome)
                if outcome.fine {
                    if case .draw(let drawing) = step.act, drawing.shape != .label { marked = true }
                    if case .clearDrawings = step.act { marked = false }
                }
                if case .open(let name) = step.act, outcome.fine {
                    app = name
                    if before != body.foregroundToken { skills.opened(name, as: body.foregroundBundle) }
                } else if !appName.isEmpty { app = appName } else if app.isEmpty { app = look.app }
                if let label = step.label { looked.append((label, outcome.verified, !outcome.fine && outcome.note.contains(MacFinder.missing))) }
                did.append(.init(line: step.line, acts: step.acts, fine: outcome.fine, verified: outcome.verified, note: outcome.note, app: app))
                if standalone, during.isEmpty, active, !Task.isCancelled {
                    let action: NavigationMemory.Cursor.Action = switch step.act {
                    case .open(let app): .open(app)
                    case .click(let target, .left) where before == body.foregroundToken && step.replay:
                        target.words.map { .select($0) } ?? .changed
                    case .wait(let label?, _): .anchor(label)
                    default: step.acts ? .changed : .other
                    }
                    let label = if case .shows(let words) = step.check { words } else { nil as String? }
                    if let edge = navigator.observe(action, in: navigationApp, showing: label, worked: outcome.verified),
                       outcome.verified || !outcome.fine, recipes.map.record(edge, worked: outcome.verified) {
                        recipes.save(to: recipeFile)
                        Self.onNote?("Navigation memory updated")
                    }
                }
                let stepMS = Int((now - stepStart) * 1000)
                Self.log.info("step kind=\(Self.kind(step.act), privacy: .public) ok=\(outcome.fine, privacy: .public) ms=\(stepMS, privacy: .public)")
                Self.onNote?("\(outcome) in \(stepMS) ms: \(raw)")
                if step.acts || step.told != nil { state.steps += 1 }
                trace.append((step, outcome))
                if !outcome.fine || trace.count >= 90 { stop = true }
            }

            do {
                let queue: PlanLineQueue
                let producer: Task<Void, Never>
                if let given {
                    queue = given.queue
                    producer = given.producer
                } else {
                    let turn = ModelTurn(
                        rules: rulesProvider(),
                        messages: history + [.init(owner: true, sentPrompt + list.told(), image: jpegData)], harder: headway.takeHarder()
                    )
                    let stream = brain.ask(turn)
                    let q = PlanLineQueue()
                    queue = q
                    producer = Task {
                        var reader = PlanReader()
                        do {
                            for try await piece in stream {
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
                    if whole, !Task.isCancelled {
                        Task { try? await Task.sleep(for: .seconds(2)); producer.cancel() }
                    } else {
                        producer.cancel()
                    }
                }
                while let raw = try await queue.pop() {
                    await handleLine(raw)
                    if stop || Task.isCancelled { break }
                }
                stray = await queue.strayText()
                strikes = 0
            } catch {
                guard active, !Task.isCancelled, !(error is CancellationError) else { return }
                strikes += 1
                let fatal = isFatalBrainError(error)
                if trace.isEmpty {
                    if fatal || strikes > 2 {
                        answered = true
                        fail(brain.explain(error))
                        return
                    }
                    try? await Task.sleep(for: .milliseconds(300))
                    continue
                }
            }

            guard active, !Task.isCancelled else { return }
            keep(sentPrompt)

            // A verbal acknowledgement cannot stand in for an actual overlay.
            if requestedShape != nil, !marked {
                if case .ask(let question) = trace.last?.step.act {
                    history.append(.init(owner: false, wrote.joined(separator: "\n")))
                    answered = true
                    tell(question, question: true)
                    return
                }
                history.append(.init(owner: false, wrote.isEmpty ? #"{"do":"look"}"# : wrote.joined(separator: "\n")))
                guard visualRetries == 0 else {
                    answered = true
                    tell("I couldn’t mark that reliably. Which part of the screen is it in?", question: true)
                    return
                }
                visualRetries += 1
                text = "No mark appeared. " + MacPrompt.asked(words)
                continue
            }

            if wrote.isEmpty {
                let said = stray.trimmingCharacters(in: .whitespacesAndNewlines)
                history.append(.init(owner: false, said.isEmpty ? #"{"do":"look"}"# : said))
                if !said.isEmpty {
                    answered = true
                    tell(said)
                    return
                }
                text = "That wasn't a plan. Answer with one JSON object on each line."
                if blanks.another() {
                    answered = true
                    tell("I couldn’t work that out.")
                    return
                }
                continue
            }

            blanks.over()
            history.append(.init(owner: false, wrote.joined(separator: "\n")))
            history = ModelTurn.shortened(history, keeping: request)

            completed += trace.filter { if case .look = $0.step.act { return false }; return true }
            let actedOK = trace.contains { $0.step.acts && $0.outcome.fine }
            lastSteps = trace.filter { $0.step.acts && $0.outcome.fine }.map(\.step.line)
            noteProof(trace, in: &proof)
            let input = trace.contains { $0.step.acts }
            if input { before = (look, outline) }
            headway.turn(moved: somewhereNew, at: now)

            if let last = trace.last, last.step.ends {
                switch last.step.act {
                case .done(let said):
                    if proof.pending, !proof.checked, let before, !(await sameAs(before, input ? nil : look)) { proof.changed() }
                    let leftover = !input && proof.leftover(look.items, app: look.app, window: look.window)
                    let missing = await FinishProof.missing(last.step.line)
                    guard active, !Task.isCancelled else { return }
                    if proof.needsLook(said, front: look.app, leftover: leftover || missing) {
                        text = MacPrompt.report(Array(trace.dropLast()), compact: true) + (missing ? " The named file is missing." : "") + PlanPrompt.unseen
                        continue
                    }
                    if leftover || missing {
                        answered = true
                        tell("I couldn’t confirm that it’s finished.")
                        return
                    }
                    if standalone, completed.contains(where: { $0.step.acts && $0.outcome.fine }) {
                        let confirmed = completed.filter { $0.outcome.fine }.map(\.step.line)
                        // Opening the app is shown by what comes after it. Every other step has to have been seen to work.
                        let replay = completed.allSatisfy { $0.outcome.fine } && completed.dropFirst().allSatisfy { !$0.step.acts || $0.outcome.verified } && MacRecipes.replayable(completed.map(\.step))
                        recipes.store(words, lines: confirmed, replay: replay)
                        recipes.save(to: recipeFile)
                    }
                    answered = true
                    ending = trace.last { $0.step.acts }?.outcome.fine == false ? .stopped : .done
                    if !said.isEmpty { tell(said) }
                    return
                case .answer(let said):
                    // Model can only answer from a picture it already saw, not after acting blindly.
                    guard !trace.contains(where: \.step.acts) else {
                        text = MacPrompt.report(Array(trace.dropLast()), compact: true) + " Your answer wasn't given, because you hadn't seen this picture yet. Read it now."
                        continue
                    }
                    answered = true
                    ending = .answered
                    tell(said)
                    return
                case .ask(let said):
                    answered = true
                    tell(said, question: true)
                    return
                case .ignore:
                    guard during.isEmpty else {
                        text = MacPrompt.carryOn(during, answered: trace.contains { if case .say = $0.step.act { true } else { false } })
                        request = nil
                        during = []
                        if wasPaused {
                            paused = true
                            state.phase = .paused
                        }
                        continue
                    }
                    answered = true
                    return
                case .hangUp(let quoted):
                    if PhoneMove.farewell(quoted, heard: words), ends.mayHangUp() {
                        answered = true
                        hangUp()
                        return
                    }
                    text = "The owner didn't ask to end the call."
                    continue
                case .handoff(let draft):
                    answered = true
                    await executeHandoff(draft, words: words, during: during)
                    return
                default:
                    break
                }
            }

            let latest = trace.last { $0.step.acts || !$0.outcome.fine || $0.step.isWait }
            let key = latest == nil ? "look" : latest?.step.loopKey
            headway.observe(key, outline: outline, missed: trace.contains { !$0.outcome.fine })
            let sent = !guidance && trace.contains { $0.step.acts }
            text = MacPrompt.report(trace, still: sent && !actedOK, compact: true) + (headway.harder ? PlanPrompt.careful : "")
            if !guidance, let last = trace.last(where: { $0.step.acts }) {
                text += DeviceHabits.hint(last.step.line, fine: last.outcome.fine, still: !actedOK, platform: "mac")
                let more = skills.hints(last.outcome.fine ? words : "\(words) \(last.step.told ?? "")", app: app, leaving: Set(offered), stuck: !last.outcome.fine)
                offered += more.given
                if !more.text.isEmpty { text = more.text.dropFirst() + "\n" + text }
                // The words of the step that failed may be what the guide calls something else.
                if !last.outcome.fine {
                    let guide = guides.desk.hints("\(words) \(last.step.label ?? "")", app: app, leaving: guided)
                    guided += guide.given
                    if !guide.text.isEmpty { text = guide.text.dropFirst() + "\n" + text }
                }
            }
        }
    }

    /// The words on the screen, for the device taking over. A handoff doesn't wait long for them.
    private func screenWords() async -> [String] {
        let read = Task { (try? await body.planningLook())?.items.map(\.words) ?? [] }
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
        if draft.target == .mac {
            tell("You’re already on your Mac.")
            return false
        }
        if draft.target == .windows {
            tell(HandoffResponse(ok: false, reason: "unsupported", id: nil).userMessage(for: .windows))
            return false
        }
        state.phase = .acting
        state.step = "Hand off to \(draft.target.displayName)"
        let package = TaskHandoff.build(
            from: draft,
            sourceDevice: "Mac",
            sourceApp: body.foregroundBundle,
            requests: sessionRequests + during + [words],
            history: history,
            recordedSteps: recentSteps,
            screen: await screenWords(),
            inherited: inherited
        )
        let result: HandoffResponse
        do {
            result = try await brain.sendHandoff(package)
        } catch {
            let reason = (error as? ProviderFault)?.code == "mac-slow" ? "timeout" : "unreachable"
            result = HandoffResponse(ok: false, reason: reason, id: package.id)
        }
        guard active, !Task.isCancelled else { return result.ok }
        if result.ok {
            recentSteps.removeAll()
            sessionRequests.removeAll()
            muted = true
            tell(result.userMessage(for: draft.target))
            if voice.isSpeaking {
                let deadline = now + 8.0
                while active, voice.isSpeaking, now < deadline, !Task.isCancelled {
                    try? await Task.sleep(for: .milliseconds(50))
                }
                if active, !Task.isCancelled, handoffCloseDelay > 0 {
                    try? await Task.sleep(for: .milliseconds(350))
                }
            } else if handoffCloseDelay > 0 {
                try? await Task.sleep(for: .seconds(handoffCloseDelay))
            }
            guard active, !Task.isCancelled else { return result.ok }
            hangUp()
        } else {
            tell(result.userMessage(for: draft.target))
        }
        return result.ok
    }

    private func captureLook(allowPrewarmed: Bool) async -> MacLook? {
        lookEpoch &+= 1
        if allowPrewarmed, let cached = prewarmedLook, now - cached.at < 0.8 {
            prewarmedLook = nil
            return cached.look
        }
        prewarmedLook = nil
        for attempt in 0..<2 {
            do {
                let start = now
                let look = try await body.planningLook()
                let ms = Int((now - start) * 1000)
                Self.log.info("look ms=\(ms, privacy: .public)")
                return look
            } catch {
                if Task.isCancelled || !active { return nil }
                if attempt == 0 {
                    try? await Task.sleep(for: .milliseconds(100))
                    continue
                }
                let msg = (error as? LocalizedError)?.errorDescription ?? "Couldn’t capture the screen."
                fail(msg)
                return nil
            }
        }
        return nil
    }

    private func encode(_ look: MacLook) async -> (data: Data, width: Int, height: Int)? {
        if let jpeg = look.jpeg { return jpeg }
        return await Task.detached(priority: .userInitiated) {
            MacPrompt.encode(look.image)
        }.value
    }

    private func tell(_ words: String, question: Bool = false) {
        let clipped = String(words.prefix(2048))
        ends.said(question: question || clipped.hasSuffix("?"))
        state.reply = clipped
        if voice.enabled {
            spoken.append(Echo(clipped, at: now))
            voice.say(clipped)
        }
    }

    private func fail(_ message: String) {
        state.reply = message
        state.step = ""
        state.level = 0
        state.pointer = nil
        state.phase = .failed(message)
        active = false
        paused = false
        earsRefused = false
        callEpoch &+= 1
        pendingTyped = nil
        pendingHandoff = nil
        wakeUnheldWaiters()
        warmTask?.cancel(); warmTask = nil
        earsTask?.cancel(); earsTask = nil
        early?.cancel(); early = nil
        work?.cancel(); work = nil
        ears.onLevel = nil
        ears.close()
        voice.onSpeakingChange = nil
        voice.stop()
        brain.close()
        body.onPoint = nil
        recentSteps.removeAll()
        sessionRequests.removeAll()
    }

    private var isFailed: Bool {
        if case .failed = state.phase { return true }
        return false
    }

    private func isFatalBrainError(_ error: Error) -> Bool {
        if error is MacBrainFault { return true }
        if let fault = error as? ProviderFault {
            return [.key, .allowance, .model, .request].contains(fault.kind) || fault.code == "mac-slow"
        }
        return false
    }

    private static func kind(_ act: MacStep.Act) -> String {
        switch act {
        case .open: "open"
        case .url: "url"
        case .click: "click"
        case .set: "set"
        case .type: "type"
        case .keys: "keys"
        case .menu: "menu"
        case .scroll: "scroll"
        case .drag: "drag"
        case .wait: "wait"
        case .draw: "draw"
        case .clearDrawings: "clear"
        case .look: "look"
        case .say: "say"
        case .remember: "remember"
        case .forget: "forget"
        case .learn: "learn"
        case .ask: "ask"
        case .answer: "answer"
        case .done: "done"
        case .ignore: "ignore"
        case .hangUp: "hangup"
        case .handoff: "handoff"
        }
    }

    /// Prevents a model from hanging up immediately after asking the owner a question.
    private struct EndGuard {
        private(set) var waiting = false
        private var refused = 0
        mutating func said(question: Bool) { waiting = question }
        mutating func moved() { waiting = false; refused = 0 }
        mutating func mayHangUp() -> Bool {
            guard waiting, refused < 2 else { return true }
            refused += 1
            return false
        }
    }
}

/// Buffers streamed plan lines concurrently so step execution never stalls the network reader.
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

private extension MacStep {
    var isWait: Bool { if case .wait = act { true } else { false } }
    var loopKey: String? {
        switch act {
        case .scroll, .drag, .keys, .wait, .type: return nil
        case .click: guard let label, !Headway.repeatable(label) else { return nil }
        default: break
        }
        return label ?? line
    }
}

extension FinishProof {
    /// One existence query for an explicitly claimed output. No search, reads
    /// or guesses from prose. Permission errors and slow volumes are unknown.
    static func missing(_ line: String) async -> Bool {
        guard line.contains("\"saved\""), let path = SkillSteps.object(line)?["saved"] as? String,
              path.hasPrefix("/"), !path.hasPrefix("//"), !path.hasPrefix("/Volumes/"),
              !path.hasPrefix("/Network/"), !path.contains("\0"), !path.split(separator: "/").contains("..") else { return false }
        let result = AsyncStream<Bool> { result in
            DispatchQueue.global().async {
                result.yield(access(path, F_OK) != 0 && errno == ENOENT)
                result.finish()
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + 0.02) { result.finish() }
        }
        for await missing in result { return missing }
        return false
    }
}

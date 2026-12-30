import AVFoundation
import Foundation
import Speech
import os

/// One update from on-device speech recognition.
struct MacHeard: Sendable, Equatable {
    let text: String
    let final: Bool
    /// Owner paused briefly and may be finished, so the planner can warm up early.
    var pause = false
}

/// Injectable microphone + on-device speech recognizer interface so tests need no hardware.
protocol MacEarsListening: AnyObject, Sendable {
    var muted: Bool { get set }
    var lastLoud: Double { get }
    var onLevel: (@Sendable (Double) -> Void)? { get set }
    func prewarm() async
    func open() async throws -> AsyncThrowingStream<MacHeard, Error>
    func expect(_ names: [String])
    func pushReference(_ samples: [Float], sampleRate: Double)
    func clearReference()
    func close()
}

/// Semantic endpointing ported from LocalEars: decides when an utterance is complete
/// using both acoustic silence and phrase completeness.
struct MacEarsEnd: Sendable {
    enum Completeness: Equatable, Sendable {
        case immediateCommand
        case shortCommand
        case complete
        case neutral
        case incomplete
    }

    private var since = 0.0, held = false, grace = 0.6
    /// The second, better version of these words is there and sounds whole, so less silence will do.
    var sure = false
    private var began: Double?

    mutating func begin(at now: Double) { since = now; began = nil; held = false; grace = 0.6 }
    mutating func nothing(at now: Double) { since = now; began = nil; held = false; grace = 0 }
    mutating func hold() { held = true }

    static func classify(_ text: String) -> Completeness {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .neutral }
        if hanging(trimmed) { return .incomplete }
        let words = trimmed.lowercased().filter { $0 != "'" && $0 != "’" }
            .split { !$0.isLetter && !$0.isNumber }.map(String.init)
        guard !words.isEmpty else { return .neutral }

        var core = words
        while let first = core.first, core.count > 1,
              ["kestrel", "hey", "ok", "okay", "please", "now", "just", "um", "uh"].contains(first) {
            core.removeFirst()
        }
        while let last = core.last, core.count > 1,
              ["please", "now", "kestrel", "thanks"].contains(last) {
            core.removeLast()
        }
        let joined = core.joined(separator: " ")
        if PhoneMove.scrollCommand(joined) != nil ||
            ["another page", "one more page", "scroll again", "scroll another page", "a little more", "scroll a little more"].contains(joined) {
            return .immediateCommand
        }

        if ["stop", "stop it", "stop that", "cancel", "cancel it", "never mind", "nevermind", "forget it",
            "wait", "wait a second", "wait a sec", "hold on", "hang on", "pause", "pause it",
            "continue", "go on", "carry on", "keep going", "resume", "go ahead", "unpause",
            "scroll down", "scroll up", "close tab", "new tab", "go back"].contains(joined) {
            return .immediateCommand
        }
        if let first = core.first {
            if ["open", "launch", "click", "press", "select", "close"].contains(first), (2...3).contains(core.count) {
                return .shortCommand
            }
            if core.count >= 3 && core.count <= 5,
               (joined.hasPrefix("turn on ") || joined.hasPrefix("turn off ") ||
                joined.hasPrefix("switch on ") || joined.hasPrefix("switch off ") ||
                joined.hasPrefix("enable ") || joined.hasPrefix("disable ")) {
                return .shortCommand
            }
        }
        if trimmed.hasSuffix("?") || trimmed.hasSuffix(".") || trimmed.hasSuffix("!") {
            return words.count >= 2 ? .complete : .neutral
        }
        if words.count >= 4 { return .complete }
        return .neutral
    }

    private func thresholds(for text: String) -> (quietGap: Double, settleGap: Double, writtenGap: Double, pauseQuiet: Double, pauseWritten: Double) {
        if held {
            return (quietGap: 1.05, settleGap: 0.14, writtenGap: 1.8, pauseQuiet: 0.25, pauseWritten: 0.45)
        }
        switch Self.classify(text) {
        case .immediateCommand:
            return (quietGap: 0.16, settleGap: 0.07, writtenGap: 0.55, pauseQuiet: 0.08, pauseWritten: 0.16)
        case .shortCommand:
            return (quietGap: sure ? 0.40 : 0.50, settleGap: 0.07, writtenGap: 0.75, pauseQuiet: 0.08, pauseWritten: 0.16)
        case .complete:
            return (quietGap: sure ? 0.42 : 0.55, settleGap: 0.10, writtenGap: 0.75, pauseQuiet: 0.10, pauseWritten: 0.20)
        case .neutral:
            return (quietGap: 0.45, settleGap: 0.14, writtenGap: 1.05, pauseQuiet: 0.12, pauseWritten: 0.25)
        case .incomplete:
            return (quietGap: 0.90, settleGap: 0.16, writtenGap: 1.65, pauseQuiet: 0.30, pauseWritten: 0.55)
        }
    }

    mutating func ends(quiet: Double, written: Double = 0, now: Double, text: String = "") -> Bool {
        let t = thresholds(for: text)
        let hasText = !text.isEmpty
        if written > since, (hasText || written > since + grace), now - written >= t.writtenGap { return true }
        if quiet <= since, !held { return false }
        if quiet > since, began == nil { began = quiet }
        let settled = written <= since || now - written >= t.settleGap
        return (now - quiet >= t.quietGap && settled) || now - (began ?? now) >= 20
    }

    func pausing(quiet: Double, written: Double, now: Double, text: String = "") -> Bool {
        guard !held else { return false }
        let t = thresholds(for: text)
        if quiet > since, now - quiet >= t.pauseQuiet, written <= since || now - written >= 0.06 { return true }
        return written > since && (!text.isEmpty || written > since + grace) && now - written >= t.pauseWritten
    }

    func nextWakeDelay(quiet: Double, written: Double, now: Double, text: String = "", hinted: Bool = false) -> Double? {
        let t = thresholds(for: text)
        var earliest: Double?
        func consider(_ target: Double) {
            let rem = max(0.005, target - now)
            earliest = earliest.map { min($0, rem) } ?? rem
        }
        if written > since && (!text.isEmpty || written > since + grace) {
            consider(written + t.writtenGap)
            if !held && !hinted { consider(written + t.pauseWritten) }
        }
        if quiet > since || held {
            let quietTarget = max(quiet + t.quietGap, written > since ? written + t.settleGap : 0)
            consider(quietTarget)
            if let began { consider(began + 20) }
            if !held && !hinted && quiet > since {
                let hintTarget = max(quiet + t.pauseQuiet, written > since ? written + 0.06 : 0)
                consider(hintTarget)
            }
        }
        return earliest
    }

    static func hanging(_ text: String) -> Bool {
        let words = text.lowercased().split { !$0.isLetter }.map(String.init)
        let last = words.last ?? "", before = words.dropLast().last ?? ""
        if last == "on" { return !["it", "this", "that", "them", "i", "am", "is", "hold", "hang", "go", "carry"].contains(before) }
        if last == "off" { return words.count <= 2 && ["turn", "switch"].contains(before) }
        if last == "me" { return ["tell", "show", "remind", "send", "give"].contains(before) }
        if words.count == 1 && ["open", "tap", "click", "press", "select", "turn", "set", "switch", "search", "find", "text", "call", "send", "add", "remind", "change", "enable", "disable", "go", "show", "tell"].contains(last) {
            return true
        }
        if ["open", "tap", "click", "set", "search", "find", "text", "call", "send", "add", "remind", "change", "enable", "disable"].contains(last) {
            return true
        }
        return ["and", "then", "the", "a", "an", "to", "in", "on", "my", "with", "for", "of", "or", "um", "uh", "into", "from", "at", "about"].contains(last)
    }
}

/// On-device Mac speech recognition: AVAudioEngine microphone (or audio file source for tests)
/// -> AEC + VoiceActivityGate -> SpeechAnalyzer/SpeechTranscriber (with on-device SFSpeechRecognizer fallback)
/// -> MacEarsEnd semantic endpointing. Sound never leaves the Mac.
final class MacEars: MacEarsListening, @unchecked Sendable {
    enum Failure: LocalizedError {
        case micDenied
        case speechDenied
        case speechUnavailable
        case audioStartFailed

        var errorDescription: String? {
            switch self {
            case .micDenied: "Microphone access is turned off. Allow Kestrel in System Settings, Privacy & Security, Microphone."
            case .speechDenied: "Speech recognition access is turned off. Allow Kestrel in System Settings, Privacy & Security, Speech Recognition."
            case .speechUnavailable: "On-device speech recognition isn’t available for your language on this Mac."
            case .audioStartFailed: "Couldn’t start the microphone on this Mac."
            }
        }
    }

    private enum Backend {
        case analyzer(SpeechAnalyzer, AsyncStream<AnalyzerInput>.Continuation, AVAudioFormat, AVAudioConverter?, Bool)
        case sfRecognizer(SFSpeechRecognizer, SFSpeechAudioBufferRecognitionRequest, SFSpeechRecognitionTask, AVAudioFormat)
    }

    private enum ModuleKind: Sendable {
        case dictation(Locale)
        case speech(Locale)
        func make() -> any SpeechModule {
            switch self {
            case .dictation(let locale):
                DictationTranscriber(locale: locale, contentHints: [.shortForm, .farField], transcriptionOptions: [], reportingOptions: [.volatileResults, .frequentFinalization], attributeOptions: [])
            case .speech(let locale):
                SpeechTranscriber(locale: locale, transcriptionOptions: [], reportingOptions: [.volatileResults, .fastResults], attributeOptions: [])
            }
        }
    }

    /// Prevents audio configuration change notifications (especially VPIO aggregate-device churn)
    /// from trapping `MacEars` in an infinite restart loop.
    struct ConfigChangeGuard: Sendable {
        enum Action: Equatable, Sendable {
            case ignore
            case restartInPlace
            case fallbackWithoutVoiceProcessing
            case giveUp
        }

        private let windowSeconds: Double
        private let maxRestartsInWindow: Int
        private var recentRestarts = [Double]()

        init(windowSeconds: Double = 4.0, maxRestartsInWindow: Int = 3) {
            self.windowSeconds = windowSeconds
            self.maxRestartsInWindow = max(1, maxRestartsInWindow)
        }

        mutating func reset() { recentRestarts.removeAll(keepingCapacity: true) }

        mutating func decide(
            at now: Double,
            engineRunning: Bool,
            formatChanged: Bool,
            voiceProcessing: Bool
        ) -> Action {
            if engineRunning && !formatChanged { return .ignore }
            recentRestarts.removeAll { now - $0 > windowSeconds }
            if recentRestarts.count >= maxRestartsInWindow {
                recentRestarts.removeAll(keepingCapacity: true)
                return voiceProcessing ? .fallbackWithoutVoiceProcessing : .giveUp
            }
            recentRestarts.append(now)
            return .restartInPlace
        }
    }

    private static let log = Logger(subsystem: "KestrelMac", category: "ears")
    private static let pcm16Format = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16_000, channels: 1, interleaved: true)!
    private static let cacheLock = NSLock()
    private static var cachedKind = [String: ModuleKind]()
    private static var cachedFormat = [String: AVAudioFormat]()

    private let locale: Locale
    private let preferLegacyFallback: Bool
    private let lock = NSLock()
    private let aec = EchoCanceller()
    // A click can span two 20 ms frames. Keep the pre-roll so a short reply retains its onset.
    private let vad: VoiceActivityGate

    private var backend: Backend?
    private var engine: AVAudioEngine?
    private var tapConverter: AVAudioConverter?
    private var monoScratch: AVAudioPCMBuffer?
    private var configObserver: NSObjectProtocol?
    private var restartTask: Task<Void, Never>?
    private var work = [Task<Void, Never>]()
    private var feed: AsyncThrowingStream<MacHeard, Error>.Continuation?
    private var scratch: AVAudioPCMBuffer?

    // Guarded by `lock`.
    private var isMuted = false
    private var voiceProcessingActive = false
    private var duckingLevelActive: AVAudioVoiceProcessingOtherAudioDuckingConfiguration.Level?
    private var launchingEngine = false
    private var activeInputSampleRate = 0.0
    private var activeInputChannels: UInt32 = 0
    private var configGuard = ConfigChangeGuard()
    private var micBuffersReceived = 0
    private var micConfigChangeCount = 0
    private var micRecoveryCount = 0
    private var fed = 0.0, written = 0.0, speechLoud = 0.0
    private var settled = "", moving = "", sfLatest = "", sfBaseline = ""
    private var ended = false, finishing = false
    private var settleWaiter: CheckedContinuation<Void, Never>?
    private var endpointWaiter: CheckedContinuation<Void, Never>?
    private var endpointPending = false
    private var levelHandler: (@Sendable (Double) -> Void)?
    private var lastLevelSent = 0.0
    private var smoothLevel = 0.0
    private var ambientRMS = 0.0
    private var ambientFrames = 0
    private var pendingPCM = [Int16]()
    private var voiced = 0
    private var contextualNames = [String]()
    private var repair = NameRepair([])
    private let second: SecondHearing
    private func named(_ text: String) -> String { lock.withLock { repair }.fix(text) }
    // Only touched by the endpoint task.
    private var held = false, hinted = ""

    /// Exposed for diagnostics/tests: whether hardware voice processing succeeded on the mic input.
    var usingVoiceProcessing: Bool { lock.withLock { voiceProcessingActive } }
    var voiceProcessingDuckingLevel: AVAudioVoiceProcessingOtherAudioDuckingConfiguration.Level? {
        lock.withLock { duckingLevelActive }
    }
    var micDiagnostics: (sampleRate: Double, channels: UInt32, buffers: Int, configChanges: Int, recoveries: Int) {
        lock.withLock {
            (sampleRate: activeInputSampleRate, channels: activeInputChannels, buffers: micBuffersReceived, configChanges: micConfigChangeCount, recoveries: micRecoveryCount)
        }
    }
    var gateStats: VoiceActivityGate.Stats { vad.currentStats }

    init(locale: Locale = .current, preferLegacyFallback: Bool = false, second: SecondHearing? = nil, gate: VoiceActivityGate? = nil) {
        vad = gate ?? VoiceActivityGate(minimumOnsetFrames: 3, sense: SpeechSense())
        self.locale = locale
        self.preferLegacyFallback = preferLegacyFallback
        self.second = second ?? .apple(locale)
        self.second.onReady = { [weak self] in self?.signalEndpoint() }
    }

    var muted: Bool {
        get { lock.withLock { isMuted } }
        set {
            let cb: (@Sendable (Double) -> Void)? = lock.withLock {
                isMuted = newValue
                if newValue { pendingPCM.removeAll(keepingCapacity: true); smoothLevel = 0 }
                return newValue ? levelHandler : nil
            }
            cb?(0)
        }
    }

    var lastLoud: Double { lock.withLock { speechLoud } }

    var onLevel: (@Sendable (Double) -> Void)? {
        get { lock.withLock { levelHandler } }
        set { lock.withLock { levelHandler = newValue } }
    }

    func prewarm() async {
        guard !preferLegacyFallback else { return }
        _ = try? await Self.prepareModule(locale)
    }

    func expect(_ names: [String]) {
        let repair = NameRepair(["Kestrel", "Wi-Fi", "AirDrop", "Do Not Disturb"] + names)
        // Apple takes a hundred at most.
        let names = Array(names.prefix(100))
        lock.withLock { contextualNames = names; self.repair = repair }
        let current = lock.withLock { backend }
        switch current {
        case .analyzer(let analyzer, _, _, _, _):
            let context = AnalysisContext()
            context.contextualStrings[.general] = names
            Task { try? await analyzer.setContext(context) }
        case .sfRecognizer(_, let req, _, _):
            req.contextualStrings = names
        case nil:
            break
        }
    }

    func pushReference(_ samples: [Float], sampleRate: Double) {
        if samples.isEmpty || sampleRate <= 0 { aec.clearReference() }
        else { aec.pushReference(samples, sampleRate: sampleRate) }
    }

    func clearReference() {
        aec.clearReference()
    }

    /// Opens live microphone capture into on-device speech recognition.
    func open() async throws -> AsyncThrowingStream<MacHeard, Error> {
        try await requestMicPermission()
        let stream = try await openPipeline()
        do {
            try startAudioEngine()
        } catch {
            close()
            throw Failure.audioStartFailed
        }
        return stream
    }

    /// Opens the recognition pipeline without touching the live microphone, ready for
    /// audio files via `feed(audioFile:realtime:)` or raw 16 kHz PCM via `pushPCM16(_:)`.
    func openWithoutMicrophone() async throws -> AsyncThrowingStream<MacHeard, Error> {
        try await openPipeline()
    }

    /// Feeds an audio file (e.g. produced by `say -o`) through the exact same VAD + ASR + endpointing
    /// pipeline used for live speech. Prepends brief silence so the VAD calibrates its noise floor,
    /// and appends trailing silence so the final sentence finalizes cleanly.
    func feed(
        audioFile url: URL,
        realtime: Bool = true,
        leadingSilenceSeconds: Double = 0.5,
        trailingSilenceSeconds: Double = 2.0
    ) async throws {
        let samples = try Self.loadPCM16(url: url)
        let lead = [Int16](repeating: 0, count: Int(leadingSilenceSeconds * 16_000))
        let tail = [Int16](repeating: 0, count: Int(trailingSilenceSeconds * 16_000))
        let all = lead + samples + tail
        let chunkFrames = 320 // 20 ms at 16 kHz
        let start = ProcessInfo.processInfo.systemUptime
        var frameOffset = 0
        while frameOffset < all.count, !Task.isCancelled, !lock.withLock({ ended }) {
            let end = min(all.count, frameOffset + chunkFrames)
            let slice = Array(all[frameOffset..<end])
            let data = slice.withUnsafeBufferPointer { Data(buffer: $0) }
            if realtime {
                let target = start + Double(frameOffset) / 16_000.0
                let wait = target - ProcessInfo.processInfo.systemUptime
                if wait > 0.002 { try? await Task.sleep(for: .seconds(wait)) }
            }
            hear(data)
            frameOffset = end
        }
    }

    /// Directly pushes 16 kHz mono Int16 PCM data (20 ms chunks recommended) into the pipeline.
    func pushPCM16(_ data: Data) {
        hear(data)
    }

    func close() {
        let (settle, endpoint, observer, oldBackend, oldEngine, oldRestart, tasks, oldFeed): (
            CheckedContinuation<Void, Never>?,
            CheckedContinuation<Void, Never>?,
            NSObjectProtocol?,
            Backend?,
            AVAudioEngine?,
            Task<Void, Never>?,
            [Task<Void, Never>],
            AsyncThrowingStream<MacHeard, Error>.Continuation?
        ) = lock.withLock {
            ended = true
            let result = (settleWaiter, endpointWaiter, configObserver, backend, engine, restartTask, work, feed)
            settleWaiter = nil
            endpointWaiter = nil
            configObserver = nil
            backend = nil
            engine = nil
            restartTask = nil
            work = []
            feed = nil
            pendingPCM.removeAll()
            return result
        }
        settle?.resume()
        endpoint?.resume()
        oldRestart?.cancel()
        if let observer { NotificationCenter.default.removeObserver(observer) }
        if let oldEngine {
            oldEngine.inputNode.removeTap(onBus: 0)
            oldEngine.stop()
        }
        aec.clearReference()
        vad.reset()
        tasks.forEach { $0.cancel() }
        switch oldBackend {
        case .analyzer(let analyzer, let input, _, _, _):
            input.finish()
            Task { await analyzer.cancelAndFinishNow() }
        case .sfRecognizer(_, let req, let task, _):
            req.endAudio()
            task.cancel()
        case nil:
            break
        }
        oldFeed?.finish()
    }

    // MARK: Pipeline setup

    private func openPipeline() async throws -> AsyncThrowingStream<MacHeard, Error> {
        lock.withLock {
            ended = false
            finishing = false
            fed = 0
            written = 0
            speechLoud = 0
            settled = ""
            moving = ""
            sfLatest = ""
            sfBaseline = ""
            pendingPCM.removeAll(keepingCapacity: true)
            voiced = 0
            smoothLevel = 0
            ambientRMS = 0
            ambientFrames = 0
            endpointPending = false
            micBuffersReceived = 0
            micConfigChangeCount = 0
            micRecoveryCount = 0
            configGuard.reset()
        }
        held = false
        hinted = ""
        second.forget()
        vad.reset()

        let (words, feed) = AsyncThrowingStream<MacHeard, Error>.makeStream()
        lock.withLock { self.feed = feed }

        var opened = false
        if !preferLegacyFallback {
            do {
                try await startSpeechAnalyzer(feed: feed)
                opened = true
            } catch {
                Self.log.notice("SpeechAnalyzer unavailable, falling back to on-device SFSpeechRecognizer")
            }
        }
        if !opened {
            try await startSFSpeechFallback(feed: feed)
        }

        let endpointTask = Task { [weak self] in
            var end = MacEarsEnd()
            end.begin(at: ProcessInfo.processInfo.systemUptime)
            while !Task.isCancelled {
                guard let self else { return }
                let now = ProcessInfo.processInfo.systemUptime
                let isHeld = self.held
                let (written, loud, currentText, isEnded): (Double, Double, String, Bool) = self.lock.withLock {
                    let combined = (self.settled + self.moving).trimmingCharacters(in: .whitespacesAndNewlines)
                    return (self.written, self.speechLoud, combined, self.ended)
                }
                if isEnded { return }
                end.sure = if case .ready(let text) = self.second.state { !MacEarsEnd.hanging(text) } else { false }
                if end.ends(quiet: loud, written: written, now: now, text: currentText) {
                    async let better = self.second(for: currentText)
                    let first = await self.finalizeUtterance()
                    let whole = await better
                    let noise = whole == nil && self.second.empty && Self.rehears(first) && SecondHearing.doubtful(first)
                    let text = noise ? "" : whole.map { self.lock.withLock { self.repair }.merge($0, with: first) } ?? first
                    if text.isEmpty {
                        self.second.handedOver()
                        self.lock.withLock { self.settled = ""; self.moving = "" }
                        self.hinted = ""
                        end.nothing(at: now)
                    } else if MacEarsEnd.hanging(text), !isHeld {
                        self.held = true
                        end.hold()
                    } else {
                        self.hand(over: text)
                        end.begin(at: ProcessInfo.processInfo.systemUptime)
                    }
                    continue
                }
                var waits = false
                if !isHeld, !currentText.isEmpty, end.pausing(quiet: loud, written: written, now: now, text: currentText), !MacEarsEnd.hanging(currentText) {
                    if Self.rehears(currentText) { self.second.begin() }
                    let best: String?
                    switch self.second.state {
                    case .ready(let text) where SecondHearing.fits(text, currentText): best = self.lock.withLock { self.repair }.merge(text, with: currentText)
                    // Planning starts from these words, so the better ones are worth a moment.
                    case .running where Self.rehears(currentText): best = nil; waits = true
                    default: best = currentText
                    }
                    if let best, best != self.hinted {
                        self.hinted = best
                        feed.yield(MacHeard(text: self.named(best), final: false, pause: true))
                    }
                }
                let delay = end.nextWakeDelay(
                    quiet: loud,
                    written: written,
                    now: now,
                    text: currentText,
                    hinted: waits || !self.hinted.isEmpty
                )
                await self.waitEndpointEvent(timeout: delay)
            }
        }
        lock.withLock { work.append(endpointTask) }
        return words
    }

    private static func prepareModule(_ locale: Locale) async throws -> any SpeechModule {
        let key = locale.identifier
        if let kind = cacheLock.withLock({ cachedKind[key] }) { return kind.make() }
        if let known = await DictationTranscriber.supportedLocale(equivalentTo: locale) {
            let kind = ModuleKind.dictation(known)
            let module = kind.make()
            if (try? await install([module])) != nil {
                cacheLock.withLock { cachedKind[key] = kind }
                return module
            }
        }
        guard SpeechTranscriber.isAvailable, let known = await SpeechTranscriber.supportedLocale(equivalentTo: locale) else {
            throw Failure.speechUnavailable
        }
        let kind = ModuleKind.speech(known)
        let module = kind.make()
        try await install([module])
        cacheLock.withLock { cachedKind[key] = kind }
        return module
    }

    private static func install(_ modules: [any SpeechModule]) async throws {
        if let request = try await AssetInventory.assetInstallationRequest(supporting: modules) {
            try await request.downloadAndInstall()
        }
    }

    private func startSpeechAnalyzer(feed: AsyncThrowingStream<MacHeard, Error>.Continuation) async throws {
        let module = try await Self.prepareModule(locale)
        let key = locale.identifier
        let format: AVAudioFormat
        if let cached = Self.cacheLock.withLock({ Self.cachedFormat[key] }) {
            format = cached
        } else {
            guard let resolved = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [module], considering: Self.pcm16Format) else {
                throw Failure.speechUnavailable
            }
            Self.cacheLock.withLock { Self.cachedFormat[key] = resolved }
            format = resolved
        }

        let analyzer = SpeechAnalyzer(modules: [module], options: .init(priority: .userInitiated, modelRetention: .processLifetime))
        try await analyzer.prepareToAnalyze(in: format)

        let (sound, input) = AsyncStream<AnalyzerInput>.makeStream(bufferingPolicy: .bufferingNewest(500))
        let converter: AVAudioConverter?
        let fastFloat32: Bool
        if format == Self.pcm16Format {
            converter = nil
            fastFloat32 = false
        } else if format.sampleRate == 16_000, format.channelCount == 1, format.commonFormat == .pcmFormatFloat32 {
            converter = nil
            fastFloat32 = true
        } else {
            let conv = AVAudioConverter(from: Self.pcm16Format, to: format)
            conv?.primeMethod = .none
            converter = conv
            fastFloat32 = false
        }

        lock.withLock {
            backend = .analyzer(analyzer, input, format, converter, fastFloat32)
        }
        let names = lock.withLock { contextualNames }
        if !names.isEmpty {
            let context = AnalysisContext()
            context.contextualStrings[.general] = names
            try? await analyzer.setContext(context)
        }

        if let m = module as? SpeechTranscriber { follow(m.results) { ($0.text, $0.isFinal) } }
        if let m = module as? DictationTranscriber { follow(m.results) { ($0.text, $0.isFinal) } }
        try await analyzer.start(inputSequence: sound)
        Self.log.info("speech backend: SpeechAnalyzer")
    }

    private func startSFSpeechFallback(feed: AsyncThrowingStream<MacHeard, Error>.Continuation) async throws {
        let status = SFSpeechRecognizer.authorizationStatus()
        if status == .notDetermined {
            // Requesting TCC speech auth without Info.plist usage text aborts CLI tools.
            guard Bundle.main.object(forInfoDictionaryKey: "NSSpeechRecognitionUsageDescription") != nil else {
                throw Failure.speechDenied
            }
            let granted = await withCheckedContinuation { (cont: CheckedContinuation<SFSpeechRecognizerAuthorizationStatus, Never>) in
                SFSpeechRecognizer.requestAuthorization { cont.resume(returning: $0) }
            }
            guard granted == .authorized else { throw Failure.speechDenied }
        } else if status != .authorized {
            throw Failure.speechDenied
        }
        guard let recognizer = SFSpeechRecognizer(locale: locale) ?? SFSpeechRecognizer(locale: Locale(identifier: "en-US")),
              recognizer.isAvailable, recognizer.supportsOnDeviceRecognition else {
            throw Failure.speechUnavailable
        }
        try startSFTask(recognizer: recognizer)
        Self.log.info("speech backend: SFSpeechRecognizer (on-device)")
    }

    private func startSFTask(recognizer: SFSpeechRecognizer) throws {
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.requiresOnDeviceRecognition = true
        request.shouldReportPartialResults = true
        request.addsPunctuation = true
        let names = lock.withLock { contextualNames }
        if !names.isEmpty { request.contextualStrings = names }
        let sfFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false)!
        let task = recognizer.recognitionTask(with: request) { [weak self] result, error in
            guard let self else { return }
            if let result {
                let full = result.bestTranscription.formattedString
                self.takeSF(full, isFinal: result.isFinal)
            }
            if let error {
                let isEnded = self.lock.withLock { self.ended }
                if !isEnded {
                    Self.log.notice("SFSpeechRecognizer task ended: \(error.localizedDescription, privacy: .public)")
                }
            }
        }
        lock.withLock {
            backend = .sfRecognizer(recognizer, request, task, sfFormat)
            sfLatest = ""
            sfBaseline = ""
        }
    }

    private func follow<S: AsyncSequence & Sendable>(_ results: S, _ read: @escaping @Sendable (S.Element) -> (AttributedString, Bool)) {
        let task = Task { [weak self] in
            do {
                for try await result in results {
                    let (text, final) = read(result)
                    self?.takeAnalyzer(String(text.characters), final: final)
                }
            } catch {
                if !Task.isCancelled {
                    let f = self?.lock.withLock { self?.feed }
                    f?.finish(throwing: error)
                }
            }
        }
        lock.withLock { work.append(task) }
    }

    private func takeAnalyzer(_ text: String, final: Bool) {
        let (whole, waiter, currentFeed): (String?, CheckedContinuation<Void, Never>?, AsyncThrowingStream<MacHeard, Error>.Continuation?) = lock.withLock {
            guard !ended else { return (nil, nil, nil) }
            let clean = settled.isEmpty ? String(text.drop { !$0.isLetter && !$0.isNumber }) : text
            let now = ProcessInfo.processInfo.systemUptime
            if !clean.isEmpty { written = now }
            if final {
                settled += clean
                moving = ""
            } else {
                moving = clean
            }
            let waiter = final ? settleWaiter : nil
            if final { settleWaiter = nil }
            return ((settled + moving).trimmingCharacters(in: .whitespacesAndNewlines), waiter, feed)
        }
        waiter?.resume()
        signalEndpoint()
        if let whole, !whole.isEmpty { currentFeed?.yield(MacHeard(text: named(whole), final: false)) }
    }

    private func takeSF(_ full: String, isFinal: Bool) {
        let (whole, waiter, currentFeed): (String?, CheckedContinuation<Void, Never>?, AsyncThrowingStream<MacHeard, Error>.Continuation?) = lock.withLock {
            guard !ended else { return (nil, nil, nil) }
            sfLatest = full
            let delta: String
            if !sfBaseline.isEmpty, full.hasPrefix(sfBaseline) {
                delta = String(full.dropFirst(sfBaseline.count)).trimmingCharacters(in: .whitespacesAndNewlines)
            } else {
                delta = full.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            let now = ProcessInfo.processInfo.systemUptime
            if !delta.isEmpty { written = now }
            moving = delta
            let waiter = isFinal ? settleWaiter : nil
            if isFinal { settleWaiter = nil }
            return ((settled + moving).trimmingCharacters(in: .whitespacesAndNewlines), waiter, feed)
        }
        waiter?.resume()
        signalEndpoint()
        if let whole, !whole.isEmpty { currentFeed?.yield(MacHeard(text: named(whole), final: false)) }
    }

    private func finalizeUtterance() async -> String {
        let current = lock.withLock { backend }
        switch current {
        case .analyzer(let analyzer, _, _, _, _):
            let time = lock.withLock { finishing = true; return fed }
            if time > 0 {
                try? await analyzer.finalize(through: CMTime(seconds: time, preferredTimescale: 16_000))
            }
            lock.withLock { finishing = false }
            await waitForSettled()
            return lock.withLock { (settled + moving).trimmingCharacters(in: .whitespacesAndNewlines) }
        case .sfRecognizer:
            return lock.withLock { (settled + moving).trimmingCharacters(in: .whitespacesAndNewlines) }
        case nil:
            return ""
        }
    }

    private func waitForSettled() async {
        guard !lock.withLock({ moving.isEmpty || ended }) else { return }
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            let resumeNow: Bool = lock.withLock {
                if moving.isEmpty || ended { return true }
                settleWaiter = cont
                return false
            }
            if resumeNow { cont.resume(); return }
            Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(25))
                let pending: CheckedContinuation<Void, Never>? = self?.lock.withLock {
                    defer { self?.settleWaiter = nil }
                    return self?.settleWaiter
                }
                pending?.resume()
            }
        }
    }

    private func hand(over text: String) {
        second.handedOver()
        held = false
        hinted = ""
        let (currentFeed, sfToRestart): (AsyncThrowingStream<MacHeard, Error>.Continuation?, SFSpeechRecognizer?) = lock.withLock {
            settled = ""
            moving = ""
            sfBaseline = sfLatest
            // SFSpeechRecognizer caps single tasks around 60s; recycle cleanly between long utterances.
            let restart: SFSpeechRecognizer?
            if case .sfRecognizer(let rec, _, _, _) = backend, sfLatest.count > 240 {
                restart = rec
            } else {
                restart = nil
            }
            return (feed, restart)
        }
        if let rec = sfToRestart {
            if case .sfRecognizer(_, let req, let task, _) = lock.withLock({ backend }) {
                req.endAudio()
                task.cancel()
            }
            try? startSFTask(recognizer: rec)
        }
        currentFeed?.yield(MacHeard(text: named(text), final: true))
    }

    // MARK: Endpoint signaling

    /// "Stop" has to work at once.
    private static func rehears(_ text: String) -> Bool { Steer.read(text) == nil && MacEarsEnd.classify(text) != .immediateCommand }
    private func second(for text: String) async -> String? {
        guard Self.rehears(text) else { second.forget(); return nil }
        return await second.finish().flatMap { SecondHearing.fits($0, text) ? $0 : nil }
    }

    private func signalEndpoint() {
        let waiter: CheckedContinuation<Void, Never>? = lock.withLock {
            if let cont = endpointWaiter {
                endpointWaiter = nil
                return cont
            }
            endpointPending = true
            return nil
        }
        waiter?.resume()
    }

    private func waitEndpointEvent(timeout: Double?) async {
        let immediate: Bool = lock.withLock {
            if ended { return true }
            if endpointPending { endpointPending = false; return true }
            return false
        }
        if immediate { return }
        var timerTask: Task<Void, Never>?
        await withTaskCancellationHandler {
            await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
                let resumeNow: Bool = lock.withLock {
                    if ended || Task.isCancelled { return true }
                    if endpointPending { endpointPending = false; return true }
                    endpointWaiter = cont
                    return false
                }
                if resumeNow { cont.resume(); return }
                if let timeout {
                    timerTask = Task { [weak self] in
                        try? await Task.sleep(for: .seconds(timeout))
                        self?.signalEndpoint()
                    }
                }
            }
        } onCancel: { [weak self] in
            self?.signalEndpoint()
        }
        timerTask?.cancel()
    }

    // MARK: Microphone capture & device changes

    private func requestMicPermission() async throws {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: return
        case .notDetermined:
            let ok = await AVCaptureDevice.requestAccess(for: .audio)
            if !ok { throw Failure.micDenied }
        case .denied, .restricted:
            throw Failure.micDenied
        @unknown default:
            throw Failure.micDenied
        }
    }

    private func startAudioEngine() throws {
        // Try hardware voice processing (echo cancellation) first; keep it only if it starts cleanly.
        do {
            try launchEngine(voiceProcessing: true)
            lock.withLock { voiceProcessingActive = true }
            Self.log.info("microphone started with voice processing")
            return
        } catch {
            Self.log.notice("voice processing unavailable, falling back to plain input")
        }
        try launchEngine(voiceProcessing: false)
        lock.withLock {
            voiceProcessingActive = false
            duckingLevelActive = nil
        }
        Self.log.info("microphone started without voice processing")
    }

    private func launchEngine(voiceProcessing: Bool) throws {
        stopAudioEngine()
        let engine = AVAudioEngine()
        let input = engine.inputNode
        lock.withLock { launchingEngine = true }
        defer { lock.withLock { launchingEngine = false } }

        var appliedDucking: AVAudioVoiceProcessingOtherAudioDuckingConfiguration.Level?
        if voiceProcessing {
            try input.setVoiceProcessingEnabled(true)
            let duckConfig = AVAudioVoiceProcessingOtherAudioDuckingConfiguration(
                enableAdvancedDucking: false,
                duckingLevel: .min
            )
            input.voiceProcessingOtherAudioDuckingConfiguration = duckConfig
            appliedDucking = input.voiceProcessingOtherAudioDuckingConfiguration.duckingLevel
        }

        let hwFormat = input.outputFormat(forBus: 0)
        guard hwFormat.sampleRate > 0, hwFormat.channelCount > 0 else {
            engine.stop()
            throw Failure.audioStartFailed
        }

        // Register before `engine.start()` so a VPIO startup configuration change is never missed.
        let observer = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange,
            object: engine,
            queue: nil
        ) { [weak self] _ in
            self?.handleDeviceChange()
        }
        lock.withLock {
            self.engine = engine
            self.configObserver = observer
            self.duckingLevelActive = appliedDucking
        }

        do {
            try attachInputTap(on: engine)
            engine.prepare()
            try engine.start()
        } catch {
            stopAudioEngine()
            throw error
        }
    }

    /// Attaches the bus-0 tap using `format: nil` (so VPIO multi-channel/rate changes never throw)
    /// and prepares a mono converter for channel 0 (the voice-processed channel).
    private func attachInputTap(on engine: AVAudioEngine) throws {
        let input = engine.inputNode
        input.removeTap(onBus: 0)
        let hwFormat = input.outputFormat(forBus: 0)
        guard hwFormat.sampleRate > 0, hwFormat.channelCount > 0 else {
            throw Failure.audioStartFailed
        }
        let monoInput = Self.monoFormat(matching: hwFormat)
        let converter = monoInput.flatMap { fmt -> AVAudioConverter? in
            if fmt == Self.pcm16Format { return nil }
            let conv = AVAudioConverter(from: fmt, to: Self.pcm16Format)
            conv?.primeMethod = .none
            return conv
        }
        lock.withLock {
            tapConverter = converter
            monoScratch = nil
            activeInputSampleRate = hwFormat.sampleRate
            activeInputChannels = hwFormat.channelCount
        }
        input.installTap(onBus: 0, bufferSize: 1024, format: nil) { [weak self] buffer, _ in
            self?.ingestMicrophone(buffer)
        }
    }

    private func stopAudioEngine() {
        let (oldEngine, oldObserver): (AVAudioEngine?, NSObjectProtocol?) = lock.withLock {
            defer {
                engine = nil
                configObserver = nil
                tapConverter = nil
                monoScratch = nil
            }
            return (engine, configObserver)
        }
        if let oldObserver { NotificationCenter.default.removeObserver(oldObserver) }
        if let oldEngine {
            oldEngine.inputNode.removeTap(onBus: 0)
            oldEngine.stop()
        }
    }

    /// Rebuilds or resumes the input engine when AirPods connect/disconnect, VPIO switches
    /// aggregate devices on startup, or the default input changes, without entering a restart loop.
    private func handleDeviceChange() {
        let shouldHandle: Bool = lock.withLock {
            micConfigChangeCount += 1
            return !ended && backend != nil && !launchingEngine
        }
        guard shouldHandle else { return }
        Self.log.info("audio configuration changed; scheduling microphone recovery")
        let task = Task { [weak self] in
            // Let CoreAudio settle on the new device/VPIO aggregate route before resuming.
            try? await Task.sleep(for: .milliseconds(160))
            guard let self, !Task.isCancelled, !self.lock.withLock({ self.ended }) else { return }
            await self.recoverAfterConfigChange()
        }
        lock.withLock {
            restartTask?.cancel()
            restartTask = task
        }
    }

    private func recoverAfterConfigChange() async {
        let (currentEngine, vpActive, prevSR, prevCh): (AVAudioEngine?, Bool, Double, UInt32) = lock.withLock {
            (engine, voiceProcessingActive, activeInputSampleRate, activeInputChannels)
        }
        let running = currentEngine?.isRunning ?? false
        let hwFormat = currentEngine?.inputNode.outputFormat(forBus: 0)
        let formatChanged = hwFormat == nil
            || hwFormat!.sampleRate != prevSR
            || hwFormat!.channelCount != prevCh
        let now = ProcessInfo.processInfo.systemUptime
        let action: ConfigChangeGuard.Action = lock.withLock {
            configGuard.decide(at: now, engineRunning: running, formatChanged: formatChanged, voiceProcessing: vpActive)
        }

        switch action {
        case .ignore:
            return
        case .restartInPlace:
            lock.withLock { micRecoveryCount += 1 }
            // Prefer resuming the SAME AVAudioEngine in-place so VPIO doesn't tear down & recreate
            // its aggregate device (which would trigger another configuration change).
            if let currentEngine {
                let restartedInPlace: Bool = {
                    lock.withLock { launchingEngine = true }
                    defer { lock.withLock { launchingEngine = false } }
                    do {
                        try attachInputTap(on: currentEngine)
                        currentEngine.prepare()
                        try currentEngine.start()
                        return true
                    } catch {
                        return false
                    }
                }()
                if restartedInPlace {
                    Self.log.info("microphone recovered in-place after configuration change")
                    return
                }
            }
            // Fall back to a fresh engine if in-place restart failed (e.g. Bluetooth route switch).
            do {
                try startAudioEngine()
            } catch {
                try? await Task.sleep(for: .milliseconds(500))
                guard !Task.isCancelled, !lock.withLock({ ended }) else { return }
                do {
                    try startAudioEngine()
                } catch {
                    let f = lock.withLock { feed }
                    f?.finish(throwing: Failure.audioStartFailed)
                }
            }
        case .fallbackWithoutVoiceProcessing:
            Self.log.notice("repeated configuration changes with voice processing; falling back to plain input")
            lock.withLock { micRecoveryCount += 1 }
            do {
                try launchEngine(voiceProcessing: false)
                lock.withLock {
                    voiceProcessingActive = false
                    duckingLevelActive = nil
                }
            } catch {
                let f = lock.withLock { feed }
                f?.finish(throwing: Failure.audioStartFailed)
            }
        case .giveUp:
            Self.log.error("stopping microphone recovery after repeated configuration changes")
            let f = lock.withLock { feed }
            f?.finish(throwing: Failure.audioStartFailed)
        }
    }

    /// Returns a 1-channel format matching `format`'s sample rate and common format.
    static func monoFormat(matching format: AVAudioFormat) -> AVAudioFormat? {
        guard format.sampleRate > 0 else { return nil }
        if format.channelCount == 1 { return format }
        return AVAudioFormat(
            commonFormat: format.commonFormat,
            sampleRate: format.sampleRate,
            channels: 1,
            interleaved: false
        )
    }

    /// Extracts channel 0 (the voice-processed channel) from multi-channel macOS VPIO buffers
    /// (which often report 5–9 `DiscreteInOrder` channels that `AVAudioConverter` converts to silence).
    static func extractProcessedMono(from buffer: AVAudioPCMBuffer, scratch: inout AVAudioPCMBuffer?) -> AVAudioPCMBuffer? {
        let frames = buffer.frameLength
        guard frames > 0 else { return nil }
        if buffer.format.channelCount == 1 { return buffer }
        guard let monoFmt = monoFormat(matching: buffer.format) else { return nil }
        let out: AVAudioPCMBuffer
        if let existing = scratch, existing.format == monoFmt, existing.frameCapacity >= frames {
            out = existing
        } else {
            guard let fresh = AVAudioPCMBuffer(pcmFormat: monoFmt, frameCapacity: frames) else { return nil }
            scratch = fresh
            out = fresh
        }
        out.frameLength = frames
        let n = Int(frames)
        let channels = Int(buffer.format.channelCount)
        if !buffer.format.isInterleaved {
            if let src = buffer.floatChannelData?[0], let dst = out.floatChannelData?[0] {
                memcpy(dst, src, n * MemoryLayout<Float>.size)
                return out
            }
            if let src = buffer.int16ChannelData?[0], let dst = out.int16ChannelData?[0] {
                memcpy(dst, src, n * MemoryLayout<Int16>.size)
                return out
            }
            if let src = buffer.int32ChannelData?[0], let dst = out.int32ChannelData?[0] {
                memcpy(dst, src, n * MemoryLayout<Int32>.size)
                return out
            }
        } else {
            if let src = buffer.floatChannelData?[0], let dst = out.floatChannelData?[0] {
                for i in 0..<n { dst[i] = src[i * channels] }
                return out
            }
            if let src = buffer.int16ChannelData?[0], let dst = out.int16ChannelData?[0] {
                for i in 0..<n { dst[i] = src[i * channels] }
                return out
            }
        }
        return nil
    }

    /// Converts an incoming tap buffer (mono or multi-channel VPIO) into 16 kHz mono Int16.
    static func convertToPCM16(
        _ buffer: AVAudioPCMBuffer,
        converter: inout AVAudioConverter?,
        monoScratch: inout AVAudioPCMBuffer?
    ) -> AVAudioPCMBuffer? {
        guard let mono = extractProcessedMono(from: buffer, scratch: &monoScratch) else { return nil }
        if mono.format == Self.pcm16Format { return mono }
        if converter == nil || converter?.inputFormat != mono.format {
            let fresh = AVAudioConverter(from: mono.format, to: Self.pcm16Format)
            fresh?.primeMethod = .none
            converter = fresh
        }
        guard let conv = converter else { return nil }
        let ratio = 16_000.0 / mono.format.sampleRate
        let capacity = AVAudioFrameCount(Double(mono.frameLength) * ratio) + 32
        guard let out = AVAudioPCMBuffer(pcmFormat: Self.pcm16Format, frameCapacity: capacity) else { return nil }
        var supplied = false
        conv.convert(to: out, error: nil) { _, status in
            if supplied { status.pointee = .noDataNow; return nil }
            supplied = true
            status.pointee = .haveData
            return mono
        }
        return out.frameLength > 0 ? out : nil
    }

    /// Converts incoming microphone buffers to 16 kHz mono Int16 20 ms chunks and feeds the pipeline.
    private func ingestMicrophone(_ buffer: AVAudioPCMBuffer) {
        guard buffer.frameLength > 0 else { return }
        let skip: Bool = lock.withLock {
            micBuffersReceived += 1
            return isMuted || ended
        }
        if skip { return }

        let pcm16Buffer: AVAudioPCMBuffer? = lock.withLock {
            Self.convertToPCM16(buffer, converter: &tapConverter, monoScratch: &monoScratch)
        }
        guard let pcm16Buffer, let samples = pcm16Buffer.int16ChannelData?[0] else { return }
        let count = Int(pcm16Buffer.frameLength)
        let chunks: [Data] = lock.withLock {
            pendingPCM.append(contentsOf: UnsafeBufferPointer(start: samples, count: count))
            var ready = [Data]()
            while pendingPCM.count >= 320 {
                let slice = Array(pendingPCM.prefix(320))
                pendingPCM.removeFirst(320)
                ready.append(slice.withUnsafeBufferPointer { Data(buffer: $0) })
            }
            return ready
        }
        for chunk in chunks { hear(chunk) }
    }

    // MARK: AEC + VAD + Backend feed

    private func hear(_ sound: Data) {
        let sampleCount = sound.count / 2
        guard sampleCount > 0 else { return }
        let (isEnded, mutedNow): (Bool, Bool) = lock.withLock { (ended, isMuted) }
        guard !isEnded, !mutedNow else { return }
        let now = ProcessInfo.processInfo.systemUptime

        // Compute normalized loudness (0...1), mean abs, and peak in one pass.
        var sumSq: Double = 0
        var absSum: Int64 = 0
        var peak: Int32 = 0
        sound.withUnsafeBytes { raw in
            guard let src = raw.baseAddress?.assumingMemoryBound(to: Int16.self) else { return }
            for i in 0..<sampleCount {
                let s = Int32(Int16(littleEndian: src[i]))
                let mag = s < 0 ? -s : s
                absSum += Int64(mag)
                if mag > peak { peak = mag }
                let v = Double(s) / 32_768.0
                sumSq += v * v
            }
        }
        let rms = sqrt(sumSq / Double(sampleCount))
        let meanAbs = Double(absSum) / Double(sampleCount)
        let crest = Double(peak) / max(1.0, meanAbs)
        let scaled = min(1.0, max(0.0, (rms - 0.004) * 5.5))
        let (levelToEmit, handler, currentAmbient): (Double, (@Sendable (Double) -> Void)?, Double) = lock.withLock {
            smoothLevel = scaled > smoothLevel ? smoothLevel * 0.4 + scaled * 0.6 : smoothLevel * 0.78 + scaled * 0.22
            // Track steady background/media floor (fast downward, very slow upward toward lower envelope).
            if ambientFrames < 15 {
                ambientFrames += 1
                ambientRMS += (rms - ambientRMS) / Double(ambientFrames)
            } else if rms < ambientRMS {
                ambientRMS = ambientRMS * 0.85 + rms * 0.15
            } else if rms < ambientRMS * 1.45 {
                ambientRMS = min(0.20, ambientRMS * 0.992 + rms * 0.008)
            }
            if now - lastLevelSent >= 0.04 {
                lastLevelSent = now
                return (smoothLevel, levelHandler, ambientRMS)
            }
            return (smoothLevel, nil, ambientRMS)
        }
        handler?(levelToEmit)

        // 1. Acoustic Echo Cancellation when a software TTS reference is active.
        var effectivePCM = sound
        var aecResult: EchoCanceller.Result?
        if aec.isReferenceActive {
            var floats = [Float](repeating: 0, count: sampleCount)
            let invScale: Float = 1.0 / 32_768.0
            sound.withUnsafeBytes { raw in
                guard let src = raw.baseAddress?.assumingMemoryBound(to: Int16.self) else { return }
                for i in 0..<sampleCount { floats[i] = Float(Int16(littleEndian: src[i])) * invScale }
            }
            let res = aec.processMic(&floats, at: now)
            aecResult = res
            if res.active {
                var cleaned = Data(count: sampleCount * 2)
                cleaned.withUnsafeMutableBytes { outRaw in
                    guard let dst = outRaw.baseAddress?.assumingMemoryBound(to: Int16.self) else { return }
                    for i in 0..<sampleCount {
                        let v = floats[i] * 32_768.0
                        let clamped = max(-32_768.0, min(32_767.0, v.isNaN ? 0 : v))
                        dst[i] = Int16(clamping: Int32(clamped)).littleEndian
                    }
                }
                effectivePCM = cleaned
            }
        }

        // 2. Lightweight VAD with 300 ms pre-roll ring buffer.
        // Guard against steady compressed media raising VoiceActivityGate's peakThreshold so far
        // that soft speech is dropped: when steady media is present (ambientRMS >= 0.015) and
        // we see voice-like modulation or energy above the ambient bed, force the gate open
        // (while never bypassing active TTS echo cancellation and keeping steady media alone gated).
        let aecEchoOnly = (aecResult?.active == true) && (aecResult?.doubleTalk == false)
        let speechOverSteadyMedia = !aecEchoOnly
            && currentAmbient >= 0.015
            && meanAbs > 240
            && peak > 850
            && (rms > currentAmbient * 1.12 || crest > 2.35)

        let hasPendingText = lock.withLock { !settled.isEmpty || !moving.isEmpty }
        let (decision, speechDetected) = vad.process(pcm16: effectivePCM, aec: aecResult, forceOpen: speechOverSteadyMedia)
        let overMedia = speechOverSteadyMedia && vad.voice
        second.hear(effectivePCM, decision, spoke: speechDetected || overMedia)
        // Over continuous background media, only extend speechLoud on frames rising clearly above
        // the ambient floor so endpointing fires promptly once the owner stops speaking.
        let effectiveVoiced: Bool = currentAmbient >= 0.015
            ? ((speechDetected || overMedia) && (rms > currentAmbient * 1.15 || crest > 2.35))
            : speechDetected
        let shouldWake: Bool = lock.withLock {
            voiced = effectiveVoiced ? voiced + 1 : 0
            if case .flush = decision {
                speechLoud = now
                return false // The flush signals after handing the pre-roll to recognition.
            }
            if voiced >= 3 {
                speechLoud = now
                return true
            }
            return hasPendingText && { if case .drop = decision { return true }; return false }()
        }
        if shouldWake { signalEndpoint() }

        switch decision {
        case .drop:
            // The analyzer needs audio to advance while finalizing. Keep gated noise out.
            if lock.withLock({ finishing }) { feedBackend(Data(repeating: 0, count: effectivePCM.count)) }
        case .flush(let frames):
            for chunk in frames { feedBackend(chunk) }
            signalEndpoint()
        case .forward(let chunk):
            feedBackend(chunk)
        }
    }

    private func feedBackend(_ sound: Data) {
        let count = AVAudioFrameCount(sound.count / 2)
        guard count > 0, let current = lock.withLock({ backend }) else { return }
        lock.withLock { fed += Double(count) / 16_000.0 }

        switch current {
        case .analyzer(_, let input, let format, let converter, let fastFloat32):
            if fastFloat32 {
                guard let out = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: count),
                      let dst = out.floatChannelData?[0] else { return }
                out.frameLength = count
                let n = Int(count)
                sound.withUnsafeBytes { raw in
                    guard let src = raw.baseAddress?.assumingMemoryBound(to: Int16.self) else { return }
                    let scale: Float = 1.0 / 32_768.0
                    for i in 0..<n { dst[i] = Float(Int16(littleEndian: src[i])) * scale }
                }
                _ = input.yield(AnalyzerInput(buffer: out))
                return
            }
            guard let converter else {
                guard let piece = AVAudioPCMBuffer(pcmFormat: Self.pcm16Format, frameCapacity: count) else { return }
                piece.frameLength = count
                sound.withUnsafeBytes { raw in
                    if let base = raw.baseAddress { memcpy(piece.int16ChannelData![0], base, sound.count) }
                }
                _ = input.yield(AnalyzerInput(buffer: piece))
                return
            }
            let piece: AVAudioPCMBuffer? = lock.withLock {
                if (scratch?.frameCapacity ?? 0) < count {
                    scratch = AVAudioPCMBuffer(pcmFormat: Self.pcm16Format, frameCapacity: count)
                }
                return scratch
            }
            guard let piece else { return }
            piece.frameLength = count
            sound.withUnsafeBytes { raw in
                if let base = raw.baseAddress { memcpy(piece.int16ChannelData![0], base, sound.count) }
            }
            let room = AVAudioFrameCount(Double(count) * format.sampleRate / 16_000.0) + 32
            guard let out = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: room) else { return }
            var given = false
            converter.convert(to: out, error: nil) { _, status in
                status.pointee = given ? .noDataNow : .haveData
                defer { given = true }
                return given ? nil : piece
            }
            if out.frameLength > 0 { _ = input.yield(AnalyzerInput(buffer: out)) }

        case .sfRecognizer(_, let request, _, let sfFormat):
            guard let out = AVAudioPCMBuffer(pcmFormat: sfFormat, frameCapacity: count),
                  let dst = out.floatChannelData?[0] else { return }
            out.frameLength = count
            let n = Int(count)
            sound.withUnsafeBytes { raw in
                guard let src = raw.baseAddress?.assumingMemoryBound(to: Int16.self) else { return }
                let scale: Float = 1.0 / 32_768.0
                for i in 0..<n { dst[i] = Float(Int16(littleEndian: src[i])) * scale }
            }
            request.append(out)
        }
    }

    /// Reads any AVAudioFile (wav, aiff, caf, m4a) and converts it to 16 kHz mono Int16 samples.
    static func loadPCM16(url: URL) throws -> [Int16] {
        let file = try AVAudioFile(forReading: url)
        let inFormat = file.processingFormat
        let frameCount = AVAudioFrameCount(file.length)
        guard frameCount > 0, let inBuf = AVAudioPCMBuffer(pcmFormat: inFormat, frameCapacity: frameCount) else { return [] }
        try file.read(into: inBuf)

        guard let converter = AVAudioConverter(from: inFormat, to: pcm16Format) else { return [] }
        let ratio = 16_000.0 / inFormat.sampleRate
        let outCap = AVAudioFrameCount(Double(inBuf.frameLength) * ratio) + 64
        guard let outBuf = AVAudioPCMBuffer(pcmFormat: pcm16Format, frameCapacity: outCap) else { return [] }
        var supplied = false
        var err: NSError?
        converter.convert(to: outBuf, error: &err) { _, status in
            if supplied { status.pointee = .endOfStream; return nil }
            supplied = true
            status.pointee = .haveData
            return inBuf
        }
        guard let ptr = outBuf.int16ChannelData?[0], outBuf.frameLength > 0 else { return [] }
        return Array(UnsafeBufferPointer(start: ptr, count: Int(outBuf.frameLength)))
    }
}

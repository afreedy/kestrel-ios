import AVFoundation
import Foundation
import Speech

/// Hears each sentence a second time, as a whole. Apple's newest recognizer gets far
/// more words right that way, but loses some when it is stopped and started at every
/// pause of a call. So the dictation recognizer follows along, and this one starts at
/// the first pause. It is mostly done once the sentence turns out to be over.
final class SecondHearing: @unchecked Sendable {
    typealias Writer = @Sendable ([Int16]) async -> String?

    private let lock = NSLock()
    private let writer: Writer
    /// How long a finished sentence waits for this. The first version is used then.
    private let patience: Double
    // The sentence so far, and where in it somebody last spoke. Guarded by `lock`.
    private var sound = [Int16](), spokenTo = 0, quiet = 0, cut = 0, slow = 0
    private var pass: (id: Int, covers: Int, text: String?, done: Bool)?
    private var passes = 0
    private var waiting: CheckedContinuation<Void, Never>?
    private static let longest = 16_000 * 30
    /// The second version came in. From any thread.
    var onReady: (@Sendable () -> Void)?

    init(patience: Double = 0.8, writer: @escaping Writer) { self.patience = patience; self.writer = writer }

    /// One 16 kHz frame and what the gate made of it. Silence before a sentence isn't
    /// kept, silence inside it is.
    func hear(_ frame: Data, _ decision: VoiceActivityGate.Decision, spoke: Bool) {
        func add(_ data: Data) { data.withUnsafeBytes { sound.append(contentsOf: $0.bindMemory(to: Int16.self)) } }
        lock.withLock {
            switch decision {
            case .drop:
                guard spokenTo > 0 else { sound.removeAll(keepingCapacity: true); quiet = 0; return }
                guard sound.count < Self.longest else { return }
                add(frame)
                quiet += frame.count / 2
            case .flush(let frames):
                // The gate hands over the moment before as well, which is already here.
                let before = frames.dropLast().reduce(0) { $0 + $1.count / 2 }
                sound.removeLast(min(before, quiet, sound.count))
                quiet = 0
                guard sound.count < Self.longest else { return }
                frames.forEach(add)
            case .forward(let data):
                quiet = 0
                guard sound.count < Self.longest else { return }
                add(data)
            }
            if spoke { spokenTo = sound.count }
        }
    }

    /// Starts once for what was said until now. One at a time.
    func begin() {
        let next: (id: Int, sound: [Int16])? = lock.withLock {
            guard slow < 3, spokenTo > 0, sound.count < Self.longest, pass.map({ $0.done && $0.covers < spokenTo }) ?? true else { return nil }
            passes += 1
            pass = (passes, sound.count, nil, false)
            return (passes, sound)
        }
        guard let next else { return }
        Task.detached(priority: .userInitiated) { [self] in
            let text = await writer(next.sound)
            let waiter: CheckedContinuation<Void, Never>? = lock.withLock {
                guard pass?.id == next.id else { return nil }
                pass?.text = text
                pass?.done = true
                defer { waiting = nil }
                return waiting
            }
            waiter?.resume()
            onReady?()
        }
    }
    enum State: Equatable { case none, running, ready(String) }
    /// The second version of everything said until now.
    var state: State {
        lock.withLock {
            guard slow < 3, let pass else { return .none }
            if !pass.done { return .running }
            guard pass.covers >= spokenTo, let text = pass.text, !text.isEmpty else { return .none }
            return .ready(text)
        }
    }

    /// It listened to everything said until now and there were no words in it.
    var empty: Bool { lock.withLock { pass.map { $0.done && $0.text == "" && $0.covers >= spokenTo } ?? false } }

    /// The sentence seems over. Takes the second version if it comes in time. The sound
    /// stays until `handedOver`, because the sentence may go on after all.
    func finish() async -> String? {
        let end = ProcessInfo.processInfo.systemUptime + patience
        // What comes in from here belongs to the next sentence.
        lock.withLock { cut = sound.count }
        begin()
        while case .running = state {
            let left = end - ProcessInfo.processInfo.systemUptime
            guard left > 0 else { break }
            await wait(left)
            // An older pass was still running, so the whole sentence gets its own.
            if case .none = state { begin() }
        }
        let result: String? = if case .ready(let text) = state { text } else { nil }
        lock.withLock {
            // Too slow three times in a row, and it is left alone for this call.
            if let pass, !pass.done { slow += 1 } else if result != nil { slow = 0 }
        }
        return result
    }
    /// That was a sentence. The next one starts with what came in since.
    func handedOver() {
        lock.withLock {
            sound.removeFirst(min(cut, sound.count))
            quiet = min(quiet, sound.count)
            spokenTo = max(0, spokenTo - cut)
            cut = 0
            pass = nil
        }
    }
    /// A version that lost a good part of the words is no better.
    static func fits(_ text: String, _ first: String) -> Bool {
        func count(_ s: String) -> Int { s.split { !$0.isLetter && !$0.isNumber && $0 != "'" && $0 != "’" }.count }
        return Double(count(text)) >= Double(count(first)) * 0.6
    }
    /// One or two words the whole-sentence pass can't find were most likely a noise.
    static func doubtful(_ text: String) -> Bool { (1...2).contains(text.split { !$0.isLetter && !$0.isNumber && $0 != "'" && $0 != "’" }.count) }
    func forget() { lock.withLock { sound.removeAll(); spokenTo = 0; quiet = 0; cut = 0; pass = nil } }

    private func wait(_ seconds: Double) async {
        let timer = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            self?.wake()
        }
        await withCheckedContinuation { (next: CheckedContinuation<Void, Never>) in
            let over = lock.withLock { () -> Bool in
                if pass?.done ?? true { return true }
                waiting = next
                return false
            }
            if over { next.resume() }
        }
        timer.cancel()
    }
    private func wake() {
        let waiter: CheckedContinuation<Void, Never>? = lock.withLock { defer { waiting = nil }; return waiting }
        waiter?.resume()
    }
}

extension SecondHearing {
    /// Apple's recognizer for this language on this device. Nil when there is none.
    static func locale(for locale: Locale) async -> Locale? {
        guard SpeechTranscriber.isAvailable, let known = await SpeechTranscriber.supportedLocale(equivalentTo: locale) else { return nil }
        let module = SpeechTranscriber(locale: known, transcriptionOptions: [], reportingOptions: [], attributeOptions: [])
        // Its files are fetched the first time. Until they are here, calls work as before.
        if let request = try? await AssetInventory.assetInstallationRequest(supporting: [module]) {
            guard (try? await request.downloadAndInstall()) != nil else { return nil }
        }
        return known
    }
    private final class Place: @unchecked Sendable {
        private let lock = NSLock()
        private var found: Locale?
        var locale: Locale? { get { lock.withLock { found } } set { lock.withLock { found = newValue } } }
    }
    static func apple(_ locale: Locale) -> SecondHearing {
        let place = Place()
        Task.detached(priority: .utility) { place.locale = await Self.locale(for: locale) }
        return SecondHearing { sound in
            // Still being fetched. The first version goes on without waiting.
            guard let locale = place.locale else { return nil }
            return try? await write(sound, locale)
        }
    }
    private static let plain = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16_000, channels: 1, interleaved: true)!
    private static func write(_ sound: [Int16], _ locale: Locale) async throws -> String? {
        let module = SpeechTranscriber(locale: locale, transcriptionOptions: [], reportingOptions: [], attributeOptions: [])
        // A little quiet at both ends keeps the first and last word whole.
        let all = [Int16](repeating: 0, count: 3_200) + sound + [Int16](repeating: 0, count: 8_000)
        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [module], considering: plain),
              let whole = AVAudioPCMBuffer(pcmFormat: plain, frameCapacity: AVAudioFrameCount(all.count)) else { return nil }
        whole.frameLength = whole.frameCapacity
        all.withUnsafeBufferPointer { whole.int16ChannelData![0].update(from: $0.baseAddress!, count: all.count) }
        var ready = whole
        if format != plain {
            guard let converter = AVAudioConverter(from: plain, to: format),
                  let out = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(Double(all.count) * format.sampleRate / 16_000) + 64) else { return nil }
            var given = false
            converter.convert(to: out, error: nil) { _, status in
                status.pointee = given ? .endOfStream : .haveData
                defer { given = true }
                return given ? nil : whole
            }
            ready = out
        }
        let analyzer = SpeechAnalyzer(modules: [module], options: .init(priority: .userInitiated, modelRetention: .processLifetime))
        let (stream, input) = AsyncStream<AnalyzerInput>.makeStream()
        async let text = module.results.reduce(into: "") { $0 += String($1.text.characters) }
        try await analyzer.start(inputSequence: stream)
        input.yield(AnalyzerInput(buffer: ready))
        input.finish()
        try await analyzer.finalizeAndFinishThroughEndOfInput()
        return try await text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

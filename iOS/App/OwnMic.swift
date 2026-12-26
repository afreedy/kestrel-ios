import Foundation

/// When this app should also open the microphone itself. An iPhone from 2024 on takes
/// the sound of its own speaker out of the shared microphone. Where iOS can't, as on
/// every iPad so far, its voice input does the same for a microphone the app opens.
struct MicPlan {
    enum Step: Equatable { case keep, start, stop }
    /// A refused try can also silence the shared microphone for a second, so only a few.
    static let tries = 2
    private var count = 0, at = -10.0, since: Double?

    /// `needed` is false with headphones on, and wherever iOS cleans the shared one.
    /// `heard` is when the app's own microphone last gave sound.
    mutating func step(at now: Double, needed: Bool, running: Bool, heard: Double) -> Step {
        guard needed else {
            count = 0
            since = nil
            return running ? .stop : .keep
        }
        if running, now - max(heard, at) < 2 {
            // One that worked for a while may be started as often again.
            if since == nil { since = now }
            if let since, now - since > 10 { count = 0 }
            return .keep
        }
        since = nil
        // Out of tries. One that is open and silent keeps the shared one silent too.
        guard count < Self.tries else { return running ? .stop : .keep }
        guard now - at >= 2 else { return .keep }
        count += 1
        at = now
        return .start
    }
}

/// After the app's own microphone was open, the shared one has to be woken, and the first
/// time may not last. So this goes by the sound that arrives, not by what iOS says.
struct MicReturn {
    private var next = 0.0
    /// `shared` is when the shared microphone last gave sound.
    mutating func wakes(at now: Double, running: Bool, shared: Double) -> Bool {
        guard !running, now - shared > 0.6 else { next = 0; return false }
        guard now >= next else { return false }
        next = now + 1.4
        return true
    }
}

/// Picks one of two microphones, piece by piece. The app's own one counts only while
/// iOS keeps handing over the one its owner agreed to share, and that one takes over
/// again by itself as soon as the other falls silent.
struct MicSwitch {
    private(set) var sharedAt = -10.0, ownAt = -10.0
    private var shared = Levels(), own = Levels()

    /// Whether to use this piece. `power` is its mean square.
    mutating func takesShared(_ power: Double, _ count: Int, at now: Double) -> Bool {
        sharedAt = now
        shared.add(power, count)
        return now - ownAt > 0.4
    }
    mutating func tookOwn(_ power: Double, _ count: Int, at now: Double) {
        ownAt = now
        own.add(power, count)
    }

    /// Loudness second by second, for the report. Media is in every second and a
    /// voice only in some, so the middle one tells how much of the media is left.
    private struct Levels {
        private var seconds = [Int](), power = 0.0, count = 0
        mutating func add(_ mean: Double, _ samples: Int) {
            power += mean * Double(samples)
            count += samples
            guard count >= 48_000 else { return }
            seconds.append(Int((10 * log10(max(power / Double(count), 1e-9))).rounded()))
            if seconds.count > 900 { seconds.removeFirst() }
            power = 0
            count = 0
        }
        var note: String? {
            let sorted = seconds.sorted()
            guard !sorted.isEmpty else { return nil }
            return "\(sorted[sorted.count / 2]) dB, loudest \(sorted[min(sorted.count - 1, sorted.count * 9 / 10)]) dB, \(sorted.count) s"
        }
    }
    var note: String? {
        let used = [shared.note.map { "shared \($0)" }, own.note.map { "own \($0)" }].compactMap { $0 }
        return used.isEmpty ? nil : used.joined(separator: " · ")
    }
}

#if os(iOS) && !targetEnvironment(simulator)
import AVFAudio
import os

/// The app's own microphone through Apple's voice input, which takes out whatever the
/// speaker plays, from any app. Opened only during a shared call, never written down.
final class OwnMic: @unchecked Sendable {
    // iOS may take a third of a second to answer, so never on the main thread.
    private let queue = DispatchQueue(label: "Kestrel • own microphone", qos: .userInitiated)
    private var engine: AVAudioEngine?
    private var changes: NSObjectProtocol?
    private struct State { var running = false, ended = false, heard = 0.0, run = 0 }
    private let state = OSAllocatedUnfairLock(initialState: State())
    private let pcm: (Data) -> Void
    /// 48 kHz mono, as from the shared microphone.
    init(pcm: @escaping (Data) -> Void) { self.pcm = pcm }

    var running: Bool { state.withLock { $0.running } }
    var heard: Double { state.withLock { $0.heard } }

    /// `done` gets a line for the report, never sound.
    func start(options: AVAudioSession.CategoryOptions, done: @escaping @Sendable (String) -> Void) {
        let run = state.withLock { $0.run += 1; $0.running = true; return $0.run }
        queue.async { [self] in
            drop()
            guard state.withLock({ $0.run == run && !$0.ended }) else { return }
            let engine = AVAudioEngine(), input = engine.inputNode, session = AVAudioSession.sharedInstance()
            do {
                try input.setVoiceProcessingEnabled(true)
                // Media as loud as iOS allows beside a voice input.
                input.voiceProcessingOtherAudioDuckingConfiguration = .init(enableAdvancedDucking: true, duckingLevel: .min)
                let format = input.outputFormat(forBus: 0)
                guard format.sampleRate > 0, format.channelCount > 0, let shape = OwnMicShape(format) else {
                    throw NSError(domain: "Kestrel", code: 1)
                }
                input.installTap(onBus: 0, bufferSize: 960, format: format) { [weak self] buffer, _ in
                    guard let self, state.withLock({ $0.run == run }), let data = shape.convert(buffer) else { return }
                    state.withLock { $0.heard = ProcessInfo.processInfo.systemUptime }
                    pcm(data)
                }
                engine.prepare()
                try engine.start()
                self.engine = engine
                // Another output or sample rate stops it without an error.
                changes = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil) { [weak self, weak engine] _ in
                    self?.queue.async {
                        guard let self, let engine, self.engine === engine, !engine.isRunning else { return }
                        self.drop()
                        self.state.withLock { if $0.run == run { $0.running = false } }
                    }
                }
                // Voice input forgets that headphones may take the sound.
                if session.categoryOptions != options {
                    try? session.setCategory(.playAndRecord, mode: session.mode, options: options)
                }
                done("own microphone on, \(Int(format.sampleRate)) Hz, headphones \(session.categoryOptions.contains(.allowBluetoothA2DP) ? "allowed" : "refused")")
            } catch {
                input.removeTap(onBus: 0)
                engine.stop()
                try? Self.plain(options)
                state.withLock { if $0.run == run { $0.running = false } }
                done("own microphone refused (\((error as NSError).code))")
            }
        }
    }
    /// Returns once the microphone is closed. With `options` the call goes on without it.
    /// Otherwise the call is over, and nothing here touches the sound again.
    func stop(goOn options: AVAudioSession.CategoryOptions? = nil) async {
        let run = state.withLock { $0.run += 1; $0.running = false; if options == nil { $0.ended = true }; return $0.run }
        await withCheckedContinuation { done in
            queue.async { [self] in
                drop()
                if let options, state.withLock({ $0.run == run && !$0.ended }) { try? Self.plain(options) }
                done.resume()
            }
        }
    }
    /// A voice input leaves the whole session in its own mode, which changes every sound.
    private static func plain(_ options: AVAudioSession.CategoryOptions) throws {
        try AVAudioSession.sharedInstance().setCategory(.playAndRecord, mode: .default, options: options)
    }
    /// iOS stops the shared microphone while this one is open and doesn't start it again
    /// by itself. It does once the session was off for a moment. Gives the error, or 0.
    func wakeShared(_ options: AVAudioSession.CategoryOptions) async -> Int {
        await withCheckedContinuation { done in
            queue.async { [self] in
                guard engine == nil, !state.withLock({ $0.ended }) else { done.resume(returning: 0); return }
                let session = AVAudioSession.sharedInstance()
                // Also when it says a player is still busy, the session is off by then.
                try? session.setActive(false, options: .notifyOthersOnDeactivation)
                Thread.sleep(forTimeInterval: 0.15)
                var code = 0
                do { try Self.plain(options) } catch { code = (error as NSError).code }
                do { try session.setActive(true) } catch { code = (error as NSError).code }
                done.resume(returning: code)
            }
        }
    }
    private func drop() {
        if let changes { NotificationCenter.default.removeObserver(changes) }
        changes = nil
        engine?.inputNode.removeTap(onBus: 0)
        engine?.stop()
        engine = nil
    }
}

/// Only used where the tap delivers, one piece after another.
private final class OwnMicShape: @unchecked Sendable {
    private let target = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 48_000, channels: 1, interleaved: true)!
    private let mono: AVAudioFormat, converter: AVAudioConverter?
    init?(_ format: AVAudioFormat) {
        guard let mono = AVAudioFormat(standardFormatWithSampleRate: format.sampleRate, channels: 1) else { return nil }
        self.mono = mono
        converter = AVAudioConverter(from: mono, to: target)
        converter?.primeMethod = .none
        guard converter != nil else { return nil }
    }
    func convert(_ buffer: AVAudioPCMBuffer) -> Data? {
        let count = buffer.frameLength
        guard count > 0, let from = buffer.floatChannelData?[0], let converter,
              let piece = AVAudioPCMBuffer(pcmFormat: mono, frameCapacity: count),
              let out = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: AVAudioFrameCount(Double(count) * 48_000 / mono.sampleRate) + 32) else { return nil }
        piece.frameLength = count
        piece.floatChannelData![0].update(from: from, count: Int(count))
        var given = false
        converter.convert(to: out, error: nil) { _, status in
            status.pointee = given ? .noDataNow : .haveData
            defer { given = true }
            return given ? nil : piece
        }
        let made = Int(out.frameLength)
        guard made > 0, let samples = out.int16ChannelData?[0] else { return nil }
        return Data(bytes: samples, count: made * 2)
    }
}
#endif

enum MicLevel {
    /// Mean square of 16-bit sound.
    static func power(_ sound: Data) -> Double {
        sound.withUnsafeBytes { raw in
            let samples = raw.bindMemory(to: Int16.self)
            var sum = 0.0
            for sample in samples { let x = Double(sample) / 32_768; sum += x * x }
            return sum / Double(max(1, samples.count))
        }
    }
}

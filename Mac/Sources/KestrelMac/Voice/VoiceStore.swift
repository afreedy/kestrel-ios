import AVFAudio
import DiveVoice
import Foundation
import Observation

/// The iPhone app's voices on a Mac. They are fetched once, when spoken replies are on,
/// and work on this Mac alone. Until then the Mac's own voice speaks.
@MainActor @Observable final class VoiceStore: MacNeuralVoice {
    static let shared = VoiceStore()
    static let speakerKey = "speaker"
    static let speakers = ReplyVoice.speakers
    enum State: Equatable { case none, loading(Double), ready, failed }

    private(set) var state = State.none
    /// Who reads the answers in English.
    var speaker: String {
        didSet {
            guard speaker != oldValue else { return }
            defaults.set(speaker, forKey: Self.speakerKey)
            preview()
        }
    }
    /// A sample must not talk into a call.
    @ObservationIgnored var inCall: () -> Bool = { false }
    @ObservationIgnored nonisolated let sampleRate = ReplyVoice.sampleRate
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let folder: URL
    @ObservationIgnored private lazy var voice = ReplyVoice(folder)
    @ObservationIgnored private var sample: Task<Void, Never>?
    @ObservationIgnored private var resting: Task<Void, Never>?
    @ObservationIgnored private let idleLife: Double

    init(defaults: UserDefaults = .standard,
         folder: URL = .applicationSupportDirectory.appending(path: "Kestrel/Voices"), idleLife: Double = 300) {
        self.idleLife = idleLife
        self.defaults = defaults
        self.folder = folder
        let saved = defaults.string(forKey: Self.speakerKey)
        speaker = Self.speakers.first { $0.id == saved }?.id ?? Self.speakers[0].id
        if VoiceFiles.complete(.english, in: folder) { state = .ready }
    }

    var current: ReplyVoice.Speaker { Self.speakers.first { $0.id == speaker } ?? Self.speakers[0] }
    var note: String {
        switch state {
        case .none: "The Mac’s own voice speaks for now."
        case .loading(let part): "Getting the voices… \(Int(part * 100))% of \(VoiceFiles.bytes(.english) / 1_000_000) MB"
        case .failed: "Couldn’t get the voices. The Mac’s own speaks for now."
        case .ready: "Says hello when you pick one."
        }
    }

    /// Safe to call any time. It picks up where an earlier try stopped.
    func get() {
        guard state == .none || state == .failed else { return }
        state = .loading(0)
        let folder = folder
        Task {
            do {
                try await VoiceFiles.download(.english, to: folder) { part in
                    Task { @MainActor [weak self] in
                        if let self, case .loading = self.state { self.state = .loading(part) }
                    }
                }
                state = .ready
                warm()
            } catch { state = .failed; return }
            // Nobody waits for these.
            let home = Locale.preferredLanguages.compactMap { ReplyVoice.pack(for: String($0.prefix { $0 != "-" })) }
            if home.contains(.others) { try? await VoiceFiles.download(.others, to: folder) { _ in } }
        }
    }
    /// Load it before the first answer needs it.
    func warm() {
        guard state == .ready else { return }
        rest()
        Task { try? await voice.load(speaker) }
    }
    /// Lets go of the loaded voice after a while without a call. The files stay, and the next call loads it again.
    private func rest() {
        resting?.cancel()
        resting = Task { [weak self, idleLife] in
            repeat { try? await Task.sleep(for: .seconds(idleLife)) } while !Task.isCancelled && self?.inCall() == true
            guard !Task.isCancelled, let self else { return }
            self.voice = ReplyVoice(self.folder)
        }
    }

    func canSpeak(language: String) async -> Bool {
        guard ThermalEnvelope.shared.policy.allowNeuralTTS, let pack = ReplyVoice.pack(for: language) else { return false }
        return pack == .english ? state == .ready : VoiceFiles.complete(pack, in: folder)
    }
    func synthesize(_ text: String, language: String) async -> AsyncThrowingStream<[Float], Error>? {
        guard await canSpeak(language: language) else { return nil }
        await rest()
        return try? await voice.sound(for: text, language: language, speaker: speaker)
    }

    /// Lets its owner hear the one they picked.
    private func preview() {
        hush()
        guard state == .ready, !inCall() else { return }
        let name = current.name
        sample = Task {
            guard let pieces = await synthesize("Hi, I’m \(name). I’ll read the answers to you.", language: "en") else { return }
            let player = SoundPlayer(sampleRate: sampleRate)
            defer { player.stop() }
            do { for try await piece in pieces { if Task.isCancelled || inCall() { return }; player.play(piece) } } catch { return }
            while !player.finished, !player.stuck, !Task.isCancelled, !inCall() { try? await Task.sleep(for: .milliseconds(50)) }
        }
    }
    func hush() { sample?.cancel(); sample = nil }
}

@MainActor protocol MacSoundPlaying: AnyObject {
    /// Everything given so far was heard.
    var finished: Bool { get }
    /// It can't get any sound out.
    var stuck: Bool { get }
    /// Samples really heard so far.
    var heard: Int { get }
    func play(_ samples: [Float])
    func stop()
}

/// Plays sound as it is made, and goes on where it was when the output changes,
/// such as when AirPods connect.
@MainActor final class SoundPlayer: MacSoundPlaying {
    private let format: AVAudioFormat
    private let volume: Float
    private var engine: AVAudioEngine?
    private var player: AVAudioPlayerNode?
    private var changes: NSObjectProtocol?
    private var track = [Float]()
    private var played = 0, run = 0, restarts = 0
    /// Since when it plays without a gap, and what was heard before.
    private var since = 0.0, before = 0, moved = 0.0
    private var now: Double { ProcessInfo.processInfo.systemUptime }

    init(sampleRate: Double, volume: Float = 1) {
        format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1)!
        self.volume = volume
    }

    var heard: Int { played }
    var finished: Bool { played >= track.count }
    var stuck: Bool {
        guard !finished else { return false }
        if now - moved > 1.5 { renew() }
        return restarts > 2
    }

    func play(_ samples: [Float]) {
        guard !samples.isEmpty else { return }
        if finished { since = now; before = played; moved = now }
        track += samples
        if engine == nil { open() } else { schedule(samples) }
    }
    func stop() {
        close()
        track = []
        played = 0
        restarts = 0
    }

    private func open() {
        let engine = AVAudioEngine(), player = AVAudioPlayerNode()
        engine.attach(player)
        engine.connect(player, to: engine.mainMixerNode, format: format)
        engine.mainMixerNode.outputVolume = volume
        self.engine = engine
        self.player = player
        since = now; before = played; moved = now
        do { try engine.start() } catch { return }
        changes = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main) { [weak self, weak engine] _ in
            MainActor.assumeIsolated {
                guard let self, let engine, self.engine === engine else { return }
                self.renew()
            }
        }
        player.play()
        schedule(Array(track[min(played, track.count)...]))
    }
    private func close() {
        run += 1
        if let changes { NotificationCenter.default.removeObserver(changes) }
        changes = nil
        player?.stop()
        engine?.stop()
        engine = nil
        player = nil
    }
    private func renew() {
        guard !finished else { close(); return }
        restarts += 1
        close()
        open()
    }
    /// In short pieces, so that little is repeated after a restart.
    private func schedule(_ samples: [Float]) {
        guard let player, engine?.isRunning == true else { return }
        let run = run
        for start in stride(from: 0, to: samples.count, by: 2_400) {
            let count = min(2_400, samples.count - start)
            guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(count)) else { return }
            buffer.frameLength = buffer.frameCapacity
            samples.withUnsafeBufferPointer { buffer.floatChannelData![0].update(from: $0.baseAddress! + start, count: count) }
            player.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack) { [weak self] _ in
                Task { @MainActor in self?.add(count, run) }
            }
        }
    }
    private func add(_ count: Int, _ from: Int) {
        // An engine that stops reports all it still held. Nothing plays faster than time passes.
        guard from == run, played + count <= before + Int((now - since + 0.1) * format.sampleRate) else { return }
        played += count
        moved = now
    }
}

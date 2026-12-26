import AVFAudio
import Foundation
import NaturalLanguage

/// Spoken output seam so tests need no audio hardware and a neural voice can drop in later.
@MainActor protocol MacVoiceSpeaking: AnyObject {
    var enabled: Bool { get set }
    var isSpeaking: Bool { get }
    var onSpeakingChange: ((Bool) -> Void)? { get set }
    func say(_ text: String)
    func stop()
}

/// A voice that makes its own sound. `VoiceStore` has the iPhone app's voices.
protocol MacNeuralVoice: Sendable {
    var sampleRate: Double { get }
    func canSpeak(language: String) async -> Bool
    func synthesize(_ text: String, language: String) async -> AsyncThrowingStream<[Float], Error>?
}

/// Speaks replies with the voice its owner picked, or the best one macOS has for the language,
/// stopping at once on barge-in. A UserDefaults setting (`speak`, default true) can turn it off.
@MainActor final class MacVoice: NSObject, MacVoiceSpeaking {
    static let enabledKey = "speak"

    private let defaults: UserDefaults
    private var synthesizer = AVSpeechSynthesizer()
    private var voices = [String: AVSpeechSynthesisVoice]()
    private var watchdog: Task<Void, Never>?
    private let neural: (any MacNeuralVoice)?
    private let makePlayer: @MainActor (Double) -> any MacSoundPlaying
    private var player: (any MacSoundPlaying)?
    private var turn: Task<Void, Never>?
    /// Tests listen here instead of making the Mac speak.
    var onBasic: ((String) -> Void)?
    private(set) var isSpeaking = false {
        didSet { if isSpeaking != oldValue { onSpeakingChange?(isSpeaking) } }
    }

    var onSpeakingChange: ((Bool) -> Void)?

    init(defaults: UserDefaults = .standard, neural: (any MacNeuralVoice)? = nil,
         player: @escaping @MainActor (Double) -> any MacSoundPlaying = { SoundPlayer(sampleRate: $0) }) {
        self.defaults = defaults
        self.neural = neural
        makePlayer = player
        super.init()
        synthesizer.delegate = self
    }

    var enabled: Bool {
        get { defaults.object(forKey: Self.enabledKey) as? Bool ?? true }
        set {
            defaults.set(newValue, forKey: Self.enabledKey)
            if !newValue { stop() }
        }
    }

    func say(_ text: String) {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard enabled, !clean.isEmpty else { return }
        hush()
        let language = Self.language(of: clean)
        isSpeaking = true
        guard let neural else { basic(clean, language); return }
        turn = Task { [weak self] in
            await self?.speak(clean, language, with: neural)
        }
    }

    private func speak(_ words: String, _ language: String, with neural: any MacNeuralVoice) async {
        guard let pieces = await neural.synthesize(words, language: language) else {
            if !Task.isCancelled { basic(words, language) }
            return
        }
        guard !Task.isCancelled else { return }
        let rate = neural.sampleRate, player = makePlayer(rate)
        self.player = player
        // A short start in hand, so it plays without stutters while the rest is made.
        var held = [Float](), made = 0, whole = true
        do {
            for try await piece in pieces {
                guard !Task.isCancelled else { return }
                held += piece
                made += piece.count
                if Double(made) >= rate * 0.16 { player.play(held); held = [] }
            }
        } catch { whole = false }
        guard !Task.isCancelled else { return }
        player.play(held)
        var stuck = made == 0
        while !stuck, !player.finished {
            do { try await Task.sleep(for: .milliseconds(40)) } catch { return }
            stuck = player.stuck
        }
        guard !Task.isCancelled else { return }
        let done = Double(player.heard) / rate
        player.stop()
        self.player = nil
        if stuck || !whole {
            // The Mac's own voice reads the rest.
            let rest = Self.left(of: words, after: done)
            if !rest.isEmpty { basic(rest, language); return }
        }
        isSpeaking = false
    }

    /// About what is still to be said after so many seconds. Rather a word twice than one missing.
    static func left(of words: String, after seconds: Double) -> String {
        let done = Int(seconds * 12)
        guard done > 0 else { return words }
        guard done < words.count else { return "" }
        guard let space = words.prefix(done).lastIndex(where: \.isWhitespace) else { return words }
        return words[space...].trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The Mac's own voice.
    private func basic(_ clean: String, _ language: String) {
        isSpeaking = true
        if let onBasic { onBasic(clean); return }
        let utterance = AVSpeechUtterance(string: clean)
        utterance.voice = Self.bestVoice(for: language, cache: &voices)
        synthesizer.speak(utterance)
        // Safety net in case macOS drops a delegate finish callback.
        let limit = max(6.0, 4.0 + Double(clean.count) * 0.18)
        watchdog?.cancel()
        watchdog = Task { [weak self] in
            try? await Task.sleep(for: .seconds(limit))
            guard let self, !Task.isCancelled else { return }
            if self.isSpeaking, !self.synthesizer.isSpeaking {
                self.isSpeaking = false
            }
        }
    }

    func stop() {
        hush()
        isSpeaking = false
    }
    private func hush() {
        turn?.cancel()
        turn = nil
        player?.stop()
        player = nil
        watchdog?.cancel()
        watchdog = nil
        if synthesizer.isSpeaking { replaceSynthesizer() }
    }

    /// An interrupted AVSpeechSynthesizer can occasionally stick in `isSpeaking == true`.
    /// Starting fresh after a cut-off keeps the next reply crisp.
    private func replaceSynthesizer() {
        synthesizer.delegate = nil
        synthesizer.stopSpeaking(at: .immediate)
        let fresh = AVSpeechSynthesizer()
        fresh.delegate = self
        synthesizer = fresh
    }

    static func language(of text: String) -> String {
        let home = Locale.preferredLanguages.first ?? "en-US"
        let guess = text.count < 12 ? nil : NLLanguageRecognizer.dominantLanguage(for: text)?.rawValue
        return String((guess ?? home).prefix { $0 != "-" })
    }

    /// Picks the highest-quality installed voice for `language`, matching local region when possible.
    static func bestVoice(for language: String, cache: inout [String: AVSpeechSynthesisVoice]) -> AVSpeechSynthesisVoice? {
        if let known = cache[language] { return known }
        let home = Locale.preferredLanguages.first ?? "en-US"
        let found = AVSpeechSynthesisVoice.speechVoices().filter {
            $0.language.prefix { $0 != "-" } == language
                && !$0.voiceTraits.contains(.isNoveltyVoice)
                && !$0.voiceTraits.contains(.isPersonalVoice)
        }
        let local = found.contains { $0.language == home } ? home : found.first?.language
        let better = found.filter { $0.quality != .default }
            .max { ($0.quality.rawValue, $0.language == local ? 1 : 0) < ($1.quality.rawValue, $1.language == local ? 1 : 0) }
        let chosen = better ?? local.flatMap(AVSpeechSynthesisVoice.init(language:))
        cache[language] = chosen
        return chosen
    }
}

extension MacVoice: AVSpeechSynthesizerDelegate {
    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didStart utterance: AVSpeechUtterance) {
        Task { @MainActor [weak self] in
            guard let self, self.synthesizer === synthesizer else { return }
            self.isSpeaking = true
        }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        Task { @MainActor [weak self] in
            guard let self, self.synthesizer === synthesizer else { return }
            self.watchdog?.cancel()
            self.isSpeaking = false
        }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        Task { @MainActor [weak self] in
            guard let self, self.synthesizer === synthesizer else { return }
            self.watchdog?.cancel()
            self.isSpeaking = false
        }
    }
}

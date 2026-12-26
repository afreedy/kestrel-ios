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

/// Optional neural voice backend seam for future on-device TTS (mirrors BetterVoice on iOS).
protocol MacNeuralVoice: Sendable {
    var sampleRate: Double { get }
    func canSpeak(language: String) async -> Bool
    func synthesize(_ text: String, language: String) async -> AsyncThrowingStream<[Float], Error>?
}

/// Speaks replies with AVSpeechSynthesizer using the best installed voice for the language,
/// stopping at once on barge-in. A UserDefaults setting (`speak`, default true) can turn it off.
@MainActor final class MacVoice: NSObject, MacVoiceSpeaking {
    static let enabledKey = "speak"

    private let defaults: UserDefaults
    private var synthesizer = AVSpeechSynthesizer()
    private var voices = [String: AVSpeechSynthesisVoice]()
    private var watchdog: Task<Void, Never>?
    private(set) var isSpeaking = false {
        didSet { if isSpeaking != oldValue { onSpeakingChange?(isSpeaking) } }
    }

    var onSpeakingChange: ((Bool) -> Void)?

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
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
        if isSpeaking || synthesizer.isSpeaking {
            replaceSynthesizer()
        }
        let utterance = AVSpeechUtterance(string: clean)
        utterance.voice = Self.bestVoice(for: Self.language(of: clean), cache: &voices)
        isSpeaking = true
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
        watchdog?.cancel()
        watchdog = nil
        if synthesizer.isSpeaking || isSpeaking {
            replaceSynthesizer()
        }
        isSpeaking = false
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

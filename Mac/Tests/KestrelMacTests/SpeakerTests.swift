import Foundation
import Testing
@testable import KestrelMac

@MainActor private final class FakePlayer: MacSoundPlaying {
    var samples = 0, stops = 0, holds = false, broken = false, limit = Int.max
    var heard: Int { holds ? 0 : min(samples, limit) }
    var finished: Bool { !broken && !holds && samples > 0 }
    var stuck: Bool { broken }
    func play(_ more: [Float]) { samples += more.count }
    func stop() { stops += 1 }
}
private struct FakeSpeaker: MacNeuralVoice {
    struct Broken: Error {}
    var sampleRate = 100.0, pieces = [[Float](repeating: 0.1, count: 50), [Float](repeating: 0.1, count: 50)]
    var ready = true, breaks = false
    func canSpeak(language: String) async -> Bool { ready }
    func synthesize(_ text: String, language: String) async -> AsyncThrowingStream<[Float], Error>? {
        guard ready else { return nil }
        return AsyncThrowingStream { feed in
            for piece in pieces { feed.yield(piece) }
            feed.finish(throwing: breaks ? Broken() : nil)
        }
    }
}

@MainActor struct SpeakerTests {
    private func setUp(_ speaker: FakeSpeaker, _ player: FakePlayer) -> (MacVoice, () -> [String]) {
        let defaults = UserDefaults(suiteName: "SpeakerTests.\(UUID().uuidString)")!
        let voice = MacVoice(defaults: defaults, neural: speaker) { _ in player }
        final class Box { var said = [String]() }
        let box = Box()
        voice.onBasic = { box.said.append($0) }
        return (voice, { box.said })
    }
    private func until(_ done: () -> Bool) async -> Bool {
        for _ in 0..<300 where !done() { try? await Task.sleep(for: .milliseconds(10)) }
        return done()
    }

    @Test func thePickedVoiceReadsTheWholeReply() async {
        let player = FakePlayer(), (voice, basic) = setUp(FakeSpeaker(), player)
        voice.say("Opened Notes for you.")
        #expect(voice.isSpeaking)
        #expect(await until { !voice.isSpeaking })
        #expect(player.samples == 100)
        #expect(basic().isEmpty)
    }
    @Test func theMacsOwnVoiceSpeaksUntilTheVoicesAreHere() async {
        let (voice, basic) = setUp(FakeSpeaker(ready: false), FakePlayer())
        voice.say("Opened Notes for you.")
        #expect(await until { basic() == ["Opened Notes for you."] })
        #expect(voice.isSpeaking)
    }
    @Test func theMacsOwnVoiceTakesOverWhenNoSoundComesOut() async {
        let player = FakePlayer()
        player.broken = true
        player.holds = true
        let (voice, basic) = setUp(FakeSpeaker(), player)
        voice.say("Opened Notes for you.")
        #expect(await until { basic() == ["Opened Notes for you."] })
    }
    @Test func theMacsOwnVoiceReadsOnWhenTheOtherBreaksOff() async {
        let (voice, basic) = setUp(FakeSpeaker(breaks: true), FakePlayer())
        voice.say("Opened Notes and wrote the list")
        #expect(await until { basic() == ["Notes and wrote the list"] })
    }
    @Test func speakingOverItStopsTheSound() async {
        let player = FakePlayer()
        player.holds = true
        let (voice, basic) = setUp(FakeSpeaker(), player)
        voice.say("A long answer.")
        #expect(await until { player.samples == 100 })
        voice.stop()
        #expect(!voice.isSpeaking)
        #expect(player.stops == 1)
        try? await Task.sleep(for: .milliseconds(80))
        #expect(basic().isEmpty)
    }
    @Test func thePickIsKeptAndAnUnknownOneIsNot() {
        let defaults = UserDefaults(suiteName: "SpeakerTests.\(UUID().uuidString)")!
        let nowhere = URL.temporaryDirectory.appending(path: UUID().uuidString)
        #expect(VoiceStore.speakers.count == 8)
        let store = VoiceStore(defaults: defaults, folder: nowhere)
        #expect(store.state == .none)
        #expect(store.current.name == "Zoey")
        store.speaker = "en_gb_Hugh"
        #expect(VoiceStore(defaults: defaults, folder: nowhere).current.name == "Hugh")
        defaults.set("gone", forKey: VoiceStore.speakerKey)
        #expect(VoiceStore(defaults: defaults, folder: nowhere).current.name == "Zoey")
    }
}

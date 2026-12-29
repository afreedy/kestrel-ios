import Foundation

/// Names, the second hearing and signed releases. No sound, network or phone.
@main struct HearingChecks {
    static var count = 0
    static func check(_ ok: Bool, _ what: String) { guard ok else { fatalError("Failed: \(what)") }; count += 1 }

    static func main() async {
        names()
        await second()
        releases()
        print("Passed \(count) name, second hearing and release checks.")
    }

    static func names() {
        let repair = NameRepair(["Lazada", "Xcode", "Shopee", "WhatsApp", "Notes", "Wei Ling", "Google Chrome"])
        check(repair.fix("Open Lozada.") == "Open Lazada.", "a misheard app: \(repair.fix("Open Lozada."))")
        check(repair.fix("open X code") == "open Xcode", "a name written apart: \(repair.fix("open X code"))")
        check(repair.fix("Message Weiling") == "Message Wei Ling", "a name written together")
        for said in ["Turn on dark mode.", "How much storage do I have left?", "I took a note about the shop.", "Make it louder", ""] {
            check(repair.fix(said) == said, "ordinary words stay: \(repair.fix(said))")
        }
        let mixed = NameRepair(["微信", "小红书", "Pokémon GO", "Müller", "Ærø", "Яндекс", "ไลน์", "카카오톡", "Ghgh", "😀😀😀", "Lazada", "ß", "ı"])
        check(mixed.fix("Open Lozada.") == "Open Lazada." && mixed.fix("打开微信") == "打开微信", "names in other scripts")
        check(mixed.fix("Open Pokemon Go") == "Open Pokémon GO", "an accent: \(mixed.fix("Open Pokemon Go"))")
        _ = mixed.merge("Открой Яндэкс", with: "Открой Яндекс")
        // Whatever an app or a contact is called, a call has to go on.
        var luck = SystemRandomNumberGenerator()
        func anything(_ most: Int) -> String {
            var out = ""
            for _ in 0..<Int.random(in: 0...most, using: &luck) {
                let top: UInt32 = [0x7F, 0x250, 0x3000, 0xFFFF, 0x1FAFF].randomElement(using: &luck)!
                if let c = Unicode.Scalar(UInt32.random(in: 1...top, using: &luck)) { out.unicodeScalars.append(c) }
                if Int.random(in: 0..<5, using: &luck) == 0 { out += " " }
            }
            return out
        }
        for _ in 0..<400 {
            let odd = NameRepair((0..<20).map { _ in anything(12) })
            for _ in 0..<5 { let said = "open " + anything(30); _ = odd.fix(said); _ = odd.merge(said, with: anything(30)) }
        }
        // Names given on the command line, such as those on a real device.
        if CommandLine.arguments.count > 3 {
            let real = CommandLine.arguments[3].split(separator: "\n").map(String.init), all = NameRepair(real)
            for name in real { _ = all.fix("open \(name)"); _ = all.merge("open \(name)", with: "open the \(name)") }
            print("Tried \(real.count) names from a device.")
        }
        check(NameRepair([]).fix("Open Lozada.") == "Open Lozada.", "nothing to compare with")
    }

    /// One frame of 20 ms.
    static let frame = Data(count: 640)
    static func speak(_ ears: SecondHearing, frames: Int = 50) { for _ in 0..<frames { ears.hear(frame, .forward(frame), spoke: true) } }

    static func second() async {
        let lengths = Lengths()
        let ears = SecondHearing(patience: 1) { sound in lengths.add(sound.count); return "version \(lengths.all.count)" }
        check(await ears.finish() == nil, "nothing was said")
        speak(ears)
        ears.begin()
        check(await ears.finish() == "version 1", "the pass from the pause is used")
        check(lengths.all == [16_000], "once for the whole sentence: \(lengths.all)")
        // The words were left hanging, so the sentence goes on. Its start must not be lost.
        speak(ears)
        check(await ears.finish() == "version 2", "the whole sentence again")
        check(lengths.all.last == 32_000, "with its first half: \(lengths.all)")
        ears.handedOver()
        speak(ears, frames: 10)
        _ = await ears.finish()
        check(lengths.all.last == 3_200, "the next sentence starts afresh: \(lengths.all)")

        let slow = SecondHearing(patience: 0.05) { _ in try? await Task.sleep(for: .milliseconds(300)); return "late" }
        for _ in 0..<3 { speak(slow); check(await slow.finish() == nil, "too late is not waited for"); slow.handedOver() }
        speak(slow)
        slow.begin()
        check(slow.state == .none, "a slow device is left alone")
        check(SecondHearing.fits("open the notes app", "open the note app") && !SecondHearing.fits("and Richard", "Second and Edward second and Richard"), "a version with half the words missing is refused")
    }

    static func releases() {
        // Made for this test with a key that signs nothing else.
        let good = Data(CommandLine.arguments[1].utf8), key = CommandLine.arguments[2]
        let release = NewRelease.read(good, key: key)
        check(release?.build == 99 && release?.version == "1.0 alpha 9" && release?.mac?.size == 5 && release?.ios == nil, "a signed release")
        check(NewRelease.read(good) == nil, "signed with another key")
        check(NewRelease.read(Data(CommandLine.arguments[1].replacingOccurrences(of: "99", with: "98").utf8), key: key) == nil, "changed after signing")
        check(NewRelease.read(Data("{}".utf8), key: key) == nil && NewRelease.read(Data(), key: key) == nil, "no release at all")
    }
    final class Lengths: @unchecked Sendable {
        private let lock = NSLock(); private var kept = [Int]()
        func add(_ n: Int) { lock.withLock { kept.append(n) } }
        var all: [Int] { lock.withLock { kept } }
    }
}

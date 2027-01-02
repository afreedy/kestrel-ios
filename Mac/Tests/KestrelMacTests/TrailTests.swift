import CoreGraphics
import Foundation
import Testing
@testable import KestrelMac

@Suite struct TrailTests {
    private let image: CGImage = CGContext(data: nil, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 32, space: CGColorSpaceCreateDeviceRGB(),
                                           bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!.makeImage()!
    private func look(_ words: String, on: Bool? = nil) -> MacLook {
        MacLook(image: image, items: [ScreenItem(words: words, box: .zero, on: on)], display: .zero, app: "App", window: "Window", focus: nil)
    }
    private func gray(_ value: Int) -> [UInt8] { Array(repeating: UInt8(value), count: 48 * 96) }
    /// A bright spot that is somewhere else in every frame.
    private func frame(_ number: Int) -> [UInt8] {
        var picture = gray(0)
        for cell in 0..<8 { picture[number * 8 + cell] = 255 }
        return picture
    }

    @Test func leftoverEvidence() async {
        var proof = FinishProof("save this")
        proof.action(verified: true)
        #expect(proof.leftover([], app: "Notes", window: "Draft — Edited"))
        #expect(!proof.leftover([], app: "Notes", window: "Draft"))
        let buttons = ["Allow", "Don’t Allow"].map { ScreenItem(words: $0, box: .zero, control: true) }
        #expect(proof.leftover(buttons, app: "Notes"))
        #expect(!proof.leftover([buttons[0]], app: "Notes"))
        var opened = FinishProof("open Notes")
        opened.action(verified: true, opening: "Notes")
        #expect(opened.leftover([], app: "Safari"))
        let missing = "/tmp/" + UUID().uuidString
        #expect(await FinishProof.missing(#"{"do":"done","saved":"\#(missing)"}"#))
        #expect(!(await FinishProof.missing(#"{"do":"done","saved":"relative"}"#)))
        #expect(!(await FinishProof.missing(#"{"do":"done","text":"\#(missing)"}"#)))
    }

    @Test func onlySomethingUnseenCounts() {
        var trail = Trail()
        let start = trail.leads(to: look("A"), outline: gray(0), after: [])
        let same = trail.leads(to: look("A"), outline: gray(0), after: ["click"])
        let other = trail.leads(to: look("B"), outline: gray(0), after: ["click"])
        let back = trail.leads(to: look("A"), outline: gray(0), after: ["click"])
        let switched = trail.leads(to: look("A", on: true), outline: gray(0), after: ["click"])
        #expect([start, same, other, back, switched] == [true, false, true, false, true])
    }

    @Test func aClockIsNotProgress() {
        var trail = Trail()
        _ = trail.leads(to: look("Sat 27 Dec 14:31"), outline: gray(0), after: [])
        let later = trail.leads(to: look("Sat 27 Dec 14:32"), outline: gray(0), after: ["click"])
        #expect(!later)
    }

    @Test func aMovingPictureOnlyCountsForSoLong() {
        // Nothing but the picture changes, as with a video behind a useless click.
        var trail = Trail()
        let counted = (0..<120).filter { trail.leads(to: look("A"), outline: frame($0), after: ["click"]) }.count
        #expect(counted == Trail.patience + 1)
    }

    @Test func drawingGoesOn() {
        // Different strokes with no words on the screen are real work.
        var trail = Trail()
        let counted = (0..<120).filter { trail.leads(to: look("A"), outline: frame($0), after: ["drag \($0)"]) }.count
        #expect(counted == 120)
    }
}

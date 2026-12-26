import CoreGraphics
import Foundation

/// The sharing panel as iOS described it on the phone. Nothing is pressed here.
@main struct ShareChecks {
    static func item(_ words: String, _ y: Double, x: Double = 0.2, w: Double = 0.6, on: Bool? = nil) -> ScreenItem {
        ScreenItem(words: words, box: CGRect(x: x, y: y, width: w, height: 0.05), control: true, on: on)
    }
    static func main() {
        let share = [item("Screen Sharing", 0.3), item("Kestrel", 0.4), item("Share Entire Screen", 0.6)]
        guard case .share(let spot) = SharePanel.read(share, app: "Kestrel") else { fatalError("share") }
        precondition(abs(spot.x - 0.5) < 0.001 && abs(spot.y - 0.625) < 0.001)
        // Never somebody else's panel, a page that only mentions it, or another order.
        precondition(SharePanel.read(share, app: "Other") == .gone)
        precondition(SharePanel.read([share[0], share[2]], app: "Kestrel") == .gone)
        precondition(SharePanel.read([share[2], share[1]], app: "Kestrel") == .gone)
        precondition(SharePanel.read([item("Screen Sharing", 0.8), item("Kestrel", 0.4), share[2]], app: "Kestrel") == .gone)
        precondition(SharePanel.read([], app: "Kestrel") == .gone)
        precondition(SharePanel.read([share[0], share[1], item("Stop Sharing", 0.6)], app: "Kestrel") == .close)
        guard case .microphone = SharePanel.read(share + [item("Microphone", 0.7, w: 0.2, on: false)], app: "Kestrel") else { fatalError("microphone") }
        guard case .share = SharePanel.read(share + [item("Microphone", 0.7, w: 0.2, on: true)], app: "Kestrel") else { fatalError("microphone on") }

        // As iPadOS 27 gave it in landscape on an iPad Pro: places on the 1024 x 1366
        // panel, over the upright 1366 x 1024. The share button is at 683, 586.
        func placed(_ words: String, _ x: Double, _ y: Double, _ w: Double, _ h: Double, on: Bool? = nil) -> ScreenItem {
            ScreenItem(words: words, box: CGRect(x: x / 1366, y: y / 1024, width: w / 1366, height: h / 1024), control: true, on: on)
        }
        let pad = [placed("Screen Sharing", 532.5, 536, 20.5, 294), placed("Kestrel", 464, 536, 52, 294),
                   placed("Share Entire Screen", 411.5, 536, 52, 294)]
        func held(_ turn: Int, rotates: Bool = true) -> ScreenPose {
            ScreenPose(id: 1, width: 2732, height: 2048, turn: turn, frameTurn: 0, screens: 1, rotates: rotates)
        }
        guard case .share(let there) = SharePanel.read(pad + [placed("Microphone", 160, 640.5, 91, 85, on: true)], app: "Kestrel", pose: held(3)) else { fatalError("landscape") }
        precondition(abs(there.x * 1366 - 683) < 0.5 && abs(there.y * 1024 - 586.5) < 0.5)
        guard case .microphone(let sound) = SharePanel.read(pad + [placed("Microphone", 160, 640.5, 91, 85, on: false)], app: "Kestrel", pose: held(3)) else { fatalError("landscape microphone") }
        precondition(abs(sound.x * 1366 - 683) < 0.5 && abs(sound.y * 1024 - 818.5) < 0.5)
        // Held the other way round, the same places are upside down: never pressed.
        precondition(SharePanel.read(pad, app: "Kestrel", pose: held(1)) == .gone)
        precondition(SharePanel.read(pad, app: "Kestrel", pose: held(3, rotates: false)) == .gone)
        precondition(SharePanel.read(pad, app: "Other", pose: held(3)) == .gone)
        // An upright panel reads as it always did.
        precondition(SharePanel.read(share, app: "Kestrel", pose: held(3)) == SharePanel.read(share, app: "Kestrel"))
        // Every turn undoes what a touch does.
        for turn in 0..<4 {
            let pose = ScreenPose(id: 1, width: 1000, height: 1000, turn: turn, frameTurn: 0, screens: 1, rotates: true)
            let spot = pose.touch(CGPoint(x: 0.3, y: 0.8))
            let back = pose.uprighted(CGRect(x: spot.x - 0.05, y: spot.y - 0.05, width: 0.1, height: 0.1))
            precondition(abs(back.midX - 0.3) < 0.001 && abs(back.midY - 0.8) < 0.001)
        }

        // Pressed once, waited for, closed once, and then left alone.
        var run = SharePresses()
        precondition(run.next(.gone, at: 100) == nil && !run.over)
        precondition(run.next(.share(spot), at: 100.1) == spot)
        precondition(run.next(.share(spot), at: 100.4) == nil && !run.over)
        precondition(run.next(.gone, at: 100.6) == nil && !run.over)
        precondition(run.next(.close, at: 101) == SharePanel.beside)
        precondition(run.next(.close, at: 101.2) == nil)
        precondition(run.next(.gone, at: 101.6) == nil && run.over)
        // A panel that doesn't react is its owner's after two tries.
        var stuck = SharePresses(), pressed = 0
        for tick in 0..<100 { if stuck.next(.share(spot), at: 200 + Double(tick) / 10) != nil { pressed += 1 } }
        precondition(pressed == 2 && stuck.over)
        print("Passed the sharing panel checks")
    }
}

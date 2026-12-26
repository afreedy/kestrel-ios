import Foundation

/// When the app opens its own microphone, and which of the two is listened to.
@main enum MicChecks {
    static func main() {
        plan()
        wakes()
        turns()
        levels()
        print("Passed the microphone checks")
    }

    static func plan() {
        // Where iOS cleans the shared microphone, or with headphones on, nothing opens.
        var plan = MicPlan()
        for tick in 0..<200 {
            precondition(plan.step(at: Double(tick) * 0.3, needed: false, running: false, heard: 0) == .keep)
        }
        // Needed: opened at once and left alone while it gives sound.
        precondition(plan.step(at: 100, needed: true, running: false, heard: 0) == .start)
        for tick in 1..<100 {
            let now = 100 + Double(tick) * 0.3
            precondition(plan.step(at: now, needed: true, running: true, heard: now - 0.02) == .keep)
        }
        // Headphones go on: closed. Off again: opened again.
        precondition(plan.step(at: 130, needed: false, running: true, heard: 130) == .stop)
        precondition(plan.step(at: 130.3, needed: false, running: false, heard: 130) == .keep)
        precondition(plan.step(at: 140, needed: true, running: false, heard: 130) == .start)

        // It gets two seconds to start. One that says it runs but gives nothing is opened anew.
        plan = MicPlan()
        precondition(plan.step(at: 10, needed: true, running: false, heard: 0) == .start)
        precondition(plan.step(at: 11.9, needed: true, running: true, heard: 0) == .keep)
        precondition(plan.step(at: 12.1, needed: true, running: true, heard: 0) == .start)

        // Refused every time, as iOS may do in the background: four tries, then no more.
        plan = MicPlan()
        var starts = [Double]()
        for tick in 0..<400 {
            let now = 50 + Double(tick) * 0.3
            if plan.step(at: now, needed: true, running: false, heard: 0) == .start { starts.append(now) }
        }
        precondition(starts.count == MicPlan.tries, "\(starts)")
        precondition(zip(starts, starts.dropFirst()).allSatisfy { $1 - $0 >= 2 }, "\(starts)")
        // Open but silent for good: after the last try it is closed, for the shared one.
        plan = MicPlan()
        var steps = [MicPlan.Step]()
        for tick in 0..<40 {
            let step = plan.step(at: 50 + Double(tick) * 0.3, needed: true, running: !steps.isEmpty && !steps.contains(.stop), heard: 0)
            if step != .keep { steps.append(step) }
        }
        precondition(steps == Array(repeating: .start, count: MicPlan.tries) + [.stop], "\(steps)")
        // Headphones on and off again is a fresh start.
        precondition(plan.step(at: 200, needed: false, running: false, heard: 0) == .keep)
        precondition(plan.step(at: 201, needed: true, running: false, heard: 0) == .start)

        // One that stops now and then, but works in between, never runs out of tries.
        plan = MicPlan()
        var now = 10.0, opened = 0
        for _ in 0..<12 {
            precondition(plan.step(at: now, needed: true, running: false, heard: 0) == .start)
            opened += 1
            for _ in 0..<40 { now += 0.3; precondition(plan.step(at: now, needed: true, running: true, heard: now) == .keep) }
            now += 0.3
        }
        precondition(opened == 12)
        // One that dies right after every start does run out.
        plan = MicPlan()
        now = 10
        opened = 0
        for _ in 0..<12 {
            if plan.step(at: now, needed: true, running: false, heard: 0) == .start { opened += 1 }
            for _ in 0..<8 { now += 0.3; _ = plan.step(at: now, needed: true, running: true, heard: now) }
            now += 0.3
        }
        precondition(opened == MicPlan.tries, "\(opened)")
    }

    static func wakes() {
        // Left alone while the own one runs, or while the shared one gives sound.
        var back = MicReturn()
        for tick in 0..<100 {
            let now = 10 + Double(tick) * 0.3
            precondition(!back.wakes(at: now, running: true, shared: 0))
            precondition(!back.wakes(at: now, running: false, shared: now - 0.1))
        }
        // Closed, and the shared one stays silent: at once, then every now and then.
        var woken = [Double]()
        for tick in 0..<20 {
            let now = 50 + Double(tick) * 0.3
            if back.wakes(at: now, running: false, shared: 40) { woken.append(now) }
        }
        precondition(woken.first == 50 && woken.count == 4, "\(woken)")
        // It came back for a moment only, which counts as silent again soon after.
        precondition(!back.wakes(at: 56, running: false, shared: 55.8))
        precondition(back.wakes(at: 56.5, running: false, shared: 55.8))
    }

    static func turns() {
        // Alone, every piece of the shared microphone counts.
        var mics = MicSwitch()
        for tick in 0..<50 { precondition(mics.takesShared(0.01, 960, at: 10 + Double(tick) * 0.02)) }
        // Both give sound: no word arrives twice.
        for tick in 0..<50 {
            let now = 11 + Double(tick) * 0.02
            mics.tookOwn(0.01, 960, at: now)
            precondition(!mics.takesShared(0.01, 960, at: now + 0.01))
        }
        // The own one falls silent at 11.98. The shared one takes over by itself, soon.
        var back: Double?
        for tick in 0..<50 {
            let now = 12 + Double(tick) * 0.02
            if mics.takesShared(0.01, 960, at: now), back == nil { back = now }
        }
        precondition(back.map { $0 - 11.98 < 0.45 } == true, "\(String(describing: back))")
        // And hands over again when the own one is back.
        mics.tookOwn(0.01, 960, at: 13)
        precondition(!mics.takesShared(0.01, 960, at: 13.01))
        precondition(mics.sharedAt == 13.01 && mics.ownAt == 13)
    }

    static func levels() {
        // The report has loudness and seconds, for each microphone that was used.
        var mics = MicSwitch()
        precondition(mics.note == nil)
        for tick in 0..<500 { _ = mics.takesShared(0.01, 960, at: Double(tick) * 0.02) }
        precondition(mics.note == "shared -20 dB, loudest -20 dB, 10 s", mics.note ?? "none")
        for tick in 0..<100 { mics.tookOwn(0.001, 960, at: Double(tick) * 0.02) }
        precondition(mics.note == "shared -20 dB, loudest -20 dB, 10 s · own -30 dB, loudest -30 dB, 2 s", mics.note ?? "none")
        // Mostly only the own one gets to a whole second.
        mics = MicSwitch()
        for tick in 0..<50 { mics.tookOwn(0.001, 960, at: Double(tick) * 0.02) }
        precondition(mics.note == "own -30 dB, loudest -30 dB, 1 s", mics.note ?? "none")
        let half = [Int16](repeating: 16_384, count: 960).withUnsafeBufferPointer { Data(buffer: $0) }
        precondition(abs(MicLevel.power(half) - 0.25) < 1e-9 && MicLevel.power(Data()) == 0)
    }
}

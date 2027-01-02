import CoreGraphics
import Foundation
import Testing
@testable import KestrelMac

@Suite struct AimTests {
    private let spot = CGPoint(x: 0.5, y: 0.5)
    private let here = CGRect(x: 0.4, y: 0.48, width: 0.2, height: 0.04)
    private let nextRow = CGRect(x: 0.4, y: 0.53, width: 0.2, height: 0.03)
    private let farAway = CGRect(x: 0.4, y: 0.1, width: 0.2, height: 0.04)

    private func lands(_ focus: MacAim.Focus, field: Bool = true) -> Bool { MacAim.lands(focus, at: spot, field: field) }

    @Test func aFieldThatKeptTheKeysIsNotTheOneThatWasClicked() {
        for box in [farAway, nextRow] {
            let focus = MacAim.Focus(editable: true, box: box)
            #expect(!lands(focus))
            #expect(MacAim.elsewhere(focus, from: spot, field: true))
        }
    }

    @Test func theClickedFieldIsRightAtOnce() {
        #expect(lands(.init(editable: true, box: here)))
        #expect(lands(.init(editable: true, box: nil, target: true)))
        #expect(lands(.init(editable: true, box: farAway, target: true)), "the page scrolled")
    }

    @Test func aClickMayOpenAFieldSomewhereElse() {
        #expect(lands(.init(editable: true, box: farAway, moved: true)), "a search button that opens its own field")
    }

    @Test func aLabelBesideItsFieldIsEnough() {
        #expect(lands(.init(editable: true, box: nextRow), field: false))
        #expect(!lands(.init(editable: true, box: farAway), field: false))
    }

    @Test func whatCannotBeToldNeverBlocksTyping() {
        #expect(lands(.init(editable: true, box: nil)))
        #expect(lands(.init(editable: true, box: CGRect(x: 0, y: 0, width: 0.001, height: 0.001))), "a hidden field that takes an editor's keys")
    }

    @Test func thePageAroundAFieldIsNotTheField() {
        let page = MacAim.Focus(editable: false, box: CGRect(x: 0, y: 0, width: 1, height: 1))
        #expect(!lands(page), "focus is still on its way")
        #expect(!MacAim.elsewhere(page, from: spot, field: true))
        #expect(lands(page, field: false))
    }
}

extension HandsEventsSafetyTests {
    /// Cancels as soon as the first event of `type` is out.
    private func cancelled(at type: CGEventType?, _ act: @escaping @Sendable () async -> MacAim.Posted) async -> (MacAim.Posted, [CGEventType]) {
        let lock = NSLock()
        var types = [CGEventType](), task: Task<MacAim.Posted, Never>?
        let result = await MacEvents.withEventSink({ event in
            lock.withLock {
                types.append(event.type)
                if event.type == type { task?.cancel() }
            }
        }) {
            let gate = AsyncStream<Void>.makeStream()
            let work = Task { for await _ in gate.stream { break }; return await act() }
            lock.withLock { task = work }
            if type == nil { work.cancel() }
            gate.continuation.yield(); gate.continuation.finish()
            return await work.value
        }
        return (result, lock.withLock { types })
    }

    @Test func aClickCancelledHalfwayMayHaveHappened() async {
        let (posted, types) = await cancelled(at: .leftMouseDown) { await MacEvents.click(at: .zero, kind: .left) }
        #expect(posted == .some)
        #expect(types.suffix(2) == [.leftMouseDown, .leftMouseUp])
        let (double, both) = await cancelled(at: .leftMouseDown) { await MacEvents.click(at: .zero, kind: .double) }
        #expect(double == .some)
        #expect(both.filter { $0 == .leftMouseDown }.count == 1, "the second click never went out")
    }

    @Test func aShortcutCancelledHalfwayMayHaveHappened() async {
        let (posted, types) = await cancelled(at: .keyDown) { await MacEvents.pressChord(MacKeys.Chord(keyCode: 1, flags: .maskCommand), times: 3) }
        #expect(posted == .some)
        #expect(types == [.keyDown, .keyUp])
    }

    @Test func aCoveredTargetIsNeverPressed() async {
        let (posted, types) = await cancelled(at: .null) { await MacEvents.click(at: .zero, kind: .left) { false } }
        #expect(posted == .none && types == [.mouseMoved])
    }

    @Test func nothingIsSentWhenItWasCancelledBefore() async {
        let (click, clicked) = await cancelled(at: nil) { await MacEvents.click(at: .zero, kind: .left) }
        #expect(click == .none && !clicked.contains(.leftMouseDown))
        let (moved, types) = await cancelled(at: .mouseMoved) { await MacEvents.click(at: .zero, kind: .left) }
        #expect(moved == .none && types == [.mouseMoved])
        let (keys, pressed) = await cancelled(at: nil) { await MacEvents.pressChord(MacKeys.Chord(keyCode: 1, flags: [])) }
        #expect(keys == .none && pressed.isEmpty)
    }
}

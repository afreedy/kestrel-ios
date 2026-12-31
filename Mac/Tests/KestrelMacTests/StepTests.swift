import Testing
@testable import KestrelMac

@Suite struct StepTests {
    @Test func readsSteps() throws {
        #expect(try MacStep.read(#"{"do":"click","on":"Save","kind":"double","expect":{"gone":"Save"}}"#).act == .click(.init(words: "Save"), .double))
        #expect(try MacStep.read(#"{"do":"menu","path":["File","New"]}"#).act == .menu(["File", "New"]))
        #expect(try MacStep.read(#"{"do":"drag","from":"a.txt","to":[500,500]}"#).act == .drag(from: .init(words: "a.txt"), to: .init(spot: .init(x: 0.5, y: 0.5))))
        #expect(try MacStep.read(#"{"do":"click","on":"Wi-Fi","set":"off"}"#).act == .set(.init(words: "Wi-Fi"), false))
    }
    @Test func refusesBadSteps() {
        for line in ["nope", #"{"do":"click"}"#, #"{"do":"url","url":"file:///etc/passwd"}"#, #"{"do":"click","at":[2000,1]}"#, #"{"do":"open","app":"/bin/sh"}"#] {
            #expect(throws: MacStep.Refused.self) { try MacStep.read(line) }
        }
    }
}

@Test func sketchesUseCurvesAndSeparateContours() throws {
    let step = try MacStep.read(#"{"do":"draw","shape":"sketch","path":"M20,10 L200 200 H600 V800 Z M300 320 Q500 350 510 300 C620 520 800 640 900 420"}"#)
    guard case .draw(.sketch(let sketch)) = step.act else { Issue.record("Missing sketch"); return }
    #expect(sketch.segments.count == 8)
    #expect(!step.acts)
    #expect(MacDrawing.guidanceOnly("Draw me a cat"))
    for path in ["M 1 3", "M1 2 Q 50 10", "M0 0 L1001 2", "M1 2 L-10 20", "L20 20", "M1 2 Z 5 6"] {
        #expect(throws: MacStep.Refused.self) { try MacSketch(path) }
    }
}

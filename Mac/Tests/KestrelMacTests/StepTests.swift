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

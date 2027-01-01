import CoreGraphics
import Foundation
import Testing
@testable import KestrelMac

@Suite @MainActor struct GuideTests {
    private func item(_ words: String, _ x: Double, _ y: Double, control: Bool = true) -> ScreenItem {
        ScreenItem(words: words, box: CGRect(x: x, y: y, width: 0.1, height: 0.02), control: control)
    }

    /// Read off this very Mac, so it always fits the version that runs the test.
    @Test func findsSettingsInWhatThisMacSearches() {
        let guides = MacGuides.settings()
        #expect(guides.count > 300)
        for guide in guides {
            let line = "{\"do\":\"url\",\"url\":\"\(guide.open ?? "")\"}"
            #expect((try? MacStep.read(line)) != nil, "\(line)")
        }
        #expect(!guides.contains { $0.path.contains { $0.contains("Extension") } })
        let index = GuideIndex(guides + GuidePack.named("mac").guides), start = ContinuousClock.now
        for (request, pane) in [("stop animations on my mac, reduce motion", "Accessibility"), ("require password after screen saver", "Lock Screen"), ("show input menu in the menu bar", "Keyboard"), ("add a printer", "Printers & Scanners"), ("open apps at login", "Login Items")] {
            let found = index.find(request)
            #expect(found.contains { $0.guide.path.first?.contains(pane) == true }, "\(request): \(found.map(\.guide.told))")
        }
        #expect((ContinuousClock.now - start) / 5 < .milliseconds(40))
        for request in ["reply to the last email", "what does this paragraph mean", "next slide"] { #expect(index.find(request).isEmpty, "\(request): \(index.find(request).map(\.guide.goal))") }
    }
    @Test func aMenuIsAGuideToo() throws {
        let guide = MacGuides.menu(["File", "Export as PDF…"], in: "Preview")
        #expect(guide.told == #"- Export as PDF… (menu): {"do":"menu","path":["File","Export as PDF…"]}"#)
        #expect(GuideIndex([guide]).find("export this as a pdf", app: "Preview").count == 1)
    }
    @Test func opensOnlyPagesOfSystemSettings() throws {
        #expect(try MacStep.read(#"{"do":"url","url":"x-apple.systempreferences:com.apple.Lock-Screen-Settings.extension?Password"}"#).act == .url(URL(string: "x-apple.systempreferences:com.apple.Lock-Screen-Settings.extension?Password")!))
        for bad in ["x-apple.systempreferences:", "x-apple.systempreferences:a b c", "x-apple.systempreferences:com.apple.x?a&b", "file:///etc/passwd", "javascript:alert(1)"] {
            #expect(throws: MacStep.Refused.self) { try MacStep.read(#"{"do":"url","url":"\#(bad)"}"#) }
        }
    }
    @Test func aNumberBecomesItsLabel() throws {
        let list = ScreenList(controls: [item("Delete", 0.1, 0.2), item("Delete", 0.1, 0.5), item("Save", 0.5, 0.8)], text: [], top: 0, most: 90)
        let step = try MacStep.read(#"{"do":"click","n":2}"#).named(by: list)
        guard case .click(let target, .left) = step.act else { Issue.record("Not a click"); return }
        #expect(target.words == "Delete" && abs((target.spot?.y ?? 0) - 0.51) < 0.001 && target.number == nil)
        #expect(step.line.contains(#""on":"Delete""#))
        #expect(throws: MacStep.Refused.self) { try MacStep.read(#"{"do":"click","n":9}"#).named(by: list) }
        #expect(try MacStep.read(#"{"do":"click","n":9,"on":"Save"}"#).named(by: list).act == .click(.init(words: "Save", spot: list.items[2].press(pad: false)), .left))
    }
    /// The same cases as in Tests/Flight/Plan.swift: one rule for a click, a switch and a field.
    @Test(arguments: ["click", "set", "type"]) func aNumberAndALabelThatDisagree(_ kind: String) throws {
        func row(_ words: String, _ y: Double, on: Bool? = nil) -> ScreenItem { ScreenItem(words: words, box: CGRect(x: 0.1, y: y, width: 0.3, height: 0.02), control: true, on: on) }
        let list = ScreenList(controls: [row("Edit", 0.1), row("Alarm", 0.2, on: false), row("Alarm", 0.3, on: false), row("Snooze", 0.4, on: false), row("Don't Save", 0.5), row("Row", 0.6), row("Row", 0.7)], text: [], top: 0, most: 90)
        func aim(_ number: Int, _ words: String) throws -> MacStep.Target {
            let line = switch kind {
            case "set": #"{"do":"click","n":\#(number),"on":"\#(words)","set":"on"}"#
            case "type": #"{"do":"type","text":"x","n":\#(number),"into":"\#(words)"}"#
            default: #"{"do":"click","n":\#(number),"on":"\#(words)"}"#
            }
            switch try MacStep.read(line).named(by: list).act {
            case .click(let target, _), .set(let target, _): return target
            case .type(_, let target?, _, _): return target
            default: throw MacStep.Refused(why: "Not aimed")
            }
        }
        #expect(throws: MacStep.Refused(why: #"Number 2 is "Alarm", not "Delete all"."#)) { try aim(2, "Delete all") }
        #expect(ScreenList.near("Add", "十") && !ScreenList.near("Add", "9") && !ScreenList.near("八", "十"))
        #expect(throws: MacStep.Refused.self) { try aim(2, "Row") }
        #expect(throws: MacStep.Refused.self) { try aim(5, "Save") }
        #expect(try aim(1, "Snooze").words == "Snooze")
        #expect(try abs((aim(3, "Alarm").spot?.y ?? 0) - 0.31) < 0.001)
        #expect(try abs((aim(3, "bell icon").spot?.y ?? 0) - 0.31) < 0.001)
        #expect(try aim(1, "Edit list").words == "Edit" && aim(1, "Edit").number == nil)
    }
    @Test func theRulesCallTheListAnAid() {
        let rules = MacPrompt.rules()
        #expect(!rules.contains("it isn't there: choose") && rules.contains("can be incomplete") && rules.contains("For what you see but isn't listed"))
    }
}

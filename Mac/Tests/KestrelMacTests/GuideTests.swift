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
        #expect(try MacStep.read(#"{"do":"click","n":9,"on":"Save"}"#).named(by: list).act == .click(.init(words: "Save"), .left))
    }
}

import Foundation
import Testing
@testable import KestrelMac

struct UpdateTests {
    private func folder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "kestrel-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
    @Test func aDownloadHasToBeExactlyTheOneThatWasSigned() async throws {
        let at = try folder()
        defer { try? FileManager.default.removeItem(at: at) }
        let made = at.appending(path: "made.dmg")
        try Data("kestrel".utf8).write(to: made)
        let sum = "a30ba36d6d33fd0b5a4d6f8c8cb5c4fe5ab4ef06ee3efa0f64f1ee6cf8b4f7f5"
        await #expect(throws: MacUpdate.Fault.self) { _ = try await MacUpdate.download(.init(url: made, sha256: sum, size: 7)) { _ in } }
        await #expect(throws: MacUpdate.Fault.self) { _ = try await MacUpdate.download(.init(url: made, sha256: sum, size: 8)) { _ in } }
    }
    @Test func anAppSignedBySomeoneElseIsRefused() throws {
        var rule: SecRequirement?
        #expect(SecRequirementCreateWithString("identifier \"io.github.afreedy.kestrel.mac\"" as CFString, [], &rule) == errSecSuccess)
        #expect(!MacUpdate.signed(URL(fileURLWithPath: "/System/Applications/Calculator.app"), as: try #require(rule)))
    }
    @Test func aCopyThatCannotBeReplacedSaysSo() {
        #expect(MacUpdate.trouble(URL(fileURLWithPath: "/System/Applications/Calculator.app")) != nil)
        #expect(MacUpdate.trouble(URL(fileURLWithPath: "/private/var/folders/x/AppTranslocation/y/d/Kestrel.app")) != nil)
    }
    @Test func theNewAppTakesThePlaceOfTheOldOne() throws {
        let at = try folder()
        defer { try? FileManager.default.removeItem(at: at) }
        let old = at.appending(path: "Kestrel.app"), stage = at.appending(path: "stage"), new = stage.appending(path: "Kestrel.app")
        for (app, text) in [(old, "old"), (new, "new")] {
            try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
            try Data(text.utf8).write(to: app.appending(path: "which"))
        }
        try MacUpdate.swap(new, into: old)
        #expect(try String(contentsOf: old.appending(path: "which"), encoding: .utf8) == "new")
        #expect(!FileManager.default.fileExists(atPath: stage.path))
        #expect(throws: (any Error).self) { try MacUpdate.swap(new, into: old) }
        #expect(FileManager.default.fileExists(atPath: old.path))
    }
}

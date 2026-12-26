import Foundation
import Testing
@testable import KestrelMac

@MainActor
@Suite struct AccountTests {
    private let list = [
        MacAccount(maker: "codex", service: "Codex", account: "main", name: "Personal"),
        MacAccount(maker: "codex", service: "Codex", account: "work", name: "Work"),
        MacAccount(maker: "claude", service: "Claude Code", account: "main", name: "Main"),
    ]

    @Test func offersOnlyServicesWithAChoice() {
        #expect(AccountDesk.offered(MacAccounts(known: list)) == ["codex"])
        #expect(AccountDesk.offered(MacAccounts()) == [])
    }

    @Test func aPickedAccountThatHasGoneCanBeReplaced() {
        let accounts = MacAccounts(known: [list[0], list[2]], chosen: ["codex": "work"])
        #expect(accounts.use("codex") == nil)
        #expect(AccountDesk.offered(accounts) == ["codex"])
    }

    @Test func keepsTheModelUnlessTheNewAccountLacksIt() {
        let models = [ModelChoice(id: "claude:sonnet", name: "Sonnet"), ModelChoice(id: "codex:b", name: "B")]
        #expect(AccountDesk.model("codex:b", for: "codex", in: models) == "codex:b")
        #expect(AccountDesk.model("codex:a", for: "codex", in: models) == "codex:b")
        #expect(AccountDesk.model("claude:sonnet", for: "codex", in: models) == "claude:sonnet")
        #expect(AccountDesk.model("codex:a", for: "codex", in: []) == "codex:a", "a failed list changes nothing")
    }
}

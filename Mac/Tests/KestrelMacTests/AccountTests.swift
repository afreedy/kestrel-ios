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
        let signed = AccountDesk.signed(MacAccounts(known: list, chosen: ["codex": "gone", "claude": "main"]), list)
        #expect(signed.chosen["codex"] == nil, "a pick that was signed out is dropped")
        #expect(AccountDesk.model("codex:b", for: "codex", in: models) == "codex:b")
        #expect(AccountDesk.model("codex:a", for: "codex", in: models) == "codex:b")
        #expect(AccountDesk.model("claude:sonnet", for: "codex", in: models) == "claude:sonnet")
        #expect(AccountDesk.model("codex:a", for: "codex", in: []) == "codex:a", "a failed list changes nothing")
    }
}

@Suite struct SignInTests {
    private let one = MacAccount(maker: "codex", service: "Codex", account: "main", name: "Main", email: "a@example.com", plan: "Plus")

    @Test func aRowSaysWhereItsSignInIs() {
        func note(_ list: [MacAccount], _ step: String? = nil, for maker: String = "codex") -> String {
            SignInRows.note("P", maker: "codex", signedIn: list, now: step.map { .init(maker: maker, step: $0, url: nil) })
        }
        #expect(note([]) == "P")
        #expect(note([one]) == "a@example.com")
        #expect(note([one, one]) == "2 accounts")
        #expect(note([], "browser").contains("browser"))
        #expect(note([], "noinstall").contains("installed"))
        #expect(note([], "browser", for: "claude") == "P", "another service's sign-in isn't this one's")
    }

    @Test func theFirstModelComesFromWhatIsSignedIn() {
        let models = ["claude:sonnet", "codex:gpt-6.3-nova", "codex:gpt-6.3-astra"].map { ModelChoice(id: $0, name: $0, maker: "", efforts: []) }
        #expect(AccountDesk.usual(models, for: [one]) == "codex:gpt-6.3-astra")
        #expect(AccountDesk.usual(models, for: []) == nil)
    }
}

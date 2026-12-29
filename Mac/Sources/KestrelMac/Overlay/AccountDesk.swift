import Foundation

/// Where Settings gets the sign-ins it offers and keeps the one that is picked.
/// Every request reads the choice as it is sent, so a new one counts from the next step.
@MainActor
struct AccountDesk {
    var saved: () -> MacAccounts
    /// Nil when the bridge couldn't be asked, which says nothing about who is signed in.
    var fetch: @Sendable () async -> [MacAccount]?
    var keep: (MacAccounts) -> Void
    /// Starts signing in to a service, or with nil says how that is going.
    var signIn: (String?) async throws -> MacBrain.SignIn? = { _ in nil }
    var cancel: () async throws -> Void = {}
    var signOut: (MacAccount) async throws -> Void = { _ in }
    /// Makes sure the model in use belongs to a service that is signed in.
    var settle: ([MacAccount]) async -> Void = { _ in }

    static func live(_ brain: MacBrain) -> Self {
        AccountDesk(
            saved: { MacAccounts.saved },
            fetch: { await brain.accounts() },
            keep: { MacAccounts.saved = $0 },
            signIn: { try await brain.signIn($0) },
            cancel: { try await brain.cancelSignIn() },
            signOut: { try await brain.signOut($0) },
            settle: { await brain.settle(on: $0) }
        )
    }
    /// Demos never touch the owner's own choice.
    static func pretend(_ list: [MacAccount]) -> AccountDesk {
        AccountDesk(saved: { MacAccounts(known: list) }, fetch: { list }, keep: { _ in })
    }

    /// Services with something to choose: several sign-ins, or a picked one that has gone.
    static func offered(_ accounts: MacAccounts) -> [String] {
        accounts.makers.filter { accounts.use($0)?.several ?? true }
    }

    /// What is signed in now. A pick that has gone is dropped, so the service's other account is used.
    static func signed(_ accounts: MacAccounts, _ list: [MacAccount]) -> MacAccounts {
        MacAccounts(known: list, chosen: accounts.chosen.filter { maker, id in list.contains { $0.maker == maker && $0.account == id } })
    }
    /// The model to begin with, from the services that are signed in.
    nonisolated static func usual(_ list: [ModelChoice], for accounts: [MacAccount]) -> String? {
        let open = list.map(\.id).filter { id in accounts.contains { id.hasPrefix($0.maker + ":") } }
        return ["claude:sonnet", "codex:gpt-6.3-astra"].first(where: open.contains) ?? open.first { $0.contains("sonnet") || $0.contains("astra") } ?? open.first
    }

    /// The model to use once `maker` answers from another account, which may not have the same ones.
    static func model(_ now: String, for maker: String, in list: [ModelChoice]) -> String {
        guard now.hasPrefix(maker + ":"), !list.contains(where: { $0.id == now }) else { return now }
        return list.first { $0.id.hasPrefix(maker + ":") }?.id ?? now
    }
}

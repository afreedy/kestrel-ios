import Foundation

/// Where Settings gets the sign-ins it offers and keeps the one that is picked.
/// Every request reads the choice as it is sent, so a new one counts from the next step.
@MainActor
struct AccountDesk {
    var saved: () -> MacAccounts
    var fetch: @Sendable () async -> [MacAccount]
    var keep: (MacAccounts) -> Void

    static func live(_ brain: MacBrain) -> Self {
        AccountDesk(
            saved: { MacAccounts.saved },
            fetch: { await brain.accounts() },
            keep: { MacAccounts.saved = $0 }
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

    /// The model to use once `maker` answers from another account, which may not have the same ones.
    static func model(_ now: String, for maker: String, in list: [ModelChoice]) -> String {
        guard now.hasPrefix(maker + ":"), !list.contains(where: { $0.id == now }) else { return now }
        return list.first { $0.id.hasPrefix(maker + ":") }?.id ?? now
    }
}

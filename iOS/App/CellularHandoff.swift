import AppIntents
import Foundation

/// Shortcuts receives only the ticket for the call that requested the handoff.
@MainActor final class CellularHandoff {
    static let preference = "flight.cellularShortcut"
    static let name = "Kestrel Cellular Start"
    static let shared = CellularHandoff()

    static var enabled: Bool { UserDefaults.standard.bool(forKey: preference) }

    private enum Stage { case offered, claimed, ready, restored }
    private struct Attempt {
        let id: UUID
        let expires: ContinuousClock.Instant
        var stage: Stage = .offered
    }
    private var attempt: Attempt?

    static func url(for id: UUID) -> URL {
        var url = URLComponents()
        url.scheme = "shortcuts"
        url.host = "run-shortcut"
        url.queryItems = [.init(name: "name", value: name), .init(name: "input", value: "text"),
                          .init(name: "text", value: id.uuidString)]
        return url.url!
    }

    func offer(_ id: UUID, for duration: Duration = .seconds(25)) {
        attempt = Attempt(id: id, expires: .now + duration)
    }

    func claim(_ token: String) -> Bool {
        guard let current = attempt, UUID(uuidString: token) == current.id,
              current.stage == .offered, .now < current.expires
        else { return false }
        attempt?.stage = .claimed
        return true
    }

    func claimed(_ id: UUID) -> Bool {
        guard let attempt, attempt.id == id else { return false }
        return attempt.stage != .offered
    }

    func controlsReady(_ id: UUID) {
        guard attempt?.id == id, attempt?.stage == .claimed else { return }
        attempt?.stage = .ready
    }

    func waitForControls(_ token: String, for duration: Duration = .seconds(22)) async {
        guard let id = UUID(uuidString: token) else { return }
        let deadline = ContinuousClock.now + duration
        while attempt?.id == id, attempt?.stage == .claimed, .now < deadline {
            do { try await Task.sleep(for: .milliseconds(100)) }
            catch { return }
        }
    }

    func restored(_ token: String) {
        guard let id = UUID(uuidString: token), claimed(id) else { return }
        attempt?.stage = .restored
    }

    func waitingForRestore(_ id: UUID) -> Bool {
        claimed(id) && attempt?.stage != .restored
    }

    func end(_ id: UUID) {
        if attempt?.id == id { attempt = nil }
    }
}

struct ConfirmCellularStart: AppIntent {
    static let title: LocalizedStringResource = "Confirm Kestrel Cellular Start"
    static let description = IntentDescription("Checks whether Kestrel requested this cellular shortcut.")
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication
    static var allowedExecutionTargets: IntentExecutionTargets { .main }

    @Parameter(title: "Call Ticket") var ticket: String

    @MainActor func perform() async throws -> some IntentResult & ReturnsValue<Bool> {
        .result(value: CellularHandoff.shared.claim(ticket))
    }
}

struct WaitForCellularControls: AppIntent {
    static let title: LocalizedStringResource = "Wait for Kestrel Controls"
    static let description = IntentDescription("Opens Kestrel and waits briefly for controls so Shortcuts can restore the network afterward.")
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication
    static var allowedExecutionTargets: IntentExecutionTargets { .main }
    static var supportedModes: IntentModes { .foreground(.immediate) }

    @Parameter(title: "Call Ticket") var ticket: String

    @MainActor func perform() async throws -> some IntentResult {
        await CellularHandoff.shared.waitForControls(ticket)
        // Return normally even when controls fail. The next action turns
        // Airplane Mode off regardless of the call's outcome.
        return .result()
    }
}

struct FinishCellularStart: AppIntent {
    static let title: LocalizedStringResource = "Finish Kestrel Cellular Start"
    static let description = IntentDescription("Returns to Kestrel after Shortcuts turns Airplane Mode off.")
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication
    static var allowedExecutionTargets: IntentExecutionTargets { .main }
    static var supportedModes: IntentModes { .foreground(.immediate) }

    @Parameter(title: "Call Ticket") var ticket: String

    @MainActor func perform() async throws -> some IntentResult {
        CellularHandoff.shared.restored(ticket)
        return .result()
    }
}

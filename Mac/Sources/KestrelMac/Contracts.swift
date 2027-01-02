import AppKit
import Observation

// The seams between Hands, Voice and Overlay. Change these only through the lead.

/// Set as `.eventSourceUserData` on every event Kestrel posts, so its own clicks
/// are never mistaken for the owner taking over.
let kestrelEventMark: Int64 = 0x4B45_5354

/// One look at the display Kestrel is working on.
struct MacLook: @unchecked Sendable {
    var image: CGImage
    /// Text and controls. Boxes are fractions of the display from its top left corner.
    var items: [ScreenItem]
    /// The display in global points, origin at the top left of the main display (CGEvent space).
    var display: CGRect
    var app: String
    var window: String?
    /// The focused field's label or role, if any.
    var focus: String?
    var jpeg: (data: Data, width: Int, height: Int)? = nil
    var outline: [UInt8]? = nil
    var scene: MacScene? = nil
    /// Whether the app described everything it shows, at the moment of the picture.
    var whole = true
    /// What the hands keep with this picture, so a step is aimed by the one its plan was made from.
    var source: AnyObject? = nil
    /// What the owner selected in the app, unless it is a password.
    var selection: String? = nil
    /// The other apps that are open, and which display this is when there are several.
    var open = [String]()
    var place: String? = nil
}

extension MacLook {
    /// The same things by number, for the model.
    var list: ScreenList {
        let list = ScreenList(controls: items.filter(\.control), text: items.filter { !$0.control }, top: 0, most: 90)
        return whole ? list : list.partial()
    }
}

/// What came of one step.
enum MacOutcome: Equatable, Sendable {
    /// Done, and the Mac itself showed it.
    case did(String), already(String)
    /// It was sent. Nothing was there to check it by.
    case sent(String)
    /// Nothing was sent.
    case held(String)
    /// It was sent, and the screen isn't what was expected.
    case unsure(String)
    /// The plan goes on.
    var fine: Bool { switch self { case .did, .already, .sent: true; default: false } }
    /// Seen to have worked. Only this teaches Kestrel anything.
    var verified: Bool { switch self { case .did, .already: true; default: false } }
    var note: String { switch self { case .did(let n), .already(let n), .sent(let n), .held(let n), .unsure(let n): n } }
}

/// Eyes and hands. Built in Hands/ as `MacBody`.
@MainActor protocol MacBodyControl: AnyObject {
    func look() async throws -> MacLook
    func planningLook() async throws -> MacLook
    /// The look the next steps were planned from. Another one may have been taken since.
    func use(_ look: MacLook)
    /// Runs one step and its check. Stops quickly when the task is cancelled.
    func run(_ step: MacStep) async -> MacOutcome
    func annotate(_ drawing: MacDrawing, in look: MacLook?) async -> MacOutcome
    func clearDrawings()
    var acceptsLocalCommands: Bool { get }
    func runLocal(_ command: MacCommand) async -> MacOutcome
    var foregroundToken: String? { get }
    var foregroundBundle: String? { get }
    /// Lightweight active app/window details for zero-LLM handoff packaging.
    var handoffContextDetails: [String] { get }
    /// Where Kestrel's pointer is going, in global top-left points, before each click.
    var onPoint: ((CGPoint, MacPointing) -> Void)? { get set }
}
extension MacBodyControl {
    func planningLook() async throws -> MacLook { try await look() }
    func use(_ look: MacLook) {}
    func annotate(_ drawing: MacDrawing, in look: MacLook?) async -> MacOutcome { .held("Drawing is unavailable.") }
    func clearDrawings() {}
    var acceptsLocalCommands: Bool { false }
    var foregroundToken: String? { nil }
    var foregroundBundle: String? { nil }
    var handoffContextDetails: [String] { [] }
    func runLocal(_ command: MacCommand) async -> MacOutcome {
        guard case .step(let step) = command else { return .held("That command needs the foreground app.") }
        return await run(step)
    }
}
enum MacPointing: Equatable, Sendable { case move, press, drag, type }

/// Ears, voice and brain. Built in Voice/ as `MacCall`.
@MainActor protocol MacCallControl: AnyObject {
    func start() async
    func hangUp()
    /// Typed instead of said.
    func say(_ text: String)
    /// Picks up a task handed off from another paired device.
    func continueHandoff(_ handoff: TaskHandoff)
    func pause()
    func resume()
    var muted: Bool { get set }
    /// The owner has the text field open. Nothing is sent meanwhile, or their keys and Kestrel's would mix.
    var composing: Bool { get set }
}
extension MacCallControl {
    var composing: Bool { get { false } set {} }
    func continueHandoff(_ handoff: TaskHandoff) {
        say(handoff.continuationPrompt())
    }
}

/// What the overlay shows. Voice/ writes it, Overlay/ only reads it.
@MainActor @Observable final class CallState {
    enum Phase: Equatable { case idle, starting, listening, thinking, acting, paused, speaking, failed(String) }
    var phase = Phase.idle
    /// What is being said, as it is written down.
    var heard = ""
    /// The step under way, such as "Click Save".
    var step = ""
    /// Kestrel's last answer or question.
    var reply = ""
    /// Goes up with every finished step. The bird flicks its wings.
    var steps = 0
    /// How loud the owner is, 0 to 1.
    var level = 0.0
    var muted = false
    /// Kestrel's own pointer, in global top-left points. Nil hides it.
    var pointer: CGPoint?
    var pointing = MacPointing.move
    init() {}
    var live: Bool { switch phase { case .idle, .failed: false; default: true } }
}

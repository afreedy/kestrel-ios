import CoreGraphics
import Foundation

/// Identifies iPad vs iPhone without touching UIKit or MainActor, so background
/// capture, driver, and offline macOS tests share one thread-safe check.
enum DeviceForm {
    static let pad: Bool = {
        if let sim = ProcessInfo.processInfo.environment["SIMULATOR_MODEL_IDENTIFIER"], !sim.isEmpty {
            return sim.hasPrefix("iPad")
        }
        var size = 0
        guard sysctlbyname("hw.machine", nil, &size, nil, 0) == 0, (1..<256).contains(size) else { return false }
        var bytes = [CChar](repeating: 0, count: size)
        guard sysctlbyname("hw.machine", &bytes, &size, nil, 0) == 0 else { return false }
        return String(cString: bytes).hasPrefix("iPad")
    }()
    static var name: String { pad ? "iPad" : "iPhone" }
    static var os: String { pad ? "iPadOS" : "iOS" }
}

/// The lit screen of this device. An iPhone Duo has two, and an iPad rotates
/// freely; in both cases the touch panel keeps its own frame when the picture turns.
struct ScreenPose: Equatable, Sendable, Decodable {
    let id: Int
    /// The panel in pixels, in its own frame.
    let width: Int
    let height: Int
    /// Quarter turns clockwise that map upright touches onto the hardware digitizer.
    let turn: Int
    /// Quarter turns clockwise from the framebuffer's own orientation to upright (currentOrientation).
    var frameTurn: Int? = nil
    /// The device's own screens.
    let screens: Int
    /// True when a single-screen device rotates freely (iPad).
    var rotates: Bool = false

    private enum CodingKeys: String, CodingKey { case id, width, height, turn, frameTurn, screens }

    var folds: Bool { screens > 1 }
    /// Whether capture, touches and supervision must follow screen or orientation changes.
    var adapts: Bool { folds || rotates }
    /// Quarter turns for the captured picture: iPadOS rotates nativeSize/framebuffer in place
    /// (currentOrientation = rot0) while keeping the digitizer in nativeOrientation (e.g. rot270).
    var pictureTurn: Int { (rotates && !folds) ? (frameTurn ?? turn) : turn }
    var panel: CGSize { CGSize(width: width, height: height) }
    /// The screen as its owner sees it.
    var upright: CGSize { pictureTurn % 2 == 0 ? panel : CGSize(width: height, height: width) }
    /// The upright screen with its longer side at most `limit`, in even pixels.
    func size(within limit: CGFloat) -> CGSize {
        let scale = min(1, limit / max(upright.width, upright.height))
        func even(_ side: CGFloat) -> CGFloat { max(2, (side * scale / 2).rounded() * 2) }
        return CGSize(width: even(upright.width), height: even(upright.height))
    }
    /// Where a point of the upright screen is on the panel, both as fractions.
    /// Measured on an iPhone Duo by DIYgod/pinky and pymobiledevice3.
    func touch(_ p: CGPoint) -> CGPoint {
        switch turn & 3 {
        case 1: return CGPoint(x: p.y, y: 1 - p.x)
        case 2: return CGPoint(x: 1 - p.x, y: 1 - p.y)
        case 3: return CGPoint(x: 1 - p.y, y: p.x)
        default: return p
        }
    }
    /// The reverse of `touch`, for a control iPadOS placed on the panel instead of
    /// the upright screen. Its own pages do that in landscape, while still giving
    /// the upright size, so the fractions came from the wrong sides.
    func uprighted(_ box: CGRect) -> CGRect {
        let sides = turn % 2 == 0 || upright.height <= 0 || upright.width <= 0 ? 1 : upright.width / upright.height
        let b = CGRect(x: box.minX * sides, y: box.minY / sides, width: box.width * sides, height: box.height / sides)
        switch turn & 3 {
        case 1: return CGRect(x: 1 - b.maxY, y: b.minX, width: b.height, height: b.width)
        case 2: return CGRect(x: 1 - b.maxX, y: 1 - b.maxY, width: b.width, height: b.height)
        case 3: return CGRect(x: b.minY, y: 1 - b.maxX, width: b.height, height: b.width)
        default: return box
        }
    }
    /// For the report: numbers and fixed words only.
    var note: String { "\(screens) · using \(id) · \(width)x\(height) turned \(turn)" }
}

/// Finds the lit screen in a shared frame. iOS may hand over the panel's own
/// frame of a turned screen, a turned one, or one with bars around it after a
/// fold. Only shapes are compared. Origins are at the top left.
enum ScreenFit {
    struct Plan: Equatable {
        var crop: CGRect
        /// Quarter turns clockwise.
        var turn: Int
    }
    /// For the report: how iOS described a frame and what was made of it.
    static func note(_ size: CGSize, marked: Int, content: [CGRect], plan: Plan) -> String {
        func text(_ size: CGSize) -> String { "\(Int(size.width.rounded()))x\(Int(size.height.rounded()))" }
        let part = content.last.map { "\(text($0.size)) at \(Int($0.minX.rounded())),\(Int($0.minY.rounded()))" } ?? "none"
        return "\(text(size)) marked \(marked) part \(part) · used \(text(plan.crop.size)) at " +
            "\(Int(plan.crop.minX.rounded())),\(Int(plan.crop.minY.rounded())) turned \(plan.turn)"
    }
    /// `marked` is the turn iOS attached to the frame. `content` lists what it
    /// may mean by the part in use. `dark` tells whether a part is plain black.
    static func plan(_ size: CGSize, marked: Int, content: [CGRect], pose: ScreenPose,
                     dark: (CGRect) -> Bool) -> Plan {
        let full = CGRect(origin: .zero, size: size)
        func turn(_ shape: CGSize) -> Int? {
            if marked != 0 {
                let turned = marked % 2 == 0 ? shape : CGSize(width: shape.height, height: shape.width)
                return alike(turned, pose.upright) ? marked : nil
            }
            // An unmarked frame in the panel's shape is the panel's own.
            if alike(shape, pose.panel) { return pose.pictureTurn }
            return alike(shape, pose.upright) ? 0 : nil
        }
        for part in content + [full] {
            let part = part.intersection(full.insetBy(dx: -2, dy: -2)).intersection(full)
            guard part.width * part.height >= size.width * size.height * 0.2 else { continue }
            if let turn = turn(part.size) { return Plan(crop: part, turn: turn) }
        }
        for shape in [pose.panel, pose.upright] {
            let part = fitted(shape, in: full), bars = bars(around: part, in: full)
            if !bars.isEmpty, bars.allSatisfy(dark), let turn = turn(part.size) { return Plan(crop: part, turn: turn) }
        }
        // Stretched to the frame. Fractions of it still match the screen.
        if marked != 0 { return Plan(crop: full, turn: marked) }
        let sideways = (size.width > size.height) != (pose.panel.width > pose.panel.height)
        return Plan(crop: full, turn: pose.pictureTurn % 2 != 0 && sideways ? 0 : pose.pictureTurn)
    }
    static func alike(_ a: CGSize, _ b: CGSize) -> Bool {
        guard a.width > 0, a.height > 0, b.width > 0, b.height > 0 else { return false }
        return abs(a.width * b.height / (a.height * b.width) - 1) < 0.012
    }
    /// `shape` as large as it fits, in the middle.
    static func fitted(_ shape: CGSize, in frame: CGRect) -> CGRect {
        let scale = min(frame.width / shape.width, frame.height / shape.height)
        let size = CGSize(width: shape.width * scale, height: shape.height * scale)
        return CGRect(x: frame.midX - size.width / 2, y: frame.midY - size.height / 2, width: size.width, height: size.height)
    }
    private static func bars(around part: CGRect, in frame: CGRect) -> [CGRect] {
        [CGRect(x: frame.minX, y: frame.minY, width: part.minX - frame.minX, height: frame.height),
         CGRect(x: part.maxX, y: frame.minY, width: frame.maxX - part.maxX, height: frame.height),
         CGRect(x: frame.minX, y: frame.minY, width: frame.width, height: part.minY - frame.minY),
         CGRect(x: frame.minX, y: part.maxY, width: frame.width, height: frame.maxY - part.maxY)]
            .filter { $0.width >= 2 && $0.height >= 2 }
    }
    /// The part of a call's picture that shows the screen, as fractions. A call
    /// keeps its size, so after a fold the other screen gets bars around it.
    static func area(of screen: CGSize, in picture: CGSize) -> CGRect {
        let whole = CGRect(x: 0, y: 0, width: 1, height: 1)
        guard picture.width > 0, picture.height > 0, screen.width > 0, screen.height > 0, !alike(screen, picture) else { return whole }
        let part = fitted(screen, in: CGRect(origin: .zero, size: picture))
        return CGRect(x: part.minX / picture.width, y: part.minY / picture.height,
                      width: part.width / picture.width, height: part.height / picture.height)
    }
}

import CoreGraphics
import Foundation

/// An overlay instruction. All coordinates use the current picture's 0–1 space.
enum MacDrawing: Equatable, Sendable {
    enum Shape: String, Sendable { case circle, highlight, arrow, pen, label, sketch }

    case target(Shape, MacStep.Target)
    case area(Shape, CGRect)
    case path(Shape, [CGPoint])
    case label(String, CGPoint)
    case sketch(MacSketch)

    var shape: Shape {
        switch self {
        case .target(let shape, _), .area(let shape, _), .path(let shape, _): shape
        case .label: .label
        case .sketch: .sketch
        }
    }

    static func requestedShape(_ words: String) -> Shape? {
        let command = RouteMemory.key(words)
        if command.hasPrefix("circle ") || command.hasPrefix("draw a circle around ") { return .circle }
        if command.hasPrefix("highlight ") { return .highlight }
        if ["draw ", "sketch ", "doodle "].contains(where: command.hasPrefix),
           command.contains("screen") || ![" in ", " into ", " inside ", " onto "].contains(where: command.contains) {
            return .sketch
        }
        return nil
    }

    static func visualInstruction(_ shape: Shape) -> String {
        if shape == .sketch {
            return """
            Sketch the requested subject directly over the current screen. Make a recognisable drawing, with connected outlines, curves and interior details. Choose a clear area, respect the screen aspect ratio and the requested position. Use a single compact path with multiple M commands for separate strokes, or stream several paths for intricate drawings. Use absolute 0–1000 coordinates only. End with {"do":"done"}.
            """
        }
        return """
        Mark the visual target in the current screenshot. Locate it by appearance. For a thumbnail surround the picture itself, excluding its filename.
        Emit {"do":"draw","shape":"\(shape.rawValue)","from":[x1,y1],"to":[x2,y2]} with actual numbers in the 0–1000 grid (top left and bottom right with a small margin), then {"do":"done"}.
        Never use "on" for a visual description. If you cannot identify the target, ask which one.
        """
    }

    /// A short, explicit label can be resolved without calling the model.
    static func direct(_ words: String) -> MacStep? {
        let command = RouteMemory.key(words)
        if ["clear drawings", "clear annotations", "erase drawings", "erase annotations"].contains(command) {
            return MacStep(act: .clearDrawings)
        }
        guard !words.contains("?") else { return nil }
        for shape in [Shape.circle, .highlight] {
            let prefix = shape.rawValue + " "
            guard command.hasPrefix(prefix) else { continue }
            var name = String(command.dropFirst(prefix.count))
            if name.hasPrefix("the ") { name.removeFirst(4) }
            if name.hasSuffix(" button"), name.count > 7 { name.removeLast(7) }
            let pieces = name.split(separator: " ")
            let visualWords: Set<Substring> = [
                "image", "images", "picture", "pictures", "photo", "photos", "thumbnail", "thumbnails",
                "icon", "icons", "logo", "avatar", "graphic", "illustration", "emoji", "symbol",
                "object", "person", "face", "chart", "graph", "drawing", "screenshot"
            ]
            guard visualWords.isDisjoint(with: pieces) else { return nil }
            let contextWords: Set<Substring> = ["and", "then", "here", "there", "this", "that", "on", "in", "where", "which", "every", "biggest", "largest", "smallest", "first", "second", "last"]
            guard (1...5).contains(pieces.count), name.count <= 80,
                  !pieces.contains(where: contextWords.contains) else { return nil }
            return MacStep(act: .draw(.target(shape, .init(words: name))))
        }
        return nil
    }

    static func guidanceOnly(_ words: String) -> Bool {
        let command = RouteMemory.key(words)
        return requestedShape(words) != nil || direct(words) != nil || [
            "circle ", "highlight ", "annotate ", "mark ", "point to ", "point out ",
            "show me where ", "show where ", "show me how ", "teach me ", "walk me through ", "guide me ",
            "where do i click", "where should i click", "draw on my screen", "draw on the screen"
        ].contains(where: command.hasPrefix)
    }
}

/// Screen identity alongside a capture. Same-app window changes and monitor
/// moves invalidate coordinates even if a patch of pixels looks the same.
struct MacScene: Equatable, Sendable {
    var pid: pid_t
    var window: MacScreen.WindowInfo?
    var display: MacScreen.DisplayInfo
}

/// Absolute path commands in picture coordinates. A single sketch can lift the
/// pen, start a new contour, and mix sharp corners with smooth curves.
struct MacSketch: Equatable, Sendable {
    enum Segment: Equatable, Sendable {
        case move(CGPoint), line(CGPoint), quad(CGPoint, CGPoint), cubic(CGPoint, CGPoint, CGPoint), close
    }
    let segments: [Segment]

    init(_ path: String) throws {
        let invalid = MacStep.Refused(why: "Use M, L, H, V, Q, C and Z with absolute coordinates from 0 to 1000.")
        guard path.utf8.count <= 16000 else { throw invalid }
        let scanner = Scanner(string: path)
        scanner.charactersToBeSkipped = .whitespacesAndNewlines.union(CharacterSet(charactersIn: ","))
        var parts: [Segment] = []
        var command = ""
        var current: CGPoint?
        var start: CGPoint?
        var visible = false
        func number() throws -> CGFloat {
            guard let value = scanner.scanDouble(), value.isFinite, (0...1000).contains(value) else { throw invalid }
            return value / 1000
        }
        func point() throws -> CGPoint { try CGPoint(x: number(), y: number()) }
        while !scanner.isAtEnd {
            guard parts.count < 512 else { throw invalid }
            if let next = scanner.scanCharacters(from: .letters) { command = next }
            if command == "M" {
                let p = try point()
                parts.append(.move(p))
                start = p
                current = p
                command = "L"
                continue
            }
            guard let previous = current, let origin = start else { throw invalid }
            let end: CGPoint
            switch command {
            case "L": end = try point(); parts.append(.line(end))
            case "H": end = try CGPoint(x: number(), y: previous.y); parts.append(.line(end))
            case "V": end = try CGPoint(x: previous.x, y: number()); parts.append(.line(end))
            case "Q":
                let control = try point()
                end = try point()
                parts.append(.quad(control, end))
                visible = visible || control != previous
            case "C":
                let a = try point(), b = try point()
                end = try point()
                parts.append(.cubic(a, b, end))
                visible = visible || a != previous || b != previous
            case "Z", "z":
                end = origin
                parts.append(.close)
                command = ""
            default: throw invalid
            }
            visible = visible || end != previous
            current = end
        }
        guard visible else { throw invalid }
        segments = parts
    }

    func path(in bounds: CGRect) -> CGPath {
        let result = CGMutablePath()
        func p(_ point: CGPoint) -> CGPoint { MacScreen.toGlobal(point, on: bounds) }
        for segment in segments {
            switch segment {
            case .move(let a): result.move(to: p(a))
            case .line(let a): result.addLine(to: p(a))
            case .quad(let a, let b): result.addQuadCurve(to: p(b), control: p(a))
            case .cubic(let a, let b, let c): result.addCurve(to: p(c), control1: p(a), control2: p(b))
            case .close: result.closeSubpath()
            }
        }
        return result
    }
}

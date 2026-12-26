import AppKit
import Foundation
import KestrelMac

@main
struct KestrelHandsCheck {
    @MainActor static func main() async {
        // Initialize AppKit connection so NSWorkspace/AX/ScreenCaptureKit behave like a normal Mac client.
        _ = NSApplication.shared

        var dumpItems = false
        var showPoints = false
        var printIdle = false
        var steps = [String]()

        for arg in CommandLine.arguments.dropFirst() {
            switch arg {
            case "--dump": dumpItems = true
            case "--points": showPoints = true
            case "--idle": printIdle = true
            default: steps.append(arg)
            }
        }

        if printIdle {
            print(String(format: "%.2f", MacHandsRunner.secondsSinceUserInput()))
            return
        }

        let runner = MacHandsRunner()
        if showPoints {
            runner.onPoint = { pt, kind in
                print(String(format: "  point(%@): %.1f, %.1f", kind, pt.x, pt.y))
            }
        }

        func execute(_ line: String) async {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, !trimmed.hasPrefix("#") else { return }
            let res = await runner.runLine(trimmed, dumpItems: dumpItems)
            print(String(format: "[%@] (%.1f ms) %@", res.status, res.ms, res.note))
            if dumpItems {
                for item in res.items {
                    print("  \(item)")
                }
            }
            fflush(stdout)
        }

        if !steps.isEmpty {
            for line in steps { await execute(line) }
        } else {
            while let line = readLine() {
                await execute(line)
            }
        }
    }
}

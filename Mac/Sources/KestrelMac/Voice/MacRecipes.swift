import Foundation

enum MacRecipes {
    static func replayable(_ steps: [MacStep]) -> Bool {
        guard (3...24).contains(steps.count), case .open(let app) = steps.first?.act,
              RouteMemory.safeLabel(app), case .done = steps.last?.act else { return false }
        let settings = RouteMemory.settingsApp(app)
        guard let first = steps.first, settings || (first.replay && first.check.map { RouteMemory.safeLabel($0.words) } == true) else { return false }
        return steps.dropFirst().dropLast().allSatisfy { step in
            guard (settings || step.replay), step.check.map({ RouteMemory.safeLabel($0.words) }) != false else { return false }
            switch step.act {
            case .click(let target, .left):
                return target.words.map(RouteMemory.safeLabel) == true && step.check != nil
            case .menu(let path):
                return !settings && step.check != nil && path.allSatisfy(RouteMemory.safeLabel)
            case .set(let target, _):
                return target.words.map(RouteMemory.safeLabel) == true
            case .wait(let words, _):
                return words.map(RouteMemory.safeLabel) == true
            default: return false
            }
        }
    }

    static func recall(_ request: String, from memory: RouteMemory) -> [MacStep]? {
        guard let lines = memory.savedLines(request) else { return nil }
        let steps = lines.compactMap { try? MacStep.read($0) }
        return steps.count == lines.count && replayable(steps) ? steps : nil
    }
}

import SwiftUI

/// What Kestrel learned to do, with a way to forget any of it.
struct SkillsCard: View {
    let brain: MacBrain
    let desk: SkillDesk
    @State private var on: Bool
    @State private var skills = [Skill]()
    @State private var all = false
    @State private var note = ""

    init(brain: MacBrain, desk: SkillDesk) {
        self.brain = brain
        self.desk = desk
        _on = State(initialValue: brain.skillSyncEnabled)
        _skills = State(initialValue: desk.skills)
        _note = State(initialValue: Self.told(desk))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Share skills between your devices").font(.system(size: 13.5, weight: .semibold)).foregroundStyle(MacFlightPalette.ink)
                    Text("After each task Kestrel writes down what worked. This Mac keeps the main copy.")
                        .font(.system(size: 12)).foregroundStyle(MacFlightPalette.detail).fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                Toggle("Share skills", isOn: Binding(get: { on }, set: { next in
                    do { try brain.setSkillSync(next); on = next; desk.sync() } catch { note = "Couldn’t change that. Try again." }
                }))
                .labelsHidden().toggleStyle(.switch).tint(MacFlightPalette.good)
                .accessibilityIdentifier("skills.enabled")
            }
            Text(note).font(.system(size: 12)).foregroundStyle(MacFlightPalette.detail).accessibilityIdentifier("skills.status")
            ForEach(all ? skills : Array(skills.prefix(5))) { skill in
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(skill.shown).font(.system(size: 12.5, weight: .medium)).foregroundStyle(MacFlightPalette.ink)
                        Text(skill.about).font(.system(size: 11.5)).foregroundStyle(MacFlightPalette.detail)
                    }
                    Spacer()
                    Button("Forget") { desk.forget(skill.id); refresh() }.buttonStyle(MacQuietButtonStyle())
                        .accessibilityLabel("Forget \(skill.shown)")
                }
            }
            if skills.count > 5 { Button(all ? "Show fewer" : "Show all \(skills.count)") { all.toggle() }.buttonStyle(MacQuietButtonStyle()) }
        }
        .task {
            desk.sync()
            await desk.synced()
            while !Task.isCancelled { refresh(); try? await Task.sleep(for: .seconds(2)) }
        }
    }
    private func refresh() { skills = desk.skills; note = Self.told(desk) }
    private static func told(_ desk: SkillDesk) -> String { desk.skills.isEmpty && desk.waiting == 0 ? "Nothing yet. Skills appear here after your first task." : desk.summary }
}

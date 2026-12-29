import SwiftUI

/// A title, a line about it, and what can be done.
struct SettingRow<Side: View>: View {
    let title: String, note: String
    @ViewBuilder var side: Side
    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(MacFlightPalette.ink)
                Text(note)
                    .font(.system(size: 12))
                    .monospacedDigit()
                    .foregroundStyle(MacFlightPalette.detail)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            side
        }
    }
}

struct UpdatesCard: View {
    @Bindable private var updates = Updates.shared

    private var version: String {
        "Kestrel \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "") (\(NewRelease.own))"
    }
    private var note: String {
        guard updates.possible else { return "You built this copy yourself, so it stays as it is." }
        return switch updates.state {
        case .resting: "Installed on this Mac."
        case .checking: "Looking for a new version…"
        case .newest: "This is the newest version."
        case .offered(let new): "Kestrel \(new.version) is out."
        case .getting(let version, let share): "Getting Kestrel \(version)… \(Int(share * 100))%"
        case .ready(let version): updates.automatic ? "Kestrel \(version) starts once you’re not using it." : "Kestrel \(version) is ready."
        case .stuck(let why): why
        }
    }

    var body: some View {
        SettingRow(title: version, note: note) {
            switch updates.state {
            case _ where !updates.possible: EmptyView()
            case .checking, .getting: ProgressView().controlSize(.small)
            case .ready: Button("Restart to update") { updates.restart(asked: true) }.buttonStyle(MacQuietButtonStyle())
            case .offered(let new): Button("Update") { Task { await updates.take(new) } }.buttonStyle(MacQuietButtonStyle())
            case .stuck: HStack(spacing: 8) {
                Link("Download", destination: NewRelease.page).font(.system(size: 12))
                Button("Try again") { Task { await updates.check() } }.buttonStyle(MacQuietButtonStyle())
            }
            case .resting, .newest: Button("Check now") { Task { await updates.check() } }.buttonStyle(MacQuietButtonStyle())
            }
        }
        if updates.possible {
            Rectangle()
                .fill(MacFlightPalette.ink.opacity(0.10))
                .frame(height: 1)
                .padding(.vertical, 10)
            SettingRow(title: "Update by itself", note: "Gets new versions from GitHub and starts again when you’re not using Kestrel.") {
                Toggle("Update by itself", isOn: $updates.automatic)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .tint(MacFlightPalette.good)
            }
        }
    }
}

struct ContactNamesRow: View {
    @AppStorage(PeopleNames.key) private var on = false
    @State private var refused = false
    var body: some View {
        SettingRow(title: "Use names from Contacts", note: refused
            ? "Allow Kestrel in System Settings > Privacy & Security > Contacts first."
            : "Helps Kestrel write people’s names right. Your contacts stay on this Mac.") {
            Toggle("Use names from Contacts", isOn: Binding(get: { on }, set: { want in
                refused = false
                guard want else { on = false; return }
                Task { on = await PeopleNames.allow(); refused = !on }
            }))
            .labelsHidden()
            .toggleStyle(.switch)
            .tint(MacFlightPalette.good)
        }
    }
}

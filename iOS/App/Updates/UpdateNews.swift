import SwiftUI

/// Whether there is a newer Kestrel. iOS doesn't let a copy installed from a computer
/// replace itself, so this one says so and shows how.
@MainActor
@Observable
final class UpdateNews {
    static let shared = UpdateNews()
    private static let kept = "updates.newest", looked = "updates.looked", put = "updates.dismissed"
    private(set) var newest: NewRelease?
    private var dismissed: Int
    @ObservationIgnored private var looking = false

    private init() {
        // What it said last time, checked again like the first time.
        newest = UserDefaults.standard.data(forKey: Self.kept).flatMap { NewRelease.read($0) }
        dismissed = UserDefaults.standard.integer(forKey: Self.put)
    }
    /// The newer one, if there is one for this device.
    var new: NewRelease? { newest.flatMap { $0.ios != nil && $0.build > NewRelease.own ? $0 : nil } }
    /// Until its owner puts it away. The next one shows again.
    var banner: NewRelease? { new.flatMap { $0.build > dismissed ? $0 : nil } }
    func dismiss() {
        guard let new else { return }
        dismissed = new.build
        UserDefaults.standard.set(new.build, forKey: Self.put)
    }
    /// At most every six hours, when Kestrel comes to the front.
    func look() async {
        let last = UserDefaults.standard.double(forKey: Self.looked), now = Date.now.timeIntervalSince1970
        guard !looking, abs(now - last) > 6 * 3600 else { return }
        looking = true
        defer { looking = false }
        guard let data = try? await NewRelease.fetch(), let found = NewRelease.read(data) else { return }
        UserDefaults.standard.set(now, forKey: Self.looked)
        UserDefaults.standard.set(data, forKey: Self.kept)
        newest = found
    }
    #if DEBUG
    func pretend(_ release: NewRelease?) { newest = release; dismissed = 0 }
    #endif
}

/// Under the name on the first screen, between calls.
struct UpdateBanner: View {
    let release: NewRelease
    let open: () -> Void
    let dismiss: () -> Void
    var body: some View {
        HStack(spacing: 0) {
            Button(action: open) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Kestrel \(release.version) is out").font(.body.weight(.semibold))
                    Text("See how to install it").font(.subheadline).foregroundStyle(FlightPalette.detail)
                }
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading).padding(.leading, 18).padding(.vertical, 12).contentShape(Rectangle())
            }
            .buttonStyle(RowButton()).accessibilityElement(children: .combine).accessibilityIdentifier("flight.update")
            Button(action: dismiss) {
                Image(systemName: "xmark").font(.system(size: 15, weight: .semibold)).frame(width: 50, height: 50).contentShape(Rectangle())
            }
            .buttonStyle(RowButton()).accessibilityLabel("Not now").accessibilityIdentifier("flight.update.dismiss")
        }
        .multilineTextAlignment(.leading).foregroundStyle(FlightPalette.ink)
        .background(FlightPalette.paper, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .frame(maxWidth: 480).frame(maxWidth: .infinity)
        .dynamicTypeSize(...DynamicTypeSize.accessibility2)
    }
}

struct UpdatePage: View {
    let release: NewRelease
    let close: () -> Void
    var body: some View {
        FlightPage(title: "Update Kestrel", id: "update.done", close: close) {
            FlightSection(title: "Kestrel \(release.version)", footer: "\(DeviceForm.os) doesn’t let Kestrel update itself, so the new version comes from your computer, like this one did.") {
                FlightRow(title: "1. Download it", note: "On your computer, open the download page and get Kestrel.ipa.")
                FlightRow(title: "2. Install it the same way as before", note: "Use the new file, or ask the agent that installed Kestrel to do it again.")
                FlightRow(title: "3. Keep this copy until then", note: "The new one replaces it. Your pairing and settings stay.")
            }
            FlightSection {
                ShareLink(item: NewRelease.page) {
                    FlightRow(title: "Send the page to your computer", note: "With AirDrop, a message or a note") { RowArrow() }
                }
                .buttonStyle(RowButton()).accessibilityIdentifier("update.share")
                Link(destination: NewRelease.page) {
                    FlightRow(title: "See what’s new", note: "Opens the download page") { RowArrow(leaves: true) }
                }
                .buttonStyle(RowButton())
            }
        }
    }
}

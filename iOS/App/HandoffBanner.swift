import SwiftUI

/// Lightweight display model for a task waiting to be picked up from a paired Mac.
/// Kept separate from `TaskHandoff` / `MacLink` so the offline Flight UI test target
/// can render the pickup banner without pulling in networking code.
struct HandoffOffer: Equatable, Identifiable, Sendable {
    let id: String
    let sourceDevice: String
    let summary: String
}

/// Under the name on the first screen, between calls, when a task is waiting from a paired Mac.
struct HandoffBanner: View {
    let offer: HandoffOffer
    let open: () -> Void
    let dismiss: () -> Void

    var body: some View {
        HStack(spacing: 0) {
            Button(action: open) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Continue from your \(offer.sourceDevice)").font(.body.weight(.semibold))
                    Text(offer.summary).font(.subheadline).foregroundStyle(FlightPalette.detail).lineLimit(2)
                }
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading).padding(.leading, 18).padding(.vertical, 12).contentShape(Rectangle())
            }
            .buttonStyle(RowButton()).accessibilityElement(children: .combine).accessibilityIdentifier("flight.handoff")
            Button(action: dismiss) {
                Image(systemName: "xmark").font(.system(size: 15, weight: .semibold)).frame(width: 50, height: 50).contentShape(Rectangle())
            }
            .buttonStyle(RowButton()).accessibilityLabel("Dismiss handoff").accessibilityIdentifier("flight.handoff.dismiss")
        }
        .multilineTextAlignment(.leading).foregroundStyle(FlightPalette.ink)
        .background(FlightPalette.paper, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .frame(maxWidth: 480).frame(maxWidth: .infinity)
        .dynamicTypeSize(...DynamicTypeSize.accessibility2)
    }
}

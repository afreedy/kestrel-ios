import AppKit
import CoreImage.CIFilterBuiltins
import SwiftUI

/// Getting Kestrel onto an iPhone or iPad, connecting it to this Mac, and taking it off again.
struct DevicesCard: View {
    let brain: MacBrain
    @State private var on: Bool
    @State private var devices = [MacBrain.Device]()
    @State private var link: String?
    @State private var working = false
    @State private var trouble = ""
    @State private var copied: String?
    @State private var away = MacBrain.Away()
    @Environment(\.openURL) private var open

    init(brain: MacBrain, link: String? = nil) {
        self.brain = brain
        _on = State(initialValue: brain.phonesEnabled)
        _link = State(initialValue: link)
    }

    /// What an agent on this Mac is told. The steps are in the guide, so they can change without a new Kestrel.
    static let agentPrompt = "Install Kestrel on my iPhone or iPad from this Mac. Follow https://github.com/afreedy/kestrel-ios/blob/main/Docs/InstallWithAgent.md exactly. Do every step you can yourself, and stop and tell me when something needs my hands or my Apple account. Never ask me for my Apple password."

    var body: some View {
        row("Use this Mac’s AI from them", on ? "Keep Kestrel open and this Mac awake." : "They plan with the AI you’re signed in to here.") {
            Toggle("iPhone & iPad", isOn: Binding(get: { on }, set: { next in
                run { try await brain.setPhones(next); link = nil }
            }))
            .labelsHidden().toggleStyle(.switch).tint(MacFlightPalette.good).accessibilityIdentifier("devices.enabled")
        }
        .disabled(working)
        if on {
            line
            row("1. Get Kestrel on it", "Paste this into Claude Code or Codex on this Mac. It installs the app and tells you what to tap.") {
                copy("Copy prompt", Self.agentPrompt)
            }
            line
            row("2. Connect it", link == nil ? "Shows a code to scan with the iPhone or iPad. It works once." : "Point the camera at this, then open it in Kestrel. It works once, for a few minutes. For a Windows PC, copy the link and paste it in Kestrel’s Settings there.") {
                HStack(spacing: 8) {
                    Button(link == nil ? "Show code" : "Hide code") {
                        if link != nil { link = nil } else { run { link = try await brain.pairingLink() } }
                    }
                    .buttonStyle(MacQuietButtonStyle()).accessibilityIdentifier("devices.code")
                    if let link { copy("Copy link", link) }
                }
            }
            .disabled(working)
            if let link, let picture = Self.code(link) {
                Image(nsImage: picture).interpolation(.none).resizable().frame(width: 220, height: 220).padding(12)
                    .background(.white, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .frame(maxWidth: .infinity).padding(.top, 12).accessibilityLabel("Pairing code")
            }
            line
            row("3. Use it away from home", Self.words(away)) {
                HStack(spacing: 8) {
                    if let page = away.url.flatMap(URL.init(string:)) {
                        Button(away.state == "allow" ? "Allow" : "Sign in") { open(page) }
                            .buttonStyle(MacQuietButtonStyle()).accessibilityIdentifier("devices.away.open")
                    }
                    Toggle("Use it away from home", isOn: Binding(get: { away.on }, set: { next in run { away = try await brain.away(next) } }))
                        .labelsHidden().toggleStyle(.switch).tint(MacFlightPalette.good).disabled(away.fixed == true).accessibilityIdentifier("devices.away")
                }
            }
            .disabled(working)
            // It changes while the owner signs in, in the browser.
            .task {
                while !Task.isCancelled {
                    if !working, let now = try? await brain.away(), !working { away = now }
                    try? await Task.sleep(for: .seconds(2))
                }
            }
            ForEach(devices) { one in
                line
                row(one.name, "Can use the AI on this Mac.") {
                    Button("Remove") { run { devices = try await brain.remove(one) } }
                        .buttonStyle(MacQuietButtonStyle()).accessibilityLabel("Remove \(one.name)")
                }
            }
        }
        if !trouble.isEmpty {
            Text(trouble).font(.system(size: 12)).foregroundStyle(MacFlightPalette.danger).padding(.top, 8).accessibilityIdentifier("devices.trouble")
        }
        // The list changes when a device hands in the code, which also spends it.
        Color.clear.frame(height: 0).task(id: "\(on) \(link ?? "")") {
            guard on else { return }
            let since = ContinuousClock.now
            var before = try? await brain.devices()
            devices = before ?? []
            while !Task.isCancelled, link != nil {
                try? await Task.sleep(for: .seconds(2))
                guard !Task.isCancelled else { return }
                if since.duration(to: .now) > .seconds(300) { link = nil; return }
                guard let now = try? await brain.devices() else { continue }
                if let before, now != before { devices = now; link = nil; return }
                before = now
                devices = now
            }
        }
    }

    private func run(_ work: @escaping @MainActor () async throws -> Void) {
        working = true
        trouble = ""
        Task {
            do { try await work() } catch {
                trouble = (error as? ProviderFault)?.code == "mac-network" ? "Connect this Mac to Wi-Fi or Ethernet, then show the code again."
                    : error is MacBrainFault ? brain.explain(error)
                    : "Couldn’t do that. If an older Kestrel bridge is running on this Mac, quit it and try again."
            }
            on = brain.phonesEnabled
            working = false
        }
    }

    static func words(_ away: MacBrain.Away) -> String {
        switch away.state {
        case "starting": "Starting…"
        case "signin": "Sign in to Tailscale, or make a free account. Then come back here."
        case "allow": "One more page: allow Funnel, which gives this Mac its address."
        case "approve": "Whoever runs your Tailscale network has to let this Mac in."
        case "on": "On. Open Kestrel on the iPhone or iPad once on this Wi-Fi, then it works on any network."
        case "failed": "Couldn’t reach Tailscale. Trying again…"
        case "missing": "Part of Kestrel is missing. Download it again."
        default: "Optional. Gives this Mac an internet address through a free Tailscale account. Only devices you connected get an answer."
        }
    }

    /// Medium correction, so a finger on the screen or a reflection doesn't spoil it.
    static func code(_ link: String) -> NSImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(link.utf8)
        filter.correctionLevel = "M"
        guard let image = filter.outputImage, let drawn = CIContext().createCGImage(image, from: image.extent) else { return nil }
        return NSImage(cgImage: drawn, size: image.extent.size)
    }

    private var line: some View {
        Rectangle().fill(MacFlightPalette.ink.opacity(0.10)).frame(height: 1).padding(.vertical, 10)
    }
    private func copy(_ title: String, _ text: String) -> some View {
        Button(copied == title ? "Copied" : title) {
            NSPasteboard.general.clearContents()
            if NSPasteboard.general.setString(text, forType: .string) { copied = title }
        }
        .buttonStyle(MacQuietButtonStyle())
    }
    private func row(_ title: String, _ note: String, @ViewBuilder side: () -> some View) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 13.5, weight: .semibold)).foregroundStyle(MacFlightPalette.ink)
                Text(note).font(.system(size: 12)).foregroundStyle(MacFlightPalette.detail).fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            side()
        }
    }
}

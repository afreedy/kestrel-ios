import AppKit
import ApplicationServices
import AVFoundation
import Speech
import SwiftUI

enum PermissionKind: String, CaseIterable, Identifiable {
    case microphone
    case speech
    case accessibility
    case screenRecording

    var id: String { rawValue }

    var title: String {
        switch self {
        case .microphone: "Microphone"
        case .speech: "Speech Recognition"
        case .accessibility: "Accessibility"
        case .screenRecording: "Screen Recording"
        }
    }

    var note: String {
        switch self {
        case .microphone: "Hear your voice during a call."
        case .speech: "Turn what you say into text."
        case .accessibility: "Click, type, and notice when you take over."
        case .screenRecording: "See what is on screen so Kestrel knows where to click."
        }
    }

    var needsRelaunchHint: Bool {
        self == .screenRecording || self == .accessibility
    }

    var settingsURL: URL {
        let pane: String = switch self {
        case .microphone: "Privacy_Microphone"
        case .speech: "Privacy_SpeechRecognition"
        case .accessibility: "Privacy_Accessibility"
        case .screenRecording: "Privacy_ScreenCapture"
        }
        return URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)")!
    }
}

enum PermissionStatus: Equatable {
    case granted
    case notAsked
    case denied

    var label: String {
        switch self {
        case .granted: "Allowed"
        case .notAsked: "Allow"
        case .denied: "Open Settings"
        }
    }
}

@MainActor @Observable
final class PermissionsModel {
    var statuses: [PermissionKind: PermissionStatus] = [:]
    var relaunchSuggested = false

    init() {
        refresh()
    }

    func refresh() {
        statuses[.microphone] = switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: .granted
        case .notDetermined: .notAsked
        default: .denied
        }
        statuses[.speech] = switch SFSpeechRecognizer.authorizationStatus() {
        case .authorized: .granted
        case .notDetermined: .notAsked
        default: .denied
        }
        statuses[.accessibility] = AXIsProcessTrusted() ? .granted : .denied
        statuses[.screenRecording] = CGPreflightScreenCaptureAccess() ? .granted : .denied
    }

    var allGranted: Bool {
        PermissionKind.allCases.allSatisfy { statuses[$0] == .granted }
    }

    func request(_ kind: PermissionKind) {
        switch kind {
        case .microphone:
            if statuses[.microphone] == .notAsked {
                AVCaptureDevice.requestAccess(for: .audio) { [weak self] _ in
                    Task { @MainActor [weak self] in self?.refresh() }
                }
            } else {
                openSettings(for: kind)
            }
        case .speech:
            if statuses[.speech] == .notAsked {
                SFSpeechRecognizer.requestAuthorization { [weak self] _ in
                    Task { @MainActor [weak self] in self?.refresh() }
                }
            } else {
                openSettings(for: kind)
            }
        case .accessibility:
            let opts = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
            _ = AXIsProcessTrustedWithOptions(opts)
            openSettings(for: kind)
            relaunchSuggested = true
            refresh()
        case .screenRecording:
            _ = CGRequestScreenCaptureAccess()
            openSettings(for: kind)
            relaunchSuggested = true
            refresh()
        }
    }

    func openSettings(for kind: PermissionKind) {
        NSWorkspace.shared.open(kind.settingsURL)
    }

    func relaunchApp() {
        let bundleURL = Bundle.main.bundleURL
        let config = NSWorkspace.OpenConfiguration()
        config.createsNewApplicationInstance = true
        NSWorkspace.shared.openApplication(at: bundleURL, configuration: config) { _, _ in
            Task { @MainActor in
                NSApp.terminate(nil)
            }
        }
    }
}

/// Short, plain first-run permissions window in Kestrel's warm paper aesthetic.
struct FirstRunView: View {
    @State private var model = PermissionsModel()
    /// Services signed in on this Mac. Nothing until the first answer.
    @State private var services: [String]?
    @State private var looking = false
    let shortcutLabel: String
    let accounts: @Sendable () async -> [MacAccount]
    let onDone: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Set up Kestrel")
                    .font(MacFlightFont.serif(28))
                    .foregroundStyle(MacFlightPalette.ink)
                Text("Kestrel needs four Mac permissions to listen, see the screen, and act for you. Press \(shortcutLabel) any time to start or end a call.")
                    .font(.system(size: 13))
                    .foregroundStyle(MacFlightPalette.detail)
                    .fixedSize(horizontal: false, vertical: true)
            }

            VStack(spacing: 0) {
                ForEach(Array(PermissionKind.allCases.enumerated()), id: \.element.id) { index, kind in
                    if index > 0 {
                        Rectangle()
                            .fill(MacFlightPalette.ink.opacity(0.12))
                            .frame(height: 1)
                    }
                    permissionRow(kind)
                }
            }
            .padding(.horizontal, 14)
            .background(Color.white.opacity(0.62), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(MacFlightPalette.ink.opacity(0.10), lineWidth: 1)
            }

            aiRow
                .padding(.horizontal, 14)
                .background(Color.white.opacity(0.62), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .strokeBorder(MacFlightPalette.ink.opacity(0.10), lineWidth: 1)
                }

            if model.relaunchSuggested || model.statuses[.screenRecording] != .granted || model.statuses[.accessibility] != .granted {
                HStack(spacing: 10) {
                    Text("macOS may ask you to relaunch Kestrel after turning on Screen Recording or Accessibility.")
                        .font(.system(size: 12))
                        .foregroundStyle(MacFlightPalette.detail)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 8)
                    Button("Relaunch") { model.relaunchApp() }
                        .buttonStyle(MacQuietButtonStyle())
                }
            }

            HStack {
                Text(model.allGranted ? "All permissions are on." : "You can finish these later in Settings.")
                    .font(.system(size: 12))
                    .foregroundStyle(model.allGranted ? MacFlightPalette.good : MacFlightPalette.detail)
                Spacer()
                Button(model.allGranted ? "Done" : "Continue", action: onDone)
                    .buttonStyle(MacPrimaryButtonStyle())
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        .frame(width: 470)
        .background(MacFlightPalette.paper)
        .task {
            // Live status polling while this window is visible; stops immediately on close.
            while !Task.isCancelled {
                model.refresh()
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    static func aiNote(_ services: [String]?) -> String {
        guard let services else { return "Looking for Claude Code, Codex and Antigravity…" }
        return services.isEmpty ? "None found. Install Claude Code, Codex or Antigravity, sign in to it, then check again."
            : "Kestrel plans with \(services.formatted(.list(type: .or))), signed in on this Mac."
    }
    private var aiRow: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Your AI")
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(MacFlightPalette.ink)
                Text(Self.aiNote(services))
                    .font(.system(size: 12))
                    .foregroundStyle(MacFlightPalette.detail)
                    .fixedSize(horizontal: false, vertical: true)
                Text("During a call it sees your whole screen, notifications too. Kestrel can send, buy and delete without asking you again.")
                    .font(.system(size: 12))
                    .foregroundStyle(MacFlightPalette.detail)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 4)
            }
            Spacer(minLength: 10)
            if let services, !services.isEmpty {
                HStack(spacing: 5) {
                    Image(systemName: "checkmark.circle.fill")
                    Text("Ready")
                }
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(MacFlightPalette.good)
            } else {
                Button(looking ? "Checking…" : "Check again") { Task { await look() } }
                    .buttonStyle(MacActionLinkButtonStyle()).disabled(looking)
            }
        }
        .padding(.vertical, 12)
        .task { await look() }
    }
    private func look() async {
        looking = true
        services = Array(Set(await accounts().map(\.service))).sorted()
        looking = false
    }

    private func permissionRow(_ kind: PermissionKind) -> some View {
        let status = model.statuses[kind] ?? .denied
        return HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(kind.title)
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(MacFlightPalette.ink)
                Text(kind.note)
                    .font(.system(size: 12))
                    .foregroundStyle(MacFlightPalette.detail)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 10)
            if status == .granted {
                HStack(spacing: 5) {
                    Image(systemName: "checkmark.circle.fill")
                    Text("Allowed")
                }
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(MacFlightPalette.good)
                .accessibilityElement(children: .combine)
                .accessibilityLabel("\(kind.title): Allowed")
            } else {
                HStack(spacing: 6) {
                    Button(status.label) { model.request(kind) }
                        .buttonStyle(MacActionLinkButtonStyle())
                        .accessibilityLabel("\(status.label) \(kind.title)")
                    if status == .notAsked {
                        Button {
                            model.openSettings(for: kind)
                        } label: {
                            Image(systemName: "arrow.up.right.square")
                                .font(.system(size: 12))
                                .foregroundStyle(MacFlightPalette.detail)
                        }
                        .buttonStyle(.plain)
                        .help("Open System Settings")
                        .accessibilityLabel("Open System Settings for \(kind.title)")
                    }
                }
            }
        }
        .padding(.vertical, 12)
    }
}

struct MacPrimaryButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(MacFlightFont.button(13))
            .foregroundStyle(MacFlightPalette.paper)
            .padding(.horizontal, 18)
            .padding(.vertical, 8)
            .background(MacFlightPalette.ink, in: Capsule(style: .continuous))
            .opacity(configuration.isPressed ? 0.8 : 1)
    }
}

struct MacQuietButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(MacFlightFont.button(12.5))
            .foregroundStyle(MacFlightPalette.ink)
            .padding(.horizontal, 13)
            .padding(.vertical, 6)
            .background(MacFlightPalette.ink.opacity(0.09), in: Capsule(style: .continuous))
            .opacity(configuration.isPressed ? 0.72 : 1)
    }
}

struct MacActionLinkButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(MacFlightFont.button(12.5))
            .foregroundStyle(.white)
            .padding(.horizontal, 12)
            .padding(.vertical, 5.5)
            .background(MacFlightPalette.action, in: Capsule(style: .continuous))
            .opacity(configuration.isPressed ? 0.8 : 1)
    }
}

@MainActor
final class FirstRunWindowController {
    private var window: NSWindow?

    func show(shortcutLabel: String, accounts: @escaping @Sendable () async -> [MacAccount], onDone: @escaping () -> Void) {
        if let window {
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        let view = FirstRunView(shortcutLabel: shortcutLabel, accounts: accounts) { [weak self] in
            onDone()
            self?.close()
        }
        let host = NSHostingController(rootView: view)
        let win = NSWindow(contentViewController: host)
        win.title = "Kestrel Setup"
        win.styleMask = [.titled, .closable]
        win.isReleasedWhenClosed = false
        win.titlebarAppearsTransparent = true
        win.backgroundColor = NSColor(srgbRed: 0.969, green: 0.957, blue: 0.918, alpha: 1)
        win.center()
        win.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        self.window = win
    }

    func close() {
        window?.close()
        window = nil
    }
}

import AppKit
import Carbon
import ServiceManagement
import SwiftUI

/// Settings window: global shortcut recorder, AI model + effort, spoken replies, open at login.
struct SettingsView: View {
    let hotKeyManager: HotKeyManager
    let fetchModels: @Sendable () async -> [ModelChoice]
    let desk: AccountDesk
    let memoryHost: MacBrain?
    let onShortcutChanged: (HotKeySpec) -> Void
    let onOpenPermissions: () -> Void

    @AppStorage("model") private var selectedModel = ""
    @AppStorage("effort") private var selectedEffort = MacBrain.defaultEffort
    @AppStorage("fast") private var fastMode = MacBrain.defaultFast
    @AppStorage("speak") private var speakReplies = true

    @Bindable private var voices = VoiceStore.shared
    @State private var shortcut: HotKeySpec
    @State private var shortcutNotice = ""
    @State private var models: [ModelChoice] = []
    @State private var loadingModels = false
    @State private var accounts: MacAccounts
    @State private var switching: Task<Void, Never>?
    @State private var openAtLogin = false
    @State private var loginNotice = ""
    @State private var memoryEnabled: Bool
    @State private var updatingMemory = false
    @State private var memoryNotice = ""
    @State private var handoffEnabled: Bool
    @State private var updatingHandoff = false
    @State private var handoffNotice = ""

    init(
        hotKeyManager: HotKeyManager,
        fetchModels: @escaping @Sendable () async -> [ModelChoice],
        desk: AccountDesk,
        memoryHost: MacBrain?,
        onShortcutChanged: @escaping (HotKeySpec) -> Void,
        onOpenPermissions: @escaping () -> Void
    ) {
        self.hotKeyManager = hotKeyManager
        self.fetchModels = fetchModels
        self.desk = desk
        self.memoryHost = memoryHost
        _memoryEnabled = State(initialValue: memoryHost?.sharedMemoryEnabled == true)
        _handoffEnabled = State(initialValue: memoryHost?.handoffEnabled == true)
        _accounts = State(initialValue: desk.saved())
        self.onShortcutChanged = onShortcutChanged
        self.onOpenPermissions = onOpenPermissions
        _shortcut = State(initialValue: hotKeyManager.current)
    }

    private var currentChoice: ModelChoice? {
        models.first(where: { $0.id == selectedModel }) ?? models.first
    }

    var body: some View {
        // More than fits on a small screen once a code is shown.
        ScrollView {
        VStack(alignment: .leading, spacing: 18) {
                Text("Settings")
                    .font(MacFlightFont.serif(28))
                    .foregroundStyle(MacFlightPalette.ink)

                settingsCard(title: "Shortcut") {
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Start or end a call")
                                .font(.system(size: 13.5, weight: .semibold))
                                .foregroundStyle(MacFlightPalette.ink)
                            Text("Press once to start, again to end.")
                                .font(.system(size: 12))
                                .foregroundStyle(MacFlightPalette.detail)
                        }
                        Spacer()
                        HotKeyRecorderButton(
                            spec: shortcut,
                            onRecordingChange: { isRecording in
                                if isRecording { hotKeyManager.beginRecording() } else { hotKeyManager.endRecording() }
                            },
                            onCapture: { candidate in
                                switch hotKeyManager.update(to: candidate) {
                                case .applied(let saved):
                                    shortcut = saved
                                    shortcutNotice = ""
                                    onShortcutChanged(saved)
                                case .refused(let reason):
                                    shortcut = hotKeyManager.current
                                    shortcutNotice = reason
                                }
                            }
                        )
                        if shortcut != .default {
                            Button("Reset") {
                                if case .applied(let saved) = hotKeyManager.update(to: .default) {
                                    shortcut = saved
                                    shortcutNotice = ""
                                    onShortcutChanged(saved)
                                }
                            }
                            .buttonStyle(MacQuietButtonStyle())
                        }
                    }
                    if !shortcutNotice.isEmpty {
                        Text(shortcutNotice)
                            .font(.system(size: 12))
                            .foregroundStyle(MacFlightPalette.danger)
                            .padding(.top, 6)
                    }
                }

                settingsCard(title: "AI accounts") {
                    SignInRows(desk: desk, manages: true) { list in
                        let before = accounts
                        accounts = AccountDesk.signed(accounts, list)
                        desk.keep(accounts)
                        guard accounts != before || models.isEmpty else { return }
                        switching?.cancel()
                        switching = Task { await desk.settle(list); await reloadModels() }
                    }
                }

                settingsCard(title: "AI model") {
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Model")
                                .font(.system(size: 13.5, weight: .semibold))
                                .foregroundStyle(MacFlightPalette.ink)
                            Text(models.isEmpty ? (loadingModels ? "Loading models…" : "Sign in to a service above first.") : "Used for planning steps on this Mac.")
                                .font(.system(size: 12))
                                .foregroundStyle(MacFlightPalette.detail)
                        }
                        Spacer()
                        if !models.isEmpty {
                            Picker("Model", selection: $selectedModel) {
                                ForEach(models) { choice in
                                    let showsMaker = !choice.maker.isEmpty && !choice.name.localizedCaseInsensitiveContains(choice.maker)
                                    Text(showsMaker ? "\(choice.name) · \(choice.maker)" : choice.name)
                                        .tag(choice.id)
                                }
                            }
                            .labelsHidden()
                            .frame(maxWidth: 230, alignment: .trailing)
                        } else {
                            Button(loadingModels ? "Loading…" : "Refresh") {
                                Task { await reloadModels() }
                            }
                            .buttonStyle(MacQuietButtonStyle())
                            .disabled(loadingModels)
                        }
                    }

                    ForEach(AccountDesk.offered(accounts), id: \.self) { maker in accountRow(maker) }

                    if let choice = currentChoice, !choice.efforts.isEmpty {
                        Rectangle()
                            .fill(MacFlightPalette.ink.opacity(0.10))
                            .frame(height: 1)
                            .padding(.vertical, 10)
                        HStack(spacing: 12) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Thinking effort")
                                    .font(.system(size: 13.5, weight: .semibold))
                                    .foregroundStyle(MacFlightPalette.ink)
                                Text("Lower is faster for quick actions.")
                                    .font(.system(size: 12))
                                    .foregroundStyle(MacFlightPalette.detail)
                            }
                            Spacer()
                            Picker("Thinking effort", selection: $selectedEffort) {
                                Text(ModelChoice.level(nil)).tag("")
                                ForEach(choice.efforts, id: \.self) { level in
                                    Text(ModelChoice.level(level)).tag(level)
                                }
                            }
                            .labelsHidden()
                            .frame(maxWidth: 160, alignment: .trailing)
                        }
                    }

                    if let choice = currentChoice, choice.fast {
                        Rectangle()
                            .fill(MacFlightPalette.ink.opacity(0.10))
                            .frame(height: 1)
                            .padding(.vertical, 10)
                        HStack(spacing: 12) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Mode")
                                    .font(.system(size: 13.5, weight: .semibold))
                                    .foregroundStyle(MacFlightPalette.ink)
                                Text("Fast answers sooner and may use more allowance.")
                                    .font(.system(size: 12))
                                    .foregroundStyle(MacFlightPalette.detail)
                            }
                            Spacer()
                            Picker("Mode", selection: $fastMode) {
                                Text(ModelChoice.speed(false)).tag(false)
                                Text(ModelChoice.speed(true)).tag(true)
                            }
                            .labelsHidden()
                            .frame(maxWidth: 160, alignment: .trailing)
                        }
                    }
                }

                if let memoryHost {
                    settingsCard(title: "iPhone & iPad") { DevicesCard(brain: memoryHost) }
                    settingsCard(title: "Shared memory") {
                        HStack(spacing: 12) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Remember across your devices")
                                    .font(.system(size: 13.5, weight: .semibold))
                                    .foregroundStyle(MacFlightPalette.ink)
                                Text("Facts you tell Kestrel go to the AI you chose with each request. Your iPhone and iPad also share what they learn here.")
                                    .font(.system(size: 12))
                                    .foregroundStyle(MacFlightPalette.detail)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            Spacer()
                            Toggle("Shared memory", isOn: Binding(get: { memoryEnabled }, set: { enable in
                                changeMemory(memoryHost) { try await memoryHost.setSharedMemory(enable) }
                            }))
                            .labelsHidden()
                            .toggleStyle(.switch)
                            .tint(MacFlightPalette.good)
                            .accessibilityIdentifier("memory.enabled")
                        }
                        if !memoryNotice.isEmpty {
                            Text(memoryNotice)
                                .font(.system(size: 12))
                                .foregroundStyle(MacFlightPalette.detail)
                                .padding(.top, 8)
                                .accessibilityIdentifier("memory.status")
                        }
                    }
                    .disabled(updatingMemory)
                    if let desk = memoryHost.desk { settingsCard(title: "Learned skills") { SkillsCard(brain: memoryHost, desk: desk) } }
                    settingsCard(title: "Device handoff") {
                        HStack(spacing: 12) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Continue tasks across Mac, iPhone & iPad")
                                    .font(.system(size: 13.5, weight: .semibold))
                                    .foregroundStyle(MacFlightPalette.ink)
                                Text("Off by default. Lets you hand tasks back and forth between this Mac and a paired iPhone or iPad.")
                                    .font(.system(size: 12))
                                    .foregroundStyle(MacFlightPalette.detail)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            Spacer()
                            Toggle("Device handoff", isOn: Binding(get: { handoffEnabled }, set: { enable in
                                changeHandoff(memoryHost) { try await memoryHost.setHandoff(enable) }
                            }))
                            .labelsHidden()
                            .toggleStyle(.switch)
                            .tint(MacFlightPalette.good)
                            .accessibilityIdentifier("handoff.enabled")
                        }
                        if !handoffNotice.isEmpty {
                            Text(handoffNotice)
                                .font(.system(size: 12))
                                .foregroundStyle(MacFlightPalette.detail)
                                .padding(.top, 8)
                                .accessibilityIdentifier("handoff.status")
                        }
                    }
                    .disabled(updatingHandoff)
                }

                settingsCard(title: "Voice & startup") {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Speak replies")
                                .font(.system(size: 13.5, weight: .semibold))
                                .foregroundStyle(MacFlightPalette.ink)
                            Text("Read answers aloud when Kestrel responds.")
                                .font(.system(size: 12))
                                .foregroundStyle(MacFlightPalette.detail)
                        }
                        Spacer()
                        Toggle("Speak replies", isOn: $speakReplies)
                            .labelsHidden()
                            .toggleStyle(.switch)
                            .tint(MacFlightPalette.good)
                    }

                    if speakReplies {
                        Rectangle()
                            .fill(MacFlightPalette.ink.opacity(0.10))
                            .frame(height: 1)
                            .padding(.vertical, 10)
                        HStack(spacing: 12) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Who speaks")
                                    .font(.system(size: 13.5, weight: .semibold))
                                    .foregroundStyle(MacFlightPalette.ink)
                                Text(voices.note)
                                    .font(.system(size: 12))
                                    .monospacedDigit()
                                    .foregroundStyle(MacFlightPalette.detail)
                            }
                            Spacer()
                            switch voices.state {
                            case .ready:
                                Picker("Who speaks", selection: $voices.speaker) {
                                    ForEach(VoiceStore.speakers) { one in
                                        Text("\(one.name) · \(one.about)").tag(one.id)
                                    }
                                }
                                .labelsHidden()
                                .frame(maxWidth: 230, alignment: .trailing)
                            case .failed:
                                Button("Try again") { voices.get() }
                                    .buttonStyle(MacQuietButtonStyle())
                            case .none, .loading:
                                EmptyView()
                            }
                        }
                        .task { voices.get() }
                    }

                    Rectangle()
                        .fill(MacFlightPalette.ink.opacity(0.10))
                        .frame(height: 1)
                        .padding(.vertical, 10)

                    ContactNamesRow()

                    Rectangle()
                        .fill(MacFlightPalette.ink.opacity(0.10))
                        .frame(height: 1)
                        .padding(.vertical, 10)

                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Open at login")
                                .font(.system(size: 13.5, weight: .semibold))
                                .foregroundStyle(MacFlightPalette.ink)
                            Text(loginNotice.isEmpty ? "Keep Kestrel ready in the menu bar." : loginNotice)
                                .font(.system(size: 12))
                                .foregroundStyle(MacFlightPalette.detail)
                        }
                        Spacer()
                        Toggle("Open at login", isOn: Binding(
                            get: { openAtLogin },
                            set: { setOpenAtLogin($0) }
                        ))
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .tint(MacFlightPalette.good)
                    }
                }

                settingsCard(title: "Updates") { UpdatesCard() }

                HStack {
                    Button("Check permissions…", action: onOpenPermissions)
                        .buttonStyle(MacQuietButtonStyle())
                    Spacer()
                    Text("Photo: American Kestrel, CC BY 2.0")
                        .font(.system(size: 11))
                        .foregroundStyle(MacFlightPalette.detail)
                }
            }
            .padding(24)
        }
        .frame(width: 500)
        .frame(minHeight: 420, idealHeight: 760, maxHeight: .infinity)
        .background(MacFlightPalette.paper)
        .task {
            syncLoginStatus()
            await reloadModels()
        }
        .onChange(of: selectedModel) { _, _ in
            if let choice = currentChoice {
                if !selectedEffort.isEmpty, !choice.efforts.contains(selectedEffort) {
                    selectedEffort = ""
                }
                if fastMode && !choice.fast {
                    fastMode = false
                }
            }
        }
    }

    private func changeMemory(_ brain: MacBrain, work: @escaping @MainActor () async throws -> Void) {
        updatingMemory = true
        memoryNotice = ""
        Task {
            do { try await work() }
            catch {
                memoryNotice = error is MacBrainFault ? brain.explain(error)
                    : "Couldn’t set up shared memory. If an older bridge is running, update it or quit it and try again."
            }
            memoryEnabled = brain.sharedMemoryEnabled
            updatingMemory = false
        }
    }

    private func changeHandoff(_ brain: MacBrain, work: @escaping @MainActor () async throws -> Void) {
        updatingHandoff = true
        handoffNotice = ""
        Task {
            do { try await work() }
            catch {
                handoffNotice = error is MacBrainFault ? brain.explain(error)
                    : "Couldn’t turn on device handoff. If an older bridge is running, update it or quit it and try again."
            }
            handoffEnabled = brain.handoffEnabled
            updatingHandoff = false
        }
    }

    private func settingsCard<Content: View>(title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(MacFlightFont.serif(18))
                .foregroundStyle(MacFlightPalette.ink)
            VStack(alignment: .leading, spacing: 0) {
                content()
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.white.opacity(0.62), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(MacFlightPalette.ink.opacity(0.10), lineWidth: 1)
            }
        }
    }

    private func accountRow(_ maker: String) -> some View {
        let all = accounts.of(maker), one = accounts.use(maker)?.one
        let service = all.first?.service ?? maker
        return VStack(spacing: 0) {
            Rectangle()
                .fill(MacFlightPalette.ink.opacity(0.10))
                .frame(height: 1)
                .padding(.vertical, 10)
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(service) account")
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(MacFlightPalette.ink)
                    Text(one.map { $0.email.isEmpty ? "Used for \(service) models." : $0.email } ?? "The one you picked is signed out.")
                        .font(.system(size: 12))
                        .foregroundStyle(one == nil ? MacFlightPalette.danger : MacFlightPalette.detail)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer()
                Picker("\(service) account", selection: Binding(get: { one?.account ?? "" }, set: { use($0, for: maker) })) {
                    if one == nil { Text("Choose one").tag("") }
                    ForEach(all) { Text([$0.name, $0.plan].filter { !$0.isEmpty }.joined(separator: " · ")).tag($0.account) }
                }
                .labelsHidden()
                .frame(maxWidth: 230, alignment: .trailing)
            }
        }
    }

    private func use(_ account: String, for maker: String) {
        guard !account.isEmpty else { return }
        accounts.chosen[maker] = account
        desk.keep(accounts)
        // Another plan can come with other models.
        switching?.cancel()
        switching = Task {
            await reloadModels()
            guard !Task.isCancelled else { return }
            selectedModel = AccountDesk.model(selectedModel, for: maker, in: models)
        }
    }

    private func reloadModels() async {
        loadingModels = true
        let list = await fetchModels()
        guard !Task.isCancelled else { return }
        models = list
        loadingModels = false
        if selectedModel.isEmpty, let first = list.first {
            selectedModel = first.id
        }
        if let choice = currentChoice, fastMode && !choice.fast {
            fastMode = false
        }
    }

    private func syncLoginStatus() {
        switch SMAppService.mainApp.status {
        case .enabled:
            openAtLogin = true
            loginNotice = ""
        case .requiresApproval:
            openAtLogin = true
            loginNotice = "Approve Kestrel in System Settings > Login Items."
        case .notRegistered, .notFound:
            openAtLogin = false
            loginNotice = ""
        @unknown default:
            openAtLogin = false
            loginNotice = ""
        }
    }

    private func setOpenAtLogin(_ enable: Bool) {
        do {
            if enable {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            syncLoginStatus()
        } catch {
            openAtLogin = SMAppService.mainApp.status == .enabled
            loginNotice = "Install Kestrel.app in Applications to open at login."
        }
    }
}

/// Interactive shortcut recorder that listens for a single key combination and cancels on Esc.
private struct HotKeyRecorderButton: View {
    let spec: HotKeySpec
    let onRecordingChange: (Bool) -> Void
    let onCapture: (HotKeySpec) -> Void

    @State private var recording = false
    @State private var monitor: Any?

    var body: some View {
        Button {
            if recording { stopRecording() } else { startRecording() }
        } label: {
            Text(recording ? "Press shortcut…" : spec.displayString)
                .font(MacFlightFont.button(13))
                .monospaced()
                .foregroundStyle(recording ? .white : MacFlightPalette.ink)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(
                    recording ? MacFlightPalette.action : MacFlightPalette.ink.opacity(0.09),
                    in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                )
        }
        .buttonStyle(.plain)
        .accessibilityLabel(recording ? "Recording shortcut. Press a key combination or Escape to cancel." : "Shortcut \(spec.displayString). Press to change.")
        .onDisappear { stopRecording() }
    }

    private func startRecording() {
        recording = true
        onRecordingChange(true)
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if event.keyCode == UInt16(kVK_Escape) && event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty {
                stopRecording()
                return nil
            }
            let captured = HotKeySpec.from(
                keyCode: event.keyCode,
                modifiers: event.modifierFlags.intersection([.command, .option, .control, .shift])
            )
            stopRecording(restoreShortcut: false)
            onCapture(captured)
            return nil
        }
    }

    private func stopRecording(restoreShortcut: Bool = true) {
        let wasRecording = recording
        recording = false
        if let monitor {
            NSEvent.removeMonitor(monitor)
            self.monitor = nil
        }
        if wasRecording && restoreShortcut {
            onRecordingChange(false)
        }
    }
}

@MainActor
final class SettingsWindowController {
    private var window: NSWindow?

    func show(
        hotKeyManager: HotKeyManager,
        defaults: UserDefaults = .standard,
        fetchModels: @escaping @Sendable () async -> [ModelChoice],
        desk: AccountDesk,
        memoryHost: MacBrain?,
        onShortcutChanged: @escaping (HotKeySpec) -> Void,
        onOpenPermissions: @escaping () -> Void
    ) {
        if let window {
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        let view = SettingsView(
            hotKeyManager: hotKeyManager,
            fetchModels: fetchModels,
            desk: desk,
            memoryHost: memoryHost,
            onShortcutChanged: onShortcutChanged,
            onOpenPermissions: onOpenPermissions
        )
        .defaultAppStorage(defaults)
        let host = NSHostingController(rootView: view)
        let win = NSWindow(contentViewController: host)
        win.title = "Kestrel Settings"
        win.styleMask = [.titled, .closable, .resizable]
        win.isReleasedWhenClosed = false
        win.titlebarAppearsTransparent = true
        win.backgroundColor = NSColor(srgbRed: 0.969, green: 0.957, blue: 0.918, alpha: 1)
        win.center()
        win.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        self.window = win
    }
}

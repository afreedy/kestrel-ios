import AppKit
import ApplicationServices
import CoreGraphics
import Foundation
import Observation

/// Parsed command-line launch flags for the Mac app.
struct LaunchOptions: Equatable, Sendable {
    var demo = false
    var demoPhase: String?
    var demoTyping = false
    var startIdle = false
    var openFirstRun = false
    var openSettings = false
    var showInCaptures = false
    var askText: String?

    static func parse(_ arguments: [String]) -> LaunchOptions {
        var opts = LaunchOptions()
        var i = 1
        while i < arguments.count {
            let arg = arguments[i]
            switch arg {
            case "--demo":
                opts.demo = true
            case "--demo-phase":
                if i + 1 < arguments.count {
                    opts.demoPhase = arguments[i + 1]
                    opts.demo = true
                    i += 1
                }
            case "--demo-typing":
                opts.demoTyping = true
            case "--idle":
                opts.startIdle = true
            case "--first-run":
                opts.openFirstRun = true
            case "--settings":
                opts.openSettings = true
            case "--show-in-captures":
                opts.showInCaptures = true
            case "--ask":
                if i + 1 < arguments.count {
                    opts.askText = arguments[i + 1]
                    i += 1
                }
            default:
                if arg.hasPrefix("--ask=") {
                    opts.askText = String(arg.dropFirst("--ask=".count))
                } else if arg.hasPrefix("--demo-phase=") {
                    opts.demoPhase = String(arg.dropFirst("--demo-phase=".count))
                    opts.demo = true
                }
            }
            i += 1
        }
        return opts
    }
}

/// Silent voice used in `--ask` mode so spoken replies stay off without touching the owner's `speak` default.
@MainActor
final class SilentVoice: MacVoiceSpeaking {
    var enabled: Bool {
        get { false }
        set {}
    }
    var isSpeaking: Bool { false }
    var onSpeakingChange: ((Bool) -> Void)?
    func say(_ text: String) {}
    func stop() {}
}

/// Tracks `--ask "text"` progress, emitting phase/step/reply changes and finishing when the request ends.
@MainActor
final class AskSession {
    private nonisolated static let began = ProcessInfo.processInfo.systemUptime
    let prompt: String
    private let output: (String) -> Void
    private let onFinish: (Int32) -> Void

    private var lastPhase: CallState.Phase?
    private var lastStep = ""
    private var lastReply = ""
    private(set) var sent = false
    private(set) var sawWork = false
    private(set) var sawReply = false
    private(set) var finished = false

    init(
        prompt: String,
        output: @escaping (String) -> Void = { line in
            print(String(format: "%6.2f ", ProcessInfo.processInfo.systemUptime - AskSession.began) + line)
            fflush(stdout)
        },
        onFinish: @escaping (Int32) -> Void
    ) {
        self.prompt = prompt
        self.output = output
        self.onFinish = onFinish
    }

    func note(_ line: String) {
        if !finished { output("  " + line) }
    }

    func markSent() {
        sent = true
    }

    func observe(phase: CallState.Phase, step: String, reply: String) {
        guard !finished else { return }

        let cleanStep = step.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanStep.isEmpty && cleanStep != lastStep {
            lastStep = cleanStep
            output("step: \(cleanStep)")
        }

        let cleanReply = reply.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanReply.isEmpty && cleanReply != lastReply {
            lastReply = cleanReply
            if sent { sawReply = true }
            output("reply: \(cleanReply)")
        }

        if phase != lastPhase {
            lastPhase = phase
            output("phase: \(Self.label(for: phase))")
        }

        if sent {
            switch phase {
            case .thinking, .acting, .speaking:
                sawWork = true
            case .listening:
                if sawWork || sawReply {
                    finish(exitCode: 0)
                }
            case .idle:
                finish(exitCode: 0)
            case .failed:
                finish(exitCode: 1)
            case .starting, .paused:
                break
            }
        } else if case .failed = phase {
            finish(exitCode: 1)
        }
    }

    func finish(exitCode: Int32) {
        guard !finished else { return }
        finished = true
        onFinish(exitCode)
    }

    static func label(for phase: CallState.Phase) -> String {
        switch phase {
        case .idle: "idle"
        case .starting: "starting"
        case .listening: "listening"
        case .thinking: "thinking"
        case .acting: "acting"
        case .paused: "paused"
        case .speaking: "speaking"
        case .failed(let message): message.isEmpty ? "failed" : "failed: \(message)"
        }
    }
}

/// Coordinates the menu bar app, floating overlay, Kestrel pointer, global shortcut, take-over tap,
/// settings, and first-run setup. The lead can plug in the real `MacCallControl` in one line.
@MainActor
public final class AppCore: NSObject, NSApplicationDelegate {
    private let state: CallState
    private let makeCall: @MainActor (CallState) -> any MacCallControl
    private let fetchModels: @Sendable () async -> [ModelChoice]
    private let accounts: AccountDesk
    private let memoryHost: MacBrain?
    private let defaults: UserDefaults
    private let showInCapturesOverride: Bool
    private let isScreenLocked: @MainActor () -> Bool
    private let hasHandoffPermissions: @MainActor () -> Bool

    private var activeCall: (any MacCallControl)?
    private var startTask: Task<Void, Never>?
    private var heardLast = ""
    private var overlay: OverlayController!
    private var pointerOverlay: PointerOverlayController!
    private var hotKeyManager: HotKeyManager!
    private var takeOverMonitor: TakeOverMonitor!
    private let settingsWindow = SettingsWindowController()
    private let firstRunWindow = FirstRunWindowController()

    private var statusItem: NSStatusItem?
    private var toggleMenuItem: NSMenuItem?
    private var updateMenuItem: NSMenuItem?
    private var observing = false

    private var demoMode = false
    private var demoTyping = false
    private var startIdle = false
    private var openFirstRunOnLaunch = false
    private var openSettingsOnLaunch = false
    private var askPrompt: String?
    private var askSession: AskSession?
    private var unusedField: Task<Void, Never>?
    private var sendingDraft = false

    /// Primary composition point for the lead to wire `MacCall` and model discovery in one line.
    init(
        state: CallState? = nil,
        makeCall: @escaping @MainActor (CallState) -> any MacCallControl,
        models: @escaping @Sendable () async -> [ModelChoice] = { [] },
        accounts: AccountDesk? = nil,
        memoryHost: MacBrain? = nil,
        defaults: UserDefaults = .standard,
        showInCapturesOverride: Bool = false,
        isScreenLocked: @escaping @MainActor () -> Bool = AppCore.systemScreenLocked,
        hasHandoffPermissions: @escaping @MainActor () -> Bool = AppCore.systemHandoffPermissions
    ) {
        self.state = state ?? CallState()
        self.makeCall = makeCall
        self.fetchModels = models
        self.accounts = accounts ?? .pretend([])
        self.memoryHost = memoryHost
        self.defaults = defaults
        self.showInCapturesOverride = showInCapturesOverride
        self.isScreenLocked = isScreenLocked
        self.hasHandoffPermissions = hasHandoffPermissions
        super.init()
    }

    /// Public entry point used by `Mac/Sources/Kestrel/main.swift`.
    public static func run(arguments: [String] = CommandLine.arguments) -> Never {
        let options = LaunchOptions.parse(arguments)
        let state = CallState()
        let isAsk = options.askText != nil
        let brain = MacBrain(hostMemory: !isAsk, mobileWake: DevicectlWake())
        let skills = SkillDesk(platform: "mac", file: URL.applicationSupportDirectory.appending(path: "Kestrel/skills.json"), version: MacApps.version) { try await brain.skills($0) }
        if !options.demo { brain.desk = skills }
        let core = options.demo
            ? AppCore(
                state: state,
                makeCall: { FakeCall(state: $0, pinnedPhase: options.demoPhase) },
                models: { FakeCall.demoModels },
                accounts: .pretend(FakeCall.demoAccounts),
                defaults: UserDefaults(suiteName: "io.github.afreedy.kestrel.mac.demo") ?? .standard,
                showInCapturesOverride: options.showInCaptures
            )
            : AppCore(
                state: state,
                makeCall: { state in
                    PreciseText.shared.warm()
                    if isAsk {
                        // Spoken replies stay off in `--ask` without modifying the owner's `speak` default.
                        return MacCall(body: MacBody(), state: state, brain: brain, voice: SilentVoice(), skills: skills, guides: .live, handoffCloseDelay: 0)
                    }
                    VoiceStore.shared.hush()
                    VoiceStore.shared.warm()
                    return MacCall(body: MacBody(), state: state, brain: brain, voice: MacVoice(neural: VoiceStore.shared), skills: skills, guides: .live)
                },
                models: { await brain.models() },
                accounts: .live(brain),
                memoryHost: isAsk ? nil : brain,
                showInCapturesOverride: options.showInCaptures
            )
        core.demoMode = options.demo
        core.demoTyping = options.demoTyping
        core.startIdle = options.startIdle
        core.openFirstRunOnLaunch = options.openFirstRun
        core.openSettingsOnLaunch = options.openSettings
        core.askPrompt = options.askText

        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        app.delegate = core
        app.run()
        exit(0)
    }

    public func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        setupComponents()
        setupStatusBar()
        startObservingState()
        if !demoMode { MacBrain.warmPath(); PreciseText.shared.prepare() }
        if !demoMode, askPrompt == nil {
            if let memoryHost {
                memoryHost.setHandoffHandlers(
                    canAccept: { [weak self] handoff in
                        self?.evaluateIncomingHandoff(handoff) ?? .reject(reason: "unavailable")
                    },
                    onClaimed: { [weak self] handoff in
                        self?.acceptHandoff(handoff)
                    }
                )
                Task { await memoryHost.startHost() }
            }
            VoiceStore.shared.inCall = { [weak self] in self?.state.live ?? false }
            // Its files are there before the first call then.
            Task.detached(priority: .utility) { _ = await SecondHearing.locale(for: .current) }
            if defaults.object(forKey: MacVoice.enabledKey) as? Bool ?? true { VoiceStore.shared.get() }
        }

        if askPrompt == nil, !demoMode || Updates.tried {
            Updates.shared.inUse = { [weak self] in
                guard let self else { return false }
                if self.state.live || self.overlay.presentation.visible || NSApp.windows.contains(where: { $0.isVisible && $0.styleMask.contains(.titled) }) { return true }
                return await self.memoryHost?.quiet() == false
            }
            Updates.shared.start()
        }

        if let prompt = askPrompt {
            startAsk(prompt)
        } else if openFirstRunOnLaunch {
            openFirstRun()
        } else if openSettingsOnLaunch {
            openSettings()
        } else if startIdle {
            // Stay idle in the menu bar until triggered by shortcut or menu.
        } else if demoMode {
            startCall()
            if demoTyping {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
                    self?.overlay.setTyping(true)
                }
            }
        } else if !defaults.bool(forKey: "completedFirstRun") {
            openFirstRun()
        }
    }

    public func applicationWillTerminate(_ notification: Notification) {
        takeOverMonitor?.stop()
        hotKeyManager?.unregister()
        activeCall?.hangUp()
        memoryHost?.shutdown()
        Updates.shared.leave()
    }

    private func setupComponents() {
        overlay = OverlayController(
            state: state,
            defaults: defaults,
            showInCapturesOverride: showInCapturesOverride,
            onToggleMute: { [weak self] in self?.toggleMute() },
            onTogglePause: { [weak self] in self?.togglePause() },
            onEnd: { [weak self] in self?.endCall() },
            onSendDraft: { [weak self] text in self?.sendTyped(text) }
        )
        overlay.onTyping = { [weak self] in self?.typing($0) }
        pointerOverlay = PointerOverlayController(defaults: defaults, showInCapturesOverride: showInCapturesOverride)

        hotKeyManager = HotKeyManager(defaults: defaults)
        hotKeyManager.onTrigger = { [weak self] in
            self?.toggleCall()
        }
        hotKeyManager.registerCurrent()

        takeOverMonitor = TakeOverMonitor { [weak self] in
            self?.state.phase ?? .idle
        }
        takeOverMonitor.isOverlayPoint = { [weak self] point in
            self?.overlay.containsCGPoint(point) ?? false
        }
        takeOverMonitor.onEndCall = { [weak self] in
            self?.endCall()
        }
        takeOverMonitor.onTakeOver = { [weak self] in
            self?.handleTakeOver()
        }
    }

    private func setupStatusBar() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = item.button {
            if let bird = MacResources.menuBarBirdImage() {
                button.image = bird
            } else {
                button.title = "K"
            }
            button.toolTip = "Kestrel (\(hotKeyManager.current.displayString))"
            button.setAccessibilityLabel("Kestrel")
        }

        let menu = NSMenu()
        let toggle = NSMenuItem(title: "Start call", action: #selector(menuToggleCall), keyEquivalent: "")
        toggle.target = self
        menu.addItem(toggle)
        self.toggleMenuItem = toggle

        let typeItem = NSMenuItem(title: "Type a request…", action: #selector(menuTypeRequest), keyEquivalent: "")
        typeItem.target = self
        menu.addItem(typeItem)

        menu.addItem(.separator())

        let settingsItem = NSMenuItem(title: "Settings…", action: #selector(menuOpenSettings), keyEquivalent: ",")
        settingsItem.target = self
        menu.addItem(settingsItem)

        let permsItem = NSMenuItem(title: "Permissions…", action: #selector(menuOpenFirstRun), keyEquivalent: "")
        permsItem.target = self
        menu.addItem(permsItem)

        if Updates.shared.possible {
            let update = NSMenuItem(title: "Check for updates…", action: #selector(menuUpdate), keyEquivalent: "")
            update.target = self
            menu.addItem(update)
            updateMenuItem = update
        }

        menu.addItem(.separator())

        let quitItem = NSMenuItem(title: "Quit Kestrel", action: #selector(menuQuit), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)

        item.menu = menu
        self.statusItem = item
        refreshMenuTitles()
    }

    private func refreshMenuTitles() {
        let shortcut = hotKeyManager.current.displayString
        if case .ready = Updates.shared.state { updateMenuItem?.title = "Restart to update" } else { updateMenuItem?.title = "Check for updates…" }
        toggleMenuItem?.title = state.live ? "End call (\(shortcut))" : "Start call (\(shortcut))"
        statusItem?.button?.toolTip = state.live ? "Kestrel — Live (\(shortcut))" : "Kestrel (\(shortcut))"
    }

    private func startObservingState() {
        guard !observing else { return }
        observing = true
        trackStateChanges()
    }

    private func trackStateChanges() {
        withObservationTracking {
            _ = state.phase
            _ = state.step
            _ = state.reply
            _ = state.pointer
            _ = state.pointing
            _ = state.muted
            _ = state.live
            _ = state.heard
            _ = Updates.shared.state
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.applyObservedState()
                self.trackStateChanges()
            }
        }
        applyObservedState()
    }

    private func applyObservedState() {
        refreshMenuTitles()
        askSession?.observe(phase: state.phase, step: state.step, reply: state.reply)
        // They said it instead.
        if state.heard != heardLast {
            heardLast = state.heard
            if !heardLast.isEmpty, overlay.presentation.typing, overlay.presentation.draft.isEmpty { overlay.setTyping(false) }
        }

        switch state.phase {
        case .idle:
            // The call may have ended by itself, on a spoken goodbye.
            activeCall = nil
            takeOverMonitor.stop()
            pointerOverlay.hide()
            overlay.hide()
        case .failed:
            takeOverMonitor.stop()
            pointerOverlay.hide()
            overlay.show()
        default:
            overlay.show()
            if !takeOverMonitor.isRunning {
                takeOverMonitor.start()
            }
            if state.phase == .paused && demoMode && !overlay.presentation.tookOver {
                // Show the take-over copy in demo's paused beat as well.
                overlay.presentation.tookOver = true
            } else if state.phase != .paused {
                overlay.presentation.tookOver = false
            }
            pointerOverlay.update(pointer: state.pointer, pointing: state.pointing)
        }
    }

    // MARK: - Call Actions

    func toggleCall() {
        if state.live || overlay.presentation.visible {
            endCall()
        } else {
            startCall()
        }
    }

    func startCall(muted: Bool = false) {
        if case .failed = state.phase { activeCall?.hangUp(); activeCall = nil }
        state.muted = muted
        if activeCall == nil {
            activeCall = makeCall(state)
            state.phase = .starting
        }
        overlay.presentation.tookOver = false
        overlay.show()
        takeOverMonitor.start()
        guard let call = activeCall else { return }
        startTask?.cancel()
        startTask = Task { @MainActor [weak self] in
            await call.start()
            guard let self, self.activeCall === call else { return }
            if muted {
                self.state.muted = true
                call.muted = true
            }
        }
    }

    private func startAsk(_ prompt: String) {
        let trimmed = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            print("phase: failed: Empty request.")
            fflush(stdout)
            exit(1)
        }
        let session = AskSession(prompt: trimmed) { [weak self] code in
            self?.finishAsk(exitCode: code)
        }
        self.askSession = session
        MacCall.onNote = { [weak session] in session?.note($0) }
        startCall(muted: true)
        session.observe(phase: state.phase, step: state.step, reply: state.reply)
        let pendingStart = startTask
        Task { @MainActor [weak self] in
            await pendingStart?.value
            guard let self, let session = self.askSession, !session.finished else { return }
            session.observe(phase: self.state.phase, step: self.state.step, reply: self.state.reply)
            guard !session.finished, self.state.live, let call = self.activeCall else {
                session.finish(exitCode: self.state.live ? 0 : 1)
                return
            }
            self.state.muted = true
            call.muted = true
            session.markSent()
            call.say(trimmed)
        }
    }

    private func finishAsk(exitCode: Int32) {
        endCall()
        hotKeyManager?.unregister()
        fflush(stdout)
        exit(exitCode)
    }

    func endCall() {
        startTask?.cancel()
        startTask = nil
        takeOverMonitor.stop()
        pointerOverlay.hide()
        overlay.setTyping(false)
        activeCall?.hangUp()
        activeCall = nil
        state.phase = .idle
        state.pointer = nil
        overlay.hide()
    }

    func toggleMute() {
        guard state.live else { return }
        let next = !state.muted
        state.muted = next
        activeCall?.muted = next
    }

    func togglePause() {
        guard let call = activeCall else { return }
        if state.phase == .paused {
            overlay.presentation.tookOver = false
            takeOverMonitor.clearMovement()
            call.resume()
        } else if state.live {
            overlay.presentation.tookOver = false
            call.pause()
        }
    }

    func handleTakeOver() {
        guard state.phase == .acting, let call = activeCall else { return }
        overlay.presentation.tookOver = true
        call.pause()
    }

    /// An empty text field nobody uses doesn't hold up a task for longer than this.
    static let unused = Duration.seconds(10)
    private func typing(_ open: Bool) {
        unusedField?.cancel()
        unusedField = nil
        // What was typed comes before the steps that waited for it, so `sendTyped` lets go after it.
        guard open else { if !sendingDraft { activeCall?.composing = false }; return }
        activeCall?.composing = true
        unusedField = Task { [weak self] in
            while true {
                try? await Task.sleep(for: Self.unused)
                guard !Task.isCancelled, let self else { return }
                switch state.phase {
                case .thinking, .acting: if overlay.presentation.draft.isEmpty { return overlay.setTyping(false) }
                default: break
                }
            }
        }
    }

    func sendTyped(_ text: String) {
        sendingDraft = true
        overlay.setTyping(false)
        sendingDraft = false
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { activeCall?.composing = false; return }
        if activeCall == nil || !state.live {
            startCall()
        }
        let pendingStart = startTask
        Task { @MainActor [weak self] in
            await pendingStart?.value
            guard let self else { return }
            if self.state.live { self.activeCall?.say(trimmed) }
            // Opened again for another one by now, perhaps.
            self.activeCall?.composing = self.overlay.presentation.typing
        }
    }

    func evaluateIncomingHandoff(_ handoff: TaskHandoff) -> MacBrain.HandoffDecision {
        if let memoryHost, !memoryHost.handoffEnabled { return .reject(reason: "disabled") }
        guard !isScreenLocked() else { return .reject(reason: "locked") }
        // A call that failed still shows why, and is in nobody's way.
        var over = false
        if case .failed = state.phase { over = true }
        guard over || (!state.live && activeCall == nil) else { return .reject(reason: "busy") }
        guard hasHandoffPermissions() else { return .reject(reason: "permissions") }
        let name = Host.current().localizedName?.trimmingCharacters(in: .whitespacesAndNewlines)
        return .accept(target: name?.isEmpty == false ? name! : "your Mac")
    }

    func acceptHandoff(_ handoff: TaskHandoff) {
        startCall(muted: false)
        activeCall?.continueHandoff(handoff)
    }

    static func systemScreenLocked() -> Bool {
        guard let dict = CGSessionCopyCurrentDictionary() as? [String: Any] else { return false }
        if let locked = dict["CGSSessionScreenIsLocked"] as? Bool { return locked }
        if let locked = dict["CGSSessionScreenIsLocked"] as? NSNumber { return locked.boolValue }
        return false
    }

    static func systemHandoffPermissions() -> Bool {
        AXIsProcessTrusted() && CGPreflightScreenCaptureAccess()
    }

    func openSettings() {
        settingsWindow.show(
            hotKeyManager: hotKeyManager,
            defaults: defaults,
            fetchModels: fetchModels,
            desk: accounts,
            memoryHost: memoryHost,
            onShortcutChanged: { [weak self] _ in self?.refreshMenuTitles() },
            onOpenPermissions: { [weak self] in self?.openFirstRun() }
        )
    }

    func openFirstRun() {
        firstRunWindow.show(shortcutLabel: hotKeyManager.current.displayString, desk: accounts) { [weak self] in
            self?.defaults.set(true, forKey: "completedFirstRun")
        }
    }

    // MARK: - Menu Actions

    @objc private func menuToggleCall() { toggleCall() }

    @objc private func menuTypeRequest() {
        if !state.live {
            startCall()
        }
        overlay.setTyping(true)
    }

    @objc private func menuOpenSettings() { openSettings() }

    @objc private func menuOpenFirstRun() { openFirstRun() }

    @objc private func menuUpdate() {
        if case .ready = Updates.shared.state { return Updates.shared.restart(asked: true) }
        openSettings()
        Task { await Updates.shared.check() }
    }

    @objc private func menuQuit() {
        endCall()
        NSApp.terminate(nil)
    }
}

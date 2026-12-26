import AppKit
import Foundation
import Observation

/// Coordinates the menu bar app, floating overlay, Kestrel pointer, global shortcut, take-over tap,
/// settings, and first-run setup. The lead can plug in the real `MacCallControl` in one line.
@MainActor
public final class AppCore: NSObject, NSApplicationDelegate {
    private let state: CallState
    private let makeCall: @MainActor (CallState) -> any MacCallControl
    private let fetchModels: @Sendable () async -> [ModelChoice]
    private let defaults: UserDefaults

    private var activeCall: (any MacCallControl)?
    private var overlay: OverlayController!
    private var pointerOverlay: PointerOverlayController!
    private var hotKeyManager: HotKeyManager!
    private var takeOverMonitor: TakeOverMonitor!
    private let settingsWindow = SettingsWindowController()
    private let firstRunWindow = FirstRunWindowController()

    private var statusItem: NSStatusItem?
    private var toggleMenuItem: NSMenuItem?
    private var observing = false

    private var demoMode = false
    private var demoTyping = false
    private var startIdle = false
    private var openFirstRunOnLaunch = false
    private var openSettingsOnLaunch = false

    /// Primary composition point for the lead to wire `MacCall` and model discovery in one line.
    init(
        state: CallState? = nil,
        makeCall: @escaping @MainActor (CallState) -> any MacCallControl,
        models: @escaping @Sendable () async -> [ModelChoice] = { [] },
        defaults: UserDefaults = .standard
    ) {
        self.state = state ?? CallState()
        self.makeCall = makeCall
        self.fetchModels = models
        self.defaults = defaults
        super.init()
    }

    /// Public entry point used by `Mac/Sources/Kestrel/main.swift`.
    public static func run(arguments: [String] = CommandLine.arguments) -> Never {
        let isDemo = arguments.contains("--demo")
        let showInCaptures = arguments.contains("--show-in-captures")
        if showInCaptures {
            UserDefaults.standard.set(true, forKey: "showInCaptures")
        }
        let pinnedPhase: String? = {
            guard let idx = arguments.firstIndex(of: "--demo-phase"), idx + 1 < arguments.count else { return nil }
            return arguments[idx + 1]
        }()

        let state = CallState()
        let demo = isDemo || pinnedPhase != nil
        let core = demo
            ? AppCore(state: state, makeCall: { FakeCall(state: $0, pinnedPhase: pinnedPhase) }, models: { FakeCall.demoModels })
            : AppCore(state: state, makeCall: { MacCall(body: MacBody(), state: $0) }, models: { await MacBrain().models() })
        core.demoMode = demo
        core.demoTyping = arguments.contains("--demo-typing")
        core.startIdle = arguments.contains("--idle")
        core.openFirstRunOnLaunch = arguments.contains("--first-run")
        core.openSettingsOnLaunch = arguments.contains("--settings")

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

        if openFirstRunOnLaunch {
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
    }

    private func setupComponents() {
        overlay = OverlayController(
            state: state,
            defaults: defaults,
            onToggleMute: { [weak self] in self?.toggleMute() },
            onTogglePause: { [weak self] in self?.togglePause() },
            onEnd: { [weak self] in self?.endCall() },
            onSendDraft: { [weak self] text in self?.sendTyped(text) }
        )
        pointerOverlay = PointerOverlayController()

        hotKeyManager = HotKeyManager(defaults: defaults)
        hotKeyManager.onTrigger = { [weak self] in
            self?.toggleCall()
        }
        hotKeyManager.registerCurrent()

        takeOverMonitor = TakeOverMonitor { [weak self] in
            self?.state.phase ?? .idle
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
            _ = state.pointer
            _ = state.pointing
            _ = state.muted
            _ = state.live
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

    func startCall() {
        if case .failed = state.phase { activeCall?.hangUp(); activeCall = nil }
        if activeCall == nil {
            activeCall = makeCall(state)
            state.phase = .starting
        }
        overlay.presentation.tookOver = false
        overlay.show()
        takeOverMonitor.start()
        guard let call = activeCall else { return }
        Task { @MainActor in
            await call.start()
        }
    }

    func endCall() {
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

    func sendTyped(_ text: String) {
        overlay.setTyping(false)
        if activeCall == nil {
            startCall()
        }
        activeCall?.say(text)
    }

    func openSettings() {
        settingsWindow.show(
            hotKeyManager: hotKeyManager,
            fetchModels: fetchModels,
            onShortcutChanged: { [weak self] _ in self?.refreshMenuTitles() },
            onOpenPermissions: { [weak self] in self?.openFirstRun() }
        )
    }

    func openFirstRun() {
        firstRunWindow.show(shortcutLabel: hotKeyManager.current.displayString) { [weak self] in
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

    @objc private func menuQuit() {
        endCall()
        NSApp.terminate(nil)
    }
}

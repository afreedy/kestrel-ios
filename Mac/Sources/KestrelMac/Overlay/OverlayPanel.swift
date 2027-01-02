import AppKit
import SwiftUI

/// Borderless non-activating panel that floats above full-screen apps without stealing focus.
final class OverlayPanel: NSPanel {
    /// Only becomes true while the keyboard text-entry bar is open.
    var allowsKeyInput = false

    override var canBecomeKey: Bool { allowsKeyInput }
    override var canBecomeMain: Bool { false }
}

/// Hosting container that accepts first-click buttons without activating the app,
/// lets clicks outside the rounded capsule pass through to the app underneath,
/// and supports smooth dragging from the capsule body.
final class OverlayHostingView<Content: View>: NSHostingView<Content> {
    var cornerRadius: CGFloat = 30
    var onDragFinished: (() -> Void)?

    private var dragStartScreen: NSPoint?
    private var dragStartOrigin: NSPoint?

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = superview != nil ? convert(point, from: superview) : point
        let path = NSBezierPath(roundedRect: bounds, xRadius: cornerRadius, yRadius: cornerRadius)
        guard path.contains(local) else { return nil }
        return super.hitTest(point)
    }

    override func mouseDown(with event: NSEvent) {
        dragStartScreen = NSEvent.mouseLocation
        dragStartOrigin = window?.frame.origin
        super.mouseDown(with: event)
    }

    override func mouseDragged(with event: NSEvent) {
        guard let window, let startMouse = dragStartScreen, let startOrigin = dragStartOrigin else {
            super.mouseDragged(with: event)
            return
        }
        let now = NSEvent.mouseLocation
        var nextOrigin = NSPoint(
            x: startOrigin.x + (now.x - startMouse.x),
            y: startOrigin.y + (now.y - startMouse.y)
        )
        if let screen = window.screen ?? NSScreen.main {
            let display = DisplayFrame.from(screen)
            nextOrigin = OverlayPlacement.clamp(origin: nextOrigin, size: window.frame.size, in: display)
        }
        window.setFrameOrigin(nextOrigin)
    }

    override func mouseUp(with event: NSEvent) {
        if let start = dragStartOrigin, let current = window?.frame.origin,
           hypot(current.x - start.x, current.y - start.y) > 2 {
            onDragFinished?()
        }
        dragStartScreen = nil
        dragStartOrigin = nil
        super.mouseUp(with: event)
    }
}

/// Manages the overlay panel's lifecycle, fly-in/fly-out transitions, display memory, and sharingType.
@MainActor
final class OverlayController {
    let presentation = OverlayPresentation()
    private(set) var panel: OverlayPanel
    private let hostingView: OverlayHostingView<OverlayView>
    private let defaults: UserDefaults
    private let showInCapturesOverride: Bool
    private var currentSize = CGSize(width: OverlayPresentation.compactWidth, height: OverlayPresentation.topBarHeight)
    private var restingTopCenter: CGPoint?
    private var hideWorkItem: DispatchWorkItem?
    private var defaultsObserver: NSObjectProtocol?
    private var screenObserver: NSObjectProtocol?

    init(
        state: CallState,
        defaults: UserDefaults = .standard,
        showInCapturesOverride: Bool = false,
        onToggleMute: @escaping () -> Void,
        onTogglePause: @escaping () -> Void,
        onEnd: @escaping () -> Void,
        onSendDraft: @escaping (String) -> Void
    ) {
        self.defaults = defaults
        self.showInCapturesOverride = showInCapturesOverride
        let panel = OverlayPanel(
            contentRect: NSRect(origin: .zero, size: CGSize(width: OverlayPresentation.compactWidth, height: OverlayPresentation.topBarHeight)),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isFloatingPanel = true
        panel.becomesKeyOnlyIfNeeded = true
        panel.hidesOnDeactivate = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.sharingType = (showInCapturesOverride || defaults.bool(forKey: "showInCaptures")) ? .readOnly : .none

        self.panel = panel
        let presentationRef = self.presentation

        var sizeHandler: ((CGSize) -> Void)?
        var typingToggleHandler: (() -> Void)?

        let rootView = OverlayView(
            state: state,
            presentation: presentationRef,
            onToggleMute: onToggleMute,
            onTogglePause: onTogglePause,
            onEnd: onEnd,
            onToggleTyping: { typingToggleHandler?() },
            onSendDraft: { text in
                onSendDraft(text)
            },
            onSizeChange: { newSize in
                sizeHandler?(newSize)
            }
        )
        let host = OverlayHostingView(rootView: rootView)
        host.wantsLayer = true
        host.layer?.backgroundColor = NSColor.clear.cgColor
        panel.contentView = host
        self.hostingView = host

        sizeHandler = { [weak self] newSize in
            self?.resizeKeepingTopPinned(to: newSize)
        }
        typingToggleHandler = { [weak self] in
            self?.toggleTyping()
        }
        host.onDragFinished = { [weak self] in
            self?.rememberCurrentPosition()
        }

        defaultsObserver = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in self?.syncSharingType() }
        }
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in self?.clampToCurrentDisplay() }
        }
    }

    deinit {
        if let defaultsObserver { NotificationCenter.default.removeObserver(defaultsObserver) }
        if let screenObserver { NotificationCenter.default.removeObserver(screenObserver) }
    }

    func syncSharingType() {
        panel.sharingType = (showInCapturesOverride || defaults.bool(forKey: "showInCaptures")) ? .readOnly : .none
    }

    /// Whether a CGEvent top-left point lands inside the visible capsule (so clicking overlay buttons never triggers mouse take-over).
    func containsCGPoint(_ cgPoint: CGPoint) -> Bool {
        guard panel.isVisible else { return false }
        let appKit = DisplayCoordinates.appKitPoint(fromCGTopLeft: cgPoint, primaryHeight: DisplayCoordinates.primaryScreenHeight)
        guard panel.frame.contains(appKit) else { return false }
        let local = NSPoint(x: appKit.x - panel.frame.minX, y: appKit.y - panel.frame.minY)
        let path = NSBezierPath(
            roundedRect: NSRect(origin: .zero, size: panel.frame.size),
            xRadius: hostingView.cornerRadius,
            yRadius: hostingView.cornerRadius
        )
        return path.contains(local)
    }

    func show() {
        hideWorkItem?.cancel()
        hideWorkItem = nil
        syncSharingType()

        let screen = activeScreen()
        let display = DisplayFrame.from(screen)
        let targetOrigin = OverlayPlacement.restoredOrigin(for: currentSize, in: display, defaults: defaults)
        restingTopCenter = OverlayPlacement.topCenter(of: targetOrigin, size: currentSize)

        let wasVisible = panel.isVisible
        presentation.visible = true

        guard !wasVisible else { return }

        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if reduceMotion {
            panel.setFrame(NSRect(origin: targetOrigin, size: currentSize), display: true)
            panel.alphaValue = 1
            panel.orderFrontRegardless()
        } else {
            // Fly in smoothly from just above its resting place.
            let startOrigin = CGPoint(x: targetOrigin.x, y: targetOrigin.y + 18)
            panel.setFrame(NSRect(origin: startOrigin, size: currentSize), display: true)
            panel.alphaValue = 0
            panel.orderFrontRegardless()
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.28
                ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
                panel.animator().alphaValue = 1
                panel.animator().setFrameOrigin(targetOrigin)
            }
        }
    }

    func hide() {
        setTyping(false)
        presentation.tookOver = false
        guard panel.isVisible else {
            presentation.visible = false
            return
        }

        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if reduceMotion {
            presentation.visible = false
            panel.orderOut(nil)
            return
        }

        let endOrigin = CGPoint(x: panel.frame.origin.x, y: panel.frame.origin.y + 16)
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.22
            ctx.timingFunction = CAMediaTimingFunction(name: .easeIn)
            panel.animator().alphaValue = 0
            panel.animator().setFrameOrigin(endOrigin)
        }
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.presentation.visible = false
            self.panel.orderOut(nil)
            self.panel.alphaValue = 1
        }
        hideWorkItem?.cancel()
        hideWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.24, execute: work)
    }

    func toggleTyping() {
        setTyping(!presentation.typing)
    }

    /// Told when the text field opens or closes.
    var onTyping: ((Bool) -> Void)?

    func setTyping(_ open: Bool) {
        let changed = presentation.typing != open
        presentation.typing = open
        panel.allowsKeyInput = open
        if open {
            if !panel.isVisible { show() }
            panel.makeKey()
        } else {
            if panel.isKeyWindow {
                panel.resignKey()
            }
        }
        if changed { onTyping?(open) }
    }

    private func resizeKeepingTopPinned(to measured: CGSize) {
        let clampedW = max(OverlayPresentation.compactWidth, ceil(measured.width))
        let clampedH = max(OverlayPresentation.topBarHeight, ceil(measured.height))
        let targetSize = CGSize(width: clampedW, height: clampedH)
        guard abs(targetSize.width - currentSize.width) > 0.5 || abs(targetSize.height - currentSize.height) > 0.5 else {
            return
        }
        let oldFrame = panel.frame
        let anchor = restingTopCenter ?? OverlayPlacement.topCenter(of: oldFrame.origin, size: oldFrame.size)
        currentSize = targetSize
        hostingView.cornerRadius = clampedH > OverlayPresentation.topBarHeight + 4 ? 24 : 30

        var newOrigin = OverlayPlacement.origin(fromTopCenter: anchor, size: targetSize)
        let display = DisplayFrame.from(panel.screen ?? activeScreen())
        newOrigin = OverlayPlacement.clamp(origin: newOrigin, size: targetSize, in: display)
        restingTopCenter = OverlayPlacement.topCenter(of: newOrigin, size: targetSize)

        let newFrame = NSRect(origin: newOrigin, size: targetSize)
        if panel.isVisible && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.20
                ctx.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                panel.animator().setFrame(newFrame, display: true)
            }
        } else {
            panel.setFrame(newFrame, display: true)
        }
        panel.invalidateShadow()
    }

    private func rememberCurrentPosition() {
        let screen = panel.screen ?? activeScreen()
        let display = DisplayFrame.from(screen)
        restingTopCenter = OverlayPlacement.topCenter(of: panel.frame.origin, size: panel.frame.size)
        OverlayPlacement.save(origin: panel.frame.origin, size: panel.frame.size, in: display, defaults: defaults)
    }

    private func clampToCurrentDisplay() {
        guard panel.isVisible else { return }
        let display = DisplayFrame.from(panel.screen ?? activeScreen())
        let clamped = OverlayPlacement.clamp(origin: panel.frame.origin, size: panel.frame.size, in: display)
        panel.setFrameOrigin(clamped)
    }

    private func activeScreen() -> NSScreen {
        let mouse = NSEvent.mouseLocation
        return NSScreen.screens.first(where: { $0.frame.contains(mouse) }) ?? NSScreen.main ?? NSScreen.screens[0]
    }
}

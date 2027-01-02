import AppKit
import ApplicationServices
import Carbon.HIToolbox
import CoreGraphics
import Foundation
import os

/// Eyes and hands of Kestrel for Mac.
@MainActor final class MacBody: MacBodyControl {
    var onPoint: ((CGPoint, MacPointing) -> Void)?

    private final class LastLook: @unchecked Sendable {
        let image: CGImage, display: MacScreen.DisplayInfo, axNodes: [AXNode], items: [ScreenItem], scene: MacScene, secureBoxes: [CGRect], capturedAt: Double
        init(image: CGImage, display: MacScreen.DisplayInfo, axNodes: [AXNode], items: [ScreenItem], scene: MacScene, secureBoxes: [CGRect], capturedAt: Double) {
            (self.image, self.display, self.axNodes, self.items, self.scene, self.secureBoxes, self.capturedAt) = (image, display, axNodes, items, scene, secureBoxes, capturedAt)
        }
    }

    private struct ResolvedTarget {
        var display: MacScreen.DisplayInfo
        var fraction: CGPoint
        var global: CGPoint
        var label: String?
        var node: AXNode?
    }

    private var lastLook: LastLook?
    /// Latest known screen items for the active scene, reused as a zero-cost baseline for `expect` checks.
    private var recentScreen: (items: [ScreenItem], scene: MacScene)?
    /// Screen items read by `resolveTarget` immediately before the current step sent input.
    private var lastResolvedItems: (items: [ScreenItem], scene: MacScene)?
    /// Non-secret value of the focused field immediately before typing in the current step.
    private var lastBeforeTypedValue: String?
    private lazy var drawingOverlay = DrawingOverlay()
    /// Per-stage timing from the most recent look(), in milliseconds.
    var lastLookTiming: (captureMs: Double, axMs: Double, ocrMs: Double) = (0, 0, 0)

    init() {}

    // MARK: Eyes

    func look() async throws -> MacLook { try await capture(planning: false) }
    /// A plan may be made ahead while the last one still runs, so this doesn't change what the hands go by.
    func planningLook() async throws -> MacLook { try await capture(planning: true) }
    func use(_ look: MacLook) {
        if let source = look.source as? LastLook {
            lastLook = source
            recentScreen = (source.items, source.scene)
        }
    }

    private func capture(planning: Bool) async throws -> MacLook {
        let context = frontContext()
        let t0 = ProcessInfo.processInfo.systemUptime
        let axTask = Task { () -> (AXSnapshot, Double) in
            let s = await MacAX.snapshot(
                pid: context.pid,
                bundleID: context.bundleID,
                bundleURL: context.bundleURL,
                displayBounds: context.display.bounds
            )
            return (s, (ProcessInfo.processInfo.systemUptime - t0) * 1000)
        }
        async let imageTask = MacScreen.capture(display: context.display)

        let image = try await imageTask
        let capMs = (ProcessInfo.processInfo.systemUptime - t0) * 1000
        // A planner needs all three products of the same capture. Start encoding
        // while Vision and accessibility are working. Local checks skip this work.
        async let jpeg = planning ? MacPrompt.encode(image) : nil
        async let outline = planning ? ScreenPatch.outline(image) : nil
        let tOCR = ProcessInfo.processInfo.systemUptime
        // OCR runs off the main thread in parallel with whatever remains of the AX walk.
        async let ocrTimed: ([ScreenItem], Double) = {
            let found = await QuickText.shared.read(image)
            return (found, (ProcessInfo.processInfo.systemUptime - tOCR) * 1000)
        }()

        // The app describes itself live. Another picture once it has shows what moved
        // meanwhile. Reading the text takes longer than that, so nothing waits for it.
        async let after: CGImage? = planning ? Self.picture(of: context.display, after: axTask) : nil
        let (ax, axMs) = await axTask.value
        let (ocr, ocrMs) = await ocrTimed
        lastLookTiming = (capMs, axMs, ocrMs)
        let nodes = await Self.standing(ax.nodes, from: image, to: after)
        let items = MacFinder.merge(controls: nodes.map(\.item), ocr: ocr)

        let source = LastLook(image: image, display: context.display, axNodes: nodes, items: items, scene: context.scene, secureBoxes: ax.secureBoxes, capturedAt: t0)
        if !planning {
            lastLook = source
            recentScreen = (items, context.scene)
        }
        return MacLook(
            image: image,
            items: items,
            display: context.display.bounds,
            app: context.appName,
            window: ax.windowTitle,
            focus: ax.focusLabel,
            jpeg: await jpeg,
            outline: await outline,
            scene: context.scene,
            whole: ax.whole && nodes.count == ax.nodes.count,
            source: source,
            selection: ax.selection,
            open: MacApps.open(besides: context.pid),
            place: MacScreen.place(of: context.display.id)
        )
    }
    nonisolated private static func picture(of display: MacScreen.DisplayInfo, after walk: Task<(AXSnapshot, Double), Never>) async -> CGImage? {
        _ = await walk.value
        return try? await MacScreen.capture(display: display)
    }
    /// The controls whose place looks the same on both pictures. The others belong to another moment.
    nonisolated private static func standing(_ nodes: [AXNode], from old: CGImage, to new: CGImage?) async -> [AXNode] {
        guard let new else { return nodes }
        return await Task.detached(priority: .userInitiated) {
            guard ScreenPatch.differs(ScreenPatch.outline(old), ScreenPatch.outline(new)) else { return nodes }
            return nodes.filter { (ScreenPatch.change(old, new, x: $0.item.middle.x, y: $0.item.middle.y) ?? 0) <= 34 }
        }.value
    }

    // MARK: Hands

    var acceptsLocalCommands: Bool { true }

    var foregroundToken: String? {
        NSWorkspace.shared.frontmostApplication.map { "\($0.processIdentifier)" }
    }

    var foregroundBundle: String? { NSWorkspace.shared.frontmostApplication?.bundleIdentifier }

    var handoffContextDetails: [String] {
        var details = [String]()
        guard let app = NSWorkspace.shared.frontmostApplication else { return details }
        if let name = app.localizedName?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty {
            details.append("Mac app: \(name)")
        }
        let axApp = AXUIElementCreateApplication(app.processIdentifier)
        var focusedWin: CFTypeRef?
        if AXUIElementCopyAttributeValue(axApp, kAXFocusedWindowAttribute as CFString, &focusedWin) == .success,
           let winRef = focusedWin {
            let win = winRef as! AXUIElement
            var titleRef: CFTypeRef?
            if AXUIElementCopyAttributeValue(win, kAXTitleAttribute as CFString, &titleRef) == .success,
               let title = (titleRef as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
               !title.isEmpty {
                details.append("Mac window: \(String(title.prefix(200)))")
            }
            var docRef: CFTypeRef?
            if AXUIElementCopyAttributeValue(win, kAXDocumentAttribute as CFString, &docRef) == .success,
               let doc = (docRef as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
               !doc.isEmpty {
                details.append("Document: \(String(doc.prefix(260)))")
            }
        }
        return details
    }

    func runLocal(_ command: MacCommand) async -> MacOutcome {
        switch command {
        case .repeatScroll: return .held("There is no recent scroll here.")
        case .browserKeys(let chord):
            let supported = ["com.apple.Safari", "com.google.Chrome", "com.microsoft.edgemac",
                             "org.mozilla.firefox", "com.brave.Browser", "com.operasoftware.Opera"]
            guard let app = NSWorkspace.shared.frontmostApplication, let bundle = app.bundleIdentifier,
                  supported.contains(bundle), !Task.isCancelled else { return .held("No supported browser is in front.") }
            guard case .success(let keys) = MacKeys.parse(chord, layout: .current()) else { return .held("This shortcut is unavailable.") }
            guard NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier else {
                return .held("The foreground app changed.")
            }
            return switch await MacEvents.pressChord(keys, times: 1) {
            case .all: .sent("")
            case .some: .unsure("The shortcut may have been sent.")
            case .none: .held("Cancelled.")
            }
        case .step(let step):
            guard case .click(let target, .left) = step.act, let label = target.words else {
                return await run(step)
            }
            let context = frontContext()
            let snapshot = await MacAX.snapshot(pid: context.pid, bundleID: context.bundleID, bundleURL: context.bundleURL,
                                               displayBounds: context.display.bounds, budget: 0.18)
            let matches = snapshot.nodes.filter { $0.item.control && MacFinder.plain($0.item.words) == MacFinder.plain(label) }
            guard matches.count == 1, let node = matches.first, node.enabled, !node.secure,
                  MacAX.supportsPress(node.ref), !Task.isCancelled,
                  NSWorkspace.shared.frontmostApplication?.processIdentifier == context.pid else {
                return .held("There is no unique actionable control named \(label).")
            }
            let snapshotItems = snapshot.nodes.map(\.item)
            let preExisting = StepVerify.preExistingExpect(
                check: step.check, acts: true, opens: false, baseline: snapshotItems, shows: MacFinder.shows
            )
            onPoint?(MacScreen.toGlobal(node.item.middle, on: context.display.bounds), .press)
            let answer = await MacAX.press(node.ref)
            recentScreen = nil
            if answer == .success {
                if let preExisting {
                    await briefSettle(ms: 45)
                    return .sent(StepVerify.joinNote("Pressed \(label).", preExisting))
                }
                guard let check = step.check else { return .sent("") }
                guard await waitForCheck(check, limit: 2.5) else {
                    return .unsure("Pressed \(label), but \(describeCheck(check)) was not confirmed.")
                }
                return .did("")
            }
            if answer == .actionUnsupported { return .held("That control does not support pressing.") }
            return .unsure("The press may have landed.")
        }
    }

    func run(_ step: MacStep) async -> MacOutcome {
        if Task.isCancelled { return .held("Cancelled.") }
        var acted = false, shown = false
        var actionNote = ""
        lastResolvedItems = nil
        lastBeforeTypedValue = nil
        let isOpen: Bool = { if case .open = step.act { return true }; return false }()
        var preExistingNote: String?
        if step.acts, !isOpen, case .shows? = step.check {
            let baseline = cachedBaseline(for: frontContext())
            preExistingNote = StepVerify.preExistingExpect(
                check: step.check, acts: step.acts, opens: isOpen, baseline: baseline, shows: MacFinder.shows
            )
        }
        let willCheck = step.check != nil && preExistingNote == nil
        let checkLimit: Double = {
            switch step.act {
            case .open, .url: return 6.0
            default: return 2.5
            }
        }()

        switch step.act {
        case .open(let appName):
            let res = await openApp(appName)
            guard res.fine else { return res }
            acted = true
            shown = res.verified
            actionNote = res.note

        case .url(let url):
            let res = await openURL(url)
            guard res.fine else { return res }
            acted = true
            actionNote = res.note

        case .click(let target, let kind):
            let res = await performClick(target: target, kind: kind, hasCheck: willCheck)
            if case .held = res { return res }
            if preExistingNote == nil, let resolved = lastResolvedItems {
                preExistingNote = StepVerify.preExistingExpect(
                    check: step.check, acts: true, opens: false, baseline: resolved.items, shows: MacFinder.shows
                )
            }
            if case .unsure = res {
                // AXPress may have acted and changed the screen; let a non-pre-existing `expect` confirm if present.
                if preExistingNote == nil, let check = step.check, await waitForCheck(check, limit: checkLimit) {
                    return .did(res.note)
                }
                return res
            }
            acted = true
            actionNote = res.note

        case .set(let target, let desired):
            let res = await performSet(target: target, on: desired)
            guard res.fine else { return res }
            if case .already = res, step.check == nil { return res }
            if preExistingNote == nil, let resolved = lastResolvedItems {
                preExistingNote = StepVerify.preExistingExpect(
                    check: step.check, acts: true, opens: false, baseline: resolved.items, shows: MacFinder.shows
                )
            }
            acted = (res.fine && { if case .already = res { return false }; return true }())
            shown = res.verified
            actionNote = res.note

        case .type(let text, let into, let submit, let replace):
            let res = await performType(text: text, into: into, submit: submit, replace: replace, hasCheck: willCheck)
            guard res.fine else { return res }
            if preExistingNote == nil {
                var extra = lastResolvedItems?.items ?? []
                if let beforeVal = lastBeforeTypedValue, !beforeVal.isEmpty {
                    extra.append(ScreenItem(words: beforeVal, box: .zero))
                }
                preExistingNote = StepVerify.preExistingExpect(
                    check: step.check, acts: true, opens: false, baseline: extra, shows: MacFinder.shows
                )
            }
            acted = true
            shown = res.verified
            actionNote = res.note

        case .keys(let chordText, let times):
            let layout = MacKeys.LayoutMap.current()
            switch MacKeys.parse(chordText, layout: layout) {
            case .failure(let err):
                return .held(err.why)
            case .success(let chord):
                switch await MacEvents.pressChord(chord, times: times) {
                case .all: break
                case .some: return .unsure("Cancelled while sending \"\(chordText)\". It may have been sent.")
                case .none: return .held("Cancelled before sending \"\(chordText)\".")
                }
                acted = true
                actionNote = "Pressed \(chordText)."
                if !willCheck { await briefSettle(ms: 60) }
            }

        case .menu(let path):
            let context = frontContext()
            switch await MacAX.chooseMenu(pid: context.pid, path: path) {
            case .pressed(let label):
                acted = true
                actionNote = "Chose \(label)."
                if !willCheck { await briefSettle(ms: 70) }
            case .held(let why):
                return .held(why)
            case .unsure(let why):
                if preExistingNote == nil, let check = step.check, await waitForCheck(check, limit: checkLimit) {
                    return .did("Chose \(path.joined(separator: " > ")).")
                }
                return .unsure(why)
            }

        case .scroll(let way, let far, let at):
            let context = frontContext()
            let globalPt: CGPoint
            if let at {
                globalPt = MacScreen.toGlobal(at, on: context.display.bounds)
            } else if let winRect = MacScreen.frontWindowBounds(for: context.pid),
                      let clipped = winRect.intersection(context.display.bounds).nonEmpty {
                globalPt = CGPoint(x: clipped.midX, y: clipped.midY)
            } else {
                globalPt = CGPoint(x: context.display.bounds.midX, y: context.display.bounds.midY)
            }
            guard await MacEvents.scroll(way: way, far: far, at: globalPt) else {
                return .held("Cancelled while scrolling.")
            }
            acted = true
            actionNote = "Scrolled \(way.rawValue)."
            if !willCheck { await briefSettle(ms: 70) }

        case .drag(let from, let to):
            let fromRes = await resolveTarget(from)
            guard case .success(let start) = fromRes else {
                if case .failure(let why) = fromRes { return .held("Drag source: \(why.why)") }
                return .held("Couldn't find drag source.")
            }
            let toRes = await resolveTarget(to)
            guard case .success(let end) = toRes else {
                if case .failure(let why) = toRes { return .held("Drag target: \(why.why)") }
                return .held("Couldn't find drag target.")
            }
            if preExistingNote == nil, let resolved = lastResolvedItems {
                preExistingNote = StepVerify.preExistingExpect(
                    check: step.check, acts: true, opens: false, baseline: resolved.items, shows: MacFinder.shows
                )
            }
            onPoint?(start.global, .drag)
            let ok = await MacEvents.drag(from: start.global, to: end.global) { [weak self] pt in
                self?.onPoint?(pt, .drag)
            }
            guard ok else { return .unsure("Drag was interrupted before completion.") }
            acted = true
            actionNote = "Dragged."
            if preExistingNote != nil || !willCheck { await briefSettle(ms: 100) }

        case .wait(let words, let seconds):
            if let words {
                guard await waitForCheck(.shows(words), limit: seconds) else {
                    return .held("\"\(words)\" didn't appear within \(Int(seconds.rounded()))s.")
                }
                actionNote = "\"\(words)\" appeared."
            } else {
                let ns = UInt64(max(0.05, seconds) * 1_000_000_000)
                try? await Task.sleep(nanoseconds: ns)
                if Task.isCancelled { return .held("Cancelled while waiting.") }
                actionNote = "Waited \(String(format: "%.1f", seconds))s."
            }

        case .draw(let drawing):
            return await annotate(drawing, in: nil)

        case .clearDrawings:
            clearDrawings()
            return .did("Cleared drawings.")

        case .look:
            do {
                let looked = try await look()
                actionNote = "Looked at \(looked.app) (\(looked.items.count) items)."
            } catch {
                return .held("Look failed: \(error.localizedDescription)")
            }

        case .say, .remember, .forget, .learn, .ask, .answer, .done, .ignore, .hangUp, .handoff:
            break
        }

        if acted { recentScreen = nil }
        if let preExistingNote {
            if !acted { return .already(actionNote) }
            if willCheck && !shown { await briefSettle(ms: 55) }
            return .sent(StepVerify.joinNote(actionNote, preExistingNote))
        }
        if let check = step.check {
            guard await waitForCheck(check, limit: checkLimit) else {
                let why = "Sent, but \(describeCheck(check)) didn't come true."
                return acted ? .unsure(why) : .held(why)
            }
            shown = true
        }
        return acted && !shown ? .sent(actionNote) : .did(actionNote)
    }

    // MARK: Open app & URL

    private func openApp(_ query: String) async -> MacOutcome {
        let wanted = MacApps.plain(query)
        let running = NSWorkspace.shared.runningApplications.first { app in
            guard app.activationPolicy != .prohibited else { return false }
            if let loc = app.localizedName, MacApps.plain(loc) == wanted { return true }
            if let bundle = app.bundleURL?.deletingPathExtension().lastPathComponent,
               MacApps.plain(bundle) == wanted { return true }
            return false
        }

        if let running, running.isActive, MacAX.hasWindow(pid: running.processIdentifier),
           NSWorkspace.shared.frontmostApplication?.processIdentifier == running.processIdentifier {
            return .already("\(query) is already in front.")
        }

        let appURL: URL?
        if let running, let url = running.bundleURL {
            appURL = url
        } else {
            appURL = MacApps.shared.find(wanted)
        }

        let targetPID: pid_t
        if let url = appURL {
            let config = NSWorkspace.OpenConfiguration()
            config.activates = true
            do {
                let launched = try await NSWorkspace.shared.openApplication(at: url, configuration: config)
                targetPID = launched.processIdentifier
            } catch {
                return .held("Couldn't open \"\(query)\": \(error.localizedDescription)")
            }
        } else if let running {
            running.unhide()
            running.activate(options: [.activateAllWindows])
            targetPID = running.processIdentifier
        } else {
            return .held("No app found named \"\(query)\".")
        }

        let ready = await waitForFrontmost(pid: targetPID, requireWindow: true, limit: 6.0)
        if ready.frontmost && ready.hasWindow {
            return .did("Opened \(query).")
        }
        if ready.frontmost {
            return .did("Activated \(query).")
        }
        return .unsure("Launched \"\(query)\", but it didn't come to the front.")
    }

    private func openURL(_ url: URL) async -> MacOutcome {
        let browserURL = NSWorkspace.shared.urlForApplication(toOpen: url)
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        let targetPID: pid_t?
        if let browserURL {
            do {
                let app = try await NSWorkspace.shared.open([url], withApplicationAt: browserURL, configuration: config)
                targetPID = app.processIdentifier
            } catch {
                return .held("Couldn't open URL: \(error.localizedDescription)")
            }
        } else {
            guard NSWorkspace.shared.open(url) else {
                return .held("Couldn't open URL in default browser.")
            }
            targetPID = nil
        }
        if let pid = targetPID {
            let ready = await waitForFrontmost(pid: pid, requireWindow: true, limit: 6.0)
            // The browser is in front. Whether it shows that page, only a check can tell.
            return ready.frontmost ? .sent("Opened \(url.absoluteString).") : .unsure("Opened URL, but browser didn't come to the front.")
        }
        await briefSettle(ms: 200)
        return .sent("Opened \(url.absoluteString).")
    }

    private func waitForFrontmost(pid: pid_t, requireWindow: Bool, limit: Double) async -> (frontmost: Bool, hasWindow: Bool) {
        let start = ProcessInfo.processInfo.systemUptime
        let deadline = start + limit
        var frontSince: Double?
        while ProcessInfo.processInfo.systemUptime < deadline && !Task.isCancelled {
            let isFront = NSWorkspace.shared.frontmostApplication?.processIdentifier == pid
            if isFront {
                if frontSince == nil { frontSince = ProcessInfo.processInfo.systemUptime }
                let hasWin = MacAX.hasWindow(pid: pid)
                if !requireWindow || hasWin {
                    return (true, hasWin)
                }
                // If frontmost for > 1.2s with no window (e.g. Finder desktop), don't stall all 6s.
                if let since = frontSince, ProcessInfo.processInfo.systemUptime - since > 1.2 {
                    return (true, false)
                }
            }
            try? await Task.sleep(nanoseconds: 35_000_000)
        }
        let isFront = NSWorkspace.shared.frontmostApplication?.processIdentifier == pid
        return (isFront, isFront && MacAX.hasWindow(pid: pid))
    }

    // MARK: Click & Set

    private func performClick(target: MacStep.Target, kind: MacStep.Click, hasCheck: Bool) async -> MacOutcome {
        let resolved = await resolveTarget(target)
        guard case .success(let found) = resolved else {
            if case .failure(let why) = resolved { return .held(why.why) }
            return .held("Target not found.")
        }

        // Plain left click prefers AXPress when a matching control supports it.
        if kind == .left, let node = found.node, node.item.control {
            if !MacAX.isEnabled(node.ref) {
                return .held("\"\(node.item.words)\" is disabled.")
            }
            if MacAX.supportsPress(node.ref) {
                onPoint?(found.global, .press)
                let err = await MacAX.press(node.ref)
                if err == .success {
                    if !hasCheck { await briefSettle(ms: 45) }
                    return .sent("Pressed \(node.item.words).")
                }
                if err != .actionUnsupported {
                    // Do not blindly also post CGEvents: AXPress may have already acted.
                    return .unsure("AXPress on \"\(node.item.words)\" returned error \(err.rawValue); it may have acted.")
                }
            }
        }

        onPoint?(found.global, .press)
        if let stopped = await click(found, kind) { return stopped }
        if !hasCheck { await briefSettle(ms: 55) }
        return .sent("Clicked \(found.label ?? "spot").")
    }

    /// Nil when all of it was sent. Something that certainly lies over the target stops it.
    private func click(_ found: ResolvedTarget, _ kind: MacStep.Click) async -> MacOutcome? {
        let cover = OSAllocatedUnfairLock<String?>(initialState: nil), ref = found.node?.ref, point = found.global
        let posted = await MacEvents.click(at: point, kind: kind) {
            guard let ref, let name = await MacAX.cover(over: ref, at: point) else { return true }
            cover.withLock { $0 = name }
            return false
        }
        if let name = cover.withLock({ $0 }) { return .held("\"\(found.label ?? "That")\" is covered by \(name). Nothing was clicked.") }
        return switch posted {
        case .all: nil
        case .some: .unsure("Cancelled while clicking \"\(found.label ?? "spot")\". The click may have gone through.")
        case .none: .held("Cancelled before clicking.")
        }
    }

    private func performSet(target: MacStep.Target, on desired: Bool) async -> MacOutcome {
        let resolved = await resolveTarget(target)
        guard case .success(let found) = resolved else {
            if case .failure(let why) = resolved { return .held(why.why) }
            return .held("Control not found.")
        }
        let label = found.label ?? target.words ?? "control"
        guard let node = found.node else {
            return .held("Couldn't read whether \"\(label)\" is on or off. If the picture shows it, click it.")
        }
        let current = MacAX.toggleValue(node.ref) ?? node.item.on
        guard let current else {
            return .held("Couldn't read the state of \"\(label)\".")
        }
        if current == desired {
            return .already("\"\(label)\" was already \(desired ? "on" : "off").")
        }
        if !MacAX.isEnabled(node.ref) {
            return .held("\"\(label)\" is disabled.")
        }

        onPoint?(found.global, .press)
        if MacAX.supportsPress(node.ref) {
            let err = await MacAX.press(node.ref)
            if err != .success && err != .actionUnsupported {
                // Verify whether it actually flipped before reporting unsure; never click twice.
                if await waitForToggle(node.ref, equals: desired, limit: 1.0) {
                    return .did("\"\(label)\" is now \(desired ? "on" : "off").")
                }
                return .unsure("AXPress on \"\(label)\" returned error \(err.rawValue) and state didn't confirm.")
            }
            if err == .actionUnsupported {
                if let stopped = await click(found, .left) { return stopped }
            }
        } else {
            if let stopped = await click(found, .left) { return stopped }
        }

        if await waitForToggle(node.ref, equals: desired, limit: 2.0) {
            return .did("\"\(label)\" is now \(desired ? "on" : "off").")
        }
        // Re-check by name in case the AXUIElement recreated on toggle (common in SwiftUI/WebKit).
        if let words = target.words, await waitForCheck(desired ? .on(words) : .off(words), limit: 0.8) {
            return .did("\"\(label)\" is now \(desired ? "on" : "off").")
        }
        return .unsure("Toggled \"\(label)\", but it doesn't read as \(desired ? "on" : "off").")
    }

    private func waitForToggle(_ ref: AXElementRef, equals desired: Bool, limit: Double) async -> Bool {
        let deadline = ProcessInfo.processInfo.systemUptime + limit
        while ProcessInfo.processInfo.systemUptime < deadline && !Task.isCancelled {
            if MacAX.toggleValue(ref) == desired { return true }
            try? await Task.sleep(nanoseconds: 35_000_000)
        }
        return MacAX.toggleValue(ref) == desired
    }

    // MARK: Type

    private func performType(text: String, into: MacStep.Target?, submit: Bool, replace: Bool, hasCheck: Bool) async -> MacOutcome {
        let context = frontContext()
        var pressing = false
        if let into {
            // Read while the target is being found, so it costs no time of its own.
            async let had = MacAX.focusedElement(pid: context.pid)
            let resolved = await resolveTarget(into)
            guard case .success(let found) = resolved else {
                if case .failure(let why) = resolved { return .held(why.why) }
                return .held("Field not found.")
            }
            if found.node?.secure == true {
                return .held("Won't type into a password field.")
            }
            let before = await had
            onPoint?(found.global, .type)
            if let stopped = await click(found, .left) { return stopped }
            // Verify focus moved to a non-password field, and to this one.
            let focus = await waitForFocus(pid: context.pid, displayBounds: context.display.bounds, on: found, before: before, limit: 0.4)
            if focus.secure {
                return .held("Won't type into a password field.")
            }
            if focus.elsewhere {
                return .held("Clicked \"\(found.label ?? "field")\", but the keys still go to \(focus.label.map { "\"\($0)\"" } ?? "another field"). Nothing was typed.")
            }
            if !focus.matched && focus.role != nil && !focus.editable {
                return .held("Clicked \"\(found.label ?? "field")\", but focus is on \(focus.label ?? focus.role ?? "another control") instead of a text field.")
            }
        } else {
            let focus = await MacAX.focusedInfo(pid: context.pid, displayBounds: context.display.bounds)
            if focus.secure {
                return .held("Won't type into a password field.")
            }
            pressing = !focus.editable && !replace
            let pt: CGPoint
            if let box = focus.box {
                pt = MacScreen.toGlobal(CGPoint(x: box.midX, y: box.midY), on: context.display.bounds)
            } else {
                pt = CGPoint(x: context.display.bounds.midX, y: context.display.bounds.midY)
            }
            onPoint?(pt, .type)
        }

        var beforeValueForBaseline: String?
        let result = await StepVerify.finishType(
            text: text,
            replace: replace,
            submit: submit,
            readBefore: {
                let snap = await MacAX.focusedValue(pid: context.pid)
                if !snap.secure { beforeValueForBaseline = snap.value }
                return .init(value: snap.value, secure: snap.secure)
            },
            prepareReplace: {
                let layout = MacKeys.LayoutMap.current()
                if case .success(let selectAll) = MacKeys.parse("cmd+a", layout: layout) {
                    guard await MacEvents.pressChord(selectAll) == .all else { return false }
                    try? await Task.sleep(nanoseconds: 25_000_000)
                }
                return true
            },
            clearEmpty: {
                await MacEvents.pressChord(MacKeys.Chord(keyCode: CGKeyCode(kVK_Delete), flags: [])) == .all
            },
            sendText: {
                if pressing, let keys = MacEvents.keys(for: text, layout: MacKeys.LayoutMap.current()) {
                    return await MacEvents.pressKeys(keys)
                }
                return await MacEvents.typeUnicode(text)
            },
            readAfter: {
                let snap = await MacAX.focusedValue(pid: context.pid)
                return .init(value: snap.value, secure: snap.secure)
            },
            pressReturn: {
                await MacEvents.pressReturn() == .all
            },
            sleepMs: { ms in
                try? await Task.sleep(nanoseconds: ms * 1_000_000)
            }
        )
        if let val = beforeValueForBaseline, !val.isEmpty {
            lastBeforeTypedValue = val
        }
        let verified: Bool = { if case .did = result { return true }; return false }()
        if !hasCheck && (submit || !verified) {
            await briefSettle(ms: 60)
        }
        switch result {
        case .did(let note): return .did(note)
        case .sent(let note): return .sent(note)
        case .held(let note): return .held(note)
        case .unsure(let note): return .unsure(note)
        }
    }

    private func waitForFocus(pid: pid_t, displayBounds: CGRect, on found: ResolvedTarget, before: AXElementRef?, limit: Double) async -> (editable: Bool, secure: Bool, matched: Bool, elsewhere: Bool, role: String?, label: String?) {
        let deadline = ProcessInfo.processInfo.systemUptime + limit
        let spot = found.fraction, field = found.node.map { MacAX.takesText($0.role) } ?? false
        while true {
            let info = await MacAX.focusedInfo(pid: pid, displayBounds: displayBounds)
            if info.secure { return (false, true, false, false, info.role, info.label) }
            let focus = MacAim.Focus(editable: info.editable, box: info.box,
                                     target: MacAX.same(info.ref, found.node?.ref), moved: info.ref != nil && !MacAX.same(info.ref, before))
            let landed = MacAim.lands(focus, at: spot, field: field)
            if landed || ProcessInfo.processInfo.systemUptime >= deadline || Task.isCancelled {
                let near = info.box.map { MacAim.near($0, spot) } ?? false
                return (info.editable, false, landed || near, !landed && MacAim.elsewhere(focus, from: spot, field: field), info.role, info.label)
            }
            try? await Task.sleep(nanoseconds: 35_000_000)
        }
    }

    // MARK: Drawings

    func clearDrawings() { drawingOverlay.clear() }

    func annotate(_ drawing: MacDrawing, in look: MacLook?) async -> MacOutcome {
        guard !Task.isCancelled else { return .held("Cancelled.") }
        let context = frontContext()
        let bounds = context.display.bounds
        let moved = MacOutcome.held("The screen changed. Look again before drawing.")
        if look != nil, look?.scene != context.scene { return moved }

        func global(_ point: CGPoint) -> CGPoint { MacScreen.toGlobal(point, on: bounds) }
        func globalBox(_ box: CGRect) -> CGRect {
            CGRect(origin: global(box.origin), size: CGSize(width: box.width * bounds.width, height: box.height * bounds.height))
        }
        @Sendable func snapshot() async -> AXSnapshot {
            await MacAX.snapshot(pid: context.pid, bundleID: context.bundleID, bundleURL: context.bundleURL,
                                 displayBounds: bounds, budget: 0.18)
        }

        let ink: DrawingOverlay.Ink
        let drawnBounds: CGRect
        let secureBoxes: [CGRect]
        switch drawing {
        case .target(let shape, let target):
            guard let words = target.words else { return .held("Give the name of what to mark.") }
            // A cached unique AX match can skip a walk when a live read still
            // finds that element at the same visible bounds with the same label.
            let cached = lastLook
            if let cached, cached.scene == context.scene,
               ProcessInfo.processInfo.systemUptime - cached.capturedAt < 0.45,
               case .one(let item) = MacFinder.find(words, in: cached.axNodes.map(\.item), near: target.spot),
               let node = matchingNode(for: item, in: cached.axNodes),
               await MacAX.annotationStillMatches(node, displayBounds: bounds) {
                secureBoxes = cached.secureBoxes
                drawnBounds = annotationBox(item.box, shape: shape, on: bounds)
                ink = .area(shape, drawnBounds)
                break
            }

            let ax = await snapshot()
            secureBoxes = ax.secureBoxes
            let items = ax.nodes.map(\.item)
            var found = MacFinder.find(words, in: items, near: target.spot)
            if case .none = found, !Task.isCancelled {
                if let photo = try? await MacScreen.capture(display: context.display) {
                    let text = await QuickText.shared.read(photo)
                    found = MacFinder.find(words, in: MacFinder.merge(controls: items, ocr: text), near: target.spot)
                    if case .none = found, !Task.isCancelled,
                       let precise = await PreciseText.shared.read(photo, nonASCII: !words.allSatisfy(\.isASCII)) {
                        found = MacFinder.find(words, in: MacFinder.merge(controls: items, ocr: precise), near: target.spot)
                    }
                }
            }
            switch found {
            case .one(let item):
                drawnBounds = annotationBox(item.box, shape: shape, on: bounds)
                ink = .area(shape, drawnBounds)
            case .several(let matches): return .held(MacFinder.describeMultiple(words, matches: matches))
            case .none: return .held("I couldn’t find “\(words)” on this screen.")
            }

        case .area, .path, .label, .sketch:
            guard let look, look.scene == context.scene else {
                return .held("Look at the current screen before drawing by position.")
            }
            let samples: [CGPoint]
            switch drawing {
            case .area(let shape, let rect):
                drawnBounds = globalBox(rect)
                ink = .area(shape, drawnBounds)
                samples = [CGPoint(x: rect.midX, y: rect.midY), CGPoint(x: rect.minX, y: rect.minY),
                           CGPoint(x: rect.maxX, y: rect.maxY)]
            case .path(let shape, let points):
                guard let first = points.first, let last = points.last, points.count >= 2 else {
                    return .held("A stroke needs two points.")
                }
                let globalPoints = points.map(global)
                let coverage = globalPoints.reduce(CGRect.null) { $0.union(CGRect(origin: $1, size: .zero)) }
                drawnBounds = coverage.insetBy(dx: -5, dy: -5)
                ink = .path(shape, globalPoints)
                samples = [first, points[points.count / 2], last]
            case .sketch(let sketch):
                let path = sketch.path(in: bounds)
                drawnBounds = path.boundingBoxOfPath.insetBy(dx: -4, dy: -4)
                ink = .sketch(path)
                let region = sketch.path(in: CGRect(x: 0, y: 0, width: 1, height: 1)).boundingBoxOfPath
                samples = [CGPoint(x: region.midX, y: region.midY)]
            case .label(let text, let point):
                let p = global(point)
                drawnBounds = DrawingOverlay.labelBox(text, at: p, in: bounds)
                ink = .label(text, p)
                samples = [point]
            case .target:
                return .held("There is no drawing position.")
            }
            async let ax = snapshot()
            guard let fresh = try? await MacScreen.capture(display: context.display),
                  samples.allSatisfy({ point in
                      guard let difference = ScreenPatch.change(look.image, fresh, x: point.x, y: point.y) else { return false }
                      return difference <= 34
                  }) else { return moved }
            secureBoxes = await ax.secureBoxes
        }

        guard !Task.isCancelled else { return .held("Cancelled.") }
        guard frontContext().scene == context.scene else { return moved }
        guard drawnBounds.width > 1, drawnBounds.height > 1,
              bounds.intersects(drawnBounds) else { return .held("The drawing is outside the visible screen.") }
        guard !secureBoxes.contains(where: { globalBox($0).intersects(drawnBounds) }) else {
            return .held("I can’t draw over a password field.")
        }
        guard drawingOverlay.show(ink, on: context.display) else { return moved }
        return .did("Displayed the \(drawing.shape.rawValue).")
    }

    private func annotationBox(_ fraction: CGRect, shape: MacDrawing.Shape, on bounds: CGRect) -> CGRect {
        let box = CGRect(origin: MacScreen.toGlobal(fraction.origin, on: bounds),
                         size: CGSize(width: fraction.width * bounds.width, height: fraction.height * bounds.height))
        let padded = shape == .circle
            ? box.insetBy(dx: -max(8, box.width * 0.22), dy: -max(8, box.height * 0.22))
            : box.insetBy(dx: -5, dy: -4)
        return padded.intersection(bounds.insetBy(dx: 3, dy: 3))
    }

    // MARK: Target finding

    private struct TargetError: Error {
        let why: String
        init(_ why: String) { self.why = why }
    }

    private func resolveTarget(_ target: MacStep.Target) async -> Result<ResolvedTarget, TargetError> {
        let context = frontContext()

        // Position-only target: valid only while that patch still looks like the last look().
        if target.words == nil, let spot = target.spot {
            guard let last = lastLook else {
                return .failure(.init("Look at the screen before using a position without words."))
            }
            guard let fresh = try? await MacScreen.capture(display: last.display),
                  let change = ScreenPatch.change(last.image, fresh, x: spot.x, y: spot.y),
                  change <= 34 else {
                return .failure(.init("The screen changed there since the last look. Look again."))
            }
            let global = MacScreen.toGlobal(spot, on: last.display.bounds)
            let node = last.axNodes.first { $0.item.control && $0.item.box.contains(spot) }
            return .success(ResolvedTarget(display: last.display, fraction: spot, global: global, label: node?.item.words, node: node))
        }

        guard let words = target.words else {
            return .failure(.init("No target words or position given."))
        }

        // Tier 1: fresh AX walk alone (~10-40ms). If a unique control matches, no OCR needed.
        let ax = await MacAX.snapshot(
            pid: context.pid,
            bundleID: context.bundleID,
            bundleURL: context.bundleURL,
            displayBounds: context.display.bounds
        )
        let axItems = ax.nodes.map(\.item)
        if recentScreen?.scene == context.scene, let existing = recentScreen?.items {
            lastResolvedItems = (existing + axItems, context.scene)
        } else {
            lastResolvedItems = (axItems, context.scene)
        }
        let axFound = MacFinder.find(words, in: axItems, near: target.spot)
        if case .one(let item) = axFound, item.control {
            let node = matchingNode(for: item, in: ax.nodes)
            let global = MacScreen.toGlobal(item.middle, on: context.display.bounds)
            return .success(ResolvedTarget(display: context.display, fraction: item.middle, global: global, label: item.words, node: node))
        }

        // Tier 2: fresh capture + fast OCR merged with AX; accurate OCR fallback if still missing.
        guard let image = try? await MacScreen.capture(display: context.display) else {
            switch axFound {
            case .one(let item):
                let node = matchingNode(for: item, in: ax.nodes)
                return .success(ResolvedTarget(display: context.display, fraction: item.middle, global: MacScreen.toGlobal(item.middle, on: context.display.bounds), label: item.words, node: node))
            case .several(let matches):
                return .failure(.init(MacFinder.describeMultiple(words, matches: matches)))
            case .none:
                return .failure(.init(MacFinder.notThere(words, in: axItems)))
            }
        }

        let fastOCR = await QuickText.shared.read(image)
        var merged = MacFinder.merge(controls: axItems, ocr: fastOCR)
        lastResolvedItems = (merged, context.scene)
        var found = MacFinder.find(words, in: merged, near: target.spot)
        if case .none = found {
            let nonASCII = !words.allSatisfy(\.isASCII)
            if let accOCR = await PreciseText.shared.read(image, nonASCII: nonASCII) {
                merged = MacFinder.merge(controls: axItems, ocr: accOCR)
                lastResolvedItems = (merged, context.scene)
                found = MacFinder.find(words, in: merged, near: target.spot)
            }
        }

        switch found {
        case .one(let item):
            let node = matchingNode(for: item, in: ax.nodes)
            let global = MacScreen.toGlobal(item.middle, on: context.display.bounds)
            return .success(ResolvedTarget(display: context.display, fraction: item.middle, global: global, label: item.words, node: node))
        case .several(let matches):
            return .failure(.init(MacFinder.describeMultiple(words, matches: matches)))
        case .none:
            // No words there to find it by, such as an icon. Where the model saw it is good while that part looks the same.
            if let spot = target.spot, let last = lastLook, last.scene.pid == context.pid, last.display == context.display,
               let change = ScreenPatch.change(last.image, image, x: spot.x, y: spot.y), change <= 34 {
                let node = last.axNodes.first { $0.item.control && $0.item.box.contains(spot) }
                return .success(ResolvedTarget(display: context.display, fraction: spot, global: MacScreen.toGlobal(spot, on: context.display.bounds), label: node?.item.words, node: node))
            }
            return .failure(.init(MacFinder.notThere(words, in: merged)))
        }
    }

    private func matchingNode(for item: ScreenItem, in nodes: [AXNode]) -> AXNode? {
        if let exact = nodes.first(where: { $0.item == item }) { return exact }
        return nodes.first { $0.item.control && $0.item.box.insetBy(dx: -0.005, dy: -0.005).contains(item.middle) }
    }

    // MARK: Expect checking & settling

    private func cachedBaseline(for context: FrontContext) -> [ScreenItem]? {
        if let recent = recentScreen, recent.scene == context.scene, !recent.items.isEmpty {
            return recent.items
        }
        return nil
    }

    private func waitForCheck(_ check: MacStep.Check, limit: Double) async -> Bool {
        let deadline = ProcessInfo.processInfo.systemUptime + limit
        var accurateChecked = false
        while !Task.isCancelled {
            let context = frontContext()
            let ax = await MacAX.snapshot(
                pid: context.pid,
                bundleID: context.bundleID,
                bundleURL: context.bundleURL,
                displayBounds: context.display.bounds,
                budget: 0.18
            )
            let axItems = ax.nodes.map(\.item)
            if !axItems.isEmpty { recentScreen = (axItems, context.scene) }

            switch check {
            case .on(let words):
                if checkToggle(words, desired: true, in: axItems) { return true }
            case .off(let words):
                if checkToggle(words, desired: false, in: axItems) { return true }
            case .shows(let words):
                if MacFinder.shows(words, in: axItems) { return true }
                if let img = try? await MacScreen.capture(display: context.display) {
                    let fast = await QuickText.shared.read(img)
                    if !fast.isEmpty { recentScreen = (MacFinder.merge(controls: axItems, ocr: fast), context.scene) }
                    if MacFinder.shows(words, in: fast) { return true }
                    // Use accurate OCR once near deadline or for non-Latin scripts.
                    let remaining = deadline - ProcessInfo.processInfo.systemUptime
                    if !accurateChecked && (remaining < 0.8 || !words.allSatisfy(\.isASCII)) {
                        accurateChecked = true
                        let nonASCII = !words.allSatisfy(\.isASCII)
                        if let acc = await PreciseText.shared.read(img, nonASCII: nonASCII) {
                            if !acc.isEmpty { recentScreen = (MacFinder.merge(controls: axItems, ocr: acc), context.scene) }
                            if MacFinder.shows(words, in: acc) { return true }
                        }
                    }
                }
            case .gone(let words):
                if !MacFinder.shows(words, in: axItems),
                   let img = try? await MacScreen.capture(display: context.display) {
                    let fast = await QuickText.shared.read(img)
                    if !fast.isEmpty { recentScreen = (MacFinder.merge(controls: axItems, ocr: fast), context.scene) }
                    if !fast.isEmpty && !MacFinder.shows(words, in: fast) {
                        let nonASCII = !words.allSatisfy(\.isASCII)
                        // The quick read stands in while the precise one isn't ready, but it can't read every script.
                        let acc = await PreciseText.shared.read(img, nonASCII: nonASCII) ?? (nonASCII ? [] : fast)
                        if !acc.isEmpty && !MacFinder.shows(words, in: acc) {
                            // Confirm after a short beat so transient animation frames don't false-positive.
                            try? await Task.sleep(nanoseconds: 80_000_000)
                            if let img2 = try? await MacScreen.capture(display: context.display) {
                                let again = await QuickText.shared.read(img2)
                                if !again.isEmpty { recentScreen = (MacFinder.merge(controls: axItems, ocr: again), context.scene) }
                                if !again.isEmpty && !MacFinder.shows(words, in: again) { return true }
                            }
                        }
                    }
                }
            }

            if ProcessInfo.processInfo.systemUptime >= deadline { return false }
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        return false
    }

    private func checkToggle(_ words: String, desired: Bool, in items: [ScreenItem]) -> Bool {
        let wanted = MacFinder.plain(words)
        for item in items {
            let label = MacFinder.plain(item.words)
            guard label == wanted || MacFinder.alike(label) == MacFinder.alike(wanted) else { continue }
            if desired && item.picked { return true }
            if item.on == desired { return true }
        }
        return false
    }

    private func describeCheck(_ check: MacStep.Check) -> String {
        switch check {
        case .shows(let w): "\"\(w)\" on screen"
        case .gone(let w): "\"\(w)\" gone"
        case .on(let w): "\"\(w)\" on"
        case .off(let w): "\"\(w)\" off"
        }
    }

    private func briefSettle(ms: UInt64) async {
        guard !Task.isCancelled else { return }
        try? await Task.sleep(nanoseconds: ms * 1_000_000)
    }

    // MARK: Context

    private struct FrontContext: Sendable {
        var pid: pid_t
        var appName: String
        var bundleID: String?
        var bundleURL: URL?
        var display: MacScreen.DisplayInfo
        var window: MacScreen.WindowInfo?
        var scene: MacScene { MacScene(pid: pid, window: window, display: display) }
    }

    private func frontContext() -> FrontContext {
        let front = NSWorkspace.shared.frontmostApplication
        let pid = front?.processIdentifier ?? ProcessInfo.processInfo.processIdentifier
        let name = front?.localizedName ?? "Unknown"
        let displays = MacScreen.activeDisplays()
        let window = MacScreen.frontWindow(for: pid)
        let mousePt = CGEvent(source: nil)?.location
        let display = MacScreen.chooseDisplay(for: window?.bounds, fallbackPoint: mousePt, displays: displays)
            ?? MacScreen.DisplayInfo(id: CGMainDisplayID(), bounds: CGDisplayBounds(CGMainDisplayID()), scale: 1)
        return FrontContext(pid: pid, appName: name, bundleID: front?.bundleIdentifier, bundleURL: front?.bundleURL, display: display, window: window)
    }
}

private extension CGRect {
    var nonEmpty: CGRect? {
        guard !isNull, width > 1, height > 1 else { return nil }
        return self
    }
}

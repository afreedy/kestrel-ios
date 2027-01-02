import AppKit
import ApplicationServices
import CoreGraphics
import Foundation

/// Thread-safe box for AXUIElement so snapshots can be built off the main thread.
final class AXElementRef: @unchecked Sendable {
    let raw: AXUIElement
    init(_ raw: AXUIElement) { self.raw = raw }
}

/// One accessibility node kept alongside its ScreenItem so MacBody can AXPress or inspect it.
struct AXNode: Sendable {
    var ref: AXElementRef
    var item: ScreenItem
    var role: String
    var subrole: String?
    var enabled: Bool
    var secure: Bool
}

struct AXSnapshot: Sendable {
    var nodes: [AXNode]
    var windowTitle: String?
    var focusLabel: String?
    var selection: String?
    var secureBoxes: [CGRect] = []
    /// False when time or the cap ended the walk before the app did.
    var whole = true
}

struct AXFocusInfo: Sendable {
    var ref: AXElementRef?
    var role: String?
    var subrole: String?
    var label: String?
    var value: String?
    var editable: Bool
    var secure: Bool
    var box: CGRect?
}

/// Bounded off-main-thread Accessibility reader, menu walker, and Chrome/Electron enabler.
enum MacAX {
    private static let enabledLock = NSLock()
    private static var enabledPIDs = Set<pid_t>()
    private static var globalTimeoutSet = false

    private static func ensureGlobalTimeout() {
        let shouldSet = enabledLock.withLock {
            if globalTimeoutSet { return false }
            globalTimeoutSet = true
            return true
        }
        if shouldSet {
            AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), 0.12)
        }
    }

    private static let controlRoles: Set<String> = [
        "AXButton", "AXCheckBox", "AXSwitch", "AXRadioButton", "AXPopUpButton", "AXMenuButton",
        "AXMenuBarItem", "AXMenuItem", "AXLink", "AXTextField", "AXTextArea", "AXSearchField",
        "AXComboBox", "AXSlider", "AXTab", "AXTabButton", "AXSegmentedControl", "AXIncrementor",
        "AXDisclosureTriangle", "AXColorWell", "AXDateField", "AXToolbarButton",
    ]
    private static let toggleRoles: Set<String> = ["AXCheckBox", "AXSwitch", "AXRadioButton"]
    private static let editableRoles: Set<String> = ["AXTextField", "AXTextArea", "AXSearchField", "AXComboBox"]
    private static let visibleChildRoles: Set<String> = ["AXTable", "AXOutline", "AXList", "AXScrollArea"]
    private static let clipContainerRoles: Set<String> = ["AXWindow", "AXSheet", "AXDialog", "AXPopover", "AXScrollArea", "AXWebArea"]

    /// Clips an element frame to its enclosing window/scroll-area viewport.
    /// Returns nil when hidden or barely peeking (< 35% of small controls or <= 2 pt),
    /// so scrolled-off Finder/list items can never be clicked outside their window.
    static func clipFrame(_ rect: CGRect, to clip: CGRect) -> CGRect? {
        guard rect.width > 1, rect.height > 1, !clip.isNull, clip.width > 2, clip.height > 2 else { return nil }
        let visible = rect.intersection(clip)
        guard !visible.isNull, visible.width > 2, visible.height > 2 else { return nil }
        let minVisibleW = min(rect.width * 0.35, 8)
        let minVisibleH = min(rect.height * 0.35, 8)
        guard visible.width >= minVisibleW, visible.height >= minVisibleH else { return nil }
        return visible
    }

    /// Enables Chrome and Electron accessibility trees once per process.
    static func enableWebAccessibilityIfNeeded(pid: pid_t, bundleID: String?, bundleURL: URL?) {
        let already = enabledLock.withLock { enabledPIDs.contains(pid) }
        guard !already else { return }
        guard needsManualAccessibility(bundleID: bundleID, bundleURL: bundleURL) else { return }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.15)
        AXUIElementSetAttributeValue(app, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
        AXUIElementSetAttributeValue(app, "AXManualAccessibility" as CFString, kCFBooleanTrue)
        _ = enabledLock.withLock { enabledPIDs.insert(pid) }
        // Give Chromium/Electron one brief beat on first enable so its AXWebArea populates.
        Thread.sleep(forTimeInterval: 0.04)
    }

    private static func needsManualAccessibility(bundleID: String?, bundleURL: URL?) -> Bool {
        if let id = bundleID?.lowercased() {
            let markers = [
                "chrome", "chromium", "electron", "brave", "edgemac", "vivaldi", "opera",
                "arc", "slack", "vscode", "code", "discord", "notion", "figma", "obsidian",
                "linear", "spotify", "whatsapp", "cursor", "codex", "firefox", "dia", "comet",
            ]
            if markers.contains(where: { id.contains($0) }) { return true }
        }
        if let url = bundleURL {
            let frameworks = url.appendingPathComponent("Contents/Frameworks")
            let fm = FileManager.default
            if fm.fileExists(atPath: frameworks.appendingPathComponent("Electron Framework.framework").path) ||
                fm.fileExists(atPath: frameworks.appendingPathComponent("Chromium Embedded Framework.framework").path) {
                return true
            }
        }
        return false
    }

    /// Walks the frontmost app's focused window, sheets, popovers, open menus and menu bar.
    /// Runs off the main thread with a strict time budget and node cap so a hung app can't stall look().
    static func snapshot(
        pid: pid_t,
        bundleID: String?,
        bundleURL: URL?,
        displayBounds: CGRect,
        budget: Double = 0.25,
        nodeCap: Int = 1000
    ) async -> AXSnapshot {
        await withCheckedContinuation { cont in
            DispatchQueue.global(qos: .userInitiated).async {
                let result = walkSync(
                    pid: pid,
                    bundleID: bundleID,
                    bundleURL: bundleURL,
                    displayBounds: displayBounds,
                    budget: budget,
                    nodeCap: nodeCap
                )
                cont.resume(returning: result)
            }
        }
    }

    private static func walkSync(
        pid: pid_t,
        bundleID: String?,
        bundleURL: URL?,
        displayBounds: CGRect,
        budget: Double,
        nodeCap: Int
    ) -> AXSnapshot {
        ensureGlobalTimeout()
        enableWebAccessibilityIfNeeded(pid: pid, bundleID: bundleID, bundleURL: bundleURL)
        let deadline = ProcessInfo.processInfo.systemUptime + budget
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.12)

        var windowTitle: String?
        var focusLabel: String?, selection: String?
        var roots = [(el: AXUIElement, clip: CGRect)]()
        var seen = Set<UInt>()

        func validClip(_ rect: CGRect?) -> CGRect {
            guard let rect, rect.width > 10, rect.height > 10 else { return displayBounds }
            let inter = rect.intersection(displayBounds)
            return (!inter.isNull && inter.width > 10 && inter.height > 10) ? inter : displayBounds
        }

        func enqueueRoot(_ el: AXUIElement?, clip: CGRect) {
            guard let el else { return }
            let hash = CFHash(el)
            if seen.insert(hash).inserted { roots.append((el, clip)) }
        }

        // Focused window (or main window) and its sheets.
        let focusedWin = copyElement(app, kAXFocusedWindowAttribute) ?? copyElement(app, kAXMainWindowAttribute)
        if let win = focusedWin {
            windowTitle = nonEmpty(copyString(win, kAXTitleAttribute))
            let winClip = validClip(elementFrame(win))
            // Seed any AXWebArea first so Chrome/Electron page controls aren't crowded out by browser chrome.
            for web in findWebAreas(in: win, maxDepth: 8, deadline: deadline) {
                enqueueRoot(web, clip: winClip)
            }
            enqueueRoot(win, clip: winClip)
            for sheet in copyElements(win, "AXSheets") { enqueueRoot(sheet, clip: validClip(elementFrame(sheet))) }
        }

        // Sheets, popovers, dialogs, floating windows and open menus on the app.
        for win in copyElements(app, kAXWindowsAttribute).prefix(12) {
            if ProcessInfo.processInfo.systemUptime >= deadline { break }
            let role = copyString(win, kAXRoleAttribute) ?? ""
            let subrole = copyString(win, kAXSubroleAttribute) ?? ""
            if role == "AXPopover" || role == "AXMenu" ||
                ["AXPopover", "AXSheet", "AXDialog", "AXSystemDialog", "AXFloatingWindow"].contains(subrole) {
                enqueueRoot(win, clip: validClip(elementFrame(win)))
            }
            for sheet in copyElements(win, "AXSheets") { enqueueRoot(sheet, clip: validClip(elementFrame(sheet))) }
        }
        for child in copyElements(app, kAXChildrenAttribute).prefix(16) {
            if ProcessInfo.processInfo.systemUptime >= deadline { break }
            let role = copyString(child, kAXRoleAttribute) ?? ""
            if role == "AXMenu" || role == "AXPopover" || role == "AXSheet" {
                enqueueRoot(child, clip: validClip(elementFrame(child)))
            }
        }

        // Always inspect focused element so focusLabel is accurate even if the tree hits nodeCap.
        if let focused = copyElement(app, kAXFocusedUIElementAttribute) {
            focusLabel = describeFocused(focused)
            selection = selectedText(focused)
            let focusWinClip = copyElement(focused, kAXWindowAttribute).flatMap(elementFrame).map(validClip) ?? displayBounds
            enqueueRoot(focused, clip: focusWinClip)
        }

        // Menu bar titles and any open menu attached to them.
        var nodes = [AXNode]()
        var secureBoxes = [CGRect]()
        if ProcessInfo.processInfo.systemUptime < deadline, let menuBar = copyElement(app, kAXMenuBarAttribute) {
            for item in copyElements(menuBar, kAXChildrenAttribute).prefix(24) {
                if ProcessInfo.processInfo.systemUptime >= deadline { break }
                if let node = makeNode(item, displayBounds: displayBounds, forceControl: true) {
                    nodes.append(node)
                }
                // Only walk an open submenu under the menu bar item.
                for sub in copyElements(item, kAXChildrenAttribute).prefix(2) {
                    if copyString(sub, kAXRoleAttribute) == "AXMenu",
                       let frame = elementFrame(sub), frame.width > 1, frame.height > 1 {
                        enqueueRoot(sub, clip: displayBounds)
                    }
                }
            }
        }

        // BFS keeps top-level controls and dialogs ahead of deep DOM leaves when capped.
        var queue = roots
        var head = 0
        var visited = 0, cut = false
        let batchAttrs: [CFString] = [
            kAXRoleAttribute as CFString,
            kAXSubroleAttribute as CFString,
            kAXTitleAttribute as CFString,
            kAXDescriptionAttribute as CFString,
            kAXPositionAttribute as CFString,
            kAXSizeAttribute as CFString,
            kAXEnabledAttribute as CFString,
            kAXSelectedAttribute as CFString,
            kAXPlaceholderValueAttribute as CFString,
        ]

        while head < queue.count && visited < nodeCap && ProcessInfo.processInfo.systemUptime < deadline {
            let entry = queue[head]
            let el = entry.el
            let clip = entry.clip
            head += 1
            visited += 1

            let vals = copyMultiple(el, batchAttrs)
            let role = vals[0] as? String ?? ""
            let subrole = vals[1] as? String
            let title = nonEmpty(vals[2] as? String)
            let desc = nonEmpty(vals[3] as? String)
            let pos = extractPoint(vals[4])
            let size = extractSize(vals[5])
            let enabled = (vals[6] as? Bool) ?? ((vals[6] as? NSNumber)?.boolValue ?? true)
            let selected = (vals[7] as? Bool) ?? ((vals[7] as? NSNumber)?.boolValue ?? false)
            let placeholder = nonEmpty(vals[8] as? String)

            let rect: CGRect? = (pos != nil && size != nil) ? CGRect(origin: pos!, size: size!) : nil
            let effectiveClip: CGRect = (role == "AXMenu" || role == "AXMenuItem" || role == "AXMenuBarItem") ? displayBounds : clip
            // Skip subtrees whose container has a real frame completely outside its viewport clip.
            if let rect, rect.width > 2, rect.height > 2, !rect.intersects(effectiveClip), role != "AXWindow" {
                continue
            }

            let isSecure = isSecureField(el: el, role: role, subrole: subrole)
            if let rect, let visible = clipFrame(rect, to: effectiveClip),
               let box = MacScreen.toFraction(visible, on: displayBounds) {
                if isSecure { secureBoxes.append(box) }
                if let node = buildNode(
                    el: el, role: role, subrole: subrole, title: title, desc: desc,
                    placeholder: placeholder, enabled: enabled, selected: selected,
                    isSecure: isSecure, box: box
                ) {
                    nodes.append(node)
                }
            }

            // Narrow the clip when descending into a window, sheet, popover, scroll area or web area.
            var childClip = effectiveClip
            if role == "AXMenu" || role == "AXPopover" {
                childClip = validClip(rect)
            } else if clipContainerRoles.contains(role), let rect, rect.width > 10, rect.height > 10 {
                let narrowed = effectiveClip.intersection(rect)
                if narrowed.isNull || narrowed.width <= 2 || narrowed.height <= 2 {
                    continue
                }
                childClip = narrowed
            }

            // Enqueue children. Prefer visible children for large tables/lists/scroll areas.
            let children: [AXUIElement]
            if visibleChildRoles.contains(role) {
                let vis = copyElements(el, kAXVisibleChildrenAttribute)
                children = vis.isEmpty ? copyElements(el, kAXChildrenAttribute) : vis
            } else {
                children = copyElements(el, kAXChildrenAttribute)
            }
            cut = cut || children.count > 80
            for child in children.prefix(80) {
                let hash = CFHash(child)
                if seen.insert(hash).inserted {
                    queue.append((child, childClip))
                }
            }
        }

        return AXSnapshot(nodes: nodes, windowTitle: windowTitle, focusLabel: focusLabel, selection: selection, secureBoxes: secureBoxes,
                          whole: head >= queue.count && !cut && ProcessInfo.processInfo.systemUptime < deadline)
    }

    private static func makeNode(_ el: AXUIElement, displayBounds: CGRect, forceControl: Bool = false) -> AXNode? {
        guard let rect = elementFrame(el), let box = MacScreen.toFraction(rect, on: displayBounds) else { return nil }
        let role = copyString(el, kAXRoleAttribute) ?? ""
        let subrole = copyString(el, kAXSubroleAttribute)
        let title = nonEmpty(copyString(el, kAXTitleAttribute))
        let desc = nonEmpty(copyString(el, kAXDescriptionAttribute))
        let placeholder = nonEmpty(copyString(el, kAXPlaceholderValueAttribute))
        let enabled = copyBool(el, kAXEnabledAttribute) ?? true
        let selected = copyBool(el, kAXSelectedAttribute) ?? false
        let isSecure = isSecureField(el: el, role: role, subrole: subrole)
        return buildNode(
            el: el, role: role, subrole: subrole, title: title, desc: desc,
            placeholder: placeholder, enabled: enabled, selected: selected,
            isSecure: isSecure, box: box, forceControl: forceControl
        )
    }

    private static func buildNode(
        el: AXUIElement,
        role: String,
        subrole: String?,
        title: String?,
        desc: String?,
        placeholder: String?,
        enabled: Bool,
        selected: Bool,
        isSecure: Bool,
        box: CGRect,
        forceControl: Bool = false
    ) -> AXNode? {
        let isControl = forceControl || controlRoles.contains(role)
        let isToggle = toggleRoles.contains(role) || (role == "AXButton" && (subrole == "AXSwitch" || subrole == "AXToggle"))

        // Never read kAXValueAttribute on a secure text field.
        var toggleState: Bool?
        var textValue: String?
        if !isSecure {
            if isToggle {
                toggleState = readToggleState(el)
            } else if role == "AXStaticText" || role == "AXPopUpButton" || role == "AXComboBox" || role == "AXMenuButton" {
                textValue = nonEmpty(copyStringValue(el))
            } else if editableRoles.contains(role), title == nil, desc == nil, placeholder == nil {
                textValue = nonEmpty(copyStringValue(el))
            } else if role == "AXButton", title == nil, desc == nil {
                textValue = nonEmpty(copyStringValue(el))
            }
        }

        var label: String?
        if role == "AXStaticText" {
            // Static text's visible content is its AXValue; AXDescription is often a generic hint like "Edit field".
            label = textValue ?? title ?? desc
        } else {
            label = title ?? desc ?? placeholder
        }
        if label == nil, isControl, let titleEl = copyElement(el, kAXTitleUIElementAttribute) {
            let tRole = copyString(titleEl, kAXRoleAttribute)
            let tSub = copyString(titleEl, kAXSubroleAttribute)
            if tRole != "AXSecureTextField" && tSub != "AXSecureTextField" {
                label = nonEmpty(copyString(titleEl, kAXTitleAttribute)) ?? nonEmpty(copyStringValue(titleEl))
            }
        }
        if label == nil { label = textValue }
        if label == nil, isControl { label = nonEmpty(copyString(el, kAXHelpAttribute)) }
        guard var words = label?.trimmingCharacters(in: .whitespacesAndNewlines), !words.isEmpty else {
            return nil
        }
        if words.count > 240 { words = String(words.prefix(240)) }
        // Only emit interactive controls, toggles, static text, and rows/cells with text.
        let keep = isControl || isToggle || role == "AXStaticText" || role == "AXHeading" || role == "AXCell" || role == "AXRow" || role == "AXOutlineRow"
        guard keep else { return nil }

        let picked = selected || (role == "AXRadioButton" && toggleState == true)
        let item = ScreenItem(words: words, box: box, control: isControl, on: toggleState, picked: picked)
        return AXNode(ref: AXElementRef(el), item: item, role: role, subrole: subrole, enabled: enabled, secure: isSecure)
    }

    // MARK: Actions & Queries

    static func annotationStillMatches(_ old: AXNode, displayBounds: CGRect) async -> Bool {
        await withCheckedContinuation { cont in
            DispatchQueue.global(qos: .userInitiated).async {
                let fresh = makeNode(old.ref.raw, displayBounds: displayBounds)
                cont.resume(returning: fresh?.item == old.item && fresh?.secure == old.secure)
            }
        }
    }

    static func supportsPress(_ ref: AXElementRef) -> Bool {
        var names: CFArray?
        guard AXUIElementCopyActionNames(ref.raw, &names) == .success,
              let list = names as? [String] else { return false }
        return list.contains(kAXPressAction as String)
    }

    static func press(_ ref: AXElementRef) async -> AXError {
        await withCheckedContinuation { cont in
            DispatchQueue.global(qos: .userInitiated).async {
                AXUIElementSetMessagingTimeout(ref.raw, 0.5)
                let err = AXUIElementPerformAction(ref.raw, kAXPressAction as CFString)
                cont.resume(returning: err)
            }
        }
    }

    static func isEnabled(_ ref: AXElementRef) -> Bool {
        copyBool(ref.raw, kAXEnabledAttribute) ?? true
    }

    static func toggleValue(_ ref: AXElementRef) -> Bool? {
        let subrole = copyString(ref.raw, kAXSubroleAttribute)
        let role = copyString(ref.raw, kAXRoleAttribute)
        guard subrole != "AXSecureTextField", role != "AXSecureTextField" else { return nil }
        return readToggleState(ref.raw)
    }

    /// Reads info about the frontmost app's currently focused UI element without leaking passwords.
    static func focusedInfo(pid: pid_t, displayBounds: CGRect?) async -> AXFocusInfo {
        await withCheckedContinuation { cont in
            DispatchQueue.global(qos: .userInitiated).async {
                let app = AXUIElementCreateApplication(pid)
                AXUIElementSetMessagingTimeout(app, 0.15)
                guard let el = copyElement(app, kAXFocusedUIElementAttribute) else {
                    cont.resume(returning: AXFocusInfo(ref: nil, role: nil, subrole: nil, label: nil, value: nil, editable: false, secure: false, box: nil))
                    return
                }
                let role = copyString(el, kAXRoleAttribute)
                let subrole = copyString(el, kAXSubroleAttribute)
                let isSecure = isSecureField(el: el, role: role ?? "", subrole: subrole)
                let label = describeFocused(el)
                var settable: DarwinBoolean = false
                if !isSecure {
                    _ = AXUIElementIsAttributeSettable(el, kAXValueAttribute as CFString, &settable)
                }
                let editable = !isSecure && (editableRoles.contains(role ?? "") || (settable.boolValue && !toggleRoles.contains(role ?? "") && role != "AXSlider"))
                let value: String? = isSecure ? nil : copyStringValue(el)
                let box: CGRect?
                if let displayBounds, let rect = elementFrame(el) {
                    box = MacScreen.toFraction(rect, on: displayBounds)
                } else {
                    box = nil
                }
                cont.resume(returning: AXFocusInfo(
                    ref: AXElementRef(el),
                    role: role,
                    subrole: subrole,
                    label: label,
                    value: value,
                    editable: editable,
                    secure: isSecure,
                    box: box
                ))
            }
        }
    }

    static func takesText(_ role: String) -> Bool { editableRoles.contains(role) }
    static func same(_ a: AXElementRef?, _ b: AXElementRef?) -> Bool {
        guard let a, let b else { return false }
        return CFEqual(a.raw, b.raw)
    }
    /// What has the keys, without reading anything in it.
    static func focusedElement(pid: pid_t) async -> AXElementRef? {
        await Task.detached(priority: .userInitiated) {
            let app = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(app, 0.15)
            return copyElement(app, kAXFocusedUIElementAttribute).map(AXElementRef.init)
        }.value
    }

    private static let boxes: Set<String> = ["AXSheet", "AXPopover", "AXMenu", "AXDialog", "AXSystemDialog", "AXApplicationDialog", "AXApplicationAlertDialog"]
    /// Names what lies over `target` at `point`: another app's window, another window, or a dialog it isn't in.
    /// Nil when it is free or that isn't certain. A page may well put a link over its own text.
    /// Gives up after `limit`, so a slow app never holds up a click.
    static func cover(over target: AXElementRef, at point: CGPoint, limit: Double = 0.02) async -> String? {
        await Task.detached(priority: .userInitiated) { () -> String? in
            ensureGlobalTimeout()
            let deadline = ProcessInfo.processInfo.systemUptime + limit
            var late: Bool { ProcessInfo.processInfo.systemUptime > deadline }
            var raw: AXUIElement?
            guard AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(), Float(point.x), Float(point.y), &raw) == .success,
                  let hit = raw else { return nil }
            var chain = [AXUIElement](), at: AXUIElement? = hit, box: AXUIElement?
            while let one = at, chain.count < 24 {
                if CFEqual(one, target.raw) { return nil }
                guard !late else { return nil }
                chain.append(one)
                if box == nil, [kAXRoleAttribute, kAXSubroleAttribute].contains(where: { copyString(one, $0).map(boxes.contains) == true }) { box = one }
                at = copyElement(one, kAXParentAttribute)
            }
            if let box, !late {
                // The target may be in that dialog too.
                var up: AXUIElement? = target.raw, steps = 0
                while let one = up, steps < 24 {
                    if CFEqual(one, box) { return nil }
                    guard !late else { return nil }
                    up = copyElement(one, kAXParentAttribute); steps += 1
                }
                // Only a walk that reached the top says it isn't.
                if up == nil { return nonEmpty(copyString(box, kAXTitleAttribute)).map { "\"\($0)\"" } ?? "a dialog" }
            }
            guard !late, let over = copyElement(hit, kAXWindowAttribute), let under = copyElement(target.raw, kAXWindowAttribute),
                  !CFEqual(over, under) else { return nil }
            var owner: pid_t = 0
            guard AXUIElementGetPid(over, &owner) == .success, owner != ProcessInfo.processInfo.processIdentifier, !late else { return nil }
            return nonEmpty(copyString(over, kAXTitleAttribute)).map { "\"\($0)\"" }
                ?? NSRunningApplication(processIdentifier: owner)?.localizedName ?? "another window"
        }.value
    }

    /// Lightweight focused-field value read for typing verification (3 IPCs; never reads secure fields).
    static func focusedValue(pid: pid_t) async -> (value: String?, secure: Bool) {
        await withCheckedContinuation { cont in
            DispatchQueue.global(qos: .userInitiated).async {
                let app = AXUIElementCreateApplication(pid)
                AXUIElementSetMessagingTimeout(app, 0.15)
                guard let el = copyElement(app, kAXFocusedUIElementAttribute) else {
                    cont.resume(returning: (nil, false))
                    return
                }
                let meta = copyMultiple(el, [
                    kAXRoleAttribute as CFString,
                    kAXSubroleAttribute as CFString,
                    kAXRoleDescriptionAttribute as CFString,
                ])
                let role: String
                let subrole: String?
                let roleDesc: String?
                if let r = meta[0] as? String {
                    role = r
                    subrole = meta[1] as? String
                    roleDesc = meta[2] as? String
                } else if let r = copyString(el, kAXRoleAttribute) {
                    role = r
                    subrole = copyString(el, kAXSubroleAttribute)
                    roleDesc = (r == "AXTextField" || r == "AXTextArea") ? copyString(el, kAXRoleDescriptionAttribute) : nil
                } else {
                    cont.resume(returning: (nil, false))
                    return
                }
                if isSecureRole(role: role, subrole: subrole, roleDescription: roleDesc) {
                    cont.resume(returning: (nil, true))
                    return
                }
                cont.resume(returning: (copyStringValue(el), false))
            }
        }
    }

    /// Checks whether the frontmost app currently has at least one visible window with non-zero size.
    static func hasWindow(pid: pid_t) -> Bool {
        if MacScreen.frontWindowBounds(for: pid) != nil { return true }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.12)
        if let win = copyElement(app, kAXFocusedWindowAttribute) ?? copyElement(app, kAXMainWindowAttribute),
           let rect = elementFrame(win), rect.width > 10, rect.height > 10 {
            return true
        }
        return false
    }

    enum MenuResult: Sendable {
        case pressed(String)
        case held(String)
        case unsure(String)
    }

    /// Walks the frontmost app's AX menu bar by title (ignoring case, "…" vs "...") and AXPresses the leaf.
    static func chooseMenu(pid: pid_t, path: [String]) async -> MenuResult {
        await withCheckedContinuation { cont in
            DispatchQueue.global(qos: .userInitiated).async {
                let result = chooseMenuSync(pid: pid, path: path)
                cont.resume(returning: result)
            }
        }
    }

    private static func chooseMenuSync(pid: pid_t, path: [String]) -> MenuResult {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.5)
        guard let menuBar = copyElement(app, kAXMenuBarAttribute) else {
            return .held("Couldn't read the app's menu bar.")
        }
        var opened = [AXUIElement]()
        func closeOpened() {
            for item in opened.reversed() {
                _ = AXUIElementPerformAction(item, kAXCancelAction as CFString)
            }
        }

        let barItems = copyElements(menuBar, kAXChildrenAttribute)
        guard let top = barItems.first(where: { MacFinder.menuMatches(path[0], copyString($0, kAXTitleAttribute) ?? "") }) else {
            return .held("Menu \"\(path[0])\" wasn't found in the menu bar.")
        }
        if copyBool(top, kAXEnabledAttribute) == false {
            return .held("Menu \"\(path[0])\" is disabled.")
        }
        if path.count == 1 {
            let err = AXUIElementPerformAction(top, kAXPressAction as CFString)
            return err == .success ? .pressed(path[0]) : .unsure("Menu \"\(path[0])\" returned AX error \(err.rawValue).")
        }

        var currentItem = top
        for depth in 1..<path.count {
            let targetTitle = path[depth]
            let crumb = path[0...depth].joined(separator: " > ")
            var menu = findSubmenu(of: currentItem)
            var entries = menu.map { copyElements($0, kAXChildrenAttribute) } ?? []
            if entries.isEmpty {
                // Lazy menus populate only once opened.
                _ = AXUIElementPerformAction(currentItem, kAXPressAction as CFString)
                opened.append(currentItem)
                Thread.sleep(forTimeInterval: 0.05)
                menu = findSubmenu(of: currentItem)
                entries = menu.map { copyElements($0, kAXChildrenAttribute) } ?? []
            }
            guard let next = entries.first(where: { MacFinder.menuMatches(targetTitle, copyString($0, kAXTitleAttribute) ?? "") }) else {
                closeOpened()
                return .held("Menu item \"\(crumb)\" wasn't found.")
            }
            if copyBool(next, kAXEnabledAttribute) == false {
                closeOpened()
                return .held("Menu item \"\(crumb)\" is disabled.")
            }
            currentItem = next
        }

        let joined = path.joined(separator: " > ")
        let err = AXUIElementPerformAction(currentItem, kAXPressAction as CFString)
        if err == .success {
            return .pressed(joined)
        }
        // Modal items (like Print or Open) can return cannotComplete after opening a sheet.
        if err == .actionUnsupported {
            closeOpened()
            return .held("Menu item \"\(joined)\" can't be pressed.")
        }
        return .unsure("Menu item \"\(joined)\" was pressed, but macOS returned AX error \(err.rawValue).")
    }

    private static func findSubmenu(of item: AXUIElement) -> AXUIElement? {
        for child in copyElements(item, kAXChildrenAttribute) {
            if copyString(child, kAXRoleAttribute) == "AXMenu" { return child }
        }
        return nil
    }

    private static func findWebAreas(in root: AXUIElement, maxDepth: Int, deadline: Double) -> [AXUIElement] {
        var found = [AXUIElement]()
        var stack: [(AXUIElement, Int)] = [(root, 0)]
        var visited = 0
        while let (el, depth) = stack.popLast(), visited < 120, ProcessInfo.processInfo.systemUptime < deadline {
            visited += 1
            let role = copyString(el, kAXRoleAttribute) ?? ""
            if role == "AXWebArea" {
                found.append(el)
                if found.count >= 2 { break }
                continue
            }
            guard depth < maxDepth else { continue }
            // Skip toolbar/tab groups when hunting for the document web area.
            if role == "AXToolbar" || role == "AXTabGroup" || role == "AXMenuBar" { continue }
            for child in copyElements(el, kAXChildrenAttribute).prefix(20).reversed() {
                stack.append((child, depth + 1))
            }
        }
        return found
    }

    static func isSecureRole(role: String, subrole: String?, roleDescription: String?) -> Bool {
        if subrole == "AXSecureTextField" || role == "AXSecureTextField" { return true }
        if role == "AXTextField" || role == "AXTextArea" {
            if let desc = roleDescription?.lowercased(),
               desc.contains("secure") || desc.contains("password") {
                return true
            }
        }
        return false
    }

    private static func isSecureField(el: AXUIElement, role: String, subrole: String?) -> Bool {
        if subrole == "AXSecureTextField" || role == "AXSecureTextField" { return true }
        if role == "AXTextField" || role == "AXTextArea" {
            return isSecureRole(role: role, subrole: subrole, roleDescription: copyString(el, kAXRoleDescriptionAttribute))
        }
        return false
    }

    // MARK: Low-level AX helpers

    /// Asks how much is selected first, so that a whole book isn't copied. Web pages only know markers.
    private static func selectedText(_ el: AXUIElement) -> String? {
        guard !isSecureField(el: el, role: copyString(el, kAXRoleAttribute) ?? "", subrole: copyString(el, kAXSubroleAttribute)) else { return nil }
        func ask(_ what: String, _ about: CFTypeRef) -> String? {
            var out: CFTypeRef?
            return AXUIElementCopyParameterizedAttributeValue(el, what as CFString, about, &out) == .success ? out as? String : nil
        }
        var value: CFTypeRef?, text: String?
        if AXUIElementCopyAttributeValue(el, kAXSelectedTextRangeAttribute as CFString, &value) == .success, let value, CFGetTypeID(value) == AXValueGetTypeID() {
            var range = CFRange()
            guard AXValueGetValue(value as! AXValue, .cfRange, &range), range.length > 0 else { return nil }
            if range.length > MacPrompt.mostSelected {
                range.length = MacPrompt.mostSelected + 1
                text = AXValueCreate(.cfRange, &range).flatMap { ask(kAXStringForRangeParameterizedAttribute, $0) }
            } else { text = copyString(el, kAXSelectedTextAttribute) }
        } else if AXUIElementCopyAttributeValue(el, "AXSelectedTextMarkerRange" as CFString, &value) == .success, let value {
            text = ask("AXStringForTextMarkerRange", value)
        }
        return nonEmpty(text).map { String($0.prefix(MacPrompt.mostSelected + 1)) }
    }

    private static func describeFocused(_ el: AXUIElement) -> String? {
        let role = copyString(el, kAXRoleAttribute)
        let subrole = copyString(el, kAXSubroleAttribute)
        if let label = nonEmpty(copyString(el, kAXTitleAttribute))
            ?? nonEmpty(copyString(el, kAXDescriptionAttribute))
            ?? nonEmpty(copyString(el, kAXPlaceholderValueAttribute)) {
            return label
        }
        if let sub = nonEmpty(subrole) {
            return sub.hasPrefix("AX") ? String(sub.dropFirst(2)) : sub
        }
        if let role = nonEmpty(role) {
            return role.hasPrefix("AX") ? String(role.dropFirst(2)) : role
        }
        return nil
    }

    private static func readToggleState(_ el: AXUIElement) -> Bool? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, kAXValueAttribute as CFString, &value) == .success, let value else {
            return nil
        }
        if let b = value as? Bool { return b }
        if let n = value as? NSNumber {
            let i = n.intValue
            if i == 0 { return false }
            if i == 1 { return true }
        }
        return nil
    }

    private static func copyMultiple(_ el: AXUIElement, _ attrs: [CFString]) -> [Any?] {
        var out: CFArray?
        let err = AXUIElementCopyMultipleAttributeValues(el, attrs as CFArray, [], &out)
        guard err == .success, let array = out as? [Any] else {
            return Array(repeating: nil, count: attrs.count)
        }
        return array.map { item in
            if CFGetTypeID(item as CFTypeRef) == AXValueGetTypeID() {
                var axErr = AXError.success
                if AXValueGetType(item as! AXValue) == .axError,
                   AXValueGetValue(item as! AXValue, .axError, &axErr) {
                    return nil
                }
            }
            return item
        }
    }

    private static func copyElement(_ el: AXUIElement, _ attr: String) -> AXUIElement? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, attr as CFString, &value) == .success, let value,
              CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return (value as! AXUIElement)
    }

    private static func copyElements(_ el: AXUIElement, _ attr: String) -> [AXUIElement] {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, attr as CFString, &value) == .success,
              let array = value as? [AXUIElement] else { return [] }
        return array
    }

    private static func copyString(_ el: AXUIElement, _ attr: String) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, attr as CFString, &value) == .success else { return nil }
        return value as? String
    }

    private static func copyStringValue(_ el: AXUIElement) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, kAXValueAttribute as CFString, &value) == .success, let value else { return nil }
        if let s = value as? String { return s }
        if let n = value as? NSNumber { return n.stringValue }
        return nil
    }

    private static func copyBool(_ el: AXUIElement, _ attr: String) -> Bool? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, attr as CFString, &value) == .success, let value else { return nil }
        if let b = value as? Bool { return b }
        if let n = value as? NSNumber { return n.boolValue }
        return nil
    }

    private static func elementFrame(_ el: AXUIElement) -> CGRect? {
        var posRef: CFTypeRef?
        var sizeRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, kAXPositionAttribute as CFString, &posRef) == .success,
              AXUIElementCopyAttributeValue(el, kAXSizeAttribute as CFString, &sizeRef) == .success,
              let p = extractPoint(posRef), let s = extractSize(sizeRef) else { return nil }
        return CGRect(origin: p, size: s)
    }

    private static func extractPoint(_ raw: Any?) -> CGPoint? {
        guard let raw, CFGetTypeID(raw as CFTypeRef) == AXValueGetTypeID() else { return nil }
        let ax = raw as! AXValue
        guard AXValueGetType(ax) == .cgPoint else { return nil }
        var pt = CGPoint.zero
        return AXValueGetValue(ax, .cgPoint, &pt) ? pt : nil
    }

    private static func extractSize(_ raw: Any?) -> CGSize? {
        guard let raw, CFGetTypeID(raw as CFTypeRef) == AXValueGetTypeID() else { return nil }
        let ax = raw as! AXValue
        guard AXValueGetType(ax) == .cgSize else { return nil }
        var sz = CGSize.zero
        return AXValueGetValue(ax, .cgSize, &sz) ? sz : nil
    }

    private static func nonEmpty(_ text: String?) -> String? {
        guard let t = text?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty else { return nil }
        return t
    }
}

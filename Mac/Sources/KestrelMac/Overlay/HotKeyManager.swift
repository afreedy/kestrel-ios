import AppKit
import Carbon
import Foundation

/// A global keyboard shortcut stored as a virtual key code and Carbon modifier mask.
struct HotKeySpec: Codable, Equatable, Sendable {
    var keyCode: UInt32
    var carbonModifiers: UInt32

    /// Default Control+Option+K (avoids Skydive's Control+Space and ChatGPT's Option+Space).
    static let `default` = HotKeySpec(
        keyCode: UInt32(kVK_ANSI_K),
        carbonModifiers: UInt32(controlKey | optionKey)
    )

    static let defaultsKey = "shortcut"

    static func load(from defaults: UserDefaults = .standard) -> HotKeySpec {
        guard let data = defaults.data(forKey: defaultsKey),
              let spec = try? JSONDecoder().decode(HotKeySpec.self, from: data),
              spec.validationError == nil else {
            return .default
        }
        return spec
    }

    func save(to defaults: UserDefaults = .standard) {
        if let data = try? JSONEncoder().encode(self) {
            defaults.set(data, forKey: Self.defaultsKey)
        }
    }

    var modifierFlags: NSEvent.ModifierFlags {
        var flags: NSEvent.ModifierFlags = []
        if carbonModifiers & UInt32(cmdKey) != 0 { flags.insert(.command) }
        if carbonModifiers & UInt32(optionKey) != 0 { flags.insert(.option) }
        if carbonModifiers & UInt32(controlKey) != 0 { flags.insert(.control) }
        if carbonModifiers & UInt32(shiftKey) != 0 { flags.insert(.shift) }
        return flags
    }

    static func carbonModifiers(from flags: NSEvent.ModifierFlags) -> UInt32 {
        var mask: UInt32 = 0
        if flags.contains(.command) { mask |= UInt32(cmdKey) }
        if flags.contains(.option) { mask |= UInt32(optionKey) }
        if flags.contains(.control) { mask |= UInt32(controlKey) }
        if flags.contains(.shift) { mask |= UInt32(shiftKey) }
        return mask
    }

    /// Creates a spec from an AppKit key event's code and modifiers.
    static func from(keyCode: UInt16, modifiers: NSEvent.ModifierFlags) -> HotKeySpec {
        HotKeySpec(keyCode: UInt32(keyCode), carbonModifiers: carbonModifiers(from: modifiers))
    }

    /// Parses human-readable strings like "ctrl+opt+k", "cmd+shift+space", or "⌃⌥K".
    static func parse(_ raw: String) -> HotKeySpec? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        // Symbol form such as "⌃⌥K".
        if trimmed.contains("⌃") || trimmed.contains("⌥") || trimmed.contains("⇧") || trimmed.contains("⌘") {
            var mods: UInt32 = 0
            var rest = ""
            for ch in trimmed {
                switch ch {
                case "⌃": mods |= UInt32(controlKey)
                case "⌥": mods |= UInt32(optionKey)
                case "⇧": mods |= UInt32(shiftKey)
                case "⌘": mods |= UInt32(cmdKey)
                case " ": continue
                default: rest.append(ch)
                }
            }
            guard let code = Self.keyCode(forName: rest) else { return nil }
            return HotKeySpec(keyCode: code, carbonModifiers: mods)
        }

        // Token form such as "ctrl+opt+k".
        let parts = trimmed.lowercased().split(separator: "+").map { $0.trimmingCharacters(in: .whitespaces) }
        guard let last = parts.last, !last.isEmpty else { return nil }
        var mods: UInt32 = 0
        for token in parts.dropLast() {
            switch token {
            case "ctrl", "control": mods |= UInt32(controlKey)
            case "opt", "option", "alt": mods |= UInt32(optionKey)
            case "shift": mods |= UInt32(shiftKey)
            case "cmd", "command": mods |= UInt32(cmdKey)
            default: return nil
            }
        }
        guard let code = Self.keyCode(forName: last) else { return nil }
        return HotKeySpec(keyCode: code, carbonModifiers: mods)
    }

    /// Returns a short plain reason when a combination shouldn't be used as a global shortcut.
    var validationError: String? {
        // Modifier-only key codes are never valid triggers.
        let modifierKeyCodes: Set<UInt32> = [
            UInt32(kVK_Command), UInt32(kVK_RightCommand),
            UInt32(kVK_Shift), UInt32(kVK_RightShift),
            UInt32(kVK_Option), UInt32(kVK_RightOption),
            UInt32(kVK_Control), UInt32(kVK_RightControl),
            UInt32(kVK_CapsLock), UInt32(kVK_Function),
        ]
        if modifierKeyCodes.contains(keyCode) {
            return "Press a key along with a modifier."
        }
        if keyCode == UInt32(kVK_Escape) && carbonModifiers == 0 {
            return "Escape alone ends a call when pressed twice."
        }
        let hasMainModifier = (carbonModifiers & UInt32(cmdKey | optionKey | controlKey)) != 0
        if !hasMainModifier && !Self.isFunctionKey(keyCode) {
            return "Include Control, Option or Command."
        }
        // Protect core macOS system shortcuts.
        let cmdOnly = carbonModifiers == UInt32(cmdKey)
        if cmdOnly {
            switch Int(keyCode) {
            case kVK_ANSI_Q, kVK_ANSI_W, kVK_ANSI_H, kVK_ANSI_M, kVK_Tab, kVK_Space:
                return "macOS uses that shortcut."
            default: break
            }
        }
        return nil
    }

    var displayString: String {
        var out = ""
        if carbonModifiers & UInt32(controlKey) != 0 { out += "⌃" }
        if carbonModifiers & UInt32(optionKey) != 0 { out += "⌥" }
        if carbonModifiers & UInt32(shiftKey) != 0 { out += "⇧" }
        if carbonModifiers & UInt32(cmdKey) != 0 { out += "⌘" }
        out += Self.keyLabel(for: keyCode)
        return out
    }

    private static let functionKeys: Set<UInt32> = [
        UInt32(kVK_F1), UInt32(kVK_F2), UInt32(kVK_F3), UInt32(kVK_F4),
        UInt32(kVK_F5), UInt32(kVK_F6), UInt32(kVK_F7), UInt32(kVK_F8),
        UInt32(kVK_F9), UInt32(kVK_F10), UInt32(kVK_F11), UInt32(kVK_F12),
        UInt32(kVK_F13), UInt32(kVK_F14), UInt32(kVK_F15), UInt32(kVK_F16),
        UInt32(kVK_F17), UInt32(kVK_F18), UInt32(kVK_F19), UInt32(kVK_F20),
    ]

    static func isFunctionKey(_ code: UInt32) -> Bool { functionKeys.contains(code) }

    private static let keyTable: [(UInt32, String, [String])] = [
        (UInt32(kVK_ANSI_A), "A", ["a"]),
        (UInt32(kVK_ANSI_B), "B", ["b"]),
        (UInt32(kVK_ANSI_C), "C", ["c"]),
        (UInt32(kVK_ANSI_D), "D", ["d"]),
        (UInt32(kVK_ANSI_E), "E", ["e"]),
        (UInt32(kVK_ANSI_F), "F", ["f"]),
        (UInt32(kVK_ANSI_G), "G", ["g"]),
        (UInt32(kVK_ANSI_H), "H", ["h"]),
        (UInt32(kVK_ANSI_I), "I", ["i"]),
        (UInt32(kVK_ANSI_J), "J", ["j"]),
        (UInt32(kVK_ANSI_K), "K", ["k"]),
        (UInt32(kVK_ANSI_L), "L", ["l"]),
        (UInt32(kVK_ANSI_M), "M", ["m"]),
        (UInt32(kVK_ANSI_N), "N", ["n"]),
        (UInt32(kVK_ANSI_O), "O", ["o"]),
        (UInt32(kVK_ANSI_P), "P", ["p"]),
        (UInt32(kVK_ANSI_Q), "Q", ["q"]),
        (UInt32(kVK_ANSI_R), "R", ["r"]),
        (UInt32(kVK_ANSI_S), "S", ["s"]),
        (UInt32(kVK_ANSI_T), "T", ["t"]),
        (UInt32(kVK_ANSI_U), "U", ["u"]),
        (UInt32(kVK_ANSI_V), "V", ["v"]),
        (UInt32(kVK_ANSI_W), "W", ["w"]),
        (UInt32(kVK_ANSI_X), "X", ["x"]),
        (UInt32(kVK_ANSI_Y), "Y", ["y"]),
        (UInt32(kVK_ANSI_Z), "Z", ["z"]),
        (UInt32(kVK_ANSI_0), "0", ["0"]),
        (UInt32(kVK_ANSI_1), "1", ["1"]),
        (UInt32(kVK_ANSI_2), "2", ["2"]),
        (UInt32(kVK_ANSI_3), "3", ["3"]),
        (UInt32(kVK_ANSI_4), "4", ["4"]),
        (UInt32(kVK_ANSI_5), "5", ["5"]),
        (UInt32(kVK_ANSI_6), "6", ["6"]),
        (UInt32(kVK_ANSI_7), "7", ["7"]),
        (UInt32(kVK_ANSI_8), "8", ["8"]),
        (UInt32(kVK_ANSI_9), "9", ["9"]),
        (UInt32(kVK_Space), "Space", ["space", "␣"]),
        (UInt32(kVK_Return), "Return", ["return", "enter", "↩"]),
        (UInt32(kVK_Tab), "Tab", ["tab", "⇥"]),
        (UInt32(kVK_Escape), "Esc", ["esc", "escape", "⎋"]),
        (UInt32(kVK_Delete), "Delete", ["delete", "backspace", "⌫"]),
        (UInt32(kVK_ForwardDelete), "FwdDel", ["forwarddelete", "⌦"]),
        (UInt32(kVK_LeftArrow), "←", ["left", "←"]),
        (UInt32(kVK_RightArrow), "→", ["right", "→"]),
        (UInt32(kVK_UpArrow), "↑", ["up", "↑"]),
        (UInt32(kVK_DownArrow), "↓", ["down", "↓"]),
        (UInt32(kVK_ANSI_Minus), "-", ["-"]),
        (UInt32(kVK_ANSI_Equal), "=", ["="]),
        (UInt32(kVK_ANSI_LeftBracket), "[", ["["]),
        (UInt32(kVK_ANSI_RightBracket), "]", ["]"]),
        (UInt32(kVK_ANSI_Backslash), "\\", ["\\"]),
        (UInt32(kVK_ANSI_Semicolon), ";", [";"]),
        (UInt32(kVK_ANSI_Quote), "'", ["'"]),
        (UInt32(kVK_ANSI_Comma), ",", [","]),
        (UInt32(kVK_ANSI_Period), ".", ["."]),
        (UInt32(kVK_ANSI_Slash), "/", ["/"]),
        (UInt32(kVK_ANSI_Grave), "`", ["`"]),
        (UInt32(kVK_F1), "F1", ["f1"]),
        (UInt32(kVK_F2), "F2", ["f2"]),
        (UInt32(kVK_F3), "F3", ["f3"]),
        (UInt32(kVK_F4), "F4", ["f4"]),
        (UInt32(kVK_F5), "F5", ["f5"]),
        (UInt32(kVK_F6), "F6", ["f6"]),
        (UInt32(kVK_F7), "F7", ["f7"]),
        (UInt32(kVK_F8), "F8", ["f8"]),
        (UInt32(kVK_F9), "F9", ["f9"]),
        (UInt32(kVK_F10), "F10", ["f10"]),
        (UInt32(kVK_F11), "F11", ["f11"]),
        (UInt32(kVK_F12), "F12", ["f12"]),
        (UInt32(kVK_F13), "F13", ["f13"]),
        (UInt32(kVK_F14), "F14", ["f14"]),
        (UInt32(kVK_F15), "F15", ["f15"]),
        (UInt32(kVK_F16), "F16", ["f16"]),
        (UInt32(kVK_F17), "F17", ["f17"]),
        (UInt32(kVK_F18), "F18", ["f18"]),
        (UInt32(kVK_F19), "F19", ["f19"]),
        (UInt32(kVK_F20), "F20", ["f20"]),
    ]

    static func keyLabel(for code: UInt32) -> String {
        keyTable.first(where: { $0.0 == code })?.1 ?? "#\(code)"
    }

    static func keyCode(forName name: String) -> UInt32? {
        let lower = name.lowercased()
        return keyTable.first(where: { $0.2.contains(lower) || $0.1.lowercased() == lower })?.0
    }
}

/// Opaque registration handle returned by `HotKeyManager`'s registrar.
final class HotKeyToken: @unchecked Sendable {
    private let releaseAction: () -> Void
    private var released = false

    init(_ releaseAction: @escaping () -> Void) {
        self.releaseAction = releaseAction
    }

    func release() {
        guard !released else { return }
        released = true
        releaseAction()
    }
}

/// Registers a global Carbon hot key (no Accessibility permission required).
@MainActor
final class HotKeyManager {
    typealias Registrar = (UInt32, UInt32, EventHotKeyID) -> HotKeyToken?

    enum UpdateResult: Equatable {
        case applied(HotKeySpec)
        case refused(String)
    }

    private let signature: OSType = 0x4B53_544C // "KSTL"
    private var nextID: UInt32 = 1
    private var activeID: UInt32 = 0
    private var activeToken: HotKeyToken?
    private var handlerRef: EventHandlerRef?
    private let defaults: UserDefaults
    private let registrar: Registrar
    private(set) var current: HotKeySpec
    private(set) var isRecording = false
    var isRegistered: Bool { activeToken != nil }
    var onTrigger: (() -> Void)?

    static let carbonRegistrar: Registrar = { keyCode, modifiers, eventID in
        var ref: EventHotKeyRef?
        let status = RegisterEventHotKey(keyCode, modifiers, eventID, GetApplicationEventTarget(), 0, &ref)
        guard status == noErr, let ref else { return nil }
        return HotKeyToken { UnregisterEventHotKey(ref) }
    }

    init(
        defaults: UserDefaults = .standard,
        installCarbonHandler: Bool = true,
        registrar: Registrar? = nil
    ) {
        self.defaults = defaults
        self.registrar = registrar ?? Self.carbonRegistrar
        self.current = HotKeySpec.load(from: defaults)
        if installCarbonHandler {
            installHandler()
        }
    }

    deinit {
        activeToken?.release()
        if let handlerRef { RemoveEventHandler(handlerRef) }
    }

    /// Temporarily releases the active shortcut while the Settings recorder listens for keystrokes.
    func beginRecording() {
        guard !isRecording else { return }
        isRecording = true
        unregister()
    }

    /// Restores the active shortcut when recording is cancelled or finishes.
    func endRecording() {
        guard isRecording else { return }
        isRecording = false
        if activeToken == nil {
            _ = register(current)
        }
    }

    /// Registers the saved shortcut (or falls back to default if the saved one is refused).
    @discardableResult
    func registerCurrent() -> Bool {
        if register(current) { return true }
        if current != .default, register(.default) {
            current = .default
            current.save(to: defaults)
            return true
        }
        return false
    }

    /// Validates and registers `spec`. Keeps the previous shortcut active if macOS refuses it.
    func update(to spec: HotKeySpec) -> UpdateResult {
        isRecording = false
        if let reason = spec.validationError {
            if activeToken == nil { _ = register(current) }
            return .refused("\(reason) Keeping \(current.displayString).")
        }
        if spec == current, activeToken != nil {
            return .applied(spec)
        }
        // Register the new key under a fresh ID before releasing the old one, so refusal never drops the active shortcut.
        let newID = nextID
        nextID &+= 1
        let eventID = EventHotKeyID(signature: signature, id: newID)
        guard let newToken = registrar(spec.keyCode, spec.carbonModifiers, eventID) else {
            if activeToken == nil { _ = register(current) }
            return .refused("macOS refused \(spec.displayString). Keeping \(current.displayString).")
        }
        activeToken?.release()
        activeToken = newToken
        activeID = newID
        current = spec
        spec.save(to: defaults)
        return .applied(spec)
    }

    func unregister() {
        activeToken?.release()
        activeToken = nil
    }

    private func register(_ spec: HotKeySpec) -> Bool {
        let newID = nextID
        nextID &+= 1
        let eventID = EventHotKeyID(signature: signature, id: newID)
        guard let token = registrar(spec.keyCode, spec.carbonModifiers, eventID) else { return false }
        activeToken?.release()
        activeToken = token
        activeID = newID
        return true
    }

    private func installHandler() {
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let selfPtr = UnsafeMutableRawPointer(Unmanaged.passUnretained(self).toOpaque())
        InstallEventHandler(
            GetApplicationEventTarget(),
            { _, event, userData -> OSStatus in
                guard let userData, let event else { return OSStatus(eventNotHandledErr) }
                let manager = Unmanaged<HotKeyManager>.fromOpaque(userData).takeUnretainedValue()
                var hotKeyID = EventHotKeyID()
                let status = GetEventParameter(
                    event,
                    EventParamName(kEventParamDirectObject),
                    EventParamType(typeEventHotKeyID),
                    nil,
                    MemoryLayout<EventHotKeyID>.size,
                    nil,
                    &hotKeyID
                )
                guard status == noErr else { return status }
                Task { @MainActor [weak manager] in
                    guard let manager, !manager.isRecording, hotKeyID.signature == manager.signature, hotKeyID.id == manager.activeID else { return }
                    manager.onTrigger?()
                }
                return noErr
            },
            1,
            &spec,
            selfPtr,
            &handlerRef
        )
    }
}

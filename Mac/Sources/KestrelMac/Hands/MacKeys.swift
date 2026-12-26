import Carbon.HIToolbox
import CoreGraphics
import Foundation

/// Parses key chords like "cmd+shift+n" and maps characters through the active keyboard layout.
enum MacKeys {
    struct Chord: Equatable, Sendable {
        var keyCode: CGKeyCode
        var flags: CGEventFlags
    }

    struct LayoutMap: Sendable {
        struct Entry: Equatable, Sendable {
            var keyCode: CGKeyCode
            var flags: CGEventFlags
        }
        /// Lowercased character -> keyCode and required modifier flags on this layout.
        var chars: [Character: Entry]

        /// Builds a map from raw UCKeyboardLayout bytes using UCKeyTranslate.
        static func from(layoutData: Data, keyboardType: UInt32) -> LayoutMap {
            var map = [Character: Entry]()
            // Prefer main-keyboard keycodes over numpad duplicates.
            let numpad: Set<UInt16> = [65, 67, 69, 75, 78, 81, 82, 83, 84, 85, 86, 87, 88, 89, 91, 92]
            let order = (UInt16(0)..<128).filter { !numpad.contains($0) } + Array(numpad).sorted()
            let states: [(UInt32, CGEventFlags)] = [
                (0, []),
                (UInt32(shiftKey >> 8) & 0xFF, .maskShift),
                (UInt32(optionKey >> 8) & 0xFF, .maskAlternate),
                (UInt32((shiftKey | optionKey) >> 8) & 0xFF, [.maskShift, .maskAlternate]),
            ]
            layoutData.withUnsafeBytes { raw in
                guard let ptr = raw.baseAddress?.assumingMemoryBound(to: UCKeyboardLayout.self) else { return }
                for (modState, flags) in states {
                    for code in order {
                        var deadKeyState: UInt32 = 0
                        var out = [UniChar](repeating: 0, count: 4)
                        var length = 0
                        let status = UCKeyTranslate(
                            ptr,
                            code,
                            UInt16(kUCKeyActionDisplay),
                            modState,
                            keyboardType,
                            OptionBits(kUCKeyTranslateNoDeadKeysBit),
                            &deadKeyState,
                            out.count,
                            &length,
                            &out
                        )
                        guard status == noErr, length == 1 else { continue }
                        guard let scalar = UnicodeScalar(out[0]) else { continue }
                        let ch = Character(scalar)
                        if map[ch] == nil {
                            map[ch] = Entry(keyCode: CGKeyCode(code), flags: flags)
                        }
                    }
                }
            }
            return LayoutMap(chars: map)
        }

        /// Reads the current macOS keyboard layout. Must be called on the main thread (HIToolbox rule).
        @MainActor static func current() -> LayoutMap {
            let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue()
                ?? TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue()
            if let source,
               let raw = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) {
                let data = Unmanaged<CFData>.fromOpaque(raw).takeUnretainedValue() as Data
                let map = LayoutMap.from(layoutData: data, keyboardType: UInt32(LMGetKbdType()))
                if !map.chars.isEmpty { return map }
            }
            return .usFallback
        }

        /// Fallback map used only if HIToolbox returns no layout data.
        static let usFallback = LayoutMap(chars: [
            "a": .init(keyCode: 0, flags: []), "s": .init(keyCode: 1, flags: []), "d": .init(keyCode: 2, flags: []),
            "f": .init(keyCode: 3, flags: []), "h": .init(keyCode: 4, flags: []), "g": .init(keyCode: 5, flags: []),
            "z": .init(keyCode: 6, flags: []), "x": .init(keyCode: 7, flags: []), "c": .init(keyCode: 8, flags: []),
            "v": .init(keyCode: 9, flags: []), "b": .init(keyCode: 11, flags: []), "q": .init(keyCode: 12, flags: []),
            "w": .init(keyCode: 13, flags: []), "e": .init(keyCode: 14, flags: []), "r": .init(keyCode: 15, flags: []),
            "y": .init(keyCode: 16, flags: []), "t": .init(keyCode: 17, flags: []), "1": .init(keyCode: 18, flags: []),
            "2": .init(keyCode: 19, flags: []), "3": .init(keyCode: 20, flags: []), "4": .init(keyCode: 21, flags: []),
            "6": .init(keyCode: 22, flags: []), "5": .init(keyCode: 23, flags: []), "=": .init(keyCode: 24, flags: []),
            "9": .init(keyCode: 25, flags: []), "7": .init(keyCode: 26, flags: []), "-": .init(keyCode: 27, flags: []),
            "8": .init(keyCode: 28, flags: []), "0": .init(keyCode: 29, flags: []), "]": .init(keyCode: 30, flags: []),
            "o": .init(keyCode: 31, flags: []), "u": .init(keyCode: 32, flags: []), "[": .init(keyCode: 33, flags: []),
            "i": .init(keyCode: 34, flags: []), "p": .init(keyCode: 35, flags: []), "l": .init(keyCode: 37, flags: []),
            "j": .init(keyCode: 38, flags: []), "'": .init(keyCode: 39, flags: []), "k": .init(keyCode: 40, flags: []),
            ";": .init(keyCode: 41, flags: []), "\\": .init(keyCode: 42, flags: []), ",": .init(keyCode: 43, flags: []),
            "/": .init(keyCode: 44, flags: []), "n": .init(keyCode: 45, flags: []), "m": .init(keyCode: 46, flags: []),
            ".": .init(keyCode: 47, flags: []), "`": .init(keyCode: 50, flags: []),
            "+": .init(keyCode: 24, flags: .maskShift), "_": .init(keyCode: 27, flags: .maskShift),
            "?": .init(keyCode: 44, flags: .maskShift), "!": .init(keyCode: 18, flags: .maskShift),
        ])
    }

    static let specialKeys: [String: CGKeyCode] = [
        "return": CGKeyCode(kVK_Return), "enter": CGKeyCode(kVK_Return),
        "tab": CGKeyCode(kVK_Tab),
        "space": CGKeyCode(kVK_Space), "spacebar": CGKeyCode(kVK_Space),
        "delete": CGKeyCode(kVK_Delete), "backspace": CGKeyCode(kVK_Delete),
        "forwarddelete": CGKeyCode(kVK_ForwardDelete), "fwddelete": CGKeyCode(kVK_ForwardDelete), "del": CGKeyCode(kVK_ForwardDelete),
        "esc": CGKeyCode(kVK_Escape), "escape": CGKeyCode(kVK_Escape),
        "left": CGKeyCode(kVK_LeftArrow), "arrowleft": CGKeyCode(kVK_LeftArrow),
        "right": CGKeyCode(kVK_RightArrow), "arrowright": CGKeyCode(kVK_RightArrow),
        "down": CGKeyCode(kVK_DownArrow), "arrowdown": CGKeyCode(kVK_DownArrow),
        "up": CGKeyCode(kVK_UpArrow), "arrowup": CGKeyCode(kVK_UpArrow),
        "home": CGKeyCode(kVK_Home), "end": CGKeyCode(kVK_End),
        "pageup": CGKeyCode(kVK_PageUp), "pgup": CGKeyCode(kVK_PageUp),
        "pagedown": CGKeyCode(kVK_PageDown), "pgdn": CGKeyCode(kVK_PageDown),
        "help": CGKeyCode(kVK_Help), "capslock": CGKeyCode(kVK_CapsLock),
        "f1": CGKeyCode(kVK_F1), "f2": CGKeyCode(kVK_F2), "f3": CGKeyCode(kVK_F3), "f4": CGKeyCode(kVK_F4),
        "f5": CGKeyCode(kVK_F5), "f6": CGKeyCode(kVK_F6), "f7": CGKeyCode(kVK_F7), "f8": CGKeyCode(kVK_F8),
        "f9": CGKeyCode(kVK_F9), "f10": CGKeyCode(kVK_F10), "f11": CGKeyCode(kVK_F11), "f12": CGKeyCode(kVK_F12),
        "f13": CGKeyCode(kVK_F13), "f14": CGKeyCode(kVK_F14), "f15": CGKeyCode(kVK_F15), "f16": CGKeyCode(kVK_F16),
        "f17": CGKeyCode(kVK_F17), "f18": CGKeyCode(kVK_F18), "f19": CGKeyCode(kVK_F19), "f20": CGKeyCode(kVK_F20),
        "plus": CGKeyCode(kVK_ANSI_Equal), "minus": CGKeyCode(kVK_ANSI_Minus),
    ]

    private static let modifierMap: [String: CGEventFlags] = [
        "cmd": .maskCommand, "command": .maskCommand, "meta": .maskCommand, "super": .maskCommand, "⌘": .maskCommand,
        "shift": .maskShift, "⇧": .maskShift,
        "opt": .maskAlternate, "option": .maskAlternate, "alt": .maskAlternate, "⌥": .maskAlternate,
        "ctrl": .maskControl, "control": .maskControl, "⌃": .maskControl,
        "fn": .maskSecondaryFn,
    ]

    /// Splits "cmd+shift+n" and preserves literal "+" as the key in "cmd++" or "+".
    static func tokenize(_ raw: String) -> [String] {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return [] }
        if s == "+" { return ["+"] }
        var tokens = [String]()
        var current = ""
        let chars = Array(s)
        var i = 0
        while i < chars.count {
            if chars[i] == "+" {
                let trimmed = current.trimmingCharacters(in: .whitespaces)
                if !trimmed.isEmpty {
                    tokens.append(trimmed)
                    current = ""
                    // Trailing "+" or "++" means the key itself is "+".
                    if i + 1 == chars.count {
                        tokens.append("+")
                        break
                    } else if chars[i + 1] == "+", i + 2 == chars.count {
                        tokens.append("+")
                        break
                    }
                } else {
                    current.append("+")
                }
            } else {
                current.append(chars[i])
            }
            i += 1
        }
        let tail = current.trimmingCharacters(in: .whitespaces)
        if !tail.isEmpty { tokens.append(tail) }
        return tokens
    }

    static func parse(_ raw: String, layout: LayoutMap) -> Result<Chord, KeyError> {
        let tokens = tokenize(raw)
        guard !tokens.isEmpty else { return .failure(.init("No key was given.")) }
        var flags: CGEventFlags = []
        var keyToken: String?
        for (index, token) in tokens.enumerated() {
            let low = token.lowercased()
            if index < tokens.count - 1, let mod = modifierMap[low] {
                flags.insert(mod)
            } else if keyToken == nil {
                if modifierMap[low] != nil {
                    return .failure(.init("Modifier \"\(token)\" needs a key to press."))
                }
                keyToken = token
            } else {
                return .failure(.init("Unknown modifier \"\(token)\" in \"\(raw)\"."))
            }
        }
        guard let key = keyToken else { return .failure(.init("No key was given in \"\(raw)\".")) }
        let low = key.lowercased()
        if low == "plus" {
            if let entry = layout.chars["+"] {
                return .success(Chord(keyCode: entry.keyCode, flags: flags.union(entry.flags)))
            }
            return .success(Chord(keyCode: CGKeyCode(kVK_ANSI_Equal), flags: flags.union(.maskShift)))
        }
        if low == "minus" {
            if let entry = layout.chars["-"] {
                return .success(Chord(keyCode: entry.keyCode, flags: flags.union(entry.flags)))
            }
            return .success(Chord(keyCode: CGKeyCode(kVK_ANSI_Minus), flags: flags))
        }
        if let code = specialKeys[low] {
            return .success(Chord(keyCode: code, flags: flags))
        }
        if key.count == 1, let ch = key.first {
            if let entry = layout.chars[ch] {
                return .success(Chord(keyCode: entry.keyCode, flags: flags.union(entry.flags)))
            }
            let lowerCh = Character(low)
            if let entry = layout.chars[lowerCh] {
                return .success(Chord(keyCode: entry.keyCode, flags: flags.union(entry.flags)))
            }
        }
        return .failure(.init("Unknown key \"\(key)\"."))
    }

    struct KeyError: Error, Equatable {
        let why: String
        init(_ why: String) { self.why = why }
    }
}

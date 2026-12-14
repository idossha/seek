import AppKit
import Carbon.HIToolbox

/// What a key in the panel does (docs/ARCHITECTURE.md §8.4).
///
/// The arrows (`moveDown`/`moveUp`) also drive search-history recall (§8.17); the ⌃ chords
/// (`selectDown`/`selectUp`) only ever move the selection. `deleteBackward` is consumed only when
/// it pops a folder scope (§8.15); otherwise the key goes to the text field. `toggleMenu` (⌘K) opens
/// and closes the action menu (§8.18); while it is open the same actions drive the menu instead.
/// `trash` (⌘⌫) opens Move to Trash's confirmation for the selected row (§8.22); it never trashes.
public enum KeyAction: String, Codable, Sendable {
    case moveDown, moveUp, selectDown, selectUp, open, reveal, copyPath, hide
    case scopeIn, scopeOut, deleteBackward, togglePreview, toggleMenu, trash
}

/// The single key → action table. The panel's `sendEvent` and `--ctl key <name>` both go through
/// `action(keyCode:characters:modifiers:)`, so the socket exercises the same mapping a keystroke does.
public enum KeyMap {
    /// Letters are matched on `charactersIgnoringModifiers`, not key code, so ⌃N stays ⌃N on a
    /// non-QWERTY layout; arrows, return and escape are layout-independent key codes.
    public static func action(keyCode: UInt16, characters: String?, modifiers: NSEvent.ModifierFlags)
        -> KeyAction?
    {
        let mods = modifiers.intersection([.command, .control, .option, .shift])
        let char = characters?.lowercased()
        switch Int(keyCode) {
        case kVK_DownArrow where mods.isEmpty: return .moveDown
        case kVK_UpArrow where mods.isEmpty: return .moveUp
        case kVK_Return, kVK_ANSI_KeypadEnter:
            if mods.isEmpty { return .open }
            if mods == .command { return .reveal }
            return nil
        case kVK_Escape where mods.isEmpty: return .hide
        case kVK_Tab where mods.isEmpty: return .scopeIn
        case kVK_Tab where mods == .shift: return .scopeOut
        case kVK_Delete where mods.isEmpty: return .deleteBackward
        case kVK_Delete where mods == .command: return .trash
        default: break
        }
        if mods == .control {
            switch char {
            case "n", "j": return .selectDown
            case "p", "k": return .selectUp
            default: return nil
            }
        }
        if mods == .command && char == "c" { return .copyPath }
        if mods == .command && char == "y" { return .togglePreview }
        if mods == .command && char == "k" { return .toggleMenu }
        return nil
    }

    /// Names accepted by `--ctl key`, each a synthetic keystroke run through `action(...)`.
    public static let names: [String: (UInt16, String, NSEvent.ModifierFlags)] = [
        "down": (UInt16(kVK_DownArrow), "", []),
        "up": (UInt16(kVK_UpArrow), "", []),
        "ctrl-n": (UInt16(kVK_ANSI_N), "n", .control),
        "ctrl-j": (UInt16(kVK_ANSI_J), "j", .control),
        "ctrl-p": (UInt16(kVK_ANSI_P), "p", .control),
        "ctrl-k": (UInt16(kVK_ANSI_K), "k", .control),
        "return": (UInt16(kVK_Return), "\r", []),
        "cmd-return": (UInt16(kVK_Return), "\r", .command),
        "cmd-c": (UInt16(kVK_ANSI_C), "c", .command),
        "escape": (UInt16(kVK_Escape), "\u{1b}", []),
        "tab": (UInt16(kVK_Tab), "\t", []),
        "shift-tab": (UInt16(kVK_Tab), "\u{19}", .shift),
        "backspace": (UInt16(kVK_Delete), "\u{7f}", []),
        "cmd-backspace": (UInt16(kVK_Delete), "\u{7f}", .command),
        "cmd-y": (UInt16(kVK_ANSI_Y), "y", .command),
        "cmd-k": (UInt16(kVK_ANSI_K), "k", .command),
    ]

    public static func action(named name: String) -> KeyAction? {
        guard let (code, chars, mods) = names[name.lowercased()] else { return nil }
        return action(keyCode: code, characters: chars, modifiers: mods)
    }
}

/// A global hotkey as Carbon wants it: a virtual key code and Carbon modifier bits.
public struct Hotkey: Equatable, Sendable {
    public var keyCode: UInt32
    public var modifiers: UInt32

    public static let defaultSpec = "option+space"

    /// Parses `option+space`, `command+space`, `control+option+k`. Case and spaces are ignored.
    /// Returns nil for an unknown token, no key, two keys, or no modifier on a non-function key —
    /// a bare letter registered globally would swallow that letter in every app.
    public static func parse(_ spec: String) -> Hotkey? {
        var modifiers: UInt32 = 0
        var key: UInt32?
        let tokens = spec.lowercased().split(separator: "+", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespaces) }
        for token in tokens {
            if let bit = modifierBits[token] {
                modifiers |= bit
            } else if let code = keyCodes[token], key == nil {
                key = code
            } else {
                return nil
            }
        }
        guard let key else { return nil }
        let isFunctionKey = functionKeys.contains(key)
        guard modifiers != 0 || isFunctionKey else { return nil }
        return Hotkey(keyCode: key, modifiers: modifiers)
    }

    static let modifierBits: [String: UInt32] = [
        "command": UInt32(cmdKey), "cmd": UInt32(cmdKey),
        "option": UInt32(optionKey), "opt": UInt32(optionKey), "alt": UInt32(optionKey),
        "control": UInt32(controlKey), "ctrl": UInt32(controlKey),
        "shift": UInt32(shiftKey),
    ]

    static let functionKeys: Set<UInt32> = Set(
        [kVK_F1, kVK_F2, kVK_F3, kVK_F4, kVK_F5, kVK_F6, kVK_F7, kVK_F8, kVK_F9, kVK_F10, kVK_F11, kVK_F12]
            .map(UInt32.init))

    static let keyCodes: [String: UInt32] = {
        var table: [String: Int] = [
            "space": kVK_Space, "return": kVK_Return, "enter": kVK_Return, "tab": kVK_Tab,
            "escape": kVK_Escape, "esc": kVK_Escape,
            ",": kVK_ANSI_Comma, ".": kVK_ANSI_Period, "/": kVK_ANSI_Slash, ";": kVK_ANSI_Semicolon,
            "'": kVK_ANSI_Quote, "[": kVK_ANSI_LeftBracket, "]": kVK_ANSI_RightBracket,
            "-": kVK_ANSI_Minus, "=": kVK_ANSI_Equal, "`": kVK_ANSI_Grave,
        ]
        let letters = [
            kVK_ANSI_A, kVK_ANSI_B, kVK_ANSI_C, kVK_ANSI_D, kVK_ANSI_E, kVK_ANSI_F, kVK_ANSI_G, kVK_ANSI_H,
            kVK_ANSI_I, kVK_ANSI_J, kVK_ANSI_K, kVK_ANSI_L, kVK_ANSI_M, kVK_ANSI_N, kVK_ANSI_O, kVK_ANSI_P,
            kVK_ANSI_Q, kVK_ANSI_R, kVK_ANSI_S, kVK_ANSI_T, kVK_ANSI_U, kVK_ANSI_V, kVK_ANSI_W, kVK_ANSI_X,
            kVK_ANSI_Y, kVK_ANSI_Z,
        ]
        for (offset, code) in letters.enumerated() {
            table[String(UnicodeScalar(UInt8(ascii: "a") + UInt8(offset)))] = code
        }
        let digits = [
            kVK_ANSI_0, kVK_ANSI_1, kVK_ANSI_2, kVK_ANSI_3, kVK_ANSI_4, kVK_ANSI_5, kVK_ANSI_6, kVK_ANSI_7,
            kVK_ANSI_8, kVK_ANSI_9,
        ]
        for (offset, code) in digits.enumerated() { table[String(offset)] = code }
        let fkeys = [kVK_F1, kVK_F2, kVK_F3, kVK_F4, kVK_F5, kVK_F6, kVK_F7, kVK_F8, kVK_F9, kVK_F10, kVK_F11, kVK_F12]
        for (offset, code) in fkeys.enumerated() { table["f\(offset + 1)"] = code }
        return table.mapValues(UInt32.init)
    }()
}

/// Owns the one Carbon registration. Carbon's handler is a C function with no context pointer, so
/// the action is reachable through a static — one app, one hotkey.
public final class HotkeyCenter {
    private static var action: ((UInt64) -> Void)?
    private var reference: EventHotKeyRef?
    private var handler: EventHandlerRef?

    public init() {}

    /// Registers `hotkey`; returns nil on success or the reason it failed. `action` receives the
    /// uptime (ns) at which Carbon delivered the press, so the summon time includes the main-queue hop.
    public func register(_ hotkey: Hotkey, action: @escaping (UInt64) -> Void) -> String? {
        HotkeyCenter.action = action
        if handler == nil {
            var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
            InstallEventHandler(
                GetApplicationEventTarget(),
                { _, _, _ -> OSStatus in
                    // Next runloop turn, so the key event finishes delivery before the panel shows.
                    let fired = DispatchTime.now().uptimeNanoseconds
                    DispatchQueue.main.async { HotkeyCenter.action?(fired) }
                    return noErr
                }, 1, &spec, nil, &handler)
        }
        let status = RegisterEventHotKey(
            hotkey.keyCode, hotkey.modifiers, EventHotKeyID(signature: OSType(0x7365_656B), id: 1),  // 'seek'
            GetApplicationEventTarget(), 0, &reference)
        guard status == noErr else {
            // eventHotKeyExistsErr: the combination is already registered.
            return status == eventHotKeyExistsErr
                ? "already registered (OSStatus \(status))" : "RegisterEventHotKey failed (OSStatus \(status))"
        }
        return nil
    }
}

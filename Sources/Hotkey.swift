import Carbon.HIToolbox

/// A keyboard shortcut that works in every app. Needs no special permission.
@MainActor
final class Hotkey {
    private static var action: (() -> Void)?

    /// `spec` looks like "option+j" or "control+shift+space". Returns false if it can't be used.
    static func register(_ spec: String, action: @escaping () -> Void) -> Bool {
        let parts = spec.lowercased().split(separator: "+").map { $0.trimmingCharacters(in: .whitespaces) }
        let flags = ["option": optionKey, "alt": optionKey, "control": controlKey, "ctrl": controlKey,
                     "shift": shiftKey, "command": cmdKey, "cmd": cmdKey]
        let functionKeys: Set = ["f1", "f2", "f3", "f4", "f5", "f6", "f7", "f8", "f9", "f10", "f11", "f12"]
        guard let key = parts.last, let code = Keys.codes[key] else { return false }
        let modifiers = parts.dropLast().map { flags[$0] }
        // A bare letter would swallow normal typing.
        guard !modifiers.contains(nil), !modifiers.isEmpty || functionKeys.contains(key) else { return false }

        self.action = action
        var event = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, _, _ in
            DispatchQueue.main.async { MainActor.assumeIsolated { Hotkey.action?() } }
            return noErr
        }, 1, &event, nil, nil)
        var ref: EventHotKeyRef?
        let id = EventHotKeyID(signature: 0x4A525653, id: 1)
        return RegisterEventHotKey(UInt32(code), UInt32(modifiers.compactMap { $0 }.reduce(0, |)), id,
                                   GetApplicationEventTarget(), 0, &ref) == noErr
    }
}

enum Keys {
    static let codes: [String: Int] = [
        "a": kVK_ANSI_A, "b": kVK_ANSI_B, "c": kVK_ANSI_C, "d": kVK_ANSI_D, "e": kVK_ANSI_E, "f": kVK_ANSI_F, "g": kVK_ANSI_G,
        "h": kVK_ANSI_H, "i": kVK_ANSI_I, "j": kVK_ANSI_J, "k": kVK_ANSI_K, "l": kVK_ANSI_L, "m": kVK_ANSI_M, "n": kVK_ANSI_N,
        "o": kVK_ANSI_O, "p": kVK_ANSI_P, "q": kVK_ANSI_Q, "r": kVK_ANSI_R, "s": kVK_ANSI_S, "t": kVK_ANSI_T, "u": kVK_ANSI_U,
        "v": kVK_ANSI_V, "w": kVK_ANSI_W, "x": kVK_ANSI_X, "y": kVK_ANSI_Y, "z": kVK_ANSI_Z,
        "return": kVK_Return, "enter": kVK_Return, "tab": kVK_Tab, "space": kVK_Space, "delete": kVK_Delete, "escape": kVK_Escape,
        "left": kVK_LeftArrow, "right": kVK_RightArrow, "up": kVK_UpArrow, "down": kVK_DownArrow,
        "home": kVK_Home, "end": kVK_End, "pageup": kVK_PageUp, "pagedown": kVK_PageDown,
        "f1": kVK_F1, "f2": kVK_F2, "f3": kVK_F3, "f4": kVK_F4, "f5": kVK_F5, "f6": kVK_F6, "f7": kVK_F7, "f8": kVK_F8,
        "f9": kVK_F9, "f10": kVK_F10, "f11": kVK_F11, "f12": kVK_F12,
    ]
}

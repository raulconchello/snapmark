import Foundation

/// Portable representation of a global hotkey using Carbon virtual key codes and Carbon modifier flags.
public struct ShortcutConfig: Equatable, Codable, Sendable {
    public static let cmdFlag: UInt32 = 1 << 8     // Carbon cmdKey
    public static let shiftFlag: UInt32 = 1 << 9   // Carbon shiftKey
    public static let optionFlag: UInt32 = 1 << 11 // Carbon optionKey
    public static let controlFlag: UInt32 = 1 << 12 // Carbon controlKey

    public var keyCode: UInt32
    public var modifiers: UInt32

    public init(keyCode: UInt32, modifiers: UInt32) {
        self.keyCode = keyCode
        self.modifiers = modifiers
    }

    /// Default shortcut: Option + Command + O (kVK_ANSI_O = 31).
    public static let defaultOpenShortcut = ShortcutConfig(
        keyCode: 31,
        modifiers: cmdFlag | optionFlag
    )

    public var hasRequiredModifier: Bool {
        (modifiers & (Self.cmdFlag | Self.optionFlag | Self.controlFlag)) != 0
    }

    public var displayString: String {
        var parts = ""
        if (modifiers & Self.controlFlag) != 0 { parts += "⌃" }
        if (modifiers & Self.optionFlag) != 0 { parts += "⌥" }
        if (modifiers & Self.shiftFlag) != 0 { parts += "⇧" }
        if (modifiers & Self.cmdFlag) != 0 { parts += "⌘" }
        parts += Self.keyLabel(for: keyCode)
        return parts
    }

    public static func keyLabel(for keyCode: UInt32) -> String {
        keyLabels[keyCode] ?? "Key \(keyCode)"
    }

    private static let keyLabels: [UInt32: String] = [
        0: "A", 1: "S", 2: "D", 3: "F", 4: "H", 5: "G", 6: "Z", 7: "X", 8: "C", 9: "V",
        11: "B", 12: "Q", 13: "W", 14: "E", 15: "R", 16: "Y", 17: "T",
        18: "1", 19: "2", 20: "3", 21: "4", 22: "6", 23: "5", 24: "=", 25: "9", 26: "7",
        27: "-", 28: "8", 29: "0", 30: "]", 31: "O", 32: "U", 33: "[", 34: "I", 35: "P",
        36: "↩", 37: "L", 38: "J", 39: "'", 40: "K", 41: ";", 42: "\\", 43: ",", 44: "/",
        45: "N", 46: "M", 47: ".", 48: "⇥", 49: "Space", 50: "`", 51: "⌫", 53: "⎋",
        96: "F5", 97: "F6", 98: "F7", 99: "F3", 100: "F8", 101: "F9", 103: "F11",
        105: "F13", 107: "F14", 109: "F10", 111: "F12", 113: "F15", 118: "F4",
        120: "F2", 122: "F1",
    ]
}

public enum SnapMarkPreferences {
    public static let shortcutKey = "openShortcut"
    public static let alwaysSaveAsNewKey = "alwaysSaveAsNew"
    public static let copyToClipboardOnSaveKey = "copyToClipboardOnSave"

    public static func loadShortcut(from defaults: UserDefaults = .standard) -> ShortcutConfig {
        guard let data = defaults.data(forKey: shortcutKey),
              let decoded = try? JSONDecoder().decode(ShortcutConfig.self, from: data),
              decoded.hasRequiredModifier else {
            return .defaultOpenShortcut
        }
        return decoded
    }

    public static func saveShortcut(_ shortcut: ShortcutConfig, to defaults: UserDefaults = .standard) {
        if let data = try? JSONEncoder().encode(shortcut) {
            defaults.set(data, forKey: shortcutKey)
        }
    }

    public static func alwaysSaveAsNew(from defaults: UserDefaults = .standard) -> Bool {
        defaults.bool(forKey: alwaysSaveAsNewKey)
    }

    public static func setAlwaysSaveAsNew(_ value: Bool, in defaults: UserDefaults = .standard) {
        defaults.set(value, forKey: alwaysSaveAsNewKey)
    }

    public static func copyToClipboardOnSave(from defaults: UserDefaults = .standard) -> Bool {
        defaults.bool(forKey: copyToClipboardOnSaveKey)
    }

    public static func setCopyToClipboardOnSave(_ value: Bool, in defaults: UserDefaults = .standard) {
        defaults.set(value, forKey: copyToClipboardOnSaveKey)
    }
}

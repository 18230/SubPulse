import AppKit
import Foundation

/// Global push-to-talk hotkey monitor supporting any single modifier, any key, or any modifier+key combo.
@MainActor
final class GlobalHotkeyMonitor {
    private var globalMonitor: Any?
    private var localMonitor: Any?
    private var isPressed = false
    private var currentHotkey: CustomHotkey?
    private var paused = false

    var onPress: (() -> Void)?
    var onRelease: (() -> Void)?
    var onCancel: (() -> Void)?

    private static let keyCodeEscape: UInt16 = 53
    static let comboModifiers: NSEvent.ModifierFlags = [.command, .option, .control, .shift, .function]

    static func modifierMask(for keyCode: UInt16) -> UInt? {
        switch keyCode {
        case 59: return 0x0000_0001 // Left Control
        case 56: return 0x0000_0002 // Left Shift
        case 60: return 0x0000_0004 // Right Shift
        case 55: return 0x0000_0008 // Left Command
        case 54: return 0x0000_0010 // Right Command
        case 58: return 0x0000_0020 // Left Option
        case 61: return 0x0000_0040 // Right Option
        case 62: return 0x0000_2000 // Right Control
        case 63: return NSEvent.ModifierFlags.function.rawValue
        case 57: return NSEvent.ModifierFlags.capsLock.rawValue
        default: return nil
        }
    }

    static func modifierName(for keyCode: UInt16) -> String {
        switch keyCode {
        case 59: return "左 Control (⌃)"
        case 62: return "右 Control (⌃)"
        case 56: return "左 Shift (⇧)"
        case 60: return "右 Shift (⇧)"
        case 55: return "左 Command (⌘)"
        case 54: return "右 Command (⌘)"
        case 58: return "左 Option (⌥)"
        case 61: return "右 Option (⌥)"
        case 63: return "Fn / 地球键"
        case 57: return "Caps Lock"
        default: return "修饰键 \(keyCode)"
        }
    }

    static func keyName(for keyCode: UInt16, event: NSEvent? = nil) -> String {
        switch keyCode {
        case 36: return "Return"
        case 48: return "Tab"
        case 49: return "Space"
        case 51: return "Delete"
        case 53: return "Esc"
        case 76: return "Enter"
        case 115: return "Home"
        case 116: return "PageUp"
        case 117: return "FwdDel"
        case 119: return "End"
        case 121: return "PageDown"
        case 123: return "←"
        case 124: return "→"
        case 125: return "↓"
        case 126: return "↑"
        case 122: return "F1"
        case 120: return "F2"
        case 99: return "F3"
        case 118: return "F4"
        case 96: return "F5"
        case 97: return "F6"
        case 98: return "F7"
        case 100: return "F8"
        case 101: return "F9"
        case 109: return "F10"
        case 103: return "F11"
        case 111: return "F12"
        case 105: return "F13"
        case 107: return "F14"
        case 113: return "F15"
        case 106: return "F16"
        case 64: return "F17"
        case 79: return "F18"
        case 80: return "F19"
        case 90: return "F20"
        default:
            if let chars = event?.charactersIgnoringModifiers?.trimmingCharacters(in: .whitespacesAndNewlines),
               !chars.isEmpty {
                return chars.uppercased()
            }
            return "Key \(keyCode)"
        }
    }

    static func comboDisplayName(keyCode: UInt16, modifiers: NSEvent.ModifierFlags, event: NSEvent? = nil) -> String {
        var parts: [String] = []
        if modifiers.contains(.function) { parts.append("Fn") }
        if modifiers.contains(.control) { parts.append("⌃") }
        if modifiers.contains(.option) { parts.append("⌥") }
        if modifiers.contains(.shift) { parts.append("⇧") }
        if modifiers.contains(.command) { parts.append("⌘") }
        parts.append(keyName(for: keyCode, event: event))
        return parts.joined(separator: " + ")
    }

    func setPaused(_ value: Bool) {
        paused = value
        if value && isPressed {
            isPressed = false
            onCancel?()
        }
    }

    func update(enabled: Bool, hotkey: CustomHotkey) {
        if !enabled {
            stop()
            return
        }
        if currentHotkey == hotkey && globalMonitor != nil {
            return
        }
        stop()
        currentHotkey = hotkey
        let mask: NSEvent.EventTypeMask = hotkey.isModifierOnly
            ? [.flagsChanged, .keyDown]
            : [.keyDown, .keyUp, .flagsChanged]
        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: mask) { [weak self] event in
            DispatchQueue.main.async { [weak self] in
                self?.handle(event)
            }
        }
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: mask) { [weak self] event in
            guard let self else { return event }
            return self.handle(event) ? nil : event
        }
    }

    func stop() {
        if let globalMonitor { NSEvent.removeMonitor(globalMonitor) }
        if let localMonitor { NSEvent.removeMonitor(localMonitor) }
        globalMonitor = nil
        localMonitor = nil
        currentHotkey = nil
        isPressed = false
    }

    @discardableResult
    private func handle(_ event: NSEvent) -> Bool {
        guard !paused, let hotkey = currentHotkey else { return false }

        if isPressed && event.type == .keyDown && event.keyCode == Self.keyCodeEscape {
            if hotkey.isModifierOnly || hotkey.keyCode != Self.keyCodeEscape {
                isPressed = false
                onCancel?()
                return true
            }
        }

        if hotkey.isModifierOnly {
            guard event.type == .flagsChanged, event.keyCode == hotkey.keyCode else { return false }
            let down: Bool
            if hotkey.keyCode == 57 {
                // Caps Lock toggles state rather than hold/release; treat any toggle press as down edge only when toggled on.
                down = event.modifierFlags.contains(.capsLock)
            } else {
                down = (event.modifierFlags.rawValue & hotkey.modifierMask) != 0
            }
            if down && !isPressed {
                isPressed = true
                onPress?()
            } else if !down && isPressed {
                isPressed = false
                onRelease?()
            }
            return false
        }

        let required = NSEvent.ModifierFlags(rawValue: hotkey.modifierMask)
        if event.type == .keyDown && event.keyCode == hotkey.keyCode {
            guard !event.isARepeat else { return isPressed }
            let active = event.modifierFlags.intersection(Self.comboModifiers)
            if active == required && !isPressed {
                isPressed = true
                onPress?()
                return true
            }
            return false
        }
        if event.type == .keyUp && event.keyCode == hotkey.keyCode && isPressed {
            isPressed = false
            onRelease?()
            return true
        }
        if event.type == .flagsChanged && isPressed && !required.isEmpty {
            let active = event.modifierFlags.intersection(Self.comboModifiers)
            if !active.isSuperset(of: required) {
                isPressed = false
                onRelease?()
            }
        }
        return false
    }
}

/// Captures any single modifier, single key, or modifier+key combination inside the Settings window.
@MainActor
final class HotkeyRecorder: ObservableObject {
    @Published private(set) var isRecording = false
    private var monitor: Any?
    private var pendingModifier: (keyCode: UInt16, mask: UInt)?
    private var onPause: ((Bool) -> Void)?

    func start(onPause: @escaping (Bool) -> Void, onCapture: @escaping (CustomHotkey) -> Void) {
        stop()
        self.onPause = onPause
        onPause(true)
        isRecording = true
        pendingModifier = nil
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp, .flagsChanged]) { [weak self] event in
            guard let self else { return event }
            if event.type == .keyDown {
                guard !event.isARepeat else { return nil }
                let mods = event.modifierFlags.intersection(GlobalHotkeyMonitor.comboModifiers)
                if event.keyCode == 53 && mods.isEmpty {
                    self.stop()
                    return nil
                }
                let name = GlobalHotkeyMonitor.comboDisplayName(keyCode: event.keyCode, modifiers: mods, event: event)
                let captured = CustomHotkey(
                    keyCode: event.keyCode,
                    isModifierOnly: false,
                    modifierMask: mods.rawValue,
                    displayName: name
                )
                self.stop()
                onCapture(captured)
                return nil
            }
            if event.type == .flagsChanged {
                guard let mask = GlobalHotkeyMonitor.modifierMask(for: event.keyCode) else { return nil }
                let down: Bool = event.keyCode == 57
                    ? true
                    : (event.modifierFlags.rawValue & mask) != 0
                if down {
                    self.pendingModifier = (event.keyCode, mask)
                    if event.keyCode == 57 {
                        let captured = CustomHotkey(
                            keyCode: 57,
                            isModifierOnly: true,
                            modifierMask: mask,
                            displayName: GlobalHotkeyMonitor.modifierName(for: 57)
                        )
                        self.stop()
                        onCapture(captured)
                    }
                } else if let pending = self.pendingModifier, pending.keyCode == event.keyCode {
                    let captured = CustomHotkey(
                        keyCode: pending.keyCode,
                        isModifierOnly: true,
                        modifierMask: pending.mask,
                        displayName: GlobalHotkeyMonitor.modifierName(for: pending.keyCode)
                    )
                    self.stop()
                    onCapture(captured)
                }
                return nil
            }
            return nil
        }
    }

    func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        pendingModifier = nil
        if isRecording {
            isRecording = false
            onPause?(false)
        }
        onPause = nil
    }
}

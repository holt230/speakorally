import AppKit
import ApplicationServices
import Carbon
import CoreGraphics
import Foundation

struct DictationShortcut: Codable, Equatable {
    let keyCode: UInt32
    let modifiers: UInt32
    let keyName: String

    static let optionSpace = DictationShortcut(keyCode: UInt32(kVK_Space), modifiers: UInt32(optionKey), keyName: "Space")
    static let controlOptionSpace = DictationShortcut(keyCode: UInt32(kVK_Space), modifiers: UInt32(controlKey | optionKey), keyName: "Space")
    static let controlShiftSpace = DictationShortcut(keyCode: UInt32(kVK_Space), modifiers: UInt32(controlKey | shiftKey), keyName: "Space")

    static func legacy(_ value: String) -> DictationShortcut? {
        switch value {
        case "optionSpace": return .optionSpace
        case "controlOptionSpace": return .controlOptionSpace
        case "controlShiftSpace": return .controlShiftSpace
        default: return nil
        }
    }

    static let functionKeys: [UInt32: String] = [
        UInt32(kVK_F1): "F1", UInt32(kVK_F2): "F2", UInt32(kVK_F3): "F3", UInt32(kVK_F4): "F4",
        UInt32(kVK_F5): "F5", UInt32(kVK_F6): "F6", UInt32(kVK_F7): "F7", UInt32(kVK_F8): "F8",
        UInt32(kVK_F9): "F9", UInt32(kVK_F10): "F10", UInt32(kVK_F11): "F11", UInt32(kVK_F12): "F12",
        UInt32(kVK_F13): "F13", UInt32(kVK_F14): "F14", UInt32(kVK_F15): "F15", UInt32(kVK_F16): "F16",
        UInt32(kVK_F17): "F17", UInt32(kVK_F18): "F18", UInt32(kVK_F19): "F19", UInt32(kVK_F20): "F20"
    ]

    static func singleModifier(_ keyCode: UInt16) -> DictationShortcut? {
        let names: [UInt16: String] = [UInt16(kVK_Function): "Fn", UInt16(kVK_RightOption): "右 ⌥",
                                       UInt16(kVK_RightControl): "右 ⌃", UInt16(kVK_RightCommand): "右 ⌘"]
        guard let name = names[keyCode] else { return nil }
        return DictationShortcut(keyCode: UInt32(keyCode), modifiers: 0, keyName: name)
    }

    var isSingleModifier: Bool { modifiers == 0 && keyCode <= 127 && Self.singleModifier(UInt16(keyCode)) != nil }

    var isValid: Bool {
        let allowed = UInt32(cmdKey | optionKey | controlKey | shiftKey)
        let principal = UInt32(cmdKey | optionKey | controlKey)
        guard keyCode <= 127, !keyName.isEmpty, keyName.count <= 12,
              modifiers & ~allowed == 0, !isReserved,
              !keyName.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else { return false }
        if modifiers == 0 { return isSingleModifier || Self.functionKeys[keyCode] != nil }
        return modifiers & principal != 0 && modifiers != UInt32(cmdKey)
    }

    private var isReserved: Bool {
        if keyCode == UInt32(kVK_Space), modifiers == UInt32(controlKey) { return true }
        if keyCode == UInt32(kVK_ANSI_Q),
           modifiers == UInt32(cmdKey | controlKey) || modifiers == UInt32(cmdKey | shiftKey) { return true }
        if [UInt32(kVK_ANSI_3), UInt32(kVK_ANSI_4), UInt32(kVK_ANSI_5)].contains(keyCode),
           modifiers == UInt32(cmdKey | shiftKey) { return true }
        return false
    }

    var label: String {
        var parts: [String] = []
        if modifiers & UInt32(controlKey) != 0 { parts.append("⌃") }
        if modifiers & UInt32(optionKey) != 0 { parts.append("⌥") }
        if modifiers & UInt32(shiftKey) != 0 { parts.append("⇧") }
        if modifiers & UInt32(cmdKey) != 0 { parts.append("⌘") }
        parts.append(keyName)
        return parts.joined(separator: " ")
    }

    static func capture(_ event: NSEvent) -> Result<DictationShortcut, ShortcutCaptureError> {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        var modifiers: UInt32 = 0
        if flags.contains(.control) { modifiers |= UInt32(controlKey) }
        if flags.contains(.option) { modifiers |= UInt32(optionKey) }
        if flags.contains(.shift) { modifiers |= UInt32(shiftKey) }
        if flags.contains(.command) { modifiers |= UInt32(cmdKey) }
        if modifiers == 0, let name = functionKeys[UInt32(event.keyCode)] {
            return .success(DictationShortcut(keyCode: UInt32(event.keyCode), modifiers: 0, keyName: name))
        }
        guard modifiers & UInt32(cmdKey | optionKey | controlKey) != 0 else { return .failure(.needsModifier) }
        // A plain Command shortcut could intercept Copy, Paste or Quit system-wide.
        guard modifiers != UInt32(cmdKey) else { return .failure(.commandNeedsCompanion) }
        var named: [UInt16: String] = [
            UInt16(kVK_Space): "Space", UInt16(kVK_Tab): "Tab", UInt16(kVK_Return): "Return",
            UInt16(kVK_Delete): "Delete", UInt16(kVK_ForwardDelete): "⌦",
            UInt16(kVK_LeftArrow): "←", UInt16(kVK_RightArrow): "→", UInt16(kVK_UpArrow): "↑", UInt16(kVK_DownArrow): "↓",
            UInt16(kVK_F1): "F1", UInt16(kVK_F2): "F2", UInt16(kVK_F3): "F3", UInt16(kVK_F4): "F4",
            UInt16(kVK_F5): "F5", UInt16(kVK_F6): "F6", UInt16(kVK_F7): "F7", UInt16(kVK_F8): "F8",
            UInt16(kVK_F9): "F9", UInt16(kVK_F10): "F10", UInt16(kVK_F11): "F11", UInt16(kVK_F12): "F12"
        ]
        for (code, name) in functionKeys { named[UInt16(code)] = name }
        // Fn as part of a printable combination cannot be registered by Carbon.
        if flags.contains(.function), named[event.keyCode] == nil { return .failure(.unsupportedFn) }
        let name = named[event.keyCode] ?? (event.charactersIgnoringModifiers ?? "").uppercased()
        let result = DictationShortcut(keyCode: UInt32(event.keyCode), modifiers: modifiers, keyName: name)
        if result.isReserved { return .failure(.systemReserved) }
        guard result.isValid else { return .failure(.unsupportedKey) }
        return .success(result)
    }
}

enum ShortcutCaptureError: Error {
    case needsModifier, commandNeedsCompanion, unsupportedFn, unsupportedKey, systemReserved
    var message: String {
        switch self {
        case .needsModifier: return "单独支持 Fn、右侧修饰键或功能键；普通按键请搭配修饰键。"
        case .commandNeedsCompanion: return "⌘ 请再搭配 ⌃、⌥ 或 ⇧，以免占用常用快捷键。"
        case .unsupportedFn: return "Fn 组合暂不支持；可单独使用 Fn。"
        case .unsupportedKey: return "无法识别这个按键，请换一个组合。"
        case .systemReserved: return "该组合用于系统操作，请换一个快捷键。"
        }
    }
}

/// Only tracks the chosen modifier and whether any key interrupted its tap.
/// It never reads or retains the characters or key codes of ordinary key presses.
struct SingleModifierTracker {
    let keyCode: UInt16
    private var down = false
    private var usedAsChord = false

    init(keyCode: UInt16) { self.keyCode = keyCode }

    static func flag(for keyCode: UInt16) -> NSEvent.ModifierFlags? {
        switch keyCode {
        case UInt16(kVK_Function): return .function
        case UInt16(kVK_RightOption): return .option
        case UInt16(kVK_RightControl): return .control
        case UInt16(kVK_RightCommand): return .command
        default: return nil
        }
    }

    mutating func noteKeyDown() { if down { usedAsChord = true } }
    mutating func reset() { down = false; usedAsChord = false }

    mutating func flagsChanged(keyCode changed: UInt16, flags: NSEvent.ModifierFlags) -> Bool {
        guard let targetFlag = Self.flag(for: keyCode) else { return false }
        let relevant = flags.intersection([.control, .option, .shift, .command, .function])
        let active = relevant.contains(targetFlag)
        if !down {
            guard changed == keyCode, active else { return false }
            down = true
            usedAsChord = !relevant.subtracting(targetFlag).isEmpty
            return false
        }
        if changed != keyCode {
            usedAsChord = true
            if !active { down = false }
            return false
        }
        guard !active else { return false }
        let fire = !usedAsChord
        down = false
        usedAsChord = false
        return fire
    }
}

enum ShortcutRegistrationStatus {
    static let accessibilityRequired: OSStatus = -69001
    static let inputMonitoringRequired: OSStatus = -69002
    static let monitorUnavailable: OSStatus = -69003
}

/// Carbon hotkeys do not monitor or record unrelated keyboard input.
final class GlobalShortcut {
    private var handler: EventHandlerRef?
    private var hotkey: EventHotKeyRef?
    private var singleMonitor: Any?
    private var singleTracker: SingleModifierTracker?
    private var down = false
    private var activeID: UInt32 = 0
    private let action: () -> Void

    init(action: @escaping () -> Void) { self.action = action }

    func register(_ shortcut: DictationShortcut) -> OSStatus {
        guard shortcut.isValid else { return OSStatus(paramErr) }
        let nextID = activeID == UInt32.max ? 1 : activeID + 1
        if shortcut.isSingleModifier {
            guard AXIsProcessTrusted() else { return ShortcutRegistrationStatus.accessibilityRequired }
            guard CGPreflightListenEventAccess() else { return ShortcutRegistrationStatus.inputMonitoringRequired }
            guard let monitor = NSEvent.addGlobalMonitorForEvents(matching: [.flagsChanged, .keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown], handler: { [weak self] event in
                self?.receiveSingle(event, id: nextID)
            }) else { return ShortcutRegistrationStatus.monitorUnavailable }
            if let hotkey { UnregisterEventHotKey(hotkey) }
            if let singleMonitor { NSEvent.removeMonitor(singleMonitor) }
            hotkey = nil
            singleMonitor = monitor
            singleTracker = SingleModifierTracker(keyCode: UInt16(shortcut.keyCode))
            activeID = nextID
            down = false
            return noErr
        }
        if handler == nil {
            var events = [EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed)),
                          EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyReleased))]
            let callback: EventHandlerUPP = { _, event, context in
                guard let event, let context else { return OSStatus(eventNotHandledErr) }
                var identifier = EventHotKeyID()
                let status = GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                               nil, MemoryLayout<EventHotKeyID>.size, nil, &identifier)
                guard status == noErr, identifier.signature == 0x53504F52 else {
                    return OSStatus(eventNotHandledErr)
                }
                let owner = Unmanaged<GlobalShortcut>.fromOpaque(context).takeUnretainedValue()
                let kind = GetEventKind(event)
                let id = identifier.id
                DispatchQueue.main.async { owner.receive(kind, id: id) }
                return noErr
            }
            let status = InstallEventHandler(GetApplicationEventTarget(), callback, events.count, &events,
                                             Unmanaged.passUnretained(self).toOpaque(), &handler)
            guard status == noErr else { return status }
        }
        var next: EventHotKeyRef?
        let id = EventHotKeyID(signature: 0x53504F52, id: nextID)
        let status = RegisterEventHotKey(shortcut.keyCode, shortcut.modifiers, id, GetApplicationEventTarget(), 0, &next)
        guard status == noErr, let next else { return status == noErr ? OSStatus(paramErr) : status }
        if let hotkey { UnregisterEventHotKey(hotkey) }
        if let singleMonitor { NSEvent.removeMonitor(singleMonitor) }
        singleMonitor = nil
        singleTracker = nil
        hotkey = next
        activeID = nextID
        down = false
        return noErr
    }

    func resetKeyState() { down = false; singleTracker?.reset() }

    func suspend() {
        if let hotkey { UnregisterEventHotKey(hotkey) }
        if let singleMonitor { NSEvent.removeMonitor(singleMonitor) }
        hotkey = nil
        singleMonitor = nil
        singleTracker = nil
        down = false
    }

    private func receiveSingle(_ event: NSEvent, id: UInt32) {
        guard singleMonitor != nil, id == activeID else { return }
        if event.type == .keyDown || event.type == .leftMouseDown || event.type == .rightMouseDown || event.type == .otherMouseDown {
            singleTracker?.noteKeyDown()
        } else if event.type == .flagsChanged,
                  singleTracker?.flagsChanged(keyCode: event.keyCode, flags: event.modifierFlags) == true,
                  !IsSecureEventInputEnabled() {
            action()
        }
    }

    private func receive(_ kind: UInt32, id: UInt32) {
        guard hotkey != nil, id == activeID else { return }
        if kind == UInt32(kEventHotKeyReleased) { down = false; return }
        guard kind == UInt32(kEventHotKeyPressed), !down else { return }
        down = true
        action()
    }

    deinit {
        if let hotkey { UnregisterEventHotKey(hotkey) }
        if let singleMonitor { NSEvent.removeMonitor(singleMonitor) }
        if let handler { RemoveEventHandler(handler) }
    }
}

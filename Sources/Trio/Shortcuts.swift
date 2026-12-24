import AppKit
import Carbon.HIToolbox

struct Shortcut: Codable, Equatable {
    var keyCode: UInt32
    var modifiers: UInt32

    init(_ keyCode: Int, _ modifiers: Int) {
        self.keyCode = UInt32(keyCode)
        self.modifiers = UInt32(modifiers)
    }

    init(event: NSEvent) {
        keyCode = UInt32(event.keyCode)
        var carbon = 0
        if event.modifierFlags.contains(.command) { carbon |= cmdKey }
        if event.modifierFlags.contains(.option) { carbon |= optionKey }
        if event.modifierFlags.contains(.control) { carbon |= controlKey }
        if event.modifierFlags.contains(.shift) { carbon |= shiftKey }
        modifiers = UInt32(carbon)
    }

    var hasPrimaryModifier: Bool { modifiers & UInt32(cmdKey | optionKey | controlKey) != 0 }
    var isSystemSwitcher: Bool { keyCode == UInt32(kVK_Tab) && modifiers & UInt32(cmdKey) != 0 }
    var isFunctionKey: Bool { Self.functionKeys[Int(keyCode)] != nil }

    var holdFlags: CGEventFlags {
        var flags: CGEventFlags = []
        if modifiers & UInt32(cmdKey) != 0 { flags.insert(.maskCommand) }
        if modifiers & UInt32(optionKey) != 0 { flags.insert(.maskAlternate) }
        if modifiers & UInt32(controlKey) != 0 { flags.insert(.maskControl) }
        return flags
    }

    var label: String {
        var result = ""
        if modifiers & UInt32(controlKey) != 0 { result += "⌃" }
        if modifiers & UInt32(optionKey) != 0 { result += "⌥" }
        if modifiers & UInt32(shiftKey) != 0 { result += "⇧" }
        if modifiers & UInt32(cmdKey) != 0 { result += "⌘" }
        return result + (Self.functionKeys[Int(keyCode)] ?? Self.specialKeys[Int(keyCode)] ?? KeyboardLayout.character(for: UInt16(keyCode)).uppercased())
    }

    private static let functionKeys: [Int: String] = [
        kVK_F1: "F1", kVK_F2: "F2", kVK_F3: "F3", kVK_F4: "F4", kVK_F5: "F5", kVK_F6: "F6",
        kVK_F7: "F7", kVK_F8: "F8", kVK_F9: "F9", kVK_F10: "F10", kVK_F11: "F11", kVK_F12: "F12",
        kVK_F13: "F13", kVK_F14: "F14", kVK_F15: "F15", kVK_F16: "F16", kVK_F17: "F17", kVK_F18: "F18", kVK_F19: "F19",
    ]

    private static let specialKeys: [Int: String] = [
        kVK_Tab: "⇥", kVK_Space: "空格", kVK_Return: "↩", kVK_Delete: "⌫", kVK_ForwardDelete: "⌦",
        kVK_LeftArrow: "←", kVK_RightArrow: "→", kVK_UpArrow: "↑", kVK_DownArrow: "↓",
        kVK_Home: "↖", kVK_End: "↘", kVK_PageUp: "⇞", kVK_PageDown: "⇟",
    ]
}

enum KeyboardLayout {
    static func character(for keyCode: UInt16, modifiers: UInt32 = 0) -> String {
        guard let source = TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue(),
              let property = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return "" }
        let data = Unmanaged<CFData>.fromOpaque(property).takeUnretainedValue() as Data
        var deadKeys: UInt32 = 0
        var length = 0
        var characters = [UniChar](repeating: 0, count: 4)
        data.withUnsafeBytes { buffer in
            guard let layout = buffer.bindMemory(to: UCKeyboardLayout.self).baseAddress else { return }
            UCKeyTranslate(layout, keyCode, UInt16(kUCKeyActionDown), modifiers, UInt32(LMGetKbdType()), OptionBits(kUCKeyTranslateNoDeadKeysMask), &deadKeys, characters.count, &length, &characters)
        }
        return String(utf16CodeUnits: characters, count: length)
    }

    static func keyCode(for character: String, modifiers: UInt32 = 0) -> UInt16? {
        (UInt16(0)..<UInt16(51)).first { self.character(for: $0, modifiers: modifiers) == character }
    }
}

enum HotKeyAction: UInt32, CaseIterable, Codable {
    case switchWindows = 1, switchApplicationWindows, clipboard, capture, pinClipboard, switchWindowsReversed, captureAndPin, captureDelayed, record

    static let configurable: [HotKeyAction] = [.switchWindows, .switchApplicationWindows, .clipboard, .capture, .captureDelayed, .captureAndPin, .record, .pinClipboard]

    var title: String {
        switch self {
        case .switchWindows: "切换窗口"
        case .switchApplicationWindows: "切换当前应用的窗口"
        case .clipboard: "剪贴板历史"
        case .capture: "截图"
        case .captureAndPin: "截图并贴住"
        case .captureDelayed: "延时截图"
        case .record: "录屏 / 停止录屏"
        case .pinClipboard: "贴出剪贴板内容"
        case .switchWindowsReversed: "反向切换窗口"
        }
    }

    var requiresHold: Bool { self == .switchWindows || self == .switchApplicationWindows }

    /// A new default never takes over a shortcut the user already chose, nor the reversed window switcher.
    static func merged(_ saved: [HotKeyAction: Shortcut]) -> [HotKeyAction: Shortcut] {
        var used = Array(saved.values)
        if var reversed = saved[.switchWindows] ?? defaults[.switchWindows] {
            reversed.modifiers |= UInt32(shiftKey)
            used.append(reversed)
        }
        return saved.merging(defaults.filter { saved[$0.key] == nil && !used.contains($0.value) }) { saved, _ in saved }
    }

    /// Registered along with the window switcher, unless its shortcut already includes shift.
    static func reversedSwitcher(in shortcuts: [HotKeyAction: Shortcut]) -> Shortcut? {
        guard var reversed = shortcuts[.switchWindows], reversed.modifiers & UInt32(shiftKey) == 0 else { return nil }
        reversed.modifiers |= UInt32(shiftKey)
        return reversed
    }

    static func isTaken(_ shortcut: Shortcut, for action: HotKeyAction, in shortcuts: [HotKeyAction: Shortcut]) -> Bool {
        var others = shortcuts
        others[action] = nil
        if others.values.contains(shortcut) { return true }
        let reversed = reversedSwitcher(in: shortcuts.merging([action: shortcut]) { $1 })
        return reversed == shortcut || reversed.map(others.values.contains) == true
    }

    static let defaults: [HotKeyAction: Shortcut] = [
        .switchWindows: Shortcut(kVK_Tab, optionKey),
        .switchApplicationWindows: Shortcut(kVK_ANSI_Grave, optionKey),
        .clipboard: Shortcut(kVK_ANSI_V, optionKey),
        .capture: Shortcut(kVK_ANSI_A, optionKey),
        .captureAndPin: Shortcut(kVK_ANSI_S, optionKey),
        .captureDelayed: Shortcut(kVK_ANSI_A, optionKey | shiftKey),
        .record: Shortcut(kVK_ANSI_R, optionKey),
        .pinClipboard: Shortcut(kVK_ANSI_P, optionKey),
    ]
}

@MainActor
final class HotKeyCenter {
    var onPress: ((HotKeyAction, TimeInterval) -> Void)?
    var onRelease: ((HotKeyAction) -> Void)?
    private(set) var failed: Set<HotKeyAction> = []
    private var references: [EventHotKeyRef] = []
    private var shortcuts: [HotKeyAction: Shortcut] = [:]
    private static let signature: OSType = 0x5452494F

    init() {
        var types = [
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed)),
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyReleased)),
        ]
        InstallEventHandler(GetEventDispatcherTarget(), { _, event, context in
            guard let event, let context else { return OSStatus(eventNotHandledErr) }
            var identifier = EventHotKeyID()
            GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil, MemoryLayout<EventHotKeyID>.size, nil, &identifier)
            guard identifier.signature == HotKeyCenter.signature, let action = HotKeyAction(rawValue: identifier.id) else { return OSStatus(eventNotHandledErr) }
            let pressed = GetEventKind(event) == UInt32(kEventHotKeyPressed)
            let time = GetEventTime(event)
            let center = Unmanaged<HotKeyCenter>.fromOpaque(context).takeUnretainedValue()
            MainActor.assumeIsolated {
                if pressed { center.onPress?(action, time) } else { center.onRelease?(action) }
            }
            return noErr
        }, types.count, &types, Unmanaged.passUnretained(self).toOpaque(), nil)
    }

    func apply(_ newShortcuts: [HotKeyAction: Shortcut]) {
        shortcuts = newShortcuts
        resume()
    }

    func suspend() {
        references.forEach { UnregisterEventHotKey($0) }
        references.removeAll()
    }

    func resume() {
        suspend()
        failed.removeAll()
        var all = shortcuts
        all[.switchWindowsReversed] = HotKeyAction.reversedSwitcher(in: shortcuts)
        for (action, shortcut) in all {
            var reference: EventHotKeyRef?
            let status = RegisterEventHotKey(shortcut.keyCode, shortcut.modifiers, EventHotKeyID(signature: Self.signature, id: action.rawValue), GetEventDispatcherTarget(), 0, &reference)
            if status == noErr, let reference { references.append(reference) } else { failed.insert(action) }
        }
    }
}

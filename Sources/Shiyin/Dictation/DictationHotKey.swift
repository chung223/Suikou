import AppKit
import Carbon.HIToolbox

/// 語音輸入的快捷鍵（docs/dictation.md §2）：修飾鍵＋一個鍵，存成「鍵碼:修飾鍵:顯示的鍵名」
struct DictationShortcut: Equatable {
    var keyCode: UInt32
    /// Carbon 的修飾鍵（cmdKey、optionKey、controlKey、shiftKey）
    var modifiers: UInt32
    var keyLabel: String

    static let `default` = DictationShortcut(keyCode: UInt32(kVK_Space), modifiers: UInt32(controlKey | optionKey), keyLabel: "Space")

    var stored: String { "\(keyCode):\(modifiers):\(keyLabel)" }

    init(keyCode: UInt32, modifiers: UInt32, keyLabel: String) {
        self.keyCode = keyCode
        self.modifiers = modifiers
        self.keyLabel = keyLabel
    }

    init?(stored: String) {
        let parts = stored.split(separator: ":", maxSplits: 2, omittingEmptySubsequences: false)
        guard parts.count == 3, let code = UInt32(parts[0]), let mods = UInt32(parts[1]) else { return nil }
        self.init(keyCode: code, modifiers: mods, keyLabel: String(parts[2]))
    }

    /// 「⌃⌥Space」
    var display: String {
        var text = ""
        if modifiers & UInt32(controlKey) != 0 { text += "⌃" }
        if modifiers & UInt32(optionKey) != 0 { text += "⌥" }
        if modifiers & UInt32(shiftKey) != 0 { text += "⇧" }
        if modifiers & UInt32(cmdKey) != 0 { text += "⌘" }
        return text + keyLabel
    }

    /// 錄快捷鍵：至少要有 ⌃、⌥、⌘ 其中一個（只有 ⇧ 或沒有修飾鍵會吃掉一般打字）
    static func from(_ event: NSEvent) -> DictationShortcut? {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        guard !flags.intersection([.control, .option, .command]).isEmpty else { return nil }
        var mods: UInt32 = 0
        if flags.contains(.control) { mods |= UInt32(controlKey) }
        if flags.contains(.option) { mods |= UInt32(optionKey) }
        if flags.contains(.shift) { mods |= UInt32(shiftKey) }
        if flags.contains(.command) { mods |= UInt32(cmdKey) }
        return DictationShortcut(keyCode: UInt32(event.keyCode), modifiers: mods, keyLabel: label(for: event))
    }

    private static func label(for event: NSEvent) -> String {
        switch Int(event.keyCode) {
        case kVK_Space: return "Space"
        case kVK_Return: return "↩"
        case kVK_Tab: return "⇥"
        case kVK_Delete: return "⌫"
        case kVK_Escape: return "⎋"
        default: break
        }
        if let fn = [kVK_F1: "F1", kVK_F2: "F2", kVK_F3: "F3", kVK_F4: "F4", kVK_F5: "F5", kVK_F6: "F6", kVK_F7: "F7", kVK_F8: "F8",
                     kVK_F9: "F9", kVK_F10: "F10", kVK_F11: "F11", kVK_F12: "F12"][Int(event.keyCode)] { return fn }
        let chars = event.charactersIgnoringModifiers?.uppercased() ?? ""
        return chars.isEmpty ? "#\(event.keyCode)" : chars
    }
}

/// 語音輸入的全域快捷鍵：按下、放開都要（按住說話），所以自己裝一個 Carbon 事件處理，簽名 'SUIK'，
/// 跟拾音的 GlobalHotKey（'SHYI'）分開。聽的時候另外暫時註冊 Esc 取消。用 Carbon，不需要輔助使用權限。
@MainActor
final class DictationHotKey {
    static let shared = DictationHotKey()
    static let signature: OSType = 0x5355_494B   // 'SUIK'
    private static let mainID: UInt32 = 1
    private static let escapeID: UInt32 = 2

    var onDown: (() -> Void)?
    var onUp: (() -> Void)?
    var onEscape: (() -> Void)?
    /// 最近一次註冊的結果；被其他 app 佔用時不是 noErr
    private(set) var status: OSStatus = noErr
    private(set) var current: DictationShortcut?

    private var mainRef: EventHotKeyRef?
    private var escapeRef: EventHotKeyRef?
    private var handler: EventHandlerRef?

    var isRegistered: Bool { mainRef != nil }

    func register(_ shortcut: DictationShortcut?) {
        unregisterMain()
        current = shortcut
        guard let shortcut else { status = noErr; return }
        installHandler()
        var ref: EventHotKeyRef?
        status = RegisterEventHotKey(shortcut.keyCode, shortcut.modifiers, EventHotKeyID(signature: Self.signature, id: Self.mainID),
                                     GetApplicationEventTarget(), OptionBits(kEventHotKeyExclusive), &ref)
        if status == noErr { mainRef = ref } else { log.error("dictation hot key registration failed: \(self.status)") }
    }

    func unregisterMain() {
        if let mainRef { UnregisterEventHotKey(mainRef) }
        mainRef = nil
    }

    /// 聽的時候才佔用 Esc（不聽的時候 Esc 照常給其他 app）
    func setEscapeEnabled(_ enabled: Bool) {
        if enabled, escapeRef == nil {
            installHandler()
            var ref: EventHotKeyRef?
            if RegisterEventHotKey(UInt32(kVK_Escape), 0, EventHotKeyID(signature: Self.signature, id: Self.escapeID),
                                   GetApplicationEventTarget(), 0, &ref) == noErr { escapeRef = ref }
        } else if !enabled, let escapeRef {
            UnregisterEventHotKey(escapeRef)
            self.escapeRef = nil
        }
    }

    private func installHandler() {
        guard handler == nil else { return }
        var specs = [EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed)),
                     EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyReleased))]
        InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
            var hotKeyID = EventHotKeyID()
            GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
                              MemoryLayout<EventHotKeyID>.size, nil, &hotKeyID)
            // 不是我們的（拾音自己的快捷鍵）就交給下一個處理
            guard hotKeyID.signature == DictationHotKey.signature else { return OSStatus(eventNotHandledErr) }
            let pressed = GetEventKind(event) == UInt32(kEventHotKeyPressed)
            let id = hotKeyID.id
            Task { @MainActor in
                let keys = DictationHotKey.shared
                if id == DictationHotKey.escapeID {
                    if pressed { keys.onEscape?() }
                } else if pressed {
                    keys.onDown?()
                } else {
                    keys.onUp?()
                }
            }
            return noErr
        }, 2, &specs, nil, &handler)
    }
}

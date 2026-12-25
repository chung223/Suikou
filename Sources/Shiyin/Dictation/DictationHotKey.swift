import AppKit
import Carbon.HIToolbox

/// 語音輸入的快捷鍵（docs/dictation.md §2）：修飾鍵＋一個鍵，或單獨的右 ⌥、右 ⌘、fn，存成「鍵碼:修飾鍵:顯示的鍵名」
struct DictationShortcut: Equatable {
    var keyCode: UInt32
    /// Carbon 的修飾鍵（cmdKey、optionKey、controlKey、shiftKey）
    var modifiers: UInt32
    var keyLabel: String

    static let `default` = DictationShortcut(keyCode: UInt32(kVK_Space), modifiers: UInt32(controlKey | optionKey), keyLabel: "Space")

    init(solo: SoloModifier) { self.init(keyCode: solo.rawValue, modifiers: 0, keyLabel: solo.label) }

    /// 單獨一顆修飾鍵（右 ⌥、右 ⌘、fn）；一般的組合是 nil
    var solo: SoloModifier? { modifiers == 0 ? SoloModifier(rawValue: keyCode) : nil }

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

    /// 按的是同一組（顯示的鍵名不算）
    func sameKeys(as other: DictationShortcut) -> Bool { keyCode == other.keyCode && modifiers == other.modifiers }

    /// 「⌃⌥Space」「右 ⌥」
    var display: String {
        if let solo { return solo.display }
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

    /// 錄快捷鍵時正按著的修飾鍵：「⌃⌥」；fn 也算（只能單獨用，不能跟別的鍵組合）
    static func heldLabel(_ flags: NSEvent.ModifierFlags) -> String {
        var text = ""
        if flags.contains(.function) { text += "fn" }
        if flags.contains(.control) { text += "⌃" }
        if flags.contains(.option) { text += "⌥" }
        if flags.contains(.shift) { text += "⇧" }
        if flags.contains(.command) { text += "⌘" }
        return text
    }

    /// 修飾鍵按了又放開、沒收到別的鍵：只按修飾鍵，或整組被系統、別的 App 先收走（這兩種在這裡分不出來）
    static func modifierOnlyHint(_ held: String) -> String {
        MeetingLanguage.ui(zh: "只收到 \(held)。單獨一顆只能用 fn，或右邊的 ⌥、⌘，其他要按住再加一個鍵，例如 ⌥D。如果有按別的鍵，就是這組已經被系統或其他 App 用掉了，換一組試試。",
                           en: "Only \(held) was received. On its own, only fn, the right ⌥ or the right ⌘ works; hold others and press another key, for example ⌥D. If you did press another key, macOS or another app already uses that shortcut, so try a different one.")
    }

    /// 單獨一個鍵（或只加 ⇧）
    static func needsModifierHint(_ event: NSEvent) -> String {
        let key = label(for: event)
        return MeetingLanguage.ui(zh: "不能只用「\(key)」，要搭配 ⌃、⌥ 或 ⌘ 一起按，例如 ⌥D；或只按 fn、右邊的 ⌥ 或 ⌘。",
                                  en: "\"\(key)\" can't be used on its own. Press it together with ⌃, ⌥ or ⌘, for example ⌥D, or use fn, the right ⌥ or the right ⌘ alone.")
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

/// 錄快捷鍵時追蹤修飾鍵：全部放開、中間沒收到別的鍵，就回傳這次按了什麼
struct HeldModifiers: Equatable {
    enum Released: Equatable {
        /// 從頭到尾只按了右 ⌥、右 ⌘ 或 fn：可以當快捷鍵
        case solo(SoloModifier)
        /// 其他：按過最完整的那組（⌃⌥ 先後放開也是「⌃⌥」），不能用
        case unusable(String)
    }

    private(set) var now = ""
    private var most = ""
    /// 這次按過的修飾鍵的鍵碼
    private var keys: Set<UInt32> = []
    private var gotKey = false

    /// 收到別的鍵。按著修飾鍵時才算（放開時不用再提示）；單獨按的鍵跟下一次的修飾鍵無關
    mutating func key() { gotKey = !now.isEmpty }

    mutating func change(to label: String, keyCode: UInt32) -> Released? {
        now = label
        keys.insert(keyCode)
        guard label.isEmpty else {
            if label.count > most.count { most = label }
            return nil
        }
        defer { most = ""; gotKey = false; keys = [] }
        guard !most.isEmpty, !gotKey else { return nil }
        if keys.count == 1, let solo = keys.first.flatMap(SoloModifier.init(rawValue:)), most.contains("fn") == (solo == .function) { return .solo(solo) }
        return .unusable(most)
    }
}

/// 兩顆快捷鍵：平常的，和說完翻成外語再打的（§2）。rawValue 是 Carbon 的編號（2 是 Esc）
enum DictationKey: UInt32, CaseIterable { case main = 1, translate = 3 }

/// 語音輸入的全域快捷鍵：按下、放開都要（按住說話），所以自己裝一個 Carbon 事件處理，簽名 'SUIK'，
/// 跟拾音的 GlobalHotKey（'SHYI'）分開。聽的時候另外暫時註冊 Esc 取消。用 Carbon，不需要輔助使用權限；
/// 單獨的右 ⌥、右 ⌘、fn Carbon 認不得，交給 ModifierKeyMonitor（要輔助使用權限）。
@MainActor
final class DictationHotKey {
    static let shared = DictationHotKey()
    static let signature: OSType = 0x5355_494B   // 'SUIK'
    private static let escapeID: UInt32 = 2

    var onDown: ((DictationKey) -> Void)?
    var onUp: ((DictationKey) -> Void)?
    var onEscape: (() -> Void)?

    private struct Slot {
        var shortcut: DictationShortcut
        /// 最近一次註冊的結果；被其他 app 佔用時不是 noErr
        var status: OSStatus = noErr
        var ref: EventHotKeyRef?
        var monitor: ModifierKeyMonitor?
    }
    private var slots: [DictationKey: Slot] = [:]
    private var escapeRef: EventHotKeyRef?
    private var handler: EventHandlerRef?

    /// 單獨的修飾鍵還沒有輔助使用權限時是 false，允許後自動變 true
    func isRegistered(_ key: DictationKey = .main) -> Bool { slots[key]?.ref != nil || slots[key]?.monitor?.isActive == true }
    func current(_ key: DictationKey = .main) -> DictationShortcut? { slots[key]?.shortcut }
    func status(_ key: DictationKey = .main) -> OSStatus { slots[key]?.status ?? noErr }

    #if DEBUG
    /// 驗證用（dictatekeys 指令）：只記下收到的按下、放開，不開麥克風；nil 是照常
    var debugEvents: [String]?
    #endif

    private func handleModifier(_ action: ModifierTrigger.Action, _ key: DictationKey) {
        #if DEBUG
        if debugEvents != nil { debugEvents?.append(key == .main ? "\(action)" : "translate \(action)"); return }
        #endif
        switch action {
        case .down: onDown?(key)
        case .up: onUp?(key)
        case .chord: onEscape?()   // 其實是在按一般的組合鍵，或按了 Esc：什麼都不打
        }
    }

    /// 登記一顆（nil 是放掉）；原本登記的先放掉
    func register(_ shortcut: DictationShortcut?, for key: DictationKey = .main) {
        if let old = slots.removeValue(forKey: key) {
            if let ref = old.ref { UnregisterEventHotKey(ref) }
            old.monitor?.stop()
        }
        guard let shortcut else { return }
        var slot = Slot(shortcut: shortcut)
        if let solo = shortcut.solo {
            slot.monitor = ModifierKeyMonitor(key: solo) { [weak self] in self?.handleModifier($0, key) }
        } else {
            installHandler()
            var ref: EventHotKeyRef?
            slot.status = RegisterEventHotKey(shortcut.keyCode, shortcut.modifiers, EventHotKeyID(signature: Self.signature, id: key.rawValue),
                                              GetApplicationEventTarget(), OptionBits(kEventHotKeyExclusive), &ref)
            if slot.status == noErr { slot.ref = ref } else { log.error("dictation hot key registration failed: \(slot.status)") }
        }
        slots[key] = slot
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
                } else if let key = DictationKey(rawValue: id) {
                    if pressed { keys.onDown?(key) } else { keys.onUp?(key) }
                }
            }
            return noErr
        }, 2, &specs, nil, &handler)
    }
}

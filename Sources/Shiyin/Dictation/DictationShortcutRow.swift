import AppKit
import SwiftUI

/// 錄快捷鍵的一列（設定 → 語音輸入）：平常的、翻譯用的共用。
/// 按不出來的按法（單獨一個鍵、只按修飾鍵、被系統或別的 App 先收走、跟另一顆一樣）都要說明，不能沒反應
struct DictationShortcutRow: View {
    let key: DictationKey
    let title: String
    let note: String
    @Binding var stored: String
    /// 有預設值的才有「恢復預設」
    var defaultStored: String?
    /// 正在錄哪一顆：兩列共用，同時只錄一顆
    @Binding var recording: DictationKey?
    let trusted: Bool

    @AppStorage(DictationSettings.enabledKey) private var enabled = false
    /// 另一顆改了，「跟平常的一樣」的提醒才會跟著更新
    @AppStorage(DictationSettings.hotKeyKey) private var mainStored = DictationShortcut.default.stored
    @State private var monitor: Any?
    /// 按著的修飾鍵（按鈕上即時顯示「⌃⌥…」）
    @State private var held = HeldModifiers()
    @State private var hint: String?
    @State private var failed = false
    /// 快捷鍵是 fn 時，macOS 按 fn 也會做事（切換輸入法、表情符號…）
    @State private var systemUsesFn = false

    private var isRecording: Bool { recording == key }
    private var shortcut: DictationShortcut? {
        stored.isEmpty ? nil : DictationShortcut(stored: stored) ?? defaultStored.flatMap(DictationShortcut.init(stored:))
    }
    /// 翻譯用的跟平常的一樣：不會有作用（登記時也跳過，DictationSettings.translateShortcut）
    private var isDuplicate: Bool {
        guard key == .translate, let shortcut, !mainStored.isEmpty else { return false }
        return shortcut.sameKeys(as: DictationShortcut(stored: mainStored) ?? .default)
    }

    var body: some View {
        LabeledContent(title) {
            HStack(spacing: 8) {
                Button(isRecording ? (held.now.isEmpty ? MeetingLanguage.ui(zh: "請按下新的快捷鍵…", en: "Press the new shortcut…") : held.now + "…")
                                   : (shortcut?.display ?? MeetingLanguage.ui(zh: "未設定", en: "Not set"))) {
                    if isRecording { recording = nil } else { recording = key }
                }
                .font(.system(.body, design: .rounded).weight(.medium))
                .frame(minWidth: 120)
                if shortcut != nil, !isRecording {
                    Button(MeetingLanguage.ui(zh: "清除", en: "Clear")) { stored = ""; refresh() }
                        .buttonStyle(.link)
                }
                if let defaultStored, stored != defaultStored, !isRecording {
                    Button(MeetingLanguage.ui(zh: "恢復預設", en: "Reset")) { stored = defaultStored; refresh() }
                        .buttonStyle(.link)
                }
            }
        }
        .onAppear { refresh() }
        .onDisappear { if isRecording { recording = nil; end() } }
        .onChange(of: enabled) { _, _ in refresh() }
        .onChange(of: recording) { old, new in
            if new == key { begin() } else if old == key { end() }
        }
        // 錄到一半切去別的 App：要停下來，不然原本的快捷鍵一直是放掉的，按了沒反應
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in
            if isRecording { recording = nil }
        }
        // 去系統設定改完回來，提醒要自己消失
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in checkFn() }
        .onChange(of: stored) { _, _ in checkFn() }
        Text(note).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        if isRecording {
            Text(hint ?? MeetingLanguage.ui(zh: "只按 fn、右邊的 ⌥ 或 ⌘，或按住 ⌃、⌥、⌘ 再加一個鍵，例如 ⌥D。按 Esc 取消。",
                                            en: "Press fn, the right ⌥ or the right ⌘ alone, or hold ⌃, ⌥ or ⌘ and press another key, for example ⌥D. Press Esc to cancel."))
                .font(.caption).foregroundStyle(hint == nil ? AnyShapeStyle(.secondary) : AnyShapeStyle(SuikouPalette.ember))
                .fixedSize(horizontal: false, vertical: true)
        } else if isDuplicate {
            Text(MeetingLanguage.ui(zh: "跟平常的快捷鍵一樣，所以沒有作用，換一顆試試。", en: "This is the same as your regular shortcut, so it does nothing. Choose a different one."))
                .font(.caption).foregroundStyle(SuikouPalette.ember)
        } else if let solo = shortcut?.solo, !trusted {
            Text(MeetingLanguage.ui(zh: "只按 \(solo.display) 要先允許「輔助使用」才有作用，按這頁最下面的「允許」。",
                                    en: "Using \(solo.display) alone needs Accessibility access. Click Allow at the bottom of this page."))
                .font(.caption).foregroundStyle(SuikouPalette.ember).fixedSize(horizontal: false, vertical: true)
        } else if systemUsesFn {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(MeetingLanguage.ui(zh: "按 fn 時 macOS 可能也會切換輸入法或跳出表情符號。到「系統設定 → 鍵盤」，把「按下 🌐 鍵來」改成「不執行任何動作」。",
                                        en: "macOS may also switch the input source or show emoji when you press fn. In System Settings → Keyboard, set “Press 🌐 key to” to “Do Nothing”."))
                    .foregroundStyle(SuikouPalette.ember).fixedSize(horizontal: false, vertical: true)
                Button(MeetingLanguage.ui(zh: "打開鍵盤設定", en: "Open Keyboard Settings")) { NSWorkspace.shared.open(FnKeySystemAction.settingsURL) }
                    .buttonStyle(.link)
            }
            .font(.caption)
        }
        if failed {
            Text(MeetingLanguage.ui(zh: "這組快捷鍵沒辦法註冊，可能已經被其他 App 使用，換一組試試。",
                                    en: "This shortcut couldn't be registered. Another app may be using it; try a different one."))
                .font(.caption).foregroundStyle(SuikouPalette.ember)
        }
    }

    /// 開始錄：兩顆都先放掉（不然按下去會直接開始聽），按 Esc 取消
    private func begin() {
        hint = nil
        held = HeldModifiers()
        for key in DictationKey.allCases { DictationHotKey.shared.register(nil, for: key) }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .flagsChanged]) { event in
            if event.type == .flagsChanged {
                switch held.change(to: DictationShortcut.heldLabel(event.modifierFlags), keyCode: UInt32(event.keyCode)) {
                case .solo(let solo): save(DictationShortcut(solo: solo))
                case .unusable(let label): hint = DictationShortcut.modifierOnlyHint(label)
                case nil: break
                }
                return event
            }
            if event.keyCode == 53 {   // Esc
                recording = nil
                return nil
            }
            held.key()
            if let shortcut = DictationShortcut.from(event) { save(shortcut) } else { hint = DictationShortcut.needsModifierHint(event) }
            return nil
        }
    }

    /// 跟另一顆一樣就不收，說明後繼續錄
    private func save(_ new: DictationShortcut) {
        if let other = key == .main ? DictationSettings.translateShortcut : DictationSettings.shortcut, new.sameKeys(as: other) {
            hint = key == .main ? MeetingLanguage.ui(zh: "「\(new.display)」已經是翻譯的快捷鍵，換一顆。", en: "\(new.display) is already the translation shortcut. Choose a different one.")
                                : MeetingLanguage.ui(zh: "「\(new.display)」已經是平常的快捷鍵，換一顆。", en: "\(new.display) is already your regular shortcut. Choose a different one.")
            return
        }
        stored = new.stored
        recording = nil
    }

    private func end() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        hint = nil
        held = HeldModifiers()
        // 換去錄另一顆：那一列會自己放掉、錄完再登記
        guard recording == nil else { return }
        DictationController.shared.applySettings()
        refresh()
    }

    private func checkFn() { systemUsesFn = shortcut?.solo == .function && FnKeySystemAction.isOn }

    private func refresh() {
        checkFn()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
            // 單獨的修飾鍵沒登記到只會是缺輔助使用權限，另外說明
            let current = key == .main ? DictationSettings.shortcut : DictationSettings.translateShortcut
            failed = DictationSettings.enabled && recording == nil && current != nil && current?.solo == nil
                && !DictationHotKey.shared.isRegistered(key)
        }
    }
}

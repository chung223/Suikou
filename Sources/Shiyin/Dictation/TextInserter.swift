import AppKit
import ApplicationServices
import Carbon.HIToolbox

/// 把語音輸入的結果打進前景 App 的游標處（docs/dictation.md §6）：
/// 記下剪貼簿 → 放入結果 → 模擬 ⌘V → 0.5 秒後還原剪貼簿。模擬按鍵要「輔助使用」權限，沒有就只留在剪貼簿。
@MainActor
enum TextInserter {
    enum Outcome { case pasted, copiedOnly }

    static var isTrusted: Bool { AXIsProcessTrusted() }

    /// 跳系統的「允許輔助使用」詢問（第一次），並打開系統設定的那一頁
    static func requestTrust() {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    static func insert(_ text: String) async -> Outcome {
        let board = NSPasteboard.general
        let saved = snapshot(board)
        board.clearContents()
        board.setString(text, forType: .string)
        // 剪貼簿管理工具（例如貼貼）看到這個標記就不收：這是暫時借用，不是使用者複製的
        board.setData(Data(), forType: NSPasteboard.PasteboardType("org.nspasteboard.TransientType"))
        guard isTrusted else { return .copiedOnly }
        let ours = board.changeCount
        postPaste()
        try? await Task.sleep(for: .milliseconds(500))
        // 這 0.5 秒裡使用者自己又複製了別的，就不要蓋掉
        if board.changeCount == ours { restore(saved, to: board) }
        return .pasted
    }

    /// 前景 App 目前選取的文字（選一段字、用說的改，§5）。用輔助使用讀，不碰剪貼簿；
    /// 沒權限、讀不到（有些 App 不提供）或沒選字都是 nil，這時照一般語音輸入
    static func selectedText() -> String? {
        guard isTrusted else { return nil }
        let system = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(system, 0.3)
        var focused: CFTypeRef?
        guard AXUIElementCopyAttributeValue(system, kAXFocusedUIElementAttribute as CFString, &focused) == .success,
              let element = focused, CFGetTypeID(element) == AXUIElementGetTypeID() else { return nil }
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element as! AXUIElement, kAXSelectedTextAttribute as CFString, &value) == .success,
              let text = value as? String, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return text
    }

    /// 只放進剪貼簿（「複製上一次語音輸入」）
    static func copy(_ text: String) {
        let board = NSPasteboard.general
        board.clearContents()
        board.setString(text, forType: .string)
    }

    private static func postPaste() {
        let source = CGEventSource(stateID: .combinedSessionState)
        let key = CGKeyCode(kVK_ANSI_V)
        guard let down = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: false) else { return }
        // 只帶 ⌘：使用者可能還按著快捷鍵的 ⌃⌥，不能變成 ⌃⌥⌘V
        down.flags = .maskCommand
        up.flags = .maskCommand
        down.post(tap: .cghidEventTap)
        up.post(tap: .cghidEventTap)
    }

    private static func snapshot(_ board: NSPasteboard) -> [[NSPasteboard.PasteboardType: Data]] {
        (board.pasteboardItems ?? []).map { item in
            var data: [NSPasteboard.PasteboardType: Data] = [:]
            for type in item.types { if let value = item.data(forType: type) { data[type] = value } }
            return data
        }
    }

    private static func restore(_ saved: [[NSPasteboard.PasteboardType: Data]], to board: NSPasteboard) {
        board.clearContents()
        guard !saved.isEmpty else { return }
        let items = saved.map { entry -> NSPasteboardItem in
            let item = NSPasteboardItem()
            for (type, value) in entry { item.setData(value, forType: type) }
            return item
        }
        board.writeObjects(items)
    }
}

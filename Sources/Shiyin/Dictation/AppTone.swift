import AppKit

/// 看要打進哪個 App 調潤飾的語氣（docs/dictation.md §5）：聊天口語、郵件正式、文件書面、寫程式保持原樣。
/// 認不出來的（瀏覽器、其他 App）不加規則，照一般潤飾。只影響 AI 潤飾，沒開潤飾時不作用。
enum AppTone {
    enum Kind: String { case chat, mail, document, code }

    struct Target: Equatable {
        let bundleID: String
        let name: String
    }

    /// 按下快捷鍵那一刻的前景 App（膠囊不會搶前景，所以就是要打字的那個）
    @MainActor static func frontmost() -> Target? {
        guard let app = NSWorkspace.shared.frontmostApplication, let id = app.bundleIdentifier,
              id != Bundle.main.bundleIdentifier else { return nil }
        return Target(bundleID: id, name: app.localizedName ?? id)
    }

    static let kinds: [String: Kind] = [
        // 聊天
        "jp.naver.line.mac": .chat, "com.apple.MobileSMS": .chat, "com.tinyspeck.slackmacgap": .chat,
        "com.hnc.Discord": .chat, "ru.keepcoder.Telegram": .chat, "org.telegram.desktop": .chat,
        "net.whatsapp.WhatsApp": .chat, "desktop.WhatsApp": .chat, "com.tencent.xinWeChat": .chat,
        "com.facebook.archon": .chat, "com.microsoft.teams2": .chat, "com.microsoft.teams": .chat,
        // 郵件
        "com.apple.mail": .mail, "com.microsoft.Outlook": .mail, "com.readdle.smartemail-Mac": .mail,
        "com.superhuman.electron": .mail, "it.bloop.airmail2": .mail, "com.mimestream.Mimestream": .mail,
        // 文件
        "com.apple.iWork.Pages": .document, "com.microsoft.Word": .document, "notion.id": .document,
        "com.apple.iWork.Keynote": .document, "com.microsoft.Powerpoint": .document, "md.obsidian": .document,
        // 程式、終端機
        "com.apple.Terminal": .code, "com.googlecode.iterm2": .code, "dev.warp.Warp-Stable": .code,
        "com.mitchellh.ghostty": .code, "com.microsoft.VSCode": .code, "com.apple.dt.Xcode": .code,
        "com.todesktop.230313mzl4w4u92": .code, "dev.zed.Zed": .code, "com.sublimetext.4": .code,
    ]

    static func kind(of bundleID: String) -> Kind? { kinds[bundleID] }

    /// 加在潤飾提示詞「只輸出整理後的文字。」前面的一條規則；認不出來就 nil
    static func rule(for target: Target) -> String? {
        guard let kind = kind(of: target.bundleID) else { return nil }
        let name = target.name
        switch kind {   // l10n-skip（提示詞給 AI 看，不翻譯）
        case .chat: return "8. 這段要打在聊天 App（\(name)）：保持口語、簡短，像傳訊息；句尾可以不加句號，不要改得正式。"
        case .mail: return "8. 這段要打在電子郵件（\(name)）：語氣正式有禮、句子完整，但不要自己加稱呼、問候或結尾敬語。"
        case .document: return "8. 這段要打在文件（\(name)）：用書面語、句子完整通順。"
        case .code: return "8. 這段要打在程式或終端機（\(name)）：技術用語、英文、指令保持原樣，不要加句尾句號，不要加全形標點在英文周圍。"
        }
    }
}

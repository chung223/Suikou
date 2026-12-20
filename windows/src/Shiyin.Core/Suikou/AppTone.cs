namespace Shiyin.Suikou;

/// <summary>
/// 看要打進哪個程式調潤飾的語氣（docs/dictation.md §5，同 Mac 的 Sources/Shiyin/Dictation/AppTone.swift）：
/// 聊天口語、郵件正式、文件書面、寫程式保持原樣。認不出來的（瀏覽器、其他程式）不加規則，照一般潤飾。只影響 AI 潤飾。
/// Mac 用 bundle id 認，Windows 用執行檔名稱（小寫、不含 .exe）；規則的文字兩邊一字不差
/// </summary>
public static class AppTone
{
    public enum Kind { Chat, Mail, Document, Code }

    /// <summary>按下快捷鍵那一刻的前景程式：執行檔名稱（小寫、不含 .exe）、顯示的名稱（檔案描述，例如 Microsoft Word）</summary>
    public sealed record Target(string Exe, string Name);

    public static readonly IReadOnlyDictionary<string, Kind> Kinds = new Dictionary<string, Kind>(StringComparer.OrdinalIgnoreCase)
    {
        // 聊天（手機連結＝簡訊，同 Mac 的「訊息」）
        ["line"] = Kind.Chat, ["slack"] = Kind.Chat, ["discord"] = Kind.Chat, ["telegram"] = Kind.Chat,
        ["whatsapp"] = Kind.Chat, ["whatsapp.root"] = Kind.Chat, ["wechat"] = Kind.Chat, ["weixin"] = Kind.Chat,
        ["messenger"] = Kind.Chat, ["ms-teams"] = Kind.Chat, ["teams"] = Kind.Chat, ["phoneexperiencehost"] = Kind.Chat,
        // 郵件（olk＝新版 Outlook、hxoutlook＝Windows 的「郵件」）
        ["outlook"] = Kind.Mail, ["olk"] = Kind.Mail, ["hxoutlook"] = Kind.Mail, ["thunderbird"] = Kind.Mail,
        ["mailbird"] = Kind.Mail, ["mailclient"] = Kind.Mail, ["superhuman"] = Kind.Mail,
        // 文件
        ["winword"] = Kind.Document, ["powerpnt"] = Kind.Document, ["onenote"] = Kind.Document, ["notion"] = Kind.Document,
        ["obsidian"] = Kind.Document, ["wps"] = Kind.Document, ["wpp"] = Kind.Document,
        // 程式、終端機
        ["windowsterminal"] = Kind.Code, ["openconsole"] = Kind.Code, ["conhost"] = Kind.Code, ["cmd"] = Kind.Code,
        ["powershell"] = Kind.Code, ["pwsh"] = Kind.Code, ["wezterm-gui"] = Kind.Code, ["alacritty"] = Kind.Code,
        ["warp"] = Kind.Code, ["code"] = Kind.Code, ["code - insiders"] = Kind.Code, ["cursor"] = Kind.Code,
        ["windsurf"] = Kind.Code, ["devenv"] = Kind.Code, ["zed"] = Kind.Code, ["sublime_text"] = Kind.Code,
        ["notepad++"] = Kind.Code, ["rider64"] = Kind.Code, ["idea64"] = Kind.Code, ["pycharm64"] = Kind.Code,
        ["webstorm64"] = Kind.Code, ["studio64"] = Kind.Code,
    };

    public static Kind? KindOf(string exe) => Kinds.TryGetValue(exe, out var kind) ? kind : null;

    /// <summary>加在潤飾提示詞「只輸出整理後的文字。」前面的一條規則；認不出來就 null（文字同 Mac）</summary>
    public static string? Rule(Target target) => KindOf(target.Exe) switch   // l10n-skip（提示詞給 AI 看，不翻譯）
    {
        Kind.Chat => $"8. 這段要打在聊天 App（{target.Name}）：保持口語、簡短，像傳訊息；句尾可以不加句號，不要改得正式。",   // l10n-skip
        Kind.Mail => $"8. 這段要打在電子郵件（{target.Name}）：語氣正式有禮、句子完整，但不要自己加稱呼、問候或結尾敬語。",   // l10n-skip
        Kind.Document => $"8. 這段要打在文件（{target.Name}）：用書面語、句子完整通順。",   // l10n-skip
        Kind.Code => $"8. 這段要打在程式或終端機（{target.Name}）：技術用語、英文、指令保持原樣，不要加句尾句號，不要加全形標點在英文周圍。",   // l10n-skip
        _ => null,
    };
}

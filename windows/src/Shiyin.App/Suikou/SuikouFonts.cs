using Shiyin.Localization;
using Shiyin.Model;

namespace Shiyin.Suikou;

/// <summary>
/// 隨口的標題字體 jf open 粉圓（docs/dictation.md §12，同 Mac 的 Font.songti）：繁中、英文介面的標題用 App 自帶的字體檔；
/// 簡中介面、簡體的會議內容、日文韓文、沒帶到字體檔時照上游的（粉圓沒有那些字，混著補字會很醜）
/// </summary>
public static class SuikouFonts
{
    const string File = "Assets/Suikou/jf-openhuninn-2.1.ttf", Family = "jf-openhuninn-2.1";
    static readonly bool Bundled = System.IO.File.Exists(Path.Combine(AppContext.BaseDirectory, File));

    /// <summary>標題的字型；null 是照上游的</summary>
    public static string? Title(MeetingLanguage language)
    {
        var original = language.Profile.Fonts.TitleWindows;
        // 原本就用新細明體的語言（中文、英文…）才換
        if (!Brand.IsSuikou || !Bundled || L.Simplified || !original.StartsWith("PMingLiU", StringComparison.Ordinal)
            || Shiyin.App.Ui.ContentLanguage(language) == "zh-CN") return null;  // l10n-skip
        return $"ms-appx:///{File}#{Family}, {original}";
    }
}

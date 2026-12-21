using Shiyin.Model;
using Shiyin.Services;

namespace Shiyin.Suikou;

/// <summary>第一次打開先問「想拿隨口做什麼？」（docs/dictation.md §12，文字同 Mac 的 SuikouShell.swift）；之後在設定裡隨時能改</summary>
public sealed record SuikouPurpose(string Id, string TitleZh, string TitleEn, string DetailZh, string DetailEn, string Glyph)
{
    public const string SettingKey = "suikouPurpose";

    public static readonly SuikouPurpose[] All =
    [
        new("type", "打字", "Typing", "在任何 App 按快捷鍵說話，字直接打在游標的位置。",
            "Press a shortcut in any app and speak; the words are typed where your cursor is.", "\uE765"),
        new("meet", "開會", "Meetings", "錄下會議，轉成逐字稿，整理成摘要、決議和待辦。",
            "Record meetings, get transcripts, and turn them into summaries, decisions and to-dos.", "\uE9D9"),
        new("both", "兩個都要", "Both", "語音輸入和會議紀錄都打開。", "Turn on both dictation and meeting notes.", "\uF0E2"),
    ];

    public static string PageTitle => MeetingLanguages.Ui("想拿隨口做什麼？", "What will you use Suikou for?");
    public static string PageDetail => MeetingLanguages.Ui("先選一個，之後在設定裡隨時能改。", "Pick one. You can change it any time in Settings.");
    public string Title => MeetingLanguages.Ui(TitleZh, TitleEn);
    public string Detail => MeetingLanguages.Ui(DetailZh, DetailEn);

    /// <summary>選了就套用：要打字就打開語音輸入，只開會就關掉</summary>
    public void Apply(AppSettings settings)
    {
        settings.Set(SettingKey, Id);
        settings.Set(DictationService.EnabledKey, Id != "meet");
    }
}

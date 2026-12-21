using System.Text.RegularExpressions;
using Shiyin.Text;

namespace Shiyin.Suikou;

/// <summary>
/// 台灣版辨識模型的規則（docs/dictation.md §4，同 Mac 的 Dictation/TaiwanASR.swift）：使用者自己微調的 SenseVoice Small（tw-asr），
/// 放開快捷鍵後把整段錄音送進去辨識，再把原版模型的標點搬過來（PunctuationTransfer）。只用在語音輸入。
/// 模型只用「不加標點」模式；輸出是簡體、數字寫成中文、英文前後有空白，這裡整理成要打出去的字
/// </summary>
public static partial class TaiwanAsr
{
    public const int SampleRate = 16000;
    /// <summary>太短不送（0.3 秒以下多半是誤觸）</summary>
    public const double MinSeconds = 0.3;
    /// <summary>一次最多送多長（同 Mac）；更長的照用原版辨識</summary>
    public const double MaxSeconds = 100.0;

    public static bool Accepts(int samples) => samples / (double)SampleRate is >= MinSeconds and <= MaxSeconds;

    [GeneratedRegex(@"<\|[^|]*\|>")]
    private static partial Regex Tag();
    /// <summary>兩個漢字中間的空白（.NET 沒有 \p{Han}，列出字的範圍；含々、〇）</summary>
    [GeneratedRegex(@"(?<=[\u3005\u3007\u3400-\u4DBF\u4E00-\u9FFF\uF900-\uFAFF]) +(?=[\u3005\u3007\u3400-\u4DBF\u4E00-\u9FFF\uF900-\uFAFF])")]
    private static partial Regex HanGap();
    [GeneratedRegex(" {2,}")]
    private static partial Regex Spaces();

    /// <summary>
    /// 去掉 &lt;|zh|&gt; 這類標記 → 台灣繁體 → 中文數字轉阿拉伯數字（日期、時間、金額、號碼；「一下」「三個人」不動）
    /// → 中文字之間的空白拿掉、多個空白併成一個 → 「里」換成「裡」
    /// </summary>
    public static string Clean(string raw)
    {
        var text = ZhNumberITN.Apply(ChineseScript.ToTaiwan(Tag().Replace(raw, "")));
        text = Spaces().Replace(HanGap().Replace(text, ""), " ");
        return FixLi(text.Trim());
    }

    /// <summary>
    /// 簡體「里」轉繁體時字表不會變成「裡」（只有整個詞在詞表才會），口語「這里、心里、頻道里」很常見。
    /// 除了真的用「里」的詞（公里、里長、鄰里、萬里…）都換成「裡」。清單同 Mac 的 liKeep（測試直接比）
    /// </summary>
    public static readonly string[] LiKeep =
    [
        "公里", "英里", "海里", "華里", "千里", "萬里", "百里", "鄰里", "鄉里", "故里", "里長", "里民",
        "里程", "里約", "里斯本", "里拉", "里昂", "里歐", "里加", "馬里", "阿里",
        "伊里", "里辦公處", "村里", "平方公里",
    ];

    public static string FixLi(string text)
    {
        if (!text.Contains('里')) return text;
        var chars = text.ToCharArray();
        for (var i = 0; i < chars.Length; i++)
        {
            if (chars[i] != '里') continue;
            var kept = LiKeep.Any(word =>
            {
                var start = i - word.IndexOf('里');
                return start >= 0 && start + word.Length <= chars.Length && chars.AsSpan(start, word.Length).SequenceEqual(word);
            });
            if (!kept) chars[i] = '裡';
        }
        return new string(chars);
    }
}

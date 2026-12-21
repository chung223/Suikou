using System.Text;
using System.Text.RegularExpressions;

namespace Shiyin.Suikou;

/// <summary>
/// 語音結果的中文數字 → 阿拉伯數字（保守版，照台灣一般寫法）。照抄 Mac 的 Dictation/ZhNumberITN.swift（它從 Yoin feat/tw-asr-model 9012889 抄來），
/// 規則同 tw-asr 的 scripts/num_itn.py，要一模一樣：要改規則先跟 tw-asr 那邊講，貼貼、Yoin、隨口 Mac、隨口 Windows 一起改
/// （測試直接讀 Mac 的 ZhNumberITNTests.swift 的句子比，SuikouTaiwanTests）。
/// 隨口用在台灣版辨識（docs/dictation.md §4）：轉台灣繁體之後、搬標點之前。
///   轉：兩個字以上的數字（十一、四十五、一千兩百、六十五萬→65萬）、念成一串的號碼（零九一二→0912、三零五→305、二零二六年→2026年）、
///       單一數字接月號日點樓元歲（三月、五號、六點、三樓、五元、八歲）、百分之三十→30%、3點5（不是時間）→3.5。
///   不轉：單獨的「一」（一下、一個、一樣、大一點；但「下午一點」「一點半」轉）、小數量（三個人、兩位）、
///         星期／禮拜／週／第／初／數 後面的數字、兩個字的約數（一兩個）、萬一、千萬、十分（很）、十幾、量詞「塊」。
/// </summary>
public static class ZhNumberITN
{
    static readonly Dictionary<char, int> Digit = new()
    {
        ['零'] = 0, ['〇'] = 0, ['一'] = 1, ['二'] = 2, ['兩'] = 2, ['两'] = 2, ['三'] = 3, ['四'] = 4,
        ['五'] = 5, ['六'] = 6, ['七'] = 7, ['八'] = 8, ['九'] = 9,
    };
    static readonly Dictionary<char, long> Small = new() { ['十'] = 10, ['百'] = 100, ['千'] = 1000 };
    static readonly Dictionary<char, long> Big = new() { ['萬'] = 10_000, ['万'] = 10_000, ['億'] = 100_000_000, ['亿'] = 100_000_000 };
    const string UnitAfter = "月號号日點点樓楼元歲岁";
    const string UnitAfterOne = "月號号日樓楼元歲岁";
    static readonly string[] TimeBefore = ["早上", "上午", "中午", "下午", "晚上", "凌晨", "傍晚", "半夜"];
    static readonly string[] NoBefore = ["星期", "禮拜", "礼拜", "週", "周", "第", "初", "萬", "万", "統", "统", "數", "数"];

    static bool IsNum(char c) => Digit.ContainsKey(c) || Small.ContainsKey(c) || Big.ContainsKey(c);

    /// <summary>有十百千萬的念法 → 整數；看不懂或太大回 null。口語省略（三萬五＝35000、一千二＝1200）也算</summary>
    public static long? Value(string s)
    {
        long total = 0, sec = 0;
        long? cur = null, lastUnit = null;
        foreach (var ch in s)
        {
            if ((ch == '零' || ch == '〇') && cur is null && (sec != 0 || total != 0))
            {
                lastUnit = null;
                continue;
            }
            if (Digit.TryGetValue(ch, out var d))
            {
                if (cur is not null) return null;
                cur = d;
            }
            else if (Small.TryGetValue(ch, out var u))
            {
                if (ch == '十' && cur is null) cur = 1;
                if (cur is not { } c) return null;
                sec += c * u;
                cur = null;
                lastUnit = u;
            }
            else if (Big.TryGetValue(ch, out var b))
            {
                if (cur is { } c) sec += c;
                if (sec == 0) return null;
                try
                {
                    total = checked(total + checked(sec * b));
                }
                catch (OverflowException) { return null; }
                sec = 0;
                cur = null;
                lastUnit = b;
            }
        }
        if (cur is { } last)
        {
            if (lastUnit is { } unit && unit >= 100) sec += last * (unit / 10);
            else sec += last;
        }
        return total + sec;
    }

    static string Fmt(long v, string s)
    {
        if (v >= 10_000 && v % 10_000 == 0 && v < 100_000_000 && (s.Contains('萬') || s.Contains('万'))) return $"{v / 10_000}萬";
        if (v >= 100_000_000 && v % 100_000_000 == 0) return $"{v / 100_000_000}億";
        return v.ToString(System.Globalization.CultureInfo.InvariantCulture);
    }

    enum Kind { Keep, Replace, Percent }

    static string Str(string t, int a, int b)
    {
        int lo = Math.Max(0, a), hi = Math.Min(t.Length, b);
        return lo < hi ? t[lo..hi] : "";
    }

    /// <summary>Python 的「在不在這組字裡」：空字串（句尾）也算在裡面</summary>
    static bool PyIn(string c, string set) => c.Length == 0 || set.Contains(c, StringComparison.Ordinal);

    static (Kind Kind, string Text) Conv(string t, int a, int b)
    {
        var s = t[a..b];
        var before = Str(t, a - 2, a);
        var nxt = Str(t, b, b + 1);
        if (Str(t, a - 3, a) == "百分之" && !"百千萬万".Contains(s[0]))
        {
            long? v = null;
            if (s.Any(c => "十百千".Contains(c))) v = Value(s);
            else if (s.All(Digit.ContainsKey) && long.TryParse(string.Concat(s.Select(c => Digit[c])), out var n)) v = n;
            if (v is { } percent) return (Kind.Percent, $"{percent}%");
        }
        if ("百千萬万億亿".Contains(s[0]) || s is "萬一" or "万一" or "千萬" or "千万") return (Kind.Keep, "");
        if (NoBefore.Any(x => before.EndsWith(x, StringComparison.Ordinal))) return (Kind.Keep, "");
        if (s == "十" && nxt == "分" && !(before.EndsWith('點') || before.EndsWith('点'))) return (Kind.Keep, "");
        if (s == "十" && PyIn(nxt, "幾几")) return (Kind.Keep, "");
        if (s.Any(c => "十百千萬万億亿".Contains(c)))
            return Value(s) is { } v ? (Kind.Replace, Fmt(v, s)) : (Kind.Keep, "");
        var hasZero = s.Contains('零') || s.Contains('〇');
        if (s.Length >= 3 || (hasZero && s.Length >= 2))
            return (Kind.Replace, string.Concat(s.Select(c => Digit.TryGetValue(c, out var d) ? d : 0)));
        if (s.Length == 2) return (Kind.Keep, "");
        var ch = s[0];
        if (ch == '一')
        {
            if (PyIn(nxt, "點点"))
            {
                var nn = Str(t, b + 1, b + 2);
                var prev3 = Str(t, a - 3, a);
                if (TimeBefore.Any(x => prev3.EndsWith(x, StringComparison.Ordinal)) || (nn.Length > 0 && (nn == "半" || IsNum(nn[0]))))
                    return (Kind.Replace, "1");
                return (Kind.Keep, "");
            }
            if (nxt.Length > 0 && UnitAfterOne.Contains(nxt[0])) return (Kind.Replace, "1");
            return (Kind.Keep, "");
        }
        if (!Digit.TryGetValue(ch, out var digit)) return (Kind.Keep, "");
        if (nxt.Length > 0 && UnitAfter.Contains(nxt[0])) return (Kind.Replace, digit.ToString(System.Globalization.CultureInfo.InvariantCulture));
        if (nxt == "分" && Str(t, a - 1, a) is "點" or "点") return (Kind.Replace, digit.ToString(System.Globalization.CultureInfo.InvariantCulture));
        return (Kind.Keep, "");
    }

    static readonly Regex Decimal = new("([0-9])[點点]([0-9])(?![0-9分])", RegexOptions.CultureInvariant);
    static readonly Regex TimeMinute = new("([0-9])[點点]([0-9]+)分", RegexOptions.CultureInvariant);

    public static string Apply(string text)
    {
        var output = new StringBuilder();
        int last = 0, i = 0;
        while (i < text.Length)
        {
            if (!IsNum(text[i]))
            {
                i++;
                continue;
            }
            var j = i;
            while (j < text.Length && IsNum(text[j])) j++;
            var (kind, replacement) = Conv(text, i, j);
            switch (kind)
            {
                case Kind.Replace:
                    output.Append(Str(text, last, i)).Append(replacement);
                    last = j;
                    break;
                case Kind.Percent:
                    output.Append(Str(text, last, i - 3)).Append(replacement);
                    last = j;
                    break;
            }
            i = j;
        }
        output.Append(Str(text, last, text.Length));
        var result = Decimal.Replace(output.ToString(), "$1.$2");
        return TimeMinute.Replace(result, "$1點$2分");
    }
}

using System.Globalization;
using System.Text;

namespace Shiyin.Suikou;

/// <summary>
/// 語音輸入照「詞彙」頁修中文專有名詞（docs/dictation.md §5，同 Mac 的 Sources/Shiyin/Dictation/ChineseTermFix.swift）：
/// 辨識器把詞彙表裡的詞聽成同音字時換回來（四件會→四健會、賴偉中→賴韋中、時音→拾音）。比的是讀音，不連網、不用 AI。
/// 一個字的拼音由呼叫端給（Windows 內建的 ICU「Han-Latin」，跟 Mac 的 CFStringTransform 是同一個轉換，Platform 的 HanReading）。
/// 規則定得很緊（寧可不修，不要改錯）：
///   ・只看全是漢字、2～10 個字的詞
///   ・兩個字的詞：聲調也要一樣；三個字以上：不管聲調（辨識器常選錯聲調的字）
///   ・至少要有一個字本來就對（全部不同的不換：事件≠四健）
///   ・那段字本身已經是詞彙表裡的詞就不動；長的詞先比
/// </summary>
public static class ChineseTermFix
{
    public sealed record Result(string Text, int Replaced);

    sealed record Term(string[] Chars, string?[] Toned, string?[] Plain);

    /// <summary>reading：一個漢字帶聲調的拼音（例如「健」→ jiàn）；讀不到時回 null，這個字就比不上</summary>
    public static Result Apply(string text, IEnumerable<string> terms, Func<string, string?> reading)
    {
        string? Toned(string c) => reading(c)?.ToLowerInvariant();
        string? Plain(string c) => Toned(c) is { } t ? StripDiacritics(t) : null;

        var candidates = terms.Distinct(StringComparer.Ordinal)
            .Select(Characters)
            .Where(chars => chars.Length is >= 2 and <= 10 && chars.All(IsHan))
            .OrderByDescending(chars => chars.Length).ThenBy(chars => string.Concat(chars), StringComparer.Ordinal)
            .Select(chars => new Term(chars, [.. chars.Select(Toned)], [.. chars.Select(Plain)]))
            .ToList();
        var source = Characters(text);
        if (candidates.Count == 0 || !source.Any(IsHan)) return new(text, 0);
        var known = candidates.Select(t => string.Concat(t.Chars)).ToHashSet(StringComparer.Ordinal);

        var toned = source.Select(c => IsHan(c) ? Toned(c) : null).ToArray();
        var plain = source.Select(c => IsHan(c) ? Plain(c) : null).ToArray();
        var hanAt = source.Select(IsHan).ToArray();

        var output = new StringBuilder();
        var replaced = 0;
        var i = 0;
        while (i < source.Length)
        {
            var matched = false;
            if (hanAt[i])
                foreach (var term in candidates)
                {
                    var n = term.Chars.Length;
                    if (i + n > source.Length) continue;
                    var window = source[i..(i + n)];
                    if (window.SequenceEqual(term.Chars) || known.Contains(string.Concat(window))) continue;
                    if (!window.Where((c, k) => c == term.Chars[k]).Any()) continue;
                    var sounds = n == 2 ? toned[i..(i + n)] : plain[i..(i + n)];
                    var want = n == 2 ? term.Toned : term.Plain;
                    if (sounds.Any(s => s is null) || want.Any(s => s is null) || !sounds.SequenceEqual(want)) continue;
                    output.Append(string.Concat(term.Chars));
                    replaced++;
                    i += n;
                    matched = true;
                    break;
                }
            if (matched) continue;
            output.Append(source[i]);
            i++;
        }
        return new(output.ToString(), replaced);
    }

    /// <summary>一個一個「字」（同 Swift 的 Character：組合字元算同一個字）</summary>
    static string[] Characters(string text)
    {
        var list = new List<string>();
        var e = StringInfo.GetTextElementEnumerator(text);
        while (e.MoveNext()) list.Add(e.GetTextElement());
        return [.. list];
    }

    /// <summary>漢字：一個字就是一個碼點，而且有 Unicode 的 Ideographic 屬性（同 Mac 的 isIdeographic）</summary>
    public static bool IsHan(string c)
    {
        var runes = c.EnumerateRunes().GetEnumerator();
        if (!runes.MoveNext()) return false;
        var v = runes.Current.Value;
        if (runes.MoveNext()) return false;
        return v is 0x3006 or 0x3007 or (>= 0x3021 and <= 0x3029) or (>= 0x3038 and <= 0x303A)
            or (>= 0x3400 and <= 0x4DBF) or (>= 0x4E00 and <= 0x9FFF) or (>= 0xF900 and <= 0xFA6D) or (>= 0xFA70 and <= 0xFAD9)
            or (>= 0x20000 and <= 0x2A6DF) or (>= 0x2A700 and <= 0x2EE5D) or (>= 0x2F800 and <= 0x2FA1D) or (>= 0x30000 and <= 0x323AF);
    }

    /// <summary>去掉聲調等附加符號（同 Mac 的 kCFStringTransformStripDiacritics：lǜ → lu）</summary>
    public static string StripDiacritics(string s)
    {
        var b = new StringBuilder(s.Length);
        foreach (var c in s.Normalize(NormalizationForm.FormD))
            if (CharUnicodeInfo.GetUnicodeCategory(c) != UnicodeCategory.NonSpacingMark) b.Append(c);
        return b.ToString().Normalize(NormalizationForm.FormC);
    }
}

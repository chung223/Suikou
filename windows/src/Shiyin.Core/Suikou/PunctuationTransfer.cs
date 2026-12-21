using System.Text;

namespace Shiyin.Suikou;

/// <summary>
/// 把 A 稿的標點搬到 B 稿（docs/dictation.md §4，照抄 Mac 的 Dictation/PunctuationTransfer.swift）：台灣版 SenseVoice 只用「不加標點」模式
/// （加標點時英文詞命中 91%→67%），Windows 上原版 SenseVoice 本來就同時在辨識、會加標點，所以把兩份對齊，
/// 原版在哪個字後面加標點，台灣版就在對應的字後面加。
/// 做法：兩邊都拆成「單位」（一個漢字、一個英文詞或一串數字），用編輯距離對齊（相同或替換都算對上）；
/// A 稿每個標點記在它前面那個單位上，搬到 B 稿對上的那個單位後面。對不上（A 那個字在 B 被刪掉）就往前找最近對上的。
/// A 稿句尾的標點一律放在 B 稿最後。B 稿本來的標點照留，不重複加
/// </summary>
public static class PunctuationTransfer
{
    /// <summary>會搬的標點（全形中文標點與常見半形）</summary>
    const string Marks = "，。？！、；：,.?!;:";

    /// <summary>Key 比對用：漢字本身、英文小寫、數字；End 是這個單位在原文的結尾</summary>
    readonly record struct Unit(string Key, int End);

    public static string Apply(string source, string target)
    {
        var (src, marks) = Units(source);
        var (dst, _) = Units(target);
        if (src.Count == 0 || dst.Count == 0 || marks.Count == 0) return target;

        var mapping = Align(src, dst);
        // 每個 B 稿單位後面要加的標點；同一個位置只放一個（A 稿同一個單位後面連著好幾個時留第一個）
        var insertAfter = new Dictionary<int, char>();
        foreach (var (index, mark) in marks)
        {
            if (index < 0) continue;   // 開頭的標點不搬
            int at;
            if (index == src.Count - 1) at = dst.Count - 1;   // A 稿最後一個單位後的句尾標點：一律放在 B 稿最後
            else
            {
                var i = index;
                while (i >= 0 && mapping[i] < 0) i--;
                if (i < 0) continue;
                at = mapping[i];
            }
            insertAfter.TryAdd(at, mark);
        }

        var output = new StringBuilder();
        var cursor = 0;
        for (var index = 0; index < dst.Count; index++)
        {
            output.Append(target, cursor, dst[index].End - cursor);
            cursor = dst[index].End;
            if (!insertAfter.TryGetValue(index, out var mark)) continue;
            // 加標點前去掉單位後的空白（「merge ，」→「merge，」）
            var skip = cursor;
            while (skip < target.Length && target[skip] == ' ') skip++;
            // B 稿這裡本來就有標點：不加
            if (skip < target.Length && Marks.Contains(target[skip])) continue;
            output.Append(mark);
            cursor = skip;
            // 半形標點後面接英文、數字時留一個空白，接中文不用
            if (skip < target.Length && char.IsAsciiLetterOrDigit(target[skip]) && mark <= 0xFF) output.Append(' ');
        }
        output.Append(target, cursor, target.Length - cursor);
        return output.ToString().Trim();
    }

    /// <summary>拆單位：漢字一字一個；英文字母、數字連在一起算一個（大小寫不分）。標點記在前一個單位的位置（-1＝開頭）</summary>
    static (List<Unit> Units, List<(int After, char Mark)> Marks) Units(string text)
    {
        var units = new List<Unit>();
        var marks = new List<(int, char)>();
        var i = 0;
        while (i < text.Length)
        {
            var c = text[i];
            if (Marks.Contains(c))
            {
                // 夾在兩個數字中間的是數字的一部分（11:50、3.5、1,200），不是句子的標點
                var inNumber = i > 0 && char.IsNumber(text[i - 1]) && i + 1 < text.Length && char.IsNumber(text[i + 1]);
                if (!inNumber) marks.Add((units.Count - 1, c));
                i++;
            }
            else if (char.IsAsciiLetterOrDigit(c))
            {
                var j = i + 1;
                while (j < text.Length && (char.IsAsciiLetterOrDigit(text[j]) || text[j] == '\'')) j++;
                units.Add(new Unit(text[i..j].ToLowerInvariant(), j));
                i = j;
            }
            else if (char.IsWhiteSpace(c)) i++;
            else
            {
                // 罕用字（兩個 char 的）算一個單位，標點才不會插在中間
                var end = i + (char.IsHighSurrogate(c) && i + 1 < text.Length && char.IsLowSurrogate(text[i + 1]) ? 2 : 1);
                units.Add(new Unit(text[i..end], end));
                i = end;
            }
        }
        return (units, marks);
    }

    /// <summary>編輯距離對齊：回傳 A 稿每個單位對到 B 稿的哪個單位（被刪掉是 -1）。相同代價 0、替換 1、增刪 1</summary>
    static int[] Align(List<Unit> a, List<Unit> b)
    {
        int n = a.Count, m = b.Count;
        var cost = new int[n + 1, m + 1];
        for (var x = 0; x <= n; x++) cost[x, 0] = x;
        for (var y = 0; y <= m; y++) cost[0, y] = y;
        int Substitute(int x, int y) => cost[x - 1, y - 1] + (a[x - 1].Key == b[y - 1].Key ? 0 : 1);
        for (var x = 1; x <= n; x++)
            for (var y = 1; y <= m; y++)
                cost[x, y] = Math.Min(Substitute(x, y), Math.Min(cost[x - 1, y], cost[x, y - 1]) + 1);
        var mapping = new int[n];
        Array.Fill(mapping, -1);
        int i = n, j = m;
        while (i > 0 && j > 0)
        {
            if (cost[i, j] == Substitute(i, j))
            {
                mapping[i - 1] = j - 1;
                i--;
                j--;
            }
            else if (cost[i, j] == cost[i - 1, j] + 1) i--;
            else j--;
        }
        return mapping;
    }
}

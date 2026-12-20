using System.Runtime.InteropServices;
using Shiyin.Services;

namespace Shiyin.Suikou;

/// <summary>
/// 一個漢字帶聲調的拼音（照詞彙表修專有名詞用，docs/dictation.md §5）：Windows 內建的 ICU（icu.dll，Windows 10 1903 起）的 Han-Latin，
/// 跟 Mac 的 CFStringTransform（kCFStringTransformMandarinLatin）是同一個轉換，兩邊的讀音一樣（健 → jiàn、韋 → wéi）。
/// 沒有 icu.dll（不是 Windows）或轉不出來時是 null，ChineseTermFix 就不換。哪個執行緒呼叫都行
/// </summary>
public static class HanReading
{
    static readonly Lock Gate = new();
    static readonly Dictionary<string, string?> Cache = [];
    static IntPtr transliterator;
    static bool failed;

    public static string? Of(string han)
    {
        lock (Gate)
        {
            if (Cache.TryGetValue(han, out var hit)) return hit;
            var value = Transliterate(han);
            Cache[han] = value;
            return value;
        }
    }

    static string? Transliterate(string han)
    {
        if (han.Length is 0 or > 8 || failed) return null;
        try
        {
            if (transliterator == IntPtr.Zero)
            {
                var status = 0;
                const string id = "Han-Latin";
                transliterator = utrans_openU(id, id.Length, 0, null, 0, IntPtr.Zero, ref status);
                if (transliterator == IntPtr.Zero || status > 0)
                {
                    failed = true;
                    transliterator = IntPtr.Zero;
                    Log.Error($"icu Han-Latin unavailable: {status}");
                    return null;
                }
            }
            var buffer = new char[64];
            han.CopyTo(0, buffer, 0, han.Length);
            int length = han.Length, limit = han.Length, error = 0;
            utrans_transUChars(transliterator, buffer, ref length, buffer.Length, 0, ref limit, ref error);
            if (error > 0 || length <= 0 || length > buffer.Length) return null;
            var latin = new string(buffer, 0, length).Trim();
            // 轉不出來時 ICU 原樣留著（還是漢字），當成讀不到
            return latin.Length > 0 && latin != han ? latin : null;
        }
        catch (Exception e) when (e is DllNotFoundException or EntryPointNotFoundException or BadImageFormatException)
        {
            failed = true;
            Log.Error($"icu missing: {e.GetType().Name}");
            return null;
        }
    }

    [DllImport("icu.dll", CharSet = CharSet.Unicode)]
    static extern IntPtr utrans_openU(string id, int idLength, int direction, string? rules, int rulesLength, IntPtr parseError, ref int status);

    [DllImport("icu.dll", CharSet = CharSet.Unicode)]
    static extern void utrans_transUChars(IntPtr transliterator, [In, Out] char[] text, ref int textLength, int capacity, int start, ref int limit, ref int status);
}

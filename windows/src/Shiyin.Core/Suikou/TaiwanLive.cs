namespace Shiyin.Suikou;

/// <summary>
/// 開會的即時逐字稿用台灣版辨識模型的規則（docs/dictation.md §4「開會的即時逐字稿」，同 Mac 的 Dictation/TaiwanLive.swift）：
/// 斷句、時間、標點照舊靠原本的即時辨識（Windows 是 SenseVoice）；一句定稿時把那一段聲音送台灣版再聽一次，字換掉、標點搬過來。
/// 還在講的那句仍是原本的字。只用在中文會議、有裝模型的時候；錄完的正式逐字稿不受影響。
/// 模型的載入、放掉在 DictationService.AttachLive
/// </summary>
public static class TaiwanLive
{
    /// <summary>「即時逐字稿用台灣版辨識模型」：沒設過就開（裝了模型的人本來就是要用它）</summary>
    public const string Key = "liveTaiwanModel";

    /// <summary>台灣版的字要不要採用：沒聽到、比原本少四成以上（多半是漏了一段）就留原本的；差兩個字以內不算漏</summary>
    public static bool Accepts(string taiwan, string original)
    {
        int now = Weight(taiwan), old = Weight(original);
        return now > 0 && (now * 10 >= old * 6 || old - now <= 2);
    }

    /// <summary>幾個字：漢字一個算一個，英文詞、一串數字算一個</summary>
    public static int Weight(string text)
    {
        var count = 0;
        var inWord = false;
        foreach (var rune in text.EnumerateRunes())
        {
            var latin = rune.IsAscii && char.IsAsciiLetterOrDigit((char)rune.Value);
            if (latin ? !inWord : ChineseTermFix.IsHan(rune.ToString())) count++;
            inWord = latin;
        }
        return count;
    }
}

/// <summary>
/// 最近的聲音，給一句定稿後再辨識一次用（同 Mac 的 LiveTranscriber.Feeder.takeRecent）。時間都是從開始送聲音算的秒數。
/// 太久沒有定稿（沒人說話）只留最後 110～130 秒。只在即時辨識的執行緒用，不用鎖
/// </summary>
public sealed class LiveClips
{
    const int Rate = 16000, Hop = Rate / 100, Limit = 130 * Rate, Kept = 110 * Rate;
    /// <summary>一句最多接著拿多長（秒）；超過多半是中間有一大段沒人說話</summary>
    const double MaxClip = 30;

    readonly List<float> recent = [];
    /// <summary>recent 的第一個取樣是第幾個</summary>
    long first;

    public void Append(ReadOnlySpan<float> samples)
    {
        recent.AddRange(samples);
        if (recent.Count > Limit) Drop(recent.Count - Kept);
    }

    void Drop(int count)
    {
        recent.RemoveRange(0, count);
        first += count;
    }

    /// <summary>
    /// 拿一句話的聲音（start～end 是聽到這句的時間），拿過的就不留了。從上一句的結尾接著拿，漏聽的開頭才不會一起漏掉；
    /// 結尾切在附近最安靜的地方，不切到字。前面太久沒人說話（超過 MaxClip）就只從這句前半秒開始
    /// </summary>
    public float[] Take(double start, double end)
    {
        var cut = Quietest(end - 0.1, end + 0.4) ?? end;
        var upper = (int)Math.Clamp((long)(cut * Rate) - first, 0, recent.Count);
        var lower = upper > MaxClip * Rate ? (int)Math.Clamp((long)((start - 0.5) * Rate) - first, 0, upper) : 0;
        var clip = recent.GetRange(lower, upper - lower).ToArray();
        Drop(upper);
        return clip;
    }

    /// <summary>from～to 秒之間，0.15 秒平均音量最低的地方（秒）；每 10 毫秒看一次，沒有那段聲音回 null</summary>
    double? Quietest(double from, double to)
    {
        const int half = 7;
        // 還留著的整格（10 毫秒一格，從 0 秒算起）
        long firstFrame = (first + Hop - 1) / Hop, lastFrame = (first + recent.Count) / Hop - 1;
        long low = Math.Max(firstFrame, (long)(from * 100)), high = Math.Min(lastFrame, (long)(to * 100));
        if (high <= low) return null;
        long begin = Math.Max(firstFrame, low - half), stop = Math.Min(lastFrame, high + half);
        var db = new double[stop - begin + 1];
        for (var i = 0; i < db.Length; i++)
        {
            var sum = 0.0;
            var offset = (int)((begin + i) * Hop - first);
            for (var k = 0; k < Hop; k++) sum += recent[offset + k] * (double)recent[offset + k];
            db[i] = 10 * Math.Log10(sum / Hop + 1e-18);
        }
        var best = low;
        var quietest = double.PositiveInfinity;
        for (var frame = low; frame <= high; frame++)
        {
            int a = (int)(Math.Max(begin, frame - half) - begin), b = (int)(Math.Min(stop, frame + half) - begin);
            var average = db.AsSpan(a, b - a + 1).ToArray().Average();
            if (average < quietest) (best, quietest) = (frame, average);
        }
        return (best + 0.5) / 100;
    }
}

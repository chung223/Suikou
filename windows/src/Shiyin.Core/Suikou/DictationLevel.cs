namespace Shiyin.Suikou;

/// <summary>
/// 收音的音量（同 Mac）：每約 1100 個樣本算一次 RMS，換成 0～1（-50 dB → 0、-10 dB → 1）。
/// 整段最大值低於 0.2（約 -42 dBFS）就當沒講話：不辨識、不打字，提示「沒聽到聲音」（辨識器遇到純靜音偶爾會冒出字）
/// </summary>
public sealed class DictationLevel
{
    public const int Window = 1100;
    public const float SilentBelow = 0.2f;

    double sum;
    int count;

    /// <summary>整段的最大值（0～1）</summary>
    public float Peak { get; private set; }
    /// <summary>最近一格的值（0～1），提示框的音量條用</summary>
    public float Current { get; private set; }

    public bool Heard => Peak >= SilentBelow;

    public void Feed(ReadOnlySpan<float> samples)
    {
        foreach (var s in samples)
        {
            sum += s * (double)s;
            if (++count < Window) continue;
            Current = Normalized(Math.Sqrt(sum / count));
            if (Current > Peak) Peak = Current;
            sum = 0;
            count = 0;
        }
    }

    /// <summary>RMS（0～1 的振幅）→ 0～1：-50 dB 以下是 0、-10 dB 以上是 1，中間線性</summary>
    public static float Normalized(double rms)
    {
        if (rms <= 0) return 0;
        var db = 20 * Math.Log10(rms);
        return (float)Math.Clamp((db + 50) / 40, 0, 1);
    }
}

/// <summary>按住說話還是點一下（§2）：按下到放開不到 0.35 秒是點一下（持續聽，再按一下才結束）</summary>
public static class DictationTiming
{
    public static readonly TimeSpan TapThreshold = TimeSpan.FromSeconds(0.35);
    /// <summary>最長 5 分鐘，到了自動結束</summary>
    public static readonly TimeSpan MaxLength = TimeSpan.FromMinutes(5);
    /// <summary>放開後等最後一句辨識完最多 3 秒</summary>
    public static readonly TimeSpan FinalWait = TimeSpan.FromSeconds(3);
    /// <summary>潤飾最多等 6 秒，沒好就打原文</summary>
    public static readonly TimeSpan PolishTimeout = TimeSpan.FromSeconds(6);
    /// <summary>選了字、用說的改：API 金鑰最多等 12 秒（同 Mac 的 DictationEditor），沒好就什麼都不打</summary>
    public static readonly TimeSpan EditTimeout = TimeSpan.FromSeconds(12);
    /// <summary>改寫用命令列工具（agy、Claude Code、Codex）最多等 30 秒：Mac 12-20 實測經整理工具叫 agy 一次 13～18 秒，20 秒會逾時（同 Mac）</summary>
    public static readonly TimeSpan EditCliTimeout = TimeSpan.FromSeconds(30);
    /// <summary>收尾時等按下那一刻讀的選取、前景程式最多 1.5 秒（UI Automation 碰到沒回應的程式會卡）</summary>
    public static readonly TimeSpan ContextWait = TimeSpan.FromSeconds(1.5);
    /// <summary>貼上後過多久把剪貼簿換回原本的內容</summary>
    public static readonly TimeSpan RestoreClipboard = TimeSpan.FromSeconds(0.5);

    public static bool IsTap(TimeSpan held) => held < TapThreshold;
}

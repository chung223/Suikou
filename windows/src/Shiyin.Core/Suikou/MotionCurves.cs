namespace Shiyin.Suikou;

/// <summary>隨口的小動畫裡算得出來的部分（docs/dictation.md §12，數字同 Mac）；畫的部分在 App 的 SuikouMotion.cs</summary>
public static class MotionCurves
{
    /// <summary>出錯的提示出現多久才搖：跟提示同一刻搖會看不到</summary>
    public static readonly TimeSpan ShakeDelay = TimeSpan.FromMilliseconds(400);

    public const double ShakeAmplitude = 6;

    // 每一段的終點（幅度的倍數）和長度（秒），同 Mac 的 Shake
    static readonly (double To, double Seconds)[] ShakeSteps = [(-1, 0.07), (1, 0.07), (-0.7, 0.07), (0.7, 0.07), (-0.3, 0.06), (0, 0.12)];

    public static double ShakeSeconds { get; } = ShakeSteps.Sum(s => s.Seconds);

    /// <summary>開始搖之後第幾秒、離原位多遠（左邊是負的）；搖完是 0</summary>
    public static double Shake(double seconds)
    {
        if (seconds <= 0) return 0;
        double from = 0, start = 0;
        foreach (var (to, length) in ShakeSteps)
        {
            if (seconds < start + length)
            {
                var t = (seconds - start) / length;
                return ShakeAmplitude * (from + (to - from) * t * t * (3 - 2 * t));
            }
            from = to;
            start += length;
        }
        return 0;
    }
}

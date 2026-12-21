using System.Text.RegularExpressions;
using Shiyin.Suikou;
using Xunit;

namespace Shiyin.Tests;

/// <summary>開會的即時逐字稿用台灣版（docs/dictation.md §4）：什麼時候採用、拿哪一段聲音。例子同 Mac 的 TaiwanLiveTests</summary>
public sealed class SuikouLiveTests
{
    static readonly string RepoRoot = Path.GetFullPath(Path.Combine(Golden.Root, "..", ".."));
    static string Read(params string[] path) => File.ReadAllText(Path.Combine([RepoRoot, .. path])).Replace("\r\n", "\n");

    [Fact]
    public void RulesMatchMac()
    {
        var tests = Read("Tests", "ShiyinTests", "TaiwanLiveTests.swift");
        var weights = Regex.Matches(tests, @"TaiwanLive\.weight\(""([^""]*)""\), (\d+)");
        Assert.True(weights.Count >= 3);
        foreach (Match m in weights) Assert.Equal(int.Parse(m.Groups[2].Value), TaiwanLive.Weight(m.Groups[1].Value));
        var accepts = Regex.Matches(tests, @"XCTAssert(True|False)\(TaiwanLive\.accepts\(""([^""]*)"", over: ""([^""]*)""\)");
        Assert.True(accepts.Count >= 5);
        foreach (Match m in accepts) Assert.Equal(m.Groups[1].Value == "True", TaiwanLive.Accepts(m.Groups[2].Value, m.Groups[3].Value));
        Assert.Contains($"key = \"{TaiwanLive.Key}\"", Read("Sources", "Shiyin", "Dictation", "TaiwanLive.swift"));
        Assert.Contains("即時逐字稿用台灣版辨識模型", Read("Sources", "Shiyin", "Views", "Settings", "RecordingSettings.swift"));
    }

    /// <summary>樣本的值＝它是第幾秒，拿出來就知道是哪一段</summary>
    static float[] Second(float n) => [.. Enumerable.Repeat(n, 16000)];

    [Fact]
    public void ClipFollowsPreviousSentence()
    {
        var clips = new LiveClips();
        for (var n = 0; n < 10; n++) clips.Append(Second(n));
        // 第 2 秒才聽到字：前面漏聽的也要拿到
        var first = clips.Take(2, 4);
        Assert.Equal(0, first[0]);
        Assert.InRange(first.Length / 16000.0, 3.5, 4.5);
        // 接著上一句的結尾，不重複、不漏
        var next = clips.Take(6, 8);
        Assert.Equal(first[^1] == 4 ? 4 : 3, next[0]);
        Assert.InRange((first.Length + next.Length) / 16000.0, 7.5, 8.5);
        // 時間超過現有的：給到最後；再要就沒有了
        Assert.Equal(9, clips.Take(8, 99)[^1]);
        Assert.Empty(clips.Take(0, 5));
    }

    [Fact]
    public void ClipIsCutAtQuietPlace()
    {
        var clips = new LiveClips();
        clips.Append([.. Enumerable.Repeat(0.3f, 35200)]);   // 說到 2.2 秒
        clips.Append(new float[3200]);                       // 靜音到 2.4 秒
        clips.Append([.. Enumerable.Repeat(0.3f, 16000)]);
        Assert.InRange(clips.Take(0, 2.1).Length, 35200, 38400);
    }

    [Fact]
    public void LongSilenceIsSkippedAndCapped()
    {
        var clips = new LiveClips();
        for (var n = 0; n < 300; n++) clips.Append(Second(n));
        // 前面 290 秒都沒有字：只從這句前半秒開始，丟掉舊的之後時間照樣對
        var clip = clips.Take(290, 292);
        Assert.Equal(289, clip[0]);
        Assert.InRange(clip.Length / 16000.0, 2, 3);
        for (var n = 300; n < 600; n++) clips.Append(Second(n));
        Assert.True(clips.Take(0, 600).Length <= 130 * 16000);
        Assert.Empty(new LiveClips().Take(0, 1));
    }
}

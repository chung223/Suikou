using Shiyin.Services;
using Shiyin.Suikou;
using Xunit;

namespace Shiyin.Tests;

/// <summary>第一次打開的用途、出錯提示的輕搖（docs/dictation.md §12）</summary>
public sealed class SuikouMotionTests
{
    [Fact]
    public void Shake()
    {
        Assert.Equal(0, MotionCurves.Shake(-1));
        Assert.Equal(0, MotionCurves.Shake(0));
        Assert.Equal(-6, MotionCurves.Shake(0.07), 6);
        Assert.Equal(6, MotionCurves.Shake(0.14), 6);
        Assert.Equal(-4.2, MotionCurves.Shake(0.21), 6);
        Assert.Equal(0, MotionCurves.Shake(MotionCurves.ShakeSeconds));
        Assert.Equal(0, MotionCurves.Shake(10));
        // 不超過幅度、不會跳一大格
        var last = 0.0;
        for (var t = 0.0; t <= MotionCurves.ShakeSeconds; t += 0.001)
        {
            var x = MotionCurves.Shake(t);
            Assert.InRange(Math.Abs(x), 0, MotionCurves.ShakeAmplitude);
            Assert.InRange(Math.Abs(x - last), 0, 0.5);
            last = x;
        }
        Assert.InRange(MotionCurves.ShakeSeconds, 0.3, 0.6);
    }

    [Theory]
    [InlineData("type", true)]
    [InlineData("meet", false)]
    [InlineData("both", true)]
    public void PurposeTurnsDictationOnOrOff(string id, bool dictation)
    {
        var settings = AppSettings.InMemory();
        settings.Set(DictationService.EnabledKey, !dictation);
        SuikouPurpose.All.Single(p => p.Id == id).Apply(settings);
        Assert.Equal(id, settings.String(SuikouPurpose.SettingKey));
        Assert.Equal(dictation, settings.Flag(DictationService.EnabledKey, !dictation));
    }
}

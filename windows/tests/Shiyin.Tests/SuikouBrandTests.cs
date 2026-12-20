using Shiyin.Suikou;
using Xunit;

namespace Shiyin.Tests;

/// <summary>隨口（分支版，docs/dictation.md §0）：介面上的「拾音／Shiyin」換成「隨口／Suikou」，原作者的服務名稱和網址不換</summary>
public sealed class SuikouBrandTests
{
    [Theory]
    [InlineData("歡迎使用拾音", "歡迎使用隨口")]
    [InlineData("關於拾音", "關於隨口")]
    [InlineData("Welcome to Shiyin", "Welcome to Suikou")]
    [InlineData("Shiyin's settings", "Suikou's settings")]
    [InlineData("登入拾音雲端，讓拾音轉錄", "登入拾音雲端，讓隨口轉錄")]
    [InlineData("公司架好的拾音伺服器", "公司架好的拾音伺服器")]
    [InlineData("Sign in to Shiyin Cloud so Shiyin can transcribe", "Sign in to Shiyin Cloud so Suikou can transcribe")]
    [InlineData("原始碼在 https://github.com/juinwei7/Shiyin 上", "原始碼在 https://github.com/juinwei7/Shiyin 上")]
    [InlineData("shiyin:open?meeting=1", "shiyin:open?meeting=1")]
    [InlineData("沒有要換的字", "沒有要換的字")]
    [InlineData("", "")]
    public void ReplacesTheAppName(string text, string expected) => Assert.Equal(expected, Brand.Display(text));

    [Fact]
    public void SimplifiedUsesSimplifiedName() => Assert.Equal("欢迎使用随口", Brand.Display("欢迎使用拾音", simplified: true));

    [Fact]
    public void IdentityIsNotTheOfficialApp()
    {
        Assert.Equal("Suikou", Brand.DataFolder);
        Assert.NotEqual("shiyin-debug", Brand.DebugPipe);
        Assert.NotEqual("ShiyinApp", Brand.PackId);   // 自動更新改從隨口自己的 Releases 拿（SuikouUpdateTests）
        Assert.False(Brand.SendUsageStats);
    }
}

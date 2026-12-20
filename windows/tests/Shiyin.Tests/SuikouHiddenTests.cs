using Shiyin.Services;
using Shiyin.Suikou;
using Xunit;

namespace Shiyin.Tests;

/// <summary>隨口（Brand.IsSuikou）藏起來的東西：拾音雲端當作沒開放、設定不列「帳號」頁（頁的代號照留，同 Mac）</summary>
public sealed class SuikouHiddenTests
{
    /// <summary>測試是一個一個跑的（xunit.runner.json 關掉平行），開關改完一定改回來</summary>
    static void AsSuikou(Action test)
    {
        Brand.IsSuikou = true;
        try { test(); }
        finally { Brand.IsSuikou = false; }
    }

    [Fact]
    public void CloudIsNotOffered()
    {
        Assert.True(CloudService.Released);   // 上游照舊
        AsSuikou(() => Assert.False(CloudService.Released));   // EnterpriseServer.CloudAvailable 跟著它（DEBUG 指定雲端網址時例外）
    }

    [Fact]
    public void AccountPageIsNotListed()
    {
        using var home = new TempHome();
        var settings = AppSettings.Load(Path.Combine(home.Path, "settings.json"));
        settings.Set(AppSettings.SettingsPageKey, "enterprise");
        Assert.Equal("enterprise", SettingsPages.Stored(settings));
        AsSuikou(() =>
        {
            Assert.DoesNotContain("enterprise", SettingsPages.Groups.SelectMany(g => g));
            Assert.Equal(4, SettingsPages.Groups.Count);
            Assert.False(SettingsPages.Listed("enterprise"));
            Assert.Empty(SettingsPages.Find("帳號"));
            Assert.DoesNotContain("enterprise", SettingsPages.Find(""));
            Assert.Equal(SettingsPages.Provider, SettingsPages.Stored(settings));   // 記住的是帳號頁：改開整理工具
            // 頁的代號照留：控制通道、其他平台認得
            Assert.Equal("enterprise", SettingsPages.Resolve("enterprise"));
            Assert.Equal(12, SettingsPages.All.Count);
        });
    }
}

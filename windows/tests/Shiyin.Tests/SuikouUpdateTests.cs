using System.Security.Cryptography;
using System.Text;
using System.Text.Json.Nodes;
using Shiyin.Services;
using Shiyin.Suikou;
using Xunit;

namespace Shiyin.Tests;

/// <summary>隨口的自動更新（docs/dictation.md §13）：Velopack 從 chung223/Suikou 拿、和 Mac 同一個 suikou-v&lt;版本&gt; Release、自己的更新金鑰</summary>
public sealed class SuikouUpdateTests
{
    static string Repo(params string[] parts) => Path.Combine([Golden.Root, "..", "..", .. parts]);

    /// <summary>GitHub 的假伺服器：Release 清單、Velopack 的 releases.win-x64.json（同 ServicesTests 的 FakeGitHub）</summary>
    sealed class FakeGitHub(string releases, string feed) : Velopack.Sources.IFileDownloader
    {
        public List<string> Requests { get; } = [];

        public Task<string> DownloadString(string url, IDictionary<string, string>? headers = null, double timeout = 30)
        {
            Requests.Add(url);
            if (url.Contains("/releases?"))
            {
                var perPage = int.Parse(System.Web.HttpUtility.ParseQueryString(new Uri(url).Query)["per_page"]!);
                return Task.FromResult(new JsonArray(JsonNode.Parse(releases)!.AsArray().Take(perPage).Select(n => n!.DeepClone()).ToArray()).ToJsonString());
            }
            return Task.FromResult(feed);
        }

        public Task<byte[]> DownloadBytes(string url, IDictionary<string, string>? headers = null, double timeout = 30) =>
            DownloadString(url, headers, timeout).ContinueWith(t => Encoding.UTF8.GetBytes(t.Result));

        public Task DownloadFile(string url, string targetFile, Action<int> progress, IDictionary<string, string>? headers = null, double timeout = 30,
                                 CancellationToken cancelToken = default) => throw new NotSupportedException();
    }

    static JsonObject Asset(string name) => new() { ["name"] = name, ["browser_download_url"] = $"https://github.com/chung223/Suikou/releases/download/x/{name}" };

    static JsonObject Release(string tag, string published, params string[] assets) => new()
    {
        ["name"] = "隨口 " + tag["suikou-v".Length..], ["tag_name"] = tag, ["prerelease"] = false, ["published_at"] = published,
        ["assets"] = new JsonArray([.. assets.Select(Asset)]),
    };

    [Fact]
    public async Task FindsTheWindowsReleaseAmongMacReleases()
    {
        // 最新的是 Mac 自己發的 0.1.2（只有 DMG 和 Sparkle 的 appcast.xml）；0.1.1 是兩個平台放在同一個 Release；0.1.0 只有 Mac
        var list = new JsonArray(
            Release("suikou-v0.1.2", "2026-12-28T00:00:00Z", "Suikou-0.1.2.dmg", "appcast.xml"),
            Release("suikou-v0.1.1", "2026-12-24T00:00:00Z", "Suikou-0.1.1.dmg", "appcast.xml",
                "releases.win-x64.json", "assets.win-x64.json", "SuikouApp-0.1.1-win-x64-full.nupkg", "Suikou-0.1.1-win-x64-Setup.exe",
                "shiyin-update-win-x64.json", "shiyin-update-win-x64.json.sig"),
            Release("suikou-v0.1.0", "2026-12-21T00:00:00Z", "Suikou-0.1.0.dmg", "appcast.xml"));
        var feed = """{"Assets":[{"PackageId":"SuikouApp","Version":"0.1.1","Type":"Full","FileName":"SuikouApp-0.1.1-win-x64-full.nupkg","SHA1":"00","SHA256":"00","Size":1}]}""";
        var github = new FakeGitHub(list.ToJsonString(), feed);

        var found = await new WindowsReleaseSource(Brand.UpdateRepository, github)
            .GetReleaseFeed(Velopack.Logging.NullVelopackLogger.Instance, Brand.PackId, "win-x64");

        Assert.Equal(["0.1.1"], found.Assets.Select(a => a.Version.ToString()));
        Assert.Equal(["SuikouApp-0.1.1-win-x64-full.nupkg"], found.Assets.Select(a => a.FileName));
        Assert.Equal("https://api.github.com/repos/chung223/Suikou/releases?per_page=100&page=1", github.Requests[0]);
        // Velopack 的版本清單從 0.1.1 那個 Release 拿（Mac 的 0.1.2 沒有 releases.*.json，跳過）
        Assert.Contains(github.Requests, r => r.EndsWith("/releases.win-x64.json", StringComparison.Ordinal));
        // 簽過的更新說明也在同一個 Release
        Assert.Equal("https://github.com/chung223/Suikou/releases/download/suikou-v0.1.1/shiyin-update-win-x64.json", Brand.UpdateManifestUrl("0.1.1", "x64"));
    }

    [Fact]
    public void SourceIsTheForkNotTheOfficialApp()
    {
        Assert.Equal("https://github.com/chung223/Suikou", Brand.UpdateRepository);
        Assert.Equal("suikou-v0.1.0", Brand.ReleaseTag("0.1.0"));
        // 安裝的 id：不是官方的 ShiyinApp，也不能是資料夾的名稱（解除安裝會把 %LOCALAPPDATA%\<packId> 整個刪掉）
        Assert.Equal("SuikouApp", Brand.PackId);
        Assert.NotEqual(Brand.DataFolder, Brand.PackId, StringComparer.OrdinalIgnoreCase);
        Assert.DoesNotContain("拾音", Brand.AppNames);
        Assert.DoesNotContain("Shiyin", Brand.AppNames);
        // 打包腳本要用同一個 packId、版本號讀同一個檔（同 Mac）
        var pack = File.ReadAllText(Repo("scripts", "windows", "pack.ps1"));
        Assert.Contains($"$packId = '{Brand.PackId}'", pack);
        Assert.Contains(@"scripts\suikou\VERSION", pack);
        Assert.Matches(@"^\d+\.\d+\.\d+$", File.ReadAllText(Repo("scripts", "suikou", "VERSION")).Trim());
    }

    [Fact]
    public void UpdateKeyIsOurOwnP256Key()
    {
        using var key = ECDsa.Create();
        key.ImportFromPem(Brand.UpdatePublicKey);
        Assert.Equal(256, key.KeySize);
        // 別的私鑰簽的（例如原作者的）一律不收
        var manifest = Encoding.UTF8.GetBytes("""{"version":"0.1.1","arch":"x64","files":[]}""");
        var (otherPrivate, _) = UpdateSignature.Generate();
        Assert.False(UpdateSignature.Verify(manifest, UpdateSignature.Sign(manifest, otherPrivate), Brand.UpdatePublicKey));
        // 私鑰不在 repo 裡
        Assert.DoesNotContain("PRIVATE KEY", File.ReadAllText(Repo("windows", "src", "Shiyin.Core", "Suikou", "Brand.cs")));
    }
}

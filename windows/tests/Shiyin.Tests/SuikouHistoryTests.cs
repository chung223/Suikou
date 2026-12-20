using System.Text.Json;
using System.Text.RegularExpressions;
using Shiyin.LLM;
using Shiyin.Services;
using Shiyin.Suikou;
using Xunit;

namespace Shiyin.Tests;

/// <summary>
/// 語音輸入紀錄（docs/dictation.md §6，同 Mac 的 DictationHistoryTests），
/// 與選字改寫也能用命令列工具（§5，Mac 790aa19）：保留天數、逾時、設定頁說明直接拿 Mac 的原始碼比
/// </summary>
public sealed class SuikouHistoryTests : IDisposable
{
    readonly string file = Path.Combine(Path.GetTempPath(), $"history-{Guid.NewGuid()}.json");
    readonly string models = Path.Combine(Path.GetTempPath(), $"history-models-{Guid.NewGuid()}");

    public void Dispose()
    {
        try { File.Delete(file); } catch (IOException) { }
        try { Directory.Delete(models, true); } catch (IOException) { }
    }

    static readonly string RepoRoot = Path.GetFullPath(Path.Combine(Golden.Root, "..", ".."));

    static string MacSource(string name) =>
        File.ReadAllText(Path.Combine(RepoRoot, "Sources", "Shiyin", "Dictation", name)).Replace("\r\n", "\n");

    static int MacNumber(string swift, string pattern) => int.Parse(Regex.Match(swift, pattern).Groups[1].Value);

    [Fact]
    public void LimitsAndTimeoutsMatchMac()
    {
        var history = MacSource("DictationHistory.swift");
        Assert.Equal(DictationHistory.KeepDays, MacNumber(history, @"static let keepDays = (\d+)"));
        Assert.Equal(DictationHistory.MaxEntries, MacNumber(history, @"static let maxEntries = (\d+)"));
        var editor = MacSource("DictationEditor.swift");
        Assert.Equal(MacNumber(editor, @"apiTimeout: Duration = \.seconds\((\d+)\)"), DictationTiming.EditTimeout.TotalSeconds);
        Assert.Equal(MacNumber(editor, @"cliTimeout: Duration = \.seconds\((\d+)\)"), DictationTiming.EditCliTimeout.TotalSeconds);
    }

    /// <summary>設定頁「選一段字，用說的改」「留語音輸入紀錄」的說明一字不差（Windows 只把「這台 Mac」寫成「這台電腦」，中文本來就一樣）</summary>
    [Theory]
    [InlineData("先選好文字再按快捷鍵，說「改正式一點」「翻成英文」「縮短一點」，改好直接取代。用「整理工具」設定的 AI 服務；命令列工具（例如 agy）也可以，但每次要等 15 秒左右。")]
    [InlineData("打出去的字留 \\(DictationHistory.keepDays) 天，可以搜尋、再複製。只存在這台電腦。")]
    [InlineData("紀錄關著，新的語音輸入不會記下來。")]
    [InlineData("清除後找不回來。已經打出去的字不受影響。")]
    public void SettingsTextMatchesMac(string zh)
    {
        var swift = MacSource("DictationSettingsView.swift") + MacSource("DictationHistoryView.swift");
        Assert.Contains(zh, swift);
    }

    /// <summary>
    /// 選字改寫：API 金鑰、命令列工具（agy、Claude Code、Codex）都可以；潤飾只有 API 金鑰（同 Mac 的 DictationEditor.unavailableReason）。
    /// 公司的服務、還沒設定都不行
    /// </summary>
    [Theory]
    [InlineData(LLMProvider.Anthropic, true, true)]
    [InlineData(LLMProvider.OpenAI, true, true)]
    [InlineData(LLMProvider.Antigravity, false, true)]
    [InlineData(LLMProvider.Claude, false, true)]
    [InlineData(LLMProvider.Codex, false, true)]
    [InlineData(LLMProvider.Enterprise, false, false)]
    [InlineData(LLMProvider.None, false, false)]
    public void VoiceEditAlsoWorksWithCommandLineTools(LLMProvider provider, bool polish, bool edit)
    {
        var settings = AppSettings.InMemory();
        settings.DebugProvider = provider;
        using var http = new HttpClient();
        Directory.CreateDirectory(models);
        using var service = new DictationService(settings, new ModelStore(models, http), new LLMClient(new Keys(), new NoTools(), new ProcessRunner(), http),
            () => false, () => [], _ => throw new NotSupportedException(), new WavDecoder(), new NoOutput(), history: new DictationHistory(file));
        Assert.Equal(polish, service.PolishUnavailable is null);
        Assert.Equal(edit, service.EditUnavailable is null);
        Assert.True(service.HistoryEnabled);   // 沒設過是開（同 Mac）
        settings.Set(DictationService.HistoryKey, false);
        Assert.False(service.HistoryEnabled);
    }

    sealed class Keys : IKeyStore
    {
        public string? Read(string account) => "sk-test";
        public bool Exists(string account) => true;
    }

    sealed class NoTools : IToolLocator
    {
        public ToolCommand? Find(string name) => null;
    }

    sealed class NoOutput : IDictationOutput
    {
        public Task<DictationOutputResult> Paste(string text) => throw new NotSupportedException();
        public void Copy(string text) { }
    }

    /// <summary>新的在前；聽到的跟打出去的一樣就不存；空白不記；存檔後另一個實例讀得回來</summary>
    [Fact]
    public void AddAndPersist()
    {
        var history = new DictationHistory(file);
        history.Add("第一句。", "第一句", "LINE");
        history.Add("第二句", "第二句", null);
        history.Add("   ", "嗯", "LINE");
        history.Add("明日會議改至下午三點。", "改正式一點", "記事本", DictationHistory.Kind.Edit);
        var entries = history.Entries;
        Assert.Equal(["明日會議改至下午三點。", "第二句", "第一句。"], entries.Select(e => e.Text));
        Assert.Equal("第一句", entries[2].Heard);
        Assert.Null(entries[1].Heard);
        Assert.Equal(DictationHistory.Kind.Edit, entries[0].Kind);
        history.FlushWrites();

        var reloaded = new DictationHistory(file).Entries;
        Assert.Equal(entries.Select(e => e.Id), reloaded.Select(e => e.Id));
        Assert.Equal(entries.Select(e => e.Text), reloaded.Select(e => e.Text));
        Assert.Equal(entries.Select(e => e.Heard), reloaded.Select(e => e.Heard));
        Assert.Equal(entries.Select(e => e.App), reloaded.Select(e => e.App));
        Assert.Equal(entries.Select(e => e.Date), reloaded.Select(e => e.Date));

        // 檔案格式同 Mac：id、date、kind（dictation／edit）、text、heard、app，沒有的欄位不寫
        using var doc = JsonDocument.Parse(File.ReadAllText(file));
        var first = doc.RootElement[0];
        Assert.Equal("edit", first.GetProperty("kind").GetString());
        Assert.Equal("改正式一點", first.GetProperty("heard").GetString());
        Assert.Equal("dictation", doc.RootElement[1].GetProperty("kind").GetString());
        Assert.False(doc.RootElement[1].TryGetProperty("heard", out _));
        Assert.False(doc.RootElement[1].TryGetProperty("app", out _));
    }

    /// <summary>超過 30 天的刪掉，最多 2000 筆</summary>
    [Fact]
    public void Prune()
    {
        var history = new DictationHistory(file);
        var now = DateTimeOffset.Now;
        history.Add("很久以前", null, null, now: now.AddDays(-31));
        history.Add("上禮拜", null, null, now: now.AddDays(-7));
        history.PruneNow(now);
        Assert.Equal(["上禮拜"], history.Entries.Select(e => e.Text));
        for (var i = 0; i < DictationHistory.MaxEntries + 5; i++) history.Add($"第 {i} 句", null, null, now: now);
        Assert.Equal(DictationHistory.MaxEntries, history.Entries.Count);
        Assert.Equal($"第 {DictationHistory.MaxEntries + 4} 句", history.Entries[0].Text);
        history.FlushWrites();
    }

    /// <summary>搜尋打出去的字、聽到的、程式名稱；每個詞都要有；英文不分大小寫</summary>
    [Fact]
    public void SearchDeleteClear()
    {
        var history = new DictationHistory(file);
        history.Add("報價單週五前確認", "報價單禮拜五前確認", "Mail");
        history.Add("Please confirm the quote", "翻成英文", "LINE", DictationHistory.Kind.Edit);
        history.Add("晚點把檔案傳給你", null, "LINE");
        Assert.Equal(["Mail"], history.Search("禮拜五").Select(e => e.App));
        Assert.Equal(["晚點把檔案傳給你"], history.Search("line 檔案").Select(e => e.Text));
        Assert.Single(history.Search("QUOTE"));
        Assert.Equal(3, history.Search("  ").Count);
        var changed = 0;
        history.Changed += () => changed++;
        history.Delete(history.Entries[0].Id);
        Assert.Equal(2, history.Entries.Count);
        history.Clear();
        Assert.Empty(history.Entries);
        Assert.Equal(2, changed);
        history.FlushWrites();
        Assert.False(File.Exists(file));
    }

    /// <summary>壞掉的檔不讓語音輸入出錯：當成沒有紀錄，下一筆照常記</summary>
    [Fact]
    public void BrokenFileStartsEmpty()
    {
        File.WriteAllText(file, "{ not json");
        var history = new DictationHistory(file);
        Assert.Empty(history.Entries);
        history.Add("新的一句", null, null);
        history.FlushWrites();
        Assert.Equal(["新的一句"], new DictationHistory(file).Entries.Select(e => e.Text));
    }
}

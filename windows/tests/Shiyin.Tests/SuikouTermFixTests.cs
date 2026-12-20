using System.Text.Json;
using System.Text.RegularExpressions;
using Shiyin.Suikou;
using Xunit;

namespace Shiyin.Tests;

/// <summary>
/// 隨口語音輸入的四項（docs/dictation.md §5，同 Mac 的 EnglishTermFixTests、ChineseTermFixTests、DictationEditToneTests）：
/// 英文詞校正、照詞彙表修中文專有名詞、看程式調語氣、選一段字用說的改。規則文字直接跟 Mac 的原始碼比，一字不差
/// </summary>
public sealed class SuikouTermFixTests
{
    static readonly string RepoRoot = Path.GetFullPath(Path.Combine(Golden.Root, "..", ".."));

    static string MacSource(string name) =>
        File.ReadAllText(Path.Combine(RepoRoot, "Sources", "Shiyin", "Dictation", name)).Replace("\r\n", "\n");

    // MARK: 英文詞校正

    [Fact]
    public void EnglishMatchesSharedFixture()
    {
        using var doc = JsonDocument.Parse(File.ReadAllText(Path.Combine(RepoRoot, "shared", "fixtures", "english-term-fix.json")));
        var dictionary = doc.RootElement.GetProperty("englishWords").EnumerateArray().Select(w => w.GetString()!).ToHashSet();
        var cases = doc.RootElement.GetProperty("cases").EnumerateArray().ToList();
        Assert.True(cases.Count > 15);
        foreach (var item in cases)
        {
            var words = item.TryGetProperty("words", out var w) ? w.EnumerateArray().Select(x => x.GetString()!).ToList() : [];
            var got = EnglishTermFix.Apply(item.GetProperty("input").GetString()!, words, dictionary.Contains).Text;
            Assert.True(item.GetProperty("expected").GetString() == got, $"{item.GetProperty("name").GetString()}: {got}");
        }
    }

    [Fact]
    public void EnglishWithTheBundledWordList()
    {
        var words = EnglishTermFix.LoadWords(Path.Combine(RepoRoot, "Resources", "Suikou", "English", "english-words.txt"));
        Assert.NotNull(words);
        Assert.True(words.Count > 60_000);
        Assert.Contains("world", words);
        Assert.DoesNotContain("xcold", words);
        string Fix(string s) => EnglishTermFix.Apply(s, [], words.Contains).Text;
        Assert.Equal("我用 Python 把 API 改好了，等等 commit", Fix("我用 pithon 把 api 改好了，等等 comit"));
        Assert.Equal("這個 SwiftUI 的 bug", Fix("這個 SWIFTUI 的 bug"));
        Assert.Equal("老師說我已經 update好了。", Fix("老師說我已經 uptate好了。"));
        Assert.Equal("hello world", Fix("hello world"));
        Assert.Equal("他把 cash弄丟了。", Fix("他把 cash弄丟了。"));
    }

    [Fact]
    public void EnglishCaseOnlyWithoutDictionary()
    {
        Assert.Equal("我在 Xcold 把 SwiftUI 改好", EnglishTermFix.Apply("我在 Xcold 把 swift ui 改好", [], null).Text);
        const string chinese = "今天天氣很好，我們下午三點開會。";
        Assert.Equal(new EnglishTermFix.Result(chinese, 0), EnglishTermFix.Apply(chinese, [], null));
    }

    [Fact]
    public void EnglishCommonTermsMatchMac()
    {
        var swift = MacSource("EnglishTermFix.swift");
        var list = Regex.Match(swift, @"static let commonTerms: \[String\] = \[(.*?)\]", RegexOptions.Singleline).Groups[1].Value;
        var mac = Regex.Matches(list, "\"([^\"]*)\"").Select(m => m.Groups[1].Value).ToList();
        Assert.True(mac.Count > 100);
        Assert.Equal(mac, EnglishTermFix.CommonTerms);
    }

    // MARK: 中文專有名詞

    static readonly string[] Terms = ["四健會", "賴韋中", "拾音", "隨口", "高峰會", "Pastee"];

    static string FixChinese(string s) => ChineseTermFix.Apply(s, Terms, HanReading.Of).Text;

    [Fact]
    public void ChineseSoundAlikesReplaced()
    {
        Assert.SkipUnless(OperatingSystem.IsWindows(), "拼音用 Windows 內建的 ICU");
        Assert.Equal("我們四健會下週開會", FixChinese("我們四件會下週開會"));
        Assert.Equal("請賴韋中回電", FixChinese("請賴偉中回電"));        // 三個字以上不管聲調
        Assert.Equal("用拾音錄下來", FixChinese("用時音錄下來"));        // 兩個字聲調一樣
        Assert.Equal("今年的高峰會在台中", FixChinese("今年的高風會在台中"));
        Assert.Equal(2, ChineseTermFix.Apply("四件會和時音", Terms, HanReading.Of).Replaced);
    }

    [Theory]
    [InlineData("水口很冷")]        // 隨口 suí kǒu ≠ 水口 shuǐ kǒu
    [InlineData("這是一個事件")]     // 沒有一個字相同
    [InlineData("四健會本來就對")]
    [InlineData("純英文 hello world")]
    [InlineData("實因為太忙")]       // 拾音 shí yīn＝實因 shí yīn，但沒有一個字相同
    public void ChineseLeavesOthersAlone(string s)
    {
        Assert.SkipUnless(OperatingSystem.IsWindows(), "拼音用 Windows 內建的 ICU");
        Assert.Equal(s, FixChinese(s));
    }

    [Fact]
    public void ChineseEmptyGlossaryUntouched()
    {
        Assert.Equal(new ChineseTermFix.Result("四件會", 0), ChineseTermFix.Apply("四件會", [], HanReading.Of));
        // 讀不到拼音（不是 Windows）也不動
        Assert.Equal(new ChineseTermFix.Result("四件會", 0), ChineseTermFix.Apply("四件會", Terms, _ => null));
    }

    [Fact]
    public void ReadingsMatchMac()
    {
        Assert.SkipUnless(OperatingSystem.IsWindows(), "拼音用 Windows 內建的 ICU");
        Assert.Equal("jiàn", HanReading.Of("健"));
        Assert.Equal("jian", ChineseTermFix.StripDiacritics(HanReading.Of("健")!));
        Assert.Equal(HanReading.Of("健"), HanReading.Of("件"));
        Assert.Equal("lu", ChineseTermFix.StripDiacritics("lǜ"));
        Assert.True(ChineseTermFix.IsHan("健"));
        Assert.False(ChineseTermFix.IsHan("A"));
        Assert.False(ChineseTermFix.IsHan("，"));
    }

    // MARK: 看程式調語氣

    [Fact]
    public void ToneRulesAreMacText()
    {
        var swift = MacSource("AppTone.swift");
        var exe = new Dictionary<string, string> { ["chat"] = "line", ["mail"] = "outlook", ["document"] = "winword", ["code"] = "windowsterminal" };
        var rules = Regex.Matches(swift, @"case \.(chat|mail|document|code): return ""(.*)""");
        Assert.Equal(4, rules.Count);
        foreach (Match m in rules)
        {
            var expected = m.Groups[2].Value.Replace(@"\(name)", "某程式", StringComparison.Ordinal);
            Assert.Equal(expected, AppTone.Rule(new AppTone.Target(exe[m.Groups[1].Value], "某程式")));
        }
    }

    [Fact]
    public void ToneKnowsCommonWindowsApps()
    {
        Assert.Equal(AppTone.Kind.Chat, AppTone.KindOf("LINE"));
        Assert.Contains("聊天 App（LINE）", AppTone.Rule(new AppTone.Target("line", "LINE")));
        Assert.Contains("正式", AppTone.Rule(new AppTone.Target("olk", "Outlook")));
        Assert.Contains("保持原樣", AppTone.Rule(new AppTone.Target("windowsterminal", "Windows 終端機")));
        Assert.Null(AppTone.Rule(new AppTone.Target("chrome", "Google Chrome")));
        Assert.Null(AppTone.Rule(new AppTone.Target("msedge", "Microsoft Edge")));
    }

    [Fact]
    public void ToneRuleGoesBeforeTheOutputLine()
    {
        var rule = AppTone.Rule(new AppTone.Target("line", "LINE"))!;
        var (plain, _) = DictationPrompt.Build("好的我晚點傳給你", [], true, false);
        var (toned, _) = DictationPrompt.Build("好的我晚點傳給你", [], true, false, rule);
        Assert.Equal(plain.Replace("只輸出整理後的文字。", rule + "\n只輸出整理後的文字。", StringComparison.Ordinal), toned);
        Assert.EndsWith("以 JSON 輸出，欄位 text 放整理後的文字。", toned);
        Assert.Contains("8. 這段要打在聊天 App（LINE）", toned);
    }

    // MARK: 選一段字、用說的改

    [Theory]
    [InlineData(true, false, "6. 中文用繁體中文（台灣用語），除非要求翻成別的語言。")]
    [InlineData(true, true, "6. 不要改變文字的書寫系統，除非要求翻譯。")]
    [InlineData(false, false, "6. 不要改變文字的書寫系統，除非要求翻譯。")]
    public void EditPromptIsMacText(bool chinese, bool simplified, string rule6)
    {
        var swift = MacSource("DictationEditor.swift");
        var block = Regex.Match(swift, "static let system = \"\"\"\n(.*?)\n    \"\"\"", RegexOptions.Singleline).Groups[1].Value;
        var mac = string.Join("\n", block.Split('\n').Select(l => l.StartsWith("    ", StringComparison.Ordinal) ? l[4..] : l));
        Assert.Contains("{rule6}", mac);
        Assert.Contains(rule6, swift);
        var (system, prompt) = DictationPrompt.BuildEdit("請在週五前確認", "翻成英文", ["拾音"], chinese, simplified);
        Assert.Equal(mac.Replace("{rule6}", rule6, StringComparison.Ordinal), system);
        Assert.Equal("<glossary>\n拾音\n</glossary>\n\n<selection>\n請在週五前確認\n</selection>\n\n<instruction>\n翻成英文\n</instruction>", prompt);
    }

    [Fact]
    public void EditResultIsCheckedLikeMac()
    {
        Assert.Equal("Please confirm by Friday.", DictationPrompt.ReadEdit("{\"text\":\" Please confirm by Friday. \"}", "請在週五前確認", "翻成英文"));
        // 比選取加要求長太多（模型在回答）：不打
        var limit = ("請在週五前確認".Length + "翻成英文".Length) * 3 + 200;
        Assert.NotNull(DictationPrompt.ReadEdit(JsonSerializer.Serialize(new { text = new string('a', limit) }), "請在週五前確認", "翻成英文"));
        Assert.Null(DictationPrompt.ReadEdit(JsonSerializer.Serialize(new { text = new string('a', limit + 1) }), "請在週五前確認", "翻成英文"));
        Assert.Null(DictationPrompt.ReadEdit("{\"text\":\"  \"}", "a", "b"));
        Assert.Null(DictationPrompt.ReadEdit("not json", "a", "b"));
        Assert.Equal(4000, DictationPrompt.MaxSelection);
    }

    /// <summary>agy 有時把 JSON 包在 text 裡回來：拆一層；正常的字不動（同 Mac 的 testUnwrapNestedJSON）</summary>
    [Fact]
    public void UnwrapNestedJson()
    {
        Assert.Equal("明日會議改至下午三點。", DictationPrompt.Unwrap("{\"text\":\"明日會議改至下午三點。\"}"));
        Assert.Equal("Hi", DictationPrompt.Unwrap("```json\n{\"text\": \"Hi\"}\n```"));
        Assert.Equal("一般的字", DictationPrompt.Unwrap("  一般的字  "));
        Assert.Equal("{不是 JSON}", DictationPrompt.Unwrap("{不是 JSON}"));
        Assert.Equal("明日會議改至下午三點。", DictationPrompt.ReadEdit("{\"text\":\"{\\\"text\\\":\\\"明日會議改至下午三點。\\\"}\"}", "明天三點開會", "改正式一點"));
    }
}

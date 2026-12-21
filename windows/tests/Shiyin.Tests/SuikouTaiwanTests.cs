using System.IO.Compression;
using System.Security.Cryptography;
using System.Text;
using System.Text.RegularExpressions;
using Shiyin.Services;
using Shiyin.Suikou;
using Xunit;

namespace Shiyin.Tests;

/// <summary>
/// 台灣版辨識模型（docs/dictation.md §4）：數字、標點、清理的句子直接讀 Mac 的測試檔（ZhNumberITNTests、TaiwanASRTests），兩邊要一模一樣；
/// 匯入、核對、清單、下載用假的模型檔（只有標記）和本機的測試伺服器
/// </summary>
public sealed class SuikouTaiwanTests : IDisposable
{
    readonly TempHome home = new();
    public void Dispose() => home.Dispose();

    static readonly string RepoRoot = Path.GetFullPath(Path.Combine(Golden.Root, "..", ".."));
    static string MacSource(string name) => File.ReadAllText(Path.Combine(RepoRoot, "Sources", "Shiyin", "Dictation", name)).Replace("\r\n", "\n");
    static string MacTest(string name) => File.ReadAllText(Path.Combine(RepoRoot, "Tests", "ShiyinTests", name)).Replace("\r\n", "\n");

    /// <summary>Swift 測試檔裡某個函式的內容（到下一個 func 為止）</summary>
    static string Function(string swift, string name)
    {
        var start = swift.IndexOf("func " + name, StringComparison.Ordinal);
        Assert.True(start >= 0, $"Mac 的測試檔找不到 {name}");
        var end = swift.IndexOf("\n    func ", start + 5, StringComparison.Ordinal);
        return end < 0 ? swift[start..] : swift[start..end];
    }

    // MARK: 文字規則

    [Fact]
    public void NumbersMatchMac()
    {
        var swift = MacTest("ZhNumberITNTests.swift");
        var pairs = Regex.Matches(Function(swift, "testConvertsDatesTimesMoneyNumbers"), "\\(\"([^\"]+)\", \"([^\"]+)\"\\)");
        Assert.True(pairs.Count >= 15);
        foreach (Match m in pairs) Assert.Equal(m.Groups[2].Value, ZhNumberITN.Apply(m.Groups[1].Value));

        var keep = Regex.Matches(Regex.Match(Function(swift, "testKeepsEverydayWords"), @"for s in \[(.*?)\] \{", RegexOptions.Singleline).Groups[1].Value, "\"([^\"]+)\"");
        Assert.True(keep.Count >= 17);
        foreach (Match m in keep) Assert.Equal(m.Groups[1].Value, ZhNumberITN.Apply(m.Groups[1].Value));

        Assert.Equal("九億億億億億億", ZhNumberITN.Apply("九億億億億億億"));   // 太大：不動、不當掉
        Assert.Equal("", ZhNumberITN.Apply(""));
    }

    [Fact]
    public void PunctuationMatchesMac()
    {
        var cases = Regex.Matches(Function(MacTest("TaiwanASRTests.swift"), "testPunctuationTransfer"), "\\(\"([^\"]+)\", \"([^\"]+)\", \"([^\"]+)\"\\)");
        Assert.True(cases.Count >= 10);
        foreach (Match m in cases) Assert.Equal(m.Groups[3].Value, PunctuationTransfer.Apply(m.Groups[1].Value, m.Groups[2].Value));
    }

    [Theory]
    [InlineData("", "明天開會", "明天開會")]
    [InlineData("明天開會。", "", "")]
    [InlineData("，明天開會", "明天開會", "明天開會")]           // 開頭的標點不搬
    [InlineData("OK, let's go.", "ok let's go", "ok, let's go.")]   // 半形標點後面接英文留一格
    [InlineData("好。😀真的。", "好😀真的", "好。😀真的。")]          // 兩個 char 的字不會被切開
    public void PunctuationEdges(string original, string taiwan, string expected) =>
        Assert.Equal(expected, PunctuationTransfer.Apply(original, taiwan));

    [Fact]
    public void CleanMatchesMac()
    {
        var body = Function(MacTest("TaiwanASRTests.swift"), "testClean");
        var clean = Regex.Matches(body, "TaiwanASR\\.clean\\(\"([^\"]*)\"\\),\\s*\"([^\"]*)\"");
        Assert.True(clean.Count >= 5);
        foreach (Match m in clean) Assert.Equal(m.Groups[2].Value, TaiwanAsr.Clean(m.Groups[1].Value));
        var li = Regex.Matches(body, "TaiwanASR\\.fixLi\\(\"([^\"]*)\"\\),\\s*\"([^\"]*)\"");
        Assert.True(li.Count >= 2);
        foreach (Match m in li) Assert.Equal(m.Groups[2].Value, TaiwanAsr.FixLi(m.Groups[1].Value));

        var swift = MacSource("TaiwanASR.swift");
        var list = Regex.Match(swift, @"liKeep = \[(.*?)\]", RegexOptions.Singleline).Groups[1].Value;
        Assert.Equal(Regex.Matches(list, "\"([^\"]+)\"").Select(m => m.Groups[1].Value), TaiwanAsr.LiKeep);
        Assert.Contains($"maxSeconds = {TaiwanAsr.MaxSeconds:0.0}", swift);
        Assert.Contains($"minSeconds = {TaiwanAsr.MinSeconds:0.0}", swift);
    }

    [Theory]
    [InlineData(0.2, false)]
    [InlineData(0.3, true)]
    [InlineData(100, true)]
    [InlineData(100.1, false)]
    public void LengthLimits(double seconds, bool accepted) => Assert.Equal(accepted, TaiwanAsr.Accepts((int)Math.Round(seconds * TaiwanAsr.SampleRate)));

    [Fact]
    public void KeysAndNoteMatchMac()
    {
        Assert.Contains($"taiwanModelKey = \"{TaiwanAsrModel.EnabledKey}\"", MacSource("DictationController.swift"));
        var update = MacSource("TaiwanASRUpdate.swift");
        Assert.Contains($"catalogKey = \"{TaiwanAsrModel.CatalogKey}\"", update);
        Assert.Contains($"lastCheckKey = \"{TaiwanAsrModel.LastCheckKey}\"", update);
        Assert.Contains($"checkInterval: TimeInterval = {TaiwanAsrModel.CheckInterval.TotalHours:0} * 3600", update);
        Assert.Contains("台灣華語、中英夾雜比較準（例如 Slack、TestFlight 這類詞）。放開快捷鍵後才整段辨識，標點照", MacSource("DictationSettingsView.swift"));
    }

    // MARK: 假的模型檔

    /// <summary>最小的 ONNX：版本、一塊假的圖、標記。lockedItn：with_itn 跟 without_itn 一樣（tw-asr 做好的）</summary>
    static byte[] FakeModel(string type = "sense_voice_ctc", bool lockedItn = true, int vocabulary = 3, int body = 5000, byte fill = 7)
    {
        var o = new MemoryStream();
        void Varint(ulong v) { while (v >= 0x80) { o.WriteByte((byte)(v | 0x80)); v >>= 7; } o.WriteByte((byte)v); }
        void Bytes(int field, byte[] data) { Varint((ulong)(field << 3 | 2)); Varint((ulong)data.Length); o.Write(data); }
        Varint(1 << 3); Varint(8);
        var graph = new byte[body];
        Array.Fill(graph, fill);
        Bytes(7, graph);
        foreach (var (key, value) in new[] { ("model_type", type), ("vocab_size", vocabulary.ToString()), ("with_itn", lockedItn ? "15" : "14"), ("without_itn", "15") })
        {
            byte[] k = Encoding.UTF8.GetBytes(key), v = Encoding.UTF8.GetBytes(value);
            Bytes(14, [0x0A, (byte)k.Length, .. k, 0x12, (byte)v.Length, .. v]);
        }
        return o.ToArray();
    }

    const string Tokens = "<unk> 0\n我 1\n你 2\n";
    static string Sha(byte[] data) => Convert.ToHexStringLower(SHA256.HashData(data));

    string Folder(string name, byte[]? model = null, string? tokens = Tokens, string? manifest = null)
    {
        var folder = Path.Combine(home.Path, name);
        Directory.CreateDirectory(folder);
        File.WriteAllBytes(Path.Combine(folder, "model.int8.onnx"), model ?? FakeModel());
        if (tokens is not null) File.WriteAllText(Path.Combine(folder, "tokens.txt"), tokens);
        if (manifest is not null) File.WriteAllText(Path.Combine(folder, "manifest.sha256"), manifest);
        return folder;
    }

    /// <summary>試載入換成只看標記（假的模型沒辦法真的載入；標記不對時跟真的一樣擋下來）</summary>
    TaiwanAsrModel Store(AppSettings? settings = null, HttpClient? http = null, Action<string>? tryLoad = null) =>
        new(settings ?? AppSettings.InMemory(), Path.Combine(home.Path, "models"), http ?? new HttpClient(), tryLoad ?? TaiwanAsrModel.CheckFiles) { AllowLocalHttp = true };

    string Current(string file) => Path.Combine(home.Path, "models", "taiwan-asr", "current", file);
    string[] Leftovers() => [.. Directory.GetDirectories(Path.Combine(home.Path, "models", "taiwan-asr")).Select(d => Path.GetFileName(d)!).Where(n => n != "current")];

    // MARK: 模型檔的標記

    [Fact]
    public void ReadsMetadataWithoutLoading()
    {
        var file = Path.Combine(home.Path, "m.onnx");
        File.WriteAllBytes(file, FakeModel());
        var metadata = OnnxMetadata.Read(file);
        Assert.Equal("sense_voice_ctc", metadata["model_type"]);
        Assert.Equal(metadata["without_itn"], metadata["with_itn"]);

        File.WriteAllBytes(file, FakeModel()[..3000]);   // 沒下載完
        Assert.Throws<InvalidDataException>(() => OnnxMetadata.Read(file));
        var garbage = new byte[4000];
        Array.Fill(garbage, (byte)0xFF);
        File.WriteAllBytes(file, garbage);
        Assert.Throws<InvalidDataException>(() => OnnxMetadata.Read(file));
    }

    // MARK: 匯入

    [Fact]
    public async Task ImportsFolderAndTurnsOn()
    {
        var settings = AppSettings.InMemory();
        using var store = Store(settings);
        Assert.Null(store.Installed);
        Assert.Null(store.Active);
        await store.Import(Folder("下載/包一層/tw-r3-pc") + "/../..");
        Assert.Equal(TaiwanAsrModel.Step.Idle, store.Current.Step);
        Assert.True(store.Enabled);
        Assert.Equal(Path.GetDirectoryName(Current("x")), store.Active?.Directory);
        Assert.Equal(FakeModel().Length + Encoding.UTF8.GetByteCount(Tokens), store.Installed?.Bytes);
        Assert.Empty(Leftovers());
        // 重開後還在；關掉就不用
        using var again = Store(settings);
        Assert.Equal(store.Installed, again.Installed);
        settings.Set(TaiwanAsrModel.EnabledKey, false);
        Assert.Null(again.Active);
        await again.Remove();
        Assert.Null(again.Installed);
        Assert.False(Directory.Exists(Path.Combine(home.Path, "models", "taiwan-asr")));
    }

    string Zip(string name, params (string Path, byte[] Data)[] files)
    {
        var path = Path.Combine(home.Path, name);
        using var zip = ZipFile.Open(path, ZipArchiveMode.Create);
        foreach (var (entry, data) in files)
        {
            using var stream = zip.CreateEntry(entry).Open();
            stream.Write(data);
        }
        return path;
    }

    /// <summary>zip 包一層、有 README；路徑想跳出去的檔不會被解開</summary>
    [Fact]
    public async Task ImportsZip()
    {
        var zip = Zip("tw-r3-pc.zip", ("README.txt", [1]), ("../../evil.txt", [1]), ("sensevoice/tokens.txt", Encoding.UTF8.GetBytes(Tokens)), ("sensevoice/model.int8.onnx", FakeModel()));
        using var store = Store();
        await store.Import(zip);
        Assert.Null(store.Current.Message);
        Assert.Equal("tw-r3-pc", store.Installed?.Name);
        Assert.Equal(["manifest.sha256", "model.int8.onnx", "tokens.txt"], Directory.GetFiles(Path.GetDirectoryName(Current("x"))!).Select(Path.GetFileName).Order());
        Assert.Empty(Directory.GetFiles(home.Path, "evil.txt", SearchOption.AllDirectories));
        Assert.Empty(Leftovers());
    }

    /// <summary>解開後直接選 .onnx：檔名改過也可以，字表用旁邊那份</summary>
    [Fact]
    public async Task ImportsRenamedOnnx()
    {
        var folder = Folder("a");
        File.Move(Path.Combine(folder, "model.int8.onnx"), Path.Combine(folder, "model.int8 (1).onnx"));
        using var store = Store();
        await store.Import(Path.Combine(folder, "model.int8 (1).onnx"));
        Assert.Null(store.Current.Message);
        Assert.True(File.Exists(Current("model.int8.onnx")));
    }

    /// <summary>不對的檔都要擋下來、說得出原因，而且原本裝好的那份不動</summary>
    [Theory]
    [InlineData("original", "不是台灣版")]
    [InlineData("other", "不是台灣版")]
    [InlineData("cut", "壞了或沒下載完")]
    [InlineData("tokens", "找不到辨識模型")]
    [InlineData("vocabulary", "不是同一份")]
    [InlineData("manifest", "核對不一致")]
    [InlineData("zip", "解壓縮失敗")]
    [InlineData("empty", "找不到辨識模型")]
    [InlineData("load", "載入失敗")]
    public async Task RejectsWrongFiles(string kind, string reason)
    {
        var failing = false;
        using var store = Store(tryLoad: folder => { TaiwanAsrModel.CheckFiles(folder); if (failing) throw new InvalidOperationException(); });
        await store.Import(Folder("good"));
        var before = store.Installed;
        Assert.NotNull(before);
        failing = kind == "load";
        string path;
        if (kind == "zip")
        {
            path = Path.Combine(home.Path, "bad.zip");
            File.WriteAllBytes(path, new byte[500]);
        }
        else if (kind == "empty") path = Directory.CreateDirectory(Path.Combine(home.Path, "nothing")).FullName;
        else path = Folder("bad", kind switch
        {
            "original" => FakeModel(lockedItn: false), "other" => FakeModel("silero_vad"), "cut" => FakeModel()[..3000], "vocabulary" => FakeModel(vocabulary: 25055),
            _ => FakeModel(fill: 9),
        }, kind == "tokens" ? null : Tokens, kind == "manifest" ? $"{Sha([1])}  model.int8.onnx\n{Sha(Encoding.UTF8.GetBytes(Tokens))}  tokens.txt\n" : null);
        await store.Import(path);
        Assert.Equal(TaiwanAsrModel.Step.Failed, store.Current.Step);
        Assert.Contains(reason, store.Current.Message);
        Assert.Equal(before, store.Installed);
        Assert.Equal(FakeModel(), File.ReadAllBytes(Current("model.int8.onnx")));
        Assert.Empty(Leftovers());
    }

    /// <summary>換到一半當機：正在用的那份不見了就把舊的放回來</summary>
    [Fact]
    public async Task RestoresOldModelAfterInterruptedSwap()
    {
        using (var store = Store()) await store.Import(Folder("good"));
        var root = Path.Combine(home.Path, "models", "taiwan-asr");
        Directory.Move(Path.Combine(root, "current"), Path.Combine(root, "old-1"));
        Directory.CreateDirectory(Path.Combine(root, "import-1"));
        using var again = Store();
        Assert.NotNull(again.Installed);
        Assert.Empty(Leftovers());
    }

    // MARK: 清單

    static string Sha256Of(char c) => new(c, 64);

    static string Entry(string? id = null, string family = "sensevoice-sherpa-onnx", int guard = 1, long total = 60, string modelPath = "model.int8.onnx",
        long secondPart = 10, string tokensSha = "", string extra = "") => $"""
        <dict>
          <key>id</key><string>{id ?? "tw-r4"}</string><key>name</key><string>台灣版（第四輪）</string>
          <key>family</key><string>{family}</string><key>guardRevision</key><integer>{guard}</integer>
          <key>published</key><string>2026-12-30</string><key>totalBytes</key><integer>{total}</integer>
          <key>files</key><array>
            <dict><key>path</key><string>{modelPath}</string><key>size</key><integer>50</integer><key>sha256</key><string>{Sha256Of('a')}</string>
              <key>parts</key><array>
                <dict><key>size</key><integer>40</integer><key>sha256</key><string>{Sha256Of('b')}</string></dict>
                <dict><key>size</key><integer>{secondPart}</integer><key>sha256</key><string>{Sha256Of('c')}</string></dict>
              </array></dict>
            <dict><key>path</key><string>tokens.txt</string><key>size</key><integer>10</integer><key>sha256</key><string>{(tokensSha.Length > 0 ? tokensSha : Sha256Of('d'))}</string></dict>{extra}
          </array>
        </dict>
        """;

    static byte[] Catalog(string entries, string latest = "tw-r4", int format = 1) => Encoding.UTF8.GetBytes($"""
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0"><dict><key>format</key><integer>{format}</integer><key>latest</key><string>{latest}</string><key>models</key><array>{entries}</array></dict></plist>
        """);

    [Fact]
    public void ReadsLatestEntry()
    {
        var entry = TaiwanAsrModel.LatestEntry(Catalog(Entry("tw-r3", guard: 0) + Entry()));
        Assert.Equal(("tw-r4", "台灣版（第四輪）"), (entry.Id, entry.Name));
        Assert.Equal([40L, 10L], entry.File("model.int8.onnx").Blobs.Select(b => b.Size));
        Assert.Equal([new TaiwanAsrModel.Blob(10, Sha256Of('d'))], entry.File("tokens.txt").Blobs);
    }

    public static TheoryData<string, byte[]> BadCatalogs => new()
    {
        { "不是清單", Encoding.UTF8.GetBytes("不是清單") },
        { "空的", [] },
        { "格式", Catalog(Entry(), format: 2) },
        { "沒有這一版", Catalog(Entry(), latest: "tw-r9") },
        { "代號", Catalog(Entry("../x"), latest: "../x") },
        { "手機版的模型", Catalog(Entry(family: "sensevoice-small")) },
        { "沒鎖標點", Catalog(Entry(guard: 0)) },
        { "總大小", Catalog(Entry(total: 61)) },
        { "塊的大小", Catalog(Entry(secondPart: 11)) },
        { "路徑跳出去", Catalog(Entry(modelPath: "../model.int8.onnx")) },
        { "少了模型", Catalog(Entry(modelPath: "other.onnx")) },
        { "sha256", Catalog(Entry(tokensSha: "ABC")) },
        { "同一個檔兩次", Catalog(Entry(extra: $"<dict><key>path</key><string>TOKENS.txt</string><key>size</key><integer>1</integer><key>sha256</key><string>{Sha256Of('e')}</string></dict>", total: 61)) },
        { "太大", Catalog(Entry(extra: $"<dict><key>path</key><string>big</string><key>size</key><integer>999999999</integer><key>sha256</key><string>{Sha256Of('e')}</string></dict>", total: 1_000_000_059)) },
    };

    [Theory]
    [MemberData(nameof(BadCatalogs))]
    public void RejectsBadCatalog(string why, byte[] plist)
    {
        var e = Assert.Throws<TaiwanAsrModel.UpdateException>(() => TaiwanAsrModel.LatestEntry(plist));
        Assert.True(e.Kind == TaiwanAsrModel.UpdateFailure.Catalog, why);
    }

    // MARK: 下載、更新

    /// <summary>測試伺服器：清單＋blobs；記下每次要了什麼、User-Agent</summary>
    sealed class ModelServer : IDisposable
    {
        readonly TestServer server = new();
        readonly Dictionary<string, byte[]> blobs = [];
        public byte[] Plist = [];
        public readonly List<string> Requests = [];
        public int CatalogStatus = 200;
        public string? Broken;
        public string Url => server.Url + "/x/desktop.plist";

        public ModelServer() => server.Handle = async context =>
        {
            var path = context.Request.Url!.AbsolutePath;
            lock (Requests) Requests.Add(path + " " + context.Request.UserAgent);
            byte[]? body = path == "/x/desktop.plist" ? Plist : blobs.GetValueOrDefault(Path.GetFileNameWithoutExtension(path));
            context.Response.StatusCode = body is null ? 404 : path.EndsWith("plist") ? CatalogStatus : 200;
            if (body is not null)
            {
                if (Path.GetFileNameWithoutExtension(path) == Broken) body = [.. body.Select(b => (byte)(b ^ 1))];
                await context.Response.OutputStream.WriteAsync(body);
            }
            context.Response.Close();
        };

        /// <summary>發佈一版：模型切成兩塊</summary>
        public string[] Publish(string id, byte[] model, string tokens = Tokens)
        {
            byte[] first = model[..(model.Length / 2)], second = model[(model.Length / 2)..], text = Encoding.UTF8.GetBytes(tokens);
            foreach (var b in new[] { first, second, text }) blobs[Sha(b)] = b;
            static string File(string path, byte[] d, string more = "") =>
                $"<dict><key>path</key><string>{path}</string><key>size</key><integer>{d.Length}</integer><key>sha256</key><string>{Sha(d)}</string>{more}</dict>";
            static string Blob(byte[] d) => $"<dict><key>size</key><integer>{d.Length}</integer><key>sha256</key><string>{Sha(d)}</string></dict>";
            Plist = Catalog($"""
                <dict><key>id</key><string>{id}</string><key>name</key><string>台灣版 {id}</string><key>family</key><string>sensevoice-sherpa-onnx</string>
                <key>guardRevision</key><integer>1</integer><key>totalBytes</key><integer>{model.Length + text.Length}</integer>
                <key>files</key><array>{File("model.int8.onnx", model, $"<key>parts</key><array>{Blob(first)}{Blob(second)}</array>")}{File("tokens.txt", text)}</array></dict>
                """, id);
            return [Sha(first), Sha(second), Sha(text)];
        }

        public void Dispose() => server.Dispose();
    }

    [Fact]
    public async Task DownloadsThenUpdatesOnlyWhatChanged()
    {
        using var server = new ModelServer();
        var first = server.Publish("tw-r3", FakeModel());
        var settings = AppSettings.InMemory();
        settings.Set(TaiwanAsrModel.CatalogKey, server.Url);
        using var store = Store(settings);
        var phases = new List<TaiwanAsrModel.Step>();
        store.Changed += () => { lock (phases) phases.Add(store.Current.Step); };
        await store.CheckForUpdate(manual: true);
        Assert.Null(store.Current.Message);
        Assert.Equal(("tw-r3", "台灣版 tw-r3"), (store.Installed?.Id, store.Installed?.Name));
        Assert.True(store.UpToDate && store.Enabled);
        Assert.Equal(FakeModel(), File.ReadAllBytes(Current("model.int8.onnx")));
        Assert.Contains(TaiwanAsrModel.Step.Downloading, phases);
        Assert.All(server.Requests, r => Assert.EndsWith(" Suikou", r));
        Assert.Equal(first.Select(sha => $"/x/blobs/{sha}.bin Suikou"), server.Requests.Skip(1));

        // 一樣的版本：只看清單
        server.Requests.Clear();
        await store.CheckForUpdate(manual: true);
        Assert.Single(server.Requests);
        Assert.True(store.UpToDate);

        // 新版只換模型：字表直接用舊的；使用者關掉的開關不會被打開
        settings.Set(TaiwanAsrModel.EnabledKey, false);
        server.Requests.Clear();
        var second = server.Publish("tw-r4", FakeModel(fill: 9));
        await store.CheckForUpdate(manual: false);
        Assert.Equal("tw-r4", store.Installed?.Id);
        Assert.Equal(second.Take(2).Select(sha => $"/x/blobs/{sha}.bin Suikou"), server.Requests.Skip(1));
        Assert.False(store.Enabled);
        Assert.Empty(Leftovers());
    }

    /// <summary>匯入的跟清單上的是同一份：不重新下載，只補上版本代號</summary>
    [Fact]
    public async Task ImportedCopyIsRecognized()
    {
        using var server = new ModelServer();
        server.Publish("tw-r3", FakeModel());
        var settings = AppSettings.InMemory();
        settings.Set(TaiwanAsrModel.CatalogKey, server.Url);
        using var store = Store(settings);
        await store.Import(Folder("mine"));
        var key = store.Active?.Key;
        await store.CheckForUpdate(manual: true);
        Assert.Single(server.Requests);
        Assert.Equal("tw-r3", store.Installed?.Id);
        Assert.Equal(key, store.Active?.Key);   // 同一份模型：語音輸入不用重新載入
    }

    /// <summary>下載的內容不對：不換、說原因；已經對的檔留著，下次只抓剩下的</summary>
    [Fact]
    public async Task KeepsOldModelWhenDownloadIsBroken()
    {
        using var server = new ModelServer();
        server.Publish("tw-r3", FakeModel());
        var settings = AppSettings.InMemory();
        settings.Set(TaiwanAsrModel.CatalogKey, server.Url);
        using var store = Store(settings);
        await store.CheckForUpdate(manual: true);
        var blobs = server.Publish("tw-r4", FakeModel(fill: 9), Tokens.Replace('你', '他'));
        server.Broken = blobs[2];
        await store.CheckForUpdate(manual: true);
        Assert.Contains("核對不一致", store.Current.Message);
        Assert.Equal("tw-r3", store.Installed?.Id);
        Assert.Equal(FakeModel(), File.ReadAllBytes(Current("model.int8.onnx")));
        server.Broken = null;
        server.Requests.Clear();
        await store.CheckForUpdate(manual: true);
        Assert.Equal([$"/x/blobs/{blobs[2]}.bin Suikou"], server.Requests.Skip(1));
        Assert.Equal("tw-r4", store.Installed?.Id);
    }

    /// <summary>下載來的模型標記不對（發佈錯檔）：不換</summary>
    [Fact]
    public async Task RejectsUnlockedModelFromCatalog()
    {
        using var server = new ModelServer();
        server.Publish("tw-r3", FakeModel(lockedItn: false));
        var settings = AppSettings.InMemory();
        settings.Set(TaiwanAsrModel.CatalogKey, server.Url);
        using var store = Store(settings);
        await store.CheckForUpdate(manual: true);
        Assert.Contains("不是台灣版", store.Current.Message);
        Assert.Null(store.Installed);
        Assert.False(store.Enabled);
    }

    /// <summary>自動檢查連不上就安靜等下次，使用者按的要說；伺服器回錯誤都要說。訊息裡不能有網址</summary>
    [Fact]
    public async Task QuietOnlyWhenAutomaticAndOffline()
    {
        string url;
        using (var closed = new ModelServer()) url = closed.Url;
        var settings = AppSettings.InMemory();
        settings.Set(TaiwanAsrModel.CatalogKey, url);
        using var store = Store(settings);
        await store.CheckForUpdate(manual: false);
        Assert.Equal(TaiwanAsrModel.Step.Idle, store.Current.Step);
        await store.CheckForUpdate(manual: true);
        Assert.Contains("連不上模型伺服器", store.Current.Message);
        Assert.DoesNotContain("127.0.0.1", store.Current.Message);

        using var server = new ModelServer { CatalogStatus = 503 };
        settings.Set(TaiwanAsrModel.CatalogKey, server.Url);
        await store.CheckForUpdate(manual: false);
        Assert.Contains("503", store.Current.Message);
    }

    /// <summary>自動檢查：裝了、有在用、設了網址，而且距離上次超過 12 小時才看</summary>
    [Fact]
    public async Task ChecksEveryTwelveHoursWhenInUse()
    {
        using var server = new ModelServer();
        server.Publish("tw-r3", FakeModel());
        var settings = AppSettings.InMemory();
        settings.Set(TaiwanAsrModel.CatalogKey, server.Url);
        using var store = Store(settings);
        await store.CheckIfDue(() => true);
        Assert.Empty(server.Requests);   // 還沒裝：要使用者自己按下載
        await store.Import(Folder("mine"));
        await store.CheckIfDue(() => false);
        Assert.Empty(server.Requests);
        await store.CheckIfDue(() => true);
        Assert.Single(server.Requests);
        await store.CheckIfDue(() => true);
        Assert.Single(server.Requests);
        settings.Set(TaiwanAsrModel.LastCheckKey, DateTimeOffset.UtcNow.AddHours(-13).ToUnixTimeSeconds());
        await store.CheckIfDue(() => true);
        Assert.Equal(2, server.Requests.Count);
    }

    /// <summary>清單網址只認 https，沒設就只能匯入</summary>
    [Theory]
    [InlineData(null, false)]
    [InlineData("", false)]
    [InlineData("http://example.com/a.plist", false)]
    [InlineData("file:///C:/a.plist", false)]
    [InlineData("https://example.com/a.plist", true)]
    public void CatalogMustBeHttps(string? url, bool accepted)
    {
        var settings = AppSettings.InMemory();
        settings.Set(TaiwanAsrModel.CatalogKey, url);
        using var store = Store(settings);
        Assert.Equal(accepted, store.HasCatalog);
    }
}

using System.IO.Compression;
using System.Security.Cryptography;
using System.Text.Json;
using System.Text.Json.Serialization;
using Shiyin.Model;
using Shiyin.Services;
using Shiyin.Speech;

namespace Shiyin.Suikou;

/// <summary>
/// 台灣版辨識模型裝在哪、要不要用（docs/dictation.md §4，同 Mac 的 Dictation/TaiwanASRModel.swift；Windows 用 sherpa-onnx 格式：model.int8.onnx＋tokens.txt）。
/// 模型還不公開發佈（tw-asr 的訓練資料授權沒查完），隨口的原始碼又是公開的，所以不寫下載網址。兩種裝法：
/// - 這台設了模型清單網址（設定 dictationTaiwanCatalog，只存在這台，見 TaiwanAsrModel.Update.cs）：從清單下載，之後自動跟著更新。
/// - 沒設：設定裡「匯入模型…」，選 tw-asr 做好的電腦版 zip，或解開後的 model.int8.onnx。
/// 換上之前：兩個檔都在、有 manifest.sha256 就逐檔核對、模型標記對（CheckFiles）、真的載入並辨識得起來；全部過了才換，舊的那份才刪。
/// 裝在 &lt;資料夾&gt;\models\taiwan-asr\current，旁邊 info.json 記版本、名稱、大小、時間。
/// 哪個執行緒都能呼叫；Changed 從背景執行緒發出
/// </summary>
public sealed partial class TaiwanAsrModel : IDisposable
{
    /// <summary>「用台灣版辨識模型」（預設關；第一次裝好、匯入成功時自動打開，同 Mac）</summary>
    public const string EnabledKey = "dictationTaiwanModel";
    public const string ModelFile = "model.int8.onnx", TokensFile = "tokens.txt", ManifestFile = "manifest.sha256";
    public static readonly string[] RequiredFiles = [ModelFile, TokensFile];
    const long MaxBytes = 1_000_000_000;

    public sealed record Info
    {
        /// <summary>清單裡的版本代號（例如 tw-r3）；匯入的沒有</summary>
        [JsonPropertyName("id"), JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)] public string? Id { get; init; }
        [JsonPropertyName("name")] public string Name { get; init; } = "";
        [JsonPropertyName("bytes")] public long Bytes { get; init; }
        [JsonPropertyName("imported")] public DateTimeOffset Imported { get; init; }
        /// <summary>manifest.sha256 本身的 sha256：認得是不是同一份</summary>
        [JsonPropertyName("manifest")] public string Manifest { get; init; } = "";
    }

    public enum Step { Idle, Importing, Checking, Downloading, Failed }

    /// <summary>Fraction 是下載到哪（0～1）；Message 是失敗的原因</summary>
    public sealed record Phase(Step Step, double Fraction = 0, string? Message = null)
    {
        public bool IsBusy => Step is Step.Importing or Step.Checking or Step.Downloading;
    }

    /// <summary>要給使用者看的失敗原因</summary>
    public sealed class ModelException(string message) : Exception(message);

    readonly AppSettings settings;
    readonly HttpClient http;
    readonly string root;
    readonly Action<string> tryLoad;
    readonly Lock gate = new();
    Info? info;
    Phase phase = new(Step.Idle);
    bool upToDate;
    CancellationTokenSource? cancel;

    public event Action? Changed;

    /// <summary>tryLoad：換上之前試載入（測試換成假的，不用真的模型）</summary>
    public TaiwanAsrModel(AppSettings settings, string modelsDirectory, HttpClient http, Action<string>? tryLoad = null)
    {
        this.settings = settings;
        this.http = http;
        root = Path.Combine(modelsDirectory, "taiwan-asr");
        this.tryLoad = tryLoad ?? (directory => Load(directory).Dispose());
        CleanUp();
        info = ReadInfo();
    }

    public string InstalledDirectory => Path.Combine(root, "current");
    string InfoFile => Path.Combine(root, "info.json");

    public Info? Installed { get { lock (gate) return info; } }
    public Phase Current { get { lock (gate) return phase; } }
    /// <summary>最近一次檢查清單的結果：已經是最新版</summary>
    public bool UpToDate { get { lock (gate) return upToDate; } }
    public bool Enabled => settings.Flag(EnabledKey, false);

    /// <summary>驗證用（dictatemodel）：直接用這個資料夾；DebugForceOriginal 強制用原版辨識</summary>
    public string? DebugDirectory { get; private set; }
    public bool DebugForceOriginal { get; private set; }

    public void SetDebug(string? directory, bool forceOriginal)
    {
        DebugDirectory = directory;
        DebugForceOriginal = forceOriginal;
        Changed?.Invoke();
    }

    /// <summary>語音輸入要用的模型資料夾，跟認得是不是同一份的代號；null＝照舊用原版辨識（沒裝、關掉）</summary>
    public (string Directory, string Key)? Active => ActiveWhen(Enabled);

    /// <summary>開關打開、而且裝了模型才有（開會的即時逐字稿有自己的開關）</summary>
    public (string Directory, string Key)? ActiveWhen(bool on)
    {
        if (DebugForceOriginal) return null;
        if (DebugDirectory is { } debug) return (debug, debug);
        return on && Installed is { } i ? (InstalledDirectory, $"{i.Manifest} {i.Imported:O}") : null;
    }

    // MARK: 載入

    /// <summary>
    /// 看模型檔的標記對不對（要在載入前看，原因見 OnnxMetadata）：是 SenseVoice，而且鎖了「不加標點」模式
    /// （tw-asr 發佈時把 with_itn 設成跟 without_itn 一樣）。原版的兩個不一樣，選錯檔會擋在這裡
    /// </summary>
    internal static void CheckFiles(string directory)
    {
        Dictionary<string, string> metadata;
        try { metadata = OnnxMetadata.Read(Path.Combine(directory, ModelFile)); }
        catch (Exception e) when (e is InvalidDataException or IOException)
        {
            throw new ModelException(MeetingLanguages.Ui("模型檔壞了或沒下載完，請重新拿一份。", "The model file is damaged or incomplete. Get a new copy."));
        }
        var locked = metadata.GetValueOrDefault("with_itn") is { Length: > 0 } itn && itn == metadata.GetValueOrDefault("without_itn");
        if (metadata.GetValueOrDefault("model_type") != "sense_voice_ctc" || !locked)
            throw new ModelException(MeetingLanguages.Ui("這不是台灣版的模型，請用 tw-asr 做好的電腦版。", "This isn't the Taiwan model. Use the desktop version made by tw-asr."));
        // 字表跟模型對不上時辨識會出錯
        if (int.TryParse(metadata.GetValueOrDefault("vocab_size"), out var size) && File.ReadLines(Path.Combine(directory, TokensFile)).Count() != size)
            throw new ModelException(MeetingLanguages.Ui("tokens.txt 跟模型不是同一份。", "tokens.txt doesn't belong to this model."));
    }

    /// <summary>檢查標記、載入，先辨識一小段安靜的聲音：確定真的能用，也讓第一次說話不用等暖機</summary>
    public static SenseVoiceRecognizer Load(string directory)
    {
        CheckFiles(directory);
        var files = new SenseVoiceModels(Path.Combine(directory, ModelFile), Path.Combine(directory, TokensFile), "");
        // 整段一次辨識、使用者在等，比即時辨識多用幾個核心（30 秒的錄音 4 個約 0.7 秒）
        var recognizer = new SenseVoiceRecognizer(files, MeetingLanguage.Zh, Math.Clamp(Environment.ProcessorCount - 2, 1, 4), itn: false);
        try
        {
            recognizer.RecognizeRaw(new float[TaiwanAsr.SampleRate]);
            return recognizer;
        }
        catch
        {
            recognizer.Dispose();
            throw;
        }
    }

    // MARK: 匯入、移除

    /// <summary>匯入 zip、資料夾，或解開後的 .onnx（用它旁邊的 tokens.txt）</summary>
    public Task Import(string path) => Run(Step.Importing, token =>
    {
        InStaging(staging =>
        {
            var folder = Path.Combine(staging, "model");
            Directory.CreateDirectory(folder);
            Collect(path, folder);
            token.ThrowIfCancellationRequested();
            Install(folder, Path.GetFileNameWithoutExtension(path.TrimEnd('\\', '/')), null);
        });
        settings.Set(EnabledKey, true);
        return Task.CompletedTask;
    });

    /// <summary>移除（下載、匯入到一半會先停掉）</summary>
    public async Task Remove()
    {
        Task? running;
        lock (gate)
        {
            cancel?.Cancel();
            running = work;
        }
        if (running is not null) await running;
        lock (gate)
        {
            info = null;
            phase = new Phase(Step.Idle);
            upToDate = false;
        }
        // 先發通知讓語音輸入放掉模型，再刪檔
        Changed?.Invoke();
        await Task.Run(() => DeleteFolder(root));
    }

    Task? work;

    /// <summary>一次只做一件（匯入、檢查更新）；失敗的原因放進 Phase。回傳的工作不會丟例外</summary>
    Task Run(Step step, Func<CancellationToken, Task> body, Func<Exception, bool>? quiet = null)
    {
        Task started;
        lock (gate)
        {
            if (phase.IsBusy) return Task.CompletedTask;
            phase = new Phase(step);
            upToDate = false;
            cancel?.Dispose();
            cancel = new CancellationTokenSource();
            var token = cancel.Token;
            started = work = Task.Run(async () =>
            {
                var result = new Phase(Step.Idle);
                try { await body(token); }
                catch (OperationCanceledException) when (token.IsCancellationRequested) { }
                catch (Exception e)
                {
                    // 只記種類：網址、路徑不進紀錄檔（清單網址不公開）
                    Log.Error($"taiwan asr {step} failed: {e.GetType().Name}{(e is UpdateException u ? " " + u.Kind : "")}");
                    if (quiet?.Invoke(e) != true) result = new Phase(Step.Failed, Message: Message(e));
                }
                lock (gate) phase = result;
                Changed?.Invoke();
            });
        }
        Changed?.Invoke();
        return started;
    }

    void InStaging(Action<string> body)
    {
        var staging = Path.Combine(root, "import-" + Guid.NewGuid().ToString("N"));
        Directory.CreateDirectory(staging);
        try { body(staging); }
        finally { DeleteFolder(staging); }
    }

    /// <summary>從 zip、資料夾、.onnx 找出模型，只把要用的檔（含 manifest.sha256）放進 folder：zip 裡其他的檔都不解開</summary>
    static void Collect(string path, string folder)
    {
        if (Path.GetExtension(path).Equals(".zip", StringComparison.OrdinalIgnoreCase))
        {
            try
            {
                using var zip = ZipFile.OpenRead(path);
                // zip 裡多半包一層：找最外層的 model.int8.onnx，最多往下三層
                var model = zip.Entries.Where(e => e.Name == ModelFile && Depth(e.FullName) <= 3).MinBy(e => Depth(e.FullName));
                var prefix = model?.FullName[..^ModelFile.Length];
                foreach (var name in (string[])[.. RequiredFiles, ManifestFile])
                {
                    if (prefix is null || zip.GetEntry(prefix + name) is not { } entry)
                    {
                        if (name != ManifestFile) throw NotFound();
                        continue;
                    }
                    if (entry.Length > MaxBytes) throw NotFound();
                    entry.ExtractToFile(Path.Combine(folder, name));
                }
            }
            catch (InvalidDataException)
            {
                throw new ModelException(MeetingLanguages.Ui("解壓縮失敗，檔案可能沒下載完。", "Couldn't unzip the file. It may be incomplete."));
            }
            return;
        }
        // 直接選 .onnx：檔名改過也沒關係，字表用旁邊那份
        var source = File.Exists(path) ? Path.GetDirectoryName(path)! : FindFolder(path, 0) ?? throw NotFound();
        File.Copy(File.Exists(path) ? path : Path.Combine(source, ModelFile), Path.Combine(folder, ModelFile));
        if (!File.Exists(Path.Combine(source, TokensFile))) throw NotFound();
        File.Copy(Path.Combine(source, TokensFile), Path.Combine(folder, TokensFile));
        if (File.Exists(Path.Combine(source, ManifestFile))) File.Copy(Path.Combine(source, ManifestFile), Path.Combine(folder, ManifestFile));

        static int Depth(string name) => name.Count(c => c is '/' or '\\');
        static ModelException NotFound() =>
            new(MeetingLanguages.Ui("裡面找不到辨識模型（要有 model.int8.onnx 和 tokens.txt）。", "No speech model found (model.int8.onnx and tokens.txt are needed)."));
    }

    static string? FindFolder(string directory, int depth)
    {
        if (File.Exists(Path.Combine(directory, ModelFile))) return directory;
        if (depth >= 3 || !Directory.Exists(directory)) return null;
        return Directory.EnumerateDirectories(directory).Where(d => !Path.GetFileName(d).StartsWith('.')).Order(StringComparer.Ordinal)
            .Select(d => FindFolder(d, depth + 1)).FirstOrDefault(found => found is not null);
    }

    /// <summary>核對 → 試載入 → 換上、寫 info.json。folder 是放好檔案的暫存資料夾（會被搬走）</summary>
    void Install(string folder, string name, string? id)
    {
        var hashes = RequiredFiles.ToDictionary(file => file, file => Sha256(Path.Combine(folder, file)));
        var manifest = Path.Combine(folder, ManifestFile);
        if (File.Exists(manifest))
        {
            var listed = ReadManifest(manifest);
            foreach (var file in RequiredFiles)
                if (listed.GetValueOrDefault(file) != hashes[file])
                    throw new ModelException(MeetingLanguages.Ui($"模型的 {file} 核對不一致，檔案可能壞了或沒下載完。", $"{file} doesn't match its checksum."));
        }
        // 一律自己寫一份只列這兩個檔的：之後拿它跟清單比有沒有新版
        File.WriteAllText(manifest, string.Concat(RequiredFiles.Select(file => $"{hashes[file]}  {file}\n")));
        try { tryLoad(folder); }
        catch (Exception e) when (e is not ModelException)
        {
            Log.Error($"taiwan asr trial load failed: {e.GetType().Name}");
            throw new ModelException(MeetingLanguages.Ui("模型載入失敗，檔案可能壞了。", "The model failed to load. The file may be damaged."));
        }
        var installed = new Info
        {
            Id = id, Name = name, Bytes = RequiredFiles.Sum(file => new FileInfo(Path.Combine(folder, file)).Length),
            Imported = DateTimeOffset.Now, Manifest = Sha256(manifest),
        };
        Swap(folder);
        Save(installed);
    }

    /// <summary>舊的先搬開、新的搬進來，成功才刪舊的；搬到一半失敗就把舊的放回去</summary>
    void Swap(string folder)
    {
        var old = Path.Combine(root, "old-" + Guid.NewGuid().ToString("N"));
        var had = Directory.Exists(InstalledDirectory);
        if (had) Move(InstalledDirectory, old);
        try { Move(folder, InstalledDirectory); }
        catch
        {
            if (had) Move(old, InstalledDirectory);
            throw;
        }
        if (had) DeleteFolder(old);
    }

    /// <summary>剛寫好的檔常被防毒軟體開著掃描，搬資料夾會被拒絕：等一下再試，最多約 5 秒</summary>
    static void Move(string from, string to)
    {
        for (var attempt = 0; ; attempt++)
        {
            try
            {
                Directory.Move(from, to);
                return;
            }
            catch (Exception e) when (e is IOException or UnauthorizedAccessException && attempt < 20) { Thread.Sleep(250); }
        }
    }

    static void DeleteFolder(string folder)
    {
        try { if (Directory.Exists(folder)) Directory.Delete(folder, true); }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException) { Log.Error($"taiwan asr cleanup failed: {e.GetType().Name}"); }
    }

    /// <summary>上次換到一半就關掉（當機、關機）：正在用的那份不見了就把搬開的舊版放回來，其他暫存的刪掉</summary>
    void CleanUp()
    {
        try
        {
            if (!Directory.Exists(root)) return;
            foreach (var old in Directory.GetDirectories(root, "old-*"))
            {
                if (Directory.Exists(InstalledDirectory)) DeleteFolder(old);
                else Directory.Move(old, InstalledDirectory);
            }
            foreach (var staging in Directory.GetDirectories(root, "import-*")) DeleteFolder(staging);
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException) { Log.Error($"taiwan asr cleanup failed: {e.GetType().Name}"); }
    }

    // MARK: 紀錄

    Info? ReadInfo()
    {
        if (RequiredFiles.Any(file => !File.Exists(Path.Combine(InstalledDirectory, file)))) return null;
        try { return JsonSerializer.Deserialize<Info>(File.ReadAllText(InfoFile)); }
        catch (Exception e) when (e is IOException or JsonException or UnauthorizedAccessException)
        {
            Log.Error($"taiwan asr info unreadable: {e.GetType().Name}");
            return null;
        }
    }

    void Save(Info installed)
    {
        var temp = InfoFile + ".tmp";
        File.WriteAllText(temp, JsonSerializer.Serialize(installed));
        File.Move(temp, InfoFile, overwrite: true);
        lock (gate) info = installed;
    }

    /// <summary>manifest.sha256：每行「sha256 空白 檔名」</summary>
    static Dictionary<string, string> ReadManifest(string file)
    {
        var map = new Dictionary<string, string>();
        foreach (var line in File.ReadLines(file))
            if (line.Split((char[]?)null, 2, StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries) is [var sha, var name])
                map[name.TrimStart('*')] = sha.ToLowerInvariant();
        return map;
    }

    static string Sha256(string file)
    {
        using var stream = File.OpenRead(file);
        return Convert.ToHexStringLower(SHA256.HashData(stream));
    }

    static string Message(Exception e) => e switch
    {
        ModelException => e.Message,
        UpdateException { Kind: UpdateFailure.Catalog } => MeetingLanguages.Ui("模型清單的內容不對，先不更新。", "The model list looks wrong, so nothing was updated."),
        UpdateException { Kind: UpdateFailure.Checksum } => MeetingLanguages.Ui("下載的檔核對不一致，下次會重新下載。", "A downloaded file didn't match its checksum and will be downloaded again."),
        HttpRequestException { StatusCode: { } status } => MeetingLanguages.Ui($"模型伺服器回應錯誤（{(int)status}），等一下再試。", $"The model server returned an error ({(int)status})."),
        HttpRequestException or TimeoutException => MeetingLanguages.Ui("連不上模型伺服器，等一下再試。", "Couldn't reach the model server."),
        // 磁碟滿了、檔案被佔用這類：系統的說明比較清楚
        IOException or UnauthorizedAccessException => e.Message,
        _ => MeetingLanguages.Ui("模型沒有裝好，請再試一次。", "The model wasn't installed. Please try again."),
    };

    public void Dispose()
    {
        timer?.Dispose();
        lock (gate) cancel?.Cancel();
    }
}

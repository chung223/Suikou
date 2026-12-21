using System.Globalization;
using System.Net;
using System.Net.Http.Headers;
using System.Security.Cryptography;
using System.Xml;
using System.Xml.Linq;
using Shiyin.Services;

namespace Shiyin.Suikou;

/// <summary>
/// 台灣版辨識模型從清單下載、自動更新（docs/dictation.md §4，同 Mac 的 Dictation/TaiwanASRUpdate.swift）。
/// 清單是 tw-asr 發佈的電腦版（plist，格式跟手機版一樣）。清單網址**不寫在原始碼、紀錄檔、測試**（模型還不公開，隨口的原始碼與安裝檔都公開），
/// 存在這台的設定 dictationTaiwanCatalog；沒設就只能匯入。每個檔放在清單旁邊的 blobs/&lt;sha256&gt;.bin，大檔切成幾塊（parts）。
/// - 什麼時候檢查：語音輸入或開會的即時逐字稿有在用台灣版、已經裝了模型，開著時每 12 小時一次；設定頁「檢查更新」隨時。
/// - 下載：跟目前這版 sha256 一樣的檔直接複製，其他的下載；每一塊、每個檔都核對大小與 sha256。
///   下載中斷，已核對好的檔留在 download-&lt;id&gt;，下次接著抓。
/// - 換上：走跟匯入同一條（核對、看標記、試載入、成功才換掉舊的）。
/// - 只送一般的 GET，不帶任何使用者資料
/// </summary>
public sealed partial class TaiwanAsrModel
{
    public const string CatalogKey = "dictationTaiwanCatalog", LastCheckKey = "dictationTaiwanLastCheck";
    public static readonly TimeSpan CheckInterval = TimeSpan.FromHours(12);
    /// <summary>這麼久沒收到任何資料就當斷線</summary>
    static readonly TimeSpan Stall = TimeSpan.FromSeconds(60);
    /// <summary>電腦版清單的家族；guardRevision 在這份是「鎖了不加標點模式」</summary>
    const string Family = "sensevoice-sherpa-onnx";
    const int MinimumGuardRevision = 1, MaxCatalogBytes = 1 << 20;

    public enum UpdateFailure { Catalog, Checksum }

    public sealed class UpdateException(UpdateFailure kind, string detail) : Exception(detail)
    {
        public UpdateFailure Kind { get; } = kind;
    }

    Timer? timer;

    /// <summary>這台設的清單網址（只認 https；DEBUG 的測試伺服器可以用 http://127.0.0.1）</summary>
    Uri? CatalogUrl => Uri.TryCreate(settings.String(CatalogKey), UriKind.Absolute, out var url)
        && (url.Scheme == Uri.UriSchemeHttps || AllowLocalHttp && url is { Scheme: "http", Host: "127.0.0.1" }) ? url : null;

    internal bool AllowLocalHttp { get; init; }

    /// <summary>設了清單網址：設定頁顯示「下載」「檢查更新」，不顯示「匯入模型…」</summary>
    public bool HasCatalog => CatalogUrl is not null;

    /// <summary>開著時每小時看一次要不要檢查；inUse：語音輸入或開會的即時逐字稿有在用台灣版</summary>
    public void StartAutoUpdate(Func<bool> inUse) =>
        timer ??= new Timer(_ => CheckIfDue(inUse), null, TimeSpan.FromSeconds(30), TimeSpan.FromHours(1));

    internal Task CheckIfDue(Func<bool> inUse)
    {
        if (CatalogUrl is null || Installed is null || Current.IsBusy || !inUse()) return Task.CompletedTask;
        var last = DateTimeOffset.FromUnixTimeSeconds((long)Math.Clamp(settings.Double(LastCheckKey) ?? 0, 0, uint.MaxValue));
        return (DateTimeOffset.UtcNow - last).Duration() < CheckInterval ? Task.CompletedTask : CheckForUpdate(manual: false);
    }

    /// <summary>看清單、有新版就下載換上。manual＝使用者按的（失敗一定顯示；自動的連不上就安靜地等下次）</summary>
    public Task CheckForUpdate(bool manual)
    {
        if (CatalogUrl is not { } catalog) return Task.CompletedTask;
        return Run(Step.Checking, async token =>
        {
            var entry = LatestEntry(await FetchCatalog(catalog, token));
            settings.Set(LastCheckKey, DateTimeOffset.UtcNow.ToUnixTimeSeconds());
            var installed = Installed;
            if (installed is not null && RequiredFiles.All(file => InstalledFiles().GetValueOrDefault(file) == entry.File(file).Sha256))
            {
                Log.Info($"taiwan asr check: {entry.Id} already installed");
                if (installed.Id != entry.Id) Save(installed with { Id = entry.Id, Name = entry.Name });
            }
            else
            {
                Log.Info($"taiwan asr download start: {entry.Id}");
                await Download(entry, new Uri(catalog, "blobs/"), token);
                if (installed is null) settings.Set(EnabledKey, true);
                Log.Info($"taiwan asr installed: {entry.Id}");
            }
            lock (gate) upToDate = true;
        }, quiet: e => !manual && e is HttpRequestException { StatusCode: null } or TimeoutException);
    }

    // MARK: 清單

    public sealed record Blob(long Size, string Sha256);

    public sealed record CatalogFile(string Path, long Size, string Sha256, IReadOnlyList<Blob>? Parts)
    {
        public IReadOnlyList<Blob> Blobs => Parts ?? [new Blob(Size, Sha256)];
    }

    public sealed record CatalogEntry(string Id, string Name, IReadOnlyList<CatalogFile> Files)
    {
        public CatalogFile File(string path) => Files.First(f => f.Path == path);
    }

    async Task<byte[]> FetchCatalog(Uri url, CancellationToken token)
    {
        var output = new MemoryStream();
        await Get(url, MaxCatalogBytes, output, null, token);
        return output.ToArray();
    }

    /// <summary>讀清單、取 latest 那一筆並檢查合不合理（規則同 Mac 的 latestEntry）；不合理整份不用</summary>
    public static CatalogEntry LatestEntry(byte[] plist)
    {
        static UpdateException Bad(string what) => new(UpdateFailure.Catalog, what);
        try
        {
            var catalog = Plist(plist);
            if (Number(catalog["format"]) != 1) throw Bad("format");
            var latest = (string)catalog["latest"];
            var entry = ((List<object>)catalog["models"]).Cast<Dictionary<string, object>>().FirstOrDefault(m => (string)m["id"] == latest) ?? throw Bad("latest");
            if (!IsValidId(latest)) throw Bad("id");
            if ((string)entry["family"] != Family) throw Bad("family");
            if (Number(entry["guardRevision"]) < MinimumGuardRevision) throw Bad("guardRevision");
            var files = new List<CatalogFile>();
            foreach (var file in ((List<object>)entry["files"]).Cast<Dictionary<string, object>>())
            {
                var blob = ReadBlob(file);
                var path = (string)file["path"];
                if (!IsSafePath(path) || files.Any(f => f.Path.Equals(path, StringComparison.OrdinalIgnoreCase))) throw Bad("path");
                IReadOnlyList<Blob>? parts = null;
                if (file.TryGetValue("parts", out var list))
                {
                    parts = [.. ((List<object>)list).Cast<Dictionary<string, object>>().Select(ReadBlob)];
                    if (parts.Count is 0 or > 64 || parts.Sum(p => p.Size) != blob.Size) throw Bad("parts");
                }
                files.Add(new CatalogFile(path, blob.Size, blob.Sha256, parts));
            }
            var total = files.Sum(f => f.Size);
            if (total != Number(entry["totalBytes"]) || total > MaxBytes) throw Bad("totalBytes");
            if (!RequiredFiles.All(required => files.Any(f => f.Path == required))) throw Bad("required");
            return new CatalogEntry(latest, (string)entry["name"], files);
        }
        // 不是 plist、少欄位、型別不對
        catch (Exception e) when (e is XmlException or KeyNotFoundException or InvalidCastException or FormatException or OverflowException or ArgumentException)
        {
            throw Bad(e.GetType().Name);
        }

        static Blob ReadBlob(Dictionary<string, object> d)
        {
            var (size, sha) = (Number(d["size"]), (string)d["sha256"]);
            return size is > 0 and <= MaxBytes && IsSha256(sha) ? new Blob(size, sha) : throw Bad("file");
        }
    }

    static long Number(object value) => (long)value;

    /// <summary>XML 的 plist → 字典、清單、字串、整數（清單只用到這些）</summary>
    static Dictionary<string, object> Plist(byte[] data)
    {
        // DOCTYPE 略過、不解析外部實體
        var options = new XmlReaderSettings { DtdProcessing = DtdProcessing.Ignore, XmlResolver = null };
        using var reader = XmlReader.Create(new MemoryStream(data), options);
        return (Dictionary<string, object>)Value(XDocument.Load(reader).Root?.Elements().FirstOrDefault() ?? throw new FormatException());

        static object Value(XElement element) => element.Name.LocalName switch
        {
            "dict" => element.Elements().Chunk(2).ToDictionary(
                pair => pair is [{ Name.LocalName: "key" } key, _] ? key.Value : throw new FormatException(), pair => Value(pair[1])),
            "array" => element.Elements().Select(Value).ToList(),
            "integer" => long.Parse(element.Value, NumberStyles.AllowLeadingSign, CultureInfo.InvariantCulture),
            "string" or "date" or "real" => element.Value,
            "true" => true,
            "false" => false,
            _ => throw new FormatException(),
        };
    }

    static bool IsValidId(string id) => id.Length is >= 1 and <= 32 && id[0] != '-' && id.All(c => char.IsAsciiLetterOrDigit(c) || c == '-');

    /// <summary>相對路徑，每層是一般的名字（不能空、不能 . 開頭或結尾），只用英數與 ._-，最多 6 層</summary>
    static bool IsSafePath(string path) => path.Length is >= 1 and <= 200 && path.Split('/') is { Length: <= 6 } parts
        && parts.All(p => p.Length > 0 && p[0] != '.' && p[^1] != '.' && p.All(c => char.IsAsciiLetterOrDigit(c) || c is '.' or '_' or '-'));

    static bool IsSha256(string value) => value.Length == 64 && value.All(c => c is >= '0' and <= '9' or >= 'a' and <= 'f');

    // MARK: 下載

    /// <summary>目前裝的這份每個檔的 sha256</summary>
    Dictionary<string, string> InstalledFiles()
    {
        try { return ReadManifest(Path.Combine(InstalledDirectory, ManifestFile)); }
        catch (IOException) { return []; }
    }

    /// <summary>只抓這台要用的兩個檔；清單裡其他的檔不下載</summary>
    async Task Download(CatalogEntry entry, Uri blobs, CancellationToken token)
    {
        var folder = Path.Combine(root, "download-" + entry.Id);
        Directory.CreateDirectory(folder);
        // 別的版本留下的半套下載不要了
        foreach (var old in Directory.GetDirectories(root, "download-*"))
            if (!old.Equals(folder, StringComparison.OrdinalIgnoreCase)) DeleteFolder(old);

        var installed = InstalledFiles();
        var needed = new List<CatalogFile>();
        foreach (var file in RequiredFiles.Select(entry.File))
        {
            var target = Path.Combine(folder, file.Path);
            if (Matches(target, file)) continue;
            var current = Path.Combine(InstalledDirectory, file.Path);
            if (installed.GetValueOrDefault(file.Path) == file.Sha256 && File.Exists(current))
            {
                File.Copy(current, target, overwrite: true);
                if (Matches(target, file)) continue;
            }
            needed.Add(file);
        }

        long total = Math.Max(1, needed.Sum(f => f.Size)), done = 0;
        Progress(0);
        foreach (var file in needed)
        {
            var partial = Path.Combine(folder, file.Path + ".download");
            try
            {
                using (var output = new FileStream(partial, FileMode.Create, FileAccess.Write, FileShare.None, 1 << 16))
                    foreach (var blob in file.Blobs)
                    {
                        var sha = await Get(new Uri(blobs, blob.Sha256 + ".bin"), blob.Size, output, received => Progress((done + received) / (double)total), token);
                        done += blob.Size;
                        if (sha != blob.Sha256) throw new UpdateException(UpdateFailure.Checksum, file.Path);
                    }
                if (!Matches(partial, file)) throw new UpdateException(UpdateFailure.Checksum, file.Path);
                File.Move(partial, Path.Combine(folder, file.Path), overwrite: true);
            }
            catch
            {
                try { File.Delete(partial); } catch (IOException) { }   // 刪不掉沒關係，下次會重寫
                throw;
            }
        }
        token.ThrowIfCancellationRequested();
        lock (gate) phase = new Phase(Step.Importing);
        Changed?.Invoke();
        Install(folder, entry.Name, entry.Id);

        static bool Matches(string path, CatalogFile file) => new FileInfo(path) is { Exists: true } f && f.Length == file.Size && Sha256(path) == file.Sha256;
    }

    /// <summary>每多 1% 才通知一次</summary>
    void Progress(double fraction)
    {
        lock (gate)
        {
            if (phase.Step == Step.Downloading && fraction - phase.Fraction < 0.01) return;
            phase = new Phase(Step.Downloading, Math.Min(1, fraction));
        }
        Changed?.Invoke();
    }

    /// <summary>下載一個檔寫進 output，回傳它的 sha256；超過 limit 就停（伺服器給錯檔），太久沒資料當斷線</summary>
    async Task<string> Get(Uri url, long limit, Stream output, Action<long>? progress, CancellationToken token)
    {
        using var stall = CancellationTokenSource.CreateLinkedTokenSource(token);
        stall.CancelAfter(Stall);
        try
        {
            using var request = new HttpRequestMessage(HttpMethod.Get, url);
            // Cloudflare 會擋沒有 User-Agent 的
            request.Headers.UserAgent.ParseAdd("Suikou");
            request.Headers.CacheControl = new CacheControlHeaderValue { NoCache = true };
            using var response = await http.SendAsync(request, HttpCompletionOption.ResponseHeadersRead, stall.Token);
            if (response.StatusCode != HttpStatusCode.OK) throw new HttpRequestException("status", null, response.StatusCode);
            await using var input = await response.Content.ReadAsStreamAsync(stall.Token);
            using var hash = IncrementalHash.CreateHash(HashAlgorithmName.SHA256);
            var buffer = new byte[1 << 16];
            long received = 0;
            while (true)
            {
                int read;
                try { read = await input.ReadAsync(buffer, stall.Token); }
                catch (IOException e) { throw new HttpRequestException("read", e); }   // 傳到一半斷線（跟寫檔失敗分開）
                if (read == 0) break;
                stall.CancelAfter(Stall);
                received += read;
                if (received > limit) throw new UpdateException(UpdateFailure.Checksum, "size");
                hash.AppendData(buffer, 0, read);
                await output.WriteAsync(buffer.AsMemory(0, read), token);
                progress?.Invoke(received);
            }
            return Convert.ToHexStringLower(hash.GetHashAndReset());
        }
        catch (OperationCanceledException) when (!token.IsCancellationRequested)
        {
            throw new TimeoutException();
        }
    }
}

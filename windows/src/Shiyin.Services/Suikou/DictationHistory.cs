using System.Globalization;
using System.Text.Json;
using System.Text.Json.Serialization;
using Shiyin.Services;

namespace Shiyin.Suikou;

/// <summary>
/// 語音輸入紀錄（docs/dictation.md §6，同 Mac 的 Dictation/DictationHistory.swift）：每次語音輸入打出去的字留在這台電腦，找得回來、可以再複製。
/// 存在資料夾裡的 dictation-history.json（格式同 Mac：id、date（ISO 8601）、kind、text、heard、app，新的在前）；
/// 留 30 天、最多 2000 筆，舊的自動刪。設定裡可以關掉（關掉就不再記，舊的照留到過期或清除）。
/// 不上傳、不進會議資料庫。選字改寫失敗、沒聽到聲音都不記（沒打出任何字）。
/// 哪個執行緒都能呼叫（語音輸入在背景執行緒記、視窗在 UI 執行緒讀）；Changed 也可能從任何執行緒發出
/// </summary>
public sealed class DictationHistory(string file)
{
    public const int KeepDays = 30;
    public const int MaxEntries = 2000;

    public enum Kind { Dictation, Edit }

    public sealed record Entry
    {
        [JsonPropertyName("id")] public string Id { get; init; } = Guid.NewGuid().ToString().ToUpperInvariant();
        [JsonPropertyName("date")] public DateTimeOffset Date { get; init; }
        [JsonPropertyName("kind"), JsonConverter(typeof(KindConverter))] public Kind Kind { get; init; }
        /// <summary>打出去的字</summary>
        [JsonPropertyName("text")] public string Text { get; init; } = "";
        /// <summary>辨識器原本聽到的（跟打出去的一樣就不存）；選字改寫時是說的修改要求</summary>
        [JsonPropertyName("heard"), JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)] public string? Heard { get; init; }
        /// <summary>打在哪個程式（名稱）</summary>
        [JsonPropertyName("app"), JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)] public string? App { get; init; }
    }

    readonly Lock gate = new();
    readonly List<Entry> entries = [];
    bool loaded;
    Task writing = Task.CompletedTask;

    public event Action? Changed;

    /// <summary>新的在前</summary>
    public IReadOnlyList<Entry> Entries
    {
        get
        {
            lock (gate)
            {
                Load();
                return [.. entries];
            }
        }
    }

    /// <summary>第一次用到才讀檔（App 開著但沒用語音輸入就不讀）；讀檔時順便刪過期的</summary>
    void Load()
    {
        if (loaded) return;
        loaded = true;
        try
        {
            if (!File.Exists(file)) return;
            var saved = JsonSerializer.Deserialize<List<Entry>>(File.ReadAllText(file), Json);
            if (saved is not null) entries.AddRange(saved.Where(e => e.Text.Length > 0));
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException or JsonException)
        {
            Log.Error($"dictation history load failed: {e.GetType().Name}");
        }
        if (Prune(DateTimeOffset.Now)) Save();
    }

    public void Add(string text, string? heard, string? app, Kind kind = Kind.Dictation, DateTimeOffset? now = null)
    {
        text = text.Trim();
        if (text.Length == 0) return;
        heard = heard?.Trim();
        var at = now ?? DateTimeOffset.Now;
        lock (gate)
        {
            Load();
            entries.Insert(0, new Entry
            {
                // 存到秒（同 Mac 的 iso8601）
                Date = at.AddTicks(-(at.Ticks % TimeSpan.TicksPerSecond)),
                Kind = kind, Text = text,
                Heard = string.IsNullOrEmpty(heard) || heard == text ? null : heard,
                App = string.IsNullOrWhiteSpace(app) ? null : app,
            });
            Prune(at);
            Save();
        }
        Changed?.Invoke();
    }

    public void Delete(string id)
    {
        lock (gate)
        {
            Load();
            if (entries.RemoveAll(e => e.Id == id) == 0) return;
            Save();
        }
        Changed?.Invoke();
    }

    public void Clear()
    {
        lock (gate)
        {
            loaded = true;
            entries.Clear();
            Write(null);
        }
        Changed?.Invoke();
    }

    /// <summary>搜尋打出去的字、原本聽到的和程式名稱；空白隔開的每個詞都要有（不分大小寫、全形半形，同 Mac 的 localizedStandardContains）</summary>
    public List<Entry> Search(string query)
    {
        var words = query.Split((char[]?)null, StringSplitOptions.RemoveEmptyEntries);
        var all = Entries;
        if (words.Length == 0) return [.. all];
        var compare = CultureInfo.InvariantCulture.CompareInfo;
        const CompareOptions options = CompareOptions.IgnoreCase | CompareOptions.IgnoreNonSpace | CompareOptions.IgnoreWidth | CompareOptions.IgnoreKanaType;
        return [.. all.Where(e =>
        {
            var haystack = string.Join('\n', e.Text, e.Heard ?? "", e.App ?? "");
            return words.All(w => compare.IndexOf(haystack, w, options) >= 0);
        })];
    }

    /// <summary>刪掉超過 30 天、超過 2000 筆的；有刪回 true（呼叫端要拿著 gate）</summary>
    bool Prune(DateTimeOffset now)
    {
        var before = entries.Count;
        var cutoff = now.AddDays(-KeepDays);
        entries.RemoveAll(e => e.Date < cutoff);
        if (entries.Count > MaxEntries) entries.RemoveRange(MaxEntries, entries.Count - MaxEntries);
        return entries.Count != before;
    }

    /// <summary>測試用：刪過期的（同 Mac 的 prune(now:)）</summary>
    public bool PruneNow(DateTimeOffset now)
    {
        lock (gate)
        {
            Load();
            var changed = Prune(now);
            if (changed) Save();
            return changed;
        }
    }

    void Save() => Write(JsonSerializer.Serialize(entries, Json));

    /// <summary>排隊寫（同 Mac）：連續兩次語音輸入的存檔、清除不會互相蓋掉順序；先寫暫存檔再換掉，寫到一半當掉不會壞檔</summary>
    void Write(string? json)
    {
        writing = writing.ContinueWith(_ =>
        {
            try
            {
                if (json is null)
                {
                    File.Delete(file);
                    return;
                }
                Directory.CreateDirectory(Path.GetDirectoryName(file)!);
                var temp = file + ".tmp";
                File.WriteAllText(temp, json);
                File.Move(temp, file, overwrite: true);
            }
            catch (Exception e) when (e is IOException or UnauthorizedAccessException)
            {
                Log.Error($"dictation history save failed: {e.GetType().Name}");
            }
        }, TaskScheduler.Default);
    }

    /// <summary>測試用：等排隊中的存檔寫完</summary>
    public void FlushWrites()
    {
        Task pending;
        lock (gate) pending = writing;
        pending.Wait();
    }

    static readonly JsonSerializerOptions Json = new()
    {
        Encoder = System.Text.Encodings.Web.JavaScriptEncoder.UnsafeRelaxedJsonEscaping,
    };

    /// <summary>kind 存成 Mac 的寫法（dictation、edit）</summary>
    sealed class KindConverter : JsonConverter<Kind>
    {
        public override Kind Read(ref Utf8JsonReader reader, Type type, JsonSerializerOptions options) =>
            reader.GetString() == "edit" ? Kind.Edit : Kind.Dictation;

        public override void Write(Utf8JsonWriter writer, Kind value, JsonSerializerOptions options) =>
            writer.WriteStringValue(value == Kind.Edit ? "edit" : "dictation");
    }
}

using System.Diagnostics;
using System.Text;
using Shiyin.Speech;
using Shiyin.LLM;
using Shiyin.Localization;
using Shiyin.Model;
using Shiyin.Services;
using Shiyin.Services.Capture;

namespace Shiyin.Suikou;

/// <summary>語音輸入的結果怎麼送出去（平台實作：Windows 是剪貼簿＋Ctrl+V）</summary>
public interface IDictationOutput
{
    /// <summary>放進剪貼簿、模擬貼上、0.5 秒後把剪貼簿還原；貼不進去（系統管理員權限的視窗）時只複製</summary>
    Task<DictationOutputResult> Paste(string text);
    /// <summary>只放進剪貼簿（「複製上一次語音輸入」）</summary>
    void Copy(string text);
}

public enum DictationOutputResult { Pasted, CopiedOnly, Failed }

/// <summary>
/// 隨口的語音輸入（docs/dictation.md §2～§6）：按快捷鍵開始聽 → 放開（或點一下模式再按一下）結束 → 等最後一句定稿 →
/// AI 潤飾（6 秒內沒好就用原文）→ 貼到游標。不開會議、不存檔，只在記憶體留最後一次的結果。
/// 狀態可以從任何執行緒讀；Changed 也可能從任何執行緒發出，介面要自己排回 UI 執行緒
/// </summary>
public sealed class DictationService : IDisposable
{
    public const string EnabledKey = "dictationEnabled", PolishKey = "dictationPolish";

    public enum Phase { Idle, Listening, Finishing, Polishing }

    public enum NoticeAction { None, OpenMicrophoneSettings }

    /// <summary>提示框上的一句話，1.5 秒後消失</summary>
    public sealed record Notice(string Text, NoticeAction Action, DateTime Until);

    readonly AppSettings settings;
    readonly ModelStore models;
    readonly LLMClient llm;
    readonly Func<bool> isRecording;
    readonly Func<IEnumerable<string>> glossary;
    readonly Func<string, IAudioSource> microphone;
    readonly IAudioDecoder decoder;
    readonly IDictationOutput output;
    readonly object gate = new();

    SenseVoiceRecognizer? recognizer;
    MeetingLanguage? recognizerLanguage;
    bool loading;
    Session? session;
    Notice? notice;
    Timer? noticeTimer;

    public event Action? Changed;

    public DictationService(AppSettings settings, ModelStore models, LLMClient llm, Func<bool> isRecording, Func<IEnumerable<string>> glossary,
                            Func<string, IAudioSource> microphone, IAudioDecoder decoder, IDictationOutput output)
    {
        this.settings = settings;
        this.models = models;
        this.llm = llm;
        this.isRecording = isRecording;
        this.glossary = glossary;
        this.microphone = microphone;
        this.decoder = decoder;
        this.output = output;
        settings.Changed += key =>
        {
            if (key is EnabledKey or AppSettings.DefaultMeetingLanguageKey) Refresh();
            if (key is EnabledKey or PolishKey or DictationHotKey.SettingKey or AppSettings.ProviderKey) Changed?.Invoke();
        };
        models.Changed += model => { if (model == ModelStore.Model.FastRecognition) Refresh(); };
    }

    // MARK: 設定與狀態

    public bool Enabled => settings.Flag(EnabledKey, false);
    /// <summary>設定的快捷鍵；清掉了是 null</summary>
    public DictationHotKey? HotKey => DictationHotKey.FromSetting(settings.String(DictationHotKey.SettingKey));
    /// <summary>辨識器載入好了（模型下載完、開關打開）</summary>
    public bool Ready { get { lock (gate) return recognizer is not null; } }
    /// <summary>快捷鍵要不要登記：功能打開、有設快捷鍵、辨識器準備好（§3、§4）</summary>
    public bool HotKeyActive => Enabled && HotKey is not null && Ready;
    public ModelStore.State ModelState => models.StateOf(ModelStore.Model.FastRecognition);

    public Phase Current { get { lock (gate) return session?.Phase ?? Phase.Idle; } }
    /// <summary>點一下模式（持續聽，再按一下才結束）</summary>
    public bool TapMode { get { lock (gate) return session?.TapMode ?? false; } }
    /// <summary>聽的時候目前的文字（定稿＋暫定）</summary>
    public string Text { get { lock (gate) return session?.Display() ?? ""; } }
    /// <summary>最近一格的音量（0～1）</summary>
    public float Level { get { lock (gate) return session?.Level.Current ?? 0; } }
    /// <summary>最後一次的結果（潤飾後），只在記憶體</summary>
    public string? LastResult { get; private set; }
    public Notice? CurrentNotice { get { lock (gate) return notice is { } n && n.Until > DateTime.UtcNow ? n : null; } }

    /// <summary>潤飾不能用的原因；null 是能用（§5）</summary>
    public string? PolishUnavailable
    {
        get
        {
            var provider = settings.Provider;
            if (provider is LLMProvider.Claude or LLMProvider.Codex or LLMProvider.Antigravity or LLMProvider.Enterprise)
                return L.T("潤飾要用自己的 API 金鑰（命令列工具太慢）");
            if (provider == LLMProvider.None || settings.SummarizerProblem is { Kind: not SummarizerProblemKind.Paused })
                return L.T("先在整理工具設定 AI 服務");
            return null;
        }
    }

    /// <summary>設定頁的「AI 潤飾」開關：沒設過時能用就開</summary>
    public bool PolishSetting => settings.String(PolishKey) is null ? PolishUnavailable is null : settings.Flag(PolishKey, true);
    /// <summary>這次真的會潤飾</summary>
    public bool PolishEnabled => PolishUnavailable is null && PolishSetting;

    /// <summary>語音輸入的語言：會議語言的預設值（§4）</summary>
    MeetingLanguage Language => settings.DefaultMeetingLanguage;

    // MARK: 辨識器

    /// <summary>
    /// 打開語音輸入時先載入辨識器並一直留著；模型還沒下載就開始下載，下載完再載入（§4）。關掉時釋放（約 240 MB）
    /// </summary>
    public void Refresh()
    {
        SenseVoiceRecognizer? release = null;
        var load = false;
        var language = Language;
        lock (gate)
        {
            if (!Enabled)
            {
                if (session is null) (release, recognizer, recognizerLanguage) = (recognizer, null, null);
            }
            else if (!models.IsInstalled(ModelStore.Model.FastRecognition)) models.AutoStart(ModelStore.Model.FastRecognition);
            else if ((recognizer is null || recognizerLanguage != language) && !loading && session is null)
            {
                loading = true;
                load = true;
            }
        }
        release?.Dispose();
        if (release is not null) Changed?.Invoke();
        if (!load) return;
        Task.Run(() =>
        {
            SenseVoiceRecognizer? loaded = null;
            try
            {
                var clock = Stopwatch.StartNew();
                loaded = new SenseVoiceRecognizer(Files(), language, 2);
                Log.Info($"dictation recognizer loaded in {clock.ElapsedMilliseconds} ms");
            }
            catch (Exception e)
            {
                Log.Error($"dictation recognizer failed: {e.GetType().Name}");
            }
            SenseVoiceRecognizer? old;
            lock (gate)
            {
                loading = false;
                old = recognizer;
                recognizer = loaded ?? recognizer;
                recognizerLanguage = loaded is null ? recognizerLanguage : language;
                if (loaded is null) old = null;
            }
            old?.Dispose();
            Changed?.Invoke();
            // 載入中設定又變了（關掉、換語言）：再看一次
            if (loaded is not null && (!Enabled || Language != language)) Refresh();
        });
    }

    SenseVoiceModels Files()
    {
        var files = ModelStore.FastRecognition.Files;
        return new SenseVoiceModels(models.PathOf(files[0]), models.PathOf(files[1]), models.PathOf(files[2]));
    }

    // MARK: 快捷鍵

    /// <summary>按下快捷鍵（Windows 的鍵盤掛鉤，在背景執行緒）</summary>
    public void KeyDown()
    {
        Session? stop = null;
        lock (gate)
        {
            if (session is { Phase: Phase.Listening, TapMode: true }) stop = session;
            else if (session is not null) return;   // 收尾、潤飾中：忽略這一下（§2，不排隊）
        }
        if (stop is not null)
        {
            Stop();
            return;
        }
        Begin(null, byKey: true, tap: false, paste: true, outputPath: null);
    }

    /// <summary>放開快捷鍵：不到 0.35 秒是點一下（持續聽），否則結束</summary>
    public void KeyUp()
    {
        bool tap;
        lock (gate)
        {
            if (session is not { Phase: Phase.Listening, ByKey: true, TapMode: false } s) return;
            tap = DictationTiming.IsTap(s.Held.Elapsed);
            if (tap) s.TapMode = true;
        }
        if (tap) Changed?.Invoke();
        else Stop();
    }

    // MARK: 開始、結束、取消

    /// <summary>dictate start：等於點一下（持續聽，到 Stop 才結束）</summary>
    public string? Start() => Begin(null, byKey: false, tap: true, paste: true, outputPath: null);

    /// <summary>
    /// 開始聽。file 不是 null 時用音檔當麥克風（dictatefile）；回傳不能開始的原因（null 是開始了）
    /// </summary>
    string? Begin(string? file, bool byKey, bool tap, bool paste, string? outputPath, double speed = 1, TaskCompletionSource<Result>? done = null)
    {
        if (isRecording())
        {
            Show(L.T("錄音中，語音輸入先暫停"));
            return "recording";
        }
        Session s;
        lock (gate)
        {
            if (session is not null) return "busy";
            if (recognizer is null) return "not ready";
            var source = file is null ? microphone(settings.InputDevice) : new FileSource(file, speed, decoder);
            s = new Session(recognizer, Files(), source) { ByKey = byKey, TapMode = tap, Paste = paste, Done = done };
            session = s;
            notice = null;
        }
        s.Live.Volatile += text => { lock (gate) s.Volatile = text; Changed?.Invoke(); };
        s.Live.Final += (_, _, text) => { lock (gate) { s.Finals.Add(text); s.Volatile = ""; } Changed?.Invoke(); };
        s.Source.OnSamples = samples =>
        {
            lock (gate) s.Level.Feed(samples);
            lock (s.Samples) s.Samples.AddRange(samples);
            s.Live.Feed(samples);
        };
        if (s.Source is FileSource fileSource) fileSource.OnEnded = () => Task.Run(() => Stop(s));
        Changed?.Invoke();
        // WasapiSource.Start 最多等 10 秒，不在呼叫的執行緒（鍵盤掛鉤、UI）做
        Task.Run(() =>
        {
            try
            {
                s.Source.Start();
                s.Limit = new Timer(_ => Stop(s), null, DictationTiming.MaxLength, Timeout.InfiniteTimeSpan);
            }
            catch (Exception e)
            {
                Log.Error($"dictation capture failed: {e.GetType().Name}");
                Abandon(s);
                if (e is CaptureException { AccessDenied: true }) Show(L.T("拾音沒有麥克風權限"), NoticeAction.OpenMicrophoneSettings);
                else Show(e.Message);
                s.Done?.TrySetResult(new Result("", 0, "capture"));
            }
        });
        return null;
    }

    /// <summary>結束聽（放開、再按一下、dictate stop、到 5 分鐘、音檔送完），照常輸出</summary>
    public void Stop()
    {
        Session? s;
        lock (gate) s = session;
        if (s is not null) Stop(s);
    }

    void Stop(Session s)
    {
        lock (gate)
        {
            if (session != s || s.Phase != Phase.Listening) return;
            s.Phase = Phase.Finishing;
            s.Ended.Restart();
        }
        Changed?.Invoke();
        s.Limit?.Dispose();
        Task.Run(() => Finish(s));
    }

    /// <summary>取消（Esc、提示框的「取消」、dictate cancel、開始錄會議）：不打任何字</summary>
    public void Cancel()
    {
        Session? s;
        lock (gate)
        {
            s = session;
            if (s is null || s.Phase != Phase.Listening) return;
        }
        Abandon(s);
        s.Done?.TrySetResult(new Result("", 0, "cancelled"));
        Changed?.Invoke();
    }

    void Abandon(Session s)
    {
        lock (gate)
        {
            if (session == s) session = null;
        }
        s.Limit?.Dispose();
        Task.Run(() =>
        {
            try { s.Source.Stop(); } catch (Exception e) { Log.Error($"dictation stop failed: {e.GetType().Name}"); }
            s.Live.Dispose();
        });
    }

    // MARK: 收尾 → 潤飾 → 輸出

    /// <summary>dictatefile 的結果：文字、從音檔送完到結果出來的秒數；Error 是沒有開始、取消</summary>
    public sealed record Result(string Text, double Seconds, string? Error = null, bool Polished = false, bool PolishFailed = false)
    {
        /// <summary>潤飾前的辨識結果、等最後一句定稿花的秒數</summary>
        public string Recognized { get; init; } = "";
        public double FinalSeconds { get; init; }
        /// <summary>DEBUG 的 --set debugDictationCompare=YES：整段錄音再辨識一次的結果與秒數（決定要不要整段重辨識用，§4、§11）</summary>
        public string? Whole { get; init; }
        public double WholeSeconds { get; init; }
    }

    /// <summary>dictatefile：用音檔當麥克風跑完整流程；paste 是 false 時不貼，只回傳結果</summary>
    public Task<Result> RunFile(string path, bool paste, double speed)
    {
        var done = new TaskCompletionSource<Result>(TaskCreationOptions.RunContinuationsAsynchronously);
        if (Begin(path, byKey: false, tap: true, paste, outputPath: null, speed, done) is { } error) done.TrySetResult(new Result("", 0, error));
        return done.Task;
    }

    async Task Finish(Session s)
    {
        var result = new Result("", 0);
        try
        {
            try { s.Source.Stop(); } catch (Exception e) { Log.Error($"dictation stop failed: {e.GetType().Name}"); }
            // 等最後一句定稿，最多 3 秒；逾時就用目前有的（定稿＋暫定）
            var finished = Task.Run(s.Live.Finish);
            var inTime = await Task.WhenAny(finished, Task.Delay(DictationTiming.FinalWait)) == finished;
            string text;
            bool heard;
            lock (gate)
            {
                text = inTime ? Join(s.Finals) : s.Display();
                heard = s.Level.Heard;
            }
            text = text.Trim();
            var finalSeconds = s.Ended.Elapsed.TotalSeconds;
            string? whole = null;
            var wholeSeconds = 0.0;
            if (settings.Flag("debugDictationCompare", false))
            {
                var clock = Stopwatch.StartNew();
                float[] all;
                lock (s.Samples) all = [.. s.Samples];
                whole = s.Recognizer.Recognize(all);
                wholeSeconds = clock.Elapsed.TotalSeconds;
            }
            Log.Info($"dictation finished: {s.Samples.Count / 16000.0:0.0}s audio, peak {s.Level.Peak:0.00}, {text.Length} chars, final in time {inTime}");
            if (!heard || text.Length == 0)
            {
                Show(L.T("沒聽到聲音"));
                result = new Result("", s.Ended.Elapsed.TotalSeconds);
                return;
            }
            var language = Language;
            text = settings.Script(text, language);
            var recognized = text;
            var polished = false;
            var polishFailed = false;
            if (PolishEnabled && DictationPrompt.ShouldPolish(text))
            {
                lock (gate) s.Phase = Phase.Polishing;
                Changed?.Invoke();
                if (await Polish(text, language) is { } better)
                {
                    text = better;
                    polished = true;
                }
                else polishFailed = true;
            }
            LastResult = text;
            if (s.Paste)
            {
                var pasted = await output.Paste(text);
                if (pasted != DictationOutputResult.Pasted) Show(L.T("已複製，按 Ctrl+V 貼上"));
                else if (polishFailed) Show(L.T("潤飾失敗，已輸入原文"));
            }
            else if (polishFailed) Show(L.T("潤飾失敗，已輸入原文"));
            result = new Result(text, s.Ended.Elapsed.TotalSeconds, null, polished, polishFailed)
            {
                Recognized = recognized, FinalSeconds = finalSeconds, Whole = whole, WholeSeconds = wholeSeconds,
            };
        }
        catch (Exception e)
        {
            Log.Error($"dictation failed: {e.GetType().Name}");
            result = new Result("", s.Ended.Elapsed.TotalSeconds, e.GetType().Name);
        }
        finally
        {
            lock (gate) if (session == s) session = null;
            s.Live.Dispose();
            s.Done?.TrySetResult(result);
            Changed?.Invoke();
        }
    }

    /// <summary>AI 潤飾：6 秒逾時、不重試；失敗、逾時、結果不像樣都回 null（用原文）</summary>
    async Task<string?> Polish(string text, MeetingLanguage language)
    {
        var clock = Stopwatch.StartNew();
        using var timeout = new CancellationTokenSource(DictationTiming.PolishTimeout);
        try
        {
            ApiRequest.NoRetry.Value = true;
            var terms = DictationPrompt.Glossary(glossary());
            var (system, prompt) = DictationPrompt.Build(text, terms, language == MeetingLanguage.Zh, settings.SimplifiedChinese(language));
            var call = llm.GenerateJson(settings.Provider, settings.Model, system, prompt, DictationPrompt.Format, timeout.Token);
            // 後端沒照取消也不等：最多 6 秒
            var first = await Task.WhenAny(call, Task.Delay(DictationTiming.PolishTimeout + TimeSpan.FromMilliseconds(200)));
            if (first != call)
            {
                _ = call.ContinueWith(t => _ = t.Exception, TaskScheduler.Default);
                Log.Info("dictation polish timed out");
                return null;
            }
            var json = await call;
            var result = DictationPrompt.ReadResult(json, text);
            Log.Info($"dictation polish {(result is null ? "rejected" : "done")} in {clock.ElapsedMilliseconds} ms");
            return result;
        }
        catch (Exception e)
        {
            Log.Info($"dictation polish failed in {clock.ElapsedMilliseconds} ms: {e.GetType().Name}");
            return null;
        }
    }

    /// <summary>把每一句接起來：前後都是英數字時中間空一格，其他直接接</summary>
    public static string Join(IEnumerable<string> parts)
    {
        var text = new StringBuilder();
        foreach (var raw in parts)
        {
            var part = raw.Trim();
            if (part.Length == 0) continue;
            if (text.Length > 0 && char.IsAsciiLetterOrDigit(text[^1]) && char.IsAsciiLetterOrDigit(part[0])) text.Append(' ');
            text.Append(part);
        }
        return text.ToString();
    }

    // MARK: 提示

    public void Show(string text, NoticeAction action = NoticeAction.None)
    {
        var shown = new Notice(text, action, DateTime.UtcNow + TimeSpan.FromSeconds(action == NoticeAction.None ? 1.5 : 5));
        lock (gate)
        {
            notice = shown;
            noticeTimer?.Dispose();
            noticeTimer = new Timer(_ =>
            {
                lock (gate) if (notice == shown) notice = null;
                Changed?.Invoke();
            }, null, shown.Until - DateTime.UtcNow, Timeout.InfiniteTimeSpan);
        }
        Changed?.Invoke();
    }

    public void ClearNotice()
    {
        lock (gate) notice = null;
        Changed?.Invoke();
    }

    /// <summary>「複製上一次語音輸入」</summary>
    public bool CopyLast()
    {
        if (LastResult is not { Length: > 0 } last) return false;
        output.Copy(last);
        return true;
    }

    public void Dispose()
    {
        Cancel();
        lock (gate)
        {
            recognizer?.Dispose();
            recognizer = null;
            noticeTimer?.Dispose();
        }
    }

    sealed class Session(SenseVoiceRecognizer recognizer, SenseVoiceModels files, IAudioSource source)
    {
        public IAudioSource Source { get; } = source;
        public SenseVoiceRecognizer Recognizer { get; } = recognizer;
        public LiveTranscriber Live { get; } = new(recognizer, files);
        public DictationLevel Level { get; } = new();
        public List<float> Samples { get; } = [];
        public List<string> Finals { get; } = [];
        public string Volatile { get; set; } = "";
        public Phase Phase { get; set; } = Phase.Listening;
        public bool ByKey { get; init; }
        public bool TapMode { get; set; }
        public bool Paste { get; init; }
        public TaskCompletionSource<Result>? Done { get; init; }
        public Stopwatch Held { get; } = Stopwatch.StartNew();
        public Stopwatch Ended { get; } = new();
        public Timer? Limit { get; set; }

        public string Display() => Join([.. Finals, Volatile]);
    }
}

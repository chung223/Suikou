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

/// <summary>語音輸入要問這台電腦的事（平台實作：Windows 是 Shiyin.Platform.Windows 的 DictationContext，§5）</summary>
public interface IDictationContext
{
    /// <summary>前景程式（看程式調語氣）；認不出來、是隨口自己時回 null</summary>
    AppTone.Target? Foreground();
    /// <summary>前景程式目前選取的文字（選一段字、用說的改）；沒選字、讀不到回 null。在背景執行緒呼叫</summary>
    string? Selection();
    /// <summary>一個漢字帶聲調的拼音（照詞彙表修專有名詞）；讀不到回 null</summary>
    string? Reading(string han);
}

/// <summary>
/// 隨口的語音輸入（docs/dictation.md §2～§6）：按快捷鍵開始聽 → 放開（或點一下模式再按一下）結束 → 等最後一句定稿 →
/// AI 潤飾（6 秒內沒好就用原文）→ 貼到游標。不開會議、不存檔，只在記憶體留最後一次的結果。
/// 狀態可以從任何執行緒讀；Changed 也可能從任何執行緒發出，介面要自己排回 UI 執行緒
/// </summary>
public sealed partial class DictationService : IDisposable
{
    public const string EnabledKey = "dictationEnabled", PolishKey = "dictationPolish";
    /// <summary>照詞彙表修專有名詞和英文詞、選一段字用說的改、看程式調語氣（§5，同 Mac，沒設過都是開）</summary>
    public const string FixTermsKey = "dictationFixTerms", VoiceEditKey = "dictationVoiceEdit", AppToneKey = "dictationAppTone";
    /// <summary>留語音輸入紀錄（§6，同 Mac，沒設過是開）</summary>
    public const string HistoryKey = "dictationHistory";

    public enum Phase { Idle, Listening, Finishing, Polishing }

    public enum NoticeAction { None, OpenMicrophoneSettings }

    /// <summary>提示框上的一句話，1.5 秒後消失。Problem：出錯的提示，提示框會輕搖一下（§12）</summary>
    public sealed record Notice(string Text, NoticeAction Action, DateTime Until, bool Problem = false);

    readonly AppSettings settings;
    readonly ModelStore models;
    readonly LLMClient llm;
    readonly Func<bool> isRecording;
    readonly Func<IEnumerable<string>> glossary;
    readonly Func<string, IAudioSource> microphone;
    readonly IAudioDecoder decoder;
    readonly IDictationOutput output;
    readonly IDictationContext? context;
    /// <summary>語音輸入紀錄（§6）；null 是不記（測試）</summary>
    public DictationHistory? History { get; }
    readonly object gate = new();

    /// <summary>台灣版辨識模型裝在哪、要不要用（§4）；null 是不用（測試）</summary>
    public TaiwanAsrModel? Taiwan { get; }

    SenseVoiceRecognizer? recognizer;
    MeetingLanguage? recognizerLanguage;
    bool loading;
    /// <summary>台灣版的辨識器；taiwanKey 是載入的（或載入失敗的）那一份</summary>
    SenseVoiceRecognizer? taiwanRecognizer;
    string? taiwanKey;
    bool taiwanLoading;
    /// <summary>換掉的辨識器：正在說話的那次可能還要用，等它結束才釋放</summary>
    readonly List<SenseVoiceRecognizer> retired = [];
    bool disposed;
    Session? session;
    Notice? notice;
    Timer? noticeTimer;

    public event Action? Changed;

    public DictationService(AppSettings settings, ModelStore models, LLMClient llm, Func<bool> isRecording, Func<IEnumerable<string>> glossary,
                            Func<string, IAudioSource> microphone, IAudioDecoder decoder, IDictationOutput output, IDictationContext? context = null,
                            DictationHistory? history = null, TaiwanAsrModel? taiwan = null)
    {
        this.settings = settings;
        this.models = models;
        this.llm = llm;
        this.isRecording = isRecording;
        this.glossary = glossary;
        this.microphone = microphone;
        this.decoder = decoder;
        this.output = output;
        this.context = context;
        History = history;
        Taiwan = taiwan;
        settings.Changed += key =>
        {
            if (key is EnabledKey or AppSettings.DefaultMeetingLanguageKey) Refresh();
            if (key is TaiwanAsrModel.EnabledKey) RefreshTaiwan();
            if (key is EnabledKey or PolishKey or DictationHotKey.SettingKey or AppSettings.ProviderKey or TaiwanAsrModel.EnabledKey or TaiwanAsrModel.CatalogKey)
                Changed?.Invoke();
        };
        if (taiwan is not null) taiwan.Changed += () =>
        {
            RefreshTaiwan();
            Changed?.Invoke();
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

    /// <summary>AI 能用（DEBUG 的假 AI 也算，dictatellm）</summary>
    bool CanPolish => PolishUnavailable is null || DebugGenerate is not null;
    /// <summary>設定頁的「AI 潤飾」開關：沒設過時能用就開</summary>
    public bool PolishSetting => settings.String(PolishKey) is null ? CanPolish : settings.Flag(PolishKey, true);
    /// <summary>這次真的會潤飾</summary>
    public bool PolishEnabled => CanPolish && PolishSetting;
    public bool FixTerms => settings.Flag(FixTermsKey, true);
    public bool VoiceEdit => settings.Flag(VoiceEditKey, true);
    public bool AppToneEnabled => settings.Flag(AppToneKey, true);
    public bool HistoryEnabled => settings.Flag(HistoryKey, true);

    /// <summary>
    /// 「選一段字、用說的改」不能用的原因；null 是能用（§5，同 Mac 的 DictationEditor.unavailableReason）：
    /// 跟潤飾不一樣，命令列工具（agy、Claude Code、Codex）也可以（使用者 12-20 定：選字改寫是特地叫的，等久一點可以接受）
    /// </summary>
    public string? EditUnavailable
    {
        get
        {
            var provider = settings.Provider;
            if (!provider.UsesApiKey() && !provider.IsCli()) return L.T("先在整理工具設定 AI 服務");
            return settings.SummarizerProblem is { Kind: not SummarizerProblemKind.Paused } ? L.T("先在整理工具設定 AI 服務") : null;
        }
    }

    /// <summary>改寫最多等多久：API 金鑰 12 秒、命令列工具 30 秒（同 Mac）；逾時會停掉那個程序</summary>
    TimeSpan EditTimeout => settings.Provider.IsCli() ? DictationTiming.EditCliTimeout : DictationTiming.EditTimeout;
    /// <summary>這次是「選了字、用說的改」：提示框說「說要怎麼改選取的字」「改寫中…」</summary>
    public bool Editing { get { lock (gate) return session?.EditTarget is not null; } }

    /// <summary>DEBUG 驗證用（dictatellm）：不叫真的 AI，(system, prompt) → 回的文字；null＝用設定的 AI</summary>
    public Func<string, string, Task<string>>? DebugGenerate { get; set; }
    /// <summary>DEBUG 驗證用（dictateterms）：加在詞彙表後面，不寫進資料庫</summary>
    public IReadOnlyList<string> DebugTerms { get; set; } = [];

    /// <summary>詞彙表（自己的＋公司的＋驗證用的），去重、最多 200 個（同 Mac 的 DictationPolisher.glossary）</summary>
    List<string> Terms() => DictationPrompt.Glossary(glossary().Concat(DebugTerms));

    /// <summary>語音輸入的語言：會議語言的預設值（§4）</summary>
    MeetingLanguage Language => settings.DefaultMeetingLanguage;

    // MARK: 辨識器

    /// <summary>
    /// 打開語音輸入時先載入辨識器並一直留著；模型還沒下載就開始下載，下載完再載入（§4）。關掉時釋放（約 240 MB）
    /// </summary>
    public void Refresh()
    {
        RefreshTaiwan();
        SenseVoiceRecognizer? release = null;
        var load = false;
        var language = Language;
        lock (gate)
        {
            if (disposed) return;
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
            Retire(old);
            Changed?.Invoke();
            // 載入中設定又變了（關掉、換語言）：再看一次
            if (loaded is not null && (!Enabled || Language != language)) Refresh();
        });
    }

    /// <summary>釋放換掉的辨識器；正在說話就先留著，結束後（Refresh）再放</summary>
    void Retire(SenseVoiceRecognizer? old)
    {
        List<SenseVoiceRecognizer> release;
        lock (gate)
        {
            if (old is not null) retired.Add(old);
            if (session is not null && !disposed) return;
            release = [.. retired];
            retired.Clear();
        }
        foreach (var recognizer in release) recognizer.Dispose();
    }

    /// <summary>台灣版在用（載入好了，放開快捷鍵後會用它）</summary>
    public bool TaiwanReady { get { lock (gate) return taiwanRecognizer is not null; } }
    /// <summary>裝了也打開了，但載入失敗：照舊用原版辨識，設定頁要說</summary>
    public bool TaiwanFailed { get { lock (gate) return taiwanKey is not null && taiwanRecognizer is null && !taiwanLoading; } }

    /// <summary>
    /// 照設定載入或放掉台灣版（§4）：語音輸入開著、語言是中文、裝了也打開才載入，跟原版一樣一直留著（再多約 240 MB）；
    /// 開會的即時逐字稿要用時也載入，錄完、語音輸入沒在用就放掉（DictationService.Live.cs）。
    /// 正在說話時不動，結束後再看一次；換了新版先載好新的才放掉舊的
    /// </summary>
    void RefreshTaiwan()
    {
        Retire(null);
        if (Taiwan is null) return;
        SenseVoiceRecognizer? release = null;
        string directory, key;
        lock (gate)
        {
            if (disposed || taiwanLoading || session is not null) return;
            var active = (Enabled && Language == MeetingLanguage.Zh ? Taiwan.Active : null) ?? (liveUsers > 0 ? Taiwan.ActiveWhen(true) : null);
            if (active?.Key == taiwanKey) return;
            if (active is null) (release, taiwanRecognizer, taiwanKey) = (taiwanRecognizer, null, null);
            else taiwanLoading = true;
            (directory, key) = active ?? ("", "");
        }
        if (key.Length == 0)
        {
            release?.Dispose();
            Changed?.Invoke();
            return;
        }
        Task.Run(() =>
        {
            SenseVoiceRecognizer? loaded = null;
            try
            {
                var clock = Stopwatch.StartNew();
                loaded = TaiwanAsrModel.Load(directory);
                Log.Info($"dictation taiwan recognizer loaded in {clock.ElapsedMilliseconds} ms");
            }
            catch (Exception e)
            {
                Log.Error($"dictation taiwan recognizer failed: {e.GetType().Name}");
            }
            SenseVoiceRecognizer? old;
            lock (gate)
            {
                taiwanLoading = false;
                old = taiwanRecognizer;
                (taiwanRecognizer, taiwanKey) = (loaded, key);
                if (disposed) (old, taiwanRecognizer) = (loaded, null);
            }
            Retire(old);
            Changed?.Invoke();
            RefreshTaiwan();   // 載入中設定又變了（關掉、換一份）：再看一次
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
    string? Begin(string? file, bool byKey, bool tap, bool paste, string? outputPath, double speed = 1, TaskCompletionSource<Result>? done = null,
                  string? debugSelection = null, AppTone.Target? debugApp = null)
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
            s = new Session(recognizer, Files(), source)
            {
                ByKey = byKey, TapMode = tap, Paste = paste, Done = done, Taiwan = Language == MeetingLanguage.Zh && Taiwan?.Active is not null ? taiwanRecognizer : null,
            };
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
        // 按下那一刻的前景程式與選取的文字（§5）：UI Automation 可能慢，不在鍵盤掛鉤的執行緒讀
        s.Context = Task.Run(() => ReadContext(s, debugSelection, debugApp));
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
                if (e is CaptureException { AccessDenied: true }) Show(L.T("拾音沒有麥克風權限"), NoticeAction.OpenMicrophoneSettings, problem: true);
                else Show(e.Message, problem: true);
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
            Refresh();   // 說話時沒處理的設定變更（關掉、換語言、換模型）
        });
    }

    // MARK: 收尾 → 潤飾 → 輸出

    /// <summary>dictatefile 的結果：文字、從音檔送完到結果出來的秒數；Error 是沒有開始、取消</summary>
    public sealed record Result(string Text, double Seconds, string? Error = null, bool Polished = false, bool PolishFailed = false)
    {
        /// <summary>潤飾前的辨識結果、等最後一句定稿花的秒數</summary>
        public string Recognized { get; init; } = "";
        /// <summary>照詞彙表修完專有名詞、英文詞的（潤飾、改寫拿到的）</summary>
        public string Fixed { get; init; } = "";
        /// <summary>這次是選了字、用說的改</summary>
        public bool Edited { get; init; }
        /// <summary>按下那一刻的前景程式（執行檔名稱）</summary>
        public string? App { get; init; }
        public double FinalSeconds { get; init; }
        /// <summary>DEBUG 的 --set debugDictationCompare=YES：整段錄音再辨識一次的結果與秒數（決定要不要整段重辨識用，§4、§11）</summary>
        public string? Whole { get; init; }
        public double WholeSeconds { get; init; }
        /// <summary>原版辨識的字；台灣版的字（還沒搬標點；沒用台灣版是 null），辨識花的毫秒、原版收尾後還等了它多久</summary>
        public string System { get; init; } = "";
        public string? Taiwan { get; init; }
        public double TaiwanMs { get; init; }
        public double TaiwanWaitMs { get; init; }
    }

    /// <summary>整段錄音送台灣版辨識（§4）；太短、太長、失敗回空字串，照用原版的</summary>
    static (string Text, double Ms) RecognizeTaiwan(SenseVoiceRecognizer recognizer, Session s)
    {
        float[] samples;
        lock (s.Samples) samples = [.. s.Samples];
        if (!TaiwanAsr.Accepts(samples.Length)) return ("", 0);
        var clock = Stopwatch.StartNew();
        try { return (TaiwanAsr.Clean(recognizer.RecognizeRaw(samples)), clock.Elapsed.TotalMilliseconds); }
        catch (Exception e)
        {
            Log.Error($"dictation taiwan failed: {e.GetType().Name}");
            return ("", clock.Elapsed.TotalMilliseconds);
        }
    }

    /// <summary>
    /// dictatefile：用音檔當麥克風跑完整流程；paste 是 false 時不貼，只回傳結果。
    /// select：當成選了這段字（走改寫）；app：當成前景程式（看程式調語氣），都是驗證用
    /// </summary>
    public Task<Result> RunFile(string path, bool paste, double speed, string? select = null, AppTone.Target? app = null)
    {
        var done = new TaskCompletionSource<Result>(TaskCreationOptions.RunContinuationsAsynchronously);
        if (Begin(path, byKey: false, tap: true, paste, outputPath: null, speed, done, select, app) is { } error) done.TrySetResult(new Result("", 0, error));
        return done.Task;
    }

    async Task Finish(Session s)
    {
        var result = new Result("", 0);
        try
        {
            try { s.Source.Stop(); } catch (Exception e) { Log.Error($"dictation stop failed: {e.GetType().Name}"); }
            bool heard;
            lock (gate) heard = s.Level.Heard;
            // 台灣版：整段錄音跟等原版收尾同時辨識（很小聲就不送）
            var taiwan = heard && s.Taiwan is { } model ? Task.Run(() => RecognizeTaiwan(model, s)) : null;
            // 等最後一句定稿，最多 3 秒；逾時就用目前有的（定稿＋暫定）
            var finished = Task.Run(s.Live.Finish);
            var inTime = await Task.WhenAny(finished, Task.Delay(DictationTiming.FinalWait)) == finished;
            string text;
            lock (gate) text = inTime ? Join(s.Finals) : s.Display();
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
            var language = Language;
            text = settings.Script(text, language);
            // 台灣版的字換上去、原版的標點搬過來；辨識出空的（失敗、太短太長）就照用原版的（§4，同 Mac）
            var original = text;
            var (taiwanText, taiwanMs) = taiwan is null ? ("", 0) : await taiwan;
            var taiwanWaitMs = taiwan is null ? 0 : (s.Ended.Elapsed.TotalSeconds - finalSeconds) * 1000;
            if (heard && taiwanText.Length > 0)
            {
                taiwanText = settings.Script(language.Profile.FixScript(taiwanText), language);
                text = original.Length == 0 ? taiwanText : PunctuationTransfer.Apply(original, taiwanText);
            }
            Log.Info($"dictation finished: {s.Samples.Count / 16000.0:0.0}s audio, peak {s.Level.Peak:0.00}, {text.Length} chars, final in time {inTime}"
                + (taiwan is null ? "" : $", taiwan {taiwanMs:0} ms"));
            if (!heard || text.Length == 0)
            {
                Show(L.T("沒聽到聲音"), problem: true);
                result = new Result("", s.Ended.Elapsed.TotalSeconds) { System = original, Taiwan = taiwan is null ? null : taiwanText };
                return;
            }
            var recognized = text;
            // 先在本機照詞彙表修專有名詞（同音字）與英文詞（拼錯、大小寫、空格），潤飾拿到的就是對的寫法；沒開潤飾也照樣修（§5，同 Mac）
            if (FixTerms)
            {
                var terms = Terms();
                var english = EnglishTermFix.Apply(text, terms, EnglishTermFix.BundledIsEnglishWord).Text;
                text = context is null ? english : ChineseTermFix.Apply(english, terms, context.Reading).Text;
            }
            var fixedText = text;
            var (editTarget, target) = await ContextOf(s);
            if (editTarget is not null)
            {
                result = await DeliverEdit(s, editTarget, text, language, target) with { Recognized = recognized, Fixed = fixedText, FinalSeconds = finalSeconds };
                return;
            }
            var polished = false;
            var polishFailed = false;
            if (PolishEnabled && DictationPrompt.ShouldPolish(text))
            {
                lock (gate) s.Phase = Phase.Polishing;
                Changed?.Invoke();
                var rule = AppToneEnabled && target is not null ? AppTone.Rule(target) : null;
                if (await Polish(text, language, rule) is { } better)
                {
                    text = better;
                    polished = true;
                }
                else polishFailed = true;
            }
            LastResult = text;
            Record(text, recognized, target, DictationHistory.Kind.Dictation);
            if (s.Paste)
            {
                var pasted = await output.Paste(text);
                if (pasted != DictationOutputResult.Pasted) Show(L.T("已複製，按 Ctrl+V 貼上"));
                else if (polishFailed) Show(L.T("潤飾失敗，已輸入原文"), problem: true);
            }
            else if (polishFailed) Show(L.T("潤飾失敗，已輸入原文"), problem: true);
            result = new Result(text, s.Ended.Elapsed.TotalSeconds, null, polished, polishFailed)
            {
                Recognized = recognized, Fixed = fixedText, FinalSeconds = finalSeconds, Whole = whole, WholeSeconds = wholeSeconds,
                App = target?.Exe, System = original, Taiwan = taiwan is null ? null : taiwanText, TaiwanMs = taiwanMs, TaiwanWaitMs = taiwanWaitMs,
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
            Refresh();   // 說話時沒處理的設定變更（關掉、換語言、換模型）
        }
    }

    /// <summary>AI 潤飾：6 秒逾時、不重試；失敗、逾時、結果不像樣都回 null（用原文）。appRule：看程式調語氣的第 8 條</summary>
    async Task<string?> Polish(string text, MeetingLanguage language, string? appRule)
    {
        var (system, prompt) = DictationPrompt.Build(text, Terms(), language == MeetingLanguage.Zh, settings.SimplifiedChinese(language), appRule);
        var json = await Generate("polish", system, prompt, DictationTiming.PolishTimeout);
        return json is null ? null : DictationPrompt.ReadResult(json, text);
    }

    /// <summary>選了字：說的話當修改要求，AI 改好貼上取代選取的文字；失敗就什麼都不打，原文不動（§5，同 Mac 的 deliverEdit）</summary>
    async Task<Result> DeliverEdit(Session s, string selection, string instruction, MeetingLanguage language, AppTone.Target? target)
    {
        lock (gate) s.Phase = Phase.Polishing;
        Changed?.Invoke();
        var (system, prompt) = DictationPrompt.BuildEdit(selection, instruction, Terms(), language == MeetingLanguage.Zh, settings.SimplifiedChinese(language));
        var json = await Generate("edit", system, prompt, EditTimeout);
        if ((json is null ? null : DictationPrompt.ReadEdit(json, selection, instruction)) is not { } edited)
        {
            Show(L.T("改寫失敗，原文沒動"), problem: true);
            return new Result("", s.Ended.Elapsed.TotalSeconds, null, false, true) { Edited = true };
        }
        LastResult = edited;
        Record(edited, instruction, target, DictationHistory.Kind.Edit);
        if (s.Paste && await output.Paste(edited) != DictationOutputResult.Pasted) Show(L.T("已複製，按 Ctrl+V 貼上"));
        return new Result(edited, s.Ended.Elapsed.TotalSeconds, null, true) { Edited = true };
    }

    /// <summary>呼叫設定的 AI（JSON，只有 text 欄位）：不重試、逾時就算失敗；回 JSON，失敗回 null</summary>
    async Task<string?> Generate(string purpose, string system, string prompt, TimeSpan limit)
    {
        var clock = Stopwatch.StartNew();
        using var timeout = new CancellationTokenSource(limit);
        try
        {
            if (DebugGenerate is { } fake)
                return System.Text.Json.JsonSerializer.Serialize(new Dictionary<string, string> { ["text"] = await fake(system, prompt) });
            ApiRequest.NoRetry.Value = true;
            var call = llm.GenerateJson(settings.Provider, settings.Model, system, prompt, DictationPrompt.Format, timeout.Token);
            // 後端沒照取消也不等
            var first = await Task.WhenAny(call, Task.Delay(limit + TimeSpan.FromMilliseconds(200)));
            if (first != call)
            {
                _ = call.ContinueWith(t => _ = t.Exception, TaskScheduler.Default);
                Log.Info($"dictation {purpose} timed out");
                return null;
            }
            var json = await call;
            Log.Info($"dictation {purpose} done in {clock.ElapsedMilliseconds} ms");
            return json;
        }
        catch (Exception e)
        {
            Log.Info($"dictation {purpose} failed in {clock.ElapsedMilliseconds} ms: {e.GetType().Name}");
            return null;
        }
    }

    /// <summary>按下那一刻的前景程式與選取的文字；選取只在「選一段字、用說的改」開著、改寫能用、不超過 4000 字時算（同 Mac）</summary>
    void ReadContext(Session s, string? debugSelection, AppTone.Target? debugApp)
    {
        AppTone.Target? app = null;
        string? selection = null;
        try
        {
            app = debugApp ?? context?.Foreground();
            if (debugSelection is not null) selection = debugSelection;
            else if (VoiceEdit && EditUnavailable is null && context?.Selection() is { Length: > 0 and <= DictationPrompt.MaxSelection } selected)
                selection = selected;
        }
        catch (Exception e)
        {
            Log.Error($"dictation context failed: {e.GetType().Name}");
        }
        lock (gate)
        {
            s.Target = app;
            s.EditTarget = selection;
        }
        if (selection is not null) Changed?.Invoke();
    }

    /// <summary>打出去的字記進語音輸入紀錄（設定關掉就不記；heard：原本聽到的，改寫時是說的修改要求）</summary>
    void Record(string text, string heard, AppTone.Target? target, DictationHistory.Kind kind)
    {
        if (History is null || !HistoryEnabled) return;
        try { History.Add(text, heard, target?.Name, kind); }
        catch (Exception e) { Log.Error($"dictation history failed: {e.GetType().Name}"); }
    }

    /// <summary>收尾時拿按下那一刻讀到的；讀太久（程式沒回應）就當沒選字、認不出程式</summary>
    async Task<(string? Selection, AppTone.Target? App)> ContextOf(Session s)
    {
        if (s.Context is { } task) await Task.WhenAny(task, Task.Delay(DictationTiming.ContextWait));
        lock (gate) return (s.EditTarget, s.Target);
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

    public void Show(string text, NoticeAction action = NoticeAction.None, bool problem = false)
    {
        var shown = new Notice(text, action, DateTime.UtcNow + TimeSpan.FromSeconds(action == NoticeAction.None ? 1.5 : 5), problem);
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
            disposed = true;
            recognizer?.Dispose();
            recognizer = null;
            taiwanRecognizer?.Dispose();
            taiwanRecognizer = null;
            noticeTimer?.Dispose();
        }
    }

    sealed class Session(SenseVoiceRecognizer recognizer, SenseVoiceModels files, IAudioSource source)
    {
        public IAudioSource Source { get; } = source;
        public SenseVoiceRecognizer Recognizer { get; } = recognizer;
        /// <summary>這次要用的台灣版辨識器；null 是照舊用原版的</summary>
        public SenseVoiceRecognizer? Taiwan { get; init; }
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
        /// <summary>按下那一刻讀的前景程式與選取（ReadContext）；EditTarget 不是 null＝這次是改寫</summary>
        public Task? Context { get; set; }
        public string? EditTarget { get; set; }
        public AppTone.Target? Target { get; set; }

        public string Display() => Join([.. Finals, Volatile]);
    }
}

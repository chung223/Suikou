using Shiyin.App;
using Shiyin.Platform;
using Shiyin.Services;

namespace Shiyin.Suikou;

/// <summary>
/// 把語音輸入接到 App（docs/dictation.md）：服務、鍵盤掛鉤、剪貼簿貼上、提示框。App.OnLaunched 呼叫一次 Start，結束時 Dispose。
/// 放在自己的檔案，上游的 Program.cs 只多兩、三行
/// </summary>
public sealed class DictationHost : IDisposable
{
    public static DictationHost? Current { get; private set; }

    public DictationService Service { get; }
    public DictationKeyboardHook Hook { get; } = new();
    public ClipboardPaste Output { get; } = new();
    public VoiceInputWindow Window { get; }
    /// <summary>語音輸入紀錄（§6）：資料夾裡的 dictation-history.json</summary>
    public DictationHistory History { get; }
    /// <summary>台灣版辨識模型（§4）：匯入、更新、裝在 models\taiwan-asr</summary>
    public TaiwanAsrModel Taiwan { get; }
    readonly AppHost host;
    DictationHistoryWindow? historyWindow;

    DictationHost(AppHost host)
    {
        this.host = host;
        History = new DictationHistory(Path.Combine(host.Paths.Home, "dictation-history.json"));
        Taiwan = new TaiwanAsrModel(host.Settings, host.Paths.Models, host.Http);
        Service = new DictationService(host.Settings, host.Models, host.Llm, () => host.Recorder.IsRecording,
            // 詞庫：自己的詞彙表＋公司詞彙表合併（同 JobRunner.GlossaryTerms）
            () => host.Enterprise.Glossary.Merged(host.Db.Glossary().Select(t => t.Term)),
            device => new WasapiSource(WasapiSource.Kind.Microphone, device), host.Decoder, Output, new DictationContext(), History, Taiwan);
        Window = new VoiceInputWindow(host, Service);
        Hook.Pressed += Service.KeyDown;
        Hook.Released += Service.KeyUp;
        Hook.Escape += Service.Cancel;
        Service.Changed += Sync;
        // 開始錄會議：聽到一半的語音輸入取消（麥克風、辨識器都給會議用，避免把開會內容打出去，§3）
        host.Recorder.Started += Service.Cancel;
        Service.Refresh();
        Taiwan.StartAutoUpdate(() => Service.Enabled && Taiwan.Enabled);
        Sync();
    }

    public static DictationHost Start(AppHost host) => Current ??= new DictationHost(host);

    /// <summary>快捷鍵功能打開、模型好了才裝掛鉤；聽的時候攔 Esc</summary>
    void Sync()
    {
        Hook.Chord = Service.HotKeyActive ? Service.HotKey : null;
        Hook.CaptureEscape = Service.Current == DictationService.Phase.Listening;
    }

    /// <summary>打開「語音輸入紀錄」視窗（系統匣選單、設定頁的「打開紀錄」）；開著就拉到前面</summary>
    public void ShowHistory()
    {
        if (historyWindow is null)
        {
            historyWindow = new DictationHistoryWindow(host.Settings, History, Output.Copy);
            historyWindow.Window.Closed += (_, _) => historyWindow = null;
            // 同 Mac 560 × 640，最小 460 × 420
            WindowPlacement.Center(historyWindow.Window, 560, 640);
            WindowPlacement.MinimumSize(historyWindow.Window, 460, 420);
        }
        historyWindow.Window.Activate();
    }

    /// <summary>開著的紀錄視窗（DEBUG 的 snapxaml history 用）</summary>
    public Microsoft.UI.Xaml.Window? HistoryWindow => historyWindow?.Window;

    public void Dispose()
    {
        // 視窗開著時 Exit() 之後程序不會結束（同 Program.Quit 關設定、說明那段）
        historyWindow?.Window.Close();
        Hook.Dispose();
        Taiwan.Dispose();
        Service.Dispose();
        Output.Dispose();
        Window.Close();
    }
}

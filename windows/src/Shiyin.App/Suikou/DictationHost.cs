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

    DictationHost(AppHost host)
    {
        Service = new DictationService(host.Settings, host.Models, host.Llm, () => host.Recorder.IsRecording,
            // 詞庫：自己的詞彙表＋公司詞彙表合併（同 JobRunner.GlossaryTerms）
            () => host.Enterprise.Glossary.Merged(host.Db.Glossary().Select(t => t.Term)),
            device => new WasapiSource(WasapiSource.Kind.Microphone, device), host.Decoder, Output, new DictationContext());
        Window = new VoiceInputWindow(host, Service);
        Hook.Pressed += Service.KeyDown;
        Hook.Released += Service.KeyUp;
        Hook.Escape += Service.Cancel;
        Service.Changed += Sync;
        // 開始錄會議：聽到一半的語音輸入取消（麥克風、辨識器都給會議用，避免把開會內容打出去，§3）
        host.Recorder.Started += Service.Cancel;
        Service.Refresh();
        Sync();
    }

    public static DictationHost Start(AppHost host) => Current ??= new DictationHost(host);

    /// <summary>快捷鍵功能打開、模型好了才裝掛鉤；聽的時候攔 Esc</summary>
    void Sync()
    {
        Hook.Chord = Service.HotKeyActive ? Service.HotKey : null;
        Hook.CaptureEscape = Service.Current == DictationService.Phase.Listening;
    }

    public void Dispose()
    {
        Hook.Dispose();
        Service.Dispose();
        Output.Dispose();
        Window.Close();
    }
}

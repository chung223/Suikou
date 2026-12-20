using System.Collections.Concurrent;
using System.Runtime.InteropServices;
using Shiyin.Services;

namespace Shiyin.Suikou;

/// <summary>
/// 語音輸入的輸出（docs/dictation.md §6）：記下剪貼簿原本的內容 → 放入結果 → SendInput 送 Ctrl+V → 0.5 秒後還原。
/// 放結果與還原時加上 Windows 剪貼簿歷程（Win+V）、雲端剪貼簿不收的標記；還原前看剪貼簿序號，使用者這 0.5 秒自己複製了別的就不還原。
/// 前景是系統管理員權限的視窗時 SendInput 會被擋（而且不會回報失敗）：不送按鍵，只把結果留在剪貼簿。
/// 剪貼簿要有擁有者視窗，所有動作都在一條自己的執行緒（有一個 message-only 視窗）上做
/// </summary>
public sealed class ClipboardPaste : IDictationOutput, IDisposable
{
    readonly BlockingCollection<Action> work = [];
    readonly Thread thread;
    IntPtr window;

    /// <summary>有些剪貼簿格式是 GDI 物件、不是記憶體，複製不了也不需要（同樣的圖另有 CF_DIB）</summary>
    static readonly HashSet<uint> Skipped = [2, 3, 9, 14, 0x80, 0x82, 0x83, 0x8E];
    /// <summary>剪貼簿原本的內容超過這麼大就不備份那個格式（避免卡住）</summary>
    const long MaxBackup = 64L * 1024 * 1024;

    static readonly uint Exclude = RegisterClipboardFormat("ExcludeClipboardContentFromMonitorProcessing");
    static readonly uint History = RegisterClipboardFormat("CanIncludeInClipboardHistory");
    static readonly uint Cloud = RegisterClipboardFormat("CanUploadToCloudClipboard");

    public ClipboardPaste()
    {
        using var ready = new ManualResetEventSlim();
        thread = new Thread(() =>
        {
            // HWND_MESSAGE（-3）：看不見、只收訊息的視窗，當剪貼簿的擁有者
            window = CreateWindowEx(0, "STATIC", "SuikouClipboard", 0, 0, 0, 0, 0, -3, IntPtr.Zero, IntPtr.Zero, IntPtr.Zero);
            ready.Set();
            foreach (var job in work.GetConsumingEnumerable())
            {
                try { job(); }
                catch (Exception e) { Log.Error($"clipboard failed: {e.GetType().Name}"); }
            }
        }) { IsBackground = true, Name = "dictation-clipboard" };
        thread.SetApartmentState(ApartmentState.STA);
        thread.Start();
        ready.Wait(TimeSpan.FromSeconds(5));
    }

    public void Dispose() => work.CompleteAdding();

    Task<T> Run<T>(Func<T> job)
    {
        var done = new TaskCompletionSource<T>(TaskCreationOptions.RunContinuationsAsynchronously);
        work.Add(() =>
        {
            try { done.SetResult(job()); }
            catch (Exception e) { done.SetException(e); }
        });
        return done.Task;
    }

    public void Copy(string text) => _ = Run(() => Write([(CfUnicodeText, Utf16(text))], transient: false));

    public async Task<DictationOutputResult> Paste(string text)
    {
        // 放開快捷鍵時修飾鍵可能還按著（Ctrl+Alt 慢一點放）：等放開再送 Ctrl+V，最多 1 秒，不然會變成 Ctrl+Alt+V
        for (var i = 0; i < 50 && AnyModifierHeld(); i++) await Task.Delay(20);
        var elevated = ForegroundIsElevated();
        var (backup, sequence) = await Run(() =>
        {
            var saved = Backup();
            if (!Write([(CfUnicodeText, Utf16(text))], transient: true)) return ((List<(uint, byte[])>?)null, 0u);
            return (saved, GetClipboardSequenceNumber());
        });
        if (backup is null) return DictationOutputResult.Failed;
        if (elevated)
        {
            Log.Info("dictation paste skipped: foreground is elevated");
            return DictationOutputResult.CopiedOnly;
        }
        var inputs = new[]
        {
            DictationKeyboardHook.Key(VkControl, false), DictationKeyboardHook.Key(VkV, false),
            DictationKeyboardHook.Key(VkV, true), DictationKeyboardHook.Key(VkControl, true),
        };
        var sent = DictationKeyboardHook.SendInput((uint)inputs.Length, inputs, Marshal.SizeOf<DictationKeyboardHook.Input>());
        if (sent != inputs.Length)
        {
            Log.Error($"dictation paste SendInput sent {sent}: {Marshal.GetLastWin32Error()}");
            return DictationOutputResult.CopiedOnly;
        }
        await Task.Delay(DictationTiming.RestoreClipboard);
        await Run(() =>
        {
            // 這 0.5 秒裡剪貼簿被別人（使用者自己複製）改過就不還原
            if (GetClipboardSequenceNumber() != sequence)
            {
                Log.Info("dictation clipboard changed by someone else, not restored");
                return false;
            }
            return Write(backup, transient: true);
        });
        return DictationOutputResult.Pasted;
    }

    // MARK: 剪貼簿

    bool Open()
    {
        for (var i = 0; i < 20; i++)
        {
            if (OpenClipboard(window)) return true;
            Thread.Sleep(15);
        }
        Log.Error("dictation clipboard busy");
        return false;
    }

    /// <summary>剪貼簿目前每個格式的內容（記憶體型的）；剪貼簿打不開時回空的</summary>
    List<(uint Format, byte[] Data)> Backup()
    {
        var result = new List<(uint, byte[])>();
        if (!Open()) return result;
        try
        {
            uint format = 0;
            while ((format = EnumClipboardFormats(format)) != 0)
            {
                if (Skipped.Contains(format)) continue;
                var handle = GetClipboardData(format);
                if (handle == IntPtr.Zero) continue;
                var size = (long)GlobalSize(handle);
                if (size <= 0 || size > MaxBackup) continue;
                var pointer = GlobalLock(handle);
                if (pointer == IntPtr.Zero) continue;
                try
                {
                    var data = new byte[size];
                    Marshal.Copy(pointer, data, 0, (int)size);
                    result.Add((format, data));
                }
                finally { GlobalUnlock(handle); }
            }
        }
        finally { CloseClipboard(); }
        return result;
    }

    /// <summary>清掉剪貼簿、放入這些格式；transient 時加上「剪貼簿歷程、雲端剪貼簿不要收」的標記</summary>
    bool Write(IReadOnlyList<(uint Format, byte[] Data)> formats, bool transient)
    {
        if (!Open()) return false;
        try
        {
            EmptyClipboard();
            foreach (var (format, data) in formats) Set(format, data);
            if (transient)
            {
                Set(Exclude, [0, 0, 0, 0]);
                Set(History, [0, 0, 0, 0]);
                Set(Cloud, [0, 0, 0, 0]);
            }
            return true;
        }
        finally { CloseClipboard(); }
    }

    static void Set(uint format, byte[] data)
    {
        var handle = GlobalAlloc(GmemMoveable, (UIntPtr)Math.Max(1, data.Length));
        if (handle == IntPtr.Zero) return;
        var pointer = GlobalLock(handle);
        Marshal.Copy(data, 0, pointer, data.Length);
        GlobalUnlock(handle);
        // 成功後記憶體歸系統管；失敗要自己放掉
        if (SetClipboardData(format, handle) == IntPtr.Zero) GlobalFree(handle);
    }

    static byte[] Utf16(string text) => System.Text.Encoding.Unicode.GetBytes(text + "\0");

    // MARK: 前景視窗、修飾鍵

    static bool AnyModifierHeld() =>
        DictationKeyboardHook.Held(0x10) || DictationKeyboardHook.Held(0x11) || DictationKeyboardHook.Held(0x12) ||
        DictationKeyboardHook.Held(0x5B) || DictationKeyboardHook.Held(0x5C);

    /// <summary>前景視窗是系統管理員權限（而隨口不是）：SendInput 會被擋。看不出來（打不開它的權杖）也當作是</summary>
    public static bool ForegroundIsElevated()
    {
        if (IsElevated(GetCurrentProcess()) == true) return false;
        var foreground = GetForegroundWindow();
        if (foreground == IntPtr.Zero) return false;
        GetWindowThreadProcessId(foreground, out var pid);
        if (pid == Environment.ProcessId) return false;
        var process = OpenProcess(ProcessQueryLimitedInformation, false, pid);
        if (process == IntPtr.Zero) return true;
        try { return IsElevated(process) ?? true; }
        finally { CloseHandle(process); }
    }

    static bool? IsElevated(IntPtr process)
    {
        if (!OpenProcessToken(process, TokenQuery, out var token)) return null;
        try
        {
            return GetTokenInformation(token, TokenElevation, out var elevation, sizeof(int), out _) ? elevation != 0 : null;
        }
        finally { CloseHandle(token); }
    }

    // MARK: Win32

    const uint CfUnicodeText = 13, GmemMoveable = 0x2, ProcessQueryLimitedInformation = 0x1000, TokenQuery = 0x8;
    const int TokenElevation = 20;
    const ushort VkControl = 0x11, VkV = 0x56;

    [DllImport("user32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    static extern IntPtr CreateWindowEx(int exStyle, string className, string windowName, int style, int x, int y, int width, int height,
                                        nint parent, IntPtr menu, IntPtr instance, IntPtr param);

    [DllImport("user32.dll", SetLastError = true)]
    static extern bool OpenClipboard(IntPtr owner);

    [DllImport("user32.dll")]
    static extern bool CloseClipboard();

    [DllImport("user32.dll")]
    static extern bool EmptyClipboard();

    [DllImport("user32.dll")]
    static extern uint EnumClipboardFormats(uint format);

    [DllImport("user32.dll")]
    static extern IntPtr GetClipboardData(uint format);

    [DllImport("user32.dll")]
    static extern IntPtr SetClipboardData(uint format, IntPtr data);

    [DllImport("user32.dll")]
    static extern uint GetClipboardSequenceNumber();

    [DllImport("user32.dll", CharSet = CharSet.Unicode)]
    static extern uint RegisterClipboardFormat(string name);

    [DllImport("kernel32.dll")]
    static extern IntPtr GlobalAlloc(uint flags, UIntPtr bytes);

    [DllImport("kernel32.dll")]
    static extern IntPtr GlobalLock(IntPtr handle);

    [DllImport("kernel32.dll")]
    static extern bool GlobalUnlock(IntPtr handle);

    [DllImport("kernel32.dll")]
    static extern UIntPtr GlobalSize(IntPtr handle);

    [DllImport("kernel32.dll")]
    static extern IntPtr GlobalFree(IntPtr handle);

    [DllImport("user32.dll")]
    static extern IntPtr GetForegroundWindow();

    [DllImport("user32.dll")]
    static extern uint GetWindowThreadProcessId(IntPtr hwnd, out uint pid);

    [DllImport("kernel32.dll")]
    static extern IntPtr GetCurrentProcess();

    [DllImport("kernel32.dll", SetLastError = true)]
    static extern IntPtr OpenProcess(uint access, bool inherit, uint pid);

    [DllImport("advapi32.dll", SetLastError = true)]
    static extern bool OpenProcessToken(IntPtr process, uint access, out IntPtr token);

    [DllImport("advapi32.dll", SetLastError = true)]
    static extern bool GetTokenInformation(IntPtr token, int infoClass, out int info, int length, out int returned);

    [DllImport("kernel32.dll")]
    static extern bool CloseHandle(IntPtr handle);
}

using System.Runtime.InteropServices;
using Shiyin.Services;

namespace Shiyin.Suikou;

/// <summary>
/// 語音輸入的快捷鍵（docs/dictation.md §2、§11）：RegisterHotKey 只有按下、沒有放開，所以用低階鍵盤掛鉤（WH_KEYBOARD_LL）。
/// 只在設了快捷鍵時裝上（Chord 是 null 就拆掉）；快捷鍵的主鍵按下、放開都吞掉，不讓前景 App 收到；聽的時候 Esc 也吞掉。
/// 事件在執行緒池發出（掛鉤的回呼要馬上回，太慢 Windows 會把掛鉤拿掉）。
/// 前景是系統管理員權限的視窗時 Windows 不會把按鍵送給掛鉤（UIPI），這時按快捷鍵沒反應
/// </summary>
public sealed class DictationKeyboardHook : IDisposable
{
    /// <summary>隨口自己送的按鍵（貼上、遮住 Alt 的假鍵）帶這個，掛鉤看到就放過</summary>
    public static readonly IntPtr OwnInput = 0x5355494B;   // "SUIK"

    public event Action? Pressed, Released, Escape;

    readonly object gate = new();
    DictationHotKey? chord;
    Thread? thread;
    uint threadId;
    IntPtr hook;
    HookProc? proc;   // 留著參考，不讓 GC 收掉
    volatile bool chordDown, escapeDown;
    Action<int, DictationHotKey.Modifiers>? capture;
    volatile int captured = -1;   // 錄快捷鍵時吞掉的那個鍵，放開也吞

    /// <summary>聽的時候攔 Esc（取消）</summary>
    public volatile bool CaptureEscape;

    /// <summary>目前裝著掛鉤</summary>
    public bool Installed { get { lock (gate) return hook != IntPtr.Zero; } }

    /// <summary>設成 null 會拆掉掛鉤</summary>
    public DictationHotKey? Chord
    {
        get { lock (gate) return chord; }
        set
        {
            lock (gate)
            {
                chord = value;
                Ensure();
            }
        }
    }

    /// <summary>
    /// 設定頁錄新的快捷鍵：下一個不是修飾鍵的按鍵（連同當時按著的修飾鍵）交給 handler 並吞掉，不觸發語音輸入；
    /// Esc 也交出去（虛擬鍵 0x1B，當作取消）。給 null 是不錄了。用掛鉤錄，Alt+Space 這類組合才不會先被視窗拿去開系統選單
    /// </summary>
    public void Capture(Action<int, DictationHotKey.Modifiers>? handler)
    {
        lock (gate)
        {
            capture = handler;
            Ensure();
        }
    }

    /// <summary>有快捷鍵或正在錄快捷鍵時才裝著掛鉤（在 gate 裡呼叫，不在掛鉤的執行緒）</summary>
    void Ensure()
    {
        var need = chord is not null || capture is not null;
        if (need && thread is null) Install();
        else if (!need && thread is not null) Uninstall();
    }

    void Install()
    {
        using var ready = new ManualResetEventSlim();
        thread = new Thread(() =>
        {
            threadId = GetCurrentThreadId();
            proc = Callback;
            hook = SetWindowsHookEx(WhKeyboardLl, proc, GetModuleHandle(null), 0);
            if (hook == IntPtr.Zero) Log.Error($"dictation hook failed: {Marshal.GetLastWin32Error()}");
            ready.Set();
            while (GetMessage(out var msg, IntPtr.Zero, 0, 0) > 0)
            {
                TranslateMessage(ref msg);
                DispatchMessage(ref msg);
            }
            if (hook != IntPtr.Zero) UnhookWindowsHookEx(hook);
            hook = IntPtr.Zero;
        }) { IsBackground = true, Name = "dictation-hook", Priority = ThreadPriority.Highest };
        thread.Start();
        ready.Wait(TimeSpan.FromSeconds(5));
        Log.Info($"dictation hook installed: {hook != IntPtr.Zero}");
    }

    void Uninstall()
    {
        PostThreadMessage(threadId, WmQuit, IntPtr.Zero, IntPtr.Zero);
        thread?.Join(TimeSpan.FromSeconds(2));
        thread = null;
        chordDown = false;
        Log.Info("dictation hook removed");
    }

    public void Dispose() => Chord = null;

    IntPtr Callback(int code, IntPtr wParam, IntPtr lParam)
    {
        if (code < 0) return CallNextHookEx(IntPtr.Zero, code, wParam, lParam);
        var info = Marshal.PtrToStructure<KbdLlHookStruct>(lParam);
        if (info.ExtraInfo == OwnInput) return CallNextHookEx(IntPtr.Zero, code, wParam, lParam);
        var message = (int)wParam;
        var down = message is WmKeyDown or WmSysKeyDown;
        var up = message is WmKeyUp or WmSysKeyUp;
        var vk = (int)info.VkCode;
        if (down && capture is { } recorder && !DictationHotKey.IsModifierKey(vk))
        {
            capture = null;
            captured = vk;
            var mods = Modifiers();
            ThreadPool.QueueUserWorkItem(_ => recorder(vk, mods));
            return 1;
        }
        if (up && vk == captured)
        {
            captured = -1;
            return 1;
        }
        var current = chord;
        if (current is not null && vk == current.Key)
        {
            if (down && (chordDown || Modifiers() == current.Mods))
            {
                // 按住時的自動重複也吞掉，只在第一次發事件
                if (!chordDown)
                {
                    chordDown = true;
                    Raise(Pressed);
                    // 修飾鍵有 Alt 或 Win：放開時前景 App 只看到 Alt（或 Win）按下又放開，會跳到選單列（或開始功能表），送一個沒用的假鍵擋掉
                    if ((current.Mods & (DictationHotKey.Modifiers.Alt | DictationHotKey.Modifiers.Win)) != 0) ThreadPool.QueueUserWorkItem(_ => Mask());
                }
                return 1;
            }
            if (up && chordDown)
            {
                chordDown = false;
                Raise(Released);
                return 1;
            }
        }
        if (vk == VkEscape)
        {
            if (down && CaptureEscape)
            {
                escapeDown = true;
                Raise(Escape);
                return 1;
            }
            if (up && escapeDown)
            {
                escapeDown = false;
                return 1;
            }
        }
        return CallNextHookEx(IntPtr.Zero, code, wParam, lParam);
    }

    void Raise(Action? handler)
    {
        if (handler is null) return;
        ThreadPool.QueueUserWorkItem(_ =>
        {
            try { handler(); }
            catch (Exception e) { Log.Error($"dictation hotkey handler failed: {e.GetType().Name}"); }
        });
    }

    /// <summary>現在按著哪些修飾鍵（左右都算）</summary>
    static DictationHotKey.Modifiers Modifiers()
    {
        var mods = DictationHotKey.Modifiers.None;
        if (Held(0x11)) mods |= DictationHotKey.Modifiers.Ctrl;
        if (Held(0x12)) mods |= DictationHotKey.Modifiers.Alt;
        if (Held(0x10)) mods |= DictationHotKey.Modifiers.Shift;
        if (Held(0x5B) || Held(0x5C)) mods |= DictationHotKey.Modifiers.Win;
        return mods;
    }

    public static bool Held(int vk) => (GetAsyncKeyState(vk) & 0x8000) != 0;

    /// <summary>沒有用到的虛擬鍵 0xE8 按下又放開（AutoHotkey 的做法）</summary>
    static void Mask()
    {
        var inputs = new[] { Key(0xE8, false), Key(0xE8, true) };
        SendInput((uint)inputs.Length, inputs, Marshal.SizeOf<Input>());
    }

    public static Input Key(ushort vk, bool up) => new()
    {
        Type = InputKeyboard,
        Ki = new KeybdInput { Vk = vk, Flags = up ? KeyEventFKeyUp : 0, ExtraInfo = OwnInput },
    };

    // MARK: Win32

    const int WhKeyboardLl = 13, WmKeyDown = 0x100, WmKeyUp = 0x101, WmSysKeyDown = 0x104, WmSysKeyUp = 0x105, VkEscape = 0x1B;
    const uint WmQuit = 0x12, InputKeyboard = 1, KeyEventFKeyUp = 0x2;

    delegate IntPtr HookProc(int code, IntPtr wParam, IntPtr lParam);

    [StructLayout(LayoutKind.Sequential)]
    struct KbdLlHookStruct
    {
        public uint VkCode, ScanCode, Flags, Time;
        public IntPtr ExtraInfo;
    }

    [StructLayout(LayoutKind.Sequential)]
    struct Msg
    {
        public IntPtr Hwnd;
        public uint Message;
        public IntPtr WParam, LParam;
        public uint Time;
        public int X, Y;
    }

    [StructLayout(LayoutKind.Sequential)]
    public struct KeybdInput
    {
        public ushort Vk, Scan;
        public uint Flags, Time;
        public IntPtr ExtraInfo;
    }

    /// <summary>INPUT 的 union 以 MOUSEINPUT 最大（32 位元組，64 位元），鍵盤的後面補滿</summary>
    [StructLayout(LayoutKind.Sequential)]
    public struct Input
    {
        public uint Type;
        public KeybdInput Ki;
        public long Padding;
    }

    [DllImport("user32.dll", SetLastError = true)]
    static extern IntPtr SetWindowsHookEx(int idHook, HookProc proc, IntPtr module, uint threadId);

    [DllImport("user32.dll")]
    static extern bool UnhookWindowsHookEx(IntPtr hook);

    [DllImport("user32.dll")]
    static extern IntPtr CallNextHookEx(IntPtr hook, int code, IntPtr wParam, IntPtr lParam);

    [DllImport("kernel32.dll", CharSet = CharSet.Unicode)]
    static extern IntPtr GetModuleHandle(string? name);

    [DllImport("kernel32.dll")]
    static extern uint GetCurrentThreadId();

    [DllImport("user32.dll")]
    static extern int GetMessage(out Msg msg, IntPtr hwnd, uint min, uint max);

    [DllImport("user32.dll")]
    static extern bool TranslateMessage(ref Msg msg);

    [DllImport("user32.dll")]
    static extern IntPtr DispatchMessage(ref Msg msg);

    [DllImport("user32.dll")]
    static extern bool PostThreadMessage(uint threadId, uint msg, IntPtr wParam, IntPtr lParam);

    [DllImport("user32.dll")]
    static extern short GetAsyncKeyState(int vk);

    [DllImport("user32.dll", SetLastError = true)]
    public static extern uint SendInput(uint count, Input[] inputs, int size);
}

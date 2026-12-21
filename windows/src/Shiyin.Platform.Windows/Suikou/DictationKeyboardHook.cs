using System.Diagnostics;
using System.Runtime.InteropServices;
using Shiyin.Services;

namespace Shiyin.Suikou;

/// <summary>
/// 語音輸入的快捷鍵（docs/dictation.md §2、§11）：RegisterHotKey 只有按下、沒有放開，所以用低階鍵盤掛鉤（WH_KEYBOARD_LL）。
/// 只在設了快捷鍵時裝上（Chord 是 null 就拆掉）；快捷鍵的主鍵按下、放開都吞掉，不讓前景 App 收到；聽的時候 Esc 也吞掉。
/// 單獨的右 Alt、右 Ctrl（§2）不吞：還要能當一般的修飾鍵（右 Ctrl＋C），判斷在 ModifierTrigger。
/// 事件在執行緒池一個接一個發出（掛鉤的回呼要馬上回，太慢 Windows 會把掛鉤拿掉）。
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
    /// <summary>快捷鍵是單獨一顆修飾鍵時才有；只在掛鉤的執行緒動它的狀態</summary>
    volatile ModifierTrigger? solo;
    volatile Recording? capture;
    readonly HashSet<int> captured = [];   // 錄快捷鍵時吞掉的鍵，放開也吞（只在掛鉤的執行緒用）
    IntPtr mouseHook;
    HookProc? mouseProc;
    Task events = Task.CompletedTask;

    /// <summary>錄快捷鍵時收到的：Held 是正按著的修飾鍵變了；Released 是只按了修飾鍵就放開；其他是按了一個鍵（連同修飾鍵）</summary>
    public readonly record struct Captured(int Key, DictationHotKey.Modifiers Mods, string? Held = null, HeldModifiers.Released? Released = null);

    sealed record Recording(Action<Captured> Handler)
    {
        public HeldModifiers Held { get; } = new();
    }

    /// <summary>驗證用（dictatekeys 指令）：只記下快捷鍵的按下、放開，不開麥克風；null 是照常</summary>
    public List<string>? DebugEvents { get; set; }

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
                if (chord != value) solo = value is { IsSolo: true } ? new ModifierTrigger(value.Key) : null;
                chord = value;
                Ensure();
            }
        }
    }

    /// <summary>
    /// 設定頁錄新的快捷鍵：按的鍵（連同當時按著的修飾鍵）交給 handler 並吞掉，不觸發語音輸入；修飾鍵的按下、放開也通知。
    /// Esc 也交出去（虛擬鍵 0x1B，當作取消）。一直錄到給 null 為止。用掛鉤錄，Alt+Space 這類組合才不會先被視窗拿去開系統選單
    /// </summary>
    public void Capture(Action<Captured>? handler)
    {
        lock (gate)
        {
            capture = handler is null ? null : new Recording(handler);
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
                if (msg.Message == WmStopMouse) StopMouse();
                TranslateMessage(ref msg);
                DispatchMessage(ref msg);
            }
            StopMouse();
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
        // 有 AltGr 的鍵盤配置（德文、法文…）按右 Alt 時，Windows 會先送一個假的左 Ctrl：不是使用者按的
        if (vk == VkLeftCtrl && info.ScanCode == AltGrCtrlScan)
        {
            altGrCtrl = down;
            return CallNextHookEx(IntPtr.Zero, code, wParam, lParam);
        }
        if (up && captured.Remove(vk)) return 1;
        if (capture is { } recording && (down || up))
        {
            if (DictationHotKey.IsModifierKey(vk))
            {
                var before = recording.Held.Now;
                var released = recording.Held.Change(vk, down);
                var now = recording.Held.Now;
                if (now != before || released is not null) Raise(() => recording.Handler(new Captured(0, default, now, released)));
                if (down && now != before) MaskIfNeeded(DictationHotKey.ModifierOf(vk));
            }
            else if (down)
            {
                recording.Held.Key();
                captured.Add(vk);
                var mods = Modifiers();
                Raise(() => recording.Handler(new Captured(vk, mods)));
                return 1;
            }
            return CallNextHookEx(IntPtr.Zero, code, wParam, lParam);
        }
        if (solo is { } trigger && (down || up))
        {
            var repeat = down && vk == trigger.Key && trigger.IsDown;
            var action = trigger.Change(vk, down, OthersHeld(trigger.Key), clock.Elapsed);
            if (action is { } a) Solo(a);
            // 按著不放的自動重複不用給前景程式（右 Alt 一直重複會讓選單列亮起來）；Esc 已經拿來取消，也不給（Alt+Esc 會切換視窗）
            if (repeat) return 1;
            if (vk == VkEscape && action == ModifierTrigger.Action.Chord)
            {
                escapeDown = true;
                return 1;
            }
        }
        var current = chord;
        if (current is { IsSolo: false } && vk == current.Key)
        {
            if (down && (chordDown || Modifiers() == current.Mods))
            {
                // 按住時的自動重複也吞掉，只在第一次發事件
                if (!chordDown)
                {
                    chordDown = true;
                    Raise(Pressed);
                    MaskIfNeeded(current.Mods);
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

    /// <summary>照發生的順序一個接一個處理：按下後馬上取消時，不會先取消、後開始（只在掛鉤的執行緒呼叫）</summary>
    void Raise(Action? handler)
    {
        if (handler is null) return;
        events = events.ContinueWith(_ =>
        {
            try { handler(); }
            catch (Exception e) { Log.Error($"dictation hotkey handler failed: {e.GetType().Name}"); }
        }, TaskScheduler.Default);
    }

    // MARK: 單獨的右 Alt、右 Ctrl

    readonly Stopwatch clock = Stopwatch.StartNew();
    bool altGrCtrl;

    void Solo(ModifierTrigger.Action action)
    {
        if (action == ModifierTrigger.Action.Down)
        {
            MaskIfNeeded(DictationHotKey.ModifierOf(solo?.Key ?? 0));
            WatchMouse();
        }
        else PostThreadMessage(threadId, WmStopMouse, IntPtr.Zero, IntPtr.Zero);
        if (DebugEvents is { } log)
        {
            Raise(() => { lock (log) log.Add(action.ToString().ToLowerInvariant()); });
            return;
        }
        // Chord：其實是在按一般的組合鍵，或按了 Esc，什麼都不打
        Raise(action switch { ModifierTrigger.Action.Down => Pressed, ModifierTrigger.Action.Up => Released, _ => Escape });
    }

    /// <summary>key 以外還按著別的修飾鍵</summary>
    bool OthersHeld(int key)
    {
        foreach (var vk in (ReadOnlySpan<int>)[0xA0, 0xA1, VkLeftCtrl, 0xA3, 0xA4, 0xA5, 0x5B, 0x5C])
            if (vk != key && !(vk == VkLeftCtrl && altGrCtrl) && Held(vk)) return true;
        return false;
    }

    /// <summary>右 Ctrl＋點一下、＋滾輪也是一般的組合鍵。滑鼠的掛鉤每次移動都會經過，所以只在剛按下的那一秒裝著</summary>
    void WatchMouse()
    {
        if (mouseHook != IntPtr.Zero) return;
        mouseProc ??= MouseCallback;
        mouseHook = SetWindowsHookEx(WhMouseLl, mouseProc, GetModuleHandle(null), 0);
        if (mouseHook != IntPtr.Zero) _ = Task.Delay(ModifierTrigger.ChordWindow).ContinueWith(_ => PostThreadMessage(threadId, WmStopMouse, IntPtr.Zero, IntPtr.Zero));
    }

    void StopMouse()
    {
        if (mouseHook != IntPtr.Zero) UnhookWindowsHookEx(mouseHook);
        mouseHook = IntPtr.Zero;
    }

    IntPtr MouseCallback(int code, IntPtr wParam, IntPtr lParam)
    {
        if (code >= 0 && (int)wParam is 0x201 or 0x204 or 0x207 or 0x20A or 0x20B or 0x20E && solo?.Other(clock.Elapsed) is { } action) Solo(action);
        return CallNextHookEx(IntPtr.Zero, code, wParam, lParam);
    }

    /// <summary>修飾鍵有 Alt 或 Win：放開時前景 App 只看到 Alt（或 Win）按下又放開，會跳到選單列（或開始功能表），送一個沒用的假鍵擋掉</summary>
    static void MaskIfNeeded(DictationHotKey.Modifiers mods)
    {
        if ((mods & (DictationHotKey.Modifiers.Alt | DictationHotKey.Modifiers.Win)) != 0) ThreadPool.QueueUserWorkItem(_ => Mask());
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

#if DEBUG
    /// <summary>驗證用（dictatekeys press|release|wheel）：把按鍵事件直接交給掛鉤的處理，遠端桌面斷線、送不進真的按鍵時也測得到；回傳有沒有吞掉</summary>
    public bool Feed(int vk, bool down, uint scan)
    {
        var memory = Marshal.AllocHGlobal(Marshal.SizeOf<KbdLlHookStruct>());
        try
        {
            Marshal.StructureToPtr(new KbdLlHookStruct { VkCode = (uint)vk, ScanCode = scan }, memory, false);
            return Callback(0, down ? WmKeyDown : WmKeyUp, memory) == 1;
        }
        finally { Marshal.FreeHGlobal(memory); }
    }

    public void FeedWheel() => MouseCallback(0, 0x20A, IntPtr.Zero);
#endif

    // MARK: Win32

    const int WhMouseLl = 14, VkLeftCtrl = 0xA2;
    const uint AltGrCtrlScan = 0x21D, WmStopMouse = 0x8001;   // WM_APP + 1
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

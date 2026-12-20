using System.Diagnostics;
using System.Runtime.InteropServices;
using Shiyin.Services;

namespace Shiyin.Suikou;

/// <summary>
/// 語音輸入要知道的「這台電腦上的事」（docs/dictation.md §5、§11）：
/// ・按快捷鍵那一刻的選取文字（選一段字、用說的改）：UI Automation 的 TextPattern，不碰剪貼簿（同 Mac 用輔助使用讀）
/// ・前景程式（看程式調語氣）：前景視窗的執行檔名稱與檔案描述
/// ・一個漢字的拼音（照詞彙表修專有名詞）：Core 的 HanReading（Windows 內建 ICU 的 Han-Latin，同 Mac 的轉換）
/// </summary>
public sealed partial class DictationContext : IDictationContext
{
    // MARK: 前景程式

    public AppTone.Target? Foreground()
    {
        try
        {
            var window = GetForegroundWindow();
            if (window == IntPtr.Zero) return null;
            _ = GetWindowThreadProcessId(window, out var pid);
            // UWP 的程式（手機連結、郵件）前景是 ApplicationFrameHost，真的程式是裡面那個不同程序的子視窗
            if (ExePath(pid) is { } host && Path.GetFileNameWithoutExtension(host).Equals("ApplicationFrameHost", StringComparison.OrdinalIgnoreCase))
                pid = InnerProcess(window, pid) ?? pid;
            if (pid == (uint)Environment.ProcessId || ExePath(pid) is not { } path) return null;
            var exe = Path.GetFileNameWithoutExtension(path).ToLowerInvariant();
            string name;
            try
            {
                var info = FileVersionInfo.GetVersionInfo(path);
                name = info.FileDescription is { Length: > 0 } d ? d.Trim() : info.ProductName is { Length: > 0 } p ? p.Trim() : exe;
            }
            catch (Exception e) when (e is IOException or UnauthorizedAccessException) { name = exe; }
            return new AppTone.Target(exe, name);
        }
        catch (Exception e)
        {
            Log.Error($"dictation foreground app failed: {e.GetType().Name}");
            return null;
        }
    }

    static string? ExePath(uint pid)
    {
        var process = OpenProcess(ProcessQueryLimitedInformation, false, pid);
        if (process == IntPtr.Zero) return null;
        try
        {
            var buffer = new char[1024];
            var size = buffer.Length;
            return QueryFullProcessImageName(process, 0, buffer, ref size) ? new string(buffer, 0, size) : null;
        }
        finally { CloseHandle(process); }
    }

    static uint? InnerProcess(IntPtr frame, uint framePid)
    {
        uint? found = null;
        EnumChildWindows(frame, (child, _1) =>
        {
            GetWindowThreadProcessId(child, out var pid);
            if (pid == framePid) return true;
            found = pid;
            return false;
        }, IntPtr.Zero);
        return found;
    }

    // MARK: 選取的文字（UI Automation，COM 介面直接照 vtable 的順序呼叫，不另外引用 UIAutomationClient）

    /// <summary>
    /// 前景程式目前選取的文字；沒選字、讀不到（有些程式不提供 TextPattern）、密碼欄、隨口自己的視窗都是 null。
    /// 在背景執行緒呼叫：這裡自己進 MTA（UI Automation 建議用戶端在 MTA）
    /// </summary>
    public unsafe string? Selection()
    {
        var init = CoInitializeEx(IntPtr.Zero, CoinitMultithreaded);
        IntPtr automation = 0, element = 0, pattern = 0, ranges = 0, range = 0;
        try
        {
            var clsid = new Guid("ff48dba4-60ef-4201-aa87-54103eef594e");   // CUIAutomation
            var iid = new Guid("30cbe57d-d9d0-452a-ab13-7ac5ac4825ee");     // IUIAutomation
            if (CoCreateInstance(ref clsid, IntPtr.Zero, ClsctxInprocServer, ref iid, out automation) < 0 || automation == 0) return null;
            // IUIAutomation::GetFocusedElement（vtable 第 8 格：IUnknown 3 格、CompareElements、CompareRuntimeIds、GetRootElement、ElementFromHandle、ElementFromPoint）
            if (((delegate* unmanaged[Stdcall]<IntPtr, IntPtr*, int>)Slot(automation, 8))(automation, &element) < 0 || element == 0) return null;
            // IUIAutomationElement::get_CurrentProcessId（第 20 格）：焦點在隨口自己的視窗（設定頁的框）不算
            int pid;
            if (((delegate* unmanaged[Stdcall]<IntPtr, int*, int>)Slot(element, 20))(element, &pid) < 0 || pid == Environment.ProcessId) return null;
            // get_CurrentIsPassword（第 35 格）：密碼欄不讀
            int password;
            if (((delegate* unmanaged[Stdcall]<IntPtr, int*, int>)Slot(element, 35))(element, &password) < 0 || password != 0) return null;
            // GetCurrentPatternAs（第 14 格）：TextPattern（10014）、IUIAutomationTextPattern
            var textPattern = new Guid("32eba289-3583-42c9-9c59-3b6d9a1e9b6a");
            if (((delegate* unmanaged[Stdcall]<IntPtr, int, Guid*, IntPtr*, int>)Slot(element, 14))(element, TextPatternId, &textPattern, &pattern) < 0 || pattern == 0)
                return null;
            // IUIAutomationTextPattern::GetSelection（第 5 格：RangeFromPoint、RangeFromChild 之後）
            if (((delegate* unmanaged[Stdcall]<IntPtr, IntPtr*, int>)Slot(pattern, 5))(pattern, &ranges) < 0 || ranges == 0) return null;
            // IUIAutomationTextRangeArray::get_Length（第 3 格）、GetElement（第 4 格）：只看第一段（同 Mac）
            int count;
            if (((delegate* unmanaged[Stdcall]<IntPtr, int*, int>)Slot(ranges, 3))(ranges, &count) < 0 || count < 1) return null;
            if (((delegate* unmanaged[Stdcall]<IntPtr, int, IntPtr*, int>)Slot(ranges, 4))(ranges, 0, &range) < 0 || range == 0) return null;
            // IUIAutomationTextRange::GetText（第 12 格）：多讀一個字，超過上限就當沒選（照一般語音輸入）
            IntPtr bstr;
            if (((delegate* unmanaged[Stdcall]<IntPtr, int, IntPtr*, int>)Slot(range, 12))(range, DictationPrompt.MaxSelection + 1, &bstr) < 0 || bstr == 0) return null;
            var text = Marshal.PtrToStringBSTR(bstr);
            Marshal.FreeBSTR(bstr);
            return string.IsNullOrWhiteSpace(text) ? null : text;
        }
        catch (Exception e)
        {
            Log.Error($"dictation selection failed: {e.GetType().Name}");
            return null;
        }
        finally
        {
            foreach (var p in new[] { range, ranges, pattern, element, automation })
                if (p != 0) Marshal.Release(p);
            // S_OK、S_FALSE 都要配一次 CoUninitialize；已經是 STA（RPC_E_CHANGED_MODE）就沒進
            if (init >= 0) CoUninitialize();
        }
    }

    static unsafe IntPtr Slot(IntPtr com, int index) => (*(IntPtr**)com)[index];

    // MARK: 拼音

    /// <summary>一個漢字帶聲調的拼音（健 → jiàn）：Windows 內建 ICU 的 Han-Latin（Core 的 HanReading，測試也用它）</summary>
    public string? Reading(string han) => HanReading.Of(han);

    // MARK: Win32

    const int ClsctxInprocServer = 1, TextPatternId = 10014, CoinitMultithreaded = 0;
    const uint ProcessQueryLimitedInformation = 0x1000;

    delegate bool EnumWindowsProc(IntPtr hwnd, IntPtr lParam);

    [LibraryImport("user32.dll")]
    private static partial IntPtr GetForegroundWindow();

    [LibraryImport("user32.dll")]
    private static partial uint GetWindowThreadProcessId(IntPtr hwnd, out uint processId);

    [DllImport("user32.dll")]
    private static extern bool EnumChildWindows(IntPtr parent, EnumWindowsProc callback, IntPtr lParam);

    [LibraryImport("kernel32.dll", SetLastError = true)]
    private static partial IntPtr OpenProcess(uint access, [MarshalAs(UnmanagedType.Bool)] bool inherit, uint processId);

    [LibraryImport("kernel32.dll", EntryPoint = "QueryFullProcessImageNameW", StringMarshalling = StringMarshalling.Utf16)]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static partial bool QueryFullProcessImageName(IntPtr process, uint flags, [Out] char[] name, ref int size);

    [LibraryImport("kernel32.dll")]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static partial bool CloseHandle(IntPtr handle);

    [LibraryImport("ole32.dll")]
    private static partial int CoInitializeEx(IntPtr reserved, int coInit);

    [LibraryImport("ole32.dll")]
    private static partial void CoUninitialize();

    [LibraryImport("ole32.dll")]
    private static partial int CoCreateInstance(ref Guid clsid, IntPtr outer, int context, ref Guid iid, out IntPtr instance);
}

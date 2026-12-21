using System.Runtime.InteropServices;
using Microsoft.UI;
using Microsoft.UI.Windowing;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Shapes;
using Shiyin.App;
using Shiyin.Localization;
using Shiyin.Services;
using Windows.UI;

namespace Shiyin.Suikou;

/// <summary>
/// 語音輸入的提示框（docs/dictation.md §7）：前景視窗所在螢幕的下方中間一個小膠囊，不搶焦點、不出現在工作列、分享畫面拍不到
/// （寫法照 IslandWindow，但不塞進錄音島）。聽的時候：紅點、音量條、「聆聽中」、最後一行暫定文字，點一下模式多「完成」「取消」；
/// 收尾、潤飾中：「整理中…」；提醒：一句話 1.5 秒。顏色先用 §12 暫定的配色，外殼設計定案再改
/// </summary>
public sealed partial class VoiceInputWindow : Window
{
    readonly AppHost host;
    readonly DictationService dictation;
    readonly Canvas canvas = new();
    readonly Border card = new() { CornerRadius = new CornerRadius(20), Padding = new Thickness(16, 9, 16, 9), BorderThickness = new Thickness(1) };
    readonly DispatcherTimer timer = new() { Interval = TimeSpan.FromMilliseconds(100) };
    readonly IntPtr hwnd;
    bool styled;
    string? shownKey;
    TextBlock? live;
    Border? levelFill;
    (int X, int Y, int W, int H) placed;
    // §12：聽的時候外框的光、出錯提示的輕搖（搖的是整個視窗：視窗貼著膠囊，只搖裡面會被切掉）
    readonly CapsuleBeam beam;
    readonly DispatcherTimer shakeTimer = new();
    readonly System.Diagnostics.Stopwatch shakeClock = new();
    DictationService.Notice? shaken;

    const double LevelWidth = 44, MaxTextChars = 30;

    public VoiceInputWindow(AppHost host, DictationService dictation)
    {
        this.host = host;
        this.dictation = dictation;
        Title = L.T("語音輸入");
        hwnd = WinRT.Interop.WindowNative.GetWindowHandle(this);
        canvas.Children.Add(card);
        Content = Ui.InterfaceLanguage(canvas);
        beam = new CapsuleBeam(card);
        card.SizeChanged += (_, _) => Ui.Guard(() => { beam.Resize(); Place(); });
        shakeTimer.Tick += (_, _) => Ui.Guard(ShakeStep);
        if (AppWindow.Presenter is OverlappedPresenter presenter)
        {
            presenter.SetBorderAndTitleBar(false, false);
            presenter.IsResizable = false;
            presenter.IsMaximizable = false;
            presenter.IsMinimizable = false;
            presenter.IsAlwaysOnTop = true;
        }
        AppWindow.IsShownInSwitchers = false;
        timer.Tick += (_, _) => Ui.Guard(Update);
        dictation.Changed += () => host.Post(Update);
        Closed += (_, _) => { timer.Stop(); shakeTimer.Stop(); beam.Stop(); };
    }

    // MARK: 顏色（§12，SuikouPalette）

    static bool Dark => Ui.IsDark;
    static Color C(uint rgb) => Color.FromArgb(255, (byte)(rgb >> 16), (byte)(rgb >> 8), (byte)rgb);
    static SolidColorBrush Panel => new(C(Dark ? SuikouPalette.PanelDark : SuikouPalette.PanelLight));
    static SolidColorBrush Stroke => new(C(Dark ? 0x3A3F44u : 0xE6E0D8u));
    static SolidColorBrush Ink => new(C(Dark ? SuikouPalette.InkDark : SuikouPalette.InkLight));
    static SolidColorBrush Muted => new(C(Dark ? SuikouPalette.InkSoftDark : SuikouPalette.InkSoftLight));
    static SolidColorBrush Accent => new(C(Dark ? SuikouPalette.ClayDark : SuikouPalette.ClayLight));
    static SolidColorBrush RecordingDot => new(C(Dark ? SuikouPalette.EmberDark : SuikouPalette.EmberLight));
    static SolidColorBrush TrackColor => new(C(Dark ? 0x3A3F44u : 0xE9E4DDu));

    // MARK: 狀態 → 畫面

    /// <summary>目前顯示什麼（DEBUG 的 dictatestate 讀）</summary>
    public string Shown => shownKey ?? "";

    public void Update()
    {
        var phase = dictation.Current;
        var notice = dictation.CurrentNotice;
        var show = phase != DictationService.Phase.Idle || notice is not null;
        if (!show)
        {
            timer.Stop();
            StopShake();
            beam.Stop();
            if (AppWindow.IsVisible) AppWindow.Hide();
            shownKey = null;
            return;
        }
        var key = phase == DictationService.Phase.Idle
            ? $"notice|{notice!.Text}|{notice.Action}"
            : phase == DictationService.Phase.Listening ? $"listening|{dictation.TapMode}" : "finishing";
        key += dictation.Editing ? "|edit" : "";
        key += Dark ? "|dark" : "|light";
        if (key != shownKey)
        {
            shownKey = key;
            Render(phase, notice);
        }
        if (phase == DictationService.Phase.Listening) beam.Start(Accent.Color);
        else beam.Stop();
        if (phase == DictationService.Phase.Idle && notice!.Problem) ShakeOnce(notice);
        else StopShake();
        if (phase == DictationService.Phase.Listening)
        {
            if (!timer.IsEnabled) timer.Start();
            if (live is not null) live.Text = Tail(dictation.Text);
            if (levelFill is not null) levelFill.Width = Math.Max(3, LevelWidth * dictation.Level);
        }
        else timer.Stop();
        if (!AppWindow.IsVisible)
        {
            ApplyStyles();
            Place();
            AppWindow.Show(activateWindow: false);
        }
        else Place();
    }

    /// <summary>同一個提示只搖一次：等提示框站穩（0.4 秒）再搖</summary>
    void ShakeOnce(DictationService.Notice notice)
    {
        if (ReferenceEquals(notice, shaken)) return;
        StopShake();
        shaken = notice;
        if (!SuikouMotion.Enabled) return;
        shakeTimer.Interval = MotionCurves.ShakeDelay;
        shakeTimer.Start();
    }

    void ShakeStep()
    {
        if (!shakeClock.IsRunning)
        {
            shakeClock.Restart();
            shakeTimer.Interval = TimeSpan.FromMilliseconds(12);
            return;
        }
        var seconds = shakeClock.Elapsed.TotalSeconds;
        if (seconds >= MotionCurves.ShakeSeconds) { StopShake(); return; }
        AppWindow.Move(new Windows.Graphics.PointInt32(placed.X + (int)Math.Round(MotionCurves.Shake(seconds) * WindowPlacement.Scale(this)), placed.Y));
    }

    void StopShake()
    {
        shakeTimer.Stop();
        if (!shakeClock.IsRunning) return;
        shakeClock.Reset();
        AppWindow.Move(new Windows.Graphics.PointInt32(placed.X, placed.Y));   // 回到原位
    }

    /// <summary>有沒有東西正在動（DEBUG 的 dictatestate 讀；閒著應該都是 false）</summary>
    public bool Moving => beam.Running || shakeTimer.IsEnabled || timer.IsEnabled;
    public bool BeamRunning => beam.Running;

    /// <summary>最多約 30 字，前面省略</summary>
    static string Tail(string text)
    {
        var t = text.Replace('\n', ' ').Trim();
        return t.Length <= MaxTextChars ? t : "…" + t[^(int)MaxTextChars..];
    }

    void Render(DictationService.Phase phase, DictationService.Notice? notice)
    {
        canvas.RequestedTheme = Dark ? ElementTheme.Dark : ElementTheme.Light;
        card.Background = Panel;
        card.BorderBrush = Stroke;
        live = null;
        levelFill = null;
        var row = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 10, VerticalAlignment = VerticalAlignment.Center };
        switch (phase)
        {
            case DictationService.Phase.Listening:
                row.Children.Add(new Ellipse { Width = 10, Height = 10, Fill = RecordingDot, VerticalAlignment = VerticalAlignment.Center });
                levelFill = new Border { Width = 3, Height = 6, CornerRadius = new CornerRadius(3), Background = Accent, HorizontalAlignment = HorizontalAlignment.Left };
                row.Children.Add(new Border
                {
                    Width = LevelWidth, Height = 6, CornerRadius = new CornerRadius(3), Background = TrackColor, VerticalAlignment = VerticalAlignment.Center,
                    Child = levelFill,
                });
                // 選了字：說的話是修改要求（§5，同 Mac）
                row.Children.Add(Ui.Text(dictation.Editing ? L.T("說要怎麼改選取的字") : L.T("聆聽中"), 14, bold: true, color: Ink, wrap: false));
                live = Ui.Text(Tail(dictation.Text), 14, color: Muted, wrap: false);
                live.MaxWidth = 360;
                live.VerticalAlignment = VerticalAlignment.Center;
                row.Children.Add(live);
                if (dictation.TapMode)
                {
                    row.Children.Add(Pill(L.T("完成"), dictation.Stop, primary: true));
                    row.Children.Add(Pill(L.T("取消"), dictation.Cancel, primary: false));
                }
                break;
            case DictationService.Phase.Finishing or DictationService.Phase.Polishing:
                row.Children.Add(new ProgressRing { Width = 14, Height = 14, IsActive = true, Foreground = Accent, VerticalAlignment = VerticalAlignment.Center });
                row.Children.Add(Ui.Text(dictation.Editing ? L.T("改寫中…") : L.T("整理中…"), 14, color: Ink, wrap: false));
                break;
            default:
                row.Children.Add(Ui.Text(notice!.Text, 14, color: Ink, wrap: false));
                if (notice.Action == DictationService.NoticeAction.OpenMicrophoneSettings)
                    row.Children.Add(Pill(L.T("打開系統設定"), () =>
                    {
                        dictation.ClearNotice();
                        Shiyin.Platform.Shell.OpenMicrophoneSettings();
                    }, primary: true));
                break;
        }
        card.Child = row;
    }

    static Button Pill(string text, Action click, bool primary)
    {
        var b = new Button
        {
            Content = Ui.Text(text, 13, color: primary ? new SolidColorBrush(Colors.White) : Ink, wrap: false),
            Padding = new Thickness(12, 3, 12, 4), CornerRadius = new CornerRadius(12), MinHeight = 0,
            Background = primary ? Accent : TrackColor, BorderThickness = new Thickness(0), VerticalAlignment = VerticalAlignment.Center,
        };
        b.Click += (_, _) => Ui.Guard(click);
        return b;
    }

    // MARK: 視窗（Win32，同 IslandWindow）

    void ApplyStyles()
    {
        if (styled) return;
        styled = true;
        try
        {
            var ex = GetWindowLongPtr(hwnd, GwlExStyle);
            SetWindowLongPtr(hwnd, GwlExStyle, (IntPtr)((long)ex | WsExToolWindow | WsExNoActivate));
            var style = (long)GetWindowLongPtr(hwnd, GwlStyle);
            SetWindowLongPtr(hwnd, GwlStyle, (IntPtr)((style & ~(WsCaption | WsThickFrame | WsSysMenu | WsMinimizeBox | WsMaximizeBox)) | WsPopup));
            SetWindowPos(hwnd, IntPtr.Zero, 0, 0, 0, 0, SwpNoMove | SwpNoSize | SwpNoZOrder | SwpNoActivate | SwpFrameChanged);
            // 分享畫面拍不到（同錄音島）；DEBUG 的 --set debugIslandCapture=YES 才拍得到（驗收截圖用）
            var capture = host.Debug && host.Settings.Flag("debugIslandCapture", false);
            SetWindowDisplayAffinity(hwnd, capture ? WdaNone : WdaExcludeFromCapture);
            var round = DwmwcpRound;
            DwmSetWindowAttribute(hwnd, DwmwaWindowCornerPreference, ref round, sizeof(int));
            var none = DwmwaColorNone;
            DwmSetWindowAttribute(hwnd, DwmwaBorderColor, ref none, sizeof(int));
        }
        catch (Exception e) when (e is COMException or EntryPointNotFoundException or DllNotFoundException)
        {
            Log.Error($"voice input style failed: {e.GetType().Name}");
        }
    }

    /// <summary>前景視窗所在螢幕的工作區下緣正中間往上 48 px</summary>
    void Place()
    {
        var display = ForegroundDisplay();
        var area = display.WorkArea;
        var scale = WindowPlacement.Scale(this);
        var width = card.ActualWidth > 0 ? card.ActualWidth : 200;
        var height = card.ActualHeight > 0 ? card.ActualHeight : 40;
        var w = (int)Math.Ceiling(width * scale);
        var h = (int)Math.Ceiling(height * scale);
        var x = area.X + (area.Width - w) / 2;
        var y = area.Y + area.Height - h - (int)Math.Round(48 * scale);
        if (placed == (x, y, w, h)) return;
        placed = (x, y, w, h);
        AppWindow.MoveAndResize(new Windows.Graphics.RectInt32(x, y, w, h));
    }

    DisplayArea ForegroundDisplay()
    {
        var foreground = GetForegroundWindow();
        if (foreground != IntPtr.Zero && foreground != hwnd && GetWindowRect(foreground, out var r))
            return DisplayArea.GetFromPoint(new Windows.Graphics.PointInt32((r.Left + r.Right) / 2, (r.Top + r.Bottom) / 2), DisplayAreaFallback.Primary);
        return DisplayArea.Primary;
    }

    /// <summary>DEBUG 的 dictatestate：提示框的位置</summary>
    public (int X, int Y, int W, int H) Frame => placed;
    public bool Showing => AppWindow.IsVisible;

    const int GwlExStyle = -20, GwlStyle = -16;
    const long WsExToolWindow = 0x80, WsExNoActivate = 0x08000000;
    const long WsPopup = 0x80000000, WsCaption = 0x00C00000, WsThickFrame = 0x00040000, WsSysMenu = 0x00080000, WsMinimizeBox = 0x00020000, WsMaximizeBox = 0x00010000;
    const uint SwpNoSize = 0x1, SwpNoMove = 0x2, SwpNoZOrder = 0x4, SwpNoActivate = 0x10, SwpFrameChanged = 0x20;
    const uint WdaNone = 0, WdaExcludeFromCapture = 0x11;
    const int DwmwaWindowCornerPreference = 33, DwmwcpRound = 2, DwmwaBorderColor = 34, DwmwaColorNone = unchecked((int)0xFFFFFFFE);

    [StructLayout(LayoutKind.Sequential)]
    struct Rect { public int Left, Top, Right, Bottom; }

    [LibraryImport("user32.dll", EntryPoint = "GetWindowLongPtrW")]
    private static partial IntPtr GetWindowLongPtr(IntPtr hwnd, int index);

    [LibraryImport("user32.dll", EntryPoint = "SetWindowLongPtrW")]
    private static partial IntPtr SetWindowLongPtr(IntPtr hwnd, int index, IntPtr value);

    [LibraryImport("user32.dll")]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static partial bool SetWindowDisplayAffinity(IntPtr hwnd, uint affinity);

    [LibraryImport("user32.dll")]
    private static partial IntPtr GetForegroundWindow();

    [LibraryImport("user32.dll")]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static partial bool SetWindowPos(IntPtr hwnd, IntPtr after, int x, int y, int cx, int cy, uint flags);

    [LibraryImport("user32.dll")]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static partial bool GetWindowRect(IntPtr hwnd, out Rect rect);

    [LibraryImport("dwmapi.dll")]
    private static partial int DwmSetWindowAttribute(IntPtr hwnd, int attribute, ref int value, int size);
}

using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Shiyin.App;
using Windows.UI;

namespace Shiyin.Suikou;

/// <summary>
/// 隨口的配色（docs/dictation.md §12，同 Mac 的 SuikouPalette.swift）：莫蘭迪低彩度，底色不用純白純黑，深色是同一套的夜晚版。
/// 只有隨口套用（Brand.IsSuikou），拾音原版照舊；對比主題（高對比）時照舊用系統色。
/// 上游的檔案只改「選哪個顏色」那一行，顏色都放這裡，原作者更新才合得進來
/// </summary>
public static class SuikouPalette
{
    public const uint PaperLight = 0xF4F1EC, PaperDark = 0x1E2124;         // 視窗底色（米灰紙／夜霧灰）
    public const uint SidebarLight = 0xECE7DF, SidebarDark = 0x25292D;     // 側欄
    public const uint PanelLight = 0xFBF9F6, PanelDark = 0x272B2F;         // 面板（說話的小膠囊）
    public const uint InkLight = 0x2E2C2A, InkDark = 0xECE8E2;             // 主文字
    public const uint InkSoftLight = 0x6F6A64, InkSoftDark = 0xA39D95;     // 次文字
    // 主色（陶土）：按鈕、選取、取代青瓷綠。淺色 2026-12-20 從 #A9735C 調深（使用者同意，同 Mac）：按鈕白字 3.97 → 5.21:1
    public const uint ClayLight = 0x965F49, ClayDark = 0xC68E76;
    public const uint EmberLight = 0xB85C48, EmberDark = 0xD2765F;         // 錄音中、聆聽中（陶土紅）；失敗、錯誤照舊系統紅
    public const uint HairlineLight = 0xE4DED5, HairlineDark = 0x363B40;   // 細框線

    static Color C(uint rgb) => Color.FromArgb(255, (byte)(rgb >> 16), (byte)(rgb >> 8), (byte)rgb);

    /// <summary>
    /// WinUI 的強調色七階（同 Ui.ApplyAccent）：淺色主題的按鈕用 Dark1、強調色的字用 Dark2；深色主題的按鈕用 Light2、字用 Light3。
    /// 字的那兩階要在底色、側欄上讀得清楚：Dark2 #7E4F3C 在米灰紙上 6.1:1、側欄上 5.6:1、側欄選到的那一列 4.9:1；
    /// Light3 #D6AA96 在夜霧灰側欄上 7.0:1。深色主題的按鈕是黑字，配 Light2 #C68E76 7.5:1
    /// </summary>
    public static readonly (string Key, uint Rgb)[] Accent =
    [
        ("SystemAccentColor", ClayLight),
        ("SystemAccentColorDark1", ClayLight),
        ("SystemAccentColorDark2", 0x7E4F3C),
        ("SystemAccentColorDark3", 0x673F30),
        ("SystemAccentColorLight1", 0xAE765F),
        ("SystemAccentColorLight2", ClayDark),
        ("SystemAccentColorLight3", 0xD6AA96),
    ];

    /// <summary>設定視窗右邊的內容區：NavigationView 自己的那一層（系統是半透明的白、深灰）改成視窗底色；分組框照系統</summary>
    public static void PaperContent(NavigationView nav)
    {
        if (!Brand.IsSuikou || Ui.HighContrast) return;
        nav.Resources.ThemeDictionaries["Light"] = new ResourceDictionary { ["NavigationViewContentBackground"] = new SolidColorBrush(C(PaperLight)) };
        nav.Resources.ThemeDictionaries["Dark"] = new ResourceDictionary { ["NavigationViewContentBackground"] = new SolidColorBrush(C(PaperDark)) };
    }

    /// <summary>
    /// 停止錄音的按鈕（強調色的按鈕）改成陶土紅，同 Mac 的 tint(.recordingDot)。字：淺色白字 4.5:1、深色黑字 6.5:1（同 WinUI 強調色按鈕的字色）
    /// </summary>
    public static void EmberButton(Button button)
    {
        if (!Brand.IsSuikou || Ui.HighContrast) return;
        foreach (var (theme, fill, text) in new[] { ("Light", EmberLight, 0xFFFFFFu), ("Dark", EmberDark, 0x000000u) })
        {
            var d = new ResourceDictionary
            {
                ["AccentButtonBackground"] = Brush(fill, 1), ["AccentButtonBackgroundPointerOver"] = Brush(fill, 0.9),
                ["AccentButtonBackgroundPressed"] = Brush(fill, 0.8),
                ["AccentButtonForeground"] = Brush(text, 1), ["AccentButtonForegroundPointerOver"] = Brush(text, 1),
                ["AccentButtonForegroundPressed"] = Brush(text, 0.78),
            };
            button.Resources.ThemeDictionaries[theme] = d;
        }
    }

    static SolidColorBrush Brush(uint rgb, double opacity) =>
        new(Color.FromArgb((byte)Math.Round(255 * opacity), (byte)(rgb >> 16), (byte)(rgb >> 8), (byte)rgb));

    /// <summary>
    /// 標題列同視窗底色（系統的是一條白、深灰），跟著內容的深淺色換。每個視窗都經過 WindowPlacement.FollowTheme；
    /// 那時內容常常還沒放進視窗，所以等建構完、每次切到前面時再上色一次
    /// </summary>
    public static void FollowTitleBar(Window window)
    {
        if (!Brand.IsSuikou) return;
        FrameworkElement? watched = null;
        void Apply()
        {
            if (window.Content is FrameworkElement root && !ReferenceEquals(root, watched))
            {
                watched = root;
                root.ActualThemeChanged += (_, _) => Ui.Guard(() => PaintTitleBar(window, root));
                Ui.OnContrastChanged(root, () => PaintTitleBar(window, root));
            }
            if (watched is not null) PaintTitleBar(window, watched);
        }
        window.DispatcherQueue.TryEnqueue(() => Ui.Guard(Apply));
        window.Activated += (_, _) => Ui.Guard(Apply);
    }

    static void PaintTitleBar(Window window, FrameworkElement root)
    {
        var bar = window.AppWindow.TitleBar;
        if (Ui.HighContrast)
        {
            // 對比主題：照系統的
            bar.BackgroundColor = bar.InactiveBackgroundColor = bar.ButtonBackgroundColor = bar.ButtonInactiveBackgroundColor = null;
            bar.ForegroundColor = bar.InactiveForegroundColor = bar.ButtonForegroundColor = bar.ButtonInactiveForegroundColor = null;
            bar.ButtonHoverBackgroundColor = bar.ButtonPressedBackgroundColor = bar.ButtonHoverForegroundColor = bar.ButtonPressedForegroundColor = null;
            return;
        }
        var dark = root.ActualTheme == ElementTheme.Dark;
        var paper = C(dark ? PaperDark : PaperLight);
        var ink = C(dark ? InkDark : InkLight);
        var soft = C(dark ? InkSoftDark : InkSoftLight);
        bar.BackgroundColor = bar.InactiveBackgroundColor = bar.ButtonBackgroundColor = bar.ButtonInactiveBackgroundColor = paper;
        bar.ForegroundColor = bar.ButtonForegroundColor = bar.ButtonHoverForegroundColor = bar.ButtonPressedForegroundColor = ink;
        bar.InactiveForegroundColor = bar.ButtonInactiveForegroundColor = soft;
        // 最小化、最大化滑過、按下：比底色深一階（淺色）、亮一階（深色）；關閉鈕滑過的紅是系統自己畫的
        bar.ButtonHoverBackgroundColor = C(dark ? 0x2C3034u : 0xE8E3DBu);
        bar.ButtonPressedBackgroundColor = C(dark ? 0x363B40u : 0xDDD7CEu);
    }
}

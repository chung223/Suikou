using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Shiyin.App;
using Shiyin.Services;
using Windows.UI;

namespace Shiyin.Suikou;

/// <summary>引導第一頁：想拿隨口做什麼？三張一樣大的卡片（docs/dictation.md §12，同 Mac 的 SuikouPurposePage）</summary>
public static class SuikouPurposePage
{
    public static FrameworkElement Build(AppSettings settings, Action picked)
    {
        var stored = settings.String(SuikouPurpose.SettingKey);
        var column = Ui.Column(14, Ui.Text(SuikouPurpose.PageDetail, color: Ui.Secondary));
        for (var i = 0; i < SuikouPurpose.All.Length; i++)
        {
            var purpose = SuikouPurpose.All[i];
            var card = Card(purpose, stored == purpose.Id, () => { purpose.Apply(settings); picked(); });
            SuikouMotion.LiftAndPress(card);
            // 浮上來的動畫放在外面那層，跟滑過、按下的不互相蓋掉
            var holder = new Grid { Children = { card } };
            SuikouMotion.StaggeredAppear(holder, i);
            column.Children.Add(holder);
        }
        return column;
    }

    static Button Card(SuikouPurpose purpose, bool selected, Action click)
    {
        var icon = new FontIcon { Glyph = purpose.Glyph, FontSize = 22, Width = 34, Foreground = selected ? Ui.Celadon : Ui.Secondary, VerticalAlignment = VerticalAlignment.Center };
        var check = new FontIcon { Glyph = "\uE73E", FontSize = 16, Foreground = Ui.Celadon, VerticalAlignment = VerticalAlignment.Center };
        var button = new Button
        {
            Content = Ui.Bar(icon, Ui.Column(3, Ui.Text(purpose.Title, 16, bold: true), Ui.Text(purpose.Detail, 14, color: Ui.Secondary)), selected ? check : null, 14),
            HorizontalAlignment = HorizontalAlignment.Stretch, HorizontalContentAlignment = HorizontalAlignment.Stretch,
            Padding = new Thickness(16, 14, 16, 14), CornerRadius = new CornerRadius(12), BorderThickness = new Thickness(selected ? 1.5 : 1),
        };
        AutomationProperties.SetName(button, purpose.Title);
        AutomationProperties.SetHelpText(button, purpose.Detail);
        // 對比主題照系統的按鈕
        if (!Ui.HighContrast)
        {
            Colors(button, "Light", SuikouPalette.PanelLight, selected ? SuikouPalette.ClayLight : SuikouPalette.HairlineLight, SuikouPalette.ClayLight);
            Colors(button, "Dark", SuikouPalette.PanelDark, selected ? SuikouPalette.ClayDark : SuikouPalette.HairlineDark, SuikouPalette.ClayDark);
        }
        button.Click += (_, _) => Ui.Guard(click);
        return button;
    }

    /// <summary>滑過時底色不變，外框淡淡變陶土色（系統關掉動畫時也看得出滑到哪一張）</summary>
    static void Colors(Button button, string theme, uint panel, uint line, uint clay)
    {
        static SolidColorBrush B(uint rgb, byte alpha = 255) => new(Color.FromArgb(alpha, (byte)(rgb >> 16), (byte)(rgb >> 8), (byte)rgb));
        button.Resources.ThemeDictionaries[theme] = new ResourceDictionary
        {
            ["ButtonBackground"] = B(panel), ["ButtonBackgroundPointerOver"] = B(panel), ["ButtonBackgroundPressed"] = B(panel),
            ["ButtonBorderBrush"] = B(line), ["ButtonBorderBrushPointerOver"] = B(clay, 150), ["ButtonBorderBrushPressed"] = B(clay),
        };
    }
}

using System.Globalization;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Shiyin.App;
using Shiyin.Localization;
using Shiyin.Model;
using Shiyin.Services;

namespace Shiyin.Suikou;

/// <summary>
/// 語音輸入紀錄的視窗（docs/dictation.md §6，同 Mac 的 Dictation/DictationHistoryView.swift）：上面搜尋，下面照日期分組，
/// 每筆右邊一顆複製，右鍵選單複製、複製原本聽到的、刪除；底下筆數與「全部清除…」（要確認）。
/// 清單用 ListView 虛擬化（最多 2000 筆，只建看得到的那幾列）；每列在範本的 ContentControl 裡自己建（同 TranscriptTab）
/// </summary>
public sealed class DictationHistoryWindow
{
    public Window Window { get; } = new() { Title = L.T("語音輸入紀錄") };

    readonly AppSettings settings;
    readonly DictationHistory history;
    readonly Action<string> copy;
    readonly TextBox search = new() { PlaceholderText = L.T("搜尋說過的話") };
    readonly ListView list = new() { SelectionMode = ListViewSelectionMode.None, IsItemClickEnabled = false };
    readonly StackPanel empty = new() { Spacing = 10, HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center };
    readonly Grid banner = new() { Margin = new Thickness(20, 0, 20, 10), ColumnSpacing = 8 };
    readonly TextBlock count = Ui.Caption("");
    readonly Button clear;
    bool closed;

    /// <summary>清單的一列：日期標題，或一筆紀錄（First／Last：在那天的卡片裡是第一筆、最後一筆，決定圓角與分隔線）</summary>
    sealed record Item(string? Header, DictationHistory.Entry? Entry, bool First, bool Last, bool TopHeader);

    static readonly Lazy<DataTemplate> RowTemplate = new(() => (DataTemplate)Microsoft.UI.Xaml.Markup.XamlReader.Load(
        "<DataTemplate xmlns=\"http://schemas.microsoft.com/winfx/2006/xaml/presentation\"><ContentControl IsTabStop=\"False\" HorizontalContentAlignment=\"Stretch\" HorizontalAlignment=\"Stretch\"/></DataTemplate>"));

    public DictationHistoryWindow(AppSettings settings, DictationHistory history, Action<string> copy)
    {
        this.settings = settings;
        this.history = history;
        this.copy = copy;

        var root = new Grid();
        foreach (var h in new[] { GridLength.Auto, GridLength.Auto, new GridLength(1, GridUnitType.Star), GridLength.Auto })
            root.RowDefinitions.Add(new RowDefinition { Height = h });

        search.Margin = new Thickness(20, 16, 20, 12);
        search.TextChanged += (_, _) => Refresh(keepScroll: false);
        root.Children.Add(search);

        // 紀錄關著：新的不會記，一鍵打開（同 Mac）
        banner.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        banner.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        var off = Ui.Text(L.T("紀錄關著，新的語音輸入不會記下來。"), 13, color: Ui.Secondary);
        off.VerticalAlignment = VerticalAlignment.Center;
        banner.Children.Add(off);
        var turnOn = Ui.Button(MeetingLanguages.Ui("打開紀錄", "Turn on"), () => settings.Set(DictationService.HistoryKey, true));
        Grid.SetColumn(turnOn, 1);
        banner.Children.Add(turnOn);
        Grid.SetRow(banner, 1);
        root.Children.Add(banner);

        list.Padding = new Thickness(20, 0, 20, 16);
        list.ItemTemplate = RowTemplate.Value;
        // 不要清單預設的滑過、按下底色（卡片自己有底）
        foreach (var key in new[] { "ListViewItemBackgroundPointerOver", "ListViewItemBackgroundPressed", "ListViewItemBackgroundSelected", "ListViewItemBackgroundSelectedPointerOver" })
            list.Resources[key] = new SolidColorBrush(Microsoft.UI.Colors.Transparent);
        list.ContainerContentChanging += (_, e) => Ui.Guard(() =>
        {
            e.ItemContainer.Padding = new Thickness(0);
            e.ItemContainer.MinHeight = 0;
            e.ItemContainer.HorizontalContentAlignment = HorizontalAlignment.Stretch;
            if (e.ItemContainer.ContentTemplateRoot is ContentControl slot)
                slot.Content = e.InRecycleQueue ? null : Build((Item)e.Item);
            e.Handled = true;
        });
        Grid.SetRow(list, 2);
        root.Children.Add(list);
        Grid.SetRow(empty, 2);
        root.Children.Add(empty);

        clear = Ui.Button(L.T("全部清除…"), () => _ = ConfirmClear());
        var footer = Ui.Bar(count, null, clear);
        footer.Padding = new Thickness(20, 10, 20, 10);
        count.VerticalAlignment = VerticalAlignment.Center;
        var footerBox = new Border { Child = footer, BorderBrush = Ui.Divider, BorderThickness = new Thickness(0, 1, 0, 0) };
        Grid.SetRow(footerBox, 3);
        root.Children.Add(footerBox);

        Window.Content = Ui.WindowBackground(root);
        // 開著時換了深淺色、對比主題：自己給的顏色重給、清單重畫（同設定視窗）
        root.ActualThemeChanged += (_, _) => Ui.Guard(() =>
        {
            Ui.SetTheme(root.ActualTheme);
            off.Foreground = Ui.Secondary;
            count.Foreground = Ui.Secondary;
            footerBox.BorderBrush = Ui.Divider;
            Refresh(keepScroll: true);
        });
        history.Changed += OnChanged;
        settings.Changed += OnSetting;
        Window.Closed += (_, _) =>
        {
            closed = true;
            history.Changed -= OnChanged;
            settings.Changed -= OnSetting;
        };
        Refresh(keepScroll: false);
    }

    // 有新的一筆、刪掉一筆、改設定：重排但停在原本捲到的地方
    void OnChanged() => Later(() => Refresh(keepScroll: true));
    void OnSetting(string key)
    {
        if (key == DictationService.HistoryKey) Later(() => Refresh(keepScroll: true));
    }

    void Later(Action action) => Window.DispatcherQueue?.TryEnqueue(() =>
    {
        if (!closed) Ui.Guard(action);
    });

    /// <summary>照搜尋重排清單：新的在前，照日期切段。keepScroll：換清單後捲回原本的位置（換了 ItemsSource 會跳回最上面）</summary>
    void Refresh(bool keepScroll)
    {
        var scroller = keepScroll ? Scroller(list) : null;
        var offset = scroller?.VerticalOffset ?? 0;
        var query = search.Text;
        var results = history.Search(query);
        var items = new List<Item>();
        DateTime? day = null;
        for (var i = 0; i < results.Count; i++)
        {
            var entry = results[i];
            var date = entry.Date.LocalDateTime.Date;
            if (date != day)
            {
                items.Add(new Item(DayTitle(date), null, false, false, day is null));
                day = date;
            }
            var last = i == results.Count - 1 || results[i + 1].Date.LocalDateTime.Date != date;
            items.Add(new Item(null, entry, items[^1].Header is not null, last, false));
        }
        list.ItemsSource = items;
        if (scroller is not null && offset > 0)
            Window.DispatcherQueue?.TryEnqueue(Microsoft.UI.Dispatching.DispatcherQueuePriority.Low, () => scroller.ChangeView(null, offset, null, disableAnimation: true));
        list.Visibility = items.Count > 0 ? Visibility.Visible : Visibility.Collapsed;
        empty.Visibility = items.Count > 0 ? Visibility.Collapsed : Visibility.Visible;
        if (items.Count == 0) BuildEmpty(query);
        banner.Visibility = settings.Flag(DictationService.HistoryKey, true) ? Visibility.Collapsed : Visibility.Visible;
        var total = history.Entries.Count;
        count.Text = query.Trim().Length == 0
            ? L.F("%@ 筆，只留最近 %@ 天，只存在這台電腦", results.Count, DictationHistory.KeepDays)
            : L.F("找到 %@ 筆", results.Count);
        clear.IsEnabled = total > 0;
    }

    void BuildEmpty(string query)
    {
        empty.Children.Clear();
        var searching = query.Trim().Length > 0;
        empty.Children.Add(new FontIcon
        {
            Glyph = searching ? "\uE721" : "\uE8BD", FontSize = 30, Foreground = Ui.Celadon, HorizontalAlignment = HorizontalAlignment.Center,
        });
        var title = Ui.Text(searching ? L.F("找不到「%@」", query.Trim()) : L.T("還沒有紀錄"), 16, bold: true);
        title.HorizontalAlignment = HorizontalAlignment.Center;
        title.TextAlignment = TextAlignment.Center;
        empty.Children.Add(title);
        if (!searching)
        {
            var hint = Ui.Text(L.F("用語音輸入打出去的字會留在這裡 %@ 天。", DictationHistory.KeepDays), 13, color: Ui.Secondary);
            hint.HorizontalAlignment = HorizontalAlignment.Center;
            hint.TextAlignment = TextAlignment.Center;
            empty.Children.Add(hint);
        }
    }

    FrameworkElement Build(Item item)
    {
        if (item.Header is { } header)
        {
            var title = Ui.Text(header, 13, bold: true, color: Ui.Secondary, wrap: false);
            title.Margin = new Thickness(4, item.TopHeader ? 0 : 18, 0, 6);
            return title;
        }
        var entry = item.Entry!;
        var grid = new Grid { ColumnSpacing = 12, Padding = new Thickness(14, 11, 8, 11) };
        grid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(42) });
        grid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        grid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        // 24 小時制（「晚上 11:40」在窄欄會斷成兩行，同 Mac）
        var time = Ui.Text(entry.Date.LocalDateTime.ToString("HH:mm", CultureInfo.InvariantCulture), 13, color: Ui.Secondary, wrap: false);
        grid.Children.Add(time);
        var text = Ui.Text(entry.Text, 14);
        text.IsTextSelectionEnabled = true;
        var body = new StackPanel { Spacing = 4 };
        body.Children.Add(text);
        if (Caption(entry) is { } caption) body.Children.Add(Ui.Text(caption, 12, color: Ui.Secondary, wrap: false, maxLines: 1));
        Grid.SetColumn(body, 1);
        grid.Children.Add(body);
        Button? button = null;
        button = Ui.QuietIcon("\uE8C8", CopyLabel, CopyLabel, () => Copy(entry.Text, button!));
        button.VerticalAlignment = VerticalAlignment.Top;
        Grid.SetColumn(button, 2);
        grid.Children.Add(button);

        var menu = new MenuFlyout();
        menu.Items.Add(Ui.Item(CopyLabel, () => Copy(entry.Text, button)));
        if (entry.Kind == DictationHistory.Kind.Dictation && entry.Heard is { } heard)
            menu.Items.Add(Ui.Item(L.T("複製原本聽到的"), () => Copy(heard, button)));
        menu.Items.Add(new MenuFlyoutSeparator());
        menu.Items.Add(Ui.DangerItem(L.T("刪除"), () => history.Delete(entry.Id)));

        // 同一天的放在一張卡片裡：第一筆上圓角、最後一筆下圓角，中間細線分隔（線從文字那欄開始，同 Mac）
        var radius = 12d;
        var card = new Border
        {
            Background = Ui.CardBackground, BorderBrush = Ui.CardStroke,
            BorderThickness = new Thickness(1, item.First ? 1 : 0, 1, item.Last ? 1 : 0),
            CornerRadius = new CornerRadius(item.First ? radius : 0, item.First ? radius : 0, item.Last ? radius : 0, item.Last ? radius : 0),
            ContextFlyout = menu,
        };
        if (item.First) card.Child = grid;
        else
        {
            var stack = new StackPanel();
            stack.Children.Add(new Border { Height = 1, Background = Ui.Divider, Margin = new Thickness(68, 0, 0, 0) });
            stack.Children.Add(grid);
            card.Child = stack;
        }
        return card;
    }

    /// <summary>「複製」：翻譯表的「複製」是複製一份（Duplicate），這裡是複製到剪貼簿</summary>
    static string CopyLabel => MeetingLanguages.Ui("複製", "Copy");

    /// <summary>小字：打在哪個程式；選字改寫加上說了什麼（同 Mac）</summary>
    static string? Caption(DictationHistory.Entry entry)
    {
        var parts = new List<string>();
        if (entry.App is { } app) parts.Add(app);
        if (entry.Kind == DictationHistory.Kind.Edit)
            parts.Add(entry.Heard is { } heard ? L.F("改寫：%@", heard) : MeetingLanguages.Ui("改寫", "Edit"));
        return parts.Count == 0 ? null : string.Join(" · ", parts);
    }

    /// <summary>複製；那一列的複製鈕變成打勾 1.5 秒（同 Mac）</summary>
    void Copy(string text, Button button)
    {
        copy(text);
        if (button.Content is not FontIcon icon) return;
        var normal = button.Foreground;
        icon.Glyph = "\uE73E";
        button.Foreground = Ui.Celadon;
        var timer = new DispatcherTimer { Interval = TimeSpan.FromSeconds(1.5) };
        timer.Tick += (_, _) =>
        {
            timer.Stop();
            icon.Glyph = "\uE8C8";
            button.Foreground = normal;
        };
        timer.Start();
    }

    static ScrollViewer? Scroller(DependencyObject root)
    {
        for (var i = 0; i < VisualTreeHelper.GetChildrenCount(root); i++)
        {
            var child = VisualTreeHelper.GetChild(root, i);
            if (child is ScrollViewer viewer) return viewer;
            if (Scroller(child) is { } deeper) return deeper;
        }
        return null;
    }

    async Task ConfirmClear()
    {
        if (await Dialogs.Confirm(Window, L.T("清除全部語音輸入紀錄？"), L.T("清除後找不回來。已經打出去的字不受影響。"), L.T("全部清除"), destructive: true))
            history.Clear();
    }

    /// <summary>今天、昨天，其他寫日期與星期幾（同 Mac）</summary>
    static string DayTitle(DateTime day)
    {
        var today = DateTime.Today;
        if (day == today) return MeetingLanguages.Ui("今天", "Today");
        if (day == today.AddDays(-1)) return L.T("昨天");
        if (L.English) return day.ToString("ddd, MMM d", CultureInfo.GetCultureInfo("en-US"));
        return L.Ui($"{day.Month}月{day.Day}日 週{"日一二三四五六"[(int)day.DayOfWeek]}");   // l10n-skip（日期，簡體時 L.Ui 會轉）
    }
}

using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Shiyin.Localization;
using Shiyin.Model;
using Shiyin.Services;
using Shiyin.Suikou;

namespace Shiyin.App;

/// <summary>
/// 設定的「語音輸入」頁（docs/dictation.md §8，隨口新增）：開關、快捷鍵（錄製、清除、恢復預設）、AI 潤飾。
/// 放在自己的檔案，上游的 SettingsWindow.cs 只多幾行（頁面、圖示、訂閱）
/// </summary>
public sealed partial class SettingsWindow
{
    /// <summary>正在錄新的快捷鍵</summary>
    bool capturingHotKey;
    string? dictationShown;

    /// <summary>建構時呼叫一次：語音輸入的狀態（開關、模型下載、載入好了、整理工具）變了，而且畫面上的東西真的不同時才重畫</summary>
    void WatchDictation()
    {
        if (DictationHost.Current is not { } dictation) return;
        Action changed = () => host.Post(() =>
        {
            if (current != "dictation") return;
            var signature = DictationSignature(dictation.Service);
            if (signature == dictationShown) return;
            Show();
        });
        Action<ModelStore.Model> modelChanged = model => { if (model == ModelStore.Model.FastRecognition) changed(); };
        Action summarizerChanged = changed;
        dictation.Service.Changed += changed;
        host.Models.Changed += modelChanged;
        host.Settings.SummarizerChanged += summarizerChanged;
        Closed += (_, _) =>
        {
            dictation.Service.Changed -= changed;
            host.Models.Changed -= modelChanged;
            host.Settings.SummarizerChanged -= summarizerChanged;
            if (capturingHotKey) dictation.Hook.Capture(null);
        };
    }

    string DictationSignature(DictationService service) =>
        string.Join("|", service.Enabled, service.Ready, service.ModelState, service.HotKey, service.PolishSetting, service.PolishUnavailable, capturingHotKey);

    FrameworkElement DictationPage()
    {
        if (DictationHost.Current is not { } dictation) return Ui.Text(L.T("語音輸入"));
        var service = dictation.Service;
        dictationShown = DictationSignature(service);
        var column = Ui.Column(12);

        // 1. 開關
        column.Children.Add(Ui.Toggle(L.T("語音輸入"), service.Enabled, on => S.Set(DictationService.EnabledKey, on)));
        column.Children.Add(Note(L.T("在任何 App 按快捷鍵說話，字會打在游標的位置。")));
        // 模型還沒下載、還在載入：說進度（下載完才登記快捷鍵，§4）
        if (service.Enabled && !service.Ready)
        {
            var status = service.ModelState switch
            {
                ModelStore.State.Downloading d when d.Total > 0 => L.F("正在下載語音辨識模型… %lld%%", (long)(d.Received * 100 / d.Total)),
                ModelStore.State.Downloading or ModelStore.State.Verifying => L.T("正在下載語音辨識模型…"),
                ModelStore.State.Failed f => L.F("語音辨識模型下載失敗：%@", f.Message),
                ModelStore.State.Paused => L.T("語音辨識模型的下載暫停了，到「模型與空間」繼續"),
                _ => L.T("正在載入語音辨識模型…"),
            };
            column.Children.Add(Ui.Text(status, 13, color: service.ModelState is ModelStore.State.Failed ? Ui.Danger : Ui.Secondary));
        }

        // 2. 快捷鍵：按「錄製」後按下新的組合；Esc 取消
        var current = service.HotKey?.ToString() ?? L.T("沒有快捷鍵");
        var record = Ui.Button(capturingHotKey ? L.T("請按下新的快捷鍵…") : current, () =>
        {
            if (capturingHotKey) return;
            capturingHotKey = true;
            Show();
            dictation.Hook.Capture(Captured);
        });
        record.MinWidth = 160;
        var clear = Ui.Button(L.T("清除"), () => S.Set(DictationHotKey.SettingKey, ""));
        clear.IsEnabled = service.HotKey is not null && !capturingHotKey;
        var reset = Ui.Button(L.T("恢復預設"), () => S.Set(DictationHotKey.SettingKey, (string?)null));
        reset.IsEnabled = S.String(DictationHotKey.SettingKey) is not null && !capturingHotKey;
        column.Children.Add(Ui.Bar(Ui.Text(MeetingLanguages.Ui("快捷鍵", "Shortcut"), 14), null, Ui.Row(8, record, clear, reset)));
        column.Children.Add(Note(L.T("按住說話、放開結束；點一下則持續聽，再按一下結束。聽的時候按 Esc 取消。")));

        // 3. AI 潤飾：不能用時灰掉並說原因（§5）
        var unavailable = service.PolishUnavailable;
        var polish = Ui.Toggle(L.T("AI 潤飾"), unavailable is null && service.PolishSetting, on => S.Set(DictationService.PolishKey, on));
        polish.IsEnabled = unavailable is null;
        column.Children.Add(polish);
        column.Children.Add(Note(unavailable ?? L.T("刪贅字、補標點、照詞彙表修正專有名詞。用「整理工具」設定的 AI 服務，6 秒內沒好就直接打原文。")));

        // 4. 選一段字用說的改（命令列工具也可以）、看程式調語氣（要 API 金鑰）：不能用時灰掉並說原因；照詞彙表修詞在本機做（§5，同 Mac 的順序與文字）
        var editUnavailable = service.EditUnavailable;
        var voiceEdit = Ui.Toggle(L.T("選一段字，用說的改"), editUnavailable is null && service.VoiceEdit, on => S.Set(DictationService.VoiceEditKey, on));
        voiceEdit.IsEnabled = editUnavailable is null;
        column.Children.Add(voiceEdit);
        column.Children.Add(Note(editUnavailable ?? L.T("先選好文字再按快捷鍵，說「改正式一點」「翻成英文」「縮短一點」，改好直接取代。用「整理工具」設定的 AI 服務；命令列工具（例如 agy）也可以，但每次要等 15 秒左右。")));
        var appTone = Ui.Toggle(L.T("看 App 調整語氣"), unavailable is null && service.AppToneEnabled, on => S.Set(DictationService.AppToneKey, on));
        appTone.IsEnabled = unavailable is null;
        column.Children.Add(appTone);
        column.Children.Add(Note(L.T("潤飾時，在 LINE、Slack 這類聊天 App 保持口語，在郵件寫得正式，在文件用書面語，在終端機和寫程式的 App 保留原樣。")));
        column.Children.Add(Ui.Toggle(L.T("照詞彙表修正專有名詞和英文詞"), service.FixTerms, on => S.Set(DictationService.FixTermsKey, on)));
        column.Children.Add(Note(L.T("聽成同音字的詞照「詞彙」頁改回來（例如四件會改成四健會），英文詞改回常見寫法（comit 改成 commit、line 改成 LINE）。在這台電腦上做，不用 AI。")));

        // 5. 語音輸入紀錄（§6，同 Mac）：開關、說明、「打開紀錄」
        column.Children.Add(Ui.Toggle(L.T("留語音輸入紀錄"), service.HistoryEnabled, on => S.Set(DictationService.HistoryKey, on)));
        column.Children.Add(Note(L.F("打出去的字留 %@ 天，可以搜尋、再複製。只存在這台電腦。", DictationHistory.KeepDays)));
        column.Children.Add(Ui.Row(8, Ui.Button(L.T("打開紀錄"), dictation.ShowHistory)));
        return column;

        // 掛鉤的執行緒池送來：排回 UI 執行緒
        void Captured(int vk, DictationHotKey.Modifiers mods) => host.Post(() =>
        {
            if (vk == 0x1B)
            {
                capturingHotKey = false;
                Show();
                return;
            }
            // 要「修飾鍵＋一個鍵」（§2）；只按一個鍵時繼續等
            if (mods == DictationHotKey.Modifiers.None)
            {
                dictation.Hook.Capture(Captured);
                return;
            }
            capturingHotKey = false;
            S.Set(DictationHotKey.SettingKey, new DictationHotKey(mods, vk).ToString());
            Show();
        });
    }
}

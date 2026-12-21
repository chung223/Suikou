using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Shiyin.Localization;
using Shiyin.Model;
using Shiyin.Services;
using Shiyin.Services.Capture;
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
        string.Join("|", service.Enabled, service.Ready, service.ModelState, service.HotKey, service.PolishSetting, service.PolishUnavailable,
            service.Taiwan?.Enabled, service.Taiwan?.Installed, service.Taiwan?.Current, service.Taiwan?.UpToDate, service.Taiwan?.HasCatalog, service.TaiwanFailed);

    /// <summary>台灣版辨識模型（§4，同 Mac）：開關、說明，下面一列是裝了哪一版、下載／匯入／檢查更新／移除</summary>
    IEnumerable<FrameworkElement> TaiwanModel(DictationService service, TaiwanAsrModel taiwan)
    {
        var installed = taiwan.Installed;
        var phase = taiwan.Current;
        var toggle = Ui.Toggle(MeetingLanguages.Ui("用台灣版辨識模型", "Use the Taiwan speech model"), taiwan.Enabled && installed is not null, on => S.Set(TaiwanAsrModel.EnabledKey, on));
        toggle.IsEnabled = installed is not null && service.Enabled;
        yield return toggle;
        yield return Note(MeetingLanguages.Ui("台灣華語、中英夾雜比較準（例如 Slack、TestFlight 這類詞）。放開快捷鍵後才整段辨識，標點照原本的辨識放。開會的即時逐字稿也能用，開關在「轉錄」頁。",
            "More accurate for Taiwanese Mandarin mixed with English. The whole clip is recognized after you release the shortcut, with punctuation taken from the original recognizer. Live meeting transcripts can use it too; the switch is on the Transcription page."));

        if (phase.IsBusy)
        {
            yield return Ui.Text(phase.Step switch
            {
                TaiwanAsrModel.Step.Downloading => MeetingLanguages.Ui($"下載台灣版模型 {(int)(phase.Fraction * 100)}%", $"Downloading the Taiwan model {(int)(phase.Fraction * 100)}%"),
                TaiwanAsrModel.Step.Checking => MeetingLanguages.Ui("檢查有沒有新版…", "Checking for a new version…"),
                _ => MeetingLanguages.Ui("核對、安裝模型中…", "Checking and installing the model…"),
            }, 13, color: Ui.Secondary);
            yield break;
        }

        string status;
        FrameworkElement[] buttons;
        if (installed is not null)
        {
            status = taiwan.HasCatalog && taiwan.UpToDate
                ? MeetingLanguages.Ui($"「{installed.Name}」，已是最新版", $"\"{installed.Name}\", up to date")
                : MeetingLanguages.Ui($"已裝「{installed.Name}」，{Recorder.ByteCount(installed.Bytes)}", $"Installed \"{installed.Name}\", {Recorder.ByteCount(installed.Bytes)}");
            buttons =
            [
                taiwan.HasCatalog
                    ? Ui.Button(MeetingLanguages.Ui("檢查更新", "Check for Update"), () => _ = taiwan.CheckForUpdate(manual: true))
                    : Ui.Button(MeetingLanguages.Ui("換一份…", "Replace…"), () => _ = PickTaiwanModel(taiwan)),
                Ui.Button(MeetingLanguages.Ui("移除", "Remove"), () => _ = taiwan.Remove()),
            ];
        }
        else if (taiwan.HasCatalog)
        {
            status = MeetingLanguages.Ui("要先下載模型（約 240 MB），之後有新版會自動更新。", "Download the model first (about 240 MB). New versions update automatically.");
            buttons = [Ui.Button(MeetingLanguages.Ui("下載", "Download"), () => _ = taiwan.CheckForUpdate(manual: true))];
        }
        else
        {
            status = MeetingLanguages.Ui("要先匯入模型檔（tw-asr 做好的電腦版 zip，或解開後的 model.int8.onnx）。", "Import the model first (the desktop zip made by tw-asr, or the unzipped model.int8.onnx).");
            buttons = [Ui.Button(MeetingLanguages.Ui("匯入模型…", "Import Model…"), () => _ = PickTaiwanModel(taiwan))];
        }
        yield return Ui.Bar(Ui.Text(status, 13, color: Ui.Secondary), null, Ui.Row(8, buttons));
        if (phase.Message is { } message) yield return Ui.Text(message, 13, color: Ui.Danger);
        else if (service.TaiwanFailed) yield return Ui.Text(MeetingLanguages.Ui("台灣版模型載入失敗，先用原本的辨識。移除後再裝一次試試。",
            "The Taiwan model failed to load, so the original recognizer is used. Try removing it and installing it again."), 13, color: Ui.Danger);
    }

    /// <summary>「轉錄」頁「錄音中顯示即時逐字稿」下面（§4，同 Mac）：有裝模型才顯示，安裝在「語音輸入」頁</summary>
    StackPanel TaiwanLiveSetting()
    {
        var column = Ui.Column(12);
        if (DictationHost.Current?.Taiwan.Installed is null) return column;
        column.Visibility = S.LiveTranscription ? Visibility.Visible : Visibility.Collapsed;
        column.Children.Add(Ui.Toggle(MeetingLanguages.Ui("即時逐字稿用台灣版辨識模型", "Use the Taiwan speech model for live transcripts"),
            S.Flag(TaiwanLive.Key, true), on => S.Set(TaiwanLive.Key, on)));
        column.Children.Add(Note(MeetingLanguages.Ui("中文會議才用。一句講完後換上台灣版聽到的字，正在講的那句先顯示原本辨識的字。錄完的正式逐字稿照上面選的轉錄。",
            "For Mandarin meetings. Each sentence is replaced with the Taiwan model's text once it's finished; the sentence being spoken still shows the original recognizer's. The final transcript uses the engine chosen above.")));
        return column;
    }

    async Task PickTaiwanModel(TaiwanAsrModel taiwan)
    {
        try
        {
            var picker = new Windows.Storage.Pickers.FileOpenPicker { SuggestedStartLocation = Windows.Storage.Pickers.PickerLocationId.Downloads };
            WinRT.Interop.InitializeWithWindow.Initialize(picker, WinRT.Interop.WindowNative.GetWindowHandle(this));
            foreach (var ext in new[] { ".zip", ".onnx" }) picker.FileTypeFilter.Add(ext);
            if (await picker.PickSingleFileAsync() is { } file) await taiwan.Import(file.Path);
        }
        catch (System.Runtime.InteropServices.COMException e) { Log.Error($"taiwan asr picker failed: {e.HResult:x}"); }
    }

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
        AddHotKey(column, dictation);

        // 台灣版辨識模型（§4）：同 Mac 放在快捷鍵和潤飾中間
        if (service.Taiwan is { } taiwan)
            foreach (var element in TaiwanModel(service, taiwan)) column.Children.Add(element);

        // 3. AI 潤飾：不能用時不放灰掉的開關（點了沒反應，看不出要去哪裡設定），改成說明原因加按鈕帶過去（§8，同 Mac）
        var unavailable = service.PolishUnavailable;
        if (unavailable is not null)
        {
            var row = Ui.Bar(null, Ui.Column(4, Ui.Text(L.T("AI 潤飾"), 14), Note(unavailable)), Ui.Button(L.T("設定整理工具"), () => Open(SettingsPages.Provider)), 14);
            row.Margin = new Thickness(-14, 0, 0, 0);   // 左欄是空的：抵掉它後面的間隔，跟其他列對齊
            column.Children.Add(row);
        }
        else
        {
            column.Children.Add(Ui.Toggle(L.T("AI 潤飾"), service.PolishSetting, on => S.Set(DictationService.PolishKey, on)));
            column.Children.Add(Note(L.T("刪贅字、補標點、照詞彙表修正專有名詞。用「整理工具」設定的 AI 服務，6 秒內沒好就直接打原文。")));
        }

        // 4. 選一段字用說的改（命令列工具也可以）、看程式調語氣（要 API 金鑰）：不能用時灰掉並說原因；照詞彙表修詞在本機做（§5，同 Mac 的順序與文字）
        var editUnavailable = service.EditUnavailable;
        var voiceEdit = Ui.Toggle(L.T("選一段字，用說的改"), editUnavailable is null && service.VoiceEdit, on => S.Set(DictationService.VoiceEditKey, on));
        voiceEdit.IsEnabled = editUnavailable is null;
        column.Children.Add(voiceEdit);
        column.Children.Add(Note(editUnavailable ?? L.T("先選好文字再按快捷鍵，說「改正式一點」「翻成英文」「縮短一點」，改好直接取代。用「整理工具」設定的 AI 服務；命令列工具（例如 agy）也可以，但每次要等 15 秒左右。")));
        var appTone = Ui.Toggle(L.T("看 App 調整語氣"), unavailable is null && service.AppToneEnabled, on => S.Set(DictationService.AppToneKey, on));
        appTone.IsEnabled = unavailable is null;
        column.Children.Add(appTone);
        column.Children.Add(Note(unavailable is not null ? MeetingLanguages.Ui("要先能用上面的「AI 潤飾」。", "Needs AI polish above.")
            : L.T("潤飾時，在 LINE、Slack 這類聊天 App 保持口語，在郵件寫得正式，在文件用書面語，在終端機和寫程式的 App 保留原樣。")));
        column.Children.Add(Ui.Toggle(L.T("照詞彙表修正專有名詞和英文詞"), service.FixTerms, on => S.Set(DictationService.FixTermsKey, on)));
        column.Children.Add(Note(L.T("聽成同音字的詞照「詞彙」頁改回來（例如四件會改成四健會），英文詞改回常見寫法（comit 改成 commit、line 改成 LINE）。在這台電腦上做，不用 AI。")));

        // 5. 語音輸入紀錄（§6，同 Mac）：開關、說明、「打開紀錄」
        column.Children.Add(Ui.Toggle(L.T("留語音輸入紀錄"), service.HistoryEnabled, on => S.Set(DictationService.HistoryKey, on)));
        column.Children.Add(Note(L.F("打出去的字留 %@ 天，可以搜尋、再複製。只存在這台電腦。", DictationHistory.KeepDays)));
        column.Children.Add(Ui.Row(8, Ui.Button(L.T("打開紀錄"), dictation.ShowHistory)));
        return column;
    }

    /// <summary>快捷鍵那一列與錄製（§8 第 2 點，同 Mac）：按著修飾鍵時按鈕即時顯示「Alt…」，不能用的按法在下面說明，不能沒反應</summary>
    void AddHotKey(StackPanel column, DictationHost dictation)
    {
        var service = dictation.Service;
        var shown = service.HotKey?.Display ?? L.T("沒有快捷鍵");
        var hint = Ui.Text("", 12);
        hint.Visibility = Visibility.Collapsed;
        Button record = null!, clear = null!, reset = null!;
        record = Ui.Button(shown, () =>
        {
            if (capturingHotKey) return;
            capturingHotKey = true;
            clear.IsEnabled = reset.IsEnabled = false;
            record.Content = L.T("請按下新的快捷鍵…");
            Hint(HotKeyHints.Start, problem: false);
            dictation.Hook.Capture(got => host.Post(() => Got(got)));
        });
        record.MinWidth = 160;
        clear = Ui.Button(L.T("清除"), () => S.Set(DictationHotKey.SettingKey, ""));
        reset = Ui.Button(L.T("恢復預設"), () => S.Set(DictationHotKey.SettingKey, (string?)null));
        Buttons();
        // 錄到一半切去別的程式、換到別頁：停止錄製，不然原本的快捷鍵一直是放掉的，按了沒反應
        void Left(object sender, WindowActivatedEventArgs e) { if (e.WindowActivationState == WindowActivationState.Deactivated) Stop(); }
        record.Loaded += (_, _) => Activated += Left;
        record.Unloaded += (_, _) =>
        {
            Activated -= Left;
            Stop();
        };
        column.Children.Add(Ui.Bar(Ui.Text(MeetingLanguages.Ui("快捷鍵", "Shortcut"), 14), null, Ui.Row(8, record, clear, reset)));
        column.Children.Add(hint);
        column.Children.Add(Note(L.T("按住說話、放開結束；點一下則持續聽，再按一下結束。聽的時候按 Esc 取消。")));

        void Buttons()
        {
            clear.IsEnabled = service.HotKey is not null;
            reset.IsEnabled = S.String(DictationHotKey.SettingKey) is not null;
        }

        void Hint(string text, bool problem)
        {
            hint.Text = text;
            hint.Foreground = problem ? Ui.Danger : Ui.Secondary;
            hint.Visibility = Visibility.Visible;
        }

        void Stop()
        {
            if (!capturingHotKey) return;
            capturingHotKey = false;
            dictation.Hook.Capture(null);
            record.Content = shown;
            hint.Visibility = Visibility.Collapsed;
            Buttons();
        }

        void Save(DictationHotKey key)
        {
            Stop();
            S.Set(DictationHotKey.SettingKey, key.ToString());
            Show();
        }

        void Got(DictationKeyboardHook.Captured got)
        {
            if (!capturingHotKey) return;
            if (got.Held is { } held)
            {
                record.Content = held.Length == 0 ? L.T("請按下新的快捷鍵…") : held + "…";
                if (got.Released is { Solo: { } solo }) Save(solo);
                else if (got.Released is { } released) Hint(HotKeyHints.ModifierOnly(released.Label), problem: true);
            }
            else if (got.Key == 0x1B) Stop();
            else if (DictationHotKey.Usable(got.Mods)) Save(new DictationHotKey(got.Mods, got.Key));
            else Hint(HotKeyHints.NeedsModifier(got.Key), problem: true);
        }
    }
}

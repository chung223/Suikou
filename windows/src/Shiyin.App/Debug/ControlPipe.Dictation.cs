#if DEBUG
using System.Globalization;
using System.Text.Json;
using System.Text.Json.Nodes;
using Shiyin.Services;
using Shiyin.Suikou;

namespace Shiyin.App.Debug;

/// <summary>
/// 隨口的語音輸入（docs/dictation.md §10，指令名稱同 Mac）：
///   dictate start|stop|cancel|down|up：start 等於點一下（持續聽）；down、up 等於按下、放開快捷鍵
///   dictatefile &lt;wav&gt; [輸出.json] [--paste] [speed=&lt;倍速&gt;]：音檔當麥克風跑完整流程；不加 --paste 時不貼，只回 {"result","seconds"}
///   dictatestate [輸出.json]：目前狀態
///   dictateset &lt;設定名稱&gt; &lt;值&gt;：改一個設定值（YES／NO 存成開關，- 是刪掉）
/// 有給輸出檔時也把結果寫進去（UTF-8、不跳脫中文）
/// </summary>
public static partial class ControlPipe
{
    /// <summary>視窗裡所有捲得動的地方（snapxaml …-end 用）</summary>
    static IEnumerable<Microsoft.UI.Xaml.Controls.ScrollViewer> Scrollers(Microsoft.UI.Xaml.DependencyObject root)
    {
        for (var i = 0; i < Microsoft.UI.Xaml.Media.VisualTreeHelper.GetChildrenCount(root); i++)
        {
            var child = Microsoft.UI.Xaml.Media.VisualTreeHelper.GetChild(root, i);
            if (child is Microsoft.UI.Xaml.Controls.ScrollViewer viewer) yield return viewer;
            foreach (var deeper in Scrollers(child)) yield return deeper;
        }
    }

    /// <summary>
    /// snapxaml main|settings|island|history|onboarding|voice[-end] &lt;輸出.png&gt;：視窗的內容自己畫成圖（RenderTargetBitmap，標題列不在裡面）。
    /// 遠端桌面斷線時 PrintWindow 截到的內容是一片白，這個還畫得出來（隨口外觀的截圖驗收，docs/dictation.md §12）
    /// </summary>
    static JsonNode SnapXaml(string which, string path)
    {
        var app = (App)Microsoft.UI.Xaml.Application.Current;
        // 名稱後面加 -end：先把捲得動的地方捲到底再截（看設定頁下半段）
        var toEnd = which.EndsWith("-end", StringComparison.Ordinal);
        if (toEnd) which = which[..^4];
        Microsoft.UI.Xaml.Window? window = which switch
        {
            "main" => app.Main, "settings" => app.Settings, "island" => app.Island,
            "onboarding" => app.OnboardingWindow, "voice" => DictationHost.Current?.Window,
            "history" => DictationHost.Current?.HistoryWindow,   // 語音輸入紀錄（先 dictatehistory open）
            _ => null,
        };
        if (window?.Content is not Microsoft.UI.Xaml.UIElement content) return new JsonObject { ["error"] = $"no {which} window" };
        return Later(async () =>
        {
            if (toEnd)
            {
                foreach (var viewer in Scrollers(content).Where(v => v.ScrollableHeight > 0))
                    viewer.ChangeView(null, viewer.ScrollableHeight, null, disableAnimation: true);
                await Task.Delay(400);
            }
            var bitmap = new Microsoft.UI.Xaml.Media.Imaging.RenderTargetBitmap();
            await bitmap.RenderAsync(content);
            var pixels = await bitmap.GetPixelsAsync();
            using var stream = new Windows.Storage.Streams.InMemoryRandomAccessStream();
            var encoder = await Windows.Graphics.Imaging.BitmapEncoder.CreateAsync(Windows.Graphics.Imaging.BitmapEncoder.PngEncoderId, stream);
            encoder.SetPixelData(Windows.Graphics.Imaging.BitmapPixelFormat.Bgra8, Windows.Graphics.Imaging.BitmapAlphaMode.Premultiplied,
                (uint)bitmap.PixelWidth, (uint)bitmap.PixelHeight, 96, 96, System.Runtime.InteropServices.WindowsRuntime.WindowsRuntimeBufferExtensions.ToArray(pixels));
            await encoder.FlushAsync();
            var bytes = new byte[stream.Size];
            using var reader = new Windows.Storage.Streams.DataReader(stream.GetInputStreamAt(0));
            await reader.LoadAsync((uint)stream.Size);
            reader.ReadBytes(bytes);
            await File.WriteAllBytesAsync(path, bytes);
            return (JsonNode)new JsonObject { ["width"] = bitmap.PixelWidth, ["height"] = bitmap.PixelHeight };
        });
    }

    static readonly JsonSerializerOptions Pretty = new() { WriteIndented = true, Encoder = System.Text.Encodings.Web.JavaScriptEncoder.UnsafeRelaxedJsonEscaping };

    static JsonNode? Dictation(AppHost host, string[] args)
    {
        if (args is ["snapxaml", var snapWhich, var snapPath]) return SnapXaml(snapWhich, snapPath);
        // dictatehistory open|clear|<輸出.json>：打開紀錄視窗、清掉紀錄、把紀錄寫成檔（§6 的驗證）
        if (args is ["dictatehistory", var historyArg])
        {
            if (DictationHost.Current is not { } dictationHost) return new JsonObject { ["error"] = "dictation not started" };
            switch (historyArg)
            {
                case "open": dictationHost.ShowHistory(); return Ok;
                case "clear": dictationHost.History.Clear(); return Ok;
            }
            var entries = new JsonArray();
            foreach (var e in dictationHost.History.Entries)
                entries.Add(new JsonObject { ["kind"] = e.Kind.ToString().ToLowerInvariant(), ["text"] = e.Text, ["heard"] = e.Heard, ["app"] = e.App, ["date"] = e.Date.ToString("O") });
            var historyJson = new JsonObject { ["count"] = entries.Count, ["entries"] = entries };
            File.WriteAllText(historyArg, historyJson.ToJsonString(Pretty));
            return historyJson;
        }
        // dictatecontext：現在的前景程式、選取的文字（驗證 UI Automation 讀選取，§5）
        if (args is ["dictatecontext", ..])
        {
            var probe = new DictationContext();
            return Later(() => Task.Run(() =>
            {
                var app = probe.Foreground();
                return (JsonNode)new JsonObject { ["exe"] = app?.Exe, ["name"] = app?.Name, ["selection"] = probe.Selection() };
            }));
        }
        if (args.FirstOrDefault() is not ("dictate" or "dictatefile" or "dictatestate" or "dictateset" or "dictateterms" or "dictatellm" or "dictatemodel" or "dictatelive" or "dictatekeys")) return null;
        if (DictationHost.Current is not { } dictation) return new JsonObject { ["error"] = "dictation not started" };
        var service = dictation.Service;
        switch (args[0])
        {
            case "dictate" when args.Length > 1:
                switch (args[1])
                {
                    case "start": return service.Start() is { } error ? new JsonObject { ["error"] = error } : Ok;
                    case "stop": service.Stop(); return Ok;
                    case "cancel": service.Cancel(); return Ok;
                    case "down": service.KeyDown(); return Ok;
                    case "up": service.KeyUp(); return Ok;
                    case "motion": SuikouMotion.Force = true; return Ok;
                    // 看提示框：一般提示不搖、出錯的提示輕搖（§12）
                    case "notice" or "problem": service.Show(args.Length > 2 ? args[2] : "沒聽到聲音", problem: args[1] == "problem"); return Ok;
                }
                return new JsonObject { ["error"] = "dictate start|stop|cancel|down|up|motion|notice|problem" };
            case "dictatefile" when args.Length > 1:
            {
                var path = args[1];
                var output = args.Skip(2).FirstOrDefault(a => a.EndsWith(".json", StringComparison.OrdinalIgnoreCase));
                var paste = args.Contains("--paste");
                var speed = args.Skip(2).FirstOrDefault(a => a.StartsWith("speed=", StringComparison.Ordinal)) is { } s
                    && double.TryParse(s[6..], NumberStyles.Float, CultureInfo.InvariantCulture, out var x) && x > 0 ? x : 1;
                // select=<選取的文字>：當成選了字（走改寫）；app=<執行檔名稱>：當成前景程式（看程式調語氣），同 Mac
                var select = args.Skip(2).FirstOrDefault(a => a.StartsWith("select=", StringComparison.Ordinal))?[7..];
                var app = args.Skip(2).FirstOrDefault(a => a.StartsWith("app=", StringComparison.Ordinal))?[4..] is { } exe
                    ? new AppTone.Target(exe, exe) : null;
                // --nowait：馬上回來、結果只寫進輸出檔，才能在「說話途中」下別的指令（換模型、改設定）
                if (args.Contains("--nowait"))
                {
                    _ = RunFile();
                    return Ok;
                }
                return Later(RunFile);

                async Task<JsonNode> RunFile()
                {
                    var r = await service.RunFile(path, paste, speed, select, app);
                    var json = new JsonObject
                    {
                        ["result"] = r.Text, ["seconds"] = Math.Round(r.Seconds, 3), ["polished"] = r.Polished, ["polishFailed"] = r.PolishFailed,
                        ["notice"] = service.CurrentNotice?.Text,
                        ["recognized"] = r.Recognized, ["finalSeconds"] = Math.Round(r.FinalSeconds, 3),
                        ["fixed"] = r.Fixed, ["edited"] = r.Edited, ["app"] = r.App,
                        ["system"] = r.System, ["taiwan"] = r.Taiwan, ["taiwanMs"] = Math.Round(r.TaiwanMs), ["taiwanWaitMs"] = Math.Round(r.TaiwanWaitMs),
                    };
                    if (r.Whole is { } whole) (json["whole"], json["wholeSeconds"]) = (whole, Math.Round(r.WholeSeconds, 3));
                    if (r.Error is { } error) json["error"] = error;
                    if (output is not null) File.WriteAllText(output, json.ToJsonString(Pretty));
                    return json;
                }
            }
            // dictateset <設定名稱> <值|-（刪掉）>：改 settings.json 的一個值（驗收時切 dictationEnabled、dictationPolish、openaiCompatibleBaseURL…）
            case "dictateset" when args.Length > 2:
                if (args[2] == "-") host.Settings.Set(args[1], (string?)null);
                else if (args[2] is "YES" or "NO") host.Settings.Set(args[1], args[2] == "YES");
                else host.Settings.Set(args[1], args[2]);
                host.Settings.NotifySummarizerChanged();
                return Ok;
            // dictatemodel <模型資料夾>|system|off：驗證用，台灣版改用這個資料夾（system＝強制原版；off＝照設定），同 Mac
            // dictatemodel import <zip 或資料夾>｜remove｜check｜catalog <網址>|off：同設定頁；網址只存在這台，不要寫進 repo
            case "dictatemodel" when args.Length > 1:
            {
                var model = dictation.Taiwan;
                switch (args[1])
                {
                    case "off": model.SetDebug(null, false); break;
                    case "system": model.SetDebug(null, true); break;
                    case "import" when args.Length > 2: return Later(async () => { await model.Import(args[2]); return TaiwanState(dictation); });
                    case "remove": return Later(async () => { await model.Remove(); return TaiwanState(dictation); });
                    case "check": _ = model.CheckForUpdate(manual: true); break;   // 不等下載完，進度看 dictatestate
                    case "catalog" when args.Length > 2: host.Settings.Set(TaiwanAsrModel.CatalogKey, args[2] == "off" ? null : args[2]); break;
                    default: model.SetDebug(args[1], false); break;
                }
                return Ok;
            }
            // dictateterms <詞,詞,…>|off：驗證用的詞彙表，加在使用者的詞彙表後面（不寫進資料庫，同 Mac）
            case "dictateterms" when args.Length > 1:
                service.DebugTerms = args[1] == "off" ? [] : args[1].Split(',', StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries);
                return Ok;
            // dictatellm <記錄.json> <回覆…>|off：假 AI（潤飾、改寫都用它），把送出去的提示詞寫進記錄、回固定的字（同 Mac）
            case "dictatellm" when args.Length > 1:
                if (args[1] == "off") service.DebugGenerate = null;
                else if (args.Length > 2)
                {
                    var log = args[1];
                    var reply = string.Join(' ', args[2..]);
                    service.DebugGenerate = (system, prompt) =>
                    {
                        File.WriteAllText(log, new JsonObject { ["system"] = system, ["prompt"] = prompt, ["reply"] = reply }.ToJsonString(Pretty));
                        return Task.FromResult(reply);
                    };
                }
                return Ok;
            // dictatekeys press|release <虛擬鍵碼> [掃描碼]、wheel：把按鍵事件直接交給掛鉤處理（遠端桌面斷線時用），回傳有沒有吞掉
            case "dictatekeys" when args is [_, "press" or "release", ..] && args.Length > 2:
                return new JsonObject { ["swallowed"] = dictation.Hook.Feed(int.Parse(args[2], CultureInfo.InvariantCulture), args[1] == "press",
                    args.Length > 3 ? uint.Parse(args[3], CultureInfo.InvariantCulture) : 0) };
            case "dictatekeys" when args is [_, "wheel"]: dictation.Hook.FeedWheel(); return Ok;
            // dictatekeys on|off：單獨的右 Alt、右 Ctrl 只記下 down／up／chord（看 dictatestate 的 keyEvents），不開麥克風，同 Mac
            case "dictatekeys" when args.Length > 1:
                dictation.Hook.DebugEvents = args[1] == "on" ? [] : null;
                return Ok;
            // dictatelive [輸出.json|clear]：開會即時逐字稿的每一句，原本的字、台灣版的字、有沒有採用、花多久（同 Mac；搭配 record-sim）
            case "dictatelive":
            {
                var lines = new JsonArray();
                foreach (var line in service.LiveLines)
                    lines.Add(new JsonObject
                    {
                        ["system"] = line.Original, ["taiwan"] = line.Taiwan, ["used"] = line.Used,
                        ["seconds"] = Math.Round(line.Seconds, 2), ["ms"] = Math.Round(line.Ms),
                    });
                if (args.Length > 1 && args[1] == "clear") service.ClearLiveLines();
                else if (args.Length > 1) File.WriteAllText(args[1], lines.ToJsonString(Pretty));
                return new JsonObject { ["lines"] = lines };
            }
            case "dictatestate":
            {
                var json = DictationState(dictation);
                if (args.Length > 1) File.WriteAllText(args[1], json.ToJsonString(Pretty));
                return json;
            }
        }
        return null;
    }

    static JsonNode TaiwanState(DictationHost dictation)
    {
        var model = dictation.Taiwan;
        var phase = model.Current;
        return new JsonObject
        {
            ["installed"] = model.Installed?.Name, ["id"] = model.Installed?.Id, ["bytes"] = model.Installed?.Bytes ?? 0,
            ["phase"] = phase.Step.ToString().ToLowerInvariant() + (phase.Step == TaiwanAsrModel.Step.Downloading ? $" {(int)(phase.Fraction * 100)}%" : ""),
            ["message"] = phase.Message, ["upToDate"] = model.UpToDate, ["catalog"] = model.HasCatalog, ["on"] = model.Enabled,
            ["active"] = model.Active?.Directory, ["ready"] = dictation.Service.TaiwanReady, ["failed"] = dictation.Service.TaiwanFailed,
        };
    }

    static JsonArray KeyEvents(List<string>? log)
    {
        var events = new JsonArray();
        if (log is not null) lock (log) foreach (var e in log) events.Add(e);
        return events;
    }

    static JsonObject DictationState(DictationHost dictation)
    {
        var service = dictation.Service;
        return new JsonObject
        {
            ["phase"] = service.Current.ToString().ToLowerInvariant(), ["editing"] = service.Editing,
            ["tapMode"] = service.TapMode,
            ["text"] = service.Text,
            ["lastResult"] = service.LastResult,
            ["notice"] = service.CurrentNotice?.Text,
            // Mac 是輔助使用權限；Windows 的 SendInput 不用權限，前景是系統管理員權限的視窗時才貼不進去
            ["trusted"] = !ClipboardPaste.ForegroundIsElevated(),
            ["enabled"] = service.Enabled,
            ["hotKey"] = service.HotKey?.ToString(),
            ["hotKeyRegistered"] = dictation.Hook.Installed,
            ["keyEvents"] = KeyEvents(dictation.Hook.DebugEvents),
            ["polish"] = service.PolishEnabled,
            ["polishSetting"] = service.PolishSetting,
            ["polishUnavailable"] = service.PolishUnavailable,
            ["ready"] = service.Ready,
            ["model"] = service.ModelState.ToString(),
            ["taiwanModel"] = TaiwanState(dictation),
            ["window"] = new JsonObject
            {
                ["visible"] = dictation.Window.Showing, ["shown"] = dictation.Window.Shown,
                ["beam"] = dictation.Window.BeamRunning, ["moving"] = dictation.Window.Moving,
                ["frame"] = new JsonArray(dictation.Window.Frame.X, dictation.Window.Frame.Y, dictation.Window.Frame.W, dictation.Window.Frame.H),
            },
        };
    }
}
#endif

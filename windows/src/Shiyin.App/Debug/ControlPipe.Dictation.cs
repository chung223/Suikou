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
    static readonly JsonSerializerOptions Pretty = new() { WriteIndented = true, Encoder = System.Text.Encodings.Web.JavaScriptEncoder.UnsafeRelaxedJsonEscaping };

    static JsonNode? Dictation(AppHost host, string[] args)
    {
        if (args.FirstOrDefault() is not ("dictate" or "dictatefile" or "dictatestate" or "dictateset")) return null;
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
                }
                return new JsonObject { ["error"] = "dictate start|stop|cancel|down|up" };
            case "dictatefile" when args.Length > 1:
            {
                var path = args[1];
                var output = args.Skip(2).FirstOrDefault(a => a.EndsWith(".json", StringComparison.OrdinalIgnoreCase));
                var paste = args.Contains("--paste");
                var speed = args.Skip(2).FirstOrDefault(a => a.StartsWith("speed=", StringComparison.Ordinal)) is { } s
                    && double.TryParse(s[6..], NumberStyles.Float, CultureInfo.InvariantCulture, out var x) && x > 0 ? x : 1;
                return Later(async () =>
                {
                    var r = await service.RunFile(path, paste, speed);
                    var json = new JsonObject
                    {
                        ["result"] = r.Text, ["seconds"] = Math.Round(r.Seconds, 3), ["polished"] = r.Polished, ["polishFailed"] = r.PolishFailed,
                        ["notice"] = service.CurrentNotice?.Text,
                        ["recognized"] = r.Recognized, ["finalSeconds"] = Math.Round(r.FinalSeconds, 3),
                    };
                    if (r.Whole is { } whole) (json["whole"], json["wholeSeconds"]) = (whole, Math.Round(r.WholeSeconds, 3));
                    if (r.Error is { } error) json["error"] = error;
                    if (output is not null) File.WriteAllText(output, json.ToJsonString(Pretty));
                    return json;
                });
            }
            // dictateset <設定名稱> <值|-（刪掉）>：改 settings.json 的一個值（驗收時切 dictationEnabled、dictationPolish、openaiCompatibleBaseURL…）
            case "dictateset" when args.Length > 2:
                if (args[2] == "-") host.Settings.Set(args[1], (string?)null);
                else if (args[2] is "YES" or "NO") host.Settings.Set(args[1], args[2] == "YES");
                else host.Settings.Set(args[1], args[2]);
                host.Settings.NotifySummarizerChanged();
                return Ok;
            case "dictatestate":
            {
                var json = DictationState(dictation);
                if (args.Length > 1) File.WriteAllText(args[1], json.ToJsonString(Pretty));
                return json;
            }
        }
        return null;
    }

    static JsonObject DictationState(DictationHost dictation)
    {
        var service = dictation.Service;
        return new JsonObject
        {
            ["phase"] = service.Current.ToString().ToLowerInvariant(),
            ["tapMode"] = service.TapMode,
            ["text"] = service.Text,
            ["lastResult"] = service.LastResult,
            ["notice"] = service.CurrentNotice?.Text,
            // Mac 是輔助使用權限；Windows 的 SendInput 不用權限，前景是系統管理員權限的視窗時才貼不進去
            ["trusted"] = !ClipboardPaste.ForegroundIsElevated(),
            ["enabled"] = service.Enabled,
            ["hotKey"] = service.HotKey?.ToString(),
            ["hotKeyRegistered"] = dictation.Hook.Installed,
            ["polish"] = service.PolishEnabled,
            ["polishSetting"] = service.PolishSetting,
            ["polishUnavailable"] = service.PolishUnavailable,
            ["ready"] = service.Ready,
            ["model"] = service.ModelState.ToString(),
            ["window"] = new JsonObject
            {
                ["visible"] = dictation.Window.Showing, ["shown"] = dictation.Window.Shown,
                ["frame"] = new JsonArray(dictation.Window.Frame.X, dictation.Window.Frame.Y, dictation.Window.Frame.W, dictation.Window.Frame.H),
            },
        };
    }
}
#endif

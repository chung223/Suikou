using System.Text;
using System.Text.RegularExpressions;

namespace Shiyin.Suikou;

/// <summary>
/// 隨口（拾音的分支版，docs/dictation.md §0）的身分：資料夾、DEBUG 管道、單一實例鎖、認證管理員、通知的名稱，
/// 以及介面上「拾音／Shiyin」顯示成「隨口／Suikou」的規則。
/// 上游的檔案只改成引用這裡的常數（每處一行），合併原作者的更新時衝突最少；原始碼裡的介面文字不改，
/// 由 <see cref="Shiyin.Localization.L"/> 取字之後統一換（app 啟動時打開，單元測試不開，上游的測試照舊）
/// </summary>
public static partial class Brand
{
    /// <summary>%LOCALAPPDATA% 底下的資料夾（官方拾音是 Shiyin）</summary>
    public const string DataFolder = "Suikou";
    /// <summary>DEBUG 控制通道的具名管道（官方是 shiyin-debug）</summary>
    public const string DebugPipe = "suikou-debug";
    /// <summary>單一實例鎖（AppInstance 的 key，官方是 ShiyinMain）</summary>
    public const string InstanceKey = "SuikouMain";
    /// <summary>認證管理員裡 API key 的目標名稱前綴（官方是 com.weiwei.shiyin.apikey），跟 Mac 的 bundle id 同一個前綴</summary>
    public const string CredentialService = "men.chung.suikou.apikey";
    /// <summary>通知的 AppUserModelID（官方是 Weiwei.Shiyin）</summary>
    public const string ToastAppId = "Chung.Suikou";
    /// <summary>點通知時開 app 的網址開頭（官方是 shiyin:）。企業伺服器登入的回呼仍是 shiyin://auth（伺服器那邊登記的），分支版收不到</summary>
    public const string UrlScheme = "suikou";

    /// <summary>
    /// 執行中的是隨口（同 Mac 的 Brand.isSuikou）：app 啟動時打開，單元測試預設關著，上游的測試照舊。
    /// 打開時：拾音雲端當作沒開放、第一次引導沒有「帳號」那一步、不跳舊用戶的登入對話框、設定不列「帳號」頁
    /// </summary>
    public static bool IsSuikou { get; set; }

    /// <summary>不檢查原作者的更新（§0）</summary>
    public static readonly bool CheckUpstreamUpdates = false;
    /// <summary>不送匿名使用統計（§0、§9）：就算建置時帶了統計網址也不送</summary>
    public static readonly bool SendUsageStats = false;
    /// <summary>「回報問題」會開原作者 GitHub 的 issue：分支版先拿掉（設定的按鈕、使用說明那一條）</summary>
    public static readonly bool ProblemReport = false;

    public const string NameZh = "隨口", NameHans = "随口", NameEn = "Suikou";   // l10n-skip

    /// <summary>
    /// 「關於」視窗加的修改聲明（AGPL-3.0 第 5 條 a：修改版要寫明改過、什麼時候改的）。
    /// 不經過 L.T，所以裡面的「拾音」不會被換掉
    /// </summary>
    public const string ModifiedNotice =
        "隨口改自拾音 Shiyin（https://github.com/juinwei7/Shiyin，AGPL-3.0），2026-12 起加入語音輸入。Suikou is a modified version of Shiyin.";   // l10n-skip

    /// <summary>原作者的服務名稱：照原名顯示，不換成隨口（換了會讓人以為是分支版自己的服務）</summary>
    static readonly string[] Kept = ["拾音雲端", "拾音云端", "拾音伺服器", "拾音服务器", "Shiyin Cloud", "Shiyin server", "Shiyin Server"];   // l10n-skip

    static readonly Regex Url = new(@"[a-z][a-z0-9+.-]*://\S+", RegexOptions.Compiled | RegexOptions.IgnoreCase);

    /// <summary>
    /// 介面文字裡的「拾音」換成「隨口」（簡體介面「随口」）、「Shiyin」換成「Suikou」。
    /// 原作者的服務名稱（<see cref="Kept"/>）和網址不換；小寫的 shiyin（檔名、網址、內部代號）不換
    /// </summary>
    public static string Display(string text, bool simplified = false)
    {
        if (text.Length == 0 || (!text.Contains("拾音", StringComparison.Ordinal) && !text.Contains("Shiyin", StringComparison.Ordinal))) return text;   // l10n-skip
        var kept = new List<string>();
        string Hold(string s)
        {
            kept.Add(s);
            return "\u0001" + (kept.Count - 1) + "\u0002";
        }
        var t = Url.Replace(text, m => Hold(m.Value));
        foreach (var name in Kept)
            if (t.Contains(name, StringComparison.Ordinal)) t = t.Replace(name, Hold(name), StringComparison.Ordinal);
        t = t.Replace("拾音", simplified ? NameHans : NameZh, StringComparison.Ordinal).Replace("Shiyin", NameEn, StringComparison.Ordinal);   // l10n-skip
        if (kept.Count == 0) return t;
        var result = new StringBuilder(t.Length);
        for (var i = 0; i < t.Length; i++)
        {
            if (t[i] == '\u0001')
            {
                var close = t.IndexOf('\u0002', i);
                result.Append(kept[int.Parse(t.AsSpan(i + 1, close - i - 1), System.Globalization.CultureInfo.InvariantCulture)]);
                i = close;
            }
            else result.Append(t[i]);
        }
        return result.ToString();
    }
}

using System.Text;

namespace Shiyin.Suikou;

/// <summary>
/// 語音輸入的英文詞校正（docs/dictation.md §5）：照 Mac 的 Sources/Shiyin/Dictation/EnglishTermFix.swift 一行一行移植，
/// 規則、常見詞表一樣，結果照共用的例子（shared/fixtures/english-term-fix.json）比，要改兩邊一起改。
/// 中文裡夾的英文，辨識器常拼錯（Xcold、comit、Cloudfler）、大小寫不對（line、ICloud、SWIFTUI）或拆開（Swift UI）。
/// 辨識完、潤飾之前，拿常見英文詞（內建）加上「詞彙」頁裡的英文詞比對：
///   ・只差大小寫或空格：換成詞表的寫法（line→LINE、ICloud→iCloud、Swift UI→SwiftUI）
///   ・拼錯：跟詞表裡的詞只差一兩個字母、而且本身不是英文單字，換成那個詞（Xcold→Xcode、comit→commit）
/// 規則定得很緊：3 個字母以下的不猜、本身是英文單字的不猜、有兩個一樣近的詞時不猜；
/// 連在一起的兩三個英文字只在去掉空格後完全對得上時合併（Swift UI→SwiftUI、google drive→Google Drive）。
/// 「是不是英文單字」查 Resources/Suikou/English/english-words.txt（SCOWL，打包在 Assets\Suikou）；找不到就只改大小寫與空格、不猜拼錯
/// </summary>
public static class EnglishTermFix
{
    /// <summary>中文對話裡常夾的英文詞（照常見寫法，同 Mac）。只放專有名詞與工作上常講的詞；小寫普通詞只拿來修拼錯，不改大小寫</summary>
    public static readonly string[] CommonTerms =
    [
        "iPhone", "iPad", "Mac", "MacBook", "Apple Watch", "AirPods", "iCloud", "App Store", "Google", "Google Drive",
        "Google Meet", "Gmail", "YouTube", "Facebook", "Instagram", "LINE", "Threads", "WhatsApp", "Telegram", "Discord",
        "Slack", "Zoom", "Teams", "Notion", "Excel", "Word", "PowerPoint", "PDF", "email", "Wi-Fi", "Bluetooth", "USB",
        "VPN", "NAS", "DNS", "API", "SDK", "UI", "UX", "AI", "ChatGPT", "Claude", "Gemini", "OpenAI", "GitHub", "Git",
        "commit", "merge", "branch", "PR", "code review", "review", "bug", "debug", "deploy", "server", "database",
        "backend", "frontend", "Xcode", "Swift", "SwiftUI", "Python", "JavaScript", "TypeScript", "React", "Node.js",
        "Docker", "Linux", "Windows", "Cloudflare", "AWS", "TestFlight", "beta", "demo", "feature", "release", "update",
        "version", "login", "password", "account", "token", "script", "spec", "issue", "ticket", "sprint", "deadline",
        "meeting", "schedule", "project", "budget", "KPI", "slide", "proposal", "report", "confirm", "follow up", "OK",
        "Uber", "Netflix", "Spotify", "Podcast", "icon", "logo", "layout", "Figma", "Canva", "Photoshop", "browser",
        "Chrome", "Safari", "QR code", "online", "offline", "CEO", "HR",
    ];

    public sealed record Result(string Text, int Replaced);

    /// <summary>
    /// words：使用者的詞（「詞彙」頁），英文的照他的寫法。
    /// isEnglishWord：這個字是不是英文單字（是就不當拼錯來猜），傳小寫；null＝只改大小寫與空格，不猜拼錯
    /// </summary>
    public static Result Apply(string text, IEnumerable<string> words, Func<string, bool>? isEnglishWord)
    {
        var userWords = words as IReadOnlyCollection<string> ?? [.. words];
        if (!text.Any(IsAsciiLetter)) return new(text, 0);
        // 使用者的詞優先（同一個寫法時用他的大小寫）
        var table = new Dictionary<string, string>(StringComparer.Ordinal);
        foreach (var t in CommonTerms) table[Key(t)] = t;
        foreach (var w in userWords)
        {
            if (!w.Any(IsAsciiLetter) || !w.All(char.IsAscii) || w.Length > 30) continue;
            var k = Key(w);
            if (k.Length >= 2) table[k] = w;
        }

        var output = new StringBuilder();
        var replaced = 0;
        var i = 0;
        while (i < text.Length)
        {
            if (!IsWordStart(text, i))
            {
                output.Append(text[i]);
                i++;
                continue;
            }
            // 一段連續的英文字（中間只隔一個空格）
            var spans = new List<(int Start, int End)>();
            var j = i;
            while (j < text.Length && IsLatin(text[j]))
            {
                var e = j;
                while (e < text.Length && (IsLatin(text[e]) || text[e] == '.' || text[e] == '-')) e++;
                while (e > j && (text[e - 1] == '.' || text[e - 1] == '-')) e--;
                spans.Add((j, e));
                if (e + 1 < text.Length && text[e] == ' ' && IsLatin(text[e + 1])) j = e + 1;
                else break;
            }
            var w = 0;
            while (w < spans.Count)
            {
                var done = false;
                // 兩三個字合起來完全對得上
                for (var n = Math.Min(3, spans.Count - w); n >= 2; n--)
                {
                    var s = text[spans[w].Start..spans[w + n - 1].End];
                    if (table.TryGetValue(Key(s), out var canon))
                    {
                        output.Append(canon);
                        if (canon != s) replaced++;
                        w += n;
                        done = true;
                        break;
                    }
                }
                if (done)
                {
                    if (w < spans.Count) output.Append(' ');
                    continue;
                }
                var word = text[spans[w].Start..spans[w].End];
                var fixedWord = Fix(word, table, isEnglishWord);
                output.Append(fixedWord);
                if (fixedWord != word) replaced++;
                w++;
                if (w < spans.Count) output.Append(' ');
            }
            i = spans[^1].End;
        }
        var result = output.ToString();
        // 拼錯的修好之後，再看能不能跟旁邊的字合成一個詞（goodle drive→Google drive→Google Drive）
        if (replaced > 0 && result != text)
        {
            var again = Apply(result, userWords, isEnglishWord);
            return new(again.Text, replaced + again.Replaced);
        }
        return new(result, replaced);
    }

    static string Fix(string s, Dictionary<string, string> table, Func<string, bool>? isEnglishWord)
    {
        var k = Key(s);
        if (table.TryGetValue(k, out var canon))
            // 詞表是小寫普通詞時不改大小寫（Review、Bug 句首大寫是辨識器的習慣，留著）
            return canon == canon.ToLowerInvariant() ? s : canon;
        if (isEnglishWord is null || k.Length < 4 || !k.All(char.IsAsciiLetter) || isEnglishWord(s.ToLowerInvariant())) return s;
        // 7 個字母以上可以差兩個，以下只能差一個（6 個字母差兩個時，icland 會被猜成 iCloud，其實是 icon）
        static int Allowed(int n) => n >= 7 ? 2 : 1;
        string? best = null;
        var bestDistance = int.MaxValue;
        var tie = false;
        foreach (var (tk, term) in table)
        {
            if (Math.Abs(tk.Length - k.Length) > 2 || tk.Length < 4) continue;
            var d = Distance(k, tk);
            if (d > Allowed(Math.Max(k.Length, tk.Length))) continue;
            if (best is null || d < bestDistance)
            {
                best = term;
                bestDistance = d;
                tie = false;
            }
            else if (d == bestDistance && term != best) tie = true;
        }
        return best is null || tie ? s : best;
    }

    /// <summary>比對用：小寫、只留英文字母與數字</summary>
    public static string Key(string s)
    {
        var b = new StringBuilder(s.Length);
        foreach (var c in s.ToLowerInvariant())
            if (char.IsAsciiLetterOrDigit(c)) b.Append(c);
        return b.ToString();
    }

    static bool IsAsciiLetter(char c) => char.IsAsciiLetter(c);
    static bool IsLatin(char c) => char.IsAsciiLetterOrDigit(c);
    static bool IsWordStart(string s, int i) => char.IsAsciiLetter(s[i]) && (i == 0 || !IsLatin(s[i - 1]));

    /// <summary>編輯距離（相鄰兩字母對調算一步）</summary>
    public static int Distance(string a, string b)
    {
        if (a.Length == 0) return b.Length;
        if (b.Length == 0) return a.Length;
        var d = new int[a.Length + 1, b.Length + 1];
        for (var i = 0; i <= a.Length; i++) d[i, 0] = i;
        for (var j = 0; j <= b.Length; j++) d[0, j] = j;
        for (var i = 1; i <= a.Length; i++)
            for (var j = 1; j <= b.Length; j++)
            {
                var cost = a[i - 1] == b[j - 1] ? 0 : 1;
                d[i, j] = Math.Min(Math.Min(d[i - 1, j] + 1, d[i, j - 1] + 1), d[i - 1, j - 1] + cost);
                if (i > 1 && j > 1 && a[i - 1] == b[j - 2] && a[i - 2] == b[j - 1]) d[i, j] = Math.Min(d[i, j], d[i - 2, j - 2] + 1);
            }
        return d[a.Length, b.Length];
    }

    // MARK: 英文詞表

    /// <summary>讀一份「一行一個小寫單字」的詞表；讀不到是 null</summary>
    public static HashSet<string>? LoadWords(string path)
    {
        try
        {
            var words = new HashSet<string>(StringComparer.Ordinal);
            foreach (var line in File.ReadLines(path))
            {
                var word = line.Trim();
                if (word.Length > 0) words.Add(word);
            }
            return words;
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException) { return null; }
    }

    /// <summary>App 裡的詞表（Assets\Suikou\english-words.txt）：第一次用到才讀，之後只讀不寫，哪個執行緒查都行</summary>
    static readonly Lazy<HashSet<string>?> Bundled = new(() => LoadWords(Path.Combine(AppContext.BaseDirectory, "Assets", "Suikou", "english-words.txt")));

    /// <summary>找不到詞表時是 null：Apply 就只改大小寫與空格</summary>
    public static Func<string, bool>? BundledIsEnglishWord => Bundled.Value is { } words ? words.Contains : null;
}

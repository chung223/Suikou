// 語音輸入的英文詞校正（docs/dictation.md §5）。從 Murmo（ios/Packages/ZhuyinKit/Sources/ZhuyinKit/VoiceEnglishFix.swift，
// 最早是貼貼 Pastee 的）移植，2026-12-20。規則、常見詞表跟那兩份一樣，要改三邊一起改。
//
// 中文裡夾的英文，辨識器常拼錯（Xcold、comit、Cloudfler）、大小寫不對（line、ICloud、SWIFTUI）或拆開（Swift UI）。
// 辨識完、潤飾之前，拿常見英文詞（內建）加上「詞彙」頁裡的英文詞比對：
//   ・只差大小寫或空格：換成詞表的寫法（line→LINE、ICloud→iCloud、Swift UI→SwiftUI）
//   ・拼錯：跟詞表裡的詞只差一兩個字母、而且本身不是英文單字，換成那個詞（Xcold→Xcode、comit→commit）
// 規則定得很緊：
//   ・3 個字母以下的不猜（KDF、Nes、zom 這種猜錯機率太高）
//   ・本身是英文單字的不猜（world、spring、lock 可能就是本人說的）
//   ・有兩個一樣近的詞時不猜
//   ・連在一起的兩三個英文字只在去掉空格後完全對得上時合併（Swift UI→SwiftUI、google drive→Google Drive）
// 2026-12-19 在 Murmo 量過（合成語音中英夾雜盲測 30 句、80 個英文詞，完全對）：SenseVoice 原樣 40%、加這層 71%；
// 台灣華語 5,013 句只改到 2 處（google→Google、ai→AI）。全部在本機做，不連網。
//
// 「是不是英文單字」查 Resources/Suikou/English/english-words.txt（SCOWL 詞表，6 萬多字，取自 Murmo 的 english-words.txt
// 第一欄；授權 LICENSE-SCOWL.txt）。打包時放進 App 的 Resources；找不到就只改大小寫與空格、不猜拼錯。
import Foundation

enum EnglishTermFix {
    /// 中文對話裡常夾的英文詞（照常見寫法）。只放專有名詞與工作上常講的詞；小寫普通詞只拿來修拼錯，不改大小寫
    static let commonTerms: [String] = [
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
    ]

    struct Result: Equatable, Sendable {
        let text: String
        /// 改了幾處
        let replaced: Int
    }

    /// words：使用者的詞（「詞彙」頁），英文的照他的寫法。
    /// isEnglishWord：這個字是不是英文單字（是就不當拼錯來猜）。預設查內建詞表；給 nil＝只改大小寫與空格，不猜拼錯
    static func apply(_ text: String, words: [String] = [],
                      isEnglishWord: ((String) -> Bool)? = bundledIsEnglishWord) -> Result {
        guard text.contains(where: { $0.isASCII && $0.isLetter }) else { return .init(text: text, replaced: 0) }
        // 使用者的詞優先（同一個寫法時用他的大小寫）
        var table: [String: String] = [:]
        for t in commonTerms { table[key(t)] = t }
        for w in words where w.contains(where: { $0.isASCII && $0.isLetter }) && w.allSatisfy({ $0.isASCII }) && w.count <= 30 {
            let k = key(w)
            if k.count >= 2 { table[k] = w }
        }

        var out = ""
        var replaced = 0
        let chars = Array(text)
        var i = 0
        while i < chars.count {
            guard isWordStart(chars, i) else { out.append(chars[i]); i += 1; continue }
            // 一段連續的英文字（中間只隔一個空格）
            var spans: [Range<Int>] = []
            var j = i
            while j < chars.count, isLatin(chars[j]) {
                var e = j
                while e < chars.count, isLatin(chars[e]) || chars[e] == "." || chars[e] == "-" { e += 1 }
                while e > j, chars[e - 1] == "." || chars[e - 1] == "-" { e -= 1 }
                spans.append(j..<e)
                if e + 1 < chars.count, chars[e] == " ", isLatin(chars[e + 1]) { j = e + 1 } else { j = e; break }
            }
            var w = 0
            while w < spans.count {
                var done = false
                // 兩三個字合起來完全對得上
                for n in stride(from: min(3, spans.count - w), through: 2, by: -1) {
                    let s = String(chars[spans[w].lowerBound..<spans[w + n - 1].upperBound])
                    if let canon = table[key(s)] {
                        out += canon
                        if canon != s { replaced += 1 }
                        w += n
                        done = true
                        break
                    }
                }
                if done {
                    if w < spans.count { out.append(" ") }
                    continue
                }
                let s = String(chars[spans[w]])
                let fixed = fix(s, table: table, isEnglishWord: isEnglishWord)
                out += fixed
                if fixed != s { replaced += 1 }
                w += 1
                if w < spans.count { out.append(" ") }
            }
            i = spans.last!.upperBound
        }
        // 拼錯的修好之後，再看能不能跟旁邊的字合成一個詞（goodle drive→Google drive→Google Drive）
        if replaced > 0, out != text {
            let again = apply(out, words: words, isEnglishWord: isEnglishWord)
            return .init(text: again.text, replaced: replaced + again.replaced)
        }
        return .init(text: out, replaced: replaced)
    }

    private static func fix(_ s: String, table: [String: String], isEnglishWord: ((String) -> Bool)?) -> String {
        let k = key(s)
        if let canon = table[k] {
            // 詞表是小寫普通詞時不改大小寫（Review、Bug 句首大寫是辨識器的習慣，留著）
            return canon == canon.lowercased() ? s : canon
        }
        guard let isEnglishWord, k.count >= 4, k.allSatisfy({ $0.isLetter }), !isEnglishWord(s.lowercased()) else { return s }
        // 7 個字母以上可以差兩個，以下只能差一個（6 個字母差兩個時，icland 會被猜成 iCloud，其實是 icon）
        func allowed(_ n: Int) -> Int { n >= 7 ? 2 : 1 }
        var best: (dist: Int, term: String)?
        var tie = false
        for (tk, canon) in table where abs(tk.count - k.count) <= 2 && tk.count >= 4 {
            let d = distance(Array(k), Array(tk))
            guard d <= allowed(max(k.count, tk.count)) else { continue }
            if best == nil || d < best!.dist { best = (d, canon); tie = false } else if d == best!.dist, canon != best!.term { tie = true }
        }
        guard let b = best, !tie else { return s }
        return b.term
    }

    /// 比對用：小寫、只留字母數字
    static func key(_ s: String) -> String {
        String(s.lowercased().filter { ($0.isASCII && ($0.isLetter || $0.isNumber)) })
    }

    private static func isLatin(_ c: Character) -> Bool { c.isASCII && (c.isLetter || c.isNumber) }

    private static func isWordStart(_ chars: [Character], _ i: Int) -> Bool {
        chars[i].isASCII && chars[i].isLetter && (i == 0 || !isLatin(chars[i - 1]))
    }

    /// 編輯距離（相鄰兩字母對調算一步）
    static func distance(_ a: [Character], _ b: [Character]) -> Int {
        if a.isEmpty { return b.count }
        if b.isEmpty { return a.count }
        var d = [[Int]](repeating: [Int](repeating: 0, count: b.count + 1), count: a.count + 1)
        for i in 0...a.count { d[i][0] = i }
        for j in 0...b.count { d[0][j] = j }
        for i in 1...a.count {
            for j in 1...b.count {
                let cost = a[i - 1] == b[j - 1] ? 0 : 1
                d[i][j] = min(d[i - 1][j] + 1, d[i][j - 1] + 1, d[i - 1][j - 1] + cost)
                if i > 1, j > 1, a[i - 1] == b[j - 2], a[i - 2] == b[j - 1] { d[i][j] = min(d[i][j], d[i - 2][j - 2] + 1) }
            }
        }
        return d[a.count][b.count]
    }

    // MARK: 英文詞表

    /// 讀一份「一行一個小寫單字」的詞表
    static func loadWords(_ url: URL) -> Set<String>? {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        return Set(text.split(whereSeparator: \.isNewline).map(String.init))
    }

    /// App 裡的詞表（第一次用到才讀，約 60 萬位元組；之後只讀不寫，哪個執行緒查都行）
    private static let bundledWords: Set<String>? =
        Bundle.main.url(forResource: "english-words", withExtension: "txt").flatMap(loadWords)

    /// 找不到詞表時是 nil：apply 就只改大小寫與空格
    static var bundledIsEnglishWord: ((String) -> Bool)? {
        guard let words = bundledWords else { return nil }
        return { words.contains($0) }
    }
}

// 從貼貼（同一位作者）搬來，跟 PasteeTyping/Sources/ZhuyinKit/VoiceTextTidy.swift（8f53fc5）同一份，只改了這兩行說明：規則先在貼貼改、
// 跑過那邊的考題再整個檔案複製過來，兩邊才不會各改各的。
// 聽寫結果的固定整理（不叫模型，每次都做，沒有 Apple 智慧的手機也有）。
// 手機內建辨識器（zh-TW）常在全形標點前多一個空白：「人生如戲 ，全靠演技」。
// 2026-12-19 量 Common Voice 19 zh-TW 測試集：5,013 句裡 282 句有。
import Foundation

public enum VoiceTextTidy {
    /// 全形標點前面不留空白
    private static let fullWidthPunct: Set<Character> = ["，", "。", "？", "！", "、", "；", "：", "」", "』", "）"]

    public static func apply(_ text: String) -> String {
        guard text.contains(where: \.isWhitespace) else { return text }
        var out = ""
        var pendingSpace = ""
        for ch in text {
            if ch == " " || ch == "\u{3000}" {
                pendingSpace.append(ch)
                continue
            }
            if !pendingSpace.isEmpty {
                if !fullWidthPunct.contains(ch) { out += pendingSpace }
                pendingSpace = ""
            }
            out.append(ch)
        }
        return out + pendingSpace
    }

    /// 整理後的字把原文裡「中文 英數」「英數 中文」之間的空白補回來（模型常擠掉：下午 3點→下午3點）。
    /// 只補原文本來就有的那一對，不自己加
    public static func restoreSpacing(_ output: String, original: String) -> String {
        var pairs: [(String, String)] = []
        let o = Array(original)
        for i in 1..<max(o.count - 1, 1) where o[i] == " " {
            let l = o[i - 1], r = o[i + 1]
            if (isHan(l) && isAlnum(r)) || (isAlnum(l) && isHan(r)) { pairs.append((String(l), String(r))) }
        }
        guard !pairs.isEmpty else { return output }
        var s = output
        for (l, r) in Set(pairs.map { $0.0 + "\u{1}" + $0.1 }).map({ p -> (String, String) in
            let parts = p.split(separator: "\u{1}"); return (String(parts[0]), String(parts[1]))
        }) {
            s = s.replacingOccurrences(of: l + r, with: l + " " + r)
        }
        return s
    }

    /// 手機辨識結果打出去或交給模型整理之前的固定整理：標點前的空白、沒標點的改口補逗號、確定是贅字的刪掉
    public static func prepare(_ text: String) -> String {
        stripFillers(SpokenCorrection.punctuate(apply(text)))
    }

    // MARK: 贅字（規則，只刪確定是贅字的）

    /// 子句開頭的語氣詞（「嗯嗯好」「呃這個問題」「欸就是」）
    private static let interjections: [Character] = ["嗯", "呃", "欸", "唉"]
    /// 整個子句只有這些就刪掉（「那個，你覺得…」「…開個會這樣子，對啊。」）；對啊類不刪第一個子句（可能是在回答）
    private static let fillerClauses: Set<String> = ["嗯", "呃", "欸", "那個", "就是", "就是說", "然後", "這樣子", "這樣"]
    private static let agreeClauses: Set<String> = ["對啊", "對啊對啊", "對對對", "對對", "對呀"]
    /// 講話卡住重複的字詞（「我我覺得」「這個這個方案」）。只收常卡住的虛詞；「謝謝、看看、休息休息」不動
    private static let stutterOne: Set<Character> = ["我", "你", "他", "她", "就", "那", "這", "在"]
    private static let stutterTwo = ["這個", "那個", "就是", "然後", "其實", "應該", "但是", "所以", "因為", "我們", "可是", "如果", "可能", "我覺得"]

    /// 刪確定是贅字的：子句開頭的嗯呃欸、只有贅字的子句、子句開頭接英文的「那個」、卡住重複的字詞。
    /// 模型整理之前先做（給模型乾淨一點的字），整理沒做成時打出去的也是這個
    public static func stripFillers(_ text: String) -> String {
        var s = text
        for w in stutterTwo {
            while s.contains(w + w) { s = s.replacingOccurrences(of: w + w, with: w) }
        }
        var chars = Array(s)
        var i = 1
        while i < chars.count {
            if chars[i] == chars[i - 1], stutterOne.contains(chars[i]) { chars.remove(at: i) } else { i += 1 }
        }
        s = String(chars)

        let breaks: Set<Character> = ["，", "。", "！", "？", "；", "、", ",", "!", "?", ";"]
        var clauses: [(text: String, sep: String)] = []
        var cur = ""
        for ch in s {
            if breaks.contains(ch) { clauses.append((cur, String(ch))); cur = "" } else { cur.append(ch) }
        }
        if !cur.isEmpty || clauses.isEmpty { clauses.append((cur, "")) }

        var out: [(text: String, sep: String)] = []
        for (n, c) in clauses.enumerated() {
            var t = Substring(c.text).drop(while: \.isWhitespace)
            while let f = t.first, interjections.contains(f) {
                t = t.dropFirst().drop(while: \.isWhitespace)
            }
            var body = String(t)
            let trimmed = body.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty || fillerClauses.contains(trimmed) || (n > 0 && agreeClauses.contains(trimmed)) {
                // 整個子句刪掉；句尾的標點要留給前一個子句（「…開會這樣子。」→「…開會。」）
                if !out.isEmpty, c.sep != "，", c.sep != "、", c.sep != "," { out[out.count - 1].sep = c.sep }
                continue
            }
            if body.hasPrefix("那個 "), let next = body.dropFirst(3).first, next.isASCII, next.isLetter {
                body = String(body.dropFirst(3))
            }
            body = dropLeadingFillerChain(body)
            body = dropFillerNage(body)
            out.append((body, c.sep))
        }
        guard !out.isEmpty else { return text }
        return out.map { $0.text + $0.sep }.joined()
    }

    /// 子句開頭一串贅字（「就是那個我剛剛…」「然後呃我覺得…」）：一串裡至少兩個、而且後面接的是人稱或時間才刪。
    /// 只有一個「然後」「就是」的留著（可能是在接話）
    private static let chainWords = ["就是說", "就是", "然後", "那個", "嗯", "呃", "欸"]
    private static let afterFiller = ["我們", "你們", "他們", "我", "你", "妳", "他", "她", "今天", "明天", "後天", "昨天", "早上", "上午", "中午", "下午", "晚上", "這個", "這邊", "剛剛", "現在"]
    static func dropLeadingFillerChain(_ body: String) -> String {
        var rest = Substring(body)
        var count = 0
        while let w = chainWords.first(where: { rest.hasPrefix($0) }) {
            rest = rest.dropFirst(w.count).drop(while: \.isWhitespace)
            count += 1
        }
        guard count >= 2, afterFiller.contains(where: { rest.hasPrefix($0) }) else { return body }
        return String(rest)
    }

    /// 句中的「那個」後面直接接人稱或時間＝口頭禪（「我跟你說喔那個明天的活動」）；接名詞的是指示詞（那個人、那個箱子），不動
    static func dropFillerNage(_ body: String) -> String {
        guard body.contains("那個") else { return body }
        var out = ""
        var rest = Substring(body)
        while let r = rest.range(of: "那個") {
            let after = rest[r.upperBound...].drop(while: \.isWhitespace)
            out += rest[..<r.lowerBound]
            if afterFiller.contains(where: { after.hasPrefix($0) }) && !after.hasPrefix("這個") {
                rest = after
            } else {
                out += rest[r]
                rest = rest[r.upperBound...]
            }
        }
        return out + rest
    }

    /// 句尾是「嗎」「呢」的問句補問號（辨識器常整句沒標點、模型偶爾沒補）
    public static func questionMark(_ text: String) -> String {
        var s = text
        while let last = s.last, last == " " { s.removeLast() }
        var end = s
        if let last = end.last, "。.".contains(last) { end.removeLast() }
        guard let last = end.last, last == "嗎" || last == "呢" || ((last == "啊" || last == "呀") && end.dropLast().last.map { "嗎呢".contains($0) } == true) else {
            return text
        }
        return end + "？"
    }

    private static func isHan(_ c: Character) -> Bool {
        c.unicodeScalars.first.map { (0x4E00...0x9FFF).contains($0.value) || (0x3400...0x4DBF).contains($0.value) } ?? false
    }

    private static func isAlnum(_ c: Character) -> Bool { c.isASCII && (c.isLetter || c.isNumber) }
}

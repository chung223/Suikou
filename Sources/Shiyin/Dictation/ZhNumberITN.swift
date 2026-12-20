// 語音結果的中文數字 → 阿拉伯數字（保守版，照台灣一般寫法）。從 Yoin feat/tw-asr-model（9012889）照抄，規則同 tw-asr 的
// scripts/num_itn.py，要一模一樣：要改規則先跟 tw-asr 那邊講，貼貼、Yoin、隨口一起改。
// 隨口用在台灣版辨識（Dictation/TaiwanASR.swift）：轉台灣繁體之後、搬標點之前。
// Yoin 用在台灣版 SenseVoice：它用「不轉數字」模式（woitn）辨識（轉數字模式會讓微調過的模型英文變差），由
// `TranscriptPostProcessor` 在轉完繁體、台灣用語之後套用（`Options.numberITN`）。
// 規則逐條照抄 tw-asr 專案的 scripts/num_itn.py（兩邊要一模一樣，測試用同一批句子對照）：
//   轉：兩個字以上的數字（十一、四十五、一千兩百、六十五萬→65萬）、念成一串的號碼（零九一二→0912、三零五→305、二零二六年→2026年）、
//       單一數字接月號日點樓元歲（三月、五號、六點、三樓、五元、八歲）、百分之三十→30%、3點5（不是時間）→3.5。
//   不轉：單獨的「一」（一下、一個、一樣、大一點；但「下午一點」「一點半」轉）、小數量（三個人、兩位）、
//         星期／禮拜／週／第／初／數 後面的數字、兩個字的約數（一兩個）、萬一、千萬、十分（很）、十幾、量詞「塊」。
// 驗證（tw-asr PLAN.md 12-20 晚）：兩份考卷的數字句全對、其他句子沒誤改；6000 句一般句子改到 129 句，抽看 70 句。
import Foundation

enum ZhNumberITN {
    private static let digit: [Character: Int] = [
        "零": 0, "〇": 0, "一": 1, "二": 2, "兩": 2, "两": 2, "三": 3, "四": 4,
        "五": 5, "六": 6, "七": 7, "八": 8, "九": 9,
    ]
    private static let small: [Character: Int] = ["十": 10, "百": 100, "千": 1000]
    private static let big: [Character: Int] = ["萬": 10_000, "万": 10_000, "億": 100_000_000, "亿": 100_000_000]
    private static let unitAfter = Set<Character>("月號号日點点樓楼元歲岁")
    private static let unitAfterOne = Set<Character>("月號号日樓楼元歲岁")
    private static let timeBefore = ["早上", "上午", "中午", "下午", "晚上", "凌晨", "傍晚", "半夜"]
    private static let noBefore = ["星期", "禮拜", "礼拜", "週", "周", "第", "初", "萬", "万", "統", "统", "數", "数"]

    private static func isNum(_ c: Character) -> Bool { digit[c] != nil || small[c] != nil || big[c] != nil }

    /// 有十百千萬的念法 → 整數；看不懂或太大回 nil。口語省略（三萬五＝35000、一千二＝1200）也算。
    static func value(_ s: [Character]) -> Int? {
        var total = 0, sec = 0
        var cur: Int?
        var lastUnit: Int?
        for ch in s {
            if (ch == "零" || ch == "〇"), cur == nil, sec != 0 || total != 0 { lastUnit = nil; continue }
            if let d = digit[ch] {
                if cur != nil { return nil }
                cur = d
            } else if let u = small[ch] {
                if ch == "十", cur == nil { cur = 1 }
                guard let c = cur else { return nil }
                sec += c * u; cur = nil; lastUnit = u
            } else if let b = big[ch] {
                if let c = cur { sec += c }
                if sec == 0 { return nil }
                let (m, o) = sec.multipliedReportingOverflow(by: b)
                if o { return nil }
                let (t, o2) = total.addingReportingOverflow(m)
                if o2 { return nil }
                total = t; sec = 0; cur = nil; lastUnit = b
            }
        }
        if let c = cur {
            if let u = lastUnit, u >= 100 { sec += c * (u / 10) } else { sec += c }
        }
        return total + sec
    }

    private static func fmt(_ v: Int, _ s: [Character]) -> String {
        if v >= 10_000, v % 10_000 == 0, v < 100_000_000, s.contains(where: { $0 == "萬" || $0 == "万" }) { return "\(v / 10_000)萬" }
        if v >= 100_000_000, v % 100_000_000 == 0 { return "\(v / 100_000_000)億" }
        return String(v)
    }

    private enum Result { case keep, replace(String), percent(String) }

    private static func str(_ t: [Character], _ a: Int, _ b: Int) -> String {
        let lo = max(0, a), hi = min(t.count, b)
        return lo < hi ? String(t[lo..<hi]) : ""
    }

    private static func conv(_ t: [Character], _ a: Int, _ b: Int) -> Result {
        let s = Array(t[a..<b])
        let before = str(t, a - 2, a)
        let nxt = str(t, b, b + 1)
        // 下面幾個「在不在這組字裡」照 Python 的寫法：空字串（句尾）也算在裡面
        func pyIn(_ c: String, _ set: String) -> Bool { c.isEmpty || set.contains(c) }
        if str(t, a - 3, a) == "百分之", !"百千萬万".contains(s[0]) {
            var v: Int?
            if s.contains(where: { "十百千".contains($0) }) { v = value(s) }
            else if s.allSatisfy({ digit[$0] != nil }), let n = Int(s.map { String(digit[$0]!) }.joined()) { v = n }
            if let v { return .percent("\(v)%") }
        }
        let ss = String(s)
        if "百千萬万億亿".contains(s[0]) || ["萬一", "万一", "千萬", "千万"].contains(ss) { return .keep }
        if noBefore.contains(where: { before.hasSuffix($0) }) { return .keep }
        if ss == "十", nxt == "分", !(before.hasSuffix("點") || before.hasSuffix("点")) { return .keep }
        if ss == "十", pyIn(nxt, "幾几") { return .keep }
        if s.contains(where: { "十百千萬万億亿".contains($0) }) {
            guard let v = value(s) else { return .keep }
            return .replace(fmt(v, s))
        }
        let hasZero = s.contains("零") || s.contains("〇")
        if s.count >= 3 || (hasZero && s.count >= 2) {
            return .replace(s.map { String(digit[$0] ?? 0) }.joined())
        }
        if s.count == 2 { return .keep }
        let c = s[0]
        if c == "一" {
            if pyIn(nxt, "點点") {
                let nn = str(t, b + 1, b + 2)
                let prev3 = str(t, a - 3, a)
                if timeBefore.contains(where: { prev3.hasSuffix($0) }) || (!nn.isEmpty && (nn == "半" || isNum(Character(nn)))) {
                    return .replace("1")
                }
                return .keep
            }
            if let n = nxt.first, unitAfterOne.contains(n) { return .replace("1") }
            return .keep
        }
        guard let d = digit[c] else { return .keep }
        if let n = nxt.first, unitAfter.contains(n) { return .replace(String(d)) }
        if nxt == "分", ["點", "点"].contains(str(t, a - 1, a)) { return .replace(String(d)) }
        return .keep
    }

    private static let decimal = try! NSRegularExpression(pattern: "([0-9])[點点]([0-9])(?![0-9分])")
    private static let timeMinute = try! NSRegularExpression(pattern: "([0-9])[點点]([0-9]+)分")

    static func apply(_ text: String) -> String {
        let t = Array(text)
        var out = "", last = 0, i = 0
        while i < t.count {
            guard isNum(t[i]) else { i += 1; continue }
            var j = i
            while j < t.count, isNum(t[j]) { j += 1 }
            switch conv(t, i, j) {
            case .keep: break
            case .replace(let r): out += str(t, last, i) + r; last = j
            case .percent(let r): out += str(t, last, i - 3) + r; last = j
            }
            i = j
        }
        out += str(t, last, t.count)
        let ns = NSMutableString(string: out)
        decimal.replaceMatches(in: ns, range: NSRange(location: 0, length: ns.length), withTemplate: "$1.$2")
        timeMinute.replaceMatches(in: ns, range: NSRange(location: 0, length: ns.length), withTemplate: "$1點$2分")
        return ns as String
    }
}

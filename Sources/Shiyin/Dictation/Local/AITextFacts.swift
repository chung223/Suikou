// 從貼貼（同一位作者）搬來，跟 PasteeTyping/Sources/ZhuyinKit/AITextFacts.swift（8f53fc5）同一份，只改了這兩行說明：規則先在貼貼改、
// 跑過那邊的考題再整個檔案複製過來，兩邊才不會各改各的。
// 改寫前後「不能變」的內容：數字、金額、時間、星期、網址、Email。改寫（潤飾、改正式、精簡）的結果要跟原文對得上才採用。
// 寫法不同但意思一樣的算對：1500＝1,500＝一千五百、下午三點半＝15:30、12/17＝12月17日、兩個半小時＝2.5 小時。
// 翻譯不用這一套（各語言的時間、數字寫法差太多，會誤擋）。
// 管不到的：兩個數字互換位置（「3 點改到 5 點」寫成「5 點改到 3 點」）、數字配錯單位。
import Foundation

public struct AITextFacts {
    /// 改寫後對不上的地方。字串是原文或輸出裡的那一小段，只拿來提醒手機上的模型重做，不記錄
    public struct Mismatch: Equatable, Sendable {
        /// 原文有、輸出沒有
        public var missing: [String]
        /// 輸出有、原文沒有
        public var added: [String]
    }

    /// 沒有對不上就回 nil
    public static func mismatch(original: String, output: String) -> Mismatch? {
        let a = AITextFacts(original), b = AITextFacts(output)
        let missing = a.items.filter { !b.has($0, inventing: false) }.map(\.raw)
        var added = b.items.filter { !a.has($0, inventing: true) }.map(\.raw)
        // 今天、明天這種詞精簡時可以省，但不能冒出原文沒有的
        added += b.days.subtracting(a.days).sorted().map { $0 + "天" }
        return missing.isEmpty && added.isEmpty ? nil : Mismatch(missing: missing, added: added)
    }

    // MARK: 內容

    struct Clock: Equatable {
        var hour: Int
        var minute: Int
        /// 知道是上午還下午（有寫上午／下午，或是 24 小時制）
        var sure: Bool
        var sameFace: (Int, Int) { (hour % 12, minute) }
    }

    enum Fact: Equatable {
        case link(String)
        case number(String)
        case clock(Clock)
        case weekday(String)
    }

    struct Item: Equatable {
        var fact: Fact
        var raw: String
    }

    /// 一定要對得上的
    private(set) var items: [Item] = []
    /// 出現過的所有數值（含「一起」的一這種不要求的），給對方找
    private(set) var values: Set<String> = []
    private(set) var days: Set<String> = []
    /// 英文星期的縮寫（sat、sun 也是一般的字）：不要求，只給對方找
    private var looseWeekdays: Set<String> = []
    private var hasDayPart = false
    private var rest = ""

    init(_ text: String) {
        rest = Self.normalize(text)
        hasDayPart = !Self.matches("[早晚午晨夜]|(?<![A-Za-z])[AaPp]\\.?[Mm](?![A-Za-z])", in: rest).isEmpty
        scanLinks()
        scanDays()
        scanEnglish()
        rest = rest.replacingOccurrences(of: "(?<=\\d),(?=\\d{3}(?!\\d))", with: "", options: .regularExpression)
        scanDatesAndPhones()
        scanClocks()
        scanNumbers()
    }

    private func has(_ item: Item, inventing: Bool) -> Bool {
        switch item.fact {
        case .number(let v): return values.contains(v)
        case .link: return items.contains { $0.fact == item.fact }
        case .weekday(let d): return looseWeekdays.contains(d) || items.contains { $0.fact == item.fact }
        case .clock(let c):
            let same = items.compactMap { i -> Clock? in
                if case .clock(let o) = i.fact, o.sameFace == c.sameFace { return o }
                return nil
            }
            // 冒出原文完全沒提的上午／下午也算改掉
            let dayPartOK = !inventing || !c.sure || hasDayPart
            if !same.isEmpty {
                return same.contains { o in o.sure && c.sure ? o.hour == c.hour : (dayPartOK || o.sure) }
            }
            // 「有三點建議」→「三項建議」、「下午 3–5 點」的 3
            return c.minute == 0 && dayPartOK && (values.contains(String(c.hour)) || values.contains(String(c.hour % 12)))
        }
    }

    // MARK: 掃描（掃到的就從 rest 挖掉，後面的規則不會再讀到）

    private static func normalize(_ text: String) -> String {
        var s = String(text.unicodeScalars.map { u -> Character in
            switch u.value {
            case 0xFF10...0xFF19, 0xFF21...0xFF3A, 0xFF41...0xFF5A, 0xFF05, 0xFF0B, 0xFF0D, 0xFF0E, 0xFF0F, 0xFF20:
                return Character(Unicode.Scalar(u.value - 0xFEE0)!)
            default: return Character(u)
            }
        })
        s = s.replacingOccurrences(of: "(?<=\\d)：(?=\\d)", with: ":", options: .regularExpression)
        return s.replacingOccurrences(of: "点", with: "點")
    }

    private static func matches(_ pattern: String, in s: String) -> [[String?]] {
        guard let re = try? NSRegularExpression(pattern: pattern) else { assertionFailure(pattern); return [] }
        let ns = s as NSString
        return re.matches(in: s, range: NSRange(location: 0, length: ns.length)).map { m in
            (0..<m.numberOfRanges).map { m.range(at: $0).location == NSNotFound ? nil : ns.substring(with: m.range(at: $0)) }
        }
    }

    /// 找到的交給 body；body 回 true 才挖掉
    private mutating func take(_ pattern: String, _ body: (inout AITextFacts, [String?]) -> Bool) {
        guard let re = try? NSRegularExpression(pattern: pattern) else { assertionFailure(pattern); return }
        let ns = rest as NSString
        let out = NSMutableString(string: rest)
        for m in re.matches(in: rest, range: NSRange(location: 0, length: ns.length)).reversed() {
            let groups = (0..<m.numberOfRanges).map { m.range(at: $0).location == NSNotFound ? nil : ns.substring(with: m.range(at: $0)) }
            if body(&self, groups) { out.replaceCharacters(in: m.range, with: "|") }
        }
        rest = out as String
    }

    private mutating func add(_ fact: Fact, _ raw: String?) {
        items.append(Item(fact: fact, raw: (raw ?? "").trimmingCharacters(in: .whitespaces)))
        if case .number(let v) = fact { values.insert(v) }
    }

    private mutating func scanLinks() {
        func trim(_ s: String) -> String {
            var t = s
            while let l = t.last, ".,;:!?)]'".contains(l) { t.removeLast() }
            return t
        }
        let path = "[A-Za-z0-9\\-._~:/?#\\[\\]@!$&'()*+,;=%]"
        take("[A-Za-z0-9._%+\\-]+@[A-Za-z0-9\\-]+(?:\\.[A-Za-z0-9\\-]+)+") { me, g in
            let raw = trim(g[0]!)
            me.add(.link(raw.lowercased()), raw)
            return true
        }
        take("[A-Za-z][A-Za-z0-9+.\\-]*://\(path)+") { me, g in
            let raw = trim(g[0]!)
            me.add(.link(raw), raw)
            return true
        }
        let tld = "com|net|org|edu|gov|tw|io|me|app|dev|ai|co|jp|hk|cn|tv|be|ly|gl|shop|info"
        take("(?<![A-Za-z0-9.\\-])(?:[A-Za-z0-9\\-]+\\.)+(?:\(tld))(?![A-Za-z0-9])(?:/\(path)*)?") { me, g in
            let raw = trim(g[0]!)
            me.add(.link(raw), raw)
            return true
        }
    }

    private mutating func scanDays() {
        for (pattern, day) in [("今[天日早晚]", "今"), ("明[天日早晚]", "明"), ("後[天日]", "後"), ("昨[天日晚]", "昨")]
        where !Self.matches(pattern, in: rest).isEmpty { days.insert(day) }
        // 「這週一起吃」「每週三次」「下週日本」不是星期幾
        take("(?:週|周|星期|禮拜)([一二三四五六日天])(?![起直樣定同次下些般共個天小本])") { me, g in
            me.add(.weekday(g[1] == "天" ? "日" : g[1]!), g[0])
            return true
        }
    }

    private mutating func scanEnglish() {
        let full = ["sunday": "日", "monday": "一", "tuesday": "二", "wednesday": "三", "thursday": "四", "friday": "五", "saturday": "六"]
        for g in Self.matches("(?i)(?<![a-z])(?:sun|mon|tues?|wed(?:nes)?|thu(?:rs?)?|fri|sat(?:ur)?)(?:day)?(?![a-z])", in: rest) {
            let w = g[0]!.lowercased()
            if let d = full[w] { add(.weekday(d), g[0]) }
            else if let d = full.first(where: { $0.key.hasPrefix(String(w.prefix(3))) })?.value { looseWeekdays.insert(d) }
        }
        let words = ["zero": 0, "one": 1, "two": 2, "three": 3, "four": 4, "five": 5, "six": 6, "seven": 7, "eight": 8, "nine": 9, "ten": 10,
                     "eleven": 11, "twelve": 12, "fifteen": 15, "twenty": 20, "thirty": 30, "forty": 40, "fifty": 50, "hundred": 100]
        for g in Self.matches("[A-Za-z]+", in: rest) { if let v = words[g[0]!.lowercased()] { values.insert(String(v)) } }
    }

    private mutating func scanDatesAndPhones() {
        take("(?<!\\d)(\\d{4})([-/.])(\\d{1,2})\\2(\\d{1,2})(?!\\d)") { me, g in
            for part in [g[1], g[3], g[4]] { me.add(.number(Self.plain(part!)), g[0]) }
            return true
        }
        take("(?<![\\d.])(?:\\+\\d(?:[ -]?\\d){7,14}|\\(?0\\d{0,3}\\)?(?:[ -]?\\d){6,9})(?!\\d)") { me, g in
            me.add(.number(Self.plain(g[0]!.filter(\.isNumber))), g[0])
            return true
        }
    }

    private static let han = "零〇一二兩三四五六七八九"
    private static let dayPart = "(?:凌晨|清晨|早上|上午|中午|下午|傍晚|晚上|今早|明早|今晚|明晚)"

    private mutating func scanClocks() {
        let hour = "(\\d{1,2}|[\(Self.han)十]{1,3})"
        // 「三點五公斤」是小數，不是三點
        take("([\(Self.han)十]+)點([\(Self.han)]+)(?=公|倍|萬|億|度|元|吋|坪|%|米|斤|級|分鐘|小時)") { me, g in
            guard let whole = Self.hanValue(g[1]!), let frac = Self.hanDigits(g[2]!) else { return false }
            me.add(.number(Self.plain("\(whole).\(frac)")), g[0])
            return true
        }
        take("(\(Self.dayPart))?\\s*(?<![\\d:])(\\d{1,2}):(\\d{2})(?![\\d:])\\s*([AaPp]\\.?[Mm]\\b\\.?)?") { me, g in
            me.addClock(part: g[1] ?? g[4], hour: Int(g[2]!), minute: Int(g[3]!), raw: g[0]!)
        }
        take("(?<![\\d:.])(\\d{1,2})\\s*([AaPp]\\.?[Mm](?![A-Za-z])\\.?)") { me, g in
            me.addClock(part: g[2], hour: Int(g[1]!), minute: 0, raw: g[0]!)
        }
        let minute = "(半|整|[一三]刻|\\d{1,2}分(?!鐘)|\\d{2}(?!\\d)|[\(Self.han)十]{1,3}分(?!鐘)|[二三四五]?十[一二三四五六七八九]?)"
        take("(\(Self.dayPart))?\\s*(?<![\\d:.])\(hour)\\s*(?:點鐘?|時(?![候間常尚代期刻而機段區光]))\\s*\(minute)?") { me, g in
            let h = Int(g[2]!) ?? Self.hanValue(g[2]!)
            // 「有一點累」「慢一點」不是時間
            if g[2] == "一", g[1] == nil, g[3] == nil { me.values.insert("1"); return true }
            var m = 0
            switch g[3] {
            case nil, "整"?: m = 0
            case "半"?: m = 30
            case "一刻"?: m = 15
            case "三刻"?: m = 45
            case let t?:
                let d = t.filter { $0 != "分" }
                m = Int(d) ?? Self.hanValue(d) ?? 99
            }
            return me.addClock(part: g[1], hour: h, minute: m, raw: g[0]!)
        }
    }

    private mutating func addClock(part: String?, hour: Int?, minute: Int?, raw: String) -> Bool {
        guard var h = hour, let m = minute, h <= 24, m < 60 else { return false }
        values.formUnion([String(h), String(h % 12), String(m)])
        var sure = h > 12 || h == 0
        if let p = part?.lowercased(), h <= 12 {
            sure = true
            switch p {
            case "凌晨", "清晨", "早上", "上午", "今早", "明早": h = h % 12
            case "中午": h = h < 10 ? h + 12 : h
            case "晚上", "今晚", "明晚": h = h == 12 ? 0 : h + 12
            case "下午", "傍晚": h = h % 12 + 12
            default: h = p.hasPrefix("a") ? h % 12 : h % 12 + 12
            }
        }
        add(.clock(Clock(hour: h % 24, minute: m, sure: sure)), raw)
        return true
    }

    private mutating func scanNumbers() {
        if !Self.matches("半個?(?:小時|鐘頭)", in: rest).isEmpty { values.insert("30") }
        // 3萬5、1.5萬、2千、1.5k、3個半
        take("(\\d+(?:\\.\\d+)?)(?:\\s*([百千萬億]+)(?:(\\d+)(千|百)?)?|([kK])(?![A-Za-z]))?(\\s*個半)?") { me, g in
            guard var v = Decimal(string: g[1]!) else { return false }
            if let unit = g[2] {
                let scale = unit.reduce(Decimal(1)) { $0 * Self.scale($1) }
                v *= scale
                if let tail = g[3], let t = Decimal(string: tail) {
                    if let u = g[4] { v += t * Self.scale(u.first!) }
                    else { v += tail.count == 1 ? t * scale / 10 : t }
                }
            } else if g[5] != nil { v *= 1000 }
            if g[6] != nil { v += Decimal(string: "0.5")! }
            me.add(.number(g[2] == nil && g[5] == nil && g[6] == nil ? Self.plain(g[1]!) : Self.plain("\(v)")), g[0])
            return true
        }
        take("百分之([\(Self.han)十百]+)") { me, g in
            guard let v = Self.hanValue(g[1]!) else { return false }
            me.add(.number(String(v)), g[0])
            return true
        }
        // 國字數字：後面接得出是數量的單位才要求；其他（一起、三心二意）只記著給對方找
        let unit = "(個半|月|日|號|元|塊|樓|折|歲|人|位|個|天|週|年|次|份|張|本|杯|分鐘|小時|公|度|倍)?"
        take("([\(Self.han)十][\(Self.han)十百千萬億]*)\\s*\(unit)") { me, g in
            let t = g[1]!
            for c in t { if let d = Self.digit(c) { me.values.insert(String(d)) } }
            // 「兩三天」是大概的數，不要求
            let vague = t.count > 1 && t.count < 4 && t.allSatisfy { Self.digit($0) != nil } && !t.contains("零") && !t.contains("〇")
            guard !vague, let v = Self.hanValue(t) else { return true }
            let value = g[2] == "個半" ? "\(v).5" : String(v)
            let bareOne = t == "一" && !["月", "號", "樓", "個半"].contains(g[2] ?? "")
            if g[2] != nil, !bareOne { me.add(.number(value), g[0]) } else { me.values.insert(value) }
            return true
        }
    }

    // MARK: 數字

    /// 同一個數值只有一種寫法：去掉開頭的 0 與小數尾端的 0
    private static func plain(_ s: String) -> String {
        var t = s
        if t.contains(".") {
            while t.last == "0" { t.removeLast() }
            if t.last == "." { t.removeLast() }
        }
        while t.count > 1, t.first == "0", t.dropFirst().first != "." { t.removeFirst() }
        return t
    }

    private static func scale(_ c: Character) -> Decimal {
        switch c {
        case "十": return 10
        case "百": return 100
        case "千": return 1000
        case "萬": return 10_000
        case "億": return 100_000_000
        default: return 1
        }
    }

    private static func digit(_ c: Character) -> Int? {
        switch c {
        case "〇": return 0
        case "兩": return 2
        default: return Array("零一二三四五六七八九").firstIndex(of: c)
        }
    }

    private static func hanDigits(_ s: String) -> String? {
        let d = s.compactMap(digit)
        return d.count == s.count ? d.map(String.init).joined() : nil
    }

    /// 二十五→25、一百五→150、兩萬五→25000、二〇二六→2026
    static func hanValue(_ s: String) -> Int? {
        if s.count > 1, let d = hanDigits(s) { return Int(d) }
        var total = 0, section = 0, pending: Int?, lastUnit = 1, zero = false
        for c in s {
            if let d = digit(c) {
                if d == 0 { zero = true } else { pending = d }
                continue
            }
            let u: Int
            switch c {
            case "十": u = 10
            case "百": u = 100
            case "千": u = 1000
            case "萬": u = 10_000
            case "億": u = 100_000_000
            default: return nil
            }
            if u >= 10_000 {
                section += pending ?? 0
                let (product, overflow) = (total + section).multipliedReportingOverflow(by: u)
                if overflow { return nil }
                total = product
                section = 0
            } else { section += (pending ?? 1) * u }
            pending = nil
            lastUnit = u
            zero = false
        }
        if let p = pending { section += lastUnit >= 100 && !zero ? p * lastUnit / 10 : p }
        return total + section
    }
}

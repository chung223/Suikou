import Foundation

/// 把 A 稿的標點搬到 B 稿（docs/dictation.md §4）：台灣版 SenseVoice 只用「不加標點」模式（加標點時英文詞命中 91%→67%），
/// 系統辨識（Apple）本來就同時在跑、會加標點，所以把兩份對齊，Apple 在哪個字後面加標點，台灣版就在對應的字後面加。
///
/// 做法：兩邊都拆成「單位」（一個漢字、一個英文詞或一串數字），用編輯距離對齊（相同或替換都算對上）；
/// A 稿每個標點記在它前面那個單位上，搬到 B 稿對上的那個單位後面。對不上（A 那個字在 B 被刪掉）就往前找最近對上的。
/// A 稿最後有句號、問號、驚嘆號而 B 稿沒有，就補在最後。B 稿本來的標點照留，不重複加。
enum PunctuationTransfer {
    /// 會搬的標點（全形中文標點與常見半形）
    static let marks: Set<Character> = ["，", "。", "？", "！", "、", "；", "：", ",", ".", "?", "!", ";", ":"]
    static let sentenceEnds: Set<Character> = ["。", "？", "！", ".", "?", "!"]

    private struct Unit {
        var key: String          // 比對用：漢字本身、英文小寫、數字
        var range: Range<String.Index>
    }

    static func apply(from source: String, to target: String) -> String {
        let src = units(source)
        let dst = units(target)
        guard !src.units.isEmpty, !dst.units.isEmpty else { return target }

        // 每個 A 稿單位後面的標點
        var punctAfter: [Int: String] = [:]
        for (index, mark) in src.marks { punctAfter[index, default: ""].append(mark) }
        guard !punctAfter.isEmpty else { return target }

        let mapping = align(src.units.map(\.key), dst.units.map(\.key))
        // 每個 B 稿單位後面要加的標點
        var insertAfter: [Int: String] = [:]
        for (srcIndex, mark) in punctAfter.sorted(by: { $0.key < $1.key }) {
            if srcIndex < 0 { continue }   // 開頭的標點不搬
            var i = srcIndex
            while i >= 0, mapping[i] == nil { i -= 1 }
            // A 稿最後一個單位後的句尾標點：一律放在 B 稿最後
            let isLast = srcIndex == src.units.count - 1
            let target = isLast ? dst.units.count - 1 : (i >= 0 ? mapping[i]! : -1)
            guard target >= 0 else { continue }
            if insertAfter[target]?.isEmpty == false { continue }   // 同一個位置只放一個標點
            insertAfter[target] = String(mark.prefix(1))
        }

        var out = ""
        var cursor = target.startIndex
        for (index, unit) in dst.units.enumerated() {
            out += target[cursor..<unit.range.upperBound]
            cursor = unit.range.upperBound
            guard let mark = insertAfter[index] else { continue }
            // B 稿這裡本來就有標點：不加
            let rest = target[cursor...].drop(while: { $0 == " " })
            if let next = rest.first, marks.contains(next) { continue }
            // 加標點前去掉單位後的空白（「merge ，」→「merge，」），標點後面的空白留給後文
            var skip = cursor
            while skip < target.endIndex, target[skip] == " " { skip = target.index(after: skip) }
            let nextIsEnd = skip == target.endIndex
            out += mark
            cursor = skip
            // 標點後面接英文時留一個空白，接中文不用
            if !nextIsEnd, let next = target[skip...].first, next.isASCII, next.isLetter || next.isNumber, !isFullWidth(mark) {
                out += " "
            }
        }
        out += target[cursor...]
        return out.trimmingCharacters(in: .whitespaces)
    }

    private static func isFullWidth(_ mark: String) -> Bool { mark.unicodeScalars.allSatisfy { $0.value > 0xFF } }

    /// 拆單位：漢字一字一個；英文字母、數字連在一起算一個（大小寫不分）。標點記在前一個單位的位置（-1＝開頭）
    private static func units(_ text: String) -> (units: [Unit], marks: [(Int, Character)]) {
        var units: [Unit] = []
        var marks: [(Int, Character)] = []
        var i = text.startIndex
        while i < text.endIndex {
            let c = text[i]
            if isMark(c) {
                // 夾在兩個數字中間的是數字的一部分（11:50、3.5、1,200），不是句子的標點
                let next = text.index(after: i)
                let inNumber = i > text.startIndex && text[text.index(before: i)].isNumber && next < text.endIndex && text[next].isNumber
                if !inNumber { marks.append((units.count - 1, c)) }
                i = next
            } else if isWordChar(c) {
                var j = text.index(after: i)
                while j < text.endIndex, isWordChar(text[j]) || (text[j] == "'" ) { j = text.index(after: j) }
                units.append(Unit(key: text[i..<j].lowercased(), range: i..<j))
                i = j
            } else if c.isWhitespace {
                i = text.index(after: i)
            } else {
                units.append(Unit(key: String(c), range: i..<text.index(after: i)))
                i = text.index(after: i)
            }
        }
        return (units, marks)
    }

    private static func isMark(_ c: Character) -> Bool { Self.marks.contains(c) }

    private static func isWordChar(_ c: Character) -> Bool {
        c.isASCII && (c.isLetter || c.isNumber)
    }

    /// 編輯距離對齊：回傳 A 稿每個單位對到 B 稿的哪個單位（被刪掉是 nil）。相同代價 0、替換 1、增刪 1
    static func align(_ a: [String], _ b: [String]) -> [Int?] {
        let n = a.count, m = b.count
        var cost = Array(repeating: Array(repeating: 0, count: m + 1), count: n + 1)
        for i in 0...n { cost[i][0] = i }
        for j in 0...m { cost[0][j] = j }
        if n > 0, m > 0 {
            for i in 1...n {
                for j in 1...m {
                    let sub = cost[i - 1][j - 1] + (a[i - 1] == b[j - 1] ? 0 : 1)
                    cost[i][j] = min(sub, cost[i - 1][j] + 1, cost[i][j - 1] + 1)
                }
            }
        }
        var mapping = [Int?](repeating: nil, count: n)
        var i = n, j = m
        while i > 0, j > 0 {
            let sub = cost[i - 1][j - 1] + (a[i - 1] == b[j - 1] ? 0 : 1)
            if cost[i][j] == sub {
                mapping[i - 1] = j - 1
                i -= 1; j -= 1
            } else if cost[i][j] == cost[i - 1][j] + 1 {
                i -= 1
            } else {
                j -= 1
            }
        }
        return mapping
    }
}

// 語音輸入照「詞彙」頁修中文專有名詞（docs/dictation.md §5）：辨識器把詞彙表裡的詞聽成同音字時換回來
// （四件會→四健會、賴偉中→賴韋中、時音→拾音）。系統的 SpeechTranscriber 不理自訂詞彙，只能辨識完再修。
// 比的是讀音：每個字用系統內建的「中文轉拼音」（CFStringTransform），在這台電腦上做、不連網、不用 AI。
// 規則定得很緊（寧可不修，不要改錯）：
//   ・只看全是漢字、2～10 個字的詞
//   ・兩個字的詞：聲調也要一樣；三個字以上：不管聲調（辨識器常選錯聲調的字）
//   ・至少要有一個字本來就對（全部不同的不換：事件≠四健）
//   ・那段字本身已經是詞彙表裡的詞就不動；長的詞先比
// 一個字的讀音照系統的預設讀法（破音字不一定對），兩邊用同一套，所以只影響「明明同音卻沒換到」，不會換錯成別的音。
import Foundation

enum ChineseTermFix {
    struct Result: Equatable, Sendable {
        let text: String
        let replaced: Int
    }

    private struct Term {
        let chars: [Character]
        let toned: [String]
        let plain: [String]
    }

    static func apply(_ text: String, terms: [String]) -> Result {
        let candidates = Array(Set(terms.filter { (2...10).contains($0.count) && $0.allSatisfy(isHan) }))
            .sorted { $0.count != $1.count ? $0.count > $1.count : $0 < $1 }
            .map { Term(chars: Array($0), toned: $0.map { reading($0, tones: true) }, plain: $0.map { reading($0, tones: false) }) }
        guard !candidates.isEmpty, text.contains(where: isHan) else { return .init(text: text, replaced: 0) }
        let known = Set(candidates.map { String($0.chars) })

        let chars = Array(text)
        var toned: [String?] = []
        var plain: [String?] = []
        for c in chars {
            toned.append(isHan(c) ? reading(c, tones: true) : nil)
            plain.append(isHan(c) ? reading(c, tones: false) : nil)
        }

        var out = ""
        var replaced = 0
        var i = 0
        scan: while i < chars.count {
            if toned[i] != nil {
                for term in candidates {
                    let n = term.chars.count
                    guard i + n <= chars.count else { continue }
                    let window = Array(chars[i..<i + n])
                    guard window != term.chars, !known.contains(String(window)),
                          zip(window, term.chars).contains(where: { $0 == $1 }) else { continue }
                    let sounds = n == 2 ? Array(toned[i..<i + n]) : Array(plain[i..<i + n])
                    let want = n == 2 ? term.toned : term.plain
                    guard sounds.allSatisfy({ $0 != nil }), sounds.map({ $0! }) == want else { continue }
                    out += String(term.chars)
                    replaced += 1
                    i += n
                    continue scan
                }
            }
            out.append(chars[i])
            i += 1
        }
        return .init(text: out, replaced: replaced)
    }

    static func isHan(_ c: Character) -> Bool {
        c.unicodeScalars.count == 1 && c.unicodeScalars.first!.properties.isIdeographic
    }

    private static let cacheLock = NSLock()
    nonisolated(unsafe) private static var cache: [String: String] = [:]

    /// 一個字的拼音（tones: 帶不帶聲調）
    static func reading(_ c: Character, tones: Bool) -> String {
        let key = (tones ? "1" : "0") + String(c)
        cacheLock.lock()
        if let hit = cache[key] { cacheLock.unlock(); return hit }
        cacheLock.unlock()
        let m = NSMutableString(string: String(c))
        CFStringTransform(m, nil, kCFStringTransformMandarinLatin, false)
        if !tones { CFStringTransform(m, nil, kCFStringTransformStripDiacritics, false) }
        let value = (m as String).lowercased()
        cacheLock.lock()
        cache[key] = value
        cacheLock.unlock()
        return value
    }
}

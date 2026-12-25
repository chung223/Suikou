import Foundation

/// 隨口自己多加的整理與檢查（貼貼沒有的）。2026-12-25 用合成語音跑整條路時遇到的：
/// 隨口的辨識結果有自己的標點習慣，改口詞常黏在前後的字上，貼貼的規則認不出來
enum SpokenChecks {
    private static let digits = "0-9零一二三四五六七八九十百千萬兩"
    private static let breaks = "，,。！？!?；;、"
    private static let interjections = "啊|阿|喔|噢|哦|呃|欸|誒"
    private static let markers = "不對|更正一下|更正|我?[講說]錯了"

    /// 送進 VoiceTextTidy.prepare 之前：把黏住的改口詞用逗號隔開，SpokenCorrection 才認得出來。只補很確定的：
    /// ・「1200，喔，不是是1350元」→「1200，喔不是，是1350元」（12-25 模型把它整理成「1200，不是1350元」，意思相反）
    /// ・兩個數字中間的：「晚上7點不對，8點的位子」「500元不對是600元」「20號更正一下是22號」
    /// ・子句開頭的：「開會啊，不對是後天」→「開會啊，不對，是後天」
    static func separateCorrections(_ text: String) -> String {
        func swap(_ s: String, _ pattern: String, _ to: String) -> String {
            s.replacingOccurrences(of: pattern, with: to, options: .regularExpression)
        }
        var s = swap(text, "(?<!是)不是是(?!非)", "，不是，是")
        // 語氣詞跟著改口詞走（「七點半喔不對八點半」斷在「喔」前面；斷在後面會認不出來）
        let afterNumber = "(?<=[\(digits)][^\(breaks)\\s]{0,3})\\s*"
        s = swap(s, afterNumber + "((?:\(interjections))?(?:\(markers)|我是說|應該是))[，,、]?\\s*(?=是?[\(digits)])", "，$1，")
        s = swap(s, afterNumber + "((?:\(interjections))?不是)[，,、]\\s*(?=是?[\(digits)])", "，$1，")
        s = swap(s, "(?<=[\(breaks)])\\s*((?:\(interjections))?(?:\(markers)))(?=是)", "$1，")
        s = swap(s, "，{2,}", "，")
        // 語氣詞自成一段時接回改口詞（「喔，不是，」→「喔不是，」），前面那段才是說錯的
        return swap(s, "(?<=[\(breaks)])\\s*(\(interjections))[，,]\\s*((?:\(markers)|不是)[，,])", "$1$2")
    }

    private static let timeWords = ["大後天", "後天", "明天", "今天", "昨天", "前天", "凌晨", "早上", "上午", "中午", "下午", "傍晚", "晚上", "今晚", "明晚"]

    /// 模型的輸出除了 AITextGuard 以外還要過的。source：送進模型的字（改口能用規則改的已經改好）
    static func check(_ output: String, source: String) -> Result<String, AITextGuard.RewriteProblem> {
        func bare(_ t: Substring) -> String { t.filter { !$0.isWhitespace && !$0.isPunctuation } }
        if let cut = SpokenCorrection.retractedEnd(source) {
            // 有改口卻沒改：說錯的那段整段還在，或改口詞一個都沒少（「約在台北車站，不是市政府站」意思就反了）
            let wrong = bare(source[..<cut])
            if wrong.count >= 2, bare(output[...]).contains(wrong) { return .failure(.notFaithful) }
            for word in ["不對", "不是", "講錯", "說錯", "更正", "我是說"] where source.contains(word) {
                if output.components(separatedBy: word).count >= source.components(separatedBy: word).count { return .failure(.notFaithful) }
            }
            return .success(output)
        }
        // 「明天下午」不能整理成「明天」：說過的日子、時段少一個就不算數（AITextFacts 只管鐘點與星期）
        let missing = timeWords.filter { source.contains($0) && !output.contains($0) }
        return missing.isEmpty ? .success(output) : .failure(.facts(.init(missing: missing, added: [])))
    }

    /// 模型常在句尾自己加語氣詞（「真的沒有時間」→「真的沒有時間啦」）：說的話裡完全沒有那個字就拿掉
    static func dropAddedParticles(_ output: String, original: String) -> String {
        let added = ["啦", "喔", "哦", "耶", "囉", "吧", "唷", "嘛"].filter { !original.contains($0) }.joined()
        guard !added.isEmpty else { return output }
        return output.replacingOccurrences(of: "[\(added)](?=[\(breaks)]|$)", with: "", options: .regularExpression)
    }
}

// 語音結果的中文數字轉阿拉伯數字：日期時間金額號碼轉、日常用語不動。
// 從 Yoin 照抄（同一批句子，四處一致）。句子取自 tw-asr 的兩份考卷與抽查時找到的誤改；跟 tw-asr scripts/num_itn.py 的結果一致（1 萬 4 千句對照過）。
import XCTest
@testable import Shiyin

final class ZhNumberITNTests: XCTestCase {
    private func check(_ pairs: [(String, String)], file: StaticString = #filePath, line: UInt = #line) {
        for (src, want) in pairs { XCTAssertEqual(ZhNumberITN.apply(src), want, src, file: file, line: line) }
    }

    func testConvertsDatesTimesMoneyNumbers() {
        check([
            ("報名到十一月三十號截止", "報名到11月30號截止"),
            ("這臺車可以坐四十五個人", "這臺車可以坐45個人"),
            ("會費一年是一千兩百元", "會費一年是1200元"),
            ("集合時間是早上六點四十分", "集合時間是早上6點40分"),
            ("他的電話是零九一二開頭的", "他的電話是0912開頭的"),
            ("這個案子的經費有六十五萬", "這個案子的經費有65萬"),
            ("飛機是晚上十一點五十分起飛", "飛機是晚上11點50分起飛"),
            ("第二次的會議在三樓的三零五教室", "第二次的會議在3樓的305教室"),
            ("今年是二零二六年", "今年是2026年"),
            ("百分之三十的人沒來", "30%的人沒來"),
            ("三萬五的預算", "35000的預算"),
            ("一百零五", "105"),
            ("下午一點開會", "下午1點開會"),
            ("一點半出發", "1點半出發"),
            ("他八歲了", "他8歲了"),
        ])
    }

    func testKeepsEverydayWords() {
        for s in ["你等我一下", "我們一起去", "大一點比較好", "一模一樣", "我們有三個人", "有兩位要去瑞士",
                  "第二次", "禮拜六早上見", "星期一放假", "大概一兩個小時", "萬一出錯千萬不要慌", "他十分努力",
                  "十幾秒的話", "這一塊還比較強", "就是兩塊螢幕", "鞭數十驅之別院", "我們在 Xcode 改 API。"] {
            XCTAssertEqual(ZhNumberITN.apply(s), s, s)
        }
    }

    func testHugeNumberDoesNotCrash() {
        XCTAssertEqual(ZhNumberITN.apply("九億億億億億億"), "九億億億億億億")
        XCTAssertEqual(ZhNumberITN.apply(""), "")
    }
}

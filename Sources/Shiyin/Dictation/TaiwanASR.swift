import CoreML
import FluidAudio
import Foundation

/// 語音輸入用台灣版辨識模型（docs/dictation.md §4）：使用者自己微調的 SenseVoice Small（tw-asr），CoreML 8 位元，約 241 MB。
/// 放開快捷鍵後把整段錄音送進去辨識（不是邊講邊出字：小膠囊裡即時顯示的字照舊是系統辨識），再把系統辨識的標點搬過來。
/// 只用在語音輸入（近講）：tw-asr 第三輪在遠場會議錄音漏約四成字，會議轉錄不用它。
///
/// - 模型只用「不加標點」模式（textNorm 15）：加標點模式英文詞命中 91%→67%（tw-asr 新考卷 100 句）。
/// - 語言固定中文（3）：自動偵測在雜音裡會誤判（Yoin 實機），夾雜的英文照樣辨識得出來。
/// - 模型資料夾是 tw-asr `sensevoice-tool prepare` 做好的（guardRevision ≥ 2）：前處理已修好 Mac 長句算錯的問題
///   （通用記憶 sensevoice-coreml-preprocessor-lfr-bug），直接載入。
/// - 輸出是簡體、數字寫成中文、英文前後有空白：轉台灣繁體（OpenCC 字表）、數字照 tw-asr 的規則轉（ZhNumberITN），中文字之間的空白拿掉。
actor TaiwanASR {
    static let shared = TaiwanASR()

    /// FunASR SenseVoice 的 lid：3＝中文
    static let language: Int32 = 3
    /// 15＝woitn（不加標點）
    static let textNorm: Int32 = 15
    /// 一次最多送多長（FluidAudio 的 encoder 最多 1800 個 LFR 格，約 108 秒）；更長的照用系統辨識
    static let maxSeconds = 100.0
    /// 太短不送（0.3 秒以下多半是誤觸）
    static let minSeconds = 0.3

    private var manager: SenseVoiceManager?
    private var loadedFrom: URL?
    private var loading: Task<SenseVoiceManager, Error>?

    /// 先載入（按下快捷鍵就叫，放開時多半已經好了）。資料夾換了就重載
    func prepare(_ directory: URL) async throws -> SenseVoiceManager {
        if let manager, loadedFrom == directory { return manager }
        if let loading, loadedFrom == directory { return try await loading.value }
        loadedFrom = directory
        manager = nil
        let task = Task.detached(priority: .userInitiated) { try Self.load(directory) }
        loading = task
        do {
            let loaded = try await task.value
            if loadedFrom == directory { manager = loaded; loading = nil }
            return loaded
        } catch {
            if loadedFrom == directory { loadedFrom = nil; loading = nil }
            throw error
        }
    }

    /// 放掉模型（改回系統辨識、刪除模型時）
    func unload() {
        manager = nil
        loadedFrom = nil
        loading?.cancel()
        loading = nil
    }

    /// 辨識一整段 16 kHz 單聲道。太短、太長回 nil（照用系統辨識）
    func transcribe(_ samples: [Float], directory: URL) async throws -> String? {
        let seconds = Double(samples.count) / Double(SenseVoiceConfig.sampleRate)
        guard seconds >= Self.minSeconds, seconds <= Self.maxSeconds else { return nil }
        let manager = try await prepare(directory)
        let raw = try await manager.transcribe(audio: samples)
        return Self.clean(raw)
    }

    nonisolated static func load(_ directory: URL) throws -> SenseVoiceManager {
        let cpu = MLModelConfiguration()
        cpu.computeUnits = .cpuOnly
        let preprocessor = try MLModel(contentsOf: directory.appendingPathComponent("SenseVoicePreprocessor.mlmodelc"), configuration: cpu)
        let encoder = try MLModel(contentsOf: directory.appendingPathComponent("SenseVoiceSmall.mlmodelc"), configuration: cpu)
        let tokens = try JSONDecoder().decode([String].self, from: Data(contentsOf: directory.appendingPathComponent("vocab.json")))
        let vocabulary = Dictionary(uniqueKeysWithValues: tokens.enumerated().map { ($0.offset, $0.element) })
        let models = SenseVoiceModels(preprocessor: preprocessor, encoder: encoder, vocabulary: vocabulary)
        return SenseVoiceManager(models: models, language: language, textNorm: textNorm)
    }

    /// 去掉 <|zh|> 這類標記 → 台灣繁體 → 中文數字轉阿拉伯數字（日期、時間、金額、號碼；「一下」「三個人」不動）
    /// → 中文字之間的空白拿掉、多個空白併成一個
    nonisolated static func clean(_ raw: String) -> String {
        var text = raw.replacingOccurrences(of: "<\\|[^|]*\\|>", with: "", options: .regularExpression)
        text = ZhNumberITN.apply(ChineseScript.toTaiwan(text))
        text = text.replacingOccurrences(of: "(?<=\\p{Han}) +(?=\\p{Han})", with: "", options: .regularExpression)
        text = text.replacingOccurrences(of: " {2,}", with: " ", options: .regularExpression)
        return fixLi(text.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// 簡體「里」轉繁體時字表不會變成「裡」（只有整個詞在詞表才會），口語「這里、心里、頻道里」很常見。
    /// 除了真的用「里」的詞（公里、里長、鄰里、萬里…）都換成「裡」
    nonisolated static let liKeep = ["公里", "英里", "海里", "華里", "千里", "萬里", "百里", "鄰里", "鄉里", "故里", "里長", "里民",
                                     "里程", "里約", "里斯本", "里拉", "里昂", "里歐", "里加", "馬里", "阿里",
                                     "伊里", "里辦公處", "村里", "平方公里"]
    nonisolated static func fixLi(_ text: String) -> String {
        guard text.contains("里") else { return text }
        var chars = Array(text)
        for i in chars.indices where chars[i] == "里" {
            let kept = liKeep.contains { word in
                let w = Array(word)
                return w.indices.contains { k in
                    w[k] == "里" && i - k >= 0 && i - k + w.count <= chars.count && Array(chars[(i - k)..<(i - k + w.count)]) == w
                }
            }
            if !kept { chars[i] = "裡" }
        }
        return String(chars)
    }
}

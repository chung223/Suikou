import Foundation

/// 開會的即時逐字稿用台灣版辨識模型（docs/dictation.md §4「開會的即時逐字稿」）
///
/// 斷句、時間、標點照舊靠系統辨識；一句定稿時把那一段聲音送台灣版再聽一次，字換成台灣版的、標點搬過來。
/// 還在講的那句（暫定結果）仍是系統辨識的字。只用在中文會議、有裝模型的時候；錄完的正式逐字稿不受影響。
enum TaiwanLive {
    /// 沒設過就開：裝了模型的人本來就是要用它
    static let key = "liveTaiwanModel"
    static var enabled: Bool { UserDefaults.standard.object(forKey: key) as? Bool ?? true }

    /// 這場會議要不要換字：nil＝照系統辨識。拿到時就先載入模型，第一句定稿時多半已經好了
    @MainActor static func refiner(for language: MeetingLanguage) -> (@Sendable ([Float], String) async -> String?)? {
        guard language == .zh, let directory = TaiwanASRModel.directory(when: enabled) else { return nil }
        Task.detached { _ = try? await TaiwanASR.shared.prepare(directory) }
        let profile = language.profile
        let glossary = DictationSettings.fixTerms ? DictationPolisher.glossary : nil
        return { samples, system in
            let began = Date()
            var output = ""
            do {
                output = try await TaiwanASR.shared.transcribe(samples, directory: directory) ?? ""
            } catch {
                log.error("live taiwan asr failed: \(error.localizedDescription, privacy: .public)")
            }
            let used = accepts(output, over: system)
            var text = PunctuationTransfer.apply(from: system, to: profile.fixScript(output))
            if let glossary {
                text = ChineseTermFix.apply(EnglishTermFix.apply(text, words: glossary).text, terms: glossary).text
            }
            #if DEBUG
            await debugNote(["system": system, "taiwan": text, "used": used, "seconds": Double(samples.count) / CaptureFormat.sampleRate,
                             "ms": Int(Date().timeIntervalSince(began) * 1000)])
            #endif
            return used ? text : nil
        }
    }

    /// 台灣版的字要不要採用：沒聽到、比系統辨識少四成以上（多半是漏了一段）就留系統的
    static func accepts(_ taiwan: String, over system: String) -> Bool {
        let (new, old) = (weight(taiwan), weight(system))
        return new > 0 && (new * 10 >= old * 6 || old - new <= 2)
    }

    /// 幾個字：漢字一個算一個，英文詞、一串數字算一個
    static func weight(_ text: String) -> Int {
        var count = 0
        var inWord = false
        for c in text {
            let latin = c.isASCII && (c.isLetter || c.isNumber)
            if latin ? !inWord : ChineseTermFix.isHan(c) { count += 1 }
            inWord = latin
        }
        return count
    }

    /// 錄音停了：語音輸入沒在用台灣版的話放掉模型（約 241 MB）
    @MainActor static func release() {
        guard !(DictationSettings.enabled && DictationSettings.taiwanModel) else { return }
        Task { await TaiwanASR.shared.unload() }
    }

    #if DEBUG
    /// 驗證用（dictatelive）：每一句兩個辨識器各自的字
    @MainActor static var debugLines: [[String: Any]] = []
    @MainActor private static func debugNote(_ line: sending [String: Any]) { debugLines.append(line) }
    #endif
}

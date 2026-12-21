using System.Diagnostics;
using Shiyin.Model;
using Shiyin.Services;
using Shiyin.Speech;

namespace Shiyin.Suikou;

/// <summary>開會的即時逐字稿用台灣版（docs/dictation.md §4，規則在 TaiwanLive）：模型跟語音輸入共用一份，錄音中才多載入</summary>
public sealed partial class DictationService
{
    /// <summary>正在用台灣版的即時逐字稿有幾個（換會議語言時新舊會重疊一下）</summary>
    int liveUsers;

    /// <summary>載入中最多等多久：第一句定稿時模型多半已經好了</summary>
    static readonly TimeSpan LiveLoadWait = TimeSpan.FromSeconds(5);

    bool LiveTaiwanEnabled => settings.Flag(TaiwanLive.Key, true);

    /// <summary>語音輸入或開會的即時逐字稿有在用台灣版（自動更新看這個）</summary>
    public bool TaiwanInUse => Enabled && Taiwan?.Enabled == true || settings.LiveTranscription && LiveTaiwanEnabled;

    /// <summary>這場會議的即時逐字稿要不要換字：中文、開關打開、有裝模型才接上。接上就先載入模型；那個即時辨識釋放時，語音輸入沒在用就放掉</summary>
    public void AttachLive(LiveTranscriber live, MeetingLanguage language)
    {
        if (language != MeetingLanguage.Zh || Taiwan?.ActiveWhen(LiveTaiwanEnabled) is null) return;
        var terms = FixTerms ? Terms() : null;
        live.Refine = (samples, original) => RefineLive(samples, original, language, terms);
        live.Disposed += () =>
        {
            lock (gate) liveUsers--;
            Task.Run(RefreshTaiwan);
        };
        lock (gate) liveUsers++;
        RefreshTaiwan();
    }

    /// <summary>一句定稿的聲音送台灣版：回傳要換上的字，null 是留原本的（模型沒好、辨識失敗、漏太多字）</summary>
    string? RefineLive(float[] samples, string original, MeetingLanguage language, IReadOnlyList<string>? terms)
    {
        var clock = Stopwatch.StartNew();
        SenseVoiceRecognizer? model;
        while (true)
        {
            bool wait;
            lock (gate) (model, wait) = (taiwanRecognizer, taiwanLoading && taiwanRecognizer is null);
            if (!wait || clock.Elapsed > LiveLoadWait) break;
            Thread.Sleep(50);
        }
        if (model is null || !TaiwanAsr.Accepts(samples.Length)) return null;
        var output = "";
        try { output = TaiwanAsr.Clean(model.RecognizeRaw(samples)); }
        catch (Exception e) { Log.Error($"live taiwan asr failed: {e.GetType().Name}"); }
        var used = TaiwanLive.Accepts(output, original);
        var text = PunctuationTransfer.Apply(original, language.Profile.FixScript(output));
        if (terms is not null)
        {
            text = EnglishTermFix.Apply(text, terms, EnglishTermFix.BundledIsEnglishWord).Text;
            if (context is not null) text = ChineseTermFix.Apply(text, terms, context.Reading).Text;
        }
        Note(new LiveLine(original, text, used, samples.Length / (double)TaiwanAsr.SampleRate, clock.Elapsed.TotalMilliseconds));
        return used ? text : null;
    }

    /// <summary>驗證用（dictatelive）：每一句兩個辨識器各自的字；只有 DEBUG 會記</summary>
    public sealed record LiveLine(string Original, string Taiwan, bool Used, double Seconds, double Ms);

    readonly List<LiveLine> liveLines = [];
    public IReadOnlyList<LiveLine> LiveLines { get { lock (liveLines) return [.. liveLines]; } }
    public void ClearLiveLines() { lock (liveLines) liveLines.Clear(); }

    [Conditional("DEBUG")]
    void Note(LiveLine line) { lock (liveLines) liveLines.Add(line); }
}

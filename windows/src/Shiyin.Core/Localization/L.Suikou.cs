namespace Shiyin.Localization;

/// <summary>分支版（隨口，docs/dictation.md §0）：取字之後把「拾音／Shiyin」換成「隨口／Suikou」。app 啟動時打開，單元測試不開</summary>
public static partial class L
{
    public static bool Rebrand { get; set; }

    static string Display(string text) => Rebrand ? Shiyin.Suikou.Brand.Display(text, Simplified) : text;
}

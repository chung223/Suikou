using System.Globalization;
using Shiyin.Model;

namespace Shiyin.Suikou;

/// <summary>
/// 語音輸入的快捷鍵（docs/dictation.md §2、§8）：「修飾鍵＋一個鍵」，或單獨的右 Alt、右 Ctrl（存成 RightAlt、RightCtrl），存在 settings.json 的 dictationHotKey，
/// 寫法是「Ctrl+Alt+Space」這種（修飾鍵照 Ctrl、Alt、Shift、Win 的順序）。沒存過用預設 Ctrl+Alt+Space；存成空字串是清掉（不用快捷鍵）
/// </summary>
public sealed record DictationHotKey(DictationHotKey.Modifiers Mods, int Key)
{
    [Flags]
    public enum Modifiers { None = 0, Ctrl = 1, Alt = 2, Shift = 4, Win = 8 }

    public const string SettingKey = "dictationHotKey";
    public const string DefaultText = "Ctrl+Alt+Space";
    public static DictationHotKey Default { get; } = new(Modifiers.Ctrl | Modifiers.Alt, VkSpace);

    const int VkSpace = 0x20, VkRightCtrl = 0xA3, VkRightAlt = 0xA5;

    /// <summary>可以單獨當快捷鍵的修飾鍵：只收右邊的 Alt、Ctrl（左手常用的左邊那顆不佔用；單獨按 Shift 會切輸入法、Win 會開開始功能表）；其他回 null</summary>
    public static DictationHotKey? ForSolo(int vk) => vk is VkRightCtrl or VkRightAlt ? new(Modifiers.None, vk) : null;
    /// <summary>單獨一顆修飾鍵（右 Alt、右 Ctrl）</summary>
    public bool IsSolo => Mods == Modifiers.None && ForSolo(Key) is not null;

    /// <summary>可以當快捷鍵的組合：要有 Ctrl、Alt 或 Win（只加 Shift 會吃掉平常打的大寫字）</summary>
    public static bool Usable(Modifiers mods) => (mods & (Modifiers.Ctrl | Modifiers.Alt | Modifiers.Win)) != 0;

    /// <summary>給人看的：「Ctrl+Alt+Space」「右 Alt」</summary>
    public string Display => !IsSolo ? ToString() : Key == VkRightAlt ? MeetingLanguages.Ui("右 Alt", "Right Alt") : MeetingLanguages.Ui("右 Ctrl", "Right Ctrl");

    /// <summary>修飾鍵的虛擬鍵碼（左右都算）是哪一個；不是修飾鍵回 None</summary>
    public static Modifiers ModifierOf(int vk) => vk switch
    {
        0x11 or 0xA2 or VkRightCtrl => Modifiers.Ctrl,
        0x12 or 0xA4 or VkRightAlt => Modifiers.Alt,
        0x10 or 0xA0 or 0xA1 => Modifiers.Shift,
        0x5B or 0x5C => Modifiers.Win,
        _ => Modifiers.None,
    };

    /// <summary>修飾鍵的虛擬鍵碼：不能當組合裡的主鍵</summary>
    public static bool IsModifierKey(int vk) => ModifierOf(vk) != Modifiers.None;

    /// <summary>設定的值 → 快捷鍵；null 是沒設定快捷鍵（清掉了，或寫法認不得）</summary>
    public static DictationHotKey? FromSetting(string? value) => value is null ? Default : Parse(value);

    public static DictationHotKey? Parse(string text)
    {
        var parts = text.Split('+', StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries);
        if (parts.Length == 1) return KeyFromName(parts[0]) is int solo ? ForSolo(solo) : null;
        if (parts.Length < 2) return null;
        var mods = Modifiers.None;
        foreach (var p in parts[..^1])
        {
            var m = p.ToLowerInvariant() switch
            {
                "ctrl" or "control" => Modifiers.Ctrl,
                "alt" => Modifiers.Alt,
                "shift" => Modifiers.Shift,
                "win" or "windows" => Modifiers.Win,
                _ => Modifiers.None,
            };
            if (m == Modifiers.None) return null;
            mods |= m;
        }
        var key = KeyFromName(parts[^1]);
        return key is int vk && !IsModifierKey(vk) ? new DictationHotKey(mods, vk) : null;
    }

    public override string ToString() => string.Join("+", [.. Names(Mods), KeyName(Key)]);

    /// <summary>修飾鍵的名稱，照 Ctrl、Alt、Shift、Win 的順序</summary>
    public static IEnumerable<string> Names(Modifiers mods)
    {
        if (mods.HasFlag(Modifiers.Ctrl)) yield return "Ctrl";
        if (mods.HasFlag(Modifiers.Alt)) yield return "Alt";
        if (mods.HasFlag(Modifiers.Shift)) yield return "Shift";
        if (mods.HasFlag(Modifiers.Win)) yield return "Win";
    }

    static readonly (int Vk, string Name)[] Named =
    [
        (0x20, "Space"), (0x0D, "Enter"), (0x09, "Tab"), (0x08, "Backspace"), (0x2D, "Insert"), (0x2E, "Delete"),
        (0x24, "Home"), (0x23, "End"), (0x21, "PageUp"), (0x22, "PageDown"), (0x25, "Left"), (0x26, "Up"), (0x27, "Right"), (0x28, "Down"),
        (0x13, "Pause"), (0x91, "ScrollLock"), (0xC0, "`"), (0xBD, "-"), (0xBB, "="), (0xDB, "["), (0xDD, "]"), (0xDC, "\\"),
        (0xBA, ";"), (0xDE, "'"), (0xBC, ","), (0xBE, "."), (0xBF, "/"), (VkRightAlt, "RightAlt"), (VkRightCtrl, "RightCtrl"),
    ];

    public static string KeyName(int vk)
    {
        if (vk is >= 0x41 and <= 0x5A or >= 0x30 and <= 0x39) return ((char)vk).ToString();
        if (vk is >= 0x70 and <= 0x87) return "F" + (vk - 0x6F).ToString(CultureInfo.InvariantCulture);
        if (vk is >= 0x60 and <= 0x69) return "Num" + (vk - 0x60).ToString(CultureInfo.InvariantCulture);
        foreach (var (code, name) in Named) if (code == vk) return name;
        return "0x" + vk.ToString("X2", CultureInfo.InvariantCulture);
    }

    public static int? KeyFromName(string name)
    {
        if (name.Length == 1 && char.ToUpperInvariant(name[0]) is var c && (c is >= 'A' and <= 'Z' or >= '0' and <= '9')) return c;
        if (name.Length is 2 or 3 && (name[0] is 'F' or 'f') && int.TryParse(name.AsSpan(1), NumberStyles.None, CultureInfo.InvariantCulture, out var f) && f is >= 1 and <= 24)
            return 0x6F + f;
        if (name.StartsWith("Num", StringComparison.OrdinalIgnoreCase) && name.Length == 4 && char.IsAsciiDigit(name[3])) return 0x60 + (name[3] - '0');
        foreach (var (code, n) in Named) if (string.Equals(n, name, StringComparison.OrdinalIgnoreCase)) return code;
        if (name.StartsWith("0x", StringComparison.OrdinalIgnoreCase) && int.TryParse(name.AsSpan(2), NumberStyles.HexNumber, CultureInfo.InvariantCulture, out var hex)) return hex;
        return null;
    }
}

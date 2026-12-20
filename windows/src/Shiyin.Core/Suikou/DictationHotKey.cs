using System.Globalization;

namespace Shiyin.Suikou;

/// <summary>
/// 語音輸入的快捷鍵（docs/dictation.md §2、§8）：「修飾鍵＋一個鍵」，存在 settings.json 的 dictationHotKey，
/// 寫法是「Ctrl+Alt+Space」這種（修飾鍵照 Ctrl、Alt、Shift、Win 的順序）。沒存過用預設 Ctrl+Alt+Space；存成空字串是清掉（不用快捷鍵）
/// </summary>
public sealed record DictationHotKey(DictationHotKey.Modifiers Mods, int Key)
{
    [Flags]
    public enum Modifiers { None = 0, Ctrl = 1, Alt = 2, Shift = 4, Win = 8 }

    public const string SettingKey = "dictationHotKey";
    public const string DefaultText = "Ctrl+Alt+Space";
    public static DictationHotKey Default { get; } = new(Modifiers.Ctrl | Modifiers.Alt, VkSpace);

    const int VkSpace = 0x20;

    /// <summary>修飾鍵的虛擬鍵碼：當主鍵不算（§2：不做單一修飾鍵）</summary>
    public static bool IsModifierKey(int vk) => vk is 0x10 or 0x11 or 0x12 or 0xA0 or 0xA1 or 0xA2 or 0xA3 or 0xA4 or 0xA5 or 0x5B or 0x5C;

    /// <summary>設定的值 → 快捷鍵；null 是沒設定快捷鍵（清掉了，或寫法認不得）</summary>
    public static DictationHotKey? FromSetting(string? value) => value is null ? Default : Parse(value);

    public static DictationHotKey? Parse(string text)
    {
        var parts = text.Split('+', StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries);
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

    public override string ToString()
    {
        var parts = new List<string>();
        if (Mods.HasFlag(Modifiers.Ctrl)) parts.Add("Ctrl");
        if (Mods.HasFlag(Modifiers.Alt)) parts.Add("Alt");
        if (Mods.HasFlag(Modifiers.Shift)) parts.Add("Shift");
        if (Mods.HasFlag(Modifiers.Win)) parts.Add("Win");
        parts.Add(KeyName(Key));
        return string.Join("+", parts);
    }

    static readonly (int Vk, string Name)[] Named =
    [
        (0x20, "Space"), (0x0D, "Enter"), (0x09, "Tab"), (0x08, "Backspace"), (0x2D, "Insert"), (0x2E, "Delete"),
        (0x24, "Home"), (0x23, "End"), (0x21, "PageUp"), (0x22, "PageDown"), (0x25, "Left"), (0x26, "Up"), (0x27, "Right"), (0x28, "Down"),
        (0x13, "Pause"), (0x91, "ScrollLock"), (0xC0, "`"), (0xBD, "-"), (0xBB, "="), (0xDB, "["), (0xDD, "]"), (0xDC, "\\"),
        (0xBA, ";"), (0xDE, "'"), (0xBC, ","), (0xBE, "."), (0xBF, "/"),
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

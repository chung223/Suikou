using Shiyin.Model;

namespace Shiyin.Suikou;

/// <summary>
/// 單獨一顆修飾鍵的按下、放開判斷（docs/dictation.md §2，同 Mac 的 Dictation/ModifierKeyTrigger.swift；純邏輯，給測試）。
/// 按著它又馬上按別的鍵、點滑鼠（右 Alt＋E、右 Ctrl＋C、Ctrl＋點一下）是一般的組合鍵：回 Chord，取消這次語音輸入
/// </summary>
public sealed class ModifierTrigger(int key)
{
    public enum Action { Down, Up, Chord }

    /// <summary>按下後這麼久以內按了別的鍵才算組合鍵；更久是說話時不小心碰到，不取消</summary>
    public static readonly TimeSpan ChordWindow = TimeSpan.FromSeconds(1);

    const int VkEscape = 0x1B;

    public int Key { get; } = key;
    public bool IsDown { get; private set; }
    /// <summary>這次按下有效（還沒被當成組合鍵）</summary>
    public bool Active { get; private set; }
    TimeSpan downAt;

    /// <summary>鍵盤事件；othersHeld：這顆以外還按著別的修飾鍵</summary>
    public Action? Change(int vk, bool down, bool othersHeld, TimeSpan time)
    {
        if (vk != Key)
        {
            if (!down) return null;
            if (vk != VkEscape) return Other(time);
            // Esc 是取消，不限時間
            if (!IsDown || !Active) return null;
            Active = false;
            return Action.Chord;
        }
        if (down == IsDown) return null;   // 按住時的自動重複
        IsDown = down;
        if (down)
        {
            // 已經按著別的修飾鍵（Shift＋右 Alt 這類）：不開始，放開時也不送
            Active = !othersHeld;
            downAt = time;
            return Active ? Action.Down : null;
        }
        var was = Active;
        Active = false;
        return was ? Action.Up : null;
    }

    /// <summary>按了別的鍵、滑鼠</summary>
    public Action? Other(TimeSpan time)
    {
        if (!IsDown || !Active || time - downAt >= ChordWindow) return null;
        Active = false;
        return Action.Chord;
    }
}

/// <summary>錄快捷鍵時追蹤修飾鍵（§8，同 Mac 的 HeldModifiers）：全部放開、中間沒收到別的鍵，就回傳這次按了什麼</summary>
public sealed class HeldModifiers
{
    /// <summary>Solo：從頭到尾只按了右 Alt 或右 Ctrl，可以當快捷鍵；null 是不能用，Label 是按過最完整的那組（Ctrl、Alt 先後放開也是「Ctrl+Alt」）</summary>
    public sealed record Released(DictationHotKey? Solo, string Label);

    readonly HashSet<int> held = [], pressed = [];
    string most = "";
    bool gotKey;

    /// <summary>正按著的：「Ctrl+Alt」</summary>
    public string Now => Label(held);

    /// <summary>收到別的鍵。按著修飾鍵時才算（放開時不用再提示）；單獨按的鍵跟下一次的修飾鍵無關</summary>
    public void Key() => gotKey = held.Count > 0;

    public Released? Change(int vk, bool down)
    {
        if (down)
        {
            held.Add(vk);
            pressed.Add(vk);
            var now = Now;
            if (now.Length > most.Length) most = now;
            return null;
        }
        if (!held.Remove(vk) || held.Count > 0) return null;
        var solo = pressed.Count == 1 ? DictationHotKey.ForSolo(pressed.First()) : null;
        var result = gotKey ? null : new Released(solo, most);
        most = "";
        gotKey = false;
        pressed.Clear();
        return result;
    }

    static string Label(IEnumerable<int> keys)
    {
        var mods = keys.Aggregate(DictationHotKey.Modifiers.None, (m, vk) => m | DictationHotKey.ModifierOf(vk));
        return string.Join("+", DictationHotKey.Names(mods));
    }
}

/// <summary>錄快捷鍵時的說明（同 Mac 的 DictationShortcut 提示，鍵名換成 Windows 的）：不能用的按法一定要說為什麼，不能沒反應</summary>
public static class HotKeyHints
{
    public static string Start => MeetingLanguages.Ui("只按右邊的 Alt 或 Ctrl，或按住 Ctrl、Alt、Win 再加一個鍵，例如 Alt+D。按 Esc 取消。",
        "Press the right Alt or Ctrl alone, or hold Ctrl, Alt or Win and press another key, for example Alt+D. Press Esc to cancel.");

    /// <summary>修飾鍵按了又放開、沒收到別的鍵：只按修飾鍵，或整組被系統、別的程式先收走（這兩種在這裡分不出來）</summary>
    public static string ModifierOnly(string held) => MeetingLanguages.Ui(
        $"只收到 {held}。單獨一顆只能用右邊的 Alt 或 Ctrl，其他要按住再加一個鍵，例如 Alt+D。如果有按別的鍵，就是這組已經被系統或其他程式用掉了，換一組試試。",
        $"Only {held} was received. On its own, only the right Alt or right Ctrl works; hold others and press another key, for example Alt+D. If you did press another key, Windows or another app already uses that shortcut, so try a different one.");

    /// <summary>單獨一個鍵（或只加 Shift）</summary>
    public static string NeedsModifier(int vk)
    {
        var key = DictationHotKey.KeyName(vk);
        return MeetingLanguages.Ui($"不能只用「{key}」，要搭配 Ctrl、Alt 或 Win 一起按，例如 Alt+D；或只按右邊的 Alt、Ctrl。",
            $"\"{key}\" can't be used on its own. Press it together with Ctrl, Alt or Win, for example Alt+D, or use the right Alt or Ctrl alone.");
    }
}

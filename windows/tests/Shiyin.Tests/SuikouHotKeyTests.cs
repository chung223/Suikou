using Shiyin.Suikou;
using Xunit;

namespace Shiyin.Tests;

/// <summary>單獨的右 Alt、右 Ctrl，錄快捷鍵的提示（docs/dictation.md §2、§8）。情境同 Mac 的 DictationShortcutTests</summary>
public sealed class SuikouHotKeyTests
{
    const int LeftCtrl = 0xA2, RightCtrl = 0xA3, LeftAlt = 0xA4, RightAlt = 0xA5, LeftShift = 0xA0, Win = 0x5B, E = 0x45, Esc = 0x1B;
    static TimeSpan At(double seconds) => TimeSpan.FromSeconds(seconds);

    [Fact]
    public void SoloKeys()
    {
        var right = DictationHotKey.ForSolo(RightAlt)!;
        Assert.True(right.IsSolo);
        Assert.Contains("Alt", right.Display);
        Assert.Equal(right, DictationHotKey.Parse(right.ToString()));
        Assert.True(DictationHotKey.Parse("RightCtrl")!.IsSolo);
        foreach (var vk in new[] { LeftCtrl, LeftAlt, LeftShift, 0xA1, Win, 0x5C, E }) Assert.Null(DictationHotKey.ForSolo(vk));
        Assert.False(DictationHotKey.Default.IsSolo);
        Assert.Equal("Ctrl+Alt+Space", DictationHotKey.Default.Display);
        // 只加 Shift 會吃掉平常打的大寫字
        Assert.False(DictationHotKey.Usable(DictationHotKey.Modifiers.Shift));
        Assert.False(DictationHotKey.Usable(DictationHotKey.Modifiers.None));
        Assert.True(DictationHotKey.Usable(DictationHotKey.Modifiers.Shift | DictationHotKey.Modifiers.Alt));
        Assert.Contains("E", HotKeyHints.NeedsModifier(E));
    }

    [Fact]
    public void RecordingModifiers()
    {
        var held = new HeldModifiers();
        Assert.Null(held.Change(RightAlt, true));
        Assert.Null(held.Change(RightAlt, true));   // 自動重複
        Assert.Equal("Alt", held.Now);
        Assert.Equal(RightAlt, held.Change(RightAlt, false)!.Solo!.Key);
        held.Change(RightCtrl, true);
        Assert.Equal(RightCtrl, held.Change(RightCtrl, false)!.Solo!.Key);
        held.Change(LeftAlt, true);
        Assert.Equal(new HeldModifiers.Released(null, "Alt"), held.Change(LeftAlt, false));
        held.Change(Win, true);
        Assert.Equal(new HeldModifiers.Released(null, "Win"), held.Change(Win, false));
        // 兩個先後按下、先後放開：回報整組；左右 Alt 一起按也不算單獨
        held.Change(LeftCtrl, true);
        held.Change(RightAlt, true);
        Assert.Equal("Ctrl+Alt", held.Now);
        Assert.Null(held.Change(LeftCtrl, false));
        Assert.Equal(new HeldModifiers.Released(null, "Ctrl+Alt"), held.Change(RightAlt, false));
        held.Change(LeftAlt, true);
        held.Change(RightAlt, true);
        held.Change(LeftAlt, false);
        Assert.Null(held.Change(RightAlt, false)!.Solo);
        // 中間收到別的鍵（Shift+G）：已經提示過，放開時不蓋掉
        held.Change(LeftShift, true);
        held.Key();
        Assert.Null(held.Change(LeftShift, false));
        // 先單獨按一個鍵，再只按修飾鍵：照樣要提示
        held.Key();
        held.Change(LeftCtrl, true);
        Assert.Equal("Ctrl", held.Change(LeftCtrl, false)!.Label);
    }

    [Fact]
    public void HoldAndRelease()
    {
        var t = new ModifierTrigger(RightAlt);
        Assert.Equal(ModifierTrigger.Action.Down, t.Change(RightAlt, true, false, At(0)));
        Assert.Null(t.Change(RightAlt, true, false, At(0.1)));
        // 說了 3 秒後不小心碰到別的鍵：不取消
        Assert.Null(t.Change(E, true, false, At(3)));
        Assert.Null(t.Other(At(3.5)));
        Assert.Equal(ModifierTrigger.Action.Up, t.Change(RightAlt, false, false, At(4)));
        // 左邊那顆不算
        Assert.Null(t.Change(LeftAlt, true, false, At(5)));
        Assert.Null(t.Change(LeftAlt, false, false, At(6)));
    }

    [Fact]
    public void ChordsAreIgnored()
    {
        var t = new ModifierTrigger(RightCtrl);
        // 右 Ctrl＋E：取消，放開時不再送
        Assert.Equal(ModifierTrigger.Action.Down, t.Change(RightCtrl, true, false, At(0)));
        Assert.Equal(ModifierTrigger.Action.Chord, t.Change(E, true, false, At(0.2)));
        Assert.Null(t.Change(E, true, false, At(0.3)));
        Assert.Null(t.Change(RightCtrl, false, false, At(0.4)));
        // 按著又加 Shift、又點滑鼠
        t.Change(RightCtrl, true, false, At(1));
        Assert.Equal(ModifierTrigger.Action.Chord, t.Change(LeftShift, true, false, At(1.1)));
        Assert.Null(t.Change(RightCtrl, false, true, At(1.2)));
        t.Change(RightCtrl, true, false, At(2));
        Assert.Equal(ModifierTrigger.Action.Chord, t.Other(At(2.1)));
        Assert.Null(t.Change(RightCtrl, false, false, At(2.2)));
        // 先按著別的修飾鍵：不開始；別的先放開、這顆還在自動重複也不開始
        Assert.Null(t.Change(RightCtrl, true, true, At(3)));
        Assert.Null(t.Change(RightCtrl, true, false, At(3.1)));
        Assert.Null(t.Change(RightCtrl, false, false, At(3.2)));
        // Esc 不限時間都取消
        t.Change(RightCtrl, true, false, At(4));
        Assert.Equal(ModifierTrigger.Action.Chord, t.Change(Esc, true, false, At(9)));
        Assert.Null(t.Change(RightCtrl, false, false, At(9.5)));
    }
}

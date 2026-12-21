using System.Numerics;
using Microsoft.UI.Composition;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Hosting;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Media;
using Windows.UI;

namespace Shiyin.Suikou;

/// <summary>
/// 隨口的小動畫（docs/dictation.md §12，時機與數字同 Mac）：有事件才動一次，閒著不畫；唯一會一直動的是聽的時候那圈光，聽完就拿掉。
/// 都交給 Windows 的合成器（Composition）畫，不佔 UI 執行緒。Windows 關掉「動畫效果」時不移動、不繞光，只留淡入
/// </summary>
public static class SuikouMotion
{
    static readonly Windows.UI.ViewManagement.UISettings System = new();

#if DEBUG
    /// <summary>shiyinctl dictate motion：遠端桌面連線時系統一律說動畫關著，驗收時強制打開</summary>
    public static bool Force { get; set; }
#endif

    /// <summary>Windows「協助工具 → 視覺效果 → 動畫效果」；用遠端桌面連進來時系統也會說關著</summary>
    public static bool Enabled
    {
        get
        {
#if DEBUG
            if (Force) return true;
#endif
            try { return System.AnimationsEnabled; }
            catch (global::System.Runtime.InteropServices.COMException) { return true; }
        }
    }

    /// <summary>第一次出現時依序淡入、往上浮到定位（同 Mac 的 StaggeredAppear）</summary>
    public static void StaggeredAppear(FrameworkElement element, int index, double delayPerItem = 0.07, float distance = 14)
    {
        var done = false;
        element.Loaded += (_, _) =>
        {
            if (done) return;
            done = true;
            var visual = ElementCompositionPreview.GetElementVisual(element);
            var compositor = visual.Compositor;
            var ease = compositor.CreateCubicBezierEasingFunction(new Vector2(0.2f, 0.8f), new Vector2(0.2f, 1));
            var delay = TimeSpan.FromSeconds(index * delayPerItem);

            var fade = compositor.CreateScalarKeyFrameAnimation();
            fade.InsertKeyFrame(0, 0);
            fade.InsertKeyFrame(1, 1, ease);
            Start(fade, "Opacity");
            if (!Enabled) return;

            ElementCompositionPreview.SetIsTranslationEnabled(element, true);
            var rise = compositor.CreateVector3KeyFrameAnimation();
            rise.InsertKeyFrame(0, new Vector3(0, distance, 0));
            rise.InsertKeyFrame(1, Vector3.Zero, ease);
            Start(rise, "Translation");
            visual.CenterPoint = new Vector3((float)element.ActualWidth / 2, (float)element.ActualHeight / 2, 0);
            var grow = compositor.CreateVector3KeyFrameAnimation();
            grow.InsertKeyFrame(0, new Vector3(0.96f, 0.96f, 1));
            grow.InsertKeyFrame(1, Vector3.One, ease);
            Start(grow, "Scale");

            void Start(KeyFrameAnimation animation, string property)
            {
                animation.Duration = TimeSpan.FromSeconds(0.5);
                animation.DelayTime = delay;
                animation.DelayBehavior = AnimationDelayBehavior.SetInitialValueBeforeDelay;
                visual.StartAnimation(property, animation);
            }
        };
    }

    /// <summary>滑鼠移上去輕輕浮起、按下縮一點（同 Mac 的 HoverLift、Pressable）</summary>
    public static void LiftAndPress(Button button)
    {
        if (!Enabled) return;
        button.ScaleTransition = new Vector3Transition { Duration = TimeSpan.FromMilliseconds(220) };
        button.TranslationTransition = new Vector3Transition { Duration = TimeSpan.FromMilliseconds(220) };
        button.Shadow = new ThemeShadow();
        button.SizeChanged += (_, e) => button.CenterPoint = new Vector3((float)e.NewSize.Width / 2, (float)e.NewSize.Height / 2, 0);
        bool over = false, pressed = false;
        void Apply()
        {
            var scale = pressed ? 0.985f : over ? 1.015f : 1;
            button.Scale = new Vector3(scale, scale, 1);
            button.Translation = over ? new Vector3(0, -2, 12) : Vector3.Zero;   // Z：影子的高度
        }
        button.PointerEntered += (_, _) => { over = true; Apply(); };
        button.PointerExited += (_, _) => { over = pressed = false; Apply(); };
        // 按鈕自己會吃掉按下、放開
        button.AddHandler(UIElement.PointerPressedEvent, new PointerEventHandler((_, _) => { pressed = true; Apply(); }), true);
        button.AddHandler(UIElement.PointerReleasedEvent, new PointerEventHandler((_, _) => { pressed = false; Apply(); }), true);
        button.AddHandler(UIElement.PointerCaptureLostEvent, new PointerEventHandler((_, _) => { pressed = false; Apply(); }), true);
        button.AddHandler(UIElement.PointerCanceledEvent, new PointerEventHandler((_, _) => { over = pressed = false; Apply(); }), true);
    }
}

/// <summary>
/// 膠囊外框上一道慢慢繞圈的陶土色細光（同 Mac 的 BorderBeam，4.5 秒一圈）。只在聽的時候存在：Stop 會停掉動畫、把圖形拿掉，之後完全不畫。
/// 膠囊會隨文字變寬：光走到第幾圈和膠囊大小分開記，變寬時不會跳回起點
/// </summary>
public sealed class CapsuleBeam(FrameworkElement target)
{
    const float Thickness = 1.5f, Reach = 56;

    ShapeVisual? visual;
    CompositionRoundedRectangleGeometry? outline;
    CompositionPropertySet? path;

    public bool Running => visual is not null;

    public void Start(Color color)
    {
        if (visual is not null || !SuikouMotion.Enabled || Shiyin.App.Ui.HighContrast) return;
        var compositor = ElementCompositionPreview.GetElementVisual(target).Compositor;

        path = compositor.CreatePropertySet();
        path.InsertScalar("T", 0);
        path.InsertScalar("L", 1);   // 上下兩條直線的長度
        path.InsertScalar("R", 1);   // 兩端半圓的半徑

        var light = compositor.CreateRadialGradientBrush();
        light.MappingMode = CompositionMappingMode.Absolute;
        light.EllipseRadius = new Vector2(Reach, Reach);
        light.ColorStops.Add(compositor.CreateColorGradientStop(0, color));
        light.ColorStops.Add(compositor.CreateColorGradientStop(0.45f, Color.FromArgb(150, color.R, color.G, color.B)));
        light.ColorStops.Add(compositor.CreateColorGradientStop(1, Color.FromArgb(0, color.R, color.G, color.B)));

        outline = compositor.CreateRoundedRectangleGeometry();
        outline.Offset = new Vector2(Thickness / 2);
        var shape = compositor.CreateSpriteShape(outline);
        shape.StrokeThickness = Thickness;
        shape.StrokeBrush = light;
        visual = compositor.CreateShapeVisual();
        visual.Shapes.Add(shape);
        Resize();

        // 光的中心沿著外框走：上緣 → 右半圓 → 下緣 → 左半圓
        const string d = "(p.T * (2 * p.L + 6.2831853 * p.R))", half = "(3.14159265 * p.R)";
        var follow = compositor.CreateExpressionAnimation(
            $"{d} < p.L ? Vector2(p.R + {d}, 0) : " +
            $"({d} < p.L + {half} ? Vector2(p.R + p.L + p.R * Sin(({d} - p.L) / p.R), p.R - p.R * Cos(({d} - p.L) / p.R)) : " +
            $"({d} < 2 * p.L + {half} ? Vector2(p.R + 2 * p.L + {half} - {d}, 2 * p.R) : " +
            $"Vector2(p.R - p.R * Sin(({d} - 2 * p.L - {half}) / p.R), p.R + p.R * Cos(({d} - 2 * p.L - {half}) / p.R))))");
        follow.SetReferenceParameter("p", path);
        light.StartAnimation("EllipseCenter", follow);

        var around = compositor.CreateScalarKeyFrameAnimation();
        around.InsertKeyFrame(0, 0);
        around.InsertKeyFrame(1, 1, compositor.CreateLinearEasingFunction());
        around.Duration = TimeSpan.FromSeconds(4.5);
        around.IterationBehavior = AnimationIterationBehavior.Forever;
        path.StartAnimation("T", around);

        var fade = compositor.CreateScalarKeyFrameAnimation();
        fade.InsertKeyFrame(0, 0);
        fade.InsertKeyFrame(1, 0.85f);
        fade.Duration = TimeSpan.FromSeconds(0.8);
        visual.StartAnimation("Opacity", fade);
        ElementCompositionPreview.SetElementChildVisual(target, visual);
    }

    /// <summary>膠囊變寬、變窄時跟著改</summary>
    public void Resize()
    {
        if (visual is null || outline is null || path is null) return;
        var size = new Vector2((float)target.ActualWidth, (float)target.ActualHeight);
        if (size.X < 2 || size.Y < 2) return;
        visual.Size = size;
        outline.Size = size - new Vector2(Thickness);
        var radius = size.Y / 2;
        outline.CornerRadius = new Vector2(MathF.Min(20, radius) - Thickness / 2);
        path.InsertScalar("L", MathF.Max(0, size.X - size.Y));
        path.InsertScalar("R", radius);
    }

    public void Stop()
    {
        if (visual is null) return;
        path?.StopAnimation("T");
        ElementCompositionPreview.SetElementChildVisual(target, null);
        visual.Dispose();
        visual = null;
        outline = null;
        path = null;
    }
}

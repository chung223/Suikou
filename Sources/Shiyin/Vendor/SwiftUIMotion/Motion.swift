// 隨口：從 SwiftUI-Motion-Library（BigTsung/SwiftUI-Motion-Library，MIT，commit 541f258）挑的四個效果，授權見同資料夾 LICENSE.txt。
// 原檔：Card/StaggeredAppear.swift、Card/HoverLift.swift、Button/Shake.swift、Button/PressableButtonStyle.swift。
// 只挑「有事件才動一次、平常完全不動」的（docs/dictation.md §12）。
// 隨口修改：拿掉 #Preview 與 iOS 觸覺回饋、public 改 internal；HoverLift 預設改成很輕（不傾斜、陰影淡），見各處「隨口修改」。

import SwiftUI

// MARK: StaggeredAppear：第一次出現時依序淡入、往上浮到定位

struct StaggeredAppearModifier: ViewModifier {
    var index: Int
    var delayPerItem: Double
    var distance: CGFloat

    @State private var visible = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .opacity(visible ? 1 : 0)
            // Reduce Motion: fade only.
            .offset(y: visible || reduceMotion ? 0 : distance)
            .scaleEffect(visible || reduceMotion ? 1 : 0.96)
            .onAppear {
                withAnimation(.spring(response: 0.5, dampingFraction: 0.8).delay(Double(index) * delayPerItem)) {
                    visible = true
                }
            }
    }
}

extension View {
    func staggeredAppear(index: Int, delayPerItem: Double = 0.08, distance: CGFloat = 24) -> some View {
        modifier(StaggeredAppearModifier(index: index, delayPerItem: delayPerItem, distance: distance))
    }
}

// MARK: HoverLift：滑鼠移上去時輕輕浮起

struct HoverLiftModifier: ViewModifier {
    var scale: CGFloat
    var tilt: Double
    var lift: CGFloat
    var isActive: Bool

    @State private var location: CGPoint?
    @State private var size: CGSize = .zero
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        let hovering = location != nil || isActive
        // -1…1 from the centre, for the lean.
        let lean = location.map { CGPoint(x: size.width > 0 ? $0.x / size.width * 2 - 1 : 0, y: size.height > 0 ? $0.y / size.height * 2 - 1 : 0) } ?? .zero
        let moves = !reduceMotion
        content
            .scaleEffect(hovering && moves ? scale : 1)
            .rotation3DEffect(.degrees(moves ? tilt * Double(lean.x) : 0), axis: (x: 0, y: 1, z: 0), perspective: 0.6)
            .rotation3DEffect(.degrees(moves ? -tilt * Double(lean.y) : 0), axis: (x: 1, y: 0, z: 0), perspective: 0.6)
            .offset(y: hovering && moves ? -lift : 0)
            // 隨口修改：陰影從 0.22／半徑 18 改淡（0.10／10），莫蘭迪的介面不要重陰影
            .shadow(color: .black.opacity(hovering ? 0.10 : 0), radius: hovering ? 10 : 0, y: hovering ? 5 : 0)
            .brightness(hovering && !moves ? 0.03 : 0)
            // 隨口修改：彈性改小（bounce 0.3 → 0.15），慢一點
            .animation(.spring(duration: 0.4, bounce: 0.15), value: hovering)
            .animation(.interactiveSpring(duration: 0.25), value: lean)
            .background {
                GeometryReader { proxy in
                    Color.clear
                        .onAppear { size = proxy.size }
                        .onChange(of: proxy.size) { _, new in size = new }
                }
            }
            .onContinuousHover(coordinateSpace: .local) { phase in
                switch phase {
                // 隨口修改：不傾斜（tilt 0）時角度一直是 0，只記剛移進來的那一點（要知道滑鼠在上面），之後移動不更新，省掉每次移動重算
                case let .active(point): if tilt != 0 || location == nil { location = point }
                case .ended: location = nil
                }
            }
    }
}

extension View {
    /// 隨口修改：預設從 scale 1.05、tilt 6、上浮 4 改成 1.015、0、2（只浮起一點、不傾斜）
    func hoverLift(scale: CGFloat = 1.015, tilt: Double = 0, lift: CGFloat = 2, isActive: Bool = false) -> some View {
        modifier(HoverLiftModifier(scale: scale, tilt: tilt, lift: lift, isActive: isActive))
    }
}

// MARK: Shake：trigger 變了就左右搖一下（出錯的提示）

struct ShakeModifier<Trigger: Equatable>: ViewModifier {
    var trigger: Trigger
    var amplitude: CGFloat

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        // Reduce Motion: no shake (pair it with a colour or message change).
        let scale: CGFloat = reduceMotion ? 0 : 1
        return content.keyframeAnimator(initialValue: CGFloat(0), trigger: trigger) { view, offset in
            view.offset(x: offset * scale)
        } keyframes: { _ in
            KeyframeTrack {
                CubicKeyframe(-amplitude, duration: 0.07)
                CubicKeyframe(amplitude, duration: 0.07)
                CubicKeyframe(-amplitude * 0.7, duration: 0.07)
                CubicKeyframe(amplitude * 0.7, duration: 0.07)
                CubicKeyframe(-amplitude * 0.3, duration: 0.06)
                SpringKeyframe(0, duration: 0.2, spring: .bouncy)
            }
        }
    }
}

extension View {
    func shake<Trigger: Equatable>(trigger: Trigger, amplitude: CGFloat = 10) -> some View {
        modifier(ShakeModifier(trigger: trigger, amplitude: amplitude))
    }
}

// MARK: PressableButtonStyle：按下去縮一點、放開彈回

struct PressableButtonStyle: ButtonStyle {
    var scale: CGFloat = 0.94

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? scale : 1)
            .brightness(configuration.isPressed ? -0.06 : 0)
            .animation(.spring(response: 0.3, dampingFraction: 0.6), value: configuration.isPressed)
    }
}

extension ButtonStyle where Self == PressableButtonStyle {
    static func pressable(scale: CGFloat = 0.94) -> PressableButtonStyle { PressableButtonStyle(scale: scale) }
}

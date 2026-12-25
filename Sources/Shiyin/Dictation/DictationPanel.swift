import AppKit
import SwiftUI

/// 說話時的小膠囊（docs/dictation.md §7、§12）：螢幕下方中間，不搶焦點、分享畫面時拍不到。
/// 閒著的時候整個面板收起來，不畫任何東西（省電）。
@MainActor
final class DictationPanel {
    static let shared = DictationPanel()
    private var panel: NSPanel?
    private var observing = false

    func install(_ controller: DictationController) {
        guard !observing else { return }
        observing = true
        observe(controller)
    }

    /// 狀態一變就決定要不要顯示
    private func observe(_ controller: DictationController) {
        withObservationTracking {
            _ = controller.phase
            _ = controller.notice
            _ = controller.tapMode
            _ = controller.noticeNeedsTrust
        } onChange: {
            Task { @MainActor in
                DictationPanel.shared.update(controller)
                DictationPanel.shared.observe(controller)
            }
        }
    }

    private func update(_ controller: DictationController) {
        let visible = controller.phase != .idle || controller.notice != nil
        if visible {
            let panel = panel ?? make(controller)
            self.panel = panel
            // 透明的部分不要擋住底下的 App：有按鈕可按時才收滑鼠
            panel.ignoresMouseEvents = !(controller.tapMode || controller.noticeNeedsTrust)
            place(panel)
            panel.orderFrontRegardless()
        } else {
            panel?.orderOut(nil)
        }
    }

    private func make(_ controller: DictationController) -> NSPanel {
        let panel = DictationWindow(contentRect: NSRect(x: 0, y: 0, width: 420, height: 120),
                                    styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.sharingType = .none
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.identifier = NSUserInterfaceItemIdentifier("dictation-capsule")
        let host = IslandHostingView(rootView: DictationCapsule(controller: controller))
        host.frame = panel.contentRect(forFrameRect: panel.frame)
        host.autoresizingMask = [.width, .height]
        // 面板固定 420×120、內容貼底：不用每次重畫都量字的大小、更新視窗的大小限制
        host.sizingOptions = []
        panel.contentView = host
        return panel
    }

    /// 滑鼠所在的螢幕，下緣往上 72 點、水平置中
    private func place(_ panel: NSPanel) {
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main
        guard let area = screen?.visibleFrame else { return }
        let size = panel.frame.size
        panel.setFrameOrigin(NSPoint(x: area.midX - size.width / 2, y: area.minY + 72))
    }
}

private final class DictationWindow: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// 膠囊本體：紙色底、細框、陶土紅點；聽的時候一條橫向的音量條，其他時候不動
struct DictationCapsule: View {
    let controller: DictationController

    var body: some View {
        VStack {
            Spacer(minLength: 0)
            content
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(Capsule().fill(SuikouPalette.panel))
                .overlay(Capsule().strokeBorder(SuikouPalette.hairline, lineWidth: 1))
                // 聽的時候一道慢慢繞圈的陶土色細光；其他時候停住、不畫（active=false 會暫停計時）
                .borderBeam(shape: .capsule, style: .small, active: controller.phase == .listening,
                            colors: BeamPalette.single(SuikouPalette.clay), intensity: 0.55,
                            timing: BeamTiming(rotateDuration: 4.5, lineDuration: 3, fade: 0.8))
                .shadow(color: .black.opacity(0.12), radius: 10, y: 3)
                // 出錯的提示（沒聽到聲音、麥克風打不開…）左右輕搖一下；一般提示不搖
                .shake(trigger: controller.problemCount, amplitude: 6)
                .animation(.easeInOut(duration: 0.35), value: controller.phase)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        .padding(.bottom, 8)
    }

    @ViewBuilder private var content: some View {
        if controller.phase == .idle, let notice = controller.notice {
            HStack(spacing: 10) {
                Text(notice).font(.system(size: 13, weight: .medium)).foregroundStyle(SuikouPalette.ink)
                if controller.noticeNeedsTrust {
                    Button(MeetingLanguage.ui(zh: "允許直接打字", en: "Allow typing")) { TextInserter.requestTrust() }
                        .buttonStyle(.plain)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(SuikouPalette.clay)
                }
            }
        } else if controller.phase == .listening {
            HStack(spacing: 10) {
                Circle().fill(SuikouPalette.ember).frame(width: 8, height: 8)
                LevelBar(controller: controller).frame(width: 46, height: 4)
                if controller.editTarget == nil, let target = DictationSettings.outputLanguage {
                    Text("→ " + target.uiName).font(.system(size: 12, weight: .semibold)).foregroundStyle(SuikouPalette.clay).fixedSize()
                }
                Text(listeningText)
                    .font(.system(size: 13))
                    .foregroundStyle(controller.text.isEmpty ? SuikouPalette.inkSoft : SuikouPalette.ink)
                    .lineLimit(1)
                    .truncationMode(.head)
                if controller.tapMode {
                    Button(MeetingLanguage.ui(zh: "完成", en: "Done")) { controller.stop() }
                        .buttonStyle(.plain).font(.system(size: 12, weight: .semibold)).foregroundStyle(SuikouPalette.clay)
                    Button(MeetingLanguage.ui(zh: "取消", en: "Cancel")) { controller.cancel() }
                        .buttonStyle(.plain).font(.system(size: 12)).foregroundStyle(SuikouPalette.inkSoft)
                }
            }
        } else {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text(controller.editTarget != nil ? MeetingLanguage.ui(zh: "改寫中…", en: "Rewriting…") : MeetingLanguage.ui(zh: "整理中…", en: "Tidying up…")).font(.system(size: 13)).foregroundStyle(SuikouPalette.inkSoft)
            }
        }
    }

    private var listeningText: String {
        let text = controller.text
        if text.isEmpty {
            return controller.editTarget != nil ? MeetingLanguage.ui(zh: "說要怎麼改選取的字", en: "Say how to change the selection")
                                                : MeetingLanguage.ui(zh: "聆聽中", en: "Listening")
        }
        return text.count > 22 ? "…" + text.suffix(22) : text
    }
}

/// 橫向的細音量條：只在聽的時候更新（音量約每 0.07 秒一次），慢慢跟上。
/// 自己讀 level：音量變了只重算這條，膠囊（含邊框光）不跟著重算
private struct LevelBar: View {
    let controller: DictationController

    var body: some View {
        let level = controller.level
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(SuikouPalette.hairline)
                Capsule().fill(SuikouPalette.sage)
                    .frame(width: max(4, geo.size.width * CGFloat(level)))
                    .animation(.easeOut(duration: 0.18), value: level)
            }
        }
    }
}

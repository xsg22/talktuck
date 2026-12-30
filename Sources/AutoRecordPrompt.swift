import AppKit
import Combine
import CoreGraphics
import SwiftUI

/// 屏幕右上角的自动录制确认提醒（发现会议 / 会议结束）。
///
/// 用无边框、不抢焦点的浮动 `NSPanel` 呈现：会议窗口在前台甚至全屏时也能看到，
/// 点按钮不会把会议窗口切走；和其他 App 共处所有桌面空间（`.canJoinAllSpaces` + `.fullScreenAuxiliary`）。
/// 提醒只由 `AutoRecordService.prompt` 驱动，用户点「开始录音 / 忽略 / 结束录音 / 继续录制」
/// 直接回调服务，状态机统一在 `AutoRecordService` 里维护；提醒停留 10 秒没操作会按默认动作自动确认，
/// 卡片里实时显示倒计时和进度条。
@MainActor
final class AutoRecordPromptController: NSObject {
    private let service: AutoRecordService
    private var panel: NSPanel?
    private var subscriptions = Set<AnyCancellable>()

    init(service: AutoRecordService) {
        self.service = service
        super.init()
        service.$prompt
            .receive(on: RunLoop.main)
            .sink { [weak self] prompt in
                Task { @MainActor in self?.render(prompt) }
            }
            .store(in: &subscriptions)
        render(service.prompt)
    }

    private func render(_ prompt: AutoRecordPrompt?) {
        guard let prompt else {
            panel?.orderOut(nil)
            return
        }
        let panel = ensurePanel()
        let view = AutoRecordPromptView(service: service, prompt: prompt)
        let hosting = NSHostingView(rootView: view)
        let width: CGFloat = 384
        hosting.frame = NSRect(x: 0, y: 0, width: width, height: 120)
        hosting.layoutSubtreeIfNeeded()
        let height = max(hosting.fittingSize.height, 104)
        hosting.frame = NSRect(x: 0, y: 0, width: width, height: height)
        panel.contentView = hosting
        place(panel, size: NSSize(width: width, height: height))
        panel.orderFrontRegardless()
    }

    private func ensurePanel() -> NSPanel {
        if let panel { return panel }
        let panel = AutoRecordPromptPanel(contentRect: NSRect(x: 0, y: 0, width: 384, height: 120),
                                          styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.title = "TalkTuck 自动录制提醒"
        panel.setAccessibilityLabel("TalkTuck 自动录制提醒")
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
        panel.level = .floating
        self.panel = panel
        return panel
    }

    /// 贴近主屏（或鼠标所在屏）可见区域右上角，留 16pt 边距。
    private func place(_ panel: NSPanel, size: NSSize) {
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main ?? NSScreen.screens.first
        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let origin = NSPoint(x: visible.maxX - size.width - 16, y: visible.maxY - size.height - 16)
        panel.setFrame(NSRect(origin: origin, size: size), display: true)
    }
}

private final class AutoRecordPromptPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

/// 提醒卡片本体：图标 + 标题 / 说明 + 倒计时 + 两个动作按钮。
struct AutoRecordPromptView: View {
    @ObservedObject private var appLanguage = AppLanguage.shared
    @ObservedObject var service: AutoRecordService
    let prompt: AutoRecordPrompt

    private var meeting: DetectedMeeting { prompt.meeting }
    private var isStart: Bool { if case .start = prompt { return true }; return false }
    private var tint: Color { isStart ? TalkTuckTheme.accent : TalkTuckTheme.recording }

    private var title: String {
        isStart ? L10n.format("发现「{0}」正在开会", meeting.displayName)
                : L10n.format("「{0}」会议已结束", meeting.displayName)
    }

    private var detail: String {
        isStart ? L10n.text("要现在开始录音吗？") : L10n.text("要结束这次录音吗？")
    }

    private var missingScreenCapturePermission: Bool {
        isStart && !CGPreflightScreenCaptureAccess()
    }

    private var acceptTitle: String { isStart ? L10n.text("开始录音") : L10n.text("结束录音") }
    private var declineTitle: String { isStart ? L10n.text("忽略") : L10n.text("继续录制") }

    private var secondsLeft: Int { service.countdownSeconds }
    private var countdownText: String {
        isStart ? L10n.format("{0} 秒后自动开始录音", String(secondsLeft))
                : L10n.format("{0} 秒后自动结束录音", String(secondsLeft))
    }
    private var progress: Double {
        min(1, max(0, service.promptSecondsLeft / AutoRecordService.promptCountdown))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 12) {
                iconBadge
                VStack(alignment: .leading, spacing: 4) {
                    Text(title)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(TalkTuckTheme.ink)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(detail)
                        .font(.system(size: 12))
                        .foregroundStyle(TalkTuckTheme.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 4)
                Button(action: { service.declinePrompt() }) {
                    Image(systemName: "xmark").font(.system(size: 10, weight: .bold))
                        .frame(width: 22, height: 22)
                        .background(TalkTuckTheme.quiet.opacity(0.9), in: Circle())
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(TalkTuckTheme.muted)
                .accessibilityLabel(L10n.text(isStart ? "忽略本次提醒" : "关闭提醒，继续录制"))
            }
            if missingScreenCapturePermission {
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 11))
                    Text(L10n.text("没有屏幕录制权限，本次录音只录麦克风；到系统设置授权后即可同时录到对方的声音。"))
                        .font(.system(size: 11.5))
                        .fixedSize(horizontal: false, vertical: true)
                }
                .foregroundStyle(TalkTuckTheme.warning)
                .accessibilityIdentifier("auto-record-prompt-screen-permission-warning")
            }
            HStack(spacing: 8) {
                HStack(spacing: 5) {
                    Image(systemName: "timer").font(.system(size: 11, weight: .semibold))
                    Text(countdownText)
                        .font(.system(size: 11.5, weight: .medium))
                        .monospacedDigit()
                        .lineLimit(1)
                }
                .foregroundStyle(tint)
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("auto-record-prompt-countdown")
                Spacer(minLength: 6)
                Button(declineTitle, action: { service.declinePrompt() })
                    .buttonStyle(TalkTuckSecondaryButtonStyle())
                    .accessibilityIdentifier("auto-record-prompt-decline")
                Button(acceptTitle, action: { service.acceptPrompt() })
                    .buttonStyle(TalkTuckPrimaryButtonStyle())
                    .accessibilityIdentifier("auto-record-prompt-accept")
            }
        }
        .padding(16)
        .frame(width: 384, alignment: .leading)
        .background(TalkTuckTheme.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(TalkTuckTheme.border, lineWidth: 1))
        .overlay(alignment: .topLeading) {
            // 顶部一条细色带，区分「开始」与「结束」两种提醒。
            Capsule().fill(tint.opacity(0.85)).frame(width: 4, height: 28).padding(.leading, 1).padding(.top, 18)
        }
        .overlay(alignment: .bottom) {
            // 底部倒计时进度条：随剩余秒数缩短，走完即自动确认。
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(TalkTuckTheme.border.opacity(0.45))
                    Capsule().fill(tint.opacity(0.8)).frame(width: max(0, geo.size.width * progress))
                }
                .animation(.linear(duration: 0.2), value: progress)
            }
            .frame(height: 3)
            .padding(.horizontal, 18)
            .padding(.bottom, 7)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
        .padding(2)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("auto-record-prompt")
    }

    @ViewBuilder
    private var iconBadge: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(tint.opacity(0.12))
            if let icon = meeting.icon {
                Image(nsImage: icon).resizable().interpolation(.high).frame(width: 26, height: 26)
            } else {
                Image(systemName: meeting.symbol)
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(tint)
            }
        }
        .frame(width: 42, height: 42)
    }
}
import AppKit
import Combine
import SwiftUI

/// 录音中断提醒：屏幕右上角不抢焦点的浮动卡片，和自动录制提醒保持同一套视觉与交互。
///
/// 录音被系统打断（休眠、音频设备变化、麦克风停摆、系统声音采集失败）或恢复失败时，
/// 即使用户在 mini 录音条、其他 App 或全屏会议窗口中，也能立刻看到「正在自动恢复 / 恢复失败 / 已自动恢复」
/// 以及「立即重试」「重试并继续」「停止并保存」等动作；恢复成功后短暂展示结果几秒自动收起。
@MainActor
final class RecordingInterruptionPromptController: NSObject {
    private weak var state: AppState?
    private var panel: NSPanel?
    private var subscriptions = Set<AnyCancellable>()

    init(state: AppState) {
        self.state = state
        super.init()
        state.$recordingInterruption
            .combineLatest(state.$recordingRecoveredNotice)
            .receive(on: RunLoop.main)
            .sink { [weak self] interruption, recovered in
                Task { @MainActor in self?.render(interruption: interruption, recovered: recovered) }
            }
            .store(in: &subscriptions)
        render(interruption: state.recordingInterruption, recovered: state.recordingRecoveredNotice)
    }

    private func render(interruption: RecordingInterruptionNotice?, recovered: String?) {
        guard let state else { return }
        let content: AnyView?
        let identifier: String
        if let interruption {
            content = AnyView(RecordingInterruptionPromptView(state: state, notice: interruption))
            identifier = "recording-interruption-prompt"
        } else if let recovered {
            content = AnyView(RecordingRecoveredPromptView(message: recovered))
            identifier = "recording-recovered-prompt"
        } else {
            content = nil
            identifier = ""
        }
        guard let content else {
            panel?.orderOut(nil)
            return
        }
        let panel = ensurePanel()
        let width: CGFloat = 384
        let hosting = NSHostingView(rootView: content)
        hosting.frame = NSRect(x: 0, y: 0, width: width, height: 120)
        hosting.layoutSubtreeIfNeeded()
        let height = max(hosting.fittingSize.height, 104)
        hosting.frame = NSRect(x: 0, y: 0, width: width, height: height)
        panel.contentView = hosting
        panel.setAccessibilityIdentifier(identifier)
        place(panel, size: NSSize(width: width, height: height))
        panel.orderFrontRegardless()
    }

    private func ensurePanel() -> NSPanel {
        if let panel { return panel }
        let panel = RecordingInterruptionPromptPanel(contentRect: NSRect(x: 0, y: 0, width: 384, height: 120),
                                                     styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.title = "TalkTuck 录音中断提醒"
        panel.setAccessibilityLabel("TalkTuck 录音中断提醒")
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

    /// 贴近鼠标所在屏（或主屏）可见区域右上角，留 16pt 边距。
    private func place(_ panel: NSPanel, size: NSSize) {
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main ?? NSScreen.screens.first
        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let origin = NSPoint(x: visible.maxX - size.width - 16, y: visible.maxY - size.height - 16)
        panel.setFrame(NSRect(origin: origin, size: size), display: true)
    }
}

private final class RecordingInterruptionPromptPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

/// 录音中断 / 自动恢复失败时卡片：图标 + 标题 / 说明 + 进度或动作按钮。
struct RecordingInterruptionPromptView: View {
    @ObservedObject private var appLanguage = AppLanguage.shared
    @ObservedObject var state: AppState
    let notice: RecordingInterruptionNotice

    private var tint: Color {
        switch notice.kind {
        case .recovering, .waiting: return TalkTuckTheme.accent
        case .failed: return TalkTuckTheme.warning
        }
    }

    private var symbol: String {
        switch notice.kind {
        case .recovering: return "arrow.triangle.2.circlepath"
        case .waiting: return "moon.zzz.fill"
        case .failed: return "exclamationmark.triangle.fill"
        }
    }

    private var title: String {
        switch notice.kind {
        case .recovering: return L10n.text("录音中断，正在自动恢复")
        case .waiting: return L10n.text("Mac 已休眠，录音已暂停")
        case .failed: return L10n.text("录音中断，未能自动恢复")
        }
    }

    private var statusText: String {
        notice.kind == .waiting ? L10n.text("唤醒后自动继续") : L10n.text("正在自动恢复")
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
                    Text(L10n.text(notice.message))
                        .font(.system(size: 12))
                        .foregroundStyle(TalkTuckTheme.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 4)
                Button(action: { state.dismissRecordingInterruption() }) {
                    Image(systemName: "xmark").font(.system(size: 10, weight: .bold))
                        .frame(width: 22, height: 22)
                        .background(TalkTuckTheme.quiet.opacity(0.9), in: Circle())
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(TalkTuckTheme.muted)
                .accessibilityLabel(L10n.text("关闭提醒"))
                .accessibilityIdentifier("recording-interruption-dismiss")
            }
            HStack(spacing: 8) {
                if notice.kind == .recovering || notice.kind == .waiting {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.small)
                        Text(statusText)
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(tint)
                            .lineLimit(1)
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("recording-interruption-progress")
                    Spacer(minLength: 6)
                    Button(L10n.text("停止并保存")) { state.toggleRecording() }
                        .buttonStyle(TalkTuckSecondaryButtonStyle())
                        .disabled(state.preparing)
                        .accessibilityIdentifier("recording-interruption-stop")
                    Button(L10n.text("立即重试")) { state.retryRecordingRecovery() }
                        .buttonStyle(TalkTuckPrimaryButtonStyle())
                        .disabled(state.preparing || notice.kind == .waiting)
                        .accessibilityIdentifier("recording-interruption-retry")
                } else {
                    Spacer(minLength: 6)
                    Button(L10n.text("停止并保存")) { state.toggleRecording() }
                        .buttonStyle(TalkTuckSecondaryButtonStyle())
                        .disabled(state.preparing)
                        .accessibilityIdentifier("recording-interruption-stop")
                    if state.canRetryMicrophone {
                        Button(L10n.text("重试并继续")) { state.retryRecordingRecovery() }
                            .buttonStyle(TalkTuckPrimaryButtonStyle())
                            .disabled(state.preparing)
                            .accessibilityIdentifier("recording-interruption-retry")
                    } else {
                        Button(L10n.text("查看问题")) { state.showRecordingWindow() }
                            .buttonStyle(TalkTuckPrimaryButtonStyle())
                            .accessibilityIdentifier("recording-interruption-view")
                    }
                }
            }
        }
        .padding(16)
        .frame(width: 384, alignment: .leading)
        .background(TalkTuckTheme.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(TalkTuckTheme.border, lineWidth: 1))
        .overlay(alignment: .topLeading) {
            Capsule().fill(tint.opacity(0.85)).frame(width: 4, height: 28).padding(.leading, 1).padding(.top, 18)
        }
        .padding(2)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("recording-interruption-prompt")
    }

    private var iconBadge: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(tint.opacity(0.12))
            Image(systemName: symbol)
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(tint)
        }
        .frame(width: 42, height: 42)
    }
}

/// 自动恢复成功后的短暂提示卡片：几秒后随 AppState 清除提示自动收起。
struct RecordingRecoveredPromptView: View {
    @ObservedObject private var appLanguage = AppLanguage.shared
    let message: String

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(TalkTuckTheme.positive.opacity(0.12))
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(TalkTuckTheme.positive)
            }
            .frame(width: 42, height: 42)
            VStack(alignment: .leading, spacing: 4) {
                Text(L10n.text("录音已自动恢复"))
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(TalkTuckTheme.ink)
                Text(L10n.text(message))
                    .font(.system(size: 12))
                    .foregroundStyle(TalkTuckTheme.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 4)
        }
        .padding(16)
        .frame(width: 384, alignment: .leading)
        .background(TalkTuckTheme.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(TalkTuckTheme.border, lineWidth: 1))
        .padding(2)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("recording-recovered-prompt")
    }
}

import AppKit
import SwiftUI

/// 仅观察实际主窗口可见性；遮挡/最小化不触碰采集或推理会话。
struct RecordingWindowObserver: NSViewRepresentable {
    let state: AppState
    func makeNSView(context: Context) -> WindowProbe { WindowProbe(state: state) }
    func updateNSView(_ nsView: WindowProbe, context: Context) { }
    final class WindowProbe: NSView {
        weak var state: AppState?
        private var observations: [NSObjectProtocol] = []
        init(state: AppState) { self.state = state; super.init(frame: .zero) }
        required init?(coder: NSCoder) { nil }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            observations.forEach { NotificationCenter.default.removeObserver($0) }; observations = []
            guard let window else { return }
            state?.mainWindow = window
            for name in [NSWindow.didBecomeKeyNotification, NSWindow.didChangeOcclusionStateNotification, NSWindow.didMiniaturizeNotification, NSWindow.didDeminiaturizeNotification, NSWindow.willCloseNotification, NSApplication.didHideNotification, NSApplication.didUnhideNotification] {
                let isApplication = name == NSApplication.didHideNotification || name == NSApplication.didUnhideNotification
                observations.append(NotificationCenter.default.addObserver(forName: name, object: isApplication ? nil : window, queue: .main) { [weak self, weak window] notification in
                    let name = notification.name
                    Task { @MainActor [weak self, weak window] in
                        guard let self, let window, self.state?.mainWindow === window else { return }
                        if name == NSWindow.didBecomeKeyNotification { self.state?.restoreMainPresentation() }
                        if name == NSWindow.willCloseNotification { self.state?.mainWindowVisible = false; self.state?.mainWindow = nil }
                        else { self.refresh() }
                    }
                })
            }
            refresh()
        }
        private func refresh() {
            guard let window else { return }
            let visible = window.isVisible && !window.isMiniaturized && window.occlusionState.contains(.visible) && !NSApp.isHidden
            if state?.mainWindowVisible != visible { state?.mainWindowVisible = visible }
        }
        deinit { observations.forEach { NotificationCenter.default.removeObserver($0) } }
    }
}

/// 菜单栏图标：常驻 TalkTuck 的 tt 声波标；录音 / 暂停时换成带状态标的变体。
/// 找不到模板图资源时退回原来的系统符号，保证功能不缺失。
struct TalkTuckMenuBarLabel: View {
    @ObservedObject var state: AppState
    private var title: String {
        L10n.text(state.recording ? (state.paused ? "录音已暂停" : state.recordingIsMuted ? "静音录制" : "正在录音") : state.locked ? "正在处理录音" : "TalkTuck")
    }
    private var icon: NSImage? {
        if state.recording { return state.paused ? TalkTuckMenuBarIcon.paused : TalkTuckMenuBarIcon.recording }
        return TalkTuckMenuBarIcon.idle
    }
    var body: some View {
        if let icon {
            Image(nsImage: icon).renderingMode(.template)
                .accessibilityLabel(Text(title))
        } else {
            Label(title, systemImage: state.recording ? (state.paused ? "pause.circle" : "record.circle") : "waveform")
        }
    }
}

struct RecordingMenuBarView: View {
    @ObservedObject var state: AppState
    /// 常驻后空闲态也要有准确标题，不能把待机显示成“正在处理转录任务”。
    private var headline: String {
        if state.recording { return L10n.text(state.paused ? "录音已暂停" : "正在录音") }
        if state.preparing { return L10n.text("正在准备或保存录音") }
        if state.recoveryBusy { return L10n.text("正在恢复录音数据") }
        if state.busy { return L10n.text("正在处理转录任务") }
        return L10n.text("已就绪，可开始录音")
    }
    var body: some View {
        Text(headline).font(.headline)
        if state.recording {
            Text(L10n.text(state.deferredTranscriptionReason ?? "实时转录"))
            Text("已录制 \(state.elapsed / 60) 分 \(state.elapsed % 60) 秒")
        }
        if let issue = state.recordingIssue { Text(issue) }
        Divider()
        Button("打开录音窗口") { if state.recording { state.returnToRecording() } else { state.showRecordingWindow() } }
        Button("显示 mini 录音条") { state.showMiniRecorder() }
        if state.canStartNewRecording { Button(L10n.text(state.willDeferTranscription ? "先录音，稍后转录" : "开始录音")) { state.toggleRecording() } }
        if state.recording {
            Button(state.paused ? (state.canRetryMicrophone ? "重试并继续" : "继续录音") : "暂停录音") { state.pauseRecording() }
                .disabled(state.preparing || (state.recordingIssue != nil && !state.canRetryMicrophone))
            Button("停止并保存") { state.toggleRecording() }.disabled(state.preparing)
        } else if state.busy {
            Button("取消转录，保留音频") { state.cancel() }
        }
    }
}

import Carbon
import SwiftUI

/// Carbon registers only this key combination. It does not monitor keystrokes
/// or require Accessibility access. A repeated key press can never stop audio.
@MainActor final class RecordingShortcut: ObservableObject {
    static let shared = RecordingShortcut()
    private static let preference = "TalkTuck.globalRecordShortcut"
    private var key: EventHotKeyRef?
    private var handler: EventHandlerRef?
    private weak var state: AppState?
    @Published private(set) var enabled = false
    @Published private(set) var unavailable = false

    func attach(_ state: AppState) {
        self.state = state
        if UserDefaults.standard.bool(forKey: Self.preference) { setEnabled(true) }
    }

    func setEnabled(_ requested: Bool) {
        unavailable = false
        if !requested {
            if let key { UnregisterEventHotKey(key) }
            key = nil
            enabled = false
        } else if key == nil {
            let target = GetApplicationEventTarget()
            if handler == nil {
                var eventType = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
                let status = InstallEventHandler(target, { _, event, _ in
                    var hotKey = EventHotKeyID()
                    guard let event,
                          GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                            nil, MemoryLayout<EventHotKeyID>.size, nil, &hotKey) == noErr,
                          hotKey.signature == 0x54545243, hotKey.id == 1 else { return OSStatus(eventNotHandledErr) }
                    Task { @MainActor in RecordingShortcut.shared.start() }
                    return noErr
                }, 1, &eventType, nil, &handler)
                guard status == noErr else { unavailable = true; return }
            }
            let id = EventHotKeyID(signature: 0x54545243, id: 1)
            let result = RegisterEventHotKey(UInt32(kVK_ANSI_R), UInt32(controlKey | optionKey | cmdKey), id, target, 0, &key)
            enabled = result == noErr && key != nil
            unavailable = !enabled
        }
        UserDefaults.standard.set(enabled, forKey: Self.preference)
    }

    private func start() {
        guard enabled, let state else { return }
        guard state.canStartNewRecording else {
            if state.recording { state.showMiniRecorder() }
            return
        }
        state.toggleRecording()
        if state.preparing { state.showMiniRecorder() }
        else { state.showRecordingWindow() }
    }
}

struct RecordingShortcutSetting: View {
    @ObservedObject private var shortcut = RecordingShortcut.shared
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            TalkTuckSettingRow(title: L10n.text("全局录音快捷键")) {
                Toggle("⌃⌥⌘R", isOn: Binding(get: { shortcut.enabled }, set: shortcut.setEnabled))
                    .toggleStyle(.switch)
            }
            Text(L10n.text(shortcut.unavailable ? "快捷键不可用，请检查是否被其他应用占用。" : "应用运行时，可在其他窗口开始录音。再次按下只显示录音条。"))
                .font(AppTypography.secondary).foregroundStyle(TalkTuckTheme.muted)
        }
    }
}

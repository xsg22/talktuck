import AppKit
import Combine
import CoreAudio
import Foundation
import OSLog

/// 可被「自动录制」监听的会议 / 通话软件。
///
/// 触发判据不是「App 被打开」，而是「该 App 的进程正在占用麦克风输入」：
/// 打开腾讯会议停在登录页不会触发，只有真正进入会议才开始录。
struct AutoRecordMeetingApp: Identifiable, Hashable {
    let id: String
    let name: String
    let bundleIDs: [String]
    let symbol: String

    /// 已安装时定位到的 App 路径（优先第一个可用 bundle id）。
    var appURL: URL? {
        bundleIDs.lazy.compactMap { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) }.first
    }

    var installed: Bool { appURL != nil }

    /// 已安装时取系统里的真实应用图标；未安装返回 nil，界面退回符号占位。
    var icon: NSImage? {
        guard let appURL else { return nil }
        let image = NSWorkspace.shared.icon(forFile: appURL.path)
        image.size = NSSize(width: 28, height: 28)
        return image
    }

    func matches(bundleID: String) -> Bool {
        bundleIDs.contains { bundleID == $0 || bundleID.hasPrefix($0 + ".") }
    }

    static let catalog: [AutoRecordMeetingApp] = [
        .init(id: "tencent-meeting", name: "腾讯会议", bundleIDs: ["com.tencent.meeting"], symbol: "video"),
        .init(id: "feishu", name: "飞书", bundleIDs: ["com.electron.lark", "com.bytedance.lark"], symbol: "bird"),
        .init(id: "dingtalk", name: "钉钉", bundleIDs: ["com.alibaba.DingTalkMac", "com.alibaba.dingtalk"], symbol: "bubble.left.and.bubble.right"),
        .init(id: "wecom", name: "企业微信", bundleIDs: ["com.tencent.WeWorkMac"], symbol: "building.2"),
        .init(id: "zoom", name: "Zoom", bundleIDs: ["us.zoom.xos"], symbol: "video.circle"),
        .init(id: "teams", name: "Microsoft Teams", bundleIDs: ["com.microsoft.teams2", "com.microsoft.teams"], symbol: "person.3"),
        .init(id: "wechat", name: "微信通话", bundleIDs: ["com.tencent.xinWeChat"], symbol: "phone.bubble"),
        .init(id: "qq", name: "QQ 通话", bundleIDs: ["com.tencent.qq", "com.tencent.mqq"], symbol: "phone"),
    ]

    static func app(forBundleID bundleID: String) -> AutoRecordMeetingApp? {
        catalog.first { $0.matches(bundleID: bundleID) }
    }
}

/// 基于 CoreAudio 进程对象的麦克风占用探测。
///
/// `kAudioProcessPropertyIsRunningInput` 是 macOS 14 起的公开属性，
/// 能直接判断「某个进程是否在用输入设备」，因此可以精确归属到会议 App，
/// 也不会被 TalkTuck 自己正在录音干扰。
enum MicrophoneInputProbe {
    private static let system = AudioObjectID(kAudioObjectSystemObject)

    private static func address(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    }

    private static func processObjects() -> [AudioObjectID] {
        var addr = address(kAudioHardwarePropertyProcessObjectList)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &addr, 0, nil, &size) == noErr, size > 0 else { return [] }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(system, &addr, 0, nil, &size, &ids) == noErr else { return [] }
        return ids.filter { $0 != kAudioObjectUnknown }
    }

    private static func uint32(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> UInt32? {
        var addr = address(selector)
        var size = UInt32(MemoryLayout<UInt32>.size)
        var value: UInt32 = 0
        return AudioObjectGetPropertyData(object, &addr, 0, nil, &size, &value) == noErr ? value : nil
    }

    private static func pid(_ object: AudioObjectID) -> pid_t? {
        var addr = address(kAudioProcessPropertyPID)
        var size = UInt32(MemoryLayout<pid_t>.size)
        var value: pid_t = 0
        return AudioObjectGetPropertyData(object, &addr, 0, nil, &size, &value) == noErr ? value : nil
    }

    /// 进程自己的 bundle id。CoreAudio 直接给字符串，比按 pid 反查 NSRunningApplication 更可靠：
    /// 非 App Store 安装、辅助进程等场景下 NSRunningApplication 可能拿不到 bundle id。
    private static func bundleID(_ object: AudioObjectID) -> String? {
        var addr = address(kAudioProcessPropertyBundleID)
        var size = UInt32(MemoryLayout<CFString?>.size)
        var value: CFString? = nil
        guard AudioObjectGetPropertyData(object, &addr, 0, nil, &size, &value) == noErr else { return nil }
        guard let bundleID = value as String?, !bundleID.isEmpty else { return nil }
        return bundleID
    }

    /// 正在使用麦克风的进程对应的 bundle id 集合。
    static func runningInputBundleIDs() -> Set<String> {
        var result: Set<String> = []
        for object in processObjects() {
            guard uint32(object, kAudioProcessPropertyIsRunningInput) == 1 else { continue }
            if let bundleID = bundleID(object) {
                result.insert(bundleID)
            } else if let pid = pid(object), let app = NSRunningApplication(processIdentifier: pid),
                      let bundleID = app.bundleIdentifier {
                result.insert(bundleID)
            }
        }
        return result
    }

    /// 旧系统（14.0–14.1）没有进程级属性时的兜底：只看默认输入设备是否被任何进程占用。
    static func anyInputInUse() -> Bool {
        guard let device = defaultInputDevice() else { return false }
        var addr = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyDeviceIsRunningSomewhere,
                                              mScope: kAudioObjectPropertyScopeGlobal,
                                              mElement: kAudioObjectPropertyElementMain)
        var size = UInt32(MemoryLayout<UInt32>.size)
        var value: UInt32 = 0
        guard AudioObjectGetPropertyData(device, &addr, 0, nil, &size, &value) == noErr else { return false }
        return value == 1
    }

    private static func defaultInputDevice() -> AudioDeviceID? {
        var addr = address(kAudioHardwarePropertyDefaultInputDevice)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var value = AudioDeviceID(kAudioObjectUnknown)
        guard AudioObjectGetPropertyData(system, &addr, 0, nil, &size, &value) == noErr, value != kAudioObjectUnknown else { return nil }
        return value
    }
}

/// 左侧栏「自动录制」页背后的监听服务。
///
/// 只在总开关打开时启动轮询：会议 App 开始占用麦克风 → 等 `startDelay` 秒仍在使用 → 请求开始录音；
/// 麦克风释放 `stopDelay` 秒 → 请求结束录音。用户手动停止后，本轮不重启，直到麦克风释放。
@MainActor
final class AutoRecordService: ObservableObject {
    private static let log = Logger(subsystem: Bundle.main.bundleIdentifier ?? "com.xsg.talktuck", category: "AutoRecord")
    private enum Key {
        static let enabled = "autoRecord.enabled"
        static let apps = "autoRecord.appIDs"
        static let startDelay = "autoRecord.startDelay"
        static let stopDelay = "autoRecord.stopDelay"
    }

    enum Stage: Equatable {
        case off
        case idle
        case pending(AutoRecordMeetingApp)
        case recording(AutoRecordMeetingApp)
        case blocked(String)
    }

    @Published private(set) var enabled: Bool {
        didSet {
            UserDefaults.standard.set(enabled, forKey: Key.enabled)
            enabled ? startMonitoring() : stopMonitoring(resetStage: true)
        }
    }
    @Published private(set) var enabledAppIDs: Set<String> {
        didSet { UserDefaults.standard.set(Array(enabledAppIDs).sorted(), forKey: Key.apps) }
    }
    @Published var startDelay: Double {
        didSet { UserDefaults.standard.set(startDelay, forKey: Key.startDelay) }
    }
    @Published var stopDelay: Double {
        didSet { UserDefaults.standard.set(stopDelay, forKey: Key.stopDelay) }
    }
    @Published private(set) var stage: Stage = .off
    /// 当前正在占用麦克风的会议 App（用于页面实时状态）。
    @Published private(set) var activeApps: [AutoRecordMeetingApp] = []
    @Published private(set) var lastTrigger: Date?
    @Published private(set) var lastMessage: String?

    /// 由 AppState 注入：开始自动录音是否成功。
    var onStart: ((AutoRecordMeetingApp) -> Bool)?
    /// 由 AppState 注入：结束自动开始的录音。
    var onStop: (() -> Void)?

    private var timer: Timer?
    private var pendingSince: Date?
    private var releasedSince: Date?
    private var suppressUntilRelease = false

    init() {
        let defaults = UserDefaults.standard
        enabled = defaults.bool(forKey: Key.enabled)
        if let ids = defaults.stringArray(forKey: Key.apps) {
            enabledAppIDs = Set(ids)
        } else {
            // 首次默认只勾选腾讯会议，避免一开开关就监听一堆应用。
            enabledAppIDs = ["tencent-meeting"]
        }
        let start = defaults.object(forKey: Key.startDelay) as? Double
        startDelay = start ?? 3
        let stop = defaults.object(forKey: Key.stopDelay) as? Double
        stopDelay = stop ?? 15
        if enabled { startMonitoring() }
    }

    var statusText: String {
        switch stage {
        case .off: return L10n.text("自动录制已关闭")
        case .idle:
            if activeApps.isEmpty { return L10n.text("正在监听：等待会议开始占用麦克风") }
            return L10n.format("检测到 {0}，但未在监听列表里", activeApps.map(\.name).joined(separator: "、"))
        case .pending(let app): return L10n.format("检测到 {0} 在用麦克风，准备开始录音…", app.name)
        case .recording(let app): return L10n.format("自动录制中：{0}", app.name)
        case .blocked(let reason): return reason
        }
    }

    var stageIsRecording: Bool { if case .recording = stage { return true }; return false }
    var stageRecordingApp: AutoRecordMeetingApp? { if case .recording(let app) = stage { return app }; return nil }

    func setEnabled(_ next: Bool) { if enabled != next { enabled = next } }

    /// 让 AppState 把「本次自动录音的实际结果」写回页面。
    func note(_ message: String?) { lastMessage = message }

    func setApp(_ app: AutoRecordMeetingApp, enabled next: Bool) {
        if next { enabledAppIDs.insert(app.id) } else { enabledAppIDs.remove(app.id) }
    }

    func isAppEnabled(_ app: AutoRecordMeetingApp) -> Bool { enabledAppIDs.contains(app.id) }

    // MARK: 轮询

    private func startMonitoring() {
        guard timer == nil else { return }
        stage = .idle
        tick()
        let timer = Timer(timeInterval: 1.2, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
        // .common 模式：菜单弹出或窗口拖动时也要继续跑。
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        Self.log.notice("auto_record monitor started apps=\(self.enabledAppIDs.count, privacy: .public)")
    }

    private func stopMonitoring(resetStage: Bool) {
        timer?.invalidate(); timer = nil
        pendingSince = nil; releasedSince = nil; suppressUntilRelease = false
        if resetStage { stage = .off; activeApps = [] }
    }

    /// 用户手动停止/手动开始录音后调用，避免自动逻辑和手动操作打架。
    func noteManualRecordingChange(isRecording: Bool) {
        if isRecording {
            if case .recording = stage {} else { stage = .idle }
            pendingSince = nil
            suppressUntilRelease = true
        } else if case .recording = stage {
            // 自动录音被用户结束：等麦克风释放后再重新武装。
            stage = .idle; releasedSince = nil; suppressUntilRelease = true
        }
    }

    private func tick() {
        guard enabled else { return }
        let active = detectActiveApps()
        activeApps = active
        let target = active.first { enabledAppIDs.contains($0.id) }

        if case .recording(let recordingApp) = stage {
            if recordingApp.id != target?.id {
                if releasedSince == nil { releasedSince = Date() }
                if let releasedSince, Date().timeIntervalSince(releasedSince) >= stopDelay {
                    Self.log.notice("auto_record stop app=\(recordingApp.id, privacy: .public)")
                    onStop?()
                    stage = .idle
                    suppressUntilRelease = true
                }
            } else {
                releasedSince = nil
            }
            return
        }

        guard let target else {
            pendingSince = nil
            stage = .idle
            suppressUntilRelease = false
            return
        }
        guard !suppressUntilRelease else { stage = .idle; return }
        if pendingSince == nil { pendingSince = Date() }
        guard let pendingSince else { return }
        stage = .pending(target)
        guard Date().timeIntervalSince(pendingSince) >= startDelay else { return }
        self.pendingSince = nil
        if onStart?(target) == true {
            stage = .recording(target)
            lastTrigger = Date()
            releasedSince = nil
            lastMessage = L10n.format("已为 {0} 自动开始录音", target.name)
            Self.log.notice("auto_record start app=\(target.id, privacy: .public)")
        } else {
            // 起不来（忙碌、缺权限）就等这一轮释放，避免反复失败刷日志。
            stage = .blocked(L10n.text("检测到会议麦克风占用，但当前无法开始录音（可能正在其他录音或处理中）"))
            suppressUntilRelease = true
        }
    }

    private func detectActiveApps() -> [AutoRecordMeetingApp] {
        let bundleIDs = MicrophoneInputProbe.runningInputBundleIDs()
        var apps: [AutoRecordMeetingApp] = []
        for bundleID in bundleIDs {
            guard let app = AutoRecordMeetingApp.app(forBundleID: bundleID), !apps.contains(app) else { continue }
            apps.append(app)
        }
        if apps.isEmpty, MicrophoneInputProbe.anyInputInUse(), !MicrophoneInputProbe.supportsProcessAttribution {
            // 旧系统兜底：无法归属进程，只看「有输入占用 + 监听中的 App 正在运行」。
            let running = AutoRecordMeetingApp.catalog.filter { app in
                enabledAppIDs.contains(app.id) && app.bundleIDs.contains { NSRunningApplication.runningApplications(withBundleIdentifier: $0).isEmpty == false }
            }
            apps = running
        }
        return apps
    }
}

extension MicrophoneInputProbe {
    /// macOS 14.2 起进程对象才稳定提供 `IsRunningInput`；更早版本退回设备级判断。
    static var supportsProcessAttribution: Bool {
        if #available(macOS 14.2, *) { return true } else { return false }
    }
}

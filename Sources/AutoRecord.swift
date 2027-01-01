import AppKit
import Combine
import CoreAudio
import CoreGraphics
import Foundation
import OSLog

/// 可被「自动录制」监听的会议 / 通话软件（桌面版 + 网页版共用一份清单）。
///
/// 桌面版触发判据不是「App 被打开」，而是「该 App 的进程正在占用麦克风输入」：
/// 打开腾讯会议停在登录页不会触发，只有真正进入会议才会提醒。
/// 网页版的判据是「浏览器进程正在占用麦克风 + 浏览器窗口标题命中 `webKeywords`」。
struct AutoRecordMeetingApp: Identifiable, Hashable {
    let id: String
    let name: String
    let bundleIDs: [String]
    let symbol: String
    /// 网页版会议时，浏览器窗口标题里会出现的特征词（中英文界面都要覆盖）。
    let webKeywords: [String]
    /// 有些 App 光占麦克风并不代表在通话：微信的「语音输入 / 按住说话」只开输入，
    /// 并不会打开音频输出；真正的语音 / 视频通话会同时占用输入和输出。
    /// 对这类 App 必须要求同一个进程的输出也活跃，避免把发语音消息误判成通话。
    let requiresAudioOutput: Bool

    init(id: String, name: String, bundleIDs: [String], symbol: String, webKeywords: [String] = [], requiresAudioOutput: Bool = false) {
        self.id = id
        self.name = name
        self.bundleIDs = bundleIDs
        self.symbol = symbol
        self.webKeywords = webKeywords
        self.requiresAudioOutput = requiresAudioOutput
    }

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
        .init(id: "tencent-meeting", name: "腾讯会议", bundleIDs: ["com.tencent.meeting"], symbol: "video",
              webKeywords: ["腾讯会议", "Tencent Meeting", "VooV Meeting"]),
        .init(id: "feishu", name: "飞书", bundleIDs: ["com.electron.lark", "com.bytedance.lark"], symbol: "bird",
              webKeywords: ["飞书视频会议", "飞书会议", "Feishu video meeting", "Feishu Meeting", "Lark Meeting"]),
        .init(id: "dingtalk", name: "钉钉", bundleIDs: ["com.alibaba.DingTalkMac", "com.alibaba.dingtalk"], symbol: "bubble.left.and.bubble.right",
              webKeywords: ["钉钉会议", "DingTalk Meeting"]),
        .init(id: "wecom", name: "企业微信", bundleIDs: ["com.tencent.WeWorkMac"], symbol: "building.2"),
        .init(id: "zoom", name: "Zoom", bundleIDs: ["us.zoom.xos"], symbol: "video.circle",
              webKeywords: ["Zoom Meeting", "Zoom 会议", "Zoom Web Client", "Zoom Webinar", "Zoom 网络研讨会"]),
        .init(id: "teams", name: "Microsoft Teams", bundleIDs: ["com.microsoft.teams2", "com.microsoft.teams"], symbol: "person.3",
              webKeywords: ["Microsoft Teams", "Teams 会议", "Teams Meeting"]),
        .init(id: "wechat", name: "微信通话", bundleIDs: ["com.tencent.xinWeChat"], symbol: "phone.bubble", requiresAudioOutput: true),
        .init(id: "qq", name: "QQ 通话", bundleIDs: ["com.tencent.qq", "com.tencent.mqq"], symbol: "phone"),
    ]

    static func app(forBundleID bundleID: String) -> AutoRecordMeetingApp? {
        catalog.first { $0.matches(bundleID: bundleID) }
    }

    /// 把「正在占用麦克风的进程」映射成会议 App。
    /// 微信这类需要同时有音频输出才算通话的 App，会在只有语音输入 / 语音消息录音时被排除。
    static func activeApps(from processes: [MicrophoneInputProbe.InputProcess]) -> [AutoRecordMeetingApp] {
        var apps: [AutoRecordMeetingApp] = []
        for process in processes {
            guard let app = app(forBundleID: process.bundleID), !apps.contains(app) else { continue }
            guard !app.requiresAudioOutput || process.isOutputRunning else { continue }
            apps.append(app)
        }
        return apps
    }
}

/// 网页版会议所在的浏览器。
///
/// `bundleIDs` 是「实际占用麦克风的进程」的 bundle id（前缀匹配，因此 Chrome / 豆包浏览器的
/// `.helper` 子进程也能命中）；`windowBundleIDs` 是窗口归属的主 App，用来按 pid 找窗口标题。
/// Safari 的麦克风采集发生在 WebKit 的 GPU 进程（`com.apple.WebKit.GPU`），窗口仍在 Safari 主进程。
struct AutoRecordBrowser: Identifiable, Hashable {
    let id: String
    let name: String
    let bundleIDs: [String]
    let windowBundleIDs: [String]
    let symbol: String

    var appURL: URL? {
        windowBundleIDs.lazy.compactMap { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) }.first
    }

    var installed: Bool { appURL != nil }

    var icon: NSImage? {
        guard let appURL else { return nil }
        let image = NSWorkspace.shared.icon(forFile: appURL.path)
        image.size = NSSize(width: 28, height: 28)
        return image
    }

    func matches(bundleID: String) -> Bool {
        bundleIDs.contains { bundleID == $0 || bundleID.hasPrefix($0 + ".") }
    }

    static let catalog: [AutoRecordBrowser] = [
        .init(id: "chrome", name: "Google Chrome", bundleIDs: ["com.google.Chrome"], windowBundleIDs: ["com.google.Chrome"], symbol: "globe"),
        .init(id: "safari", name: "Safari", bundleIDs: ["com.apple.Safari", "com.apple.WebKit.GPU"], windowBundleIDs: ["com.apple.Safari"], symbol: "safari"),
        .init(id: "edge", name: "Microsoft Edge", bundleIDs: ["com.microsoft.edgemac"], windowBundleIDs: ["com.microsoft.edgemac"], symbol: "globe"),
        .init(id: "doubao-browser", name: "豆包浏览器", bundleIDs: ["com.bot.pc.doubao.browser"], windowBundleIDs: ["com.bot.pc.doubao.browser"], symbol: "globe"),
    ]
}

/// 一次被识别到的会议：可能是桌面版 App，也可能是浏览器里的网页版。
struct DetectedMeeting: Equatable, Identifiable {
    enum Source: Equatable {
        case app
        case web(AutoRecordBrowser)
    }

    let app: AutoRecordMeetingApp
    let source: Source

    var id: String {
        switch source {
        case .app: return app.id + "@app"
        case .web(let browser): return app.id + "@web:" + browser.id
        }
    }

    var isWeb: Bool {
        if case .web = source { return true }
        return false
    }

    var browser: AutoRecordBrowser? {
        if case .web(let browser) = source { return browser }
        return nil
    }

    var displayName: String {
        switch source {
        case .app: return app.name
        case .web: return L10n.format("{0}（网页版）", app.name)
        }
    }

    var icon: NSImage? {
        switch source {
        case .app: return app.icon
        case .web(let browser): return browser.icon ?? app.icon
        }
    }

    var symbol: String {
        switch source {
        case .app: return app.symbol
        case .web(let browser): return browser.symbol
        }
    }
}

/// 屏幕右上角提醒的两种询问。
enum AutoRecordPrompt: Equatable, Identifiable {
    /// 发现会议开始：要不要开始录音？
    case start(DetectedMeeting)
    /// 会议已结束：要不要结束这次录音？
    case stop(DetectedMeeting)

    var id: String {
        switch self {
        case .start(let meeting): return "start:" + meeting.id
        case .stop(let meeting): return "stop:" + meeting.id
        }
    }

    var meeting: DetectedMeeting {
        switch self {
        case .start(let meeting), .stop(let meeting): return meeting
        }
    }
}

/// 读取浏览器窗口标题，供网页版会议识别使用。
///
/// 只读系统窗口列表（`CGWindowListCopyWindowInfo`），和录系统音频用的屏幕录制权限是同一份授权，
/// 不需要额外权限。只能看到当前空间里「在屏幕上」的窗口，最小化或藏在其他空间的窗口拿不到。
enum BrowserWindowProbe {
    static func visibleTitles(for browser: AutoRecordBrowser) -> [String] {
        let pids = Set(browser.windowBundleIDs.flatMap { bundleID in
            NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).map(\.processIdentifier)
        })
        guard !pids.isEmpty,
              let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else { return [] }
        var titles: [String] = []
        for window in list {
            guard (window[kCGWindowLayer as String] as? Int) == 0,
                  let ownerPID = window[kCGWindowOwnerPID as String] as? pid_t, pids.contains(ownerPID),
                  let bounds = window[kCGWindowBounds as String] as? [String: Any],
                  ((bounds["Width"] as? NSNumber)?.doubleValue ?? 0) >= 240,
                  ((bounds["Height"] as? NSNumber)?.doubleValue ?? 0) >= 160,
                  let title = window[kCGWindowName as String] as? String, !title.isEmpty else { continue }
            titles.append(title)
        }
        return titles
    }
}

/// 基于 CoreAudio 进程对象的麦克风占用探测。
///
/// `kAudioProcessPropertyIsRunningInput` 是 macOS 14 起的公开属性，
/// 能直接判断「某个进程是否在用输入设备」，因此可以精确归属到会议 App，
/// 也不会被 TalkTuck 自己正在录音干扰。浏览器里开会时归属到浏览器主进程 / helper（如
/// `com.google.Chrome.helper`、`com.bot.pc.doubao.browser`、`com.apple.WebKit.GPU`）。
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
        let buffer = UnsafeMutablePointer<CFString?>.allocate(capacity: 1)
        defer { buffer.deinitialize(count: 1); buffer.deallocate() }
        buffer.initialize(to: nil)
        guard AudioObjectGetPropertyData(object, &addr, 0, nil, &size, buffer) == noErr else { return nil }
        guard let bundleID = buffer.pointee as String?, !bundleID.isEmpty else { return nil }
        return bundleID
    }

    struct InputProcess {
        let bundleID: String
        /// 同一进程是否同时有活跃的音频输出流（例如微信通话会同时用输入和输出）。
        let isOutputRunning: Bool
    }

    /// 正在使用麦克风的进程及其音频输出状态。
    static func activeInputProcesses() -> [InputProcess] {
        var result: [InputProcess] = []
        for object in processObjects() {
            guard uint32(object, kAudioProcessPropertyIsRunningInput) == 1 else { continue }
            let outputRunning = uint32(object, kAudioProcessPropertyIsRunningOutput) == 1
            if let bundleID = bundleID(object) {
                result.append(InputProcess(bundleID: bundleID, isOutputRunning: outputRunning))
            } else if let pid = pid(object), let app = NSRunningApplication(processIdentifier: pid),
                      let bundleID = app.bundleIdentifier {
                result.append(InputProcess(bundleID: bundleID, isOutputRunning: outputRunning))
            }
        }
        return result
    }

    /// 正在使用麦克风的进程对应的 bundle id 集合。
    static func runningInputBundleIDs() -> Set<String> {
        Set(activeInputProcesses().map(\.bundleID))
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
/// 只在总开关打开时启动轮询。识别到会议（桌面 App 或网页版）持续占用麦克风 `startDelay` 秒后，
/// **不会直接开始录音**，而是发出一个 `prompt = .start(...)`，由右上角的提醒卡片让用户点
/// 「开始录音」或「忽略」；会议结束、麦克风释放 `stopDelay` 秒后同样发出 `prompt = .stop(...)`，
/// 由用户决定「结束录音」还是「继续录制」。提醒会倒计时 `promptCountdown` 秒（默认 5 秒），
/// 期间没有任何操作就按默认动作自动确认：开始提醒 → 自动开始录音，结束提醒 → 自动结束录音。
@MainActor
final class AutoRecordService: ObservableObject {
    private static let log = Logger(subsystem: Bundle.main.bundleIdentifier ?? "com.xsg.talktuck", category: "AutoRecord")
    private enum Key {
        static let enabled = "autoRecord.enabled"
        static let apps = "autoRecord.appIDs"
        static let browsers = "autoRecord.browserIDs"
        static let startDelay = "autoRecord.startDelay"
        static let stopDelay = "autoRecord.stopDelay"
        static let promptCountdown = "autoRecord.promptCountdown"
    }

    /// 延迟结束的可选档位：和延迟开始一致（立即 / 3 / 5 / 10 秒）。
    static let stopDelayOptions: [Double] = [0, 3, 5, 10]
    /// 默认延迟结束秒数：和延迟开始默认值一致。
    static let defaultStopDelay: Double = 3
    /// 提醒停留的可选档位与默认值（秒）。
    static let promptCountdownOptions: [TimeInterval] = [3, 5, 10]
    static let defaultPromptCountdown: TimeInterval = 5

    enum Stage: Equatable {
        case off
        case idle
        /// 会议已在用麦克风，正在等 `startDelay` 再弹提醒。
        case pending(DetectedMeeting)
        /// 已弹出「是否开始录音」提醒，等待用户回应。
        case prompting(DetectedMeeting)
        case recording(DetectedMeeting)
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
    @Published private(set) var enabledBrowserIDs: Set<String> {
        didSet { UserDefaults.standard.set(Array(enabledBrowserIDs).sorted(), forKey: Key.browsers) }
    }
    @Published var startDelay: Double {
        didSet { UserDefaults.standard.set(startDelay, forKey: Key.startDelay) }
    }
    @Published var stopDelay: Double {
        didSet { UserDefaults.standard.set(stopDelay, forKey: Key.stopDelay) }
    }
    /// 提醒停留的倒计时秒数：期间不操作就按默认动作自动确认。
    @Published var promptCountdown: TimeInterval {
        didSet { UserDefaults.standard.set(promptCountdown, forKey: Key.promptCountdown) }
    }

    @Published private(set) var stage: Stage = .off
    /// 正在屏幕右上角显示的询问（开始 / 结束）。由 `AutoRecordPromptController` 呈现。
    @Published private(set) var prompt: AutoRecordPrompt?
    /// 当前提醒剩余的倒计时秒数（仅 `prompt != nil` 时有意义），用于浮窗与页面状态实时显示。
    @Published private(set) var promptSecondsLeft: Double = 0
    /// 当前正在占用麦克风的会议 App（用于页面实时状态）。
    @Published private(set) var activeApps: [AutoRecordMeetingApp] = []
    /// 当前正在占用麦克风的浏览器（用于页面实时状态）。
    @Published private(set) var activeBrowserIDs: Set<String> = []
    @Published private(set) var lastTrigger: Date?
    @Published private(set) var lastMessage: String?

    /// 由 AppState 注入：用户在提醒里确认「开始录音」后，真正开始录音是否成功。
    var onStart: ((DetectedMeeting) -> Bool)?
    /// 由 AppState 注入：用户在提醒里确认「结束录音」后，结束由自动录制开始的那段录音。
    var onStop: (() -> Void)?

    private var timer: Timer?
    private var pendingSince: Date?
    private var releasedSince: Date?
    private var suppressUntilRelease = false
    /// 会议结束后用户选了「继续录制」：保持录音，不再重复询问，直到会议重新占用或手动结束。
    private var keepRecordingAfterEnd = false
    /// 当前提醒的自动确认截止时间与倒计时刷新定时器。
    private var promptDeadline: Date?
    private var promptCountdownTimer: Timer?
    private var autoAcceptingPrompt = false

    init() {
        let defaults = UserDefaults.standard
        enabled = defaults.bool(forKey: Key.enabled)
        if let ids = defaults.stringArray(forKey: Key.apps) {
            enabledAppIDs = Set(ids)
        } else {
            // 首次默认只勾选腾讯会议，避免一开开关就监听一堆应用。
            enabledAppIDs = ["tencent-meeting"]
        }
        if let ids = defaults.stringArray(forKey: Key.browsers) {
            enabledBrowserIDs = Set(ids)
        } else {
            // 首次默认勾选本机已安装的浏览器。
            enabledBrowserIDs = Set(AutoRecordBrowser.catalog.filter(\.installed).map(\.id))
        }
        let start = defaults.object(forKey: Key.startDelay) as? Double
        startDelay = start ?? 3
        let stop = defaults.object(forKey: Key.stopDelay) as? Double
        let resolvedStop = Self.normalizedStopDelay(stop)
        stopDelay = resolvedStop
        if let stop, stop != resolvedStop {
            // 旧版本的 15 / 30 / 60 秒档位已下线：归到新档位并写回，避免分段控件无选中项。
            defaults.set(resolvedStop, forKey: Key.stopDelay)
        }
        let savedPromptCountdown = defaults.object(forKey: Key.promptCountdown) as? Double
        promptCountdown = savedPromptCountdown.flatMap { Self.promptCountdownOptions.contains($0) ? $0 : nil } ?? Self.defaultPromptCountdown
        if enabled { startMonitoring() }
    }

    /// 把历史保存的延迟结束秒数归到新档位（立即 / 3 / 5 / 10 秒）：
    /// 旧版本默认值 15 秒从未改过，归到新默认 3 秒；主动选过的 30 / 60 秒等大延时归到 10 秒。
    static func normalizedStopDelay(_ value: Double?) -> Double {
        guard let value else { return defaultStopDelay }
        if stopDelayOptions.contains(value) { return value }
        if value == 15 { return defaultStopDelay }
        if value > 10 { return 10 }
        if value >= 5 { return 5 }
        if value >= 3 { return 3 }
        return 0
    }

    var statusText: String {
        switch stage {
        case .off: return L10n.text("自动录制已关闭")
        case .idle:
            if activeApps.isEmpty { return L10n.text("正在监听：等待会议开始占用麦克风") }
            return L10n.format("检测到 {0}，但未在监听列表里", activeApps.map(\.name).joined(separator: "、"))
        case .pending(let meeting): return L10n.format("检测到 {0}，稍后提醒你…", meeting.displayName)
        case .prompting(let meeting):
            return L10n.format("发现 {0}，{1} 秒后自动开始录音", meeting.displayName, String(countdownSeconds))
        case .recording(let meeting):
            if case .stop = prompt {
                return L10n.format("会议已结束，{0} 秒后自动结束录音", String(countdownSeconds))
            }
            return L10n.format("正在录音：{0}", meeting.displayName)
        case .blocked(let reason): return reason
        }
    }

    var stageIsRecording: Bool { if case .recording = stage { return true }; return false }
    var stageRecordingMeeting: DetectedMeeting? { if case .recording(let meeting) = stage { return meeting }; return nil }
    /// 倒计时取整显示（向上取整，10 → 1 秒，避免提前显示 0）。
    var countdownSeconds: Int { max(0, Int(ceil(promptSecondsLeft))) }

    func setEnabled(_ next: Bool) { if enabled != next { enabled = next } }

    /// 让 AppState 把「本次自动录音的实际结果」写回页面。
    func note(_ message: String?) { lastMessage = message }

    func setApp(_ app: AutoRecordMeetingApp, enabled next: Bool) {
        if next { enabledAppIDs.insert(app.id) } else { enabledAppIDs.remove(app.id) }
    }

    func isAppEnabled(_ app: AutoRecordMeetingApp) -> Bool { enabledAppIDs.contains(app.id) }

    func setBrowser(_ browser: AutoRecordBrowser, enabled next: Bool) {
        if next { enabledBrowserIDs.insert(browser.id) } else { enabledBrowserIDs.remove(browser.id) }
    }

    func isBrowserEnabled(_ browser: AutoRecordBrowser) -> Bool { enabledBrowserIDs.contains(browser.id) }

    // MARK: 提醒回应

    /// 弹出提醒并按设置的停留时长倒计时；倒计时结束仍没动作就自动确认默认动作。
    private func showPrompt(_ next: AutoRecordPrompt) {
        prompt = next
        promptDeadline = Date().addingTimeInterval(promptCountdown)
        promptSecondsLeft = promptCountdown
        startPromptCountdown()
    }

    /// 收起提醒并停掉倒计时（用户点了按钮、会议状态变化或关闭自动录制）。
    private func clearPrompt() {
        promptCountdownTimer?.invalidate(); promptCountdownTimer = nil
        promptDeadline = nil
        promptSecondsLeft = 0
        if prompt != nil { prompt = nil }
    }

    private func startPromptCountdown() {
        promptCountdownTimer?.invalidate()
        let timer = Timer(timeInterval: 0.2, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.countdownTick() }
        }
        RunLoop.main.add(timer, forMode: .common)
        promptCountdownTimer = timer
    }

    private func countdownTick() {
        guard prompt != nil, let deadline = promptDeadline else {
            promptCountdownTimer?.invalidate(); promptCountdownTimer = nil
            return
        }
        let left = deadline.timeIntervalSinceNow
        promptSecondsLeft = max(0, left)
        guard left <= 0 else { return }
        // 倒计时结束：按默认动作自动确认（开始提醒 → 开始录音；结束提醒 → 结束录音）。
        promptCountdownTimer?.invalidate(); promptCountdownTimer = nil
        autoAcceptingPrompt = true
        acceptPrompt()
        autoAcceptingPrompt = false
    }

    /// 用户在右上角提醒里点了「开始录音」/「结束录音」，或倒计时结束自动确认。
    func acceptPrompt() {
        guard let prompt else { return }
        let wasAutomatic = autoAcceptingPrompt
        clearPrompt()
        switch prompt {
        case .start(let meeting):
            guard enabled, currentTarget()?.id == meeting.id else {
                stage = .idle; pendingSince = nil; return
            }
            if onStart?(meeting) == true {
                stage = .recording(meeting)
                lastTrigger = Date()
                releasedSince = nil
                keepRecordingAfterEnd = false
                lastMessage = wasAutomatic
                    ? L10n.format("{0} 秒未操作，已自动为 {1} 开始录音", String(Int(promptCountdown)), meeting.displayName)
                    : L10n.format("已为 {0} 开始录音", meeting.displayName)
                Self.log.notice("auto_record start confirmed app=\(meeting.app.id, privacy: .public) web=\(meeting.isWeb, privacy: .public) auto=\(wasAutomatic, privacy: .public)")
            } else {
                // 起不来（忙碌、缺权限）就等这一轮释放，避免反复失败刷提醒。
                stage = .blocked(L10n.text("检测到会议麦克风占用，但当前无法开始录音（可能正在其他录音或处理中）"))
                suppressUntilRelease = true
            }
        case .stop(let meeting):
            stage = .idle
            pendingSince = nil
            releasedSince = nil
            suppressUntilRelease = true
            keepRecordingAfterEnd = false
            onStop?()
            lastMessage = wasAutomatic
                ? L10n.format("{0} 秒未操作，已自动结束 {1} 的录音", String(Int(promptCountdown)), meeting.displayName)
                : L10n.format("已结束 {0} 的录音", meeting.displayName)
            Self.log.notice("auto_record stop confirmed app=\(meeting.app.id, privacy: .public) auto=\(wasAutomatic, privacy: .public)")
        }
    }

    /// 用户在右上角提醒里点了「忽略」/「继续录制」，或者关掉了提醒。
    func declinePrompt() {
        guard let prompt else { return }
        clearPrompt()
        switch prompt {
        case .start(let meeting):
            stage = .idle
            pendingSince = nil
            suppressUntilRelease = true
            lastMessage = L10n.format("已忽略本次 {0} 会议", meeting.displayName)
        case .stop(let meeting):
            // 继续录制：保持录音，本轮不再反复询问。
            keepRecordingAfterEnd = true
            lastMessage = L10n.format("会议已结束，继续录制 {0}", meeting.displayName)
        }
    }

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
        Self.log.notice("auto_record monitor started apps=\(self.enabledAppIDs.count, privacy: .public) browsers=\(self.enabledBrowserIDs.count, privacy: .public)")
    }

    private func stopMonitoring(resetStage: Bool) {
        timer?.invalidate(); timer = nil
        pendingSince = nil; releasedSince = nil; suppressUntilRelease = false; keepRecordingAfterEnd = false
        clearPrompt()
        if resetStage { stage = .off; activeApps = []; activeBrowserIDs = [] }
    }

    /// 用户手动停止/手动开始录音后调用，避免自动逻辑和手动操作打架。
    func noteManualRecordingChange(isRecording: Bool) {
        if isRecording {
            if case .recording = stage {} else { stage = .idle }
            pendingSince = nil
            clearPrompt()
            suppressUntilRelease = true
            keepRecordingAfterEnd = false
        } else if case .recording = stage {
            // 自动录音被用户结束：等麦克风释放后再重新武装。
            stage = .idle; releasedSince = nil; suppressUntilRelease = true; keepRecordingAfterEnd = false; clearPrompt()
        }
    }

    /// 录音在自动录制之外被结束（手动停止、开始失败、外部打断）时同步回来，
    /// 避免会议已经断开后还弹「是否结束录音」。
    func noteRecordingEnded() {
        if case .recording = stage {
            stage = .idle; releasedSince = nil; clearPrompt(); suppressUntilRelease = true; keepRecordingAfterEnd = false
        } else if case .prompting = stage {
            stage = .idle; pendingSince = nil; clearPrompt(); suppressUntilRelease = true
        }
    }

    /// 仅用于预览 / 自动化验收：直接把界面置于某个提醒状态（同样带倒计时自动确认）。
    func previewSetPrompt(_ next: AutoRecordPrompt?) {
        if let next { showPrompt(next) } else { clearPrompt() }
        switch next {
        case .start(let meeting):
            stage = .prompting(meeting)
            lastTrigger = Date()
        case .stop(let meeting):
            stage = .recording(meeting)
        case nil:
            if case .prompting = stage { stage = .idle }
            if case .recording = stage { stage = .idle }
        }
    }

    /// 仅用于预览 / 宣传截图：把提醒倒计时定格在给定秒数（不再自动走完），方便导出完整分辨率画面。
    func previewFreezePromptCountdown(_ seconds: Double) {
        promptCountdownTimer?.invalidate(); promptCountdownTimer = nil
        promptDeadline = Date().addingTimeInterval(seconds)
        promptSecondsLeft = seconds
    }

    private func tick() {
        guard enabled else { return }
        let active = detectActiveApps()
        activeApps = active
        let browsersInUse = detectActiveBrowsers()
        activeBrowserIDs = browsersInUse
        let meetings = detectActiveMeetings(apps: active, browsersInUse: browsersInUse)
        let target = meetings.first { enabledAppIDs.contains($0.app.id) }

        if case .recording(let recording) = stage {
            if recording.id == target?.id {
                releasedSince = nil
                keepRecordingAfterEnd = false
                if case .stop = prompt { clearPrompt() }
            } else if keepRecordingAfterEnd {
                // 用户已选「继续录制」：保持录音，直到会议重新占用或用户手动结束。
            } else {
                if releasedSince == nil { releasedSince = Date() }
                if let releasedSince, Date().timeIntervalSince(releasedSince) >= stopDelay {
                    if prompt != .stop(recording) {
                        showPrompt(.stop(recording))
                        Self.log.notice("auto_record stop prompt app=\(recording.app.id, privacy: .public) web=\(recording.isWeb, privacy: .public)")
                    }
                }
            }
            return
        }

        if case .prompting(let asking) = stage {
            // 提醒还挂着：会议仍在就保持；会议先结束了就撤回提醒。
            if target?.id != asking.id {
                if case .start = prompt { clearPrompt() }
                stage = .idle
                pendingSince = nil
                if target == nil { suppressUntilRelease = false }
            }
            return
        }

        guard let target else {
            pendingSince = nil
            stage = .idle
            suppressUntilRelease = false
            keepRecordingAfterEnd = false
            return
        }
        guard !suppressUntilRelease else { stage = .idle; return }
        if pendingSince == nil { pendingSince = Date() }
        guard let pendingSince else { return }
        stage = .pending(target)
        guard Date().timeIntervalSince(pendingSince) >= startDelay else { return }
        self.pendingSince = nil
        stage = .prompting(target)
        showPrompt(.start(target))
        Self.log.notice("auto_record start prompt app=\(target.app.id, privacy: .public) web=\(target.isWeb, privacy: .public)")
    }

    /// 当前仍在占用麦克风、且在监听清单里的第一个会议（用于回应提醒前复核）。
    private func currentTarget() -> DetectedMeeting? {
        let apps = detectActiveApps()
        activeApps = apps
        let browsersInUse = detectActiveBrowsers()
        activeBrowserIDs = browsersInUse
        return detectActiveMeetings(apps: apps, browsersInUse: browsersInUse).first { enabledAppIDs.contains($0.app.id) }
    }

    private func detectActiveApps() -> [AutoRecordMeetingApp] {
        var apps = AutoRecordMeetingApp.activeApps(from: MicrophoneInputProbe.activeInputProcesses())
        if apps.isEmpty, MicrophoneInputProbe.anyInputInUse(), !MicrophoneInputProbe.supportsProcessAttribution {
            // 旧系统兜底：无法归属进程，只看「有输入占用 + 监听中的 App 正在运行」。
            // 无法区分微信语音输入和通话，这类 App 不在旧系统上做自动识别，避免误报。
            let running = AutoRecordMeetingApp.catalog.filter { app in
                !app.requiresAudioOutput && enabledAppIDs.contains(app.id) && app.bundleIDs.contains { NSRunningApplication.runningApplications(withBundleIdentifier: $0).isEmpty == false }
            }
            apps = running
        }
        return apps
    }

    /// 正在占用麦克风的浏览器（不看是否勾选，用于页面上的「正在用麦克风」标记）。
    private func detectActiveBrowsers() -> Set<String> {
        let bundleIDs = MicrophoneInputProbe.runningInputBundleIDs()
        guard !bundleIDs.isEmpty else { return [] }
        var result: Set<String> = []
        for browser in AutoRecordBrowser.catalog where bundleIDs.contains(where: { browser.matches(bundleID: $0) }) {
            result.insert(browser.id)
        }
        return result
    }

    private func detectActiveMeetings(apps: [AutoRecordMeetingApp], browsersInUse: Set<String>) -> [DetectedMeeting] {
        var meetings = apps.map { DetectedMeeting(app: $0, source: .app) }
        guard MicrophoneInputProbe.supportsProcessAttribution else { return meetings }
        for browser in AutoRecordBrowser.catalog where enabledBrowserIDs.contains(browser.id) && browsersInUse.contains(browser.id) {
            let titles = BrowserWindowProbe.visibleTitles(for: browser)
            guard !titles.isEmpty else { continue }
            for app in AutoRecordMeetingApp.catalog where !app.webKeywords.isEmpty {
                // 桌面版已经识别到同一个会议时，不重复报网页版。
                guard !meetings.contains(where: { $0.app.id == app.id && !$0.isWeb }) else { continue }
                let hit = titles.contains { title in app.webKeywords.contains { title.localizedCaseInsensitiveContains($0) } }
                if hit { meetings.append(DetectedMeeting(app: app, source: .web(browser))) }
            }
        }
        return meetings
    }
}

extension MicrophoneInputProbe {
    /// macOS 14.2 起进程对象才稳定提供 `IsRunningInput`；更早版本退回设备级判断。
    static var supportsProcessAttribution: Bool {
        if #available(macOS 14.2, *) { return true } else { return false }
    }
}
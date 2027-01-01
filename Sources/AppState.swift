import AppKit
import Combine
import AVFoundation
import CoreGraphics
import SwiftUI
import UniformTypeIdentifiers
import OSLog

typealias Transcript = MeetingRecord

enum PersonalDestination: String, CaseIterable, Identifiable {
    case dingtalk = "钉钉文档", feishu = "飞书文档", wecom = "企业微信文档", notion = "Notion"
    var id: String { rawValue }
}

/// 连接器「导出」页的分节：飞书文档与飞书妙记分开配置，妙记不参与文字同步。
enum ConnectorExportSection: String, CaseIterable, Identifiable {
    case dingtalkDocs, feishuDocs, feishuMinutes, wecomDocs, notion
    var id: String { rawValue }
    var title: String {
        switch self {
        case .dingtalkDocs: return L10n.text("钉钉文档")
        case .feishuDocs: return L10n.text("飞书文档")
        case .feishuMinutes: return L10n.text("飞书妙记")
        case .wecomDocs: return L10n.text("企业微信文档")
        case .notion: return L10n.text("Notion")
        }
    }
    var syncDestination: PersonalDestination? {
        switch self {
        case .dingtalkDocs: return .dingtalk
        case .feishuDocs: return .feishu
        case .wecomDocs: return .wecom
        case .notion: return .notion
        case .feishuMinutes: return nil
        }
    }
    init?(destination: PersonalDestination) {
        switch destination {
        case .dingtalk: self = .dingtalkDocs
        case .feishu: self = .feishuDocs
        case .wecom: self = .wecomDocs
        case .notion: self = .notion
        }
    }
}


/// 中断提醒浮窗展示的状态：waiting（休眠等待唤醒）、recovering（自动重试中）、failed（自动恢复失败或其它暂停错误）。
struct RecordingInterruptionNotice: Equatable {
    enum Kind: Equatable { case waiting, recovering, failed }
    var kind: Kind
    var message: String
    var reason: CaptureRecoveryReason?
}

@MainActor
final class AppState: ObservableObject {
    @Published var history: [MeetingRecord] = [] {
        didSet {
            filteredCache = nil
            previewCache.removeAll()
            invalidateReadingCache()
            searchIndex.update(history)
        }
    }
    @Published private(set) var trashedHistory: [MeetingRecord] = []
    @Published var deletionRequest: MeetingRecord?
    @Published var selection: UUID? {
        didSet { if selection != oldValue { invalidateReadingCache(); selectedMatch = 0 } }
    }
    @Published var text = ""
    @Published var title = ""
    @Published var search = "" {
        didSet {
            filteredCache = nil; previewCache.removeAll()
            matchCache = nil; selectedMatch = 0
        }
    }
    @Published var organization = LibraryOrganization() { didSet { filteredCache = nil } }
    @Published private(set) var organizationIssue: String?
    @Published var groupFilter = "" { didSet { filteredCache = nil } }
    private var filteredCache: [MeetingRecord]?
    private var previewCache: [UUID: TranscriptMatch] = [:]
    let searchIndex = TranscriptSearchIndex()
    private var matchCache: [TranscriptOccurrence]?
    @Published private var selectedMatch = 0
    private var selectionIndex: Int?
    private var paragraphValidity: Bool?
    private var groupCache: [TranscriptReadingGroup]?

    private func invalidateReadingCache() {
        selectionIndex = nil
        matchCache = nil
        paragraphValidity = nil
        groupCache = nil
    }

    var currentHasParagraphs: Bool {
        if let paragraphValidity { return paragraphValidity }
        let valid = current?.hasCurrentParagraphs == true
        paragraphValidity = valid
        return valid
    }

    var readingGroups: [TranscriptReadingGroup] {
        guard currentHasParagraphs, let current else { return [] }
        if let groupCache { return groupCache }
        let groups = TranscriptReadability.groups(current.transcriptParagraphs)
        groupCache = groups
        return groups
    }
    @Published var editingTranscript = false
    @Published var audio: URL?
    @Published var playbackSegment = 0
    @Published var language = TranscriptionLanguage.saved {
        didSet {
            guard TranscriptionLanguage(rawValue: language) != nil else { language = oldValue; return }
            UserDefaults.standard.set(language, forKey: TranscriptionLanguage.preferenceKey)
        }
    }
    @Published var busy = false
    @Published private(set) var importingAudioCount = 0
    private let copyImportedAudio: @Sendable (URL, URL) throws -> Void
    private var importTail: Task<Void, Never>?
    private var agentImportTail: Task<Void, Never>?
    private var queuedImportCount = 0
    private var queueDiagnosticIDs: [UUID: String] = [:]
    private var transcriptionDiagnosticStart: UInt64?
    /// Persisted recordings awaiting transcription; excludes imports still being copied.
    private func queueDepth() -> Int { history.filter { $0.queuedTranscriptionAt != nil }.count }
    private func queueEvent(_ event: String, id: UUID, phase: String, outcome: String, elapsed: Int? = nil) {
        if queueDiagnosticIDs[id] == nil && queueDiagnosticIDs.count >= 128, let evicted = queueDiagnosticIDs.keys.first {
            queueDiagnosticIDs.removeValue(forKey: evicted)
        }
        let token = queueDiagnosticIDs[id] ?? QueueDiagnostics.token()
        queueDiagnosticIDs[id] = token
        QueueDiagnostics.shared.emit(event, operation: token, phase: phase, outcome: outcome, depth: queueDepth(), elapsedMs: elapsed)
    }
    private static let importLog = Logger(subsystem: Bundle.main.bundleIdentifier ?? "com.xsg.talktuck", category: "audio-import")
    @Published var recording = false
    @Published var preparing = false
    @Published private(set) var quitting = false
    private var quitPromptVisible = false
    @Published var paused = false
    @Published var recordingMode: MeetingRecordingMode = .microphone
    @Published private(set) var activeRecordingSources = RecordingSources(mode: .microphone)
    @Published private(set) var switchingRecordingSource: MeetingAudioTrack.Kind?
    @Published var miniShowsCaptions = true {
        didSet { if miniShowsCaptions { flushLivePresentation() } }
    }
    var recordingIsMuted: Bool { recording && activeRecordingSources.isMuted }
    var miniTranscriptPreview: MiniTranscriptPreview { MiniTranscriptPreview(text: recording ? (liveCommitted.last?.text ?? liveText):liveText, partial: livePartial) }
    @Published var level: Float = 0
    @Published var liveLevels = [Float](repeating: 0, count: 72)
    @Published var recordingIssue: String?
    /// 录音中断提醒浮窗的数据源；nil 表示当前不需要提醒（已恢复、已忽略或未录音）。
    @Published var recordingInterruption: RecordingInterruptionNotice?
    /// 自动恢复成功后的短暂提示，几秒后自动清除。
    @Published var recordingRecoveredNotice: String?
    private var recordingRecoveredNoticeTask: Task<Void, Never>?
    @Published private(set) var recoveryBusy = false
    @Published private(set) var recoveryCandidates: [CaptureRecoveryCandidate] = []
    @Published private(set) var recoveryWarnings: [String] = []
    @Published private(set) var recoveryStatus = ""
    private var recoveryTask: Task<Void, Never>?
    @Published var status = "准备就绪 · 本地转录"
    @Published var error: String? { didSet { errorRetry = nil; showScreenCaptureSettings = false } }
    @Published private(set) var showScreenCaptureSettings = false
    /// 侧栏「自动录制」的监听服务：会议软件开始占用麦克风时自动开始/结束录音。
    let autoRecord = AutoRecordService()
    /// 当前录音是否由自动录制发起；用户手动录音时为 false。
    private(set) var autoRecordStartedRecording = false
    var screenCaptureGranted: Bool { CGPreflightScreenCaptureAccess() }
    func promptScreenCaptureSettings() { showScreenCaptureSettings = true }
    @Published private(set) var errorRetry: (() -> Void)?
    private var errorMeetingID: UUID?
    @Published var elapsed = 0
    @Published var playing = false
    @Published private(set) var playingParagraphID: UUID?
    private var paragraphPlaybackEnd: Double?
    /// 测试可静音驱动真实播放器，生产默认原音量。
    var playbackVolume: Float = 1
    @Published var playbackRate: Float = 1 {
        didSet { player?.rate = playbackRate }
    }
    @Published private(set) var playbackCursorID: UUID?
    private var playbackRanges: [(id: UUID, range: TranscriptPlaybackRange)] = []
    private var playbackRangeIndex = 0
    private var lastPlaybackTime: Double = 0
    @Published var playbackTime: Double = 0
    @Published var playbackDuration: Double = 0
    @Published var showSettings = false
    @Published var showModelDownload = false
    @Published private(set) var agentOnboardingRecordingID: UUID?
    @Published private(set) var agentSetupIssue: String?
    private let agentOnboarding: AgentOnboarding
    let speechModels: ASRModelStore
    let hotwords: PersonalHotwords
    let hotwordSync: HotwordSync
    @Published var syncDestination: PersonalDestination = .dingtalk {
        didSet { if let section = ConnectorExportSection(destination: syncDestination) { connectorExportSection = section } }
    }
    /// 连接器「导出」页当前查看的工具；文字同步与飞书妙记分开展示。
    @Published var connectorExportSection: ConnectorExportSection = .dingtalkDocs
    @Published var syncing = false
    @Published var syncStatus = ""
    @Published var syncReceipt = ""
    @Published var syncFeedback: String?
    @Published var remoteURL: URL?
    @Published var minutesExporting = false
    @Published var minutesStatus = ""
    @Published var minutesURL: URL?
    @Published var minutesFeedback: String?
    private var minuteUploadCache: [UUID: (fileToken: String, fingerprint: String)] = [:]
    @Published private(set) var activeRecordingSessionMode: RecordingSessionMode = .conference
    @Published private(set) var continuousSegments: [ContinuousSegmentInfo] = []
    @Published var mainWindowVisible = true {
        didSet { if mainWindowVisible && !oldValue { flushLivePresentation() } }
    }
    @Published var expandedRealtime = false {
        didSet { if expandedRealtime && !oldValue { flushLivePresentation() } }
    }
    weak var mainWindow: NSWindow?
    var openRecordingWindow: (() -> Void)?
    weak var miniController: MiniRecordingController?
    @Published private(set) var miniMode = false
    @Published private(set) var miniWindowVisible = false
    @Published private(set) var inlineRecorderVisible = false
    @Published private(set) var recordingNavigationRevision = 0
    /// 导入完成后请求主窗口打开该录音的转写详情；界面处理后清空。
    @Published var pendingImportedRecordingID: UUID?
    @Published private(set) var miniSessionID: UUID?
    var compactRecordingUI: Bool { recording && !mainWindowVisible }
    private var pendingLivePresentation: (text: String, partial: String)?
    private var lastLivePresentation = Date.distantPast
    private var lastLiveSave = Date.distantPast
    @Published var liveEnabled = true
    @Published var liveText = ""
    @Published var livePartial = ""
    @Published var transcriptPhase: TranscriptPhase = .idle
    @Published private(set) var offlineRecognitionProgress: OfflineRecognitionProgress?
    @Published private(set) var finalizingPreview: String?
    private var offlineProgressFileIndex: Int?
    private var offlineProgressMilestone = 0
    private var transcriptionGeneration: UUID?
    private var recordingBaseDuration: Double = 0
    private var liveSegmentOffset: Double = 0
    @Published var liveStatus = ""
    @Published private(set) var liveRefinementState = "inactive"
    @Published private(set) var liveHotwordCount = 0
    @Published private(set) var liveRefinementIssue: String?
    @Published private(set) var liveRefinementAppliedBatches = 0
    @Published private(set) var liveRefinementCacheReady = false
    var liveRefinementCaption: String {
        if liveRefinementIssue != nil { return "字幕修正暂不可用，原始字幕继续显示" }
        switch liveRefinementState {
        case "collecting": return "等待完整发言 · 已载入 \(liveHotwordCount) 个热词"
        case "processing": return "正在修正字幕 · 已载入 \(liveHotwordCount) 个热词"
        case "applied": return "字幕已修正 · 已载入 \(liveHotwordCount) 个热词"
        default: return ""
        }
    }
    let dingTalkAccount: DingTalkAccountConnection
    let notionAccount: NotionAccountConnection
    let feishuAccount: FeishuAccountConnection
    let weComAccount: WeComAccountConnection
    let cloudAccount: TalkTuckAccountStore
    /// 已配对 iPhone 同步来的每日回顾；未配对时不读取（见 `syncediPhoneReview(for:)`）。
    let dailyReviews: SyncedDailyReviews
    /// 个人声纹库：同步自 iPhone 的完整声纹、本机录制样本与本地转写后的说话人匹配。
    let voiceprints: VoiceprintLibrary
    @Published private(set) var lanSyncMessage = "等待 iPhone 同步。"
    @Published private(set) var lanSyncActive = false
    /// 旧版 iPhone 仍在用已下线的录音暂存协议；同步页据此提示升级 iPhone App。
    @Published private(set) var lanSyncNeedsIPhoneUpgrade = false
    private var lanSyncIdleTask: Task<Void, Never>?
    private var lanSyncRestartTask: Task<Void, Never>?
    lazy var lanSyncChannel = LANSyncChannel(role: .receiver)
    private var lanSyncRPC: LANSyncRPC?
    private var lanVaultService: MacLANVaultService?
    @Published private(set) var lanSyncError: String?
    /// 最近一次从 iPhone 收到录音或每日回顾的时间；保存在本机偏好里供同步页展示。
    @Published private(set) var lanLastReceivedAt: Date? = UserDefaults.standard.object(forKey: "lanSync.lastReceivedAt.v1") as? Date
    private static let lanLastReceivedKey = "lanSync.lastReceivedAt.v1"
    /// 定期重算同步积压（数量与等待时长随时间成熟），触发本机通知提醒。
    private var syncBacklogTimer: Task<Void, Never>?
    let dingTalk: MCPConnectionStore
    let feishu: MCPConnectionStore
    let weCom: MCPConnectionStore
    let notion: MCPConnectionStore
    private let captureStarter: @MainActor (MeetingRecorder, MeetingCaptureRequest) async throws -> Void
    private let recorder: MeetingRecorder
    private var continuousSegmenter: ContinuousRecordingSegmenter?
    private var continuousWorker: Task<Void, Never>?
    private var continuousWorkerEngine: TranscriptionEngine?
    private var continuousMeetingID: UUID?
    private var progressiveSession: ProgressiveTranscriptionSession?
    private var progressiveBase: MeetingRecord?
    private var progressiveExpectedText=""
    private var progressiveAudioFile: String?
    private var progressiveTail:[TranscriptParagraph]=[]
    private var progressiveTailSubtitles=""
    private var progressiveGeneration: UUID?
    // Once sealed, a recording owns its finalizer until it drains. A new
    // capture can then use the recorder without feeding audio to the old job.
    private var finishingSession: ProgressiveTranscriptionSession?
    private var progressiveFinishTask: Task<Void,Never>?
    @Published private(set) var progressiveFinalizedThrough: Double=0
    @Published private(set) var progressiveCompletedBatches=0
    @Published private(set) var progressiveIssue:String?
    private var lastCompactMeter=Date.distantPast
    @Published private(set) var continuousProcessingCount = 0
    var continuousProcessing: Bool { continuousWorker != nil }
    var continuousQueuedCount: Int { continuousSegments.filter { $0.status == "queued" }.count }
    var continuousFailedCount: Int { continuousSegments.filter { $0.status == "failed" }.count }
    private var timer: Timer?
    private var playbackTimer: Timer?
    private var player: MeetingAudioPlayer?
    private let playbackFactory: @MainActor (URL) throws -> MeetingAudioPlayer
    private var task: Task<Void, Never>?
    private var engine: TranscriptionEngine?
    @Published private(set) var recordingID: UUID?
    @Published private(set) var transcriptionRecordingID: UUID?
    var library: MeetingLibrary?
    private var autosave: Task<Void, Never>?
    private var accountSubscriptions = Set<AnyCancellable>()
    private var talkTuckControlTimer: Timer?
    private var liveSession: LiveTranscriptionSession?
    private var liveGeneration: UUID?
    private var liveCommitted: [LiveUtterance] = []
    private var livePendingRefinement: [LiveUtterance] = []
    private var liveWindowPolicy = ASRWindowPolicy.load()
    private var liveCurrentPartial = ""
    private var liveHasRefinement = false
    private var liveRefiner: LivePreviewRefiner?
    private var livePrefix = ""
    private let storage: URL
    private let liveCacheBaseURL: URL?
    var model: URL? { speechModels.ready ? ASRResources.qwen : nil }
    var activeCloudSpeechProvider: CloudSpeechProvider? { CloudModelSettings.shared.enabledSpeechProvider }
    var hasTranscriptionBackend: Bool { activeCloudSpeechProvider != nil || model != nil }

    // A process launch and pipe read must never be on the capture path. The
    // result is shared for this app process, including concurrent requests.
    private let runtimeProbe: @Sendable () -> String?
    private var runtimeCheck: Task<Void, Never>?
    private var runtimeIssue: String?
    @Published private(set) var runtimeChecked = false
    private var pendingRequest: UUID?

    private func checkRuntime() {
        guard speechModels.ready, !runtimeChecked, runtimeCheck == nil else { return }
        let probe = runtimeProbe
        runtimeCheck = Task { [weak self] in
            let issue = await Task.detached(priority: .utility, operation: probe).value
            guard let self else { return }
            runtimeIssue = issue
            runtimeChecked = true
            runtimeCheck = nil
            startNextQueuedTranscription()
        }
    }

    var activeRecordingID: UUID? { recordingID ?? (recording ? miniSessionID ?? selection : nil) }
    var recordingRecord: MeetingRecord? { history.first { $0.id == activeRecordingID } }
    var isViewingRecording: Bool { recording && selection == activeRecordingID }
    var isViewingActiveTask: Bool { selection == (recordingID ?? transcriptionRecordingID ?? (continuousProcessing ? continuousMeetingID : nil) ?? selection) }
    var canBrowseRecordings: Bool { !preparing && !recoveryBusy && !quitting }
    var canPlayCurrentRecording: Bool { !preparing && !isViewingRecording && audio != nil }
    var showsInlineRecorder: Bool { recording && !isViewingRecording && !miniMode }
    var displayedLiveText: String { recording && !isViewingRecording ? current?.previewText ?? "" : liveText }
    var displayedLivePartial: String { recording && !isViewingRecording ? "" : livePartial }
    var recordingLiveUtterances: [LiveUtterance] { Array((recordingRecord?.liveUtterances ?? []).filter { $0.end > max(liveSegmentOffset,progressiveFinalizedThrough) + 0.001 }.suffix(200)) }
    var current: MeetingRecord? {
        guard let selection else { return nil }
        if let i = selectionIndex, history.indices.contains(i), history[i].id == selection { return history[i] }
        selectionIndex = history.firstIndex { $0.id == selection }
        return selectionIndex.map { history[$0] }
    }
    var syncStore: MCPConnectionStore {
        switch syncDestination { case .dingtalk: return dingTalk; case .feishu: return feishu; case .wecom: return weCom; case .notion: return notion }
    }
    func selectConnectorExportSection(_ section: ConnectorExportSection) {
        connectorExportSection = section
        if let destination = section.syncDestination { syncDestination = destination }
    }
    // Playback and level-meter updates must not repeat a full-library text search.
    var filteredHistory: [MeetingRecord] {
        if search.isEmpty && groupFilter.isEmpty { return history }
        if let filteredCache { return filteredCache }
        let query = TranscriptSearchIndex.Query(search)
        let result = history.filter { record in
            let group = organization.group(record.groupID)
            guard groupFilter.isEmpty || (groupFilter == "ungrouped" ? group == nil : group?.id.uuidString == groupFilter) else { return false }
            return search.isEmpty || record.title.localizedStandardContains(search) ||
                group?.name.localizedStandardContains(search) == true ||
                (searchIndex.mayContain(query, in: record) && record.text.localizedStandardContains(search))
        }
        filteredCache = result
        return result
    }

    func searchPreview(for record: MeetingRecord) -> TranscriptMatch? {
        guard !search.isEmpty else { return nil }
        if let cached = previewCache[record.id] { return cached }
        let result = TranscriptMatch(in: record, query: search)
        previewCache[record.id] = result
        return result
    }

    var searchOccurrences: [TranscriptOccurrence] {
        guard !search.isEmpty else { return [] }
        if let matchCache { return matchCache }
        guard let current, currentHasParagraphs else { return [] }
        let matches = TranscriptOccurrence.matches(in: current.transcriptParagraphs, query: search)
        matchCache = matches
        return matches
    }
    var matchIndex: Int { searchOccurrences.indices.contains(selectedMatch) ? selectedMatch : 0 }
    var focusedOccurrence: TranscriptOccurrence? {
        let hits = searchOccurrences
        return hits.isEmpty ? nil : hits[matchIndex]
    }
    var focusedMatch: TranscriptParagraph? {
        guard let match = focusedOccurrence else { return nil }
        return current?.transcriptParagraphs[match.row]
    }
    func moveMatch(_ delta: Int) {
        let count = searchOccurrences.count
        guard count > 0 else { return }
        selectedMatch = (matchIndex + delta % count + count) % count
    }

    func openSearchResult(_ id: UUID, play: Bool) {
        guard canBrowseRecordings else { return }
        if selection != id { select(id) }
        guard selection == id, !search.isEmpty, saveEdits() else { return }
        editingTranscript = false
        if play, let hit = focusedMatch, canPlayTranscriptParagraph(hit) { playTranscriptParagraph(hit) }
    }
    var locked: Bool { busy || recording || preparing || quitting || recoveryBusy || continuousWorker != nil }
    var canStartNewRecording: Bool {
        !recording && !preparing && !quitting && !recoveryBusy && !syncing && library != nil
    }
    @Published private(set) var deferredTranscriptionReason: String?
    var willDeferTranscription: Bool { busy || continuousProcessing || !speechModels.ready || !runtimeChecked || runtimeIssue != nil }
    var canImportAudio: Bool { !quitting && !recoveryBusy && (!preparing || recording) }
    var shouldQueueImportedAudio: Bool { recording || preparing || busy || continuousWorker != nil || queuedImportCount > 0 }
    var canRetryMicrophone: Bool { recording && paused && recorder.canRetry }
    var canSyncFinalTranscript: Bool {
        guard let current else { return false }
        return canSync(recording: current)
    }
    func canSync(recording: MeetingRecord) -> Bool {
        guard !locked, !syncing, !minutesExporting, recording.status == .completed else { return false }
        let body = selection == recording.id ? text : recording.text
        return !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
    /// 已连接、可直接发送的在线文档；右键导出只展示这些目标。
    var configuredSyncDestinations: [PersonalDestination] {
        PersonalDestination.allCases.filter { destination in
            switch destination {
            case .dingtalk: return dingTalkAccount.connected
            case .feishu: return feishuAccount.connected
            case .wecom: return weComAccount.connected
            case .notion: return notionAccount.connected
            }
        }
    }
    /// 飞书妙记上传前的本地预检：超过 6 小时，或单文件直传超过 6 GB 时提前阻止导出。
    private func feishuMinutesPreflightIssue(for record: MeetingRecord) -> String? {
        guard let library, let audioURLs = try? library.audioURLs(for: record) else { return nil }
        return FeishuMinutesAudio.preflightIssue(audioURLs: audioURLs, duration: record.duration)
    }
    var feishuMinutesPreflightIssue: String? {
        guard let current else { return nil }
        return feishuMinutesPreflightIssue(for: current)
    }
    func canExportFeishuMinutes(recording: MeetingRecord) -> Bool {
        !locked && !syncing && !minutesExporting && !feishuAccount.busy && recording.status == .completed
            && !recording.audioFiles.isEmpty && feishuAccount.connected && feishuAccount.minutesReady
            && feishuMinutesPreflightIssue(for: recording) == nil
    }
    var canExportFeishuMinutes: Bool {
        guard let current else { return false }
        return canExportFeishuMinutes(recording: current)
    }
    var markdown: String {
        guard var current else { return "" }
        let editedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !editedTitle.isEmpty { current.title = editedTitle }
        current.editFullText(text)
        return AgentDataPublisher.presentationMarkdown(current)
    }

    init(storageURL: URL? = nil, connectionNamespace: String = "", speechModelStore: ASRModelStore? = nil,
         dingTalkConnection: DingTalkAccountConnection? = nil, feishuConnection: FeishuAccountConnection? = nil,
         weComConnection: WeComAccountConnection? = nil,
         notionConnection: NotionAccountConnection? = nil, recorder: MeetingRecorder? = nil,
         cloudAccount: TalkTuckAccountStore? = nil,
         runtimeProbe: @escaping @Sendable () -> String? = { ASRResources.qwenRuntimeIssue },
         copyImportedAudio: @escaping @Sendable (URL, URL) throws -> Void = { source, destination in
             let fm = FileManager.default
             try fm.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
             do { try fm.copyItem(at: source, to: destination) }
             catch { try? fm.removeItem(at: destination); throw error }
         },
         captureStarter: @escaping @MainActor (MeetingRecorder, MeetingCaptureRequest) async throws -> Void = { recorder, request in
             try await recorder.start(mode: request.mode, directory: request.directory, sessionMode: request.sessionMode,
                 meetingOffset: request.meetingOffset, segmenter: request.segmenter,progressive:request.progressive)
         },
         playbackFactory: @escaping @MainActor (URL) throws -> MeetingAudioPlayer = { try MeetingAudioPlayer(contentsOf: $0) }) {
        self.runtimeProbe = runtimeProbe
        self.copyImportedAudio = copyImportedAudio
        self.captureStarter = captureStarter
        self.playbackFactory = playbackFactory
        self.cloudAccount = cloudAccount ?? TalkTuckAccountStore()
        self.recorder = recorder ?? MeetingRecorder()
        storage = storageURL ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("TalkTuck", isDirectory: true)
        liveCacheBaseURL = storageURL
        let syncedDailyReviews = SyncedDailyReviews(root: storage)
        dailyReviews = syncedDailyReviews
        voiceprints = VoiceprintLibrary(root: storage.appendingPathComponent("Voiceprints", isDirectory: true))
        let personalHotwords = PersonalHotwords(root: storage)
        hotwords = personalHotwords
        hotwordSync = HotwordSync(hotwords: personalHotwords)
        agentOnboarding = AgentOnboarding(storage: storage)
        speechModels = speechModelStore ?? ASRModelStore()
        dingTalk = MCPConnectionStore(namespace: connectionNamespace + "dingtalk")
        feishu = MCPConnectionStore(namespace: connectionNamespace + "feishu")
        weCom = MCPConnectionStore(namespace: connectionNamespace + "wecom")
        notion = MCPConnectionStore(namespace: connectionNamespace + "notion")
        dingTalkAccount = dingTalkConnection ?? DingTalkAccountConnection()
        notionAccount = notionConnection ?? NotionAccountConnection(store: notion)
        feishuAccount = feishuConnection ?? FeishuAccountConnection()
        weComAccount = weComConnection ?? WeComAccountConnection()
        if storageURL == nil {
            LiveRefinementCache.discardLegacyOverride()
            liveRefinementCacheReady = (try? LiveRefinementCache.prepare()) != nil
        }
        speechModels.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &accountSubscriptions)
        speechModels.$ready.removeDuplicates().dropFirst().sink { [weak self] ready in
            if ready {
                Task { @MainActor [weak self] in
                    self?.checkRuntime()
                    self?.startNextQueuedTranscription()
                }
            }
        }.store(in: &accountSubscriptions)
        hotwords.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &accountSubscriptions)
        hotwordSync.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &accountSubscriptions)
        syncedDailyReviews.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &accountSubscriptions)
        dingTalkAccount.onProgress = { [weak self] message in
            self?.syncStatus = message
            self?.status = message
        }
        weComAccount.onProgress = { [weak self] message in
            self?.syncStatus = message
            self?.status = message
        }
        for changes in [dingTalkAccount.objectWillChange, notionAccount.objectWillChange, feishuAccount.objectWillChange, weComAccount.objectWillChange] {
            changes.sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &accountSubscriptions)
        }
        if dingTalk.configuration.name == "个人工作区" { dingTalk.configuration.name = "个人钉钉" }
        if feishu.configuration.name == "个人工作区" { feishu.configuration.name = "个人飞书" }
        if notion.configuration.name == "个人工作区" { notion.configuration.name = "个人 Notion" }
        do {
            library = try MeetingLibrary(root: storage, publishAgentDataOnInit: storageURL != nil && cloudAccount == nil) {
                self.history = $0
            }
            organization = try library?.organization() ?? LibraryOrganization()
            agentOnboardingRecordingID = history.first(where: { agentOnboarding.eligible($0) })?.id
            trashedHistory = try library?.listTrashed() ?? []
            if let warnings = library?.warnings, !warnings.isEmpty { error = warnings.joined(separator: "\n") }
        } catch { self.error = "读取录音资料库失败：\(error.localizedDescription)" }
        self.recorder.onUpdate = { [weak self] seconds, level in
            guard let self else { return }
            if self.elapsed != Int(seconds) { self.elapsed = Int(seconds) }
            guard !self.compactRecordingUI || self.miniWindowVisible else { return }
            if self.compactRecordingUI {
                guard Date().timeIntervalSince(self.lastCompactMeter)>=0.5 else { return }
                self.lastCompactMeter=Date()
            }
            self.level = level
            if self.recording && !self.paused { self.liveLevels.append(level); self.liveLevels = Array(self.liveLevels.suffix(72)) }
        }
        self.recorder.onError = { [weak self] error in
            guard let self else { return }
            self.paused = true; self.recordingIssue = error.localizedDescription
            self.status = "录音已暂停。请处理提示后重试，或停止并保存。"
            // 录音中遇到不可自动恢复的错误也要弹出提醒，避免 mini/菜单栏形态下错过提示。
            self.recordingRecoveredNoticeTask?.cancel()
            self.recordingRecoveredNotice = nil
            self.recordingInterruption = RecordingInterruptionNotice(kind: .failed, message: error.localizedDescription, reason: nil)
        }
        self.recorder.onRecovery = { [weak self] update in
            guard let self else { return }
            switch update {
            case let .interrupted(reason, message, autoRetrying):
                self.paused = true
                self.recordingIssue = message
                self.status = autoRetrying ? "录音已中断，正在自动恢复" : "录音已暂停"
                self.recordingRecoveredNoticeTask?.cancel()
                self.recordingRecoveredNotice = nil
                self.recordingInterruption = RecordingInterruptionNotice(kind: autoRetrying ? .recovering : .waiting, message: message, reason: reason)
            case let .failed(reason, message):
                self.paused = true
                self.recordingIssue = message
                self.status = "录音已暂停。请处理提示后重试，或停止并保存。"
                self.recordingRecoveredNotice = nil
                self.recordingInterruption = RecordingInterruptionNotice(kind: .failed, message: message, reason: reason)
            case let .recovered(reason):
                self.paused = false
                self.recordingIssue = nil
                self.status = self.recordingIsMuted ? "静音录制" : "正在录音"
                self.recordingInterruption = nil
                self.showRecordingRecoveredNotice(reason)
            }
        }
        let controlTimer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.processTalkTuckCommands(); self?.publishRecordingStatus() }
        }
        talkTuckControlTimer = controlTimer
        RunLoop.main.add(controlTimer, forMode: .common)
        configureLibrarySync()
        configureAutoRecord()
        checkRuntime()
        publishRecordingStatus()
        Task { @MainActor [weak self] in self?.startNextQueuedTranscription() }
        // Isolated previews/tests must opt in by injecting their own account store;
        // never attach the user's real credentials to an arbitrary fixture library.
        if storageURL == nil || cloudAccount != nil { startAccountRestoration() }
    }

    /// 应用启动后把 iCloud 文件夹同步挂到本地库与生命周期上（仅真实 App 入口调用）。
    func startICloudSync() {
        guard let library else { return }
        ICloudSyncCoordinator.shared.attach(library: library, storageRoot: storage)
    }

    /// 启动归档合并落库：把本机采集的稳定归档合并为单 m4a，使其能参与同步。
    func startCaptureCanonicalization() {
        guard let library else { return }
        CaptureAudioCanonicalizer.shared.attach(library: library)
        CaptureAudioCanonicalizer.shared.isRecordBusy = { [weak self] id in
            guard let self else { return false }
            if self.activeRecordingID == id { return true }
            return self.playing && self.selection == id
        }
        if let records = try? library.list() {
            CaptureAudioCanonicalizer.shared.noteStableCaptures(in: records)
        }
    }

    /// 启动同步积压提醒（仅真实 App 入口调用）：纯本机评估已定稿录音是否还没同步到 iPhone，
    /// 到达数量或等待时长阈值时投递一次本地通知，并带冷却避免频繁打扰。
    func startSyncBacklogReminders() {
        SyncBacklogNotifier.shared.requestAuthorizationIfNeeded()
        evaluateSyncBacklog()
        syncBacklogTimer?.cancel()
        syncBacklogTimer = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 60_000_000_000)
                guard !Task.isCancelled else { return }
                self?.evaluateSyncBacklog()
            }
        }
    }

    /// 重新评估积压：仅当 iPhone 已配对、局域网接收开启且有过联系记录时才提醒。
    func evaluateSyncBacklog(now: Date = Date()) {
        SyncBacklogNotifier.shared.evaluate(records: history, lastContact: lanLastReceivedAt,
            receiveEnabled: LANSyncPreferences.shared.receiveEnabled,
            paired: !lanSyncChannel.trustedDevices.isEmpty, now: now)
    }

    private var accountRestorationTask: Task<Void, Never>?
    private var connectorStatusTask: Task<Void, Never>?
    private var connectorStatusCheckedAt = Date.distantPast

    /// 读取已配置的在线文档/妙记状态，供录音列表右键「导出 → 在线文档」直接展示可用目标。
    /// 只做只读检查，不发起授权；同一时间只跑一轮，切回前台时限频刷新。
    func refreshConnectorStatuses() {
        guard connectorStatusTask == nil,
              Date().timeIntervalSince(connectorStatusCheckedAt) > 15 else { return }
        connectorStatusCheckedAt = Date()
        connectorStatusTask = Task { [weak self] in
            guard let self else { return }
            let ding = Task { await self.dingTalkAccount.restore() }
            let feishu = Task { await self.feishuAccount.checkMinutesSetup() }
            let wecom = Task { await self.weComAccount.restore() }
            let notion = Task { await self.notionAccount.restore() }
            _ = await ding.value
            _ = await feishu.value
            _ = await wecom.value
            _ = await notion.value
            self.connectorStatusTask = nil
        }
    }

    /// Application services must run even when SwiftUI has not presented a window.
    func startAccountRestoration() {
        guard accountRestorationTask == nil else { return }
        accountRestorationTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let retry = await self?.restoreStartupAccount(), retry else { return }
                do { try await Task.sleep(nanoseconds: 3_000_000_000) }
                catch { return }
            }
        }
    }

    private func restoreStartupAccount() async -> Bool {
        await cloudAccount.restore()
        let retry = cloudAccount.needsRestoreRetry || cloudAccount.busy
        if !retry { library?.finishAgentStartup(userId: cloudAccount.userId) }
        return retry
    }

    deinit { accountRestorationTask?.cancel(); lanSyncIdleTask?.cancel(); lanSyncRestartTask?.cancel(); syncBacklogTimer?.cancel() }

    private func configureLibrarySync() {
        guard let library else { return }
        cloudAccount.onSessionChange = { [weak self] in
            guard let self else { return }
            self.hotwordSync.connect(self.cloudAccount.syncAccess)
            library.updatingAccount(self.cloudAccount.userId) {
                _ = self.saveEdits()
            }
            self.reloadSyncProjection()
        }
    }
    func reloadSyncProjection() {
        guard let library else { return }
        let editorWasClean = current.map { title == $0.title && text == $0.text } ?? true
        do {
            organization = try library.organization(); history = try library.list(); trashedHistory = try library.listTrashed()
            CaptureAudioCanonicalizer.shared.noteStableCaptures(in: history)
            if !groupFilter.isEmpty, !organization.groups.contains(where: { $0.id.uuidString == groupFilter }) { groupFilter = "" }
            if let selection, !history.contains(where: { $0.id == selection }) { self.selection = nil; text = ""; title = ""; stopPlayback() }
            else if editorWasClean, let current { title = current.title;text = current.text }
        } catch { self.error = "读取录音资料库失败：\(error.localizedDescription)" }
    }

    func startPairedLANSyncIfNeeded() {
        guard LANSyncPreferences.shared.receiveEnabled else { return }
        if !lanSyncChannel.trustedDevices.isEmpty { startLANSync() }
    }

    func startLANSync() {
        guard LANSyncPreferences.shared.receiveEnabled else { return }
        lanSyncRestartTask?.cancel(); lanSyncRestartTask = nil
        do {
            if lanSyncRPC == nil {
                lanSyncRPC = try makeLANSyncReceiver(channel: lanSyncChannel)
                lanSyncChannel.onDisconnected = { [weak self] in self?.lanSyncRPC?.cancel() }
            }
            lanSyncError = nil; lanSyncChannel.start()
        } catch { lanSyncError = "无法准备本机接收目录，请检查存储空间。" }
    }

    /// 暂停接收：停止查找与广播，已配对设备之后仍可重新连接。
    func stopLANSync() {
        lanSyncIdleTask?.cancel(); lanSyncIdleTask = nil; lanSyncActive = false
        lanSyncRestartTask?.cancel(); lanSyncRestartTask = nil
        lanSyncChannel.stop()
    }

    func makeLANSyncReceiver(channel: LANSyncChannel) throws -> LANSyncRPC {
        guard let library else { throw MacLANSyncImporter.Failure.unavailable }
        lanSyncMessage = "等待 iPhone 同步。"
        let preferences = LANSyncPreferences.shared
        let service: MacLANVaultService
        if let existing = lanVaultService {
            service = existing
        } else {
            service = MacLANVaultService(
                library: library,
                storageRoot: storage,
                onProjectionChange: { [weak self] in
                    guard let self else { return }
                    self.noteLANSyncActivity()
                    self.reloadSyncProjection()
                },
                onFinish: { [weak self] in
                    guard let self else { return }
                    self.reloadSyncProjection()
                    self.markLANSyncReceived()
                    self.lanSyncMessage = "与 iPhone 同步完成。"
                    self.noteLANSyncActivity()
                    FeedbackDiagnostics.shared.record("lan-sync", "vault-sync-completed")
                    UsageAnalytics.shared.record("feature_use", ["feature": "iphone_sync"])
                })
            lanVaultService = service
        }
        return LANSyncRPC(
            channel: channel,
            stagingRoot: nil,
            canReuse: nil,
            publish: nil,
            publishDailyReviews: { [weak self] reviews in
                guard let self else { throw MacLANSyncImporter.Failure.unavailable }
                self.noteLANSyncActivity()
                guard preferences.receiveDailyReviews else {
                    self.dailyReviews.removeAll()
                    self.lanSyncMessage = "每日回顾已按同步设置关闭。"
                    return
                }
                try self.dailyReviews.merge(reviews)
                self.markLANSyncReceived()
                self.lanSyncMessage = "每日回顾已更新。"
                FeedbackDiagnostics.shared.record("lan-sync", "daily-review-received", fields: ["schema": 1, "count": reviews.count])
            },
            publishVoiceprints: { [weak self] batch in
                guard let self else { throw MacLANSyncImporter.Failure.unavailable }
                self.noteLANSyncActivity()
                guard preferences.receiveVoiceprints else {
                    self.voiceprints.dropSyncedVoiceprints()
                    self.lanSyncMessage = "声纹已按同步设置关闭。"
                    return
                }
                if let chunk = batch.audioChunk {
                    try self.voiceprints.applySyncAudio(chunk)
                    self.lanSyncMessage = "正在接收声纹样本。"
                    return
                }
                let pending = self.voiceprints.applySync(batch)
                if batch.final {
                    self.markLANSyncReceived()
                    self.lanSyncMessage = "声纹库已更新。"
                    FeedbackDiagnostics.shared.record("lan-sync", "voiceprints-received", fields: ["schema": 1, "people": self.voiceprints.people.count])
                } else if pending {
                    self.lanSyncMessage = "正在接收声纹库。"
                }
            },
            onLegacyRecordRequest: { [weak self] in
                self?.noteLegacyLANSyncClient()
            },
            onActivity: { [weak self] in
                self?.noteLANSyncActivity()
            },
            vaultHandler: { [weak self] data in
                if self?.lanSyncNeedsIPhoneUpgrade == true { self?.lanSyncNeedsIPhoneUpgrade = false }
                return try await service.handle(data)
            })
    }

    /// 旧版 iPhone 发来已下线的录音暂存协议：提示升级，并在断开旧连接后恢复被发现状态，
    /// 这样用户升级 iPhone App 后不需要重新打开同步页就能继续同步。
    private func noteLegacyLANSyncClient() {
        if !lanSyncNeedsIPhoneUpgrade {
            lanSyncNeedsIPhoneUpgrade = true
            FeedbackDiagnostics.shared.record("lan-sync", "iphone-app-upgrade-required")
        }
        lanSyncRestartTask?.cancel()
        lanSyncRestartTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled, let self, LANSyncPreferences.shared.receiveEnabled else { return }
            self.lanSyncRestartTask = nil
            self.startLANSync()
        }
    }

    /// 一次同步会连续提交多条录音、每日回顾和声纹批次；合并活动状态，避免文案在「正在保存 / 已保存」之间闪动。
    private func noteLANSyncActivity() {
        lanSyncIdleTask?.cancel()
        if !lanSyncActive { lanSyncActive = true }
        lanSyncIdleTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled, let self else { return }
            self.lanSyncActive = false
            self.lanSyncIdleTask = nil
        }
    }

    /// 关闭「录音与转写」后再同步时，移除此前通过局域网同步到本机的录音副本，保留 Mac 本机录音与其他来源录音。
    private func discardLANSyncedRecord(_ id: UUID) {
        guard let library else { return }
        let baseline = library.directory(for: id).appendingPathComponent("lan-sync-base.json")
        guard FileManager.default.fileExists(atPath: baseline.path), (try? library.load(id)) != nil else { return }
        do {
            try library.trash(id)
            try library.permanentlyDeleteTrashed(id)
            reloadSyncProjection()
        } catch {
            FeedbackDiagnostics.shared.record("lan-sync", "receive-skip-cleanup-failed")
        }
    }

    /// 本地转写分人完成后按声纹库匹配发言人姓名；只补齐默认的「发言人 N」，不覆盖用户改过的名字。
    private func applyVoiceprintNames(_ input: MeetingRecord) async -> (record: MeetingRecord, count: Int) {
        guard voiceprints.automatic, voiceprints.hasUsableVoiceprints, let library else { return (input, 0) }
        let urls = (try? library.audioURLs(for: input)) ?? []
        guard !urls.isEmpty else { return (input, 0) }
        let names = await voiceprints.matchSpeakers(in: input, audioURLs: urls)
        guard !names.isEmpty else { return (input, 0) }
        var record = input
        var applied = 0
        for (speaker, name) in names {
            let key = record.canonicalSpeaker(speaker)
            guard !record.customSpeakerNameIDs.contains(key) else { continue }
            let existing = record.speakerNames[key] ?? ""
            guard existing.isEmpty || existing.range(of: #"^发言人 [0-9]+$"#, options: .regularExpression) != nil else { continue }
            record.speakerNames[key] = name
            record.customSpeakerNameIDs.insert(key)
            applied += 1
        }
        return (record, applied)
    }

    private func markLANSyncReceived() {
        let now = Date()
        lanLastReceivedAt = now
        UserDefaults.standard.set(now, forKey: Self.lanLastReceivedKey)
        evaluateSyncBacklog(now: now)
    }

    /// 关闭「每日回顾」同步内容时，立即清掉已从 iPhone 收到的每日回顾。
    func dropSyncedDailyReviews() { dailyReviews.removeAll() }

    /// 关闭「声纹」同步内容时，移除 iPhone 同步来的声纹，保留本机录制样本。
    func dropSyncedVoiceprints() { voiceprints.dropSyncedVoiceprints() }

    /// 已配对 iPhone 同步来的某天回顾；iPhone 未配对（或当天还没同步到回顾）时返回 nil，
    /// 页面回落到用本机录音推导的 `DailyReviewDigest`。
    func syncediPhoneReview(for day: Date) -> LANSyncDailyReview? {
        guard !lanSyncChannel.trustedDevices.isEmpty else { return nil }
        return dailyReviews.review(for: DailyReviewDigest.dayKey(for: day))
    }

    private func publishRecordingStatus() {
        let snapshot = TalkTuckRuntimeStatus(recording: recording, paused: paused, preparing: preparing, busy: busy,
            recordingID: recordingID ?? selection, status: status, issue: recordingIssue,
            liveRefinementState: liveRefinementState, liveHotwordCount: liveHotwordCount,
            liveRefinementIssue: liveRefinementIssue, liveRefinementAppliedBatches: liveRefinementAppliedBatches,
            liveRefinementCache: "applicationCache", liveRefinementCacheReady: liveRefinementCacheReady,
            localSpeechModelReady: speechModels.ready, cloudSpeechConfigured: activeCloudSpeechProvider != nil,
            runtimeChecked: runtimeChecked, runtimeIssue: runtimeIssue, libraryAvailable: library != nil, queueDepth: queueDepth())
        guard let data = try? AgentCodec.encoder().encode(snapshot) else { return }
        let url = agentDataURL.appendingPathComponent("runtime.json")
        guard (try? TalkTuckControlQueue.requireContained(url, root: agentDataURL)) != nil else { return }
        try? data.write(to: url, options: .atomic)
    }

    func processTalkTuckCommands() {
        for (url, command) in TalkTuckControlQueue.pending(root: agentDataURL) {
            var result = ""
            var accepted = true
            if command.action == TalkTuckControlQueue.importAction {
                if Date().timeIntervalSince(command.createdAt) > TalkTuckControlQueue.importCommandLifetime || command.createdAt.timeIntervalSinceNow > 5 {
                    TalkTuckControlQueue.finish(url, root: agentDataURL, result: "命令已过期，请重新发起导入。", accepted: false, details: ["errorCode": "command_expired", "items": [Any]()])
                    continue
                }
                guard command.importRequest != nil else {
                    TalkTuckControlQueue.finish(url, root: agentDataURL, result: "导入请求缺少参数。", accepted: false, details: ["errorCode": "invalid_request", "items": [Any]()])
                    continue
                }
                guard TalkTuckControlQueue.claim(url, root: agentDataURL) else { continue }
                enqueueAgentImport(command)
                continue
            }
            if command.action == TalkTuckControlQueue.clipAction || command.action == TalkTuckControlQueue.deliverAction {
                if Date().timeIntervalSince(command.createdAt) > TalkTuckControlQueue.commandLifetime || command.createdAt.timeIntervalSinceNow > 5 {
                    TalkTuckControlQueue.finish(url, root: agentDataURL, result: "命令已过期，请查询状态后重新发起。", accepted: false, details: ["errorCode": "command_expired"])
                    continue
                }
                guard TalkTuckControlQueue.claim(url, root: agentDataURL) else { continue }
                if command.action == TalkTuckControlQueue.clipAction {
                    guard command.clipRequest != nil else {
                        TalkTuckControlQueue.complete(id: command.id, root: agentDataURL, result: "片段导出请求缺少参数。", accepted: false, details: ["errorCode": "invalid_request"])
                        continue
                    }
                    Task { [self] in await performAgentClip(command) }
                } else {
                    guard command.deliverRequest != nil else {
                        TalkTuckControlQueue.complete(id: command.id, root: agentDataURL, result: "外部交付请求缺少参数。", accepted: false, details: ["errorCode": "invalid_request"])
                        continue
                    }
                    Task { [self] in await performAgentDeliver(command) }
                }
                continue
            }
            if Date().timeIntervalSince(command.createdAt) > 30 || command.createdAt.timeIntervalSinceNow > 5 {
                TalkTuckControlQueue.finish(url, root: agentDataURL, result: "命令已过期，请查询状态后重新发起。", accepted: false, details: ["errorCode": "command_expired"])
                continue
            }
            if quitting || (!TalkTuckControlQueue.agentActions.contains(command.action) &&
                (preparing || recoveryBusy || syncing ||
                 ((busy || continuousProcessing) && command.action == "retry_transcription"))) {
                TalkTuckControlQueue.finish(url, root: agentDataURL, result: "当前任务忙碌，请稍后重试。", accepted: false, details: ["errorCode": "app_busy", "retryable": true])
                continue
            }
            switch command.action {
            case "start_recording":
                // The Agent protocol still promises transcription-ready capture.
                // Only interactive entry points offer audio-only fallback.
                if !recording && (!speechModels.ready || busy || continuousProcessing) {
                    accepted = false
                    result = speechModels.ready ? "当前任务忙碌，请稍后重试。" : "请先完成语音模型下载。"
                } else if !recording {
                    toggleRecording(); accepted = preparing || recording
                    result = accepted ? "录音启动请求已接受，请查询实际状态" : error ?? (showModelDownload ? "请先完成语音模型下载。" : "录音未能开始。")
                } else { result = "已经在录音" }
            case "stop_recording":
                if recording { toggleRecording(); result = "录音停止请求已接受" } else { result = "当前没有录音" }
            case "pause_recording":
                if recording && !paused { pauseRecording(); result = "录音暂停请求已接受" } else { result = paused ? "已经暂停" : "当前没有录音" }
            case "resume_recording":
                if recording && paused { pauseRecording(); result = "录音继续请求已接受" } else { result = "当前不需要继续录音" }
            case "retry_transcription":
                if let current, !recording, current.audioFiles.isEmpty == false { transcribe(recordingID:current.id); result = "转录重试请求已接受" } else { result = "当前没有可重试音频" }
            case TalkTuckControlQueue.organizeAction:
                let outcome: AgentOperationOutcome
                if let request = command.organizeRequest { outcome = performAgentOrganize(request) }
                else { outcome = AgentOperationOutcome(accepted: false, result: "整理请求缺少参数。", details: ["errorCode": "invalid_request"]) }
                TalkTuckControlQueue.finish(url, root: agentDataURL, result: outcome.result, accepted: outcome.accepted, details: outcome.details)
                continue
            case TalkTuckControlQueue.hotwordsAction:
                let outcome: AgentOperationOutcome
                if let request = command.hotwordsRequest { outcome = performAgentHotwords(request) }
                else { outcome = AgentOperationOutcome(accepted: false, result: "热词请求缺少参数。", details: ["errorCode": "invalid_request"]) }
                TalkTuckControlQueue.finish(url, root: agentDataURL, result: outcome.result, accepted: outcome.accepted, details: outcome.details)
                continue
            case TalkTuckControlQueue.jobAction:
                let outcome: AgentOperationOutcome
                if let request = command.jobRequest { outcome = performAgentJob(request) }
                else { outcome = AgentOperationOutcome(accepted: false, result: "任务请求缺少参数。", details: ["errorCode": "invalid_request"]) }
                TalkTuckControlQueue.finish(url, root: agentDataURL, result: outcome.result, accepted: outcome.accepted, details: outcome.details)
                continue
            default: result = "未识别控制动作"; accepted = false
            }
            TalkTuckControlQueue.finish(url, root: agentDataURL, result: result, accepted: accepted)
        }
    }

    /// Agent 导入按顺序串行执行，避免同一文件并发入库或抢占录音队列。
    private func enqueueAgentImport(_ command: TalkTuckControlCommand) {
        let previous = agentImportTail
        agentImportTail = Task { [self] in
            await previous?.value
            await performAgentImport(command)
        }
    }

    private func performAgentImport(_ command: TalkTuckControlCommand) async {
        guard let rawRequest = command.importRequest else { return }
        var items: [[String: Any]] = []
        var acceptedAny = false
        var message = ""
        do {
            let request = try rawRequest.validated()
            guard let library else { throw AgentImportError.code("library_unavailable", "本地录音资料库不可用。") }
            for path in request.paths {
                do {
                    let item = try await importAgentFile(path: path, request: request, library: library)
                    if item["status"] as? String != "failed" { acceptedAny = true }
                    items.append(item)
                } catch let error as AgentImportError {
                    items.append(["path": path, "status": "failed", "errorCode": error.code, "message": error.message])
                } catch {
                    items.append(["path": path, "status": "failed", "errorCode": "import_failed", "message": error.localizedDescription])
                }
            }
            message = acceptedAny ? "导入请求已处理，请按 recordingId 查询状态。" : "没有文件导入成功。"
        } catch let error as AgentImportError {
            message = error.message
            items = rawRequest.paths.map { ["path": $0, "status": "failed", "errorCode": error.code, "message": error.message] }
        } catch {
            message = error.localizedDescription
            items = rawRequest.paths.map { ["path": $0, "status": "failed", "errorCode": "invalid_request", "message": error.localizedDescription] }
        }
        TalkTuckControlQueue.complete(id: command.id, root: agentDataURL, result: message, accepted: acceptedAny, details: ["items": items])
        if acceptedAny { startNextQueuedTranscription() }
    }

    private func importAgentFile(path: String, request: TalkTuckImportRequest, library: MeetingLibrary) async throws -> [String: Any] {
        let source = URL(fileURLWithPath: path)
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: source.path, isDirectory: &isDirectory) else {
            throw AgentImportError.code("file_missing", "文件不存在：\(path)")
        }
        guard !isDirectory.boolValue else { throw AgentImportError.code("not_a_file", "路径不是文件：\(path)") }
        guard FileManager.default.isReadableFile(atPath: source.path) else { throw AgentImportError.code("file_unreadable", "文件不可读取：\(path)") }
        guard let type = UTType(filenameExtension: source.pathExtension.lowercased()) else {
            throw AgentImportError.code("unsupported_format", "不支持的文件类型：\(source.lastPathComponent)")
        }
        let isAudio = type.conforms(to: .audio)
        let isVideo = type.conforms(to: .movie) || type.conforms(to: .video)
        guard isAudio || isVideo else { throw AgentImportError.code("unsupported_format", "仅支持音频或视频文件：\(source.lastPathComponent)") }
        let attributes = try? FileManager.default.attributesOfItem(atPath: source.path)
        let byteSize = (attributes?[.size] as? NSNumber)?.int64Value ?? 0
        guard byteSize > 0 else { throw AgentImportError.code("empty_file", "文件为空：\(source.lastPathComponent)") }
        guard byteSize <= 10 * 1024 * 1024 * 1024 else { throw AgentImportError.code("file_too_large", "文件超过 10 GB 上限：\(source.lastPathComponent)") }

        let hash = try await Task.detached(priority: .utility) { try AgentImportSupport.sha256(ofFile: source) }.value
        let existingMatch: MeetingRecord? = {
            if let externalID = request.externalID, let match = history.first(where: { $0.importedMedia?.externalID == externalID }) { return match }
            return history.first(where: { $0.importedMedia?.contentHash == hash })
        }()
        if !request.force, let existing = existingMatch {
            var record = existing
            var requeued = false
            if record.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
               record.status != .failed, record.status != .transcribing, record.queuedTranscriptionAt == nil {
                record.queuedTranscriptionAt = Date()
                try? update(record)
                requeued = true
            }
            return ["path": path, "status": "existing", "recordingId": record.id.uuidString, "requeued": requeued]
        }

        var temporaryAudio: URL?
        let importURL: URL
        let mediaKind: String
        if isVideo {
            mediaKind = "video"
            let extracted = try await AgentImportSupport.extractAudioTrack(from: source)
            importURL = extracted
            temporaryAudio = extracted
        } else {
            mediaKind = "audio"
            importURL = source
        }
        defer { if let temporaryAudio { try? FileManager.default.removeItem(at: temporaryAudio) } }

        var record = MeetingRecord(title: request.title ?? source.deletingPathExtension().lastPathComponent, language: request.language ?? language, status: .recorded)
        record.source = .imported
        record.queuedTranscriptionAt = Date()
        record.importedMedia = ImportedMedia(originalFileName: source.lastPathComponent, mediaKind: mediaKind, contentHash: hash, byteSize: byteSize,
            request: AgentTranscriptionRequest(language: request.language, hotwords: request.hotwords, context: request.context),
            sourceURL: request.sourceURL, externalID: request.externalID)
        do {
            let destination = try library.importDestination(for: record.id, source: importURL)
            do {
                let parent = destination.deletingLastPathComponent()
                try await Task.detached(priority: .utility) {
                    let fm = FileManager.default
                    try fm.createDirectory(at: parent, withIntermediateDirectories: true)
                    do { try fm.copyItem(at: importURL, to: destination) }
                    catch { try? fm.removeItem(at: destination); throw error }
                }.value
            } catch {
                try? FileManager.default.removeItem(at: destination.deletingLastPathComponent().deletingLastPathComponent())
                throw AgentImportError.code("copy_failed", "复制文件失败：\(error.localizedDescription)")
            }
            if let duration = try? await AVURLAsset(url: destination).load(.duration), duration.seconds.isFinite, duration.seconds > 0 {
                record.duration = duration.seconds
                record.audioDurations[destination.lastPathComponent] = duration.seconds
            }
            if let group = request.group {
                do { record.groupID = try ensureAgentGroup(group) }
                catch {
                    try? FileManager.default.removeItem(at: destination)
                    try? FileManager.default.removeItem(at: destination.deletingLastPathComponent().deletingLastPathComponent())
                    throw AgentImportError.code("group_failed", error.localizedDescription)
                }
            }
            do {
                try library.registerImportedAudio(destination, into: &record)
            } catch {
                try? FileManager.default.removeItem(at: destination)
                throw AgentImportError.code("library_save_failed", "写入录音库失败：\(error.localizedDescription)")
            }
        }
        publishStoredRecord(record)
        queueEvent("import-saved", id: record.id, phase: "agent-import", outcome: "queued")
        return ["path": path, "status": "queued", "recordingId": record.id.uuidString]
    }

    private static func mergedHotwords(_ base: [String], _ extra: [String]?) -> [String] {
        guard let extra, !extra.isEmpty else { return base }
        var seen = Set(base.map { $0.lowercased() })
        var result = base
        for word in extra where seen.insert(word.lowercased()).inserted { result.append(word) }
        return result
    }

    func update(_ record: MeetingRecord) throws {
        guard let library else { throw TranscriptionError.message("本地录音资料库不可用。") }
        let saved = try library.save(record)
        publishStoredRecord(saved)
    }

    func saveGeneratedSummary(recordingID: UUID, result: TextModelSummaryResult, expectedText: String) throws {
        guard let library else { throw TextModelSummaryError.noTranscript }
        var latest = try library.load(recordingID)
        guard !latest.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw TextModelSummaryError.noTranscript }
        guard latest.text == expectedText else {
            throw TextModelSummaryError.message(L10n.text("逐字稿已变化，请重新生成总结。"))
        }
        latest.summary = result.text
        latest.visualSummary = result.visual
        latest.summaryModel = result.model
        latest.summarySource = result.source
        latest.summaryFormat = result.format
        try update(latest)
    }

    private func publishStoredRecord(_ saved: MeetingRecord) {
        if let index = history.firstIndex(where: { $0.id == saved.id }) { history[index] = saved }
        else { history.insert(saved, at: 0) }
        if !agentOnboarding.seen && ((saved.id == selection && agentOnboarding.eligible(saved)) ||
            !history.contains(where: { $0.id == agentOnboardingRecordingID && agentOnboarding.eligible($0) })) {
            agentOnboardingRecordingID = agentOnboarding.eligible(saved) ? saved.id : nil
        }
    }

    func toggleStar(recordingID: UUID? = nil) {
        guard !locked, let id = recordingID ?? selection else { return }
        guard saveEdits() else { return }
        guard var record = history.first(where: { $0.id == id }) else { return }
        record.isStarred.toggle()
        do { try update(record) } catch { self.error = "保存星标失败：\(error.localizedDescription)" }
    }

    func chooseAttachment() {
        guard !locked, current != nil else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = false; panel.allowsMultipleSelection = false
        panel.message = "附件会保存本地副本，不会随转录自动发送。"
        if panel.runModal() == .OK, let url = panel.url { addAttachment(url) }
    }

    @discardableResult func addAttachment(_ url: URL) -> Bool {
        guard !locked, let library, saveEdits(), var record = current else { return false }
        do {
            _ = try library.importAttachment(url, into: &record)
            publishStoredRecord(record); return true
        } catch { self.error = "添加附件失败：\(error.localizedDescription)"; return false }
    }

    func openAttachment(_ attachment: MeetingAttachment, reveal: Bool = false) {
        guard let record = current, let stored = record.attachments.first(where: { $0.id == attachment.id }), let library else { return }
        do {
            let url = try library.attachmentURL(stored, meeting: record.id)
            guard FileManager.default.fileExists(atPath: url.path) else { throw MeetingLibraryError.missingAttachment }
            if reveal { NSWorkspace.shared.activateFileViewerSelecting([url]) }
            else if !NSWorkspace.shared.open(url) { self.error = "未找到可以打开此附件的应用，请在 Finder 中查看。" }
        } catch { self.error = "无法打开附件：\(error.localizedDescription)" }
    }

    /// 录音时的照片文件地址（Photos/<eventID>.jpg）；文件不存在时返回 nil。
    func recordingPhotoURL(for event: MeetingRecordingEvent) -> URL? {
        guard let record = current, let library, let url = try? library.recordingEventPhotoURL(event, meeting: record.id),
              FileManager.default.fileExists(atPath: url.path) else { return nil }
        return url
    }

    @discardableResult func removeAttachment(_ id: UUID) -> Bool {
        guard !locked, let library, saveEdits(), var record = current else { return false }
        do { try library.removeAttachment(id, from: &record); publishStoredRecord(record); return true }
        catch { self.error = "移除附件失败：\(error.localizedDescription)"; return false }
    }

    func scheduleSave() {
        autosave?.cancel()
        autosave = Task { [weak self] in
            do { try await Task.sleep(nanoseconds: 450_000_000); try Task.checkCancellation(); self?.saveEdits() } catch { }
        }
    }

    @discardableResult func saveEdits() -> Bool {
        autosave?.cancel(); autosave = nil
        guard var current else { return true }
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let savedTitle = cleanTitle.isEmpty ? current.title : cleanTitle
        guard current.title != savedTitle || current.text != text else { return true }
        current.title = savedTitle
        current.editFullText(text)
        do { try update(current); return true } catch { self.error = "保存失败：\(error.localizedDescription)"; return false }
    }

    func select(_ id: UUID?, saveCurrent: Bool = true) {
        if saveCurrent && !saveEdits() { return }
        let selectionChanged = selection != id
        stopPlayback()
        selection = id
        if selectionChanged { minutesStatus = ""; minutesURL = nil; minutesFeedback = nil }
        if let current, agentOnboarding.eligible(current) { agentOnboardingRecordingID = current.id }
        title = current?.title ?? ""; text = current?.text ?? ""
        // While capturing, liveText/livePartial belong to the session, not the
        // browsing selection. Historic previews are projected independently.
        if !recording { liveText = current?.previewText ?? ""; livePartial = "" }
        if !busy && !recording { transcriptPhase = current?.status == .completed ? .completed : .idle }
        if !liveText.isEmpty && !recording { liveStatus = "录音时实时结果 · 未定稿，仅供回顾" }
        playbackSegment = max(0, (current?.audioFiles.count ?? 1) - 1)
        selectPlaybackSegment(playbackSegment)
        if !recording && !busy, let message = current?.recoveryMessage { status = message }
    }

    func bindRecordingContext(to id: UUID) {
        recordingID = id; miniSessionID = id
        if recorder.state == .recording || recorder.state == .paused { activeRecordingSources = recorder.activeSources }
    }

    func returnToRecording() {
        guard let id = activeRecordingID else { showRecordingWindow(); return }
        search = ""; groupFilter = ""
        select(id)
        recordingNavigationRevision += 1
        showRecordingWindow()
    }

    func chooseAudio() {
        guard canImportAudio else { return }
        let queueWhenSelected = shouldQueueImportedAudio
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.audio, .mpeg4Audio, .mp3, .wav, .aiff, .movie, .video]
        panel.allowsMultipleSelection = true
        panel.message = L10n.text("多选音频或视频会依次转录。文件会复制到本机；登录并开启同步时，原音会自动上传。")
        if panel.runModal() == .OK { importAudioFiles(panel.urls, enqueueIfIdle: queueWhenSelected) }
    }

    private static func isImportableMedia(_ url: URL) -> Bool {
        guard let type = UTType(filenameExtension: url.pathExtension.lowercased()) else { return false }
        return type.conforms(to: .audio) || type.conforms(to: .movie) || type.conforms(to: .video)
    }

    private static func isVideoMedia(_ url: URL) -> Bool {
        guard let type = UTType(filenameExtension: url.pathExtension.lowercased()) else { return false }
        return type.conforms(to: .movie) || type.conforms(to: .video)
    }

    func importAudioFiles(_ urls: [URL], enqueueIfIdle: Bool = false) {
        guard canImportAudio else { return }
        var seen = Set<URL>()
        let files = urls.filter { seen.insert($0.standardizedFileURL).inserted }
        guard !files.isEmpty else { return }
        UsageAnalytics.shared.record("feature_use", ["feature": "import_audio"])
        for url in files { useAudio(url, enqueueIfIdle: enqueueIfIdle || files.count > 1) }
    }

    func acceptAudioDrop(_ providers: [NSItemProvider]) -> Bool {
        guard canImportAudio, !providers.isEmpty else { return false }
        let queueWhenDropped = shouldQueueImportedAudio
        Task {
            var urls: [URL] = []
            for provider in providers {
                let url: URL? = await withCheckedContinuation { continuation in
                    _ = provider.loadObject(ofClass: URL.self) { url, _ in continuation.resume(returning: url) }
                }
                if let url, url.isFileURL, Self.isImportableMedia(url) {
                    urls.append(url)
                }
            }
            importAudioFiles(urls, enqueueIfIdle: queueWhenDropped)
            if urls.count != providers.count {
                UsageAnalytics.shared.record("feature_error", ["feature": "import_audio", "reason": "invalid_format"])
                error = "部分文件无法导入，请选择可读取的音频或视频文件。"
            }
        }
        return true
    }

    func reportRecoverableError(_ message: String, retry: @escaping () -> Void) {
        error = message
        errorMeetingID = selection
        errorRetry = retry
    }

    func retryLastError() {
        guard let retry = errorRetry else { return }
        guard selection == errorMeetingID else { error = "当前录音已改变，请返回原录音后重试。"; return }
        guard !locked && !syncing else { error = "已有任务正在进行，请等待完成后再重试。"; return }
        error = nil
        retry()
    }

    func useAudio(_ url: URL, enqueueIfIdle: Bool = false) {
        guard canImportAudio, let library, saveEdits() else { return }
        let shouldEnqueue = enqueueIfIdle || shouldQueueImportedAudio
        var isDirectory: ObjCBool = false
        guard url.isFileURL, FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), !isDirectory.boolValue else {
            UsageAnalytics.shared.record("feature_error", ["feature": "import_audio", "reason": "invalid_format"])
            reportRecoverableError("导入失败：\(MeetingLibraryError.missingAudio.localizedDescription)") { [weak self] in self?.useAudio(url, enqueueIfIdle: shouldEnqueue) }
            return
        }
        var record = MeetingRecord(title: url.deletingPathExtension().lastPathComponent, language: language, status: .recorded)
        if shouldEnqueue { record.queuedTranscriptionAt = Date() }
        record.source = .imported
        // 视频作为入口格式，只把音轨导出成库内统一的 m4a，不保存视频画面。
        let isVideo = Self.isVideoMedia(url)
        let destinationSource = isVideo ? URL(fileURLWithPath: "import.m4a") : url
        let destination: URL
        do { destination = try library.importDestination(for: record.id, source: destinationSource) }
        catch {
            UsageAnalytics.shared.record("feature_error", ["feature": "import_audio", "reason": "storage_failed"])
            reportRecoverableError("导入失败：\(error.localizedDescription)") { [weak self] in self?.useAudio(url, enqueueIfIdle: shouldEnqueue) }
            return
        }
        let securityScoped = url.startAccessingSecurityScopedResource()
        let predecessor = importTail
        let importStart = DispatchTime.now().uptimeNanoseconds
        queueEvent("import-accepted", id: record.id, phase: "import", outcome: record.queuedTranscriptionAt == nil ? "direct" : "queued")
        let copy = copyImportedAudio
        let originalSelection = selection
        importingAudioCount += 1
        if record.queuedTranscriptionAt != nil { queuedImportCount += 1 }
        Self.importLog.info("import_queued version=1")
        importTail = Task { [self] in
            if let predecessor { await predecessor.value }
            queueEvent("copy-start", id: record.id, phase: "copy", outcome: "started", elapsed: QueueDiagnostics.elapsed(since: importStart))
            let copyStart = DispatchTime.now().uptimeNanoseconds
            defer {
                if securityScoped { url.stopAccessingSecurityScopedResource() }
                importingAudioCount -= 1
                if record.queuedTranscriptionAt != nil { queuedImportCount -= 1 }
            }
            do {
                try await Task.detached(priority: .utility) {
                    if isVideo {
                        let extracted = try await AgentImportSupport.extractAudioTrack(from: url)
                        defer { try? FileManager.default.removeItem(at: extracted) }
                        try copy(extracted, destination)
                    } else {
                        try copy(url, destination)
                    }
                }.value
                do { try library.registerImportedAudio(destination, into: &record) }
                catch { try? FileManager.default.removeItem(at: destination); throw error }
                publishStoredRecord(record)
                Self.importLog.info("import_saved version=1 queued=\(record.queuedTranscriptionAt != nil)")
                queueEvent("import-saved", id: record.id, phase: "copy-and-save", outcome: record.queuedTranscriptionAt == nil ? "direct" : "queued", elapsed: QueueDiagnostics.elapsed(since: copyStart))
                if record.queuedTranscriptionAt == nil { queueDiagnosticIDs.removeValue(forKey: record.id) }
                if !locked && selection == originalSelection {
                    select(record.id)
                    pendingImportedRecordingID = record.id
                    status = "音频已保存在录音资料库，可以开始转录"
                }
                let id = record.id
                Task {
                    if let duration = try? await AVURLAsset(url: destination).load(.duration), duration.seconds.isFinite,
                       var latest = history.first(where: { $0.id == id }) {
                        latest.duration = duration.seconds
                        do { try update(latest); if selection == id { playbackDuration = duration.seconds } }
                        catch { self.error = error.localizedDescription }
                    }
                }
                if record.queuedTranscriptionAt == nil {
                    if !locked { transcribe(recordingID: id) }
                } else {
                    startNextQueuedTranscription()
                }
            } catch {
                Self.importLog.error("import_failed version=1 category=copy_or_save")
                queueEvent("import-failed", id: record.id, phase: "import", outcome: "copy-or-save-failed", elapsed: QueueDiagnostics.elapsed(since: copyStart))
                UsageAnalytics.shared.record("feature_error", ["feature": "import_audio", "reason": KeyConfigAnalytics.featureErrorReason(error)])
                queueDiagnosticIDs.removeValue(forKey: record.id)
                reportRecoverableError("导入失败：\(error.localizedDescription)") { [weak self] in self?.useAudio(url, enqueueIfIdle: shouldEnqueue) }
            }
        }
    }

    /// Tests and graceful shutdown can wait for all imports accepted so far.
    func waitForAudioImports() async { await importTail?.value }

    /// 云端转写需要真实音频文件；分段归档先导出为缓存 m4a，普通录音直接上传原文件。
    private static func prepareCloudAudio(url: URL, recordingID: UUID) async throws -> URL {
        guard url.lastPathComponent == "final.manifest.json" else { return url }
        let manifest = try JSONDecoder().decode(BalancedRecordingManifest.self, from: Data(contentsOf: url))
        guard manifest.recordingID == recordingID || FileManager.default.fileExists(atPath: url.path) else {
            throw MeetingLibraryError.missingAudio
        }
        let cacheRoot = try CanonicalAudioExport.defaultCacheRoot()
        return try await Task.detached(priority: .utility) {
            try CanonicalAudioExport.prepare(manifestURL: url, recordingID: manifest.recordingID,
                                             cacheRoot: cacheRoot, isCancelled: { false }, progress: { _ in })
        }.value
    }

    func transcribe(recordingID targetID: UUID? = nil) {
        let target = targetID.flatMap { id in history.first { $0.id == id } } ?? (targetID == nil ? current : nil)
        speechModels.refresh()
        let cloudSpeech = CloudSpeechTranscriber.activeProvider()
        guard cloudSpeech != nil || model != nil else {
            if let target { queueEvent("transcription-blocked", id: target.id, phase: "preflight", outcome: "model-unavailable") }
            showModelDownload = true; return
        }
        guard !locked, var record = target, let library else { return }
        let localModel = cloudSpeech == nil ? model : nil
        let localExecutable = cloudSpeech == nil ? ASRResources.executable("qwen-asr") : nil
        if cloudSpeech == nil {
            guard localModel != nil else {
                queueEvent("transcription-blocked", id: record.id, phase: "preflight", outcome: "model-unavailable")
                showModelDownload = true; return
            }
            guard localExecutable != nil else {
                queueEvent("transcription-blocked", id: record.id, phase: "preflight", outcome: "engine-unavailable")
                error = "安装包缺少转录引擎。"; return
            }
            guard runtimeChecked else {
                pendingRequest = record.id
                checkRuntime()
                return
            }
            if let issue = runtimeIssue {
                queueEvent("transcription-blocked", id: record.id, phase: "preflight", outcome: "engine-incompatible")
                error = issue; return
            }
        }
        guard saveEdits() else { queueEvent("transcription-blocked", id: record.id, phase: "save", outcome: "save-failed"); return }
        if selection == record.id { stopPlayback() }
        record = history.first(where: { $0.id == record.id }) ?? record
        let id = record.id
        // A capture ID is also present on plain deferred recordings. Keep the
        // queue marker until a worker actually takes ownership of the record.
        if resumeProgressiveIfPresent(record) { return }
        if record.recordingSessionMode == .continuous && !record.continuousSegmentFiles.isEmpty {
            retryContinuousSegments(record)
            return
        }
        let appending = !record.pendingAudioFiles.isEmpty
        let files = appending ? record.pendingAudioFiles : record.audioFiles
        let urls: [URL]
        do {
            let all = try library.audioURLs(for: record)
            urls = try files.map { file in
                guard let index = record.audioFiles.firstIndex(of: file) else { throw MeetingLibraryError.missingAudio }
                return all[index]
            }
            guard !urls.isEmpty, urls.allSatisfy({ FileManager.default.isReadableFile(atPath: $0.path) }) else { throw MeetingLibraryError.missingAudio }
        } catch {
            if record.queuedTranscriptionAt != nil {
                record.queuedTranscriptionAt = nil; record.status = .failed
                record.recoveryMessage = "音频不可用，转录未开始；请检查音频后重试。"
                do { try update(record); Self.importLog.error("queue_failed version=1 category=invalid_audio"); startNextQueuedTranscription() }
                catch { self.error = error.localizedDescription }
            } else {
                queueEvent("transcription-blocked", id: record.id, phase: "preflight", outcome: "audio-unavailable")
                self.error = error.localizedDescription
            }
            return
        }
        let wasQueued = record.queuedTranscriptionAt != nil
        let wasRetry = record.status == .failed || record.status == .interrupted
        let request = record.importedMedia?.request
        let personalHotwords = hotwords.words
        let selectedLanguage = request?.language ?? record.language
        let selectedHotwords = Self.mergedHotwords(personalHotwords, request?.hotwords)
        let meetingTitle = record.title
        let priorText = String(record.text.suffix(1800))
        let preview = String(record.previewText.suffix(2000))
        var initialHotwordContext = meetingTitle + "\n" + priorText
        if let context = request?.context, !context.isEmpty { initialHotwordContext = context + "\n" + initialHotwordContext }
        record.language = selectedLanguage
        record.appliedTranscription = AppliedTranscriptionOptions(language: selectedLanguage, personalHotwordCount: personalHotwords.count,
            requestHotwordCount: request?.hotwords?.count ?? 0, contextProvided: !(request?.context?.isEmpty ?? true))
        record.status = .transcribing; record.recoveryMessage = nil; record.queuedTranscriptionAt = nil
        do { try update(record) }
        catch { queueEvent("transcription-blocked", id: id, phase: "save", outcome: "save-failed"); self.error = error.localizedDescription; return }
        transcriptionRecordingID = id
        transcriptionDiagnosticStart = DispatchTime.now().uptimeNanoseconds
        queueEvent("transcription-start", id: id, phase: "recognition", outcome: wasQueued ? "dequeued" : (wasRetry ? "retry" : "requested"))
        busy = true; elapsed = 0; transcriptPhase = .recognizing
        let generation = UUID(); transcriptionGeneration = generation
        offlineRecognitionProgress = nil; offlineProgressFileIndex = nil; offlineProgressMilestone = 0
        status = cloudSpeech == nil ? "正在本地识别…" : "正在\(cloudSpeech!.provider.title)云端识别…"
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in if let self, self.busy && !self.recording && !self.preparing { self.elapsed += 1 } }
        }
        let engine = TranscriptionEngine(); self.engine = engine
        let selectedCorrections = hotwords.corrections
        let allowParaformerFallback = true
        let analyticsEngine = cloudSpeech == nil ? "local" : "cloud"
        let analyticsProvider = cloudSpeech?.provider.rawValue ?? "on_device"
        let analyticsKeyMode = cloudSpeech?.provider.analyticsKeyMode ?? "local"
        task = Task { [self] in
            let start = Date()
            var textCommitted = false
            do {
                // 录音入口仅运行语音识别模型。
                try Task.checkCancellation()
                var outputs: [TranscriptionOutput] = []
                var durations: [Double] = []
                for (index, url) in urls.enumerated() {
                    try Task.checkCancellation()
                    offlineRecognitionProgress = nil; offlineProgressFileIndex = index; offlineProgressMilestone = 0
                    if let cloud = cloudSpeech {
                        status = "正在准备第 \(index + 1)/\(urls.count) 段录音的云端识别…"
                        let prepared = try await Self.prepareCloudAudio(url: url, recordingID: id)
                        let duration = try await Task.detached(priority: .utility) { try CaptureRecovery.audioDuration(prepared) }.value
                        guard duration.isFinite, duration >= 0 else { throw TranscriptionError.message("录音时长无效。") }
                        let channels = await Task.detached(priority: .utility) {
                            (try? Int(AVAudioFile(forReading: prepared).fileFormat.channelCount)) ?? 1
                        }.value
                        let transcript = try await CloudSpeechTranscriber.transcribe(
                            provider: cloud.provider, values: cloud.values, region: cloud.region, model: cloud.model,
                            language: selectedLanguage, channelCount: channels, duration: duration, audio: prepared,
                            onProgress: { [weak self] message in
                                Task { @MainActor [weak self] in
                                    guard let self, self.transcriptionGeneration == generation, self.busy, self.transcriptPhase == .recognizing else { return }
                                    self.status = message + " · 第 \(index + 1)/\(urls.count) 段录音"
                                }
                            })
                        try Task.checkCancellation()
                        outputs.append(CloudSpeechOutputBuilder.build(transcript))
                        durations.append(duration)
                    } else {
                        status = "正在本地识别第 \(index + 1)/\(urls.count) 段录音…"
                        guard let model = localModel, let executable = localExecutable else {
                            throw TranscriptionError.message("安装包缺少转录引擎。")
                        }
                        let duration = try await Task.detached(priority: .utility) { try CaptureRecovery.audioDuration(url) }.value
                        guard duration.isFinite, duration >= 0 else { throw TranscriptionError.message("录音时长无效。") }
                        let output = try await withTaskCancellationHandler {
                            try await Task.detached(priority: .userInitiated) {
                                let checkpoint = library.root.appendingPathComponent("TranscriptionCheckpoints", isDirectory: true).appendingPathComponent(id.uuidString, isDirectory: true).appendingPathComponent(String(index), isDirectory: true)
                                let relevant = ConfirmedVocabulary.hints(selectedHotwords, title: meetingTitle, prior: priorText,
                                                                         preview: preview, language: selectedLanguage, corrections: selectedCorrections)
                                return try engine.transcribeBatch(audio: url, model: model, executable: executable, language: selectedLanguage, hotwords: relevant, context: initialHotwordContext, windowSeconds: ASRWindowPolicy.alignableRecognitionSeconds(ASRWindowPolicy.load(language: selectedLanguage).offlineSeconds), initialOverlapSeconds: ASRWindowPolicy.load(language: selectedLanguage).overlapSeconds, recoverRepeatedOutput: true, checkpointDirectory: checkpoint, allowParaformerFallback: allowParaformerFallback, onProgress: { [weak self] progress in
                                    DispatchQueue.main.async {
                                        guard let self, self.transcriptionGeneration == generation, self.offlineProgressFileIndex == index, self.busy, self.transcriptPhase == .recognizing else { return }
                                        self.offlineRecognitionProgress = progress
                                        if progress.totalSeconds == 0 { self.offlineProgressMilestone = 0 }
                                        else if !progress.unavailable {
                                            let milestone = min(4, Int(progress.processedSeconds / progress.totalSeconds * 4))
                                            if milestone > self.offlineProgressMilestone {
                                                self.offlineProgressMilestone = milestone
                                                self.queueEvent("recognition-progress", id: id, phase: "recognition", outcome: "audio-\(milestone * 25)-percent", elapsed: self.transcriptionDiagnosticStart.map { QueueDiagnostics.elapsed(since: $0) })
                                            }
                                        }
                                    }
                                })
                            }.value
                        } onCancel: { engine.cancel() }
                        outputs.append(output); durations.append(duration)
                    }
                }
                try Task.checkCancellation()
                offlineRecognitionProgress = nil; offlineProgressFileIndex = nil
                guard outputs.contains(where: { !$0.text.isEmpty }) else { throw TranscriptionError.message("未识别到语音。请检查音频是否有清晰人声。") }
                saveEdits()
                var latest = try library.load(id)
                guard latest.text == record.text, latest.audioFiles == record.audioFiles else {
                    throw TranscriptionError.message("录音或正文已更改，未覆盖已有内容。")
                }
                if !appending && !latest.text.isEmpty {
                    latest.previousTranscript = TranscriptRevision(latest)
                    latest.originalRecognitionCandidates = []
                }
                try MeetingRecordingAppend.apply(outputs: outputs.map { $0.readingFallback(hotwords: selectedHotwords) }, files: files, durations: durations, appending: appending, to: &latest)
                latest.language = selectedLanguage
                if let cloud = cloudSpeech {
                    latest.transcriptOrigin = .remote
                    latest.transcriptionEngine = cloud.provider.title + " · " + cloud.model
                    latest.speakerAnalysisStatus = .completed
                    latest.speakerAnalysisMessage = latest.transcriptParagraphs.contains { !$0.speakerIDs.isEmpty }
                        ? "云端转写已完成，已标注说话人与时间。"
                        : "云端转写已完成；该服务未返回说话人。"
                } else {
                    latest.transcriptionEngine = MeetingRecordingAppend.engineName(existing:record.transcriptionEngine,appending:appending,hasExistingText:!record.text.isEmpty,outputs:outputs)
                    latest.speakerAnalysisStatus = .processing
                    latest.speakerAnalysisMessage = "正文已保存，正在区分发言人。"
                }
                latest.seconds = Date().timeIntervalSince(start); latest.status = .completed
                try update(latest)
                textCommitted = true
                queueEvent("transcript-saved", id: id, phase: "save", outcome: "success")
                if selection == id { text = latest.text }
                var failures = 0
                if cloudSpeech == nil {
                    for (index, url) in urls.enumerated() where !outputs[index].text.isEmpty {
                        try Task.checkCancellation()
                        guard let model = localModel, let executable = localExecutable else { break }
                        do {
                            let base = outputs[index]
                            let rows = try await withTaskCancellationHandler {
                                try await Task.detached(priority: .userInitiated) {
                                    try engine.analyzeSpeakers(audio: url, model: model, executable: executable, transcript: base, language: selectedLanguage, hotwords: selectedHotwords,
                                        onPhase: { [weak self] phase in
                                            Task { @MainActor in
                                                guard let self, self.transcriptionGeneration == generation else { return }
                                                self.transcriptPhase = phase
                                                self.status = (phase == .diarizing ? "正在区分发言人" : "正在对齐发言人与文字") + " · 第 \(index + 1)/\(urls.count) 段录音 · 正文已保存"
                                            }
                                        })
                                }.value
                            } onCancel: { engine.cancel() }
                            try Task.checkCancellation()
                            saveEdits()
                            var analyzed = try library.load(id)
                            try MeetingRecordingAppend.applySpeakerParagraphs(rows, base: base, file: files[index], to: &analyzed)
                            try update(analyzed)
                        } catch is CancellationError { throw CancellationError() }
                        catch {
                            failures += 1
                            var analyzed = try library.load(id)
                            analyzed.speakerAnalysisMessage = "部分发言人分析未完成，正文已保存。" + String(error.localizedDescription.prefix(220))
                            try update(analyzed)
                        }
                    }
                }
                saveEdits()
                var analyzed = try library.load(id)
                // Speaker analysis validates the raw ASR text. Normalize
                // only the newly transcribed audio after that check.
                TechnicalSpellings(selectedHotwords).apply(to: &analyzed, files: Set(files))
                let named = await applyVoiceprintNames(analyzed)
                analyzed = named.record
                let voiceprintNamedCount = named.count
                if cloudSpeech != nil {
                    let hasSpeakers = analyzed.transcriptParagraphs.contains { !$0.speakerIDs.isEmpty }
                    analyzed.speakerAnalysisStatus = .completed
                    analyzed.speakerAnalysisMessage = hasSpeakers
                        ? "云端转写已完成，已标注说话人与时间。"
                        : "云端转写已完成；该服务未返回说话人。"
                } else {
                    let hasLegacy = analyzed.transcriptParagraphs.contains { $0.start == nil && $0.audioFile == nil }
                    let hasPendingTiming = analyzed.transcriptParagraphs.contains { $0.start == nil && $0.audioFile != nil }
                    let hasEstimated = analyzed.transcriptParagraphs.contains { $0.timingEstimated == true }
                    analyzed.speakerAnalysisStatus = failures == 0 && !hasLegacy && !hasPendingTiming && !hasEstimated ? .completed : .partial
                    if failures == 0 { analyzed.speakerAnalysisMessage = hasPendingTiming ? "部分文字时间待对齐，正文与已确认的发言人已保留。" : hasEstimated ? "部分时间戳为按上下文估算，正文与已确认的发言人已保留。" : hasLegacy ? "新增录音已分人；原有正文需重新识别后才能分人。" : "最多区分4位发言人；续录标签独立，可手动改名或合并。重叠与不确定片段请核对。" }
                }
                analyzed.seconds = Date().timeIntervalSince(start)
                try update(analyzed)
                if selection == id { text = analyzed.text }
                queueEvent("transcription-finished", id: id, phase: "analysis", outcome: analyzed.speakerAnalysisStatus == .completed ? "success" : "partial", elapsed: transcriptionDiagnosticStart.map { QueueDiagnostics.elapsed(since: $0) })
                UsageAnalytics.shared.record("transcription_end", ["outcome": "success", "engine": analyticsEngine, "provider": analyticsProvider, "key_mode": analyticsKeyMode])
                transcriptPhase = .completed
                let finishedLabel = cloudSpeech != nil ? "云端转写完成" : (appending && latest.audioFiles.count > 1 ? "续录转写已追加" : "转录完成")
                let voiceprintSuffix = voiceprintNamedCount > 0 ? " · 已按声纹匹配 \(voiceprintNamedCount) 位发言人" : ""
                status = "\(finishedLabel) · 用时 \(Int(analyzed.seconds)) 秒\(voiceprintSuffix) · 已保存到本机"

            } catch is CancellationError {
                queueEvent("transcription-finished", id: id, phase: textCommitted ? "analysis" : "recognition", outcome: "cancelled", elapsed: transcriptionDiagnosticStart.map { QueueDiagnostics.elapsed(since: $0) })
                UsageAnalytics.shared.record("transcription_end", ["outcome": "cancelled", "engine": analyticsEngine, "provider": analyticsProvider, "key_mode": analyticsKeyMode])
                if textCommitted {
                    saveEdits()
                    if var latest = try? library.load(id) {
                        latest.speakerAnalysisStatus = .cancelled; latest.speakerAnalysisMessage = "已取消发言人分析，正文和音频已保存。"
                        try? update(latest)
                    }
                    transcriptPhase = .completed
                    status = "已取消发言人分析 · 转录正文已保存"
                } else {
                    finishFailedTranscription(id: id, cancelled: true); transcriptPhase = .idle
                    status = "已取消转录，音频和已有文本已保留"
                }
            } catch {
                queueEvent("transcription-finished", id: id, phase: textCommitted ? "analysis" : "recognition", outcome: "failed", elapsed: transcriptionDiagnosticStart.map { QueueDiagnostics.elapsed(since: $0) })
                UsageAnalytics.shared.record("transcription_end", ["outcome": textCommitted ? "success" : "failed", "engine": analyticsEngine, "provider": analyticsProvider, "key_mode": analyticsKeyMode])
                if textCommitted {
                    saveEdits()
                    if var latest = try? library.load(id) {
                        latest.speakerAnalysisStatus = .failed; latest.speakerAnalysisMessage = "发言人分析未完成，正文已保存。"
                        try? update(latest)
                    }
                    transcriptPhase = .completed
                    status = "转录已保存，发言人分析未完成"
                } else {
                    finishFailedTranscription(id: id, cancelled: false); transcriptPhase = .failed
                    let message = cloudSpeech.map { CloudSpeechProbe.message(for: error, provider: $0.provider) } ?? error.localizedDescription
                    reportRecoverableError(message.isEmpty ? "语音识别失败，请重试。" : message) { [weak self] in self?.transcribe(recordingID: id) }
                    errorMeetingID = id
                    status = "转录失败，可重试"
                }
            }
            transcriptionGeneration = nil
            offlineRecognitionProgress = nil; offlineProgressFileIndex = nil
            timer?.invalidate(); timer = nil; busy = false; self.engine = nil; task = nil
            transcriptionRecordingID = nil
            transcriptionDiagnosticStart = nil
            if history.first(where: { $0.id == id })?.status != .failed { queueDiagnosticIDs.removeValue(forKey: id) }
            if textCommitted, let completed = try? library.load(id) { hotwords.extractIfEnabled(from: completed.text, title: completed.title, currentID: completed.id) }
            startNextQueuedTranscription()
        }
    }

    func startNextQueuedTranscription() {
        guard !locked, let library else { return }
        if runtimeChecked, let id = pendingRequest {
            pendingRequest = nil
            if history.contains(where: { $0.id == id }) { transcribe(recordingID: id) }
            guard !locked else { return }
        }
        while var next = history.filter({ $0.queuedTranscriptionAt != nil }).min(by: {
            ($0.queuedTranscriptionAt ?? .distantFuture, $0.id.uuidString) < ($1.queuedTranscriptionAt ?? .distantFuture, $1.id.uuidString)
        }) {
            do {
                let urls = try library.audioURLs(for: next)
                guard !urls.isEmpty, urls.allSatisfy({ FileManager.default.isReadableFile(atPath: $0.path) }) else {
                    throw MeetingLibraryError.missingAudio
                }
            } catch {
                next.queuedTranscriptionAt = nil; next.status = .failed
                next.recoveryMessage = "音频不可用，转录未开始；请检查音频后重试。"
                do { try update(next) }
                catch { self.error = error.localizedDescription; return }
                Self.importLog.error("queue_failed version=1 category=invalid_audio")
                queueEvent("queue-failed", id: next.id, phase: "preflight", outcome: "audio-unavailable")
                continue
            }
            // A missing shared model or engine pauses the whole queue, without misclassifying every recording as failed.
            let cloud = CloudSpeechTranscriber.activeProvider()
            guard cloud != nil || speechModels.ready else { queueEvent("queue-wait", id: next.id, phase: "preflight", outcome: "model-unavailable"); return }
            if cloud == nil {
                guard runtimeChecked else { checkRuntime(); return }
            }
            transcribe(recordingID: next.id)
            return
        }
    }

    private func finishFailedTranscription(id: UUID, cancelled: Bool) {
        guard var record = history.first(where: { $0.id == id }) else { return }
        record.status = cancelled ? .recorded : .failed
        do { try update(record) } catch { self.error = error.localizedDescription }
    }
    func cancel() { task?.cancel(); finishingSession?.cancel() }

    func toggleRecording() {
        guard !quitting, !preparing else { return }
        if recording {
            // 用户手动结束录音：让自动录制进入「等麦克风释放」的静默状态，避免立刻又起一段。
            autoRecord.noteManualRecordingChange(isRecording: false)
            autoRecordStartedRecording = false
            finishRecording(); return
        }
        autoRecord.noteManualRecordingChange(isRecording: true)
        autoRecordStartedRecording = false
        startRecording(continuing: false)
    }

    // MARK: 自动录制

    private func configureAutoRecord() {
        autoRecord.onStart = { [weak self] meeting in self?.beginAutoRecording(meeting) ?? false }
        autoRecord.onStop = { [weak self] in self?.endAutoRecording() }
    }

    /// 用户在右上角提醒里确认开始：起一段「麦克风 + 系统声音」的录音。
    /// 没有屏幕录制权限时降级为只录麦克风并留下说明，不能因为一次权限提示就整段丢失。
    @discardableResult
    func beginAutoRecording(_ meeting: DetectedMeeting) -> Bool {
        guard canStartNewRecording, !recording, !locked else { return false }
        let mode: MeetingRecordingMode = screenCaptureGranted ? .meeting : .microphone
        autoRecord.note(mode == .meeting
            ? L10n.format("已为 {0} 开始录音（麦克风 + 系统声音）", meeting.displayName)
            : L10n.text("没有屏幕录制权限，本次录音只录麦克风；到系统设置授权后即可同时录到对方的声音。"))
        let stamp = Date().formatted(Date.FormatStyle(date: .numeric, time: .shortened).locale(L10n.locale))
        autoRecordStartedRecording = true
        startRecording(continuing: false, mode: mode, title: meeting.displayName + " " + stamp)
        return true
    }

    /// 会议结束：只结束自动发起的那一段，不碰用户手动开始的录音。
    func endAutoRecording() {
        guard recording, autoRecordStartedRecording else { return }
        finishRecording()
    }

    func continueRecording() {
        guard !locked, !syncing, let record = current, let library else { return }
        guard saveEdits() else { return }
        let audio: [URL]
        do { audio = try library.audioURLs(for: record) }
        catch { self.error = error.localizedDescription; return }
        recoveryBusy = true
        recoveryTask = Task {
            do {
                let worker = Task.detached(priority: .utility) {
                    try CaptureRecovery.scan(meetingID: record.id, meetingDirectory: library.directory(for: record.id),
                        managedAudio: audio, importedSessions: record.importedCaptureSessions)
                }
                let scan = try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
                try Task.checkCancellation()
                recoveryBusy = false; recoveryTask = nil
                guard current?.id == record.id else { return }
                guard scan.warnings.isEmpty else {
                    error = "部分中断录音尚未恢复，请先检查原轨：" + scan.warnings.joined(separator: "；"); return
                }
                if let candidate = scan.candidates.first { recoverCapture(candidate, continueAfterSaving: true) }
                else { startRecording(continuing: true) }
            } catch {
                recoveryBusy = false; recoveryTask = nil
                self.error = "继续录音前检查未完成：" + error.localizedDescription
            }
        }
    }

    /// 在开始新会话前固定处理策略；录音中不因窗口或设置变化关闭ASR。
    func prepareLiveRecording() {
        guard !locked else { return }
        liveEnabled = TranscriptionLanguage(rawValue:language)?.supportsLivePreview == true
        expandedRealtime = false; pendingLivePresentation = nil
        lastLivePresentation = .distantPast; lastLiveSave = .distantPast
    }

    private func captureDeferral() -> String? {
        if !speechModels.ready { return "正在保存原音，模型就绪后自动转录。" }
        if busy || continuousProcessing { return "正在保存原音，停止后排队转录。" }
        guard model != nil, ASRResources.executable("qwen-asr") != nil else {
            return "正在保存原音，修复转录引擎后可转录。"
        }
        guard runtimeChecked else {
            checkRuntime()
            return "正在保存原音，转录引擎就绪后自动转录。"
        }
        if runtimeIssue != nil { return "正在保存原音，修复转录引擎后可转录。" }
        return nil
    }

    private func startRecording(continuing: Bool, mode: MeetingRecordingMode? = nil, title: String? = nil) {
        // 自动录制会临时指定「麦克风 + 系统声音」，不覆盖用户自己在界面里选的录音模式。
        let effectiveMode = mode ?? recordingMode
        guard canStartNewRecording, !continuing || !locked, let library, saveEdits() else { return }
        speechModels.refresh()
        if continuing && current == nil { return }
        // Preserve legacy continuous-recording recovery; all new recordings share one pipeline.
        activeRecordingSessionMode = continuing ? (current?.recordingSessionMode ?? .conference) : .conference
        if effectiveMode.needsMicrophone {
            do { try MeetingRecorder.requireMicrophone() }
            catch { self.error = error.localizedDescription; return }
        }
        prepareLiveRecording()
        deferredTranscriptionReason = captureDeferral()
        liveEnabled = deferredTranscriptionReason == nil && TranscriptionLanguage(rawValue:continuing ? (current?.language ?? language) : language)?.supportsLivePreview == true
        error = nil
        if !continuousProcessing {
            continuousSegments = []
            continuousMeetingID = nil
            continuousProcessingCount = 0
        }
        continuousSegmenter = nil
        recordingIssue = nil; liveLevels = [Float](repeating: 0, count: 72)
        clearRecordingRecoveryNotices()
        if finishingSession == nil {
            progressiveSession?.cancel(); progressiveSession = nil; progressiveGeneration = nil
            progressiveBase = nil; progressiveAudioFile = nil
        }
        progressiveCompletedBatches = 0; progressiveFinalizedThrough = 0; progressiveIssue = nil
        stopPlayback(); preparing = true
        Task { [self] in
            var record = continuing ? current! : MeetingRecord(title: title ?? (L10n.text("录音 ") + Date().formatted(Date.FormatStyle(date: .numeric, time: .shortened).locale(L10n.locale))), language: language, status: .recording)
            let original = record
            do {
                recordingBaseDuration = record.duration
                if activeRecordingSessionMode == .continuous {
                    let directory = library.directory(for: record.id).appendingPathComponent("Capture/Segments")
                    continuousSegments = ContinuousRecordingQueue.pending(try ContinuousRecordingQueue.load(directory), record: record)
                }
                record.recordingSessionMode = activeRecordingSessionMode
                record.status = .recording; record.recoveryMessage = nil
                try update(record)
                bindRecordingContext(to: record.id)
                if activeRecordingSessionMode == .continuous { continuousMeetingID = record.id }
                miniSessionID = record.id
                select(record.id)
                // Existing legacy chapter recordings retain their recovery path.
                // All new sessions/profiles use one incremental finalizer.
                if deferredTranscriptionReason == nil && record.continuousSegmentFiles.isEmpty { prepareProgressive(record) }
                startLiveTranscription(for: record.id)
                let directory = library.directory(for: record.id).appendingPathComponent("Capture", isDirectory: true)
                let segmentDirectory = directory.appendingPathComponent("Segments", isDirectory: true)
                if activeRecordingSessionMode == .continuous && progressiveSession == nil {
                    continuousSegmenter = ContinuousRecordingSegmenter(directory: segmentDirectory, timelineOffset: recordingBaseDuration, onError: { [weak self] issue in
                        Task { @MainActor in self?.error = "持续录音切片中断，原始音轨仍在保存：\(issue.localizedDescription)" }
                    }) { [weak self] segment in
                        Task { @MainActor in self?.receiveContinuousSegment(segment) }
                    }
                }
                try await captureStarter(recorder, MeetingCaptureRequest(mode: mode ?? recordingMode, directory: directory,
                    sessionMode: activeRecordingSessionMode, meetingOffset: recordingBaseDuration, segmenter: continuousSegmenter,progressive:progressiveSession))
                activeRecordingSources = recorder.activeSources
                switchingRecordingSource = nil
                recording = true; paused = false; elapsed = 0
                status = deferredTranscriptionReason ?? "正在录音 · 实时出字、快速修正、分批定稿"
                if !continuing {
                    UsageAnalytics.shared.record("feature_use", ["feature": autoRecordStartedRecording ? "auto_record" : "record_start"])
                }
            } catch {
                liveSession?.cancel(); liveRefiner?.cancel(); liveRefiner = nil; liveSession = nil; liveGeneration = nil; recorder.onAudio = nil
                progressiveSession?.cancel(); progressiveSession = nil
                if finishingSession == nil { progressiveGeneration = nil }
                deferredTranscriptionReason = nil
                record = original
                if !continuing { record.status = .failed; record.recoveryMessage = "录音未能正常开始。" }
                do { try update(record) } catch { }
                autoRecordStartedRecording = false
                autoRecord.noteRecordingEnded()
                self.error = error.localizedDescription
                if let recorderError = error as? MeetingRecorderError, case .screenCapturePermission = recorderError { showScreenCaptureSettings = true }
                recordingID = nil
            }
            preparing = false
            if recording, activeRecordingSessionMode == .continuous { processNextContinuousSegment() }
            if !recording { processNextContinuousSegment(); startNextQueuedTranscription() }
        }
    }

    func findRecoverableAudio() {
        guard !locked, let record = current, let library else { return }
        saveEdits(); stopPlayback()
        recoveryBusy = true; recoveryCandidates = []; recoveryWarnings = []; recoveryStatus = "正在检查原轨与已保存音频…"
        let directory = library.directory(for: record.id)
        let audio: [URL]
        do { audio = try library.audioURLs(for: record) }
        catch { recoveryBusy = false; recoveryStatus = "检查未完成：" + error.localizedDescription; return }
        recoveryTask = Task {
            defer { recoveryBusy = false; recoveryTask = nil }
            let worker = Task.detached(priority: .utility) {
                try CaptureRecovery.scan(meetingID: record.id, meetingDirectory: directory, managedAudio: audio,
                                         importedSessions: record.importedCaptureSessions)
            }
            do {
                let scan = try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
                try Task.checkCancellation()
                recoveryCandidates = scan.candidates; recoveryWarnings = scan.warnings
                recoveryStatus = scan.candidates.isEmpty ? "没有尚未登记的可恢复片段；已保存的音频可直接继续转录。" : "找到 \(scan.candidates.count) 个可恢复片段，原轨会保留。"
            } catch is CancellationError { recoveryStatus = "已取消检查，原始资料保留" }
            catch { recoveryStatus = "检查未完成：" + error.localizedDescription }
        }
    }
    func recoverCapture(_ candidate: CaptureRecoveryCandidate, continueAfterSaving: Bool = false) {
        guard !locked else { return }
        guard current?.id == candidate.meetingID, let library else {
            recoveryStatus = "录音已切换或本地库不可用，请关闭后重新检查。"; return
        }
        saveEdits(); stopPlayback()
        if candidate.canonical {
            recoveryBusy = true; recoveryStatus = "正在恢复分段录音…"
            recoveryTask = Task {
                defer { recoveryBusy = false; recoveryTask = nil }
                var shouldContinue = false
                do {
                    let manifest = try await CaptureRecovery.finalizeCanonical(candidate)
                    try Task.checkCancellation()
                    var record = try library.load(candidate.meetingID)
                    let originalDuration = record.duration
                    if record.recordingSessionMode == .continuous {
                        let planning = Task.detached(priority: .utility) {
                            let context = try CanonicalCaptureContext.read(candidate.directory)
                            let base = context?.meetingOffset ?? max(0, originalDuration - candidate.duration)
                            let directory = candidate.directory.deletingLastPathComponent().appendingPathComponent("Segments")
                            let reader = try CanonicalAudioReader(manifestURL: manifest)
                            let chapters = try ContinuousRecordingQueue.recover(recordingID: candidate.id,
                                frames: reader.durationFrames, meetingOffset: base, directory: directory)
                            return (base, chapters)
                        }
                        let (base, chapters) = try await planning.value
                        try Task.checkCancellation()
                        _ = try library.importAudio(manifest, into: &record, captureSession: candidate.id, persist: false)
                        for chapter in chapters {
                            _ = try library.importAudio(chapter.url, into: &record, recordingDuration: chapter.duration, captureSession: chapter.id, timelineEnd: chapter.start + chapter.duration, persist: false)
                            if let file = record.importedCaptureSessions[chapter.id.uuidString], !record.continuousSegmentFiles.contains(file) {
                                record.continuousSegmentFiles.append(file)
                            }
                        }
                        record.duration = max(originalDuration, base + candidate.duration)
                    } else {
                        _ = try library.importAudio(manifest, into: &record, recordingDuration: candidate.duration, captureSession: candidate.id, persist: false)
                    }
                    record.status = .recorded
                    record.captureWarnings.append(contentsOf: candidate.warnings)
                    record.recoveryMessage = "录音已恢复，原始片段保留，可继续转录。"
                    record = try library.save(record); publishStoredRecord(record)
                    if selection == record.id { select(record.id, saveCurrent: false) }
                    recoveryCandidates.removeAll { $0.id == candidate.id }; recoveryStatus = "录音已恢复并保存。"
                    shouldContinue = continueAfterSaving
                } catch is CancellationError { recoveryStatus = "已取消恢复，原始片段保留" }
                catch { recoveryStatus = "恢复未完成：" + error.localizedDescription }
                if shouldContinue { recoveryBusy = false; Task { @MainActor in self.continueRecording() } }
            }
            return
        }
        let destination: URL
        do { destination = try library.recoveryDestination(for: candidate.meetingID) }
        catch { recoveryStatus = "恢复未完成：" + error.localizedDescription; return }
        recoveryBusy = true; recoveryStatus = "正在合成并保存可恢复音频…"
        recoveryTask = Task {
            defer { recoveryBusy = false; recoveryTask = nil }
            var prepared = false
            var shouldContinue = false
            let worker = Task.detached(priority: .utility) { try await CaptureRecovery.prepare(candidate, destination: destination) }
            do {
                let duration = try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
                prepared = true
                try Task.checkCancellation()
                saveEdits()
                var record = try library.load(candidate.meetingID)
                _ = try library.registerRecovery(destination, duration: duration, session: candidate.id, warnings: candidate.warnings, into: &record)
                publishStoredRecord(record)
                if selection == record.id { select(record.id, saveCurrent: false) }
                recoveryCandidates.removeAll { $0.id == candidate.id }
                recoveryStatus = "恢复音频已保存，原文和原轨保留；关闭窗口后可继续转录。"
                shouldContinue = continueAfterSaving
            } catch {
                if prepared { try? FileManager.default.removeItem(at: destination) }
                recoveryStatus = error is CancellationError ? "已取消恢复，原轨保留" : "恢复未完成，原轨保留：" + error.localizedDescription
            }
            if shouldContinue { recoveryBusy = false; Task { @MainActor in self.continueRecording() } }
        }
    }
    func cancelRecovery() { recoveryTask?.cancel(); recoveryStatus = "正在取消，请等待当前文件操作收尾…" }

    func pauseRecording() {
        guard recording, !preparing else { return }
        if paused {
            preparing = true
            Task {
                let resumed = await recorder.resumeAfterDraining()
                paused = recorder.state == .paused
                if resumed { recordingIssue = nil; recordingInterruption = nil }
                preparing = false
                status = paused ? "录音已暂停" : recordingIsMuted ? "静音录制" : "正在录音"
            }
            return
        }
        else { recorder.pause(); paused = true }
        status = paused ? "录音已暂停" : recordingIsMuted ? "静音录制" : "正在录音"
    }

    /// 中断提醒浮窗上的「立即重试 / 重试并继续」：立刻执行一次恢复尝试，失败仍会继续自动重试。
    func retryRecordingRecovery() {
        guard recording, paused, !preparing else { return }
        pauseRecording()
    }

    /// 中断提醒浮窗上的关闭：只收起提醒卡片，录音问题仍保留在录音条与主窗口里。
    func dismissRecordingInterruption() {
        recordingInterruption = nil
    }

    private func showRecordingRecoveredNotice(_ reason: CaptureRecoveryReason) {
        let message = CaptureRecoveryCopy.recoveredMessage
        recordingRecoveredNotice = message
        recordingRecoveredNoticeTask?.cancel()
        recordingRecoveredNoticeTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            guard !Task.isCancelled, let self else { return }
            if self.recordingRecoveredNotice == message { self.recordingRecoveredNotice = nil }
        }
    }

    private func clearRecordingRecoveryNotices() {
        recordingRecoveredNoticeTask?.cancel()
        recordingRecoveredNoticeTask = nil
        recordingRecoveredNotice = nil
        recordingInterruption = nil
    }

    func toggleRecordingSource(_ kind: MeetingAudioTrack.Kind) async throws {
        guard recording, !preparing, !quitting, recordingIssue == nil, switchingRecordingSource == nil else { return }
        let id = recordingID
        switchingRecordingSource = kind
        defer { if recordingID == id { switchingRecordingSource = nil } }
        do {
            try await recorder.toggleSource(kind)
            guard recordingID == id, recording, !preparing else { throw CancellationError() }
            activeRecordingSources = recorder.activeSources
            level = 0; liveLevels = [Float](repeating: 0, count: 72)
            status = paused ? "录音已暂停" : recordingIsMuted ? "静音录制" : "正在录音"
        } catch {
            guard recordingID == id, recording, !preparing else { throw CancellationError() }
            activeRecordingSources = recorder.activeSources
            throw error
        }
    }

    private func finishRecording(finalize: Bool = true, onSaved: (() -> Void)? = nil) {
        switchingRecordingSource = nil
        let wasAutoRecording = autoRecordStartedRecording
        autoRecordStartedRecording = false
        autoRecord.noteRecordingEnded()
        preparing = true; if !busy { transcriptPhase = .saving }
        Task {
            var shouldFinalize = false
            var saved = false
            var progressiveFrames:Int64?
            let stoppedID = recordingID
            do {
                let result = try await recorder.stop()
                if let segmenter = continuousSegmenter {
                    let closed = segmenter.finish()
                    for segment in closed where !continuousSegments.contains(where: { $0.id == segment.id }) {
                        receiveContinuousSegment(segment)
                    }
                    if let issue = segmenter.error {
                        recordingIssue = "持续录音切片中断：\(issue.localizedDescription)"
                    }
                }
                if let session = liveSession { liveStatus = "正在识别最后一段…"; await session.finish() }
                guard let id = recordingID, var record = history.first(where: { $0.id == id }), let library else { throw TranscriptionError.message("无法保存录音。") }
                saveEdits()
                record = history.first(where: { $0.id == id }) ?? record
                if let warning = result.warning { record.captureWarnings.append(warning) }
                if let recordingIssue, activeRecordingSessionMode == .continuous {
                    record.captureWarnings.append(recordingIssue)
                }
                if activeRecordingSessionMode == .continuous && progressiveSession == nil {
                    // 完整混音用于回放；识别队列只消费已经按边界关闭的片段，避免整段音频重复识别。
                    _ = try library.importAudio(result.audioURL, into: &record, recordingDuration: nil, captureSession: UUID(uuidString: result.audioURL.deletingLastPathComponent().lastPathComponent))
                    record.duration = max(record.duration, recordingBaseDuration + result.seconds)
                    record.status = .recorded
                } else {
                    // Persist queue membership with the first playable archive reference,
                    // even when the app closes before the models are available.
                    if deferredTranscriptionReason != nil { record.queuedTranscriptionAt = Date() }
                    _ = try library.importAudio(result.audioURL, into: &record, recordingDuration: result.seconds,
                        captureSession: UUID(uuidString: result.audioURL.deletingLastPathComponent().lastPathComponent),
                        timelineEnd: progressiveSession == nil ? nil:recordingBaseDuration+result.seconds)
                }
                if let progressiveSession,let snapshot=progressiveSession.currentSnapshot() {
                    progressiveAudioFile=record.importedCaptureSessions[snapshot.captureID.uuidString]
                    progressiveFrames=try CanonicalAudioReader(manifestURL:result.audioURL).durationFrames
                }
                if let warning = result.warning {
                    record.recoveryMessage = "已保存中断前的音频：" + warning
                    record = try library.save(record)
                }
                record = try library.save(record)
                publishStoredRecord(record)
                if let snapshot=progressiveSession?.currentSnapshot() { try applyProgressive(snapshot,complete:false) }
                if selection == id { select(id, saveCurrent: false) }
                status = result.warning == nil ? "录音已保存，可以开始转录" : "中断前音频已保存，正在处理已有录音"
                saved = true
                shouldFinalize = finalize
                UsageAnalytics.shared.record("recording_end", [
                    "outcome": "saved",
                    "duration": UsageAnalyticsSchema.durationBucket(seconds: result.seconds),
                    "auto": wasAutoRecording
                ])
            } catch {
                liveSession?.cancel()
                if finishingSession == nil { progressiveGeneration = nil }
                if let progressiveSession { await progressiveSession.cancelAndWait() }
                if let id = recordingID, var record = history.first(where: { $0.id == id }) {
                    record.status = .interrupted; record.recoveryMessage = "原始音轨已保留，可从“恢复中断录音”检查并恢复可读取片段。"
                    do { try update(record) } catch { }
                }
                self.error = error.localizedDescription; status = "原始音轨已保留，请检查录音"
                UsageAnalytics.shared.record("recording_end", ["outcome": "failed", "auto": wasAutoRecording])
            }
            flushLivePresentation()
            recording = false; preparing = false; paused = false; level = 0; recordingID = nil
            clearRecordingRecoveryNotices()
            if selection != stoppedID { liveText = current?.previewText ?? ""; livePartial = "" }
            recorder.onAudio = nil; liveRefiner?.cancel(); liveRefiner = nil; liveSession = nil; liveGeneration = nil
            let deferred = deferredTranscriptionReason != nil
            deferredTranscriptionReason = nil
            if !finalize {
                let ready = await cancelTranscriptionAndSaveForQuit()
                quitting = false
                if saved && ready { onSaved?() }
                return
            }
            if shouldFinalize {
                if let progressiveSession,let progressiveFrames,let stoppedID {
                    startProgressiveFinish(progressiveSession,id:stoppedID,frames:progressiveFrames)
                } else if activeRecordingSessionMode == .continuous {
                    status = "持续录音已保存，继续处理剩余片段"
                    processNextContinuousSegment()
                    finishContinuousIfDrained()
                } else if deferred {
                    liveStatus = ""
                    status = "原音已保存，等待转录"
                    if !busy { transcriptPhase = .idle }
                    processNextContinuousSegment()
                } else {
                    liveStatus = liveEnabled ? "实时预览已保存，正在生成完整定稿…" : "录音已保存，正在生成完整定稿…"
                    if let stoppedID { transcribe(recordingID: stoppedID) }
                }
            }
            if !saved { processNextContinuousSegment() }
            startNextQueuedTranscription()
        }
    }

    private func prepareProgressive(_ savedRecord:MeetingRecord) {
        let record=ProgressiveTranscriptCommit.normalizedBase(savedRecord)
        guard let model,let executable=ASRResources.executable("qwen-asr") else { return }
        let generation=UUID();progressiveGeneration=generation;progressiveBase=record;progressiveExpectedText=record.text
        progressiveTail=[];progressiveTailSubtitles=""
        progressiveFinalizedThrough=record.duration
        progressiveSession=ProgressiveTranscriptionSession(model:model,executable:executable,language:record.language,
            hotwords:hotwords.words,context:record.title,baseOffset:record.duration,baseRecord:record,corrections:hotwords.corrections,
            onTailReady: { [weak self] text in
                Task { @MainActor in
                    guard let self, self.progressiveGeneration == generation,
                          self.finishingSession != nil, self.transcriptionRecordingID == record.id else { return }
                    self.finalizingPreview = text
                }
            }, onUpdate:{ [weak self] snapshot in
                Task { @MainActor in
                    guard let self,self.progressiveGeneration==generation else { return }
                    self.finalizingPreview = nil
                    do { try self.applyProgressive(snapshot,complete:false);if snapshot.pendingSeams==0 { self.progressiveIssue=nil } } catch { self.error=error.localizedDescription }
                }
            },onFailure:{ [weak self] message in
                Task { @MainActor in guard let self,self.progressiveGeneration==generation else { return };self.liveStatus="分批定稿稍后重试，原音和实时文字已保留";self.progressiveIssue=message }
            })
    }

    private func applyProgressive(_ snapshot:ProgressiveSnapshot,complete:Bool) throws {
        guard let base=progressiveBase,let library else { return }
        var latest=try library.load(base.id)
        try ProgressiveTranscriptCommit.apply(snapshot,base:base,expectedText:progressiveExpectedText,
            audioFile:progressiveAudioFile,complete:complete,recording:recordingID == base.id && recording && !preparing,tail:progressiveTail,tailSubtitles:progressiveTailSubtitles,to:&latest)
        try update(latest);progressiveExpectedText=latest.text
        progressiveFinalizedThrough=base.duration+Double(snapshot.completedFrames)/16000;progressiveCompletedBatches=snapshot.jobs
        if selection==base.id { text=latest.text }
    }

    private func startProgressiveFinish(_ session:ProgressiveTranscriptionSession,id:UUID,frames:Int64) {
        finalizingPreview = nil
        finishingSession = session
        progressiveSession = nil
        busy=true;transcriptionRecordingID=id;transcriptPhase = .recognizing
        status="正在补齐最后一批 · 已完成的定稿直接复用"
        progressiveFinishTask=Task { [self] in
            var succeeded=false
            do {
                let snapshot=try await session.finish(totalFrames:frames)
                try applyProgressive(snapshot,complete:true)
                status="转录完成 · 分批定稿已保存，仅补齐尾段";transcriptPhase = .completed
                if let completed=history.first(where:{$0.id==id}) { hotwords.extractIfEnabled(from:completed.text, title:completed.title, currentID:completed.id) }
                succeeded=true
            } catch {
                status="已完成的定稿和原音已保存，剩余片段可重试"
                self.error=error.localizedDescription
                if var record=try? library?.load(id) { record.status = .recorded;record.speakerAnalysisStatus = .partial;try? update(record) }
            }
            finalizingPreview = nil
            progressiveGeneration = nil; finishingSession = nil; busy = false
            transcriptionRecordingID = nil; progressiveFinishTask = nil
            if succeeded, var remaining = history.first(where: { $0.id == id }), !remaining.pendingAudioFiles.isEmpty {
                if locked {
                    remaining.queuedTranscriptionAt = Date()
                    do { try update(remaining) } catch { self.error = error.localizedDescription }
                } else { transcribe(recordingID: id) }
            }
            startNextQueuedTranscription()
        }
    }

    private func resumeProgressiveIfPresent(_ record:MeetingRecord) -> Bool {
        guard let library,let model,let executable=ASRResources.executable("qwen-asr") else { return false }
        for (key,file) in record.importedCaptureSessions.sorted(by:{$0.key<$1.key}) where record.pendingAudioFiles.contains(file) {
            guard let id=UUID(uuidString:key) else { continue }
            let capture=library.directory(for:record.id).appendingPathComponent("Capture").appendingPathComponent(id.uuidString)
            let saved=capture.deletingLastPathComponent().appendingPathComponent("Progressive").appendingPathComponent(id.uuidString).appendingPathComponent("progress.json")
            guard FileManager.default.fileExists(atPath:saved.path) else { continue }
            do {
                let base=try ProgressiveTranscriptionSession.baseRecord(capture:capture)
                prepareProgressive(base)
                guard let session=progressiveSession else { throw BalancedAudioError.invalidManifest }
                _ = model;_ = executable
                try session.bindCanonicalArchive(capture)
                let total=try CanonicalAudioReader(manifestURL:capture.appendingPathComponent("final.manifest.json")).durationFrames
                let restored=try ProgressiveTranscriptRecovery(original:base,record:record,file:file,captureID:id,totalFrames:total,session:session)
                progressiveBase=restored.base;progressiveTail=restored.tail;progressiveTailSubtitles=restored.tailSubtitles
                progressiveExpectedText=record.text;progressiveAudioFile=file
                try claimQueuedCapture(record)
                startProgressiveFinish(session,id:record.id,frames:total)
            } catch {
                progressiveSession?.cancel()
                progressiveSession = nil
                progressiveGeneration = nil
                self.error = error.localizedDescription
                failQueuedCapture(record)
            }
            return true
        }
        return false
    }

    private func claimQueuedCapture(_ record: MeetingRecord) throws {
        guard record.queuedTranscriptionAt != nil else { return }
        var started = record
        started.status = .transcribing
        started.queuedTranscriptionAt = nil
        started.recoveryMessage = nil
        try update(started)
    }

    private func failQueuedCapture(_ record: MeetingRecord) {
        guard record.queuedTranscriptionAt != nil else { return }
        var failed = record
        failed.status = .failed
        failed.queuedTranscriptionAt = nil
        failed.recoveryMessage = "上次转录未完成。音频和已有文本已保留，可以重新转录。"
        do { try update(failed) } catch { self.error = error.localizedDescription; return }
        Task { @MainActor [weak self] in self?.startNextQueuedTranscription() }
    }

    private func receiveContinuousSegment(_ segment: ContinuousSegmentInfo) {
        guard !continuousSegments.contains(where: { $0.id == segment.id }),
              let library, let id = recordingID ?? current?.id,
              var record = history.first(where: { $0.id == id }) else { return }
        do {
            let priorDuration = record.duration
            _ = try library.importAudio(segment.url, into: &record, recordingDuration: segment.duration, captureSession: segment.id, timelineEnd: segment.start + segment.duration)
            record.duration = max(priorDuration, segment.start + segment.duration)
            if let file = record.importedCaptureSessions[segment.id.uuidString], !record.continuousSegmentFiles.contains(file) {
                record.continuousSegmentFiles.append(file)
            }
            record.status = recording ? .recording : .recorded
            record.speakerAnalysisStatus = .processing
            record.speakerAnalysisMessage = "持续录音片段正在依次定稿和识别发言人。"
            try update(record)
            continuousSegments.append(segment)
            let completed = continuousSegments.filter { $0.status == "completed" }.count
            let queued = continuousSegments.filter { $0.status == "queued" }.count
            status = "持续录音 · \(completed) 个片段已完成，\(queued) 个等待处理"
            processNextContinuousSegment()
        } catch {
            continuousSegments.append(ContinuousSegmentInfo(id: segment.id, url: segment.url, start: segment.start,
                                                            duration: segment.duration, status: "failed"))
            self.error = "持续录音片段保存失败：\(error.localizedDescription)"
        }
    }

    private func setContinuousSegmentStatus(_ id: UUID, _ status: String) {
        guard let index = continuousSegments.firstIndex(where: { $0.id == id }) else { return }
        continuousSegments[index].status = status
        continuousSegmenter?.setStatus(status, for: id)
    }

    private func processNextContinuousSegment() {
        guard continuousWorker == nil, !preparing, !quitting,
              let id = continuousMeetingID, let library,
              let segment = continuousSegments.first(where: { $0.status == "queued" || $0.status == "failed" }),
              segment.status == "queued",
              let record = history.first(where: { $0.id == id }),
              let file = record.importedCaptureSessions[segment.id.uuidString],
              record.pendingAudioFiles.contains(file), let model,
              let executable = ASRResources.executable("qwen-asr") else { return }
        let audio: URL
        do {
            guard let index = record.audioFiles.firstIndex(of: file) else { return }
            audio = try library.audioURLs(for: record)[index]
        } catch { self.error = "持续录音片段读取失败：\(error.localizedDescription)"; return }
        let engine = TranscriptionEngine()
        let selectedHotwords = hotwords.words
        let selectedCorrections = hotwords.corrections
        let hotwordContext = record.title + "\n" + String(record.text.suffix(1800))
        continuousWorkerEngine = engine
        setContinuousSegmentStatus(segment.id, "transcribing")
        continuousWorker = Task { [self] in
            do {
                let output = try await withTaskCancellationHandler {
                    try await Task.detached(priority: .utility) {
                        let hints = ConfirmedVocabulary.hints(selectedHotwords, title: record.title, prior: record.text,
                                                              preview: record.previewText, language: record.language, corrections: selectedCorrections)
                        return try engine.transcribe(audio: audio, model: model, executable: executable, language: record.language, hotwords: hints, context: hotwordContext)
                    }.value
                } onCancel: { engine.cancel() }
                try Task.checkCancellation()
                if selection == id { saveEdits() }
                var latest = try library.load(id)
                let priorEngine=latest.transcriptionEngine, hadExistingText = !latest.text.isEmpty
                try MeetingRecordingAppend.applyContinuous(output, file: file, start: segment.start, to: &latest)
                latest.transcriptionEngine = MeetingRecordingAppend.engineName(existing:priorEngine,appending:true,hasExistingText:hadExistingText,outputs:[output])
                latest.speakerAnalysisStatus = .processing
                latest.speakerAnalysisMessage = "片段正文已保存，正在区分发言人。"
                try update(latest)
                if selection == id { text = latest.text }
                if !output.text.isEmpty {
                    setContinuousSegmentStatus(segment.id, "aligning")
                    do {
                        let rows = try await withTaskCancellationHandler {
                            try await Task.detached(priority: .utility) {
                                try engine.analyzeSpeakers(audio: audio, model: model, executable: executable,
                                                           transcript: output, language: record.language)
                            }.value
                        } onCancel: { engine.cancel() }
                        try Task.checkCancellation()
                        if selection == id { saveEdits() }
                        var analyzed = try library.load(id)
                        try MeetingRecordingAppend.applySpeakerParagraphs(rows, base: output, file: file, to: &analyzed)
                        TechnicalSpellings(selectedHotwords).apply(to: &analyzed, files: [file])
                        analyzed = await applyVoiceprintNames(analyzed).record
                        try update(analyzed)
                        if selection == id { text = analyzed.text }
                    } catch {
                        var partial = try library.load(id)
                        partial.speakerAnalysisMessage = "片段正文已保存，发言人对齐未完成：" + String(error.localizedDescription.prefix(160))
                        try update(partial)
                        setContinuousSegmentStatus(segment.id, "partial")
                    }
                }
                if continuousSegments.first(where: { $0.id == segment.id })?.status != "partial" {
                    setContinuousSegmentStatus(segment.id, "completed")
                }
            } catch {
                setContinuousSegmentStatus(segment.id, "failed")
                status = "片段处理失败，音频仍可重试：" + String(error.localizedDescription.prefix(160))
            }
            continuousProcessingCount = continuousSegments.filter { $0.status == "completed" || $0.status == "partial" }.count
            if let refreshed = try? library.load(id) {
                var updated = refreshed
                let hasPending = !updated.pendingAudioFiles.isEmpty
                let stillCapturing = recording && recordingID == id
                if !stillCapturing && !hasPending { updated.status = .completed }
                if continuousFailedCount > 0 { updated.speakerAnalysisStatus = .partial }
                else if stillCapturing || hasPending { updated.speakerAnalysisStatus = .processing }
                else { updated.speakerAnalysisStatus = continuousSegments.contains(where: { $0.status == "partial" || $0.status == "failed" }) ? .partial : .completed }
                try? update(updated)
            }
            continuousWorker = nil; continuousWorkerEngine = nil
            processNextContinuousSegment()
            finishContinuousIfDrained()
            startNextQueuedTranscription()
        }
    }

    private func finishContinuousIfDrained() {
        guard continuousWorker == nil, let id = continuousMeetingID, recordingID != id,
              var record = history.first(where: { $0.id == id }),
              record.pendingAudioFiles.isEmpty else { return }
        record.status = .completed
        record.speakerAnalysisStatus = continuousSegments.contains(where: { $0.status == "partial" || $0.status == "failed" }) ? .partial : .completed
        do { try update(record); status = "持续录音已保存，全部片段处理完成"; hotwords.extractIfEnabled(from: record.text, title: record.title, currentID: record.id) }
        catch { self.error = "保存持续录音完成状态失败：\(error.localizedDescription)" }
    }

    private func retryContinuousSegments(_ record: MeetingRecord) {
        guard let library, !record.pendingAudioFiles.isEmpty else {
            error = "没有待处理的持续录音片段。"
            failQueuedCapture(record)
            return
        }
        let manifest = library.directory(for: record.id).appendingPathComponent("Capture/Segments/segments.json")
        do {
            let stored = try ContinuousRecordingQueue.load(manifest.deletingLastPathComponent())
            let pending = ContinuousRecordingQueue.pending(stored, record: record)
            guard pending.contains(where: { $0.status == "queued" }) else { throw MeetingLibraryError.missingAudio }
            try claimQueuedCapture(record)
            continuousSegments = pending
            continuousMeetingID = record.id
            continuousProcessingCount = continuousSegments.filter { $0.status == "completed" || $0.status == "partial" }.count
            processNextContinuousSegment()
        } catch {
            self.error = "无法恢复持续录音片段队列：\(error.localizedDescription)"
            failQueuedCapture(record)
        }
    }

    private func startLiveTranscription(for id: UUID) {
        liveSession?.cancel(); liveSession = nil
        livePrefix = history.first(where: { $0.id == id })?.previewText ?? ""
        liveSegmentOffset = history.first(where: { $0.id == id })?.duration ?? 0
        if var record = history.first(where: { $0.id == id }), record.liveUtterances.isEmpty,
           record.legacyLiveText.isEmpty, !record.previewText.isEmpty {
            record.legacyLiveText = record.previewText; try? update(record)
        }
        liveRefiner?.cancel(); liveRefiner = nil
        liveRefinementState = "inactive"; liveHotwordCount = 0; liveRefinementIssue = nil; liveRefinementAppliedBatches = 0
        liveCommitted = []; livePendingRefinement = []; liveCurrentPartial = ""; liveHasRefinement = false; liveText = livePrefix; livePartial = ""; liveStatus = ""
        liveGeneration = UUID()
        recorder.onAudio = nil
        let sessionLanguage = history.first(where: { $0.id == id })?.language ?? language
        liveWindowPolicy = ASRWindowPolicy.load(language: sessionLanguage)
        guard liveEnabled else { liveStatus = deferredTranscriptionReason ?? ""; return }
        let isCantonese = sessionLanguage == "yue"
        guard let model = isCantonese ? ASRResources.qwen : ASRResources.paraformer,
              let executable = ASRResources.executable(isCantonese ? "qwen-asr" : "paraformer-live") else {
            liveStatus = "实时引擎缺失，仍会保存完整录音"; return
        }
        let generation = liveGeneration
        let session = LiveTranscriptionSession()
        session.onEvent = { [weak self] event in
            DispatchQueue.main.async {
                guard let self, self.liveGeneration == generation, self.recordingID == id else { return }
                self.handleLiveEvent(event, meetingID: id)
            }
        }
        do {
            try session.start(model: model, executable: executable, language: sessionLanguage, hotwords:hotwords.words)
            liveSession = session
            // When progressive finalization is due at least as often as
            // optional preview correction, avoid decoding the same audio twice.
            let coveredByFinalizer = progressiveSession.map { $0.recordingWindowSeconds <= liveWindowPolicy.liveTargetSeconds } ?? false
            if !isCantonese, !coveredByFinalizer, let qwenModel = self.model, let qwenExecutable = ASRResources.executable("qwen-asr") {
                let hints = hotwords.words
                liveHotwordCount = hints.count
                let title = history.first(where: { $0.id == id })?.title ?? ""
                do {
                let refiner = try LivePreviewRefiner.production(model: qwenModel, executable: qwenExecutable, language: sessionLanguage,
                    hotwords: hints, context: title, corrections: hotwords.corrections, cacheBaseURL: liveCacheBaseURL,
                    onFailure: { [weak self] code in
                        Task { @MainActor in
                            guard let self, self.liveGeneration == generation, self.recordingID == id else { return }
                            self.liveRefinementState = "failed"; self.liveRefinementIssue = code
                            if code == "cacheUnavailable" { self.liveRefinementCacheReady = false }
                        }
                    }, onProcessing: { [weak self] in
                        Task { @MainActor in
                            guard let self, self.liveGeneration == generation, self.recordingID == id else { return }
                            self.liveRefinementState = "processing"
                        }
                    }) { [weak self] original, refined in
                    Task { @MainActor in
                        guard let self, self.liveGeneration == generation, self.recordingID == id else { return }
                        self.applyLiveRefinement(original: original, refined: refined, hotwords: hints, meetingID: id)
                    }
                }
                liveRefiner = refiner
                liveRefinementCacheReady = true
                liveRefinementState = "collecting"
                } catch {
                    liveRefinementState = "failed"; liveRefinementIssue = "cacheUnavailable"
                }
            }
            let refiner = liveRefiner
            recorder.onAudio = { [weak session, weak refiner] samples in refiner?.append(samples); session?.append(samples) }
            liveStatus = "正在加载本地模型，稍后显示实时文字…"
        } catch { liveStatus = "实时预览启动失败：\(error.localizedDescription)。仍会保存完整录音" }
    }

    func handleLiveEvent(_ event: LiveTranscriptEvent, meetingID: UUID) {
        if recording, recordingID == nil { bindRecordingContext(to: meetingID) }
        if let recordingID, recordingID != meetingID { return }
        switch event.type {
        case "ready": liveStatus = "实时识别已就绪 · 未定稿文字可修订"
        case "partial", "commit":
            let value = event.text.trimmingCharacters(in: .whitespacesAndNewlines)
            let partial = event.type == "partial" ? value : ""
            liveCurrentPartial = partial
            // A small current phrase is cheap and must remain immediate, even
            // when the full transcript/waveform presentation is throttled.
            livePartial=partial
            if event.type == "commit", !value.isEmpty {
                let row = LiveUtterance(text: value, start: liveSegmentOffset + event.start, end: liveSegmentOffset + event.end)
                liveCommitted.append(row)
                progressiveSession?.notePreview(row)
                if let refiner = liveRefiner {
                    // Flush the existing complete utterances before a new row
                    // would exceed the transport bound. Original captions stay
                    // in liveCommitted even if optional refinement is busy.
                    if let first = livePendingRefinement.first, row.end-first.start > Double(liveWindowPolicy.liveMaximumSeconds) {
                        _ = refiner.submit(rows:livePendingRefinement,sessionOffset:liveSegmentOffset)
                        livePendingRefinement = []
                    }
                    livePendingRefinement.append(row)
                    if let first = livePendingRefinement.first, row.end - first.start >= Double(liveWindowPolicy.liveTargetSeconds) {
                        let submitted = refiner.submit(rows: livePendingRefinement, sessionOffset: liveSegmentOffset)
                        if submitted != .retry { livePendingRefinement = [] }
                    }
                }
            }
            let shouldSave = event.type == "commit" || Date().timeIntervalSince(lastLiveSave) >= (compactRecordingUI ? 5 : 2)
            // Partial captions in a compact/hidden window only rebuild a short
            // display tail. The durable full preview is assembled on save.
            let visibleRows = compactRecordingUI && !shouldSave ? Array(liveCommitted.suffix(200)) : liveCommitted
            let pieces = visibleRows.map(\.text) + (!partial.isEmpty ? [partial] : [])
            let prefix = compactRecordingUI && !shouldSave ? String(livePrefix.suffix(12000)) : livePrefix
            let preview = ([prefix] + pieces).filter { !$0.isEmpty }.joined(separator: "\n")
            pendingLivePresentation = (preview, partial)
            // 隐藏或精简窗口只抑制呈现，不暂停音频输入、识别或已确认句保存。
            if !compactRecordingUI || Date().timeIntervalSince(lastLivePresentation)>=0.5 { flushLivePresentation() }
            liveStatus = progressiveSession == nil ? "实时预览 · 停止后生成完整定稿":"实时字幕持续更新 · 后台分批生成定稿"
            guard shouldSave else { return }
            lastLiveSave = Date()
            if var record = history.first(where: { $0.id == meetingID }) {
                if event.type == "commit", !value.isEmpty {
                    if let row = liveCommitted.last { record.liveUtterances.append(row) }
                }
                record.previewText = preview
                let currentEngine = record.language == "yue" ? "qwen3-asr-live-bounded" :
                    (liveHasRefinement ? "paraformer-qwen-hotwords-silero-vad" : "paraformer-int8-silero-vad")
                record.previewEngine = livePrefix.isEmpty || record.previewEngine == currentEngine ? currentEngine : "mixed-history-and-live-asr"
                do { try update(record) } catch { self.error = "保存实时预览失败：\(error.localizedDescription)" }
            }
            // 实时提交仅用于转录，不再触发自动问答。
        case "error": liveStatus = "实时识别异常：" + event.text
        case "done": flushLivePresentation(); livePartial = ""; liveStatus = "实时预览已结束"
        default: break
        }
    }

    private func applyLiveRefinement(original: [LiveUtterance], refined: [TranscriptParagraph], hotwords: [String], meetingID: UUID) {
        guard let replacement = LivePreviewRefiner.replacing(rows: liveCommitted, original: original, refined: refined, hotwords: hotwords) else {
            liveRefinementState = "failed"; liveRefinementIssue = "resultRejected"
            NSLog("TalkTuck live refinement: result rejected"); return
        }
        guard var record = history.first(where: { $0.id == meetingID }),
              let stored = LivePreviewRefiner.replacing(rows: record.liveUtterances, original: original, refined: refined, hotwords: hotwords) else { return }
        record.liveUtterances = stored
        let pieces = replacement.map(\.text) + (liveCurrentPartial.isEmpty ? [] : [liveCurrentPartial])
        let preview = ([livePrefix] + pieces).filter { !$0.isEmpty }.joined(separator: "\n")
        record.previewText = preview
        record.previewEngine = "paraformer-qwen-hotwords-silero-vad"
        do {
            try update(record)
            NSLog("TalkTuck live refinement: preview updated")
            liveCommitted = replacement; liveHasRefinement = true
            liveRefinementState = "applied"; liveRefinementIssue = nil; liveRefinementAppliedBatches += 1
            liveRefinementCacheReady = true
            pendingLivePresentation = (preview, liveCurrentPartial)
            flushLivePresentation()
        } catch { liveRefinementState = "failed"; liveRefinementIssue = "saveFailed"; self.error = "保存实时预览失败：\(error.localizedDescription)" }
    }

    private func flushLivePresentation() {
        guard let pending = pendingLivePresentation else { return }
        livePartial = pending.partial; liveText = compactRecordingUI ? String(pending.text.suffix(12_000)):pending.text
        pendingLivePresentation = nil; lastLivePresentation = Date()
    }
    func showRecordingWindow() {
        restoreMainPresentation()
        NSApp.unhide(nil)
        if mainWindow == nil { openRecordingWindow?() }
        mainWindow?.deminiaturize(nil); mainWindow?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    /// 窗口形态与录音策略独立；不停止采集，不修改 liveEnabled。
    func showMiniRecorder() {
        guard let miniController else { return }
        miniMode = true
        miniController.show()
        mainWindow?.orderOut(nil)
        mainWindowVisible = false
    }

    func restoreMainPresentation() {
        miniMode = false; expandedRealtime = true
        miniController?.hide()
    }

    func hideMiniToMenuBar() {
        miniController?.hide()
    }

    func setMiniWindowVisible(_ visible: Bool) {
        miniWindowVisible = visible
        if visible && miniShowsCaptions { flushLivePresentation() }
    }

    func setInlineRecorderVisible(_ visible: Bool) {
        inlineRecorderVisible = visible
        if visible && miniShowsCaptions { flushLivePresentation() }
    }

    func togglePlayback() {
        guard canPlayCurrentRecording, let audio else { return }
        // 手动播放器控制明确回到连续模式；不会沿用上一次点句的结束边界。
        paragraphPlaybackEnd = nil; playingParagraphID = nil
        if playing { player?.pause(); playing = false; playbackTimer?.invalidate(); return }
        do {
            if player == nil {
                player = try playbackFactory(audio)
                player?.currentTime = max(0, min(playbackTime, player?.duration ?? 0))
            }
            guard let player else { return }
            playbackDuration = player.duration
            if playbackTime >= player.duration { player.currentTime = 0 }
            try startPlayer()
        } catch { reportRecoverableError("播放失败：\(error.localizedDescription)") { [weak self] in self?.togglePlayback() } }
    }
    private func startPlayer() throws {
        guard let player else { return }
        player.volume = playbackVolume
        player.rate = playbackRate
        playbackRanges = []
        playbackRangeIndex = 0
        lastPlaybackTime = 0
        if let current, currentHasParagraphs, current.audioFiles.indices.contains(playbackSegment) {
            let file = current.audioFiles[playbackSegment]
            playbackRanges = current.transcriptParagraphs.compactMap { row in
                guard row.audioFile == file, let range = TranscriptPlaybackRange(paragraph: row, record: current) else { return nil }
                return (row.id, range)
            }
        }
        player.playbackEndTime = paragraphPlaybackEnd
        guard player.play() else { throw TranscriptionError.message("音频无法播放。") }
        playing = true; playbackTime = player.currentTime
        playbackTimer?.invalidate()
        // 点句只在本地检查时间边界，不调模型；20ms检查避免旧200ms轮询明显越过句尾。
        let timer = Timer(timeInterval: 0.02, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in self?.refreshPlayback() }
        }
        playbackTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }
    private func refreshPlayback() {
        guard let player else { return }
        if let ending = paragraphPlaybackEnd, player.currentTime >= ending || !player.isPlaying {
            player.pause(); player.currentTime = ending; playbackTime = ending
            playing = false; paragraphPlaybackEnd = nil; playingParagraphID = nil; playbackCursorID = nil
            playbackTimer?.invalidate(); playbackTimer = nil
            return
        }
        let position = player.currentTime
        let active = player.isPlaying
        if active != playing { playing = active }
        // Keep the 20 ms boundary check, but don't invalidate the whole view
        // tree 50 times a second for a progress bar and a whole-second label.
        if !active || abs(position - playbackTime) >= 0.08 { playbackTime = position }
        if position < lastPlaybackTime { playbackRangeIndex = 0 }
        lastPlaybackTime = position
        while playbackRangeIndex < playbackRanges.count && playbackRanges[playbackRangeIndex].range.end <= position {
            playbackRangeIndex += 1
        }
        var cursor: UUID?
        if active, playbackRangeIndex < playbackRanges.count, playbackRanges[playbackRangeIndex].range.start <= position {
            cursor = playingParagraphID ?? playbackRanges[playbackRangeIndex].id
        }
        if playbackCursorID != cursor { playbackCursorID = cursor }
        if !playing { playbackTimer?.invalidate(); playbackTimer = nil; playingParagraphID = nil }
    }
    func selectPlaybackSegment(_ index: Int) {
        stopPlayback()
        guard let current, current.audioFiles.indices.contains(index), let urls = try? library?.audioURLs(for: current) else {
            audio = nil; playbackDuration = 0; return
        }
        playbackSegment = index; audio = urls[index]
        playbackDuration = current.audioDurations[current.audioFiles[index]] ?? (current.audioFiles.count == 1 ? current.duration : 0)
    }

    func seek(_ seconds: Double) {
        guard seconds.isFinite else { return }
        paragraphPlaybackEnd = nil; playingParagraphID = nil; playbackCursorID = nil
        player?.playbackEndTime = nil
        let limit = player?.duration ?? playbackDuration
        let value = max(0, limit > 0 ? min(seconds, limit) : seconds)
        player?.currentTime = value; playbackTime = value
    }
    func stopPlayback() { playbackCursorID = nil; playbackRanges = []; paragraphPlaybackEnd = nil; playingParagraphID = nil; player?.stop(); player = nil; playing = false; playbackTime = 0; playbackTimer?.invalidate(); playbackTimer = nil }

    /// Resolve an explicit card target after saving the editor; never export another selection.
    func exportDocument(kind: String, recordingID: UUID) -> (name: String, ext: String, content: String)? {
        guard !locked, saveEdits(), let record = history.first(where: { $0.id == recordingID }) else { return nil }
        if kind == "原始识别候选" {
            guard !record.originalRecognitionCandidates.isEmpty else { return nil }
            let content = record.originalRecognitionCandidates.enumerated().map { index, item in
                L10n.format("候选 {0}（{1}–{2} 秒）\n首次识别：\n{3}\n\n复核结果：\n{4}", String(index + 1), String(format: "%.2f", item.start), String(format: "%.2f", item.end), item.original, item.selected)
            }.joined(separator: "\n\n")
            return (record.title + L10n.text("-原始识别候选.txt"), "txt", content)
        }
        let ext = kind == "字幕" ? "srt" : kind == "Markdown" ? "md" : kind == "JSON" ? "json" : "txt"
        var content = ext == "srt" ? record.subtitles : ext == "md" ? AgentDataPublisher.presentationMarkdown(record) : record.text
        if ext == "json" {
            do { content = String(decoding: try AgentCodec.encoder().encode(AgentDataPublisher.snapshot(record, libraryRoot: storage)), as: UTF8.self) }
            catch {
                self.error = error.localizedDescription
                UsageAnalytics.shared.record("feature_error", ["feature": "export", "reason": KeyConfigAnalytics.featureErrorReason(error)])
                return nil
            }
        }
        return (record.title + "." + ext, ext, content)
    }
    func export(kind: String, recordingID: UUID? = nil) {
        guard let id = recordingID ?? selection, let document = exportDocument(kind: kind, recordingID: id) else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [UTType(filenameExtension: document.ext) ?? .plainText]
        panel.nameFieldStringValue = document.name
        if panel.runModal() == .OK, let url = panel.url {
            do {
                try document.content.write(to: url, atomically: true, encoding: .utf8)
                UsageAnalytics.shared.record("export", ["kind": Self.analyticsExportKind(kind)])
            }
            catch {
                self.error = "导出失败：\(error.localizedDescription)"
                UsageAnalytics.shared.record("feature_error", ["feature": "export", "reason": KeyConfigAnalytics.featureErrorReason(error)])
            }
        }
    }
    func export(subtitles: Bool) { export(kind: subtitles ? "字幕" : "文本") }
    /// 把界面上的导出类型映射成固定枚举，避免把自由文本带进匿名统计。
    private static func analyticsExportKind(_ kind: String) -> String {
        switch kind {
        case "字幕": return "subtitles"
        case "Markdown": return "markdown"
        case "JSON": return "json"
        case "原始识别候选": return "candidates"
        case "音频": return "audio"
        default: return "text"
        }
    }

    var agentDataURL: URL { storage.appendingPathComponent("AgentData") }
    var agentPublicationError: String? { library?.publicationError }
    var agentCLIURL: URL { agentSetup.cliURL }
    var agentSetup: AgentSetup { AgentSetup(appURL: Bundle.main.bundleURL, dataRoot: agentDataURL) }
    var canShowAgentOnboarding: Bool {
        !locked && !syncing && error == nil && !showSettings && !showModelDownload && deletionRequest == nil &&
        current?.id == agentOnboardingRecordingID && current.map { $0.status == .completed && !$0.audioFiles.isEmpty && $0.pendingAudioFiles.isEmpty && !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty } == true
    }
    func agentOnboardingDidAppear() {
        do { try agentOnboarding.markSeen() }
        catch { agentSetupIssue = "引导状态暂未保存，下次启动可能再次提示。" }
    }
    func dismissAgentOnboarding() { agentOnboardingDidAppear(); agentOnboardingRecordingID = nil }
    @discardableResult func copyAgentPrompt() -> Bool {
        NSPasteboard.general.clearContents()
        guard NSPasteboard.general.setString(agentSetup.prompt(interfaceLanguage: AppLanguage.shared.effective.rawValue), forType: .string) else {
            agentSetupIssue = "未能写入剪贴板，请重试。"; return false
        }
        agentSetupIssue = nil
        agentOnboardingDidAppear()
        return true
    }
    var agentInstructions: String {
        let config: [String: Any] = ["mcpServers": ["talktuck": agentSetup.mcpConfiguration]]
        let json = (try? JSONSerialization.data(withJSONObject: config, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])).map { String(decoding: $0, as: UTF8.self) } ?? ""
        return AgentDataPublisher.instructions + "\n\nMCP配置示例：\n" + json + "\n\n数据目录：" + agentDataURL.path
    }
    func revealAgentData() { NSWorkspace.shared.open(agentDataURL) }
    func republishAgentData() {
        library?.republishAgentData()
        if let issue = library?.publicationError { error = issue }
        else { status = "本机Agent快照已更新" }
        objectWillChange.send()
    }
    /// 所有音频先复制到临时目录，再一次重命名交付，失败不留下半份导出。
    func exportAudio(recordingID: UUID? = nil) {
        guard !locked, let id = recordingID ?? selection else { return }
        let panel = NSOpenPanel(); panel.canChooseDirectories = true; panel.canChooseFiles = false
        panel.prompt = L10n.text("导出到此文件夹")
        guard panel.runModal() == .OK, let parent = panel.url else { return }
        do {
            guard saveEdits(), let record = history.first(where: { $0.id == id }), let library else { return }
            let audio = try library.audioURLs(for: record), cache = try CanonicalAudioExport.defaultCacheRoot()
            status = "正在准备音频导出…"
            Task {
                do {
                    let destination = try await Task.detached(priority: .utility) {
                        try MeetingAudioExport.prepare(audio: audio, parent: parent, recordingID: id, cacheRoot: cache,
                            cancelled: { Task.isCancelled })
                    }.value
                    NSWorkspace.shared.activateFileViewerSelecting([destination]); status = "全部录音片段已导出"
                    UsageAnalytics.shared.record("export", ["kind": "audio"])
                } catch {
                    self.error = "音频导出失败，原始录音保留：\(error.localizedDescription)"
                    UsageAnalytics.shared.record("feature_error", ["feature": "export", "reason": KeyConfigAnalytics.featureErrorReason(error)])
                }
            }
        } catch {
            self.error = "音频导出失败，原始录音保留：\(error.localizedDescription)"
            UsageAnalytics.shared.record("feature_error", ["feature": "export", "reason": KeyConfigAnalytics.featureErrorReason(error)])
        }
    }
    func exportAudio(to parent: URL, recordingID: UUID) throws -> URL {
        guard !locked, saveEdits(), let record = history.first(where: { $0.id == recordingID }), let library else {
            throw TranscriptionError.message("当前无法导出录音。")
        }
        let audio = try library.audioURLs(for: record)
        guard !audio.isEmpty else { throw TranscriptionError.message("没有可导出的音频。") }
        return try MeetingAudioExport.prepare(audio: audio, parent: parent, recordingID: record.id,
                                            cacheRoot: CanonicalAudioExport.defaultCacheRoot())
    }

    func deleteCurrent() {
        guard let id = selection else { return }
        requestTrash(id)
    }
    func requestTrash(_ id: UUID) {
        guard !locked, saveEdits(), let record = history.first(where: { $0.id == id }) else { return }
        deletionRequest = record
    }

    @discardableResult func confirmTrash(_ id: UUID) -> Bool {
        guard !locked, deletionRequest?.id == id, let library, saveEdits(), let record = history.first(where: { $0.id == id }) else { return false }
        do {
            try library.trash(id)
            history.removeAll { $0.id == id }
            trashedHistory = (try? library.listTrashed()) ?? ([record] + trashedHistory.filter { $0.id != id })
            if selection == id { select(nil, saveCurrent: false) }
            deletionRequest = nil
            status = "录音已移入回收站，可以恢复。"
            return true
        } catch { self.error = error.localizedDescription; return false }
    }

    @discardableResult func restoreTrash(_ id: UUID) -> Bool {
        guard !locked, let library, saveEdits() else { return false }
        do {
            let record = try library.restoreTrashed(id)
            publishStoredRecord(record)
            trashedHistory = (try? library.listTrashed()) ?? trashedHistory.filter { $0.id != id }
            select(id, saveCurrent: false)
            status = "录音已恢复，文字与托管音频均保留。"
            return true
        }
        catch { self.error = error.localizedDescription }
        return false
    }
    @discardableResult func permanentlyDeleteTrash(_ id: UUID) -> Bool {
        guard !locked, let library, trashedHistory.contains(where: { $0.id == id }) else { return false }
        let operation = QueueDiagnostics.token(), started = DispatchTime.now().uptimeNanoseconds
        QueueDiagnostics.shared.emit("delete-start", operation: operation, phase: "local", outcome: "started", depth: 0, component: "trash")
        do {
            try library.permanentlyDeleteTrashed(id)
            trashedHistory.removeAll { $0.id == id }
            status = "本机回收站中的录音已永久删除。"
            QueueDiagnostics.shared.emit("delete-finished", operation: operation, phase: "local", outcome: "success", depth: 0, elapsedMs: QueueDiagnostics.elapsed(since: started), component: "trash")
            return true
        } catch {
            self.error = "删除未完成，部分本机文件可能已移除；请重试。"
            QueueDiagnostics.shared.emit("delete-finished", operation: operation, phase: "local", outcome: "failed", depth: 0, elapsedMs: QueueDiagnostics.elapsed(since: started), component: "trash")
            return false
        }
    }
    var dataRootURL: URL { storage }
    func revealDataRoot() { NSWorkspace.shared.open(storage) }

    func revealStorage() {
        let url = selection.flatMap { library?.directory(for: $0) } ?? storage
        NSWorkspace.shared.open(url)
    }

    func syncMeeting() {
        guard canSyncFinalTranscript else { error = "请等待完整转录定稿后再同步，实时预览不会发送。"; return }
        guard saveEdits() else { return }
        guard current?.status == .completed else { return }
        syncing = true; remoteURL = nil; syncReceipt = ""; syncFeedback = nil
        syncStatus = "正在同步，请稍候…"
        let destination = syncDestination
        let content = markdown, meetingTitle = current?.title ?? title
        Task {
            defer { syncing = false }
            do {
                let receipt: MCPSyncReceipt
                switch destination {
                case .dingtalk: receipt = try await dingTalkAccount.sync(title: meetingTitle, text: content)
                case .notion: receipt = try await notionAccount.sync(title: meetingTitle, text: content)
                case .feishu: receipt = try await feishuAccount.sync(title: meetingTitle, text: content)
                case .wecom: receipt = try await weComAccount.sync(title: meetingTitle, text: content)
                }
                remoteURL = receipt.remoteURL
                syncStatus = receipt.warning == nil ? "已同步到\(destination.rawValue)" : "已创建文档，内容待核对"
                syncReceipt = receipt.result + (receipt.warning.map { "\n" + $0 } ?? "")
                status = syncStatus
                syncFeedback = syncStatus + "\n\n" + syncReceipt
                UsageAnalytics.shared.record("feature_use", ["feature": "connector_sync"])
            } catch {
                syncStatus = "同步未完成，未自动重试"
                syncFeedback = syncStatus + "\n" + MCPConnectionStore.safeError(error)
            }
        }
    }

    /// 手动导出当前录音到飞书妙记：本地准备单文件音频，经内置 lark-cli 上传云空间并提交生成妙记，不自动重试。
    func exportToFeishuMinutes() {
        guard !locked, !syncing, !minutesExporting, !feishuAccount.busy else { error = "当前有其他任务正在进行，请完成后再导出到飞书妙记。"; return }
        guard let id = selection, let record = current else { return }
        guard record.status == .completed, !record.audioFiles.isEmpty else { error = "等待录音完成后可导出到飞书妙记。"; return }
        guard feishuAccount.connected else { error = "请先连接飞书个人账号，再导出到飞书妙记。"; return }
        guard feishuAccount.minutesReady else { error = "尚未授权妙记导出，请先在「连接器 → 导出」中完成授权。"; return }
        guard saveEdits() else { return }
        guard let audioURLs = try? library?.audioURLs(for: record), !audioURLs.isEmpty else { error = "这条录音没有可上传的音频。"; return }
        if let issue = FeishuMinutesAudio.preflightIssue(audioURLs: audioURLs, duration: record.duration) {
            minutesURL = nil
            minutesStatus = "导出未完成"
            minutesFeedback = issue
            return
        }
        let meetingTitle = (current?.title ?? title).trimmingCharacters(in: .whitespacesAndNewlines)
        let displayTitle = meetingTitle.isEmpty ? "TalkTuck 录音" : meetingTitle
        let fingerprint = [record.audioFiles.joined(separator: "|"), "\(record.duration)", displayTitle].joined(separator: "\n")
        let cachedToken = minuteUploadCache[id].flatMap { $0.fingerprint == fingerprint ? $0.fileToken : nil }
        minutesExporting = true; minutesURL = nil; minutesFeedback = nil
        minutesStatus = "正在准备音频…"
        Task {
            let parent = FileManager.default.temporaryDirectory.appendingPathComponent("TalkTuck-minutes-" + UUID().uuidString, isDirectory: true)
            defer {
                minutesExporting = false
                try? FileManager.default.removeItem(at: parent)
            }
            do {
                let cacheRoot = try CanonicalAudioExport.defaultCacheRoot()
                let exported = try await Task.detached(priority: .utility) {
                    try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
                    return try MeetingAudioExport.prepare(audio: audioURLs, parent: parent, recordingID: id, cacheRoot: cacheRoot)
                }.value
                let audioFile = try await FeishuMinutesAudio.preparedFile(in: exported)
                var fileToken = cachedToken
                if fileToken == nil {
                    if selection == id { minutesStatus = "正在上传原始录音到飞书云空间…" }
                    let token = try await feishuAccount.uploadMinutesAudio(audioFile, displayName: displayTitle)
                    fileToken = token
                    minuteUploadCache[id] = (token, fingerprint)
                }
                guard let fileToken else { throw MCPError.message("未取得上传文件标识。") }
                if selection == id { minutesStatus = "正在提交生成飞书妙记…" }
                let receipt = try await feishuAccount.submitMinutes(fileToken: fileToken)
                minuteUploadCache.removeValue(forKey: id)
                if selection == id {
                    minutesURL = receipt.remoteURL
                    minutesStatus = "已提交到飞书妙记"
                    minutesFeedback = receipt.result + (receipt.warning.map { "\n" + $0 } ?? "")
                    status = minutesStatus
                }
                UsageAnalytics.shared.record("feature_use", ["feature": "connector_sync"])
            } catch {
                if selection == id {
                    minutesStatus = "导出未完成"
                    minutesFeedback = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                }
            }
        }
    }

    @discardableResult func renameSpeaker(_ id: String, name: String, mergeInto target: String? = nil) -> Bool {
        let name = String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(60))
        guard !locked, !name.isEmpty, saveEdits(), var current else { return false }
        let source = current.canonicalSpeaker(id)
        current.speakerNames[source] = name
        current.customSpeakerNameIDs.insert(source)
        if let target {
            let target = current.canonicalSpeaker(target)
            guard source != target, current.speakerNames[target] != nil else { return false }
            current.speakerAliases[source] = target
        }
        do { try update(current); return true } catch { self.error = error.localizedDescription; return false }
    }
    func mergeSpeaker(_ source: String, into target: String) {
        guard var current else { return }
        let source = current.canonicalSpeaker(source), target = current.canonicalSpeaker(target)
        guard source != target, current.speakerNames[target] != nil else { return }
        current.speakerAliases[source] = target
        do { try update(current) } catch { self.error = error.localizedDescription }
    }
    func unmergeSpeaker(_ id: String) {
        guard var current else { return }
        current.speakerAliases.removeValue(forKey: id)
        do { try update(current) } catch { self.error = error.localizedDescription }
    }
    @discardableResult func restoreTranscript(id: UUID) -> Bool {
        guard !locked, !syncing, selection == id, saveEdits(), var record = current,
              record.restoreTranscript() else { return false }
        do {
            try update(record)
            stopPlayback()
            text = record.text
            editingTranscript = false
            transcriptPhase = record.status == .completed ? .completed : .idle
            return true
        } catch { self.error = error.localizedDescription; return false }
    }

    @discardableResult func editTranscriptParagraph(_ id: UUID, text: String) -> Bool {
        guard !locked, saveEdits(), var current, current.hasCurrentParagraphs,
              let index = current.transcriptParagraphs.firstIndex(where: { $0.id == id }) else { return false }
        current.transcriptParagraphs[index].applyCorrection(text)
        current.text = current.paragraphText
        do { try update(current); self.text = current.text; return true } catch { self.error = error.localizedDescription; return false }
    }
    /// 段落归属独立于全局合并，正文、分隔符与时间轴保持原样。
    func assignParagraphSpeaker(_ paragraphID: UUID, speakerID: String?) {
        guard !locked else { return }
        saveEdits()
        guard var record = current, record.hasCurrentParagraphs,
              let index = record.transcriptParagraphs.firstIndex(where: { $0.id == paragraphID }) else { return }
        var ids: [String] = []
        if let speakerID {
            let target = record.canonicalSpeaker(speakerID)
            let known = Set((Array(record.speakerNames.keys) + record.transcriptParagraphs.flatMap(\.speakerIDs)).map { record.canonicalSpeaker($0) })
            guard known.contains(target) else { return }
            ids = [target]
        }
        guard record.transcriptParagraphs[index].speakerIDs != ids else { return }
        record.transcriptParagraphs[index].previousSpeakerIDs = record.transcriptParagraphs[index].speakerIDs
        record.transcriptParagraphs[index].speakerIDs = ids
        do { try update(record) } catch { self.error = error.localizedDescription }
    }
    func undoParagraphSpeaker(_ paragraphID: UUID) {
        guard !locked else { return }
        saveEdits()
        guard var record = current, record.hasCurrentParagraphs,
              let index = record.transcriptParagraphs.firstIndex(where: { $0.id == paragraphID }),
              let previous = record.transcriptParagraphs[index].previousSpeakerIDs else { return }
        record.transcriptParagraphs[index].speakerIDs = previous
        record.transcriptParagraphs[index].previousSpeakerIDs = nil
        do { try update(record) } catch { self.error = error.localizedDescription }
    }

    func canPlayTranscriptParagraph(_ paragraph: TranscriptParagraph) -> Bool {
        canPlayCurrentRecording && currentHasParagraphs
            && current.flatMap { TranscriptPlaybackRange(paragraph: paragraph, record: $0) } != nil
    }
    func playTranscriptParagraph(_ paragraph: TranscriptParagraph) {
        guard let record = current, let latest = record.transcriptParagraphs.first(where: { $0.id == paragraph.id }) else { return }
        let time: Double?
        if focusedMatch?.id == latest.id { time = focusedOccurrence?.seconds }
        else { time = latest.firstWordTime(matching: search) }
        playParagraphRange(latest, record: record, wordTime: time)
    }
    func playReadingGroup(_ id: UUID) {
        guard let record = current, currentHasParagraphs,
              let group = readingGroups.first(where: { $0.id == id }) else { return }
        playParagraphRange(group.combined, record: record)
    }
    private func playParagraphRange(_ latest: TranscriptParagraph, record: MeetingRecord, wordTime: Double? = nil) {
        guard canPlayTranscriptParagraph(latest), let file = latest.audioFile, let index = record.audioFiles.firstIndex(of: file) else { return }
        selectPlaybackSegment(index)
        guard let audio else { return }
        do {
            let prepared = try playbackFactory(audio)
            if let source = latest.recordingSource { try prepared.selectParagraphSource(source) }
            guard let range = TranscriptPlaybackRange(paragraph: latest, record: record, duration: prepared.duration) else {
                throw TranscriptionError.message("这段文字缺少有效的音频时间范围，无法单句回放。")
            }
            player = prepared; playbackDuration = prepared.duration
            var position = range.start
            if let wordTime, let base = latest.start {
                let local = range.start + (wordTime - base)
                if local >= range.start && local < range.end { position = max(range.start, local - 0.8) }
            }
            prepared.currentTime = position; playbackTime = position
            paragraphPlaybackEnd = range.end; playingParagraphID = latest.id
            try startPlayer()
        } catch {
            stopPlayback(); self.error = "单句播放失败：\(error.localizedDescription)"
        }
    }

    /// 保存失败不得退出；空标题沿用现有名称，与日常自动保存语义一致。
    private func saveBeforeQuit() -> Bool {
        saveEdits()
        guard let current else { return true }
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return (cleanTitle.isEmpty || current.title == cleanTitle) && current.text == text
    }

    /// 等待真正的取消处理收尾，避免退出时留下推理子进程或未保存的正文。
    func cancelTranscriptionAndSaveForQuit() async -> Bool {
        guard importingAudioCount == 0, !recording, !preparing, !recoveryBusy, !syncing, !minutesExporting, !dingTalkAccount.busy, !notionAccount.busy, !feishuAccount.busy, !weComAccount.busy else { return false }
        quitting = true
        defer { quitting = false }
        let pending = task
        pending?.cancel()
        let progressive=progressiveFinishTask
        if let progressiveSession { await progressiveSession.cancelAndWait() }
        if let finishingSession { await finishingSession.cancelAndWait() }
        if let progressive { await progressive.value }
        continuousWorker?.cancel()
        continuousWorkerEngine?.cancel()
        if let pending { await pending.value }
        if let continuousWorker { await continuousWorker.value }
        guard !busy, continuousWorker == nil else { return false }
        stopPlayback()
        return saveBeforeQuit()
    }

    func prepareToQuit() -> Bool {
        if quitting || quitPromptVisible { return false }
        let activity = QuitActivity.resolve(recording: recording, preparing: preparing, importing: importingAudioCount > 0, transcribing: busy || continuousWorker != nil, recovering: recoveryBusy,
            externalTask: syncing || minutesExporting || dingTalkAccount.busy || notionAccount.busy || feishuAccount.busy || weComAccount.busy)
        if activity == .idle { stopPlayback(); return saveBeforeQuit() }
        quitPromptVisible = true
        showRecordingWindow()
        QuitConfirmation.present(activity, parent: mainWindow) { [weak self] confirmed in
            guard let self else { return }
            self.quitPromptVisible = false
            guard confirmed else { return }
            switch activity {
            case .recording:
                if self.recording {
                    self.quitting = true
                    self.finishRecording(finalize: false, onSaved: { NSApp.terminate(nil) })
                } else if !self.preparing && self.saveBeforeQuit() { NSApp.terminate(nil) }
            case .transcribing:
                Task { if await self.cancelTranscriptionAndSaveForQuit() { NSApp.terminate(nil) } }
            default: break
            }
        }
        return false
    }
}

// 分类操作与正文保存分开；分组删除只影响关联，不删除录音。
extension AppState {
    @discardableResult func saveCollection(name: String, id: UUID? = nil, inlineErrors: Bool = false) -> Bool {
        organizationIssue = nil
        guard !locked, let library, saveEdits() else { return false }
        do {
            var next = organization
            let owner: UUID? = id != nil ? next.group(id)?.userId : cloudAccount.userId
            _ = try next.setName(name, id: id, owner: owner)
            try library.saveOrganization(next)
            organization = next; history = try library.list()
            return true
        } catch { organizationIssue = "保存分类失败：\(error.localizedDescription)"; if !inlineErrors { self.error = organizationIssue }; return false }
    }
    @discardableResult func removeCollection(_ id: UUID) -> Bool {
        guard !locked, let library, saveEdits() else { return false }
        do {
            var next = organization
            next.groups.removeAll { $0.id == id }
            // 删除分组时持久清除关联，保留每条原音。
            try library.saveOrganization(next)
            for var record in try library.list() where record.groupID == id { record.groupID = nil; _ = try library.save(record) }
            organization = next; history = try library.list(); trashedHistory = try library.listTrashed()
            if groupFilter == id.uuidString { groupFilter = "" }
            return true
        } catch { self.error = "移除分类失败：\(error.localizedDescription)"; return false }
    }
    @discardableResult func setGroup(_ id: UUID?, recordIDs: Set<UUID>) -> Bool {
        guard id == nil || organization.group(id) != nil else { return false }
        if let id, let group = organization.group(id), history.contains(where: { recordIDs.contains($0.id) && $0.userId != group.userId }) { return false }
        return changeOrganization(recordIDs) { $0.groupID = id }
    }
    private func changeOrganization(_ ids: Set<UUID>, change: (inout MeetingRecord) -> Void) -> Bool {
        guard !locked, !ids.isEmpty, ids.isSubset(of: Set(history.map(\.id))), saveEdits() else { return false }
        var saved = 0
        do {
            for id in ids.sorted(by: { $0.uuidString < $1.uuidString }) {
                guard var record = history.first(where: { $0.id == id }) else { continue }
                change(&record); try update(record); saved += 1
            }
            status = "已整理 \(saved) 条录音"; return true
        } catch { self.error = "已保存 \(saved)/\(ids.count) 条，其他录音未修改：\(error.localizedDescription)"; return false }
    }
}

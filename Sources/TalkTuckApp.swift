import SwiftUI
import AppKit
import UniformTypeIdentifiers
import OSLog

private let feedbackDiagnosticLog = Logger(subsystem: Bundle.main.bundleIdentifier ?? "com.xsg.talktuck", category: "FeedbackDiagnostics")

/// A hidden login-item launch may never install a SwiftUI window's StateObject.
/// Keep application services alive independently of that presentation lifecycle.
@MainActor private enum ApplicationServices {
    static let state = AppState()
}

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate {
    var state: AppState?
    private var miniController: MiniRecordingController?
    private var autoRecordPrompt: AutoRecordPromptController?
    private var recordingInterruptionPrompt: RecordingInterruptionPromptController?
    @MainActor func attach(_ state: AppState) {
        self.state = state
        if miniController == nil { miniController = MiniRecordingController(state: state) }
        if autoRecordPrompt == nil { autoRecordPrompt = AutoRecordPromptController(service: state.autoRecord) }
        if recordingInterruptionPrompt == nil { recordingInterruptionPrompt = RecordingInterruptionPromptController(state: state) }
    }
    func applicationDidFinishLaunching(_ notification: Notification) {
        FeedbackDiagnostics.shared.record("app", "launch")
        attach(ApplicationServices.state)
        RecordingShortcut.shared.attach(ApplicationServices.state)
        ApplicationServices.state.startPairedLANSyncIfNeeded()
        ApplicationServices.state.startICloudSync()
        ApplicationServices.state.startCaptureCanonicalization()
        ApplicationServices.state.startSyncBacklogReminders()
        ApplicationServices.state.refreshConnectorStatuses()
        UsageAnalytics.shared.record("app_open")
        KeyConfigAnalytics.recordState()
    }
    func applicationDidBecomeActive(_ notification: Notification) {
        // 切回前台时立即补跑一次；失去焦点后仍保持后台自动同步（桌面端不能只在最前台才同步）。
        ICloudSyncCoordinator.shared.setActive(true)
        ApplicationServices.state.refreshConnectorStatuses()
        UsageAnalytics.shared.flushIfNeeded()
    }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        guard let state else { return true }
        guard state.mainWindow != nil || state.openRecordingWindow != nil else { return true }
        state.showRecordingWindow()
        return false
    }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        state?.prepareToQuit() == false ? .terminateCancel : .terminateNow
    }
    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls { _ = BrowserAuthorizationCoordinator.receive(url) }
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        state?.locked != true && state?.miniMode != true
    }

}

@main
struct TalkTuckApp: App {
    @ObservedObject private var appLanguage: AppLanguage
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
    @StateObject private var state: AppState
    init() {
        AppAppearance.shared.apply()
        _appLanguage = ObservedObject(wrappedValue: AppLanguage.shared)
        // Construct eagerly: StateObject's autoclosure may otherwise wait for
        // the first window, leaving a background launch without account services.
        let appState = ApplicationServices.state
        _state = StateObject(wrappedValue: appState)
    }
    var body: some Scene {
        WindowGroup(id: "recordings") {
            MainView(state: state)
                .environment(\.locale, appLanguage.locale)
                .background(RecordingWindowObserver(state: state).frame(width: 0, height: 0))
                .frame(minWidth: 1040, minHeight: 760)
                .font(AppTypography.body)
                .controlSize(.extraLarge)
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1440, height: 900)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button(L10n.text("导入音频或视频…")) { state.chooseAudio() }.keyboardShortcut("o").disabled(!state.canImportAudio)
            }
            CommandGroup(replacing: .saveItem) {
                Button(L10n.text("导出转录 Markdown…")) { state.export(kind: "Markdown") }.keyboardShortcut("s").disabled(state.current == nil)
            }
            CommandGroup(replacing: .appSettings) {
                SettingsLink { Text(L10n.text("设置…")) }.keyboardShortcut(",")
            }
        }
        // 菜单栏状态项常驻：启动即插入，空闲时也能从菜单栏开始录音。
        // 是否显示交给系统「设置 → 菜单栏 → TalkTuck」开关，App 不再按录音状态自动摘除。
        MenuBarExtra(isInserted: .constant(true)) {
            RecordingMenuBarView(state: state)
        } label: {
            TalkTuckMenuBarLabel(state: state)
        }
        Settings {
            RecordingAppConfigurationView(state: state)
                .environment(\.locale, appLanguage.locale)
        }
    }
}

struct MainView: View {
    enum LibrarySection: String { case overview, recordings, starred, trash }
    /// 侧栏「模型与连接」下的页面：点击后直接显示在右侧面板内，不再弹窗。
    enum UtilityPage: String { case textModels, speechModels, voiceprints, connectors, autoRecord, sync, feedback, settings }
    @ObservedObject private var appLanguage = AppLanguage.shared
    @ObservedObject var state: AppState
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings
    @State private var targeted = false
    @State private var delivering = false
    @State private var comparingTranscript: MeetingRecord?
    @State private var recovering = false
    @State private var managingCollections = false
    @State private var batchMode = false
    @State private var batchIDs = Set<UUID>()
    @State private var libraryCollapsed = false
    @State private var showingSpeakerSummary = false
    @StateObject private var imageLightbox = ImageLightboxCenter()
    @State private var isEditingTitle = false
    @FocusState private var titleFieldFocused: Bool
    @FocusState private var searching: Bool
    @State private var section: LibrarySection = .overview
    @State private var utility: UtilityPage?
    @State private var settingsSection = "recording"
    @State private var settingsRequestID = 0
    @State private var modelTab: ModelSettingsTab = .local
    @State private var connectorTab: ConnectorTab = .access
    @State private var reviewDay: Date?
    @State private var overviewDay = Calendar.current.startOfDay(for: Date())
    @State private var statusFilter = "全部"
    @ObservedObject private var cloudModels = CloudModelSettings.shared
    @ObservedObject private var localModels = SharedModelStores.optionalModels
    @State private var windowWidth: CGFloat = 1440
    @ObservedObject private var updates = UpdateChecker.shared
    @ObservedObject private var updater = AppUpdater.shared
    @State private var dismissedUpdateTag: String?
    init(state: AppState, initialFilter: String = "概览", initialUtility: String = "", initialSettingsSection: String = "recording", initialModelTab: String = "local", initialConnectorTab: String = "access", initialReview: Bool = false) {
        self.state = state
        _reviewDay = State(initialValue: initialReview ? Calendar.current.startOfDay(for: Date()) : nil)
        let initial: LibrarySection
        switch initialFilter {
        case "概览": initial = .overview
        case "收藏", "星标": initial = .starred
        case "回收站": initial = .trash
        default: initial = .recordings
        }
        _section = State(initialValue: initial)
        _utility = State(initialValue: UtilityPage(rawValue: initialUtility))
        _settingsSection = State(initialValue: initialSettingsSection)
        _modelTab = State(initialValue: ModelSettingsTab(rawValue: initialModelTab) ?? .local)
        _connectorTab = State(initialValue: ConnectorTab(rawValue: initialConnectorTab) ?? .access)
        if initialFilter == "已完成" || initialFilter == "待处理" { _statusFilter = State(initialValue: initialFilter) }
    }
    /// 侧栏的「模型与连接」入口：内嵌到右侧面板后，这些 state 标记不再弹 sheet。
    private func routeStateSheets() {
        if state.showModelDownload { state.showModelDownload = false; utility = .speechModels }
        if state.showSettings { state.showSettings = false; showSettingsSection("recording") }
    }
    private let accent = TalkTuckTheme.accent
    private var missingMicrophone: Bool { state.error?.contains("没有可用的麦克风输入设备") == true }
    private var visibleHistory: [MeetingRecord] {
        state.filteredHistory.filter { record in
            switch section {
            case .starred: return record.isStarred
            case .recordings: return statusFilter == "全部" || (statusFilter == "已完成" ? record.status == .completed : record.status != .completed)
            default: return true
            }
        }
    }
    private func playSearchResult() {
        guard !state.search.isEmpty, section != .trash else { return }
        let results = visibleHistory
        guard let hit = results.first(where: { $0.id == state.selection }) ?? results.first else { return }
        state.openSearchResult(hit.id, play: true)
    }

    private func libraryRow(_ record: MeetingRecord) -> some View {
        let selected = state.selection == record.id
        let metadata = libraryMetadata(record)
        let group = state.organization.group(record.groupID)?.name
        let status = record.queuedTranscriptionAt != nil ? "等待转录，" : (record.status == .completed ? "已完成，" : "待处理，")
        let label = record.lanTranscriptionLabel.map { L10n.format("上次同步：{0}", L10n.text($0)) + ", " } ?? L10n.text(status)
        let selection = Binding<Bool>(get: { batchIDs.contains(record.id) }, set: { checked in
            if checked { batchIDs.insert(record.id) } else { batchIDs.remove(record.id) }
        })
        return HStack(spacing: 6) {
            if batchMode {
                Toggle(L10n.text("选择 \(record.title)"), isOn: selection)
                    .labelsHidden().toggleStyle(.checkbox).disabled(state.locked)
            }
            Button {
                if state.search.isEmpty { state.select(record.id) }
                else { state.openSearchResult(record.id, play: false) }
            } label: {
                RecordingLibraryRow(record: record, selected: selected, metadata: metadata, groupName: group,
                                    match: state.searchPreview(for: record), query: state.search)
            }.buttonStyle(.plain).frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
                .contextMenu { recordingMenu(record) }
        }.accessibilityAddTraits(selected ? .isSelected : [])
            .accessibilityLabel(record.title + ", " + label + metadata + (group.map { ", " + $0 } ?? ""))
    }

    private var emptyFilter: Bool {
        section != .trash && section != .overview && (!state.search.isEmpty || section == .starred || statusFilter != "全部" || !state.groupFilter.isEmpty) && visibleHistory.isEmpty
    }

    var body: some View {
        recordingWorkspace
            .overlay {
                if let item = imageLightbox.item {
                    ImageLightboxOverlay(content: item.content) { imageLightbox.dismiss() }
                        .transition(.opacity)
                        .zIndex(1000)
                }
            }
            .onAppear {
                state.openRecordingWindow = { openWindow(id: "recordings") }; feedbackDiagnosticLog.notice("Main window opened")
                let preview = ProcessInfo.processInfo.environment
                if preview["TALKTUCK_PREVIEW_LIST_COLLAPSED"] == "1" { libraryCollapsed = true }
                if preview["TALKTUCK_PREVIEW_SPEAKERS"] == "1" { showingSpeakerSummary = true }
                if let image = preview["TALKTUCK_PREVIEW_IMAGE"] {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                        guard let record = state.current else { return }
                        switch image {
                        case "poster":
                            if let visual = record.visualSummary { imageLightbox.showPoster(template: visual.template, summary: visual) }
                        case "mindmap":
                            if let visual = record.visualSummary { imageLightbox.showMindMap(visual.mind) }
                        case "photo":
                            if let photo = record.recordingEvents.first(where: { $0.kind == .photo }) {
                                imageLightbox.showPhoto(url: state.recordingPhotoURL(for: photo))
                            }
                        default: break
                        }
                    }
                }
            }
            .task {
                AppUpdater.shared.consumeRelaunchResult()
                while !Task.isCancelled {
                    await updates.checkIfDue()
                    let delay = max(60, updates.secondsUntilNextScheduledCheck())
                    do {
                        try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                    } catch {
                        return
                    }
                }
            }
            .alert(L10n.text("更新未完成"), isPresented: Binding(get: { updater.lastRelaunchFailure != nil }, set: { if !$0 { updater.dismissRelaunchFailure() } })) {
                Button(L10n.text("好"), role: .cancel) {}
            } message: {
                Text(updater.lastRelaunchFailure ?? "")
            }
            .onChange(of: analyticsPage, initial: true) { _, page in
                UsageAnalytics.shared.record("page_view", ["page": page])
            }
            .onChange(of: state.recording) { _, recording in
                feedbackDiagnosticLog.notice("Recording active: \(recording, privacy: .public)")
                FeedbackDiagnostics.shared.record("recording", "active-changed", fields: ["active": recording])
            }
            .onChange(of: state.busy) { _, busy in
                feedbackDiagnosticLog.notice("Processing active: \(busy, privacy: .public)")
                FeedbackDiagnostics.shared.record("processing", "busy-changed", fields: ["busy": busy])
            }
            .onChange(of: state.paused) { _, paused in FeedbackDiagnostics.shared.record("recording", "pause-changed", fields: ["paused": paused]) }
            .onChange(of: state.transcriptPhase) { _, phase in FeedbackDiagnostics.shared.record("transcription", "phase-changed", fields: ["phase": phase.rawValue]) }
            .onChange(of: state.error != nil) { _, hasError in FeedbackDiagnostics.shared.record("app", "error-state-changed", fields: ["hasError": hasError]) }
            .onChange(of: state.recordingNavigationRevision) { _, _ in statusFilter = "全部"; batchMode = false }
            .onChange(of: state.pendingImportedRecordingID) { _, id in
                guard let id else { return }
                openLibraryRecord(id)
                state.pendingImportedRecordingID = nil
            }
            .sheet(isPresented: $managingCollections) { CollectionManager(state: state) }
            .onChange(of: state.history.map(\.id)) { _, _ in batchIDs.formIntersection(Set(state.history.map(\.id))) }
            .sheet(isPresented: $recovering) { CaptureRecoveryView(state: state) }
            .sheet(isPresented: $delivering) { RecordingDeliveryView(state: state) }
            .sheet(item: $state.deletionRequest) { record in ConfirmTrashView(state: state, record: record) }
            .onChange(of: state.showModelDownload) { _, show in if show { routeStateSheets() } }
            .onChange(of: state.showSettings) { _, show in if show { routeStateSheets() } }
            .onAppear { routeStateSheets() }
            .sheet(isPresented: Binding(get: { state.error != nil && !missingMicrophone }, set: { if !$0 && !missingMicrophone { state.error = nil } })) {
                TalkTuckErrorView(message: state.error ?? "", close: { state.error = nil }, retry: state.errorRetry == nil ? nil : { state.retryLastError() }, openScreenCaptureSettings: state.showScreenCaptureSettings ? {
                    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") { NSWorkspace.shared.open(url) }
                } : nil)
            }
    }

    // MARK: Window shell

    private var recordingWorkspace: some View {
        HStack(spacing: 0) {
            sidebarRail
            pageSurface
        }
        .font(AppTypography.body)
        .buttonStyle(TalkTuckSecondaryButtonStyle())
        .tint(TalkTuckTheme.accent)
        .foregroundStyle(TalkTuckTheme.ink)
        .background(LinearGradient(colors: [TalkTuckTheme.sidebarTop, TalkTuckTheme.sidebarBottom], startPoint: .top, endPoint: .bottom))
        .environmentObject(imageLightbox)
        .overlay(alignment: .bottom) {
            if state.recording && !state.miniMode && (state.showsInlineRecorder || emptyFilter || utility != nil || section == .trash || section == .overview) && !missingMicrophone, let controller = state.miniController {
                MiniRecordingView(state: state, controller: controller, inline: true).padding(.bottom, 28)
                    .onAppear { state.setInlineRecorderVisible(true) }
                    .onDisappear { state.setInlineRecorderVisible(false) }
            }
        }
        .sheet(item: $comparingTranscript) { record in
            if let previous = record.previousTranscript {
                TranscriptComparison(record: record, previous: previous) {
                    guard state.current == record else { comparingTranscript = nil; return }
                    if state.restoreTranscript(id: record.id) { comparingTranscript = nil }
                }
            }
        }
        .sheet(isPresented: $showingSpeakerSummary) { SpeakerSummarySheetMac(state: state) }
        .background(GeometryReader { geometry in
            Color.clear.onAppear { windowWidth = geometry.size.width }
                .onChange(of: geometry.size.width) { _, width in windowWidth = width }
        })
        .onKeyPress(.space, phases: .down) { key in
            guard key.modifiers.isEmpty, state.canPlayCurrentRecording, !isEditingTitle, !searching, !state.editingTranscript,
                  !(NSApp.keyWindow?.firstResponder is NSTextView) else { return .ignored }
            state.togglePlayback()
            return .handled
        }
    }

    /// 当前展示的页面标识，只用于匿名使用统计的白名单枚举，不包含录音或账号信息。
    private var analyticsPage: String {
        if let utility {
            switch utility {
            case .textModels: return "text_models"
            case .speechModels: return "speech_models"
            case .voiceprints: return "voiceprints"
            case .connectors: return "connectors"
            case .autoRecord: return "auto_record"
            case .sync: return "sync"
            case .feedback: return "feedback"
            case .settings: return "settings"
            }
        }
        switch section {
        case .overview: return reviewDay == nil ? "overview" : "daily_review"
        case .recordings: return "recordings"
        case .starred: return "starred"
        case .trash: return "trash"
        }
    }

    private var pageSurface: some View {
        ZStack {
            TalkTuckTheme.window
            if let utility {
                utilityPage(utility)
            } else {
                switch section {
                case .overview:
                    if let day = reviewDay { reviewPage(day) } else { overviewPage }
                case .recordings, .starred, .trash:
                    libraryPage
                }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 15, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 15, style: .continuous).stroke(TalkTuckTheme.border, lineWidth: 1))
        .padding(.top, 10).padding(.bottom, 10).padding(.trailing, 10).padding(.leading, 4)
        .tint(TalkTuckTheme.accent)
    }

    // MARK: 模型与连接（右侧面板内嵌页）

    @ViewBuilder
    private func utilityPage(_ page: UtilityPage) -> some View {
        switch page {
        case .textModels:
            TextModelSettingsView(state: state, initialTab: modelTab)
        case .speechModels:
            SpeechModelSettingsView(state: state, initialTab: modelTab)
        case .voiceprints:
            VoiceprintSettingsView(state: state, openSync: { utility = .sync })
        case .connectors:
            ConnectorsView(state: state, tab: $connectorTab)
        case .autoRecord:
            AutoRecordView(state: state)
        case .sync:
            MacLANSyncView(state: state) { id in
                utility = nil
                openLibraryRecord(id)
            }
        case .feedback:
            utilityScroll { FeedbackMailView(embedded: true) }
        case .settings:
            RecordingAppConfigurationView(state: state, initialSection: settingsSection, embedded: true)
                .id(settingsRequestID)
        }
    }

    private func utilityScroll<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        ScrollView {
            content()
                .padding(.horizontal, 34).padding(.top, 26).padding(.bottom, 34)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(TalkTuckTheme.window)
        .focusEffectDisabled()
    }

    private func openLibraryRecord(_ id: UUID) {
        utility = nil
        reviewDay = nil
        state.search = ""; state.groupFilter = ""
        section = .recordings; statusFilter = "全部"
        state.select(id)
    }

    /// 每日回顾：与 iPhone 端同一套内容结构与像素场景显影；铺满右侧面板，窄窗/全屏都按阅读列居中。
    private func reviewPage(_ day: Date) -> some View {
        let calendar = Calendar.current
        let records = state.history.filter { calendar.isDate($0.created, inSameDayAs: day) }
        return DailyReviewPage(
            digest: DailyReviewDigest(day: day, records: records, synced: state.syncediPhoneReview(for: day)),
            back: { reviewDay = nil },
            openRecord: { id in openLibraryRecord(id) })
    }

    private var overviewPage: some View {
        OverviewView(state: state,
            selectedDay: $overviewDay,
            openRecord: { id in openLibraryRecord(id) },
            openReview: { day in let normalized = calendarDay(day); overviewDay = normalized; reviewDay = normalized },
            openRecordings: { section = .recordings },
            startRecording: { section = .recordings; statusFilter = "全部"; showNewRecordingSetup() },
            importAudio: { state.chooseAudio() },
            showTextModels: { utility = .textModels },
            showSpeechModels: { utility = .speechModels },
            showVoiceprints: { utility = .voiceprints },
            showHotwords: { showSettingsSection("hotwords") },
            showSyncSettings: { utility = .sync },
            searchRecordings: { section = .recordings; DispatchQueue.main.async { searching = true } }
        )
    }

    private func calendarDay(_ day: Date) -> Date { Calendar.current.startOfDay(for: day) }

    // MARK: Rail

    private var sidebarRail: some View {
        VStack(alignment: .leading, spacing: 0) {
            TalkTuckWindowDragArea().frame(height: 24)
            HStack(spacing: 9) {
                TalkTuckLogo(size: 28)
                TalkTuckWordmark(size: 25)
                Spacer(minLength: 0)
            }.padding(.horizontal, 8).padding(.top, 4).padding(.bottom, 22)
            ScrollView {
                VStack(alignment: .leading, spacing: 3) {
                    railSectionTitle("资料库")
                    railButton("概览", symbol: "square.grid.2x2", active: utility == nil && section == .overview) { utility = nil; reviewDay = nil; section = .overview }
                    railButton("录音", symbol: "list.bullet.rectangle", active: utility == nil && section == .recordings, count: state.history.count) { utility = nil; reviewDay = nil; section = .recordings }
                    railButton("收藏", symbol: "star", active: utility == nil && section == .starred, count: state.history.filter(\.isStarred).count) { utility = nil; reviewDay = nil; section = .starred }
                    railButton("回收站", symbol: "trash", active: utility == nil && section == .trash, count: state.trashedHistory.count) { utility = nil; reviewDay = nil; section = .trash }
                    Divider().overlay(TalkTuckTheme.border).padding(.vertical, 14).padding(.horizontal, 4)
                    railSectionTitle("模型与连接")
                    railButton("文本模型", symbol: "key", active: utility == .textModels,
                               dot: (localModels.activeID != nil || cloudModels.enabledTextProvider != nil || cloudModels.enabledCustomTextProvider != nil) ? nil : TalkTuckTheme.warning) { utility = .textModels }
                    railButton("语音模型", symbol: "waveform", active: utility == .speechModels,
                               dot: (state.speechModels.ready || cloudModels.enabledSpeechProvider != nil) ? nil : TalkTuckTheme.warning) { utility = .speechModels }
                    railButton("我的声纹", symbol: "person.wave.2", active: utility == .voiceprints) { utility = .voiceprints }
                    railButton("连接器", symbol: "puzzlepiece.extension", active: utility == .connectors) { utility = .connectors }
                    railButton("自动录制", symbol: "record.circle", active: utility == .autoRecord,
                               dot: state.autoRecord.stageIsRecording ? TalkTuckTheme.activeBadge : nil) { utility = .autoRecord }
                    railButton("iPhone 同步", symbol: "iphone", active: utility == .sync) { utility = .sync }
                }
            }
            Spacer(minLength: 8)
            // 底部固定入口：意见反馈与设置和上面的资料库 / 模型入口分开。
            VStack(spacing: 3) {
                Divider().overlay(TalkTuckTheme.border).padding(.horizontal, 4).padding(.bottom, 8)
                railButton("意见反馈", symbol: "bubble.left.and.bubble.right", active: utility == .feedback) { utility = .feedback }
                if let release = updates.available {
                    HStack(spacing: 4) {
                        updateRailButton(release)
                        railButton("设置", symbol: "gearshape", active: utility == .settings) { showSettingsSection("recording") }
                            .help(L10n.text("录音、个人热词与本机资料"))
                    }
                } else {
                    railButton("设置", symbol: "gearshape", active: utility == .settings) { showSettingsSection("recording") }
                        .help(L10n.text("录音、个人热词与本机资料"))
                }
            }
        }
        .padding(.horizontal, 14).padding(.bottom, 14)
        .frame(width: 226)
        .frame(maxHeight: .infinity, alignment: .top)
        .disabled(false)
    }

    private func railSectionTitle(_ title: String) -> some View {
        Text(L10n.text(title)).font(.system(size: 11, weight: .semibold)).foregroundStyle(TalkTuckTheme.muted)
            .padding(.horizontal, 12).padding(.bottom, 6).padding(.top, 2)
    }

    private func showSettingsSection(_ section: String) {
        settingsSection = section
        settingsRequestID += 1
        utility = .settings
    }

    /// 有可用新版本时常驻在底部设置入口左侧；点击进入「设置 → 关于」查看增量/完整更新。
    private func updateRailButton(_ release: UpdateChecker.AvailableRelease) -> some View {
        Button { showSettingsSection("about") } label: {
            HStack(spacing: 11) {
                Image(systemName: "arrow.down.circle.fill")
                    .font(.system(size: 13, weight: .semibold)).frame(width: 18)
                Text(L10n.text("更新")).font(.system(size: 14, weight: .semibold))
                Spacer(minLength: 0)
            }
            .foregroundStyle(TalkTuckTheme.highlightInk)
            .padding(.horizontal, 12).padding(.vertical, 9)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(TalkTuckTheme.highlight, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(TalkTuckTheme.highlightInk.opacity(0.2), lineWidth: 1))
            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(.plain).focusEffectDisabled()
        .help(L10n.format("有新版本 {0} 可用。", release.displayVersion))
        .accessibilityLabel(L10n.text("更新"))
        .accessibilityHint(L10n.format("有新版本 {0} 可用。", release.displayVersion))
        .accessibilityIdentifier("rail-update")
    }

    private func railButton(_ title: String, symbol: String, active: Bool, count: Int? = nil, dot: Color? = nil, action: @escaping () -> Void) -> some View {
        Button(action: action) { railLabel(L10n.text(title), symbol: symbol, active: active, count: count, dot: dot) }
            .buttonStyle(.plain).focusEffectDisabled()
            .disabled(!state.canBrowseRecordings && title != "意见反馈")
            .accessibilityAddTraits(active ? .isSelected : [])
            .accessibilityLabel(L10n.text(title))
    }

    private func railLabel(_ title: String, symbol: String, active: Bool, count: Int? = nil, dot: Color? = nil) -> some View {
        HStack(spacing: 11) {
            Image(systemName: TalkTuckTheme.iconName(symbol, active: active))
                .font(.system(size: 13, weight: active ? .semibold : .medium))
                .symbolRenderingMode(.monochrome).frame(width: 18)
                .foregroundStyle(active ? TalkTuckTheme.accent : TalkTuckTheme.muted)
            Text(title).font(.system(size: 14, weight: active ? .semibold : .regular))
                .foregroundStyle(TalkTuckTheme.ink)
            Spacer(minLength: 4)
            if let dot { Circle().fill(dot).frame(width: 7, height: 7).help(L10n.text(title) + " · " + L10n.text("待配置")) }
            if let count, count > 0 { Text("\(count)").font(.system(size: 12)).foregroundStyle(TalkTuckTheme.muted).monospacedDigit() }
        }
        .padding(.horizontal, 12).padding(.vertical, 9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(active ? TalkTuckTheme.selection : .clear, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .contentShape(RoundedRectangle(cornerRadius: 10))
    }

    // MARK: Library page

    @ViewBuilder
    private var libraryPage: some View {
        if section == .trash {
            libraryDetail
                .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity, alignment: .topLeading)
                .background(TalkTuckTheme.surface)
        } else {
            HStack(alignment: .top, spacing: 0) {
                if !libraryCollapsed {
                    libraryColumn
                        .frame(width: windowWidth <= 1100 ? 254 : 292)
                        .padding(.leading, 20).padding(.trailing, 14).padding(.top, 22).padding(.bottom, 12)
                        .frame(maxHeight: .infinity, alignment: .top)
                    Rectangle().fill(TalkTuckTheme.border).frame(width: 1)
                }
                libraryDetail
                    .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity, alignment: .topLeading)
                    .background(TalkTuckTheme.surface)
            }
        }
    }

    private var libraryColumn: some View {
        VStack(alignment: .leading, spacing: 10) {
            libraryHeading
            recordingSearchField
            organizationFilters
            if state.recording && !state.isViewingRecording {
                Button {
                    statusFilter = "全部"
                    state.returnToRecording()
                } label: {
                    Label(L10n.text("返回正在录音"), systemImage: "record.circle.fill")
                        .font(.system(size: 12, weight: .semibold)).foregroundStyle(TalkTuckTheme.recording)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 12).padding(.vertical, 9)
                        .background(TalkTuckTheme.recording.opacity(0.08), in: Capsule())
                }.buttonStyle(.plain).accessibilityLabel(L10n.text("返回正在录音"))
            }
            if state.importingAudioCount > 0 {
                Text(L10n.text("正在导入音频")).font(AppTypography.secondary).foregroundStyle(TalkTuckTheme.muted)
            }
            if state.canImportAudio && state.shouldQueueImportedAudio && section != .trash {
                Text(L10n.text("新导入的音频将排队转录"))
                    .font(.system(size: 12)).foregroundStyle(TalkTuckTheme.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            batchToolbar
            recordingList
        }
    }

    private var librarySectionTitle: String {
        switch section {
        case .starred: return L10n.text("收藏")
        case .trash: return L10n.text("回收站")
        default: return L10n.text("录音")
        }
    }

    private var libraryHeading: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(librarySectionTitle).font(AppTypography.displaySmall).foregroundStyle(TalkTuckTheme.ink)
            if section != .trash {
                Text("\(visibleHistory.count)").font(AppTypography.secondary).foregroundStyle(TalkTuckTheme.muted).monospacedDigit()
            }
            Spacer(minLength: 6)
            Button(L10n.text(batchMode ? "完成" : "选择")) { batchMode.toggle(); batchIDs = [] }.buttonStyle(.plain).font(AppTypography.secondary).foregroundStyle(TalkTuckTheme.muted).disabled(state.locked || section == .trash).accessibilityLabel(L10n.text(batchMode ? "完成批量整理" : "批量整理"))
            Menu {
                Button(L10n.text("全部")) { statusFilter = "全部" }
                Button(L10n.text("已完成")) { statusFilter = "已完成" }
                Button(L10n.text("待处理")) { statusFilter = "待处理" }
            } label: { Image(systemName: "line.3.horizontal.decrease") }.menuStyle(.borderlessButton).fixedSize()
                .foregroundStyle(TalkTuckTheme.muted)
                .accessibilityLabel(L10n.text("按处理状态筛选"))
                .disabled(section != .recordings)
        }
    }

    private var recordingSearchField: some View {
        HStack(spacing: 8) {
            Button { searching = true } label: {
                Image(systemName: "magnifyingglass").font(.system(size: 12)).foregroundStyle(TalkTuckTheme.muted)
            }.buttonStyle(.plain).keyboardShortcut("f").accessibilityLabel(L10n.text("搜索录音名称或内容…"))
            TextField(L10n.text("搜索录音名称或内容…"), text: $state.search).textFieldStyle(.plain).font(.system(size: 13))
                .focused($searching).onSubmit(playSearchResult)
            if !state.search.isEmpty {
                Button { state.search = "" } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.plain).foregroundStyle(TalkTuckTheme.muted).accessibilityLabel(L10n.text("清除搜索"))
            }
        }.padding(.horizontal, 12).padding(.vertical, 9).background(TalkTuckTheme.surface, in: Capsule())
            .overlay(Capsule().stroke(TalkTuckTheme.border))
    }

    private var groupedHistory: [(day: Date, records: [MeetingRecord])] {
        let calendar = Calendar.current
        let groups = Dictionary(grouping: visibleHistory) { calendar.startOfDay(for: $0.created) }
        return groups.keys.sorted(by: >).map { day in
            (day, (groups[day] ?? []).sorted { $0.created > $1.created })
        }
    }

    private func dayHeader(_ date: Date) -> String {
        let calendar = Calendar.current
        if calendar.isDateInToday(date) { return L10n.text("今天") }
        if calendar.isDateInYesterday(date) { return L10n.text("昨天") }
        let formatter = DateFormatter(); formatter.locale = L10n.locale
        formatter.dateFormat = L10n.text("M月d日 EEE")
        return formatter.string(from: date)
    }

    private var recordingList: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 2) {
                if visibleHistory.isEmpty && !emptyFilter {
                    VStack(spacing: 8) {
                        Image(systemName: section == .starred ? "star" : "waveform").font(.system(size: 18)).foregroundStyle(TalkTuckTheme.muted)
                        Text(L10n.text(section == .starred ? "暂无收藏录音" : "还没有录音")).font(AppTypography.secondary).foregroundStyle(TalkTuckTheme.muted)
                    }.frame(maxWidth: .infinity).padding(.top, 44)
                }
                ForEach(groupedHistory, id: \.day) { group in
                    Text(dayHeader(group.day)).font(.system(size: 11, weight: .semibold)).foregroundStyle(TalkTuckTheme.muted)
                        .padding(.horizontal, 10).padding(.top, 12).padding(.bottom, 4)
                    ForEach(group.records) { record in libraryRow(record) }
                }
            }
        }.focusable().focusEffectDisabled().onMoveCommand { direction in
            let records = visibleHistory
            guard state.canBrowseRecordings, !records.isEmpty else { return }
            let current = records.firstIndex { $0.id == state.selection } ?? -1
            if direction == .down { state.select(records[min(records.count - 1, current + 1)].id) }
            if direction == .up { state.select(records[max(0, current - 1)].id) }
        }.frame(minHeight: 0, maxHeight: .infinity).layoutPriority(-1)
            .disabled(!state.canBrowseRecordings)
    }

    private var libraryDetail: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let release = updates.available, dismissedUpdateTag != release.tag { updateBanner(release) }
            if libraryCollapsed && section != .trash && (state.current == nil || emptyFilter || missingMicrophone) {
                HStack { listToggleButton; Spacer(minLength: 0) }
            }
            if section == .trash {
                RecordingTrashView(state: state) { section = .recordings; statusFilter = "全部" }
            } else if emptyFilter {
                emptySearchResults
            } else {
                recordingHeader
                recordingContent
            }
        }.padding(28).frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity, alignment: .topLeading).background(TalkTuckTheme.surface)
    }

    private var emptySearchResults: some View {
        VStack(spacing: 22) {
            Image(systemName: state.search.isEmpty && section == .starred ? "star" : "magnifyingglass").font(.system(size: 26)).foregroundStyle(TalkTuckTheme.highlightInk)
                .frame(width: 92, height: 92)
                .background(TalkTuckTheme.highlight, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).stroke(TalkTuckTheme.highlightInk.opacity(0.14), lineWidth: 1))
                .rotationEffect(.degrees(-7)).padding(.bottom, 6)
            Text(L10n.text(section == .starred && state.groupFilter.isEmpty && state.search.isEmpty ? "暂无收藏录音" : "没有找到相关录音")).font(AppTypography.displayTitle(24))
            Text(L10n.text("调整搜索或分组筛选，也可以导入新的音频。"))
                .font(AppTypography.body).foregroundStyle(TalkTuckTheme.muted)
            Button(L10n.text(state.search.isEmpty ? "查看录音" : "清除搜索")) { state.search = ""; state.groupFilter = ""; section = .recordings; statusFilter = "全部" }.buttonStyle(TalkTuckPrimaryButtonStyle())
        }.padding(.top, 90).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    @ViewBuilder
    private var recordingHeader: some View {
        if missingMicrophone {
            Spacer(minLength: 12)
            missingMicrophoneView
        } else if state.current != nil {
            meetingToolbar
            if state.canShowAgentOnboarding && !delivering && !recovering {
                TalkTuckCard(quiet: true) { AgentConnectionView(state: state, onboarding: true) }
            }
            recordingNotices
        } else {
            Spacer(minLength: 12)
            captureCard.frame(maxWidth: 438).frame(maxWidth: .infinity)
        }
    }

    @ViewBuilder
    private var recordingNotices: some View {
        if let issue = state.recordingIssue, state.isViewingRecording {
            HStack(spacing: 16) {
                Label(L10n.text(issue), systemImage: "exclamationmark.triangle")
                Text(L10n.text("已有录音已保留。"))
                if state.canRetryMicrophone { Button(L10n.text("重试并继续")) { state.pauseRecording() } }
                Button(L10n.text("停止并保存")) { state.toggleRecording() }
                Spacer(minLength: 0)
            }.font(AppTypography.secondary).foregroundStyle(TalkTuckTheme.warning).padding(14)
                .background(TalkTuckTheme.warning.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
        } else if state.busy && state.selection == state.transcriptionRecordingID && !state.recording {
            transcriptionProgressBanner
        }
        if let message = state.current?.recoveryMessage ?? state.current?.captureWarnings.last, !message.isEmpty, !state.isViewingRecording {
            HStack(alignment: .top) {
                Label(L10n.text(message), systemImage: "exclamationmark.circle").font(AppTypography.secondary).foregroundStyle(TalkTuckTheme.muted)
                Spacer()
                if state.current?.pendingAudioFiles.isEmpty == false {
                    Button(L10n.text("继续转录")) { state.transcribe() }.disabled(state.locked || !state.hasTranscriptionBackend)
                }
                Button(L10n.text("检查原轨…")) { recovering = true }.disabled(state.locked)
            }
        }
    }

    @ViewBuilder
    private var recordingContent: some View {
        if !state.syncStatus.isEmpty { compactSyncFeedback }
        if !state.minutesStatus.isEmpty { compactMinutesFeedback }
        if !state.speechModels.ready && state.activeCloudSpeechProvider == nil && state.current != nil && !missingMicrophone && !state.isViewingRecording { modelDownloadBanner }
        if missingMicrophone {
            Spacer(minLength: 0)
        } else if state.current == nil {
            Spacer(minLength: 12)
        } else {
            MeetingReadingView(state: state).frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        if state.current != nil && !(state.isViewingRecording && state.deferredTranscriptionReason != nil) &&
            (state.locked || state.transcriptPhase == .failed || state.agentPublicationError != nil || state.status.hasPrefix("已重试")) {
            HStack(spacing: 8) {
                Circle().fill(state.locked ? TalkTuckTheme.warning : accent).frame(width: 6, height: 6)
                Text(L10n.processingStatus(state.status)).lineLimit(1)
                Spacer()
                if state.current != nil { Text(L10n.text("\(state.text.count) 字符")) }
            }.font(AppTypography.secondary).foregroundStyle(TalkTuckTheme.muted)
        }
    }

    private func updateBanner(_ release: UpdateChecker.AvailableRelease) -> some View {
        HStack(spacing: 12) {
            Image(systemName: "arrow.down.circle.fill").font(.system(size: 16)).foregroundStyle(TalkTuckTheme.highlightInk)
            VStack(alignment: .leading, spacing: 2) {
                Text(L10n.format("有新版本 {0} 可用。", release.displayVersion)).font(.system(size: 13, weight: .semibold))
                if let summary = updater.statusSummary, updater.targetTag == release.tag {
                    Text(summary).font(AppTypography.secondary).foregroundStyle(TalkTuckTheme.muted)
                } else if case .failed(let message) = updater.phase, updater.targetTag == release.tag {
                    Text(L10n.format("更新失败：{0}", message)).font(AppTypography.secondary).foregroundStyle(TalkTuckTheme.warning)
                } else {
                    Text(L10n.text("更新不会改动已有录音和资料。")).font(AppTypography.secondary).foregroundStyle(TalkTuckTheme.muted)
                }
            }
            Spacer(minLength: 8)
            if updater.isBusy && updater.targetTag == release.tag {
                ProgressView().controlSize(.small)
            } else if AppUpdater.preferredMode(for: release) != nil {
                Button(L10n.text("立即更新")) { updater.start(release) }
            } else {
                Button(L10n.text("查看更新")) { NSWorkspace.shared.open(release.pageURL) }
            }
            Button { dismissedUpdateTag = release.tag } label: {
                Image(systemName: "xmark").font(.system(size: 11, weight: .semibold))
                    .frame(width: 22, height: 22).contentShape(Rectangle())
            }.buttonStyle(.plain).foregroundStyle(TalkTuckTheme.muted)
                .accessibilityLabel(L10n.text("关闭更新提醒"))
                .help(L10n.text("关闭更新提醒"))
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
        .background(TalkTuckTheme.highlight, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(TalkTuckTheme.highlightInk.opacity(0.18), lineWidth: 1))
    }

    private var organizationFilters: some View {
        HStack(spacing: 8) {
            Image(systemName: "folder").font(.system(size: 12)).foregroundStyle(TalkTuckTheme.muted)
            Picker(L10n.text("分组筛选"), selection: $state.groupFilter) {
                Text(L10n.text("所有分组")).tag("")
                Text(L10n.text("未分组")).tag("ungrouped")
                ForEach(state.organization.groups) { Text($0.name).tag($0.id.uuidString) }
            }.pickerStyle(.menu).labelsHidden().accessibilityLabel(L10n.text("分组筛选")).frame(maxWidth: .infinity, alignment: .leading).disabled(!state.canBrowseRecordings)
            if !state.groupFilter.isEmpty {
                Button { state.groupFilter = "" } label: { Image(systemName: "xmark.circle") }.buttonStyle(.plain).foregroundStyle(TalkTuckTheme.muted).accessibilityLabel(L10n.text("清除分组筛选"))
            }
            Button { managingCollections = true } label: { Image(systemName: "folder.badge.plus") }.buttonStyle(.plain).foregroundStyle(TalkTuckTheme.muted).accessibilityLabel(L10n.text("管理分组")).disabled(state.locked)
        }.font(AppTypography.secondary).padding(.horizontal, 6).controlSize(.regular)
    }
    @ViewBuilder private var batchToolbar: some View {
        if batchMode {
            HStack(spacing: 12) {
                Text(L10n.text("已选 \(batchIDs.count)")).foregroundStyle(TalkTuckTheme.muted)
                Spacer(minLength: 0)
                Button(L10n.text("全选当前")) { batchIDs = Set(visibleHistory.map(\.id)) }
                Menu(L10n.text("移动到")) { organizeMenu(ids: batchIDs) }.disabled(batchIDs.isEmpty)
            }.font(AppTypography.secondary).padding(.horizontal, 10).disabled(state.locked || section == .trash)
        }
    }
    @ViewBuilder private func organizeMenu(ids: Set<UUID>) -> some View {
        Button(L10n.text("未分组")) { _ = state.setGroup(nil, recordIDs: ids) }
        ForEach(state.organization.groups.filter { group in state.history.filter { ids.contains($0.id) }.allSatisfy { $0.userId == group.userId } }) { group in Button(group.name) { _ = state.setGroup(group.id, recordIDs: ids) } }
    }
    @ViewBuilder private func recordingMenu(_ record: MeetingRecord) -> some View {
        Button(L10n.text(record.isStarred ? "取消收藏" : "收藏")) { state.toggleStar(recordingID: record.id) }.disabled(state.locked)
        Menu(L10n.text("移动到分组")) {
            Button { _ = state.setGroup(nil, recordIDs: [record.id]) } label: {
                Label(L10n.text("未分组"), systemImage: record.groupID == nil ? "checkmark" : "folder")
            }
            ForEach(state.organization.groups.filter { $0.userId == record.userId }) { group in
                Button { _ = state.setGroup(group.id, recordIDs: [record.id]) } label: {
                    Label(group.name, systemImage: record.groupID == group.id ? "checkmark" : "folder")
                }
            }
            Divider()
            Button(L10n.text("管理分组")) { managingCollections = true }
        }.disabled(state.locked)
        Menu(L10n.text("导出")) {
            Section(L10n.text("文字")) {
                Button(L10n.text("TXT 文字稿")) { state.export(kind: "文本", recordingID: record.id) }
                Button(L10n.text("Markdown 文稿")) { state.export(kind: "Markdown", recordingID: record.id) }
                Button(L10n.text("JSON 数据")) { state.export(kind: "JSON", recordingID: record.id) }
                Button(L10n.text("原始 SRT 字幕")) { state.export(kind: "字幕", recordingID: record.id) }
                    .disabled(record.subtitles.isEmpty)
            }
            Section(L10n.text("音频")) {
                Button(L10n.text("导出全部音频…")) { state.exportAudio(recordingID: record.id) }
                    .disabled(record.audioFiles.isEmpty)
                if state.feishuAccount.minutesReady {
                    Button(L10n.text("飞书妙记")) { exportMinutes(recordID: record.id) }
                        .disabled(!state.canExportFeishuMinutes(recording: record))
                }
            }
            let destinations = state.configuredSyncDestinations
            if !destinations.isEmpty {
                Section(L10n.text("在线文档")) {
                    ForEach(destinations) { destination in
                        Button(L10n.text(destination.rawValue)) { exportOnline(recordID: record.id, destination: destination) }
                            .disabled(!state.canSync(recording: record))
                    }
                }
            }
        }.disabled(state.locked)
        Divider()
        Button(L10n.text("移到回收站…"), role: .destructive) { state.requestTrash(record.id) }.disabled(state.locked)
    }

    /// 右键导出直接作用于被点击的录音：先选中它，再走已有的同步/妙记流程，避免误用当前选中项。
    private func selectForContextExport(_ recordID: UUID) -> Bool {
        state.openSearchResult(recordID, play: false)
        return state.selection == recordID
    }

    private func exportOnline(recordID: UUID, destination: PersonalDestination) {
        guard selectForContextExport(recordID) else { return }
        state.syncDestination = destination
        state.syncMeeting()
    }

    private func exportMinutes(recordID: UUID) {
        guard selectForContextExport(recordID) else { return }
        state.exportToFeishuMinutes()
    }

    private var missingMicrophoneView: some View {
        VStack(spacing: 18) {
            Image(systemName: "mic.slash.fill").font(.system(size: 30)).foregroundStyle(TalkTuckTheme.recording)
                .frame(width: 76, height: 76).background(TalkTuckTheme.recording.opacity(0.1), in: Circle())
            Text(L10n.text("未找到麦克风")).font(AppTypography.displayTitle(24))
            Text(L10n.text("无法检测到可用的麦克风设备。请连接麦克风，\n或选择其他音源，也可在系统设置中检查输入设备。"))
                .foregroundStyle(TalkTuckTheme.muted).multilineTextAlignment(.center)
            Button { state.recordingMode = .systemAudio; state.error = nil } label: {
                recoveryChoice("录制系统声音", detail: "录制线上会议、视频或电脑播放的声音", symbol: "desktopcomputer")
            }.buttonStyle(.plain)
            Button {
                if let url = URL(string: "x-apple.systempreferences:com.apple.Sound-Settings.extension") { NSWorkspace.shared.open(url) }
            } label: {
                recoveryChoice("打开声音设置", detail: "检查麦克风并选择可用的输入设备", symbol: "gearshape")
            }.buttonStyle(.plain)
            TalkTuckInfo(text: L10n.text("已有录音和文字会保留。设备恢复后可继续录音。"))
            Button(L10n.text("返回")) { state.error = nil }
        }.frame(maxWidth: 430).frame(maxWidth: .infinity).padding(32)
    }

    private func recoveryChoice(_ title: String, detail: String, symbol: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: symbol).font(.system(size: 20)).foregroundStyle(accent)
                .frame(width: 44, height: 44).background(accent.opacity(0.08), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            VStack(alignment: .leading, spacing: 5) {
                Text(L10n.text(title)).font(AppTypography.body.weight(.semibold))
                Text(L10n.text(detail)).font(AppTypography.secondary).foregroundStyle(TalkTuckTheme.muted)
            }
            Spacer()
            Image(systemName: "chevron.right").foregroundStyle(TalkTuckTheme.muted)
        }.padding(14).frame(maxWidth: .infinity, alignment: .leading)
            .background(TalkTuckTheme.quiet, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private var listToggleButton: some View {
        Button {
            withAnimation(.easeInOut(duration: 0.2)) { libraryCollapsed.toggle() }
        } label: {
            Image(systemName: "sidebar.left")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(libraryCollapsed ? TalkTuckTheme.accent : TalkTuckTheme.muted)
                .frame(width: 28, height: 28)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(L10n.text(libraryCollapsed ? "展开录音列表" : "收起录音列表"))
        .accessibilityLabel(L10n.text(libraryCollapsed ? "展开录音列表" : "收起录音列表"))
        .accessibilityIdentifier("detail-toggle-library")
    }

    /// 会议详情只保留一条工具栏：左上角收起列表，导出与更多和标题同行靠右，元数据另起一行。
    private var meetingToolbar: some View {
        VStack(alignment: .leading, spacing: 9) {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .top, spacing: 6) {
                    listToggleButton.padding(.top, 3)
                    meetingTitleFields
                    Spacer(minLength: 8)
                    meetingActions.fixedSize().padding(.top, 2)
                }.controlSize(.large)
                VStack(alignment: .leading, spacing: 8) {
                    HStack(alignment: .top, spacing: 6) {
                        listToggleButton.padding(.top, 3)
                        meetingTitleFields
                        Spacer(minLength: 0)
                    }
                    HStack(spacing: 0) { Spacer(minLength: 0); meetingActions.fixedSize() }
                }.controlSize(.large)
            }
            if let record = state.current {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 12) {
                        meetingMetadata(record)
                        RecordingGroupMenu(state: state)
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        meetingMetadata(record)
                        RecordingGroupMenu(state: state)
                    }
                }.font(AppTypography.secondary).foregroundStyle(TalkTuckTheme.muted)
            }
        }.padding(.bottom, 12)
    }
    private var meetingTitleFields: some View {
        HStack(alignment: .top, spacing: 4) {
            if isEditingTitle {
                TextField(L10n.text("录音标题"), text: $state.title)
                    .textFieldStyle(.plain).font(AppTypography.displayTitle(26)).focused($titleFieldFocused)
                    .frame(minWidth: 120, maxWidth: titleEditingWidth, alignment: .leading)
                    .onChange(of: state.title) { state.scheduleSave() }
                    .onSubmit { finishTitleEditing() }
                    .onChange(of: titleFieldFocused) { _, focused in
                        if !focused { finishTitleEditing() }
                    }
                    .task {
                        await Task.yield()
                        titleFieldFocused = true
                    }
                    .accessibilityIdentifier("detail-title")
            } else {
                Text(state.title.isEmpty ? L10n.text("录音标题") : state.title)
                    .font(AppTypography.displayTitle(26))
                    .foregroundStyle(state.title.isEmpty ? TalkTuckTheme.muted : TalkTuckTheme.ink)
                    .lineLimit(nil)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .contentShape(Rectangle())
                    .onTapGesture { beginTitleEditing() }
                    .accessibilityLabel(L10n.text("录音标题"))
                    .accessibilityIdentifier("detail-title")
            }
            Button { beginTitleEditing() } label: { Image(systemName: "pencil").frame(width: 24, height: 28) }
                .buttonStyle(.plain).help(L10n.text("编辑录音标题")).accessibilityLabel(L10n.text("编辑录音标题"))
                .padding(.top, 3)
            Button { state.toggleStar() } label: { Image(systemName: state.current?.isStarred == true ? "star.fill" : "star") }
                .buttonStyle(.plain).foregroundStyle(state.current?.isStarred == true ? accent : .secondary)
                .disabled(state.locked).help(L10n.text(state.current?.isStarred == true ? "取消收藏" : "收藏"))
                .accessibilityLabel(L10n.text(state.current?.isStarred == true ? "取消收藏" : "收藏"))
                .padding(.top, 3)
        }
        .onChange(of: state.current?.id) { _, _ in isEditingTitle = false }
    }
    private func beginTitleEditing() {
        if isEditingTitle { titleFieldFocused = true } else { isEditingTitle = true }
    }
    private func finishTitleEditing() {
        state.saveEdits()
        isEditingTitle = false
    }
    /// 仅用于编辑态 TextField 的宽度：不截断，空间不足时由外层 ViewThatFits 或窗口宽度收缩/换行。
    private var titleEditingWidth: CGFloat {
        let text = state.title.isEmpty ? L10n.text("录音标题") : state.title
        let font = NSFont(name: "Iowan Old Style", size: 26) ?? .systemFont(ofSize: 26, weight: .semibold)
        let measured = (text as NSString).size(withAttributes: [.font: font]).width
        return max(120, ceil(measured * 1.06) + 18)
    }
    private func meetingMetadata(_ record: MeetingRecord) -> some View {
        HStack(spacing: 10) {
            Text(record.created, format: .dateTime.year().month().day().locale(L10n.locale))
            if state.isViewingRecording {
                Text(record.created, format: .dateTime.hour().minute().locale(L10n.locale))
                Text(L10n.text("· 录音中"))
            } else {
                (Text(record.created, format: .dateTime.hour().minute().locale(L10n.locale)) + Text("—") + Text(record.created.addingTimeInterval(record.duration), format: .dateTime.hour().minute().locale(L10n.locale)))
                Text("· " + recordingDurationText(record.duration))
            }
            Text("· " + L10n.text("转录语言") + "：" + (TranscriptionLanguage(rawValue: record.language)?.title ?? (record.language == "yue" ? L10n.text("粤语") : record.language)))
                .accessibilityIdentifier("detail-transcription-language")
        }.fixedSize(horizontal: true, vertical: false)
    }
    private func libraryMetadata(_ record: MeetingRecord) -> String {
        if state.recording, record.id == state.activeRecordingID {
            return L10n.text(state.paused ? "录音已暂停" : "正在录音") + " · " + recordingDurationText(Double(state.elapsed))
        }
        let formatter = DateFormatter()
        formatter.locale = L10n.locale
        if Calendar.current.isDateInToday(record.created) { formatter.dateFormat = L10n.text("今天 HH:mm") }
        else if Calendar.current.isDateInYesterday(record.created) { formatter.dateFormat = L10n.text("昨天 HH:mm") }
        else { formatter.dateFormat = L10n.text("M月d日") }
        return formatter.string(from: record.created) + (record.duration > 0 ? " · " + recordingDurationText(record.duration) : "")
    }
    private var meetingActions: some View {
        HStack(spacing: 8) {
            if state.isViewingRecording {
                LiveWaveformView(samples: Array(state.liveLevels.suffix(5)), tint: state.paused || state.recordingIsMuted ? .secondary : TalkTuckTheme.recording).frame(width: 24, height: 22)
                Button { state.showMiniRecorder() } label: { Image(systemName: "pip.enter") }
                    .help(L10n.text("收起为 mini")).accessibilityLabel(L10n.text("收起为 mini"))
            }
            if !state.recording && (state.busy || state.continuousProcessing) {
                Button { showNewRecordingSetup() } label: { Label(L10n.text("开始新录音"), systemImage: "mic") }
                    .buttonStyle(TalkTuckPrimaryButtonStyle()).disabled(!state.canStartNewRecording)
            } else if !state.recording {
                if state.audio != nil && (state.current?.status == .failed || state.text.isEmpty || state.current?.pendingAudioFiles.isEmpty == false) {
                    Button { state.transcribe() } label: {
                        Label(L10n.text(state.current?.status == .failed ? "重新转录" : (state.current?.pendingAudioFiles.isEmpty == false ? "继续转录" : "开始转录")), systemImage: "waveform")
                    }.buttonStyle(TalkTuckPrimaryButtonStyle()).disabled(state.locked || state.syncing)
                }
            }
            Button { delivering = true } label: { Label(L10n.text("导出"), systemImage: "square.and.arrow.up") }
                .disabled(state.current == nil)
            Menu {
                Section(L10n.text("转写")) {
                    Button {
                        if !state.editingTranscript || state.saveEdits() { state.editingTranscript.toggle() }
                    } label: { Label(L10n.text(state.editingTranscript ? "完成全文编辑" : "编辑全文"), systemImage: "text.cursor") }
                        .disabled(state.locked)
                    if state.busy && state.transcriptionRecordingID == state.selection {
                        Button { state.cancel() } label: { Label(L10n.text([TranscriptPhase.diarizing, .aligning].contains(state.transcriptPhase) ? "取消分析" : "取消转录"), systemImage: "xmark.circle") }
                    } else {
                        Button { state.transcribe() } label: {
                            Label(L10n.text(state.current?.pendingAudioFiles.isEmpty == false ? "继续转录" : (state.current?.text.isEmpty == true ? "开始转录" : "重新转写")), systemImage: "arrow.clockwise")
                        }
                        .disabled(state.audio == nil || !state.hasTranscriptionBackend || state.locked || state.syncing || state.recording)
                    }
                    if state.current?.canRestoreTranscript == true {
                        Button {
                            if state.saveEdits() { comparingTranscript = state.current }
                        } label: { Label(L10n.text("转写版本 1"), systemImage: "clock.arrow.circlepath") }
                            .disabled(state.locked || state.syncing)
                    }
                }
                if currentHasSpeakers {
                    Section(L10n.text("说话人")) {
                        Button { showingSpeakerSummary = true } label: { Label(L10n.text("查看说话人"), systemImage: "person.2") }
                    }
                }
                Section(L10n.text("录音信息")) {
                    Button(role: .destructive) { state.deleteCurrent() } label: { Label(L10n.text("删除录音"), systemImage: "trash") }
                        .disabled(state.locked)
                }
            } label: { Image(systemName: "ellipsis").frame(width: 24, height: 24) }.help(L10n.text("导出及更多操作"))
        }
    }
    private var currentHasSpeakers: Bool {
        state.current?.transcriptParagraphs.contains { !$0.speakerIDs.isEmpty } == true
    }

    private var compactSyncFeedback: some View {
        HStack(spacing: 8) {
            Image(systemName: state.syncing ? "arrow.triangle.2.circlepath" : "info.circle.fill")
            Text(L10n.text(state.syncStatus)).lineLimit(1)
            Spacer()
            if let url = state.remoteURL { Link("打开文档", destination: url) }
            if !state.syncing {
                Button { state.syncStatus = ""; state.syncReceipt = "" } label: { Image(systemName: "xmark") }.buttonStyle(.plain)
            }
        }.font(AppTypography.secondary).padding(.horizontal, 10).padding(.vertical, 6)
            .background(accent.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
    }

    private var compactMinutesFeedback: some View {
        let failed = !state.minutesExporting && state.minutesURL == nil && state.minutesStatus.contains("未完成")
        return HStack(alignment: .center, spacing: 8) {
            if state.minutesExporting {
                ProgressView().controlSize(.small)
            } else {
                Image(systemName: failed ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                    .foregroundStyle(failed ? TalkTuckTheme.warning : TalkTuckTheme.positive)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(L10n.text(state.minutesStatus)).lineLimit(1)
                if failed, let feedback = state.minutesFeedback, !feedback.isEmpty {
                    Text(L10n.text(feedback)).font(.caption).foregroundStyle(TalkTuckTheme.muted).lineLimit(2)
                }
            }
            Spacer()
            if let url = state.minutesURL { Link(L10n.text("打开飞书妙记"), destination: url) }
            if !state.minutesExporting {
                Button { state.minutesStatus = ""; state.minutesURL = nil; state.minutesFeedback = nil } label: { Image(systemName: "xmark") }.buttonStyle(.plain)
            }
        }.font(AppTypography.secondary).padding(.horizontal, 10).padding(.vertical, 6)
            .background((failed ? TalkTuckTheme.warning : accent).opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
    }

    private var modelDownloadBanner: some View {
        HStack(spacing: 16) {
            Spacer(minLength: 0)
            Text(L10n.text(state.speechModels.busy ? "语音模型下载中 · \(Int(state.speechModels.progress * 100))%" : "首次使用需要下载语音模型"))
            Button(L10n.text(state.speechModels.busy ? "查看下载" : "下载模型 ↗")) { state.showModelDownload = true }.buttonStyle(.plain).foregroundStyle(accent)
            Spacer(minLength: 0)
        }.font(.system(size: 12)).foregroundStyle(TalkTuckTheme.muted).padding(16)
            .background(accent.opacity(0.06), in: RoundedRectangle(cornerRadius: 12))
    }

    private func showNewRecordingSetup() {
        state.select(nil)
        guard state.selection == nil else { return }
        statusFilter = "全部"
        state.search = ""
        state.groupFilter = ""
    }

    private var captureCard: some View {
        VStack(alignment: .center, spacing: 18) {
            Image(systemName: "waveform").font(.system(size: 44)).foregroundStyle(accent)
                .frame(width: 92, height: 92).background(TalkTuckTheme.quiet, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).stroke(TalkTuckTheme.border)).rotationEffect(.degrees(-7))
                .shadow(color: .black.opacity(0.06), radius: 14, y: 8).padding(.bottom, 10)
            Text(L10n.text(state.history.isEmpty ? "开始你的第一段录音" : "开始一段新录音")).font(AppTypography.displayTitle(27))
            Text(L10n.text("会议、访谈、课程、灵感…\nTalkTuck 帮你录音、转写和整理，\n让重要的内容不再遗漏。"))
                .font(.system(size: 14)).lineSpacing(9).foregroundStyle(TalkTuckTheme.muted).multilineTextAlignment(.center).padding(.top, 8).padding(.bottom, 14)
            Button { state.toggleRecording() } label: {
                Label(L10n.text(state.willDeferTranscription ? "先录音，稍后转录" : "开始录音"), systemImage: "mic").frame(maxWidth: .infinity)
            }
            .buttonStyle(TalkTuckPrimaryButtonStyle()).disabled(!state.canStartNewRecording)
            Menu { recordingSettingsMenu } label: {
                HStack(spacing: 8) {
                    Image(systemName: "slider.horizontal.3")
                    Text(L10n.text("录音设置"))
                    Text(recordingConfigurationSummary).foregroundStyle(TalkTuckTheme.muted).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                    Image(systemName: "chevron.down").font(.system(size: 10))
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .id(appLanguage.effective).disabled(!state.canStartNewRecording)
            .help(L10n.text("录音设置")).accessibilityLabel(L10n.text("录音设置"))
            HStack(alignment: .top, spacing: 14) {
                Button { state.chooseAudio() } label: { homeChoice("导入音频或视频", detail: "支持音频与视频\nMP3、M4A、WAV、MP4、MOV", symbol: "doc.badge.plus") }.disabled(!state.canImportAudio)
                Button { state.recordingMode = .systemAudio; state.toggleRecording() } label: { homeChoice("录制系统声音", detail: "录制线上会议、视频\n或电脑播放的声音", symbol: "desktopcomputer") }.disabled(!state.canStartNewRecording)
            }
            .buttonStyle(.plain)
            if !state.speechModels.ready && state.activeCloudSpeechProvider == nil { modelDownloadBanner.padding(.top, 4) }
        }.padding(4)
            .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).stroke(targeted ? accent : .clear, lineWidth: 2))
            .onDrop(of: [.fileURL], isTargeted: $targeted) { providers in
                state.acceptAudioDrop(providers)
            }
    }
    private func homeChoice(_ title: String, detail: String, symbol: String) -> some View {
        VStack(spacing: 12) {
            Image(systemName: symbol).font(.system(size: 22)).foregroundStyle(accent)
            Text(L10n.text(title)).font(AppTypography.body.weight(.medium))
            Text(L10n.text(detail)).font(.system(size: 12)).lineSpacing(5).foregroundStyle(TalkTuckTheme.muted).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
        }.frame(maxWidth: .infinity, minHeight: 110).padding(.vertical, 22).padding(.horizontal, 10)
            .background(TalkTuckTheme.quiet, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }
    @ViewBuilder private var recordingSettingsMenu: some View {
        Picker(L10n.text("音源"), selection: $state.recordingMode) { ForEach(MeetingRecordingMode.allCases) { Text($0.title).tag($0) } }
        Picker(L10n.text("转录语言"), selection: $state.language) { ForEach(TranscriptionLanguage.allCases) { Text($0.title).tag($0.rawValue) } }
    }
    private var recordingConfigurationSummary: String {
        let language = TranscriptionLanguage(rawValue:state.language)?.title ?? L10n.text("普通话")
        return [state.recordingMode.title, language].joined(separator: " · ")
    }
    private var transcriptionProgressBanner: some View {
        let analyzing = state.transcriptPhase == .diarizing || state.transcriptPhase == .aligning
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                ProgressView().controlSize(.small)
                Text(L10n.processingStatus(state.status) + L10n.text(" · 音频已保存，可取消处理后稍后重试。"))
                Button(L10n.text(analyzing ? "取消分析" : "取消转录")) { state.cancel() }
                Spacer(minLength: 0)
            }
            if state.transcriptPhase == .recognizing, let progress = state.offlineRecognitionProgress {
                if progress.unavailable {
                    Text(L10n.text("预览暂不可用，转录继续进行。"))
                } else if progress.totalSeconds > 0 {
                    ProgressView(value: progress.processedSeconds, total: progress.totalSeconds)
                    Text(recognitionProgressText(progress))
                }
            }
        }.font(AppTypography.secondary).foregroundStyle(accent).padding(14)
            .background(accent.opacity(0.07), in: RoundedRectangle(cornerRadius: 12))
    }

    private func recognitionProgressText(_ progress: OfflineRecognitionProgress) -> String {
        let fraction = progress.processedSeconds / progress.totalSeconds
        let percent = fraction.formatted(.percent.precision(.fractionLength(0)).locale(L10n.locale))
        return L10n.format("当前音频已识别至 {0}（{1} / {2}）", percent, clock(progress.processedSeconds), clock(progress.totalSeconds))
    }

    private func clock(_ value: Double) -> String {
        let seconds = Int(max(0, value))
        return seconds >= 3600 ? String(format: "%d:%02d:%02d", seconds / 3600, seconds / 60 % 60, seconds % 60) : String(format: "%02d:%02d", seconds / 60, seconds % 60)
    }
}

struct ConnectionsView: View {
    @ObservedObject private var appLanguage = AppLanguage.shared
    @ObservedObject var state: AppState
    @Environment(\.dismiss) private var dismiss
    static func infoText(for state: AppState) -> String {
        if state.connectorExportSection == .feishuMinutes {
            return L10n.text("按步骤完成授权后，只在你点击「导出到飞书妙记」时上传当前录音的原始音频；不会自动发送。")
        }
        if state.connectorExportSection == .feishuDocs && state.feishuAccount.hasPendingAuthorization {
            return L10n.text("已有待处理授权时优先继续，不重复申请。重新申请前需确认旧申请已失效。")
        }
        return L10n.text("只在你点击同步后发送选定文字；未点击时不会自动发送。")
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            TalkTuckPageHeader(title: L10n.text("第三方账号"), subtitle: L10n.text("连接钉钉文档、飞书文档、飞书妙记、企业微信文档或 Notion，按需发送转录文字或导出原始录音。")) {
                Button(L10n.text("完成")) { dismiss() }.keyboardShortcut(.cancelAction)
            }
            TalkTuckSegmentedPicker(items: ConnectorExportSection.allCases.map { ($0.title, $0) },
                selection: Binding(get: { state.connectorExportSection }, set: { state.selectConnectorExportSection($0) }))
            AccountConnectionPanel(state: state)
            TalkTuckInfo(text: ConnectionsView.infoText(for: state))
        }
        .padding(28)
        .frame(width: 720, alignment: .leading)
        .frame(height: ConnectionsView.height(for: state.connectorExportSection), alignment: .topLeading)
        .font(AppTypography.body).buttonStyle(TalkTuckSecondaryButtonStyle()).controlSize(.extraLarge)
        .tint(TalkTuckTheme.accent)
    }
    static func height(for section: ConnectorExportSection) -> CGFloat {
        switch section {
        case .dingtalkDocs: return 530
        case .feishuDocs, .notion: return 494
        case .wecomDocs: return 660
        case .feishuMinutes: return 720
        }
    }
}

struct SyncReviewView: View {
    @ObservedObject private var appLanguage = AppLanguage.shared
    @ObservedObject var state: AppState
    let close: () -> Void
    @State private var connecting = false
    @State private var showingReceipt = false
    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            TalkTuckPageHeader(title: L10n.text("同步这条录音"), subtitle: state.current?.title ?? "") { Button(L10n.text("关闭")) { close() }.disabled(state.syncing).keyboardShortcut(.cancelAction) }
            TalkTuckSegmentedPicker(items: PersonalDestination.allCases.map { ($0.rawValue, $0) }, selection: $state.syncDestination).disabled(state.syncing)
            AccountConnectionPanel(state: state, compact: true)
            SyncContentPreview(state: state)
            if !state.syncStatus.isEmpty {
                HStack(spacing: 16) {
                    Label(L10n.text(state.syncStatus), systemImage: syncNeedsAttention ? "exclamationmark.triangle" : state.remoteURL != nil ? "checkmark" : "info.circle")
                    if let url = state.remoteURL { Link("查看远端结果 ↗", destination: url).buttonStyle(.plain) }
                    Spacer(minLength: 0)
                    if !state.syncReceipt.isEmpty {
                        Button(L10n.text("详情")) { showingReceipt = true }.buttonStyle(.plain).accessibilityLabel(L10n.text("查看 MCP 回执"))
                            .popover(isPresented: $showingReceipt) {
                                ScrollView { Text(state.syncReceipt).font(AppTypography.secondary).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).padding(20) }.frame(width: 500, height: 280)
                            }
                    }
                }.font(AppTypography.secondary).foregroundStyle(syncNeedsAttention ? TalkTuckTheme.warning : state.remoteURL != nil ? TalkTuckTheme.positive : TalkTuckTheme.accent)
                    .padding(17).frame(maxWidth: .infinity, alignment: .leading)
                    .background((syncNeedsAttention ? TalkTuckTheme.warning : state.remoteURL != nil ? TalkTuckTheme.positive : TalkTuckTheme.accent).opacity(0.07), in: RoundedRectangle(cornerRadius: 10))
            }
            if let feedback = state.syncFeedback {
                HStack(alignment: .top, spacing: 12) {
                    TalkTuckInfo(text: feedback, warning: state.remoteURL == nil)
                    Button(L10n.text("知道了")) { state.syncFeedback = nil }
                }
            }
            HStack {
                Button(L10n.text("连接账号")) { connecting = true }.disabled(state.syncing)
                Spacer()
                if state.syncing { ProgressView().controlSize(.small) }
                Button(L10n.text(state.syncing ? "同步中…" : "同步到\(state.syncDestination.rawValue)")) { state.syncMeeting() }
                    .buttonStyle(TalkTuckPrimaryButtonStyle(showsProgress: state.syncing)).disabled(state.syncing || !state.canSyncFinalTranscript || !accountReady)
            }
        }.padding(28).frame(width: 720, height: state.syncStatus.isEmpty ? 664 : 736).font(AppTypography.body).buttonStyle(TalkTuckSecondaryButtonStyle()).controlSize(.extraLarge)
        .sheet(isPresented: $connecting) { ConnectionsView(state: state) }

    }
    private var syncNeedsAttention: Bool { ["未完成", "失败", "待核对"].contains { state.syncStatus.contains($0) } }
    private var accountReady: Bool {
        switch state.syncDestination {
        case .dingtalk: return state.dingTalkAccount.connected
        case .notion: return state.notionAccount.connected
        case .feishu: return state.feishuAccount.connected
        case .wecom: return state.weComAccount.connected
        }
    }

}

struct SyncTargetStatus: View {
    @ObservedObject private var appLanguage = AppLanguage.shared
    @ObservedObject var store: MCPConnectionStore
    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Label(L10n.text(store.connected ? "已连接" : "尚未连接"), systemImage: store.connected ? "checkmark.circle.fill" : "link")
            Text(L10n.text(store.targetDescription)).font(AppTypography.secondary).foregroundStyle(TalkTuckTheme.muted)
        }
    }
}

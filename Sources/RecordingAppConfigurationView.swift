import SwiftUI
import AppKit

/// 编辑候选词时监听本窗口的点击和按键：点编辑区外提交并退出，Esc 放弃并退出。
private struct CandidateEditClickMonitor: NSViewRepresentable {
    let onOutside: () -> Void
    let onCancel: () -> Void

    final class PassthroughView: NSView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }

    final class Coordinator {
        weak var view: NSView?
        weak var observedWindow: NSWindow?
        var monitor: Any?
        var resignObserver: NSObjectProtocol?
        var onOutside: (() -> Void)?
        var onCancel: (() -> Void)?

        func start() {
            guard monitor == nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .keyDown]) { [weak self] event in
                guard let self, let view = self.view, let window = view.window else { return event }
                if event.type == .keyDown {
                    if event.keyCode == 53 {
                        self.onCancel?()
                        return nil
                    }
                    return event
                }
                if event.window !== window {
                    self.onOutside?()
                    return event
                }
                let point = view.convert(event.locationInWindow, from: nil)
                if !view.bounds.contains(point) {
                    self.onOutside?()
                }
                return event
            }
        }

        func attachWindow() {
            guard let window = view?.window, observedWindow !== window else { return }
            if let resignObserver { NotificationCenter.default.removeObserver(resignObserver) }
            observedWindow = window
            resignObserver = NotificationCenter.default.addObserver(
                forName: NSWindow.didResignKeyNotification, object: window, queue: .main
            ) { [weak self] _ in self?.onOutside?() }
        }

        func stop() {
            if let monitor { NSEvent.removeMonitor(monitor); self.monitor = nil }
            if let resignObserver { NotificationCenter.default.removeObserver(resignObserver); self.resignObserver = nil }
            observedWindow = nil
        }

        deinit { stop() }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSView {
        let view = PassthroughView()
        context.coordinator.view = view
        context.coordinator.onOutside = onOutside
        context.coordinator.onCancel = onCancel
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        context.coordinator.view = nsView
        context.coordinator.onOutside = onOutside
        context.coordinator.onCancel = onCancel
        context.coordinator.start()
        context.coordinator.attachWindow()
        let coordinator = context.coordinator
        DispatchQueue.main.async { [weak coordinator] in
            coordinator?.attachWindow()
        }
    }

    static func dismantleNSView(_ nsView: NSView, coordinator: Coordinator) {
        coordinator.stop()
    }
}

struct RecordingAppConfigurationView: View {
    @ObservedObject private var appLanguage = AppLanguage.shared
    @ObservedObject private var appAppearance = AppAppearance.shared
    @ObservedObject var state: AppState
    @ObservedObject private var updates = UpdateChecker.shared
    @ObservedObject private var updater = AppUpdater.shared
    @State private var section = "recording"
    @State private var newHotword = ""
    @State private var editingCandidateID: UUID?
    @State private var editingCandidateOriginal = ""
    @State private var candidateEdits: [UUID: String] = [:]
    @State private var candidateEditError = ""
    @State private var candidateErrorID: UUID?
    @FocusState private var candidateEditorFocused: Bool
    @State private var analyticsEnabled = UsageAnalytics.shared.isEnabled
    @ObservedObject private var cloudModels = CloudModelSettings.shared
    @ObservedObject private var localModels = SharedModelStores.optionalModels
    /// 内嵌在主窗口右侧面板时：顶部横向分节，不再带独立窗口的左侧栏和固定尺寸。
    var embedded = false
    init(state: AppState, initialSection: String = "recording", embedded: Bool = false) {
        self.state = state; self.embedded = embedded; _section = State(initialValue: initialSection)
    }
    /// 「本地模型」「连接器」「iPhone 同步」已分别收进侧栏对应页面，这里不再重复。
    private let sections = [("recording", "录音与转录", "waveform"), ("hotwords", "个人热词", "text.badge.plus"), ("data", "本机资料", "externaldrive"), ("icloud", "iCloud 同步", "icloud"), ("privacy", "数据与隐私", "hand.raised"), ("about", "关于", "info.circle")]
    @ViewBuilder private var sectionContent: some View {
        switch section {
        case "hotwords": hotwordSettings
        case "data": data
        case "icloud": ICloudSyncSettingsSection()
        case "privacy": privacy
        case "about": about
        default: recording
        }
    }
    var body: some View {
        Group {
            if embedded { embeddedBody } else { windowBody }
        }
        .font(AppTypography.body)
        .buttonStyle(TalkTuckSecondaryButtonStyle()).tint(TalkTuckTheme.accent)
    }

    private var windowBody: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 6) {
                Text(L10n.text("设置")).font(.system(size: 20, weight: .semibold)).padding(.horizontal, 12).padding(.bottom, 18)
                ForEach(sections, id: \.0) { item in
                    Button { section = item.0 } label: {
                        Label(L10n.text(item.1), systemImage: item.2).font(AppTypography.secondary.weight(section == item.0 ? .semibold : .regular))
                            .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 12).padding(.vertical, 11)
                            .foregroundStyle(section == item.0 ? TalkTuckTheme.accent : .primary)
                            .background(section == item.0 ? TalkTuckTheme.accent.opacity(0.1) : .clear, in: RoundedRectangle(cornerRadius: 8))
                    }.buttonStyle(.plain).focusEffectDisabled().accessibilityAddTraits(section == item.0 ? .isSelected : [])
                        .accessibilityIdentifier("settings-section-" + item.0)
                }
                Spacer()
                Label(L10n.text("本机存储"), systemImage: "lock.shield").font(AppTypography.secondary).foregroundStyle(TalkTuckTheme.muted).padding(12)
            }.padding(.horizontal, 12).padding(.vertical, 28).frame(width: 190)
                .background(TalkTuckTheme.sidebar)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 20) { sectionContent }
                    .padding(28).frame(maxWidth: .infinity, alignment: .leading)
            }.background(TalkTuckTheme.surface)
        }.frame(width: 920, height: 632)
            .background(SettingsWindowTitle(title: L10n.text("设置")).frame(width: 0, height: 0))
    }

    private var embeddedBody: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .center, spacing: 14) {
                Text(L10n.text("设置")).font(.system(size: 22, weight: .semibold)).foregroundStyle(TalkTuckTheme.ink).fixedSize()
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 4) {
                        ForEach(sections, id: \.0) { item in
                            let selected = section == item.0
                            Button { section = item.0 } label: {
                                Text(L10n.text(item.1)).font(.system(size: 13, weight: selected ? .semibold : .regular))
                                    .foregroundStyle(selected ? TalkTuckTheme.ink : TalkTuckTheme.muted)
                                    .padding(.horizontal, 12).padding(.vertical, 7)
                                    .background(selected ? TalkTuckTheme.selection : .clear, in: Capsule())
                                    .contentShape(Capsule())
                            }.buttonStyle(.plain).focusEffectDisabled().accessibilityAddTraits(selected ? .isSelected : [])
                                .accessibilityIdentifier("settings-section-" + item.0)
                        }
                    }.padding(.vertical, 2)
                }
            }.padding(.horizontal, 34).padding(.top, 26).padding(.bottom, 14)
            Divider().overlay(TalkTuckTheme.border)
            ScrollView {
                VStack(alignment: .leading, spacing: 20) { sectionContent }
                    .padding(.horizontal, 34).padding(.top, 22).padding(.bottom, 34)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .background(TalkTuckTheme.window)
        }
        .background(TalkTuckTheme.window)
    }

    private var recording: some View {
        Group {
            TalkTuckPageHeader(title: L10n.text("录音与转录"), subtitle: L10n.text("设置下一次录音使用的音源和处理方式。")) { EmptyView() }
            TalkTuckCard(spacing: 0) {
                TalkTuckSettingRow(title: L10n.text("外观")) {
                    TalkTuckChoicePicker(title: L10n.text("外观"), items: InterfaceAppearance.allCases.map { ($0.title, $0) }, selection: $appAppearance.selection)
                        .id(appLanguage.effective).accessibilityIdentifier("settings-appearance")
                }
                Text(L10n.text("跟随系统自动切换，或固定使用浅色、深色外观。"))
                    .font(AppTypography.secondary).foregroundStyle(TalkTuckTheme.muted)
            }
            TalkTuckCard(spacing: 0) {
                TalkTuckSettingRow(title: L10n.text("界面语言")) {
                    TalkTuckChoicePicker(title: L10n.text("界面语言"), items: InterfaceLanguage.allCases.map { ($0.name, $0) }, selection: $appLanguage.selection)
                        .id(appLanguage.effective)
                }
                Text(L10n.text("界面语言与转录语言分别设置，不会翻译已有录音内容。"))
                    .font(AppTypography.secondary).foregroundStyle(TalkTuckTheme.muted).fixedSize(horizontal: false, vertical: true)
                Divider()
                TalkTuckSettingRow(title: L10n.text("默认音源")) {
                    TalkTuckChoicePicker(title: "默认音源", items: MeetingRecordingMode.allCases.map { ($0.title, $0) }, selection: $state.recordingMode)
                }
                Divider()
                TalkTuckSettingRow(title: L10n.text("默认转录语言")) {
                    TalkTuckChoicePicker(title: L10n.text("默认转录语言"), items: TranscriptionLanguage.allCases.map { ($0.title, $0.rawValue) }, selection: $state.language)
                }
                Divider()
                RecordingShortcutSetting()
            }.disabled(state.recording || state.preparing)
            TalkTuckInfo(text: L10n.text("录音过程中设置会锁定，修改只影响下一次录音。隐藏窗口或切换 mini 不会停止采集。"))
            TalkTuckInfo(text: L10n.text("普通话和英语实时字幕使用中英双语模型，粤语实时字幕可能有数秒延迟；最终转录遵循所选语言。"))
        }
    }

    private var hotwordSettings: some View {
        Group {
            TalkTuckPageHeader(title: L10n.text("个人热词"), subtitle: L10n.text("确认的词会用于后续本地转录。")) { EmptyView() }
            TalkTuckCard(spacing: 12) {
                HStack(alignment: .center, spacing: 14) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(L10n.text("候选词提取")).font(AppTypography.heading)
                        Text(L10n.text("使用当前启用的文本模型提取候选词"))
                            .font(AppTypography.secondary).foregroundStyle(TalkTuckTheme.muted)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 12)
                    Toggle("", isOn: Binding(
                        get: { state.hotwords.autoExtractEnabled },
                        set: { state.hotwords.setAutoExtractEnabled($0) }
                    ))
                    .labelsHidden().toggleStyle(.switch).tint(TalkTuckTheme.positive)
                    .accessibilityLabel(L10n.text("自动提取候选词"))
                    .accessibilityIdentifier("hotword-auto-extract-toggle")
                }
                if let active = TextModelSummaryRunner.activeModel() {
                    Text(L10n.format("当前文本模型：{0}", active.displayName))
                        .font(AppTypography.secondary).foregroundStyle(TalkTuckTheme.muted)
                    Text(L10n.text(active.isLocal
                                   ? "开启后，每次转写完成会自动使用该本地模型提取候选词；在本机运行，不会上传转录。关闭后仍可手动提取。"
                                   : "开启后，每次转写完成会自动使用该云端模型提取候选词；转录片段会发送给该服务商，可能产生接口费用。关闭后仍可手动提取。"))
                        .font(AppTypography.secondary).foregroundStyle(TalkTuckTheme.muted)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    Text(L10n.text("尚未启用文本模型，请先在「设置 → 文本模型」启用一个模型，再使用候选词提取；也可以手动添加热词。"))
                        .font(AppTypography.secondary).foregroundStyle(TalkTuckTheme.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            TalkTuckCard(spacing: 10) {
                Text(L10n.format("已确认 · {0}", String(state.hotwords.words.count))).font(AppTypography.heading)
                Text(L10n.text("每行一个词，也可以用逗号或分号分隔。"))
                    .font(AppTypography.secondary).foregroundStyle(TalkTuckTheme.muted)
                TextEditor(text: $newHotword)
                    .font(.system(size: 13)).scrollContentBackground(.hidden)
                    .padding(10).frame(height: 76)
                    .background(TalkTuckTheme.quiet, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(TalkTuckTheme.border, lineWidth: 1))
                    .accessibilityLabel(L10n.text("批量输入热词"))
                Button(L10n.text("添加热词")) { if state.hotwords.addBatch(newHotword) { newHotword = "" } }
                    .disabled(newHotword.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                if !state.hotwords.status.isEmpty && state.hotwords.status != "已保存在本机" {
                    Text(L10n.text(state.hotwords.status)).font(AppTypography.secondary).foregroundStyle(TalkTuckTheme.muted)
                }
                HotwordFlowLayout {
                    ForEach(state.hotwords.words, id: \.self) { word in
                        HStack(spacing: 6) {
                            Text(word).fixedSize(horizontal: false, vertical: true)
                            Button { state.hotwords.remove(word) } label: {
                                Image(systemName: "xmark").font(.system(size: 10, weight: .semibold))
                                    .frame(width: 20, height: 20).contentShape(Rectangle())
                            }.buttonStyle(.plain).foregroundStyle(TalkTuckTheme.muted)
                                .accessibilityLabel(L10n.format("删除热词 {0}", word))
                                .help(L10n.format("删除热词 {0}", word))
                        }
                        .font(AppTypography.secondary)
                        .padding(.leading, 10).padding(.trailing, 5).padding(.vertical, 4)
                        .background(TalkTuckTheme.quiet, in: RoundedRectangle(cornerRadius: 7))
                    }
                }
                if state.hotwords.words.isEmpty { Text(L10n.text("暂无热词")).foregroundStyle(TalkTuckTheme.muted) }
            }
            if !state.hotwords.corrections.isEmpty {
                TalkTuckCard(spacing: 10) {
                    Text(L10n.text("本机纠错记录")).font(AppTypography.heading)
                    Text(L10n.text("用于后续转写和编辑建议。移除记录会保留已确认的热词。"))
                        .font(AppTypography.secondary).foregroundStyle(TalkTuckTheme.muted)
                    LazyVStack(alignment: .leading, spacing: 8) {
                        ForEach(state.hotwords.corrections.reversed()) { item in
                            HStack {
                                Text(verbatim: item.original).foregroundStyle(TalkTuckTheme.muted)
                                Image(systemName: "arrow.right").foregroundStyle(TalkTuckTheme.muted)
                                Text(verbatim: item.replacement).fontWeight(.medium)
                                Spacer()
                                Button(L10n.text("移除记录")) { state.hotwords.forget(item) }
                            }
                        }
                    }
                }
            }
            TalkTuckCard {
                HStack {
                    Text(L10n.format("待确认 · {0}", String(state.hotwords.candidates.count))).font(AppTypography.heading)
                    Spacer()
                    Button(L10n.text("从当前转录提取")) { state.hotwords.extract(from: state.text, title: state.current?.title ?? "", currentID: state.current?.id) }
                        .disabled(state.hotwords.extracting || state.text.isEmpty || state.locked || TextModelSummaryRunner.activeModel() == nil)
                }
                Text(L10n.text("候选词来自当前启用的文本模型，可能有误；可对照原文修改拼写后再加入。")).font(AppTypography.secondary).foregroundStyle(TalkTuckTheme.muted)
                ForEach(state.hotwords.candidates) { candidate in
                    VStack(alignment: .leading, spacing: 6) {
                        if editingCandidateID == candidate.id {
                            HStack(spacing: 8) {
                                TextField("", text: Binding(
                                    get: { candidateEdits[candidate.id] ?? candidate.word },
                                    set: { candidateEdits[candidate.id] = $0; candidateEditError = "" }
                                ))
                                .textFieldStyle(.plain).font(.system(size: 13, weight: .semibold))
                                .padding(.horizontal, 8).padding(.vertical, 4)
                                .background(TalkTuckTheme.quiet, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                                .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).stroke(TalkTuckTheme.accent.opacity(0.7), lineWidth: 1))
                                .frame(minWidth: 120, idealWidth: 220, maxWidth: 320)
                                .focused($candidateEditorFocused)
                                .onSubmit { acceptCandidate(candidate) }
                                .onExitCommand { cancelCandidateEdit() }
                                .task {
                                    await Task.yield()
                                    if editingCandidateID == candidate.id { candidateEditorFocused = true }
                                }
                                .accessibilityLabel(L10n.text("编辑候选词"))
                                Spacer()
                                Button(L10n.text("加入")) { acceptCandidate(candidate) }
                                Button(L10n.text("取消")) { cancelCandidateEdit() }
                            }
                            .background(CandidateEditClickMonitor(
                                onOutside: { finishCandidateEdit() },
                                onCancel: { cancelCandidateEdit() }
                            ))
                        } else {
                            HStack(spacing: 6) {
                                Text(candidateEdits[candidate.id] ?? candidate.word).fontWeight(.semibold)
                                    .onTapGesture { beginCandidateEdit(candidate) }
                                Button { beginCandidateEdit(candidate) } label: {
                                    Image(systemName: "pencil").font(.system(size: 10, weight: .semibold))
                                        .frame(width: 20, height: 20).contentShape(Rectangle())
                                }.buttonStyle(.plain).foregroundStyle(TalkTuckTheme.muted)
                                    .accessibilityLabel(L10n.text("编辑候选词"))
                                    .help(L10n.text("编辑候选词"))
                                Spacer()
                                Button(L10n.text("加入")) { acceptCandidate(candidate) }
                                Button(L10n.text("忽略")) { rejectCandidate(candidate) }
                            }
                        }
                        if candidateErrorID == candidate.id, !candidateEditError.isEmpty {
                            Text(L10n.text(candidateEditError)).font(AppTypography.secondary).foregroundStyle(TalkTuckTheme.danger)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Text(candidate.context).font(AppTypography.secondary).foregroundStyle(TalkTuckTheme.muted).textSelection(.enabled)
                    }
                }
            }
        }
    }


    private func beginCandidateEdit(_ candidate: HotwordCandidate) {
        let current = candidateEdits[candidate.id] ?? candidate.word
        editingCandidateOriginal = current
        editingCandidateID = candidate.id
        candidateEditError = ""
        candidateErrorID = nil
    }

    private func isEditableCandidateWord(_ value: String) -> Bool {
        let word = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return (2...40).contains(word.unicodeScalars.count) && !word.contains("\n") && !word.contains("\r")
    }

    /// 点击编辑区外或输入框失焦：保留有效的修改并退出编辑。
    private func finishCandidateEdit() {
        guard let id = editingCandidateID else { return }
        if let raw = candidateEdits[id] {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if isEditableCandidateWord(trimmed) {
                if let candidate = state.hotwords.candidates.first(where: { $0.id == id }), trimmed == candidate.word {
                    candidateEdits.removeValue(forKey: id)
                } else {
                    candidateEdits[id] = trimmed
                }
            } else if let candidate = state.hotwords.candidates.first(where: { $0.id == id }) {
                if editingCandidateOriginal == candidate.word { candidateEdits.removeValue(forKey: id) }
                else { candidateEdits[id] = editingCandidateOriginal }
            }
        }
        editingCandidateID = nil
        editingCandidateOriginal = ""
        candidateEditError = ""
        candidateErrorID = nil
        candidateEditorFocused = false
    }

    /// Esc：放弃本次修改并退出编辑。
    private func cancelCandidateEdit() {
        guard let id = editingCandidateID else { return }
        if let candidate = state.hotwords.candidates.first(where: { $0.id == id }) {
            if editingCandidateOriginal == candidate.word { candidateEdits.removeValue(forKey: id) }
            else { candidateEdits[id] = editingCandidateOriginal }
        }
        editingCandidateID = nil
        editingCandidateOriginal = ""
        candidateEditError = ""
        candidateErrorID = nil
        candidateEditorFocused = false
    }

    private func acceptCandidate(_ candidate: HotwordCandidate) {
        let edited = candidateEdits[candidate.id]
        if state.hotwords.accept(candidate, as: edited) {
            candidateEdits.removeValue(forKey: candidate.id)
            candidateEditError = ""
            candidateErrorID = nil
            if editingCandidateID == candidate.id {
                editingCandidateID = nil
                editingCandidateOriginal = ""
                candidateEditorFocused = false
            }
        } else {
            candidateErrorID = candidate.id
            candidateEditError = state.hotwords.status
        }
    }

    private func rejectCandidate(_ candidate: HotwordCandidate) {
        candidateEdits.removeValue(forKey: candidate.id)
        if candidateErrorID == candidate.id { candidateEditError = ""; candidateErrorID = nil }
        state.hotwords.reject(candidate)
    }

    private var data: some View {
        Group {
            TalkTuckPageHeader(title: L10n.text("本机资料"), subtitle: L10n.text("查看 TalkTuck 在本机保存原始资料的位置。")) { EmptyView() }
            TalkTuckCard {
                Text(L10n.text("原始资料")).font(AppTypography.heading)
                Text(state.dataRootURL.path).font(AppTypography.secondary).textSelection(.enabled)
                HStack {
                    Button(L10n.text("打开资料目录")) { state.revealDataRoot() }
                    if state.current != nil { Button(L10n.text("当前录音目录")) { state.revealStorage() } }
                }
                Text(L10n.text("原始音频和历史内容保留在本机。卸载应用不会自动删除资料。"))
                    .font(AppTypography.secondary).foregroundStyle(TalkTuckTheme.muted)
            }
            Text(L10n.text("让 AI 助手读取文字或把转录同步到钉钉文档、飞书文档、飞书妙记、企业微信文档或 Notion，请在侧栏打开「连接器」。"))
                .font(AppTypography.secondary).foregroundStyle(TalkTuckTheme.muted).fixedSize(horizontal: false, vertical: true)
        }
    }
    private var privacy: some View {
        Group {
            TalkTuckPageHeader(title: L10n.text("数据与隐私"), subtitle: L10n.text("管理匿名使用统计等隐私选项。")) { EmptyView() }
            TalkTuckCard(spacing: 14) {
                HStack(alignment: .center, spacing: 14) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(L10n.text("匿名使用统计")).font(AppTypography.heading)
                        Text(L10n.text("默认开启。开启后只记录功能使用、页面访问、导出等匿名事件，附带一个随机安装标识；不包含录音、文字、联系人或账号信息，用于汇总分析，不用于追踪你。可随时关闭。"))
                            .font(AppTypography.secondary).foregroundStyle(TalkTuckTheme.muted)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 12)
                    Toggle("", isOn: Binding(
                        get: { analyticsEnabled },
                        set: { enabled in
                            analyticsEnabled = enabled
                            UsageAnalytics.shared.setEnabled(enabled)
                        }
                    ))
                    .labelsHidden().toggleStyle(.switch).tint(TalkTuckTheme.positive)
                    .accessibilityLabel(L10n.text("匿名使用统计"))
                    .accessibilityIdentifier("usage-analytics-toggle")
                }
            }
            TalkTuckInfo(text: L10n.text("关闭时会清空尚未发送的事件并删除安装标识。录音、转写和账号数据仍按原有方式保存在本机或你的账号中。"))
        }
    }

    private var about: some View {
        Group {
            TalkTuckPageHeader(title: L10n.text("关于 TalkTuck"), subtitle: L10n.text("查看当前版本，并检查是否有新的安装包。")) { EmptyView() }
            TalkTuckCard(spacing: 12) {
                HStack {
                    Text(L10n.text("当前版本")).font(AppTypography.body)
                    Spacer()
                    Text("\(UpdateChecker.currentVersion)（\(String(UpdateChecker.currentBuild))）")
                        .font(AppTypography.secondary).foregroundStyle(TalkTuckTheme.muted)
                }
                Divider()
                HStack(spacing: 12) {
                    Image(systemName: "arrow.down.circle").foregroundStyle(TalkTuckTheme.accent)
                    Text(updateStatusText).font(AppTypography.secondary)
                    Spacer()
                    Button(L10n.text("检查更新")) { Task { await updates.check() } }
                        .disabled(updates.status == .checking)
                }
                if let release = updates.available {
                    updateActions(release)
                }
                if updates.status == .checking { ProgressView().controlSize(.small) }
            }
            TalkTuckInfo(text: L10n.text("检查更新只读取公开的发布信息，不上传任何内容。"))
        }
    }

    @ViewBuilder
    private func updateActions(_ release: UpdateChecker.AvailableRelease) -> some View {
        if let mode = AppUpdater.preferredMode(for: release) {
            VStack(alignment: .leading, spacing: 8) {
                switch updater.phase {
                case .downloading(let progress, let received, let total):
                    updateProgressRow(L10n.format("正在下载更新 {0}%", "\(Int((progress * 100).rounded()))"),
                                      progress: progress, detail: updateByteDetail(received: received, total: total))
                case .preparing: updateProgressRow(L10n.text("正在准备更新…"), progress: nil, detail: nil)
                case .verifying: updateProgressRow(L10n.text("正在校验更新…"), progress: nil, detail: nil)
                case .applying: updateProgressRow(L10n.text("正在安装更新…"), progress: nil, detail: nil)
                case .readyToRelaunch: updateProgressRow(L10n.text("更新已就绪，正在重新启动…"), progress: nil, detail: nil)
                case .idle, .failed:
                    if case .failed(let message) = updater.phase {
                        Text(L10n.format("更新失败：{0}", message)).font(AppTypography.secondary).foregroundStyle(TalkTuckTheme.warning)
                    }
                    HStack(spacing: 12) {
                        Button(updateButtonTitle(mode: mode, bytes: updateDownloadBytes(mode: mode, release: release))) { updater.start(release) }
                        Button(L10n.text("查看版本说明")) { NSWorkspace.shared.open(release.pageURL) }.buttonStyle(.link)
                        if case .failed = updater.phase {
                            Button(L10n.text("手动下载")) { NSWorkspace.shared.open(release.downloadURL) }.buttonStyle(.link)
                        }
                    }
                }
            }
        } else {
            HStack(spacing: 12) {
                Button(L10n.text("下载新版本")) { NSWorkspace.shared.open(release.downloadURL) }
                Button(L10n.text("查看版本说明")) { NSWorkspace.shared.open(release.pageURL) }.buttonStyle(.link)
            }
        }
    }

    private func updateDownloadBytes(mode: AppUpdater.Mode, release: UpdateChecker.AvailableRelease) -> Int64 {
        switch mode {
        case .delta: return release.delta?.package.size ?? 0
        case .full: return release.full?.size ?? 0
        }
    }

    private func updateButtonTitle(mode: AppUpdater.Mode, bytes: Int64) -> String {
        let megabytes = max(1, Int((Double(bytes) / 1_048_576).rounded()))
        return mode == .delta
            ? L10n.format("增量更新（约 {0} MB）", "\(megabytes)")
            : L10n.format("完整更新（约 {0} MB）", "\(megabytes)")
    }

    private func updateProgressRow(_ title: String, progress: Double?, detail: String?) -> some View {
        HStack(spacing: 10) {
            if let progress {
                ProgressView(value: progress).frame(width: 160)
            } else {
                ProgressView().controlSize(.small)
            }
            Text(title).font(AppTypography.secondary)
            if let detail { Text(detail).font(AppTypography.secondary).foregroundStyle(TalkTuckTheme.muted) }
        }
    }

    private func updateByteDetail(received: Int64, total: Int64) -> String {
        let receivedText = ByteCountFormatter.string(fromByteCount: received, countStyle: .file)
        let totalText = ByteCountFormatter.string(fromByteCount: total, countStyle: .file)
        return "\(receivedText) / \(totalText)"
    }

    private var updateStatusText: String {
        switch updates.status {
        case .idle: return L10n.text("尚未检查更新")
        case .checking: return L10n.text("正在检查更新…")
        case .upToDate: return L10n.text("已是最新版本")
        case .available(let release): return L10n.format("有新版本 {0} 可用。", release.displayVersion)
        case .failed: return L10n.text("检查更新失败，请稍后再试。")
        }
    }
}

private struct SettingsWindowTitle: NSViewRepresentable {
    let title: String

    func makeNSView(context: Context) -> WindowTitleView { WindowTitleView() }

    func updateNSView(_ view: WindowTitleView, context: Context) {
        view.windowTitle = title
    }

    final class WindowTitleView: NSView {
        var windowTitle = "" { didSet { updateTitle() } }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            updateTitle()
        }
        private func updateTitle() {
            guard !windowTitle.isEmpty else { return }
            window?.title = windowTitle
        }
    }
}

/// Lay out confirmed hotwords in rows without imposing a fixed column width.
private struct HotwordFlowLayout: Layout {
    private let spacing: CGFloat = 8

    private func arrange(_ subviews: Subviews, width: CGFloat) -> (positions: [CGPoint], sizes: [CGSize], size: CGSize) {
        var positions: [CGPoint] = [], sizes: [CGSize] = []
        var x: CGFloat = 0, y: CGFloat = 0, rowHeight: CGFloat = 0, usedWidth: CGFloat = 0
        for view in subviews {
            var size = view.sizeThatFits(.unspecified)
            if size.width > width { size = view.sizeThatFits(ProposedViewSize(width: width, height: nil)) }
            if x > 0 && x + size.width > width {
                x = 0; y += rowHeight + spacing; rowHeight = 0
            }
            positions.append(CGPoint(x: x, y: y)); sizes.append(size)
            usedWidth = max(usedWidth, x + size.width)
            rowHeight = max(rowHeight, size.height); x += size.width + spacing
        }
        return (positions, sizes, CGSize(width: usedWidth, height: y + rowHeight))
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        arrange(subviews, width: proposal.width ?? .greatestFiniteMagnitude).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let result = arrange(subviews, width: bounds.width)
        for index in subviews.indices {
            let position = result.positions[index], size = result.sizes[index]
            subviews[index].place(at: CGPoint(x: bounds.minX + position.x, y: bounds.minY + position.y),
                                  anchor: .topLeading, proposal: ProposedViewSize(size))
        }
    }
}

import SwiftUI
import AppKit

struct RecordingAppConfigurationView: View {
    @ObservedObject private var appLanguage = AppLanguage.shared
    @ObservedObject private var appAppearance = AppAppearance.shared
    @ObservedObject var state: AppState
    @ObservedObject private var updates = UpdateChecker.shared
    @State private var section = "recording"
    @State private var showingSpeechModels = false
    @State private var newHotword = ""
    @StateObject private var hotwordModel = HotwordModelStore()
    /// 内嵌在主窗口右侧面板时：顶部横向分节，不再带独立窗口的左侧栏和固定尺寸。
    var embedded = false
    init(state: AppState, initialSection: String = "recording", embedded: Bool = false) {
        self.state = state; self.embedded = embedded; _section = State(initialValue: initialSection)
    }
    private let sections = [("recording", "录音与转录", "waveform"), ("models", "本地模型", "cpu"), ("hotwords", "个人热词", "text.book.closed"), ("lan", "iPhone 同步", "iphone"), ("accounts", "第三方账号", "link"), ("data", "Agent 与数据", "externaldrive"), ("about", "关于", "info.circle")]
    @ViewBuilder private var sectionContent: some View {
        switch section {
        case "models" where embedded && showingSpeechModels:
            // 内嵌模式下「查看语音模型」也留在右侧面板里，不另开弹窗。
            ASRModelSetupView(store: state.speechModels, close: { showingSpeechModels = false })
        case "models": models
        case "hotwords": hotwordSettings
        case "lan": MacLANSyncView(state: state)
        case "accounts": accounts
        case "data": data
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
        .sheet(isPresented: Binding(get: { !embedded && showingSpeechModels }, set: { showingSpeechModels = $0 })) {
            VStack(alignment: .leading, spacing: 20) {
                ASRModelSetupView(store: state.speechModels, close: { showingSpeechModels = false })
            }.padding(28).frame(width: 720).buttonStyle(TalkTuckSecondaryButtonStyle())
        }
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
                Label(L10n.text("本机存储"), systemImage: "lock.shield").font(AppTypography.secondary).foregroundStyle(.secondary).padding(12)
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
                            Button { section = item.0; showingSpeechModels = false } label: {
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
                    .frame(maxWidth: 860, alignment: .leading)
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
                    Picker(L10n.text("外观"), selection: $appAppearance.selection) {
                        ForEach(InterfaceAppearance.allCases) { Text($0.title).tag($0) }
                    }.id(appLanguage.effective).labelsHidden().accessibilityLabel(L10n.text("外观"))
                        .accessibilityIdentifier("settings-appearance")
                }
                Text(L10n.text("跟随系统自动切换，或固定使用浅色、深色外观。"))
                    .font(AppTypography.secondary).foregroundStyle(.secondary)
            }
            TalkTuckCard(spacing: 0) {
                TalkTuckSettingRow(title: L10n.text("界面语言")) {
                    Picker(L10n.text("界面语言"), selection: $appLanguage.selection) {
                        ForEach(InterfaceLanguage.allCases) { Text($0.name).tag($0) }
                    }.id(appLanguage.effective).labelsHidden().accessibilityLabel(L10n.text("界面语言"))
                }
                Text(L10n.text("界面语言与转录语言分别设置，不会翻译已有录音内容。"))
                    .font(AppTypography.secondary).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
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

    private var models: some View {
        Group {
            TalkTuckPageHeader(title: L10n.text("本地模型"), subtitle: L10n.text("管理实时转写和最终转录所需的语音模型。")) { EmptyView() }
            TalkTuckCard(spacing: 20) {
                Text(L10n.text("语音识别")).font(AppTypography.heading)
                HStack {
                    Text(L10n.text("实时转写与最终转录")).font(AppTypography.body)
                    Spacer()
                    Label(L10n.text(state.speechModels.ready ? "已就绪" : state.speechModels.busy ? "下载中" : "尚未下载"), systemImage: state.speechModels.ready ? "checkmark.circle.fill" : "arrow.down.circle")
                        .font(AppTypography.secondary).foregroundStyle(state.speechModels.ready ? Color.green : .secondary)
                }
                Button(L10n.text("查看语音模型")) { showingSpeechModels = true }
            }
        }
    }

    private var hotwordSettings: some View {
        Group {
            TalkTuckPageHeader(title: L10n.text("个人热词"), subtitle: L10n.text("确认的词会用于后续本地转录。")) { EmptyView() }
            TalkTuckCard {
                HStack {
                    Text(L10n.text("本地候选词模型")).font(AppTypography.heading)
                    Spacer()
                    Text(L10n.text(hotwordModel.ready ? "已就绪" : "尚未下载")).font(AppTypography.secondary)
                }
                Text(L10n.text("模型约 0.9 GB，下载后在本机提取候选词；不会上传转录。"))
                    .font(AppTypography.secondary).foregroundStyle(.secondary)
                if !hotwordModel.ready {
                    Button(L10n.text("下载本地提取模型")) { hotwordModel.download() }.disabled(hotwordModel.busy)
                }
                if hotwordModel.busy { ProgressView(); Button(L10n.text("取消下载")) { hotwordModel.cancel() } }
                if !hotwordModel.status.isEmpty { Text(L10n.text(hotwordModel.status)).font(AppTypography.secondary).foregroundStyle(.secondary) }
            }.task { hotwordModel.refresh() }
            TalkTuckCard(spacing: 10) {
                Text(L10n.format("已确认 · {0}", String(state.hotwords.words.count))).font(AppTypography.heading)
                Text(L10n.text("每行一个词，也可以用逗号或分号分隔。"))
                    .font(AppTypography.secondary).foregroundStyle(.secondary)
                TextEditor(text: $newHotword)
                    .font(.body).frame(height: 60)
                    .overlay(RoundedRectangle(cornerRadius: 5).stroke(Color.secondary.opacity(0.35)))
                    .accessibilityLabel(L10n.text("批量输入热词"))
                Button(L10n.text("添加热词")) { if state.hotwords.addBatch(newHotword) { newHotword = "" } }
                    .disabled(newHotword.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                if !state.hotwords.status.isEmpty && state.hotwords.status != "已保存在本机" {
                    Text(L10n.text(state.hotwords.status)).font(AppTypography.secondary).foregroundStyle(.secondary)
                }
                HotwordFlowLayout {
                    ForEach(state.hotwords.words, id: \.self) { word in
                        HStack(spacing: 6) {
                            Text(word).fixedSize(horizontal: false, vertical: true)
                            Button { state.hotwords.remove(word) } label: {
                                Image(systemName: "xmark").font(.system(size: 10, weight: .semibold))
                                    .frame(width: 20, height: 20).contentShape(Rectangle())
                            }.buttonStyle(.plain).foregroundStyle(.secondary)
                                .accessibilityLabel(L10n.format("删除热词 {0}", word))
                                .help(L10n.format("删除热词 {0}", word))
                        }
                        .font(AppTypography.secondary)
                        .padding(.leading, 10).padding(.trailing, 5).padding(.vertical, 4)
                        .background(TalkTuckTheme.quiet, in: RoundedRectangle(cornerRadius: 7))
                    }
                }
                if state.hotwords.words.isEmpty { Text(L10n.text("暂无热词")).foregroundStyle(.secondary) }
            }
            if !state.hotwords.corrections.isEmpty {
                TalkTuckCard(spacing: 10) {
                    Text(L10n.text("本机纠错记录")).font(AppTypography.heading)
                    Text(L10n.text("用于后续转写和编辑建议。移除记录会保留已确认的热词。"))
                        .font(AppTypography.secondary).foregroundStyle(.secondary)
                    LazyVStack(alignment: .leading, spacing: 8) {
                        ForEach(state.hotwords.corrections.reversed()) { item in
                            HStack {
                                Text(verbatim: item.original).foregroundStyle(.secondary)
                                Image(systemName: "arrow.right").foregroundStyle(.secondary)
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
                    Button(L10n.text("从当前转录提取")) { state.hotwords.extract(from: state.text) }
                        .disabled(state.hotwords.extracting || state.text.isEmpty || state.locked)
                }
                Text(L10n.text("候选词来自本地模型，可能有误；请对照录音确认拼写。")).font(AppTypography.secondary).foregroundStyle(.secondary)
                ForEach(state.hotwords.candidates) { candidate in
                    VStack(alignment: .leading) {
                        HStack { Text(candidate.word).fontWeight(.semibold); Spacer(); Button(L10n.text("加入")) { state.hotwords.accept(candidate) }; Button(L10n.text("忽略")) { state.hotwords.reject(candidate) } }
                        Text(candidate.context).font(AppTypography.secondary).foregroundStyle(.secondary).textSelection(.enabled)
                    }
                }
            }
        }
    }


    private var accounts: some View {
        Group {
            TalkTuckPageHeader(title: L10n.text("第三方账号"), subtitle: L10n.text("连接钉钉、飞书或 Notion，按需发送选定的转录内容。")) { EmptyView() }
            TalkTuckSegmentedPicker(items: PersonalDestination.allCases.map { (L10n.text($0.rawValue), $0) }, selection: $state.syncDestination)
            AccountConnectionPanel(state: state)
            TalkTuckInfo(text: L10n.text("只在你点击同步后发送选定文字。原始音频保留在本机。"))
        }
    }

    private var data: some View {
        Group {
            TalkTuckPageHeader(title: L10n.text("Agent 与本机资料"), subtitle: L10n.text("管理录音存储和其他本机工具的读取入口。")) { EmptyView() }
            TalkTuckCard(quiet: true) { AgentConnectionView(state: state) }
            TalkTuckCard {
                Label(L10n.text("本机 Agent"), systemImage: "externaldrive").font(AppTypography.heading)
                Text(state.agentDataURL.path).font(.system(size: 12, design: .monospaced)).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                    .padding(14).frame(maxWidth: .infinity, alignment: .leading)
                    .overlay(RoundedRectangle(cornerRadius: 9).stroke(TalkTuckTheme.border, lineWidth: 1))
                ViewThatFits {
                    HStack { agentActions }
                    VStack(alignment: .leading, spacing: 10) { agentActions }
                }
                Text(L10n.text("默认读取定稿。外部工具可通过文件、CLI 或 MCP 消费；实时草稿须显式请求。"))
                    .font(AppTypography.secondary).foregroundStyle(.secondary)
                if let issue = state.agentPublicationError { TalkTuckInfo(text: L10n.text(issue), warning: true) }
            }
            TalkTuckCard {
                Text(L10n.text("原始资料")).font(AppTypography.heading)
                Text(state.dataRootURL.path).font(AppTypography.secondary).textSelection(.enabled)
                HStack {
                    Button(L10n.text("打开资料目录")) { state.revealDataRoot() }
                    if state.current != nil { Button(L10n.text("当前录音目录")) { state.revealStorage() } }
                }
                Text(L10n.text("原始音频和历史内容保留在本机。卸载应用不会自动删除资料。"))
                    .font(AppTypography.secondary).foregroundStyle(.secondary)
            }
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
                        .font(AppTypography.secondary).foregroundStyle(.secondary)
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
                    HStack {
                        Button(L10n.text("下载新版本")) { NSWorkspace.shared.open(release.downloadURL) }
                        Button(L10n.text("查看版本说明")) { NSWorkspace.shared.open(release.pageURL) }.buttonStyle(.link)
                    }
                }
                if updates.status == .checking { ProgressView().controlSize(.small) }
            }
            TalkTuckInfo(text: L10n.text("检查更新只读取公开的发布信息，不上传任何内容。"))
        }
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

    @ViewBuilder private var agentActions: some View {
        Button(L10n.text("打开数据目录")) { state.revealAgentData() }
        Button(L10n.text("重新发布快照")) { state.republishAgentData() }.disabled(state.locked)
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

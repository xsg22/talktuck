import SwiftUI

// MARK: - 模型页分节

enum ModelSettingsTab: String, CaseIterable {
    case local, api, subscription
    var title: String {
        switch self {
        case .local: return L10n.text("本地模型")
        case .api: return L10n.text("云端 API")
        case .subscription: return L10n.text("云端订阅")
        }
    }
    var symbol: String {
        switch self {
        case .local: return "cpu"
        case .api: return "key"
        case .subscription: return "creditcard"
        }
    }
}

/// 内嵌模型页外壳：标题 + 说明 + 胶囊分节（本地模型 / 云端 API / 云端订阅），内容占满右侧面板宽度。
struct ModelSettingsPage<Content: View>: View {
    @ObservedObject private var appLanguage = AppLanguage.shared
    let title: String
    let subtitle: String
    let tabs: [ModelSettingsTab]
    @Binding var tab: ModelSettingsTab
    /// 当前有模型处于启用状态的分节；对应分节标题旁显示「已启用」标记，便于进入页面就看出哪个模型在用。
    var activeTabs: Set<ModelSettingsTab> = []
    @ViewBuilder let content: () -> Content
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 7) {
                Text(title).font(.system(size: 23, weight: .semibold)).foregroundStyle(TalkTuckTheme.ink)
                Text(subtitle).font(AppTypography.secondary).foregroundStyle(TalkTuckTheme.muted).fixedSize(horizontal: false, vertical: true)
            }.padding(.horizontal, 34).padding(.top, 26)
            HStack(spacing: 4) {
                ForEach(tabs, id: \.self) { item in
                    let selected = tab == item
                    let hasActive = activeTabs.contains(item)
                    Button { tab = item } label: {
                        HStack(spacing: 6) {
                            Image(systemName: item.symbol).font(.system(size: 11, weight: .semibold))
                            Text(item.title).font(.system(size: 13, weight: selected ? .semibold : .regular))
                            if hasActive {
                                Text(L10n.text("已启用"))
                                    .font(.system(size: 10, weight: .bold))
                                    .foregroundStyle(TalkTuckTheme.onActiveBadge)
                                    .padding(.horizontal, 7).padding(.vertical, 2)
                                    .background(TalkTuckTheme.activeBadge, in: Capsule())
                                    .accessibilityIdentifier("model-tab-active-" + item.rawValue)
                            }
                        }
                        .foregroundStyle(selected ? TalkTuckTheme.ink : TalkTuckTheme.muted)
                        .padding(.horizontal, 13).padding(.vertical, 7)
                        .background(selected ? TalkTuckTheme.selection : .clear, in: Capsule())
                        .contentShape(Capsule())
                    }.buttonStyle(.plain).focusEffectDisabled()
                        .accessibilityAddTraits(selected ? .isSelected : [])
                        .accessibilityLabel(hasActive ? L10n.format("{0}，{1}", item.title, L10n.text("已启用")) : item.title)
                        .accessibilityIdentifier("model-tab-" + item.rawValue)
                }
                Spacer(minLength: 0)
            }.padding(.horizontal, 30).padding(.top, 14).padding(.bottom, 14)
            Divider().overlay(TalkTuckTheme.border)
            ScrollView {
                VStack(alignment: .leading, spacing: 16) { content() }
                    .padding(.horizontal, 34).padding(.top, 22).padding(.bottom, 34)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }.background(TalkTuckTheme.window)
        }
        .background(TalkTuckTheme.window).tint(TalkTuckTheme.accent).focusEffectDisabled()
    }
}

// MARK: - 文本模型

/// 与 iPhone 一致的小节标题（API 接入 / 订阅接入 / 按量付费 API / 订阅套餐）。
private func modelSectionTitle(_ text: String) -> some View {
    Text(text).font(.system(size: 12, weight: .semibold)).foregroundStyle(TalkTuckTheme.muted)
        .padding(.horizontal, 4).padding(.top, 4)
}

private func modelFooter(_ text: String) -> some View {
    Text(text).font(.system(size: 12)).foregroundStyle(TalkTuckTheme.muted)
        .fixedSize(horizontal: false, vertical: true)
        .padding(.horizontal, 4).padding(.top, 2)
}

struct TextModelSettingsView: View {
    @ObservedObject var state: AppState
    @ObservedObject private var appLanguage = AppLanguage.shared
    @ObservedObject private var cloud = CloudModelSettings.shared
    @ObservedObject private var localModels = SharedModelStores.optionalModels
    @State private var tab: ModelSettingsTab
    @State private var detailProvider: CloudTextProvider?
    @State private var customDetail: CustomDetailRoute?
    @State private var didRefresh = false

    private enum CustomDetailRoute: Equatable {
        case list
        case editor(UUID?)
    }

    init(state: AppState, initialTab: ModelSettingsTab = .local) {
        self.state = state
        _tab = State(initialValue: initialTab)
    }

    private var languageCode: String { appLanguage.effective == .english ? "en" : "zh" }

    /// 与「同时只能有一个文本模型启用」一致：本地优先，其次云端 API（含自定义提供商）或云端订阅。
    private var activeTabs: Set<ModelSettingsTab> {
        if localModels.activeID != nil { return [.local] }
        if cloud.enabledCustomTextProvider != nil { return [.api] }
        if let provider = cloud.enabledTextProvider { return [provider.isSubscription ? .subscription : .api] }
        return []
    }

    var body: some View {
        Group {
            if let provider = detailProvider {
                CloudProviderDetailView(settings: cloud, localModels: localModels, provider: provider,
                                        backTitle: tab.title, onBack: { detailProvider = nil })
            } else if let customDetail {
                switch customDetail {
                case .list:
                    CloudCustomProviderListView(settings: cloud, backTitle: tab.title,
                                                onBack: { self.customDetail = nil },
                                                onEdit: { self.customDetail = .editor($0) })
                case .editor(let id):
                    CloudCustomProviderEditorView(settings: cloud, existingID: id, backTitle: L10n.text("自定义提供商"),
                                                  onBack: { self.customDetail = .list },
                                                  onDeleted: { self.customDetail = .list })
                        .id(id?.uuidString ?? "new-custom-provider")
                }
            } else {
                ModelSettingsPage(title: L10n.text("文本模型"), subtitle: L10n.text("整理、总结与问答使用的文本模型：可以装在本机，也可以使用云端 API 或订阅套餐。"),
                                  tabs: ModelSettingsTab.allCases, tab: $tab, activeTabs: activeTabs) {
                    switch tab {
                    case .local:
                        LocalTextModelSection(store: localModels, cloud: cloud)
                    case .api:
                        modelSectionTitle(L10n.text("API 接入"))
                        ForEach(CloudTextProvider.orderedAPIProviders(language: languageCode)) { provider in
                            CloudProviderListRow(settings: cloud, localModels: localModels, provider: provider,
                                                 onOpen: { detailProvider = provider })
                        }
                        CloudCustomProviderEntryRow(settings: cloud) { customDetail = .list }
                        modelFooter(L10n.text("选择一个已配置的提供商，用于总结、问答和自动标题。百炼使用中国北京地域；各服务商按其账户计费并处理发送的文字。"))
                    case .subscription:
                        modelSectionTitle(L10n.text("订阅接入"))
                        ForEach(CloudTextProvider.orderedSubscriptionProviders(language: languageCode)) { provider in
                            CloudProviderListRow(settings: cloud, localModels: localModels, provider: provider,
                                                 onOpen: { detailProvider = provider })
                        }
                        modelFooter(L10n.text("订阅套餐需要专属 Key；套餐支持的模型和使用范围以服务商为准。其他聊天会员不一定包含应用调用额度。"))
                    }
                }
            }
        }
        .task {
            guard !didRefresh else { return }
            didRefresh = true
            await localModels.refreshInstalled()
        }
        .onAppear {
            guard detailProvider == nil, customDetail == nil,
                  let expand = ProcessInfo.processInfo.environment["TALKTUCK_PREVIEW_EXPAND_PROVIDER"], !expand.isEmpty else { return }
            let raw = expand.hasPrefix("text-") ? String(expand.dropFirst("text-".count)) : expand
            switch raw {
            case "custom": customDetail = .list
            case "custom-new": customDetail = .editor(nil)
            case "custom-edit": customDetail = .editor(cloud.customProviders.first?.id)
            default: detailProvider = CloudTextProvider(rawValue: raw)
            }
        }
    }
}

/// 本地文本模型：下载、核验、启用与移除（Gemma 3 4B / 12B，权重只保存在本机）。
struct LocalTextModelSection: View {
    @ObservedObject private var appLanguage = AppLanguage.shared
    @ObservedObject var store: OptionalModelStore
    @ObservedObject var cloud: CloudModelSettings

    var body: some View {
        ForEach(OptionalModelSpec.all) { spec in
            modelCard(spec)
        }
        TalkTuckCard(spacing: 12) {
            if store.licenseAccepted {
                // 同意后只保留紧凑的「已同意」状态，不再一直显示许可勾选框。
                HStack(spacing: 10) {
                    HStack(spacing: 7) {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 14, weight: .semibold)).foregroundStyle(TalkTuckTheme.positive)
                        Text(L10n.text("已同意 Gemma 模型许可条款"))
                            .font(.system(size: 13, weight: .medium)).foregroundStyle(TalkTuckTheme.ink)
                    }
                    Spacer(minLength: 8)
                    Link(L10n.text("查看许可条款"), destination: URL(string: "https://ai.google.dev/gemma/terms")!)
                        .buttonStyle(.plain).font(.system(size: 12)).foregroundStyle(TalkTuckTheme.accent).underline()
                    Button(L10n.text("打开模型目录")) { store.revealFiles() }
                }
            } else {
                Toggle(L10n.text("我已阅读并同意 Gemma 模型许可条款"), isOn: Binding(get: { store.licenseAccepted }, set: { store.licenseAccepted = $0 }))
                    .toggleStyle(.checkbox).font(.system(size: 13, weight: .medium)).foregroundStyle(TalkTuckTheme.ink)
                HStack(spacing: 12) {
                    Link(L10n.text("查看许可条款"), destination: URL(string: "https://ai.google.dev/gemma/terms")!)
                        .buttonStyle(.plain).font(.system(size: 12)).foregroundStyle(TalkTuckTheme.accent).underline()
                    Spacer(minLength: 0)
                    Button(L10n.text("打开模型目录")) { store.revealFiles() }
                }
            }
            if let error = store.error {
                Text(L10n.text(error)).font(.system(size: 12)).foregroundStyle(TalkTuckTheme.recording).fixedSize(horizontal: false, vertical: true)
            } else if !store.status.isEmpty {
                Text(L10n.text(store.status)).font(.system(size: 12)).foregroundStyle(TalkTuckTheme.muted).fixedSize(horizontal: false, vertical: true)
            }
        }
        TalkTuckInfo(text: L10n.text("模型权重从 Hugging Face 下载，失败时回退 ModelScope；下载完成后逐个文件校验，文件只保存在本机。"))
    }

    private func modelCard(_ spec: OptionalModelSpec) -> some View {
        let installed = store.installed.contains(spec.id)
        let active = store.activeID == spec.id
        let downloading = store.downloading && store.selectedID == spec.id
        return TalkTuckCard(spacing: 14) {
            HStack(alignment: .top, spacing: 14) {
                Image(systemName: "sparkles").font(.system(size: 17, weight: .medium)).foregroundStyle(TalkTuckTheme.accent)
                    .frame(width: 38, height: 38).background(TalkTuckTheme.accent.opacity(0.08), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 8) {
                        Text(verbatim: spec.name).font(AppTypography.heading).foregroundStyle(TalkTuckTheme.ink)
                        badge(active ? L10n.text("使用中") : installed ? L10n.text("已安装") : L10n.text("未安装"), active: active, installed: installed)
                    }
                    Text(L10n.format("{0} · 建议内存 {1} GB 以上", L10n.text(spec.estimatedDownload), String(spec.recommendedMemoryGB)))
                        .font(.system(size: 13)).foregroundStyle(TalkTuckTheme.muted)
                    Text(verbatim: spec.repository).font(.system(size: 11, design: .monospaced)).foregroundStyle(TalkTuckTheme.muted).textSelection(.enabled)
                }
                Spacer(minLength: 12)
                HStack(spacing: 10) {
                    if downloading {
                        Button(L10n.text("取消下载")) { store.cancel() }
                    } else if installed {
                        if active {
                            Button(L10n.text("停用")) { store.disable() }
                        } else {
                            Button(L10n.text("启用")) { cloud.setTextEnabled(nil); store.chooseInstalled(spec.id) }
                                .buttonStyle(TalkTuckPrimaryButtonStyle())
                            Button(L10n.text("移除")) { store.selectedID = spec.id; store.removeSelected() }.disabled(store.busy)
                        }
                    } else {
                        Button(L10n.text("下载")) { store.selectedID = spec.id; store.downloadSelected() }
                            .buttonStyle(TalkTuckPrimaryButtonStyle())
                            .disabled(!store.licenseAccepted || store.busy)
                    }
                }
            }
            if downloading {
                VStack(alignment: .leading, spacing: 8) {
                    ProgressView(value: min(max(store.progress, 0), 1)).tint(TalkTuckTheme.accent)
                    HStack {
                        Text(L10n.text(store.status)).font(.system(size: 12)).foregroundStyle(TalkTuckTheme.muted).lineLimit(1)
                        Spacer(minLength: 8)
                        if store.totalBytes > 0 {
                            Text(ByteCountFormatter.string(fromByteCount: store.completedBytes, countStyle: .file) + " / " + ByteCountFormatter.string(fromByteCount: store.totalBytes, countStyle: .file))
                                .font(.system(size: 12)).foregroundStyle(TalkTuckTheme.muted).monospacedDigit()
                        }
                    }
                }
            }
        }
    }

    private func badge(_ text: String, active: Bool, installed: Bool) -> some View {
        Text(text).font(.system(size: 11, weight: .semibold))
            .foregroundStyle(active ? TalkTuckTheme.accent : installed ? TalkTuckTheme.positive : TalkTuckTheme.muted)
            .padding(.horizontal, 7).padding(.vertical, 3)
            .background((active ? TalkTuckTheme.accent : installed ? TalkTuckTheme.positive : TalkTuckTheme.muted).opacity(0.1), in: Capsule())
    }
}

// MARK: - 语音模型

struct SpeechModelSettingsView: View {
    @ObservedObject var state: AppState
    @ObservedObject private var cloud = CloudModelSettings.shared
    @ObservedObject private var appLanguage = AppLanguage.shared
    @State private var tab: ModelSettingsTab
    @State private var detailProvider: CloudSpeechProvider?

    init(state: AppState, initialTab: ModelSettingsTab = .local) {
        self.state = state
        _tab = State(initialValue: initialTab)
    }

    /// 与「同时只能有一个语音模型启用」一致：云端只认唯一启用的服务商；未启用云端且本地已就绪时是本地。
    private var activeTabs: Set<ModelSettingsTab> {
        if let provider = cloud.enabledSpeechProvider {
            return [CloudSpeechProvider.subscriptionProviders.contains(provider) ? .subscription : .api]
        }
        return state.speechModels.ready ? [.local] : []
    }

    var body: some View {
        Group {
            if let provider = detailProvider {
                CloudSpeechProviderDetailView(settings: cloud, provider: provider, backTitle: tab.title, onBack: { detailProvider = nil })
            } else {
                ModelSettingsPage(title: L10n.text("语音模型"), subtitle: L10n.text("实时转写与最终转录使用的语音识别模型：可下载到本机，也可以使用云端 API 或订阅套餐。"),
                                  tabs: ModelSettingsTab.allCases, tab: $tab, activeTabs: activeTabs) {
                    switch tab {
                    case .local:
                        ASRModelSetupView(store: state.speechModels, embedded: true)
                    case .api:
                        sectionTitle(L10n.text("按量付费 API"))
                        ForEach(CloudSpeechProvider.apiProviders) { provider in
                            CloudSpeechListRow(settings: cloud, provider: provider, onOpen: { detailProvider = provider })
                        }
                        footerStack([
                            L10n.text("按实际用量计费。"),
                            L10n.text("语音模型负责把录音转成文字。本地转写默认在本机完成；这里配置的云端服务只在你开始云端转写后接收音频。"),
                            L10n.text("凭据仅保存在本机。")
                        ])
                    case .subscription:
                        sectionTitle(L10n.text("订阅套餐"))
                        ForEach(CloudSpeechProvider.subscriptionProviders) { provider in
                            CloudSpeechListRow(settings: cloud, provider: provider, onOpen: { detailProvider = provider })
                        }
                        footerStack([L10n.text("使用套餐专属订阅 Key，按套餐额度扣减。")])
                    }
                }
            }
        }
        .onAppear {
            guard detailProvider == nil,
                  let expand = ProcessInfo.processInfo.environment["TALKTUCK_PREVIEW_EXPAND_PROVIDER"], !expand.isEmpty else { return }
            detailProvider = CloudSpeechProvider(rawValue: expand)
        }
    }

    private func sectionTitle(_ text: String) -> some View {
        Text(text).font(.system(size: 12, weight: .semibold)).foregroundStyle(TalkTuckTheme.muted)
            .padding(.horizontal, 4).padding(.top, 4)
    }

    private func footerStack(_ lines: [String]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(lines, id: \.self) { line in
                Text(line).font(.system(size: 12)).foregroundStyle(TalkTuckTheme.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, 4).padding(.top, 2)
    }
}
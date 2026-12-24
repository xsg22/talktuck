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
    @ViewBuilder let content: () -> Content
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 7) {
                Text(title).font(.system(size: 23, weight: .semibold)).foregroundStyle(TalkTuckTheme.ink)
                Text(subtitle).font(AppTypography.secondary).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }.padding(.horizontal, 34).padding(.top, 26)
            HStack(spacing: 4) {
                ForEach(tabs, id: \.self) { item in
                    let selected = tab == item
                    Button { tab = item } label: {
                        HStack(spacing: 6) {
                            Image(systemName: item.symbol).font(.system(size: 11, weight: .semibold))
                            Text(item.title).font(.system(size: 13, weight: selected ? .semibold : .regular))
                        }
                        .foregroundStyle(selected ? TalkTuckTheme.ink : TalkTuckTheme.muted)
                        .padding(.horizontal, 13).padding(.vertical, 7)
                        .background(selected ? TalkTuckTheme.selection : .clear, in: Capsule())
                        .contentShape(Capsule())
                    }.buttonStyle(.plain).focusEffectDisabled()
                        .accessibilityAddTraits(selected ? .isSelected : [])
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

struct TextModelSettingsView: View {
    @ObservedObject var state: AppState
    @ObservedObject private var cloud = CloudModelSettings.shared
    @ObservedObject private var localModels = SharedModelStores.optionalModels
    @State private var tab: ModelSettingsTab
    @State private var didRefresh = false

    init(state: AppState, initialTab: ModelSettingsTab = .local) {
        self.state = state
        _tab = State(initialValue: initialTab)
    }

    var body: some View {
        ModelSettingsPage(title: L10n.text("文本模型"), subtitle: L10n.text("整理、总结与问答使用的文本模型：可以装在本机，也可以使用云端 API 或订阅套餐。"),
                          tabs: ModelSettingsTab.allCases, tab: $tab) {
            switch tab {
            case .local:
                LocalTextModelSection(store: localModels, cloud: cloud)
            case .api:
                TalkTuckInfo(text: L10n.text("Key 保存在这台 Mac 的登录钥匙串，只在调用对应服务商时使用。"))
                ForEach(CloudTextProvider.apiProviders) { provider in
                    CloudKeyRow(settings: cloud, spec: textSpec(provider))
                }
            case .subscription:
                TalkTuckCloudAccountSection(account: state.cloudAccount)
                Text(L10n.text("订阅套餐专属 Key")).font(AppTypography.heading).foregroundStyle(TalkTuckTheme.ink).padding(.top, 6)
                TalkTuckInfo(text: L10n.text("订阅套餐需要专属 Key；套餐支持的模型和使用范围以服务商为准。其他聊天会员不一定包含应用调用额度。"))
                ForEach(CloudTextProvider.subscriptionProviders) { provider in
                    CloudKeyRow(settings: cloud, spec: textSpec(provider))
                }
            }
        }
        .task {
            guard !didRefresh else { return }
            didRefresh = true
            await localModels.refreshInstalled()
            if localModels.activeID != nil { cloud.setTextEnabled(nil) }
        }
    }

    private func textSpec(_ provider: CloudTextProvider) -> CloudKeySpec {
        CloudKeySpec(id: "text-" + provider.rawValue, title: provider.displayName, detail: provider.detail, symbol: provider.isSubscription ? "creditcard" : "key",
                     kind: .text(provider.keyID), keyURL: provider.keyURL, accepts: provider.accepts, hint: provider.credentialHint,
                     models: provider.models, model: cloud.model(for: provider), setModel: { cloud.setModel($0, for: provider) },
                     isActive: cloud.textEnabled == provider.rawValue, enableTitle: L10n.text("设为当前文本模型"),
                     onEnable: {
                         localModels.disable()
                         cloud.setTextEnabled(provider)
                     },
                     onDisable: { cloud.setTextEnabled(nil) })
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
            Toggle(L10n.text("我已阅读并同意 Gemma 模型许可条款"), isOn: Binding(get: { store.licenseAccepted }, set: { store.licenseAccepted = $0 }))
                .toggleStyle(.checkbox).font(.system(size: 13, weight: .medium)).foregroundStyle(TalkTuckTheme.ink)
            HStack(spacing: 12) {
                Link(L10n.text("查看许可条款"), destination: URL(string: "https://ai.google.dev/gemma/terms")!)
                    .buttonStyle(.plain).font(.system(size: 12)).foregroundStyle(TalkTuckTheme.accent).underline()
                Spacer(minLength: 0)
                Button(L10n.text("打开模型目录")) { store.revealFiles() }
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
                        .font(.system(size: 13)).foregroundStyle(.secondary)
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
    @State private var tab: ModelSettingsTab

    init(state: AppState, initialTab: ModelSettingsTab = .local) {
        self.state = state
        _tab = State(initialValue: initialTab)
    }

    var body: some View {
        ModelSettingsPage(title: L10n.text("语音模型"), subtitle: L10n.text("实时转写与最终转录使用的语音识别模型：可下载到本机，也可以使用云端 API 或订阅套餐。"),
                          tabs: ModelSettingsTab.allCases, tab: $tab) {
            switch tab {
            case .local:
                ASRModelSetupView(store: state.speechModels)
            case .api:
                TalkTuckInfo(text: L10n.text("Key 保存在这台 Mac 的登录钥匙串，只在调用对应服务商时使用。"))
                ForEach(CloudSpeechProvider.apiProviders) { provider in
                    CloudKeyRow(settings: cloud, spec: speechSpec(provider))
                }
            case .subscription:
                TalkTuckCloudAccountSection(account: state.cloudAccount)
                Text(L10n.text("订阅套餐专属 Key")).font(AppTypography.heading).foregroundStyle(TalkTuckTheme.ink).padding(.top, 6)
                TalkTuckInfo(text: L10n.text("订阅套餐需要专属 Key；套餐支持的模型和使用范围以服务商为准。"))
                ForEach(CloudSpeechProvider.subscriptionProviders) { provider in
                    CloudKeyRow(settings: cloud, spec: speechSpec(provider))
                }
            }
        }
    }

    private func speechSpec(_ provider: CloudSpeechProvider) -> CloudKeySpec {
        CloudKeySpec(id: "speech-" + provider.rawValue, title: provider.title, detail: provider.detail, symbol: provider.isSubscription ? "creditcard" : "key",
                     kind: .speech(provider.rawValue), keyURL: provider.keyURL, accepts: provider.accepts, hint: provider.credentialHint,
                     models: [], model: nil, setModel: nil,
                     isActive: cloud.speechEnabled == provider.rawValue, enableTitle: L10n.text("设为当前语音模型"),
                     onEnable: { cloud.setSpeechEnabled(provider) },
                     onDisable: { cloud.setSpeechEnabled(nil) })
    }
}

/// TalkTuck 账号与会员：未登录先登录，登录后显示会员状态、AI 点数与购买入口。
struct TalkTuckCloudAccountSection: View {
    @ObservedObject var account: TalkTuckAccountStore
    var body: some View {
        if account.isSignedIn { TalkTuckMembershipPanel(account: account) }
        else { TalkTuckAccountPanel(store: account) }
    }
}

// MARK: - 云端服务商 Key 行

struct CloudKeySpec: Identifiable {
    let id: String
    let title: String
    let detail: String
    let symbol: String
    let kind: CloudKeyStore.Kind
    let keyURL: URL
    let accepts: (String) -> Bool
    let hint: String?
    let models: [String]
    let model: String?
    let setModel: ((String) -> Void)?
    let isActive: Bool
    let enableTitle: String
    let onEnable: () -> Void
    let onDisable: () -> Void
}

struct CloudKeyRow: View {
    @ObservedObject private var appLanguage = AppLanguage.shared
    @ObservedObject var settings: CloudModelSettings
    let spec: CloudKeySpec
    @State private var expanded = false
    @State private var draft = ""
    @State private var notice: String?
    @State private var noticeIsError = false
    @State private var modelChoice = ""

    private var stored: String? { settings.storedKey(spec.kind) }
    private var hasKey: Bool { if let stored { return spec.accepts(stored) }; return false }
    private var wrongFormat: Bool { stored != nil && !hasKey }
    private var currentModel: String { modelChoice.isEmpty ? (spec.model ?? spec.models.first ?? "") : modelChoice }

    var body: some View {
        TalkTuckCard(spacing: 0) {
            HStack(spacing: 14) {
                Image(systemName: spec.symbol).font(.system(size: 15, weight: .medium)).foregroundStyle(TalkTuckTheme.accent)
                    .frame(width: 36, height: 36).background(TalkTuckTheme.accent.opacity(0.08), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                VStack(alignment: .leading, spacing: 4) {
                    Text(spec.title).font(AppTypography.body.weight(.medium)).foregroundStyle(TalkTuckTheme.ink)
                    Text(spec.detail).font(.system(size: 12)).foregroundStyle(TalkTuckTheme.muted)
                }
                Spacer(minLength: 12)
                statusBadge
                Image(systemName: expanded ? "chevron.up" : "chevron.down").font(.system(size: 11, weight: .semibold)).foregroundStyle(TalkTuckTheme.muted)
            }
            .contentShape(Rectangle())
            .onTapGesture { expanded.toggle() }
            .onAppear { if ProcessInfo.processInfo.environment["TALKTUCK_PREVIEW_EXPAND_PROVIDER"] == spec.id { expanded = true } }
            if expanded {
                Divider().overlay(TalkTuckTheme.border).padding(.vertical, 14)
                editor
            }
        }
    }

    @ViewBuilder private var statusBadge: some View {
        if spec.isActive {
            Text(L10n.text("已启用")).font(.system(size: 11, weight: .semibold)).foregroundStyle(TalkTuckTheme.accent)
                .padding(.horizontal, 8).padding(.vertical, 4).background(TalkTuckTheme.accent.opacity(0.1), in: Capsule())
        } else if hasKey {
            Text(L10n.text("已配置")).font(.system(size: 11, weight: .semibold)).foregroundStyle(TalkTuckTheme.positive)
                .padding(.horizontal, 8).padding(.vertical, 4).background(TalkTuckTheme.positive.opacity(0.1), in: Capsule())
        } else if wrongFormat {
            Text(L10n.text("Key 格式不符")).font(.system(size: 11, weight: .semibold)).foregroundStyle(TalkTuckTheme.warning)
                .padding(.horizontal, 8).padding(.vertical, 4).background(TalkTuckTheme.warning.opacity(0.1), in: Capsule())
        } else {
            Text(L10n.text("未配置")).font(.system(size: 11, weight: .semibold)).foregroundStyle(TalkTuckTheme.muted)
                .padding(.horizontal, 8).padding(.vertical, 4).background(TalkTuckTheme.quiet, in: Capsule())
        }
    }

    private var editor: some View {
        VStack(alignment: .leading, spacing: 12) {
            if !spec.models.isEmpty, let setModel = spec.setModel {
                HStack(spacing: 12) {
                    Text(L10n.text("模型")).font(.system(size: 13, weight: .medium)).foregroundStyle(TalkTuckTheme.ink).frame(width: 72, alignment: .leading)
                    TalkTuckChoicePicker(title: "模型", items: spec.models.map { ($0, $0) },
                                         selection: Binding(get: { currentModel }, set: { modelChoice = $0; setModel($0) }))
                        .frame(maxWidth: 420)
                }
            }
            HStack(spacing: 10) {
                SecureField(hasKey ? L10n.text("已保存 Key，输入新的可替换") : L10n.text("粘贴 API Key"), text: $draft)
                    .textFieldStyle(.plain).font(.system(size: 13)).foregroundStyle(TalkTuckTheme.ink)
                    .padding(.horizontal, 12).padding(.vertical, 9)
                    .background(TalkTuckTheme.quiet, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(TalkTuckTheme.border, lineWidth: 1))
                    .frame(maxWidth: 420)
                    .onSubmit { save() }
                    .accessibilityLabel(L10n.text("API Key"))
                Button(L10n.text("保存 Key")) { save() }
                    .buttonStyle(TalkTuckPrimaryButtonStyle())
                    .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                if stored != nil {
                    Button(L10n.text("移除 Key")) { settings.removeKey(spec.kind); draft = ""; notice = nil }
                }
            }
            if let hint = spec.hint {
                Text(L10n.text(hint)).font(.system(size: 12)).foregroundStyle(TalkTuckTheme.muted).fixedSize(horizontal: false, vertical: true)
            }
            if let notice {
                Text(L10n.text(notice)).font(.system(size: 12)).foregroundStyle(noticeIsError ? TalkTuckTheme.warning : TalkTuckTheme.positive)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 12) {
                if spec.isActive {
                    Label(L10n.text("当前已启用"), systemImage: "checkmark.circle.fill").font(.system(size: 13, weight: .medium)).foregroundStyle(TalkTuckTheme.accent)
                    Button(L10n.text("停用")) { spec.onDisable() }
                } else if hasKey {
                    Button(spec.enableTitle) { spec.onEnable() }.buttonStyle(TalkTuckPrimaryButtonStyle())
                }
                Spacer(minLength: 8)
                Button { NSWorkspace.shared.open(spec.keyURL) } label: {
                    Text(L10n.text("前往服务商获取 Key ↗")).font(.system(size: 12)).foregroundStyle(TalkTuckTheme.accent).underline()
                }.buttonStyle(.plain)
            }
            .padding(.top, 2)
        }
    }

    private func save() {
        let value = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return }
        guard spec.accepts(value) else {
            notice = spec.hint ?? L10n.text("Key 格式不符，请检查后重试。"); noticeIsError = true; return
        }
        if settings.saveKey(spec.kind, value) {
            draft = ""; notice = L10n.text("Key 已保存到这台 Mac 的钥匙串。"); noticeIsError = false
        } else {
            notice = L10n.text("Key 保存失败，请重试。"); noticeIsError = true
        }
    }
}
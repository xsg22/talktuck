import SwiftUI
import AppKit

// MARK: - 服务商品牌 Logo

/// 与 iPhone 一致显示服务商官方 Logo；Deepgram 等无图资源时回退到符号图标。
struct ProviderLogoView: View {
    private let asset: String
    private let fileExtension: String
    private let isSymbol: Bool
    private let isMonochrome: Bool
    private let fallbackSymbol: String
    var size: CGFloat = 26
    @Environment(\.colorScheme) private var colorScheme

    private static var imageCache: [String: NSImage] = [:]

    init(provider: CloudTextProvider, size: CGFloat = 26) {
        asset = provider.logoAsset
        fileExtension = provider.logoFileExtension
        isSymbol = false
        isMonochrome = {
            switch provider {
            case .openai, .anthropic, .opencodeGo, .kimi, .kimiPlan: return true
            default: return false
            }
        }()
        fallbackSymbol = provider.isSubscription ? "creditcard" : "key"
        self.size = size
    }

    init(speech: CloudSpeechProvider, size: CGFloat = 26) {
        asset = speech.logoAsset
        fileExtension = speech.logoFileExtension
        isSymbol = speech.logoIsSymbol
        isMonochrome = speech.logoIsMonochrome
        fallbackSymbol = speech.logoIsSymbol ? speech.logoAsset : "waveform"
        self.size = size
    }

    private var image: NSImage? {
        guard !isSymbol else { return nil }
        let key = asset + "." + fileExtension
        if let cached = Self.imageCache[key] { return cached }
        let url = Bundle.main.url(forResource: asset, withExtension: fileExtension, subdirectory: "ProviderLogos")
            ?? Bundle.main.url(forResource: asset, withExtension: fileExtension)
        guard let url, let loaded = NSImage(contentsOf: url) else { return nil }
        Self.imageCache[key] = loaded
        return loaded
    }

    var body: some View {
        Group {
            if let image {
                if isMonochrome && colorScheme == .dark {
                    Image(nsImage: image)
                        .renderingMode(.template).resizable().interpolation(.high).scaledToFit()
                        .foregroundStyle(TalkTuckTheme.ink)
                } else {
                    Image(nsImage: image).renderingMode(.original).resizable().interpolation(.high).scaledToFit()
                }
            } else if isSymbol {
                Image(systemName: fallbackSymbol)
                    .font(.system(size: size * 0.78, weight: .medium))
                    .foregroundStyle(TalkTuckTheme.accent)
            } else {
                Image(systemName: fallbackSymbol)
                    .font(.system(size: size * 0.55, weight: .medium))
                    .foregroundStyle(TalkTuckTheme.accent)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

// MARK: - 云端服务商列表行

/// 文本模型「云端 API / 云端订阅」里的服务商卡片：品牌 Logo + 名称 + 状态徽标；点按进入与 iPhone 一致的配置详情页。
struct CloudProviderListRow: View {
    @ObservedObject private var appLanguage = AppLanguage.shared
    @ObservedObject var settings: CloudModelSettings
    @ObservedObject var localModels: OptionalModelStore
    let provider: CloudTextProvider
    let onOpen: () -> Void
    @State private var pendingEnable = false

    private var storedKey: String? {
        guard let value = settings.storedKey(for: provider), !value.isEmpty else { return nil }
        return value
    }
    private var keyValid: Bool { storedKey.map(provider.acceptsCredential) ?? false }
    private var consented: Bool { settings.isConsentGranted(provider) }
    private var configured: Bool { keyValid && consented }
    private var active: Bool { settings.textEnabled == provider.rawValue && configured && localModels.activeID == nil }
    private var needsConsent: Bool { keyValid && !consented }
    private var canEnable: Bool { configured && !active }

    var body: some View {
        TalkTuckCard(spacing: 0) {
            HStack(spacing: 10) {
                HStack(spacing: 14) {
                    ProviderLogoView(provider: provider, size: 26)
                        .frame(width: 36, height: 36)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(provider.displayName).font(AppTypography.body.weight(.medium)).foregroundStyle(TalkTuckTheme.ink)
                        Text(L10n.text(needsConsent ? "已保存 Key，需同意发送" : provider.detail))
                            .font(.system(size: 12)).foregroundStyle(needsConsent ? TalkTuckTheme.warning : TalkTuckTheme.muted)
                    }
                    Spacer(minLength: 12)
                    statusBadge
                    Image(systemName: "chevron.right").font(.system(size: 11, weight: .semibold)).foregroundStyle(TalkTuckTheme.muted)
                }
                .contentShape(Rectangle())
                .onTapGesture(perform: onOpen)
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(.isButton)
                .accessibilityLabel(L10n.format("{0}，{1}", provider.displayName, L10n.text(needsConsent ? "已保存 Key，需同意发送" : provider.detail)))

                if canEnable {
                    Button(L10n.text("启用")) { pendingEnable = true }
                        .buttonStyle(CloudQuickEnableButtonStyle())
                        .accessibilityLabel(L10n.format("启用{0}", provider.displayName))
                }
            }
        }
        .alert(L10n.text("启用云端 API？"), isPresented: $pendingEnable) {
            Button(L10n.text("取消"), role: .cancel) {}
            Button(L10n.text("启用")) { enable() }
        } message: {
            Text(L10n.text("启用后，总结、问答和自动标题会使用该服务商；如当前启用了本地模型，会同时停用本地模型。"))
        }
    }

    @ViewBuilder private var statusBadge: some View {
        // 与 iPhone providerRow 一致：只显示「已启用 / 已配置」；可一键启用时只显示「启用」按钮，未配置时不显示徽标。
        if active {
            badge(L10n.text("已启用"), color: TalkTuckTheme.onActiveBadge, background: TalkTuckTheme.activeBadge)
        } else if configured && !canEnable {
            badge(L10n.text("已配置"), color: TalkTuckTheme.positive, background: TalkTuckTheme.positive.opacity(0.1))
        }
    }

    private func badge(_ text: String, color: Color, background: Color) -> some View {
        Text(text).font(.system(size: 11, weight: .semibold)).foregroundStyle(color)
            .padding(.horizontal, 8).padding(.vertical, 4)
            .background(background, in: Capsule())
    }

    private func enable() {
        localModels.disable()
        settings.setTextEnabled(provider)
    }
}

struct CloudQuickEnableButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.system(size: 12, weight: .semibold))
            .padding(.horizontal, 12).padding(.vertical, 6)
            .foregroundStyle(enabled ? TalkTuckTheme.ink : TalkTuckTheme.muted)
            .background(configuration.isPressed ? TalkTuckTheme.selection : TalkTuckTheme.quiet, in: Capsule())
            .overlay(Capsule().stroke(TalkTuckTheme.border, lineWidth: 1))
            .contentShape(Capsule())
    }
}

private struct CloudSoftDangerRowButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: .semibold))
            .frame(maxWidth: .infinity, minHeight: 40)
            .foregroundStyle(TalkTuckTheme.recording.opacity(enabled ? 1 : 0.5))
            .background(TalkTuckTheme.dangerSoft.opacity(configuration.isPressed ? 1 : 0.75), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}

private struct CloudDangerButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.system(size: 13, weight: .semibold))
            .padding(.horizontal, 14).padding(.vertical, 9)
            .foregroundStyle(TalkTuckTheme.recording.opacity(enabled ? 1 : 0.45))
            .background(TalkTuckTheme.dangerSoft.opacity(configuration.isPressed ? 1 : 0.75), in: Capsule())
            .contentShape(Capsule())
    }
}

// MARK: - 服务商配置详情（对应 iPhone BYOKSettingsView）

struct CloudProviderDetailView: View {
    @ObservedObject private var appLanguage = AppLanguage.shared
    @ObservedObject var settings: CloudModelSettings
    @ObservedObject var localModels: OptionalModelStore
    let provider: CloudTextProvider
    let backTitle: String
    let onBack: () -> Void

    @State private var loaded = false
    @State private var selectedModel = ""
    @State private var selectedEffort: CloudThinkingEffort = .off
    @State private var customModelMode = false
    @State private var customModelDraft = ""
    @State private var customModelError: String?
    @State private var showsPrices = false
    @State private var key = ""
    @State private var hasKey = false
    @State private var consentGranted = false
    @State private var endpointDraft = ""
    @State private var endpointNotice: String?
    @State private var endpointFailed = false
    @State private var selectedRegion: CloudTextRegion = .china
    @State private var notice: String?
    @State private var connectionSucceeded = false
    @State private var testing = false
    @State private var activeAlert: ProviderAlert?
    @FocusState private var editingEndpoint: Bool
    @FocusState private var editingCustomModel: Bool

    private enum ProviderAlert: String, Identifiable {
        case consent, enable, delete, test
        var id: String { rawValue }
    }

    private var trimmedKey: String { key.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var hasCustomEndpoint: Bool { CloudEndpointStore.saved(provider) != nil }
    private var showsEndpointReset: Bool {
        hasCustomEndpoint || endpointDraft.trimmingCharacters(in: .whitespacesAndNewlines) != provider.defaultBaseURL.absoluteString
    }
    /// 与 iPhone 一致：云端真正生效需要选中该服务商，且本地模型没有启用。
    private var cloudIsActive: Bool {
        localModels.activeID == nil && settings.textEnabled == provider.rawValue
    }
    private var customModelPlaceholder: String {
        guard let example = provider.models.first else { return L10n.text("输入模型 ID") }
        return L10n.format("例如 {0}", example)
    }

    private var alertPresented: Binding<Bool> {
        Binding(get: { activeAlert != nil }, set: { if !$0 { activeAlert = nil } })
    }
    private var alertTitle: String {
        switch activeAlert {
        case .consent: return L10n.text("允许向模型服务商发送数据？")
        case .enable: return L10n.text("启用云端模型？")
        case .delete: return L10n.text("删除 Key")
        case .test: return L10n.text("测试连接可能产生少量 API 费用")
        case .none: return ""
        }
    }
    private var alertMessage: String? {
        switch activeAlert {
        case .consent:
            return L10n.format("使用总结、对话、回顾或自动标题时，逐字稿、录音信息、聊天、记忆及你选择的图片可能发送给 {0} 处理，自动标题和已启用的回顾可能在后台发送。服务商的政策和费用适用。你可以随时停止发送。", provider.name)
        case .enable:
            return L10n.format("启用后，总结、问答和本地转录后的自动标题将使用 {0}；相关文字、录音信息、聊天记录和记忆可能发送给该提供商，按其账户计费。如当前启用了本地模型，会同时停用本地模型。", provider.name)
        default:
            return nil
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 14) {
                Button(action: onBack) {
                    HStack(spacing: 5) {
                        Image(systemName: "chevron.left").font(.system(size: 11, weight: .semibold))
                        Text(backTitle).font(.system(size: 13, weight: .medium))
                    }
                    .foregroundStyle(TalkTuckTheme.muted)
                    .padding(.horizontal, 11).padding(.vertical, 6)
                    .background(TalkTuckTheme.quiet, in: Capsule())
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain).focusEffectDisabled()
                .accessibilityLabel(L10n.format("返回{0}", backTitle))

                HStack(spacing: 14) {
                    ProviderLogoView(provider: provider, size: 34)
                        .frame(width: 54, height: 54)
                        .background(TalkTuckTheme.quiet, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(TalkTuckTheme.border, lineWidth: 1))
                    VStack(alignment: .leading, spacing: 4) {
                        Text(provider.displayName).font(.system(size: 22, weight: .semibold)).foregroundStyle(TalkTuckTheme.ink)
                        Label(L10n.text(hasKey ? "已在本机保存 Key" : "尚未配置 Key"),
                              systemImage: hasKey ? "checkmark.circle.fill" : "circle.dashed")
                            .font(.system(size: 12)).foregroundStyle(TalkTuckTheme.muted)
                        if provider.regions.count > 1 {
                            Text(selectedRegion.title).font(.system(size: 12)).foregroundStyle(TalkTuckTheme.muted)
                        }
                    }
                    Spacer(minLength: 0)
                }
            }
            .padding(.horizontal, 34).padding(.top, 26).padding(.bottom, 18)

            Divider().overlay(TalkTuckTheme.border)

            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    modelCard
                    endpointCard
                    keyCard
                    privacyCard
                }
                .padding(.horizontal, 34).padding(.top, 22).padding(.bottom, 34)
                .frame(maxWidth: .infinity, alignment: .leading)
            }.background(TalkTuckTheme.window)
        }
        .background(TalkTuckTheme.window).tint(TalkTuckTheme.accent).focusEffectDisabled()
        .onAppear(perform: load)
        .onChange(of: editingEndpoint) { _, focused in
            if focused {
                endpointNotice = nil
                endpointFailed = false
            } else {
                _ = commitEndpoint()
            }
        }
        .onChange(of: editingCustomModel) { _, focused in
            if !focused && customModelMode { commitCustomModel() }
        }
        .onChange(of: key) { _, _ in
            if connectionSucceeded { connectionSucceeded = false; notice = nil }
        }
        .alert(alertTitle, isPresented: alertPresented) {
            switch activeAlert {
            case .consent:
                Button(L10n.text("暂不"), role: .cancel) {}
                Button(L10n.text("同意并保存")) { save() }
            case .enable:
                Button(L10n.text("取消"), role: .cancel) {}
                Button(L10n.text("启用")) { enable() }
            case .delete:
                Button(L10n.text("取消"), role: .cancel) {}
                Button(L10n.text("删除 Key"), role: .destructive) { deleteKey() }
            case .test:
                Button(L10n.text("取消"), role: .cancel) {}
                Button(L10n.text("继续测试")) { test() }
            case .none:
                Button(L10n.text("取消"), role: .cancel) {}
            }
        } message: {
            if let alertMessage { Text(alertMessage) }
        }
    }

    // MARK: 模型与思考强度

    private var modelCard: some View {
        let efforts = provider.efforts(for: selectedModel)
        return TalkTuckCard(spacing: 12) {
            HStack(spacing: 12) {
                fieldLabel(L10n.text("模型"))
                TalkTuckChoicePicker(title: "模型",
                                     items: modelOptions,
                                     selection: Binding(get: { customModelMode ? Self.customTag : selectedModel },
                                                        set: { chooseModel($0) }))
                    .frame(maxWidth: 420)
                    .accessibilityIdentifier("text-model-picker")
            }
            if provider.allowsCustomModel && customModelMode {
                VStack(alignment: .leading, spacing: 6) {
                    TextField(customModelPlaceholder, text: $customModelDraft)
                        .textFieldStyle(.plain).font(.system(size: 12, design: .monospaced)).foregroundStyle(TalkTuckTheme.ink)
                        .padding(.horizontal, 12).padding(.vertical, 9)
                        .background(TalkTuckTheme.quiet, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(customModelError == nil ? TalkTuckTheme.border : TalkTuckTheme.recording, lineWidth: 1))
                        .frame(maxWidth: 420)
                        .focused($editingCustomModel)
                        .onSubmit { commitCustomModel() }
                        .accessibilityLabel(L10n.text("自定义模型 ID"))
                        .accessibilityIdentifier("text-model-custom-id")
                    Text(L10n.text("填写模型 ID，按回车保存")).font(.system(size: 12)).foregroundStyle(TalkTuckTheme.muted)
                    if let customModelError {
                        Text(customModelError).font(.system(size: 12)).foregroundStyle(TalkTuckTheme.recording)
                    }
                }
            }
            Text(CloudTextPricing.summary(for: provider, model: selectedModel))
                .font(.system(size: 12)).foregroundStyle(TalkTuckTheme.muted)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("text-model-price")
            if let docsURL = provider.modelDocsURL {
                Button {
                    NSWorkspace.shared.open(docsURL)
                } label: {
                    HStack(spacing: 5) {
                        Text(L10n.text("查看官方模型列表")).font(.system(size: 12, weight: .medium))
                        Image(systemName: "arrow.up.right.square").font(.system(size: 11, weight: .semibold))
                    }
                }
                .buttonStyle(.plain)
                .foregroundStyle(TalkTuckTheme.accent)
                .accessibilityIdentifier("text-model-docs-link")
            }
            if !provider.isSubscription {
                DisclosureGroup(isExpanded: $showsPrices) {
                    VStack(alignment: .leading, spacing: 7) {
                        ForEach(provider.models, id: \.self) { model in
                            priceRow(name: model, price: CloudTextPricing.compact(for: provider, model: model))
                        }
                        if customModelMode && !provider.models.contains(selectedModel) {
                            priceRow(name: selectedModel, price: L10n.text("以官网为准"))
                        }
                    }
                    .padding(.top, 6)
                } label: {
                    Text(L10n.text("各模型官方费用")).font(.system(size: 12, weight: .medium)).foregroundStyle(TalkTuckTheme.ink)
                }
                .tint(TalkTuckTheme.muted)
                .accessibilityIdentifier("text-model-prices")
            }
            if efforts.count > 1 {
                HStack(spacing: 12) {
                    fieldLabel(L10n.text("思考强度"))
                    TalkTuckChoicePicker(title: "思考强度",
                                         items: efforts.map { ($0.title, $0) },
                                         selection: Binding(get: { selectedEffort },
                                                            set: { value in
                                                                selectedEffort = value
                                                                settings.setEffort(value, for: provider)
                                                                connectionSucceeded = false
                                                            }))
                        .frame(maxWidth: 420)
                        .accessibilityIdentifier("text-model-effort")
                }
                Text(L10n.text("思考可能增加等待时间和费用。")).font(.system(size: 12)).foregroundStyle(TalkTuckTheme.muted)
            } else {
                Text(L10n.text("此模型不支持配置思考强度。")).font(.system(size: 12)).foregroundStyle(TalkTuckTheme.muted)
            }
            if provider == .deepseek && selectedModel == "deepseek-v4-pro" {
                Text(L10n.text("此模型暂不支持图片画面分析。")).font(.system(size: 12)).foregroundStyle(TalkTuckTheme.muted)
            }
        }
    }

    private static let customTag = "__custom_model__"
    private var modelOptions: [(String, String)] {
        provider.models.map { ($0, $0) } + [(L10n.text("自定义模型"), Self.customTag)]
    }

    private func chooseModel(_ value: String) {
        customModelError = nil
        connectionSucceeded = false
        if value == Self.customTag {
            customModelMode = true
            customModelDraft = provider.models.contains(selectedModel) ? "" : selectedModel
            DispatchQueue.main.async { editingCustomModel = true }
        } else {
            customModelMode = false
            customModelDraft = ""
            selectedModel = value
            settings.setModel(value, for: provider)
            selectedEffort = settings.effort(for: provider)
        }
    }

    private func commitCustomModel() {
        let value = customModelDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, !value.contains(where: \.isNewline) else {
            customModelError = L10n.text("请输入模型 ID")
            return
        }
        customModelError = nil
        guard value != selectedModel else { return }
        selectedModel = value
        settings.setModel(value, for: provider)
        selectedEffort = settings.effort(for: provider)
        connectionSucceeded = false
    }

    private func priceRow(name: String, price: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(verbatim: name).font(.system(size: 12, design: .monospaced)).foregroundStyle(TalkTuckTheme.ink)
            Spacer(minLength: 8)
            Text(price).font(.system(size: 12).monospacedDigit()).foregroundStyle(TalkTuckTheme.muted)
        }
    }

    // MARK: 接口地址

    private var endpointCard: some View {
        TalkTuckCard(spacing: 10) {
            if provider.regions.count > 1 {
                HStack(spacing: 12) {
                    fieldLabel(L10n.text("服务节点"))
                    TalkTuckChoicePicker(title: L10n.text("服务节点"),
                                         items: provider.regions.map { ($0.title, $0) },
                                         selection: Binding(get: { selectedRegion }, set: { chooseRegion($0) }))
                        .frame(maxWidth: 320)
                        .accessibilityIdentifier("text-model-region")
                }
                Text(L10n.text("切换节点会改用该节点的官方接口地址；不同地区的 Key 不能混用，仍可手动修改接口地址。"))
                    .font(.system(size: 12)).foregroundStyle(TalkTuckTheme.muted)
                    .fixedSize(horizontal: false, vertical: true)
                Divider().overlay(TalkTuckTheme.border)
            }
            HStack(spacing: 8) {
                Text(L10n.text("接口地址")).font(AppTypography.heading).foregroundStyle(TalkTuckTheme.ink)
                if hasCustomEndpoint {
                    Text(L10n.text("自定义")).font(.system(size: 11, weight: .semibold)).foregroundStyle(TalkTuckTheme.warning)
                        .padding(.horizontal, 7).padding(.vertical, 3)
                        .background(TalkTuckTheme.warning.opacity(0.1), in: Capsule())
                }
                Spacer(minLength: 0)
            }
            TextField(provider.defaultBaseURL.absoluteString, text: $endpointDraft)
                .textFieldStyle(.plain).font(.system(size: 12, design: .monospaced)).foregroundStyle(TalkTuckTheme.ink)
                .padding(.horizontal, 12).padding(.vertical, 9)
                .background(TalkTuckTheme.quiet, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(endpointFailed ? TalkTuckTheme.recording : TalkTuckTheme.border, lineWidth: 1))
                .frame(maxWidth: 560)
                .focused($editingEndpoint)
                .onSubmit { _ = commitEndpoint() }
                .accessibilityLabel(L10n.text("接口地址"))
                .accessibilityIdentifier("text-model-base-url")
            Text(L10n.text("留空恢复官方地址；自定义地址会接收 Key 和发送的文字，请只填写你信任的网关。"))
                .font(.system(size: 12)).foregroundStyle(TalkTuckTheme.muted)
                .fixedSize(horizontal: false, vertical: true)
            if showsEndpointReset {
                Button(L10n.text("恢复默认")) { resetEndpoint() }
                    .buttonStyle(TalkTuckSecondaryButtonStyle())
                    .accessibilityIdentifier("text-model-base-url-reset")
            }
            if let endpointNotice {
                Label {
                    Text(endpointNotice).fixedSize(horizontal: false, vertical: true)
                } icon: {
                    Image(systemName: endpointFailed ? "exclamationmark.circle" : "checkmark.circle.fill")
                }
                .font(.system(size: 12))
                .foregroundStyle(endpointFailed ? TalkTuckTheme.recording : TalkTuckTheme.positive)
                .accessibilityIdentifier("text-model-base-url-notice")
            }
        }
    }

    @discardableResult
    private func commitEndpoint() -> Bool {
        let trimmed = endpointDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed == provider.baseURL.absoluteString {
            endpointNotice = nil
            endpointFailed = false
            return true
        }
        if trimmed.isEmpty {
            CloudEndpointStore.clear(for: provider)
            endpointDraft = provider.baseURL.absoluteString
            endpointNotice = L10n.text("已恢复官方地址")
            endpointFailed = false
            return true
        }
        if let error = CloudEndpointStore.save(trimmed, for: provider) {
            endpointNotice = error
            endpointFailed = true
            return false
        }
        endpointDraft = provider.baseURL.absoluteString
        endpointNotice = L10n.text("地址已保存")
        endpointFailed = false
        return true
    }

    private func resetEndpoint() {
        CloudEndpointStore.clear(for: provider)
        endpointDraft = provider.baseURL.absoluteString
        endpointNotice = L10n.text("已恢复官方地址")
        endpointFailed = false
        editingEndpoint = false
    }

    // MARK: API Key

    private var keyCard: some View {
        TalkTuckCard(spacing: 12) {
            if let hint = provider.keyCardHint {
                Text(hint).font(.system(size: 12)).foregroundStyle(TalkTuckTheme.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text("API Key").font(AppTypography.heading).foregroundStyle(TalkTuckTheme.ink)
            SecureField(L10n.text("输入 API Key"), text: $key)
                .textFieldStyle(.plain).font(.system(size: 13)).foregroundStyle(TalkTuckTheme.ink)
                .padding(.horizontal, 12).padding(.vertical, 9)
                .background(TalkTuckTheme.quiet, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(TalkTuckTheme.border, lineWidth: 1))
                .frame(maxWidth: 560)
                .onSubmit { activeAlert = .consent }
                .accessibilityLabel(L10n.text("API Key"))
                .accessibilityIdentifier("text-model-key-field")
            HStack(spacing: 10) {
                Button(L10n.text("保存")) { activeAlert = .consent }
                    .buttonStyle(TalkTuckPrimaryButtonStyle())
                    .disabled(trimmedKey.isEmpty || testing)
                    .accessibilityIdentifier("text-model-save-key")
                if hasKey {
                    Button { editingEndpoint = false; activeAlert = .test } label: {
                        Text(L10n.text(testing ? "正在连接…" : "测试"))
                    }
                    .buttonStyle(TalkTuckSecondaryButtonStyle())
                    .disabled(testing || !consentGranted)
                    .accessibilityIdentifier("text-model-test-key")
                    Button(L10n.text("删除")) { activeAlert = .delete }
                        .buttonStyle(CloudDangerButtonStyle())
                        .disabled(testing)
                        .accessibilityIdentifier("text-model-delete-key")
                }
            }
            if hasKey && !consentGranted {
                Button(L10n.text("同意发送")) { activeAlert = .consent }
                    .buttonStyle(TalkTuckPrimaryButtonStyle())
                    .accessibilityIdentifier("text-model-consent-enable")
            } else if hasKey && !cloudIsActive {
                Button(L10n.text("启用此提供商")) { activeAlert = .enable }
                    .buttonStyle(TalkTuckPrimaryButtonStyle())
                    .accessibilityIdentifier("text-model-enable-provider")
            } else if hasKey {
                Label(L10n.text("当前使用"), systemImage: "checkmark.circle.fill")
                    .font(.system(size: 13, weight: .medium)).foregroundStyle(TalkTuckTheme.positive)
            }
            if hasKey && consentGranted {
                Button {
                    settings.setConsent(false, for: provider)
                    consentGranted = false
                    connectionSucceeded = false
                } label: {
                    Label(L10n.text("停止向此提供商发送"), systemImage: "pause.circle")
                }
                .buttonStyle(CloudSoftDangerRowButtonStyle())
                .accessibilityIdentifier("text-model-stop-provider")
            }
            if let notice {
                Label {
                    Text(notice).fixedSize(horizontal: false, vertical: true)
                } icon: {
                    Image(systemName: connectionSucceeded ? "checkmark.circle.fill" : "info.circle")
                }
                .font(.system(size: connectionSucceeded ? 13 : 12, weight: connectionSucceeded ? .semibold : .regular))
                .foregroundStyle(connectionSucceeded ? TalkTuckTheme.positive : TalkTuckTheme.muted)
                .accessibilityIdentifier("text-model-key-notice")
            }
            Button {
                NSWorkspace.shared.open(provider.keyURL)
            } label: {
                HStack(spacing: 8) {
                    Text(L10n.text("去官网获取 Key")).foregroundStyle(TalkTuckTheme.ink)
                    Spacer(minLength: 8)
                    Image(systemName: "chevron.right").font(.system(size: 11, weight: .semibold)).foregroundStyle(TalkTuckTheme.muted)
                }
                .font(.system(size: 13))
                .frame(maxWidth: .infinity, minHeight: 36, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain).focusEffectDisabled()
            .accessibilityIdentifier("text-model-official-key-link")
        }
    }

    private var privacyCard: some View {
        VStack(alignment: .leading, spacing: 9) {
            Label(L10n.text("隐私"), systemImage: "lock.shield")
                .font(.system(size: 13, weight: .semibold)).foregroundStyle(TalkTuckTheme.ink)
            Text(L10n.text("Key 仅保存在本机钥匙串，不随账号同步；换设备后需重新配置。调用和连接测试可能由所选服务商计费。"))
            Text(L10n.format("使用该提供商后，逐字稿、录音标题及相关信息、问题、聊天记录和记忆可能从本机发送给 {0}；本地转录完成后也可能自动发送文字以生成标题。服务商的数据政策适用。", provider.name))
        }
        .font(.system(size: 12)).foregroundStyle(TalkTuckTheme.muted)
        .fixedSize(horizontal: false, vertical: true)
        .padding(.horizontal, 4)
        .padding(.top, 2)
    }

    private func fieldLabel(_ text: String) -> some View {
        Text(text).font(.system(size: 13, weight: .medium)).foregroundStyle(TalkTuckTheme.ink)
            .frame(width: 72, alignment: .leading)
    }

    // MARK: 状态与动作

    private func load() {
        guard !loaded else { return }
        loaded = true
        KeyConfigAnalytics.recordKeyView("text", provider: provider.rawValue, keyMode: provider.analyticsKeyMode)
        // 与 iPhone `BYOKKey.readStored` 一致：格式不合规的旧 Key 不算已保存，界面按未配置处理。
        let stored = settings.storedKey(for: provider) ?? ""
        let validStored = provider.acceptsCredential(stored) ? stored : ""
        key = validStored
        hasKey = !validStored.isEmpty
        consentGranted = settings.isConsentGranted(provider)
        selectedModel = settings.model(for: provider)
        selectedEffort = settings.effort(for: provider)
        let usesCustom = !provider.models.contains(selectedModel)
        customModelMode = usesCustom
        customModelDraft = usesCustom ? selectedModel : ""
        endpointDraft = provider.baseURL.absoluteString
        endpointNotice = nil
        endpointFailed = false
        selectedRegion = provider.selectedRegion
    }

    /// 切换节点会改用该节点官方地址；仍可手动填写网关。
    private func chooseRegion(_ next: CloudTextRegion) {
        guard next != selectedRegion, provider.regions.contains(next) else { return }
        selectedRegion = next
        provider.setRegion(next)
        CloudEndpointStore.clear(for: provider)
        endpointDraft = provider.baseURL.absoluteString
        endpointNotice = nil
        endpointFailed = false
        connectionSucceeded = false
        notice = nil
    }

    private func save() {
        connectionSucceeded = false
        editingEndpoint = false
        guard commitEndpoint() else {
            KeyConfigAnalytics.recordKeyConfig(kind: "text", provider: provider.rawValue, keyMode: provider.analyticsKeyMode, action: "save", success: false, reason: "invalid_format")
            return
        }
        let value = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else {
            notice = L10n.text("请输入有效的 API Key")
            KeyConfigAnalytics.recordKeyConfig(kind: "text", provider: provider.rawValue, keyMode: provider.analyticsKeyMode, action: "save", success: false, reason: "empty")
            return
        }
        guard !value.contains(where: \.isNewline) else {
            notice = L10n.text("请输入有效的 API Key")
            KeyConfigAnalytics.recordKeyConfig(kind: "text", provider: provider.rawValue, keyMode: provider.analyticsKeyMode, action: "save", success: false, reason: "invalid_format")
            return
        }
        if let error = provider.credentialSaveError(value) {
            notice = error
            KeyConfigAnalytics.recordKeyConfig(kind: "text", provider: provider.rawValue, keyMode: provider.analyticsKeyMode, action: "save", success: false, reason: "invalid_format")
            return
        }
        // 与 iPhone 一致：首次配置的服务商会自动启用，之后新增或替换 Key 不会隐式切换。
        let shouldSelect = !settings.hasAnyStoredTextKey
        if settings.saveKey(.text(provider.keyID), value) {
            settings.setConsent(true, for: provider)
            consentGranted = true
            if shouldSelect && settings.textEnabled != provider.rawValue {
                // 同时只能启用一个文本模型：首次保存自动启用云端时，停用本地模型。
                if localModels.activeID != nil { localModels.disable() }
                settings.setTextEnabled(provider)
            }
            key = value
            hasKey = true
            notice = L10n.text("已保存")
            KeyConfigAnalytics.recordKeyConfig(kind: "text", provider: provider.rawValue, keyMode: provider.analyticsKeyMode, action: "save", success: true)
        } else {
            notice = L10n.text("保存失败，请检查设备状态")
            KeyConfigAnalytics.recordKeyConfig(kind: "text", provider: provider.rawValue, keyMode: provider.analyticsKeyMode, action: "save", success: false, reason: "storage_failed")
        }
    }

    private func enable() {
        if localModels.activeID != nil { localModels.disable() }
        settings.setTextEnabled(provider)
        connectionSucceeded = false
    }

    private func deleteKey() {
        connectionSucceeded = false
        if settings.removeKey(.text(provider.keyID)) {
            key = ""
            hasKey = false
            notice = L10n.text("已删除")
            KeyConfigAnalytics.recordKeyConfig(kind: "text", provider: provider.rawValue, keyMode: provider.analyticsKeyMode, action: "delete", success: true)
        } else {
            notice = L10n.text("删除失败")
            KeyConfigAnalytics.recordKeyConfig(kind: "text", provider: provider.rawValue, keyMode: provider.analyticsKeyMode, action: "delete", success: false, reason: "storage_failed")
        }
    }

    private func test() {
        connectionSucceeded = false
        editingEndpoint = false
        guard commitEndpoint() else {
            KeyConfigAnalytics.recordKeyConfig(kind: "text", provider: provider.rawValue, keyMode: provider.analyticsKeyMode, action: "test", success: false, reason: "invalid_format")
            return
        }
        guard let secret = settings.storedKey(for: provider), !secret.isEmpty else {
            notice = CloudTextError.missingKey.message
            KeyConfigAnalytics.recordKeyConfig(kind: "text", provider: provider.rawValue, keyMode: provider.analyticsKeyMode, action: "test", success: false, reason: "empty")
            return
        }
        testing = true
        Task { @MainActor in
            defer { testing = false }
            do {
                try await CloudTextClient.testConnection(provider: provider, key: secret, model: selectedModel, effort: selectedEffort)
                connectionSucceeded = true
                notice = L10n.text("连接成功")
                KeyConfigAnalytics.recordKeyConfig(kind: "text", provider: provider.rawValue, keyMode: provider.analyticsKeyMode, action: "test", success: true)
            } catch is CancellationError {
                return
            } catch {
                let failure = (error as? CloudTextError) ?? .network
                connectionSucceeded = false
                notice = failure.message
                KeyConfigAnalytics.recordKeyConfig(kind: "text", provider: provider.rawValue, keyMode: provider.analyticsKeyMode, action: "test", success: false, reason: KeyConfigAnalytics.failureReason(failure))
            }
        }
    }
}
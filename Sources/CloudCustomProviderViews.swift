import SwiftUI

// MARK: - 云端 API 列表末尾的「自定义提供商」入口行（对应 iPhone CloudAPIProvidersView）

struct CloudCustomProviderEntryRow: View {
    @ObservedObject private var appLanguage = AppLanguage.shared
    @ObservedObject var settings: CloudModelSettings
    let onOpen: () -> Void

    private var detail: String {
        settings.customProviders.isEmpty ? L10n.text("尚未配置") : L10n.format("{0} 个", String(settings.customProviders.count))
    }
    private var active: Bool { settings.enabledCustomTextProvider != nil }

    var body: some View {
        TalkTuckCard(spacing: 0) {
            HStack(spacing: 14) {
                Image(systemName: "server.rack")
                    .font(.system(size: 15, weight: .medium)).foregroundStyle(TalkTuckTheme.accent)
                    .frame(width: 36, height: 36).background(TalkTuckTheme.accent.opacity(0.08), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                VStack(alignment: .leading, spacing: 4) {
                    Text(L10n.text("自定义提供商")).font(AppTypography.body.weight(.medium)).foregroundStyle(TalkTuckTheme.ink)
                    Text(detail).font(.system(size: 12)).foregroundStyle(TalkTuckTheme.muted)
                }
                Spacer(minLength: 12)
                // 与 iPhone 一致：只有当前选中的自定义提供商显示「已启用」，其余不显示状态徽标。
                if active {
                    badge(L10n.text("已启用"), color: TalkTuckTheme.onActiveBadge, background: TalkTuckTheme.activeBadge)
                }
                Image(systemName: "chevron.right").font(.system(size: 11, weight: .semibold)).foregroundStyle(TalkTuckTheme.muted)
            }
            .padding(.horizontal, 18).padding(.vertical, 14)
            .contentShape(Rectangle())
            .onTapGesture(perform: onOpen)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isButton)
            .accessibilityLabel(L10n.format("{0}，{1}", L10n.text("自定义提供商"), detail))
        }
    }

    private func badge(_ text: String, color: Color, background: Color? = nil) -> some View {
        Text(text).font(.system(size: 11, weight: .semibold)).foregroundStyle(color)
            .padding(.horizontal, 8).padding(.vertical, 4).background(background ?? color.opacity(0.1), in: Capsule())
    }
}

// MARK: - 自定义提供商列表（对应 iPhone CustomProviderListView）

struct CloudCustomProviderListView: View {
    @ObservedObject private var appLanguage = AppLanguage.shared
    @ObservedObject var settings: CloudModelSettings
    let backTitle: String
    let onBack: () -> Void
    let onEdit: (UUID?) -> Void
    @State private var pendingDelete: CloudCustomProvider?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 14) {
                backButton
                HStack(spacing: 14) {
                    Image(systemName: "server.rack")
                        .font(.system(size: 22, weight: .medium)).foregroundStyle(TalkTuckTheme.accent)
                        .frame(width: 54, height: 54)
                        .background(TalkTuckTheme.accent.opacity(0.08), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(TalkTuckTheme.border, lineWidth: 1))
                    VStack(alignment: .leading, spacing: 4) {
                        Text(L10n.text("自定义提供商")).font(.system(size: 22, weight: .semibold)).foregroundStyle(TalkTuckTheme.ink)
                        Text(L10n.text("自定义提供商用于 LM Studio、Ollama、vLLM、公司网关等兼容端点。"))
                            .font(.system(size: 12)).foregroundStyle(TalkTuckTheme.muted)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 0)
                }
            }
            .padding(.horizontal, 34).padding(.top, 26).padding(.bottom, 18)
            Divider().overlay(TalkTuckTheme.border)
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if settings.customProviders.isEmpty {
                        TalkTuckCard(spacing: 6) {
                            Text(L10n.text("尚未配置自定义提供商")).font(.system(size: 14, weight: .semibold)).foregroundStyle(TalkTuckTheme.ink)
                            Text(L10n.text("添加后可在这里管理、测试并切换使用。"))
                                .font(.system(size: 12)).foregroundStyle(TalkTuckTheme.muted)
                        }
                    } else {
                        ForEach(settings.customProviders) { provider in
                            row(provider)
                        }
                    }
                    Button { onEdit(nil) } label: {
                        Label(L10n.text("添加提供商"), systemImage: "plus")
                            .frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .buttonStyle(TalkTuckPrimaryButtonStyle())
                    .accessibilityIdentifier("custom-provider-add")
                    VStack(alignment: .leading, spacing: 5) {
                        Text(L10n.text("可连接兼容 OpenAI Chat Completions 或 Anthropic Messages 的模型服务。"))
                        Text(L10n.text("明文地址会以未加密方式发送文字和 Key，仅用于你信任的服务。"))
                    }
                    .font(.system(size: 12)).foregroundStyle(TalkTuckTheme.muted)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 4).padding(.top, 4)
                }
                .padding(.horizontal, 34).padding(.top, 22).padding(.bottom, 34)
                .frame(maxWidth: .infinity, alignment: .leading)
            }.background(TalkTuckTheme.window)
        }
        .background(TalkTuckTheme.window).tint(TalkTuckTheme.accent)
        .alert(L10n.text("删除提供商"), isPresented: Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } })) {
            Button(L10n.text("取消"), role: .cancel) { pendingDelete = nil }
            Button(L10n.text("删除"), role: .destructive) {
                if let provider = pendingDelete { settings.deleteCustomProvider(provider.id) }
                pendingDelete = nil
            }
        } message: {
            Text(L10n.text("删除后，Key、同意状态和用量偏好将一并清理。"))
        }
    }

    private var backButton: some View {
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
    }

    private func row(_ provider: CloudCustomProvider) -> some View {
        let active = settings.isCustomActive(provider)
        return TalkTuckCard(spacing: 0) {
            HStack(spacing: 14) {
                Image(systemName: "server.rack")
                    .font(.system(size: 15, weight: .medium)).foregroundStyle(TalkTuckTheme.accent)
                    .frame(width: 36, height: 36).background(TalkTuckTheme.accent.opacity(0.08), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                VStack(alignment: .leading, spacing: 4) {
                    Text(provider.displayName).font(AppTypography.body.weight(.medium)).foregroundStyle(TalkTuckTheme.ink)
                    Text(verbatim: provider.modelID).font(.system(size: 12, design: .monospaced)).foregroundStyle(TalkTuckTheme.muted)
                }
                Spacer(minLength: 12)
                // 与 iPhone 一致：已保存的自定义提供商在列表中显示「已启用 / 已配置」（是否同意发送在详情页处理）。
                let label = active ? L10n.text("已启用") : L10n.text("已配置")
                let color: Color = active ? TalkTuckTheme.onActiveBadge : TalkTuckTheme.positive
                let background: Color = active ? TalkTuckTheme.activeBadge : TalkTuckTheme.positive.opacity(0.1)
                Text(label).font(.system(size: 11, weight: .semibold)).foregroundStyle(color)
                    .padding(.horizontal, 8).padding(.vertical, 4).background(background, in: Capsule())
                Button { pendingDelete = provider } label: {
                    Image(systemName: "trash").font(.system(size: 12, weight: .medium)).foregroundStyle(TalkTuckTheme.muted)
                        .frame(width: 28, height: 28).background(TalkTuckTheme.quiet, in: Circle())
                }
                .buttonStyle(.plain).focusEffectDisabled()
                .accessibilityLabel(L10n.format("删除{0}", provider.displayName))
                Image(systemName: "chevron.right").font(.system(size: 11, weight: .semibold)).foregroundStyle(TalkTuckTheme.muted)
            }
            .padding(.horizontal, 18).padding(.vertical, 14)
            .contentShape(Rectangle())
            .onTapGesture { onEdit(provider.id) }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isButton)
            .accessibilityLabel(L10n.format("{0}，{1}，{2}", provider.displayName, provider.modelID, active ? L10n.text("已启用") : L10n.text("已配置")))
        }
    }
}

// MARK: - 新增 / 编辑自定义提供商（对应 iPhone CustomProviderEditorView）

struct CloudCustomProviderEditorView: View {
    @ObservedObject private var appLanguage = AppLanguage.shared
    @ObservedObject private var localModels = SharedModelStores.optionalModels
    @ObservedObject var settings: CloudModelSettings
    let existingID: UUID?
    let backTitle: String
    let onBack: () -> Void
    let onDeleted: () -> Void

    @State private var loaded = false
    @State private var providerID = UUID()
    @State private var createdAt = Date()
    @State private var savedID: UUID?
    @State private var name = ""
    @State private var api: CustomAPI = .openAICompletions
    @State private var baseURL = ""
    @State private var usesFullURL = false
    @State private var key = ""
    @State private var showsKey = false
    @State private var modelID = ""
    @State private var thinking: CustomThinkingStyle = .none
    @State private var effort: CloudThinkingEffort = .off
    @State private var fetchedModels: [String] = []
    @State private var fetchingModels = false
    @State private var modelNotice: String?
    @State private var modelNoticeFailed = false
    @State private var notice: String?
    @State private var noticeIsError = false
    @State private var testing = false
    @State private var consentGranted = false
    @State private var pendingAction: EditorAction = .save
    @State private var confirmInsecure = false
    @State private var confirmConsent = false
    @State private var confirmDelete = false
    @FocusState private var focusedField: String?

    private enum EditorAction { case none, save, test, use, fetchModels }

    private var trimmedName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var trimmedModel: String { modelID.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var normalizedURL: URL? {
        CloudCustomProviderValidation.normalizedEndpointURL(baseURL, api: api, usesFullURL: usesFullURL, allowsPublicHTTP: true)
    }
    private var requestPreview: String? {
        guard let normalized = normalizedURL?.absoluteString else { return nil }
        if usesFullURL { return normalized }
        let trimmed = normalized.hasSuffix("/") ? String(normalized.dropLast()) : normalized
        return trimmed + "/" + (api == .anthropicMessages ? "messages" : "chat/completions")
    }
    private var baseURLPlaceholder: String {
        if usesFullURL {
            return api == .anthropicMessages ? "https://api.anthropic.com/v1/messages" : "https://api.example.com/v1/chat/completions"
        }
        return api == .anthropicMessages ? "https://api.anthropic.com/v1" : "https://api.example.com/v1"
    }
    private var connectionExample: String {
        if usesFullURL {
            return api == .anthropicMessages
                ? L10n.text("例如 http://localhost:8080/v1/messages；将按原样请求，不再自动补全。")
                : L10n.text("例如 http://localhost:11434/v1/chat/completions；将按原样请求，不再自动补全。")
        }
        return api == .anthropicMessages
            ? L10n.text("例如 https://api.anthropic.com/v1；只写到 /v1，不要包含 /messages，应用会自动补全。")
            : L10n.text("例如 https://api.example.com/v1；只写到 /v1，不要包含 /chat/completions，应用会自动补全。")
    }
    private var providerEfforts: [CloudThinkingEffort] {
        guard api == .openAICompletions else { return [.off] }
        switch thinking {
        case .none: return [.off]
        case .reasoningEffort: return [.off, .low, .medium, .high, .xhigh, .max]
        case .thinkingType: return [.off, .enabled]
        case .enableThinking: return [.off, .low, .high]
        }
    }
    private var isInsecure: Bool { normalizedURL?.scheme?.lowercased() == "http" }
    private var savedProvider: CloudCustomProvider? { savedID.flatMap { settings.customProvider($0) } }
    private var nameError: String? {
        trimmedName.isEmpty ? nil : CloudCustomProviderValidation.nameError(trimmedName, excluding: savedID ?? existingID, in: settings.customProviders)
    }
    private var testConfigurationIsSaved: Bool {
        guard let id = savedID, let provider = settings.customProvider(id), let url = normalizedURL else { return false }
        return url.absoluteString == provider.baseURL && api == provider.api && trimmedModel == provider.modelID
            && key == (settings.customStoredKey(id) ?? "")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider().overlay(TalkTuckTheme.border)
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    basicCard
                    connectionCard
                    modelCard
                    if let notice {
                        Text(L10n.text(notice)).font(.system(size: 12)).foregroundStyle(noticeIsError ? TalkTuckTheme.warning : TalkTuckTheme.positive)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.horizontal, 4)
                            .accessibilityIdentifier("custom-provider-notice")
                    }
                    actionCard
                    privacyNote
                }
                .padding(.horizontal, 34).padding(.top, 22).padding(.bottom, 34)
                .frame(maxWidth: .infinity, alignment: .leading)
            }.background(TalkTuckTheme.window)
        }
        .background(TalkTuckTheme.window).tint(TalkTuckTheme.accent).focusEffectDisabled()
        .onAppear(perform: load)
        .onChange(of: baseURL) { _, _ in modelNotice = nil; modelNoticeFailed = false }
        .onChange(of: api) { _, _ in modelNotice = nil; modelNoticeFailed = false }
        .onChange(of: usesFullURL) { _, _ in modelNotice = nil; modelNoticeFailed = false }
        .alert(L10n.text("使用明文地址？"), isPresented: $confirmInsecure) {
            Button(L10n.text("取消"), role: .cancel) {}
            Button(L10n.text(pendingAction == .fetchModels ? "继续获取" : "继续保存")) {
                switch pendingAction {
                case .fetchModels: continueModelFetch()
                case .test: continueTest()
                case .use: performUse()
                case .save, .none: performSave()
                }
            }
        } message: {
            Text(L10n.text("明文地址会以未加密方式发送文字和 Key，仅用于你信任的服务。"))
        }
        .alert(L10n.text("允许向此提供商发送数据？"), isPresented: $confirmConsent) {
            Button(L10n.text("暂不"), role: .cancel) {}
            Button(L10n.text("同意并使用")) {
                guard let id = savedID else { return }
                settings.setCustomConsent(true, id: id)
                consentGranted = true
                if pendingAction == .use {
                    activateCustom(id)
                    notice = L10n.text("已切换"); noticeIsError = false
                } else if pendingAction == .test {
                    Task { @MainActor in await runTest() }
                }
            }
        } message: {
            Text(L10n.format("总结、问答和自动标题的文字可能发送给 {0}，按其账户计费。你可以随时停止发送。", trimmedName))
        }
        .alert(L10n.text("删除提供商"), isPresented: $confirmDelete) {
            Button(L10n.text("取消"), role: .cancel) {}
            Button(L10n.text("删除"), role: .destructive) {
                if let id = savedID, let provider = settings.customProvider(id) {
                    settings.deleteCustomProvider(provider.id)
                    notice = nil
                    onDeleted()
                }
            }
        } message: {
            Text(L10n.text("删除后，Key、同意状态和用量偏好将一并清理。"))
        }
    }

    // MARK: 顶部

    private var header: some View {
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
                Image(systemName: "server.rack")
                    .font(.system(size: 22, weight: .medium)).foregroundStyle(TalkTuckTheme.accent)
                    .frame(width: 54, height: 54)
                    .background(TalkTuckTheme.accent.opacity(0.08), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(TalkTuckTheme.border, lineWidth: 1))
                VStack(alignment: .leading, spacing: 4) {
                    Text(L10n.text(savedID == nil ? "新增提供商" : "编辑提供商")).font(.system(size: 22, weight: .semibold)).foregroundStyle(TalkTuckTheme.ink)
                    Label(L10n.text(savedID == nil ? "尚未保存" : (savedProvider.map { settings.isCustomConfigured($0) } == true ? "已在本机保存配置" : "尚未启用")),
                          systemImage: savedID != nil && savedProvider.map { settings.isCustomConfigured($0) } == true ? "checkmark.circle.fill" : "circle.dashed")
                        .font(.system(size: 12)).foregroundStyle(TalkTuckTheme.muted)
                }
                Spacer(minLength: 0)
            }
        }
        .padding(.horizontal, 34).padding(.top, 26).padding(.bottom, 18)
    }

    // MARK: 基本信息

    private var basicCard: some View {
        TalkTuckCard(spacing: 12) {
            Text(L10n.text("基本信息")).font(AppTypography.heading).foregroundStyle(TalkTuckTheme.ink)
            HStack(spacing: 12) {
                label(L10n.text("名称"))
                TextField("", text: $name, prompt: Text(L10n.text("例如 公司网关")).foregroundColor(TalkTuckTheme.muted))
                    .textFieldStyle(.plain).font(.system(size: 13)).foregroundStyle(TalkTuckTheme.ink)
                    .padding(.horizontal, 12).padding(.vertical, 9)
                    .background(TalkTuckTheme.quiet, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(TalkTuckTheme.border, lineWidth: 1))
                    .frame(maxWidth: 420)
                    .focused($focusedField, equals: "name")
                    .accessibilityLabel(L10n.text("名称"))
                    .accessibilityIdentifier("custom-provider-name")
            }
            HStack(spacing: 12) {
                label(L10n.text("协议"))
                TalkTuckChoicePicker(title: L10n.text("协议"),
                                     items: CustomAPI.allCases.map { ($0.title, $0) },
                                     selection: Binding(get: { api }, set: { next in
                                         api = next
                                         if next == .anthropicMessages {
                                             thinking = .none
                                             effort = .off
                                         } else if !providerEfforts.contains(effort) {
                                             effort = .off
                                         }
                                     }))
                    .frame(maxWidth: 420)
                    .accessibilityIdentifier("custom-provider-api")
            }
            if let nameError {
                hint(nameError, color: TalkTuckTheme.warning)
            }
        }
    }

    // MARK: 连接

    private var connectionCard: some View {
        TalkTuckCard(spacing: 12) {
            Text(L10n.text("连接")).font(AppTypography.heading).foregroundStyle(TalkTuckTheme.ink)
            VStack(alignment: .leading, spacing: 6) {
                label(L10n.text("接口地址"))
                TextField("", text: $baseURL, prompt: Text(baseURLPlaceholder).foregroundColor(TalkTuckTheme.muted))
                    .textFieldStyle(.plain).font(.system(size: 12, design: .monospaced)).foregroundStyle(TalkTuckTheme.ink)
                    .padding(.horizontal, 12).padding(.vertical, 9)
                    .background(TalkTuckTheme.quiet, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(isInsecure ? TalkTuckTheme.warning.opacity(0.6) : TalkTuckTheme.border, lineWidth: 1))
                    .frame(maxWidth: 560)
                    .focused($focusedField, equals: "baseURL")
                    .accessibilityLabel(L10n.text("接口地址"))
                    .accessibilityIdentifier("custom-provider-base-url")
            }
            Toggle(L10n.text("完整 URL"), isOn: $usesFullURL)
                .toggleStyle(.checkbox).font(.system(size: 13, weight: .medium)).foregroundStyle(TalkTuckTheme.ink)
                .accessibilityIdentifier("custom-provider-full-url")
            VStack(alignment: .leading, spacing: 6) {
                label(L10n.text("API Key（可选）"))
                HStack(spacing: 8) {
                    Group {
                        if showsKey {
                            TextField("", text: $key, prompt: Text(L10n.text("API Key（可选）")).foregroundColor(TalkTuckTheme.muted))
                        } else {
                            SecureField("", text: $key, prompt: Text(L10n.text("API Key（可选）")).foregroundColor(TalkTuckTheme.muted))
                        }
                    }
                    .textFieldStyle(.plain).font(.system(size: 13)).foregroundStyle(TalkTuckTheme.ink)
                    .padding(.horizontal, 12).padding(.vertical, 9)
                    .background(TalkTuckTheme.quiet, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(TalkTuckTheme.border, lineWidth: 1))
                    .focused($focusedField, equals: "key")
                    .accessibilityLabel(L10n.text("API Key（可选）"))
                    .accessibilityIdentifier("custom-provider-api-key")
                    Button { showsKey.toggle() } label: {
                        Image(systemName: showsKey ? "eye.slash" : "eye")
                            .font(.system(size: 13)).foregroundStyle(TalkTuckTheme.muted)
                            .frame(width: 30, height: 30).background(TalkTuckTheme.quiet, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    }
                    .buttonStyle(.plain).focusEffectDisabled()
                    .accessibilityLabel(L10n.text(showsKey ? "隐藏 API Key" : "显示 API Key"))
                    .accessibilityIdentifier("custom-provider-key-visibility")
                }
                .frame(maxWidth: 560, alignment: .leading)
            }
            if isInsecure {
                Label(L10n.text("明文"), systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 12, weight: .medium)).foregroundStyle(TalkTuckTheme.warning)
            }
            VStack(alignment: .leading, spacing: 4) {
                hint(connectionExample)
                if let requestPreview {
                    hint(L10n.format("实际请求：POST {0}", requestPreview))
                        .accessibilityIdentifier("custom-provider-request-preview")
                }
                hint(L10n.text("本地服务可留空；远程服务请填写。"))
            }
        }
    }

    // MARK: 模型

    private var modelCard: some View {
        TalkTuckCard(spacing: 12) {
            Text(L10n.text("模型")).font(AppTypography.heading).foregroundStyle(TalkTuckTheme.ink)
            HStack(spacing: 12) {
                label(L10n.text("模型 ID"))
                TextField("", text: $modelID, prompt: Text(L10n.text("输入模型 ID")).foregroundColor(TalkTuckTheme.muted))
                    .textFieldStyle(.plain).font(.system(size: 12, design: .monospaced)).foregroundStyle(TalkTuckTheme.ink)
                    .padding(.horizontal, 12).padding(.vertical, 9)
                    .background(TalkTuckTheme.quiet, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(TalkTuckTheme.border, lineWidth: 1))
                    .frame(maxWidth: 420)
                    .focused($focusedField, equals: "modelID")
                    .accessibilityLabel(L10n.text("模型 ID"))
                    .accessibilityIdentifier("custom-provider-model")
            }
            HStack(spacing: 10) {
                Button { start(.fetchModels) } label: {
                    HStack(spacing: 7) {
                        if fetchingModels {
                            ProgressView().controlSize(.small).tint(TalkTuckTheme.accent)
                        } else {
                            Image(systemName: "arrow.down.circle").font(.system(size: 13, weight: .semibold))
                        }
                        Text(L10n.text(fetchingModels ? "正在获取模型列表…" : "获取模型列表"))
                            .font(.system(size: 13, weight: .medium))
                    }
                    .foregroundStyle(TalkTuckTheme.accent)
                    .padding(.horizontal, 14).padding(.vertical, 9)
                    .background(TalkTuckTheme.accent.opacity(0.09), in: Capsule())
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain).focusEffectDisabled()
                .disabled(fetchingModels || testing)
                .accessibilityIdentifier("custom-provider-fetch-models")
            }
            if fetchedModels.count > 1 {
                HStack(spacing: 12) {
                    label(L10n.text("从列表选择"))
                    TalkTuckChoicePicker(title: L10n.text("从列表选择"),
                                         items: fetchedModels.map { ($0, $0) },
                                         selection: Binding(get: { trimmedModel }, set: { next in
                                             modelID = next
                                             modelNotice = nil
                                             modelNoticeFailed = false
                                         }))
                        .frame(maxWidth: 420)
                        .accessibilityIdentifier("custom-provider-fetched-model")
                }
            }
            VStack(alignment: .leading, spacing: 4) {
                if let modelNotice {
                    hint(modelNotice, color: modelNoticeFailed ? TalkTuckTheme.warning : TalkTuckTheme.muted)
                } else {
                    hint(L10n.text("填写 Base URL 和 API Key 后可获取模型列表，也可手动输入模型 ID。"))
                }
            }
            if api == .openAICompletions {
                Divider().overlay(TalkTuckTheme.border)
                HStack(spacing: 12) {
                    label(L10n.text("思考写法"))
                    TalkTuckChoicePicker(title: L10n.text("思考写法"),
                                         items: CustomThinkingStyle.allCases.map { ($0.title, $0) },
                                         selection: Binding(get: { thinking }, set: { next in
                                             thinking = next
                                             if !providerEfforts.contains(effort) { effort = .off }
                                         }))
                        .frame(maxWidth: 320)
                        .accessibilityIdentifier("custom-provider-thinking")
                }
                if providerEfforts.count > 1 {
                    HStack(spacing: 12) {
                        label(L10n.text("思考强度"))
                        TalkTuckChoicePicker(title: L10n.text("思考强度"),
                                             items: providerEfforts.map { ($0.title, $0) },
                                             selection: $effort)
                            .frame(maxWidth: 240)
                            .accessibilityIdentifier("custom-provider-effort")
                    }
                }
                hint(L10n.text("思考可能增加等待时间和费用。"))
            }
        }
    }

    // MARK: 操作

    private var actionCard: some View {
        TalkTuckCard(spacing: 12) {
            HStack(spacing: 10) {
                Button(L10n.text("保存")) { start(.save) }
                    .buttonStyle(TalkTuckPrimaryButtonStyle())
                    .disabled(testing || fetchingModels)
                    .accessibilityIdentifier("custom-provider-save")
                Button {
                    start(.test)
                } label: {
                    HStack(spacing: 6) {
                        if testing { ProgressView().controlSize(.small).tint(TalkTuckTheme.accent) }
                        Text(L10n.text(testing ? "正在测试…" : "测试连接"))
                    }
                    .font(.system(size: 13, weight: .semibold)).foregroundStyle(TalkTuckTheme.accent)
                    .padding(.horizontal, 14).padding(.vertical, 9)
                    .background(TalkTuckTheme.accent.opacity(0.09), in: Capsule())
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain).focusEffectDisabled()
                .disabled(testing || savedID == nil)
                .accessibilityIdentifier("custom-provider-test")
            }
            if let id = savedID, let provider = settings.customProvider(id) {
                if settings.isCustomActive(provider) {
                    Label(L10n.text("当前使用"), systemImage: "checkmark.circle.fill")
                        .font(.system(size: 13, weight: .medium)).foregroundStyle(TalkTuckTheme.positive)
                        .accessibilityIdentifier("custom-provider-active")
                } else {
                    Button {
                        start(.use)
                    } label: {
                        Label(L10n.text("设为当前提供商"), systemImage: "checkmark.circle")
                            .font(.system(size: 13, weight: .medium)).foregroundStyle(TalkTuckTheme.accent)
                            .padding(.horizontal, 12).padding(.vertical, 7)
                            .background(TalkTuckTheme.accent.opacity(0.08), in: Capsule())
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain).focusEffectDisabled()
                    .accessibilityIdentifier("custom-provider-use")
                }
                Divider().overlay(TalkTuckTheme.border)
                HStack(spacing: 12) {
                    Button(L10n.text("删除提供商")) { confirmDelete = true }
                        .buttonStyle(CloudCustomDangerButtonStyle())
                        .accessibilityIdentifier("custom-provider-delete")
                    hint(L10n.text("删除后，Key、同意状态和用量偏好将一并清理。"))
                }
            }
        }
    }

    private var privacyNote: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(L10n.text("隐私"), systemImage: "lock.shield")
                .font(.system(size: 13, weight: .semibold)).foregroundStyle(TalkTuckTheme.ink)
            Text(L10n.text("自定义提供商的可用性、价格和数据处理规则由服务方决定。明文地址会以未加密方式发送文字和 Key，仅用于你信任的服务。"))
                .fixedSize(horizontal: false, vertical: true)
        }
        .font(.system(size: 12)).foregroundStyle(TalkTuckTheme.muted)
        .padding(.horizontal, 4).padding(.top, 2)
    }

    private func label(_ text: String) -> some View {
        Text(text).font(.system(size: 13, weight: .medium)).foregroundStyle(TalkTuckTheme.ink)
            .frame(width: 96, alignment: .leading)
    }

    private func hint(_ text: String, color: Color = TalkTuckTheme.muted) -> some View {
        Text(text).font(.system(size: 12)).foregroundStyle(color)
            .fixedSize(horizontal: false, vertical: true)
    }

    // MARK: 行为

    private func load() {
        guard !loaded else { return }
        loaded = true
        KeyConfigAnalytics.recordKeyView("text", provider: "custom", keyMode: "custom")
        guard let existingID, let provider = settings.customProvider(existingID) else { return }
        providerID = provider.id
        createdAt = provider.createdAt
        savedID = provider.id
        name = provider.name
        api = provider.api
        baseURL = provider.baseURL
        usesFullURL = provider.usesFullURLResolved
        modelID = provider.modelID
        thinking = provider.thinking
        effort = settings.customEffort(for: provider)
        let stored = settings.customStoredKey(provider.id) ?? ""
        key = provider.acceptsCredential(stored) ? stored : ""
        consentGranted = settings.isCustomConsentGranted(provider.id)
    }

    private func start(_ action: EditorAction) {
        pendingAction = action
        if action == .fetchModels {
            modelNotice = nil
            modelNoticeFailed = false
            if let error = CloudCustomProviderValidation.endpointError(baseURL, usesFullURL: usesFullURL) {
                modelNotice = error; modelNoticeFailed = true; return
            }
            guard normalizedURL != nil else {
                modelNotice = L10n.text(usesFullURL ? "请输入有效的完整 URL" : "请输入有效的 Base URL")
                modelNoticeFailed = true; return
            }
            if normalizedURL?.scheme?.lowercased() == "http" { confirmInsecure = true; return }
            continueModelFetch()
            return
        }
        focusedField = nil
        if action == .save || action == .test {
            guard validate() else { return }
        }
        if action == .test {
            guard testConfigurationIsSaved else {
                notice = L10n.text("请先保存后再测试"); noticeIsError = true; return
            }
            if normalizedURL?.scheme?.lowercased() == "http" { confirmInsecure = true; return }
            continueTest()
            return
        }
        if action == .use {
            guard validate() else { return }
            if normalizedURL?.scheme?.lowercased() == "http" { confirmInsecure = true; return }
            performUse()
            return
        }
        if normalizedURL?.scheme?.lowercased() == "http" { confirmInsecure = true; return }
        performSave()
    }

    private func validate() -> Bool {
        notice = nil
        if let error = CloudCustomProviderValidation.nameError(trimmedName, excluding: savedID ?? existingID, in: settings.customProviders) {
            notice = error; noticeIsError = true; return false
        }
        if let error = CloudCustomProviderValidation.endpointError(baseURL, usesFullURL: usesFullURL) {
            notice = error; noticeIsError = true; return false
        }
        guard !trimmedModel.isEmpty, !trimmedModel.contains(where: \.isNewline) else {
            notice = L10n.text("请输入模型 ID"); noticeIsError = true; return false
        }
        guard normalizedURL != nil else {
            notice = L10n.text(usesFullURL ? "请输入有效的完整 URL" : "请输入有效的 Base URL")
            noticeIsError = true; return false
        }
        guard !key.contains(where: \.isNewline) else {
            notice = L10n.text("保存失败"); noticeIsError = true; return false
        }
        return true
    }

    private func performSave() {
        guard let id = persist() else { return }
        savedID = id
        // 与 iPhone 一致：保存后留在编辑页，便于继续测试或设为当前提供商。
    }

    private func performUse() {
        guard let id = persist() else { return }
        guard consentGranted else { confirmConsent = true; return }
        activateCustom(id)
        notice = L10n.text("已切换"); noticeIsError = false
    }

    /// 同时只能启用一个文本模型：启用自定义提供商前先停用本地模型。
    private func activateCustom(_ id: UUID) {
        if localModels.activeID != nil { localModels.disable() }
        settings.setCustomTextEnabled(id)
    }

    @discardableResult
    private func persist() -> UUID? {
        guard validate(), let url = normalizedURL else { return nil }
        let id = savedID ?? existingID ?? providerID
        let saved = settings.customProvider(id)
        let storedBase = usesFullURL ? url.absoluteString : CloudCustomProviderValidation.strippingEndpointSuffix(from: url, api: api).absoluteString
        let provider = CloudCustomProvider(id: id, name: trimmedName, api: api, baseURL: storedBase,
                                           usesFullURL: usesFullURL ? true : nil, modelID: trimmedModel,
                                           thinking: api == .openAICompletions ? thinking : .none,
                                           createdAt: saved?.createdAt ?? createdAt, updatedAt: Date())
        if let error = settings.saveCustomProvider(provider) {
            notice = error; noticeIsError = true
            KeyConfigAnalytics.recordKeyConfig(kind: "text", provider: "custom", keyMode: "custom", action: "save", success: false, reason: "invalid_format")
            return nil
        }
        let trimmedKey = key.trimmingCharacters(in: .whitespacesAndNewlines)
        let keySaved: Bool
        if trimmedKey.isEmpty {
            keySaved = CloudKeyStore.delete(.text(CloudCustomProviderStore.keyID(id)))
        } else {
            keySaved = CloudKeyStore.save(.text(CloudCustomProviderStore.keyID(id)), trimmedKey)
        }
        guard keySaved else {
            notice = L10n.text("保存失败"); noticeIsError = true
            KeyConfigAnalytics.recordKeyConfig(kind: "text", provider: "custom", keyMode: "custom", action: "save", success: false, reason: "storage_failed")
            return nil
        }
        settings.setCustomEffort(effort, for: provider)
        savedID = id
        if baseURL != storedBase { baseURL = storedBase }
        notice = L10n.text("已保存"); noticeIsError = false
        KeyConfigAnalytics.recordKeyConfig(kind: "text", provider: "custom", keyMode: "custom", action: "save", success: true)
        return id
    }

    private func continueModelFetch() {
        guard !fetchingModels, let url = normalizedURL else { return }
        let apiSnapshot = api
        let fullSnapshot = usesFullURL
        let credential = key.trimmingCharacters(in: .whitespacesAndNewlines)
        fetchingModels = true
        modelNotice = nil
        modelNoticeFailed = false
        Task { @MainActor in
            defer { fetchingModels = false }
            do {
                let models = try await CloudCustomModelCatalog.fetch(baseURL: url, api: apiSnapshot, key: credential, usesFullURL: fullSnapshot)
                fetchedModels = models
                if models.count == 1 {
                    modelID = models[0]
                    modelNotice = L10n.text("已获取并填入模型"); modelNoticeFailed = false
                } else {
                    modelNotice = L10n.format("已获取 {0} 个模型，请选择", String(models.count)); modelNoticeFailed = false
                }
            } catch is CancellationError {
            } catch let error as CloudCustomModelCatalogError {
                modelNotice = error.message; modelNoticeFailed = true
            } catch {
                modelNotice = CloudCustomModelCatalogError.network.message; modelNoticeFailed = true
            }
        }
    }

    private func continueTest() {
        guard testConfigurationIsSaved else { notice = L10n.text("请先保存后再测试"); noticeIsError = true; return }
        guard consentGranted else { confirmConsent = true; return }
        Task { @MainActor in await runTest() }
    }

    private func runTest() async {
        guard testConfigurationIsSaved, let id = savedID, let provider = settings.customProvider(id) else {
            notice = L10n.text("请先保存后再测试"); noticeIsError = true; return
        }
        guard settings.isCustomConsentGranted(id) else { confirmConsent = true; return }
        testing = true
        defer { testing = false }
        do {
            try await CloudCustomTextClient.testConnection(provider: provider, key: settings.customStoredKey(id) ?? "", effort: settings.customEffort(for: provider))
            notice = L10n.text("连接成功"); noticeIsError = false
            KeyConfigAnalytics.recordKeyConfig(kind: "text", provider: "custom", keyMode: "custom", action: "test", success: true)
        } catch is CancellationError {
        } catch let error as CloudTextError {
            notice = error.message; noticeIsError = true
            KeyConfigAnalytics.recordKeyConfig(kind: "text", provider: "custom", keyMode: "custom", action: "test", success: false, reason: KeyConfigAnalytics.failureReason(error))
        } catch {
            notice = L10n.text("网络或服务暂不可用，请稍后重试。"); noticeIsError = true
            KeyConfigAnalytics.recordKeyConfig(kind: "text", provider: "custom", keyMode: "custom", action: "test", success: false, reason: KeyConfigAnalytics.failureReason(error))
        }
    }
}

private struct CloudCustomDangerButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.system(size: 13, weight: .semibold))
            .padding(.horizontal, 14).padding(.vertical, 9)
            .foregroundStyle(TalkTuckTheme.recording.opacity(enabled ? 0.9 : 0.45))
            .background(TalkTuckTheme.dangerSoft.opacity(configuration.isPressed ? 1 : 0.75), in: Capsule())
            .contentShape(Capsule())
    }
}
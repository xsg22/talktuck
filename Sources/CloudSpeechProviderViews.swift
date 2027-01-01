import SwiftUI
import AppKit

// MARK: - 语音模型云端列表行（对应 iPhone CloudASRSettingsView 的 providerRow）

/// 语音模型「云端 API / 云端订阅」里的服务商卡片：品牌 Logo + 名称 + 计费/节点说明 + iPhone 同款状态。
struct CloudSpeechListRow: View {
    @ObservedObject private var appLanguage = AppLanguage.shared
    @ObservedObject var settings: CloudModelSettings
    let provider: CloudSpeechProvider
    let onOpen: () -> Void

    private var configured: Bool { settings.isSpeechConfigured(provider) }
    private var enabled: Bool { settings.isSpeechEnabled(provider) }
    private var region: CloudASRRegion? { settings.speechRegion(for: provider) }
    private var detail: String? { provider.settingsDetail(region: region) }
    private var statusText: String {
        if !configured { return L10n.text("未配置") }
        return L10n.text(enabled ? "已启用" : "已配置 · 未启用")
    }

    var body: some View {
        TalkTuckCard(spacing: 0) {
            HStack(spacing: 14) {
                ProviderLogoView(speech: provider, size: 26)
                    .frame(width: 36, height: 36)
                VStack(alignment: .leading, spacing: 4) {
                    Text(provider.title).font(AppTypography.body.weight(.medium)).foregroundStyle(TalkTuckTheme.ink)
                    if let detail {
                        Text(detail).font(.system(size: 12)).foregroundStyle(TalkTuckTheme.muted)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 12)
                badge
                Image(systemName: "chevron.right").font(.system(size: 11, weight: .semibold)).foregroundStyle(TalkTuckTheme.muted)
            }
            .padding(.horizontal, 18).padding(.vertical, 14)
            .contentShape(Rectangle())
            .onTapGesture(perform: onOpen)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isButton)
            .accessibilityLabel(L10n.format("{0}，{1}", provider.title, detail.map { L10n.format("{0}，{1}", statusText, $0) } ?? statusText))
        }
    }

    private var badge: some View {
        let isActive = configured && enabled
        let color: Color = isActive ? TalkTuckTheme.onActiveBadge : TalkTuckTheme.muted
        let background: Color = isActive ? TalkTuckTheme.activeBadge : TalkTuckTheme.muted.opacity(0.1)
        return Text(statusText).font(.system(size: 11, weight: isActive ? .bold : .semibold)).foregroundStyle(color)
            .padding(.horizontal, 8).padding(.vertical, 4)
            .background(background, in: Capsule())
    }
}

// MARK: - 语音模型服务商配置详情（对应 iPhone CloudASRProviderSettingsView）

struct CloudSpeechProviderDetailView: View {
    @ObservedObject private var appLanguage = AppLanguage.shared
    @ObservedObject var settings: CloudModelSettings
    let provider: CloudSpeechProvider
    let backTitle: String
    let onBack: () -> Void

    @State private var loaded = false
    @State private var values: [String: String] = [:]
    @State private var region: CloudASRRegion = .china
    @State private var savedRegion: CloudASRRegion = .china
    @State private var drafts: [CloudASRRegion: String] = [:]
    @State private var hasSaved = false
    @State private var useProvider = false
    @State private var customModel = false
    @State private var modelDraft = ""
    @State private var concurrency = 2
    @State private var notice: String?
    @State private var testing = false
    @State private var probeResult: String?
    @State private var probeSucceeded = false
    @State private var probeTask: Task<Void, Never>?
    @State private var activeAlert: SpeechAlert?
    @FocusState private var focusedField: String?

    private enum SpeechAlert: String, Identifiable {
        case enable, delete
        var id: String { rawValue }
    }

    private var replacingRegion: Bool { hasSaved && region != savedRegion }
    private var showsSavedState: Bool { hasSaved && !replacingRegion }
    private var selectedModelID: String {
        let trimmed = modelDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        return customModel ? trimmed : provider.windowedModel
    }
    private var fieldsFilled: Bool {
        provider.fields.allSatisfy { !(values[$0] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }
    private var alertTitle: String {
        switch activeAlert {
        case .enable: return L10n.text("启用此语音识别服务？")
        case .delete: return L10n.text("删除已保存的凭据？")
        case .none: return ""
        }
    }
    private var alertMessage: String? {
        switch activeAlert {
        case .enable: return L10n.text("启用后，录音可能按设置发送给该服务商并产生费用。")
        case .delete: return L10n.text("删除后，Key、节点和模型设置将一并清理。")
        case .none: return nil
        }
    }
    private var alertPresented: Binding<Bool> {
        Binding(get: { activeAlert != nil }, set: { if !$0 { activeAlert = nil } })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider().overlay(TalkTuckTheme.border)
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if provider.isWindowed || provider == .bailian {
                        modelCard
                    } else if provider == .deepgram {
                        deepgramIntro
                    }
                    keyCard
                    privacyBlock
                }
                .padding(.horizontal, 34).padding(.top, 22).padding(.bottom, 34)
                .frame(maxWidth: .infinity, alignment: .leading)
            }.background(TalkTuckTheme.window)
        }
        .background(TalkTuckTheme.window).tint(TalkTuckTheme.accent).focusEffectDisabled()
        .onAppear(perform: load)
        .onDisappear { resetProbe() }
        .onChange(of: values) { _, _ in resetProbe() }
        .onChange(of: modelDraft) { _, _ in resetProbe() }
        .alert(alertTitle, isPresented: alertPresented) {
            switch activeAlert {
            case .enable:
                Button(L10n.text("取消"), role: .cancel) {}
                Button(L10n.text("启用")) {
                    settings.setSpeechEnabled(provider)
                    useProvider = true
                    notice = nil
                }
            case .delete:
                Button(L10n.text("取消"), role: .cancel) {}
                Button(L10n.text("删除"), role: .destructive) { deleteCredentials() }
            case .none:
                Button(L10n.text("取消"), role: .cancel) {}
            }
        } message: {
            if let alertMessage { Text(alertMessage) }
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
                ProviderLogoView(speech: provider, size: 34)
                    .frame(width: 54, height: 54)
                    .background(TalkTuckTheme.quiet, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(TalkTuckTheme.border, lineWidth: 1))
                VStack(alignment: .leading, spacing: 4) {
                    Text(provider.title).font(.system(size: 22, weight: .semibold)).foregroundStyle(TalkTuckTheme.ink)
                    Label(L10n.text(showsSavedState ? "已在本机保存 Key" : "尚未配置 Key"),
                          systemImage: showsSavedState ? "checkmark.circle.fill" : "circle.dashed")
                        .font(.system(size: 12)).foregroundStyle(TalkTuckTheme.muted)
                }
                Spacer(minLength: 0)
            }
        }
        .padding(.horizontal, 34).padding(.top, 26).padding(.bottom, 18)
    }

    // MARK: 模型 / 节点（windowed 套餐与百炼 API）

    private var modelCard: some View {
        TalkTuckCard(spacing: 12) {
            if !provider.regions.isEmpty {
                HStack(spacing: 12) {
                    fieldLabel(L10n.text("服务节点"))
                    TalkTuckChoicePicker(title: L10n.text("服务节点"),
                                         items: provider.regions.map { ($0.title, $0) },
                                         selection: Binding(get: { region }, set: { switchRegion($0) }))
                        .frame(maxWidth: 320)
                        .accessibilityIdentifier("speech-region")
                }
                if replacingRegion {
                    Text(L10n.text("保存将替换原节点和 Key。请重新启用后再使用。"))
                        .font(.system(size: 12)).foregroundStyle(TalkTuckTheme.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Divider().overlay(TalkTuckTheme.border)
            }
            if provider.isWindowed {
                HStack(spacing: 12) {
                    fieldLabel(L10n.text("模型"))
                    TalkTuckChoicePicker(title: L10n.text("模型"),
                                         items: [(provider.windowedModel, false), (L10n.text("自定义模型"), true)],
                                         selection: Binding(get: { customModel }, set: { chooseModelMode($0) }))
                        .frame(maxWidth: 320)
                        .accessibilityIdentifier("speech-model-mode")
                }
                if customModel {
                    TextField(L10n.text("输入模型 ID"), text: $modelDraft)
                        .textFieldStyle(.plain).font(.system(size: 12, design: .monospaced)).foregroundStyle(TalkTuckTheme.ink)
                        .padding(.horizontal, 12).padding(.vertical, 9)
                        .background(TalkTuckTheme.quiet, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(TalkTuckTheme.border, lineWidth: 1))
                        .frame(maxWidth: 420)
                        .focused($focusedField, equals: "model")
                        .accessibilityLabel(L10n.text("自定义模型 ID"))
                        .accessibilityIdentifier("speech-custom-model")
                }
                Text(L10n.text(customModel ? "填写套餐支持的语音识别模型 ID。保存后用于新的转写任务。" : provider.modelDetails))
                    .font(.system(size: 12)).foregroundStyle(TalkTuckTheme.muted)
                    .fixedSize(horizontal: false, vertical: true)
                Divider().overlay(TalkTuckTheme.border)
                HStack(spacing: 12) {
                    fieldLabel(L10n.text("并行数量"))
                    TalkTuckChoicePicker(title: L10n.text("并行数量"),
                                         items: (1...5).map { ("\($0)", $0) },
                                         selection: Binding(get: { concurrency }, set: { next in
                                             concurrency = next
                                             settings.setSpeechConcurrency(next, for: provider)
                                         }))
                        .frame(maxWidth: 160)
                        .accessibilityIdentifier("speech-concurrency")
                }
                Text(L10n.text("同时转写的音频段数。下次开始或继续转写时生效。"))
                    .font(.system(size: 12)).foregroundStyle(TalkTuckTheme.muted)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    fieldLabel(L10n.text("模型"))
                    Spacer(minLength: 8)
                    Text(verbatim: CloudSpeechProvider.bailianModel)
                        .font(.system(size: 12, design: .monospaced)).foregroundStyle(TalkTuckTheme.ink)
                        .multilineTextAlignment(.trailing)
                        .accessibilityIdentifier("speech-default-model")
                }
                Text(L10n.text("使用百炼文件转写，单次支持 12 小时以内、1 GB 以内，临时保存音频 48 小时。单声道录音可区分说话人；录音超过 2 小时，识别失败或超时的风险会增加。"))
                    .font(.system(size: 12)).foregroundStyle(TalkTuckTheme.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var deepgramIntro: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(L10n.text("Nova-3 · 文件转写与说话人区分"))
                .font(.system(size: 15, weight: .semibold)).foregroundStyle(TalkTuckTheme.ink)
            Text(L10n.text("Deepgram 为符合条件的新用户提供 200 美元试用额度。具体以官网为准。"))
                .font(.system(size: 13)).foregroundStyle(TalkTuckTheme.ink)
            Text(L10n.text("录音直接发送给 Deepgram，单个文件最大 2 GB。默认标注时间并区分说话人，区分说话人会额外计费。请求中断后不会自动重发。"))
                .font(.system(size: 12)).foregroundStyle(TalkTuckTheme.muted)
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(.horizontal, 4)
        .padding(.top, 2)
    }

    // MARK: API Key / 凭据

    private var keyCard: some View {
        TalkTuckCard(spacing: 12) {
            if provider == .tencent {
                Text(L10n.text("API 凭据")).font(AppTypography.heading).foregroundStyle(TalkTuckTheme.ink)
                credentialField("AppID", secure: true)
                credentialField("SecretID", secure: true)
                credentialField("SecretKey", secure: true)
                hint(provider.credentialHint(region: region))
                Divider().overlay(TalkTuckTheme.border)
                credentialField("COS Bucket", secure: false)
                credentialField("COS Region", secure: false)
                hint(L10n.text("请填写已有的私有 COS 存储桶及地域；语音识别和 COS 须分别授权。识别与存储可能产生费用。"))
            } else {
                Text("API Key").font(AppTypography.heading).foregroundStyle(TalkTuckTheme.ink)
                SecureField(L10n.text("输入 API Key"), text: Binding(
                    get: { values["API Key"] ?? "" },
                    set: { values["API Key"] = $0 }
                ))
                .textFieldStyle(.plain).font(.system(size: 13)).foregroundStyle(TalkTuckTheme.ink)
                .padding(.horizontal, 12).padding(.vertical, 9)
                .background(TalkTuckTheme.quiet, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(TalkTuckTheme.border, lineWidth: 1))
                .frame(maxWidth: 560)
                .focused($focusedField, equals: "API Key")
                .accessibilityLabel(L10n.text("API Key"))
                .accessibilityIdentifier("speech-key-field")
                hint(provider.credentialHint(region: region))
            }
            HStack(spacing: 10) {
                Button(L10n.text("保存")) { save() }
                    .buttonStyle(TalkTuckPrimaryButtonStyle())
                    .disabled(!fieldsFilled || testing)
                    .accessibilityIdentifier("speech-save-key")
                Button {
                    focusedField = nil
                    runTest()
                } label: {
                    HStack(spacing: 6) {
                        if testing { ProgressView().controlSize(.small) }
                        Text(L10n.text(testing ? "正在测试…" : "测试"))
                    }
                    .frame(minWidth: 58)
                }
                .buttonStyle(CloudSpeechTestButtonStyle())
                .disabled(testing)
                .accessibilityLabel(L10n.text(testing ? "正在测试语音识别…" : "测试语音识别"))
                .accessibilityHint(provider.testHelp)
                .accessibilityIdentifier("speech-connection-test")
                if showsSavedState {
                    Button(L10n.text("删除")) { activeAlert = .delete }
                        .buttonStyle(CloudSpeechDangerButtonStyle())
                        .accessibilityIdentifier("speech-delete-key")
                }
            }
            if let notice {
                Text(L10n.text(notice))
                    .font(.system(size: 12)).foregroundStyle(TalkTuckTheme.muted)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("speech-key-notice")
            }
            if let probeResult {
                HStack(alignment: .top, spacing: 7) {
                    Image(systemName: probeSucceeded ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(probeSucceeded ? TalkTuckTheme.positive : TalkTuckTheme.recording)
                    Text(probeResult)
                        .font(.system(size: 12, weight: probeSucceeded ? .medium : .regular))
                        .foregroundStyle(probeSucceeded ? TalkTuckTheme.positive : TalkTuckTheme.recording)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityIdentifier("speech-test-result")
            }
            if showsSavedState {
                Toggle(L10n.text("使用此语音识别 Key"), isOn: Binding(get: { useProvider }, set: { next in
                    if next { activeAlert = .enable }
                    else {
                        settings.setSpeechEnabled(nil)
                        useProvider = false
                        notice = nil
                    }
                }))
                .toggleStyle(.switch)
                .tint(TalkTuckTheme.positive)
                .font(.system(size: 13, weight: .medium)).foregroundStyle(TalkTuckTheme.ink)
                .accessibilityIdentifier("speech-provider-enabled")
                hint(provider.disableHelp)
            }
            Divider().overlay(TalkTuckTheme.border)
            Button {
                NSWorkspace.shared.open(provider.keyURL(for: region))
            } label: {
                HStack(spacing: 8) {
                    Text(L10n.text("去官网获取 Key")).foregroundStyle(TalkTuckTheme.ink)
                    Spacer(minLength: 8)
                    Image(systemName: "chevron.right").font(.system(size: 11, weight: .semibold)).foregroundStyle(TalkTuckTheme.muted)
                }
                .font(.system(size: 13))
                .frame(maxWidth: .infinity, minHeight: 32, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain).focusEffectDisabled()
            .accessibilityIdentifier("speech-official-key-link")
        }
    }

    private func credentialField(_ field: String, secure: Bool) -> some View {
        let binding = Binding(get: { values[field] ?? "" }, set: { values[field] = $0 })
        return VStack(alignment: .leading, spacing: 6) {
            Text(L10n.text(field)).font(.system(size: 12, weight: .medium)).foregroundStyle(TalkTuckTheme.ink)
            Group {
                if secure {
                    SecureField(L10n.format("输入 {0}", L10n.text(field)), text: binding)
                } else {
                    TextField(L10n.format("输入 {0}", L10n.text(field)), text: binding)
                }
            }
            .textFieldStyle(.plain).font(.system(size: 13)).foregroundStyle(TalkTuckTheme.ink)
            .padding(.horizontal, 12).padding(.vertical, 9)
            .background(TalkTuckTheme.quiet, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(TalkTuckTheme.border, lineWidth: 1))
            .frame(maxWidth: 560)
            .focused($focusedField, equals: field)
            .accessibilityLabel(L10n.text(field))
            .accessibilityIdentifier("speech-key-field-" + field.replacingOccurrences(of: " ", with: "-").lowercased())
        }
    }

    private var privacyBlock: some View {
        VStack(alignment: .leading, spacing: 9) {
            Label(L10n.text("隐私"), systemImage: "lock.shield")
                .font(.system(size: 13, weight: .semibold)).foregroundStyle(TalkTuckTheme.ink)
            Text(provider.privacyNote)
                .fixedSize(horizontal: false, vertical: true)
        }
        .font(.system(size: 12)).foregroundStyle(TalkTuckTheme.muted)
        .padding(.horizontal, 4)
        .padding(.top, 2)
        .accessibilityIdentifier("speech-test-privacy")
    }

    private func fieldLabel(_ text: String) -> some View {
        Text(text).font(.system(size: 13, weight: .medium)).foregroundStyle(TalkTuckTheme.ink)
            .frame(width: 72, alignment: .leading)
    }

    private func hint(_ text: String) -> some View {
        Text(text).font(.system(size: 12)).foregroundStyle(TalkTuckTheme.muted)
            .fixedSize(horizontal: false, vertical: true)
    }

    // MARK: 行为

    private func load() {
        guard !loaded else { return }
        loaded = true
        KeyConfigAnalytics.recordKeyView("speech", provider: provider.rawValue, keyMode: provider.analyticsKeyMode)
        var stored = settings.storedSpeechValues(provider)
        let node = provider.region(in: stored)
        // 未知节点按 iPhone 规则要求重新填写凭据。
        if node == nil { stored = [:] }
        values = stored
        region = node ?? .china
        savedRegion = region
        drafts = [:]
        let configured = settings.isSpeechConfigured(provider)
        hasSaved = configured
        useProvider = configured && settings.isSpeechEnabled(provider)
        if provider.isWindowed {
            let selected = provider.selectedModel(in: stored)
            customModel = selected != provider.windowedModel
            modelDraft = customModel ? selected : ""
        }
        concurrency = settings.speechConcurrency(for: provider)
    }

    private func resetProbe() {
        probeTask?.cancel()
        probeTask = nil
        testing = false
        probeResult = nil
        probeSucceeded = false
    }

    private func runTest() {
        guard !testing else { return }
        resetProbe()
        testing = true
        let target = provider
        let targetRegion = region
        let model = selectedModelID
        var cleaned: [String: String] = [:]
        for field in target.fields {
            cleaned[field] = (values[field] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let label: String
        switch target {
        case .bailian: label = CloudSpeechProvider.bailianModel
        case .deepgram: label = CloudSpeechProvider.deepgramModel
        case .tencent: label = "16k_zh_en_2.0"
        default: label = model
        }
        probeTask = Task { @MainActor in
            do {
                _ = try await CloudSpeechProbe.run(provider: target, values: cleaned, region: targetRegion, model: model)
                guard !Task.isCancelled else { return }
                probeSucceeded = true
                probeResult = L10n.format("{0} 已成功识别测试语音。", label)
                KeyConfigAnalytics.recordKeyConfig(kind: "speech", provider: provider.rawValue, keyMode: provider.analyticsKeyMode, action: "test", success: true)
            } catch {
                if Task.isCancelled || error is CancellationError { return }
                probeSucceeded = false
                probeResult = CloudSpeechProbe.message(for: error, provider: target)
                KeyConfigAnalytics.recordKeyConfig(kind: "speech", provider: provider.rawValue, keyMode: provider.analyticsKeyMode, action: "test", success: false, reason: KeyConfigAnalytics.failureReason(error))
            }
            testing = false
            probeTask = nil
        }
    }

    private func switchRegion(_ next: CloudASRRegion) {
        guard region != next else { return }
        resetProbe()
        notice = nil
        focusedField = nil
        // 与 iPhone 一致：切换节点时不会把某个节点的 Key 预填到另一个节点。
        drafts[region] = values["API Key"]
        values["API Key"] = drafts[next]
        region = next
    }

    private func chooseModelMode(_ custom: Bool) {
        guard customModel != custom else { return }
        resetProbe()
        customModel = custom
        notice = nil
        if custom {
            DispatchQueue.main.async { focusedField = "model" }
        }
    }

    private func save() {
        focusedField = nil
        resetProbe()
        var cleaned: [String: String] = [:]
        for field in provider.fields {
            let value = (values[field] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !value.isEmpty else {
                notice = L10n.text("请填写全部凭据")
                KeyConfigAnalytics.recordKeyConfig(kind: "speech", provider: provider.rawValue, keyMode: provider.analyticsKeyMode, action: "save", success: false, reason: "empty")
                return
            }
            cleaned[field] = value
        }
        if !provider.regions.isEmpty {
            guard provider.regions.contains(region) else {
                KeyConfigAnalytics.recordKeyConfig(kind: "speech", provider: provider.rawValue, keyMode: provider.analyticsKeyMode, action: "save", success: false, reason: "invalid_format")
                return
            }
            cleaned[CloudASRRegion.field] = region.rawValue
        }
        let model = selectedModelID
        if let error = provider.saveValidationError(cleaned, region: region, model: model) {
            notice = error
            KeyConfigAnalytics.recordKeyConfig(kind: "speech", provider: provider.rawValue, keyMode: provider.analyticsKeyMode, action: "save", success: false, reason: "invalid_format")
            return
        }
        if provider.isWindowed, model != provider.windowedModel {
            cleaned[CloudSpeechProvider.modelField] = model
        }
        let wasSaved = hasSaved
        let saved = settings.saveSpeechCredentials(cleaned, for: provider)
        guard saved else {
            notice = L10n.text("保存失败，请重试")
            KeyConfigAnalytics.recordKeyConfig(kind: "speech", provider: provider.rawValue, keyMode: provider.analyticsKeyMode, action: "save", success: false, reason: "storage_failed")
            return
        }
        notice = L10n.text("已保存")
        KeyConfigAnalytics.recordKeyConfig(kind: "speech", provider: provider.rawValue, keyMode: provider.analyticsKeyMode, action: "save", success: true)
        // 与 iPhone 一致：首次保存或更换节点后需要重新确认启用。
        if !wasSaved || replacingRegion {
            if settings.isSpeechEnabled(provider) { settings.setSpeechEnabled(nil) }
            useProvider = false
        }
        savedRegion = region
        drafts = [:]
        values = cleaned
        if customModel, model == provider.windowedModel {
            customModel = false
            modelDraft = ""
        }
        hasSaved = true
    }

    private func deleteCredentials() {
        resetProbe()
        notice = nil
        if settings.removeSpeechCredentials(provider) {
            values = [:]
            drafts = [:]
            region = .china
            savedRegion = .china
            hasSaved = false
            useProvider = false
            customModel = false
            modelDraft = ""
            notice = L10n.text("已删除")
            KeyConfigAnalytics.recordKeyConfig(kind: "speech", provider: provider.rawValue, keyMode: provider.analyticsKeyMode, action: "delete", success: true)
        } else {
            notice = L10n.text("删除失败，请重试")
            KeyConfigAnalytics.recordKeyConfig(kind: "speech", provider: provider.rawValue, keyMode: provider.analyticsKeyMode, action: "delete", success: false, reason: "storage_failed")
        }
    }
}

private struct CloudSpeechTestButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.system(size: 13, weight: .semibold))
            .padding(.horizontal, 14).padding(.vertical, 9)
            .foregroundStyle(TalkTuckTheme.accent.opacity(enabled ? 1 : 0.5))
            .background(TalkTuckTheme.accent.opacity(configuration.isPressed ? 0.16 : 0.08), in: Capsule())
            .overlay(Capsule().stroke(TalkTuckTheme.accent.opacity(0.22), lineWidth: 1))
            .contentShape(Capsule())
    }
}

private struct CloudSpeechDangerButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.system(size: 13, weight: .semibold))
            .padding(.horizontal, 14).padding(.vertical, 9)
            .foregroundStyle(TalkTuckTheme.recording.opacity(enabled ? 0.9 : 0.45))
            .background(TalkTuckTheme.dangerSoft.opacity(configuration.isPressed ? 1 : 0.75), in: Capsule())
            .contentShape(Capsule())
    }
}
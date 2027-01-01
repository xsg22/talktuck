import AppKit
import SwiftUI

private struct AccountCardHeader: View {
    let title: String
    let status: String
    let connected: Bool
    var notion = false
    var symbol = "doc.text"
    var body: some View {
        HStack(spacing: 16) {
            Group {
                if notion { Text("N").font(.system(size: 25, weight: .medium)) }
                else { Image(systemName: symbol).font(.system(size: 23)) }
            }.foregroundStyle(TalkTuckTheme.accent).frame(width: 48, height: 48)
                .background(TalkTuckTheme.accent.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
            VStack(alignment: .leading, spacing: 8) {
                Text(L10n.text(title)).font(AppTypography.heading)
                Text(status).font(AppTypography.secondary).foregroundStyle(connected ? TalkTuckTheme.positive : TalkTuckTheme.muted)
            }
        }
    }
}

struct AccountConnectionPanel: View {
    @ObservedObject private var appLanguage = AppLanguage.shared
    @ObservedObject var state: AppState
    var compact = false
    var body: some View {
        Group {
            if compact { compactCard }
            else { switch state.connectorExportSection {
            case .dingtalkDocs: DingTalkConnectionCard(account: state.dingTalkAccount, compact: compact)
            case .notion: NotionConnectionCard(account: state.notionAccount, compact: compact)
            case .feishuDocs: FeishuConnectionCard(account: state.feishuAccount, compact: compact)
            case .feishuMinutes: FeishuMinutesConnectionCard(account: state.feishuAccount)
            case .wecomDocs: WeComConnectionCard(account: state.weComAccount)
            } }
        }
    }
    private var compactCard: some View {
        TalkTuckCard(quiet: true) {
            HStack {
                Text(L10n.text(state.syncDestination.rawValue) + " · " + identity).font(.system(size: 14, weight: .semibold))
                Spacer()
                Label(L10n.text(connected ? "已连接" : "尚未连接"), systemImage: connected ? "checkmark" : "link")
                    .font(AppTypography.secondary).foregroundStyle(connected ? TalkTuckTheme.positive : TalkTuckTheme.muted)
            }.padding(.vertical, 18)
            Text(L10n.text("发送：录音名称、时间、时长和转录正文。原始音频不会发送。"))
                .font(AppTypography.secondary).foregroundStyle(TalkTuckTheme.muted).fixedSize(horizontal: false, vertical: true)
                .padding(.bottom, 10)
        }
    }
    private var connected: Bool {
        switch state.syncDestination { case .dingtalk: return state.dingTalkAccount.connected; case .feishu: return state.feishuAccount.connected; case .wecom: return state.weComAccount.connected; case .notion: return state.notionAccount.connected }
    }
    private var identity: String {
        let value: String
        switch state.syncDestination { case .dingtalk: value = state.dingTalkAccount.accountDisplay; case .feishu: value = state.feishuAccount.accountDisplay; case .wecom: value = state.weComAccount.accountDisplay; case .notion: value = state.notionAccount.accountDisplay }
        return value.isEmpty ? "我的文档" : value
    }
}

struct DingTalkConnectionCard: View {
    @ObservedObject private var appLanguage = AppLanguage.shared
    @ObservedObject var account: DingTalkAccountConnection
    let compact: Bool
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            AccountCardHeader(title: "钉钉文档", status: L10n.text(account.status) + (account.connected && !account.accountDisplay.isEmpty ? " · " + account.accountDisplay : ""), connected: account.connected)
            if !compact {
                Text(L10n.text("通过官方授权页面连接个人工作区。同步前会显示发送范围，原始音频保留在本机。"))
                    .font(AppTypography.secondary).lineSpacing(6).foregroundStyle(TalkTuckTheme.muted).fixedSize(horizontal: false, vertical: true)
                Toggle(L10n.text("同步后向钉钉“我”发送完成提醒"), isOn: $account.notifySelf).disabled(account.busy)
                if account.identities.count > 1 {
                    Picker(L10n.text("保存账号"), selection: Binding(get: { account.selectedProfile }, set: { account.selectAccount($0) })) {
                        ForEach(account.identities) { identity in Text(identity.display).tag(identity.profile) }
                    }
                }
                HStack {
                    if account.busy { ProgressView().controlSize(.small) }
                    Button(L10n.text(account.connected ? "检查连接" : "连接钉钉账号")) { Task { await account.connect() } }
                        .buttonStyle(TalkTuckPrimaryButtonStyle()).disabled(account.busy)
                    if account.connected { Button(L10n.text("解除关联")) { account.disconnect() }.disabled(account.busy) }
                }
            }
        }.padding(.vertical, 12).padding(20).frame(maxWidth: .infinity, alignment: .leading).font(AppTypography.body).buttonStyle(TalkTuckSecondaryButtonStyle())
            .background(TalkTuckTheme.surface, in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(TalkTuckTheme.border, lineWidth: 1))
            .task { await account.restore() }
            .alert(L10n.text("钉钉连接"), isPresented: Binding(get: { account.error != nil }, set: { if !$0 { account.error = nil } })) {
                Button(L10n.text("好的")) { account.error = nil }
            } message: { Text(L10n.text(account.error ?? "")) }
    }
}


struct FeishuConnectionCard: View {
    @ObservedObject private var appLanguage = AppLanguage.shared
    @ObservedObject var account: FeishuAccountConnection
    let compact: Bool
    @State private var confirmNewAuthorization = false
    private var statusText: String {
        if account.connected {
            let name = account.accountDisplay.isEmpty ? L10n.text("飞书个人账号") : account.accountDisplay
            return L10n.format("已连接 {0} · 保存到个人飞书文档", name)
        }
        return L10n.text(account.status)
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            AccountCardHeader(title: "飞书文档", status: statusText, connected: account.connected)
            if !compact {
                Text(L10n.text("通过官方 CLI 连接飞书账号，把定稿文字保存为个人飞书文档。首次连接会在官方浏览器引导中初始化应用，再授权个人文档权限；无需手填 App ID 或密钥，企业可能要求管理员批准。"))
                    .font(AppTypography.secondary).lineSpacing(6).foregroundStyle(TalkTuckTheme.muted).fixedSize(horizontal: false, vertical: true)
                HStack {
                    if account.busy { ProgressView().controlSize(.small) }
                    Button(L10n.text("检查授权状态")) { Task { await account.checkAuthorization() } }
                        .buttonStyle(TalkTuckPrimaryButtonStyle()).disabled(account.busy)
                    if !account.connected {
                        Button(L10n.text(account.hasPendingAuthorization ? "继续上次授权" : "连接飞书账号")) { Task { await account.connect() } }
                            .disabled(account.busy || account.pendingAuthorizationExpired)
                        if account.hasPendingAuthorization {
                            Button(L10n.text("重新申请…")) { confirmNewAuthorization = true }.disabled(account.busy)
                        }
                    }
                }
            }
        }.padding(20).frame(maxWidth: .infinity, alignment: .leading).font(AppTypography.body).buttonStyle(TalkTuckSecondaryButtonStyle())
            .background(TalkTuckTheme.surface, in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(TalkTuckTheme.border, lineWidth: 1))
            .task { await account.restore() }
            .confirmationDialog(L10n.text("重新发起飞书授权？"), isPresented: $confirmNewAuthorization) {
                Button(L10n.text("重新申请授权")) { Task { await account.requestNewAuthorization() } }
                Button(L10n.text("取消"), role: .cancel) { }
            } message: { Text(L10n.text("先检查已有授权。只有上一次申请已失效或被取消时才需要重新申请；旧申请将不再继续使用。")) }
            .alert(L10n.text("飞书连接"), isPresented: Binding(get: { account.error != nil }, set: { if !$0 { account.error = nil } })) {
                Button(L10n.text("好的")) { account.error = nil }
            } message: { Text(L10n.text(account.error ?? "")) }
    }
}

/// 与「飞书文档」分开的飞书妙记连接卡片，提供分步配置与逐步校验。
struct FeishuMinutesConnectionCard: View {
    @ObservedObject private var appLanguage = AppLanguage.shared
    @ObservedObject var account: FeishuAccountConnection
    private var statusText: String {
        if account.minutesReady { return L10n.text("已完成准备，可导出妙记") }
        if account.connected {
            return account.minutesAppScopesReady == false ? L10n.text("需要先在飞书开放平台开通并发布妙记权限") : L10n.text("准备中，按步骤操作")
        }
        return L10n.text("尚未连接飞书账号")
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            AccountCardHeader(title: "飞书妙记", status: statusText, connected: account.minutesReady, symbol: "waveform")
            Text(L10n.text("通过内置官方 CLI 把原始录音上传到飞书云空间并生成妙记；逐字稿和 AI 纪要由飞书在后台生成。"))
                .font(AppTypography.secondary).lineSpacing(6).foregroundStyle(TalkTuckTheme.muted).fixedSize(horizontal: false, vertical: true)
            FeishuMinutesGuide(account: account)
        }.padding(20).frame(maxWidth: .infinity, alignment: .leading).font(AppTypography.body).buttonStyle(TalkTuckSecondaryButtonStyle())
            .background(TalkTuckTheme.surface, in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(TalkTuckTheme.border, lineWidth: 1))
    }
}

/// 企业微信文档连接卡片：连接只经历「生成二维码 → 企业微信扫码确认 → 自动校验」。
struct WeComConnectionCard: View {
    @ObservedObject private var appLanguage = AppLanguage.shared
    @ObservedObject var account: WeComAccountConnection
    @State private var showManual = false
    @State private var manualSubmitting = false
    @State private var manualBotID = ""
    @State private var manualSecret = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            AccountCardHeader(title: "企业微信文档", status: L10n.text(statusText), connected: account.connected, symbol: "building.2")
            if account.connected {
                Text(L10n.text("通过内置官方 CLI 连接企业微信，把定稿文字保存到个人企业微信文档（智能文档）。只在你点击同步后发送文字；不会自动发送。"))
                    .font(AppTypography.secondary).lineSpacing(6).foregroundStyle(TalkTuckTheme.muted).fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 10) {
                    if account.busy { ProgressView().controlSize(.small) }
                    Button(L10n.text("检查授权状态")) { Task { await account.checkAuthorization() } }
                        .buttonStyle(TalkTuckPrimaryButtonStyle()).disabled(account.busy)
                    Button(L10n.text("解除关联")) { account.disconnect() }.disabled(account.busy)
                }
            } else if account.busy && manualSubmitting {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(L10n.text(account.status)).font(AppTypography.secondary).foregroundStyle(TalkTuckTheme.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } else if account.busy {
                VStack(alignment: .leading, spacing: 14) {
                    if account.qrCodeURL == nil {
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.small)
                            Text(L10n.text(account.status)).font(AppTypography.secondary).foregroundStyle(TalkTuckTheme.muted)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    if let qrURL = account.qrCodeURL, let qrImage = NSImage(contentsOf: qrURL) {
                        HStack(alignment: .center, spacing: 18) {
                            Image(nsImage: qrImage).interpolation(.none).resizable().frame(width: 168, height: 168)
                                .padding(8).background(Color.white, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(TalkTuckTheme.border, lineWidth: 1))
                                .accessibilityLabel(L10n.text("企业微信授权二维码"))
                            VStack(alignment: .leading, spacing: 8) {
                                Text(L10n.text("用企业微信扫码授权")).font(AppTypography.body.weight(.semibold))
                                Text(L10n.text("打开手机或电脑企业微信，使用「扫一扫」扫描二维码，按提示创建机器人；随后若出现「授权机器人可使用的能力」，请点「确认授权」（不要点「暂不授权」）。授权成功后会自动显示已连接。"))
                                    .font(AppTypography.secondary).lineSpacing(5).foregroundStyle(TalkTuckTheme.muted)
                                    .fixedSize(horizontal: false, vertical: true)
                                Text(L10n.text("二维码 5 分钟内有效。")).font(AppTypography.secondary).foregroundStyle(TalkTuckTheme.muted)
                            }
                        }
                    }
                    HStack(spacing: 10) {
                        Button(L10n.text("取消扫码")) { account.cancelLogin() }
                        Button(L10n.text("无法创建机器人？手动填写 Bot ID 和 Secret")) {
                            account.cancelLogin()
                            manualSubmitting = false
                            manualBotID = ""
                            manualSecret = ""
                            showManual = true
                        }
                    }
                }
            } else {
                Text(L10n.text("通过内置官方 CLI 连接企业微信，把定稿文字保存到个人企业微信文档（智能文档）。首次连接只需用企业微信扫码授权，无需填写 App ID 或密钥；只在你点击同步后发送文字。"))
                    .font(AppTypography.secondary).lineSpacing(6).foregroundStyle(TalkTuckTheme.muted).fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 10) {
                    Button(L10n.text("连接企业微信账号")) {
                        showManual = false
                        Task { await account.connect() }
                    }
                    .buttonStyle(TalkTuckPrimaryButtonStyle()).disabled(account.busy)
                    Button(L10n.text(showManual ? "收起手动配置" : "手动填写 Bot ID 和 Secret")) {
                        showManual.toggle()
                    }.disabled(account.busy)
                }
                if showManual {
                    VStack(alignment: .leading, spacing: 10) {
                        Text(L10n.text("在手机或电脑企业微信中打开：工作台 → 智能机器人 → 创建机器人 → 选择「API 模式」→ 连接方式选「使用长连接」，复制 Bot ID 和 Secret；保存后还要在机器人编辑页「可使用权限」里给「文档」授权。"))
                            .font(AppTypography.secondary).lineSpacing(5).foregroundStyle(TalkTuckTheme.muted)
                            .fixedSize(horizontal: false, vertical: true)
                        TextField("Bot ID", text: $manualBotID)
                            .textFieldStyle(.roundedBorder).autocorrectionDisabled().disabled(account.busy)
                        SecureField("Secret", text: $manualSecret)
                            .textFieldStyle(.roundedBorder).autocorrectionDisabled().disabled(account.busy)
                        HStack(spacing: 10) {
                            Button(L10n.text("保存并连接")) {
                                let bot = manualBotID, key = manualSecret
                                manualSubmitting = true
                                Task {
                                    await account.connectManually(botID: bot, secret: key)
                                    manualSubmitting = false
                                    if account.connected {
                                        manualBotID = ""
                                        manualSecret = ""
                                        showManual = false
                                    }
                                }
                            }
                            .buttonStyle(TalkTuckPrimaryButtonStyle())
                            .disabled(manualSubmitting || manualBotID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || manualSecret.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                            Button(L10n.text("取消")) {
                                showManual = false
                                manualBotID = ""
                                manualSecret = ""
                            }.disabled(account.busy)
                        }
                    }
                    .padding(14)
                    .background(TalkTuckTheme.tabs, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
            }
        }.padding(.vertical, 12).padding(20).frame(maxWidth: .infinity, alignment: .leading).font(AppTypography.body).buttonStyle(TalkTuckSecondaryButtonStyle())
            .background(TalkTuckTheme.surface, in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(TalkTuckTheme.border, lineWidth: 1))
            .task { await account.restore() }
            .alert(L10n.text("企业微信连接"), isPresented: Binding(get: { account.error != nil }, set: { if !$0 { account.error = nil } })) {
                Button(L10n.text("好的")) { account.error = nil }
            } message: { Text(L10n.text(account.error ?? "")) }
    }

    private var statusText: String {
        if account.connected { return "已连接 · 可保存到个人企业微信文档" }
        return account.status
    }
}

struct DingTalkNotificationOption: View {
    @ObservedObject private var appLanguage = AppLanguage.shared
    @ObservedObject var account: DingTalkAccountConnection
    var disabled: Bool
    var body: some View {
        Toggle(L10n.text("文档保存后，向钉钉“我”发送标题和文档链接"), isOn: $account.notifySelf).disabled(disabled)
    }
}

struct NotionConnectionCard: View {
    @ObservedObject private var appLanguage = AppLanguage.shared
    @ObservedObject var account: NotionAccountConnection
    let compact: Bool
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            AccountCardHeader(title: "Notion · 私人录音页面", status: L10n.text(account.status) + (account.connected && !account.accountDisplay.isEmpty ? " · " + account.accountDisplay : ""), connected: account.connected, notion: true)
            if !compact {
                Text(L10n.text("使用 Notion 官方授权页面连接工作区，录音保存为私人页面。同步前可预览正文，原始音频保留在本机。"))
                    .font(AppTypography.secondary).lineSpacing(6).foregroundStyle(TalkTuckTheme.muted).fixedSize(horizontal: false, vertical: true)
                HStack {
                    if account.busy { ProgressView().controlSize(.small) }
                    Button(L10n.text(account.connected ? "检查 Notion 连接" : "连接 Notion 账号")) { account.startConnection() }
                        .buttonStyle(TalkTuckPrimaryButtonStyle()).disabled(account.busy)
                    if account.canReopenAuthorization { Button(L10n.text("再次打开授权页面")) { account.reopenAuthorizationPage() } }
                    if account.busy { Button(L10n.text("取消等待")) { account.cancelConnection() } }
                    if account.connected {
                        Button(L10n.text("断开")) { do { try account.disconnect() } catch { account.error = MCPConnectionStore.safeError(error) } }.disabled(account.busy)
                    }
                }
            }
        }.padding(.vertical, 12).padding(20).frame(maxWidth: .infinity, alignment: .leading).font(AppTypography.body).buttonStyle(TalkTuckSecondaryButtonStyle())
            .background(TalkTuckTheme.surface, in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(TalkTuckTheme.border, lineWidth: 1))
            .task { await account.restore() }
            .alert(L10n.text("Notion 连接"), isPresented: Binding(get: { account.error != nil }, set: { if !$0 { account.error = nil } })) {
                Button(L10n.text("好的")) { account.error = nil }
            } message: { Text(L10n.text(account.error ?? "")) }
    }
}

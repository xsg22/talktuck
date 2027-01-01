import SwiftUI

/// 侧栏「连接器」页的两个分节：AI 访问（原 Agent 接入）与导出（同步到第三方应用）。
enum ConnectorTab: String, CaseIterable {
    case access, export
    var title: String {
        switch self {
        case .access: return L10n.text("AI 访问")
        case .export: return L10n.text("导出")
        }
    }
    var symbol: String {
        switch self {
        case .access: return "sparkles"
        case .export: return "square.and.arrow.up"
        }
    }
}

/// 内嵌在右侧面板的「连接器」页：标题 + 说明 + 胶囊分节（AI 访问 / 导出），内容占满面板宽度。
struct ConnectorsView: View {
    @ObservedObject private var appLanguage = AppLanguage.shared
    @ObservedObject var state: AppState
    @Binding var tab: ConnectorTab
    @State private var copied = false

    private var connectedDestinations: Int {
        [state.dingTalkAccount.connected, state.feishuAccount.connected, state.feishuAccount.minutesReady, state.weComAccount.connected, state.notionAccount.connected].filter { $0 }.count
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 7) {
                Text(L10n.text("连接器")).font(.system(size: 23, weight: .semibold)).foregroundStyle(TalkTuckTheme.ink)
                Text(L10n.text("把 TalkTuck 接到你的 AI 助手和常用工具，按需读取或导出文字内容。"))
                    .font(AppTypography.secondary).foregroundStyle(TalkTuckTheme.muted).fixedSize(horizontal: false, vertical: true)
            }.padding(.horizontal, 34).padding(.top, 26)
            TalkTuckPageTabs(tabs: ConnectorTab.allCases.map { item in
                TalkTuckPageTab(id: "connector-tab-" + item.rawValue, value: item, title: item.title, symbol: item.symbol,
                                badge: item == .export && connectedDestinations > 0 ? L10n.text("已连接") : nil)
            }, selection: $tab)
                .padding(.horizontal, 34).padding(.top, 16).padding(.bottom, 16)
            Divider().overlay(TalkTuckTheme.border)
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    switch tab {
                    case .access: accessContent
                    case .export: exportContent
                    }
                }
                .padding(.horizontal, 34).padding(.top, 22).padding(.bottom, 34)
                .frame(maxWidth: .infinity, alignment: .leading)
            }.background(TalkTuckTheme.window)
        }
        .background(TalkTuckTheme.window).tint(TalkTuckTheme.accent).focusEffectDisabled()
    }

    // MARK: AI 访问

    @ViewBuilder private var accessContent: some View {
        TalkTuckCard(spacing: 14) {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .top, spacing: 18) {
                    agentHeaderLead
                    Spacer(minLength: 18)
                    AgentBrandStack(size: 34).padding(.top, 4)
                }
                agentHeaderLead
            }
        }
        AgentIntegrationsSection(state: state)
        TalkTuckCard(spacing: 12) {
            Text(L10n.text("其他支持 Shell 或 MCP 的助手")).font(AppTypography.heading)
            Text(L10n.text("除上面的助手外，也可以复制接入提示词，让助手按 setup 返回的 Skill 自行配置。"))
                .font(AppTypography.secondary).foregroundStyle(TalkTuckTheme.muted).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 12) {
                Button(L10n.text(copied ? "再次复制接入提示词" : "复制接入提示词")) { copied = state.copyAgentPrompt() }
                    .buttonStyle(TalkTuckPrimaryButtonStyle())
                if copied {
                    Label(L10n.text("已复制，粘贴到你使用的 AI 助手中"), systemImage: "checkmark.circle")
                        .font(AppTypography.secondary).foregroundStyle(TalkTuckTheme.positive)
                }
            }
            if let issue = state.agentSetupIssue {
                Text(L10n.text(issue)).font(AppTypography.secondary).foregroundStyle(TalkTuckTheme.warning)
            }
        }
        TalkTuckCard(spacing: 12) {
            Text(L10n.text("本机数据目录")).font(AppTypography.heading)
            Text(state.agentDataURL.path).font(.system(size: 12, design: .monospaced)).textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .padding(14).frame(maxWidth: .infinity, alignment: .leading)
                .overlay(RoundedRectangle(cornerRadius: 9).stroke(TalkTuckTheme.border, lineWidth: 1))
            ViewThatFits {
                HStack(spacing: 12) { agentActions }
                VStack(alignment: .leading, spacing: 10) { agentActions }
            }
            Text(L10n.text("默认读取定稿。外部工具可通过文件、CLI 或 MCP 消费；实时草稿须显式请求。"))
                .font(AppTypography.secondary).foregroundStyle(TalkTuckTheme.muted).fixedSize(horizontal: false, vertical: true)
            if let issue = state.agentPublicationError { TalkTuckInfo(text: L10n.text(issue), warning: true) }
        }
        TalkTuckInfo(text: L10n.text("需要助手支持本机文件或命令访问。只读接入，无需登录；接入时不会自动录音，使用外部助手查询时相关文字会交给该助手处理，原始音频保留在本机。"))
    }

    private var agentHeaderLead: some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: "sparkles").font(.system(size: 19)).foregroundStyle(TalkTuckTheme.accent)
                .frame(width: 44, height: 44)
                .background(TalkTuckTheme.accent.opacity(0.08), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            VStack(alignment: .leading, spacing: 6) {
                Text(L10n.text("连接你的 AI 助手")).font(AppTypography.heading)
                Text(L10n.text("为每个常用助手准备好对应的插件、扩展或 Skill，点一下即可安装到它自己的目录；豆包在插件页启用后即可调用本机转写。"))
                    .font(AppTypography.secondary).foregroundStyle(TalkTuckTheme.muted).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    @ViewBuilder private var agentActions: some View {
        Button(L10n.text("打开数据目录")) { state.revealAgentData() }
        Button(L10n.text("重新发布快照")) { state.republishAgentData() }.disabled(state.locked)
    }

    // MARK: 导出

    private var exportSectionLead: String {
        if state.connectorExportSection == .feishuMinutes {
            return L10n.text("飞书妙记用于把原始录音上传到飞书云空间并生成妙记，只在你点击后上传。")
        }
        return L10n.text("文字同步支持钉钉文档、飞书文档、企业微信文档和 Notion。")
    }

    @ViewBuilder private var exportContent: some View {
        TalkTuckCard(quiet: true, spacing: 12) {
            Text(L10n.text("选择导出目标")).font(AppTypography.heading)
            Text(exportSectionLead)
                .font(AppTypography.secondary).foregroundStyle(TalkTuckTheme.muted).fixedSize(horizontal: false, vertical: true)
            TalkTuckSegmentedPicker(items: ConnectorExportSection.allCases.map { ($0.title, $0) },
                selection: Binding(get: { state.connectorExportSection }, set: { state.selectConnectorExportSection($0) }))
                .frame(maxWidth: 500, alignment: .leading)
        }
        AccountConnectionPanel(state: state)
        TalkTuckInfo(text: ConnectionsView.infoText(for: state))
    }
}
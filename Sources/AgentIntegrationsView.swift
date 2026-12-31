import SwiftUI
import AppKit
import UniformTypeIdentifiers

/// 助手品牌图标：优先读取随 App 打包的官方图标；Codex 随明暗外观切换专用图标，缺失时才回退到 SF Symbol。
struct AgentBrandIcon: View {
    let id: AgentIntegrationID
    var size: CGFloat = 48
    @Environment(\.colorScheme) private var colorScheme
    private static var imageCache: [String: NSImage] = [:]

    private var assetName: String {
        switch id {
        case .doubao: return "agent-doubao"
        case .workbuddy: return "agent-workbuddy"
        case .codex: return colorScheme == .dark ? "agent-codex-dark" : "agent-codex-light"
        case .claudeCode: return "agent-claudecode"
        case .antigravity: return "agent-antigravity"
        }
    }

    /// 应用图标本身带完整底板；纯品牌标则铺一层与页面一致的圆角底板。
    private var hasOwnTile: Bool {
        switch id {
        case .doubao, .workbuddy, .codex: return true
        case .claudeCode, .antigravity: return false
        }
    }

    private var fallbackSymbol: String {
        switch id {
        case .doubao: return "bubble.left.and.bubble.right.fill"
        case .workbuddy: return "briefcase.fill"
        case .codex: return "terminal.fill"
        case .claudeCode: return "chevron.left.forwardslash.chevron.right"
        case .antigravity: return "a.circle.fill"
        }
    }

    private var image: NSImage? {
        let key = assetName + "@" + (hasOwnTile ? "icon" : "mark")
        if let cached = Self.imageCache[key] { return cached }
        let url = Bundle.main.url(forResource: assetName, withExtension: "png", subdirectory: "AgentIcons")
            ?? Bundle.main.url(forResource: assetName, withExtension: "png")
        guard let url, let loaded = NSImage(contentsOf: url) else { return nil }
        Self.imageCache[key] = loaded
        return loaded
    }

    var body: some View {
        let corner = size * 0.24
        ZStack {
            if !hasOwnTile {
                RoundedRectangle(cornerRadius: corner, style: .continuous)
                    .fill(TalkTuckTheme.surface)
            }
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .renderingMode(.original)
                    .interpolation(.high)
                    .scaledToFit()
                    .padding(hasOwnTile ? 0 : size * 0.16)
            } else {
                Image(systemName: fallbackSymbol)
                    .font(.system(size: size * 0.4, weight: .semibold))
                    .foregroundStyle(TalkTuckTheme.accent)
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: corner, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: corner, style: .continuous)
            .stroke(TalkTuckTheme.border.opacity(colorScheme == .dark ? 0.75 : 0.65), lineWidth: 1))
        .shadow(color: .black.opacity(colorScheme == .dark ? 0.26 : 0.10), radius: size * 0.08, x: 0, y: size * 0.04)
        .accessibilityHidden(true)
    }
}

/// 页面主卡的助手图标叠放，一眼展示已支持的全部助手。
struct AgentBrandStack: View {
    var size: CGFloat = 34
    var body: some View {
        HStack(spacing: -size * 0.24) {
            ForEach(AgentIntegrationID.allCases) { id in
                AgentBrandIcon(id: id, size: size)
            }
        }
        .accessibilityHidden(true)
    }
}

/// 连接器 → AI 访问：按助手列出原生安装方式（插件 / 扩展 / Skill），并直接写入各自的本机发现目录。
struct AgentIntegrationsSection: View {
    @ObservedObject private var appLanguage = AppLanguage.shared
    @ObservedObject var state: AppState
    @State private var statuses: [AgentIntegrationID: AgentIntegrationStatus] = [:]
    @State private var expanded: Set<AgentIntegrationID> = []
    @State private var busy: AgentIntegrationID?
    @State private var notices: [AgentIntegrationID: Notice] = [:]
    private let home = AgentIntegrationInstaller.defaultHome

    private struct Notice: Equatable {
        let text: String
        let warning: Bool
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 5) {
                Text(L10n.text("选择你的 AI 助手")).font(AppTypography.heading)
                Text(L10n.text("点一下直接安装到各助手原生目录，或按步骤在应用内启用插件。"))
                    .font(AppTypography.secondary).foregroundStyle(TalkTuckTheme.muted).fixedSize(horizontal: false, vertical: true)
            }
            ForEach(AgentIntegrationID.allCases) { id in
                card(id)
            }
        }
        .onAppear { refresh() }
    }

    // MARK: 卡片

    private func card(_ id: AgentIntegrationID) -> some View {
        let copy = copy(for: id)
        let status = statuses[id] ?? AgentIntegrationInstaller.status(for: id, setup: state.agentSetup, home: home)
        return TalkTuckCard(spacing: 14) {
            HStack(alignment: .top, spacing: 15) {
                AgentBrandIcon(id: id, size: 48)
                VStack(alignment: .leading, spacing: 7) {
                    HStack(alignment: .center, spacing: 8) {
                        Text(copy.name).font(AppTypography.heading).foregroundStyle(TalkTuckTheme.ink)
                        Text(copy.kind).font(.system(size: 11, weight: .semibold)).foregroundStyle(TalkTuckTheme.muted)
                            .padding(.horizontal, 8).padding(.vertical, 3)
                            .background(TalkTuckTheme.quiet, in: Capsule())
                        Spacer(minLength: 12)
                        statusBadge(status.phase)
                    }
                    Text(copy.summary).font(AppTypography.secondary).foregroundStyle(TalkTuckTheme.muted)
                        .lineSpacing(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            ViewThatFits {
                HStack(spacing: 10) { actions(id, status: status) }
                VStack(alignment: .leading, spacing: 9) { actions(id, status: status) }
            }
            if let notice = notices[id] {
                Label(notice.text, systemImage: notice.warning ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                    .font(AppTypography.secondary)
                    .foregroundStyle(notice.warning ? TalkTuckTheme.warning : TalkTuckTheme.positive)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if expanded.contains(id) {
                stepsView(id, status: status)
            }
        }
    }

    @ViewBuilder private func actions(_ id: AgentIntegrationID, status: AgentIntegrationStatus) -> some View {
        if id == .doubao {
            if status.phase == .notInstalled {
                Button { install(id) } label: {
                    actionLabel(L10n.text(busy == id ? "正在安装…" : "安装连接器"), symbol: "arrow.down.circle")
                }
                .buttonStyle(TalkTuckPrimaryButtonStyle())
                .disabled(busy != nil)
            } else {
                Button { install(id) } label: {
                    actionLabel(L10n.text(busy == id ? "正在安装…" : "重新安装连接器"), symbol: "arrow.down.circle")
                }
                .buttonStyle(TalkTuckSecondaryButtonStyle())
                .disabled(busy != nil)
            }
            Button { NSWorkspace.shared.open(AgentIntegrationInstaller.doubaoPluginPageURL) } label: {
                actionLabel(L10n.text("打开插件页"), symbol: "arrow.up.right.square")
            }
            .buttonStyle(TalkTuckSecondaryButtonStyle())
            Button { exportDoubaoPlugin(id) } label: {
                actionLabel(L10n.text("导出插件包"), symbol: "square.and.arrow.up")
            }
            .buttonStyle(TalkTuckSecondaryButtonStyle())
        } else {
            let title: String = {
                if busy == id { return L10n.text("正在安装…") }
                switch status.phase {
                case .notInstalled: return L10n.text("一键安装")
                case .updateAvailable: return L10n.text("更新安装")
                default: return L10n.text("重新安装")
                }
            }()
            if status.phase == .notInstalled || status.phase == .updateAvailable {
                Button { install(id) } label: {
                    actionLabel(title, symbol: "arrow.down.circle")
                }
                .buttonStyle(TalkTuckPrimaryButtonStyle())
                .disabled(busy != nil)
            } else {
                Button { install(id) } label: {
                    actionLabel(title, symbol: "arrow.down.circle")
                }
                .buttonStyle(TalkTuckSecondaryButtonStyle())
                .disabled(busy != nil)
            }
            if id == .workbuddy {
                Button { exportSkillPackage(id) } label: {
                    actionLabel(L10n.text("导出技能包"), symbol: "square.and.arrow.up")
                }
                .buttonStyle(TalkTuckSecondaryButtonStyle())
            }
        }
        Button {
            if expanded.contains(id) { expanded.remove(id) } else { expanded.insert(id) }
        } label: {
            actionLabel(L10n.text(expanded.contains(id) ? "收起步骤" : "查看步骤"), symbol: expanded.contains(id) ? "chevron.up" : "chevron.down")
        }
        .buttonStyle(TalkTuckSecondaryButtonStyle())
    }

    private func actionLabel(_ title: String, symbol: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: symbol).font(.system(size: 12, weight: .semibold)).accessibilityHidden(true)
            Text(title)
        }
    }

    private func statusBadge(_ phase: AgentIntegrationStatus.Phase) -> some View {
        let title: String
        let color: Color
        switch phase {
        case .notInstalled:
            title = L10n.text("未安装"); color = TalkTuckTheme.muted
        case .installed:
            title = L10n.text("已安装"); color = TalkTuckTheme.positive
        case .updateAvailable:
            title = L10n.text("可更新"); color = TalkTuckTheme.warning
        case .connectorInstalled:
            title = L10n.text("连接器就绪"); color = TalkTuckTheme.warning
        case .pluginEnabled:
            title = L10n.text("已启用"); color = TalkTuckTheme.positive
        }
        return HStack(spacing: 5) {
            Circle().fill(color).frame(width: 6, height: 6)
            Text(title).font(.system(size: 11, weight: .semibold))
        }
        .foregroundStyle(color)
        .padding(.horizontal, 9).padding(.vertical, 5)
        .background(color.opacity(0.11), in: Capsule())
        .overlay(Capsule().stroke(color.opacity(0.22), lineWidth: 1))
    }

    @ViewBuilder private func stepsView(_ id: AgentIntegrationID, status: AgentIntegrationStatus) -> some View {
        let copy = copy(for: id)
        VStack(alignment: .leading, spacing: 9) {
            if let location = status.location {
                HStack(alignment: .top, spacing: 7) {
                    Image(systemName: "folder").font(.system(size: 12))
                    Text(displayPath(location)).font(.system(size: 12, design: .monospaced)).textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .foregroundStyle(TalkTuckTheme.muted)
            }
            ForEach(Array(copy.steps.enumerated()), id: \.offset) { index, step in
                HStack(alignment: .top, spacing: 8) {
                    Text("\(index + 1).").font(.system(size: 13, weight: .semibold, design: .monospaced))
                        .foregroundStyle(TalkTuckTheme.accent).frame(width: 22, alignment: .leading).lineLimit(1).fixedSize()
                    Text(step).font(AppTypography.secondary).foregroundStyle(TalkTuckTheme.ink.opacity(0.86))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(14).frame(maxWidth: .infinity, alignment: .leading)
        .background(TalkTuckTheme.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(TalkTuckTheme.border.opacity(0.7), lineWidth: 1))
    }

    // MARK: 操作

    private func refresh() {
        let setup = state.agentSetup
        var next: [AgentIntegrationID: AgentIntegrationStatus] = [:]
        for id in AgentIntegrationID.allCases {
            next[id] = AgentIntegrationInstaller.status(for: id, setup: setup, home: home)
        }
        statuses = next
    }

    private func install(_ id: AgentIntegrationID) {
        guard busy == nil else { return }
        busy = id
        notices[id] = nil
        let setup = state.agentSetup
        defer { busy = nil }
        do {
            let written = try AgentIntegrationInstaller.install(id, setup: setup, home: home)
            refresh()
            UsageAnalytics.shared.record("feature_use", ["feature": "agent_install"])
            let phase = statuses[id]?.phase ?? .installed
            switch id {
            case .doubao:
                notices[id] = Notice(text: phase == .pluginEnabled
                    ? L10n.text("连接器已更新，豆包已启用「TalkTuck 转写」插件。")
                    : L10n.text("连接器已安装，请在豆包插件页启用「TalkTuck 转写」。"), warning: false)
            default:
                let directory = written.first ?? AgentIntegrationInstaller.skillDirectory(for: id, home: home)
                notices[id] = Notice(text: L10n.format("已安装到 {0}", directory.map(displayPath) ?? ""), warning: false)
            }
        } catch {
            notices[id] = Notice(text: L10n.format("安装失败：{0}", L10n.text(error.localizedDescription)), warning: true)
        }
    }

    private func exportDoubaoPlugin(_ id: AgentIntegrationID) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.zip]
        panel.nameFieldStringValue = "talktuck-doubao-plugin.zip"
        panel.title = L10n.text("导出豆包插件包")
        panel.prompt = L10n.text("导出")
        guard panel.runModal() == .OK, let destination = panel.url else { return }
        do {
            try AgentIntegrationInstaller.exportDoubaoPlugin(setup: state.agentSetup, to: destination)
            notices[id] = Notice(text: L10n.format("已导出：{0}", destination.lastPathComponent), warning: false)
            NSWorkspace.shared.activateFileViewerSelecting([destination])
        } catch {
            notices[id] = Notice(text: L10n.format("导出失败：{0}", L10n.text(error.localizedDescription)), warning: true)
        }
    }

    private func exportSkillPackage(_ id: AgentIntegrationID) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.zip]
        panel.nameFieldStringValue = "talktuck-skill.zip"
        panel.title = L10n.text("导出技能包")
        panel.prompt = L10n.text("导出")
        guard panel.runModal() == .OK, let destination = panel.url else { return }
        do {
            try AgentIntegrationInstaller.exportSkillPackage(id, setup: state.agentSetup, to: destination)
            notices[id] = Notice(text: L10n.format("已导出：{0}", destination.lastPathComponent), warning: false)
            NSWorkspace.shared.activateFileViewerSelecting([destination])
        } catch {
            notices[id] = Notice(text: L10n.format("导出失败：{0}", L10n.text(error.localizedDescription)), warning: true)
        }
    }

    private func displayPath(_ url: URL) -> String {
        let path = url.standardizedFileURL.path
        let root = home.standardizedFileURL.path
        if path == root { return "~" }
        if path.hasPrefix(root + "/") { return "~" + path.dropFirst(root.count) }
        return path
    }

    // MARK: 文案

    private struct Copy {
        let name: String
        let kind: String
        let summary: String
        let steps: [String]
    }

    private func copy(for id: AgentIntegrationID) -> Copy {
        switch id {
        case .doubao:
            return Copy(name: L10n.text("豆包"), kind: L10n.text("标准协议插件"),
                summary: L10n.text("在豆包里启用「TalkTuck 转写」插件，并通过本机连接器调用 TalkTuck 转写音视频。"),
                steps: [
                    L10n.text("点击「安装连接器」，把 talktuck 命令写入豆包连接器目录与本机 PATH。"),
                    L10n.text("点击「打开插件页」，在 插件·技能 中启用「TalkTuck 转写」；若列表中没有，点击「导出插件包」，用豆包插件开发者工具上传为个人插件。"),
                    L10n.text("回到豆包工作模式的新会话，在输入框 @ 选择「TalkTuck 转写」，发送本机音频或视频路径即可。")
                ])
        case .workbuddy:
            return Copy(name: "WorkBuddy", kind: L10n.text("本地技能"),
                summary: L10n.text("把 TalkTuck Skill 安装到 WorkBuddy 个人技能目录，在对话中直接调用本机转写。"),
                steps: [
                    L10n.format("把 Skill 写入 {0}，包含 SKILL.md 与连接配置。", "~/.workbuddy/skills/talktuck"),
                    L10n.text("若 WorkBuddy 没有自动识别，可点击「导出技能包」，在 技能 → 添加技能 → 上传技能 中导入 ZIP。"),
                    L10n.text("只有你明确给出本机音视频路径并要求转写时，Agent 才会导入；不会自动录音。")
                ])
        case .codex:
            return Copy(name: "Codex", kind: L10n.text("本地技能"),
                summary: L10n.text("把 TalkTuck Skill 安装到 Codex 共享技能目录，在任意工作区都能调用。"),
                steps: [
                    L10n.format("把 Skill 写入 {0}，包含 SKILL.md 与连接配置。", "~/.agents/skills/talktuck"),
                    L10n.text("打开 Codex 新会话，确认 talktuck Skill 已加载。"),
                    L10n.text("只有你明确给出本机音视频路径并要求转写时，Agent 才会导入；不会自动录音。")
                ])
        case .claudeCode:
            return Copy(name: "Claude Code", kind: L10n.text("本地技能"),
                summary: L10n.text("把 TalkTuck Skill 安装到 Claude Code 个人技能目录，新会话中直接可用。"),
                steps: [
                    L10n.format("把 Skill 写入 {0}，包含 SKILL.md 与连接配置。", "~/.claude/skills/talktuck"),
                    L10n.text("重新打开 Claude Code 会话，确认 talktuck Skill 已加载。"),
                    L10n.text("只有你明确给出本机音视频路径并要求转写时，Agent 才会导入；不会自动录音。")
                ])
        case .antigravity:
            return Copy(name: "Antigravity", kind: L10n.text("本地技能"),
                summary: L10n.text("把 TalkTuck Skill 安装到 Antigravity 个人技能目录，在 App、IDE 和 CLI 中都能调用本机转写。"),
                steps: [
                    L10n.format("把 Skill 写入 {0}，包含 SKILL.md 与连接配置。", "~/.gemini/config/skills/talktuck"),
                    L10n.text("打开 Antigravity 新会话，确认 talktuck Skill 已加载。"),
                    L10n.text("只有你明确给出本机音视频路径并要求转写时，Agent 才会导入；不会自动录音。")
                ])
        }
    }
}
import AppKit
import SwiftUI

/// 飞书妙记的分步引导：按「连接账号 → 开通应用权限 → 用户授权 → 导出」逐项检查完成状态。
struct FeishuMinutesGuide: View {
    @ObservedObject private var appLanguage = AppLanguage.shared
    @ObservedObject var account: FeishuAccountConnection
    var exportBusy = false
    var exportStatus = ""
    var exportURL: URL?
    var exportFeedback: String?
    var canExport = false
    var exportUnavailableReason: String?
    var onExport: (() -> Void)?

    private enum StepState: Equatable {
        case done, working, current, pending, blocked
        var label: String {
            switch self {
            case .done: return L10n.text("已完成")
            case .working: return L10n.text("进行中")
            case .current: return L10n.text("待完成")
            case .pending: return L10n.text("未开始")
            case .blocked: return L10n.text("无法导出")
            }
        }
        var color: Color {
            switch self {
            case .done: return TalkTuckTheme.positive
            case .working, .current: return TalkTuckTheme.accent
            case .pending: return TalkTuckTheme.muted
            case .blocked: return TalkTuckTheme.warning
            }
        }
    }

    private var appScopesDone: Bool { account.minutesAppScopesReady == true || account.minutesReady }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text(L10n.text("按步骤完成妙记导出准备")).font(.system(size: 14, weight: .semibold))
                Spacer(minLength: 8)
                Button(L10n.text("重新检查步骤")) { Task { await account.checkMinutesSetup() } }
                    .disabled(account.busy)
            }
            Text(L10n.text("每一步都会检查是否完成；未点击导出时不会上传原始录音。"))
                .font(AppTypography.secondary).foregroundStyle(TalkTuckTheme.muted).fixedSize(horizontal: false, vertical: true)
            if account.busy {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(L10n.text(account.status.isEmpty ? "正在检查…" : account.status))
                        .font(AppTypography.secondary).foregroundStyle(TalkTuckTheme.muted).fixedSize(horizontal: false, vertical: true)
                }
            } else if let error = account.error, !error.isEmpty {
                TalkTuckInfo(text: L10n.text(error), warning: true)
            }
            VStack(alignment: .leading, spacing: 0) {
                connectStep
                Divider().overlay(TalkTuckTheme.border)
                appScopeStep
                Divider().overlay(TalkTuckTheme.border)
                authorizationStep
                if onExport != nil {
                    Divider().overlay(TalkTuckTheme.border)
                    exportStep
                }
            }
            .padding(.horizontal, 14).padding(.vertical, 2)
            .background(TalkTuckTheme.quiet.opacity(0.55), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(TalkTuckTheme.border.opacity(0.7), lineWidth: 1))
            if onExport == nil {
                Text(L10n.text("完成以上步骤后，在录音详情的「导出与交付」中点击「导出到飞书妙记」。"))
                    .font(AppTypography.secondary).foregroundStyle(TalkTuckTheme.muted).fixedSize(horizontal: false, vertical: true)
            } else {
                Text(L10n.text("上传要求：WAV / MP3 / M4A / AAC / OGG / WMA / AMR；单个文件不超过 6 小时且不超过 6 GB。多段或需要转换格式时会合并为 M4A，上传前会再次校验。"))
                    .font(AppTypography.secondary).foregroundStyle(TalkTuckTheme.muted).fixedSize(horizontal: false, vertical: true)
            }
        }
        .task(id: account.connected) { await account.checkMinutesSetup() }
    }

    private var connectStep: some View {
        let state: StepState = account.connected ? .done : (account.busy ? .working : .current)
        let detail: String
        if account.connected {
            detail = L10n.format("已连接：{0}", account.accountDisplay.isEmpty ? L10n.text("飞书个人账号") : account.accountDisplay)
        } else if account.pendingAuthorizationExpired {
            detail = L10n.text("上次授权申请已过期，需要重新发起连接。")
        } else if account.hasPendingAuthorization {
            detail = L10n.text("已有授权申请，请在浏览器完成确认后继续。")
        } else {
            detail = L10n.text("通过官方浏览器引导连接飞书个人账号；已连接过飞书文档时可直接复用。")
        }
        return stepRow(number: 1, title: L10n.text("连接飞书账号"), state: state, detail: detail, collapsible: onExport != nil) {
            if !account.connected {
                if account.pendingAuthorizationExpired {
                    Button(L10n.text("重新申请授权")) { Task { await account.requestNewAuthorization() } }
                        .buttonStyle(TalkTuckPrimaryButtonStyle()).disabled(account.busy)
                } else {
                    Button(L10n.text(account.hasPendingAuthorization ? "继续上次授权" : "连接飞书账号")) {
                        Task { await account.connect() }
                    }.buttonStyle(TalkTuckPrimaryButtonStyle()).disabled(account.busy)
                }
            }
        }
    }

    private var appScopeStep: some View {
        let state: StepState = appScopesDone ? .done : (!account.connected ? .pending : (account.busy ? .working : .current))
        let detail: String
        if appScopesDone {
            detail = L10n.text("飞书应用已发布云空间上传、文件读取和妙记创建的用户身份权限。")
        } else if !account.connected {
            detail = L10n.text("完成第 1 步后，检查飞书应用是否已在「用户身份权限」中开通并发布云空间上传和妙记创建权限。")
        } else if account.minutesAppScopesReady == false {
            let missing = account.minutesAppMissingScopes.isEmpty ? FeishuJSON.minutesScopes : account.minutesAppMissingScopes
            detail = L10n.format("应用缺少用户身份权限：{0}。点击「申请缺失权限」会自动打开「用户身份权限」并填入缺失项；勾选并确认开通后，还需创建并发布新版本（管理员审核通过后生效），再回来重新检验。", missing.joined(separator: "、"))
        } else if account.minutesAppCheckFailed {
            detail = L10n.text("暂时无法读取飞书应用权限，请稍后重新检查。")
        } else {
            detail = L10n.text("点击「申请缺失权限」会自动打开飞书开放平台的「用户身份权限」并填入缺失项；确认开通后再创建并发布新版本。")
        }
        return stepRow(number: 2, title: L10n.text("在飞书开放平台开通并发布妙记权限"), state: state, detail: detail, collapsible: onExport != nil) {
            if account.connected && !appScopesDone {
                if let url = account.minutesSetupURL, account.minutesAppScopesReady == false {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 8) { appScopeActionButtons(configURL: url) }
                        VStack(alignment: .leading, spacing: 8) { appScopeActionButtons(configURL: url) }
                    }
                } else {
                    Button(L10n.text("检验应用权限")) { Task { await account.checkMinutesSetup() } }
                        .buttonStyle(TalkTuckPrimaryButtonStyle()).disabled(account.busy)
                }
            }
        }
    }

    @ViewBuilder private func appScopeActionButtons(configURL: URL) -> some View {
        Button(L10n.text("申请缺失权限")) { NSWorkspace.shared.open(configURL) }
            .buttonStyle(TalkTuckPrimaryButtonStyle()).disabled(account.busy)
        if let publishURL = account.minutesPublishURL {
            Button(L10n.text("打开发布管理")) { NSWorkspace.shared.open(publishURL) }.disabled(account.busy)
        }
        Button(L10n.text("重新检验权限")) { Task { await account.checkMinutesSetup() } }.disabled(account.busy)
    }

    private var authorizationStep: some View {
        let state: StepState = account.minutesReady ? .done : (!account.connected || !appScopesDone ? .pending : (account.busy ? .working : .current))
        let detail: String
        if account.minutesReady {
            detail = L10n.text("已完成妙记授权，可以上传原始录音生成妙记。")
        } else if !account.connected || !appScopesDone {
            detail = L10n.text("完成前两步后，在浏览器确认妙记授权。")
        } else if account.minutesPendingExpired {
            detail = L10n.text("上次妙记授权申请已过期，请重新发起授权。")
        } else if account.minutesPending {
            detail = L10n.text("已发起妙记授权；请在浏览器中确认，若页面已关闭可继续授权。")
        } else {
            detail = L10n.text("在浏览器中确认云空间上传和妙记创建权限；只追加这两项，不影响已有飞书文档授权。")
        }
        let label = account.minutesPending && !account.minutesPendingExpired ? L10n.text("继续妙记授权")
            : account.minutesPendingExpired ? L10n.text("重新授权妙记导出") : L10n.text("授权妙记导出")
        return stepRow(number: 3, title: L10n.text("授权妙记导出"), state: state, detail: detail, collapsible: onExport != nil) {
            if account.connected && appScopesDone && !account.minutesReady {
                Button(label) { Task { await account.authorizeMinutes() } }
                    .buttonStyle(TalkTuckPrimaryButtonStyle()).disabled(account.busy)
            }
        }
    }

    private var exportStep: some View {
        let done = exportURL != nil
        let ready = appScopesDone && account.minutesReady
        let blocked = ready && !done && !(exportUnavailableReason?.isEmpty ?? true)
        let state: StepState = done ? .done : (exportBusy ? .working : (blocked ? .blocked : (ready ? .current : .pending)))
        let detail: String
        if done {
            detail = L10n.text("已提交生成妙记；逐字稿和 AI 纪要由飞书在后台生成。")
        } else if let exportUnavailableReason, !exportUnavailableReason.isEmpty {
            detail = exportUnavailableReason
        } else if !ready {
            detail = L10n.text("完成上面 3 步后即可导出当前录音。")
        } else {
            detail = L10n.text("会把当前录音合并/转换为单个 M4A（如需要）后上传到飞书云空间并提交生成妙记；云空间会保留一份上传文件。")
        }
        return stepRow(number: 4, title: L10n.text("导出到飞书妙记"), state: state, detail: detail) {
            if ready && !done, exportUnavailableReason?.isEmpty != false, let onExport {
                Button(L10n.text(exportBusy ? "正在导出到飞书妙记…" : "导出到飞书妙记")) { onExport() }
                    .buttonStyle(TalkTuckPrimaryButtonStyle(showsProgress: exportBusy))
                    .disabled(!canExport || exportBusy)
            }
            if let exportURL {
                Link(L10n.text("打开飞书妙记"), destination: exportURL)
            }
            if !done && !exportStatus.isEmpty {
                Text(L10n.text(exportStatus)).font(AppTypography.secondary)
                    .foregroundStyle(exportFeedback == nil ? TalkTuckTheme.muted : TalkTuckTheme.warning)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let exportFeedback, !exportFeedback.isEmpty {
                TalkTuckInfo(text: L10n.text(exportFeedback), warning: !done, success: done)
            }
        }
    }

    private func stepRow<Actions: View>(number: Int, title: String, state: StepState, detail: String,
                                       collapsible: Bool = false,
                                       @ViewBuilder actions: () -> Actions) -> some View {
        let collapsed = collapsible && state == .done
        return HStack(alignment: collapsed ? .center : .top, spacing: 12) {
            ZStack {
                Circle().fill(state == .done ? TalkTuckTheme.positive.opacity(0.12) : state == .blocked ? TalkTuckTheme.warning.opacity(0.12) : state == .pending ? TalkTuckTheme.quiet : TalkTuckTheme.accent.opacity(0.10))
                Circle().stroke(state == .done ? TalkTuckTheme.positive.opacity(0.25) : state == .blocked ? TalkTuckTheme.warning.opacity(0.35) : state == .pending ? TalkTuckTheme.border : TalkTuckTheme.accent.opacity(0.45), lineWidth: 1)
                if state == .done {
                    Image(systemName: "checkmark").font(.system(size: 11, weight: .bold)).foregroundStyle(TalkTuckTheme.positive)
                } else {
                    Text(verbatim: "\(number)").font(.system(size: 12, weight: .semibold)).foregroundStyle(state.color)
                }
            }.frame(width: 26, height: 26).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text(title).font(.system(size: 14, weight: .semibold)).foregroundStyle(TalkTuckTheme.ink)
                    Spacer(minLength: 8)
                    Text(state.label).font(.system(size: 12, weight: .medium)).foregroundStyle(state.color)
                }
                if !collapsed {
                    Text(detail).font(AppTypography.secondary).foregroundStyle(TalkTuckTheme.muted)
                        .lineSpacing(4).fixedSize(horizontal: false, vertical: true)
                    actions()
                }
            }
        }
        .padding(.vertical, collapsed ? 11 : 14)
    }
}
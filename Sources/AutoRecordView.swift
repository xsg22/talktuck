import AppKit
import Combine
import CoreGraphics
import SwiftUI

/// 侧栏「自动录制」页：总开关 + 逐应用监听 + 触发/停止时机。
struct AutoRecordView: View {
    @ObservedObject private var appLanguage = AppLanguage.shared
    @ObservedObject var state: AppState
    /// 直接观察监听服务：状态胶囊里的倒计时和录音态要逐秒刷新，不能只靠 AppState 转发。
    @ObservedObject private var service: AutoRecordService
    @State private var screenCaptureGranted = CGPreflightScreenCaptureAccess()

    init(state: AppState) {
        _state = ObservedObject(wrappedValue: state)
        _service = ObservedObject(wrappedValue: state.autoRecord)
    }

    /// 固定两列：8 个软件排 4 行，宽窗与最小窗口下都能把「触发与结束」留在首屏。
    private let appColumns = [
        GridItem(.flexible(), spacing: 8, alignment: .top),
        GridItem(.flexible(), alignment: .top),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 7) {
                Text(L10n.text("自动录制"))
                    .font(.system(size: 23, weight: .semibold))
                    .foregroundStyle(TalkTuckTheme.ink)
                Text(L10n.format("这些会议软件和网页版会议开始用麦克风时，TalkTuck 会在屏幕右上角弹出提醒，{0} 秒不操作自动开始；结束时同样提醒，{0} 秒不操作自动结束。", promptCountdownSecondsText))
                    .font(AppTypography.secondary)
                    .foregroundStyle(TalkTuckTheme.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 34).padding(.top, 26).padding(.bottom, 16)

            Divider().overlay(TalkTuckTheme.border)

            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    masterCard
                    appsCard
                    browsersCard
                    timingCard
                    notesCard
                }
                .padding(.horizontal, 34).padding(.top, 20).padding(.bottom, 28)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .background(TalkTuckTheme.window)
        }
        .background(TalkTuckTheme.window)
        .tint(TalkTuckTheme.accent)
        .focusEffectDisabled()
        .onAppear { screenCaptureGranted = CGPreflightScreenCaptureAccess() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            screenCaptureGranted = CGPreflightScreenCaptureAccess()
        }
        .onChange(of: service.enabled) { _, enabled in
            guard enabled, !CGPreflightScreenCaptureAccess() else { return }
            _ = CGRequestScreenCaptureAccess()
            screenCaptureGranted = CGPreflightScreenCaptureAccess()
        }
    }

    // MARK: 总开关

    private var masterCard: some View {
        TalkTuckCard(spacing: 14) {
            HStack(alignment: .top, spacing: 14) {
                Image(systemName: "record.circle")
                    .font(.system(size: 19))
                    .foregroundStyle(TalkTuckTheme.accent)
                    .frame(width: 44, height: 44)
                    .background(TalkTuckTheme.accent.opacity(0.08), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                VStack(alignment: .leading, spacing: 6) {
                    Text(L10n.text("开启自动录制")).font(AppTypography.heading)
                    Text(L10n.format("开启后，会议开始和结束会在屏幕右上角提醒你，{0} 秒不操作自动确认；不抢焦点，也不打断会议。", promptCountdownSecondsText))
                        .font(AppTypography.secondary)
                        .foregroundStyle(TalkTuckTheme.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 12)
                Toggle("", isOn: Binding(get: { service.enabled }, set: { service.setEnabled($0) }))
                    .labelsHidden().toggleStyle(.switch).tint(TalkTuckTheme.positive)
                    .accessibilityLabel(L10n.text("启用自动录制"))
                    .accessibilityIdentifier("auto-record-master-toggle")
            }
            Divider().overlay(TalkTuckTheme.border.opacity(0.7))
            HStack(spacing: 12) {
                statusPill
                Spacer(minLength: 8)
                if let trigger = service.lastTrigger {
                    Text(L10n.format("最近触发：{0}", trigger.formatted(Date.FormatStyle(date: .omitted, time: .shortened).locale(L10n.locale))))
                        .font(AppTypography.secondary)
                        .foregroundStyle(TalkTuckTheme.muted)
                }
            }
            if let message = service.lastMessage {
                Text(message).font(AppTypography.secondary).foregroundStyle(TalkTuckTheme.muted)
            }
        }
    }

    /// 状态胶囊：空闲为苔绿、录音为实心绿、被拦住为琥珀，一眼看得出现在在不在监听。
    private var statusPill: some View {
        let tint = statusTint
        return HStack(spacing: 8) {
            Circle().fill(tint.dot).frame(width: 8, height: 8)
            Text(service.statusText)
                .font(AppTypography.secondary.weight(.medium))
                .foregroundStyle(tint.text)
                .lineLimit(1)
                .accessibilityIdentifier("auto-record-status")
        }
        .padding(.horizontal, 12).padding(.vertical, 6)
        .background(tint.background, in: Capsule())
        .overlay(Capsule().stroke(tint.border, lineWidth: 1))
        .fixedSize(horizontal: true, vertical: false)
    }

    private var statusTint: (dot: Color, text: Color, background: Color, border: Color) {
        switch service.stage {
        case .off:
            return (TalkTuckTheme.muted.opacity(0.6), TalkTuckTheme.muted, TalkTuckTheme.quiet, TalkTuckTheme.border.opacity(0.7))
        case .idle:
            return (TalkTuckTheme.positive, TalkTuckTheme.highlightInk, TalkTuckTheme.highlight, TalkTuckTheme.positive.opacity(0.25))
        case .pending:
            return (TalkTuckTheme.warning, TalkTuckTheme.warning, TalkTuckTheme.warning.opacity(0.12), TalkTuckTheme.warning.opacity(0.3))
        case .prompting, .recording:
            return (TalkTuckTheme.onActiveBadge, TalkTuckTheme.onActiveBadge, TalkTuckTheme.activeBadge, .clear)
        case .blocked:
            return (TalkTuckTheme.warning, TalkTuckTheme.warning, TalkTuckTheme.warning.opacity(0.12), TalkTuckTheme.warning.opacity(0.3))
        }
    }

    // MARK: 应用列表

    /// 已安装的排在前面（同一组内保持清单顺序）。
    private var sortedApps: [AutoRecordMeetingApp] {
        AutoRecordMeetingApp.catalog.enumerated()
            .sorted { lhs, rhs in
                if lhs.element.installed != rhs.element.installed { return lhs.element.installed }
                return lhs.offset < rhs.offset
            }
            .map(\.element)
    }

    private var appsCard: some View {
        let apps = sortedApps
        return TalkTuckCard(spacing: 12) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(L10n.text("监听的软件")).font(AppTypography.heading)
                    Spacer(minLength: 8)
                    Text(L10n.format("已选 {0} / {1}", String(service.enabledAppIDs.count), String(AutoRecordMeetingApp.catalog.count)))
                        .font(AppTypography.secondary)
                        .foregroundStyle(TalkTuckTheme.muted)
                }
                Text(L10n.text("判据是这个软件真正开始占用麦克风，只是打开窗口不会触发。"))
                    .font(AppTypography.secondary)
                    .foregroundStyle(TalkTuckTheme.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            LazyVGrid(columns: appColumns, alignment: .leading, spacing: 8) {
                ForEach(apps) { app in appTile(app) }
            }
            if apps.contains(where: { !$0.installed }) {
                Text(L10n.text("未安装的软件可以先勾选，装好并开始使用麦克风后就会生效。"))
                    .font(.system(size: 12))
                    .foregroundStyle(TalkTuckTheme.muted.opacity(0.9))
            }
        }
    }

    private func appTile(_ app: AutoRecordMeetingApp) -> some View {
        let enabled = service.isAppEnabled(app)
        let live = service.activeApps.contains(app)
        return HStack(spacing: 10) {
            iconView(app, enabled: enabled)
            Text(app.name)
                .font(AppTypography.body)
                .foregroundStyle(TalkTuckTheme.ink)
                .lineLimit(1)
            if live { liveTag }
            Spacer(minLength: 6)
            if !app.installed {
                Text(L10n.text("未安装"))
                    .font(.system(size: 11))
                    .foregroundStyle(TalkTuckTheme.muted)
                    .lineLimit(1).fixedSize()
            }
            Toggle("", isOn: Binding(get: { service.isAppEnabled(app) }, set: { service.setApp(app, enabled: $0) }))
                .labelsHidden().toggleStyle(.switch).tint(TalkTuckTheme.positive)
                .disabled(!service.enabled)
                .accessibilityLabel(app.name)
                .accessibilityIdentifier("auto-record-app-" + app.id)
        }
        .padding(.horizontal, 12).padding(.vertical, 5)
        .background(TalkTuckTheme.quiet.opacity(enabled ? 1 : 0.5), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
            .stroke(enabled ? TalkTuckTheme.positive.opacity(0.32) : TalkTuckTheme.border.opacity(0.55), lineWidth: 1))
        .opacity(service.enabled ? (app.installed ? 1 : 0.72) : 0.5)
        .help(app.bundleIDs.joined(separator: " · "))
    }

    private var liveTag: some View {
        Text(L10n.text("正在用麦克风"))
            .font(.system(size: 10, weight: .bold))
            .foregroundStyle(TalkTuckTheme.onActiveBadge)
            .padding(.horizontal, 7).padding(.vertical, 2)
            .background(TalkTuckTheme.activeBadge, in: Capsule())
            .fixedSize()
    }

    @ViewBuilder
    private func iconView(_ app: AutoRecordMeetingApp, enabled: Bool) -> some View {
        if let icon = app.icon {
            Image(nsImage: icon).resizable().interpolation(.high).frame(width: 28, height: 28)
        } else {
            Image(systemName: app.symbol)
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(enabled ? TalkTuckTheme.ink : TalkTuckTheme.muted)
                .frame(width: 28, height: 28)
                .background(TalkTuckTheme.selection.opacity(enabled ? 1 : 0.55), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
    }

    // MARK: 网页版会议

    /// 已安装的排在前面（同一组内保持清单顺序）。
    private var sortedBrowsers: [AutoRecordBrowser] {
        AutoRecordBrowser.catalog.enumerated()
            .sorted { lhs, rhs in
                if lhs.element.installed != rhs.element.installed { return lhs.element.installed }
                return lhs.offset < rhs.offset
            }
            .map(\.element)
    }

    private var browsersCard: some View {
        let browsers = sortedBrowsers
        return TalkTuckCard(spacing: 12) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(L10n.text("网页版会议")).font(AppTypography.heading)
                    Spacer(minLength: 8)
                    Text(L10n.format("已选 {0} / {1}", String(service.enabledBrowserIDs.count), String(AutoRecordBrowser.catalog.count)))
                        .font(AppTypography.secondary)
                        .foregroundStyle(TalkTuckTheme.muted)
                }
                Text(L10n.text("浏览器里开网页版会议，只有这个浏览器正在占用麦克风、且窗口标题出现会议名称时才会提醒。"))
                    .font(AppTypography.secondary)
                    .foregroundStyle(TalkTuckTheme.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            LazyVGrid(columns: appColumns, alignment: .leading, spacing: 8) {
                ForEach(browsers) { browser in browserTile(browser) }
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(L10n.text("支持网页版：腾讯会议、飞书、钉钉会议、Zoom、Microsoft Teams。"))
                if browsers.contains(where: { !$0.installed }) {
                    Text(L10n.text("未安装的浏览器可以先勾选，装好后生效。"))
                }
            }
            .font(.system(size: 12))
            .foregroundStyle(TalkTuckTheme.muted.opacity(0.9))
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func browserTile(_ browser: AutoRecordBrowser) -> some View {
        let enabled = service.isBrowserEnabled(browser)
        let live = service.activeBrowserIDs.contains(browser.id)
        return HStack(spacing: 10) {
            browserIconView(browser, enabled: enabled)
            Text(browser.name)
                .font(AppTypography.body)
                .foregroundStyle(TalkTuckTheme.ink)
                .lineLimit(1)
            if live {
                liveTag
            }
            Spacer(minLength: 6)
            if !browser.installed {
                Text(L10n.text("未安装"))
                    .font(.system(size: 11))
                    .foregroundStyle(TalkTuckTheme.muted)
                    .lineLimit(1).fixedSize()
            }
            Toggle("", isOn: Binding(get: { service.isBrowserEnabled(browser) }, set: { service.setBrowser(browser, enabled: $0) }))
                .labelsHidden().toggleStyle(.switch).tint(TalkTuckTheme.positive)
                .disabled(!service.enabled)
                .accessibilityLabel(browser.name)
                .accessibilityIdentifier("auto-record-browser-" + browser.id)
        }
        .padding(.horizontal, 12).padding(.vertical, 5)
        .background(TalkTuckTheme.quiet.opacity(enabled ? 1 : 0.5), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
            .stroke(enabled ? TalkTuckTheme.positive.opacity(0.32) : TalkTuckTheme.border.opacity(0.55), lineWidth: 1))
        .opacity(service.enabled ? (browser.installed ? 1 : 0.72) : 0.5)
        .help(browser.bundleIDs.joined(separator: " · "))
    }

    @ViewBuilder
    private func browserIconView(_ browser: AutoRecordBrowser, enabled: Bool) -> some View {
        if let icon = browser.icon {
            Image(nsImage: icon).resizable().interpolation(.high).frame(width: 28, height: 28)
        } else {
            Image(systemName: browser.symbol)
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(enabled ? TalkTuckTheme.ink : TalkTuckTheme.muted)
                .frame(width: 28, height: 28)
                .background(TalkTuckTheme.selection.opacity(enabled ? 1 : 0.55), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
    }

    // MARK: 提醒时机

    private var promptCountdownSecondsText: String { String(Int(service.promptCountdown)) }

    private var timingCard: some View {
        TalkTuckCard(spacing: 14) {
            Text(L10n.text("提醒时机")).font(AppTypography.heading)
            HStack(alignment: .top, spacing: 24) {
                timingColumn(
                    title: L10n.text("延迟开始"),
                    detail: L10n.text("检测到会议占用麦克风后先等一会再提醒，避免试麦时误弹。"),
                    items: [(L10n.text("立即"), 0.0), (L10n.text("3 秒"), 3.0), (L10n.text("5 秒"), 5.0), (L10n.text("10 秒"), 10.0)],
                    selection: Binding(get: { service.startDelay }, set: { service.startDelay = $0 })
                )
                Rectangle().fill(TalkTuckTheme.border.opacity(0.6)).frame(width: 1).padding(.vertical, 2)
                timingColumn(
                    title: L10n.text("延迟结束"),
                    detail: L10n.text("会议结束后先等一会再提醒，避免会议中途断开重连反复弹提醒。"),
                    items: [(L10n.text("立即"), 0.0), (L10n.text("3 秒"), 3.0), (L10n.text("5 秒"), 5.0), (L10n.text("10 秒"), 10.0)],
                    selection: Binding(get: { service.stopDelay }, set: { service.stopDelay = $0 })
                )
            }
            Divider().overlay(TalkTuckTheme.border.opacity(0.7))
            HStack(alignment: .center, spacing: 24) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(L10n.text("提醒停留")).font(AppTypography.body)
                    Text(L10n.text("弹窗倒计时结束后，没操作会自动开始或结束录音；期间可以点「忽略」「继续录制」或关闭，按你的选择来。"))
                        .font(AppTypography.secondary)
                        .foregroundStyle(TalkTuckTheme.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                TalkTuckSegmentedPicker(
                    items: [(L10n.text("3 秒"), 3.0), (L10n.text("5 秒"), 5.0), (L10n.text("10 秒"), 10.0)],
                    selection: Binding(get: { service.promptCountdown }, set: { service.promptCountdown = $0 })
                )
                .frame(width: 260)
                .accessibilityIdentifier("auto-record-prompt-countdown")
            }
        }
        .disabled(!service.enabled)
        .opacity(service.enabled ? 1 : 0.55)
    }

    private func timingColumn(title: String, detail: String, items: [(String, Double)], selection: Binding<Double>) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(AppTypography.body)
            Text(detail)
                .font(AppTypography.secondary).foregroundStyle(TalkTuckTheme.muted)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            TalkTuckSegmentedPicker(items: items, selection: selection).padding(.top, 4)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: 说明与权限

    private var notesCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            if !screenCaptureGranted {
                TalkTuckInfo(text: L10n.text("没有系统音频录制权限时，自动录音只能录到麦克风。到系统设置里允许 TalkTuck 录制屏幕与系统音频，才能同时录到对方的声音。"), warning: true)
                Button(L10n.text("打开屏幕录制权限设置")) { openScreenCaptureSettings() }
                    .buttonStyle(TalkTuckSecondaryButtonStyle())
            }
            TalkTuckInfo(text: L10n.text("录音会在菜单栏显示状态。会议里录的是别人的声音，开始前请确认对方知情。"))
        }
    }

    private func openScreenCaptureSettings() {
        _ = CGRequestScreenCaptureAccess()
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
        screenCaptureGranted = CGPreflightScreenCaptureAccess()
    }
}
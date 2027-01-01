import SwiftUI
import AppKit

/// Recording and final-transcript reading surface.
struct RecordingCanvasView: View {
    @ObservedObject private var appLanguage = AppLanguage.shared
    @ObservedObject var state: AppState
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if state.isViewingRecording && (state.compactRecordingUI || !state.liveEnabled) {
                VStack(alignment: .leading, spacing: 16) {
                    Text(L10n.text(state.paused ? "录音已暂停" : state.compactRecordingUI ? "后台录音中" : "正在录音")).font(AppTypography.heading).padding(.bottom, 6)
                    Text(L10n.text(state.deferredTranscriptionReason ?? (state.liveEnabled ? "实时识别继续运行。可展开正文查看最新文字。" : "实时字幕暂不可用，停止并保存后将继续处理转录。")))
                        .font(.system(size: 14)).foregroundStyle(TalkTuckTheme.muted)
                    if state.mainWindowVisible && state.liveEnabled {
                        Button(L10n.text("展开实时正文")) { state.expandedRealtime = true }
                    }
                }.padding(.horizontal, 20).padding(.top, 44).padding(.bottom, 20).frame(maxWidth: .infinity, minHeight: 180, alignment: .topLeading)
                    .background(TalkTuckTheme.quiet, in: RoundedRectangle(cornerRadius: 12))
                    .padding(.top, 22).help(L10n.text("录音状态也可从菜单栏查看，随时暂停或停止。"))
                Spacer(minLength: 0)
            } else {
                TranscriptTimelineView(state: state).frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(TalkTuckTheme.surface, in: RoundedRectangle(cornerRadius: 12))
            }

        }
    }

    private static func readableSummary(_ value: String) -> String {
        guard value.range(of: #"(?i)<(?:p|div|h[1-6]|ul|li|br)\b"#, options: .regularExpression) != nil else { return value }
        return value.replacingOccurrences(of: #"(?i)<br\s*/?>|</(?:p|div|h[1-6]|li)>"#, with: "\n", options: .regularExpression)
            .replacingOccurrences(of: #"<[^>]*>"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: "&nbsp;", with: " ")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&amp;", with: "&")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
struct RecordingDeliveryView: View {
    @ObservedObject private var appLanguage = AppLanguage.shared
    @ObservedObject var state: AppState
    @Environment(\.dismiss) private var dismiss
    @State private var copied = false
    @State private var showingConnections = false

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            TalkTuckPageHeader(title: L10n.text("导出与交付"), subtitle: state.title) {
                Button(L10n.text("完成")) { dismiss() }.keyboardShortcut(.cancelAction)
            }
            VStack(alignment: .leading, spacing: 18) {
                exportGroup(L10n.text("文字")) {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 8) {
                            Button(L10n.text(copied ? "已复制正文" : "复制正文")) { copy(state.text); copied = true }
                                .disabled(state.text.isEmpty)
                            Button(L10n.text("复制 Markdown")) { copy(state.markdown) }
                                .disabled(state.text.isEmpty)
                        }
                        HStack(spacing: 8) {
                            Button(L10n.text("TXT 文字稿")) { state.export(kind: "文本") }
                            Button(L10n.text("Markdown 文稿")) { state.export(kind: "Markdown") }
                            Button(L10n.text("JSON 数据")) { state.export(kind: "JSON") }
                            Button(L10n.text("原始 SRT 字幕")) { state.export(kind: "字幕") }
                                .disabled(state.current?.subtitles.isEmpty ?? true)
                        }
                    }
                }
                Divider().overlay(TalkTuckTheme.border.opacity(0.8))
                exportGroup(L10n.text("音频")) {
                    VStack(alignment: .leading, spacing: 8) {
                        ViewThatFits(in: .horizontal) {
                            HStack(spacing: 8) { audioActions }
                            VStack(alignment: .leading, spacing: 8) { audioActions }
                        }
                        audioStatus
                    }
                }
                Divider().overlay(TalkTuckTheme.border.opacity(0.8))
                exportGroup(L10n.text("在线文档")) {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 8) {
                            ForEach(PersonalDestination.allCases) { destination in
                                Button(destination.rawValue) { send(to: destination) }
                                    .disabled(state.syncing)
                            }
                        }
                        syncStatus
                    }
                }
            }
        }
        .padding(28)
        .frame(width: 620, alignment: .leading)
        .font(AppTypography.body)
        .buttonStyle(TalkTuckSecondaryButtonStyle())
        .tint(TalkTuckTheme.accent)
        .task { await state.feishuAccount.checkMinutesSetup() }
        .sheet(isPresented: $showingConnections) { ConnectionsView(state: state) }
    }

    private func exportGroup<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.system(size: 12, weight: .semibold)).foregroundStyle(TalkTuckTheme.muted)
            content()
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private var audioActions: some View {
        Button(L10n.text("导出全部音频…")) { state.exportAudio() }
            .disabled(state.locked || state.current?.audioFiles.isEmpty != false)
        if let url = state.minutesURL {
            Link(L10n.text("打开飞书妙记"), destination: url)
        } else if state.feishuAccount.minutesReady {
            Button(L10n.text(state.minutesExporting ? "正在导出到飞书妙记…" : "导出到飞书妙记")) { state.exportToFeishuMinutes() }
                .buttonStyle(TalkTuckPrimaryButtonStyle(showsProgress: state.minutesExporting))
                .disabled(state.minutesExporting || state.locked || state.syncing || state.feishuMinutesPreflightIssue != nil)
        } else {
            Button(L10n.text("配置飞书妙记…")) {
                state.selectConnectorExportSection(.feishuMinutes)
                showingConnections = true
            }.disabled(state.feishuAccount.busy)
        }
    }

    @ViewBuilder private var audioStatus: some View {
        if state.minutesExporting {
            if !state.minutesStatus.isEmpty {
                statusLine(L10n.text(state.minutesStatus), color: TalkTuckTheme.muted)
            }
        } else if let issue = state.feishuMinutesPreflightIssue {
            statusLine(L10n.text(issue), color: TalkTuckTheme.warning, symbol: "exclamationmark.triangle")
        } else if state.minutesURL == nil, let feedback = state.minutesFeedback, !feedback.isEmpty {
            statusLine(L10n.text(feedback), color: TalkTuckTheme.warning, symbol: "exclamationmark.triangle")
        } else if state.minutesURL != nil, !state.minutesStatus.isEmpty {
            statusLine(L10n.text(state.minutesStatus), color: TalkTuckTheme.positive, symbol: "checkmark.circle")
        }
    }

    @ViewBuilder private var syncStatus: some View {
        if state.syncing {
            statusLine(L10n.text(state.syncStatus.isEmpty ? "正在发送…" : state.syncStatus), color: TalkTuckTheme.muted)
        } else if !state.syncStatus.isEmpty {
            if let url = state.remoteURL {
                HStack(spacing: 8) {
                    statusLine(L10n.text(state.syncStatus), color: TalkTuckTheme.positive, symbol: "checkmark.circle")
                    Link(L10n.text("打开文档"), destination: url)
                }
            } else if let feedback = state.syncFeedback, !feedback.isEmpty {
                statusLine(L10n.text(feedback), color: TalkTuckTheme.warning, symbol: "exclamationmark.triangle")
            } else {
                statusLine(L10n.text(state.syncStatus), color: TalkTuckTheme.warning, symbol: "exclamationmark.triangle")
            }
        } else if !state.canSyncFinalTranscript {
            statusLine(L10n.text("转录完成后可发送。"), color: TalkTuckTheme.muted)
        }
    }

    private func statusLine(_ text: String, color: Color, symbol: String? = nil) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            if let symbol { Image(systemName: symbol).font(.system(size: 11)) }
            Text(text).font(AppTypography.secondary).foregroundStyle(color)
                .lineLimit(3).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func send(to destination: PersonalDestination) {
        state.syncDestination = destination
        let ready: Bool
        switch destination {
        case .dingtalk: ready = state.dingTalkAccount.connected
        case .feishu: ready = state.feishuAccount.connected
        case .wecom: ready = state.weComAccount.connected
        case .notion: ready = state.notionAccount.connected
        }
        if ready {
            state.syncMeeting()
        } else {
            if let section = ConnectorExportSection(destination: destination) {
                state.selectConnectorExportSection(section)
            }
            showingConnections = true
        }
    }

    private func copy(_ value: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(value, forType: .string)
    }
}

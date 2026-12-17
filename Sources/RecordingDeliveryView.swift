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
                        .font(.system(size: 14)).foregroundStyle(.secondary)
                    if state.mainWindowVisible && state.liveEnabled {
                        Button(L10n.text("展开实时正文")) { state.expandedRealtime = true }
                    }
                }.padding(.horizontal, 20).padding(.top, 44).padding(.bottom, 20).frame(maxWidth: .infinity, minHeight: 180, alignment: .topLeading)
                    .background(TalkTuckTheme.quiet, in: RoundedRectangle(cornerRadius: 12))
                    .padding(.top, 22).help(L10n.text("录音状态也可从菜单栏查看，随时暂停或停止。"))
                Spacer(minLength: 0)
            } else {
                if let summary = state.current?.summary, !summary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    DisclosureGroup(L10n.text("摘要")) {
                        ScrollView {
                            Text(Self.readableSummary(summary)).textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }.frame(maxHeight: 180)
                    }.padding(12).background(TalkTuckTheme.quiet, in: RoundedRectangle(cornerRadius: 10))
                }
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
    @State private var reviewingSync = false
    @State private var copied = false
    @State private var agentPromptCopied = false
    @State private var showingAgentScope = false
    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            TalkTuckPageHeader(title: L10n.text("导出与交付"), subtitle: state.title + (state.text.isEmpty ? "" : " · " + L10n.text("转录已保存"))) {
                Button(L10n.text("完成")) { dismiss() }
                    .keyboardShortcut(showingAgentScope ? nil : .cancelAction)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    TalkTuckCard {
                        VStack(alignment: .leading, spacing: 16) {
                        Text(L10n.text("文字与音频")).font(AppTypography.heading)
                        VStack(alignment: .leading, spacing: 14) {
                            HStack {
                                Button(L10n.text(copied ? "已复制正文" : "复制正文")) { copy(state.text); copied = true }.buttonStyle(TalkTuckPrimaryButtonStyle()).disabled(state.text.isEmpty)
                                Button(L10n.text("复制 Markdown")) { copy(state.markdown) }.disabled(state.text.isEmpty)
                            }
                            HStack {
                                ForEach(["文本", "Markdown", "JSON", "字幕"], id: \.self) { kind in
                                    Button(L10n.text(kind == "字幕" ? "原始 SRT" : kind == "文本" ? "TXT" : kind)) { state.export(kind: kind) }
                                        .disabled(kind == "字幕" && (state.current?.subtitles.isEmpty ?? true))
                                }
                                Button(L10n.text("全部音频")) { state.exportAudio() }.fixedSize().disabled(state.locked || state.current?.audioFiles.isEmpty != false)
                            }
                            if state.current?.originalRecognitionCandidates.isEmpty == false {
                                Button(L10n.text("导出原始识别候选")) { state.export(kind: "原始识别候选") }
                            }
                            Text(L10n.text("JSON包含时间、分段、发言人及本机音频路径；原始SRT保留识别时的文字，人工校正不会改写它。"))
                                .font(AppTypography.secondary).foregroundStyle(.secondary)
                        }.frame(maxWidth: .infinity, alignment: .leading)
                        }.frame(maxWidth: .infinity, minHeight: 186, alignment: .topLeading)
                    }
                    TalkTuckCard {
                        VStack(alignment: .leading, spacing: 16) {
                        Text(L10n.text("同步到个人工作区")).font(AppTypography.heading)
                        VStack(alignment: .leading, spacing: 12) {
                            Text(L10n.text("钉钉 · 飞书 · Notion。预览内容后保存到已连接账号，音频保留在本机。"))
                            Button(L10n.text("预览并同步…")) { reviewingSync = true }.buttonStyle(TalkTuckPrimaryButtonStyle()).disabled(!state.canSyncFinalTranscript)
                            if !state.canSyncFinalTranscript { Text(L10n.text("等待转录任务完成后可同步。")).font(AppTypography.secondary).foregroundStyle(.secondary) }
                            if !state.syncStatus.isEmpty { Text(L10n.text(state.syncStatus)).font(AppTypography.secondary) }
                            if let url = state.remoteURL { Link("打开同步结果", destination: url) }
                        }.frame(maxWidth: .infinity, alignment: .leading)
                        }.frame(maxWidth: .infinity, minHeight: 122, alignment: .topLeading)
                    }
                    TalkTuckCard(quiet: true) {
                        VStack(alignment: .leading, spacing: 16) {
                        HStack {
                            Text(L10n.text("交给本机 Agent")).font(AppTypography.heading)
                            Spacer()
                            Button { showingAgentScope = true } label: { Image(systemName: "info.circle") }
                                .buttonStyle(.plain).foregroundStyle(TalkTuckTheme.muted)
                                .accessibilityLabel(L10n.text("数据目录与读取范围"))
                                .popover(isPresented: $showingAgentScope) {
                                    VStack(alignment: .leading, spacing: 16) {
                                        HStack {
                                            Text(L10n.text("数据目录与读取范围")).font(AppTypography.heading)
                                            Spacer()
                                            Button(L10n.text("关闭")) { showingAgentScope = false }
                                                .keyboardShortcut(.cancelAction)
                                        }
                                        Text(state.agentDataURL.path).font(AppTypography.secondary).textSelection(.enabled)
                                        Text(L10n.text("只读接入，无需登录。默认读取定稿；实时草稿须显式请求。外部工具可以自行总结、问答或处理音频。"))
                                            .font(AppTypography.secondary).foregroundStyle(.secondary)
                                    }.padding(20).frame(width: 420)
                                }
                        }
                        VStack(alignment: .leading, spacing: 12) {
                            Text(L10n.text("直接读文件，或通过 CLI / MCP 读取定稿与录音信息。"))
                                .font(AppTypography.secondary).foregroundStyle(.secondary)
                            HStack {
                                Button(L10n.text(agentPromptCopied ? "已复制接入提示词" : "复制接入提示词")) { agentPromptCopied = state.copyAgentPrompt() }
                                Button(L10n.text("打开数据目录")) { state.revealAgentData() }
                            }
                            if let issue = state.agentPublicationError { Text(L10n.text(issue)).foregroundStyle(.orange) }
                            if let issue = state.agentSetupIssue { Text(L10n.text(issue)).foregroundStyle(.orange) }
                        }.frame(maxWidth: .infinity, alignment: .leading)
                        }.frame(maxWidth: .infinity, minHeight: 115, alignment: .topLeading)
                    }
                }
            }
        }.padding(28).frame(width: 720, height: 740).font(AppTypography.body)
            .buttonStyle(TalkTuckSecondaryButtonStyle()).tint(TalkTuckTheme.accent)
            .sheet(isPresented: $reviewingSync) { SyncReviewView(state: state, close: { reviewingSync = false }) }
    }
    private func copy(_ value: String) { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(value, forType: .string) }
}

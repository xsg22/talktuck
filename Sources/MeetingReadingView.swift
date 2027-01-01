import SwiftUI

enum MeetingReadingTab: String, Hashable {
    case transcript, summary
}

/// 录音详情阅读区：沿用 TalkTuck iPhone 详情页的交互——
/// 「转写 [本机/云端] | AI 总结」分段切换，转写页底部常驻紧凑播放条，
/// AI 总结页展示从 iPhone 同步来的信息图（图片）/ 脑图卡片与结构化正文。
struct MeetingReadingView: View {
    @ObservedObject private var appLanguage = AppLanguage.shared
    @ObservedObject var state: AppState
    @State private var tab: MeetingReadingTab
    @State private var visualTab: VisualTab
    /// 记住当前详情所属的录音；切换录音（或开始续录）时回到「转写」。
    @State private var tabOwner: UUID?

    init(state: AppState) {
        self.state = state
        let env = ProcessInfo.processInfo.environment
        _tab = State(initialValue: env["TALKTUCK_PREVIEW_DETAIL_TAB"] == "summary" ? .summary : .transcript)
        _visualTab = State(initialValue: env["TALKTUCK_PREVIEW_VISUAL_TAB"] == "mindmap" ? .mindmap : .picture)
    }

    private var previewDefaultTab: MeetingReadingTab {
        ProcessInfo.processInfo.environment["TALKTUCK_PREVIEW_DETAIL_TAB"] == "summary" ? .summary : .transcript
    }

    var body: some View {
        VStack(spacing: 0) {
            if state.isViewingRecording {
                RecordingTransportView(state: state).padding(.bottom, 14)
                RecordingCanvasView(state: state)
            } else {
                detailTabs.padding(.bottom, 14)
                Group {
                    if tab == .summary {
                        SummaryReadingView(state: state, initialVisualTab: visualTab)
                    } else {
                        RecordingCanvasView(state: state)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .overlay(alignment: .bottom) {
                    if state.audio != nil {
                        CompactPlaybackBar(state: state)
                            .frame(maxWidth: 460)
                            .frame(maxWidth: .infinity)
                            .padding(.horizontal, 20)
                            .padding(.bottom, 14)
                            .transition(.move(edge: .bottom).combined(with: .opacity))
                    }
                }
                if state.audio == nil && state.current?.audioRemoved == true {
                    TranscriptAudioRemovedFooter().padding(.top, 8)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onChange(of: state.selection) { _, id in
            guard tabOwner != id else { return }
            tabOwner = id
            tab = previewDefaultTab
        }
        .onChange(of: state.recording) { _, recording in
            if recording { tab = .transcript }
        }
        .onAppear { if tabOwner == nil { tabOwner = state.selection } }
    }

    private var isCloudTranscript: Bool {
        state.current?.transcriptOrigin == .remote
    }

    /// 与 iPhone `resultTabs` 相同的双段胶囊：选中段白底描边，转写旁带来源角标。
    private var detailTabs: some View {
        HStack(spacing: 5) {
            segment(.transcript, title: L10n.text("转写"), showsSourceBadge: true, identifier: "result-tab-2")
            segment(.summary, title: L10n.text("AI 总结"), showsSourceBadge: false, identifier: "result-tab-0")
        }
        .padding(.horizontal, 3)
        .background(TalkTuckTheme.quiet, in: Capsule())
        .overlay(Capsule().stroke(TalkTuckTheme.border, lineWidth: 0.75))
        .frame(maxWidth: 420)
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("result-tabs")
    }

    private func segment(_ value: MeetingReadingTab, title: String, showsSourceBadge: Bool, identifier: String) -> some View {
        let selected = tab == value
        return Button {
            tab = value
        } label: {
            HStack(spacing: 6) {
                Text(title)
                    .font(.system(size: 13.5, weight: selected ? .semibold : .medium))
                    .foregroundStyle(selected ? TalkTuckTheme.ink : TalkTuckTheme.quietInk)
                if showsSourceBadge {
                    let cloud = isCloudTranscript
                    let badgeTint = cloud ? TalkTuckTheme.positive : TalkTuckTheme.muted
                    Text(cloud ? L10n.text("云端") : L10n.text("本机"))
                        .font(.system(size: 10.5, weight: .bold))
                        .foregroundStyle(badgeTint)
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(badgeTint.opacity(0.11), in: Capsule())
                        .accessibilityIdentifier("transcript-source-badge")
                }
            }
            .frame(maxWidth: .infinity, minHeight: 34)
            .background(selected ? TalkTuckTheme.raised : Color.clear, in: Capsule())
            .overlay {
                if selected { Capsule().strokeBorder(TalkTuckTheme.border).allowsHitTesting(false) }
            }
            .frame(minHeight: 40)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier(identifier)
    }
}

/// AI 总结页：优先展示信息图/脑图与结构化正文；没有总结时可直接用当前启用的文本模型生成。
struct SummaryReadingView: View {
    @ObservedObject private var appLanguage = AppLanguage.shared
    @ObservedObject var state: AppState
    let initialVisualTab: VisualTab
    @State private var generating = false
    @State private var generationNotice = ""
    @State private var generationError: String?
    @State private var generationTask: Task<Void, Never>?
    @State private var generationToken: UUID?

    var body: some View {
        ScrollView {
            if let record = state.current {
                VStack(alignment: .leading, spacing: 14) {
                    content(for: record)
                }
                .frame(maxWidth: 720, alignment: .leading)
                .frame(maxWidth: .infinity, alignment: .top)
                .padding(.horizontal, 6)
                .padding(.top, 6)
                .padding(.bottom, 112)
            } else {
                Color.clear
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(TalkTuckTheme.surface, in: RoundedRectangle(cornerRadius: 12))
        .accessibilityIdentifier("summary-tab")
        .onChange(of: state.selection) { _, _ in cancelGeneration() }
        .onDisappear { cancelGeneration() }
    }

    @ViewBuilder private func content(for record: MeetingRecord) -> some View {
        if let visual = record.visualSummary {
            summaryToolbar(for: record)
            SummaryVisualPanelMac(template: visual.template, summary: visual,
                                  heading: SyncedSummaryLabel.heading(model: record.summaryModel ?? visual.model,
                                                                      onDevice: record.summaryFormat == "markdown"),
                                  source: SyncedSummaryLabel.sourceName(record.summarySource ?? visual.source),
                                  initialVisualTab: initialVisualTab)
        } else if let summary = record.summary?.trimmingCharacters(in: .whitespacesAndNewlines), !summary.isEmpty {
            summaryToolbar(for: record)
            LegacySummaryReaderMac(record: record, summary: summary)
        } else if record.status == .transcribing || (state.busy && state.selection == state.transcriptionRecordingID) {
            emptyState(icon: "sparkles", title: L10n.text("转写完成后可生成 AI 总结"),
                       detail: L10n.text("转写完成后，可用当前启用的文本模型为这条录音生成信息图、脑图和结构化总结。"),
                       showsProgress: true)
        } else if record.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            emptyState(icon: "sparkles", title: L10n.text("暂无 AI 总结"),
                       detail: L10n.text("先完成录音转写，再用当前启用的文本模型生成 AI 总结。"),
                       showsProgress: false)
        } else if generating {
            generatingState
        } else {
            summaryPrompt
        }
    }

    @ViewBuilder private var summaryPrompt: some View {
        VStack(spacing: 14) {
            Image(systemName: "sparkles")
                .font(.system(size: 24, weight: .semibold))
                .foregroundStyle(TalkTuckTheme.highlightInk)
                .frame(width: 62, height: 62)
                .background(TalkTuckTheme.highlight, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            Text(L10n.text("还没有 AI 总结")).font(.system(size: 16, weight: .semibold)).foregroundStyle(TalkTuckTheme.ink)
            if let active = TextModelSummaryRunner.activeModel() {
                Text(L10n.format("使用当前文本模型 {0} 为这条录音生成一页核心纪要和脑图。", active.displayName))
                    .font(.system(size: 13)).foregroundStyle(TalkTuckTheme.muted)
                    .multilineTextAlignment(.center).lineSpacing(3).frame(maxWidth: 380)
            } else {
                Text(L10n.text("尚未启用文本模型，请先在「设置 → 文本模型」中启用一个可用模型。"))
                    .font(.system(size: 13)).foregroundStyle(TalkTuckTheme.muted)
                    .multilineTextAlignment(.center).lineSpacing(3).frame(maxWidth: 380)
            }
            Button(L10n.text("生成 AI 总结")) {
                if let record = state.current { generate(record) }
            }
            .buttonStyle(TalkTuckPrimaryButtonStyle())
            .disabled(TextModelSummaryRunner.activeModel() == nil)
            .accessibilityIdentifier("summary-generate")
            if let generationError {
                Text(generationError)
                    .font(.system(size: 12)).foregroundStyle(TalkTuckTheme.recording)
                    .multilineTextAlignment(.center).frame(maxWidth: 420)
                    .accessibilityIdentifier("summary-error")
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 100)
        .accessibilityIdentifier("summary-empty-state")
    }

    private var generatingState: some View {
        VStack(spacing: 14) {
            ProgressView().controlSize(.regular)
            Text(generationNotice.isEmpty ? L10n.text("正在生成 AI 总结…") : generationNotice)
                .font(.system(size: 14, weight: .medium)).foregroundStyle(TalkTuckTheme.ink)
            Text(L10n.text("正在读取逐字稿并生成信息图、脑图与正文。"))
                .font(.system(size: 13)).foregroundStyle(TalkTuckTheme.muted)
            Button(L10n.text("取消")) { cancelGeneration() }
                .buttonStyle(TalkTuckSecondaryButtonStyle())
                .accessibilityIdentifier("summary-cancel")
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 110)
        .accessibilityIdentifier("summary-progress")
    }

    @ViewBuilder private func summaryToolbar(for record: MeetingRecord) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                if generating {
                    ProgressView().controlSize(.small)
                    Text(generationNotice.isEmpty ? L10n.text("正在重新生成 AI 总结…") : generationNotice)
                        .font(.system(size: 12)).foregroundStyle(TalkTuckTheme.muted).lineLimit(1)
                    Spacer(minLength: 8)
                    Button(L10n.text("取消")) { cancelGeneration() }
                        .buttonStyle(TalkTuckSecondaryButtonStyle())
                        .accessibilityIdentifier("summary-cancel")
                } else {
                    if let active = TextModelSummaryRunner.activeModel() {
                        Text(L10n.format("当前文本模型：{0}", active.displayName))
                            .font(.system(size: 12)).foregroundStyle(TalkTuckTheme.muted).lineLimit(1)
                    }
                    Spacer(minLength: 8)
                    Button(L10n.text("重新生成")) {
                        if let current = state.current, current.id == record.id { generate(current) }
                    }
                    .buttonStyle(TalkTuckSecondaryButtonStyle())
                    .disabled(TextModelSummaryRunner.activeModel() == nil)
                    .accessibilityIdentifier("summary-regenerate")
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if let generationError {
                Text(generationError)
                    .font(.system(size: 12)).foregroundStyle(TalkTuckTheme.recording)
                    .accessibilityIdentifier("summary-error")
            }
        }
    }

    private func generate(_ record: MeetingRecord) {
        guard !generating else { return }
        let targetID = record.id
        let expectedText = record.text
        let analyticsModel = TextModelSummaryRunner.activeModel()
        let analyticsProvider = analyticsModel?.analyticsProvider
        let analyticsKeyMode = analyticsModel?.analyticsKeyMode
        let token = UUID()
        generationToken = token
        generationError = nil
        generationNotice = "正在生成 AI 总结…"
        generating = true
        generationTask = Task { @MainActor in
            defer {
                if generationToken == token {
                    generating = false
                    generationTask = nil
                }
            }
            do {
                let result = try await TextModelSummaryRunner.generate(record: record) { message in
                    guard generationToken == token else { return }
                    generationNotice = message
                }
                try Task.checkCancellation()
                guard generationToken == token else { return }
                try state.saveGeneratedSummary(recordingID: targetID, result: result, expectedText: expectedText)
                generationNotice = ""
                var props: [String: Any] = ["feature": "ai_summary", "automatic": false]
                if let analyticsProvider { props["provider"] = analyticsProvider }
                if let analyticsKeyMode { props["key_mode"] = analyticsKeyMode }
                UsageAnalytics.shared.record("feature_use", props)
            } catch is CancellationError {
                if generationToken == token {
                    generationNotice = ""
                    var props: [String: Any] = ["feature": "ai_summary", "reason": "cancelled", "automatic": false]
                    if let analyticsProvider { props["provider"] = analyticsProvider }
                    if let analyticsKeyMode { props["key_mode"] = analyticsKeyMode }
                    UsageAnalytics.shared.record("feature_error", props)
                }
            } catch {
                if generationToken == token {
                    generationError = error.localizedDescription
                    var props: [String: Any] = [
                        "feature": "ai_summary",
                        "reason": KeyConfigAnalytics.featureErrorReason(error),
                        "automatic": false
                    ]
                    if let analyticsProvider { props["provider"] = analyticsProvider }
                    if let analyticsKeyMode { props["key_mode"] = analyticsKeyMode }
                    UsageAnalytics.shared.record("feature_error", props)
                }
            }
        }
    }

    private func cancelGeneration() {
        generationTask?.cancel()
        generationTask = nil
        generationToken = nil
        generating = false
        generationNotice = ""
    }

    private func emptyState(icon: String, title: String, detail: String, showsProgress: Bool) -> some View {
        VStack(spacing: 14) {
            if showsProgress {
                ProgressView().controlSize(.regular)
            } else {
                Image(systemName: icon)
                    .font(.system(size: 24, weight: .semibold))
                    .foregroundStyle(TalkTuckTheme.highlightInk)
                    .frame(width: 62, height: 62)
                    .background(TalkTuckTheme.highlight, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            }
            Text(title).font(.system(size: 16, weight: .semibold)).foregroundStyle(TalkTuckTheme.ink)
            Text(detail)
                .font(.system(size: 13))
                .foregroundStyle(TalkTuckTheme.muted)
                .multilineTextAlignment(.center)
                .lineSpacing(3)
                .frame(maxWidth: 360)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 110)
        .accessibilityIdentifier("summary-empty-state")
    }
}

// MARK: - 旧版文字摘要（只有 synced summary 文本，没有结构化信息图时）

struct LegacySummaryReaderMac: View {
    let record: MeetingRecord
    let summary: String

    private var heading: String {
        SyncedSummaryLabel.heading(model: record.summaryModel, onDevice: record.summaryFormat == "markdown")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 2) {
                Text(heading).font(.system(size: 16, weight: .semibold)).foregroundStyle(TalkTuckTheme.ink)
                if let source = SyncedSummaryLabel.sourceName(record.summarySource) {
                    Text(source).font(.system(size: 12)).foregroundStyle(TalkTuckTheme.muted)
                }
            }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
            VStack(alignment: .leading, spacing: 13) {
                ForEach(LegacySummaryBlock.parse(summary, markdown: record.summaryFormat == "markdown")) { block in
                    switch block.kind {
                    case .heading:
                        Text(block.text)
                            .font(.system(size: 18, weight: .bold))
                            .foregroundStyle(TalkTuckTheme.ink)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.top, 4)
                    case .bullet:
                        HStack(alignment: .top, spacing: 9) {
                            Circle().fill(TalkTuckTheme.muted).frame(width: 5, height: 5).padding(.top, 7)
                            Text(block.text)
                                .font(.system(size: 14.5))
                                .foregroundStyle(TalkTuckTheme.ink.opacity(0.9))
                                .lineSpacing(4)
                                .fixedSize(horizontal: false, vertical: true)
                                .textSelection(.enabled)
                        }
                    case .paragraph:
                        Text(block.text)
                            .font(.system(size: 14.5))
                            .foregroundStyle(TalkTuckTheme.ink.opacity(0.9))
                            .lineSpacing(4)
                            .fixedSize(horizontal: false, vertical: true)
                            .textSelection(.enabled)
                    }
                }
            }
            HStack(spacing: 6) {
                Image(systemName: "sparkles").font(.system(size: 10, weight: .semibold))
                Text(L10n.text("本内容由 AI 生成，仅供参考。")).font(.system(size: 11))
            }
            .foregroundStyle(TalkTuckTheme.muted)
            .padding(.top, 6)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityIdentifier("legacy-summary")
    }
}

struct LegacySummaryBlock: Identifiable {
    enum Kind { case heading, bullet, paragraph }
    let id: Int
    let kind: Kind
    let text: String

    private static func decode(_ text: String) -> String {
        var result = text
        let map: [(String, String)] = [
            ("&nbsp;", " "), ("&amp;", "&"), ("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""),
            ("&#39;", "'"), ("&apos;", "'"), ("&mdash;", "—"), ("&ndash;", "–"), ("&hellip;", "…"),
            ("&ldquo;", "“"), ("&rdquo;", "”"), ("&lsquo;", "‘"), ("&rsquo;", "’"), ("&middot;", "·"),
        ]
        for (entity, value) in map { result = result.replacingOccurrences(of: entity, with: value) }
        if let numeric = try? NSRegularExpression(pattern: "&#([xX][0-9a-fA-F]+|[0-9]+);") {
            for match in numeric.matches(in: result, range: NSRange(result.startIndex..., in: result)).reversed() {
                guard let full = Range(match.range, in: result), let codeRange = Range(match.range(at: 1), in: result) else { continue }
                let raw = String(result[codeRange])
                let value = raw.lowercased().hasPrefix("x") ? UInt32(raw.dropFirst(), radix: 16) : UInt32(raw)
                if let value, let scalar = Unicode.Scalar(value) { result.replaceSubrange(full, with: String(Character(scalar))) }
            }
        }
        return result
    }

    static func parse(_ source: String, markdown: Bool) -> [LegacySummaryBlock] {
        var blocks: [LegacySummaryBlock] = []
        func flatten(_ raw: String) -> String {
            var text = raw
            for _ in 0..<3 {
                text = decode(text)
                    .replacingOccurrences(of: #"(?i)<br\s*/?>|</(?:p|div|h[1-6]|li|blockquote)>"#, with: "\n", options: .regularExpression)
                    .replacingOccurrences(of: #"<[^>]*>"#, with: "", options: .regularExpression)
                    .replacingOccurrences(of: #"(?i)^#{1,6}\s*"#, with: "", options: .regularExpression)
                    .replacingOccurrences(of: #"(?i)^[-*•]\s+"#, with: "", options: .regularExpression)
                if !text.contains("&") && !text.contains("<") { break }
            }
            return text
        }
        func append(_ kind: Kind, _ raw: String) {
            for line in flatten(raw).components(separatedBy: "\n") {
                let text = line.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty, text != "**" else { continue }
                blocks.append(LegacySummaryBlock(id: blocks.count, kind: kind, text: text.replacingOccurrences(of: "**", with: "")))
            }
        }
        let normalized = source.replacingOccurrences(of: "\r\n", with: "\n")
        if markdown {
            for line in normalized.components(separatedBy: "\n") {
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                guard !trimmed.isEmpty else { continue }
                if trimmed.hasPrefix("#") {
                    append(.heading, trimmed)
                } else if trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ") || trimmed.hasPrefix("• ") {
                    append(.bullet, trimmed)
                } else if let range = trimmed.range(of: #"^\d+[.、)]\s+"#, options: .regularExpression) {
                    append(.bullet, String(trimmed[range.upperBound...]))
                } else {
                    append(.paragraph, trimmed)
                }
            }
            if !blocks.isEmpty { return blocks }
        }
        let pattern = #"(?is)<(h[1-6]|p|li|blockquote)[^>]*>(.*?)</\1>|<br\s*/?>"#
        if let regex = try? NSRegularExpression(pattern: pattern) {
            let text = normalized as NSString
            for match in regex.matches(in: normalized, range: NSRange(location: 0, length: text.length)) {
                guard match.range(at: 2).location != NSNotFound,
                      let tag = Range(match.range(at: 1), in: normalized),
                      let body = Range(match.range(at: 2), in: normalized) else { continue }
                let name = normalized[tag].lowercased()
                let kind: Kind = name.hasPrefix("h") ? .heading : (name == "li" ? .bullet : .paragraph)
                append(kind, String(normalized[body]))
            }
        }
        if blocks.isEmpty {
            for line in ReviewText.paragraphs(normalized) { append(.paragraph, line) }
        }
        return blocks
    }
}
import AppKit
import SwiftUI

/// 统一阅读面：已定稿段落 + 本次实时片段；历史预览只在用户主动选择时展示。
struct TranscriptTimelineView: View {
    @ObservedObject private var appLanguage = AppLanguage.shared
    @ObservedObject var state: AppState
    @EnvironmentObject private var imageLightbox: ImageLightboxCenter
    @State private var history = false
    @State private var following = true
    @State private var editing: TranscriptParagraph?
    @State private var renaming: String?
    @State private var showingHighlights = false
    @State private var locatedParagraph: UUID?
    @State private var locatedFlash: UUID?
    private let accent = TalkTuckTheme.accent
    private var selectedRecording: Bool { state.isViewingRecording }
    private var selectedPreparing: Bool { state.preparing && state.isViewingActiveTask }
    private var selectedProcessing: Bool { state.busy && state.transcriptionRecordingID == state.selection }
    private var showingLive: Bool { selectedRecording || selectedPreparing || (selectedProcessing && state.transcriptPhase == .recognizing) }

    private var showsStageBanner: Bool {
        selectedPreparing || state.current?.status == .failed ||
        (selectedRecording && (state.recordingIssue != nil || state.progressiveIssue != nil))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if showsStageBanner { stageBanner }
            if !history && !state.editingTranscript && !showingLive { TranscriptMatchControls(state: state) }
            if history || state.editingTranscript {
            HStack {
                if !state.displayedLiveText.isEmpty || !(state.current?.liveUtterances.isEmpty ?? true) {
                Picker(L10n.text("转写来源"), selection: $history) {
                    Text(L10n.text("正文")).tag(false); Text(L10n.text("实时历史")).tag(true)
                }.pickerStyle(.segmented).labelsHidden().frame(maxWidth: 240).controlSize(.regular)
                }
                Spacer()
                if showingLive || history {
                    Toggle(L10n.text("跟随最新"), isOn: $following).toggleStyle(.checkbox).font(AppTypography.secondary)
                } else {
                    Button(L10n.text(state.editingTranscript ? "完成编辑" : "编辑全文")) {
                        if !state.editingTranscript || state.saveEdits() { state.editingTranscript.toggle() }
                    }.disabled(selectedProcessing)
                }
            }
            }
            if !history && state.editingTranscript && !showingLive { fullEditor }
            else { timeline.padding(.top, showingLive ? 10 : 0) }
            if let record = state.current, !record.speakerAnalysisMessage.isEmpty, !showingLive && !history {
                Text(L10n.text(record.speakerAnalysisMessage)).font(AppTypography.secondary).foregroundStyle(TalkTuckTheme.muted).lineLimit(3)
            }
            if !showingLive && !history && (state.current?.transcriptionEngine?.contains("paraformer-fallback") ?? false) {
                Text(L10n.text("部分音频由本地备用模型识别，文字可能不准确，边界可能重复，请结合录音核对。"))
                    .font(AppTypography.secondary).foregroundStyle(TalkTuckTheme.muted)
            }
        }
        .contextMenu {
            Toggle(L10n.text("查看实时历史"), isOn: $history)
            Toggle(L10n.text("跟随最新"), isOn: $following)
        }
        .onChange(of: state.selection) { history = false; state.editingTranscript = false; following = true }
        .onChange(of: selectedRecording) { if selectedRecording { history = false; following = true; state.editingTranscript = false } }
        .onChange(of: history) { following = !history }
        .sheet(item: $editing) { paragraph in
            TranscriptParagraphEditor(paragraph: paragraph, speakerName: state.current?.displayParagraphSpeaker(paragraph) ?? "",
                                      confirmed: state.hotwords.words, language: state.current?.language ?? "",
                                      corrections: state.hotwords.corrections, account: state.hotwords.accountID,
                                      remember: { original, replacement, account in
                guard account == state.hotwords.accountID else {
                    state.error = "正文已保存，账号已更改，未记住纠正。"; return
                }
                if !state.hotwords.remember(original, as: replacement) {
                    state.error = L10n.format("正文已保存，未记住纠正。{0}", L10n.text(state.hotwords.status))
                }
            }, cancel: { editing = nil }, save: { updated in
                guard state.current?.transcriptParagraphs.first(where: { $0.id == paragraph.id })?.text == paragraph.text else { return false }
                let success = state.editTranscriptParagraph(paragraph.id, text: updated)
                if success { editing = nil }; return success
            })
        }
        .sheet(isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            if let id = renaming, let record = state.current {
                SpeakerEditor(record: record, speakerID: id, cancel: { renaming = nil }) { value, target in
                    guard state.selection == record.id else { return false }
                    let success = state.renameSpeaker(id, name: value, mergeInto: target)
                    if success { renaming = nil }; return success
                }
            }
        }
        .sheet(isPresented: $showingHighlights) {
            RecordingHighlightsSheetMac(highlights: currentHighlights, audioRemoved: state.current?.audioRemoved ?? false) { marker in
                handleHighlightSelection(marker)
            }
        }
    }

    private var currentHighlights: [MeetingRecordingEvent] { state.current?.highlightedRecordingEvents ?? [] }
    private func openPhoto(_ event: MeetingRecordingEvent) {
        imageLightbox.showPhoto(url: state.recordingPhotoURL(for: event))
    }
    private var showsRemovedHighlightsButton: Bool {
        guard let record = state.current else { return false }
        return record.audioRemoved && !record.highlightedRecordingEvents.isEmpty && state.currentHasParagraphs && !showingLive && !history
    }
    private func handleHighlightSelection(_ marker: MeetingRecordingEvent) {
        if state.audio != nil, state.canPlayCurrentRecording, !(state.current?.audioRemoved ?? false) {
            state.seek(Double(marker.timeMs) / 1000)
            return
        }
        guard let record = state.current, let id = TranscriptEvents.nearestParagraphID(to: marker.timeMs, in: record) else { return }
        locateParagraph(containing: id)
    }
    private func locateParagraph(containing paragraphID: UUID) {
        let target = state.search.isEmpty
            ? (state.readingGroups.first(where: { $0.paragraphs.contains(where: { $0.id == paragraphID }) })?.id ?? paragraphID)
            : paragraphID
        locatedParagraph = nil
        DispatchQueue.main.async {
            locatedParagraph = target
            locatedFlash = paragraphID
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.8) {
                if locatedFlash == paragraphID { locatedFlash = nil }
            }
        }
    }
    private var stageBanner: some View {
        HStack(alignment: .top, spacing: 8) {
            if selectedProcessing || selectedPreparing { ProgressView().controlSize(.small) }
            else { Image(systemName: selectedRecording ? "waveform" : state.current?.status == .completed ? "checkmark.circle.fill" : "text.alignleft").foregroundStyle(accent) }
            VStack(alignment: .leading, spacing: 3) {
                Text(L10n.text(stageTitle)).font(AppTypography.body.weight(.medium))
                if let detail = stageDetail {
                    Text(L10n.text(detail)).font(AppTypography.secondary).foregroundStyle(TalkTuckTheme.muted).fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
        }.padding(10).frame(maxWidth: .infinity, alignment: .leading).background(accent.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
    }
    private var stageTitle: String {
        if selectedPreparing { return "正在保存录音" }
        if selectedRecording { return state.paused ? "录音已暂停" : "需要处理" }
        if selectedProcessing {
            switch state.transcriptPhase {
            case .diarizing: return "正在区分发言人"
            case .aligning: return "正在对齐发言人与文字"
            default: return "正在生成最终文字"
            }
        }
        return state.current?.status == .completed ? "转录已保存" : "等待转录"
    }
    private var stageDetail: String? {
        if selectedPreparing { return nil }
        if selectedRecording && state.paused {
            return state.canRetryMicrophone
                ? "麦克风可能已断开。重新连接后点击“重试并继续”；已有录音会保留。"
                : (state.recordingIssue == nil ? "采集已暂停，已有文字保留；继续后接着记录。" : "已有原轨保留，请停止并保存后检查输入设备。")
        }
        if selectedRecording {
            if state.progressiveIssue != nil { return "分批定稿稍后重试，原音和实时文字已保留" }
            return state.recordingIssue
        }
        if selectedProcessing && [.diarizing, .aligning].contains(state.transcriptPhase) { return "正文已保存；分析可取消，不影响已有文字。" }
        if selectedProcessing { return "正在核对录音中的语音片段，实时历史仍可回看。" }
        if state.current?.status == .interrupted, state.audio == nil { return "原文已保留；检查原轨可恢复未保存的音频。" }
        if state.current?.pendingAudioFiles.isEmpty == false { return "已有音频可回放；继续转录仅处理未完成片段。" }
        return "点击正文或时间播放本段，播完自动暂停；播放器可连续回放。"
    }
    private var timeline: some View {
        ScrollViewReader { proxy in
            ZStack(alignment: .bottomTrailing) {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 4) {
                        if history { historyRows }
                        else {
                            finalRows
                            if selectedProcessing, state.transcriptPhase == .recognizing, let progress = state.offlineRecognitionProgress, !progress.preview.isEmpty {
                                VStack(alignment: .leading, spacing: 8) {
                                    Text(L10n.text("识别预览，最终结果可能变化")).font(AppTypography.secondary).foregroundStyle(TalkTuckTheme.muted)
                                    if progress.truncated { Text(L10n.text("部分预览文字已截断")).font(AppTypography.secondary).foregroundStyle(TalkTuckTheme.muted) }
                                    Text(progress.preview).font(AppTypography.transcript).lineSpacing(7).textSelection(.enabled)
                                }.padding(.vertical, 12)
                            }
                            if selectedProcessing, let preview = state.finalizingPreview {
                                VStack(alignment: .leading, spacing: 6) {
                                    Text(L10n.text("识别预览，最终结果可能变化")).font(AppTypography.secondary).foregroundStyle(TalkTuckTheme.muted)
                                    Text(preview).font(AppTypography.transcript).lineSpacing(7).textSelection(.enabled)
                                }.padding(.vertical, 12)
                            } else if showingLive { currentLiveRows }
                        }
                        Color.clear.frame(height: 1).id("transcript-tail")
                    }.padding(.bottom, 96)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(UserScrollDetector { following = false })
                }
                if !following && (showingLive || history) {
                    Button { following = true; proxy.scrollTo("transcript-tail", anchor: .bottom) } label: { Label(L10n.text("回到最新"), systemImage: "arrow.down") }
                        .buttonStyle(.bordered).padding(6).background(.regularMaterial, in: Capsule())
                } else if !following && state.playing && state.search.isEmpty && state.playbackCursorID != nil {
                    Button { following = true } label: {
                        Label(L10n.text("跟随播放"), systemImage: "play.circle")
                    }.buttonStyle(.bordered).padding(6).background(.regularMaterial, in: Capsule())
                }
                if showsRemovedHighlightsButton {
                    Button { showingHighlights = true } label: {
                        Image(systemName: "bookmark.fill").font(.system(size: 17, weight: .semibold))
                            .foregroundStyle(TalkTuckTheme.onPrimary)
                            .frame(width: 48, height: 48)
                            .background(accent, in: Circle())
                            .overlay(alignment: .topTrailing) {
                                Text("\(currentHighlights.count)").font(.system(size: 10, weight: .bold))
                                    .foregroundStyle(.white).padding(.horizontal, 5).padding(.vertical, 2)
                                    .background(Color.black.opacity(0.55), in: Capsule()).offset(x: 6, y: -2)
                            }
                            .shadow(color: .black.opacity(0.18), radius: 8, y: 3)
                    }.buttonStyle(.plain).padding(8)
                        .help(L10n.text("重点列表"))
                        .accessibilityLabel(L10n.text("重点列表"))
                        .accessibilityIdentifier("removed-highlights-button")
                }
            }
            .task(id: state.focusedMatch?.id) {
                guard !history, !showingLive, let id = state.focusedMatch?.id else { return }
                await Task.yield()
                if !Task.isCancelled { proxy.scrollTo(id, anchor: .center) }
            }
            .onChange(of: state.playbackCursorID) { scrollToPlayback(proxy) }
            .onChange(of: locatedParagraph) {
                guard let id = locatedParagraph else { return }
                withAnimation(.easeInOut(duration: 0.25)) { proxy.scrollTo(id, anchor: .center) }
            }
            .onChange(of: state.displayedLiveText) { if following && (showingLive || history) { proxy.scrollTo("transcript-tail", anchor: .bottom) } }
            .onChange(of: state.finalizingPreview) { if following && selectedProcessing { proxy.scrollTo("transcript-tail", anchor: .bottom) } }
            .onChange(of: state.offlineRecognitionProgress?.processedSeconds) { if following && selectedProcessing { proxy.scrollTo("transcript-tail", anchor: .bottom) } }
            .onChange(of: following) {
                guard following else { return }
                if showingLive || history { proxy.scrollTo("transcript-tail", anchor: .bottom) }
                else { scrollToPlayback(proxy) }
            }
        }
    }

    private func scrollToPlayback(_ proxy: ScrollViewProxy) {
        guard following, !history, !showingLive, state.search.isEmpty,
              let id = state.playbackCursorID,
              let group = state.readingGroups
                .first(where: { $0.paragraphs.contains(where: { $0.id == id }) }) else { return }
        proxy.scrollTo(group.id, anchor: .center)
    }

    @ViewBuilder private var finalRows: some View {
        if let record = state.current, state.currentHasParagraphs {
            let grouped = TranscriptEvents.grouped(record.recordingEvents, record: record)
            if !state.search.isEmpty && !showingLive {
                ForEach(record.transcriptParagraphs) { paragraph in
                    paragraphRow(paragraph, record: record, events: grouped[paragraph.id] ?? []).id(paragraph.id)
                }
            } else {
                ForEach(state.readingGroups) { group in
                    if group.paragraphs.count == 1 {
                        paragraphRow(group.paragraphs[0], record: record, events: grouped[group.paragraphs[0].id] ?? [])
                            .id(group.paragraphs[0].id)
                    } else {
                        let groupEvents = group.paragraphs.flatMap { grouped[$0.id] ?? [] }.sorted { $0.timeMs < $1.timeMs }
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(alignment: .top, spacing: 12) {
                                if let time = group.combined.start {
                                    Button(clock(time)) { state.playReadingGroup(group.id) }.buttonStyle(.plain)
                                        .font(AppTypography.secondary.monospacedDigit()).foregroundStyle(TalkTuckTheme.muted).frame(width: 46, height: 24)
                                        .disabled(!state.canPlayTranscriptParagraph(group.combined)).help(L10n.text("播放合并片段，结束后自动暂停"))
                                } else { Color.clear.frame(width: 46, height: 24) }
                                Text(Set(group.paragraphs.map { Set($0.speakerIDs) }).count > 1 ? L10n.text("发言人需核对") : record.displayParagraphSpeaker(group.combined))
                                    .font(.system(size: 12, weight: .medium)).foregroundStyle(TalkTuckTheme.muted)
                                    .frame(width: 104, alignment: .leading).padding(.top, 4)
                                VStack(alignment: .leading, spacing: 8) {
                                    Button { state.playReadingGroup(group.id) } label: {
                                        Text(group.combined.text).font(.system(size: 16)).lineSpacing(4).lineLimit(nil)
                                            .frame(maxWidth: .infinity, alignment: .leading).fixedSize(horizontal: false, vertical: true)
                                    }.buttonStyle(.plain).disabled(!state.canPlayTranscriptParagraph(group.combined))
                                        .accessibilityLabel(L10n.text("播放合并片段：") + group.combined.text)
                                    if !groupEvents.isEmpty {
                                        TranscriptEventsStrip(state: state, events: groupEvents, record: record,
                                            onHighlight: { handleHighlightSelection($0) }, onPhoto: { openPhoto($0) })
                                    }
                                }.frame(maxWidth: .infinity, alignment: .leading)
                            }
                            DisclosureGroup(L10n.text("原始分段（\(group.paragraphs.count)）· 播放与编辑")) {
                                ForEach(group.paragraphs) { paragraph in
                                    paragraphRow(paragraph, record: record, events: grouped[paragraph.id] ?? [])
                                }
                            }.font(AppTypography.secondary).padding(.leading, 70)
                        }.padding(.vertical, 6)
                            .background(group.paragraphs.contains { $0.id == state.playbackCursorID || $0.id == locatedFlash } ? accent.opacity(0.09) : .clear, in: RoundedRectangle(cornerRadius: 6))
                    }
                }
            }
        } else if !state.text.isEmpty {
            VStack(alignment: .leading, spacing: 7) {
                if showingLive { Text(L10n.text("已有定稿")).font(AppTypography.secondary).foregroundStyle(TalkTuckTheme.muted) }
                TranscriptMatch.highlighted(state.text, query: state.search).font(AppTypography.transcript).lineSpacing(7).textSelection(.enabled)
                if let record = state.current, !record.recordingEvents.isEmpty {
                    TranscriptEventsStrip(state: state, events: record.recordingEvents.sorted { $0.timeMs < $1.timeMs }, record: record,
                        onHighlight: { handleHighlightSelection($0) }, onPhoto: { openPhoto($0) })
                }
                if let record = state.current, !record.transcriptParagraphs.isEmpty {
                    Text(L10n.text(record.canRestoreTranscript
                        ? "正文已改写，原分段已隐藏。可在更多菜单中对比并恢复上一版。"
                        : "全文已编辑，旧的发言人分段未同步；可重新转录生成新分段。"))
                        .font(AppTypography.secondary).foregroundStyle(TalkTuckTheme.muted)
                }
            }
        } else if !showingLive { Text(L10n.text("录音或导入音频后，转录正文会显示在这里。")).font(AppTypography.body).foregroundStyle(TalkTuckTheme.muted).padding(.vertical, 18) }
    }
    private func paragraphRow(_ paragraph: TranscriptParagraph, record: MeetingRecord, events: [MeetingRecordingEvent] = []) -> some View {
        HStack(alignment: .top, spacing: 12) {
            if paragraph.start != nil {
                Button { state.playTranscriptParagraph(paragraph) } label: { Text(displayTime(paragraph)) }
                    .buttonStyle(.plain).font(AppTypography.secondary.monospacedDigit()).foregroundStyle(TalkTuckTheme.muted)
                    .frame(width: 54, height: 24).contentShape(Rectangle())
                    .disabled(!state.canPlayTranscriptParagraph(paragraph))
                    .help(L10n.text(paragraph.timingEstimated == true ? "时间戳为按上下文估算，点击播放估算片段" : "播放这一段，结束后自动暂停"))
            } else { Text(L10n.text("待对齐")).font(AppTypography.secondary).foregroundStyle(TalkTuckTheme.muted).frame(width: 54, height: 24) }
            Group {
                if let id = paragraph.speakerIDs.first, paragraph.speakerIDs.count == 1 { speakerMenu(id, record: record) }
                else { Text(record.displayParagraphSpeaker(paragraph)).font(.system(size: 12, weight: .medium)).foregroundStyle(TalkTuckTheme.muted).padding(.top, 4) }
            }.frame(width: 104, alignment: .leading)
            VStack(alignment: .leading, spacing: 8) {
                Group {
                    if state.canPlayTranscriptParagraph(paragraph) {
                        Button { state.playTranscriptParagraph(paragraph) } label: { paragraphText(paragraph) }.buttonStyle(.plain)
                            .help(L10n.text(paragraph.start == nil ? "部分字词时间待对齐；回放已对齐的语音范围" : "点击播放本段，播完自动暂停；文字校正请使用段落菜单"))
                            .accessibilityLabel(L10n.text("播放本段：") + paragraph.text)
                    } else { paragraphText(paragraph).textSelection(.enabled) }
                }
                    .contextMenu {
                        Button(L10n.text("复制这段文字")) {
                            NSPasteboard.general.clearContents(); NSPasteboard.general.setString(paragraph.text, forType: .string)
                        }
                        Button(L10n.text("编辑这段")) { editing = paragraph }.disabled(state.locked)
                    }
                if !events.isEmpty {
                    TranscriptEventsStrip(state: state, events: events, record: record,
                        onHighlight: { handleHighlightSelection($0) }, onPhoto: { openPhoto($0) })
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
                Menu {
                    if showingLive || !state.displayedLiveText.isEmpty || !(state.current?.liveUtterances.isEmpty ?? true) {
                        Toggle(L10n.text("查看实时历史"), isOn: $history)
                        Toggle(L10n.text("跟随最新"), isOn: $following)
                        Divider()
                    }
                    Button(L10n.text("编辑这段")) { editing = paragraph }.disabled(state.locked)
                    Menu(L10n.text("修改这段发言人")) {
                        let ids = Array(Set((Array(record.speakerNames.keys) + record.transcriptParagraphs.flatMap(\.speakerIDs)).map { record.canonicalSpeaker($0) })).sorted()
                        ForEach(ids, id: \.self) { id in
                            Button(record.displaySpeakerName(id)) { state.assignParagraphSpeaker(paragraph.id, speakerID: id) }
                        }
                        Divider()
                        Button(L10n.text("标为发言人未确定")) { state.assignParagraphSpeaker(paragraph.id, speakerID: nil) }
                    }.disabled(state.locked)
                    if paragraph.previousSpeakerIDs != nil {
                        Button(L10n.text("撤销本段发言人修改")) { state.undoParagraphSpeaker(paragraph.id) }.disabled(state.locked)
                    }
                } label: { Image(systemName: "ellipsis").frame(width: 28, height: 28) }.menuStyle(.borderlessButton).fixedSize().help(L10n.text("编辑文字或修改本段发言人"))
        }.padding(.vertical, 7)
            .background(state.playingParagraphID == paragraph.id || state.playbackCursorID == paragraph.id || state.focusedMatch?.id == paragraph.id || locatedFlash == paragraph.id ? accent.opacity(0.09) : .clear, in: RoundedRectangle(cornerRadius: 6))
    }
    private func paragraphText(_ paragraph: TranscriptParagraph) -> some View {
        TranscriptMatch.highlighted(paragraph.text, query: state.search,
            selected: state.focusedMatch?.id == paragraph.id ? state.focusedOccurrence?.lowerBound : nil).font(.system(size: 16)).lineSpacing(4).lineLimit(nil).foregroundStyle(TalkTuckTheme.ink)
            .frame(maxWidth: .infinity, alignment: .leading).fixedSize(horizontal: false, vertical: true).contentShape(Rectangle())
    }
    private func speakerMenu(_ id: String, record: MeetingRecord) -> some View {
        let canonical = record.canonicalSpeaker(id)
        let others = record.speakerNames.keys.filter { record.canonicalSpeaker($0) == $0 && $0 != canonical }.sorted()
        return Menu {
            if canonical != id { Button(L10n.text("恢复独立发言人标签")) { state.unmergeSpeaker(id) } }
            Button(L10n.text("修改名称…")) { renaming = canonical }
            if !others.isEmpty {
                Menu(L10n.text("合并到")) { ForEach(others, id: \.self) { target in Button(record.displaySpeakerName(target)) { state.mergeSpeaker(canonical, into: target) } } }
            }
        } label: { Text(record.displaySpeakerName(canonical)).font(.system(size: 13, weight: .medium)).lineLimit(1).truncationMode(.tail).frame(maxWidth: .infinity, minHeight: 24, alignment: .leading) }
            .menuStyle(.borderlessButton).tint(TalkTuckTheme.ink).foregroundStyle(TalkTuckTheme.ink).help(L10n.text("修改名称或合并同一人的发言"))
    }
    @ViewBuilder private var currentLiveRows: some View {
        if !state.liveRefinementCaption.isEmpty {
            Label(L10n.text(state.liveRefinementCaption), systemImage: state.liveRefinementIssue == nil ? "text.badge.checkmark" : "exclamationmark.triangle")
                .font(AppTypography.secondary).foregroundStyle(state.liveRefinementIssue == nil ? TalkTuckTheme.muted : TalkTuckTheme.warning)
        }
        if !state.text.isEmpty { Divider(); Text(L10n.text("本次实时识别 · 未定稿")).font(AppTypography.secondary).foregroundStyle(TalkTuckTheme.muted) }
        ForEach(state.recordingLiveUtterances) { row in liveRow(row) }
        if !state.displayedLivePartial.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Text(L10n.text("正在识别 · 可能修订")).font(AppTypography.secondary).foregroundStyle(TalkTuckTheme.muted)
                Text(state.displayedLivePartial).font(AppTypography.transcript).lineSpacing(7).foregroundStyle(TalkTuckTheme.muted).textSelection(.enabled)
            }.padding(10).frame(maxWidth: .infinity, alignment: .leading).background(accent.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))
        } else if state.recordingLiveUtterances.isEmpty {
            Text(L10n.text(state.liveStatus.isEmpty ? "等待语音，识别文字会持续出现…" : state.liveStatus)).font(AppTypography.body).foregroundStyle(TalkTuckTheme.muted).padding(.vertical, 12)
        }
    }
    @ViewBuilder private var historyRows: some View {
        Text(L10n.text("录音时的识别记录 · 未定稿，不用于导出和同步")).font(AppTypography.secondary).foregroundStyle(TalkTuckTheme.muted)
        if let record = state.current, !record.liveUtterances.isEmpty {
            if !record.legacyLiveText.isEmpty {
                Text(L10n.text("之前的实时记录")).font(AppTypography.secondary).foregroundStyle(TalkTuckTheme.muted)
                Text(record.legacyLiveText).font(AppTypography.transcript).lineSpacing(7).textSelection(.enabled)
                Divider()
            }
            ForEach(record.liveUtterances) { row in liveRow(row) }
            if selectedRecording && !state.displayedLivePartial.isEmpty { Text(state.displayedLivePartial).font(AppTypography.transcript).foregroundStyle(TalkTuckTheme.muted) }
        } else {
            Text(state.displayedLiveText.isEmpty ? L10n.text("这条录音没有实时识别历史。") : state.displayedLiveText).font(AppTypography.transcript).lineSpacing(7).textSelection(.enabled)
        }
    }
    private func liveRow(_ row: LiveUtterance) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(clock(row.start)).font(AppTypography.secondary.monospacedDigit()).foregroundStyle(TalkTuckTheme.muted)
            Text(row.text).font(AppTypography.transcript).lineSpacing(7).textSelection(.enabled)
        }
    }
    private var fullEditor: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(L10n.text("段内纠错保留时间和发言人。跨段改写的部分可能需要重新对齐。")).font(AppTypography.secondary).foregroundStyle(TalkTuckTheme.muted)
            TextEditor(text: $state.text).font(AppTypography.transcript).lineSpacing(7)
                .scrollContentBackground(.hidden).disabled(state.locked).onChange(of: state.text) { state.scheduleSave() }
        }
    }
    private func displayTime(_ paragraph: TranscriptParagraph) -> String {
        clock(paragraph.start ?? 0)
    }
    private func clock(_ value: Double) -> String {
        let seconds = Int(max(0, value))
        return seconds >= 3600 ? String(format: "%d:%02d:%02d", seconds / 3600, seconds / 60 % 60, seconds % 60) : String(format: "%02d:%02d", seconds / 60, seconds % 60)
    }
}

struct TranscriptParagraphEditor: View {
    @ObservedObject private var appLanguage = AppLanguage.shared
    let cancel: () -> Void
    let save: (String) -> Bool
    private let paragraph: TranscriptParagraph
    private let speakerName: String
    @State private var failed = false
    private let confirmed: [String]
    private let language: String
    private let corrections: [VocabularyCorrection]
    private let remember: ((String, String, UUID?) -> Void)?
    @State private var originalAccount: UUID?
    @State private var keepPair = false
    @State private var originalWord = ""
    @State private var correctedWord = ""
    @State private var suggestions: [ConfirmedVocabulary.Suggestion] = []
    private var validPair: Bool {
        PersonalHotwords.validPair(originalWord, correctedWord) &&
            paragraph.text.contains(originalWord) && draft.contains(correctedWord) &&
            !confirmed.contains(where: { $0.localizedCaseInsensitiveCompare(originalWord) == .orderedSame })
    }
    @State private var draft: String
    init(paragraph: TranscriptParagraph, speakerName: String = "", confirmed: [String] = [], language: String = "",
         corrections: [VocabularyCorrection] = [], account: UUID? = nil, remember: ((String, String, UUID?) -> Void)? = nil,
         cancel: @escaping () -> Void, save: @escaping (String) -> Bool) {
        self.cancel = cancel; self.save = save; self.paragraph = paragraph; self.speakerName = speakerName
        self.confirmed = confirmed
        self.corrections = corrections
        self.remember = remember
        _originalAccount = State(initialValue: account)
        self.language = language
        _draft = State(initialValue: paragraph.text)
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            TalkTuckPageHeader(title: L10n.text("编辑这段文字"), subtitle: L10n.text("保留录音时间和发言人标签。")) { Button(L10n.text("取消"), action: cancel).keyboardShortcut(.cancelAction) }
            TextEditor(text: $draft).font(AppTypography.body).lineSpacing(6).padding(12)
                .scrollContentBackground(.hidden).background(TalkTuckTheme.surface, in: RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).stroke(TalkTuckTheme.border, lineWidth: 1))
                .accessibilityLabel(L10n.text("段落正文"))
                .task {
                    let original = paragraph.text
                    let options = await Task.detached(priority: .utility) { [confirmed, language, corrections] in
                        ConfirmedVocabulary.suggestions(in: original, words: confirmed, language: language, corrections: corrections)
                    }.value
                    if !Task.isCancelled { suggestions = options }
                }
            if let option = suggestions.first(where: { draft.contains($0.original) }) {
                HStack(spacing: 10) {
                    Text(L10n.text("可能的专名，请核对")).font(AppTypography.secondary).foregroundStyle(TalkTuckTheme.muted)
                    Button {
                        if let range = draft.range(of: option.original) {
                            draft.replaceSubrange(range, with: option.replacement)
                            if !keepPair {
                                originalWord = option.original
                                correctedWord = option.replacement
                            }
                        }
                    } label: {
                        Text(verbatim: option.original + " → " + option.replacement).lineLimit(1)
                    }
                    Button(L10n.text("忽略")) { suggestions.removeAll { $0 == option } }.buttonStyle(.plain)
                }
            }
            if remember != nil && draft != paragraph.text {
                VStack(alignment: .leading, spacing: 8) {
                    Toggle(L10n.text("记住这次纠正"), isOn: $keepPair).toggleStyle(.checkbox)
                        .onChange(of: keepPair) {
                            guard keepPair, !validPair else { return }
                            if let pair = ConfirmedVocabulary.editedPair(from: paragraph.text, to: draft) {
                                originalWord = pair.original
                                correctedWord = pair.replacement
                            }
                        }
                    if keepPair {
                        HStack {
                            TextField(L10n.text("原写法"), text: $originalWord)
                            Image(systemName: "arrow.right").foregroundStyle(TalkTuckTheme.muted)
                            TextField(L10n.text("正确写法"), text: $correctedWord)
                        }.textFieldStyle(.roundedBorder)
                        Text(L10n.text(validPair ? "正确写法加入个人热词并按设置同步。纠错关系仅保存在本机。" : "请各填入修改前后的一个专名，原写法不能是已确认热词。"))
                            .font(AppTypography.secondary).foregroundStyle(TalkTuckTheme.muted)
                    }
                }
            }
            if failed { TalkTuckInfo(text: L10n.text("尚未保存，输入仍保留，请重试。"), warning: true) }
            HStack {
                if let start = paragraph.start, let end = paragraph.end {
                    Text(String(format: "%02d:%02d—%02d:%02d", Int(start) / 60, Int(start) % 60, Int(end) / 60, Int(end) % 60) + (speakerName.isEmpty ? "" : " · " + speakerName)).font(AppTypography.secondary).foregroundStyle(TalkTuckTheme.muted)
                }
                Spacer()
                if draft != paragraph.text {
                    Button(L10n.text("撤销修改")) { draft = paragraph.text; keepPair = false }
                } else if let saved = paragraph.beforeCorrection {
                    Button(L10n.text("还原这段原文")) { draft = saved.text; keepPair = false }
                }
                Button(L10n.text("保存")) {
                    let learn = keepPair && draft != paragraph.text && validPair
                    failed = !save(draft)
                    if !failed && learn { remember?(originalWord, correctedWord, originalAccount) }
                }
                .disabled(keepPair && draft != paragraph.text && !validPair)
                .buttonStyle(TalkTuckPrimaryButtonStyle()).keyboardShortcut(.defaultAction)
            }
        }.padding(28).frame(width: 720, height: keepPair ? 574 : 492).buttonStyle(TalkTuckSecondaryButtonStyle())
    }
}

private struct UserScrollDetector: NSViewRepresentable {
    let onScroll: () -> Void
    func makeNSView(context: Context) -> Detector { let view = Detector(); view.onScroll = onScroll; return view }
    func updateNSView(_ nsView: Detector, context: Context) { nsView.onScroll = onScroll }
    final class Detector: NSView {
        var onScroll: (() -> Void)?
        private var observer: NSObjectProtocol?
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if observer == nil {
                observer = NotificationCenter.default.addObserver(forName: NSScrollView.willStartLiveScrollNotification, object: nil, queue: .main) { [weak self] notice in
                    guard let self, let scroll = notice.object as? NSScrollView, self.enclosingScrollView === scroll else { return }
                    self.onScroll?()
                }
            }
        }
        deinit { if let observer { NotificationCenter.default.removeObserver(observer) } }
    }
}

struct TranscriptComparison: View {
    @Environment(\.dismiss) private var dismiss
    let record: MeetingRecord
    let previous: TranscriptRevision
    let restore: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(record.title).font(.title2.bold()).lineLimit(1)
            HStack(alignment: .top, spacing: 18) {
                column("当前版本", record.text)
                column("上一版", previous.text)
            }
            HStack {
                Text(L10n.text("恢复后，当前版本会保留为上一版。")).foregroundStyle(TalkTuckTheme.muted)
                Spacer()
                Button(L10n.text("取消")) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(L10n.text("恢复上一版"), action: restore).buttonStyle(.borderedProminent)
            }
        }.padding(24).frame(width: 820, height: 540)
    }

    private func column(_ title: String, _ text: String) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(L10n.text(title)).font(.headline)
            ScrollView {
                Text(verbatim: text).textSelection(.enabled).lineSpacing(6)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(14)
            }.background(TalkTuckTheme.quiet, in: RoundedRectangle(cornerRadius: 10))
        }.frame(maxWidth: .infinity)
    }
}

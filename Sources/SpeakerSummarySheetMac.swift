import SwiftUI

/// 与 iPhone `TranscriptSpeakerSummarySheet` 对齐的说话人概览：
/// 列出这条录音里出现过的发言人及各自句数，可就地重命名（只影响本录音标签）。
struct SpeakerSummarySheetMac: View {
    @ObservedObject private var appLanguage = AppLanguage.shared
    @ObservedObject var state: AppState
    @Environment(\.dismiss) private var dismiss
    @State private var renaming: SpeakerRow?
    @State private var draft = ""

    private struct SpeakerRow: Identifiable {
        let id: String
        let name: String
        let count: Int
    }

    private var rows: [SpeakerRow] {
        guard let record = state.current else { return [] }
        var counts: [String: Int] = [:]
        for paragraph in record.transcriptParagraphs {
            for id in Set(paragraph.speakerIDs.map { record.canonicalSpeaker($0) }) {
                counts[id, default: 0] += 1
            }
        }
        return counts.keys.sorted().map { SpeakerRow(id: $0, name: record.displaySpeakerName($0), count: counts[$0] ?? 0) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(L10n.text("说话人")).font(.system(size: 16, weight: .semibold)).foregroundStyle(TalkTuckTheme.ink)
                        .accessibilityAddTraits(.isHeader)
                    Text(L10n.format("本录音共有 {0} 位发言人", String(rows.count)))
                        .font(AppTypography.secondary).foregroundStyle(TalkTuckTheme.muted)
                        .accessibilityIdentifier("speaker-summary-count")
                }
                Spacer()
                Button(L10n.text("关闭")) { dismiss() }
                    .buttonStyle(TalkTuckSecondaryButtonStyle())
                    .controlSize(.regular)
                    .focusEffectDisabled()
                    .keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier("speaker-sheet-close")
            }
            .padding(.horizontal, 20)
            .padding(.top, 16)
            .padding(.bottom, 12)
            Divider()
            if rows.isEmpty {
                Text(L10n.text("暂无已识别的说话人"))
                    .font(AppTypography.body).foregroundStyle(TalkTuckTheme.muted)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(rows) { row in
                            HStack(spacing: 10) {
                                Text(String(row.name.prefix(1)))
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundStyle(TalkTuckTheme.accent)
                                    .frame(width: 28, height: 28)
                                    .background(TalkTuckTheme.accent.opacity(0.12), in: Circle())
                                    .accessibilityHidden(true)
                                Text(row.name).font(.system(size: 14)).foregroundStyle(TalkTuckTheme.ink).lineLimit(1)
                                Spacer(minLength: 8)
                                Text(L10n.format("{0} 句", String(row.count)))
                                    .font(AppTypography.secondary).foregroundStyle(TalkTuckTheme.muted).monospacedDigit()
                                Button {
                                    draft = state.current?.speakerName(row.id) ?? row.name
                                    renaming = row
                                } label: {
                                    Image(systemName: "pencil").font(.system(size: 12))
                                        .foregroundStyle(TalkTuckTheme.muted)
                                        .frame(width: 28, height: 28)
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .disabled(state.locked)
                                .help(L10n.text("修改名称"))
                                .accessibilityLabel(L10n.text("修改名称"))
                                .accessibilityIdentifier("speaker-rename-" + row.id)
                            }
                            .frame(minHeight: 46)
                            .accessibilityElement(children: .contain)
                            .accessibilityIdentifier("speaker-row-" + row.id)
                            Divider()
                        }
                    }
                    .padding(.horizontal, 20)
                    .padding(.top, 6)
                }
            }
        }
        .frame(width: 360, height: min(480, max(200, CGFloat(rows.count) * 46 + 118)))
        .background(TalkTuckTheme.surface)
        .accessibilityIdentifier("speaker-summary-sheet")
        .alert(L10n.text("修改名称"), isPresented: Binding(
            get: { renaming != nil },
            set: { if !$0 { renaming = nil; draft = "" } }
        )) {
            TextField(L10n.text("名称"), text: $draft)
            Button(L10n.text("取消"), role: .cancel) { renaming = nil; draft = "" }
            Button(L10n.text("保存")) {
                if let row = renaming { _ = state.renameSpeaker(row.id, name: draft) }
                renaming = nil; draft = ""
            }.disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        } message: {
            Text(L10n.text("修改只影响这条录音的发言人标签。"))
        }
    }
}
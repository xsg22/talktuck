import SwiftUI

struct RecordingLibraryRow: View {
    let record: MeetingRecord
    let selected: Bool
    let metadata: String
    var groupName: String? = nil
    var match: TranscriptMatch? = nil
    var query = ""
    @State private var hovering = false
    private var symbol: String {
        if record.queuedTranscriptionAt != nil { return "clock" }
        if record.status == .completed || record.status == .recorded { return record.stateModel.origin.symbol }
        return record.status == .recording ? "record.circle" : "clock"
    }
    private var iconColor: Color { record.status == .recording ? TalkTuckTheme.recording : record.status == .completed ? TalkTuckTheme.ink : TalkTuckTheme.warning }
    private func clock(_ s: Int) -> String {
        s >= 3600 ? String(format: "%d:%02d:%02d", s/3600, s/60%60, s%60) : String(format: "%02d:%02d", s/60, s%60)
    }
    var body: some View {
        HStack(alignment: .top, spacing: 11) {
            ZStack {
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(selected ? TalkTuckTheme.quiet : TalkTuckTheme.surface)
                Image(systemName: symbol).font(.system(size: 12, weight: .semibold)).foregroundStyle(iconColor)
            }.frame(width: 30, height: 30)
            VStack(alignment: .leading, spacing: 5) {
                Text(record.title).lineLimit(1).font(.system(size: 14, weight: selected ? .semibold : .medium))
                    .foregroundStyle(selected ? TalkTuckTheme.selectionInk : TalkTuckTheme.ink)
                HStack(spacing: 6) {
                    if record.queuedTranscriptionAt != nil {
                        Text(L10n.text("等待转录")).font(.system(size: 10, weight: .semibold)).foregroundStyle(TalkTuckTheme.warning)
                            .padding(.horizontal, 6).padding(.vertical, 2)
                            .background(TalkTuckTheme.warning.opacity(0.1), in: Capsule())
                    }
                    Text(metadata).lineLimit(1).fixedSize(horizontal: true, vertical: false)
                    if let groupName {
                        Text(groupName)
                            .lineLimit(1).truncationMode(.tail)
                            .padding(.horizontal, 6).padding(.vertical, 2)
                            .background(TalkTuckTheme.highlight, in: Capsule())
                            .foregroundStyle(TalkTuckTheme.highlightInk)
                            .help(groupName)
                    }
                }.font(.system(size: 11)).foregroundStyle(TalkTuckTheme.muted)
                if let match {
                    HStack(spacing: 6) {
                        if let seconds = match.seconds, seconds.isFinite, seconds >= 0, seconds < 1e9 {
                            Text(clock(Int(seconds))).monospacedDigit()
                        }
                        if let name = match.speaker { Text(verbatim: name).lineLimit(1) }
                    }.font(.system(size: 11, weight: .medium)).foregroundStyle(TalkTuckTheme.highlightInk)
                    TranscriptMatch.highlighted(match.preview, query: query)
                        .font(.system(size: 12)).lineLimit(2).multilineTextAlignment(.leading)
                }
                if let label = record.lanTranscriptionLabel {
                    Text(L10n.format("上次同步：{0}", L10n.text(label))).font(.system(size: 11)).foregroundStyle(TalkTuckTheme.muted)
                }
            }
            Spacer(minLength: 0)
            if record.isStarred {
                Image(systemName: "star.fill").font(.system(size: 11)).foregroundStyle(TalkTuckTheme.highlightInk).padding(.top, 3)
            }
        }
        .frame(minHeight: 50, alignment: .top).padding(.horizontal, 11).padding(.vertical, 9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
        .background(selected ? TalkTuckTheme.surface : (hovering ? TalkTuckTheme.surface.opacity(0.55) : .clear),
                    in: RoundedRectangle(cornerRadius: 13, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 13, style: .continuous)
            .stroke(selected ? TalkTuckTheme.border : (hovering ? TalkTuckTheme.border.opacity(0.55) : .clear), lineWidth: 1))
        .shadow(color: selected ? .black.opacity(0.05) : .clear, radius: 6, y: 2)
        .onHover { hovering = $0 }
    }
}
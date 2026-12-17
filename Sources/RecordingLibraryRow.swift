import SwiftUI

struct RecordingLibraryRow: View {
    let record: MeetingRecord
    let selected: Bool
    let metadata: String
    var groupName: String? = nil
    var match: TranscriptMatch? = nil
    var query = ""
    private var symbol: String {
        if record.queuedTranscriptionAt != nil { return "clock" }
        if record.status == .completed || record.status == .recorded { return record.stateModel.origin.symbol }
        return record.status == .recording ? "record.circle" : "clock"
    }
    private var iconColor: Color { record.status == .recording ? .red : record.status == .completed ? TalkTuckTheme.ink : .orange }
    private func clock(_ s: Int) -> String {
        s >= 3600 ? String(format: "%d:%02d:%02d", s/3600, s/60%60, s%60) : String(format: "%02d:%02d", s/60, s%60)
    }
    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: symbol).font(.system(size: 13)).frame(width: 14, height: 18).foregroundStyle(iconColor)
            VStack(alignment: .leading, spacing: 7) {
                Text(record.title).lineLimit(1).font(.system(size: 14, weight: .medium))
                    .foregroundStyle(selected ? TalkTuckTheme.selectionInk : TalkTuckTheme.ink)
                HStack(spacing: 6) {
                    if record.queuedTranscriptionAt != nil { Text(L10n.text("等待转录")) }
                    Text(metadata).lineLimit(1).fixedSize(horizontal: true, vertical: false)
                    if let groupName {
                        Text(groupName)
                            .lineLimit(1).truncationMode(.tail)
                            .padding(.horizontal, 5).padding(.vertical, 2)
                            .background(TalkTuckTheme.selection, in: RoundedRectangle(cornerRadius: 4))
                            .help(groupName)
                    }
                }.font(.system(size: 11)).foregroundStyle(TalkTuckTheme.muted)
                if let match {
                    HStack(spacing: 6) {
                        if let seconds = match.seconds, seconds.isFinite, seconds >= 0, seconds < 1e9 {
                            Text(clock(Int(seconds))).monospacedDigit()
                        }
                        if let name = match.speaker { Text(verbatim: name).lineLimit(1) }
                    }.font(.system(size: 11, weight: .medium)).foregroundStyle(TalkTuckTheme.accent)
                    TranscriptMatch.highlighted(match.preview, query: query)
                        .font(.system(size: 12)).lineLimit(2).multilineTextAlignment(.leading)
                }
                if let label = record.lanTranscriptionLabel {
                    Text(L10n.format("上次同步：{0}", L10n.text(label))).font(.system(size: 11)).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
        }.frame(minHeight: 46, alignment: .top).padding(12).frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .background(selected ? TalkTuckTheme.selection : .clear, in: RoundedRectangle(cornerRadius: 10))
    }
}

import SwiftUI

struct TranscriptOccurrence {
    let row: Int
    let lowerBound: String.Index
    let seconds: Double?

    static func matches(in rows: [TranscriptParagraph], query: String) -> [Self] {
        guard !query.isEmpty else { return [] }
        var hits: [Self] = []
        for (index, paragraph) in rows.enumerated() {
            var rest = paragraph.text[...]
            while !rest.isEmpty, let range = rest.localizedStandardRange(of: query), !range.isEmpty {
                hits.append(Self(row: index, lowerBound: range.lowerBound, seconds: paragraph.wordTime(at: range.lowerBound)))
                rest = rest[range.upperBound...]
            }
        }
        return hits
    }
}

extension TranscriptParagraph {
    func firstWordTime(matching query: String) -> Double? {
        guard !query.isEmpty, let hit = text.localizedStandardRange(of: query), !hit.isEmpty else { return nil }
        return wordTime(at: hit.lowerBound)
    }
}

struct TranscriptMatch {
    let preview: String
    let seconds: Double?
    let speaker: String?

    init?(in record: MeetingRecord, query: String) {
        guard !query.isEmpty, let found = record.text.localizedStandardRange(of: query) else { return nil }
        let row = record.hasCurrentParagraphs
            ? record.transcriptParagraphs.first { $0.text.localizedStandardContains(query) } : nil
        let body = row?.text ?? record.text
        let range = body.localizedStandardRange(of: query) ?? found
        let start = body.index(range.lowerBound, offsetBy: -9, limitedBy: body.startIndex) ?? body.startIndex
        let end = body.index(range.upperBound, offsetBy: 22, limitedBy: body.endIndex) ?? body.endIndex
        preview = (start == body.startIndex ? "" : "…") + body[start..<end].replacingOccurrences(of: "\n", with: " ")
        seconds = row.flatMap { $0.firstWordTime(matching: query) ?? $0.start ?? $0.alignedStart }
        speaker = row.flatMap { $0.speakerIDs.isEmpty ? nil : record.displayParagraphSpeaker($0) }
    }

    static func highlighted(_ text: String, query: String, selected: String.Index? = nil) -> Text {
        guard !query.isEmpty else { return Text(verbatim: text) }
        var result = AttributedString()
        var rest = text[...]
        while !rest.isEmpty, let range = rest.localizedStandardRange(of: query), !range.isEmpty {
            result += AttributedString(rest[..<range.lowerBound])
            var hit = AttributedString(rest[range])
            hit.backgroundColor = range.lowerBound == selected ? Color.orange.opacity(0.65) : Color.yellow.opacity(0.42)
            result += hit
            rest = rest[range.upperBound...]
        }
        result += AttributedString(rest)
        return Text(result)
    }
}

struct TranscriptMatchControls: View {
    @ObservedObject var state: AppState
    var body: some View {
        if let hit = state.focusedMatch {
            HStack(spacing: 12) {
                Image(systemName: "magnifyingglass")
                Text(L10n.format("匹配 {0} / {1}", String(state.matchIndex + 1), String(state.searchOccurrences.count)))
                    .monospacedDigit()
                Button { state.moveMatch(-1) } label: { Image(systemName: "chevron.up") }
                    .help(L10n.text("上一处")).accessibilityLabel(L10n.text("上一处"))
                    .keyboardShortcut("g", modifiers: [.command, .shift])
                Button { state.moveMatch(1) } label: { Image(systemName: "chevron.down") }
                    .help(L10n.text("下一处")).accessibilityLabel(L10n.text("下一处"))
                    .keyboardShortcut("g")
                Spacer()
                if state.canPlayTranscriptParagraph(hit) {
                    Button { state.playTranscriptParagraph(hit) } label: {
                        if let time = state.focusedOccurrence?.seconds, time < 1e9 {
                            Label(L10n.text("回听关键词") + String(format: "  %02d:%02d", Int(time) / 60, Int(time) % 60),
                                  systemImage: "play.fill").monospacedDigit()
                        } else {
                            Label(L10n.text("播放本段"), systemImage: "play.fill")
                        }
                    }.foregroundStyle(TalkTuckTheme.accent)
                }
                Button { state.search = "" } label: { Image(systemName: "xmark") }
                    .help(L10n.text("清除搜索")).accessibilityLabel(L10n.text("清除搜索"))
            }.font(AppTypography.secondary).buttonStyle(.plain).padding(10)
                .background(TalkTuckTheme.quiet, in: RoundedRectangle(cornerRadius: 8))
        }
    }
}

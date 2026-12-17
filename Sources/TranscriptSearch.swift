import SwiftUI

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
        seconds = row.flatMap { $0.start ?? $0.alignedStart }
        speaker = row.flatMap { $0.speakerIDs.isEmpty ? nil : record.displayParagraphSpeaker($0) }
    }

    static func highlighted(_ text: String, query: String) -> Text {
        guard !query.isEmpty else { return Text(verbatim: text) }
        var result = AttributedString()
        var rest = text[...]
        while !rest.isEmpty, let range = rest.localizedStandardRange(of: query), !range.isEmpty {
            result += AttributedString(rest[..<range.lowerBound])
            var hit = AttributedString(rest[range])
            hit.backgroundColor = Color.yellow.opacity(0.48)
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
                Text(L10n.format("匹配段落 {0} / {1}", String(state.matchIndex + 1), String(state.matchingParagraphs.count)))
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
                        Label(L10n.text("播放本段"), systemImage: "play.fill")
                    }.foregroundStyle(TalkTuckTheme.accent)
                }
                Button { state.search = "" } label: { Image(systemName: "xmark") }
                    .help(L10n.text("清除搜索")).accessibilityLabel(L10n.text("清除搜索"))
            }.font(AppTypography.secondary).buttonStyle(.plain).padding(10)
                .background(TalkTuckTheme.quiet, in: RoundedRectangle(cornerRadius: 8))
        }
    }
}

import Foundation

enum TranscriptPhase: String { case idle, saving, recognizing, diarizing, aligning, completed, failed }
enum SpeakerAnalysisStatus: String, Codable { case notStarted, processing, completed, partial, failed, cancelled }

/// separator属于正文，按段编辑不会丢失原有空格、标点和换行。
struct TranscriptParagraph: Codable, Equatable, Identifiable, Sendable {
    var id = UUID()
    var text: String {
        didSet { if !oldValue.utf8.elementsEqual(text.utf8) { wordStarts = nil; beforeCorrection = nil } }
    }
    var separator = ""
    var start: Double? = nil
    var end: Double? = nil
    var audioFile: String? = nil
    var speakerIDs: [String] = []
    var localStart: Double? = nil
    /// 仅本段上一次人工归属，支持重启后撤销；旧记录没有此字段。
    var previousSpeakerIDs: [String]? = nil
    /// 仅已对齐语音的全局范围；整句起止不确定时用于回放，不冒充整句时间。
    var alignedStart: Double? = nil
    var alignedEnd: Double? = nil
    /// 逐词对齐失败但确认存在的语音锚点，只用于估算单调时间。
    var timingAnchor: Double? = nil
    /// start/end 是按前后锚点估算的值，不是逐词对齐得到的真实边界。
    var timingEstimated: Bool? = nil
    // Pairs of UTF-8 offsets and milliseconds from the paragraph start. Offsets
    // survive moving a capture on the timeline, but never a change of wording.
    var wordStarts: [Int]? = nil
    /// Audio origin for overlapping sources. A system track can contain many speakers.
    var recordingSource: String? = nil
    struct Original: Codable, Equatable, Sendable {
        var text: String
        var wordStarts: [Int]?
    }
    var beforeCorrection: Original? = nil

    func wordTime(at index: String.Index) -> Double? {
        guard let start, let end, start.isFinite, start >= 0, end.isFinite,
              timingEstimated != true, let wordStarts,
              wordStarts.count.isMultiple(of: 2), index < text.endIndex else { return nil }
        let byte = text.utf8.distance(from: text.utf8.startIndex, to: index)
        for i in stride(from: 0, to: wordStarts.count, by: 2) where wordStarts[i] == byte {
            let time = start + Double(wordStarts[i + 1]) / 1000
            return time >= start && time < end ? time : nil
        }
        return nil
    }

    mutating func applyAudioOffset(_ offset: Double) {
        if let local = start ?? alignedStart { localStart = local }
        start = start.map { $0 + offset }; end = end.map { $0 + offset }
        alignedStart = alignedStart.map { $0 + offset }; alignedEnd = alignedEnd.map { $0 + offset }
        timingAnchor = timingAnchor.map { $0 + offset }
    }
}
/// Initial machine output retained when a bounded re-recognition is selected.
struct OriginalRecognitionCandidate: Codable, Equatable, Sendable {
    var audioFile: String? = nil
    let start: Double
    let end: Double
    let original: String
    let selected: String
}
struct LiveUtterance: Codable, Equatable, Identifiable {
    var id = UUID()
    var text: String
    var start: Double
    var end: Double
}

extension MeetingRecord {
    var paragraphText: String { transcriptParagraphs.map { $0.separator + $0.text }.joined() }
    var hasCurrentParagraphs: Bool { !transcriptParagraphs.isEmpty && paragraphText == text }
    func canonicalSpeaker(_ id: String) -> String {
        var result = id, visited = Set<String>()
        while let next = speakerAliases[result], visited.insert(result).inserted { result = next }
        return result
    }
    func speakerName(_ id: String) -> String { speakerNames[canonicalSpeaker(id)] ?? "未命名发言人" }
    func displaySpeakerName(_ id: String) -> String {
        let key = canonicalSpeaker(id), name = speakerName(id)
        guard !customSpeakerNameIDs.contains(key) else { return name }
        if speakerNames[key] == nil || name.range(of: #"^发言人 [0-9]+$"#, options: .regularExpression) != nil { return L10n.text(name) }
        return name
    }
    func displayParagraphSpeaker(_ paragraph: TranscriptParagraph) -> String {
        let ids = Array(Set(paragraph.speakerIDs.map { canonicalSpeaker($0) })).sorted()
        if ids.isEmpty, paragraph.recordingSource == "microphone" { return L10n.text("麦克风") }
        if ids.isEmpty, paragraph.recordingSource == "system" { return L10n.text("系统声音") }
        if ids.isEmpty { return L10n.text(paragraph.start == nil && paragraph.audioFile == nil ? "原有正文" : "发言人未确定") }
        return (ids.count > 1 ? L10n.text("重叠发言 · ") : "") + ids.map { displaySpeakerName($0) }.joined(separator: " / ")
    }
    func paragraphSpeaker(_ paragraph: TranscriptParagraph) -> String {
        let ids = Array(Set(paragraph.speakerIDs.map { canonicalSpeaker($0) })).sorted()
        if ids.isEmpty, paragraph.recordingSource == "microphone" { return "麦克风" }
        if ids.isEmpty, paragraph.recordingSource == "system" { return "系统声音" }
        if ids.isEmpty { return paragraph.start == nil && paragraph.audioFile == nil ? "原有正文" : "发言人未确定" }
        return (ids.count > 1 ? "重叠发言 · " : "") + ids.map { speakerName($0) }.joined(separator: " / ")
    }
}

/// 全局时间只用于展示；播放器始终使用当前续录音频的局部时间。
struct TranscriptPlaybackRange: Equatable {
    let start: Double
    let end: Double
    init?(paragraph: TranscriptParagraph, record: MeetingRecord, duration: Double? = nil) {
        guard let file = paragraph.audioFile, let index = record.audioFiles.firstIndex(of: file),
              (paragraph.start == nil) == (paragraph.end == nil),
              let globalStart = paragraph.start ?? paragraph.alignedStart,
              let globalEnd = paragraph.end ?? paragraph.alignedEnd,
              globalStart.isFinite, globalEnd.isFinite, globalEnd > globalStart else { return nil }
        let earlier = record.audioFiles.prefix(index).reduce(0.0) { $0 + (record.audioDurations[$1] ?? 0) }
        // 无localStart时，只有前置片段时长齐全才能安全换算，不能猜测。
        if paragraph.localStart == nil && !record.audioFiles.prefix(index).allSatisfy({ record.audioDurations[$0] != nil }) { return nil }
        let localStart = paragraph.localStart ?? (globalStart - earlier)
        guard localStart.isFinite, localStart >= 0 else { return nil }
        let localEnd = localStart + (globalEnd - globalStart)
        let limit = duration ?? record.audioDurations[file]
        if let limit, !limit.isFinite || limit <= localStart { return nil }
        self.start = localStart
        self.end = limit.map { min(localEnd, $0) } ?? localEnd
        guard end > start else { return nil }
    }
}

/// 阅读层分组保留原始段落与 ID；混合归属不伪称同时发言。
struct TranscriptReadingGroup: Identifiable {
    var paragraphs: [TranscriptParagraph]
    var id: UUID { paragraphs[0].id }
    var combined: TranscriptParagraph {
        var result = paragraphs[0]
        if result.timingAnchor == nil { result.timingAnchor = paragraphs.compactMap(\.timingAnchor).first }
        for row in paragraphs.dropFirst() {
            result.text += row.separator + row.text
            result.end = row.end
            if result.timingAnchor == nil { result.timingAnchor = row.timingAnchor }
            if Set(result.speakerIDs) != Set(row.speakerIDs) { result.speakerIDs = [] }
        }
        return result
    }
}
enum TranscriptReadability {
    /// Reading structure is independent of recognition windows and alignment.
    /// Every original character belongs to exactly one stable stored paragraph.
    static func fallback(_ text: String, hotwords: [String] = []) -> [TranscriptParagraph] {
        let chars = Array(text)
        guard !chars.isEmpty else { return [] }
        let words=SentencePolicy.usesWords(text)
        let prefix=SentencePolicy.unitPrefix(chars,words:words),boundaries=SentencePolicy.boundaries(chars)
        let target=words ? SentencePolicy.rules.wordTarget : SentencePolicy.rules.characterTarget
        let maximum=words ? SentencePolicy.rules.wordMaximum : SentencePolicy.rules.characterMaximum
        let protected = hotwords.flatMap { word -> [Range<Int>] in
            guard !word.isEmpty else { return [] }
            var result: [Range<Int>] = [], cursor = text.startIndex
            while cursor < text.endIndex, let found = text.range(of: word, options: .caseInsensitive, range: cursor..<text.endIndex) {
                result.append(text.distance(from: text.startIndex, to: found.lowerBound)..<text.distance(from: text.startIndex, to: found.upperBound)); cursor = found.upperBound
            }
            return result
        }
        var result: [TranscriptParagraph] = [], start = 0
        while start < chars.count {
            let weight: (Int) -> Int = { prefix[$0] - prefix[start] }
            var stop = chars.count
            if weight(chars.count) > target {
                let endings = boundaries.filter { $0>start }.sorted()
                if let sentence = endings.first(where: { weight($0) >= target }), weight(sentence) <= maximum { stop = sentence }
                else {
                    let clauses = (start..<chars.count).filter { "，,、：:；;،؛".contains(chars[$0]) && (target/2...maximum).contains(weight($0+1)) }
                    stop = clauses.min(by: { abs(weight($0+1)-target) < abs(weight($1+1)-target) }).map { $0+1 } ?? (start..<chars.count).first(where: { weight($0+1) >= target }).map { $0+1 } ?? chars.count
                }
            }
            while stop < chars.count && (words || (chars[stop-1].isASCII && chars[stop].isASCII)) && (chars[stop-1].isLetter || chars[stop-1].isNumber) && (chars[stop].isLetter || chars[stop].isNumber || "'’-".contains(chars[stop])) { stop += 1 }
            for span in protected where span.lowerBound < stop && stop < span.upperBound { stop = span.upperBound }
            while stop < chars.count && (chars[stop].isWhitespace || "”’\"'」』）)]}".contains(chars[stop])) { stop += 1 }
            result.append(TranscriptParagraph(text: String(chars[start..<stop])))
            start = stop
        }
        return result
    }

    static func groups(_ rows: [TranscriptParagraph]) -> [TranscriptReadingGroup] {
        var result: [TranscriptReadingGroup] = []
        for row in rows {
            if let last = result.last, last.paragraphs.allSatisfy({ $0.previousSpeakerIDs == nil }),
               canJoin(last.combined, row, combinedLength: last.combined.text.count) {
                result[result.count - 1].paragraphs.append(row)
            } else { result.append(TranscriptReadingGroup(paragraphs: [row])) }
        }
        return result
    }
    private static func canJoin(_ a: TranscriptParagraph, _ b: TranscriptParagraph, combinedLength: Int) -> Bool {
        guard a.audioFile == b.audioFile,
              a.speakerIDs.count == 1, Set(a.speakerIDs) == Set(b.speakerIDs),
              a.previousSpeakerIDs == nil, b.previousSpeakerIDs == nil,
              let end = a.end, let start = b.start, let aStart = a.start, let bEnd = b.end,
              [start, end, aStart, bEnd].allSatisfy(\.isFinite),
              start >= end - 0.15, start - end <= 0.45,
              !b.separator.contains("\n"),
              !SentencePolicy.boundaries(Array(a.text)).contains(a.text.count),
              combinedLength + b.text.count <= 180 else { return false }
        let letters: (String) -> Int = { $0.filter { $0.isLetter || $0.isNumber }.count }
        // 短暂归属抖动只影响阅读分组；正常长句和完整短答保留各自边界。
        return (letters(a.text) <= 2 && end - aStart < 0.8) || (letters(b.text) <= 2 && bEnd - start < 0.8)
    }
}
private extension String {
    func hasSuffix(where predicate: (Character) -> Bool) -> Bool { last.map(predicate) ?? false }
}

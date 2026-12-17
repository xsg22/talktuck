import Foundation

/// A single, reversible text revision. Never restore a recording's ownership,
/// audio paths, title, group or capture state from a transcript backup.
struct TranscriptRevision: Codable, Equatable {
    let audioFiles: [String]
    let text: String
    let paragraphs: [TranscriptParagraph]
    let subtitles: String
    let originalCandidates: [OriginalRecognitionCandidate]
    let language: String
    let engine: String?
    let origin: TranscriptionOrigin
    let names: [String: String]
    let aliases: [String: String]
    let customNames: Set<String>
    let analysis: SpeakerAnalysisStatus
    let message: String

    init(_ record: MeetingRecord) {
        audioFiles = record.audioFiles
        text = record.text
        paragraphs = record.transcriptParagraphs
        subtitles = record.subtitles
        originalCandidates = record.originalRecognitionCandidates
        language = record.language
        engine = record.transcriptionEngine
        origin = record.transcriptOrigin
        names = record.speakerNames
        aliases = record.speakerAliases
        customNames = record.customSpeakerNameIDs
        analysis = record.speakerAnalysisStatus
        message = record.speakerAnalysisMessage
    }
}

extension MeetingRecord {
    var canRestoreTranscript: Bool {
        guard let previousTranscript else { return false }
        return previousTranscript.audioFiles == audioFiles && pendingAudioFiles.isEmpty &&
            status != .recording && status != .transcribing && speakerAnalysisStatus != .processing
    }

    mutating func restoreTranscript() -> Bool {
        guard canRestoreTranscript, let revision = previousTranscript else { return false }
        previousTranscript = TranscriptRevision(self)
        text = revision.text
        transcriptParagraphs = revision.paragraphs
        subtitles = revision.subtitles
        originalRecognitionCandidates = revision.originalCandidates
        language = revision.language
        transcriptionEngine = revision.engine
        transcriptOrigin = revision.origin
        speakerNames = revision.names
        speakerAliases = revision.aliases
        customSpeakerNameIDs = revision.customNames
        speakerAnalysisStatus = revision.analysis == .processing ? .cancelled : revision.analysis
        speakerAnalysisMessage = revision.message
        status = text.isEmpty ? .recorded : .completed
        return true
    }

    /// A whole-document correction should not invalidate unrelated timestamps.
    /// Match untouched rows from both ends, then reconcile only the changed span.
    mutating func editFullText(_ value: String) {
        guard value != text else { return }
        guard hasCurrentParagraphs else { text = value; return }
        let rows = transcriptParagraphs
        var middle = value[...]
        var first = 0
        var end = rows.count
        while first < end {
            let row = rows[first].separator + rows[first].text
            guard middle.hasPrefix(row) else { break }
            middle = middle.dropFirst(row.count)
            first += 1
        }
        while first < end {
            let row = rows[end - 1].separator + rows[end - 1].text
            guard middle.hasSuffix(row) else { break }
            middle = middle.dropLast(row.count)
            end -= 1
        }
        var replacement = Array(rows[first..<end])
        let leading = replacement.first?.separator ?? ""
        let body = middle.dropFirst(leading.count)
        let lines = body.split(separator: "\n", omittingEmptySubsequences: false)
        if !replacement.isEmpty, middle.hasPrefix(leading), lines.count == replacement.count,
           replacement.dropFirst().allSatisfy({ $0.separator == "\n" }),
           lines.allSatisfy({ !$0.isEmpty }),
           zip(replacement, lines).allSatisfy({ row, line in
               if row.text == line { return true }
               // Equal line counts alone are not evidence of correspondence
               // after pasting a new document or moving entire paragraphs.
               let prefix = row.text.commonPrefix(with: String(line))
               let suffix = zip(row.text.reversed(), line.reversed()).prefix { $0 == $1 }
               return prefix.contains { $0.isLetter || $0.isNumber } ||
                   suffix.contains { $0.0.isLetter || $0.0.isNumber }
           }) {
            for i in replacement.indices { replacement[i].text = String(lines[i]) }
        } else if replacement.isEmpty, first > 0, !middle.contains("\n") {
            // Typing at the end of a sentence is an edit to that sentence.
            first -= 1
            var row = rows[first]
            row.text += middle
            replacement = [row]
        } else {
            // Cross-paragraph edits are ambiguous. Preserve both neighbours,
            // but never guess a time or speaker for newly composed text.
            if previousTranscript == nil { previousTranscript = TranscriptRevision(self) }
            if first == 0 && end == rows.count {
                // No trustworthy anchors remain. Keep the original rows for
                // undo, but never present stale labels on replacement prose.
                text = value
                return
            }
            replacement = middle.isEmpty ? [] : [TranscriptParagraph(text: String(middle))]
        }
        let revised = Array(rows[..<first]) + replacement + Array(rows[end...])
        if revised.map({ $0.separator + $0.text }).joined() == value {
            transcriptParagraphs = revised
        }
        text = value
    }
}

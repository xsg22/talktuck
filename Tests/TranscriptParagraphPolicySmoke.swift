import Foundation
@main struct TranscriptParagraphPolicySmoke {
    @MainActor static func main() throws {
        let text = String(repeating: String(repeating: "字", count: 30) + "。", count: 4)
        let rows = TranscriptReadability.fallback(text)
        precondition(rows.count == 2 && rows.map(\.text).joined() == text)
        precondition(rows.allSatisfy { $0.start == nil && $0.end == nil })
        let protected = String(repeating: "字", count: 49) + "TalkTuck" + String(repeating: "文", count: 60)
        let named = TranscriptReadability.fallback(protected, hotwords: ["TalkTuck"])
        precondition(named.map(\.text).joined() == protected && named.contains { $0.text.contains("TalkTuck") })
        let a = TranscriptParagraph(text: "页", start: 0, end: 0.2, audioFile: "a", speakerIDs: ["0"])
        let b = TranscriptParagraph(text: "面", start: 0.2, end: 0.4, audioFile: "a", speakerIDs: ["1"])
        precondition(TranscriptReadability.groups([a,b]).count == 2)
        var same = b; same.speakerIDs = ["0"]
        precondition(TranscriptReadability.groups([a,same]).count == 1)
        var paused = same; paused.start = 5.201; paused.end = 5.4
        precondition(TranscriptReadability.groups([a,paused]).count == 2)
        var record = MeetingRecord(title: "policy", text: "", status: .recorded)
        record.audioFiles = ["a"]; record.audioDurations = ["a": 20]
        let original = OriginalRecognitionCandidate(start: 0, end: 20, original: "第一句。第一句。第二句。", selected: "第一句。第二句。")
        let base = TranscriptionOutput(text: "第一句。第二句。", subtitles: "", paragraphs: [TranscriptParagraph(text: "第一句。第二句。",start:0,end:20)], originalCandidates: [original])
        let oldOutput = try JSONDecoder().decode(TranscriptionOutput.self, from: Data(#"{"text":"旧稿","subtitles":""}"#.utf8))
        precondition(oldOutput.originalCandidates.isEmpty, "Old progressive checkpoints remain readable")
        try MeetingRecordingAppend.apply(outputs:[base.readingFallback()],files:["a"],durations:[20],appending:false,to:&record)
        precondition(record.hasCurrentParagraphs && record.transcriptParagraphs.first?.start == 0 && record.transcriptParagraphs.first?.end == 20)
        precondition(TranscriptPlaybackRange(paragraph:record.transcriptParagraphs[0],record:record)?.end == 20, "A failed speaker pass retains the real coarse audio range")
        let partlyTimed = TranscriptionOutput(text:"甲乙",subtitles:"",paragraphs:[TranscriptParagraph(text:"甲",start:0,end:2),TranscriptParagraph(text:"乙")]).readingFallback()
        precondition(partlyTimed.text == "甲乙" && partlyTimed.paragraphs[0].start == 0 && partlyTimed.paragraphs[1].start == nil, "Uncertain timing must not remove another segment's valid timing")
        let mismatched = TranscriptionOutput(text:"完整正文",subtitles:"",paragraphs:[TranscriptParagraph(text:"缺失",start:0,end:2)]).readingFallback()
        precondition(mismatched.paragraphs.map { $0.separator + $0.text }.joined() == "完整正文" && mismatched.paragraphs.allSatisfy { $0.start == nil }, "Never attach an unrelated time to changed text")
        precondition(record.originalRecognitionCandidates.count == 1 && record.originalRecognitionCandidates[0].audioFile == "a")
        precondition(record.originalRecognitionCandidates[0].original == original.original)
        let roundTrip = try JSONDecoder().decode(MeetingRecord.self, from: JSONEncoder().encode(record))
        precondition(roundTrip.originalRecognitionCandidates == record.originalRecognitionCandidates)

        let aligned = [TranscriptParagraph(text:"第一句。",start:1,end:2,speakerIDs:["0"]),TranscriptParagraph(text:"第二句。",start:8,end:9,speakerIDs:["0"])]
        try MeetingRecordingAppend.applySpeakerParagraphs(aligned,base:base,file:"a",to:&record)
        precondition(record.hasCurrentParagraphs && record.transcriptParagraphs.count == 2 && record.subtitles.contains("00:00:08,000"))
        precondition(TranscriptPlaybackRange(paragraph:record.transcriptParagraphs[1],record:record)?.start == 8)
        // A missing prefix time never creates a separate display/storage row.
        let full = "我说完。"
        var partial = record; partial.text = full; partial.status = .completed
        partial.transcriptParagraphs = [TranscriptParagraph(text:full,start:0,end:20,audioFile:"a")]
        let beforeSRT = partial.subtitles
        let uncertain = TranscriptParagraph(text:full,speakerIDs:["0"],alignedStart:1,alignedEnd:2)
        try MeetingRecordingAppend.applySpeakerParagraphs([uncertain],base:TranscriptionOutput(text:full,subtitles:"",paragraphs:[]),file:"a",to:&partial)
        precondition(partial.transcriptParagraphs.count == 1 && partial.paragraphText == full && partial.subtitles == beforeSRT)
        let p = partial.transcriptParagraphs[0]
        precondition(p.start == 1 && p.end == 2 && p.timingEstimated == true && p.localStart == 1 && TranscriptPlaybackRange(paragraph:p,record:partial)?.end == 2)
        var shifted = uncertain; shifted.audioFile = "b"; shifted.applyAudioOffset(10)
        var continued = partial; continued.audioFiles = ["a","b"]; continued.audioDurations = ["a":10,"b":20]
        precondition(shifted.start == nil && shifted.alignedStart == 11 && shifted.localStart == 1 && TranscriptPlaybackRange(paragraph:shifted,record:continued)?.start == 1)
        let root=(ProcessInfo.processInfo.environment["TALKTUCK_TEST_ROOT"].map { URL(fileURLWithPath:$0, isDirectory:true) } ?? FileManager.default.temporaryDirectory).appendingPathComponent("sentence-time-"+UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:root) }
        let library=try MeetingLibrary(root:root)
        _ = try library.save(partial)
        let saved=try library.load(partial.id)
        precondition(saved.transcriptParagraphs.count==1 && saved.transcriptParagraphs[0].alignedStart==1 && saved.transcriptParagraphs[0].alignedEnd==2)
        precondition(saved.originalRecognitionCandidates == partial.originalRecognitionCandidates)
        let published=try AgentDataPublisher.snapshot(saved,libraryRoot:root)
        precondition(published.paragraphs[0].start==1 && published.paragraphs[0].timingEstimated==true && published.paragraphs[0].alignedStart==1 && published.paragraphs[0].text==full)
        print("PASS: 50-character fallback, immutable text, estimated timing, protected words, hard speaker/gap boundaries, aligned save/SRT/playback")
    }
}

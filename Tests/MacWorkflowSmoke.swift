import AppKit
import AVFoundation

/// Exercise the same state transitions as the window with isolated files,
/// a muted writer and no system capture or microphone permission request.
@main struct MacWorkflowSmoke {
    enum Failure: Error { case check(Int) }
    static func check(_ value: Bool, line: Int = #line) throws {
        if !value { throw Failure.check(line) }
    }

    @MainActor static func main() async throws {
        let fm = FileManager.default
        let temporary = ProcessInfo.processInfo.environment["TALKTUCK_TEST_ROOT"].map { URL(fileURLWithPath: $0) } ?? fm.temporaryDirectory
        let root = temporary.appendingPathComponent("workflow-\(UUID())")
        defer { try? fm.removeItem(at: root) }
        let library = try MeetingLibrary(root: root)
        let state = AppState(storageURL: root, connectionNamespace: UUID().uuidString,
            speechModelStore: ASRModelStore(root: root.appendingPathComponent("NoModels")),
            captureStarter: { recorder, request in
                try check(request.progressive == nil)
                try await recorder.start(sources: .muted, directory: request.directory)
            })
        state.recordingMode = .systemAudio
        for busy in [false, true] {
            state.busy = busy
            try check(state.canStartNewRecording)
            state.toggleRecording()
            for _ in 0..<150 where state.preparing { try await Task.sleep(for: .milliseconds(20)) }
            try check(state.recording && !state.liveEnabled && !state.showModelDownload && !state.canStartNewRecording)
            guard let id = state.recordingID else { throw Failure.check(#line) }
            try await Task.sleep(for: .milliseconds(320))
            state.toggleRecording()
            for _ in 0..<150 where state.preparing { try await Task.sleep(for: .milliseconds(20)) }
            let saved = try library.load(id)
            try check(!state.recording && !state.preparing && state.busy == busy)
            try check(saved.queuedTranscriptionAt != nil && saved.pendingAudioFiles.count == 1)
            let archive = try library.audioURLs(for: saved)[0]
            try check(try CanonicalAudioReader(manifestURL: archive).durationFrames > 0)
        }
        state.busy = false
        let queued = try library.list()
        try check(queued.count == 2 && queued.allSatisfy { $0.status == .recorded })
        var record = MeetingRecord(title: "例会", text: "日期。\n提教日期。\n结束。", subtitles: "original", language: "yue")
        let rows = ["日期。", "提教日期。", "结束。"].enumerated().map { i, line in
            TranscriptParagraph(text: line, separator: i == 0 ? "" : "\n", start: Double(i), end: Double(i+1),
                                speakerIDs: [String(i)], localStart: Double(i))
        }
        record.transcriptParagraphs = rows
        let corrected = "日期。\n提交日期。\n结束。"
        try library.save(record)
        state.history = try library.list()
        state.select(record.id)
        state.text = corrected
        try check(state.saveEdits())
        let edited = try library.load(record.id)
        try check(edited.hasCurrentParagraphs && edited.text == corrected && edited.subtitles == "original")
        try check(edited.transcriptParagraphs.map(\.id) == rows.map(\.id))
        try check(edited.transcriptParagraphs[1].speakerIDs == ["1"] && edited.transcriptParagraphs[1].start == 1)
        try check(try AgentDataPublisher.snapshot(edited, libraryRoot: root).paragraphs.count == 3)
        var rewritten = edited
        rewritten.editFullText("开场。\n另一个议题。\n主持人。")
        try check(!rewritten.hasCurrentParagraphs && rewritten.canRestoreTranscript)
        try check(rewritten.restoreTranscript() && rewritten.text == corrected)
        try check(rewritten.transcriptParagraphs == edited.transcriptParagraphs)
        rewritten.audioFiles.append("later.wav")
        try check(!rewritten.restoreTranscript())
        state.search = "日期"
        try check(state.filteredHistory.map(\.id) == [record.id] && state.focusedMatch?.id == rows.first?.id)
        state.moveMatch(-1)
        try check(state.focusedMatch?.id == rows[1].id)
        state.moveMatch(1)
        try check(state.matchIndex == 0 && state.searchPreview(for: edited)?.seconds == 0)
        state.search = "提交"
        try check(state.focusedMatch?.id == rows[1].id && state.searchPreview(for: edited)?.seconds == 1)
        state.text = "日期。\n调整\n明细。\n结束。"
        try check(state.saveEdits())
        let split = try library.load(record.id)
        try check(split.hasCurrentParagraphs && split.transcriptParagraphs.first == rows.first && split.transcriptParagraphs.last == rows.last)
        try check(split.transcriptParagraphs[1].start == nil && split.transcriptParagraphs[1].speakerIDs.isEmpty)
        try check(state.filteredHistory.isEmpty && state.focusedMatch == nil)
        try check(state.restoreTranscript(id: record.id))
        try check(try library.load(record.id).text == corrected)
        try check(state.restoreTranscript(id: record.id) && state.text == split.text)
        let derived = root.appendingPathComponent("AgentData/recordings/\(record.id.uuidString)/transcript.txt")
        let old = Date(timeIntervalSince1970: 1_000_000)
        try fm.setAttributes([.modificationDate: old], ofItemAtPath: derived.path)
        let before = try fm.attributesOfItem(atPath: derived.path)[.modificationDate] as? Date
        library.republishAgentData()
        let after = try fm.attributesOfItem(atPath: derived.path)[.modificationDate] as? Date
        try check(before != nil && before == after)
        try Data("stale".utf8).write(to: derived)
        library.republishAgentData()
        try check(try String(contentsOf: derived, encoding: .utf8) == split.text)
        let a = root.appendingPathComponent("first.wav")
        let b = root.appendingPathComponent("second.wav")
        try Data("a".utf8).write(to: a)
        try Data("b".utf8).write(to: b)
        state.importAudioFiles([a, b, a])
        await state.waitForAudioImports()
        let imported = try library.list().filter { $0.source == .imported }
        try check(imported.count == 2 && imported.allSatisfy { $0.queuedTranscriptionAt != nil })
        print("PASS: muted capture while busy and offline, queued archives, corrections, search, undo and snapshot repair")
    }
}

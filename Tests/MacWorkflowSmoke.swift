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
        try await verifyIndex(state)
        try verifyWordTiming()
        try verifyVocabulary()
        try verifyCorrectionMemory(root)
        try verifyTechnicalSpellings()
        print("PASS: muted capture while busy and offline, queued archives, corrections, search, undo and snapshot repair")
    }

    @MainActor static func verifyIndex(_ state: AppState) async throws {
        let samples = ["预算", "预\u{200B}算", "交付日期", "中文 English", "零", "exécution", "ＡＢＣＤ", "录音测试", "预算预算", "仅标题"]
        state.history = samples.map { MeetingRecord(title: "标题", text: $0) }
        while state.searchIndex.building { await Task.yield() }
        for q in ["预算", "日期", "交付", "预算审批", "ENGLISH", "execution", "abcd", "中", "试", "标题", ""] {
            state.search = q
            let expected = state.history.filter { q.isEmpty || $0.title.localizedStandardContains(q) || $0.text.localizedStandardContains(q) }
            try check(state.filteredHistory.map(\.id) == expected.map(\.id))
        }
        state.history[0].text = "新关键词"
        state.search = "关键词"
        try check(state.filteredHistory.count == 1) // before the asynchronous rebuild
        state.history[0].text = "另一个结果"
        while state.searchIndex.building { await Task.yield() }
        try check(state.filteredHistory.isEmpty)
        state.history.removeAll()
        try check(state.filteredHistory.isEmpty)
    }

    static func verifyWordTiming() throws {
        let result = #"{"paragraphs":[{"text":"预算和预算","separator":"","start":0,"end":5,"speakerIDs":["0"]}],"alignedWords":[{"text":"预算","start":0,"end":1},{"text":"和","start":1,"end":2},{"text":"预算","start":3,"end":5}]}"#
        let text = "预算和预算"
        let rows = try TranscriptionEngine.decodeSpeakerParagraphs(Data(result.utf8), text: text)
        try check(TranscriptOccurrence.matches(in: rows, query: "预算").map(\.seconds) == [0,3])
        var moved = try JSONDecoder().decode(TranscriptParagraph.self, from: JSONEncoder().encode(rows[0]))
        moved.applyAudioOffset(12)
        try check(TranscriptOccurrence.matches(in: [moved], query: "预算").map(\.seconds) == [12,15])
        moved.text = "预算和决算"
        try check(moved.wordStarts == nil)
        let cropped = #"{"paragraphs":[{"text":"和预算","separator":"","start":1,"end":5,"speakerIDs":["0"]}]}"#
        let suffix = try TranscriptionEngine.decodeSpeakerParagraphs(Data(cropped.utf8), text:"和预算", sourceAlignment: Data(result.utf8))
        try check(suffix.first?.firstWordTime(matching: "预算") == 3)
        let bad = result.replacingOccurrences(of: #""text":"和""#, with: #""text":"错""#)
        let fallback = try TranscriptionEngine.decodeSpeakerParagraphs(Data(bad.utf8), text:text)
        try check(fallback.first?.wordStarts == nil && fallback.first?.start == 0)
        let uncertain = result.replacingOccurrences(of: #""start":3"#, with: #""start":3,"timingUncertain":true"#)
        let partial = try TranscriptionEngine.decodeSpeakerParagraphs(Data(uncertain.utf8), text:text)
        try check(TranscriptOccurrence.matches(in: partial, query:"预算").map(\.seconds) == [0,nil])
    }

    @MainActor static func verifyCorrectionMemory(_ root: URL) throws {
        let path = root.appendingPathComponent("vocabulary")
        let store = PersonalHotwords(root: path)
        try check(store.remember("林之远", as: "林知远"))
        try check(store.remember("林之远", as: "林知远"))
        try check(!store.remember("林之远", as: "林志远"))
        try check(!store.remember("林知远", as: "林志远"))
        try check(!store.remember("两句。话", as: "姓名"))
        let loaded = PersonalHotwords(root: path)
        try check(loaded.words == ["林知远"] && loaded.corrections.first?.confirmations == 2)
        let hints = ConfirmedVocabulary.hints(loaded.words, title: "", preview: "林之远", language: "zh", corrections: loaded.corrections)
        try check(hints == loaded.words)
        let account = UUID()
        try loaded.activate(account: account)
        try check(loaded.corrections.isEmpty && loaded.words == ["林知远"])
        try check(loaded.remember("苏雨同", as: "苏雨桐"))
        try loaded.applySync(words: ["苏雨桐"], version: 2, base: ["苏雨桐"])
        try check(loaded.corrections.first?.original == "苏雨同")
        try loaded.activate(account: UUID())
        try check(loaded.corrections.isEmpty && loaded.words.isEmpty)
        try loaded.activate(account: account)
        try loaded.applySync(words: [], version: 3, base: [])
        try check(loaded.corrections.isEmpty)
        try loaded.activate(account: nil)
        try check(loaded.corrections.count == 1)
        loaded.forget(loaded.corrections[0])
        try check(PersonalHotwords(root: path).corrections.isEmpty && loaded.words == ["林知远"])
        try check(loaded.remember("林之远", as: "林知远"))
        loaded.remove("林知远")
        try check(loaded.corrections.isEmpty)
    }

    static func verifyTechnicalSpellings() throws {
        let terms = TechnicalSpellings(["SwiftUI", "WebRTC", "Core ML", "SQLite", "API"])
        try check(terms.normalized("用 Swift U I 和 Web R T C、Core M L 写入 S Q Lite。") == "用 SwiftUI 和 WebRTC、Core ML 写入 SQLite。")
        let control = "SQLite3 MySwiftUI2 https://sample.invalid/sqlite XWebRTCDev A P I"
        try check(terms.normalized(control) == control)
        try check(TechnicalSpellings(["CoreML", "Core ML"]).normalized("Core M L") == "Core M L")
        let source = "Swift U I 发布"
        let row = TranscriptParagraph(text: source, start: 1, end: 5, wordStarts: [10, 2200, 8, 1300, 6, 600, 0, 0], recordingSource: "system")
        var result = row
        terms.apply(to: &result)
        try check(result.text == "SwiftUI 发布" && result.wordStarts == [8, 2200, 6, 1300, 5, 600, 0, 0])
        try check(result.recordingSource == "system" && result.firstWordTime(matching: "发布") == 3.2)
        let saved = try JSONDecoder().decode(TranscriptParagraph.self, from: JSONEncoder().encode(result))
        try check(saved.beforeCorrection?.text == source)
        result.applyCorrection(source)
        try check(result == row)
        let name = TranscriptParagraph(text: "请林之远", start: 1, end: 4, wordStarts: [0,0,3,200,6,400,9,600])
        var fixed = name
        fixed.applyCorrection("请林知远")
        try check(fixed.wordStarts == name.wordStarts && fixed.beforeCorrection?.text == name.text)
        try check(ConfirmedVocabulary.editedPair(from: name.text, to: fixed.text) == .init(original: "林之远", replacement: "林知远"))
    }

    static func verifyVocabulary() throws {
        let words = ["青禾数据平台", "林知远"] + (1...18).map { "项目\($0)" }
        let selected = ConfirmedVocabulary.hints(words, title: "产品例会", preview:"林知远明天演示", language:"zh")
        try check(selected.last == "林知远" && selected.count == words.count && Set(selected) == Set(words))
        try check(ConfirmedVocabulary.hints(words, title: "", language: "zh") == words)
        // A term outside the initial 12 must still be available when it
        // appears in the worker's running context later in the recording.
        try check(!selected.suffix(12).contains("青禾数据平台") && selected.contains("青禾数据平台"))
        let conflicts = ["青禾数据平台"]
        let place = "北京的清河数据平台"
        try check(ConfirmedVocabulary.hints(conflicts, title: "", preview:place, language:"zh").isEmpty)
        try check(ConfirmedVocabulary.hints(conflicts, title: "", preview:"北京的星河数据平台", language:"zh").isEmpty)
        try check(ConfirmedVocabulary.hints(conflicts, title: "青禾数据平台", preview:place, language:"zh") == conflicts)
        let names = ["林知远", "青禾数据平台", "星澜计划"] + (0..<997).map { "term\($0)" }
        let index = ConfirmedVocabulary.Index(names, language: "zh")
        let ranked = index.hints(title: "产品例会", preview: "演示亲和数据平台，请发给林之远。星蓝计划的交付日期。")
        try check(Set(ranked.suffix(12)).isSuperset(of: names.prefix(3)))
        try check(ConfirmedVocabulary.hints(["林知远","林志远"], title: "", preview:"联系林之远", language:"zh").isEmpty)
        try check(ConfirmedVocabulary.suggestions(in:"通知李鸣", words:["李明"], language:"zh").first?.replacement == "李明")
        try check(ConfirmedVocabulary.suggestions(in:"请联系张新文", words:["张兴文"], language:"zh").first?.replacement == "张兴文")
        try check(ConfirmedVocabulary.suggestions(in:"林知远和林之远", words:["林知远"], language:"zh").count == 1)
        let options = ConfirmedVocabulary.suggestions(in: place, words: conflicts, language:"zh")
        try check(options == [.init(original:"清河数据平台",replacement:"青禾数据平台")])
        try check(ConfirmedVocabulary.suggestions(in: place, words: conflicts, language:"yue").isEmpty)
        try check(ConfirmedVocabulary.suggestions(in: place, words: [], language:"zh").isEmpty)
    }
}

import Foundation

@main struct AgentDataSmoke {
    static func check(_ condition: Bool) { precondition(condition) }
    static func main() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("talktuck-agent-" + UUID().uuidString)
        defer { try? fm.removeItem(at: root) }
        let library = try MeetingLibrary(root: root)
        let publicRoot = root.appendingPathComponent("AgentData")
        let store = AgentReadStore(root: publicRoot)
        check(try store.list().isEmpty)
        var record = MeetingRecord(title: "测试转录", text: "你好，世界！", notes: "私有历史笔记", summary: "历史总结", previewText: "未定稿")
        record.speakerAnalysisStatus = .processing
        _ = try library.save(record)
        let first = try store.read(record.id)
        precondition(first.livePreview == nil && first.transcriptionReady && !first.ready)
        precondition(first.schemaVersion == 2 && first.processing?.stage == "analyzing_speakers")
        precondition(first.readiness == AgentReadiness(transcript: true, speakers: "processing", usable: true))
        precondition(first.importInfo == nil && first.appliedOptions == nil && first.speakers.isEmpty)
        precondition(first.finalText == record.text && first.legacyContentAvailable && first.revision == 1)
        precondition(!first.markdown.contains("私有历史") && !first.markdown.contains("历史总结"))
        check(try store.read(record.id, includePreview: true).livePreview == "未定稿")
        check(try store.changes(since: 0).events.count == 1)
        _ = try library.save(record)
        check(try store.read(record.id).revision == 1) // 无内容变化不制造新版本。
        record.speakerAnalysisStatus = .completed
        _ = try library.save(record)
        check(try store.read(record.id).ready)
        let completedSnapshot = try store.read(record.id)
        precondition(completedSnapshot.revision == 2)
        precondition(completedSnapshot.processing == AgentProcessing(stage: "completed", errorCode: nil, message: nil))
        precondition(completedSnapshot.readiness == AgentReadiness(transcript: true, speakers: "completed", usable: true))
        check(try store.changes(since: 1).events.count == 1)
        check(try store.changes(since: 999).resyncRequired)
        let before = try Data(contentsOf: library.directory(for: record.id).appendingPathComponent("meeting.json"))
        _ = try store.list(); _ = try store.changes(since: 0)
        check(try Data(contentsOf: library.directory(for: record.id).appendingPathComponent("meeting.json")) == before)
        // 导入元数据、按次转写参数与声纹命名标记进入对外快照，但不含用户原始请求文本以外的私有内容。
        var imported = MeetingRecord(title: "导入视频", text: "第一段第二段", status: .completed)
        imported.source = .imported
        imported.speakerAnalysisStatus = .partial
        imported.speakerNames = ["spk1": "示例说话人 A", "spk2": "发言人 2"]
        imported.transcriptParagraphs = [TranscriptParagraph(text: "第一段", speakerIDs: ["spk1"]), TranscriptParagraph(text: "第二段", speakerIDs: ["spk2"])]
        imported.importedMedia = ImportedMedia(originalFileName: "周会.mp4", mediaKind: "video", contentHash: "abc123", byteSize: 1024,
            request: AgentTranscriptionRequest(language: "en", hotwords: ["词一"], context: "产品评审"))
        imported.appliedTranscription = AppliedTranscriptionOptions(language: "zh", personalHotwordCount: 3, requestHotwordCount: 1, contextProvided: true)
        let importedSnapshot = try AgentDataPublisher.snapshot(imported, libraryRoot: root)
        precondition(importedSnapshot.processing?.stage == "partial" && importedSnapshot.processing?.errorCode == "speakers_partial")
        precondition(importedSnapshot.readiness == AgentReadiness(transcript: true, speakers: "partial", usable: true))
        precondition(importedSnapshot.importInfo == AgentImportInfo(originalFileName: "周会.mp4", mediaKind: "video", contentHash: "abc123", byteSize: 1024))
        precondition(importedSnapshot.appliedOptions == AgentAppliedOptions(language: "zh", personalHotwordCount: 3, requestHotwordCount: 1, contextProvided: true))
        precondition(Dictionary(uniqueKeysWithValues: importedSnapshot.speakers.map { ($0.id, $0.named) }) == ["spk1": true, "spk2": false])
        precondition(importedSnapshot.paragraphs.count == 2 && importedSnapshot.paragraphs[0].speakers == ["示例说话人 A"])
        // 旧 v1 快照仍可读，并派生 processing/readiness/named，不因升级失效。
        let legacyRoot = fm.temporaryDirectory.appendingPathComponent("talktuck-agent-legacy-" + UUID().uuidString)
        defer { try? fm.removeItem(at: legacyRoot) }
        let legacyID = UUID()
        let legacyDir = legacyRoot.appendingPathComponent("recordings/\(legacyID.uuidString)")
        try fm.createDirectory(at: legacyDir, withIntermediateDirectories: true)
        let legacyJSON = """
        {"schemaVersion":1,"id":"\(legacyID.uuidString)","title":"旧录音","createdAt":"2026-01-01T00:00:00Z","updatedAt":"2026-01-01T00:00:00Z","status":"completed","language":"zh","duration":1,"revision":1,"contentDigest":"x","transcriptionReady":true,"speakerAnalysisStatus":"partial","ready":true,"finalText":"你好","originalSubtitles":"","markdown":"","paragraphs":[],"audioFiles":[],"speakers":[{"id":"a","name":"发言人 1"},{"id":"b","name":"示例说话人 B"}],"previewIsFinal":false,"legacyContentAvailable":false}
        """
        try Data(legacyJSON.utf8).write(to: legacyDir.appendingPathComponent("record.json"))
        let legacy = try AgentReadStore(root: legacyRoot).read(legacyID)
        precondition(legacy.schemaVersion == 1 && legacy.processing?.stage == "partial")
        precondition(legacy.readiness == AgentReadiness(transcript: true, speakers: "partial", usable: true))
        precondition(Dictionary(uniqueKeysWithValues: legacy.speakers.map { ($0.id, $0.named) }) == ["a": false, "b": true])
        let secret = String(decoding: try AgentCodec.encoder().encode(first), as: UTF8.self)
        precondition(!secret.contains("历史总结") && !secret.contains("私有历史笔记") && !secret.contains("assistantEntries"))
        // 发布路径损坏不能回滚已保存的会议或音频。
        try fm.removeItem(at: publicRoot)
        try Data("blocked".utf8).write(to: publicRoot)
        record.text = "新正文已保留"
        _ = try library.save(record)
        check(try library.load(record.id).text == "新正文已保留")
        precondition(library.publicationError != nil)
        try fm.removeItem(at: publicRoot)
        library.republishAgentData()
        precondition(library.publicationError == nil)
        check(try store.read(record.id).finalText == "新正文已保留")
        // 音频路径逃逸拒绝。
        var unsafe = record; unsafe.audioFiles = ["../secret"]
        do { _ = try AgentDataPublisher.snapshot(unsafe, libraryRoot: root); fatalError("unsafe accepted") } catch { }
        // 读快照不能通过符号链接逃逸至其他目录。
        let link = publicRoot.appendingPathComponent("recordings/" + UUID().uuidString)
        try fm.createSymbolicLink(at: link, withDestinationURL: root)
        do { _ = try store.read(UUID(uuidString: link.lastPathComponent)!); fatalError("symlink accepted") } catch { }
        try fm.removeItem(at: link)
        // 删除原件后显式重建清理已发布副本，并保留删除事件。
        try fm.removeItem(at: library.directory(for: record.id))
        library.republishAgentData()
        check(try store.list().isEmpty)
        check(try store.changes(since: 0).events.last?.kind == "deleted")
        print("PASS: 本机快照白名单、草稿隔离、ready、幂等版本、游标、只读、发布故障保原件、路径安全、删除回收")
    }
}

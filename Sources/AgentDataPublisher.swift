import Foundation
import CryptoKit

/// 仅App串行调用。任何发布失败均由主库捕获，不影响录音与会议保存。
final class AgentDataPublisher {
    let root: URL
    private let manager = FileManager.default
    private var published: [UUID: (stable: String, full: String, time: Date)] = [:]
    init(libraryRoot: URL) { root = libraryRoot.appendingPathComponent("AgentData") }

    func prepare() throws {
        published.removeAll()
        try manager.createDirectory(at: root.appendingPathComponent("recordings"), withIntermediateDirectories: true)
        for (filename, content) in [("index.json", "[]"), ("events.json", "[]"), ("README.md", Self.instructions)] {
            let url = root.appendingPathComponent(filename)
            if !manager.fileExists(atPath: url.path) { try Data(content.utf8).write(to: url, options: .atomic) }
        }
        let setup = AgentSetup(appURL: Bundle.main.bundleURL, dataRoot: root)
        try Data(setup.guide.utf8).write(to: root.appendingPathComponent("SETUP.md"), options: .atomic)
    }
    static func markdown(_ record: MeetingRecord) -> String {
        let title = record.title.replacingOccurrences(of: "\n", with: " ").replacingOccurrences(of: "\r", with: " ")
        var content = "# \(title)\n\n录音时间：\(ISO8601DateFormatter().string(from: record.created))\n\n音频时长：\(Int(max(0, record.duration))) 秒\n\n## 转录正文\n\n"
        if record.hasCurrentParagraphs {
            for row in record.transcriptParagraphs {
                if let time = row.start { content += "**\(record.paragraphSpeaker(row)) · \(Int(max(0, time))) 秒**\n\n" }
                content += row.text + "\n\n"
            }
        } else { content += record.text + "\n" }
        return content
    }
    /// App export/sync presentation; canonical Agent snapshots never depend on the interface language.
    static func presentationMarkdown(_ record: MeetingRecord) -> String {
        let title = record.title.replacingOccurrences(of: "\n", with: " ").replacingOccurrences(of: "\r", with: " ")
        var content = L10n.format("# {0}\n\n录音时间：{1}\n\n音频时长：{2} 秒\n\n## 转录正文\n\n", title,
                                 ISO8601DateFormatter().string(from: record.created), String(Int(max(0, record.duration))))
        if record.hasCurrentParagraphs {
            for row in record.transcriptParagraphs {
                if let time = row.start { content += L10n.format("**{0} · {1} 秒**\n\n", record.displayParagraphSpeaker(row), String(Int(max(0, time)))) }
                content += row.text + "\n\n"
            }
        } else { content += record.text + "\n" }
        return content
    }
    static func snapshot(_ record: MeetingRecord, libraryRoot: URL, revision: Int = 0) throws -> AgentRecording {
        let fm = FileManager.default
        let meeting = libraryRoot.appendingPathComponent("Meetings/\(record.id.uuidString)")
        let audio = try record.audioFiles.enumerated().map { index, file -> AgentAudio in
            let url = try MeetingLibrary.managedAudioURL(file,in:meeting)
            let mime = ["m4a":"audio/mp4","wav":"audio/wav","mp3":"audio/mpeg","aiff":"audio/aiff","caf":"audio/x-caf","json":"application/json"][url.pathExtension.lowercased()] ?? "application/octet-stream"
            return AgentAudio(part:index+1,path:url.path,mime:mime,duration:record.audioDurations[file],available:fm.fileExists(atPath:url.path))
        }
        let paragraphs = record.hasCurrentParagraphs ? record.transcriptParagraphs.map { row in
            AgentParagraph(id: row.id, text: row.text, separator: row.separator, start: row.start, end: row.end,
                audioPart: row.audioFile.flatMap { record.audioFiles.firstIndex(of: $0).map { $0 + 1 } }, localStart: row.localStart,
                speakers: Array(Set(row.speakerIDs.map { record.speakerName($0) })).sorted(), speakerIDs: Array(Set(row.speakerIDs.map { record.canonicalSpeaker($0) })).sorted(), alignedStart: row.alignedStart, alignedEnd: row.alignedEnd, timingEstimated: row.timingEstimated)
        } : []
        let transcriptionReady = !record.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && record.status == .completed
        let catalogURL = libraryRoot.appendingPathComponent("organization.json")
        let catalog = fm.fileExists(atPath: catalogURL.path) ? try JSONDecoder().decode(LibraryOrganization.self, from: Data(contentsOf: catalogURL)) : LibraryOrganization()
        let group = catalog.group(record.groupID).map { AgentCollection(id: $0.id, name: $0.name) }
        let organization = AgentOrganization(group: group)
        let stage = AgentRecording.derivedStage(status: record.status.rawValue, queued: record.queuedTranscriptionAt != nil,
            transcriptionReady: transcriptionReady, speakerAnalysisStatus: record.speakerAnalysisStatus.rawValue)
        var errorCode: String? = nil
        var processingMessage: String? = nil
        switch stage {
        case "failed": errorCode = "transcription_failed"; processingMessage = record.recoveryMessage
        case "interrupted": errorCode = "interrupted"; processingMessage = record.recoveryMessage
        case "analyzing_speakers": processingMessage = record.speakerAnalysisMessage
        case "partial":
            switch record.speakerAnalysisStatus {
            case .failed: errorCode = "speakers_failed"
            case .cancelled: errorCode = "speakers_cancelled"
            case .partial: errorCode = "speakers_partial"
            default: break
            }
            processingMessage = record.speakerAnalysisMessage.isEmpty ? nil : record.speakerAnalysisMessage
        default: break
        }
        let processing = AgentProcessing(stage: stage, errorCode: errorCode, message: processingMessage)
        let readiness = AgentRecording.derivedReadiness(transcriptionReady: transcriptionReady, speakerAnalysisStatus: record.speakerAnalysisStatus.rawValue)
        let importInfo = record.importedMedia.map { AgentImportInfo(originalFileName: $0.originalFileName, mediaKind: $0.mediaKind, contentHash: $0.contentHash, byteSize: $0.byteSize) }
        let appliedOptions = record.appliedTranscription.map { AgentAppliedOptions(language: $0.language, personalHotwordCount: $0.personalHotwordCount, requestHotwordCount: $0.requestHotwordCount, contextProvided: $0.contextProvided) }
        return AgentRecording(organization: organization, id: record.id, title: record.title, createdAt: record.created, updatedAt: record.updated, status: record.status.rawValue,
            language: record.language, duration: record.duration, revision: revision, contentDigest: "", transcriptionReady: transcriptionReady,
            speakerAnalysisStatus: record.speakerAnalysisStatus.rawValue, ready: transcriptionReady && record.speakerAnalysisStatus != .processing,
            finalText: record.text, originalSubtitles: record.subtitles, markdown: markdown(record), paragraphs: paragraphs, audioFiles: audio,
            speakers: Array(Set(record.transcriptParagraphs.flatMap(\.speakerIDs).map { record.canonicalSpeaker($0) })).sorted().map {
                let name = record.speakerName($0)
                return AgentSpeaker(id: $0, name: name, named: AgentSpeaker.isNamed(name))
            },
            transcriptionEngine: record.transcriptionEngine, previewEngine: record.previewEngine,
            captureWarnings: record.captureWarnings.isEmpty ? nil : record.captureWarnings,
            livePreview: record.previewText.isEmpty ? nil : record.previewText,
            legacyContentAvailable: !record.notes.isEmpty || !(record.summary ?? "").isEmpty || !record.enhancedNotes.isEmpty || !record.assistantEntries.isEmpty,
            processing: processing, readiness: readiness, importInfo: importInfo, appliedOptions: appliedOptions)
    }
    // Only a full, account-scoped refresh batches the index. Per-record saves
    // and change notifications remain atomic and immediately visible.
    private var batchIndex: [[String: String]]?
    private var batchEvents: [AgentChange]?

    func publishLibrary(_ records: [MeetingRecord], libraryRoot: URL) throws {
        batchIndex = []
        defer { batchIndex = nil; batchEvents = nil }
        batchEvents = try AgentCodec.decoder().decode([AgentChange].self, from: Data(contentsOf: root.appendingPathComponent("events.json")))
        for record in records { try publish(record, libraryRoot: libraryRoot) }
        try writeIfChanged(AgentCodec.encoder().encode(batchIndex ?? []), to: root.appendingPathComponent("index.json"))
        try writeIfChanged(Data(Self.instructions.utf8), to: root.appendingPathComponent("README.md"))
    }

    private func writeIfChanged(_ data: Data, to url: URL) throws {
        if (try? Data(contentsOf: url)) != data { try data.write(to: url, options: .atomic) }
    }

    func publish(_ record: MeetingRecord, libraryRoot: URL) throws {
        let store = AgentReadStore(root: root)
        let old = try? store.read(record.id, includePreview: true)
        var snapshot = try Self.snapshot(record, libraryRoot: libraryRoot)
        // digest不受保存时间影响，避免无内容变化的自动保存产生重复事件。
        var digestSource = snapshot; digestSource.updatedAt = Date(timeIntervalSince1970: 0)
        // 整理信息独立版本；分组不使已有转录引用与分析过期。
        digestSource.organization = nil
        snapshot.contentDigest = SHA256.hash(data: try AgentCodec.encoder().encode(digestSource)).map { String(format: "%02x", $0) }.joined()
        var previousOrganization = old?.organization
        previousOrganization?.revision = 0
        let previousURL = root.appendingPathComponent("recordings/\(record.id.uuidString)/record.json")
        // Only inspect the old organization for retired development keys.
        struct Prior: Decodable {
            struct Organization: Decodable {
                enum Keys: String, CodingKey { case tags, bookmarks }
                let retired: Bool
                init(from decoder: Decoder) throws {
                    let keys = try decoder.container(keyedBy: Keys.self)
                    retired = keys.contains(.tags) || keys.contains(.bookmarks)
                }
            }
            let organization: Organization?
        }
        let retiredField = old?.organization != nil && (try? JSONDecoder().decode(Prior.self, from: Data(contentsOf: previousURL)).organization?.retired) == true
        let metadataChanged = retiredField || previousOrganization != snapshot.organization
        snapshot.organization?.revision = (old?.organization?.revision ?? 0) + (metadataChanged ? 1 : 0)
        if batchIndex != nil, let old, old.contentDigest == snapshot.contentDigest, !metadataChanged {
            try writeDerived(old)
            try ensureChange(old)
            try refreshIndex(record: old)
            return
        }
        var fullSource = snapshot; fullSource.updatedAt = Date(timeIntervalSince1970: 0)
        let full = SHA256.hash(data: try AgentCodec.encoder().encode(fullSource)).map { String(format: "%02x", $0) }.joined()
        var stableSource = fullSource; stableSource.livePreview = nil; stableSource.contentDigest = ""
        let stable = SHA256.hash(data: try AgentCodec.encoder().encode(stableSource)).map { String(format: "%02x", $0) }.joined()
        if let last = published[record.id] {
            if last.full == full { return }
            // 高频partial只发布至多每2秒一份；状态/正文/分人变化始终立即发布。
            if last.stable == stable && Date().timeIntervalSince(last.time) < 2 { return }
        }
        if old?.contentDigest == snapshot.contentDigest, !metadataChanged, let old {
            // 上次可能在快照已写入后发布日志失败；重试补齐日志和索引。
            try writeDerived(old)
            try ensureChange(old)
            try refreshIndex(record: old)
            published[record.id] = (stable, full, Date())
            return
        }
        snapshot.revision = old?.contentDigest == snapshot.contentDigest ? (old?.revision ?? 0) : (old?.revision ?? 0) + 1
        let directory = root.appendingPathComponent("recordings/\(record.id.uuidString)")
        try manager.createDirectory(at: directory, withIntermediateDirectories: true)
        try writeDerived(snapshot)
        try AgentCodec.encoder().encode(snapshot).write(to: directory.appendingPathComponent("record.json"), options: .atomic)
        try appendChange(id: record.id, revision: snapshot.revision, kind: old?.contentDigest == snapshot.contentDigest ? "metadata" : "updated", metadataRevision: snapshot.organization?.revision)
        try refreshIndex(record: snapshot)
        published[record.id] = (stable, full, Date())
    }
    private func writeDerived(_ snapshot: AgentRecording) throws {
        let directory = root.appendingPathComponent("recordings/\(snapshot.id.uuidString)")
        try writeIfChanged(Data(snapshot.finalText.utf8), to: directory.appendingPathComponent("transcript.txt"))
        try writeIfChanged(Data(snapshot.markdown.utf8), to: directory.appendingPathComponent("transcript.md"))
        try writeIfChanged(Data(snapshot.originalSubtitles.utf8), to: directory.appendingPathComponent("transcript.srt"))
    }
    func remove(_ id: UUID) throws {
        published.removeValue(forKey: id)
        let directory = root.appendingPathComponent("recordings/\(id.uuidString)")
        if manager.fileExists(atPath: directory.path) { try manager.removeItem(at: directory) }
        try appendChange(id: id, revision: 0, kind: "deleted")
        try refreshIndex(removing: id)
    }
    private func appendChange(id: UUID, revision: Int, kind: String, metadataRevision: Int? = nil) throws {
        let url = root.appendingPathComponent("events.json")
        var events = batchEvents ?? []
        if batchEvents == nil && manager.fileExists(atPath: url.path) { events = try AgentCodec.decoder().decode([AgentChange].self, from: Data(contentsOf: url)) }
        events.append(AgentChange(metadataRevision: metadataRevision, sequence: (events.last?.sequence ?? 0) + 1, id: id, revision: revision, kind: kind))
        try manager.createDirectory(at: root, withIntermediateDirectories: true)
        let retained = Array(events.suffix(2000))
        try AgentCodec.encoder().encode(retained).write(to: url, options: .atomic)
        if batchEvents != nil { batchEvents = retained }
    }
    private func ensureChange(_ snapshot: AgentRecording) throws {
        let url = root.appendingPathComponent("events.json")
        let events = try batchEvents ?? AgentCodec.decoder().decode([AgentChange].self, from: Data(contentsOf: url))
        let metadataRevision = snapshot.organization?.revision
        if !events.contains(where: { $0.id == snapshot.id && $0.revision == snapshot.revision && $0.metadataRevision == metadataRevision && $0.kind != "deleted" }) {
            let hasContent = events.contains { $0.id == snapshot.id && $0.revision == snapshot.revision && $0.kind == "updated" }
            try appendChange(id: snapshot.id, revision: snapshot.revision, kind: hasContent ? "metadata" : "updated", metadataRevision: metadataRevision)
        }
    }
    private func refreshIndex(record: AgentRecording? = nil, removing id: UUID? = nil) throws {
        if let record, batchIndex != nil {
            batchIndex?.append(indexRow(record))
            return
        }
        let url = root.appendingPathComponent("index.json")
        var rows = (try? AgentCodec.decoder().decode([[String: String]].self, from: Data(contentsOf: url))) ?? []
        if let id { rows.removeAll { $0["id"] == id.uuidString } }
        if let record {
            rows.removeAll { $0["id"] == record.id.uuidString }
            rows.append(indexRow(record))
        }
        try AgentCodec.encoder().encode(rows).write(to: url, options: .atomic)
        try Data(Self.instructions.utf8).write(to: root.appendingPathComponent("README.md"), options: .atomic)
    }
    private func indexRow(_ record: AgentRecording) -> [String: String] {
        ["id": record.id.uuidString, "title": record.title, "status": record.status, "revision": String(record.revision)]
    }
    static let instructions = """
    # TalkTuck · 本机 Agent 接口 v2
    用App包内 Contents/MacOS/talktuck 执行 setup --json 获取 Skill 和安装说明，或执行 list、read UUID --format json|md|txt|srt、audio UUID、changes --since N、import PATH... [--language zh|yue|en|auto] [--hotwords 词1,词2] [--context 领域说明] [--wait] [--timeout 秒] [--launch]、wait UUID --timeout 秒 或 mcp。文件接入说明见 SETUP.md。
    MCP配置：command为该可执行文件的绝对路径，args为["mcp"]；不需要账号、不开放端口。
    默认只返回最终正文；read可显式增加--include-preview读取未定稿草稿。草稿不得视为最终转录。
    record.json为单文件原子快照；跨文件可能处于不同版本，优先读取它。schemaVersion=2；revision为单条版本，contentDigest标记内容变化。
    processing.stage表示任务状态：queued、transcribing、analyzing_speakers、completed、partial、failed、interrupted、recording、not_requested；终态为completed、partial、failed、interrupted、not_requested。
    readiness.transcript表示正文可用，readiness.speakers为分人/声纹状态，readiness.usable表示现在就能消费正文。completed表示正文与分人命名已完成；partial表示正文可用但分人/声纹只完成一部分，错误码见processing.errorCode。
    speakers[].named为true表示已由声纹或用户改名得到真实姓名，false为“发言人 N”等占位标签。appliedOptions记录本次实际应用的语言、热词数量与领域背景。importInfo仅导入文件存在，包含原始文件名、媒体类型、内容指纹contentHash与字节数。
    import会复制文件到本机录音库并排队转写，绝不修改或删除源文件；相同contentHash已入库时直接返回既有录音，除非force=true。视频会先抽取音轨。导入需要TalkTuck正在运行（--launch可冷启动已安装App的默认资料目录），模型未下载时任务停留在queued。
    organization包含分组及独立revision；分类变化发出metadata事件，转录revision/contentDigest保持不变。list支持query/groupId/ungrouped筛选。
    transcriptionReady表示完整正文已保存，ready还要求分人不处于processing；分人failed/partial/cancelled时文字仍可使用。
    events.json最多保留2000条，changes的resyncRequired=true时请重新list。删除事件不包含原文。
    音频以本机绝对路径引用，不复制；available在发布时检查，实际读取前需再次确认。不要修改内部Meetings目录。
    不包含历史AI总结、问答、笔记或账号凭据；旧附加内容仍保留在App原始数据中。
    本机文件遵循当前用户的文件权限。CLI读取不会启动App、恢复录音或加载模型；只有import/control会写队列。
    """
}

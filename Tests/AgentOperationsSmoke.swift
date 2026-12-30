import Foundation
import AVFoundation

@main struct AgentOperationsSmoke {
    @MainActor static func main() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("talktuck-agent-operations-" + UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let library = try MeetingLibrary(root: root)
        let source = root.appendingPathComponent("source.wav")
        let format = AVAudioFormat(standardFormatWithSampleRate: 16000, channels: 1)!
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 32000)!
        buffer.frameLength = 32000
        memset(buffer.floatChannelData![0], 0, 32000 * MemoryLayout<Float>.size)
        do { let file = try AVAudioFile(forWriting: source, settings: format.settings); try file.write(from: buffer) }
        var record = MeetingRecord(title: "操作测试", text: "第一段第二段第三段", duration: 2, status: .completed)
        record.speakerAnalysisStatus = .completed
        record.speakerNames = ["spk1": "张三", "spk2": "李四", "spk3": "王五"]
        _ = try library.importAudio(source, into: &record)
        let audioFile = record.audioFiles[0]
        record.audioDurations[audioFile] = 2
        record.transcriptParagraphs = [
            TranscriptParagraph(text: "第一段", start: 0.2, end: 0.8, audioFile: audioFile, speakerIDs: ["spk1"], localStart: 0.2),
            TranscriptParagraph(text: "第二段", start: 1.0, end: 1.6, audioFile: audioFile, speakerIDs: ["spk2"], localStart: 1.0),
            TranscriptParagraph(text: "第三段", start: 1.6, end: 1.9, audioFile: audioFile, speakerIDs: ["spk3"], localStart: 1.6),
        ]
        record.text = record.transcriptParagraphs.map { $0.separator + $0.text }.joined()
        _ = try library.save(record)
        var failed = MeetingRecord(title: "待重试", text: "", status: .failed)
        failed.audioFiles = ["missing.m4a"]
        _ = try library.save(failed)

        let state = AppState(storageURL: root, connectionNamespace: "agent-operations-" + UUID().uuidString)
        state.select(record.id)

        func result(_ commandID: UUID) throws -> [String: Any] {
            let url = state.agentDataURL.appendingPathComponent("Control/results/\(commandID.uuidString).json")
            return try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as! [String: Any]
        }

        // Group ensure/create/rename/move/rename recording.
        let groupID = try state.ensureAgentGroup("客户项目")
        let reusedGroup = try state.ensureAgentGroup("客户项目")
        precondition(groupID == reusedGroup && state.organization.group(groupID)?.name == "客户项目")
        let createAgain = state.performAgentOrganize(TalkTuckOrganizeRequest(operation: "group_create", name: "客户项目"))
        precondition(createAgain.accepted && createAgain.details["created"] as? Bool == false)
        let created = state.performAgentOrganize(TalkTuckOrganizeRequest(operation: "group_create", name: "临时组"))
        precondition(created.accepted)
        let createdID = UUID(uuidString: (created.details["group"] as? [String: Any])?["id"] as? String ?? "")!
        let renamedGroup = state.performAgentOrganize(TalkTuckOrganizeRequest(operation: "group_rename", groupID: createdID, name: "正式组"))
        precondition(renamedGroup.accepted && state.organization.group(createdID)?.name == "正式组")
        let duplicate = state.performAgentOrganize(TalkTuckOrganizeRequest(operation: "group_rename", groupID: createdID, name: "客户项目"))
        precondition(!duplicate.accepted && duplicate.details["errorCode"] as? String == "group_invalid")
        let moved = state.performAgentOrganize(TalkTuckOrganizeRequest(operation: "move", recordingIDs: [record.id], groupID: createdID, ungrouped: nil))
        let afterMove = try library.load(record.id)
        precondition(moved.accepted && afterMove.groupID == createdID)
        let ungrouped = state.performAgentOrganize(TalkTuckOrganizeRequest(operation: "move", recordingIDs: [record.id], groupID: nil, ungrouped: true))
        let afterUngroup = try library.load(record.id)
        precondition(ungrouped.accepted && afterUngroup.groupID == nil)
        let renamed = state.performAgentOrganize(TalkTuckOrganizeRequest(operation: "rename", recordingID: record.id, title: "新标题"))
        let afterRename = try library.load(record.id)
        precondition(renamed.accepted && afterRename.title == "新标题")
        let missing = state.performAgentOrganize(TalkTuckOrganizeRequest(operation: "rename", recordingID: UUID(), title: "不存在"))
        precondition(!missing.accepted && missing.details["errorCode"] as? String == "not_found")

        // Speaker rename, rename+merge, merge.
        var speakerRename = TalkTuckOrganizeRequest(operation: "speaker_rename", recordingID: record.id)
        speakerRename.speakerID = "spk1"; speakerRename.name = "张三改名"
        let renamedSpeaker = state.performAgentOrganize(speakerRename)
        let afterSpeakerRename = try library.load(record.id)
        precondition(renamedSpeaker.accepted && afterSpeakerRename.speakerNames["spk1"] == "张三改名")
        var mergeRename = TalkTuckOrganizeRequest(operation: "speaker_rename", recordingID: record.id)
        mergeRename.speakerID = "spk1"; mergeRename.name = "合并后名称"; mergeRename.targetSpeakerID = "spk2"
        let mergedRename = state.performAgentOrganize(mergeRename)
        let afterMergeRename = try library.load(record.id)
        precondition(mergedRename.accepted && afterMergeRename.canonicalSpeaker("spk1") == "spk2" && afterMergeRename.speakerNames["spk2"] == "合并后名称")
        var merge = TalkTuckOrganizeRequest(operation: "speaker_merge", recordingID: record.id)
        merge.speakerID = "spk3"; merge.targetSpeakerID = "spk2"
        let merged = state.performAgentOrganize(merge)
        let afterMerge = try library.load(record.id)
        precondition(merged.accepted && afterMerge.canonicalSpeaker("spk3") == "spk2")
        precondition((merged.details["speakers"] as? [[String: Any]])?.count == 1)

        // Delete group leaves recording ungrouped.
        let deleted = state.performAgentOrganize(TalkTuckOrganizeRequest(operation: "group_delete", groupID: createdID))
        precondition(deleted.accepted && state.organization.group(createdID) == nil)

        // Busy guard for organize.
        state.recording = true
        let busy = state.performAgentOrganize(TalkTuckOrganizeRequest(operation: "group_create", name: "忙时组"))
        precondition(!busy.accepted && busy.details["errorCode"] as? String == "app_busy")
        state.recording = false

        // Hotwords add, duplicate add, remove, list.
        let added = state.performAgentHotwords(TalkTuckHotwordsRequest(operation: "add", words: ["术语甲", "术语乙"]))
        precondition(added.accepted && (added.details["count"] as? Int) == 2)
        let duplicateWord = state.performAgentHotwords(TalkTuckHotwordsRequest(operation: "add", words: ["术语甲"]))
        precondition(duplicateWord.accepted && (duplicateWord.details["added"] as? [String])?.isEmpty == true)
        let removedWord = state.performAgentHotwords(TalkTuckHotwordsRequest(operation: "remove", words: ["术语甲"]))
        precondition(removedWord.accepted && (removedWord.details["count"] as? Int) == 1)
        let listedWords = state.performAgentHotwords(TalkTuckHotwordsRequest(operation: "list"))
        precondition(listedWords.accepted && (listedWords.details["words"] as? [String]) == ["术语乙"])
        let missingWord = state.performAgentHotwords(TalkTuckHotwordsRequest(operation: "remove", words: ["不存在"]))
        precondition(!missingWord.accepted && missingWord.details["errorCode"] as? String == "not_found")

        // Job retry/cancel via Agent, with recording=true so retry queues without starting the real model.
        state.recording = true
        let retried = state.performAgentJob(TalkTuckJobRequest(operation: "retry", recordingID: failed.id))
        let afterRetry = try library.load(failed.id)
        precondition(retried.accepted && afterRetry.queuedTranscriptionAt != nil)
        let canceled = state.performAgentJob(TalkTuckJobRequest(operation: "cancel", recordingID: failed.id))
        let afterCancel = try library.load(failed.id)
        precondition(canceled.accepted && afterCancel.queuedTranscriptionAt == nil)
        let notCancelable = state.performAgentJob(TalkTuckJobRequest(operation: "cancel", recordingID: failed.id))
        precondition(!notCancelable.accepted && notCancelable.details["errorCode"] as? String == "not_cancelable")
        state.recording = false

        // Clip export paragraph mode and explicit mode; original audio stays unchanged.
        let originalBytes = try Data(contentsOf: try library.audioURLs(for: record)[0])
        var clipCommand = TalkTuckControlCommand(id: UUID(), action: TalkTuckControlQueue.clipAction, createdAt: Date())
        let paragraphID = record.transcriptParagraphs[0].id
        clipCommand.clipRequest = TalkTuckClipRequest(recordingID: record.id, paragraphID: paragraphID, outputPath: root.appendingPathComponent("paragraph.m4a").path)
        await state.performAgentClip(clipCommand)
        let paragraphResult = try result(clipCommand.id)
        precondition(paragraphResult["status"] as? String == "accepted", "\(paragraphResult)")
        precondition((paragraphResult["duration"] as? Double ?? 0) > 0.1 && (paragraphResult["bytes"] as? Int ?? 0) > 0)
        precondition(paragraphResult["paragraphId"] as? String == paragraphID.uuidString)
        precondition(fm.fileExists(atPath: root.appendingPathComponent("paragraph.m4a").path))
        let paragraphAsset = AVURLAsset(url: root.appendingPathComponent("paragraph.m4a"))
        let paragraphDuration = try await paragraphAsset.load(.duration).seconds
        precondition(paragraphDuration > 0.1 && paragraphDuration < 1.5)

        var explicitCommand = TalkTuckControlCommand(id: UUID(), action: TalkTuckControlQueue.clipAction, createdAt: Date())
        explicitCommand.clipRequest = TalkTuckClipRequest(recordingID: record.id, audioPart: 1, start: 1.0, end: 1.6, outputPath: root.appendingPathComponent("explicit.m4a").path)
        await state.performAgentClip(explicitCommand)
        let explicitResult = try result(explicitCommand.id)
        precondition(explicitResult["status"] as? String == "accepted", "\(explicitResult)")
        precondition(fm.fileExists(atPath: root.appendingPathComponent("explicit.m4a").path))

        var existingCommand = TalkTuckControlCommand(id: UUID(), action: TalkTuckControlQueue.clipAction, createdAt: Date())
        existingCommand.clipRequest = TalkTuckClipRequest(recordingID: record.id, audioPart: 1, start: 0.2, end: 0.8, outputPath: root.appendingPathComponent("explicit.m4a").path)
        await state.performAgentClip(existingCommand)
        let existingResult = try result(existingCommand.id)
        precondition(existingResult["status"] as? String == "rejected" && existingResult["errorCode"] as? String == "file_exists")
        let audioAfterClip = try Data(contentsOf: try library.audioURLs(for: record)[0])
        precondition(audioAfterClip == originalBytes)

        var outOfRange = TalkTuckControlCommand(id: UUID(), action: TalkTuckControlQueue.clipAction, createdAt: Date())
        outOfRange.clipRequest = TalkTuckClipRequest(recordingID: record.id, audioPart: 1, start: 1.0, end: 9.0, outputPath: root.appendingPathComponent("range.m4a").path)
        await state.performAgentClip(outOfRange)
        let rangeResult = try result(outOfRange.id)
        precondition(rangeResult["status"] as? String == "rejected" && rangeResult["errorCode"] as? String == "range_out_of_bounds")

        // Deliver rejects an unready transcript before touching any account.
        var deliverCommand = TalkTuckControlCommand(id: UUID(), action: TalkTuckControlQueue.deliverAction, createdAt: Date())
        deliverCommand.deliverRequest = TalkTuckDeliverRequest(recordingID: failed.id, target: "notion_doc")
        await state.performAgentDeliver(deliverCommand)
        let deliverResult = try result(deliverCommand.id)
        precondition(deliverResult["status"] as? String == "rejected" && deliverResult["errorCode"] as? String == "transcript_not_ready", "\(deliverResult)")

        // Read snapshot reflects agent changes and keeps transcript digest stable for organization-only edits.
        let published = try AgentReadStore(root: root.appendingPathComponent("AgentData")).read(record.id)
        precondition(published.title == "新标题")
        precondition(published.organization?.group == nil)
        precondition(published.paragraphs.count == 3 && published.paragraphs[0].speakers == ["合并后名称"])
        precondition(!published.contentDigest.isEmpty)
        print("PASS: App 侧分组/移动/改名/发言人重命名合并、热词增删查、任务重试取消、片段导出与越界/不覆盖、未定稿拒绝交付、原音保全。")
    }
}

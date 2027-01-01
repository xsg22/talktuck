import Foundation

/// App 侧处理 Agent 写操作后的统一结果；由控制队列写入 result JSON。
struct AgentOperationOutcome {
    var accepted: Bool
    var result: String
    var details: [String: Any] = [:]
}

private func agentFailure(_ code: String, _ message: String, retryable: Bool = false) -> AgentOperationOutcome {
    AgentOperationOutcome(accepted: false, result: message, details: ["errorCode": code, "message": message, "retryable": retryable])
}

private func agentSuccess(_ result: String, _ details: [String: Any] = [:]) -> AgentOperationOutcome {
    AgentOperationOutcome(accepted: true, result: result, details: details)
}

@MainActor
extension AppState {
    func ensureAgentGroup(_ specification: String) throws -> UUID {
        guard let library else { throw AgentClipExport.Failure.message("本地录音资料库不可用。") }
        let trimmed = specification.trimmingCharacters(in: .whitespacesAndNewlines)
        if let id = UUID(uuidString: trimmed) {
            guard organization.group(id) != nil else {
                throw AgentClipExport.Failure.message("找不到分组：\(trimmed)")
            }
            return id
        }
        if let existing = organization.groups.first(where: {
            $0.name.compare(trimmed, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
        }) { return existing.id }
        var next = organization
        let id = try next.setName(trimmed, id: nil, owner: cloudAccount.userId)
        try library.saveOrganization(next)
        organization = next
        return id
    }

    private func agentSpeakerList(_ record: MeetingRecord) -> [[String: Any]] {
        let ids = Array(Set(record.transcriptParagraphs.flatMap { $0.speakerIDs.map { record.canonicalSpeaker($0) } })).sorted()
        return ids.map { id in
            let name = record.speakerName(id)
            return ["id": id, "name": name, "named": AgentSpeaker.isNamed(name)]
        }
    }

    // MARK: - Organize / speakers

    func performAgentOrganize(_ raw: TalkTuckOrganizeRequest) -> AgentOperationOutcome {
        let request: TalkTuckOrganizeRequest
        do { request = try raw.validated() }
        catch { return agentFailure("invalid_request", error.localizedDescription) }
        guard !locked else { return agentFailure("app_busy", "当前任务忙碌，请稍后重试。", retryable: true) }
        guard let library else { return agentFailure("library_unavailable", "本地录音资料库不可用。") }

        switch request.operation {
        case "group_create":
            guard let name = request.name else { return agentFailure("invalid_request", "缺少分组名。") }
            if let existing = organization.groups.first(where: { $0.name.compare(name, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame }) {
                return agentSuccess("分组已存在。", ["created": false, "group": ["id": existing.id.uuidString, "name": existing.name]])
            }
            var next = organization
            do {
                let id = try next.setName(name, id: nil, owner: cloudAccount.userId)
                try library.saveOrganization(next)
                organization = next
                return agentSuccess("分组已创建。", ["created": true, "group": ["id": id.uuidString, "name": name]])
            } catch {
                return agentFailure("group_invalid", error.localizedDescription)
            }
        case "group_rename":
            guard let id = request.groupID, let name = request.name else { return agentFailure("invalid_request", "缺少分组或名称。") }
            guard let group = organization.group(id) else { return agentFailure("not_found", "找不到分组。") }
            if let duplicate = organization.groups.first(where: { $0.id != id && $0.name.compare(name, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame }) {
                return agentFailure("group_invalid", "已存在同名分组：\(duplicate.name)")
            }
            var next = organization
            do {
                _ = try next.setName(name, id: id, owner: group.userId)
                try library.saveOrganization(next)
                organization = next
                return agentSuccess("分组已重命名。", ["group": ["id": id.uuidString, "name": name]])
            } catch {
                return agentFailure("group_invalid", error.localizedDescription)
            }
        case "group_delete":
            guard let id = request.groupID else { return agentFailure("invalid_request", "缺少分组 UUID。") }
            guard organization.group(id) != nil else { return agentFailure("not_found", "找不到分组。") }
            guard removeCollection(id) else {
                return agentFailure("operation_failed", error ?? "移除分组失败。")
            }
            return agentSuccess("分组已删除，录音仍保留。", ["groupId": id.uuidString])
        case "move":
            guard let ids = request.recordingIDs else { return agentFailure("invalid_request", "缺少录音 UUID。") }
            let target = request.groupID
            if let target, let group = organization.group(target) {
                if history.contains(where: { ids.contains($0.id) && $0.userId != group.userId }) {
                    return agentFailure("group_invalid", "录音与目标分组不属于同一账号。")
                }
            } else if let target, organization.group(target) == nil {
                return agentFailure("not_found", "找不到目标分组：\(target.uuidString)")
            }
            guard ids.allSatisfy({ id in history.contains(where: { $0.id == id }) }) else {
                return agentFailure("not_found", "部分录音不存在或尚未发布。")
            }
            guard setGroup(target, recordIDs: Set(ids)) else {
                return agentFailure("operation_failed", error ?? "移动录音失败。")
            }
            var details: [String: Any] = ["recordingIds": ids.map { $0.uuidString }]
            if let target { details["groupId"] = target.uuidString } else { details["ungrouped"] = true }
            return agentSuccess("录音分组已更新。", details)
        case "rename":
            guard let id = request.recordingID, let title = request.title else { return agentFailure("invalid_request", "缺少录音或标题。") }
            guard var record = history.first(where: { $0.id == id }) else { return agentFailure("not_found", "找不到录音。") }
            guard saveEdits() else { return agentFailure("operation_failed", error ?? "保存当前编辑失败。") }
            record = history.first(where: { $0.id == id }) ?? record
            record.title = title
            do {
                try update(record)
                if selection == id { self.title = title }
                return agentSuccess("录音标题已更新。", ["recordingId": id.uuidString, "title": title])
            } catch {
                return agentFailure("operation_failed", error.localizedDescription)
            }
        case "speaker_rename":
            guard let id = request.recordingID, let speaker = request.speakerID, let name = request.name else {
                return agentFailure("invalid_request", "缺少录音、发言人 ID 或姓名。")
            }
            guard var record = history.first(where: { $0.id == id }) else { return agentFailure("not_found", "找不到录音。") }
            let source = record.canonicalSpeaker(speaker)
            let known = Set(record.transcriptParagraphs.flatMap { $0.speakerIDs.map { record.canonicalSpeaker($0) } })
                .union(record.speakerNames.keys.map { record.canonicalSpeaker($0) })
            guard known.contains(source) else { return agentFailure("speaker_not_found", "找不到发言人：\(speaker)") }
            guard saveEdits() else { return agentFailure("operation_failed", error ?? "保存当前编辑失败。") }
            record = history.first(where: { $0.id == id }) ?? record
            let trimmed = String(name.prefix(60))
            if let mergeInto = request.targetSpeakerID {
                let target = record.canonicalSpeaker(mergeInto)
                guard target != source, record.speakerNames[target] != nil else {
                    return agentFailure("invalid_request", "合并目标不存在或与源发言人相同。")
                }
                record.speakerAliases[source] = target
                record.speakerNames[target] = trimmed
                record.customSpeakerNameIDs.insert(target)
            } else {
                record.speakerNames[source] = trimmed
                record.customSpeakerNameIDs.insert(source)
            }
            do {
                try update(record)
                return agentSuccess("发言人已更新。", ["recordingId": id.uuidString, "speakers": agentSpeakerList(record)])
            } catch {
                return agentFailure("operation_failed", error.localizedDescription)
            }
        case "speaker_merge":
            guard let id = request.recordingID, let speaker = request.speakerID, let targetID = request.targetSpeakerID else {
                return agentFailure("invalid_request", "缺少录音、源发言人或目标发言人。")
            }
            guard var record = history.first(where: { $0.id == id }) else { return agentFailure("not_found", "找不到录音。") }
            let source = record.canonicalSpeaker(speaker), target = record.canonicalSpeaker(targetID)
            let known = Set(record.transcriptParagraphs.flatMap { $0.speakerIDs.map { record.canonicalSpeaker($0) } })
                .union(record.speakerNames.keys.map { record.canonicalSpeaker($0) })
            guard known.contains(source), known.contains(target) else {
                return agentFailure("speaker_not_found", "找不到源发言人或目标发言人。")
            }
            guard source != target, record.speakerNames[target] != nil else {
                return agentFailure("invalid_request", "不能把发言人合并到自己或未知发言人。")
            }
            guard saveEdits() else { return agentFailure("operation_failed", error ?? "保存当前编辑失败。") }
            record = history.first(where: { $0.id == id }) ?? record
            record.speakerAliases[source] = target
            do {
                try update(record)
                return agentSuccess("发言人已合并。", ["recordingId": id.uuidString, "speakers": agentSpeakerList(record)])
            } catch {
                return agentFailure("operation_failed", error.localizedDescription)
            }
        default:
            return agentFailure("invalid_request", "不支持的整理操作。")
        }
    }

    // MARK: - Hotwords

    func performAgentHotwords(_ raw: TalkTuckHotwordsRequest) -> AgentOperationOutcome {
        let request: TalkTuckHotwordsRequest
        do { request = try raw.validated() }
        catch { return agentFailure("invalid_request", error.localizedDescription) }
        switch request.operation {
        case "list":
            return agentSuccess("已读取个人热词。", ["words": hotwords.words, "count": hotwords.words.count])
        case "add":
            guard let words = request.words else { return agentFailure("invalid_request", "缺少热词。") }
            let before = hotwords.words
            let existing = Set(before.map { $0.lowercased() })
            let fresh = words.filter { !existing.contains($0.lowercased()) }
            if fresh.isEmpty {
                return agentSuccess("热词已存在，无需重复添加。", ["words": before, "added": [], "count": before.count])
            }
            guard hotwords.addWords(fresh) else {
                let message = hotwords.status.isEmpty ? "热词未新增。" : hotwords.status
                return agentFailure("hotwords_rejected", message)
            }
            return agentSuccess("热词已新增。", ["words": hotwords.words, "added": Array(hotwords.words.dropFirst(before.count)), "count": hotwords.words.count])
        case "remove":
            guard let word = request.words?.first else { return agentFailure("invalid_request", "缺少要删除的热词。") }
            guard hotwords.words.contains(word) else {
                return agentFailure("not_found", "个人热词中没有：\(word)")
            }
            let before = hotwords.words.count
            hotwords.remove(word)
            guard hotwords.words.count < before else {
                return agentFailure("operation_failed", hotwords.status.isEmpty ? "删除热词失败。" : hotwords.status)
            }
            return agentSuccess("热词已删除。", ["words": hotwords.words, "removed": word, "count": hotwords.words.count])
        default:
            return agentFailure("invalid_request", "不支持的热词操作。")
        }
    }

    // MARK: - Jobs

    func performAgentJob(_ raw: TalkTuckJobRequest) -> AgentOperationOutcome {
        let request: TalkTuckJobRequest
        do { request = try raw.validated() }
        catch { return agentFailure("invalid_request", error.localizedDescription) }
        guard let record = history.first(where: { $0.id == request.recordingID }) else {
            return agentFailure("not_found", "找不到录音或任务。")
        }
        switch request.operation {
        case "cancel":
            guard record.queuedTranscriptionAt != nil, record.status != .transcribing, record.status != .recording else {
                return agentFailure("not_cancelable", "只有尚未开始转写的排队任务可以取消；正在进行的任务暂不支持中止。")
            }
            var next = record
            next.queuedTranscriptionAt = nil
            if next.status == .recorded { next.status = .recorded }
            do {
                try update(next)
                return agentSuccess("已取消排队任务。", ["recordingId": record.id.uuidString, "stage": "not_requested"])
            } catch {
                return agentFailure("operation_failed", error.localizedDescription)
            }
        case "retry":
            guard !record.audioFiles.isEmpty else { return agentFailure("no_audio", "这条录音没有可重试的音频。") }
            guard record.queuedTranscriptionAt == nil else {
                return agentFailure("already_queued", "任务已在排队或处理中。")
            }
            guard record.status == .failed || record.status == .interrupted || (record.status == .recorded && record.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) else {
                return agentFailure("not_retryable", "只有失败、中断或尚未开始转写的录音可以重试。")
            }
            var next = record
            next.status = .recorded
            next.queuedTranscriptionAt = Date()
            next.recoveryMessage = nil
            do {
                try update(next)
                startNextQueuedTranscription()
                return agentSuccess("已重新排队，等待转录。", ["recordingId": record.id.uuidString, "stage": "queued"])
            } catch {
                return agentFailure("operation_failed", error.localizedDescription)
            }
        default:
            return agentFailure("invalid_request", "不支持的任务操作。")
        }
    }

    // MARK: - Clip

    func performAgentClip(_ command: TalkTuckControlCommand) async {
        let root = agentDataURL
        guard let raw = command.clipRequest else {
            TalkTuckControlQueue.complete(id: command.id, root: root, result: "片段导出请求缺少参数。", accepted: false, details: ["errorCode": "invalid_request"])
            return
        }
        let request: TalkTuckClipRequest
        do { request = try raw.validated() }
        catch {
            TalkTuckControlQueue.complete(id: command.id, root: root, result: error.localizedDescription, accepted: false, details: ["errorCode": "invalid_request", "message": error.localizedDescription])
            return
        }
        guard let library else {
            TalkTuckControlQueue.complete(id: command.id, root: root, result: "本地录音资料库不可用。", accepted: false, details: ["errorCode": "library_unavailable"])
            return
        }
        let record: MeetingRecord
        let audioURLs: [URL]
        do {
            record = try library.load(request.recordingID)
            audioURLs = try library.audioURLs(for: record)
        } catch {
            TalkTuckControlQueue.complete(id: command.id, root: root, result: "找不到录音或音频不可用。", accepted: false, details: ["errorCode": "not_found", "message": error.localizedDescription])
            return
        }
        if FileManager.default.fileExists(atPath: request.outputPath) {
            TalkTuckControlQueue.complete(id: command.id, root: root, result: "输出文件已存在，不会覆盖。", accepted: false, details: ["errorCode": "file_exists", "message": "输出文件已存在：\(request.outputPath)"])
            return
        }
        let part: Int
        let start: TimeInterval
        let requestedEnd: TimeInterval
        var resolvedParagraphID: UUID?
        if let paragraphID = request.paragraphID {
            guard let row = record.transcriptParagraphs.first(where: { $0.id == paragraphID }),
                  let audioFile = row.audioFile, let index = record.audioFiles.firstIndex(of: audioFile) else {
                TalkTuckControlQueue.complete(id: command.id, root: root, result: "找不到段落或段落缺少音频映射。", accepted: false, details: ["errorCode": "paragraph_not_found"])
                return
            }
            guard let range = TranscriptPlaybackRange(paragraph: row, record: record) else {
                TalkTuckControlQueue.complete(id: command.id, root: root, result: "该段落缺少可靠时间范围，无法切片。", accepted: false, details: ["errorCode": "paragraph_timing_unavailable"])
                return
            }
            part = index + 1; start = range.start; requestedEnd = range.end; resolvedParagraphID = paragraphID
        } else {
            guard let requestedPart = request.audioPart, let from = request.start, let to = request.end else {
                TalkTuckControlQueue.complete(id: command.id, root: root, result: "缺少切片范围。", accepted: false, details: ["errorCode": "invalid_request"])
                return
            }
            part = requestedPart; start = from; requestedEnd = to
        }
        guard part >= 1, part <= audioURLs.count else {
            TalkTuckControlQueue.complete(id: command.id, root: root, result: "audioPart 超出音频段数量。", accepted: false, details: ["errorCode": "range_out_of_bounds", "audioPartCount": audioURLs.count])
            return
        }
        let audioURL = audioURLs[part - 1]
        if let knownDuration = record.audioDurations[record.audioFiles[part - 1]], knownDuration > 0 {
            guard start < knownDuration else {
                TalkTuckControlQueue.complete(id: command.id, root: root, result: "起点超出该音频段时长。", accepted: false, details: ["errorCode": "range_out_of_bounds", "duration": knownDuration])
                return
            }
            if requestedEnd > knownDuration + 0.05 {
                TalkTuckControlQueue.complete(id: command.id, root: root, result: "终点超出该音频段时长。", accepted: false, details: ["errorCode": "range_out_of_bounds", "duration": knownDuration])
                return
            }
        }
        let outputURL = URL(fileURLWithPath: request.outputPath)
        do {
            let outcome = try await Task.detached(priority: .utility) {
                try await AgentClipExport.export(audioURL: audioURL, recordingID: record.id, start: start, end: requestedEnd, outputURL: outputURL)
            }.value
            var details: [String: Any] = ["recordingId": record.id.uuidString, "outputPath": outputURL.path,
                "audioPart": part, "start": start, "end": start + outcome.duration, "duration": outcome.duration, "bytes": outcome.bytes]
            if let resolvedParagraphID { details["paragraphId"] = resolvedParagraphID.uuidString }
            if let duration = record.audioDurations[record.audioFiles[part - 1]] { details["audioPartDuration"] = duration }
            TalkTuckControlQueue.complete(id: command.id, root: root, result: "音频片段已导出。", accepted: true, details: details)
        } catch {
            let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            TalkTuckControlQueue.complete(id: command.id, root: root, result: message, accepted: false, details: ["errorCode": "clip_failed", "message": message])
        }
    }

    // MARK: - Delivery

    func performAgentDeliver(_ command: TalkTuckControlCommand) async {
        let root = agentDataURL
        func reject(_ code: String, _ message: String, retryable: Bool = false) {
            TalkTuckControlQueue.complete(id: command.id, root: root, result: message, accepted: false,
                details: ["errorCode": code, "message": message, "retryable": retryable])
        }
        guard let raw = command.deliverRequest else { reject("invalid_request", "外部交付请求缺少参数。"); return }
        let request: TalkTuckDeliverRequest
        do { request = try raw.validated() }
        catch { reject("invalid_request", error.localizedDescription); return }
        guard !locked else { reject("app_busy", "当前任务忙碌，请稍后重试。", retryable: true); return }
        guard let library else { reject("library_unavailable", "本地录音资料库不可用。"); return }
        let record: MeetingRecord
        do { record = try library.load(request.recordingID) }
        catch { reject("not_found", "找不到录音。"); return }
        guard record.status == .completed, !record.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            reject("transcript_not_ready", "录音尚未完成有效转录，不能交付。", retryable: true); return
        }
        let title = record.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "TalkTuck 录音" : record.title
        let markdown = AgentDataPublisher.presentationMarkdown(record)

        do {
            let receipt: MCPSyncReceipt
            switch request.target {
            case "feishu_minutes":
                guard !syncing, !minutesExporting, !feishuAccount.busy else { reject("app_busy", "当前有其他导出任务正在进行。", retryable: true); return }
                guard feishuAccount.connected else { reject("connector_not_connected", "请先在 TalkTuck 连接器里连接飞书账号。"); return }
                guard feishuAccount.minutesReady else { reject("connector_permission_required", "尚未授权飞书妙记导出，请先在连接器里完成授权。"); return }
                guard !record.audioFiles.isEmpty, let audioURLs = try? library.audioURLs(for: record), !audioURLs.isEmpty else {
                    reject("no_audio", "这条录音没有可上传的音频。"); return
                }
                if let issue = FeishuMinutesAudio.preflightIssue(audioURLs: audioURLs, duration: record.duration) {
                    reject("preflight_failed", issue); return
                }
                minutesExporting = true
                defer { minutesExporting = false }
                let parent = FileManager.default.temporaryDirectory.appendingPathComponent("TalkTuck-minutes-agent-" + command.id.uuidString, isDirectory: true)
                defer { try? FileManager.default.removeItem(at: parent) }
                let cacheRoot = try CanonicalAudioExport.defaultCacheRoot()
                let exported = try await Task.detached(priority: .utility) {
                    try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
                    return try MeetingAudioExport.prepare(audio: audioURLs, parent: parent, recordingID: record.id, cacheRoot: cacheRoot)
                }.value
                let audioFile = try await FeishuMinutesAudio.preparedFile(in: exported)
                let token = try await feishuAccount.uploadMinutesAudio(audioFile, displayName: title)
                receipt = try await feishuAccount.submitMinutes(fileToken: token)
            case "feishu_doc":
                guard !syncing, !minutesExporting, !feishuAccount.busy else { reject("app_busy", "当前有其他导出任务正在进行。", retryable: true); return }
                guard feishuAccount.connected else { reject("connector_not_connected", "请先在 TalkTuck 连接器里连接飞书账号。"); return }
                syncing = true
                defer { syncing = false }
                receipt = try await feishuAccount.sync(title: title, text: markdown)
            case "dingtalk_doc":
                guard !syncing, !minutesExporting, !dingTalkAccount.busy else { reject("app_busy", "当前有其他导出任务正在进行。", retryable: true); return }
                guard dingTalkAccount.connected else { reject("connector_not_connected", "请先在 TalkTuck 连接器里连接钉钉账号。"); return }
                syncing = true
                defer { syncing = false }
                receipt = try await dingTalkAccount.sync(title: title, text: markdown)
            case "wecom_doc":
                guard !syncing, !minutesExporting, !weComAccount.busy else { reject("app_busy", "当前有其他导出任务正在进行。", retryable: true); return }
                guard weComAccount.connected else { reject("connector_not_connected", "请先在 TalkTuck 连接器里连接企业微信账号。"); return }
                syncing = true
                defer { syncing = false }
                receipt = try await weComAccount.sync(title: title, text: markdown)
            case "notion_doc":
                guard !syncing, !minutesExporting, !notionAccount.busy else { reject("app_busy", "当前有其他导出任务正在进行。", retryable: true); return }
                guard notionAccount.connected else { reject("connector_not_connected", "请先在 TalkTuck 连接器里连接 Notion 账号。"); return }
                syncing = true
                defer { syncing = false }
                receipt = try await notionAccount.sync(title: title, text: markdown)
            default:
                reject("invalid_request", "不支持的交付目标。"); return
            }
            var details: [String: Any] = ["recordingId": record.id.uuidString, "target": request.target, "tool": receipt.tool, "receipt": receipt.result]
            if let url = receipt.remoteURL { details["remoteURL"] = url.absoluteString }
            if let warning = receipt.warning, !warning.isEmpty { details["warning"] = warning }
            if let notification = receipt.notificationStatus, !notification.isEmpty { details["notificationStatus"] = notification }
            TalkTuckControlQueue.complete(id: command.id, root: root, result: "已交付到\(request.target)。", accepted: true, details: details)
        } catch {
            let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            reject("delivery_failed", message)
        }
    }
}

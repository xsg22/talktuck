import Foundation
import CryptoKit

/// macOS 本地库（`MeetingLibrary`）接入 iCloud 文件夹双向同步的适配器。
///
/// - 投影：把 `MeetingRecord` 转成共享 `LANSyncRecord`（单音频或已删除音频、文本段落、图片/标记、总结与信息图）；
///   平衡录音归档（`capture_*.aacarchive`）、多文件音频、录音中/转写中的记录先跳过，等状态稳定后再参与同步。
/// - 应用：新记录复用 `MacLANSyncImporter.install` 安装；已有记录按字段写回（不依赖 LAN 的 `lan-sync-base.json` 基线）。
/// - 字段级时间与删除墓碑放在 `CloudSync/` 账本目录的 `local-state.json`（`CloudSyncLocalStateStore`）。
@MainActor final class MacCloudSyncLocalStore: CloudSyncLocalStore {
    private struct Projection {
        var fingerprint: String
        var template: LANSyncRecord
        var files: [CloudSyncAssetFile]
    }

    private let library: MeetingLibrary
    private let stateStore: CloudSyncLocalStateStore
    private let digester = CloudSyncDigestCache()
    private let now: () -> Date
    private var projections: [UUID: Projection] = [:]

    init(library: MeetingLibrary, stateStore: CloudSyncLocalStateStore, now: @escaping () -> Date = Date.init) {
        self.library = library
        self.stateStore = stateStore
        self.now = now
    }

    // MARK: - CloudSyncLocalStore

    func localSnapshots() async throws -> [CloudSyncLocalSnapshot] {
        let timestamp = now()
        let before = stateStore.load()
        var state = before
        var snapshots: [CloudSyncLocalSnapshot] = []

        let records = (try? library.list()) ?? []
        let liveRecordIDs = Set(records.map(\.id))
        let groups = ((try? library.organization())?.groups ?? [])
        let liveGroupIDs = Set(groups.map(\.id))

        for record in records {
            let key = CloudSyncEnvelope.key(.recording, record.id)
            let previous = state.entities[key]
            let resurrected = state.tombstones[key] != nil
            guard let projection = try? makeProjection(record, now: timestamp) else { continue }
            guard let built = try? CloudSyncPayloadBuilder.recording(.init(
                template: projection.template, isStarred: record.isStarred, groupId: record.groupID,
                previous: previous, initialTime: record.created, now: timestamp, resurrected: resurrected)) else { continue }
            state.entities[key] = built.state
            state.tombstones.removeValue(forKey: key)
            snapshots.append(liveSnapshot(kind: .recording, id: record.id, state: built.state))
        }

        for group in groups {
            let key = CloudSyncEnvelope.key(.group, group.id)
            let previous = state.entities[key]
            let resurrected = state.tombstones[key] != nil
            guard let built = try? CloudSyncPayloadBuilder.group(.init(
                id: group.id, name: group.name, previous: previous, initialTime: timestamp,
                now: timestamp, resurrected: resurrected)) else { continue }
            state.entities[key] = built.state
            state.tombstones.removeValue(forKey: key)
            snapshots.append(liveSnapshot(kind: .group, id: group.id, state: built.state))
        }

        // 上次在状态里、本次已不在可见库里（移到废纸篓 / 彻底删除 / 分组被删）：记为本地删除。
        for key in Array(state.entities.keys) {
            guard let (kind, id) = Self.parseKey(key) else { continue }
            let alive = kind == .recording ? liveRecordIDs.contains(id) : liveGroupIDs.contains(id)
            guard !alive else { continue }
            state.entities.removeValue(forKey: key)
            if state.tombstones[key] == nil {
                state.tombstones[key] = CloudSyncTombstone(kind: kind, entityID: id, deletedAt: timestamp)
            }
        }
        for tombstone in state.tombstones.values {
            snapshots.append(tombstoneSnapshot(tombstone))
        }

        if state != before {
            stateStore.mutate { $0 = state }
            stateStore.saveIfNeeded()
        }
        return snapshots
    }

    func localBundle(kind: CloudSyncKind, id: UUID) async throws -> CloudSyncUploadBundle? {
        let timestamp = now()
        let key = CloudSyncEnvelope.key(kind, id)
        let current = stateStore.load()
        let previous = current.entities[key]
        let resurrected = current.tombstones[key] != nil

        switch kind {
        case .group:
            guard let group = ((try? library.organization())?.groups ?? []).first(where: { $0.id == id }) else { return nil }
            let built = try CloudSyncPayloadBuilder.group(.init(
                id: id, name: group.name, previous: previous, initialTime: timestamp,
                now: timestamp, resurrected: resurrected))
            let payload = CloudSyncPayload.group(built.payload)
            let envelope = try CloudSyncEnvelope.active(kind: .group, entityID: id, updatedAt: built.state.stamp.updatedAt, payload: payload)
            recordStateIfNeeded(key: key, state: built.state, resurrected: resurrected)
            return CloudSyncUploadBundle(envelope: envelope, payload: payload, files: [])
        case .recording:
            guard let record = try? library.load(id),
                  let projection = try? makeProjection(record, now: timestamp) else { return nil }
            let built = try CloudSyncPayloadBuilder.recording(.init(
                template: projection.template, isStarred: record.isStarred, groupId: record.groupID,
                previous: previous, initialTime: record.created, now: timestamp, resurrected: resurrected))
            let payload = CloudSyncPayload.recording(built.payload)
            let envelope = try CloudSyncEnvelope.active(kind: .recording, entityID: id, updatedAt: built.state.stamp.updatedAt, payload: payload)
            recordStateIfNeeded(key: key, state: built.state, resurrected: resurrected)
            return CloudSyncUploadBundle(envelope: envelope, payload: payload, files: projection.files)
        }
    }

    func missingAssetDigests(for payload: CloudSyncPayload) async -> [String] {
        guard case .recording(let value) = payload else { return [] }
        let digests = CloudSyncCodec.assetDigests(payload)
        guard !digests.isEmpty else { return [] }
        let id = value.record.id
        if let projection = projections[id] {
            let have = Set(projection.files.map(\.sha256))
            return digests.filter { !have.contains($0) }
        }
        guard let record = try? library.load(id),
              let projection = try? makeProjection(record, now: now()) else { return digests }
        let have = Set(projection.files.map(\.sha256))
        return digests.filter { !have.contains($0) }
    }

    func applyRemote(_ bundle: CloudSyncDownloadBundle) async throws {
        guard let payload = bundle.payload else { return }
        switch payload {
        case .group(let group):
            applyGroup(id: bundle.envelope.entityID, name: group.name)
        case .recording(let recording):
            try await applyRecording(recording, files: bundle.files)
        }
        adoptState(envelope: bundle.envelope, payload: payload)
        if case .recording(let value) = payload {
            projections.removeValue(forKey: value.record.id)
        }
    }

    func applyDeletion(kind: CloudSyncKind, id: UUID, deletedAt: Date) async throws {
        switch kind {
        case .recording:
            if let existing = existingRecord(id: id), Self.isBusy(existing) {
                throw CloudSyncApplyDeferred.busy
            }
            let inTrash = ((try? library.listTrashed().contains(where: { $0.id == id })) ?? false)
            if !inTrash, (try? library.load(id, includingHidden: true)) != nil {
                try library.trash(id)
            }
        case .group:
            var organization = (try? library.organization()) ?? LibraryOrganization()
            if organization.groups.contains(where: { $0.id == id }) {
                organization.groups.removeAll { $0.id == id }
                try? library.saveOrganization(organization)
            }
        }
        let key = CloudSyncEnvelope.key(kind, id)
        stateStore.mutate { state in
            state.entities.removeValue(forKey: key)
            state.tombstones.removeValue(forKey: key)
        }
        stateStore.saveIfNeeded()
        projections.removeValue(forKey: id)
    }

    // MARK: - 同步轮次收尾

    func pruneTombstones(ledgerEntries: [String: CloudSyncLedgerEntry]) {
        let before = stateStore.load()
        var state = before
        CloudSyncTombstonePruner.prune(state: &state, ledgerEntries: ledgerEntries)
        guard state != before else { return }
        stateStore.mutate { $0 = state }
        stateStore.saveIfNeeded()
    }

    // MARK: - 投影

    private func makeProjection(_ record: MeetingRecord, now: Date) throws -> Projection? {
        guard record.status != .recording, record.status != .transcribing, record.pendingAudioFiles.isEmpty else { return nil }
        let title = record.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return nil }
        let fingerprint = projectionFingerprint(for: record)
        if let cached = projections[record.id], cached.fingerprint == fingerprint { return cached }

        let audioRemoved = record.audioRemoved && record.audioFiles.isEmpty
        var audioDescriptions: [LANSyncFile] = []
        var entryPoint: [String] = []
        var files: [CloudSyncAssetFile] = []
        if !audioRemoved {
            // 稳定的本机采集归档先合并为单 m4a 再参与同步；本轮跳过，合并完成后下一轮自然纳入。
            if CaptureAudioCanonicalizer.isStableCapture(record) {
                CaptureAudioCanonicalizer.shared.note(record.id)
                return nil
            }
            // 仅单音频文件参与同步；多段、平衡录音归档或采集会话先跳过。
            guard record.audioFiles.count == 1, record.syncedAudio == nil, record.continuousSegmentFiles.isEmpty,
                  record.importedCaptureSessions.isEmpty else { return nil }
            let name = record.audioFiles[0]
            guard !name.hasPrefix("capture_"), !name.contains("/"), !name.contains("\\") else { return nil }
            let urls = try library.audioURLs(for: record)
            guard urls.count == 1 else { return nil }
            let url = urls[0]
            let suffix = url.pathExtension.lowercased()
            guard !suffix.isEmpty, suffix.count <= 12, suffix.allSatisfy({ $0.isLetter || $0.isNumber }) else { return nil }
            let info = try digester.digest(of: url)
            let file = LANSyncFile(components: ["audio." + suffix], byteCount: info.byteCount, sha256: info.sha256)
            audioDescriptions = [file]
            entryPoint = file.components
            files.append(CloudSyncAssetFile(sha256: info.sha256, byteCount: info.byteCount, fileURL: url))
        }

        var events: [LANSyncEvent] = []
        var seenEventIDs = Set<UUID>()
        for event in record.recordingEvents.sorted(by: { $0.timeMs < $1.timeMs }) {
            guard events.count < 2000, event.timeMs >= 0, event.timeMs <= Int(Int32.max), seenEventIDs.insert(event.id).inserted else { continue }
            switch event.kind {
            case .highlight:
                events.append(LANSyncEvent(id: event.id, kind: "highlight", timeMs: event.timeMs))
            case .photo:
                guard let filename = event.filename, filename == event.id.uuidString + ".jpg",
                      let url = try? library.recordingEventPhotoURL(event, meeting: record.id),
                      let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]),
                      values.isRegularFile == true, values.isSymbolicLink != true,
                      let size = values.fileSize, size > 0, size <= 16 * 1024 * 1024,
                      let info = try? digester.digest(of: url), info.byteCount == Int64(size) else { continue }
                events.append(LANSyncEvent(id: event.id, kind: "photo", timeMs: event.timeMs,
                                           photo: LANSyncFile(components: ["photo-\(event.id.uuidString.lowercased()).jpg"],
                                                              byteCount: info.byteCount, sha256: info.sha256)))
                files.append(CloudSyncAssetFile(sha256: info.sha256, byteCount: info.byteCount, fileURL: url))
            }
        }

        let paragraphs: [LANSyncParagraph]
        if !record.transcriptParagraphs.isEmpty {
            var seenParagraphs = Set<UUID>()
            var built: [LANSyncParagraph] = []
            for (index, row) in record.transcriptParagraphs.enumerated() {
                guard seenParagraphs.insert(row.id).inserted else { continue }
                var speakers: [LANSyncSpeaker] = []
                var seenSpeakers = Set<UUID>()
                for raw in row.speakerIDs {
                    let speakerID = UUID(uuidString: raw) ?? LANSyncIntegrity.stableID(record.id.uuidString + ":speaker:" + raw)
                    guard seenSpeakers.insert(speakerID).inserted, speakers.count < 16 else { continue }
                    let fallback = UUID(uuidString: raw) == nil ? raw : speakerID.uuidString
                    speakers.append(LANSyncSpeaker(id: speakerID, name: record.speakerNames[raw] ?? fallback))
                }
                var startMs: Int?
                var endMs: Int?
                if let start = row.start, let end = row.end, start.isFinite, end.isFinite, start >= 0, end >= start {
                    startMs = Int((start * 1000).rounded())
                    endMs = Int((end * 1000).rounded())
                }
                let separator = row.separator.isEmpty ? (index == 0 ? "" : "\n") : row.separator
                built.append(LANSyncParagraph(id: row.id, text: row.text, startMs: startMs, endMs: endMs,
                                              speaker: speakers.first?.name, separator: separator, speakers: speakers))
            }
            paragraphs = built
        } else if let text = record.syncContent?.text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            paragraphs = [LANSyncParagraph(id: record.id, text: text, startMs: nil, endMs: nil, speaker: nil, separator: "", speakers: [])]
        } else if !record.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            paragraphs = [LANSyncParagraph(id: record.id, text: record.text, startMs: nil, endMs: nil, speaker: nil, separator: "", speakers: [])]
        } else {
            paragraphs = []
        }

        let allowedStates: Set<String> = ["notRequested", "queued", "processing", "ready", "noSpeech", "failed", "needsModel", "interrupted"]
        let transcriptionState: String
        if !paragraphs.isEmpty {
            transcriptionState = "ready"
        } else if let reported = record.lanTranscriptionState, allowedStates.contains(reported) {
            transcriptionState = reported
        } else if record.status == .failed {
            transcriptionState = "failed"
        } else {
            transcriptionState = "notRequested"
        }
        let origin: String
        if paragraphs.isEmpty {
            origin = "notGenerated"
        } else if record.transcriptOrigin == .notGenerated {
            origin = "remote"
        } else {
            origin = record.transcriptOrigin.rawValue
        }
        let summaryInfo: LANSyncSummaryInfo? = {
            guard record.summaryModel != nil || record.summarySource != nil || record.summaryFormat != nil else { return nil }
            func clip(_ value: String?, _ limit: Int) -> String? { value.map { String($0.prefix(limit)) } }
            return LANSyncSummaryInfo(model: clip(record.summaryModel, 128), source: clip(record.summarySource, 64), format: clip(record.summaryFormat, 64))
        }()

        var value = LANSyncRecord(schemaVersion: 1, id: record.id, title: record.title, createdAt: record.created,
                                  durationMs: max(0, Int((record.duration * 1000).rounded())), language: record.language,
                                  paragraphs: paragraphs, summary: record.summary,
                                  audio: audioDescriptions, entryPoint: entryPoint)
        value.source = record.source.rawValue
        value.transcriptOrigin = origin
        value.transcriptionState = transcriptionState
        value.summaryInfo = summaryInfo
        value.visualSummary = record.visualSummary
        value.mindMap = record.mindMap
        value.audioRemoved = audioRemoved ? true : nil
        value.events = events.isEmpty ? nil : events
        try value.validate()
        let projection = Projection(fingerprint: fingerprint, template: value, files: files)
        projections[record.id] = projection
        return projection
    }

    private func projectionFingerprint(for record: MeetingRecord) -> String {
        var parts: [String] = []
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        if let data = try? encoder.encode(record) { parts.append(CloudSyncCodec.digest(data)) }
        func attribute(_ url: URL) -> String {
            guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey]),
                  values.isRegularFile == true else { return "missing" }
            return "\(url.lastPathComponent):\(values.fileSize ?? -1):\(values.contentModificationDate?.timeIntervalSince1970 ?? 0)"
        }
        for url in (try? library.audioURLs(for: record)) ?? [] { parts.append(attribute(url)) }
        for event in record.recordingEvents where event.kind == .photo {
            if let url = try? library.recordingEventPhotoURL(event, meeting: record.id) { parts.append(attribute(url)) }
        }
        return CloudSyncCodec.digest(Data(parts.joined(separator: "|").utf8))
    }

    // MARK: - 应用：分组

    private func applyGroup(id: UUID, name: String) {
        let cleaned = Self.sanitizedGroupName(name)
        guard !cleaned.isEmpty else { return }
        var organization = (try? library.organization()) ?? LibraryOrganization()
        if let index = organization.groups.firstIndex(where: { $0.id == id }) {
            if organization.groups[index].name == cleaned { return }
            organization.groups[index].name = cleaned
        } else {
            organization.groups.append(RecordingCollection(id: id, name: cleaned))
        }
        do {
            try library.saveOrganization(organization)
        } catch {
            // 名称超过 40 字或与本机已有分组重名：退到稳定后缀名，避免整轮同步失败。
            guard var fallback = try? library.organization() else { return }
            let alternate = String(cleaned.prefix(34)) + " (" + String(id.uuidString.prefix(4)) + ")"
            if let index = fallback.groups.firstIndex(where: { $0.id == id }) { fallback.groups[index].name = alternate }
            else { fallback.groups.append(RecordingCollection(id: id, name: alternate)) }
            try? library.saveOrganization(fallback)
        }
    }

    private static func sanitizedGroupName(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\r", with: " ")
        return String(trimmed.prefix(40))
    }

    // MARK: - 应用：录音

    private static func isBusy(_ record: MeetingRecord) -> Bool {
        record.status == .recording || record.status == .transcribing || !record.pendingAudioFiles.isEmpty
    }

    private func existingRecord(id: UUID) -> MeetingRecord? {
        if let active = try? library.load(id, includingHidden: true) { return active }
        return (try? library.listTrashed())?.first(where: { $0.id == id })
    }

    private func applyRecording(_ payload: CloudRecordingPayload, files: [CloudSyncAssetFile]) async throws {
        let incoming = payload.record
        try incoming.validate()
        let id = incoming.id
        let existsActive = (try? library.load(id, includingHidden: true)) != nil
        let existsTrashed = !existsActive && ((try? library.listTrashed().contains(where: { $0.id == id })) ?? false)

        if !existsActive && !existsTrashed {
            try await installNew(incoming, payload: payload, files: files)
            return
        }

        var record: MeetingRecord
        if existsTrashed {
            if let trashed = existingRecord(id: id), Self.isBusy(trashed) {
                throw CloudSyncApplyDeferred.busy
            }
            record = try library.restoreTrashed(id)
        } else {
            record = try library.load(id, includingHidden: true)
            if Self.isBusy(record) { throw CloudSyncApplyDeferred.busy }
        }

        let localTemplate = (try? makeProjection(record, now: now()))?.template
        let localFields = localTemplate.map { CloudSyncRecordingFields(record: $0, isStarred: record.isStarred, groupId: record.groupID) }
        let incomingFields = payload.fields

        if localFields == nil || localFields!.title != incomingFields.title { record.title = incomingFields.title }
        if localFields == nil || localFields!.metadata != incomingFields.metadata {
            record.created = incomingFields.metadata.createdAt
            if let origin = RecordingOrigin(rawValue: incomingFields.metadata.source) { record.source = origin }
        }
        // 先落音频，再写段落（段落里的 audioFile / localStart 依赖新的 audioFiles）。
        if localFields == nil || localFields!.audio != incomingFields.audio {
            try applyAudio(incoming, files: files, to: &record)
        }
        if localFields == nil || localFields!.transcript != incomingFields.transcript {
            applyTranscript(incoming, to: &record)
        }
        if localFields == nil || localFields!.summary != incomingFields.summary {
            record.summary = incomingFields.summary.summary
            record.summaryModel = incomingFields.summary.summaryInfo?.model
            record.summarySource = incomingFields.summary.summaryInfo?.source
            record.summaryFormat = incomingFields.summary.summaryInfo?.format
        }
        if localFields == nil || localFields!.visual != incomingFields.visual {
            record.visualSummary = incomingFields.visual.visualSummary
            record.mindMap = incomingFields.visual.mindMap
        }
        if localFields == nil || localFields!.events != incomingFields.events {
            applyEvents(incoming, files: files, to: &record)
        }
        record.isStarred = incomingFields.starred ?? false
        if localFields == nil || localFields!.groupId != incomingFields.groupId {
            record.groupID = incomingFields.groupId
        }
        let saved = try library.save(record)
        _ = saved
        projections.removeValue(forKey: id)
    }

    private func installNew(_ incoming: LANSyncRecord, payload: CloudRecordingPayload, files: [CloudSyncAssetFile]) async throws {
        var ordered: [URL] = []
        for part in incoming.transferFiles {
            guard let file = files.first(where: { $0.sha256 == part.sha256 && $0.byteCount == part.byteCount }) else {
                throw CloudSyncError.transport("missing_remote_asset")
            }
            ordered.append(file.fileURL)
        }
        let importer = MacLANSyncImporter(library: library)
        try await importer.install(incoming, files: ordered)
        var installed = try library.load(incoming.id, includingHidden: true)
        let before = installed
        if let starred = payload.isStarred { installed.isStarred = starred }
        if let groupID = payload.groupId {
            if ((try? library.organization())?.groups.contains(where: { $0.id == groupID }) ?? false) {
                installed.groupID = groupID
            }
        } else {
            installed.groupID = nil
        }
        if installed != before { _ = try library.save(installed) }
        projections.removeValue(forKey: incoming.id)
    }

    private func applyTranscript(_ incoming: LANSyncRecord, to record: inout MeetingRecord) {
        let projected = MacLANSyncImporter.project(incoming, audioFiles: record.audioFiles)
        record.text = projected.text
        record.transcriptParagraphs = projected.transcriptParagraphs
        record.speakerNames = projected.speakerNames
        record.customSpeakerNameIDs = projected.customSpeakerNameIDs
        record.transcriptOrigin = projected.transcriptOrigin
        record.lanTranscriptionState = projected.lanTranscriptionState
        record.language = incoming.language
        record.duration = Double(incoming.durationMs) / 1000
        if record.status != .recording, record.status != .transcribing {
            record.status = projected.status
        }
    }

    private func applyEvents(_ incoming: LANSyncRecord, files: [CloudSyncAssetFile], to record: inout MeetingRecord) {
        let events = incoming.events ?? []
        let target = library.directory(for: record.id)
        let photoFolder = target.appendingPathComponent("Photos", isDirectory: true)
        var result: [MeetingRecordingEvent] = []
        var installedAnyPhoto = false
        for event in events {
            switch event.kind {
            case "highlight":
                result.append(MeetingRecordingEvent(id: event.id, kind: .highlight, timeMs: event.timeMs))
            case "photo":
                guard let part = event.photo else { continue }
                let destination = photoFolder.appendingPathComponent(event.id.uuidString + ".jpg")
                if !photoMatches(destination, sha256: part.sha256, byteCount: part.byteCount) {
                    guard let source = files.first(where: { $0.sha256 == part.sha256 })?.fileURL,
                          (try? FileManager.default.createDirectory(at: photoFolder, withIntermediateDirectories: true)) != nil,
                          (try? CloudSyncLocalFile.installFile(from: source, to: destination, expectedSHA256: part.sha256, expectedByteCount: part.byteCount)) != nil else {
                        // 缺少照片字节时跳过这条照片事件，其余标记继续应用。
                        continue
                    }
                    digester.invalidate(destination)
                    installedAnyPhoto = true
                }
                result.append(MeetingRecordingEvent(id: event.id, kind: .photo, timeMs: event.timeMs, filename: event.id.uuidString + ".jpg"))
            default:
                continue
            }
        }
        if installedAnyPhoto {
            try? MacLANSyncImporter.syncFile(photoFolder)
            try? BalancedAudioIO.syncDirectory(photoFolder)
        }
        record.recordingEvents = result
    }

    private func photoMatches(_ url: URL, sha256: String, byteCount: Int64) -> Bool {
        guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
              values.isRegularFile == true, Int64(values.fileSize ?? -1) == byteCount else { return false }
        return (try? digester.digest(of: url).sha256) == sha256
    }

    private func applyAudio(_ incoming: LANSyncRecord, files: [CloudSyncAssetFile], to record: inout MeetingRecord) throws {
        if incoming.audioRemoved == true || incoming.audio.isEmpty {
            let oldURLs = (try? library.audioURLs(for: record)) ?? []
            let meeting = library.directory(for: record.id)
            let captureDirs = Self.captureDirectories(for: record, in: meeting)
            for url in oldURLs { try? FileManager.default.removeItem(at: url) }
            for dir in captureDirs { try? FileManager.default.removeItem(at: dir) }
            record.audioFiles = []
            record.audioDurations = [:]
            record.pendingAudioFiles = []
            record.importedCaptureSessions = [:]
            record.captureWarnings = []
            record.audioRemoved = true
            record.syncedAudio = nil
            record.continuousSegmentFiles = []
            return
        }
        // 单文件普通音频（含 iPhone 合并后的 Watch 录音）；多段归档不在这里替换。
        guard incoming.audio.count == 1, let part = incoming.audio.first,
              incoming.entryPoint == part.components, part.components.count == 1,
              let source = files.first(where: { $0.sha256 == part.sha256 })?.fileURL else { return }
        let name = part.components[0]
        guard name.hasPrefix("audio.") else { return }
        let suffix = URL(fileURLWithPath: name).pathExtension.lowercased()
        guard !suffix.isEmpty, suffix.count <= 12, suffix.allSatisfy({ $0.isLetter || $0.isNumber }) else { return }
        try LANSyncIntegrity.verify(source, against: part)
        let oldURLs = (try? library.audioURLs(for: record)) ?? []
        let meeting = library.directory(for: record.id)
        let captureDirs = Self.captureDirectories(for: record, in: meeting)
        var updated = record
        updated.audioFiles = []
        updated.audioDurations = [:]
        updated.pendingAudioFiles = []
        updated.audioRemoved = false
        updated.syncedAudio = nil
        updated.continuousSegmentFiles = []
        updated.importedCaptureSessions = [:]
        updated.captureWarnings = []
        let destination = try library.importAudio(source, into: &updated, recordingDuration: nil, persist: false)
        guard let managedName = updated.audioFiles.last else { return }
        updated.audioDurations[managedName] = Double(incoming.durationMs) / 1000
        updated.duration = Double(incoming.durationMs) / 1000
        record = updated
        // Only drop the legacy Watch segments after the new m4a is installed,
        // so a failed copy never leaves the meeting without playable audio.
        for url in oldURLs { try? FileManager.default.removeItem(at: url); digester.invalidate(url) }
        for dir in captureDirs { try? FileManager.default.removeItem(at: dir) }
        let captureRoot = meeting.appendingPathComponent("Capture", isDirectory: true)
        if let contents = try? FileManager.default.contentsOfDirectory(atPath: captureRoot.path), contents.isEmpty {
            try? FileManager.default.removeItem(at: captureRoot)
        }
        digester.invalidate(destination)
    }

    private static func captureDirectories(for record: MeetingRecord, in meeting: URL) -> [URL] {
        var sessions = Set(record.importedCaptureSessions.keys)
        for name in record.audioFiles where name.hasPrefix("capture_") && name.hasSuffix(".aacarchive") {
            let raw = String(name.dropFirst(8).dropLast(11))
            if let id = UUID(uuidString: raw), raw == id.uuidString { sessions.insert(raw) }
        }
        let capture = meeting.appendingPathComponent("Capture", isDirectory: true)
        return sessions.compactMap { raw in
            guard let id = UUID(uuidString: raw) else { return nil }
            return capture.appendingPathComponent(id.uuidString, isDirectory: true)
        }
    }

    // MARK: - 状态同步

    private func adoptState(envelope: CloudSyncEnvelope, payload: CloudSyncPayload) {
        guard let adopted = try? CloudSyncPayloadBuilder.adoptedState(envelope: envelope, payload: payload) else { return }
        let key = envelope.key
        stateStore.mutate { state in
            state.entities[key] = adopted
            state.tombstones.removeValue(forKey: key)
        }
        stateStore.saveIfNeeded()
    }

    private func recordStateIfNeeded(key: String, state: CloudSyncEntityState, resurrected: Bool) {
        let current = stateStore.load().entities[key]
        guard current != state || resurrected else { return }
        stateStore.mutate { storage in
            storage.entities[key] = state
            if resurrected { storage.tombstones.removeValue(forKey: key) }
        }
        stateStore.saveIfNeeded()
    }

    // MARK: - 辅助

    private func liveSnapshot(kind: CloudSyncKind, id: UUID, state: CloudSyncEntityState) -> CloudSyncLocalSnapshot {
        CloudSyncLocalSnapshot(kind: kind, entityID: id, updatedAt: state.stamp.updatedAt, deleted: false, deletedAt: nil,
                               payloadDigest: state.payloadDigest, fieldDigests: state.fieldDigests)
    }

    private func tombstoneSnapshot(_ tombstone: CloudSyncTombstone) -> CloudSyncLocalSnapshot {
        CloudSyncLocalSnapshot(kind: tombstone.kind, entityID: tombstone.entityID, updatedAt: tombstone.deletedAt,
                               deleted: true, deletedAt: tombstone.deletedAt, payloadDigest: "", fieldDigests: [:])
    }

    private static func parseKey(_ key: String) -> (CloudSyncKind, UUID)? {
        guard let colon = key.firstIndex(of: ":") else { return nil }
        guard let kind = CloudSyncKind(rawValue: String(key[..<colon])),
              let id = UUID(uuidString: String(key[key.index(after: colon)...])) else { return nil }
        return (kind, id)
    }
}
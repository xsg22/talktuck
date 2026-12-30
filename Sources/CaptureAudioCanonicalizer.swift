import Foundation
import AVFoundation

/// 把状态稳定的本机采集/平衡录音归档（`capture_*.aacarchive`）合并为单 m4a 并落库，
/// 使其能参与 iCloud/LAN 同步投影——`MacCloudSyncLocalStore.makeProjection` 只投影单文件普通音频，
/// 归档此前被永久跳过。合并复用 `CanonicalAudioExport`（16kHz 单声道 AAC，带缓存与完整性校验），
/// 保留已有转写、发言人与标记；合并文件与归档共用同一时间轴，段落起止无需改动。
///
/// 触发：App 启动清扫、录音库刷新（`reloadSyncProjection`）、以及同步投影遇到稳定归档时。
/// 安全：导出在后台线程执行；落库前重新校验状态与忙碌；保存成功后才移除归档，失败保留原件下次重试。
@MainActor final class CaptureAudioCanonicalizer {
    static let shared = CaptureAudioCanonicalizer()

    /// 由 AppState 注入：正在播放/录制的记录跳过，避免替换正在使用的音频。
    var isRecordBusy: (UUID) -> Bool = { _ in false }

    private weak var library: MeetingLibrary?
    private var pending: [UUID] = []
    private var queued: Set<UUID> = []
    private var failedAt: [UUID: Date] = [:]
    private var drainTask: Task<Void, Never>?
    private var processing = false
    /// 永久损坏的归档不必每轮同步都重试；冷却一段时间后再试。
    private let retryInterval: TimeInterval = 600

    func attach(library: MeetingLibrary) {
        self.library = library
    }

    func note(_ id: UUID) {
        guard let library, !queued.contains(id) else { return }
        if let failed = failedAt[id], Date().timeIntervalSince(failed) < retryInterval { return }
        guard let record = try? library.load(id), Self.isStableCapture(record) else { return }
        queued.insert(id); pending.append(id)
        scheduleDrain()
    }

    func noteStableCaptures(in records: [MeetingRecord]) {
        for record in records where Self.isStableCapture(record) { note(record.id) }
    }

    /// 只有状态定稿、单文件归档的记录才需要合并；录音中/转写中/多段/已删除音频不处理。
    static func isStableCapture(_ record: MeetingRecord) -> Bool {
        guard record.status == .completed, record.pendingAudioFiles.isEmpty,
              !record.audioRemoved, record.syncedAudio == nil, record.continuousSegmentFiles.isEmpty,
              record.audioFiles.count == 1,
              !record.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        return sessionID(fromCaptureName: record.audioFiles[0]) != nil
    }

    private func scheduleDrain() {
        guard drainTask == nil else { return }
        drainTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            guard let self, !Task.isCancelled else { return }
            self.drainTask = nil
            await self.drain()
        }
    }

    private func drain() async {
        guard !processing, let library else { return }
        processing = true
        defer {
            processing = false
            if !pending.isEmpty { scheduleDrain() }
        }
        while !pending.isEmpty {
            let id = pending.removeFirst()
            queued.remove(id)
            guard !isRecordBusy(id), let record = try? library.load(id), Self.isStableCapture(record) else { continue }
            do {
                try await canonicalize(record, library: library)
                failedAt.removeValue(forKey: id)
                FeedbackDiagnostics.shared.record("capture-canonicalize", "merged", fields: ["id": id.uuidString])
            } catch is CancellationError {
                // 退出等取消：不标记失败，下次启动再试。
            } catch {
                failedAt[id] = Date()
                FeedbackDiagnostics.shared.record("capture-canonicalize", "failed",
                    fields: ["id": id.uuidString, "error": String(describing: error)])
            }
        }
    }

    private func canonicalize(_ record: MeetingRecord, library: MeetingLibrary) async throws {
        let oldName = record.audioFiles[0]
        guard let session = Self.sessionID(fromCaptureName: oldName) else { return }
        let manifestURL = try library.audioURLs(for: record)[0]
        let duration = record.audioDurations[oldName] ?? record.duration
        let cacheRoot = try CanonicalAudioExport.defaultCacheRoot()
        // 合并是阻塞式编码，放到后台线程；只捕获 Sendable 值，不触碰主 actor 的 library。
        let merged = try await Task.detached(priority: .utility) {
            try CanonicalAudioExport.prepare(manifestURL: manifestURL, recordingID: session, cacheRoot: cacheRoot)
        }.value
        // 导出期间用户可能开始播放/转写/编辑该记录；落库前重新校验。
        guard !isRecordBusy(record.id), let latest = try? library.load(record.id),
              Self.isStableCapture(latest), latest.audioFiles == [oldName] else { return }
        let meeting = library.directory(for: latest.id)
        let captureDirs = Self.captureDirectories(for: latest, in: meeting)
        var updated = latest
        _ = try library.importAudio(merged, into: &updated, recordingDuration: nil, persist: false)
        guard let newName = updated.audioFiles.last, newName != oldName else { return }
        updated.audioFiles = [newName]
        updated.audioDurations = [newName: duration]
        updated.importedCaptureSessions = [:]
        updated.pendingAudioFiles = []
        for index in updated.transcriptParagraphs.indices
        where updated.transcriptParagraphs[index].audioFile == oldName {
            updated.transcriptParagraphs[index].audioFile = newName
        }
        for index in updated.originalRecognitionCandidates.indices
        where updated.originalRecognitionCandidates[index].audioFile == oldName {
            updated.originalRecognitionCandidates[index].audioFile = newName
        }
        // previousTranscript 保留旧音频名；audioFiles 变化后 canRestoreTranscript 自然失效，
        // 不会把播放指向已移除的归档。
        _ = try library.save(updated)
        // 保存成功后才移除归档；任何一步失败都保留原件，下次重试。
        for dir in captureDirs { try? FileManager.default.removeItem(at: dir) }
        let captureRoot = meeting.appendingPathComponent("Capture", isDirectory: true)
        if let contents = try? FileManager.default.contentsOfDirectory(atPath: captureRoot.path), contents.isEmpty {
            try? FileManager.default.removeItem(at: captureRoot)
        }
    }

    private static func sessionID(fromCaptureName name: String) -> UUID? {
        guard name.hasPrefix("capture_"), name.hasSuffix(".aacarchive") else { return nil }
        let raw = String(name.dropFirst(8).dropLast(11))
        guard let id = UUID(uuidString: raw), raw == id.uuidString else { return nil }
        return id
    }

    private static func captureDirectories(for record: MeetingRecord, in meeting: URL) -> [URL] {
        var sessions = Set(record.importedCaptureSessions.keys)
        for name in record.audioFiles {
            if let id = sessionID(fromCaptureName: name) { sessions.insert(id.uuidString) }
        }
        let capture = meeting.appendingPathComponent("Capture", isDirectory: true)
        return sessions.compactMap { raw in
            guard let id = UUID(uuidString: raw) else { return nil }
            return capture.appendingPathComponent(id.uuidString, isDirectory: true)
        }
    }
}
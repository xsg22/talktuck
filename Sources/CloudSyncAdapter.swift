import Foundation

// MARK: - 本地同步状态（sidecar）
//
// 两端的本地模型（iOS `Recording` / macOS `MeetingRecord`）都不持久化“上次同步到哪”的
// 字段级时间与字段摘要，也不适合为同步改动既有 Codable 结构。这里把同步辅助状态放到
// 账本目录下的 `local-state.json`：
// - `entities[key]`：上次计算出的字段级时间（stamp）、payload 摘要、各字段摘要、收藏兜底值；
// - `tombstones[key]`：本地删除后待上传的墓碑（记录删除时间与键），确认同步后清理。
//
// 该文件只留在本机，不进入 iCloud 共享文件夹。

struct CloudSyncTombstone: Codable, Equatable {
    var kind: CloudSyncKind
    var entityID: UUID
    var deletedAt: Date

    var key: String { CloudSyncEnvelope.key(kind, entityID) }
}

struct CloudSyncEntityState: Codable, Equatable {
    var stamp: CloudSyncStamp
    var payloadDigest: String
    var fieldDigests: [String: String]
    /// 最近一次写入本地状态的收藏值；iOS 的 `Recording` 没有独立收藏字段时用它承接远端收藏。
    var isStarred: Bool? = nil
}

struct CloudSyncLocalState: Codable, Equatable {
    static let currentSchemaVersion = 1
    var schemaVersion: Int = CloudSyncLocalState.currentSchemaVersion
    var entities: [String: CloudSyncEntityState] = [:]
    var tombstones: [String: CloudSyncTombstone] = [:]
}

/// `local-state.json` 的读写器；由各端适配器在本地串行使用（iOS 在 MainActor，macOS 在 MainActor）。
final class CloudSyncLocalStateStore {
    /// 同一进程内按目录共享同一份内存状态：iCloud 与 Wi‑Fi/局域网两条同步通道使用同一份
    /// `local-state.json`（字段级时间、删除墓碑），但各自维护独立的 `CloudSyncLedger`。
    private static var sharedStores: [String: CloudSyncLocalStateStore] = [:]
    @MainActor static func shared(directory: URL) -> CloudSyncLocalStateStore {
        let key = directory.standardizedFileURL.path
        if let existing = sharedStores[key] { return existing }
        let created = CloudSyncLocalStateStore(directory: directory)
        sharedStores[key] = created
        return created
    }

    private let fileURL: URL
    private let directory: URL
    private var cached: CloudSyncLocalState?
    private(set) var dirty = false

    init(directory: URL) {
        self.directory = directory
        fileURL = directory.appendingPathComponent("local-state.json")
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        CloudSyncLocalFile.excludeFromBackup(directory)
    }

    func load() -> CloudSyncLocalState {
        if let cached { return cached }
        let decoded: CloudSyncLocalState
        if let data = try? Data(contentsOf: fileURL),
           let value = try? CloudSyncCodec.decode(CloudSyncLocalState.self, from: data),
           value.schemaVersion == CloudSyncLocalState.currentSchemaVersion {
            decoded = value
        } else {
            decoded = CloudSyncLocalState()
        }
        cached = decoded
        return decoded
    }

    /// 直接改写内存状态并标脏；需要持久化时调用 `saveIfNeeded()`。
    func mutate(_ body: (inout CloudSyncLocalState) -> Void) {
        var state = load()
        body(&state)
        cached = state
        dirty = true
    }

    func saveIfNeeded() {
        guard dirty, let state = cached else { return }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let data = try CloudSyncCodec.encode(state)
            try data.write(to: fileURL, options: .atomic)
            CloudSyncLocalFile.excludeFromBackup(fileURL)
            dirty = false
        } catch {
            // 写盘失败时保留内存状态，下一轮继续尝试；本地快照仍来自内存，不会丢失用户操作。
        }
    }

    func discardFromMemory() {
        cached = nil
        dirty = false
    }
}

/// 共享文件层的小工具：排除 iCloud 备份、原子写图/文件。
enum CloudSyncLocalFile {
    static func excludeFromBackup(_ url: URL) {
        var target = url
        var isDirectory: ObjCBool = false
        if !FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) {
            target = url.deletingLastPathComponent()
        }
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var mutable = target
        try? mutable.setResourceValues(values)
    }

    /// 把 `source` 原子地复制到 `destination`，并在目标位置校验 sha256 / 字节数。
    static func installFile(from source: URL, to destination: URL, expectedSHA256: String, expectedByteCount: Int64) throws {
        let manager = FileManager.default
        let folder = destination.deletingLastPathComponent()
        try manager.createDirectory(at: folder, withIntermediateDirectories: true)
        let temp = folder.appendingPathComponent(".sync-" + UUID().uuidString + ".tmp")
        defer { if manager.fileExists(atPath: temp.path) { try? manager.removeItem(at: temp) } }
        try manager.copyItem(at: source, to: temp)
        let info = try LANSyncIntegrity.digest(temp)
        guard info.sha256 == expectedSHA256, info.byteCount == expectedByteCount else { throw LANSyncFailure.integrity }
        if manager.fileExists(atPath: destination.path) {
            _ = try manager.replaceItemAt(destination, withItemAt: temp)
        } else {
            try manager.moveItem(at: temp, to: destination)
        }
        excludeFromBackup(destination)
    }
}

// MARK: - 字段级时间推进

/// 根据上一轮本地状态与本次字段摘要推进字段级时间：
/// - 新建：所有字段时间 = 初始时间（录音取创建时间，分组取当前时间）；
/// - 更新：只有摘要变化的字段记当前时间，`updatedAt` 取较晚值；
/// - 复活（本地墓碑后又恢复）：所有字段时间 = 当前时间，使“编辑晚于删除”从而覆盖远端墓碑。
enum CloudSyncLocalAdvance {
    static func next(previous: CloudSyncEntityState?, payloadDigest: String, fieldDigests: [String: String],
                     isStarred: Bool?, initialFields: [String], initialTime: Date, now: Date,
                     resurrected: Bool) -> CloudSyncEntityState {
        // 共享编解码按毫秒（millisecondsSince1970）持久化 Date；这里先把时间对齐到毫秒，
        // 避免内存中的亚毫秒时间与从磁盘/信封读回的时间不相等，导致“本地信封 ≠ 远端信封”而被误判为需要应用/上传。
        let safeNow = aligned(now)
        let safeInitial = initialTime.timeIntervalSince1970.isFinite ? aligned(initialTime) : safeNow
        let stamp: CloudSyncStamp
        if resurrected {
            stamp = CloudSyncStamp(updatedAt: safeNow, fields: Dictionary(uniqueKeysWithValues: initialFields.map { ($0, safeNow) }))
        } else if let previous {
            var next = previous.stamp
            let knownFields = Set(fieldDigests.keys).union(CloudSyncField.recordingFields).union(CloudSyncField.groupFields)
            for (field, digest) in fieldDigests {
                if previous.fieldDigests[field] != digest {
                    next.fields[field] = safeNow
                    if safeNow > next.updatedAt { next.updatedAt = safeNow }
                }
            }
            // 从未记录过（旧版本写下的 state 缺字段项）但本次存在的字段，视作本次确定的新字段。
            for field in fieldDigests.keys where previous.fieldDigests[field] == nil {
                next.fields[field] = safeNow
                if safeNow > next.updatedAt { next.updatedAt = safeNow }
            }
            // 只有缺失/非法时间才回退到初始时间；不能用“当前轮传入的初始时间”抬高已有的 updatedAt，
            // 否则像分组这类 initialTime=now 的实体每轮快照都会把 updatedAt 顶到当前时间，导致重复上传。
            if next.updatedAt.timeIntervalSince1970 == 0 || next.updatedAt.timeIntervalSince1970.isNaN { next.updatedAt = safeInitial }
            _ = knownFields
            stamp = next
        } else {
            stamp = CloudSyncStamp.initial(at: safeInitial, fields: initialFields)
        }
        return CloudSyncEntityState(stamp: stamp, payloadDigest: payloadDigest, fieldDigests: fieldDigests, isStarred: isStarred)
    }

    /// 与 `CloudSyncCodec` 的毫秒精度保持一致。
    static func aligned(_ date: Date) -> Date {
        let milliseconds = (date.timeIntervalSince1970 * 1000).rounded()
        guard milliseconds.isFinite else { return date }
        return Date(timeIntervalSince1970: milliseconds / 1000)
    }
}

// MARK: - 摘要缓存

/// 按「路径 + 大小 + 修改时间」缓存文件 SHA-256，避免每轮同步都重算大音频。
final class CloudSyncDigestCache {
    private struct Entry { var byteCount: Int64; var modified: Date?; var sha256: String }
    private var entries: [String: Entry] = [:]

    func digest(of url: URL) throws -> (sha256: String, byteCount: Int64) {
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true, let size = values.fileSize else { throw LANSyncFailure.invalidFile }
        let key = url.standardizedFileURL.path
        if let entry = entries[key], entry.byteCount == Int64(size), entry.modified == values.contentModificationDate {
            return (entry.sha256, entry.byteCount)
        }
        let info = try LANSyncIntegrity.digest(url)
        entries[key] = Entry(byteCount: info.byteCount, modified: values.contentModificationDate, sha256: info.sha256)
        return info
    }

    func invalidate(_ url: URL) {
        entries.removeValue(forKey: url.standardizedFileURL.path)
    }

    func invalidateAll() {
        entries.removeAll()
    }
}

// MARK: - Payload 组装

/// 两端共用的「字段摘要 → 状态推进 → 带 stamp 的最终 payload」组装，保证本地快照、上传信封与账本摘要一致。
enum CloudSyncPayloadBuilder {
    struct RecordingBuild {
        var template: LANSyncRecord
        var isStarred: Bool?
        var groupId: UUID?
        var previous: CloudSyncEntityState?
        var initialTime: Date
        var now: Date
        var resurrected: Bool
    }

    static func recording(_ build: RecordingBuild) throws -> (payload: CloudRecordingPayload, state: CloudSyncEntityState) {
        let bare = CloudRecordingPayload(record: build.template, isStarred: build.isStarred, groupId: build.groupId, stamp: nil)
        let fieldDigests = try CloudSyncCodec.fieldDigests(.recording(bare))
        let probe = CloudSyncLocalAdvance.next(previous: build.previous, payloadDigest: "", fieldDigests: fieldDigests,
                                               isStarred: build.isStarred, initialFields: CloudSyncField.recordingFields,
                                               initialTime: build.initialTime, now: build.now, resurrected: build.resurrected)
        let payload = CloudRecordingPayload(record: build.template, isStarred: build.isStarred, groupId: build.groupId, stamp: probe.stamp)
        let digest = try CloudSyncCodec.payloadDigest(.recording(payload))
        var state = probe
        state.payloadDigest = digest
        state.isStarred = build.isStarred
        return (payload, state)
    }

    struct GroupBuild {
        var id: UUID
        var name: String
        var previous: CloudSyncEntityState?
        var initialTime: Date
        var now: Date
        var resurrected: Bool
    }

    static func group(_ build: GroupBuild) throws -> (payload: CloudGroupPayload, state: CloudSyncEntityState) {
        let fieldDigests = try CloudSyncCodec.fieldDigests(.group(CloudGroupPayload(name: build.name, stamp: nil)))
        let probe = CloudSyncLocalAdvance.next(previous: build.previous, payloadDigest: "", fieldDigests: fieldDigests,
                                               isStarred: nil, initialFields: CloudSyncField.groupFields,
                                               initialTime: build.initialTime, now: build.now, resurrected: build.resurrected)
        let payload = CloudGroupPayload(name: build.name, stamp: probe.stamp)
        let digest = try CloudSyncCodec.payloadDigest(.group(payload))
        var state = probe
        state.payloadDigest = digest
        return (payload, state)
    }

    /// 应用远端（或合并结果）后，把本地状态对齐到信封里的规范 payload，确保下一轮快照与账本一致、不重复上传。
    static func adoptedState(envelope: CloudSyncEnvelope, payload: CloudSyncPayload) throws -> CloudSyncEntityState {
        let payloadDigest = try CloudSyncCodec.payloadDigest(payload)
        let fieldDigests = try CloudSyncCodec.fieldDigests(payload)
        switch payload {
        case .recording(let value):
            let stamp = value.stamp ?? CloudSyncStamp(updatedAt: envelope.updatedAt, fields: [:])
            return CloudSyncEntityState(stamp: stamp, payloadDigest: payloadDigest, fieldDigests: fieldDigests, isStarred: value.isStarred)
        case .group(let value):
            let stamp = value.stamp ?? CloudSyncStamp(updatedAt: envelope.updatedAt, fields: [:])
            return CloudSyncEntityState(stamp: stamp, payloadDigest: payloadDigest, fieldDigests: fieldDigests, isStarred: nil)
        }
    }
}

/// `local-state.json` 写入后，把与账本一致的墓碑清掉：账本已确认删除且删除时间相同，就不再重复上传。
enum CloudSyncTombstonePruner {
    static func prune(state: inout CloudSyncLocalState, ledgerEntries: [String: CloudSyncLedgerEntry]) {
        for (key, tombstone) in state.tombstones {
            if let entry = ledgerEntries[key] {
                if entry.base.deleted, entry.base.deletedAt == tombstone.deletedAt {
                    state.tombstones.removeValue(forKey: key)
                }
            } else {
                // 从未同步过的删除（云端尚无记录）：无需保留墓碑。
                state.tombstones.removeValue(forKey: key)
            }
        }
    }
}
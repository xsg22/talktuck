import Foundation
import CryptoKit

// MARK: - iCloud 双向同步共享契约
//
// 云端存储布局（实际读写由 CloudKitSyncTransport 完成）：
// - 私有库自定义 zone 内，每条实体对应一条 `Entity` 记录：少量索引字段
//   （kind / entityID / updatedAt / deleted）+ `payload` CKAsset（本文件的 `CloudSyncEnvelope` JSON）。
// - 音频、照片等大文件各一条 `Attachment` 记录：记录名按 sha256 内容寻址，内容是 CKAsset。
//
// 本文件不依赖 CloudKit，iOS、macOS 与测试共用；修改后需要同步复制到两个仓库。

/// iCloud 同步的实体类型。
enum CloudSyncKind: String, Codable, CaseIterable {
    case recording
    case group
}

/// 三方合并时的字段键。已发布的键不要改名，新增字段用新键。
enum CloudSyncField {
    static let title = "title"
    static let transcript = "transcript"
    static let summary = "summary"
    static let visual = "visual"
    static let events = "events"
    static let audio = "audio"
    static let starred = "starred"
    static let group = "group"
    static let metadata = "metadata"
    static let name = "name"

    /// 新建 recording 时写进 `CloudSyncStamp.fields` 的全部字段（值都记为创建时间）。
    static let recordingFields = [title, transcript, summary, visual, events, audio, starred, group, metadata]
    /// 新建 group 时的全部字段。
    static let groupFields = [name]
}

/// 字段级修改时间；没有单独记录时间的字段用 `updatedAt` 兜底。
struct CloudSyncStamp: Codable, Equatable {
    var updatedAt: Date
    var fields: [String: Date] = [:]

    /// 新建实体时的完整字段时间表：每个合并字段的修改时间都记为创建时间，
    /// 之后只更新真正改动过的字段；旧数据缺少字段项时回退到 `updatedAt`。
    static func initial(at time: Date, fields names: [String]) -> CloudSyncStamp {
        CloudSyncStamp(updatedAt: time, fields: Dictionary(uniqueKeysWithValues: names.map { ($0, time) }))
    }

    func time(for field: String) -> Date { fields[field] ?? updatedAt }
}

// MARK: - Payload

/// recording 实体的 payload：沿用 LAN 同步的 `LANSyncRecord` 投影，附加收藏、分组与字段级时间。
struct CloudRecordingPayload: Codable, Equatable {
    var record: LANSyncRecord
    var isStarred: Bool? = nil
    var groupId: UUID? = nil
    var stamp: CloudSyncStamp? = nil

    var fields: CloudSyncRecordingFields {
        CloudSyncRecordingFields(record: record, isStarred: isStarred, groupId: groupId)
    }
}

/// 参与合并的字段切分；`CloudSyncCodec.fieldDigests` 与 `CloudSyncMerge` 共用同一份定义。
struct CloudSyncRecordingFields: Equatable {
    struct Transcript: Codable, Equatable {
        var paragraphs: [LANSyncParagraph]
        var transcriptOrigin: String
        var transcriptionState: String?
        var language: String
        var durationMs: Int
    }
    struct Summary: Codable, Equatable {
        var summary: String?
        var summaryInfo: LANSyncSummaryInfo?
    }
    struct Visual: Codable, Equatable {
        var visualSummary: VisualSummary?
        var mindMap: RecordingMindMap?
    }
    struct Audio: Codable, Equatable {
        var audio: [LANSyncFile]
        var entryPoint: [String]
        var audioRemoved: Bool?
    }
    struct Metadata: Codable, Equatable {
        var source: String
        var createdAt: Date
    }

    var title: String
    var transcript: Transcript
    var summary: Summary
    var visual: Visual
    var events: [LANSyncEvent]?
    var audio: Audio
    var starred: Bool?
    var groupId: UUID?
    var metadata: Metadata

    init(record: LANSyncRecord, isStarred: Bool?, groupId: UUID?) {
        self.init(title: record.title,
                  transcript: Transcript(paragraphs: record.paragraphs, transcriptOrigin: record.transcriptOrigin,
                                         transcriptionState: record.transcriptionState, language: record.language,
                                         durationMs: record.durationMs),
                  summary: Summary(summary: record.summary, summaryInfo: record.summaryInfo),
                  visual: Visual(visualSummary: record.visualSummary, mindMap: record.mindMap),
                  events: record.events,
                  audio: Audio(audio: record.audio, entryPoint: record.entryPoint, audioRemoved: record.audioRemoved),
                  starred: isStarred, groupId: groupId,
                  metadata: Metadata(source: record.source, createdAt: record.createdAt))
    }

    init(title: String, transcript: Transcript, summary: Summary, visual: Visual, events: [LANSyncEvent]?,
         audio: Audio, starred: Bool?, groupId: UUID?, metadata: Metadata) {
        self.title = title; self.transcript = transcript; self.summary = summary; self.visual = visual
        self.events = events; self.audio = audio; self.starred = starred; self.groupId = groupId; self.metadata = metadata
    }

    /// 用合并后的字段重建 payload：`template` 提供 id 与 schemaVersion。
    func applying(to template: LANSyncRecord, stamp: CloudSyncStamp?) -> CloudRecordingPayload {
        var record = LANSyncRecord(schemaVersion: template.schemaVersion, id: template.id, title: title,
                                   createdAt: metadata.createdAt, durationMs: transcript.durationMs,
                                   language: transcript.language, paragraphs: transcript.paragraphs,
                                   summary: summary.summary, audio: audio.audio, entryPoint: audio.entryPoint)
        record.source = metadata.source
        record.transcriptOrigin = transcript.transcriptOrigin
        record.transcriptionState = transcript.transcriptionState
        record.summaryInfo = summary.summaryInfo
        record.visualSummary = visual.visualSummary
        record.mindMap = visual.mindMap
        record.events = events
        record.audioRemoved = audio.audioRemoved
        return CloudRecordingPayload(record: record, isStarred: starred, groupId: groupId, stamp: stamp)
    }
}

/// group 实体的 payload。
struct CloudGroupPayload: Codable, Equatable {
    var name: String
    var stamp: CloudSyncStamp? = nil
}

/// 解码后的实体 payload（不直接编码，进信封前各自编码成规范化 JSON）。
enum CloudSyncPayload: Equatable {
    case recording(CloudRecordingPayload)
    case group(CloudGroupPayload)
}

// MARK: - Envelope

/// 云端一条实体的完整信封；整份 JSON 作为 `Entity` 记录的 payload 资产保存。
struct CloudSyncEnvelope: Codable, Equatable {
    static let currentSchemaVersion = 1

    var schemaVersion: Int = CloudSyncEnvelope.currentSchemaVersion
    var kind: CloudSyncKind
    var entityID: UUID
    /// 整条实体的最后修改时间（设备本地时钟）；与删除并发时用于粗粒度比较。
    var updatedAt: Date
    /// 墓碑：删除后只保留信封，不再带 payload 与附件。
    var deleted: Bool = false
    var deletedAt: Date? = nil
    /// 规范化 JSON：recording 为 `CloudRecordingPayload`，group 为 `CloudGroupPayload`；墓碑为 nil。
    var payload: Data? = nil

    static func key(_ kind: CloudSyncKind, _ id: UUID) -> String {
        kind.rawValue + ":" + id.uuidString.lowercased()
    }
    var key: String { Self.key(kind, entityID) }

    static func active(kind: CloudSyncKind, entityID: UUID, updatedAt: Date, payload: CloudSyncPayload) throws -> CloudSyncEnvelope {
        let data: Data
        switch payload {
        case .recording(let value): data = try CloudSyncCodec.encode(value)
        case .group(let value): data = try CloudSyncCodec.encode(value)
        }
        return CloudSyncEnvelope(kind: kind, entityID: entityID, updatedAt: updatedAt, deleted: false, deletedAt: nil, payload: data)
    }

    static func tombstone(kind: CloudSyncKind, entityID: UUID, deletedAt: Date) -> CloudSyncEnvelope {
        CloudSyncEnvelope(kind: kind, entityID: entityID, updatedAt: deletedAt, deleted: true, deletedAt: deletedAt, payload: nil)
    }

    func decodedPayload() throws -> CloudSyncPayload? {
        if deleted { return nil }
        guard let payload else { throw CloudSyncError.invalidEnvelope("缺少 payload") }
        switch kind {
        case .recording:
            return .recording(try CloudSyncCodec.decode(CloudRecordingPayload.self, from: payload))
        case .group:
            return .group(try CloudSyncCodec.decode(CloudGroupPayload.self, from: payload))
        }
    }

    func validate() throws {
        guard schemaVersion == Self.currentSchemaVersion else { throw CloudSyncError.invalidEnvelope("schema_version") }
        if deleted {
            guard payload == nil else { throw CloudSyncError.invalidEnvelope("deleted_with_payload") }
            guard let deletedAt, deletedAt.timeIntervalSince1970.isFinite else { throw CloudSyncError.invalidEnvelope("missing_deleted_at") }
        } else {
            guard payload != nil else { throw CloudSyncError.invalidEnvelope("missing_payload") }
            _ = try decodedPayload()
        }
    }
}

// MARK: - 上次同步基线

/// 上次同步成功时云端与本地一致的状态摘要；只保存摘要，不重复保存原文。
struct CloudSyncBase: Codable, Equatable {
    var updatedAt: Date
    var deleted: Bool
    var deletedAt: Date?
    var payloadDigest: String
    var fieldDigests: [String: String]

    init(envelope: CloudSyncEnvelope, payload: CloudSyncPayload?) throws {
        updatedAt = envelope.updatedAt
        deleted = envelope.deleted
        deletedAt = envelope.deletedAt
        if let payload {
            payloadDigest = try CloudSyncCodec.payloadDigest(payload)
            fieldDigests = try CloudSyncCodec.fieldDigests(payload)
        } else {
            payloadDigest = ""
            fieldDigests = [:]
        }
    }

    init(updatedAt: Date, deleted: Bool, deletedAt: Date?, payloadDigest: String, fieldDigests: [String: String]) {
        self.updatedAt = updatedAt; self.deleted = deleted; self.deletedAt = deletedAt
        self.payloadDigest = payloadDigest; self.fieldDigests = fieldDigests
    }
}

// MARK: - 本地/云端交换类型

/// 上传或下载时的文件引用；`sha256` 对应 payload 里 `LANSyncFile.sha256`。
struct CloudSyncAssetFile: Equatable {
    var sha256: String
    var byteCount: Int64
    var fileURL: URL
}

struct CloudSyncUploadBundle: Equatable {
    var envelope: CloudSyncEnvelope
    var payload: CloudSyncPayload
    /// 顺序与 payload 的附件摘要一致，不强制；引擎按 `sha256` 匹配。
    var files: [CloudSyncAssetFile]
}

struct CloudSyncDownloadBundle: Equatable {
    var envelope: CloudSyncEnvelope
    var payload: CloudSyncPayload?
    /// 云端本次带来的文件（可能不含本地已有的附件）；本地库按 `sha256` 取用已有文件补齐。
    var files: [CloudSyncAssetFile]
}

/// iCloud 清单还是未下载占位时，用录音目录名里的 8 位 UUID 前缀标识暂不可读的实体；
/// 只延后这一条，不让单条未落盘的清单阻塞整轮同步或覆盖本地改动。
enum CloudSyncPendingMetadata {
    static let recordingPrefix = "recording-prefix:"

    static func recordingPrefixKey(id: UUID) -> String {
        recordingPrefix + String(id.uuidString.lowercased().prefix(8))
    }

    static func recordingPrefixKey(folderName: String) -> String? {
        guard folderName.hasSuffix("]"), let open = folderName.lastIndex(of: "[") else { return nil }
        let start = folderName.index(after: open)
        let end = folderName.index(before: folderName.endIndex)
        let hex = folderName[start..<end]
        guard hex.count == 8, hex.allSatisfy(\.isHexDigit) else { return nil }
        return recordingPrefix + hex.lowercased()
    }
}

/// 本地库为每个实体提供的轻量状态：不读取大文件，只用摘要判断是否变化。
struct CloudSyncLocalSnapshot: Equatable {
    var kind: CloudSyncKind
    var entityID: UUID
    /// 本地最后一次编辑时间；墓碑取删除时间，没有编辑记录时取创建时间。
    var updatedAt: Date
    var deleted: Bool = false
    var deletedAt: Date? = nil
    /// 规范化 payload 的 SHA-256（与 `CloudSyncCodec.payloadDigest` 一致）。
    var payloadDigest: String
    /// 各合并字段的摘要（与 `CloudSyncCodec.fieldDigests` 一致）。
    var fieldDigests: [String: String]

    var key: String { CloudSyncEnvelope.key(kind, entityID) }
}

// MARK: - 错误

/// 本地适配器暂时不能应用远端内容（录音写入、转写、音频租约占用等）。
/// 引擎捕获后保留该实体的旧账本基线与拉取游标，下一轮重新拉取并重试，而不是把远端更新标记为已应用。
enum CloudSyncApplyDeferred: Error, Equatable {
    case busy
}

enum CloudSyncError: Error, Equatable {
    case notConfigured
    /// 原因：`no_account` / `restricted` / `temporarily_unavailable` / `could_not_determine` / `unknown`。
    case accountUnavailable(String)
    case quotaExceeded
    /// 云端 zone 被删除；引擎会清空账本，下一轮重新上传本地数据。
    case zoneDeleted
    case invalidEnvelope(String)
    case conflictUnresolved
    case transport(String)

    /// iCloud 占位文件尚未下载到本机；同步已安全中止，下一轮会自动重试，不应作为用户可见失败提示。
    static let downloadPendingCode = "transport:icloud_download_pending"

    var code: String {
        switch self {
        case .notConfigured: return "not_configured"
        case .accountUnavailable(let reason): return "account_" + reason
        case .quotaExceeded: return "quota_exceeded"
        case .zoneDeleted: return "zone_deleted"
        case .invalidEnvelope(let reason): return "invalid_envelope:" + reason
        case .conflictUnresolved: return "conflict_unresolved"
        case .transport(let reason): return "transport:" + reason
        }
    }

    /// 供账本与诊断记录使用的稳定错误码；不包含自由文本。
    static func code(for error: Error) -> String {
        if let error = error as? CloudSyncError { return error.code }
        if error is DecodingError { return "codec_decode" }
        if error is EncodingError { return "codec_encode" }
        let ns = error as NSError
        return ns.domain + "#" + String(ns.code)
    }
}

// MARK: - 编解码

enum CloudSyncCodec {
    static func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = .millisecondsSince1970
        return encoder
    }

    static func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .millisecondsSince1970
        return decoder
    }

    static func encode<T: Encodable>(_ value: T) throws -> Data {
        try makeEncoder().encode(value)
    }

    static func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        try makeDecoder().decode(type, from: data)
    }

    static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// 顶层可选值用盒子包一层再哈希，保证 nil 与非 nil 的摘要稳定且互不相同。
    private struct FieldBox<Value: Encodable>: Encodable { let value: Value }

    static func digest<Value: Encodable>(_ value: Value) throws -> String {
        digest(try encode(FieldBox(value: value)))
    }

    static func payloadDigest(_ payload: CloudSyncPayload) throws -> String {
        switch payload {
        case .recording(let value): return try digest(encode(value))
        case .group(let value): return try digest(encode(value))
        }
    }

    /// 各合并字段的摘要；与 `CloudSyncRecordingFields` / `CloudGroupPayload` 的切分一一对应。
    static func fieldDigests(_ payload: CloudSyncPayload) throws -> [String: String] {
        switch payload {
        case .recording(let payload):
            let fields = payload.fields
            return [
                CloudSyncField.title: try digest(fields.title),
                CloudSyncField.transcript: try digest(fields.transcript),
                CloudSyncField.summary: try digest(fields.summary),
                CloudSyncField.visual: try digest(fields.visual),
                CloudSyncField.events: try digest(fields.events),
                CloudSyncField.audio: try digest(fields.audio),
                CloudSyncField.starred: try digest(fields.starred),
                CloudSyncField.group: try digest(fields.groupId),
                CloudSyncField.metadata: try digest(fields.metadata),
            ]
        case .group(let payload):
            return [CloudSyncField.name: try digest(payload.name)]
        }
    }

    /// payload 引用的全部附件 sha256（音频 + 照片，去重保序）；非 recording 返回空数组。
    static func assetDigests(_ payload: CloudSyncPayload?) -> [String] {
        guard case .recording(let payload)? = payload else { return [] }
        var seen = Set<String>()
        var result: [String] = []
        for file in payload.record.transferFiles where seen.insert(file.sha256).inserted {
            result.append(file.sha256)
        }
        return result
    }
}
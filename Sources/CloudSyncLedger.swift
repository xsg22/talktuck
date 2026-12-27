import Foundation

/// 账本中单条实体的同步状态：上次同步的基线摘要、传输层记录版本与云端附件清单。
struct CloudSyncLedgerEntry: Codable, Equatable {
    var kind: CloudSyncKind
    var base: CloudSyncBase
    /// 传输层的不透明记录版本凭证（CloudKit 为归档的 CKRecord 系统字段），用于条件保存。
    var recordVersion: Data? = nil
    /// 该实体当前在云端对应的附件 sha256（用于增量上传与清理旧附件）。
    var attachmentDigests: [String] = []
    var syncedAt: Date
}

/// 持久化的同步账本：增量游标、每条实体的基线摘要、已上传文件摘要。
struct CloudSyncLedgerState: Codable, Equatable {
    static let currentSchemaVersion = 1

    var schemaVersion: Int = CloudSyncLedgerState.currentSchemaVersion
    /// 容器 + zone + 同步账号的作用域；作用域变化（切换账号/容器）时整本作废。
    var scope: String
    /// 传输层增量游标（CloudKit 为归档的 CKServerChangeToken）。
    var changeToken: Data? = nil
    var entries: [String: CloudSyncLedgerEntry] = [:]
    /// 已经上传到云端（或从云端拉取到）的文件 sha256，避免重复上传大文件。
    var uploadedAssetDigests: Set<String> = []
    var lastSyncAt: Date? = nil
    var lastErrorCode: String? = nil

    init(scope: String) { self.scope = scope }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try values.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? Self.currentSchemaVersion
        scope = try values.decode(String.self, forKey: .scope)
        changeToken = try values.decodeIfPresent(Data.self, forKey: .changeToken)
        entries = try values.decodeIfPresent([String: CloudSyncLedgerEntry].self, forKey: .entries) ?? [:]
        uploadedAssetDigests = Set(try values.decodeIfPresent([String].self, forKey: .uploadedAssetDigests) ?? [])
        lastSyncAt = try values.decodeIfPresent(Date.self, forKey: .lastSyncAt)
        lastErrorCode = try values.decodeIfPresent(String.self, forKey: .lastErrorCode)
    }

    func entry(kind: CloudSyncKind, id: UUID) -> CloudSyncLedgerEntry? {
        entries[CloudSyncEnvelope.key(kind, id)]
    }

    mutating func setEntry(_ entry: CloudSyncLedgerEntry?, kind: CloudSyncKind, id: UUID) {
        entries[CloudSyncEnvelope.key(kind, id)] = entry
    }

    func hasUploadedAsset(_ sha256: String) -> Bool { uploadedAssetDigests.contains(sha256) }

    mutating func markAssetUploaded(_ sha256: String) { uploadedAssetDigests.insert(sha256) }

    /// 只保留仍被账本实体引用的已上传摘要，避免集合无限增长。
    mutating func pruneUploadedAssets(keeping referenced: Set<String>) {
        uploadedAssetDigests.formIntersection(referenced)
    }

    /// 清空同步状态（保留 scope）：切换 iCloud 账号、zone 被删除或用户要求重新建立基线时调用。
    mutating func clearSyncState() {
        changeToken = nil
        entries.removeAll()
        uploadedAssetDigests.removeAll()
        lastSyncAt = nil
        lastErrorCode = nil
    }
}

/// 账本文件读写。目录由平台层指定（iOS 在录音库目录下，macOS 在存储根目录下），文件不进 iCloud 备份。
final class CloudSyncLedger {
    private let directory: URL
    private let fileURL: URL
    var state: CloudSyncLedgerState

    init(directory: URL, scope: String) {
        self.directory = directory
        self.fileURL = directory.appendingPathComponent("ledger.json")
        state = CloudSyncLedgerState(scope: scope)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            var mutableDirectory = directory
            try? mutableDirectory.setResourceValues(values)
            if let data = try? Data(contentsOf: fileURL),
               let loaded = try? CloudSyncCodec.decode(CloudSyncLedgerState.self, from: data),
               loaded.schemaVersion == CloudSyncLedgerState.currentSchemaVersion,
               loaded.scope == scope {
                state = loaded
            }
        } catch {
            // 目录暂时建不出来时保持全新状态；下一次 save 会继续尝试。
        }
    }

    func save() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let data = try CloudSyncCodec.encode(state)
        try data.write(to: fileURL, options: .atomic)
    }

    /// 清空同步状态并落盘；`scope` 非空时同时切换作用域。
    func reset(scope: String? = nil) throws {
        state = CloudSyncLedgerState(scope: scope ?? state.scope)
        try save()
    }

    func clearSyncState() throws {
        state.clearSyncState()
        try save()
    }
}
import Foundation

/// Wi‑Fi / 局域网双向同步协议（iPhone 客户端 ↔ Mac 本地 Vault 服务）。
///
/// 两台设备复用与 iCloud 相同的 `CloudSyncEngine` + `CloudSyncVaultTransport` 合并规则：
/// Mac 侧维护一个本机临时 Vault（`<Application Support>/.../LANVault`），iPhone 的
/// `CloudSyncLANTransport` 通过已有加密 `LANSyncRPC` 通道读写这个 Vault；每一轮
/// `prepare` 先把 Mac 本机改动并入 Vault，iPhone 引擎双向合并后再 `finish` 让 Mac 引擎拉回 iPhone 改动。
/// 这样 iCloud 与 Wi‑Fi 是两条对等、可同时开启的双向通道，不会互相覆盖或产生重复文件。
enum LANVaultAction: String, Codable {
    case prepare
    case fetch
    /// 大于单条通道上限的信封按 saveBegin → saveChunk* → saveCommit 分片上传。
    case saveBegin
    case saveChunk
    case saveCommit
    case statAttachments
    case readFile
    case uploadBegin
    case uploadChunk
    case finish
    /// 读取上一条命令写回的响应字节分片（服务端缓存 lastResponseData）。
    case readResponse
}

struct LANVaultFileMeta: Codable, Equatable {
    var sha256: String
    var byteCount: Int64
}

struct LANVaultFileRef: Codable, Equatable {
    var sha256: String
    var byteCount: Int64
    /// 相对 Mac Vault 根目录的路径；仅用于同一连接内按块读取文件。
    var path: String
}

struct LANVaultCommand: Codable {
    var action: LANVaultAction
    var token: Data? = nil
    var envelope: CloudSyncEnvelope? = nil
    var expectedVersion: Data? = nil
    var uploadFiles: [LANVaultFileMeta]? = nil
    var attachmentDigests: [String]? = nil
    var deleteAttachmentDigests: [String]? = nil
    var knownDigests: [String]? = nil
    var digests: [String]? = nil
    var path: String? = nil
    var offset: Int64? = nil
    var length: Int? = nil
    var sha256: String? = nil
    var byteCount: Int64? = nil
    /// 新版 `saveBegin` 的总字节数包含“保存清单 + 信封”；清单在前，信封在后，均按 `saveChunk` 分片上传。
    var manifestByteCount: Int64? = nil
    var bytes: Data? = nil
}

/// `readResponse/file` 之外命令的响应头：Mac 把完整响应缓存在服务端，再按 64KB 分片取回，
/// 避免大清单或大信封超过单条 128KB 通道消息上限。
struct LANVaultHeader: Codable {
    var length: Int
    var error: String? = nil
    /// 仅 `prepare` 返回：Mac 本地 Vault 的实例 ID。Vault 被清空/重建时 ID 变化，
    /// 客户端据此清空该通道账本并全量对账，避免旧账本误以为数据已经上传。
    var vaultID: String? = nil
}

enum LANVaultInstancePolicy {
    /// 只有服务端明确返回了实例 ID 且与本地记录不同才重置；兼容旧版 Mac 不返回 ID。
    static func shouldResetLedger(storedID: String?, vaultID: String?) -> Bool {
        guard let vaultID, !vaultID.isEmpty else { return false }
        return storedID != vaultID
    }
}

struct LANVaultFetchItem: Codable {
    var envelope: CloudSyncEnvelope
    var recordVersion: Data?
}

struct LANVaultFetchResponse: Codable {
    var items: [LANVaultFetchItem]
    var token: Data?
}

/// 保存请求的元数据清单：录音附件多达成百上千个时，单独和信封一起分片上传，避免 `saveBegin` 单条命令超过 128KB。
struct LANVaultSaveManifest: Codable {
    var uploadFiles: [LANVaultFileMeta]
    var attachmentDigests: [String]
    var deleteAttachmentDigests: [String]
    var knownDigests: [String]
}

struct LANVaultSaveReply: Codable {
    /// "saved" 或 "conflict"
    var outcome: String
    var recordVersion: Data? = nil
    var conflictEnvelope: CloudSyncEnvelope? = nil
    var conflictFiles: [LANVaultFileRef]? = nil
}

struct LANVaultFileList: Codable {
    var files: [LANVaultFileRef]
}

struct LANVaultFinishReply: Codable {
    var message: String? = nil
    var pulled: Int? = nil
    var applied: Int? = nil
    var pushed: Int? = nil
    /// Mac 端本轮因本地录音/转写占用而延后应用的实体数；iPhone 据此安排延迟重试。
    var deferred: Int? = nil
}

enum LANVaultTransport {
    /// 单块文件分片 64KB：命令与响应各经过一层 JSON base64，最坏约 116KB，仍低于 128KB 通道上限。
    static let chunkBytes = 64 * 1024
}

import Foundation

/// macOS 端 Wi‑Fi 局域网双向同步服务：
/// 在 App 存储目录维护一个只在本机存在的 `LANVault`（可读目录布局，音频优先硬链接到本机原文件），
/// 用与 iCloud 完全相同的 `CloudSyncEngine` + `CloudSyncVaultTransport` 与 Mac 本地库合并；
/// iPhone 通过加密 `LANSyncRPC` 逐块读写这个 Vault，每轮先 `prepare`（Mac 本地 → Vault），
/// 再让 iPhone 引擎双向同步，最后 `finish`（Vault → Mac 本地）。
@MainActor final class MacLANVaultService {
    private struct UploadState {
        var url: URL
        var byteCount: Int64
        var written: Int64
    }

    private struct PendingSave {
        var envelopeByteCount: Int64
        var envelopeData = Data()
        var expectedVersion: Data?
        var uploadFiles: [LANVaultFileMeta]
        var attachmentDigests: [String]
        var deleteAttachmentDigests: [String]
        var knownDigests: [String]
        var manifestByteCount: Int64?
    }

    private let library: MeetingLibrary
    private let storageRoot: URL
    private let vaultRoot: URL
    private let vaultInstanceID: String
    private let incomingRoot: URL
    private let vaultTransport: CloudSyncVaultTransport
    private let localStore: MacCloudSyncLocalStore
    private let ledger: CloudSyncLedger
    private let engine: CloudSyncEngine
    private let fileManager = FileManager.default
    private let onProjectionChange: () -> Void
    private let onFinish: () -> Void

    private var pendingResponseData: Data?
    private var uploads: [String: UploadState] = [:]
    private var pendingSave: PendingSave?

    init(library: MeetingLibrary, storageRoot: URL,
         onProjectionChange: @escaping () -> Void = {},
         onFinish: @escaping () -> Void = {}) {
        self.library = library
        self.storageRoot = storageRoot
        self.onProjectionChange = onProjectionChange
        self.onFinish = onFinish
        let rootURL = storageRoot.appendingPathComponent("LANVault", isDirectory: true)
        vaultRoot = rootURL
        let instanceID = Self.loadOrCreateVaultInstanceID(vaultRoot: rootURL)
        vaultInstanceID = instanceID
        incomingRoot = storageRoot.appendingPathComponent("LANIncoming", isDirectory: true).appendingPathComponent("Vault", isDirectory: true)
        try? fileManager.createDirectory(at: incomingRoot, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        CloudSyncLocalFile.excludeFromBackup(rootURL)
        let syncDirectory = storageRoot.appendingPathComponent("CloudSync", isDirectory: true)
        try? fileManager.createDirectory(at: syncDirectory, withIntermediateDirectories: true)
        CloudSyncLocalFile.excludeFromBackup(syncDirectory)
        let stateStore = CloudSyncLocalStateStore.shared(directory: syncDirectory)
        let ledgerDirectory = syncDirectory.appendingPathComponent("LAN", isDirectory: true)
        try? fileManager.createDirectory(at: ledgerDirectory, withIntermediateDirectories: true)
        let ledger = CloudSyncLedger(directory: ledgerDirectory, scope: "lan-vault-local:" + instanceID)
        let transport = CloudSyncVaultTransport(configuration: .init(
            root: vaultRoot, createIfMissing: true, migrateLegacyLayout: false, hardLinkFiles: true))
        let localStore = MacCloudSyncLocalStore(library: library, stateStore: stateStore)
        self.ledger = ledger
        self.vaultTransport = transport
        self.localStore = localStore
        self.engine = CloudSyncEngine(transport: transport, store: localStore, ledger: ledger)
    }

    /// `LANSyncRPC` 的 vaultHandler 入口。返回值直接作为 RPC 响应的 Data（≤64KB 分片或小响应头）。
    func handle(_ data: Data) async throws -> Data {
        let command = try JSONDecoder().decode(LANVaultCommand.self, from: data)
        switch command.action {
        case .readResponse:
            return try readPendingResponse(offset: command.offset ?? 0, length: command.length ?? LANVaultTransport.chunkBytes)
        case .readFile:
            return try readVaultFile(path: command.path ?? "", offset: command.offset ?? 0, length: command.length ?? LANVaultTransport.chunkBytes)
        case .uploadBegin:
            try beginUpload(command)
            return try emptyHeader()
        case .uploadChunk:
            try writeUploadChunk(command)
            return try emptyHeader()
        case .saveBegin:
            beginSave(command)
            return try emptyHeader()
        case .saveChunk:
            try appendSaveChunk(command)
            return try emptyHeader()
        case .saveCommit:
            return try await commitSave()
        case .prepare:
            cleanupAllUploads()
            _ = try await runLocalEngineSync()
            pendingResponseData = Data()
            return try JSONEncoder().encode(LANVaultHeader(length: 0, vaultID: vaultInstanceID))
        case .fetch:
            let result = try await vaultTransport.fetchChanges(since: command.token)
            let items = result.envelopes.map { LANVaultFetchItem(envelope: $0.envelope, recordVersion: $0.recordVersion) }
            let response = LANVaultFetchResponse(items: items, token: result.token)
            return try storeResponse(try JSONEncoder().encode(response))
        case .statAttachments:
            let files = try await vaultTransport.downloadAttachments(digests: command.digests ?? [])
            let refs = files.map { ref(for: $0) }
            return try storeResponse(try JSONEncoder().encode(LANVaultFileList(files: refs)))
        case .finish:
            let report = try await runLocalEngineSync()
            cleanupAllUploads()
            let reply = LANVaultFinishReply(message: nil, pulled: report.pulled, applied: report.applied,
                                            pushed: report.pushed, deferred: report.deferred)
            let header = try storeResponse(try JSONEncoder().encode(reply))
            onFinish()
            return header
        }
    }


    /// Vault 的实例 ID 存在隐藏元数据里：Mac 重启保持不变，Vault 被清空/重建则自动换新。
    /// Mac 端账本作用域也绑定该 ID，因此 Vault 重建后会重新从本地库投影，不会误以为已上传。
    private static func loadOrCreateVaultInstanceID(vaultRoot: URL) -> String {
        let fm = FileManager.default
        let hidden = vaultRoot.appendingPathComponent(".talktuck-sync", isDirectory: true)
        let file = hidden.appendingPathComponent("vault-instance-id")
        if let data = try? Data(contentsOf: file),
           let value = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
           !value.isEmpty {
            return value
        }
        let value = UUID().uuidString.lowercased()
        try? fm.createDirectory(at: hidden, withIntermediateDirectories: true)
        try? Data(value.utf8).write(to: file, options: .atomic)
        return value
    }

    // MARK: - 本地引擎同步（prepare / finish）

    private func runLocalEngineSync() async throws -> CloudSyncEngine.Report {
        let report = try await CloudSyncRunGate.shared.run { try await self.engine.sync() }
        onProjectionChange()
        return report
    }

    // MARK: - 响应缓存

    private func storeResponse(_ data: Data) throws -> Data {
        pendingResponseData = data
        return try JSONEncoder().encode(LANVaultHeader(length: data.count))
    }

    private func emptyHeader() throws -> Data {
        pendingResponseData = Data()
        return try JSONEncoder().encode(LANVaultHeader(length: 0))
    }

    private func readPendingResponse(offset: Int64, length: Int) throws -> Data {
        guard let data = pendingResponseData, offset >= 0, length > 0, length <= LANVaultTransport.chunkBytes,
              offset < Int64(data.count) else { throw CloudSyncError.transport("lan_response_range") }
        let start = Int(offset)
        let end = min(data.count, start + length)
        return data.subdata(in: start..<end)
    }

    // MARK: - 上传分片

    private func beginUpload(_ command: LANVaultCommand) throws {
        guard let rawSHA = command.sha256, let byteCount = command.byteCount, byteCount >= 0 else {
            throw CloudSyncError.transport("lan_upload_invalid")
        }
        let sha = rawSHA.lowercased()
        guard Self.isDigest(sha) else { throw CloudSyncError.transport("lan_upload_digest") }
        let url = incomingRoot.appendingPathComponent(sha)
        try? fileManager.removeItem(at: url)
        guard fileManager.createFile(atPath: url.path, contents: nil) else {
            throw CloudSyncError.transport("lan_upload_create")
        }
        uploads[sha] = UploadState(url: url, byteCount: byteCount, written: 0)
    }

    private func writeUploadChunk(_ command: LANVaultCommand) throws {
        guard let rawSHA = command.sha256, let offset = command.offset, let bytes = command.bytes, !bytes.isEmpty else {
            throw CloudSyncError.transport("lan_upload_chunk_invalid")
        }
        let sha = rawSHA.lowercased()
        guard var state = uploads[sha], offset == state.written, state.written + Int64(bytes.count) <= state.byteCount else {
            throw CloudSyncError.transport("lan_upload_chunk_order")
        }
        let handle = try FileHandle(forWritingTo: state.url)
        defer { try? handle.close() }
        try handle.seek(toOffset: UInt64(offset))
        try handle.write(contentsOf: bytes)
        state.written += Int64(bytes.count)
        uploads[sha] = state
    }

    private func cleanupUploads(_ digests: [String]) {
        for digest in digests {
            let sha = digest.lowercased()
            if let state = uploads.removeValue(forKey: sha) {
                try? fileManager.removeItem(at: state.url)
            }
        }
    }

    private func cleanupAllUploads() {
        for (_, state) in uploads { try? fileManager.removeItem(at: state.url) }
        uploads.removeAll()
        pendingSave = nil
    }

    // MARK: - 保存

    private func beginSave(_ command: LANVaultCommand) {
        pendingSave = PendingSave(
            envelopeByteCount: command.byteCount ?? 0,
            expectedVersion: command.expectedVersion,
            uploadFiles: command.uploadFiles ?? [],
            attachmentDigests: command.attachmentDigests ?? [],
            deleteAttachmentDigests: command.deleteAttachmentDigests ?? [],
            knownDigests: command.knownDigests ?? [],
            manifestByteCount: command.manifestByteCount)
    }

    private func appendSaveChunk(_ command: LANVaultCommand) throws {
        guard var pending = pendingSave, let offset = command.offset, let bytes = command.bytes, !bytes.isEmpty else {
            throw CloudSyncError.transport("lan_save_chunk_invalid")
        }
        guard offset == Int64(pending.envelopeData.count), pending.envelopeByteCount > 0,
              Int64(pending.envelopeData.count) + Int64(bytes.count) <= pending.envelopeByteCount else {
            throw CloudSyncError.transport("lan_save_chunk_order")
        }
        pending.envelopeData.append(bytes)
        pendingSave = pending
    }

    private func commitSave() async throws -> Data {
        guard let pending = pendingSave else { throw CloudSyncError.transport("lan_save_missing") }
        var cleanupDigests = pending.uploadFiles.map(\.sha256)
        defer {
            pendingSave = nil
            cleanupUploads(cleanupDigests)
        }
        let manifest: LANVaultSaveManifest?
        let envelopeData: Data
        if let manifestByteCount = pending.manifestByteCount {
            guard manifestByteCount >= 0, manifestByteCount <= Int64(pending.envelopeData.count) else {
                throw CloudSyncError.transport("lan_save_manifest_range")
            }
            let split = Int(manifestByteCount)
            manifest = try JSONDecoder().decode(LANVaultSaveManifest.self, from: pending.envelopeData.prefix(split))
            envelopeData = Data(pending.envelopeData.dropFirst(split))
            cleanupDigests = (manifest?.uploadFiles ?? pending.uploadFiles).map(\.sha256)
        } else {
            manifest = nil
            envelopeData = pending.envelopeData
        }
        let uploadFiles = manifest?.uploadFiles ?? pending.uploadFiles
        let attachmentDigests = manifest?.attachmentDigests ?? pending.attachmentDigests
        let deleteAttachmentDigests = manifest?.deleteAttachmentDigests ?? pending.deleteAttachmentDigests
        let knownDigests = manifest?.knownDigests ?? pending.knownDigests
        let envelope = try JSONDecoder().decode(CloudSyncEnvelope.self, from: envelopeData)
        try envelope.validate()
        var files: [CloudSyncAssetFile] = []
        for meta in uploadFiles {
            let sha = meta.sha256.lowercased()
            guard let state = uploads[sha], fileManager.fileExists(atPath: state.url.path) else {
                throw CloudSyncError.transport("lan_save_upload_missing")
            }
            let size = Int64((try? state.url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0)
            guard size == meta.byteCount else { throw CloudSyncError.transport("lan_save_upload_size") }
            files.append(CloudSyncAssetFile(sha256: sha, byteCount: meta.byteCount, fileURL: state.url))
        }
        let payload: CloudSyncPayload? = envelope.deleted ? nil : (try? envelope.decodedPayload()) ?? nil
        let request = CloudSyncSaveRequest(
            envelope: envelope,
            payload: payload,
            uploadFiles: files,
            attachmentDigests: attachmentDigests,
            deleteAttachmentDigests: deleteAttachmentDigests,
            knownDigests: Set(knownDigests.map { $0.lowercased() }),
            expectedVersion: pending.expectedVersion)
        let result = try await vaultTransport.save(request)
        let reply: LANVaultSaveReply
        switch result {
        case .saved(let recordVersion):
            reply = LANVaultSaveReply(outcome: "saved", recordVersion: recordVersion, conflictEnvelope: nil, conflictFiles: nil)
        case .conflict(let conflict):
            reply = LANVaultSaveReply(
                outcome: "conflict",
                recordVersion: conflict.recordVersion,
                conflictEnvelope: conflict.envelope,
                conflictFiles: conflict.files.map { ref(for: $0) })
        }
        return try storeResponse(try JSONEncoder().encode(reply))
    }

    // MARK: - 读取 Vault 文件

    private func ref(for file: CloudSyncAssetFile) -> LANVaultFileRef {
        let rootPath = vaultRoot.standardizedFileURL.path
        let filePath = file.fileURL.standardizedFileURL.path
        let relative: String
        if filePath.hasPrefix(rootPath + "/") {
            relative = String(filePath.dropFirst(rootPath.count + 1))
        } else {
            relative = file.fileURL.lastPathComponent
        }
        return LANVaultFileRef(sha256: file.sha256.lowercased(), byteCount: file.byteCount, path: relative)
    }

    private func readVaultFile(path: String, offset: Int64, length: Int) throws -> Data {
        guard !path.isEmpty, offset >= 0, length > 0, length <= LANVaultTransport.chunkBytes,
              !path.hasPrefix("/") else {
            throw CloudSyncError.transport("lan_file_range")
        }
        let rootPath = vaultRoot.standardizedFileURL.path
        let url = vaultRoot.appendingPathComponent(path).standardizedFileURL
        guard url.path.hasPrefix(rootPath + "/"), fileManager.fileExists(atPath: url.path) else {
            throw CloudSyncError.transport("lan_file_missing")
        }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let size = try handle.seekToEnd()
        guard offset < size else { throw CloudSyncError.transport("lan_file_offset") }
        try handle.seek(toOffset: UInt64(offset))
        let data = try handle.read(upToCount: length) ?? Data()
        guard !data.isEmpty else { throw CloudSyncError.transport("lan_file_eof") }
        return data
    }

    private static func isDigest(_ value: String) -> Bool {
        value.count == 64 && value.allSatisfy { $0.isHexDigit }
    }
}

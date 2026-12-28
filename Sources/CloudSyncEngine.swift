import Foundation

// MARK: - 传输与本地库协议

/// 云端拉取到的一条实体：信封、解码后的 payload、随信封带回的附件文件与记录版本凭证。
struct CloudSyncFetchedEnvelope: Equatable {
    var envelope: CloudSyncEnvelope
    var payload: CloudSyncPayload?
    var files: [CloudSyncAssetFile]
    /// 传输层的不透明记录版本（CloudKit 为归档的 CKRecord 系统字段）。
    var recordVersion: Data?
}

struct CloudSyncFetchResult: Equatable {
    var envelopes: [CloudSyncFetchedEnvelope]
    /// 云端被物理删除的实体键（正常流程只写墓碑，不产生此项）。
    var deletedKeys: [String] = []
    var token: Data? = nil
    /// 云端已有实体，但附件还没传齐（例如 iCloud 还在上传音频）。
    /// 这些实体本轮既不拉取也不上传，等附件到齐后再正常合并；游标不会包含它们。
    var pendingKeys: [String] = []
}

struct CloudSyncConflict: Equatable {
    var envelope: CloudSyncEnvelope
    var payload: CloudSyncPayload?
    /// 服务端引用的、本地尚没有的附件文件。
    var files: [CloudSyncAssetFile]
    var recordVersion: Data?
}

enum CloudSyncSaveResult: Equatable {
    case saved(recordVersion: Data?)
    /// 云端记录已被其他设备修改；返回服务端当前内容，由引擎合并后重试。
    case conflict(CloudSyncConflict)
}

struct CloudSyncSaveRequest: Equatable {
    var envelope: CloudSyncEnvelope
    var payload: CloudSyncPayload?
    /// 需要本次上传的文件（此前上传过的不用重复传）。
    var uploadFiles: [CloudSyncAssetFile]
    /// 保存后该实体在云端应有的全部附件 sha256。
    var attachmentDigests: [String]
    /// 需要从云端删除的旧附件 sha256。
    var deleteAttachmentDigests: [String]
    /// 本地已有的附件 sha256；冲突返回时可跳过这些附件的下载。
    var knownDigests: Set<String>
    /// 上次已知的记录版本；nil 表示期望新建记录。
    var expectedVersion: Data?
}

protocol CloudSyncTransport: AnyObject {
    /// 检查账号、zone 与订阅；未登录 iCloud、未配置或配额不足时抛 `CloudSyncError`。
    func prepare() async throws
    func fetchChanges(since token: Data?) async throws -> CloudSyncFetchResult
    /// 按 sha256 下载指定附件（本地缺失的文件，例如游标已越过其上传时间的老附件）。
    func downloadAttachments(digests: [String]) async throws -> [CloudSyncAssetFile]
    func save(_ request: CloudSyncSaveRequest) async throws -> CloudSyncSaveResult
}

/// 平台本地库适配层：iOS 包 `LibraryStore`，macOS 包 `MeetingLibrary`。
protocol CloudSyncLocalStore: AnyObject {
    /// 本地所有应参与同步的实体（含本地已删除、等待上传墓碑的实体）的轻量摘要。
    func localSnapshots() async throws -> [CloudSyncLocalSnapshot]
    /// 读取实体的完整上传内容；本地不存在或已删除返回 nil。
    func localBundle(kind: CloudSyncKind, id: UUID) async throws -> CloudSyncUploadBundle?
    /// payload 引用的附件中，本地库里取不到的文件 sha256。
    func missingAssetDigests(for payload: CloudSyncPayload) async -> [String]
    /// 把合并后的实体写入本地库（新建、更新或复活）；`files` 可能不含本地已有附件，按 sha256 取用。
    func applyRemote(_ bundle: CloudSyncDownloadBundle) async throws
    /// 应用墓碑：删除或标记本地实体。仅在合并结果确认为删除后调用。
    func applyDeletion(kind: CloudSyncKind, id: UUID, deletedAt: Date) async throws
}

// MARK: - 通道串行闸门

/// 同一台设备可能同时开启 iCloud 与 Wi‑Fi/局域网两条双向通道；它们共用本地库与
/// `local-state.json`，所以同一时间只允许一轮引擎同步改本地库，避免两个引擎交错写回。
@MainActor final class CloudSyncRunGate {
    static let shared = CloudSyncRunGate()
    private var running = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func run<T>(_ operation: () async throws -> T) async throws -> T {
        if running {
            await withCheckedContinuation { continuation in waiters.append(continuation) }
        } else {
            running = true
        }
        do {
            let value = try await operation()
            finish()
            return value
        } catch {
            finish()
            throw error
        }
    }

    private func finish() {
        if waiters.isEmpty {
            running = false
        } else {
            let next = waiters.removeFirst()
            next.resume()
        }
    }
}

// MARK: - 同步引擎

/// 与传输无关的双向同步引擎：
/// 1. 拉取云端增量，逐条与本地做三方合并；云端胜出或合并结果含云端内容时写回本地；
/// 2. 对本地变化（含墓碑）按条件保存到云端，遇到服务端已变时合并后重试；
/// 3. 增量游标、基线摘要与已上传文件摘要都记在 `CloudSyncLedger`。
actor CloudSyncEngine {
    struct Report: Equatable {
        var pulled = 0
        var applied = 0
        var pushed = 0
        var uploadedFiles = 0
        var conflicts = 0
        /// 本轮暂不能同步的实体数（本地录音/转写占用，或云端附件尚未传齐）；大于 0 时调用方应稍后重试。
        var deferred = 0
        var finishedAt = Date.distantPast
    }

    private let transport: CloudSyncTransport
    private let store: CloudSyncLocalStore
    private let ledger: CloudSyncLedger
    private let now: () -> Date
    private let maxConflictAttempts = 5
    private var running = false
    private var rerunRequested = false
    private(set) var lastReport: Report?
    private(set) var lastErrorCode: String?

    init(transport: CloudSyncTransport, store: CloudSyncLocalStore, ledger: CloudSyncLedger,
         now: @escaping () -> Date = Date.init) {
        self.transport = transport
        self.store = store
        self.ledger = ledger
        self.now = now
    }

    /// 清空账本与增量游标：切换 iCloud 账号或用户关闭再开启 iCloud 同步时调用；下一轮会全量拉取并重新建立基线。
    func resetBaseline() throws {
        ledger.state.clearSyncState()
        try ledger.save()
    }

    /// 执行一轮同步。运行中再次调用会合并为完成后的一次补跑，当次返回空报告。
    func sync() async throws -> Report {
        if running {
            rerunRequested = true
            return Report(finishedAt: now())
        }
        running = true
        defer { running = false }
        var report = Report()
        repeat {
            rerunRequested = false
            report = try await performSync()
        } while rerunRequested
        return report
    }

    private func performSync() async throws -> Report {
        var report = Report()
        do {
            try await transport.prepare()
            let snapshots = try await store.localSnapshots()
            let byKey = Dictionary(uniqueKeysWithValues: snapshots.map { ($0.key, $0) })

            // 1. 拉取云端变化并合并。
            let fetch = try await transport.fetchChanges(since: ledger.state.changeToken)
            // 云端附件未齐的实体先不应用、也不上传本地版本：否则会在冲突合并时缺文件，
            // 要么阻塞整轮，要么把本地改动覆盖成不完整远端。transport 的 token 不含这些 key，下一轮会重试。
            let pendingKeys = Set(fetch.pendingKeys)
            let orderedEnvelopes = fetch.envelopes.sorted { lhs, rhs in
                (lhs.envelope.kind == .group ? 0 : 1) < (rhs.envelope.kind == .group ? 0 : 1)
            }
            var ingestDeferred = false
            for item in orderedEnvelopes {
                if Self.isPendingMetadata(item.envelope, in: pendingKeys) { continue }
                report.pulled += 1
                if try await ingest(item, snapshot: byKey[item.envelope.key], report: &report) {
                    ingestDeferred = true
                }
            }
            for key in fetch.deletedKeys {
                // 云端记录被物理删除：只清账本、不删本地；本地若还在，下一轮 push 会重新上传（保守，不丢数据）。
                ledger.state.entries.removeValue(forKey: key)
            }
            // 有实体延后应用时不推进游标：下一轮重新拉到这条远端更新，避免只推进游标导致的静默丢弃。
            if !ingestDeferred { ledger.state.changeToken = fetch.token }
            try ledger.save()

            if !pendingKeys.isEmpty { report.deferred += pendingKeys.count }

            // 2. 上传本地变化（含墓碑）；云端附件未齐的实体等远端补齐后再合并上传。
            for snapshot in try await store.localSnapshots() {
                if pendingKeys.contains(snapshot.key) || Self.isPendingMetadata(snapshot, in: pendingKeys) { continue }
                do {
                    try await push(snapshot, report: &report)
                } catch CloudSyncApplyDeferred.busy {
                    report.deferred += 1
                }
            }

            // 3. 清理不再被任何实体引用的“已上传”摘要。
            let referenced = Set(ledger.state.entries.values.flatMap(\.attachmentDigests))
            ledger.state.pruneUploadedAssets(keeping: referenced)
            if report.deferred == 0 { ledger.state.lastSyncAt = now() }
            ledger.state.lastErrorCode = nil
            lastErrorCode = nil
            try ledger.save()
            report.finishedAt = now()
            lastReport = report
            return report
        } catch {
            let code = CloudSyncError.code(for: error)
            lastErrorCode = code
            ledger.state.lastErrorCode = code
            try? ledger.save()
            if (error as? CloudSyncError) == .zoneDeleted {
                // 云端 zone 被删除：清空账本，下一轮重新上传本地数据。
                ledger.state.clearSyncState()
                try? ledger.save()
            }
            throw error
        }
    }

    private static func isPendingMetadata(_ envelope: CloudSyncEnvelope, in pendingKeys: Set<String>) -> Bool {
        envelope.kind == .recording && pendingKeys.contains(CloudSyncPendingMetadata.recordingPrefixKey(id: envelope.entityID))
    }

    private static func isPendingMetadata(_ snapshot: CloudSyncLocalSnapshot, in pendingKeys: Set<String>) -> Bool {
        snapshot.kind == .recording && pendingKeys.contains(CloudSyncPendingMetadata.recordingPrefixKey(id: snapshot.entityID))
    }

    // MARK: 拉取合并

    /// 返回 true 表示这条远端实体因本地忙碌被延后，调用方必须保留游标与旧账本基线以便重试。
    private func ingest(_ item: CloudSyncFetchedEnvelope, snapshot: CloudSyncLocalSnapshot?, report: inout Report) async throws -> Bool {
        let remote = item.envelope
        try remote.validate()
        let remotePayload = try remote.decodedPayload()
        let key = remote.key
        let remoteBase = try CloudSyncBase(envelope: remote, payload: remotePayload)
        let remoteDigests = CloudSyncCodec.assetDigests(remotePayload)
        let entry = ledger.state.entries[key]

        // 云端已有的附件，本机后续无需重复上传。
        for sha in remoteDigests { ledger.state.markAssetUploaded(sha) }
        for file in item.files { ledger.state.markAssetUploaded(file.sha256) }

        let adopted = CloudSyncLedgerEntry(kind: remote.kind, base: remoteBase, recordVersion: item.recordVersion,
                                           attachmentDigests: remoteDigests, syncedAt: now())

        guard let snapshot else {
            // 本地没有这条实体，或者它正忙而没有出现在 localSnapshots 中。
            if remote.deleted {
                do {
                    try await store.applyDeletion(kind: remote.kind, id: remote.entityID,
                                                  deletedAt: remote.deletedAt ?? remote.updatedAt)
                } catch CloudSyncApplyDeferred.busy {
                    report.deferred += 1
                    return true
                }
                ledger.state.setEntry(nil, kind: remote.kind, id: remote.entityID)
            } else {
                let bundle = try await prepareDownload(envelope: remote, payload: remotePayload, files: item.files)
                do {
                    try await store.applyRemote(bundle)
                } catch CloudSyncApplyDeferred.busy {
                    report.deferred += 1
                    return true
                }
                report.applied += 1
                ledger.state.setEntry(adopted, kind: remote.kind, id: remote.entityID)
            }
            return false
        }

        var localEnvelope: CloudSyncEnvelope?
        var localPayload: CloudSyncPayload?
        var localFiles: [CloudSyncAssetFile] = []
        if snapshot.deleted {
            localEnvelope = CloudSyncEnvelope.tombstone(kind: snapshot.kind, entityID: snapshot.entityID,
                                                        deletedAt: snapshot.deletedAt ?? snapshot.updatedAt)
        } else if let bundle = try await store.localBundle(kind: snapshot.kind, id: snapshot.entityID) {
            localEnvelope = bundle.envelope
            localPayload = bundle.payload
            localFiles = bundle.files
        }
        // 本地在同步过程中消失：本轮跳过，下一轮按新快照处理。
        guard let localEnvelope else { return false }

        let merged = try CloudSyncMerge.merge(local: localEnvelope, localPayload: localPayload,
                                              remote: remote, remotePayload: remotePayload, base: entry?.base)
        if !merged.conflictFields.isEmpty { report.conflicts += 1 }

        if merged.envelope == remote {
            // 云端结果胜出或与本地一致：本地应用云端。
            if localEnvelope != remote {
                do {
                    if remote.deleted {
                        try await store.applyDeletion(kind: remote.kind, id: remote.entityID,
                                                      deletedAt: remote.deletedAt ?? remote.updatedAt)
                    } else {
                        let bundle = try await prepareDownload(envelope: remote, payload: remotePayload, files: item.files)
                        try await store.applyRemote(bundle)
                    }
                } catch CloudSyncApplyDeferred.busy {
                    report.deferred += 1
                    return true
                }
                report.applied += 1
            }
            ledger.state.setEntry(adopted, kind: remote.kind, id: remote.entityID)
            return false
        }

        // 合并结果保留了本地改动（或同时包含两端内容）：必要时先写回本地。
        // 账本记录的是云端现状，随后的 push 会把合并结果按条件保存到云端。
        if merged.envelope != localEnvelope {
            do {
                if merged.envelope.deleted {
                    try await store.applyDeletion(kind: remote.kind, id: remote.entityID,
                                                  deletedAt: merged.envelope.deletedAt ?? merged.envelope.updatedAt)
                } else {
                    let bundle = try await prepareDownload(envelope: merged.envelope, payload: merged.payload,
                                                           files: Self.mergeFiles(localFiles, item.files))
                    try await store.applyRemote(bundle)
                }
            } catch CloudSyncApplyDeferred.busy {
                report.deferred += 1
                return true
            }
            report.applied += 1
        }
        ledger.state.setEntry(CloudSyncLedgerEntry(kind: remote.kind, base: remoteBase, recordVersion: item.recordVersion,
                                                   attachmentDigests: remoteDigests, syncedAt: entry?.syncedAt ?? now()),
                              kind: remote.kind, id: remote.entityID)
        return false
    }

    // MARK: 上传

    private func push(_ snapshot: CloudSyncLocalSnapshot, report: inout Report) async throws {
        let entry = ledger.state.entries[snapshot.key]

        if snapshot.deleted {
            // 从未同步过的本地删除：云端不知道这条实体，无需上传墓碑。
            guard let entry else { return }
            let deletedAt = snapshot.deletedAt ?? snapshot.updatedAt
            if entry.base.deleted, entry.base.deletedAt == deletedAt { return }
            let envelope = CloudSyncEnvelope.tombstone(kind: snapshot.kind, entityID: snapshot.entityID, deletedAt: deletedAt)
            try await saveWithConflictHandling(envelope: envelope, payload: nil, files: [], report: &report)
            return
        }

        if let entry, !entry.base.deleted,
           entry.base.payloadDigest == snapshot.payloadDigest,
           entry.base.fieldDigests == snapshot.fieldDigests {
            return   // 与账本基线一致，没有需要上传的本地变化。
        }
        guard let bundle = try await store.localBundle(kind: snapshot.kind, id: snapshot.entityID) else { return }
        let fileDigests = Set(bundle.files.map(\.sha256))
        let missing = CloudSyncCodec.assetDigests(bundle.payload).filter {
            !fileDigests.contains($0) && !ledger.state.hasUploadedAsset($0)
        }
        if !missing.isEmpty { throw CloudSyncError.transport("missing_local_asset") }
        try await saveWithConflictHandling(envelope: bundle.envelope, payload: bundle.payload, files: bundle.files, report: &report)
    }

    private func saveWithConflictHandling(envelope initialEnvelope: CloudSyncEnvelope, payload initialPayload: CloudSyncPayload?,
                                          files initialFiles: [CloudSyncAssetFile], report: inout Report) async throws {
        var envelope = initialEnvelope
        var payload = initialPayload
        var files = initialPayload == nil ? [] : initialFiles

        for attempt in 1...maxConflictAttempts {
            let key = envelope.key
            let entry = ledger.state.entries[key]
            let digests = CloudSyncCodec.assetDigests(payload)
            let uploadFiles = files.filter { !ledger.state.hasUploadedAsset($0.sha256) }
            let deleteDigests = (entry?.attachmentDigests ?? []).filter { !digests.contains($0) }
            var known = Set(files.map(\.sha256))
            known.formUnion(digests)
            let request = CloudSyncSaveRequest(envelope: envelope, payload: payload, uploadFiles: uploadFiles,
                                               attachmentDigests: digests, deleteAttachmentDigests: deleteDigests,
                                               knownDigests: known, expectedVersion: entry?.recordVersion)

            switch try await transport.save(request) {
            case .saved(let version):
                let base = try CloudSyncBase(envelope: envelope, payload: payload)
                ledger.state.setEntry(CloudSyncLedgerEntry(kind: envelope.kind, base: base, recordVersion: version,
                                                           attachmentDigests: digests, syncedAt: now()),
                                      kind: envelope.kind, id: envelope.entityID)
                for file in uploadFiles { ledger.state.markAssetUploaded(file.sha256) }
                try ledger.save()
                report.pushed += 1
                report.uploadedFiles += uploadFiles.count
                return

            case .conflict(let server):
                report.conflicts += 1
                try server.envelope.validate()
                let serverPayload = try server.envelope.decodedPayload()
                for sha in CloudSyncCodec.assetDigests(serverPayload) { ledger.state.markAssetUploaded(sha) }
                for file in server.files { ledger.state.markAssetUploaded(file.sha256) }
                let serverBase = try CloudSyncBase(envelope: server.envelope, payload: serverPayload)
                let serverDigests = CloudSyncCodec.assetDigests(serverPayload)
                ledger.state.setEntry(CloudSyncLedgerEntry(kind: server.envelope.kind, base: serverBase,
                                                           recordVersion: server.recordVersion,
                                                           attachmentDigests: serverDigests, syncedAt: entry?.syncedAt ?? now()),
                                      kind: server.envelope.kind, id: server.envelope.entityID)
                try ledger.save()

                let merged = try CloudSyncMerge.merge(local: envelope, localPayload: payload,
                                                      remote: server.envelope, remotePayload: serverPayload, base: entry?.base)

                if merged.envelope == server.envelope {
                    // 云端胜出：本地应用云端结果。
                    do {
                        if server.envelope.deleted {
                            try await store.applyDeletion(kind: server.envelope.kind, id: server.envelope.entityID,
                                                          deletedAt: server.envelope.deletedAt ?? server.envelope.updatedAt)
                        } else {
                            let bundle = try await prepareDownload(envelope: server.envelope, payload: serverPayload,
                                                                   files: Self.mergeFiles(server.files, files))
                            try await store.applyRemote(bundle)
                        }
                    } catch CloudSyncApplyDeferred.busy {
                        ledger.state.setEntry(entry, kind: server.envelope.kind, id: server.envelope.entityID)
                        try? ledger.save()
                        throw CloudSyncApplyDeferred.busy
                    }
                    report.applied += 1
                    return
                }
                if merged.envelope != envelope {
                    // 合并结果与本次尝试上传的本地内容不同：先写回本地，再重试上传合并结果。
                    do {
                        if merged.envelope.deleted {
                            try await store.applyDeletion(kind: server.envelope.kind, id: server.envelope.entityID,
                                                          deletedAt: merged.envelope.deletedAt ?? merged.envelope.updatedAt)
                        } else {
                            let bundle = try await prepareDownload(envelope: merged.envelope, payload: merged.payload,
                                                                   files: Self.mergeFiles(files, server.files))
                            try await store.applyRemote(bundle)
                        }
                    } catch CloudSyncApplyDeferred.busy {
                        ledger.state.setEntry(entry, kind: server.envelope.kind, id: server.envelope.entityID)
                        try? ledger.save()
                        throw CloudSyncApplyDeferred.busy
                    }
                    report.applied += 1
                }
                files = merged.payload == nil ? [] : Self.mergeFiles(files, server.files)
                envelope = merged.envelope
                payload = merged.payload
                if attempt == maxConflictAttempts { throw CloudSyncError.conflictUnresolved }
            }
        }
    }

    /// 补全下载 bundle：payload 引用但本地库与本次已带回的文件里都没有的附件，向云端按 sha256 单独下载。
    private func prepareDownload(envelope: CloudSyncEnvelope, payload: CloudSyncPayload?,
                                 files: [CloudSyncAssetFile]) async throws -> CloudSyncDownloadBundle {
        var allFiles = Self.mergeFiles(files, [])
        if let payload {
            let have = Set(allFiles.map(\.sha256))
            let missing = await store.missingAssetDigests(for: payload).filter { !have.contains($0) }
            if !missing.isEmpty {
                allFiles = Self.mergeFiles(allFiles, try await transport.downloadAttachments(digests: missing))
            }
        }
        return CloudSyncDownloadBundle(envelope: envelope, payload: payload, files: allFiles)
    }

    private static func mergeFiles(_ lhs: [CloudSyncAssetFile], _ rhs: [CloudSyncAssetFile]) -> [CloudSyncAssetFile] {
        var seen = Set<String>()
        var result: [CloudSyncAssetFile] = []
        for file in lhs + rhs where seen.insert(file.sha256).inserted { result.append(file) }
        return result
    }
}
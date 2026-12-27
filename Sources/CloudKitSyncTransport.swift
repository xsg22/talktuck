import Foundation

#if canImport(CloudKit)
import CloudKit

/// CloudKit 私有库传输层：自定义 zone 内两种记录
/// - `Entity`：一条实体（kind / entityID / updatedAt / deleted + payload CKAsset，内容是 CloudSyncEnvelope JSON）；
/// - `Attachment`：按 sha256 内容寻址的大文件（音频、照片），内容为 CKAsset。
///
/// 只用私有库，不依赖共享库或公开库；账号未登录时 `prepare()` 抛 `.accountUnavailable`。
final class CloudKitSyncTransport: CloudSyncTransport {
    struct Configuration {
        var containerIdentifier: String
        var zoneName: String
        var subscriptionID: String
        /// 下载暂存目录（Caches 下），由平台层指定。
        var stagingDirectory: URL

        init(containerIdentifier: String, stagingDirectory: URL,
             zoneName: String = "TalkTuckLibrary", subscriptionID: String = "talktuck-cloud-sync") {
            self.containerIdentifier = containerIdentifier
            self.zoneName = zoneName
            self.subscriptionID = subscriptionID
            self.stagingDirectory = stagingDirectory
        }
    }

    static let entityRecordType = "Entity"
    static let attachmentRecordType = "Attachment"
    static let infoPlistContainerKey = "TalkTuckICloudContainer"

    /// 读出 Info.plist 里的 iCloud 容器标识；为空表示未配置 iCloud（此时不要创建 CKContainer，避免缺少 entitlement 时崩溃）。
    static func configuredContainerIdentifier(bundle: Bundle = .main) -> String? {
        guard let raw = bundle.object(forInfoDictionaryKey: infoPlistContainerKey) as? String else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains("$(") else { return nil }
        return trimmed
    }

    private let configuration: Configuration
    private let container: CKContainer
    private let database: CKDatabase
    private let zoneID: CKRecordZone.ID
    private let stagingRoot: URL
    private var prepared = false

    init(configuration: Configuration) {
        self.configuration = configuration
        self.container = CKContainer(identifier: configuration.containerIdentifier)
        self.database = container.privateCloudDatabase
        self.zoneID = CKRecordZone.ID(zoneName: configuration.zoneName, ownerName: CKCurrentUserDefaultName)
        self.stagingRoot = configuration.stagingDirectory
    }

    // MARK: 准备

    func prepare() async throws {
        try resetStagingDirectory()
        let status: CKAccountStatus
        do {
            status = try await container.accountStatus()
        } catch {
            throw mapError(error)
        }
        switch status {
        case .available: break
        case .noAccount: throw CloudSyncError.accountUnavailable("no_account")
        case .restricted: throw CloudSyncError.accountUnavailable("restricted")
        case .temporarilyUnavailable: throw CloudSyncError.accountUnavailable("temporarily_unavailable")
        case .couldNotDetermine: throw CloudSyncError.accountUnavailable("could_not_determine")
        @unknown default: throw CloudSyncError.accountUnavailable("unknown")
        }
        if prepared { return }
        do {
            do {
                _ = try await database.recordZone(for: zoneID)
            } catch let error as CKError where error.code == .zoneNotFound {
                _ = try await database.save(CKRecordZone(zoneID: zoneID))
            }
            try await ensureSubscription()
            prepared = true
        } catch {
            throw mapError(error)
        }
    }

    private func ensureSubscription() async throws {
        let subscriptions = try await database.allSubscriptions()
        if subscriptions.contains(where: { $0.subscriptionID == configuration.subscriptionID }) { return }
        let subscription = CKDatabaseSubscription(subscriptionID: configuration.subscriptionID)
        let info = CKSubscription.NotificationInfo()
        info.shouldSendContentAvailable = true
        subscription.notificationInfo = info
        _ = try await database.save(subscription)
    }

    // MARK: 拉取

    func fetchChanges(since token: Data?) async throws -> CloudSyncFetchResult {
        do {
            return try await fetchChangesOnce(since: token)
        } catch let error as CKError where error.code == .changeTokenExpired {
            // 游标过期（云端保留窗口有限）：丢弃游标做一次全量拉取。
            return try await fetchChangesOnce(since: nil)
        }
    }

    private func fetchChangesOnce(since token: Data?) async throws -> CloudSyncFetchResult {
        try ensureStagingDirectory()
        let previousToken = token.flatMap {
            try? NSKeyedUnarchiver.unarchivedObject(ofClass: CKServerChangeToken.self, from: $0)
        }
        let collector = FetchCollector(stagingRoot: stagingRoot)
        let zoneConfiguration = CKFetchRecordZoneChangesOperation.ZoneConfiguration()
        zoneConfiguration.previousServerChangeToken = previousToken
        let operation = CKFetchRecordZoneChangesOperation(recordZoneIDs: [zoneID],
                                                          configurationsByRecordZoneID: [zoneID: zoneConfiguration])
        operation.fetchAllChanges = true
        operation.qualityOfService = .utility

        operation.recordWasChangedBlock = { _, result in
            switch result {
            case .failure(let error):
                collector.note(error: error)
            case .success(let record):
                autoreleasepool {
                    collector.accept(record: record)
                }
            }
        }
        operation.recordWithIDWasDeletedBlock = { recordID, _ in
            if let key = CloudKitSyncTransport.entityKey(fromRecordName: recordID.recordName) {
                collector.recordDeleted(key: key)
            }
        }
        operation.recordZoneFetchResultBlock = { _, result in
            switch result {
            case .success(let value):
                collector.setChangeToken(value.serverChangeToken)
            case .failure(let error):
                collector.note(error: error)
            }
        }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            operation.fetchRecordZoneChangesResultBlock = { result in
                switch result {
                case .success: continuation.resume()
                case .failure(let error): continuation.resume(throwing: error)
                }
            }
            database.add(operation)
        }
        if let error = collector.firstError {
            throw mapError(error)
        }
        let tokenData = collector.changeToken.map {
            try? NSKeyedArchiver.archivedData(withRootObject: $0, requiringSecureCoding: true)
        }
        return collector.makeResult(token: tokenData ?? nil)
    }

    // MARK: 下载附件

    func downloadAttachments(digests: [String]) async throws -> [CloudSyncAssetFile] {
        try ensureStagingDirectory()
        var files: [CloudSyncAssetFile] = []
        let ids = digests.map { CKRecord.ID(recordName: Self.attachmentRecordName($0), zoneID: zoneID) }
        for chunk in ids.ckChunked(into: 200) {
            let results: [CKRecord.ID: Result<CKRecord, Error>]
            do {
                results = try await database.records(for: chunk)
            } catch {
                throw mapError(error)
            }
            for (id, value) in results {
                let sha = String(id.recordName.dropFirst(2))
                switch value {
                case .success(let record):
                    files.append(try stageAttachment(record: record, sha256: sha))
                case .failure(let error):
                    if let ck = error as? CKError, ck.code == .unknownItem {
                        throw CloudSyncError.transport("attachment_missing")
                    }
                    throw mapError(error)
                }
            }
        }
        return files
    }

    // MARK: 保存

    func save(_ request: CloudSyncSaveRequest) async throws -> CloudSyncSaveResult {
        try ensureStagingDirectory()

        // 1. 附件按内容寻址，`allKeys` 允许同一 sha 被其他设备抢先上传后覆盖为相同内容（幂等）。
        for chunk in request.uploadFiles.ckChunked(into: 200) {
            var records: [CKRecord] = []
            for file in chunk {
                let recordID = CKRecord.ID(recordName: Self.attachmentRecordName(file.sha256), zoneID: zoneID)
                let record = CKRecord(recordType: Self.attachmentRecordType, recordID: recordID)
                record["sha256"] = file.sha256
                record["byteCount"] = NSNumber(value: file.byteCount)
                record["asset"] = CKAsset(fileURL: file.fileURL)
                records.append(record)
            }
            let output: (saveResults: [CKRecord.ID: Result<CKRecord, Error>], deleteResults: [CKRecord.ID: Result<Void, Error>])
            do {
                output = try await database.modifyRecords(saving: records, deleting: [], savePolicy: .allKeys, atomically: false)
            } catch {
                throw mapError(error)
            }
            for (_, value) in output.saveResults {
                if case .failure(let error) = value {
                    throw mapError(error)
                }
            }
        }

        // 2. 实体记录按条件保存（期望上次已知版本，未传版本表示新建）。
        let recordID = CKRecord.ID(recordName: Self.entityRecordName(kind: request.envelope.kind, id: request.envelope.entityID), zoneID: zoneID)
        let record: CKRecord
        if let version = request.expectedVersion, let restored = Self.restoreRecord(systemFields: version) {
            record = restored
        } else {
            record = CKRecord(recordType: Self.entityRecordType, recordID: recordID)
        }
        let envelopeData = try CloudSyncCodec.encode(request.envelope)
        let payloadURL = stagingRoot.appendingPathComponent("envelope-\(UUID().uuidString.lowercased()).json")
        try envelopeData.write(to: payloadURL, options: .atomic)
        record["kind"] = request.envelope.kind.rawValue
        record["entityID"] = request.envelope.entityID.uuidString.lowercased()
        record["updatedAt"] = request.envelope.updatedAt as NSDate
        record["deleted"] = NSNumber(value: request.envelope.deleted ? 1 : 0)
        record["payload"] = CKAsset(fileURL: payloadURL)

        let deleting = request.deleteAttachmentDigests.map {
            CKRecord.ID(recordName: Self.attachmentRecordName($0), zoneID: zoneID)
        }
        do {
            let output = try await database.modifyRecords(saving: [record], deleting: deleting,
                                                          savePolicy: .ifServerRecordUnchanged, atomically: true)
            if let item = output.saveResults[recordID] {
                switch item {
                case .success(let saved):
                    return .saved(recordVersion: Self.archiveSystemFields(saved))
                case .failure(let error):
                    return try await handleEntitySaveError(error, request: request)
                }
            }
            return try await fetchServerConflict(request: request)
        } catch {
            return try await handleEntitySaveError(error, request: request)
        }
    }

    private func handleEntitySaveError(_ error: Error, request: CloudSyncSaveRequest) async throws -> CloudSyncSaveResult {
        guard let ck = error as? CKError else { throw mapError(error) }
        var candidates: [CKError] = [ck]
        if let partial = ck.partialErrorsByItemID {
            candidates.append(contentsOf: partial.values.compactMap { $0 as? CKError })
        }
        for candidate in candidates {
            switch candidate.code {
            case .serverRecordChanged:
                return try await fetchServerConflict(request: request)
            case .quotaExceeded:
                throw CloudSyncError.quotaExceeded
            case .zoneNotFound, .userDeletedZone:
                throw CloudSyncError.zoneDeleted
            case .batchRequestFailed, .partialFailure:
                continue
            default:
                continue
            }
        }
        if let serverRecord = ck.serverRecord {
            return try await makeConflict(from: serverRecord, request: request)
        }
        throw mapError(error)
    }

    /// 重新拉取服务端当前记录作为冲突结果；不直接信任 `CKError.serverRecord`（其中 CKAsset 临时文件不可靠）。
    private func fetchServerConflict(request: CloudSyncSaveRequest) async throws -> CloudSyncSaveResult {
        let recordID = CKRecord.ID(recordName: Self.entityRecordName(kind: request.envelope.kind, id: request.envelope.entityID), zoneID: zoneID)
        let record: CKRecord
        do {
            record = try await database.record(for: recordID)
        } catch let error as CKError where error.code == .unknownItem {
            throw CloudSyncError.transport("server_record_missing")
        } catch {
            throw mapError(error)
        }
        return try await makeConflict(from: record, request: request)
    }

    private func makeConflict(from record: CKRecord, request: CloudSyncSaveRequest) async throws -> CloudSyncSaveResult {
        let data = try Self.assetData(record["payload"])
        let envelope = try CloudSyncCodec.decode(CloudSyncEnvelope.self, from: data)
        try envelope.validate()
        let payload = try envelope.decodedPayload()
        var files: [CloudSyncAssetFile] = []
        let needed = CloudSyncCodec.assetDigests(payload).filter { !request.knownDigests.contains($0) }
        if !needed.isEmpty {
            files = try await downloadAttachments(digests: needed)
        }
        return .conflict(CloudSyncConflict(envelope: envelope, payload: payload, files: files,
                                           recordVersion: Self.archiveSystemFields(record)))
    }

    // MARK: 暂存文件

    private func ensureStagingDirectory() throws {
        try FileManager.default.createDirectory(at: stagingRoot, withIntermediateDirectories: true)
    }

    private func resetStagingDirectory() throws {
        let fm = FileManager.default
        if fm.fileExists(atPath: stagingRoot.path) {
            try? fm.removeItem(at: stagingRoot)
        }
        try fm.createDirectory(at: stagingRoot, withIntermediateDirectories: true)
        #if os(iOS)
        try? fm.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication], ofItemAtPath: stagingRoot.path)
        #endif
    }

    private func stageAttachment(record: CKRecord, sha256: String) throws -> CloudSyncAssetFile {
        let destination = stagingRoot.appendingPathComponent("a-" + sha256.lowercased())
        if FileManager.default.fileExists(atPath: destination.path),
           let size = try? destination.resourceValues(forKeys: [.fileSizeKey]).fileSize {
            return CloudSyncAssetFile(sha256: sha256, byteCount: Int64(size), fileURL: destination)
        }
        guard let asset = record["asset"] as? CKAsset, let source = asset.fileURL else {
            throw CloudSyncError.transport("missing_asset")
        }
        if FileManager.default.fileExists(atPath: destination.path) {
            try FileManager.default.removeItem(at: destination)
        }
        try FileManager.default.copyItem(at: source, to: destination)
        let size = try destination.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        return CloudSyncAssetFile(sha256: sha256, byteCount: Int64(size), fileURL: destination)
    }

    // MARK: 记录名与系统字段

    static func entityRecordName(kind: CloudSyncKind, id: UUID) -> String {
        "e.\(kind.rawValue).\(id.uuidString.lowercased())"
    }

    static func attachmentRecordName(_ sha256: String) -> String {
        "a." + sha256.lowercased()
    }

    static func entityKey(fromRecordName name: String) -> String? {
        guard name.hasPrefix("e.") else { return nil }
        let parts = name.split(separator: ".", maxSplits: 2)
        guard parts.count == 3 else { return nil }
        return String(parts[1]) + ":" + String(parts[2])
    }

    static func archiveSystemFields(_ record: CKRecord) -> Data? {
        let archiver = NSKeyedArchiver(requiringSecureCoding: true)
        record.encodeSystemFields(with: archiver)
        archiver.finishEncoding()
        return archiver.encodedData
    }

    static func restoreRecord(systemFields: Data) -> CKRecord? {
        guard let unarchiver = try? NSKeyedUnarchiver(forReadingFrom: systemFields) else { return nil }
        unarchiver.requiresSecureCoding = true
        defer { unarchiver.finishDecoding() }
        return CKRecord(coder: unarchiver)
    }

    static func assetData(_ value: Any?) throws -> Data {
        guard let asset = value as? CKAsset, let url = asset.fileURL else {
            throw CloudSyncError.transport("missing_asset")
        }
        return try Data(contentsOf: url)
    }

    // MARK: 错误映射

    private func mapError(_ error: Error) -> Error {
        if let error = error as? CloudSyncError { return error }
        guard let ck = error as? CKError else {
            return CloudSyncError.transport(CloudSyncError.code(for: error))
        }
        switch ck.code {
        case .notAuthenticated:
            return CloudSyncError.accountUnavailable("no_account")
        case .accountTemporarilyUnavailable:
            return CloudSyncError.accountUnavailable("temporarily_unavailable")
        case .managedAccountRestricted:
            return CloudSyncError.accountUnavailable("restricted")
        case .quotaExceeded:
            return CloudSyncError.quotaExceeded
        case .zoneNotFound, .userDeletedZone:
            return CloudSyncError.zoneDeleted
        case .networkUnavailable, .networkFailure:
            return CloudSyncError.transport("network")
        case .requestRateLimited, .zoneBusy, .serviceUnavailable:
            return CloudSyncError.transport("retry_later")
        case .changeTokenExpired:
            return ck
        default:
            return CloudSyncError.transport(CloudSyncError.code(for: ck))
        }
    }

    // MARK: 拉取收集器

    /// CloudKit 回调来自内部队列，用锁保护收集到的记录与状态。
    private final class FetchCollector: @unchecked Sendable {
        private let lock = NSLock()
        private let stagingRoot: URL
        private var order: [String] = []
        private var entities: [String: (envelope: CloudSyncEnvelope, payload: CloudSyncPayload?, version: Data?)] = [:]
        private var attachments: [String: CloudSyncAssetFile] = [:]
        private var deletedKeys = Set<String>()
        private var token: CKServerChangeToken?
        private var error: Error?
        private var failed = false

        init(stagingRoot: URL) {
            self.stagingRoot = stagingRoot
        }

        var firstError: Error? {
            lock.lock(); defer { lock.unlock() }
            return error
        }

        var changeToken: CKServerChangeToken? {
            lock.lock(); defer { lock.unlock() }
            return token
        }

        func note(error: Error) {
            lock.lock(); defer { lock.unlock() }
            if let ck = error as? CKError, ck.code == .unknownItem { return }
            if self.error == nil { self.error = error }
        }

        func setChangeToken(_ token: CKServerChangeToken) {
            lock.lock(); defer { lock.unlock() }
            self.token = token
        }

        func recordDeleted(key: String) {
            lock.lock(); defer { lock.unlock() }
            deletedKeys.insert(key)
        }

        func accept(record: CKRecord) {
            do {
                switch record.recordType {
                case CloudKitSyncTransport.entityRecordType:
                    let data = try CloudKitSyncTransport.assetData(record["payload"])
                    let envelope = try CloudSyncCodec.decode(CloudSyncEnvelope.self, from: data)
                    try envelope.validate()
                    let payload = try envelope.decodedPayload()
                    let version = CloudKitSyncTransport.archiveSystemFields(record)
                    let key = envelope.key
                    lock.lock()
                    if entities[key] == nil { order.append(key) }
                    entities[key] = (envelope, payload, version)
                    deletedKeys.remove(key)
                    lock.unlock()

                case CloudKitSyncTransport.attachmentRecordType:
                    guard let sha = record["sha256"] as? String, !sha.isEmpty else { return }
                    let file = try stageAttachment(record: record, sha256: sha)
                    lock.lock()
                    attachments[sha] = file
                    lock.unlock()

                default:
                    break
                }
            } catch {
                note(error: error)
            }
        }

        func makeResult(token: Data?) -> CloudSyncFetchResult {
            lock.lock(); defer { lock.unlock() }
            var envelopes: [CloudSyncFetchedEnvelope] = []
            for key in order {
                guard let entity = entities[key] else { continue }
                let needed = CloudSyncCodec.assetDigests(entity.payload)
                let files = needed.compactMap { attachments[$0] }
                envelopes.append(CloudSyncFetchedEnvelope(envelope: entity.envelope, payload: entity.payload,
                                                          files: files, recordVersion: entity.version))
            }
            return CloudSyncFetchResult(envelopes: envelopes, deletedKeys: Array(deletedKeys), token: token)
        }

        private func stageAttachment(record: CKRecord, sha256: String) throws -> CloudSyncAssetFile {
            let destination = stagingRoot.appendingPathComponent("a-" + sha256.lowercased())
            if FileManager.default.fileExists(atPath: destination.path),
               let size = try? destination.resourceValues(forKeys: [.fileSizeKey]).fileSize {
                return CloudSyncAssetFile(sha256: sha256, byteCount: Int64(size), fileURL: destination)
            }
            guard let asset = record["asset"] as? CKAsset, let source = asset.fileURL else {
                throw CloudSyncError.transport("missing_asset")
            }
            let fm = FileManager.default
            if fm.fileExists(atPath: destination.path) { try fm.removeItem(at: destination) }
            try fm.copyItem(at: source, to: destination)
            let size = try destination.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
            return CloudSyncAssetFile(sha256: sha256, byteCount: Int64(size), fileURL: destination)
        }
    }
}

private extension Array {
    func ckChunked(into size: Int) -> [[Element]] {
        guard size > 0, !isEmpty else { return isEmpty ? [] : [self] }
        var result: [[Element]] = []
        var index = 0
        while index < count {
            let end = Swift.min(index + size, count)
            result.append(Array(self[index..<end]))
            index = end
        }
        return result
    }
}
#endif
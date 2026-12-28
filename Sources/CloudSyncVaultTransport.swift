import Foundation

/// 面向用户的 iCloud 云盘同步/备份布局（iOS、macOS 共用）：
///
/// ```
/// <root>/
///   2026-12/
///     2026-12-28 标题 [1a2b3c4d]/
///       .talktuck.json      同步信封与文件清单（隐藏，小文件）
///       录音.m4a            录音原文件（可读）
///       转写.md             转写结果（可读）
///       总结.md             AI 总结（有则写，可读）
///   .talktuck-sync/
///     tombstones/           删除标记（隐藏，小文件）
///     groups/               分组实体（隐藏，小文件）
/// ```
///
/// 这样 iCloud 云盘里长期保留的是人可以看懂的录音和转写；音频只存一份，不再额外维护
/// `entities/`、`attachments/<sha>` 这类不可读的同步文件。同步一致性仍通过 `CloudSyncEngine`
/// 的信封版本做乐观并发控制，写入冲突交给引擎逐字段合并后重试。
final class CloudSyncVaultTransport: CloudSyncTransport {
    struct Configuration {
        var root: URL
        var createIfMissing: Bool = true
        /// 首次升级时把旧版 `entities/` + `attachments/` 布局迁移为可读目录；只在 iOS 端开启，
        /// 避免两端同时对同一个 iCloud 目录做迁移。
        var migrateLegacyLayout: Bool = false
        /// macOS 本地局域网中转目录开启：优先用硬链接复用本机录音原文件，避免中转目录再占一份磁盘。
        var hardLinkFiles: Bool = false

        init(root: URL, createIfMissing: Bool = true, migrateLegacyLayout: Bool = false, hardLinkFiles: Bool = false) {
            self.root = root
            self.createIfMissing = createIfMissing
            self.migrateLegacyLayout = migrateLegacyLayout
            self.hardLinkFiles = hardLinkFiles
        }
    }

    private struct VaultFile: Codable, Equatable {
        var sha256: String
        var name: String
        var byteCount: Int64
    }

    private struct VaultManifest: Codable {
        var schemaVersion: Int = 1
        var envelope: CloudSyncEnvelope
        var files: [VaultFile]
    }

    private struct Token: Codable {
        var schemaVersion: Int = 1
        var versions: [String: String]
    }

    private struct Resolved {
        var envelope: CloudSyncEnvelope
        var payload: CloudSyncPayload?
        var files: [VaultFile]
        var folderURL: URL?
        var version: String
        var data: Data
        var mtime: Date
    }

    private static let manifestName = ".talktuck.json"
    private static let manifestPrefix = ".talktuck"

    private let configuration: Configuration
    private let fileManager: FileManager
    private var downloadRequests: [String: Date] = [:]

    private var root: URL { configuration.root }
    private var hiddenRoot: URL { root.appendingPathComponent(".talktuck-sync", isDirectory: true) }
    private var tombstonesDirectory: URL { hiddenRoot.appendingPathComponent("tombstones", isDirectory: true) }
    private var groupsDirectory: URL { hiddenRoot.appendingPathComponent("groups", isDirectory: true) }

    init(configuration: Configuration, fileManager: FileManager = .default) {
        self.configuration = configuration
        self.fileManager = fileManager
    }

    // MARK: - CloudSyncTransport

    func prepare() async throws {
        try withAccess(root) {
            var isDirectory: ObjCBool = false
            let exists = fileManager.fileExists(atPath: root.path, isDirectory: &isDirectory)
            if !exists {
                guard configuration.createIfMissing else { throw CloudSyncError.notConfigured }
                do { try fileManager.createDirectory(at: root, withIntermediateDirectories: true) }
                catch { throw CloudSyncError.transport("folder_create_failed") }
            } else if !isDirectory.boolValue {
                throw CloudSyncError.notConfigured
            }
            guard fileManager.isWritableFile(atPath: root.path) else {
                throw CloudSyncError.transport("folder_not_writable")
            }
            try ensureHiddenLayout()
            if configuration.migrateLegacyLayout {
                try migrateLegacyLayoutIfNeeded()
            }
        }
    }

    func fetchChanges(since token: Data?) async throws -> CloudSyncFetchResult {
        requestMetadataDownloads()
        // 给刚触发的下载一个很短的窗口；其余未落盘的清单按目录延后，不能阻塞整轮同步。
        await waitForMetadataDownload(timeout: 2)
        if Task.isCancelled { throw CloudSyncError.transport("icloud_download_pending") }
        return try withAccess(root) {
            try ensureHiddenLayout()
            let previous = token.flatMap { try? CloudSyncCodec.decode(Token.self, from: $0) }
            var metadataPending = Set<String>()
            let resolved = try scanAll(pendingMetadata: &metadataPending)
            var nextVersions: [String: String] = [:]
            var envelopes: [CloudSyncFetchedEnvelope] = []
            var pendingKeys: [String] = Array(metadataPending)
            let orderedItems = resolved.values.sorted { $0.envelope.key < $1.envelope.key }

            for item in orderedItems {
                let key = item.envelope.key
                if let old = previous?.versions[key], old == item.version {
                    nextVersions[key] = item.version
                    continue
                }
                let payload = item.envelope.deleted ? nil : (try? item.envelope.decodedPayload()) ?? nil
                var files: [CloudSyncAssetFile] = []
                var incomplete = false
                if !item.envelope.deleted, let folderURL = item.folderURL {
                    for file in item.files {
                        let url = folderURL.appendingPathComponent(file.name)
                        var isDirectory: ObjCBool = false
                        guard fileManager.fileExists(atPath: url.path, isDirectory: &isDirectory), !isDirectory.boolValue,
                              isMaterialized(url) else {
                            // iCloud 目录里可能先同步出清单和文本、音频还在上传或只是未下载占位。不要把单条
                            // 未齐的录音变成整轮 transport:attachment_missing；跳过它且不写进 token，
                            // 下一轮附件真正下载/上传完成后还会重新拉到同版本并应用。
                            // 不要按预算只请求前 N 条：每轮都从头开始会让排在后面的录音永远轮不到下载。
                            requestDownloadIfNeeded(url)
                            incomplete = true
                            break
                        }
                        files.append(CloudSyncAssetFile(sha256: file.sha256, byteCount: file.byteCount, fileURL: url))
                    }
                }
                if incomplete {
                    pendingKeys.append(key)
                    continue
                }
                nextVersions[key] = item.version
                envelopes.append(CloudSyncFetchedEnvelope(envelope: item.envelope, payload: payload, files: files,
                                                          recordVersion: Data(item.version.utf8)))
            }
            pendingKeys.sort()
            let tokenData = try CloudSyncCodec.encode(Token(versions: nextVersions))
            return CloudSyncFetchResult(envelopes: envelopes, deletedKeys: [], token: tokenData, pendingKeys: pendingKeys)
        }
    }

    func downloadAttachments(digests: [String]) async throws -> [CloudSyncAssetFile] {
        try withAccess(root) {
            try ensureHiddenLayout()
            var metadataPending = Set<String>()
            let resolved = try scanAll(pendingMetadata: &metadataPending)
            var index: [String: CloudSyncAssetFile] = [:]
            var datalessDigests = Set<String>()
            for item in resolved.values where !item.envelope.deleted && item.folderURL != nil {
                guard let folderURL = item.folderURL else { continue }
                for file in item.files {
                    let sha = file.sha256.lowercased()
                    let url = folderURL.appendingPathComponent(file.name)
                    guard fileManager.fileExists(atPath: url.path) else { continue }
                    guard isMaterialized(url) else {
                        datalessDigests.insert(sha)
                        requestDownloadIfNeeded(url)
                        continue
                    }
                    if index[sha] == nil {
                        index[sha] = CloudSyncAssetFile(sha256: file.sha256, byteCount: file.byteCount, fileURL: url)
                    }
                }
            }
            var result: [CloudSyncAssetFile] = []
            for digest in digests {
                let key = digest.lowercased()
                guard let file = index[key] else {
                    if datalessDigests.contains(key) {
                        throw CloudSyncError.transport("icloud_download_pending")
                    }
                    throw CloudSyncError.transport("attachment_missing")
                }
                result.append(file)
            }
            return result
        }
    }

    func save(_ request: CloudSyncSaveRequest) async throws -> CloudSyncSaveResult {
        try withAccess(root) {
            let envelope = request.envelope
            try envelope.validate()
            try ensureHiddenLayout()
            var metadataPending = Set<String>()
            let resolvedAll = try scanAll(pendingMetadata: &metadataPending)
            if metadataPending.contains(envelope.key)
                || (envelope.kind == .recording
                    && metadataPending.contains(CloudSyncPendingMetadata.recordingPrefixKey(id: envelope.entityID))) {
                // 同名实体在 iCloud 里的清单还没落盘：看不到现有版本时绝不能当不存在覆盖。
                throw CloudSyncApplyDeferred.busy
            }
            let existing = resolvedAll[envelope.key]

            if envelope.deleted {
                if let existing {
                    if let expected = request.expectedVersion, Data(existing.version.utf8) != expected {
                        return try conflictResult(for: existing, knownDigests: request.knownDigests)
                    }
                }
                let data = try CloudSyncCodec.encode(envelope)
                let tombstoneURL = tombstonesDirectory.appendingPathComponent(Self.entityFileName(kind: envelope.kind, id: envelope.entityID))
                try writeData(data, to: tombstoneURL, replacing: fileManager.fileExists(atPath: tombstoneURL.path))
                try removeEntityPayload(for: envelope, resolved: existing)
                return .saved(recordVersion: Data(CloudSyncCodec.digest(data).utf8))
            }

            if let existing {
                if let expected = request.expectedVersion, Data(existing.version.utf8) != expected {
                    return try conflictResult(for: existing, knownDigests: request.knownDigests)
                }
                if existing.envelope.deleted, request.expectedVersion == nil {
                    // 本地从未同步过同名实体，云端恰好有墓碑：让引擎自己做一次合并。
                    return try conflictResult(for: existing, knownDigests: request.knownDigests)
                }
            }

            let resolvedPayload: CloudSyncPayload?
            if let supplied = request.payload {
                resolvedPayload = supplied
            } else {
                resolvedPayload = try envelope.decodedPayload()
            }
            guard let payload = resolvedPayload else {
                throw CloudSyncError.invalidEnvelope("missing_payload")
            }
            let filesBySha = Dictionary(uniqueKeysWithValues: request.uploadFiles.map { ($0.sha256.lowercased(), $0.fileURL) })
            let data: Data
            switch payload {
            case .recording(let recording):
                data = try saveRecording(envelope: envelope, payload: recording, filesBySha: filesBySha, existing: existing)
            case .group:
                data = try saveGroup(envelope: envelope, existing: existing)
            }
            return .saved(recordVersion: Data(CloudSyncCodec.digest(data).utf8))
        }
    }

    // MARK: - 保存

    private func saveGroup(envelope: CloudSyncEnvelope, existing: Resolved?) throws -> Data {
        let data = try CloudSyncCodec.encode(envelope)
        let url = groupsDirectory.appendingPathComponent(Self.entityFileName(kind: .group, id: envelope.entityID))
        try writeData(data, to: url, replacing: fileManager.fileExists(atPath: url.path))
        if let existing, let oldFolder = existing.folderURL, fileManager.fileExists(atPath: oldFolder.path) {
            try? fileManager.removeItem(at: oldFolder)
        }
        removeTombstoneEnvelopeIfNewer(existing: existing, envelope: envelope)
        return data
    }

    private func saveRecording(envelope: CloudSyncEnvelope, payload: CloudRecordingPayload,
                               filesBySha: [String: URL], existing: Resolved?) throws -> Data {
        let record = payload.record
        let desired = desiredFiles(for: record)
        let targetFolder = try folderURL(for: record)
        let targetManifest = targetFolder.appendingPathComponent(Self.manifestName)
        if existing == nil, fileManager.fileExists(atPath: targetManifest.path), !isMaterialized(targetManifest) {
            // 同目录清单还是未下载占位：不能当作不存在而覆盖，等下一轮清单就绪后再合并保存。
            throw CloudSyncApplyDeferred.busy
        }

        var currentFolder = existing?.folderURL
        if let existingFolder = currentFolder, existingFolder != targetFolder,
           fileManager.fileExists(atPath: existingFolder.path) {
            try moveDirectory(from: existingFolder, to: targetFolder)
            currentFolder = targetFolder
        }
        if !fileManager.fileExists(atPath: targetFolder.path) {
            try fileManager.createDirectory(at: targetFolder, withIntermediateDirectories: true)
        }

        var existingFiles: [String: VaultFile] = [:]
        if let existing {
            for file in existing.files { existingFiles[file.sha256.lowercased()] = file }
        }
        var manifestFiles: [VaultFile] = []
        var installed: [String: String] = [:]
        var usedNames = Set<String>()

        for item in desired {
            let sha = item.file.sha256.lowercased()
            guard Self.isValidDigest(sha) else { throw CloudSyncError.invalidEnvelope("asset_digest") }
            if installed[sha] != nil { continue }
            var name = item.name
            if usedNames.contains(name) {
                name = Self.uniqueName(base: item.name, used: usedNames)
            }
            let destination = targetFolder.appendingPathComponent(name)
            let old = existingFiles[sha]
            let oldURL = old.map { targetFolder.appendingPathComponent($0.name) }
            if let oldURL, fileManager.fileExists(atPath: oldURL.path) {
                if oldURL.path != destination.path {
                    if fileManager.fileExists(atPath: destination.path) {
                        removeIfExists(destination)
                    }
                    try moveFile(from: oldURL, to: destination)
                }
            } else if let source = filesBySha[sha], fileManager.fileExists(atPath: source.path) {
                try installFile(from: source, to: destination, expectedByteCount: item.file.byteCount)
            } else if fileManager.fileExists(atPath: destination.path) {
                // 目标文件已经在了（例如上次写入文件成功但清单没写成），直接登记。
            } else {
                // 远端清单引用的文件还没同步到本机，且本次上传也没带这份内容：
                // 按忙碌/未就绪延后该实体，避免把整轮同步打断。
                throw CloudSyncApplyDeferred.busy
            }
            // 校验/记录实际大小，避免清单与实际文件不一致。
            let size = fileSize(at: destination) ?? item.file.byteCount
            manifestFiles.append(VaultFile(sha256: item.file.sha256, name: name, byteCount: size))
            installed[sha] = name
            usedNames.insert(name)
        }

        // 清理不再引用的旧附件，保持每个录音目录只放当前有效文件。
        if let existing {
            let keep = Set(manifestFiles.map(\.name))
            for old in existing.files where !keep.contains(old.name) {
                removeIfExists(targetFolder.appendingPathComponent(old.name))
            }
        }

        let manifest = VaultManifest(envelope: envelope, files: manifestFiles)
        let data = try CloudSyncCodec.encode(manifest)
        let manifestURL = targetFolder.appendingPathComponent(Self.manifestName)
        try writeData(data, to: manifestURL, replacing: fileManager.fileExists(atPath: manifestURL.path))
        try writeReadableTextFiles(for: record, folder: targetFolder)
        removeTombstoneEnvelopeIfNewer(existing: existing, envelope: envelope)
        return data
    }

    private func removeTombstoneEnvelopeIfNewer(existing: Resolved?, envelope: CloudSyncEnvelope) {
        guard let existing, existing.envelope.deleted else { return }
        let url = tombstonesDirectory.appendingPathComponent(Self.entityFileName(kind: envelope.kind, id: envelope.entityID))
        removeIfExists(url)
    }

    private func removeEntityPayload(for envelope: CloudSyncEnvelope, resolved: Resolved?) throws {
        if let folder = resolved?.folderURL, fileManager.fileExists(atPath: folder.path) {
            removeIfExists(folder)
        }
        if envelope.kind == .group {
            let url = groupsDirectory.appendingPathComponent(Self.entityFileName(kind: .group, id: envelope.entityID))
            removeIfExists(url)
        }
        // 删除同实体可能残留的多个冲突副本目录。
        if let folders = try? recordingFolders(for: envelope.entityID) {
            for folder in folders { removeIfExists(folder) }
        }
    }

    private func conflictResult(for existing: Resolved, knownDigests: Set<String>) throws -> CloudSyncSaveResult {
        let payload = existing.envelope.deleted ? nil : (try? existing.envelope.decodedPayload()) ?? nil
        var files: [CloudSyncAssetFile] = []
        if let folder = existing.folderURL {
            for file in existing.files {
                let sha = file.sha256.lowercased()
                let url = folder.appendingPathComponent(file.name)
                if fileManager.fileExists(atPath: url.path), isMaterialized(url) {
                    if !knownDigests.contains(sha) {
                        files.append(CloudSyncAssetFile(sha256: file.sha256, byteCount: file.byteCount, fileURL: url))
                    }
                } else if !knownDigests.contains(sha) {
                    // 远端版本引用了本机没有、尚未下载或对端还没传齐的附件：现在无法安全做冲突合并，
                    // 延后该实体，等远端附件就绪后再处理。
                    requestDownloadIfNeeded(url)
                    throw CloudSyncApplyDeferred.busy
                }
            }
        }
        return .conflict(CloudSyncConflict(envelope: existing.envelope, payload: payload, files: files,
                                           recordVersion: Data(existing.version.utf8)))
    }

    // MARK: - 读取/合并冲突副本

    /// 扫描录音目录、隐藏分组与墓碑，处理 iCloud 可能产生的冲突副本，按实体选出最新且收敛后的状态。
    private func manifestFileURLs(in folder: URL) -> [URL] {
        let names = (try? fileManager.contentsOfDirectory(atPath: folder.path)) ?? []
        return names.filter { $0.hasPrefix(Self.manifestPrefix) && $0.hasSuffix(".json") }
            .map { folder.appendingPathComponent($0) }
    }

    private func unmaterializedManifestExists(in folder: URL) -> Bool {
        manifestFileURLs(in: folder).contains { fileManager.fileExists(atPath: $0.path) && !isMaterialized($0) }
    }

    private static func entityKey(fromFileName name: String) -> String? {
        guard name.hasSuffix(".json") else { return nil }
        let stem = String(name.dropLast(5))
        guard let dot = stem.firstIndex(of: ".") else { return nil }
        let kindName = String(stem[..<dot])
        let idText = String(stem[stem.index(after: dot)...])
        guard let kind = CloudSyncKind(rawValue: kindName), let id = UUID(uuidString: idText) else { return nil }
        return CloudSyncEnvelope.key(kind, id)
    }

    private func scanAll(pendingMetadata: inout Set<String>) throws -> [String: Resolved] {
        var byKey: [String: Resolved] = [:]

        // 录音目录：同一 UUID 可能有多个目录（或带冲突副本的清单），先逐条读取再合并。
        var groupedManifests: [String: [(folder: URL, manifest: VaultManifest, version: String, data: Data, mtime: Date)]] = [:]
        for folder in try recordingFolderList() {
            if unmaterializedManifestExists(in: folder) {
                // 占位清单不能读（读取会 EDEADLK/阻塞），也不要当成不存在；按录音目录名里的
                // 8 位 UUID 前缀只延后这一条。规范目录名都带此后缀，缺失后缀的非规范目录直接跳过。
                if let pending = CloudSyncPendingMetadata.recordingPrefixKey(folderName: folder.lastPathComponent) {
                    pendingMetadata.insert(pending)
                }
                continue
            }
            let manifests = try readManifests(in: folder)
            for item in manifests {
                let key = item.manifest.envelope.key
                groupedManifests[key, default: []].append((folder, item.manifest, item.version, item.data, item.mtime))
            }
        }
        for (_, items) in groupedManifests {
            if let resolved = try resolveManifestGroup(items) {
                mergeInto(&byKey, resolved)
            }
        }

        // 分组实体。
        for file in try listJSONFiles(in: groupsDirectory) {
            if !isMaterialized(file) {
                if let key = Self.entityKey(fromFileName: file.lastPathComponent) { pendingMetadata.insert(key) }
                continue
            }
            guard let data = try? readIfExists(file),
                  let envelope = try? CloudSyncCodec.decode(CloudSyncEnvelope.self, from: data),
                  (try? envelope.validate()) != nil, envelope.kind == .group else { continue }
            let resolved = Resolved(envelope: envelope, payload: try? envelope.decodedPayload(), files: [],
                                    folderURL: nil, version: CloudSyncCodec.digest(data), data: data, mtime: Date.distantPast)
            mergeInto(&byKey, resolved)
        }

        // 墓碑：与活跃实体按时间取新；旧墓碑在活跃更新后会被忽略并清理。
        let keysBeforeTombstones = Set(byKey.keys)
        for file in try listJSONFiles(in: tombstonesDirectory) {
            if !isMaterialized(file) {
                if let key = Self.entityKey(fromFileName: file.lastPathComponent) { pendingMetadata.insert(key) }
                continue
            }
            guard let data = try? readIfExists(file),
                  let envelope = try? CloudSyncCodec.decode(CloudSyncEnvelope.self, from: data),
                  (try? envelope.validate()) != nil, envelope.deleted else { continue }
            let resolved = Resolved(envelope: envelope, payload: nil, files: [], folderURL: nil,
                                    version: CloudSyncCodec.digest(data), data: data, mtime: Date.distantPast)
            if let active = byKey[envelope.key] {
                let deletedAt = envelope.deletedAt ?? envelope.updatedAt
                if deletedAt >= active.envelope.updatedAt {
                    byKey[envelope.key] = resolved
                } else if !keysBeforeTombstones.contains(envelope.key) {
                    byKey[envelope.key] = resolved
                } else {
                    // 活跃版本更新，墓碑过期，清理隐藏墓碑。
                    removeIfExists(file)
                }
            } else {
                byKey[envelope.key] = resolved
            }
        }
        return byKey
    }

    private func mergeInto(_ byKey: inout [String: Resolved], _ candidate: Resolved) {
        guard let existing = byKey[candidate.envelope.key] else {
            byKey[candidate.envelope.key] = candidate
            return
        }
        // 优先保留有具体目录且版本更新的活跃记录；墓碑在 scanAll 里会覆盖这块判断。
        if candidate.envelope.deleted {
            if (candidate.envelope.deletedAt ?? candidate.envelope.updatedAt) >= existing.envelope.updatedAt {
                byKey[candidate.envelope.key] = candidate
            }
            return
        }
        if existing.envelope.deleted { return }
        if candidate.envelope.updatedAt >= existing.envelope.updatedAt {
            byKey[candidate.envelope.key] = candidate
        }
    }

    private func resolveManifestGroup(_ items: [(folder: URL, manifest: VaultManifest, version: String, data: Data, mtime: Date)]) throws -> Resolved? {
        guard let first = items.first else { return nil }
        // 优先使用名字与内容标题/日期匹配的目录；否则取第一个。
        var canonical = first
        for item in items.dropFirst() where item.folder.lastPathComponent == folderName(for: item.manifest.envelope) {
            canonical = item
            break
        }
        guard items.count > 1 else {
            let payload = try? canonical.manifest.envelope.decodedPayload()
            return Resolved(envelope: canonical.manifest.envelope, payload: payload ?? nil,
                            files: canonical.manifest.files, folderURL: canonical.folder,
                            version: canonical.version, data: canonical.data, mtime: canonical.mtime)
        }

        // 同一实体出现多份清单（iCloud 冲突副本/重复目录）：空基线逐字段合并，写回规范目录，清理多余目录。
        var envelope = canonical.manifest.envelope
        var payload = try? envelope.decodedPayload()
        var filesBySha: [String: VaultFile] = [:]
        var folderForSha: [String: URL] = [:]
        for item in items {
            for file in item.manifest.files {
                let sha = file.sha256.lowercased()
                if filesBySha[sha] == nil {
                    filesBySha[sha] = file
                    folderForSha[sha] = item.folder
                }
            }
        }
        for extra in items where extra.folder != canonical.folder || extra.data != canonical.data {
            let merged = try CloudSyncMerge.merge(local: envelope, localPayload: payload,
                                                  remote: extra.manifest.envelope, remotePayload: try extra.manifest.envelope.decodedPayload(),
                                                  base: nil)
            if merged.envelope != envelope || merged.payload != payload {
                envelope = merged.envelope
                payload = merged.payload
            }
            for file in extra.manifest.files {
                let sha = file.sha256.lowercased()
                if filesBySha[sha] == nil {
                    filesBySha[sha] = file
                    folderForSha[sha] = extra.folder
                }
            }
        }
        if envelope.deleted {
            // 合并后确认删除：写墓碑并移除所有目录。
            let data = try CloudSyncCodec.encode(envelope)
            let url = tombstonesDirectory.appendingPathComponent(Self.entityFileName(kind: envelope.kind, id: envelope.entityID))
            try writeData(data, to: url, replacing: fileManager.fileExists(atPath: url.path))
            for item in items { removeIfExists(item.folder) }
            return Resolved(envelope: envelope, payload: nil, files: [], folderURL: nil,
                            version: CloudSyncCodec.digest(data), data: data, mtime: Date())
        }

        // 补全合并后 payload 引用的文件，把文件归拢到规范目录。
        guard let payload, case .recording(let recordingPayload) = payload else {
            throw CloudSyncError.transport("entity_unreadable")
        }
        let desired = desiredFiles(for: recordingPayload.record)
        let targetFolder = try folderURL(for: recordingPayload.record)
        if canonical.folder != targetFolder, fileManager.fileExists(atPath: canonical.folder.path) {
            if fileManager.fileExists(atPath: targetFolder.path) {
                // 目标目录已存在（多半是另一个副本）：把规范目录内容并入目标，随后删掉旧目录。
                try mergeFolderContents(from: canonical.folder, to: targetFolder)
            } else {
                try moveDirectory(from: canonical.folder, to: targetFolder)
            }
            canonical.folder = targetFolder
        }
        var manifestFiles: [VaultFile] = []
        var installed: [String: String] = [:]
        var usedNames = Set<String>()
        for item in desired {
            let sha = item.file.sha256.lowercased()
            if installed[sha] != nil { continue }
            var name = item.name
            if usedNames.contains(name) { name = Self.uniqueName(base: item.name, used: usedNames) }
            let dest = targetFolder.appendingPathComponent(name)
            if !fileManager.fileExists(atPath: dest.path) || !isMaterialized(dest) {
                let old = filesBySha[sha]
                var candidate: URL?
                if let old, let folder = folderForSha[sha] {
                    candidate = folder.appendingPathComponent(old.name)
                }
                if let candidate, fileManager.fileExists(atPath: candidate.path), isMaterialized(candidate) {
                    try installFile(from: candidate, to: dest, expectedByteCount: item.file.byteCount)
                }
            }
            guard fileManager.fileExists(atPath: dest.path), isMaterialized(dest) else {
                // 合并冲突副本时附件还没到齐：退回原始清单，让 fetchChanges 当作未完成条目延后重试。
                let payload = try? canonical.manifest.envelope.decodedPayload()
                return Resolved(envelope: canonical.manifest.envelope, payload: payload ?? nil,
                                files: canonical.manifest.files, folderURL: canonical.folder,
                                version: canonical.version, data: canonical.data, mtime: canonical.mtime)
            }
            let size = fileSize(at: dest) ?? item.file.byteCount
            manifestFiles.append(VaultFile(sha256: item.file.sha256, name: name, byteCount: size))
            installed[sha] = name
            usedNames.insert(name)
        }
        let manifest = VaultManifest(envelope: envelope, files: manifestFiles)
        let data = try CloudSyncCodec.encode(manifest)
        let manifestURL = targetFolder.appendingPathComponent(Self.manifestName)
        try writeData(data, to: manifestURL, replacing: fileManager.fileExists(atPath: manifestURL.path))
        try writeReadableTextFiles(for: recordingPayload.record, folder: targetFolder)
        for item in items where item.folder != targetFolder {
            removeIfExists(item.folder)
        }
        return Resolved(envelope: envelope, payload: payload, files: manifestFiles, folderURL: targetFolder,
                        version: CloudSyncCodec.digest(data), data: data, mtime: Date())
    }

    private func mergeFolderContents(from source: URL, to target: URL) throws {
        let contents = (try? fileManager.contentsOfDirectory(at: source, includingPropertiesForKeys: nil)) ?? []
        for url in contents where url.lastPathComponent != Self.manifestName {
            let dest = target.appendingPathComponent(url.lastPathComponent)
            if !fileManager.fileExists(atPath: dest.path) {
                try? fileManager.moveItem(at: url, to: dest)
            }
        }
    }

    private func readManifests(in folder: URL) throws -> [(manifest: VaultManifest, version: String, data: Data, mtime: Date)] {
        let names = (try? fileManager.contentsOfDirectory(atPath: folder.path)) ?? []
        var result: [(VaultManifest, String, Data, Date)] = []
        for name in names where name.hasPrefix(Self.manifestPrefix) && name.hasSuffix(".json") {
            let url = folder.appendingPathComponent(name)
            guard let data = try? readIfExists(url),
                  let manifest = try? CloudSyncCodec.decode(VaultManifest.self, from: data),
                  manifest.schemaVersion == 1,
                  (try? manifest.envelope.validate()) != nil,
                  !manifest.envelope.deleted else { continue }
            let mtime = (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            result.append((manifest, CloudSyncCodec.digest(data), data, mtime))
        }
        return result
    }

    // MARK: - 可读文件名

    private struct DesiredFile {
        var file: LANSyncFile
        var name: String
    }

    private func desiredFiles(for record: LANSyncRecord) -> [DesiredFile] {
        var result: [DesiredFile] = []
        let audioCount = record.audio.count
        for (index, file) in record.audio.enumerated() {
            let base = audioCount == 1 ? "录音" : String(format: "录音-%02d", index + 1)
            result.append(DesiredFile(file: file, name: base + Self.safeExtension(for: file)))
        }
        for (index, event) in record.photoEvents.enumerated() {
            guard let photo = event.photo else { continue }
            result.append(DesiredFile(file: photo, name: String(format: "照片-%02d", index + 1) + Self.safeExtension(for: photo)))
        }
        if result.isEmpty && record.audioRemoved != true {
            // 没有附件但也没有 audioRemoved 的异常记录：保持清单为空，不阻塞文本同步。
        }
        return result
    }

    private static func safeExtension(for file: LANSyncFile) -> String {
        let last = file.components.last ?? ""
        let ext = (last as NSString).pathExtension.lowercased()
        let allowed = CharacterSet.alphanumerics
        let cleaned = String(ext.unicodeScalars.filter { allowed.contains($0) }.prefix(8))
        return cleaned.isEmpty ? "" : "." + cleaned
    }

    private static func uniqueName(base: String, used: Set<String>) -> String {
        let ext = (base as NSString).pathExtension
        let stem = ext.isEmpty ? base : String(base.dropLast(ext.count + 1))
        var index = 2
        while true {
            let candidate = ext.isEmpty ? "\(stem)-\(index)" : "\(stem)-\(index).\(ext)"
            if !used.contains(candidate) { return candidate }
            index += 1
        }
    }

    // MARK: - 目录与文本

    private func ensureHiddenLayout() throws {
        for directory in [hiddenRoot, tombstonesDirectory, groupsDirectory] {
            var isDirectory: ObjCBool = false
            if fileManager.fileExists(atPath: directory.path, isDirectory: &isDirectory) {
                if !isDirectory.boolValue { throw CloudSyncError.transport("folder_layout_conflict") }
                continue
            }
            do { try fileManager.createDirectory(at: directory, withIntermediateDirectories: true) }
            catch { throw CloudSyncError.transport("folder_create_failed") }
        }
    }

    private func recordingFolderList() throws -> [URL] {
        let months = try fileManager.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isDirectoryKey],
                                                         options: [.skipsHiddenFiles])
        var result: [URL] = []
        for month in months {
            guard month.lastPathComponent.range(of: #"^\d{4}-\d{2}$"#, options: .regularExpression) != nil else { continue }
            let folders = (try? fileManager.contentsOfDirectory(at: month, includingPropertiesForKeys: [.isDirectoryKey],
                                                                 options: [.skipsHiddenFiles])) ?? []
            result.append(contentsOf: folders.filter { $0.lastPathComponent.hasPrefix("20") })
        }
        return result
    }

    private func recordingFolders(for id: UUID) throws -> [URL] {
        let prefix = " [\(String(id.uuidString.lowercased().prefix(8)))]"
        var result: [URL] = []
        for folder in try recordingFolderList() {
            if folder.lastPathComponent.lowercased().hasSuffix(prefix) {
                result.append(folder)
                continue
            }
            let manifestURL = folder.appendingPathComponent(Self.manifestName)
            if fileManager.fileExists(atPath: manifestURL.path), !isMaterialized(manifestURL) { continue }
            if let data = try? readIfExists(manifestURL),
               let manifest = try? CloudSyncCodec.decode(VaultManifest.self, from: data),
               manifest.envelope.entityID == id {
                result.append(folder)
            }
        }
        return result
    }

    private func folderURL(for record: LANSyncRecord) throws -> URL {
        let calendar = Calendar(identifier: .gregorian)
        let date = record.createdAt
        let comps = calendar.dateComponents([.year, .month, .day], from: date)
        let month = String(format: "%04d-%02d", comps.year ?? 1970, comps.month ?? 1)
        let day = String(format: "%04d-%02d-%02d", comps.year ?? 1970, comps.month ?? 1, comps.day ?? 1)
        let title = Self.sanitizedTitle(record.title)
        let suffix = " [\(String(record.id.uuidString.lowercased().prefix(8)))]"
        let folder = root.appendingPathComponent(month, isDirectory: true)
            .appendingPathComponent(day + " " + title + suffix, isDirectory: true)
        return folder
    }

    private func folderURL(for envelope: CloudSyncEnvelope) throws -> URL? {
        guard !envelope.deleted, case .recording(let payload)? = try envelope.decodedPayload() else { return nil }
        return try folderURL(for: payload.record)
    }

    private func folderName(for envelope: CloudSyncEnvelope) -> String? {
        guard let url = try? folderURL(for: envelope) else { return nil }
        return url.lastPathComponent
    }

    private static func sanitizedTitle(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let invalid = CharacterSet(charactersIn: "/\\:*?\"<>|\n\r\t")
        let replaced = trimmed.unicodeScalars.map { invalid.contains($0) ? "-" : String($0) }.joined()
        let collapsed = replaced.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        let usable = collapsed.isEmpty ? "未命名录音" : collapsed
        return String(usable.prefix(60)).trimmingCharacters(in: .whitespaces)
    }

    private func writeReadableTextFiles(for record: LANSyncRecord, folder: URL) throws {
        let transcript = Self.transcriptMarkdown(for: record)
        let transcriptURL = folder.appendingPathComponent("转写.md")
        try writeData(Data(transcript.utf8), to: transcriptURL, replacing: fileManager.fileExists(atPath: transcriptURL.path))

        let summaryURL = folder.appendingPathComponent("总结.md")
        if let summary = record.summary?.trimmingCharacters(in: .whitespacesAndNewlines), !summary.isEmpty {
            try writeData(Data(summary.utf8), to: summaryURL, replacing: fileManager.fileExists(atPath: summaryURL.path))
        } else {
            removeIfExists(summaryURL)
        }
    }

    private static func transcriptMarkdown(for record: LANSyncRecord) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        var lines: [String] = []
        lines.append("# \(record.title)")
        lines.append("")
        lines.append("- 录音时间：\(formatter.string(from: record.createdAt))")
        lines.append("- 时长：\(durationString(record.durationMs))")
        lines.append("")
        if record.paragraphs.isEmpty {
            lines.append("（暂无转写内容）")
        } else {
            for paragraph in record.paragraphs {
                var prefix = ""
                if let start = paragraph.startMs, start >= 0 {
                    prefix += "[\(timestamp(start))] "
                }
                if let speaker = paragraph.speaker?.trimmingCharacters(in: .whitespacesAndNewlines), !speaker.isEmpty {
                    prefix += "\(speaker)："
                }
                lines.append(prefix + paragraph.text)
            }
        }
        return lines.joined(separator: "\n") + "\n"
    }

    private static func durationString(_ ms: Int) -> String {
        let total = max(0, ms / 1000)
        let h = total / 3600, m = (total % 3600) / 60, s = total % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%02d:%02d", m, s)
    }

    private static func timestamp(_ ms: Int) -> String {
        let total = max(0, ms / 1000)
        let h = total / 3600, m = (total % 3600) / 60, s = total % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%02d:%02d", m, s)
    }

    // MARK: - 旧版布局迁移

    private func migrateLegacyLayoutIfNeeded() throws {
        let legacyMarker = root.appendingPathComponent(".talktuck-sync.json")
        let legacyEntities = root.appendingPathComponent("entities", isDirectory: true)
        let legacyAttachments = root.appendingPathComponent("attachments", isDirectory: true)
        let hasEntities = fileManager.fileExists(atPath: legacyEntities.path)
        let hasAttachments = fileManager.fileExists(atPath: legacyAttachments.path)
        let hasMarker = fileManager.fileExists(atPath: legacyMarker.path)
        guard hasEntities || hasAttachments || hasMarker else { return }
        guard hasEntities else {
            // 只剩旧标记或空附件目录：直接清理。
            removeIfExists(legacyAttachments)
            removeIfExists(legacyMarker)
            return
        }

        let entityURLs = try listJSONFiles(in: legacyEntities)
        var migratedAll = true
        var movedAttachments: [String: URL] = [:]

        for url in entityURLs {
            guard let data = try? readIfExists(url),
                  let envelope = try? CloudSyncCodec.decode(CloudSyncEnvelope.self, from: data),
                  (try? envelope.validate()) != nil else { continue }
            if envelope.deleted {
                let tombstone = tombstonesDirectory.appendingPathComponent(Self.entityFileName(kind: envelope.kind, id: envelope.entityID))
                if !fileManager.fileExists(atPath: tombstone.path) {
                    try writeData(try CloudSyncCodec.encode(envelope), to: tombstone, replacing: false)
                }
                continue
            }
            if envelope.kind == .group {
                let groupURL = groupsDirectory.appendingPathComponent(Self.entityFileName(kind: .group, id: envelope.entityID))
                if !fileManager.fileExists(atPath: groupURL.path) {
                    try writeData(data, to: groupURL, replacing: false)
                }
                continue
            }
            guard case .recording(let payload)? = try envelope.decodedPayload() else { continue }
            let record = payload.record
            let targetFolder = try folderURL(for: record)
            let manifestURL = targetFolder.appendingPathComponent(Self.manifestName)
            if fileManager.fileExists(atPath: manifestURL.path) { continue }

            let desired = desiredFiles(for: record)
            var sourceURLs: [String: URL] = [:]
            var missing = false
            for item in desired {
                let sha = item.file.sha256.lowercased()
                if sourceURLs[sha] != nil { continue }
                let legacyURL = legacyAttachments.appendingPathComponent(item.file.sha256.lowercased())
                if let moved = movedAttachments[sha], fileManager.fileExists(atPath: moved.path) {
                    sourceURLs[sha] = moved
                } else if fileManager.fileExists(atPath: legacyURL.path) {
                    sourceURLs[sha] = legacyURL
                } else {
                    missing = true
                    break
                }
            }
            if missing {
                migratedAll = false
                continue
            }
            try fileManager.createDirectory(at: targetFolder, withIntermediateDirectories: true)
            var manifestFiles: [VaultFile] = []
            var installed: [String: String] = [:]
            var usedNames = Set<String>()
            for item in desired {
                let sha = item.file.sha256.lowercased()
                if installed[sha] != nil { continue }
                var name = item.name
                if usedNames.contains(name) { name = Self.uniqueName(base: item.name, used: usedNames) }
                let dest = targetFolder.appendingPathComponent(name)
                if let source = sourceURLs[sha], fileManager.fileExists(atPath: source.path) {
                    if source.path == legacyAttachments.appendingPathComponent(sha).path {
                        // 优先移动原附件，避免迁移过程中翻倍占用 iCloud 空间。
                        do {
                            if fileManager.fileExists(atPath: dest.path) { removeIfExists(dest) }
                            try moveFile(from: source, to: dest)
                            movedAttachments[sha] = dest
                        } catch {
                            try installFile(from: source, to: dest, expectedByteCount: item.file.byteCount)
                        }
                    } else {
                        try installFile(from: source, to: dest, expectedByteCount: item.file.byteCount)
                    }
                }
                let size = fileSize(at: dest) ?? item.file.byteCount
                manifestFiles.append(VaultFile(sha256: item.file.sha256, name: name, byteCount: size))
                installed[sha] = name
                usedNames.insert(name)
            }
            let manifest = VaultManifest(envelope: envelope, files: manifestFiles)
            let manifestData = try CloudSyncCodec.encode(manifest)
            try writeData(manifestData, to: manifestURL, replacing: false)
            try writeReadableTextFiles(for: record, folder: targetFolder)
        }

        // 只有全部实体都迁移成功才清理旧布局；部分失败时保留旧目录，下次继续。
        if migratedAll {
            removeIfExists(legacyEntities)
            removeIfExists(legacyAttachments)
            removeIfExists(legacyMarker)
        }
    }

    // MARK: - iCloud 占位下载

    private static let ubiquityResourceKeys: Set<URLResourceKey> = [
        .isUbiquitousItemKey,
        .ubiquitousItemDownloadingStatusKey,
        .ubiquitousItemIsDownloadingKey,
        .ubiquitousItemDownloadingErrorKey
    ]

    /// 判断 iCloud 占位文件是否已真实落到本机。非 iCloud 目录（局域网 Vault、测试临时目录）始终视为可用。
    private func downloadState(for url: URL) -> (isUbiquitous: Bool, isCurrent: Bool, isDownloading: Bool) {
        guard let values = try? url.resourceValues(forKeys: Self.ubiquityResourceKeys),
              values.isUbiquitousItem == true else { return (false, true, false) }
        if values.ubiquitousItemDownloadingError != nil { return (true, false, false) }
        return (true, values.ubiquitousItemDownloadingStatus == .current,
                values.ubiquitousItemIsDownloading == true)
    }

    private func isMaterialized(_ url: URL) -> Bool {
        let state = downloadState(for: url)
        return !state.isUbiquitous || state.isCurrent
    }

    private func requestDownloadIfNeeded(_ url: URL) {
        guard fileManager.fileExists(atPath: url.path) else { return }
        let state = downloadState(for: url)
        guard state.isUbiquitous, !state.isCurrent, !state.isDownloading else { return }
        let now = Date()
        if let last = downloadRequests[url.path], now.timeIntervalSince(last) < 15 { return }
        downloadRequests[url.path] = now
        if downloadRequests.count > 512 {
            downloadRequests = downloadRequests.filter { now.timeIntervalSince($0.value) < 120 }
        }
        try? fileManager.startDownloadingUbiquitousItem(at: url)
    }

    private func vaultMetadataURLs() -> [URL] {
        var urls: [URL] = []
        for folder in (try? recordingFolderList()) ?? [] {
            let names = (try? fileManager.contentsOfDirectory(atPath: folder.path)) ?? []
            for name in names where name.hasPrefix(Self.manifestPrefix) && name.hasSuffix(".json") {
                urls.append(folder.appendingPathComponent(name))
            }
        }
        for directory in [groupsDirectory, tombstonesDirectory] {
            let names = (try? fileManager.contentsOfDirectory(atPath: directory.path)) ?? []
            for name in names where name.lowercased().hasSuffix(".json") {
                urls.append(directory.appendingPathComponent(name))
            }
        }
        return urls
    }

    /// 只预取清单、分组与墓碑等元数据；音频由 fetchChanges 按有限预算分批下载，避免大批音频占满
    /// iCloud 下载队列后反而拖住清单读取。
    private func requestMetadataDownloads() {
        withAccess(root) {
            for url in vaultMetadataURLs() { requestDownloadIfNeeded(url) }
        }
    }

    /// 触发未落盘清单的下载并短暂等待；超时后由 scanAll 把这些实体逐条记入 pendingMetadata，
    /// 其余实体照常同步。未落盘的清单绝不会当成“不存在”去覆盖。
    private func waitForMetadataDownload(timeout: TimeInterval) async {
        let deadline = Date().addingTimeInterval(timeout)
        while true {
            let pending = withAccess(root) {
                vaultMetadataURLs().filter {
                    fileManager.fileExists(atPath: $0.path) && !isMaterialized($0)
                }
            }
            if pending.isEmpty { return }
            withAccess(root) {
                for url in pending { requestDownloadIfNeeded(url) }
            }
            if Task.isCancelled || Date() >= deadline { return }
            try? await Task.sleep(nanoseconds: 500_000_000)
        }
    }

    // MARK: - 文件操作

    private func listJSONFiles(in directory: URL) throws -> [URL] {
        guard fileManager.fileExists(atPath: directory.path) else { return [] }
        return try coordinateRead(directory) { url in
            try fileManager.contentsOfDirectory(at: url, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
                .filter { $0.pathExtension.lowercased() == "json" }
                .sorted { $0.lastPathComponent < $1.lastPathComponent }
        }
    }

    nonisolated static func entityFileName(kind: CloudSyncKind, id: UUID) -> String {
        kind.rawValue + "." + id.uuidString.lowercased() + ".json"
    }

    private func fileSize(at url: URL) -> Int64? {
        let values = try? url.resourceValues(forKeys: Set([URLResourceKey.fileSizeKey]))
        return values?.fileSize.map { Int64($0) }
    }

    private static func isValidDigest(_ value: String) -> Bool {
        value.count == 64 && value.allSatisfy(\.isHexDigit)
    }

    private func installFile(from source: URL, to destination: URL, expectedByteCount: Int64) throws {
        try withAccess(root) {
            let folder = destination.deletingLastPathComponent()
            if !fileManager.fileExists(atPath: folder.path) {
                try fileManager.createDirectory(at: folder, withIntermediateDirectories: true)
            }
            if configuration.hardLinkFiles {
                // 同一 APFS 卷内直接硬链接：中转目录与原文件共用同一份数据块；跨卷或失败时退回复制。
                if fileManager.fileExists(atPath: destination.path) { removeIfExists(destination) }
                if (try? fileManager.linkItem(at: source, to: destination)) != nil {
                    if let size = fileSize(at: destination), size == expectedByteCount { return }
                    removeIfExists(destination)
                }
            }
            let temporary = folder.appendingPathComponent(".incoming-" + UUID().uuidString.lowercased())
            defer { try? fileManager.removeItem(at: temporary) }
            try withAccess(source) {
                if fileManager.fileExists(atPath: destination.path) { removeIfExists(destination) }
                try fileManager.copyItem(at: source, to: temporary)
            }
            do { try fileManager.moveItem(at: temporary, to: destination) }
            catch {
                // 目标被其他进程创建时替换。
                if fileManager.fileExists(atPath: destination.path) {
                    removeIfExists(destination)
                    try fileManager.moveItem(at: temporary, to: destination)
                } else {
                    throw CloudSyncError.transport("attachment_write_failed")
                }
            }
        }
    }

    private func moveFile(from source: URL, to destination: URL) throws {
        try withAccess(root) {
            if source == destination { return }
            if fileManager.fileExists(atPath: destination.path) { removeIfExists(destination) }
            do { try fileManager.moveItem(at: source, to: destination) }
            catch { throw CloudSyncError.transport("file_move_failed") }
        }
    }

    private func moveDirectory(from source: URL, to destination: URL) throws {
        try withAccess(root) {
            if source == destination { return }
            let parent = destination.deletingLastPathComponent()
            if !fileManager.fileExists(atPath: parent.path) {
                try fileManager.createDirectory(at: parent, withIntermediateDirectories: true)
            }
            if fileManager.fileExists(atPath: destination.path) {
                // 目标目录已存在时不做覆盖，保留原目录让 resolve 阶段合并。
                return
            }
            do { try fileManager.moveItem(at: source, to: destination) }
            catch { throw CloudSyncError.transport("folder_move_failed") }
        }
    }

    private func withAccess<T>(_ url: URL, _ body: () throws -> T) rethrows -> T {
        let started = url.startAccessingSecurityScopedResource()
        defer { if started { url.stopAccessingSecurityScopedResource() } }
        return try body()
    }

    private func coordinateRead<T>(_ url: URL, _ body: (URL) throws -> T) throws -> T {
        var coordinatorError: NSError?
        var outcome: Result<T, Error>?
        NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &coordinatorError) { readURL in
            outcome = Result { try body(readURL) }
        }
        if coordinatorError != nil { throw CloudSyncError.transport("coordinate_read_failed") }
        guard let outcome else { throw CloudSyncError.transport("coordinate_read_failed") }
        return try outcome.get()
    }

    private func coordinateWrite<T>(_ url: URL, replacing: Bool, _ body: (URL) throws -> T) throws -> T {
        var coordinatorError: NSError?
        var outcome: Result<T, Error>?
        let options: NSFileCoordinator.WritingOptions = replacing ? [.forReplacing] : []
        NSFileCoordinator().coordinate(writingItemAt: url, options: options, error: &coordinatorError) { writeURL in
            outcome = Result { try body(writeURL) }
        }
        if coordinatorError != nil { throw CloudSyncError.transport("coordinate_write_failed") }
        guard let outcome else { throw CloudSyncError.transport("coordinate_write_failed") }
        return try outcome.get()
    }

    private func readIfExists(_ url: URL) throws -> Data? {
        try withAccess(url) {
            guard fileManager.fileExists(atPath: url.path) else { return nil }
            do {
                return try coordinateRead(url) { readURL in try Data(contentsOf: readURL) }
            } catch let error as CloudSyncError {
                throw error
            } catch {
                if fileManager.fileExists(atPath: url.path) { throw CloudSyncError.transport("read_failed") }
                return nil
            }
        }
    }

    @discardableResult
    private func writeData(_ data: Data, to url: URL, replacing: Bool) throws -> Data {
        try withAccess(url) {
            do {
                try coordinateWrite(url, replacing: replacing) { writeURL in
                    try data.write(to: writeURL, options: .atomic)
                }
                return data
            } catch let error as CloudSyncError {
                throw error
            } catch {
                throw CloudSyncError.transport("write_failed")
            }
        }
    }

    private func removeIfExists(_ url: URL) {
        withAccess(url) {
            guard fileManager.fileExists(atPath: url.path) else { return }
            var coordinatorError: NSError?
            NSFileCoordinator().coordinate(writingItemAt: url, options: .forDeleting, error: &coordinatorError) { writeURL in
                try? fileManager.removeItem(at: writeURL)
            }
        }
    }
}
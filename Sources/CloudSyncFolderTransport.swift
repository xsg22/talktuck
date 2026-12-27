import Foundation

/// 以“用户指定的文件夹”（通常是 iCloud Drive 里 iPhone 与 Mac 共同选作同步目录的文件夹）为介质的同步传输层。
///
/// 目录结构（两端一致，由本传输层独占维护）：
/// ```
/// <root>/.talktuck-sync.json              格式标记
/// <root>/entities/<kind>.<uuid>.json      每条实体一个 CloudSyncEnvelope（规范化 JSON）
/// <root>/attachments/<sha256>             内容寻址附件（音频、照片），只写一次，同 sha 同内容
/// ```
///
/// 并发与恢复策略：
/// - 所有读写都包在 `NSFileCoordinator` 里，避免与 iCloud Drive 同步守护进程抢占；
/// - 实体文件用「整文件原子替换 + 内容摘要作为记录版本」实现乐观并发：写入前比较现有文件摘要与期望版本，
///   不一致就返回冲突，由 `CloudSyncEngine` 做三方合并后重试；
/// - 两个设备离线同时写同一实体时，iCloud Drive 可能留下“冲突副本”文件（名字带 ` 2`、`conflicted copy` 等后缀）。
///   拉取时按文件名里的 `<kind>.<uuid>` 归并：与规范文件内容不同就用空基线三方合并（逐字段取较新），
///   把合并结果写回规范文件并清掉副本，不让任何一端的改动悄悄丢失；
/// - 附件按内容寻址天然去重；只有确认没有任何实体再引用时才删除旧附件；
/// - 文件被外部删掉只在拉取时报告 `deletedKeys`，由引擎清账本、下一轮本地重传，不做破坏性推断。
final class CloudSyncFolderTransport: CloudSyncTransport {
    struct Configuration {
        /// 同步目录（例如 iCloud Drive 里的 `TalkTuck` 文件夹）。
        var root: URL
        /// 目录不存在时是否自动创建：macOS 手填路径可自动建立；iOS 文件选择器选到的目录一定已存在。
        var createIfMissing: Bool
        /// 可选：本机记录「文件夹里出现过的实体文件名」的小状态文件（例如放在账本同目录）。
        /// 用来发现“上次拉取之后才写入、随后又被外部删掉”的实体文件；不传时只能依赖游标里的记录。
        var stateFile: URL?

        init(root: URL, createIfMissing: Bool = true, stateFile: URL? = nil) {
            self.root = root
            self.createIfMissing = createIfMissing
            self.stateFile = stateFile
        }
    }

    private struct LocalState: Codable {
        var knownEntities: [String]
    }

    private struct Token: Codable {
        var schemaVersion: Int
        /// 规范实体文件名 → 上次拉取时的文件指纹。
        var files: [String: FileStamp]
    }

    private struct FileStamp: Codable, Equatable {
        var mtimeMs: Int64
        var size: Int64
    }

    private struct Marker: Codable {
        var format: String
        var schemaVersion: Int
    }

    private struct ResolvedEntity {
        var envelope: CloudSyncEnvelope
        var version: String
        var stamp: FileStamp
    }

    private struct MergedHeads {
        var envelope: CloudSyncEnvelope
        var payload: CloudSyncPayload?
    }

    private let configuration: Configuration
    private let fileManager: FileManager

    var root: URL { configuration.root }
    private var entitiesDirectory: URL { root.appendingPathComponent("entities", isDirectory: true) }
    private var attachmentsDirectory: URL { root.appendingPathComponent("attachments", isDirectory: true) }

    init(configuration: Configuration, fileManager: FileManager = .default) {
        self.configuration = configuration
        self.fileManager = fileManager
    }

    // MARK: - 命名约定

    static func entityFileName(kind: CloudSyncKind, id: UUID) -> String {
        kind.rawValue + "." + id.uuidString.lowercased() + ".json"
    }

    /// 从实体文件名解析 (kind, id)：规范名是 `<kind>.<uuid>.json`；iCloud 冲突副本会多出 ` 2`、` (conflicted copy)` 等后缀，只取开头 36 位 UUID。
    static func entityIdentity(fromFileName name: String) -> (kind: CloudSyncKind, id: UUID)? {
        guard name.lowercased().hasSuffix(".json") else { return nil }
        let stem = String(name.dropLast(5))
        guard let dot = stem.firstIndex(of: ".") else { return nil }
        guard let kind = CloudSyncKind(rawValue: String(stem[..<dot]).lowercased()) else { return nil }
        let remainder = stem[stem.index(after: dot)...]
        guard remainder.count >= 36 else { return nil }
        let candidate = String(remainder.prefix(36))
        guard let id = UUID(uuidString: candidate) else { return nil }
        return (kind, id)
    }

    private static func isValidDigest(_ value: String) -> Bool {
        value.count == 64 && value.allSatisfy(\.isHexDigit)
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
            guard fileManager.isWritableFile(atPath: root.path) else { throw CloudSyncError.transport("folder_not_writable") }
            try ensureLayout()
            let markerURL = root.appendingPathComponent(".talktuck-sync.json")
            if !fileManager.fileExists(atPath: markerURL.path) {
                let marker = try CloudSyncCodec.encode(Marker(format: "talktuck-folder-sync", schemaVersion: 1))
                _ = try? writeData(marker, to: markerURL, replacing: false)
            }
        }
    }

    func fetchChanges(since token: Data?) async throws -> CloudSyncFetchResult {
        try withAccess(root) {
            try ensureLayout()
            let previous = token.flatMap { try? CloudSyncCodec.decode(Token.self, from: $0) }
            let urls = try listEntities()
            var groups: [String: [URL]] = [:]
            for url in urls {
                guard let identity = Self.entityIdentity(fromFileName: url.lastPathComponent) else { continue }
                let canonical = Self.entityFileName(kind: identity.kind, id: identity.id)
                groups[canonical, default: []].append(url)
            }

            var nextToken: [String: FileStamp] = [:]
            var envelopes: [CloudSyncFetchedEnvelope] = []
            for canonical in groups.keys.sorted() {
                guard let files = groups[canonical],
                      let resolved = try resolveEntityGroup(canonicalName: canonical, files: files) else { continue }
                nextToken[canonical] = resolved.stamp
                if let old = previous?.files[canonical], old == resolved.stamp { continue }
                let envelope = resolved.envelope
                envelopes.append(CloudSyncFetchedEnvelope(envelope: envelope, payload: try? envelope.decodedPayload(), files: [],
                                                          recordVersion: Data(resolved.version.utf8)))
            }

            // 被外部删掉的文件：对比「上次游标 + 本机记录过的实体文件名」与文件夹现状；只报告文件确实不在了的实体。
            let presentNames = Set(groups.keys)
            let previousNames = previous.map { Set($0.files.keys) } ?? []
            let knownBefore = previousNames.union(readLocalState().knownEntities)
            writeLocalState(LocalState(knownEntities: presentNames.sorted()))
            var deletedKeys: [String] = []
            for name in knownBefore.subtracting(presentNames) {
                if let identity = Self.entityIdentity(fromFileName: name) {
                    deletedKeys.append(CloudSyncEnvelope.key(identity.kind, identity.id))
                }
            }
            let tokenData = try CloudSyncCodec.encode(Token(schemaVersion: 1, files: nextToken))
            return CloudSyncFetchResult(envelopes: envelopes, deletedKeys: deletedKeys.sorted(), token: tokenData)
        }
    }

    func downloadAttachments(digests: [String]) async throws -> [CloudSyncAssetFile] {
        try withAccess(root) {
            var files: [CloudSyncAssetFile] = []
            for raw in digests {
                let sha = raw.lowercased()
                guard Self.isValidDigest(sha), let file = attachmentFile(sha) else {
                    throw CloudSyncError.transport("attachment_missing")
                }
                files.append(file)
            }
            return files
        }
    }

    func save(_ request: CloudSyncSaveRequest) async throws -> CloudSyncSaveResult {
        try withAccess(root) {
            let envelope = request.envelope
            try envelope.validate()
            try ensureLayout()
            for file in request.uploadFiles { try installAttachment(file) }

            let entityURL = entitiesDirectory.appendingPathComponent(Self.entityFileName(kind: envelope.kind, id: envelope.entityID))
            let existing = try readIfExists(entityURL)
            if let existing {
                guard let existingEnvelope = try? CloudSyncCodec.decode(CloudSyncEnvelope.self, from: existing),
                      (try? existingEnvelope.validate()) != nil else {
                    throw CloudSyncError.transport("entity_unreadable")
                }
                let currentVersion = Data(CloudSyncCodec.digest(existing).utf8)
                if currentVersion != request.expectedVersion {
                    // 别的设备已经改过这条实体：把当前内容交给引擎合并后重试。
                    let payload = try existingEnvelope.decodedPayload()
                    let needed = CloudSyncCodec.assetDigests(payload).filter { !request.knownDigests.contains($0) }
                    var files: [CloudSyncAssetFile] = []
                    for sha in needed {
                        if let file = attachmentFile(sha) { files.append(file) }
                    }
                    return .conflict(CloudSyncConflict(envelope: existingEnvelope, payload: payload, files: files,
                                                       recordVersion: currentVersion))
                }
            }
            // 到达这里：文件夹里没有这条实体（新建，或被外部删掉后重建），或现有内容正是期望版本。
            let data = try CloudSyncCodec.encode(envelope)
            try writeData(data, to: entityURL, replacing: existing != nil)
            rememberEntityFile(entityURL.lastPathComponent)

            if !request.deleteAttachmentDigests.isEmpty {
                // 只有确认其他实体都不再引用这个 sha 时才删除附件（同一份音频可能被多条录音引用）。
                if let referenced = referencedAttachmentDigests(excludingFileName: entityURL.lastPathComponent) {
                    for raw in request.deleteAttachmentDigests {
                        let sha = raw.lowercased()
                        guard Self.isValidDigest(sha), !referenced.contains(sha) else { continue }
                        removeIfExists(attachmentsDirectory.appendingPathComponent(sha))
                    }
                }
            }
            return .saved(recordVersion: Data(CloudSyncCodec.digest(data).utf8))
        }
    }

    // MARK: - 本机状态

    private func readLocalState() -> LocalState {
        guard let url = configuration.stateFile, let data = try? Data(contentsOf: url),
              let state = try? JSONDecoder().decode(LocalState.self, from: data) else {
            return LocalState(knownEntities: [])
        }
        return state
    }

    private func writeLocalState(_ state: LocalState) {
        guard let url = configuration.stateFile, let data = try? JSONEncoder().encode(state) else { return }
        try? fileManager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
    }

    private func rememberEntityFile(_ name: String) {
        guard configuration.stateFile != nil else { return }
        var state = readLocalState()
        guard !state.knownEntities.contains(name) else { return }
        state.knownEntities.append(name)
        state.knownEntities.sort()
        writeLocalState(state)
    }

    // MARK: - 布局与文件操作

    private func ensureLayout() throws {
        for directory in [entitiesDirectory, attachmentsDirectory] {
            var isDirectory: ObjCBool = false
            if fileManager.fileExists(atPath: directory.path, isDirectory: &isDirectory) {
                if !isDirectory.boolValue { throw CloudSyncError.transport("folder_layout_conflict") }
                continue
            }
            do { try fileManager.createDirectory(at: directory, withIntermediateDirectories: true) }
            catch { throw CloudSyncError.transport("folder_create_failed") }
        }
    }

    private func listEntities() throws -> [URL] {
        try coordinateRead(entitiesDirectory) { directory in
            try fileManager.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
        }
    }

    private func attachmentFile(_ sha: String) -> CloudSyncAssetFile? {
        let url = attachmentsDirectory.appendingPathComponent(sha)
        return withAccess(url) {
            guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                  values.isRegularFile == true, let size = values.fileSize else { return nil }
            return CloudSyncAssetFile(sha256: sha, byteCount: Int64(size), fileURL: url)
        }
    }

    private func installAttachment(_ file: CloudSyncAssetFile) throws {
        let sha = file.sha256.lowercased()
        guard Self.isValidDigest(sha) else { throw CloudSyncError.invalidEnvelope("asset_digest") }
        let destination = attachmentsDirectory.appendingPathComponent(sha)
        try withAccess(root) {
            if let existing = try? destination.resourceValues(forKeys: [.fileSizeKey]).fileSize, Int64(existing) == file.byteCount {
                return
            }
            let temporary = attachmentsDirectory.appendingPathComponent(".incoming-" + UUID().uuidString.lowercased())
            defer { try? fileManager.removeItem(at: temporary) }
            do {
                try withAccess(file.fileURL) {
                    try fileManager.copyItem(at: file.fileURL, to: temporary)
                }
                let replacing = fileManager.fileExists(atPath: destination.path)
                try coordinateWrite(destination, replacing: replacing) { writeURL in
                    if fileManager.fileExists(atPath: writeURL.path) {
                        _ = try fileManager.replaceItemAt(writeURL, withItemAt: temporary)
                    } else {
                        try fileManager.moveItem(at: temporary, to: writeURL)
                    }
                }
            } catch let error as CloudSyncError {
                throw error
            } catch {
                throw CloudSyncError.transport("attachment_write_failed")
            }
        }
    }

    /// 扫描其余实体文件，返回仍被引用的附件摘要；只要有一个实体文件读不出来就返回 nil（宁可不删）。
    private func referencedAttachmentDigests(excludingFileName: String) -> Set<String>? {
        guard let urls = try? listEntities() else { return nil }
        var referenced = Set<String>()
        for url in urls where url.lastPathComponent != excludingFileName {
            guard let data = try? readIfExists(url),
                  let envelope = try? CloudSyncCodec.decode(CloudSyncEnvelope.self, from: data) else { return nil }
            guard let payload = try? envelope.decodedPayload() else {
                if envelope.deleted { continue }
                return nil
            }
            referenced.formUnion(CloudSyncCodec.assetDigests(payload))
        }
        return referenced
    }

    private func stamp(of url: URL) -> FileStamp? {
        withAccess(url) {
            guard let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey]),
                  let date = values.contentModificationDate, let size = values.fileSize else { return nil }
            return FileStamp(mtimeMs: Int64((date.timeIntervalSince1970 * 1000).rounded()), size: Int64(size))
        }
    }

    // MARK: - iCloud 冲突副本归并

    /// 读取同一实体的规范文件与可能存在的 iCloud 冲突副本，必要时把副本并入规范文件并清理副本。
    /// 全部文件都损坏时返回 nil（本轮跳过、不推进游标，下次重试）。
    private func resolveEntityGroup(canonicalName: String, files: [URL]) throws -> ResolvedEntity? {
        let canonicalURL = entitiesDirectory.appendingPathComponent(canonicalName)
        let extraURLs = files.filter { $0.lastPathComponent != canonicalName }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }

        var canonicalEnvelope: CloudSyncEnvelope?
        var canonicalData: Data?
        if let url = files.first(where: { $0.lastPathComponent == canonicalName }),
           let data = try? readIfExists(url),
           let envelope = try? CloudSyncCodec.decode(CloudSyncEnvelope.self, from: data),
           (try? envelope.validate()) != nil,
           Self.entityFileName(kind: envelope.kind, id: envelope.entityID) == canonicalName {
            canonicalEnvelope = envelope
            canonicalData = data
        }

        var extras: [(url: URL, envelope: CloudSyncEnvelope)] = []
        for url in extraURLs {
            guard let data = try? readIfExists(url),
                  let envelope = try? CloudSyncCodec.decode(CloudSyncEnvelope.self, from: data),
                  (try? envelope.validate()) != nil,
                  Self.entityFileName(kind: envelope.kind, id: envelope.entityID) == canonicalName else { continue }
            extras.append((url, envelope))
        }

        guard let canonical = canonicalEnvelope else {
            guard let first = extras.first else { return nil }
            // 规范文件缺失或损坏：以副本为起点收敛后写回规范文件。
            var envelope = first.envelope
            var payload = try? envelope.decodedPayload()
            for extra in extras.dropFirst() {
                guard let merged = try? mergeHeads(local: envelope, localPayload: payload, remote: extra.envelope) else { continue }
                envelope = merged.envelope
                payload = merged.payload
            }
            let data = try CloudSyncCodec.encode(envelope)
            try writeData(data, to: canonicalURL, replacing: fileManager.fileExists(atPath: canonicalURL.path))
            for extra in extras { removeIfExists(extra.url) }
            guard let stamp = stamp(of: canonicalURL) else { throw CloudSyncError.transport("read_failed") }
            return ResolvedEntity(envelope: envelope, version: CloudSyncCodec.digest(data), stamp: stamp)
        }

        guard !extras.isEmpty else {
            var data = canonicalData
            if data == nil { data = try CloudSyncCodec.encode(canonical) }
            let fallback = FileStamp(mtimeMs: 0, size: Int64(data?.count ?? 0))
            return ResolvedEntity(envelope: canonical, version: CloudSyncCodec.digest(data ?? Data()),
                                  stamp: stamp(of: canonicalURL) ?? fallback)
        }

        // 有冲突副本：与规范文件逐条做“空基线”三方合并（每字段按时间取新），结果写回规范文件后清掉副本。
        var envelope = canonical
        var payload = try? envelope.decodedPayload()
        var changed = false
        var consumed: [URL] = []
        for extra in extras {
            if extra.envelope == envelope { consumed.append(extra.url); continue }
            guard let merged = try? mergeHeads(local: envelope, localPayload: payload, remote: extra.envelope) else { continue }
            envelope = merged.envelope
            payload = merged.payload
            changed = true
            consumed.append(extra.url)
        }
        var versionData = canonicalData
        if versionData == nil { versionData = try CloudSyncCodec.encode(envelope) }
        if changed {
            let data = try CloudSyncCodec.encode(envelope)
            try writeData(data, to: canonicalURL, replacing: true)
            versionData = data
        }
        for url in consumed { removeIfExists(url) }
        guard let stamp = stamp(of: canonicalURL) else { throw CloudSyncError.transport("read_failed") }
        return ResolvedEntity(envelope: envelope, version: CloudSyncCodec.digest(versionData ?? Data()), stamp: stamp)
    }

    private func mergeHeads(local: CloudSyncEnvelope, localPayload: CloudSyncPayload?,
                            remote: CloudSyncEnvelope) throws -> MergedHeads {
        let remotePayload = try remote.decodedPayload()
        let result = try CloudSyncMerge.merge(local: local, localPayload: localPayload,
                                              remote: remote, remotePayload: remotePayload, base: nil)
        return MergedHeads(envelope: result.envelope, payload: result.payload)
    }

    // MARK: - 协调读写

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
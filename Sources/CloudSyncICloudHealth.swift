import Foundation

/// iCloud 文件夹的上传健康问题。
///
/// iCloud 空间已满或上传失败时，本地写入仍然会成功；系统会把错误异步记录在
/// `URLResourceKey.ubiquitousItemUploadingErrorKey` 上，而不是让 FileManager 写入抛错。
/// 同步完成后要检查这个字段，避免把“本地已写入”误报成“已同步到 iCloud”。
enum CloudSyncICloudIssue: String, Equatable, Sendable {
    case storageFull = "icloud_storage_full"
    case uploadFailed = "icloud_upload_failed"

    var code: String { rawValue }
}

enum CloudSyncICloudHealth {
    private static let maxSampledRecordingFolders = 128
    private static let maxSampledFilesPerFolder = 8
    private static let maxSampledLegacyFiles = 16

    /// 采样检查当前可读 Vault 布局（`2026-xx/日期 标题 [id]/.talktuck.json`、音频、转写和总结），
    /// 同时保留少量旧版 `entities`/`attachments` 采样，覆盖旧布局迁移尚未完成的过渡期。
    /// 只遍历目录并按最近录音优先取样，避免每次同步都对全部附件做 iCloud 元数据查询。
    static func sampledURLs(at folderURL: URL) -> [URL] {
        let fileManager = FileManager.default
        var urls: [URL] = [folderURL]

        let hiddenRoot = folderURL.appendingPathComponent(".talktuck-sync", isDirectory: true)
        let groupsDirectory = hiddenRoot.appendingPathComponent("groups", isDirectory: true)
        let tombstonesDirectory = hiddenRoot.appendingPathComponent("tombstones", isDirectory: true)
        for directory in [hiddenRoot, groupsDirectory, tombstonesDirectory] {
            urls.append(directory)
            let entries = (try? fileManager.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil,
                                                                options: [])) ?? []
            urls.append(contentsOf: entries.prefix(maxSampledFilesPerFolder))
        }

        var recordingFolders: [URL] = []
        let months = (try? fileManager.contentsOfDirectory(at: folderURL, includingPropertiesForKeys: nil,
                                                           options: [.skipsHiddenFiles])) ?? []
        for month in months {
            guard month.lastPathComponent.range(of: #"^\d{4}-\d{2}$"#, options: .regularExpression) != nil else { continue }
            urls.append(month)
            let folders = (try? fileManager.contentsOfDirectory(at: month, includingPropertiesForKeys: nil,
                                                                options: [.skipsHiddenFiles])) ?? []
            recordingFolders.append(contentsOf: folders.filter { $0.lastPathComponent.hasPrefix("20") })
        }
        // 目录名以日期开头，倒序优先检查最新录音；超过上限时仍能覆盖近期写入失败的附件。
        recordingFolders.sort { $0.path > $1.path }
        for folder in recordingFolders.prefix(maxSampledRecordingFolders) {
            urls.append(folder)
            let entries = (try? fileManager.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil,
                                                                options: [])) ?? []
            // 保证清单和音频优先被检查到；同目录文本/照片只在还有采样名额时追加。
            let ordered = entries.sorted { lhs, rhs in
                func rank(_ name: String) -> Int {
                    if name == ".talktuck.json" { return 0 }
                    if name.hasSuffix(".m4a") { return 1 }
                    return 2
                }
                let left = rank(lhs.lastPathComponent), right = rank(rhs.lastPathComponent)
                if left != right { return left < right }
                return lhs.lastPathComponent < rhs.lastPathComponent
            }
            urls.append(contentsOf: ordered.prefix(maxSampledFilesPerFolder))
        }

        // 旧版布局：迁移过程中仍有少量旧实体/附件可能还没传完。
        let legacyDirectories = [
            folderURL.appendingPathComponent("entities", isDirectory: true),
            folderURL.appendingPathComponent("attachments", isDirectory: true),
        ]
        for directory in legacyDirectories {
            var isDirectory: ObjCBool = false
            guard fileManager.fileExists(atPath: directory.path, isDirectory: &isDirectory), isDirectory.boolValue else { continue }
            urls.append(directory)
            let entries = (try? fileManager.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil,
                                                                options: [])) ?? []
            urls.append(contentsOf: entries.prefix(maxSampledLegacyFiles))
        }

        var seen = Set<String>()
        return urls.filter { seen.insert($0.standardizedFileURL.path).inserted }
    }

    /// 同时适用于 App 的 iCloud Documents 容器和 iCloud 云盘里的普通文件夹。
    static func issue(at folderURL: URL) -> CloudSyncICloudIssue? {
        let started = folderURL.startAccessingSecurityScopedResource()
        defer { if started { folderURL.stopAccessingSecurityScopedResource() } }

        let urls = sampledURLs(at: folderURL)
        var sawUploadFailure = false
        for url in urls {
            let values = try? url.resourceValues(forKeys: [
                .isUbiquitousItemKey, .ubiquitousItemIsUploadedKey, .ubiquitousItemUploadingErrorKey
            ])
            // 已上传或已不是 iCloud 项时，旧的上传错误（如空间满 4354）可能短暂残留；
            // 只把仍未上传、仍带错误的项当作当前问题，避免清出空间后页面一直卡在“已满”。
            guard let values,
                  values.isUbiquitousItem == true,
                  values.ubiquitousItemIsUploaded != true,
                  let error = values.ubiquitousItemUploadingError else { continue }
            if isQuotaError(error) { return .storageFull }
            sawUploadFailure = true
        }
        return sawUploadFailure ? .uploadFailed : nil
    }

    static func issueAsync(at folderURL: URL) async -> CloudSyncICloudIssue? {
        await Task.detached(priority: .utility) { issue(at: folderURL) }.value
    }

    /// 识别 iCloud 空间不足相关的错误码，覆盖 ubiquity、FileProvider 和 CloudKit 三种来源。
    static func isQuotaError(_ error: Error) -> Bool {
        let ns = error as NSError
        if ns.domain == NSCocoaErrorDomain && (ns.code == 4354 || ns.code == NSFileWriteOutOfSpaceError) {
            return true // NSUbiquitousFileNotUploadedDueToQuotaError
        }
        if ns.domain == "NSFileProviderErrorDomain" && ns.code == -1003 {
            return true // NSFileProviderErrorInsufficientQuota
        }
        if ns.domain == "CKErrorDomain" && ns.code == 25 {
            return true // CKErrorQuotaExceeded
        }
        if let underlying = ns.userInfo[NSUnderlyingErrorKey] as? Error, isQuotaError(underlying) {
            return true
        }
        return false
    }
}
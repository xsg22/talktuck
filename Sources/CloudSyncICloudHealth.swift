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
    /// 采样检查文件夹根目录、`entities` 目录及少量实体与附件文件的上传错误（避免遍历全部附件）。
    /// 同时适用于 App 的 iCloud Documents 容器和 iCloud 云盘里的普通文件夹。
    static func issue(at folderURL: URL) -> CloudSyncICloudIssue? {
        let started = folderURL.startAccessingSecurityScopedResource()
        defer { if started { folderURL.stopAccessingSecurityScopedResource() } }

        let entitiesURL = folderURL.appendingPathComponent("entities", isDirectory: true)
        let attachmentsURL = folderURL.appendingPathComponent("attachments", isDirectory: true)
        var urls: [URL] = [folderURL, entitiesURL, attachmentsURL]
        if let entries = try? FileManager.default.contentsOfDirectory(at: entitiesURL, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) {
            urls.append(contentsOf: entries.prefix(64))
        }
        if let enumerator = FileManager.default.enumerator(at: attachmentsURL, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) {
            var sampled = 0
            while let url = enumerator.nextObject() as? URL, sampled < 16 {
                urls.append(url)
                sampled += 1
            }
        }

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

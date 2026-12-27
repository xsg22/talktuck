import CryptoKit
import Foundation

/// 模型文件完整性校验：大小一致后再算整文件 SHA-256，供辅助模型运行时与已安装模型核验使用。
/// 下载统一走 `ModelDownloadPlan`（双源测速、Range 断点续传、失败换源），旧的单源下载器已移除。
enum OptionalModelIntegrity {
    static func verify(_ url: URL, file: OptionalModelFile) throws -> Bool {
        guard FileManager.default.fileExists(atPath: url.path),
              (try FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value == file.bytes else { return false }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hash = SHA256()
        while let bytes = try handle.read(upToCount: 4 * 1024 * 1024), !bytes.isEmpty {
            try Task.checkCancellation()
            hash.update(data: bytes)
        }
        return hash.finalize().map { String(format: "%02x", $0) }.joined() == file.sha256
    }
}
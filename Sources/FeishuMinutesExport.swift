import AVFoundation
import Foundation

/// 飞书妙记只接受单个音视频文件。TalkTuck 的分段/追录录音可能导出为多个文件，这里按时间顺序合并后再上传。
enum FeishuMinutesAudio {
    static let maxBytes: Int64 = 6 * 1024 * 1024 * 1024
    static let maxDuration: TimeInterval = 6 * 60 * 60
    static let supportedExtensions: Set<String> = ["wav", "mp3", "m4a", "aac", "ogg", "wma", "amr"]
    private static let formatErrorMessage = "无法读取或转换录音格式；飞书妙记支持 WAV、MP3、M4A、AAC、OGG、WMA、AMR。"

    /// 上传前先按飞书妙记的公开限制做快速校验：时长 ≤ 6 小时，单文件直传时大小 ≤ 6 GB。
    /// 多条分段或需要转换格式的录音会在准备阶段转成 M4A，再对最终文件做一次完整校验。
    static func preflightIssue(audioURLs: [URL], duration: TimeInterval) -> String? {
        guard !audioURLs.isEmpty else { return "这条录音没有可上传的音频。" }
        var directUpload: (fileExtension: String, bytes: Int64)?
        if audioURLs.count == 1 {
            let url = audioURLs[0]
            let bytes = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
            directUpload = (url.pathExtension.lowercased(), Int64(bytes))
        }
        return preflightIssue(duration: duration, directUploadFile: directUpload)
    }

    static func preflightIssue(duration: TimeInterval, directUploadFile: (fileExtension: String, bytes: Int64)?) -> String? {
        if duration > maxDuration {
            return "录音时长超过飞书妙记支持的 6 小时上限，无法导出。"
        }
        if let directUploadFile, supportedExtensions.contains(directUploadFile.fileExtension.lowercased()),
           directUploadFile.bytes > maxBytes {
            return "录音文件超过飞书妙记支持的 6 GB 上限，无法导出。"
        }
        return nil
    }

    static func preparedFile(in exportedFolder: URL) async throws -> URL {
        let files = try FileManager.default.contentsOfDirectory(at: exportedFolder, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles])
            .filter { (try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        guard !files.isEmpty else { throw MCPError.message("这条录音没有可上传的音频。") }
        let output: URL
        if files.count == 1, supportedExtensions.contains(files[0].pathExtension.lowercased()) {
            output = files[0]
        } else {
            let destination = exportedFolder.appendingPathComponent("recording.m4a")
            do {
                try await mergeSequentially(files, to: destination)
            } catch {
                if files.count == 1 { throw MCPError.message(formatErrorMessage) }
                throw error
            }
            output = destination
        }
        try await validate(output)
        return output
    }

    private static func mergeSequentially(_ files: [URL], to destination: URL) async throws {
        if FileManager.default.fileExists(atPath: destination.path) { try FileManager.default.removeItem(at: destination) }
        let composition = AVMutableComposition()
        guard let target = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) else {
            throw MCPError.message("无法准备合并后的录音文件。")
        }
        var cursor = CMTime.zero
        for file in files {
            let asset = AVURLAsset(url: file)
            guard let source = try await asset.loadTracks(withMediaType: .audio).first else {
                throw MCPError.message("无法读取录音片段：\(file.lastPathComponent)。")
            }
            let range = try await source.load(.timeRange)
            guard range.duration.isValid, range.duration > .zero else {
                throw MCPError.message("录音片段没有有效时长：\(file.lastPathComponent)。")
            }
            try target.insertTimeRange(range, of: source, at: cursor)
            cursor = CMTimeAdd(cursor, range.duration)
        }
        guard let exporter = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetAppleM4A) else {
            throw MCPError.message("无法导出合并后的录音文件。")
        }
        exporter.outputURL = destination
        exporter.outputFileType = .m4a
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            exporter.exportAsynchronously { continuation.resume() }
        }
        guard exporter.status == .completed else {
            throw exporter.error ?? MCPError.message("录音片段合并未完成。")
        }
    }

    private static func validate(_ url: URL) async throws {
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard values.isRegularFile == true else { throw MCPError.message("这条录音没有可上传的音频。") }
        guard supportedExtensions.contains(url.pathExtension.lowercased()) else {
            throw MCPError.message(formatErrorMessage)
        }
        if let size = values.fileSize, Int64(size) > maxBytes {
            throw MCPError.message("录音文件超过飞书妙记支持的 6 GB 上限，无法导出。")
        }
        let asset = AVURLAsset(url: url)
        let duration = try await asset.load(.duration).seconds
        guard duration.isFinite, duration > 0 else { throw MCPError.message("录音没有有效时长，无法导出到飞书妙记。") }
        guard duration <= maxDuration else {
            throw MCPError.message("录音时长超过飞书妙记支持的 6 小时上限，无法导出。")
        }
    }
}

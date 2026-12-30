import Foundation
import AVFoundation

/// 精确截取一条录音的某个本地音频片段，输出为新的 M4A 文件，不修改原录音。
enum AgentClipExport {
    enum Failure: LocalizedError {
        case message(String)
        var errorDescription: String? { if case let .message(value) = self { return value }; return nil }
    }

    struct Result {
        let duration: TimeInterval
        let bytes: Int64
    }

    static func export(audioURL: URL, recordingID: UUID, start: TimeInterval, end: TimeInterval, outputURL: URL) async throws -> Result {
        let fm = FileManager.default
        let parent = outputURL.deletingLastPathComponent()
        guard fm.fileExists(atPath: parent.path) else { throw Failure.message("输出目录不存在：\(parent.path)") }
        guard !fm.fileExists(atPath: outputURL.path) else { throw Failure.message("输出文件已存在，不会覆盖：\(outputURL.path)") }
        guard fm.fileExists(atPath: audioURL.path) else { throw Failure.message("录音音频文件不存在。") }

        let sourceURL: URL
        if audioURL.lastPathComponent == "final.manifest.json" {
            let cacheRoot = try CanonicalAudioExport.defaultCacheRoot()
            sourceURL = try CanonicalAudioExport.prepare(manifestURL: audioURL, recordingID: recordingID, cacheRoot: cacheRoot)
        } else {
            sourceURL = audioURL
        }
        let asset = AVURLAsset(url: sourceURL)
        let duration = try await asset.load(.duration).seconds
        guard duration.isFinite, duration > 0 else { throw Failure.message("音频没有有效时长，无法截取。") }
        guard start.isFinite, start >= 0, start < duration else { throw Failure.message("片段起点超出音频范围。") }
        let clippedEnd = min(end, duration)
        guard clippedEnd > start else { throw Failure.message("片段终点必须晚于起点。") }

        let temporary = parent.appendingPathComponent(".talktuck-clip-" + UUID().uuidString + ".m4a")
        defer { try? fm.removeItem(at: temporary) }
        guard let exporter = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetAppleM4A) else {
            throw Failure.message("无法创建音频截取任务。")
        }
        exporter.outputURL = temporary
        exporter.outputFileType = .m4a
        exporter.timeRange = CMTimeRange(start: CMTime(seconds: start, preferredTimescale: 600),
                                         duration: CMTime(seconds: clippedEnd - start, preferredTimescale: 600))
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            exporter.exportAsynchronously { continuation.resume() }
        }
        guard exporter.status == .completed, fm.fileExists(atPath: temporary.path) else {
            throw Failure.message(exporter.error?.localizedDescription ?? "音频片段导出失败。")
        }
        try fm.moveItem(at: temporary, to: outputURL)
        let values = try outputURL.resourceValues(forKeys: [.fileSizeKey])
        return Result(duration: clippedEnd - start, bytes: Int64(values.fileSize ?? 0))
    }
}

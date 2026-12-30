import Foundation
import AVFoundation
import CryptoKit

/// Agent 导入失败的机器可读错误：code 供 Agent 判断，message 供人和日志阅读。
enum AgentImportError: LocalizedError {
    case code(String, String)
    var code: String { if case let .code(code, _) = self { return code }; return "import_failed" }
    var message: String { if case let .code(_, message) = self { return message }; return "" }
    var errorDescription: String? { message }
}

/// 本机导入辅助：流式哈希与视频抽音轨，不启动模型、不修改源文件。
enum AgentImportSupport {
    static func sha256(ofFile url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while autoreleasepool(invoking: { () -> Bool in
            let data = handle.readData(ofLength: 4 * 1024 * 1024)
            if data.isEmpty { return false }
            hasher.update(data: data)
            return true
        }) {}
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// 把视频的音轨导出为临时 m4a，沿用 TalkTuck 现有音频导入与转写管线。
    static func extractAudioTrack(from source: URL) async throws -> URL {
        let asset = AVURLAsset(url: source)
        let tracks = try await asset.loadTracks(withMediaType: .audio)
        guard !tracks.isEmpty else {
            throw AgentImportError.code("video_no_audio_track", "视频没有音轨：\(source.lastPathComponent)")
        }
        let duration = try await asset.load(.duration)
        guard duration.isValid, duration.seconds.isFinite, duration.seconds > 0 else {
            throw AgentImportError.code("audio_extraction_failed", "媒体时长无效：\(source.lastPathComponent)")
        }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("TalkTuckAgentImport", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let output = directory.appendingPathComponent(UUID().uuidString + ".m4a")
        guard let exporter = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetAppleM4A) else {
            throw AgentImportError.code("audio_extraction_failed", "无法创建音频导出任务。")
        }
        exporter.outputURL = output
        exporter.outputFileType = .m4a
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            exporter.exportAsynchronously { continuation.resume() }
        }
        guard exporter.status == .completed, FileManager.default.fileExists(atPath: output.path) else {
            try? FileManager.default.removeItem(at: output)
            throw AgentImportError.code("audio_extraction_failed", exporter.error?.localizedDescription ?? "音轨导出失败。")
        }
        return output
    }
}
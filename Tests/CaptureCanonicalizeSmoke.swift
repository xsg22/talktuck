import Foundation
import AVFoundation

/// 验证本机采集归档合并落库：稳定归档合并为单 m4a、转写/发言人/候选保留、
/// 归档目录清理、忙碌记录跳过、未定稿记录不处理。合成 PCM，不请求麦克风/屏幕权限。
@main struct CaptureCanonicalizeSmoke {
    @MainActor static func main() async throws {
        setbuf(stdout, nil)
        let root = URL(fileURLWithPath: CommandLine.arguments[1])
        let library = try MeetingLibrary(root: root.appendingPathComponent("Library"))
        let canonicalizer = CaptureAudioCanonicalizer.shared
        canonicalizer.attach(library: library)
        canonicalizer.isRecordBusy = { _ in false }

        func makeCaptureRecord(title: String) throws -> (MeetingRecord, UUID, String) {
            var record = MeetingRecord(title: title, text: "", status: .recording)
            record = try library.save(record)
            let session = UUID()
            let capture = library.directory(for: record.id).appendingPathComponent("Capture/" + session.uuidString)
            try FileManager.default.createDirectory(at: capture, withIntermediateDirectories: true)
            let sink = MeetingAudioSink(directory: capture, started: 1000, mode: .meeting,
                                        canonicalRecordingID: session) { _ in }
            let format = AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1)!
            let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 16_000)!
            buffer.frameLength = buffer.frameCapacity
            for index in 0..<Int(buffer.frameLength) {
                buffer.floatChannelData![0][index] = Float(sin(Double(index) * 2 * .pi * 440 / 16_000) * 0.2)
            }
            sink.appendMicrophone(buffer, at: 1000)
            sink.advance(to: 1001)
            let final = try sink.finishCanonical(duration: 1.0)
            _ = try library.importAudio(final, into: &record, recordingDuration: 1.0, captureSession: session)
            return (record, session, "capture_" + session.uuidString + ".aacarchive")
        }

        // 1) 未定稿（recorded + pending）不参与合并。
        let (pendingRecord, _, pendingName) = try makeCaptureRecord(title: "Pending fixture")
        check(CaptureAudioCanonicalizer.isStableCapture(pendingRecord) == false, "未定稿记录不应被视为稳定归档")
        canonicalizer.note(pendingRecord.id)
        try await Task.sleep(nanoseconds: 3_000_000_000)
        let stillPending = try library.load(pendingRecord.id)
        check(stillPending.audioFiles == [pendingName], "未定稿记录不应被合并")

        // 2) 定稿归档：合并落库并保留转写。
        var (record, session, captureName) = try makeCaptureRecord(title: "Stable fixture")
        record.status = .completed
        record.pendingAudioFiles = []
        record.text = "你好世界"
        record.transcriptParagraphs = [TranscriptParagraph(text: "你好世界", start: 0, end: 1.0,
            audioFile: captureName, speakerIDs: ["progressive-" + session.uuidString + ":0"], localStart: 0)]
        record.speakerNames = ["progressive-" + session.uuidString + ":0": "发言人 1"]
        record.originalRecognitionCandidates = [OriginalRecognitionCandidate(audioFile: captureName,
            start: 0, end: 1.0, original: "你好", selected: "你好世界")]
        record = try library.save(record)
        check(CaptureAudioCanonicalizer.isStableCapture(record), "定稿单文件归档应被视为稳定")
        let durationBefore = record.duration

        canonicalizer.note(record.id)
        let merged = try await waitForMerge(library: library, id: record.id, oldName: captureName)
        let newName = merged.audioFiles[0]
        check(newName.hasSuffix(".m4a") && !newName.hasPrefix("capture_"), "合并后应为普通 m4a")
        check(merged.importedCaptureSessions.isEmpty, "合并后应清空采集会话登记")
        check(merged.pendingAudioFiles.isEmpty, "合并后不应有待定稿片段")
        check(merged.audioDurations[newName] != nil && merged.audioDurations[captureName] == nil, "时长登记应迁移到新文件")
        check(abs(merged.duration - durationBefore) < 0.001, "总时长应保持不变")
        check(merged.text == "你好世界", "正文应保留")
        check(merged.transcriptParagraphs.allSatisfy { $0.audioFile == newName }, "段落音频引用应重映射")
        check(merged.originalRecognitionCandidates.allSatisfy { $0.audioFile == newName }, "候选音频引用应重映射")
        check(merged.speakerNames["progressive-" + session.uuidString + ":0"] == "发言人 1", "发言人名称应保留")
        let captureDir = library.directory(for: record.id).appendingPathComponent("Capture/" + session.uuidString)
        check(!FileManager.default.fileExists(atPath: captureDir.path), "合并成功后归档目录应移除")
        let urls = try library.audioURLs(for: merged)
        check(urls.count == 1, "合并后应只有一个音频文件")
        let audio = try AVAudioFile(forReading: urls[0])
        check(audio.length == 16_000, "合并音频帧数应与归档一致")
        check(merged.audioFiles.firstIndex(of: merged.transcriptParagraphs[0].audioFile!) == 0, "段落应能解析到播放音频")

        // 3) 忙碌记录跳过。
        var (busyRecord, _, busyName) = try makeCaptureRecord(title: "Busy fixture")
        busyRecord.status = .completed; busyRecord.pendingAudioFiles = []
        busyRecord = try library.save(busyRecord)
        canonicalizer.isRecordBusy = { $0 == busyRecord.id }
        canonicalizer.note(busyRecord.id)
        try await Task.sleep(nanoseconds: 3_000_000_000)
        let stillBusy = try library.load(busyRecord.id)
        check(stillBusy.audioFiles == [busyName], "忙碌记录不应被合并")
        canonicalizer.isRecordBusy = { _ in false }

        print("CaptureCanonicalizeSmoke: PASS")
    }

    @MainActor private static func waitForMerge(library: MeetingLibrary, id: UUID, oldName: String) async throws -> MeetingRecord {
        for _ in 0..<120 {
            let record = try library.load(id)
            if record.audioFiles != [oldName] { return record }
            try await Task.sleep(nanoseconds: 500_000_000)
        }
        fatalError("CaptureCanonicalizeSmoke 超时：归档未在 60 秒内合并")
    }

    private static func check(_ condition: @autoclosure () -> Bool, _ message: String, line: Int = #line) {
        if !condition() { fatalError("CaptureCanonicalizeSmoke 失败（第 \(line) 行）：\(message)") }
    }
}
import Foundation
import AVFoundation

/// 云端语音转写结果片段；时间单位是秒，`speaker` 是服务商返回的原始说话人编号。
struct CloudSpeechSegment: Sendable, Equatable {
    let start: Double
    let end: Double
    let text: String
    let speaker: Int?
}

struct CloudSpeechTranscript: Sendable {
    let text: String
    let segments: [CloudSpeechSegment]
    let model: String
}

/// 真实录音的云端语音识别。与「测试」按钮使用的合成样本不同，这里上传用户选择的录音，
/// 并把服务商返回的句子时间与说话人整理成 App 可保存的转写结果。
enum CloudSpeechTranscriber {
    private final class NoRedirect: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest,
                        completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    private static let maximumResultBytes = 2_000_000

    private static func session() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 600
        config.timeoutIntervalForResource = 3600
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.httpCookieStorage = nil
        config.urlCache = nil
        return URLSession(configuration: config, delegate: NoRedirect(), delegateQueue: nil)
    }

    @MainActor
    static func activeProvider() -> (provider: CloudSpeechProvider, values: [String: String], region: CloudASRRegion?, model: String)? {
        let settings = CloudModelSettings.shared
        guard let provider = settings.enabledSpeechProvider else { return nil }
        let values = settings.storedSpeechValues(provider)
        let region = provider.region(in: values)
        let model = provider == .bailian ? CloudSpeechProvider.bailianModel
            : provider == .deepgram ? CloudSpeechProvider.deepgramModel
            : provider.selectedModel(in: values)
        return (provider, values, region, model)
    }

    /// `audio` 必须是真实可播放的音频文件（例如 m4a）；`language` 使用 App 内语言代码 zh / yue / en / auto。
    static func transcribe(provider: CloudSpeechProvider, values: [String: String], region: CloudASRRegion?,
                           model: String, language: String, channelCount: Int?, duration: Double,
                           audio: URL, onProgress: @escaping @Sendable (String) async -> Void = { _ in }) async throws -> CloudSpeechTranscript {
        let key = (values["API Key"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        switch provider {
        case .bailian:
            guard CloudSpeechProvider.validPrintableKey(key), let region, provider.regions.contains(region) else {
                throw CloudSpeechProbeError.invalid(L10n.text("请输入有效的 API Key"))
            }
            return try await transcribeBailian(key: key, region: region, audio: audio, language: language,
                                               channelCount: channelCount, duration: duration, onProgress: onProgress)
        case .deepgram:
            guard CloudSpeechProvider.validPrintableKey(key) else {
                throw CloudSpeechProbeError.invalid(L10n.text("请粘贴完整的 Deepgram API Key，不要包含空格。"))
            }
            return try await transcribeDeepgram(key: key, audio: audio, language: language, onProgress: onProgress)
        case .tencent, .mimoPlan, .bailianToken, .minimaxPlan:
            throw CloudSpeechProbeError.invalid(L10n.text("当前 macOS 版暂未接通该服务商的录音转写，请切换到百炼 API、Deepgram 或本地模型。"))
        }
    }

    // MARK: - 百炼 API（按量付费文件转写）

    private static func bailianBase(_ region: CloudASRRegion) throws -> String {
        switch region {
        case .china: return "https://dashscope.aliyuncs.com/api/v1"
        case .singapore: return "https://dashscope-intl.aliyuncs.com/api/v1"
        default: throw CloudSpeechProbeError.invalid(L10n.text("当前服务节点不支持百炼 API。"))
        }
    }

    private static func transcribeBailian(key: String, region: CloudASRRegion, audio: URL, language: String,
                                          channelCount: Int?, duration: Double,
                                          onProgress: @escaping @Sendable (String) async -> Void) async throws -> CloudSpeechTranscript {
        let base = try bailianBase(region)
        let model = CloudSpeechProvider.bailianModel
        let session = session()
        defer { session.finishTasksAndInvalidate() }

        await onProgress("正在准备云端转写…")
        var components = URLComponents(string: base + "/uploads")!
        components.queryItems = [URLQueryItem(name: "action", value: "getPolicy"), URLQueryItem(name: "model", value: model)]
        var policyRequest = URLRequest(url: components.url!)
        policyRequest.timeoutInterval = 30
        policyRequest.setValue("Bearer " + key, forHTTPHeaderField: "Authorization")
        let (policyData, policyHTTP) = try await send(policyRequest, session: session)
        let policyRoot = try ok(policyData, policyHTTP)
        guard let policy = policyRoot["data"] as? [String: Any] else { throw CloudSpeechProbeError.response }
        func field(_ name: String) throws -> String {
            guard let value = policy[name] as? String, !value.isEmpty else { throw CloudSpeechProbeError.response }
            return value
        }
        guard let hostString = try field("upload_host") as String?,
              let host = URL(string: hostString), host.scheme == "https", host.host?.lowercased().hasSuffix(".aliyuncs.com") == true else {
            throw CloudSpeechProbeError.response
        }
        guard try field("x_oss_object_acl") == "private" else { throw CloudSpeechProbeError.response }
        let ext = audio.pathExtension.isEmpty ? "m4a" : audio.pathExtension.lowercased()
        let objectKey = try field("upload_dir").trimmingCharacters(in: CharacterSet(charactersIn: "/")) + "/" + UUID().uuidString + "." + ext
        let boundary = "TalkTuckASR-" + UUID().uuidString
        let fields: [(String, String)] = [
            ("OSSAccessKeyId", try field("oss_access_key_id")),
            ("Signature", try field("signature")),
            ("policy", try field("policy")),
            ("x-oss-object-acl", "private"),
            ("x-oss-forbid-overwrite", try field("x_oss_forbid_overwrite")),
            ("key", objectKey),
            ("success_action_status", "200")
        ]
        let multipartURL = try makeMultipart(audio: audio, fields: fields, boundary: boundary)
        defer { try? FileManager.default.removeItem(at: multipartURL) }
        var upload = URLRequest(url: host)
        upload.httpMethod = "POST"
        upload.timeoutInterval = 600
        upload.setValue("multipart/form-data; boundary=" + boundary, forHTTPHeaderField: "Content-Type")
        await onProgress("正在上传录音到云端…")
        let (_, uploadHTTP) = try await sendUpload(upload, fromFile: multipartURL, session: session)
        guard (200..<300).contains(uploadHTTP.statusCode) else { throw CloudSpeechProbeError.http(uploadHTTP.statusCode) }
        try Task.checkCancellation()

        var parameters: [String: Any] = [
            "channel_id": [0],
            "diarization_enabled": (channelCount ?? 1) == 1 && duration > 0 && duration <= 7200
        ]
        switch language {
        case "zh": parameters["language_hints"] = ["zh"]
        case "yue":
            parameters["language_hints"] = ["zh"]
            parameters["keep_dialect"] = true
        case "en": parameters["language_hints"] = ["en"]
        default: break
        }
        let submitBody: [String: Any] = [
            "model": model,
            "input": ["file_urls": ["oss://" + objectKey]],
            "parameters": parameters
        ]
        var submit = URLRequest(url: URL(string: base + "/services/audio/asr/transcription")!)
        submit.httpMethod = "POST"
        submit.timeoutInterval = 30
        submit.setValue("Bearer " + key, forHTTPHeaderField: "Authorization")
        submit.setValue("application/json", forHTTPHeaderField: "Content-Type")
        submit.setValue("enable", forHTTPHeaderField: "X-DashScope-Async")
        submit.setValue("enable", forHTTPHeaderField: "X-DashScope-OssResourceResolve")
        submit.httpBody = try JSONSerialization.data(withJSONObject: submitBody)
        let (submitData, submitHTTP) = try await send(submit, session: session)
        let submitRoot = try ok(submitData, submitHTTP)
        guard let output = submitRoot["output"] as? [String: Any],
              let taskID = output["task_id"] as? String, !taskID.isEmpty,
              taskID.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45 || $0 == 95 }) else {
            throw CloudSpeechProbeError.response
        }
        await onProgress("云端正在识别…")

        for attempt in 0..<450 {
            try Task.checkCancellation()
            var query = URLRequest(url: URL(string: base + "/tasks/" + taskID)!)
            query.timeoutInterval = 30
            query.setValue("Bearer " + key, forHTTPHeaderField: "Authorization")
            let (queryData, queryHTTP) = try await send(query, session: session)
            let queryRoot = try ok(queryData, queryHTTP)
            guard let result = queryRoot["output"] as? [String: Any], let status = result["task_status"] as? String else {
                throw CloudSpeechProbeError.response
            }
            if status == "PENDING" || status == "RUNNING" {
                if attempt == 449 { throw URLError(.timedOut) }
                try await Task.sleep(for: .seconds(2))
                continue
            }
            if result["code"] as? String == "ASR_RESPONSE_HAVE_NO_WORDS" ||
                (result["results"] as? [[String: Any]])?.contains(where: { ($0["code"] as? String) == "ASR_RESPONSE_HAVE_NO_WORDS" }) == true {
                throw CloudSpeechProbeError.empty
            }
            guard status == "SUCCEEDED",
                  let results = result["results"] as? [[String: Any]], results.count == 1,
                  results[0]["subtask_status"] as? String == "SUCCEEDED",
                  let address = results[0]["transcription_url"] as? String,
                  let url = URL(string: address), url.scheme == "https", url.host?.lowercased().hasSuffix(".aliyuncs.com") == true else {
                throw CloudSpeechProbeError.response
            }
            await onProgress("正在取回识别结果…")
            var transcriptRequest = URLRequest(url: url)
            transcriptRequest.timeoutInterval = 30
            let (transcriptData, transcriptHTTP) = try await send(transcriptRequest, session: session)
            let transcriptRoot = try ok(transcriptData, transcriptHTTP)
            guard let transcripts = transcriptRoot["transcripts"] as? [[String: Any]] else { throw CloudSpeechProbeError.response }

            var lines: [String] = []
            var segments: [CloudSpeechSegment] = []
            let durationMs = Int(max(0, duration) * 1000)
            for item in transcripts {
                if let sentences = item["sentences"] as? [[String: Any]] {
                    for sentence in sentences {
                        guard let raw = sentence["text"] as? String else { continue }
                        let line = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !line.isEmpty else { continue }
                        lines.append(line)
                        guard let begin = sentence["begin_time"] as? Int,
                              let end = sentence["end_time"] as? Int,
                              begin >= 0, end > begin else { continue }
                        let start = Double(begin) / 1000
                        let stop = min(Double(end) / 1000, duration > 0 ? duration : Double(end) / 1000)
                        guard stop > start else { continue }
                        let speaker = (sentence["speaker_id"] as? Int).flatMap { $0 >= 0 ? $0 : nil }
                        segments.append(CloudSpeechSegment(start: start, end: stop, text: line, speaker: speaker))
                    }
                } else if let raw = item["text"] as? String {
                    let line = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !line.isEmpty { lines.append(line) }
                }
            }
            let text = lines.joined(separator: "\n")
            guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw CloudSpeechProbeError.empty }
            // 时间轴与正文必须一致；若个别句子缺少时间，宁可不保存半截时间轴，由上层按无时间戳文本显示。
            let usableSegments = segments.count == lines.count ? segments : []
            return CloudSpeechTranscript(text: text, segments: usableSegments, model: model)
        }
        throw URLError(.timedOut)
    }

    // MARK: - Deepgram（同步返回）

    private static func transcribeDeepgram(key: String, audio: URL, language: String,
                                           onProgress: @escaping @Sendable (String) async -> Void) async throws -> CloudSpeechTranscript {
        let model = CloudSpeechProvider.deepgramModel
        let type: String
        switch audio.pathExtension.lowercased() {
        case "m4a", "mp4": type = "audio/mp4"
        case "mp3": type = "audio/mpeg"
        case "wav": type = "audio/wav"
        case "aac": type = "audio/aac"
        case "flac": type = "audio/flac"
        case "ogg", "opus": type = "audio/ogg"
        case "webm": type = "audio/webm"
        default: throw CloudSpeechProbeError.invalid(L10n.text("当前音频格式不支持云端识别。"))
        }
        let languageCode: String
        switch language {
        case "zh": languageCode = "zh"
        case "yue": languageCode = "zh-HK"
        case "en": languageCode = "en"
        default: languageCode = "multi"
        }
        let parameters = ["model": model, "language": languageCode, "diarize_model": "latest",
                          "utterances": "true", "punctuate": "true", "mip_opt_out": "true"]
        var components = URLComponents(string: "https://api.deepgram.com/v1/listen")!
        components.queryItems = parameters.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
        var request = URLRequest(url: components.url!)
        request.httpMethod = "POST"
        request.timeoutInterval = 660
        request.setValue("Token " + key, forHTTPHeaderField: "Authorization")
        request.setValue(type, forHTTPHeaderField: "Content-Type")
        let session = session()
        defer { session.finishTasksAndInvalidate() }
        await onProgress("正在上传录音到云端…")
        let (data, response) = try await session.upload(for: request, fromFile: audio)
        try Task.checkCancellation()
        guard let http = response as? HTTPURLResponse else { throw CloudSpeechProbeError.response }
        guard (200..<300).contains(http.statusCode) else { throw CloudSpeechProbeError.http(http.statusCode) }
        guard data.count <= maximumResultBytes else { throw CloudSpeechProbeError.response }
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let results = root["results"] as? [String: Any],
              let channels = results["channels"] as? [[String: Any]],
              let alternatives = channels.first?["alternatives"] as? [[String: Any]] else {
            throw CloudSpeechProbeError.response
        }
        let fullText = (alternatives.first?["transcript"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        var segments: [CloudSpeechSegment] = []
        if let utterances = results["utterances"] as? [[String: Any]] {
            for utterance in utterances {
                guard let raw = utterance["transcript"] as? String else { continue }
                let line = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !line.isEmpty, let start = utterance["start"] as? Double, let end = utterance["end"] as? Double,
                      start.isFinite, end.isFinite, end > start, start >= 0 else { continue }
                let speaker = (utterance["speaker"] as? Int).flatMap { $0 >= 0 ? $0 : nil }
                segments.append(CloudSpeechSegment(start: start, end: end, text: line, speaker: speaker))
            }
        }
        let text = segments.isEmpty ? fullText : segments.map(\.text).joined(separator: "\n")
        guard !text.isEmpty else { throw CloudSpeechProbeError.empty }
        let usable = segments.map(\.text).joined(separator: "\n").filter { !$0.isWhitespace } == text.filter { !$0.isWhitespace } ? segments : []
        return CloudSpeechTranscript(text: text, segments: usable, model: model)
    }

    // MARK: - 网络与 multipart

    private static func send(_ request: URLRequest, session: URLSession) async throws -> (Data, HTTPURLResponse) {
        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else { throw CloudSpeechProbeError.response }
            guard data.count <= maximumResultBytes else { throw CloudSpeechProbeError.response }
            return (data, http)
        } catch let error as CloudSpeechProbeError {
            throw error
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        } catch {
            throw CloudSpeechProbeError.network
        }
    }

    private static func sendUpload(_ request: URLRequest, fromFile file: URL, session: URLSession) async throws -> (Data, HTTPURLResponse) {
        do {
            let (data, response) = try await session.upload(for: request, fromFile: file)
            guard let http = response as? HTTPURLResponse else { throw CloudSpeechProbeError.response }
            guard data.count <= maximumResultBytes else { throw CloudSpeechProbeError.response }
            return (data, http)
        } catch let error as CloudSpeechProbeError {
            throw error
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        } catch {
            throw CloudSpeechProbeError.network
        }
    }

    private static func ok(_ data: Data, _ http: HTTPURLResponse) throws -> [String: Any] {
        guard (200..<300).contains(http.statusCode) else { throw CloudSpeechProbeError.http(http.statusCode) }
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw CloudSpeechProbeError.response
        }
        return object
    }

    /// 把音频按块写入临时文件，避免长录音整体读入内存。
    private static func makeMultipart(audio: URL, fields: [(String, String)], boundary: String) throws -> URL {
        let target = FileManager.default.temporaryDirectory.appendingPathComponent("talktuck-cloud-asr-" + UUID().uuidString)
        guard FileManager.default.createFile(atPath: target.path, contents: nil, attributes: [.posixPermissions: 0o600]) else {
            throw CloudSpeechProbeError.response
        }
        do {
            let output = try FileHandle(forWritingTo: target)
            let input = try FileHandle(forReadingFrom: audio)
            defer { try? output.close(); try? input.close() }
            for (name, value) in fields {
                guard !value.contains("\r"), !value.contains("\n") else { throw CloudSpeechProbeError.response }
                try output.write(contentsOf: Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"\r\n\r\n\(value)\r\n".utf8))
            }
            let ext = audio.pathExtension.isEmpty ? "m4a" : audio.pathExtension.lowercased()
            try output.write(contentsOf: Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"audio.\(ext)\"\r\nContent-Type: application/octet-stream\r\n\r\n".utf8))
            while let chunk = try input.read(upToCount: 256 * 1024), !chunk.isEmpty {
                try Task.checkCancellation()
                try output.write(contentsOf: chunk)
            }
            try output.write(contentsOf: Data("\r\n--\(boundary)--\r\n".utf8))
            return target
        } catch {
            try? FileManager.default.removeItem(at: target)
            throw error
        }
    }
}
// MARK: - 转写结果 -> App 段落/字幕

enum CloudSpeechOutputBuilder {
    private struct Group {
        var start: Double
        var end: Double
        var text: String
        var speaker: Int?
    }

    static func build(_ transcript: CloudSpeechTranscript) -> TranscriptionOutput {
        let segments = transcript.segments
            .filter { $0.end > $0.start && $0.start >= 0 && !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            .sorted { $0.start < $1.start }
        guard !segments.isEmpty else {
            return TranscriptionOutput(text: transcript.text, subtitles: "", paragraphs: [])
        }
        var groups: [Group] = []
        for segment in segments {
            let text = segment.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if let last = groups.last,
               last.speaker == segment.speaker,
               segment.start - last.end <= 1.2,
               last.text.count + text.count <= 220 {
                var merged = groups.removeLast()
                merged.end = max(merged.end, segment.end)
                merged.text = join(merged.text, text)
                groups.append(merged)
            } else {
                groups.append(Group(start: segment.start, end: segment.end, text: text, speaker: segment.speaker))
            }
        }
        var paragraphs: [TranscriptParagraph] = []
        for (index, group) in groups.enumerated() {
            var row = TranscriptParagraph(text: group.text)
            row.separator = index == 0 ? "" : "\n"
            row.start = group.start
            row.end = group.end
            if let speaker = group.speaker { row.speakerIDs = ["s\(speaker + 1)"] }
            paragraphs.append(row)
        }
        let text = paragraphs.enumerated().map { $0.offset == 0 ? $0.element.text : $0.element.separator + $0.element.text }.joined()
        func stamp(_ time: Double) -> String {
            let ms = Int((max(0, time) * 1000).rounded())
            return String(format: "%02d:%02d:%02d,%03d", ms / 3_600_000, ms / 60_000 % 60, ms / 1000 % 60, ms % 1000)
        }
        let subtitles = groups.enumerated().map { index, group in
            "\(index + 1)\n\(stamp(group.start)) --> \(stamp(group.end))\n\(group.text)"
        }.joined(separator: "\n\n") + "\n\n"
        return TranscriptionOutput(text: text, subtitles: subtitles, paragraphs: paragraphs)
    }

    private static func join(_ lhs: String, _ rhs: String) -> String {
        guard let last = lhs.last, let first = rhs.first else { return lhs + rhs }
        let needsSpace = (last.isASCII && (last.isLetter || last.isNumber)) && (first.isASCII && (first.isLetter || first.isNumber))
        return needsSpace ? lhs + " " + rhs : lhs + rhs
    }
}

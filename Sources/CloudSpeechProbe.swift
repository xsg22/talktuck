import Foundation
import AVFoundation
import CryptoKit

/// 云端语音服务商「测试」按钮的实际探测实现，对应 iPhone 的
/// DirectASRService.probe* 与 WindowedASRService.probe。
/// 只使用安装包内置的合成语音样本，不读取用户录音。
enum CloudSpeechProbeError: Error, Equatable {
    case invalid(String)
    case http(Int)
    case empty
    case response
    case network
    case tencent(TencentProbeFailure)
}

enum TencentProbeFailure: Error, Equatable {
    case quota, credentials, storage, service, invalidResponse
}

enum CloudSpeechProbe {
    private final class NoRedirect: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest,
                        completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    static let maximumResultBytes = 2_000_000

    private static func session() -> URLSession {
        URLSession(configuration: .ephemeral, delegate: NoRedirect(), delegateQueue: nil)
    }

    private static func sample() throws -> URL {
        guard let url = Bundle.main.url(forResource: "ASRTestSpeech", withExtension: "m4a") else {
            throw CloudSpeechProbeError.invalid("缺少测试语音样本，请重新安装应用。")
        }
        return url
    }

    private static func durationMs(_ url: URL) throws -> Int {
        let file = try AVAudioFile(forReading: url)
        return Int(Double(file.length) * 1000 / file.fileFormat.sampleRate)
    }

    private static func cleanKey(_ raw: String) -> String {
        raw.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: 入口

    /// 成功时返回识别到的测试语音文字；失败抛出错误。
    @MainActor
    static func run(provider: CloudSpeechProvider, values: [String: String], region: CloudASRRegion, model: String) async throws -> String {
        let key = cleanKey(values["API Key"] ?? "")
        let url = try sample()
        switch provider {
        case .bailian:
            guard CloudSpeechProvider.validPrintableKey(key) else { throw CloudSpeechProbeError.invalid(L10n.text("请输入有效的 API Key")) }
            guard provider.regions.contains(region) else { throw CloudSpeechProbeError.invalid(L10n.text("请输入有效的 API Key")) }
            return try await probeBailian(key: key, region: region, audio: url)
        case .deepgram:
            guard CloudSpeechProvider.validPrintableKey(key) else { throw CloudSpeechProbeError.invalid(L10n.text("请粘贴完整的 Deepgram API Key，不要包含空格。")) }
            return try await probeDeepgram(key: key, audio: url)
        case .tencent:
            return try await probeTencent(values: values, audio: url)
        case .mimoPlan, .bailianToken, .minimaxPlan:
            guard provider.acceptsKey(key) else {
                switch provider {
                case .mimoPlan: throw CloudSpeechProbeError.invalid(L10n.text("请检查 Token Plan API Key（应以 tp- 开头）。"))
                case .bailianToken: throw CloudSpeechProbeError.invalid(L10n.text("请检查百炼 Token Plan API Key，应以 sk-sp- 开头。"))
                default: throw CloudSpeechProbeError.invalid(L10n.text("请检查 MiniMax M Plan 订阅 Key（应以 sk-cp- 开头）。"))
                }
            }
            guard CloudSpeechProvider.validModel(model) else {
                throw CloudSpeechProbeError.invalid(L10n.text("请填写有效的语音模型 ID，不含空格。"))
            }
            return try await probeWindowed(provider: provider, key: key, model: model, region: region, audio: url)
        }
    }

    // MARK: 错误文案

    static func message(for error: Error, provider: CloudSpeechProvider) -> String {
        if error is CancellationError { return "" }
        if let probe = error as? CloudSpeechProbeError {
            switch probe {
            case .invalid(let message): return message
            case .network: return L10n.text("语音请求中断，请检查网络后重试。")
            case .empty: return L10n.text("未识别到语音。请检查音频是否有清晰人声。")
            case .response: return L10n.text("服务返回的数据无法识别，请稍后重试。")
            case .http(let status):
                if provider == .deepgram {
                    switch status {
                    case 401, 403: return L10n.format("语音识别未获授权（HTTP {0}）。请检查语音 Key 和模型权限。", "\(status)")
                    case 402: return L10n.text("Deepgram 额度不足，请检查余额后重试。")
                    case 429: return L10n.format("语音请求受限（HTTP {0}）。请检查额度或稍后再试。", "\(status)")
                    default: return L10n.format("语音服务返回 HTTP {0}，请稍后重试。", "\(status)")
                    }
                }
                switch status {
                case 401, 403: return L10n.format("语音识别未获授权（HTTP {0}）。请检查语音 Key 和模型权限。", "\(status)")
                case 429: return L10n.format("语音请求受限（HTTP {0}）。请检查额度或稍后再试。", "\(status)")
                case 400, 404, 422: return L10n.format("语音请求被拒绝（HTTP {0}）。请核对模型 ID 和套餐支持范围。", "\(status)")
                default: return L10n.format("语音服务返回 HTTP {0}，请稍后重试。", "\(status)")
                }
            case .tencent(let failure):
                switch failure {
                case .quota: return L10n.text("腾讯云余额或额度不足，请检查后重试。")
                case .credentials: return L10n.text("腾讯云凭据、权限或服务状态有误，请检查后重试。")
                case .storage: return L10n.text("请检查 COS 存储桶、地域和 AppID。")
                case .invalidResponse: return L10n.text("服务返回的数据无法识别，请稍后重试。")
                case .service: return L10n.text("语音识别失败，请重试。")
                }
            }
        }
        if error is URLError { return L10n.text("语音请求中断，请检查网络后重试。") }
        return L10n.text("语音识别失败，请重试。")
    }

    // MARK: HTTP 基础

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

    private static func jsonObject(_ data: Data) throws -> [String: Any] {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw CloudSpeechProbeError.response
        }
        return object
    }

    private static func nonEmpty(_ text: String?) throws -> String {
        let value = (text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { throw CloudSpeechProbeError.empty }
        return value
    }

    // MARK: 百炼 API（按量付费文件转写）

    private static func bailianBase(_ region: CloudASRRegion) throws -> String {
        switch region {
        case .china: return "https://dashscope.aliyuncs.com/api/v1"
        case .singapore: return "https://dashscope-intl.aliyuncs.com/api/v1"
        default: throw CloudSpeechProbeError.invalid(L10n.text("当前服务节点不支持百炼 API。"))
        }
    }

    private static func probeBailian(key: String, region: CloudASRRegion, audio: URL) async throws -> String {
        let base = try bailianBase(region)
        let session = session()
        defer { session.finishTasksAndInvalidate() }
        let model = CloudSpeechProvider.bailianModel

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
        let objectKey = try field("upload_dir").trimmingCharacters(in: CharacterSet(charactersIn: "/")) + "/" + UUID().uuidString + "." + audio.pathExtension.lowercased()
        let boundary = "TalkTuckProbe-" + UUID().uuidString
        var body = Data()
        func append(_ text: String) { body.append(Data(text.utf8)) }
        let fields: [(String, String)] = [
            ("OSSAccessKeyId", try field("oss_access_key_id")),
            ("Signature", try field("signature")),
            ("policy", try field("policy")),
            ("x-oss-object-acl", "private"),
            ("x-oss-forbid-overwrite", try field("x_oss_forbid_overwrite")),
            ("key", objectKey),
            ("success_action_status", "200")
        ]
        for (name, value) in fields {
            append("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"\r\n\r\n\(value)\r\n")
        }
        append("--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"audio.m4a\"\r\nContent-Type: application/octet-stream\r\n\r\n")
        body.append(try Data(contentsOf: audio))
        append("\r\n--\(boundary)--\r\n")
        var upload = URLRequest(url: host)
        upload.httpMethod = "POST"
        upload.timeoutInterval = 60
        upload.setValue("multipart/form-data; boundary=" + boundary, forHTTPHeaderField: "Content-Type")
        upload.httpBody = body
        let (_, uploadHTTP) = try await send(upload, session: session)
        guard (200..<300).contains(uploadHTTP.statusCode) else { throw CloudSpeechProbeError.http(uploadHTTP.statusCode) }

        let parameters: [String: Any] = [
            "channel_id": [0],
            "diarization_enabled": true,
            "language_hints": ["en"]
        ]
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

        for attempt in 0..<45 {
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
                if attempt == 44 { throw URLError(.timedOut) }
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
            var transcriptRequest = URLRequest(url: url)
            transcriptRequest.timeoutInterval = 30
            let (transcriptData, transcriptHTTP) = try await send(transcriptRequest, session: session)
            let transcriptRoot = try ok(transcriptData, transcriptHTTP)
            guard let transcripts = transcriptRoot["transcripts"] as? [[String: Any]] else { throw CloudSpeechProbeError.response }
            let text = transcripts.compactMap { item -> String? in
                if let sentences = item["sentences"] as? [[String: Any]] {
                    let lines = sentences.compactMap { ($0["text"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
                    if !lines.isEmpty { return lines.joined(separator: "\n") }
                }
                return item["text"] as? String
            }.joined(separator: "\n")
            return try nonEmpty(text)
        }
        throw URLError(.timedOut)
    }

    // MARK: Deepgram

    private static func probeDeepgram(key: String, audio: URL) async throws -> String {
        let session = session()
        defer { session.finishTasksAndInvalidate() }
        let parameters = ["model": CloudSpeechProvider.deepgramModel, "language": "en", "diarize_model": "latest",
                          "utterances": "true", "punctuate": "true", "mip_opt_out": "true"]
        var components = URLComponents(string: "https://api.deepgram.com/v1/listen")!
        components.queryItems = parameters.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
        var request = URLRequest(url: components.url!)
        request.httpMethod = "POST"
        request.timeoutInterval = 30
        request.setValue("Token " + key, forHTTPHeaderField: "Authorization")
        request.setValue("audio/mp4", forHTTPHeaderField: "Content-Type")
        do {
            let (data, response) = try await session.upload(for: request, fromFile: audio)
            guard let http = response as? HTTPURLResponse else { throw CloudSpeechProbeError.response }
            guard (200..<300).contains(http.statusCode) else { throw CloudSpeechProbeError.http(http.statusCode) }
            let root = try jsonObject(data)
            guard let results = root["results"] as? [String: Any],
                  let channels = results["channels"] as? [[String: Any]],
                  let alternatives = channels.first?["alternatives"] as? [[String: Any]],
                  let transcript = alternatives.first?["transcript"] as? String else { throw CloudSpeechProbeError.response }
            return try nonEmpty(transcript)
        } catch let error as CloudSpeechProbeError {
            throw error
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw CloudSpeechProbeError.network
        }
    }

    // MARK: 窗口化订阅套餐（MiMo / 百炼 Token Plan / MiniMax）

    private static func wavSample(from source: URL) throws -> URL {
        let target = FileManager.default.temporaryDirectory.appendingPathComponent("talktuck-probe-" + UUID().uuidString + ".wav")
        let input = try AVAudioFile(forReading: source)
        let inputFormat = input.processingFormat
        guard let outputFormat = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16_000, channels: 1, interleaved: true),
              let converter = AVAudioConverter(from: inputFormat, to: outputFormat) else {
            throw CloudSpeechProbeError.response
        }
        do {
            let output = try AVAudioFile(forWriting: target, settings: outputFormat.settings,
                                         commonFormat: .pcmFormatInt16, interleaved: true)
            while input.framePosition < input.length {
                try Task.checkCancellation()
                let frames = AVAudioFrameCount(min(Int64(4_096), input.length - input.framePosition))
                guard let sourceBuffer = AVAudioPCMBuffer(pcmFormat: inputFormat, frameCapacity: frames) else { throw CloudSpeechProbeError.response }
                try input.read(into: sourceBuffer, frameCount: frames)
                guard sourceBuffer.frameLength > 0 else { break }
                let capacity = AVAudioFrameCount(ceil(Double(sourceBuffer.frameLength) * outputFormat.sampleRate / inputFormat.sampleRate)) + 512
                guard let converted = AVAudioPCMBuffer(pcmFormat: outputFormat, frameCapacity: capacity) else { throw CloudSpeechProbeError.response }
                var supplied = false
                var conversionError: NSError?
                let status = converter.convert(to: converted, error: &conversionError) { _, inputStatus in
                    if supplied { inputStatus.pointee = .noDataNow; return nil }
                    supplied = true
                    inputStatus.pointee = .haveData
                    return sourceBuffer
                }
                guard status != .error, conversionError == nil else { throw CloudSpeechProbeError.response }
                if converted.frameLength > 0 { try output.write(from: converted) }
            }
            let size = (try? target.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            guard size > 0 else { throw CloudSpeechProbeError.empty }
            return target
        } catch {
            try? FileManager.default.removeItem(at: target)
            throw error
        }
    }

    private static func probeWindowed(provider: CloudSpeechProvider, key: String, model: String,
                                      region: CloudASRRegion, audio: URL) async throws -> String {
        let session = session()
        defer { session.finishTasksAndInvalidate() }
        let wav = provider == .bailianToken ? audio : try wavSample(from: audio)
        defer { if wav != audio { try? FileManager.default.removeItem(at: wav) } }
        let bytes = try Data(contentsOf: wav)
        var request: URLRequest
        switch provider {
        case .mimoPlan:
            let cluster: String
            switch region {
            case .china: cluster = "cn"
            case .singapore: cluster = "sgp"
            case .europe: cluster = "ams"
            default: throw CloudSpeechProbeError.invalid(L10n.text("当前服务节点不支持该套餐。"))
            }
            request = URLRequest(url: URL(string: "https://token-plan-\(cluster).xiaomimimo.com/v1/chat/completions")!)
            let body: [String: Any] = [
                "model": model,
                "messages": [["role": "user", "content": [[
                    "type": "input_audio",
                    "input_audio": ["data": "data:audio/wav;base64," + bytes.base64EncodedString()]
                ]]]],
                "asr_options": ["language": "en"]
            ]
            request.httpBody = try JSONSerialization.data(withJSONObject: body, options: [.withoutEscapingSlashes])
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        case .bailianToken:
            guard region == .china || region == .singapore else {
                throw CloudSpeechProbeError.invalid(L10n.text("当前服务节点不支持该套餐。"))
            }
            let location = region == .china ? "cn-beijing" : "ap-southeast-1"
            request = URLRequest(url: URL(string: "https://token-plan.\(location).maas.aliyuncs.com/api/v1/services/aigc/multimodal-generation/generation")!)
            let body: [String: Any] = [
                "model": model,
                "input": ["messages": [["role": "user", "content": [[
                    "type": "input_audio",
                    "input_audio": ["data": "data:audio/mp4;base64," + bytes.base64EncodedString()]
                ]]]]],
                "parameters": ["format": "m4a", "sample_rate": "16000", "language_hints": ["en"]]
            ]
            request.httpBody = try JSONSerialization.data(withJSONObject: body, options: [.withoutEscapingSlashes])
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        case .minimaxPlan:
            let endpoint: String
            switch region {
            case .china: endpoint = "https://api.minimax.cn/v1/speech_to_text"
            case .global: endpoint = "https://api.minimax.io/v1/speech_to_text"
            default: throw CloudSpeechProbeError.invalid(L10n.text("当前服务节点不支持该套餐。"))
            }
            request = URLRequest(url: URL(string: endpoint)!)
            let boundary = "TalkTuckProbe-" + UUID().uuidString
            var body = Data()
            func append(_ text: String) { body.append(Data(text.utf8)) }
            func field(_ name: String, _ value: String) {
                append("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"\r\n\r\n\(value)\r\n")
            }
            field("model", model)
            field("response_format", "verbose_json")
            field("timestamp_level", "sentence")
            field("stream", "false")
            append("--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"audio.wav\"\r\nContent-Type: audio/wav\r\n\r\n")
            body.append(bytes)
            append("\r\n--\(boundary)--\r\n")
            request.httpBody = body
            request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
            request.setValue("en", forHTTPHeaderField: "language")
        default:
            throw CloudSpeechProbeError.invalid(L10n.text("该服务商暂不支持测试。"))
        }
        request.httpMethod = "POST"
        request.timeoutInterval = 30
        request.setValue("Bearer " + key, forHTTPHeaderField: "Authorization")
        let (data, http) = try await send(request, session: session)
        let root = try ok(data, http)
        switch provider {
        case .mimoPlan:
            guard let choices = root["choices"] as? [[String: Any]],
                  let message = choices.first?["message"] as? [String: Any],
                  let content = message["content"] as? String else { throw CloudSpeechProbeError.response }
            return try nonEmpty(content)
        case .bailianToken:
            guard let output = root["output"] as? [String: Any] else { throw CloudSpeechProbeError.response }
            let full = (output["text"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let sentence = ((output["sentence"] as? [String: Any])?["text"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return try nonEmpty(full.isEmpty ? sentence : full)
        case .minimaxPlan:
            if let text = root["text"] as? String, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return text.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            if let segments = root["segments"] as? [[String: Any]] {
                let lines = segments.compactMap { ($0["text"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
                if !lines.isEmpty { return lines.joined(separator: "\n") }
            }
            guard root["text"] != nil || root["segments"] != nil else { throw CloudSpeechProbeError.response }
            return try nonEmpty(root["text"] as? String)
        default:
            throw CloudSpeechProbeError.invalid(L10n.text("该服务商暂不支持测试。"))
        }
    }

    // MARK: 腾讯云

    private struct TencentCredentials {
        let secretID: String
        let secretKey: String
        init?(values: [String: String]) {
            let id = (values["SecretID"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let key = (values["SecretKey"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !id.isEmpty, !key.isEmpty, id.utf8.count <= 128, key.utf8.count <= 256,
                  id.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) }) else { return nil }
            secretID = id; secretKey = key
        }
    }

    private static func hex<D: Sequence>(_ bytes: D) -> String where D.Element == UInt8 {
        bytes.map { String(format: "%02x", $0) }.joined()
    }
    private static func sha1(_ value: String) -> String { hex(Insecure.SHA1.hash(data: Data(value.utf8))) }
    private static func sha256(_ data: Data) -> String { hex(SHA256.hash(data: data)) }
    private static func hmacSHA1(key: Data, value: String) -> String {
        hex(HMAC<Insecure.SHA1>.authenticationCode(for: Data(value.utf8), using: SymmetricKey(data: key)))
    }
    private static func hmacSHA256(key: Data, value: String) -> Data {
        Data(HMAC<SHA256>.authenticationCode(for: Data(value.utf8), using: SymmetricKey(data: key)))
    }
    private static func percentEncode(_ value: String) -> String {
        value.addingPercentEncoding(withAllowedCharacters: CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~"))!
    }
    private static func cosAuthorization(method: String, path: String, host: String, secretID: String, secretKey: String, start: Int64, end: Int64) -> String {
        let time = "\(start);\(end)"
        let signingKey = hmacSHA1(key: Data(secretKey.utf8), value: time)
        let canonical = "\(method.lowercased())\n\(path)\n\nhost=\(percentEncode(host))\n"
        let stringToSign = "sha1\n\(time)\n\(sha1(canonical))\n"
        let signature = hmacSHA1(key: Data(signingKey.utf8), value: stringToSign)
        return "q-sign-algorithm=sha1&q-ak=\(secretID)&q-sign-time=\(time)&q-key-time=\(time)&q-header-list=host&q-url-param-list=&q-signature=\(signature)"
    }
    private static func tc3Authorization(payload: Data, secretID: String, secretKey: String, timestamp: Int64) -> String {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyy-MM-dd"
        let day = formatter.string(from: Date(timeIntervalSince1970: TimeInterval(timestamp)))
        let headers = "content-type:application/json; charset=utf-8\nhost:asr.tencentcloudapi.com\n"
        let canonical = "POST\n/\n\n\(headers)\ncontent-type;host\n\(sha256(payload))"
        let scope = "\(day)/asr/tc3_request"
        let stringToSign = "TC3-HMAC-SHA256\n\(timestamp)\n\(scope)\n\(sha256(Data(canonical.utf8)))"
        let dateKey = hmacSHA256(key: Data(("TC3" + secretKey).utf8), value: day)
        let serviceKey = hmacSHA256(key: dateKey, value: "asr")
        let signingKey = hmacSHA256(key: serviceKey, value: "tc3_request")
        let signature = hex(hmacSHA256(key: signingKey, value: stringToSign))
        return "TC3-HMAC-SHA256 Credential=\(secretID)/\(scope), SignedHeaders=content-type;host, Signature=\(signature)"
    }

    private static func probeTencent(values: [String: String], audio: URL) async throws -> String {
        let cleaned = Dictionary(uniqueKeysWithValues: CloudSpeechProvider.tencent.fields.map {
            ($0, (values[$0] ?? "").trimmingCharacters(in: .whitespacesAndNewlines))
        })
        guard cleaned.values.allSatisfy({ !$0.isEmpty }) else {
            throw CloudSpeechProbeError.invalid(L10n.text("请填写全部凭据"))
        }
        guard let credentials = TencentCredentials(values: cleaned) else {
            throw CloudSpeechProbeError.tencent(.credentials)
        }
        let appID = cleaned["AppID"] ?? "", bucket = cleaned["COS Bucket"] ?? "", region = cleaned["COS Region"] ?? ""
        guard bucket.hasSuffix("-" + appID),
              bucket.range(of: #"^[a-z0-9][a-z0-9-]{0,48}-[0-9]{5,20}$"#, options: .regularExpression) != nil,
              region.range(of: #"^[a-z]{2}[a-z0-9-]{2,30}$"#, options: .regularExpression) != nil else {
            throw CloudSpeechProbeError.tencent(.storage)
        }
        let host = "\(bucket).cos.\(region).myqcloud.com"
        let objectKey = "talktuck-asr/\(UUID().uuidString.lowercased()).m4a"
        let path = "/" + objectKey
        guard let objectURL = URL(string: "https://\(host)\(path)") else { throw CloudSpeechProbeError.tencent(.invalidResponse) }
        let session = session()
        defer { session.finishTasksAndInvalidate() }
        let now = Int64(Date().timeIntervalSince1970)

        var upload = URLRequest(url: objectURL)
        upload.httpMethod = "PUT"
        upload.timeoutInterval = 60
        upload.setValue(cosAuthorization(method: "PUT", path: path, host: host, secretID: credentials.secretID, secretKey: credentials.secretKey, start: now - 60, end: now + 3600), forHTTPHeaderField: "Authorization")
        upload.setValue("private", forHTTPHeaderField: "x-cos-acl")
        upload.setValue("audio/mp4", forHTTPHeaderField: "Content-Type")
        let bytes = try Data(contentsOf: audio)
        upload.httpBody = bytes
        do {
            let (_, response) = try await session.data(for: upload)
            guard let http = response as? HTTPURLResponse else { throw CloudSpeechProbeError.tencent(.invalidResponse) }
            if !(200..<300).contains(http.statusCode) {
                if http.statusCode == 401 || http.statusCode == 403 { throw CloudSpeechProbeError.tencent(.credentials) }
                if http.statusCode == 404 { throw CloudSpeechProbeError.tencent(.storage) }
                throw CloudSpeechProbeError.http(http.statusCode)
            }
        } catch let error as CloudSpeechProbeError { throw error }
        catch { throw CloudSpeechProbeError.network }

        defer {
            var remove = URLRequest(url: objectURL)
            remove.httpMethod = "DELETE"
            remove.timeoutInterval = 15
            remove.setValue(cosAuthorization(method: "DELETE", path: path, host: host, secretID: credentials.secretID, secretKey: credentials.secretKey, start: now - 60, end: now + 3600), forHTTPHeaderField: "Authorization")
            let session = URLSession(configuration: .ephemeral)
            session.dataTask(with: remove) { _, _, _ in }.resume()
        }

        let auth = cosAuthorization(method: "GET", path: path, host: host, secretID: credentials.secretID, secretKey: credentials.secretKey, start: now - 60, end: now + 6 * 3600)
        guard var readComponents = URLComponents(url: objectURL, resolvingAgainstBaseURL: false) else { throw CloudSpeechProbeError.tencent(.invalidResponse) }
        readComponents.queryItems = auth.split(separator: "&", omittingEmptySubsequences: false).map { pair in
            let pieces = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            return URLQueryItem(name: String(pieces[0]), value: pieces.count == 2 ? String(pieces[1]) : "")
        }
        guard let readURL = readComponents.url else { throw CloudSpeechProbeError.tencent(.invalidResponse) }

        func call(_ action: String, parameters: [String: Any]) async throws -> [String: Any] {
            let payload = try JSONSerialization.data(withJSONObject: parameters, options: [.sortedKeys])
            let timestamp = Int64(Date().timeIntervalSince1970)
            var request = URLRequest(url: URL(string: "https://asr.tencentcloudapi.com/")!)
            request.httpMethod = "POST"
            request.timeoutInterval = 30
            request.httpBody = payload
            request.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
            request.setValue(action, forHTTPHeaderField: "X-TC-Action")
            request.setValue("2019-06-14", forHTTPHeaderField: "X-TC-Version")
            request.setValue(String(timestamp), forHTTPHeaderField: "X-TC-Timestamp")
            request.setValue(tc3Authorization(payload: payload, secretID: credentials.secretID, secretKey: credentials.secretKey, timestamp: timestamp), forHTTPHeaderField: "Authorization")
            let (data, http) = try await send(request, session: session)
            guard (200..<300).contains(http.statusCode) else {
                if http.statusCode == 401 || http.statusCode == 403 { throw CloudSpeechProbeError.tencent(.credentials) }
                if http.statusCode == 404 { throw CloudSpeechProbeError.tencent(.storage) }
                throw CloudSpeechProbeError.http(http.statusCode)
            }
            guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let result = root["Response"] as? [String: Any] else { throw CloudSpeechProbeError.tencent(.invalidResponse) }
            if let error = result["Error"] as? [String: Any] {
                switch error["Code"] as? String {
                case "FailedOperation.ServiceIsolate", "FailedOperation.UserHasNoAmount", "FailedOperation.UserHasNoFreeAmount":
                    throw CloudSpeechProbeError.tencent(.quota)
                case "AuthFailure.InvalidAuthorization", "FailedOperation.CheckAuthInfoFailed", "FailedOperation.UserNotRegistered":
                    throw CloudSpeechProbeError.tencent(.credentials)
                default:
                    throw CloudSpeechProbeError.tencent(.service)
                }
            }
            return result
        }

        let createParams: [String: Any] = [
            "EngineModelType": "16k_zh_en_2.0", "ChannelNum": 1, "ResTextFormat": 0, "SourceType": 0,
            "Url": readURL.absoluteString
        ]
        let created = try await call("CreateRecTask", parameters: createParams)
        guard let data = created["Data"] as? [String: Any],
              let taskID = (data["TaskId"] as? NSNumber)?.int64Value, taskID > 0 else {
            throw CloudSpeechProbeError.tencent(.invalidResponse)
        }
        for attempt in 0..<30 {
            try Task.checkCancellation()
            let queried = try await call("DescribeTaskStatus", parameters: ["TaskId": taskID])
            guard let statusData = queried["Data"] as? [String: Any], let status = statusData["Status"] as? Int else {
                throw CloudSpeechProbeError.tencent(.invalidResponse)
            }
            switch status {
            case 0, 1:
                if attempt == 29 { throw URLError(.timedOut) }
                try await Task.sleep(for: .seconds(2))
            case 2:
                return try nonEmpty(statusData["Result"] as? String)
            case 3:
                throw CloudSpeechProbeError.tencent(.service)
            default:
                throw CloudSpeechProbeError.tencent(.invalidResponse)
            }
        }
        throw URLError(.timedOut)
    }
}

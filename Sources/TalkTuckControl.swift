import Foundation
import Darwin

struct TalkTuckRuntimeStatus: Codable {
    var schemaVersion = 1
    var observedAt = Date()
    var processID: Int32 = ProcessInfo.processInfo.processIdentifier
    var recording: Bool
    var paused: Bool
    var preparing: Bool
    var busy: Bool
    var recordingID: UUID?
    var status: String
    var issue: String?
    var available: Bool = true
    var liveRefinementState: String?
    var liveHotwordCount: Int?
    var liveRefinementIssue: String?
    var liveRefinementAppliedBatches: Int?
    var liveRefinementCache: String?
    var liveRefinementCacheReady: Bool?
    var localSpeechModelReady: Bool? = nil
    var cloudSpeechConfigured: Bool? = nil
    var runtimeChecked: Bool? = nil
    var runtimeIssue: String? = nil
    var libraryAvailable: Bool? = nil
    var queueDepth: Int? = nil

    static func read(root: URL) throws -> TalkTuckRuntimeStatus {
        let url = root.appendingPathComponent("runtime.json")
        try TalkTuckControlQueue.requireContained(url, root: root)
        var value = try AgentCodec.decoder().decode(Self.self, from: Data(contentsOf: url))
        value.available = value.schemaVersion == 1 && abs(value.observedAt.timeIntervalSinceNow) < 5 && kill(value.processID, 0) == 0
        return value
    }
}

/// Per-request import options. Only applies to this job; never writes back to the user's hotword or voiceprint libraries.
struct TalkTuckImportRequest: Codable, Equatable {
    static let maxPaths = 8
    static let maxHotwords = 50
    static let maxHotwordLength = 60
    static let maxContextLength = 2000
    static let maxTitleLength = 200
    static let maxGroupLength = 40
    static let maxSourceURLLength = 2048
    static let maxExternalIDLength = 200
    static let supportedLanguages = ["zh", "yue", "en", "auto"]

    var paths: [String]
    var language: String? = nil
    var hotwords: [String]? = nil
    var context: String? = nil
    var force: Bool = false
    var title: String? = nil
    var group: String? = nil
    var sourceURL: String? = nil
    var externalID: String? = nil

    func validated() throws -> TalkTuckImportRequest {
        guard !paths.isEmpty else {
            throw NSError(domain: "TalkTuckControl", code: 1, userInfo: [NSLocalizedDescriptionKey: "需要至少一个音视频文件路径。"])
        }
        guard paths.count <= Self.maxPaths else {
            throw NSError(domain: "TalkTuckControl", code: 1, userInfo: [NSLocalizedDescriptionKey: "一次最多导入 \(Self.maxPaths) 个文件。"])
        }
        guard paths.allSatisfy({ $0.hasPrefix("/") && !$0.contains("\0") }) else {
            throw NSError(domain: "TalkTuckControl", code: 1, userInfo: [NSLocalizedDescriptionKey: "请传入本机文件的绝对路径。"])
        }
        var result = self
        let trimmedLanguage = language?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        if trimmedLanguage.isEmpty {
            result.language = nil
        } else {
            guard Self.supportedLanguages.contains(trimmedLanguage) else {
                throw NSError(domain: "TalkTuckControl", code: 1, userInfo: [NSLocalizedDescriptionKey: "language 仅支持 zh、yue、en 或 auto。"])
            }
            result.language = trimmedLanguage
        }
        if let raw = hotwords {
            var seen = Set<String>()
            var clean: [String] = []
            for word in raw {
                let value = word.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !value.isEmpty else { continue }
                guard value.count <= Self.maxHotwordLength else {
                    throw NSError(domain: "TalkTuckControl", code: 1, userInfo: [NSLocalizedDescriptionKey: "单个热词最多 \(Self.maxHotwordLength) 个字符。"])
                }
                if seen.insert(value.lowercased()).inserted { clean.append(value) }
            }
            guard clean.count <= Self.maxHotwords else {
                throw NSError(domain: "TalkTuckControl", code: 1, userInfo: [NSLocalizedDescriptionKey: "一次最多附带 \(Self.maxHotwords) 个热词。"])
            }
            result.hotwords = clean.isEmpty ? nil : clean
        } else {
            result.hotwords = nil
        }
        if let value = context?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty {
            guard value.count <= Self.maxContextLength else {
                throw NSError(domain: "TalkTuckControl", code: 1, userInfo: [NSLocalizedDescriptionKey: "context 最多 \(Self.maxContextLength) 个字符。"])
            }
            result.context = value
        } else {
            result.context = nil
        }
        if let value = title?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty {
            guard value.count <= Self.maxTitleLength, value.rangeOfCharacter(from: .newlines) == nil else {
                throw NSError(domain: "TalkTuckControl", code: 1, userInfo: [NSLocalizedDescriptionKey: "title 应为 1–\(Self.maxTitleLength) 个字符且不含换行。"])
            }
            result.title = value
        } else {
            result.title = nil
        }
        if let value = group?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty {
            guard value.count <= Self.maxGroupLength, value.rangeOfCharacter(from: .newlines) == nil else {
                throw NSError(domain: "TalkTuckControl", code: 1, userInfo: [NSLocalizedDescriptionKey: "group 应为 1–\(Self.maxGroupLength) 个字符的分组名或分组 UUID。"])
            }
            result.group = value
        } else {
            result.group = nil
        }
        if let value = sourceURL?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty {
            guard value.count <= Self.maxSourceURLLength,
                  !value.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }),
                  let parsed = URL(string: value), let scheme = parsed.scheme?.lowercased(), ["http", "https"].contains(scheme), parsed.host != nil else {
                throw NSError(domain: "TalkTuckControl", code: 1, userInfo: [NSLocalizedDescriptionKey: "sourceURL 应为有效的 http/https 链接，最多 \(Self.maxSourceURLLength) 个字符。"])
            }
            result.sourceURL = value
        } else {
            result.sourceURL = nil
        }
        if let value = externalID?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty {
            guard value.count <= Self.maxExternalIDLength,
                  !value.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else {
                throw NSError(domain: "TalkTuckControl", code: 1, userInfo: [NSLocalizedDescriptionKey: "externalID 最多 \(Self.maxExternalIDLength) 个字符且不能包含控制字符。"])
            }
            result.externalID = value
        } else {
            result.externalID = nil
        }
        return result
    }
}

struct TalkTuckOrganizeRequest: Codable, Equatable {
    static let operations = ["group_create", "group_rename", "group_delete", "move", "rename", "speaker_rename", "speaker_merge"]

    var operation: String
    var recordingID: UUID? = nil
    var recordingIDs: [UUID]? = nil
    var groupID: UUID? = nil
    var ungrouped: Bool? = nil
    var name: String? = nil
    var title: String? = nil
    var speakerID: String? = nil
    var targetSpeakerID: String? = nil

    func validated() throws -> TalkTuckOrganizeRequest {
        guard Self.operations.contains(operation) else {
            throw NSError(domain: "TalkTuckControl", code: 1, userInfo: [NSLocalizedDescriptionKey: "不支持的整理操作：\(operation)"])
        }
        var result = self
        result.name = name?.trimmingCharacters(in: .whitespacesAndNewlines)
        result.title = title?.trimmingCharacters(in: .whitespacesAndNewlines)
        result.speakerID = speakerID?.trimmingCharacters(in: .whitespacesAndNewlines)
        result.targetSpeakerID = targetSpeakerID?.trimmingCharacters(in: .whitespacesAndNewlines)
        switch operation {
        case "group_create", "group_rename":
            guard let value = result.name, (1...40).contains(value.count), value.rangeOfCharacter(from: .newlines) == nil else {
                throw NSError(domain: "TalkTuckControl", code: 1, userInfo: [NSLocalizedDescriptionKey: "分组名应为 1–40 个字符且不含换行。"])
            }
            if operation == "group_rename", groupID == nil {
                throw NSError(domain: "TalkTuckControl", code: 1, userInfo: [NSLocalizedDescriptionKey: "group_rename 需要 groupId。"])
            }
        case "group_delete":
            guard groupID != nil else { throw NSError(domain: "TalkTuckControl", code: 1, userInfo: [NSLocalizedDescriptionKey: "group_delete 需要 groupId。"]) }
        case "move":
            guard let ids = recordingIDs, !ids.isEmpty, ids.count <= 100, Set(ids).count == ids.count else {
                throw NSError(domain: "TalkTuckControl", code: 1, userInfo: [NSLocalizedDescriptionKey: "move 需要 1–100 个不重复的录音 UUID。"])
            }
            guard (groupID != nil) != (ungrouped == true) else {
                throw NSError(domain: "TalkTuckControl", code: 1, userInfo: [NSLocalizedDescriptionKey: "move 必须且只能指定 groupId 或 ungrouped=true。"])
            }
        case "rename":
            guard recordingID != nil else { throw NSError(domain: "TalkTuckControl", code: 1, userInfo: [NSLocalizedDescriptionKey: "rename 需要录音 UUID。"]) }
            guard let value = result.title, (1...200).contains(value.count), value.rangeOfCharacter(from: .newlines) == nil else {
                throw NSError(domain: "TalkTuckControl", code: 1, userInfo: [NSLocalizedDescriptionKey: "标题应为 1–200 个字符且不含换行。"])
            }
        case "speaker_rename":
            guard recordingID != nil, let speaker = result.speakerID, !speaker.isEmpty, speaker.count <= 200 else {
                throw NSError(domain: "TalkTuckControl", code: 1, userInfo: [NSLocalizedDescriptionKey: "speaker_rename 需要录音 UUID 与 speakerId。"])
            }
            guard let value = result.name, (1...60).contains(value.count), value.rangeOfCharacter(from: .newlines) == nil else {
                throw NSError(domain: "TalkTuckControl", code: 1, userInfo: [NSLocalizedDescriptionKey: "发言人姓名应为 1–60 个字符且不含换行。"])
            }
            if let target = result.targetSpeakerID, target.isEmpty || target.count > 200 {
                throw NSError(domain: "TalkTuckControl", code: 1, userInfo: [NSLocalizedDescriptionKey: "targetSpeakerId 无效。"])
            }
        case "speaker_merge":
            guard recordingID != nil, let source = result.speakerID, !source.isEmpty, source.count <= 200,
                  let target = result.targetSpeakerID, !target.isEmpty, target.count <= 200, source != target else {
                throw NSError(domain: "TalkTuckControl", code: 1, userInfo: [NSLocalizedDescriptionKey: "speaker_merge 需要不同的 source 与 target speakerId。"])
            }
        default: break
        }
        return result
    }
}

struct TalkTuckHotwordsRequest: Codable, Equatable {
    static let operations = ["list", "add", "remove"]
    var operation: String
    var words: [String]? = nil

    func validated() throws -> TalkTuckHotwordsRequest {
        guard Self.operations.contains(operation) else {
            throw NSError(domain: "TalkTuckControl", code: 1, userInfo: [NSLocalizedDescriptionKey: "不支持的热词操作：\(operation)"])
        }
        var result = self
        if operation == "list" { result.words = nil; return result }
        guard var words = words?.map({ $0.trimmingCharacters(in: .whitespacesAndNewlines) }), !words.isEmpty, words.count <= 100 else {
            throw NSError(domain: "TalkTuckControl", code: 1, userInfo: [NSLocalizedDescriptionKey: "\(operation) 需要 1–100 个热词。"])
        }
        words = words.filter { !$0.isEmpty }
        guard !words.isEmpty else { throw NSError(domain: "TalkTuckControl", code: 1, userInfo: [NSLocalizedDescriptionKey: "热词不能为空。"]) }
        if operation == "remove" {
            guard words.count == 1, (2...40).contains(words[0].unicodeScalars.count) else {
                throw NSError(domain: "TalkTuckControl", code: 1, userInfo: [NSLocalizedDescriptionKey: "remove 一次需要一个 2–40 个字符的热词。"])
            }
        } else {
            guard words.allSatisfy({ (2...40).contains($0.unicodeScalars.count) && $0.rangeOfCharacter(from: .newlines) == nil }) else {
                throw NSError(domain: "TalkTuckControl", code: 1, userInfo: [NSLocalizedDescriptionKey: "每个热词须为 2–40 个字符且不含换行。"])
            }
        }
        result.words = words
        return result
    }
}

struct TalkTuckJobRequest: Codable, Equatable {
    static let operations = ["cancel", "retry"]
    var operation: String
    var recordingID: UUID

    func validated() throws -> TalkTuckJobRequest {
        guard Self.operations.contains(operation) else {
            throw NSError(domain: "TalkTuckControl", code: 1, userInfo: [NSLocalizedDescriptionKey: "不支持的任务操作：\(operation)"])
        }
        return self
    }
}

struct TalkTuckClipRequest: Codable, Equatable {
    var recordingID: UUID
    var paragraphID: UUID? = nil
    var audioPart: Int? = nil
    var start: Double? = nil
    var end: Double? = nil
    var outputPath: String

    func validated() throws -> TalkTuckClipRequest {
        let trimmed = outputPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("/"), !trimmed.contains("\0"), URL(fileURLWithPath: trimmed).pathExtension.lowercased() == "m4a" else {
            throw NSError(domain: "TalkTuckControl", code: 1, userInfo: [NSLocalizedDescriptionKey: "outputPath 必须是绝对路径的 .m4a 文件。"])
        }
        var result = self
        result.outputPath = trimmed
        if let paragraphID {
            guard audioPart == nil, start == nil, end == nil else {
                throw NSError(domain: "TalkTuckControl", code: 1, userInfo: [NSLocalizedDescriptionKey: "paragraphId 与 audioPart/start/end 不能同时指定。"])
            }
            result.paragraphID = paragraphID
        } else {
            guard let part = audioPart, let from = start, let to = end, part >= 1,
                  from.isFinite, to.isFinite, from >= 0, to > from else {
                throw NSError(domain: "TalkTuckControl", code: 1, userInfo: [NSLocalizedDescriptionKey: "需要 paragraphId，或同时提供有效的 audioPart/start/end。"])
            }
            result.audioPart = part; result.start = from; result.end = to
        }
        return result
    }
}

struct TalkTuckDeliverRequest: Codable, Equatable {
    static let targets = ["feishu_minutes", "feishu_doc", "dingtalk_doc", "wecom_doc", "notion_doc"]
    var recordingID: UUID
    var target: String

    func validated() throws -> TalkTuckDeliverRequest {
        guard Self.targets.contains(target) else {
            throw NSError(domain: "TalkTuckControl", code: 1, userInfo: [NSLocalizedDescriptionKey: "target 仅支持 \(Self.targets.joined(separator: "、"))。"])
        }
        return self
    }
}

struct TalkTuckControlCommand: Codable {
    var id: UUID
    var action: String
    var createdAt: Date
    var importRequest: TalkTuckImportRequest? = nil
    var organizeRequest: TalkTuckOrganizeRequest? = nil
    var hotwordsRequest: TalkTuckHotwordsRequest? = nil
    var jobRequest: TalkTuckJobRequest? = nil
    var clipRequest: TalkTuckClipRequest? = nil
    var deliverRequest: TalkTuckDeliverRequest? = nil
}

enum TalkTuckControlQueue {
    static let actions = ["start_recording", "stop_recording", "pause_recording", "resume_recording", "retry_transcription"]
    static let importAction = "import_media"
    static let organizeAction = "organize"
    static let hotwordsAction = "hotwords"
    static let jobAction = "job"
    static let clipAction = "clip"
    static let deliverAction = "deliver"
    static let agentActions = [organizeAction, hotwordsAction, jobAction, clipAction, deliverAction]
    static let commandLifetime: TimeInterval = 30
    static let importCommandLifetime: TimeInterval = 300

    static func lifetime(_ action: String) -> TimeInterval { action == importAction ? importCommandLifetime : commandLifetime }

    static func requireContained(_ url: URL, root: URL) throws {
        guard url.resolvingSymlinksInPath().standardizedFileURL.path.hasPrefix(root.resolvingSymlinksInPath().standardizedFileURL.path + "/") else {
            throw NSError(domain: "TalkTuckControl", code: 2, userInfo: [NSLocalizedDescriptionKey: "控制目录路径不安全。"])
        }
    }

    static func result(_ id: UUID, root: URL) throws -> Data {
        let url = root.appendingPathComponent("Control/results/\(id.uuidString).json")
        try requireContained(url, root: root)
        return try Data(contentsOf: url)
    }

    private static func write(_ command: TalkTuckControlCommand, root: URL) throws {
        let directory = root.appendingPathComponent("Control/commands", isDirectory: true)
        try requireContained(directory, root: root)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent("\(command.id.uuidString).json")
        let data = try AgentCodec.encoder().encode(command)
        try data.write(to: url, options: .atomic)
    }

    static func enqueue(action: String, root: URL) throws -> TalkTuckControlCommand {
        guard actions.contains(action) else { throw NSError(domain: "TalkTuckControl", code: 1, userInfo: [NSLocalizedDescriptionKey: "不支持的控制动作：\(action)"]) }
        let command = TalkTuckControlCommand(id: UUID(), action: action, createdAt: Date())
        try write(command, root: root)
        return command
    }

    static func enqueueImport(_ request: TalkTuckImportRequest, root: URL) throws -> TalkTuckControlCommand {
        let sanitized = try request.validated()
        let command = TalkTuckControlCommand(id: UUID(), action: importAction, createdAt: Date(), importRequest: sanitized)
        try write(command, root: root)
        return command
    }

    static func enqueueAgent(_ action: String, root: URL, configure: (inout TalkTuckControlCommand) -> Void) throws -> TalkTuckControlCommand {
        guard agentActions.contains(action) else {
            throw NSError(domain: "TalkTuckControl", code: 1, userInfo: [NSLocalizedDescriptionKey: "不支持的 Agent 操作：\(action)"])
        }
        var command = TalkTuckControlCommand(id: UUID(), action: action, createdAt: Date())
        configure(&command)
        try write(command, root: root)
        return command
    }

    static func pending(root: URL) -> [(URL, TalkTuckControlCommand)] {
        let directory = root.appendingPathComponent("Control/commands", isDirectory: true)
        guard (try? requireContained(directory, root: root)) != nil else { return [] }
        guard let urls = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) else { return [] }
        return urls.sorted { $0.lastPathComponent < $1.lastPathComponent }.compactMap { url in
            guard (try? requireContained(url, root: root)) != nil else { return nil }
            guard let command = try? AgentCodec.decoder().decode(TalkTuckControlCommand.self, from: Data(contentsOf: url)) else { return nil }
            return (url, command)
        }
    }

    /// Remove a command already claimed for async processing so the next poll does not repeat it.
    @discardableResult
    static func claim(_ url: URL, root: URL) -> Bool {
        guard (try? requireContained(url, root: root)) != nil else { return false }
        do { try FileManager.default.removeItem(at: url); return true } catch { return false }
    }

    static func complete(id: UUID, root: URL, result: String, accepted: Bool = true, details: [String: Any] = [:]) {
        let completed = root.appendingPathComponent("Control/results", isDirectory: true)
        guard (try? requireContained(completed, root: root)) != nil else { return }
        var payload: [String: Any] = ["status": accepted ? "accepted" : "rejected", "result": result, "finishedAt": ISO8601DateFormatter().string(from: Date())]
        for (key, value) in details where payload[key] == nil { payload[key] = value }
        let resultURL = completed.appendingPathComponent("\(id.uuidString).json")
        try? FileManager.default.createDirectory(at: completed, withIntermediateDirectories: true)
        if let data = try? JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys]) { try? data.write(to: resultURL, options: .atomic) }
    }

    static func finish(_ url: URL, root: URL, result: String, accepted: Bool = true, details: [String: Any] = [:]) {
        guard (try? requireContained(url, root: root)) != nil else { return }
        let id = UUID(uuidString: url.deletingPathExtension().lastPathComponent) ?? UUID()
        complete(id: id, root: root, result: result, accepted: accepted, details: details)
        try? FileManager.default.removeItem(at: url)
    }
}
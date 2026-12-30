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
    static let supportedLanguages = ["zh", "yue", "en", "auto"]

    var paths: [String]
    var language: String? = nil
    var hotwords: [String]? = nil
    var context: String? = nil
    var force: Bool = false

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
        return result
    }
}

struct TalkTuckControlCommand: Codable {
    var id: UUID
    var action: String
    var createdAt: Date
    var importRequest: TalkTuckImportRequest? = nil
}

enum TalkTuckControlQueue {
    static let actions = ["start_recording", "stop_recording", "pause_recording", "resume_recording", "retry_transcription"]
    static let importAction = "import_media"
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
import Foundation

/// 对外只读契约；与内部MeetingRecord分离，禁止将凭据或历史AI内容透传。
struct AgentAudio: Codable, Equatable {
    var part: Int
    var path: String
    var mime: String
    var duration: Double?
    var available: Bool
}
struct AgentSpeaker: Codable, Equatable {
    var id: String
    var name: String
    /// True when the speaker carries a real name (voiceprint match or user rename) instead of a placeholder label.
    var named: Bool? = nil
}
struct AgentParagraph: Codable, Equatable {
    var id: UUID
    var text: String
    var separator: String
    var start: Double?
    var end: Double?
    var audioPart: Int?
    var localStart: Double?
    var speakers: [String]
    var speakerIDs: [String]
    /// Partial aligned speech bounds, not exact timestamps for the full text.
    var alignedStart: Double? = nil
    var alignedEnd: Double? = nil
    /// start/end are monotonic estimates from neighbouring anchors, not exact word timing.
    var timingEstimated: Bool? = nil
}
struct AgentCollection: Codable, Equatable {
    var id: UUID
    var name: String
}
struct AgentOrganization: Codable, Equatable {
    var revision = 0
    var group: AgentCollection?
}
/// Machine-readable job state for agents. `stage` is one of:
/// queued, transcribing, analyzing_speakers, completed, partial, failed, interrupted, recording, not_requested.
struct AgentProcessing: Codable, Equatable {
    var stage: String
    var errorCode: String? = nil
    var message: String? = nil
}
struct AgentReadiness: Codable, Equatable {
    /// Final transcript text is saved and usable.
    var transcript: Bool
    /// Speaker analysis raw status: notStarted, processing, completed, partial, failed, cancelled.
    var speakers: String
    /// Transcript text can be consumed now, even if speaker analysis is still incomplete.
    var usable: Bool
}
struct AgentImportInfo: Codable, Equatable {
    var originalFileName: String
    var mediaKind: String
    var contentHash: String
    var byteSize: Int64? = nil
    var sourceURL: String? = nil
    var externalID: String? = nil
}
/// Options actually applied to this transcription run, so an agent can state provenance.
struct AgentAppliedOptions: Codable, Equatable {
    var language: String
    var personalHotwordCount: Int
    var requestHotwordCount: Int
    var contextProvided: Bool
}
struct AgentRecording: Codable, Equatable {
    var schemaVersion = 2
    var organization: AgentOrganization? = nil
    var id: UUID
    var title: String
    var createdAt: Date
    var updatedAt: Date
    var status: String
    var language: String
    var duration: Double
    var revision: Int
    var contentDigest: String
    var transcriptionReady: Bool
    var speakerAnalysisStatus: String
    var ready: Bool
    var finalText: String
    var originalSubtitles: String
    var markdown: String
    var paragraphs: [AgentParagraph]
    var audioFiles: [AgentAudio]
    var speakers: [AgentSpeaker]
    var transcriptionEngine: String?
    var previewEngine: String?
    var captureWarnings: [String]? = nil
    var previewIsFinal = false
    var livePreview: String?
    var legacyContentAvailable: Bool
    var processing: AgentProcessing? = nil
    var readiness: AgentReadiness? = nil
    var importInfo: AgentImportInfo? = nil
    var appliedOptions: AgentAppliedOptions? = nil
}
struct AgentChange: Codable {
    var metadataRevision: Int? = nil
    var sequence: Int
    var id: UUID
    var revision: Int
    var kind: String
}
struct AgentChanges: Codable {
    var cursor: Int
    var resyncRequired: Bool
    var events: [AgentChange]
}
enum AgentCodec {
    static func encoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return encoder
    }
    static func decoder() -> JSONDecoder {
        let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .iso8601; return decoder
    }
}

extension AgentRecording {
    static let terminalStages: Set<String> = ["completed", "partial", "failed", "interrupted", "not_requested"]

    static func derivedStage(status: String, queued: Bool, transcriptionReady: Bool, speakerAnalysisStatus: String) -> String {
        if status == "recording" { return "recording" }
        if status == "transcribing" { return "transcribing" }
        if status == "failed" { return "failed" }
        if status == "interrupted" { return "interrupted" }
        if queued { return "queued" }
        if transcriptionReady {
            switch speakerAnalysisStatus {
            case "processing": return "analyzing_speakers"
            case "completed": return "completed"
            default: return "partial"
            }
        }
        return "not_requested"
    }

    static func derivedReadiness(transcriptionReady: Bool, speakerAnalysisStatus: String) -> AgentReadiness {
        AgentReadiness(transcript: transcriptionReady, speakers: speakerAnalysisStatus, usable: transcriptionReady)
    }

    /// Older schema v1 snapshots have no job fields; derive them from existing status without rewriting the file.
    mutating func fillLegacyFields() {
        if readiness == nil {
            readiness = Self.derivedReadiness(transcriptionReady: transcriptionReady, speakerAnalysisStatus: speakerAnalysisStatus)
        }
        if processing == nil {
            let stage = Self.derivedStage(status: status, queued: false, transcriptionReady: transcriptionReady, speakerAnalysisStatus: speakerAnalysisStatus)
            var errorCode: String? = nil
            if stage == "failed" { errorCode = "transcription_failed" }
            else if stage == "interrupted" { errorCode = "interrupted" }
            else if stage == "partial" {
                switch speakerAnalysisStatus {
                case "cancelled": errorCode = "speakers_cancelled"
                default: errorCode = nil
                }
            }
            processing = AgentProcessing(stage: stage, errorCode: errorCode, message: nil)
        }
        if speakers.contains(where: { $0.named == nil }) {
            speakers = speakers.map { speaker in
                var value = speaker
                if value.named == nil { value.named = AgentSpeaker.isNamed(value.name) }
                return value
            }
        }
    }
}

extension AgentSpeaker {
    static func isNamed(_ name: String) -> Bool {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != "未命名发言人" else { return false }
        if trimmed.range(of: #"^发言人\s*[0-9]+$"#, options: .regularExpression) != nil { return false }
        return !["麦克风", "系统声音", "原有正文", "发言人未确定", "重叠发言"].contains(trimmed)
    }
}

/// 只读访问发布目录；不恢复会议、不创建目录、不启动App或模型。
struct AgentReadStore {
    let root: URL
    func read(_ id: UUID, includePreview: Bool = false) throws -> AgentRecording {
        let url = root.appendingPathComponent("recordings/\(id.uuidString)/record.json")
        let base = root.resolvingSymlinksInPath().standardizedFileURL.path + "/"
        guard url.resolvingSymlinksInPath().standardizedFileURL.path.hasPrefix(base) else { throw AgentReadError.unsafePath }
        var record = try AgentCodec.decoder().decode(AgentRecording.self, from: Data(contentsOf: url))
        guard [1, 2].contains(record.schemaVersion), record.id == id else { throw AgentReadError.invalidRecord }
        if record.schemaVersion < 2 { record.fillLegacyFields() }
        if !includePreview { record.livePreview = nil }
        return record
    }
    func list() throws -> [AgentRecording] {
        if !FileManager.default.fileExists(atPath: root.appendingPathComponent("recordings").path) { return [] }
        let directories = try FileManager.default.contentsOfDirectory(at: root.appendingPathComponent("recordings"), includingPropertiesForKeys: nil)
        return try directories.compactMap { directory -> AgentRecording? in
            guard let id = UUID(uuidString: directory.lastPathComponent) else { return nil }
            return try read(id)
        }.sorted { $0.createdAt > $1.createdAt }
    }
    func changes(since cursor: Int) throws -> AgentChanges {
        let events = try AgentCodec.decoder().decode([AgentChange].self, from: Data(contentsOf: root.appendingPathComponent("events.json")))
        let latest = events.last?.sequence ?? 0
        let first = events.first?.sequence ?? 1
        let resync = cursor < first - 1 || cursor > latest || cursor < 0
        return AgentChanges(cursor: latest, resyncRequired: resync, events: resync ? [] : events.filter { $0.sequence > cursor })
    }
}
enum AgentReadError: LocalizedError {
    case unsafePath, invalidRecord
    var errorDescription: String? { "本机转录快照无效或路径不安全，请在App设置中重新发布。" }
}

extension AgentRecording {
    func matches(query: String = "", groupID: UUID? = nil, ungrouped: Bool = false) -> Bool {
        if let groupID, organization?.group?.id != groupID { return false }
        if ungrouped && organization?.group != nil { return false }
        let searchable = [title, finalText, organization?.group?.name ?? ""]
        return query.isEmpty || searchable.joined(separator: "\n").localizedStandardContains(query)
    }
}
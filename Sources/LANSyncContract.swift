import Foundation
import CryptoKit

// Versioned independently from either app's persisted recording model.
// File paths on the receiving device are constructed locally from these components.
struct LANSyncSpeaker: Codable, Equatable {
    let id: UUID
    let name: String
}
struct LANSyncParagraph: Codable, Equatable {
    var id: UUID = UUID()
    let text: String
    let startMs: Int?
    let endMs: Int?
    let speaker: String?
    var separator: String? = nil
    var speakers: [LANSyncSpeaker] = []
}

/// AI 总结的来源信息（与 iPhone `BYOKSummary` 的 model/source/format 字段一致）。
struct LANSyncSummaryInfo: Codable, Equatable {
    var model: String? = nil
    var source: String? = nil
    var format: String? = nil
}

struct LANSyncFile: Codable, Equatable {
    let components: [String]
    let byteCount: Int64
    let sha256: String
    var timelineStartMs: Int? = nil
    var durationMs: Int? = nil
}

/// 录音时的用户标记：重点（bookmark）或照片。照片字节与音频一起按 `LANSyncFile` 校验传输。
struct LANSyncEvent: Codable, Equatable {
    var id: UUID = UUID()
    /// "highlight" 或 "photo"。
    let kind: String
    let timeMs: Int
    /// 仅照片事件携带；位于 `LANSyncRecord.photoEvents` 的同一顺序。
    var photo: LANSyncFile? = nil
}

struct LANSyncRecord: Codable, Equatable {
    let schemaVersion: Int
    let id: UUID
    let title: String
    let createdAt: Date
    let durationMs: Int
    let language: String
    let paragraphs: [LANSyncParagraph]
    /// 本机可按「同步内容」选项在写入前清空总结字段。
    var summary: String?
    /// Either an ordinary audio file or a final manifest plus all of its original segments.
    let audio: [LANSyncFile]
    let entryPoint: [String]
    var source: String = "iphone"
    var transcriptOrigin: String = "local"
    var transcriptionState: String? = nil
    /// iPhone 端 AI 总结的来源信息（模型名、转写来源、格式），用于 Mac 端标题「<模型> 总结」与来源行。
    var summaryInfo: LANSyncSummaryInfo? = nil
    /// iPhone 端 AI 总结的图片（信息图）与结构化正文；旧版客户端会忽略这些可选字段。
    var visualSummary: VisualSummary? = nil
    /// 旧版独立脑图；新版的「脑图」在 `visualSummary.mind` 中，这里一并保留以便升级前的记录也能同步。
    var mindMap: RecordingMindMap? = nil
    /// 录音时的重点标记与照片；旧版客户端会忽略这些可选字段。
    var events: [LANSyncEvent]? = nil
    /// iPhone 端已删除本地音频（只保留文字、总结与标记），此时 `audio` 与 `entryPoint` 为空。
    var audioRemoved: Bool? = nil

    var photoEvents: [LANSyncEvent] { (events ?? []).filter { $0.kind == "photo" } }
    /// 发送端按此顺序传文件：先 `audio`，再 `events` 中照片事件的顺序。
    var transferFiles: [LANSyncFile] { audio + photoEvents.compactMap(\.photo) }

    func validate() throws {
        guard schemaVersion == 1, !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              title.utf8.count <= 4096, language.utf8.count <= 64,
              ["iphone", "watch", "macos", "imported", "unknown"].contains(source),
              ["local", "remote", "notGenerated"].contains(transcriptOrigin),
              (transcriptionState == nil || ["notRequested", "queued", "processing", "ready", "noSpeech", "failed", "needsModel", "interrupted"].contains(transcriptionState!)),
              durationMs >= 0, paragraphs.count <= 100_000, Set(paragraphs.map(\.id)).count == paragraphs.count,
              (summary?.utf8.count ?? 0) <= 8 * 1024 * 1024,
              Self.optionalEncodedSize(visualSummary) <= 2 * 1024 * 1024,
              Self.optionalEncodedSize(mindMap) <= 2 * 1024 * 1024,
              (summaryInfo.map { ($0.model?.utf8.count ?? 0) <= 128 && ($0.source?.utf8.count ?? 0) <= 64 && ($0.format?.utf8.count ?? 0) <= 64 } ?? true),
              audio.count <= 100_001 else { throw LANSyncFailure.invalidManifest }
        var names = Set<String>()
        let removed = audioRemoved == true
        if removed {
            guard audio.isEmpty, entryPoint.isEmpty else { throw LANSyncFailure.invalidManifest }
        } else {
            guard !audio.isEmpty, Self.safeComponents(entryPoint), audio.contains(where: { $0.components == entryPoint }) else { throw LANSyncFailure.invalidManifest }
        }
        for file in audio { try Self.validate(file, names: &names, allowsTimeline: true) }
        let events = self.events ?? []
        guard events.count <= 4000, Set(events.map(\.id)).count == events.count else { throw LANSyncFailure.invalidManifest }
        var photoCount = 0
        for event in events {
            guard event.timeMs >= 0, event.timeMs <= 2_147_483_647 else { throw LANSyncFailure.invalidManifest }
            switch event.kind {
            case "highlight":
                guard event.photo == nil else { throw LANSyncFailure.invalidManifest }
            case "photo":
                guard let photo = event.photo else { throw LANSyncFailure.invalidManifest }
                photoCount += 1
                guard photoCount <= 500, photo.byteCount <= 16 * 1024 * 1024 else { throw LANSyncFailure.invalidManifest }
                try Self.validate(photo, names: &names, allowsTimeline: false)
            default:
                throw LANSyncFailure.invalidManifest
            }
        }
        for paragraph in paragraphs {
            guard paragraph.text.utf8.count <= 1024 * 1024, (paragraph.speaker?.utf8.count ?? 0) <= 4096,
                  (paragraph.separator?.utf8.count ?? 0) <= 4096, paragraph.speakers.count <= 16,
                  Set(paragraph.speakers.map(\.id)).count == paragraph.speakers.count,
                  paragraph.speakers.allSatisfy({ $0.name.utf8.count <= 4096 }),
                  (paragraph.startMs == nil && paragraph.endMs == nil) ||
                  (paragraph.startMs != nil && paragraph.endMs != nil && paragraph.startMs! >= 0 && paragraph.endMs! >= paragraph.startMs!) else {
                throw LANSyncFailure.invalidManifest
            }
        }
    }

    private static func validate(_ file: LANSyncFile, names: inout Set<String>, allowsTimeline: Bool) throws {
        guard safeComponents(file.components), file.byteCount > 0,
              file.sha256.utf8.count == 64,
              file.sha256.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }),
              ((file.timelineStartMs == nil && file.durationMs == nil) ||
               (allowsTimeline && file.timelineStartMs != nil && file.durationMs != nil && file.timelineStartMs! >= 0 && file.durationMs! > 0 &&
                file.timelineStartMs! <= Int.max - file.durationMs!)),
              names.insert(file.components.joined(separator: "/").precomposedStringWithCanonicalMapping.lowercased()).inserted else { throw LANSyncFailure.invalidManifest }
    }

    private static func optionalEncodedSize<T: Encodable>(_ value: T?) -> Int {
        guard let value, let data = try? JSONEncoder().encode(value) else { return 0 }
        return data.count
    }

    static func safeComponents(_ components: [String]) -> Bool {
        !components.isEmpty && components.count <= 4 && components.allSatisfy {
            !$0.isEmpty && $0 != "." && $0 != ".." && $0.utf8.count <= 128 &&
            !$0.contains("/") && !$0.contains("\\") && !$0.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) })
        }
    }
}

enum LANSyncFailure: Error { case invalidManifest, invalidFile, integrity }

enum LANSyncIntegrity {
    static func stableID(_ value: String) -> UUID {
        var bytes = Array(SHA256.hash(data: Data(value.utf8)).prefix(16))
        bytes[6] = (bytes[6] & 0x0f) | 0x50; bytes[8] = (bytes[8] & 0x3f) | 0x80
        return UUID(uuid: (bytes[0],bytes[1],bytes[2],bytes[3],bytes[4],bytes[5],bytes[6],bytes[7],bytes[8],bytes[9],bytes[10],bytes[11],bytes[12],bytes[13],bytes[14],bytes[15]))
    }
    /// Incremental hashing keeps memory bounded for long recordings.
    static func digest(_ url: URL) throws -> (sha256: String, byteCount: Int64) {
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        guard url.isFileURL, values.isRegularFile == true, values.isSymbolicLink != true else { throw LANSyncFailure.invalidFile }
        let input = try FileHandle(forReadingFrom: url)
        defer { try? input.close() }
        var hash = SHA256(), count: Int64 = 0
        while let bytes = try input.read(upToCount: 1024 * 1024), !bytes.isEmpty {
            try Task.checkCancellation()
            guard count <= Int64.max - Int64(bytes.count) else { throw LANSyncFailure.invalidFile }
            count += Int64(bytes.count)
            hash.update(data: bytes)
        }
        guard count > 0 else { throw LANSyncFailure.invalidFile }
        return (hash.finalize().map { String(format: "%02x", $0) }.joined(), count)
    }

    static func verify(_ url: URL, against expected: LANSyncFile) throws {
        let actual = try digest(url)
        guard actual.byteCount == expected.byteCount, actual.sha256 == expected.sha256 else { throw LANSyncFailure.integrity }
    }
}

// MARK: - 每日回顾（从已配对 iPhone 同步到 Mac 的每日回顾报告）

/// One day's review written on the iPhone. The Mac shows it as-is while an
/// iPhone is paired; without a paired iPhone (or before today's report arrives)
/// the Mac derives its own digest from local recordings.
struct LANSyncDailyReview: Codable, Equatable {
    let schemaVersion: Int
    let day: String
    var headline: String? = nil
    var introduction: String? = nil
    var care: String? = nil
    var deadlines: [LANSyncDailyDeadline] = []
    var items: [LANSyncDailyReviewItem] = []
    var incomplete: Bool = false
    var generatedAt: Double
    var userEdited: Bool = false
    var scene: LANSyncDailyScene? = nil

    func validate() throws {
        let scalars = Array(day.utf8)
        guard schemaVersion == 1, scalars.count == 10,
              scalars.enumerated().allSatisfy({ $0.offset == 4 || $0.offset == 7 ? $0.element == 0x2d : (0x30...0x39).contains($0.element) }),
              generatedAt.isFinite, generatedAt >= 0,
              (headline?.utf8.count ?? 0) <= 8_000,
              (introduction?.utf8.count ?? 0) <= 32_000,
              (care?.utf8.count ?? 0) <= 4_000,
              deadlines.count <= 50, items.count <= 200 else { throw LANSyncFailure.invalidManifest }
        for deadline in deadlines {
            guard !deadline.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  deadline.text.utf8.count <= 2_000 else { throw LANSyncFailure.invalidManifest }
        }
        for item in items {
            guard !item.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  item.title.utf8.count <= 4_000, item.text.utf8.count <= 32_000,
                  !item.section.isEmpty, item.section.utf8.count <= 64,
                  item.recordingIDs.count <= 200 else { throw LANSyncFailure.invalidManifest }
        }
        if let scene {
            guard scene.mode.utf8.count <= 32, scene.tone.utf8.count <= 16,
                  scene.weather.utf8.count <= 16, scene.horizon.isFinite else { throw LANSyncFailure.invalidManifest }
        }
    }
}

struct LANSyncDailyDeadline: Codable, Equatable {
    let text: String
    var recordingID: UUID? = nil
}

struct LANSyncDailyReviewItem: Codable, Equatable {
    let section: String
    let title: String
    let text: String
    var recordingIDs: [UUID] = []
}

struct LANSyncDailyScene: Codable, Equatable {
    let mode: String
    let tone: String
    let weather: String
    let horizon: Double
}

struct LANSyncDailyReviewBatch: Codable, Equatable {
    let schemaVersion: Int
    let reviews: [LANSyncDailyReview]

    func validate() throws {
        guard schemaVersion == 1, !reviews.isEmpty, reviews.count <= 500,
              Set(reviews.map(\.day)).count == reviews.count else { throw LANSyncFailure.invalidManifest }
        for review in reviews { try review.validate() }
    }
}

/// 一条可匹配的声纹样本（192 维向量与质量）。新版附带样本录音片段的总字节数，
/// 音频本身按 `LANSyncVoiceprintAudioChunk` 分块跟在人物批次之后传输；旧版客户端不带该字段。
struct LANSyncVoiceprintSample: Codable, Equatable {
    let id: UUID
    let model: String
    let vector: [Float]
    let quality: Float
    let created: Date
    var audioByteCount: Int? = nil

    func validate() throws {
        guard model == "campplus-v2-f316edbc", vector.count == 192, vector.allSatisfy(\.isFinite),
              quality.isFinite, quality >= 0, quality <= 1 else { throw LANSyncFailure.invalidManifest }
        let norm = vector.reduce(Float.zero) { $0 + $1 * $1 }.squareRoot()
        guard norm.isFinite, norm >= 0.98, norm <= 1.02 else { throw LANSyncFailure.invalidManifest }
        if let audioByteCount {
            guard audioByteCount >= 44, audioByteCount <= LANSyncVoiceprintAudioChunk.maximumBytes else { throw LANSyncFailure.invalidManifest }
        }
    }
}

/// 声纹样本录音片段的分块：16 kHz 单声道 PCM WAV 超过单条 128 KB 的同步上限，
/// 因此按固定偏移分块跟在人物批次之后发送；接收端按 `offset` 拼接，`final` 块写完后即可试听。
struct LANSyncVoiceprintAudioChunk: Codable, Equatable {
    static let maximumBytes = 2 * 1024 * 1024
    let sampleID: UUID
    let offset: Int
    let totalBytes: Int
    let final: Bool
    let bytes: Data

    func validate() throws {
        guard totalBytes >= 44, totalBytes <= Self.maximumBytes,
              offset >= 0, !bytes.isEmpty,
              bytes.count <= totalBytes, offset <= totalBytes - bytes.count,
              final == (offset + bytes.count == totalBytes) else { throw LANSyncFailure.invalidManifest }
    }
}

struct LANSyncVoiceprintPerson: Codable, Equatable {
    let id: UUID
    let name: String
    let enabled: Bool
    let aliases: [String]?
    let samples: [LANSyncVoiceprintSample]

    func validate() throws {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, name.count <= 80,
              (aliases?.count ?? 0) <= 8, (aliases ?? []).allSatisfy({ $0.count <= 80 }),
              samples.count <= LANSyncVoiceprintBatch.maximumSamplesPerPerson,
              Set(samples.map(\.id)).count == samples.count else { throw LANSyncFailure.invalidManifest }
        for sample in samples { try sample.validate() }
    }
}

/// 声纹库按人物分批同步：第一批 `reset` 清掉上一轮同步内容，最后一批 `final` 标记完整快照结束。
/// 人物和元数据随每批携带，接收端按 `revision` 逐批合并，保留本机新录的样本；
/// 样本录音片段作为独立分块批次紧跟对应人物批次发送。
struct LANSyncVoiceprintBatch: Codable, Equatable {
    static let maximumSamplesPerPerson = 10
    let schemaVersion: Int
    let revision: UUID
    let updatedAt: Date
    var reset: Bool = false
    var final: Bool = false
    var myPersonID: UUID? = nil
    var matchingThreshold: Int? = nil
    var automatic: Bool? = nil
    var person: LANSyncVoiceprintPerson? = nil
    var audioChunk: LANSyncVoiceprintAudioChunk? = nil

    func validate() throws {
        guard schemaVersion == 1 else { throw LANSyncFailure.invalidManifest }
        if let audioChunk {
            guard !reset, !final, person == nil else { throw LANSyncFailure.invalidManifest }
            try audioChunk.validate()
        } else {
            guard final || person != nil, reset || final || person != nil else { throw LANSyncFailure.invalidManifest }
        }
        if let matchingThreshold, !(1...95).contains(matchingThreshold) { throw LANSyncFailure.invalidManifest }
        if let person { try person.validate() }
    }
}

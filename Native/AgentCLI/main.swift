import Foundation
import CoreFoundation

func jsonValue<T: Encodable>(_ value: T) throws -> Any { try JSONSerialization.jsonObject(with: AgentCodec.encoder().encode(value), options: [.fragmentsAllowed]) }
func output(_ value: Any) throws {
    let data = try JSONSerialization.data(withJSONObject: value, options: [.sortedKeys, .fragmentsAllowed, .withoutEscapingSlashes])
    FileHandle.standardOutput.write(data); FileHandle.standardOutput.write(Data("\n".utf8))
}
func isoString(_ date: Date) -> String { ISO8601DateFormatter().string(from: date) }
func summaries(_ store: AgentReadStore, query: String = "", groupID: UUID? = nil, ungrouped: Bool = false) throws -> [[String: Any]] {
    try store.list().filter { $0.matches(query: query, groupID: groupID, ungrouped: ungrouped) }.map { record in
        var row: [String: Any] = ["id": record.id.uuidString, "title": record.title, "status": record.status, "revision": record.revision,
            "transcriptionReady": record.transcriptionReady, "ready": record.ready, "speakerAnalysisStatus": record.speakerAnalysisStatus,
            "stage": record.processing?.stage ?? "completed"]
        if let organization = record.organization { row["organization"] = try jsonValue(organization) }
        if let processing = record.processing, processing.errorCode != nil { row["errorCode"] = processing.errorCode }
        return row
    }
}
func uuid(_ value: String?) throws -> UUID {
    guard let value, let id = UUID(uuidString: value) else { throw CLIError.message("需要有效的录音UUID。") }; return id
}
enum CLIError: LocalizedError {
    case message(String)
    var errorDescription: String? { if case let .message(message) = self { return message }; return nil }
}
let defaultAgentRoot = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("TalkTuck/AgentData")
let ownApplicationURL = AgentSetup.applicationURL(executable: URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath())
func setup(_ root: URL) -> AgentSetup { AgentSetup(appURL: ownApplicationURL, dataRoot: root) }
func runtime(_ root: URL) throws -> Any {
    do { return try jsonValue(TalkTuckRuntimeStatus.read(root: root)) }
    catch { return ["available": false, "reason": "App 未运行、状态尚未就绪或状态文件不可读取。"] as [String: Any] }
}
func launchApp(root: URL) throws {
    guard root.standardizedFileURL.resolvingSymlinksInPath() == defaultAgentRoot.standardizedFileURL.resolvingSymlinksInPath(),
          ownApplicationURL.pathExtension == "app",
          let bundleID = NSDictionary(contentsOf: ownApplicationURL.appendingPathComponent("Contents/Info.plist"))?["CFBundleIdentifier"] as? String,
          ["com.xsg.talktuck", "com.talktuck.app"].contains(bundleID) else {
        throw CLIError.message("仅支持启动当前安装包和默认资料目录的 App；自定义目录不会唤起其他 App。")
    }
    let task = Process(); task.executableURL = URL(fileURLWithPath: "/usr/bin/open"); task.arguments = [ownApplicationURL.path]
    // Keep stdio MCP's stdout exclusively for JSON-RPC.
    task.standardOutput = FileHandle.nullDevice; task.standardError = FileHandle.nullDevice
    try task.run(); task.waitUntilExit()
    guard task.terminationStatus == 0 else { throw CLIError.message("未能打开 TalkTuck，请手动打开后重试。") }
}
func launchIfRequested(_ launch: Bool, action: String, root: URL) throws {
    guard launch else { return }
    guard action == "start_recording" || action == TalkTuckControlQueue.importAction else {
        throw CLIError.message("--launch 仅支持 start_recording 与导入。")
    }
    try launchApp(root: root)
}
func runtimeReady(root: URL) -> Bool {
    (try? TalkTuckRuntimeStatus.read(root: root))?.available == true
}
func recordIsTerminal(_ record: AgentRecording) -> Bool {
    AgentRecording.terminalStages.contains(record.processing?.stage ?? "completed")
}
/// Poll published snapshots (never the internal library) until terminal state or deadline.
func waitForRecord(_ store: AgentReadStore, id: UUID, deadline: Date) -> (record: AgentRecording?, timedOut: Bool) {
    var latest: AgentRecording?
    while true {
        if let record = try? store.read(id) {
            latest = record
            if recordIsTerminal(record) { return (record, false) }
        }
        if Date() >= deadline { return (latest, true) }
        usleep(250_000)
    }
}
/// Enqueue one import command and wait for its acceptance result file (paths are validated by the App).
func runImport(_ request: TalkTuckImportRequest, root: URL, launch: Bool, deadline: Date) throws -> [String: Any] {
    if !runtimeReady(root: root) {
        guard launch else { throw CLIError.message("TalkTuck 未运行：请先打开 TalkTuck，或带上 --launch。") }
        try launchApp(root: root)
        let readyDeadline = min(deadline, Date().addingTimeInterval(20))
        while !runtimeReady(root: root) {
            guard Date() < readyDeadline else { throw CLIError.message("已请求启动 TalkTuck，但 App 尚未就绪，请稍后重试。") }
            usleep(200_000)
        }
    }
    let command = try TalkTuckControlQueue.enqueueImport(request, root: root)
    let resultURL = root.appendingPathComponent("Control/results/\(command.id.uuidString).json")
    while true {
        if let data = try? Data(contentsOf: resultURL), let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] {
            var value = object
            value["commandId"] = command.id.uuidString
            value["accepted"] = (object["status"] as? String) == "accepted"
            return value
        }
        guard Date() < deadline else {
            throw CLIError.message("等待导入结果超时。命令已排队，可稍后执行 result \(command.id.uuidString)。")
        }
        usleep(200_000)
    }
}
/// Collect final records for accepted import items when waiting.
func attachRecordings(_ result: inout [String: Any], store: AgentReadStore, deadline: Date) throws {
    let items = result["items"] as? [[String: Any]] ?? []
    var recordings: [[String: Any]] = []
    var timedOut = false
    for item in items {
        guard let status = item["status"] as? String, status != "failed",
              let idString = item["recordingId"] as? String, let id = UUID(uuidString: idString) else { continue }
        let outcome = waitForRecord(store, id: id, deadline: deadline)
        if outcome.timedOut { timedOut = true }
        if let record = outcome.record, let object = (try jsonValue(record)) as? [String: Any] { recordings.append(object) }
    }
    result["recordings"] = recordings
    if timedOut { result["timedOut"] = true }
}
func stringArrayArgument(_ value: Any?, name: String) throws -> [String]? {
    guard let value else { return nil }
    guard let array = value as? [Any] else { throw CLIError.message("\(name) 必须是字符串数组。") }
    var result: [String] = []
    for item in array {
        guard let text = item as? String else { throw CLIError.message("\(name) 必须是字符串数组。") }
        result.append(text)
    }
    return result
}
func isBooleanNumber(_ value: Any) -> Bool {
    if let number = value as? NSNumber { return CFGetTypeID(number) == CFBooleanGetTypeID() }
    return value is Bool
}
func boolArgument(_ value: Any?, name: String) throws -> Bool? {
    guard let value else { return nil }
    if let number = value as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() { return number.boolValue }
    if let flag = value as? Bool, type(of: value) == Bool.self { return flag }
    throw CLIError.message("\(name) 必须是布尔值。")
}
func intArgument(_ value: Any?, name: String) throws -> Int? {
    guard let value else { return nil }
    guard let number = value as? NSNumber, !isBooleanNumber(value) else { throw CLIError.message("\(name) 必须是整数。") }
    let double = number.doubleValue
    guard double.isFinite, double.rounded() == double, let int = Int(exactly: double) else { throw CLIError.message("\(name) 必须是整数。") }
    return int
}
func doubleArgument(_ value: Any?, name: String) throws -> Double? {
    guard let value else { return nil }
    guard let number = value as? NSNumber, !isBooleanNumber(value) else { throw CLIError.message("\(name) 必须是数字。") }
    return number.doubleValue
}

// MARK: - Shared Agent command helpers

func requireRunningApp(root: URL) throws {
    guard runtimeReady(root: root) else { throw CLIError.message("TalkTuck 未运行或状态已过期：请先打开 TalkTuck。") }
}
func waitForResult(commandID: UUID, root: URL, deadline: Date) throws -> [String: Any] {
    let resultURL = root.appendingPathComponent("Control/results/\(commandID.uuidString).json")
    while true {
        if let data = try? Data(contentsOf: resultURL), let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] {
            var value = object
            value["commandId"] = commandID.uuidString
            value["accepted"] = (object["status"] as? String) == "accepted"
            return value
        }
        guard Date() < deadline else {
            throw CLIError.message("等待结果超时。命令已排队，可稍后执行 result \(commandID.uuidString)。")
        }
        usleep(200_000)
    }
}
func enqueueAgentOnly(action: String, root: URL, configure: (inout TalkTuckControlCommand) -> Void) throws -> [String: Any] {
    try requireRunningApp(root: root)
    let command = try TalkTuckControlQueue.enqueueAgent(action, root: root, configure: configure)
    return ["accepted": true, "commandId": command.id.uuidString, "action": action, "status": "queued"]
}
func enqueueAgentAndWait(action: String, root: URL, timeout: TimeInterval, configure: (inout TalkTuckControlCommand) -> Void) throws -> [String: Any] {
    try requireRunningApp(root: root)
    let command = try TalkTuckControlQueue.enqueueAgent(action, root: root, configure: configure)
    return try waitForResult(commandID: command.id, root: root, deadline: Date().addingTimeInterval(timeout))
}
func parsedDate(_ raw: String, endOfDay: Bool = false) throws -> Date {
    let iso = ISO8601DateFormatter()
    if let value = iso.date(from: raw) { return value }
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX"); formatter.timeZone = .current; formatter.dateFormat = "yyyy-MM-dd"
    guard let value = formatter.date(from: raw) else { throw CLIError.message("日期格式应为 YYYY-MM-DD 或 ISO8601：\(raw)") }
    return endOfDay ? value.addingTimeInterval(86_399.999) : value
}

struct SearchOptions {
    var query: String
    var from: Date? = nil
    var to: Date? = nil
    var speaker: String? = nil
    var groupID: UUID? = nil
    var ungrouped = false
    var stage: String? = nil
    var limit = 50
    var offset = 0
}

func contains(_ text: String, _ query: String) -> Bool {
    text.range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) != nil
}
func searchSnippet(_ text: String, query: String, radius: Int = 60) -> String {
    let clean = text.replacingOccurrences(of: "\n", with: " ").replacingOccurrences(of: "\r", with: " ")
    guard let range = clean.range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) else {
        let prefix = String(clean.prefix(radius * 2))
        return prefix.count < clean.count ? prefix + "…" : prefix
    }
    let lower = clean.index(range.lowerBound, offsetBy: -radius, limitedBy: clean.startIndex) ?? clean.startIndex
    let upper = clean.index(range.upperBound, offsetBy: radius, limitedBy: clean.endIndex) ?? clean.endIndex
    return (lower > clean.startIndex ? "…" : "") + clean[lower..<upper] + (upper < clean.endIndex ? "…" : "")
}
func searchRecordings(_ store: AgentReadStore, _ options: SearchOptions) throws -> [String: Any] {
    guard !options.query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw CLIError.message("search 需要非空的查询词。") }
    guard options.limit > 0, options.limit <= 200 else { throw CLIError.message("limit 必须在 1–200 之间。") }
    guard options.offset >= 0 else { throw CLIError.message("offset 不能为负数。") }
    guard !(options.ungrouped && options.groupID != nil) else { throw CLIError.message("groupId 与 ungrouped 不能同时指定。") }
    let query = options.query.trimmingCharacters(in: .whitespacesAndNewlines)
    var scored: [(score: Int, created: Date, hit: [String: Any])] = []
    for record in try store.list() {
        if let from = options.from, record.createdAt < from { continue }
        if let to = options.to, record.createdAt > to { continue }
        if let groupID = options.groupID, record.organization?.group?.id != groupID { continue }
        if options.ungrouped, record.organization?.group != nil { continue }
        let stage = record.processing?.stage ?? "completed"
        if let wanted = options.stage, stage != wanted { continue }
        var base: [String: Any] = ["recordingId": record.id.uuidString, "title": record.title, "createdAt": isoString(record.createdAt),
                                   "duration": record.duration, "stage": stage, "revision": record.revision]
        if let group = record.organization?.group { base["group"] = ["id": group.id.uuidString, "name": group.name] }
        var paragraphMatched = false
        let speakerFilter = options.speaker?.trimmingCharacters(in: .whitespacesAndNewlines)
        for (index, paragraph) in record.paragraphs.enumerated() {
            guard contains(paragraph.text, query) else { continue }
            if let speakerFilter, !paragraph.speakers.contains(where: { contains($0, speakerFilter) }) { continue }
            paragraphMatched = true
            var hit = base
            hit["match"] = "transcript"
            hit["paragraphIndex"] = index
            hit["paragraphId"] = paragraph.id.uuidString
            hit["snippet"] = searchSnippet(paragraph.text, query: query)
            hit["speakers"] = paragraph.speakers
            if let value = paragraph.start { hit["start"] = value }
            if let value = paragraph.end { hit["end"] = value }
            if let value = paragraph.audioPart { hit["audioPart"] = value }
            if let value = paragraph.localStart { hit["localStart"] = value }
            scored.append((2, record.createdAt, hit))
        }
        if speakerFilter == nil {
            if contains(record.title, query) {
                var hit = base; hit["match"] = "title"; hit["snippet"] = searchSnippet(record.title, query: query)
                scored.append((0, record.createdAt, hit))
            }
            if let groupName = record.organization?.group?.name, contains(groupName, query) {
                var hit = base; hit["match"] = "group"; hit["snippet"] = groupName
                scored.append((1, record.createdAt, hit))
            }
            if !paragraphMatched, record.paragraphs.isEmpty, contains(record.finalText, query) {
                var hit = base; hit["match"] = "transcript"; hit["snippet"] = searchSnippet(record.finalText, query: query)
                scored.append((2, record.createdAt, hit))
            }
        }
    }
    scored.sort { lhs, rhs in
        if lhs.score != rhs.score { return lhs.score < rhs.score }
        if lhs.created != rhs.created { return lhs.created > rhs.created }
        return (lhs.hit["recordingId"] as? String ?? "") < (rhs.hit["recordingId"] as? String ?? "")
    }
    let total = scored.count
    let slice = Array(scored.dropFirst(options.offset).prefix(options.limit)).map(\.hit)
    return ["query": query, "total": total, "offset": options.offset, "limit": options.limit, "returned": slice.count,
            "hasMore": options.offset + slice.count < total, "hits": slice]
}

func outlineRecord(_ record: AgentRecording) throws -> [String: Any] {
    var turns: [[String: Any]] = []
    func makeTurn(start: Int, end: Int, speakers: [String], chars: Int, preview: String, startTime: Double?, endTime: Double?) -> [String: Any] {
        var value: [String: Any] = ["paragraphStart": start, "paragraphEnd": end, "speakers": speakers, "charCount": chars, "preview": preview]
        if let startTime { value["start"] = startTime }
        if let endTime { value["end"] = endTime }
        return value
    }
    if !record.paragraphs.isEmpty {
        var startIndex = 0, endIndex = 0
        var turnSpeakers: [String] = []
        var turnChars = 0
        var turnPreview = ""
        var turnStartTime: Double?
        var turnEndTime: Double?
        var hasTurn = false
        func flush() {
            guard hasTurn else { return }
            let trimmed = turnPreview.count > 100 ? String(turnPreview.prefix(100)) + "…" : turnPreview
            turns.append(makeTurn(start: startIndex, end: endIndex, speakers: turnSpeakers, chars: turnChars, preview: trimmed, startTime: turnStartTime, endTime: turnEndTime))
        }
        for (index, row) in record.paragraphs.enumerated() {
            let rowSpeakers = Array(Set(row.speakers)).sorted()
            let same = hasTurn && rowSpeakers == turnSpeakers && (index - startIndex + 1) <= 12 && turnChars + row.text.count <= 1200
            if !same {
                flush()
                hasTurn = true
                startIndex = index; turnSpeakers = rowSpeakers; turnChars = 0; turnPreview = ""
                turnStartTime = row.start; turnEndTime = row.end
            } else {
                if turnStartTime == nil { turnStartTime = row.start }
                if let value = row.end { turnEndTime = value }
            }
            endIndex = index; turnChars += row.text.count
            if turnPreview.count < 100 {
                let piece = row.text.replacingOccurrences(of: "\n", with: " ")
                turnPreview += (turnPreview.isEmpty ? "" : " ") + piece
            }
        }
        flush()
    }
    var value: [String: Any] = ["id": record.id.uuidString, "title": record.title, "createdAt": isoString(record.createdAt), "updatedAt": isoString(record.updatedAt),
                                "duration": record.duration, "language": record.language, "revision": record.revision, "status": record.status,
                                "transcriptionReady": record.transcriptionReady, "ready": record.ready, "speakerAnalysisStatus": record.speakerAnalysisStatus,
                                "paragraphCount": record.paragraphs.count, "charCount": record.paragraphs.reduce(0) { $0 + $1.text.count },
                                "speakers": try jsonValue(record.speakers), "turns": turns]
    if record.paragraphs.isEmpty { value["textPreview"] = String(record.finalText.prefix(400)) }
    if let organization = record.organization { value["organization"] = try jsonValue(organization) }
    if let processing = record.processing { value["processing"] = try jsonValue(processing) }
    if let readiness = record.readiness { value["readiness"] = try jsonValue(readiness) }
    return value
}

func recordPage(_ record: AgentRecording, offset: Int, limit: Int?, maxChars: Int?) throws -> [String: Any] {
    let total = record.paragraphs.count
    guard offset >= 0, offset <= total else { throw CLIError.message("offset 超出段落数量：\(total)。") }
    if let limit, limit < 1 { throw CLIError.message("limit 必须大于 0。") }
    if let maxChars, maxChars < 1 { throw CLIError.message("maxChars 必须大于 0。") }
    let hardLimit = limit ?? total
    var end = offset
    var chars = 0
    while end < total && end - offset < hardLimit {
        let row = record.paragraphs[end]
        let length = row.text.count + row.separator.count
        if end > offset, let maxChars, chars + length > maxChars { break }
        chars += length; end += 1
    }
    let slice = Array(record.paragraphs[offset..<end])
    var value: [String: Any] = ["schemaVersion": record.schemaVersion, "id": record.id.uuidString, "title": record.title,
                                "createdAt": isoString(record.createdAt), "updatedAt": isoString(record.updatedAt), "status": record.status,
                                "language": record.language, "duration": record.duration, "revision": record.revision,
                                "contentDigest": record.contentDigest, "transcriptionReady": record.transcriptionReady, "ready": record.ready,
                                "speakerAnalysisStatus": record.speakerAnalysisStatus, "speakers": try jsonValue(record.speakers),
                                "paragraphs": try jsonValue(slice)]
    var page: [String: Any] = ["totalParagraphs": total, "offset": offset, "limit": hardLimit, "returned": slice.count, "charCount": chars, "hasMore": end < total]
    if end < total { page["nextOffset"] = end } else { page["nextOffset"] = NSNull() }
    value["page"] = page
    if let organization = record.organization { value["organization"] = try jsonValue(organization) }
    if let processing = record.processing { value["processing"] = try jsonValue(processing) }
    if let readiness = record.readiness { value["readiness"] = try jsonValue(readiness) }
    if let importInfo = record.importInfo { value["importInfo"] = try jsonValue(importInfo) }
    if let applied = record.appliedOptions { value["appliedOptions"] = try jsonValue(applied) }
    return value
}

func jobsResult(store: AgentReadStore, root: URL, includeAll: Bool) throws -> [String: Any] {
    var jobs: [[String: Any]] = []
    var activeCount = 0, failedCount = 0
    for record in try store.list() {
        let stage = record.processing?.stage ?? "completed"
        let terminal = recordIsTerminal(record)
        let failed = stage == "failed" || stage == "interrupted"
        if !terminal { activeCount += 1 }
        if failed { failedCount += 1 }
        if !includeAll && terminal && !failed { continue }
        var job: [String: Any] = ["recordingId": record.id.uuidString, "title": record.title, "stage": stage, "terminal": terminal,
                                  "cancelable": stage == "queued", "retryable": failed && !record.audioFiles.isEmpty,
                                  "updatedAt": isoString(record.updatedAt), "revision": record.revision]
        if let processing = record.processing {
            job["processing"] = try jsonValue(processing)
        }
        if let importInfo = record.importInfo { job["importInfo"] = try jsonValue(importInfo) }
        jobs.append(job)
    }
    let pending = TalkTuckControlQueue.pending(root: root).map { (_, command) -> [String: Any] in
        ["commandId": command.id.uuidString, "action": command.action, "createdAt": isoString(command.createdAt)]
    }
    return ["jobs": jobs, "pendingCommands": pending, "activeCount": activeCount, "failedCount": failedCount]
}

func waitManyResult(store: AgentReadStore, ids: [UUID], timeout: TimeInterval) -> [String: Any] {
    let deadline = Date().addingTimeInterval(timeout)
    var latest: [UUID: AgentRecording] = [:]
    var timedOut = false
    while true {
        for id in ids { if let record = try? store.read(id) { latest[id] = record } }
        if ids.allSatisfy({ latest[$0].map(recordIsTerminal) == true }) { break }
        if Date() >= deadline { timedOut = true; break }
        usleep(250_000)
    }
    var recordings: [[String: Any]] = []
    var missing: [String] = []
    for id in ids {
        if let record = latest[id], let object = (try? jsonValue(record)) as? [String: Any] { recordings.append(object) }
        else { missing.append(id.uuidString) }
    }
    let value: [String: Any] = ["recordings": recordings, "timedOut": timedOut, "missing": missing]
    return value
}

func doctorReport(root: URL) throws -> [String: Any] {
    let store = AgentReadStore(root: root)
    var checks: [[String: Any]] = []
    var runtimeValue: [String: Any] = ["available": false]
    var status: TalkTuckRuntimeStatus?
    do {
        let value = try TalkTuckRuntimeStatus.read(root: root)
        status = value
        if let json = try jsonValue(value) as? [String: Any] { runtimeValue = json }
        if value.available {
            checks.append(["id": "app", "status": "ok", "detail": "TalkTuck 运行中：\(value.status)"])
        } else {
            checks.append(["id": "app", "status": "fail", "detail": "App 未运行或运行状态已过期。", "action": "请打开 TalkTuck App 后重试。"])
        }
    } catch {
        checks.append(["id": "app", "status": "fail", "detail": "没有可用的运行状态。", "action": "请打开 TalkTuck App 后重试。"])
    }
    let snapshots = (try? store.list()) ?? []
    let active = snapshots.filter { !recordIsTerminal($0) }.count
    let failed = snapshots.filter { ($0.processing?.stage ?? "") == "failed" || ($0.processing?.stage ?? "") == "interrupted" }.count
    if let status {
        if status.libraryAvailable == true {
            checks.append(["id": "library", "status": "ok", "detail": "录音资料库可用。"])
        } else {
            checks.append(["id": "library", "status": "fail", "detail": "录音资料库不可用。", "action": "请在 TalkTuck 中检查资料库或重启 App。"])
        }
        let cloud = status.cloudSpeechConfigured == true
        let local = status.localSpeechModelReady == true
        if cloud {
            checks.append(["id": "speech_model", "status": "ok", "detail": "已配置云端语音服务。"])
        } else if local {
            checks.append(["id": "speech_model", "status": "ok", "detail": "本机语音模型已就绪。"])
        } else if status.available {
            checks.append(["id": "speech_model", "status": "fail", "detail": "本机语音模型尚未就绪。", "action": "请在 TalkTuck 中下载语音模型或配置云端语音服务。"])
        } else {
            checks.append(["id": "speech_model", "status": "warn", "detail": "App 未运行，无法确认语音模型状态。"])
        }
        if cloud {
            checks.append(["id": "engine", "status": "ok", "detail": "转写使用云端语音服务。"])
        } else if status.runtimeIssue != nil {
            checks.append(["id": "engine", "status": "fail", "detail": status.runtimeIssue ?? "语音引擎不可用。"])
        } else if status.runtimeChecked == true {
            checks.append(["id": "engine", "status": "ok", "detail": "本机语音引擎检查通过。"])
        } else if status.available {
            checks.append(["id": "engine", "status": "warn", "detail": "本机语音引擎尚未完成检查，可稍后重试。", "action": "等待引擎检查完成，或检查模型文件。"])
        } else {
            checks.append(["id": "engine", "status": "warn", "detail": "App 未运行，无法确认语音引擎状态。"])
        }
    } else {
        checks.append(["id": "library", "status": "warn", "detail": "App 未运行，无法确认资料库状态。"])
        checks.append(["id": "speech_model", "status": "warn", "detail": "App 未运行，无法确认语音模型状态。"])
        checks.append(["id": "engine", "status": "warn", "detail": "App 未运行，无法确认语音引擎状态。"])
    }
    var probe = root
    while !FileManager.default.fileExists(atPath: probe.path), probe.path != "/" { probe.deleteLastPathComponent() }
    if let values = try? probe.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey, .volumeTotalCapacityKey]) {
        let free = values.volumeAvailableCapacityForImportantUsage ?? Int64(values.volumeAvailableCapacity ?? 0)
        if free > 0 {
            let ok = free >= 500 * 1024 * 1024
            checks.append(["id": "disk", "status": ok ? "ok" : "warn", "detail": ok ? "可用磁盘空间充足。" : "可用磁盘空间低于 500 MB。",
                           "freeBytes": free, "totalBytes": Int64(values.volumeTotalCapacity ?? 0)])
        } else {
            checks.append(["id": "disk", "status": "warn", "detail": "无法确认可用磁盘空间。", "totalBytes": Int64(values.volumeTotalCapacity ?? 0)])
        }
    } else {
        checks.append(["id": "disk", "status": "warn", "detail": "无法确认可用磁盘空间。"])
    }
    if let status, status.recording {
        checks.append(["id": "capture", "status": "warn", "detail": "当前正在录音；新导入会等待录音结束。"])
    }
    checks.append(["id": "queue", "status": active > 0 ? "warn" : "ok", "detail": active > 0 ? "有 \(active) 个任务正在处理或排队。" : "当前没有排队中的转写任务。",
                   "activeCount": active, "failedCount": failed])
    let ok = !checks.contains { ($0["status"] as? String) == "fail" }
    return ["schemaVersion": 1, "ok": ok, "appVersion": setup(root).version, "dataRoot": root.path,
            "checks": checks, "runtime": runtimeValue]
}

func parseImportRequest(_ args: [String: Any]) throws -> TalkTuckImportRequest {
    let allowed: Set<String> = ["paths", "language", "hotwords", "context", "force", "launch", "wait", "timeoutSeconds", "title", "group", "sourceURL", "externalID"]
    guard Set(args.keys).isSubset(of: allowed) else { throw CLIError.message("import_media 包含不支持的参数。") }
    guard let paths = args["paths"] as? [String] else { throw CLIError.message("import_media 需要 paths 字符串数组。") }
    if let language = args["language"], !(language is String) { throw CLIError.message("language 必须是字符串。") }
    if let context = args["context"], !(context is String) { throw CLIError.message("context 必须是字符串。") }
    if let title = args["title"], !(title is String) { throw CLIError.message("title 必须是字符串。") }
    if let group = args["group"], !(group is String) { throw CLIError.message("group 必须是字符串。") }
    if let sourceURL = args["sourceURL"], !(sourceURL is String) { throw CLIError.message("sourceURL 必须是字符串。") }
    if let externalID = args["externalID"], !(externalID is String) { throw CLIError.message("externalID 必须是字符串。") }
    var request = TalkTuckImportRequest(paths: paths)
    request.language = args["language"] as? String
    request.hotwords = try stringArrayArgument(args["hotwords"], name: "hotwords")
    request.context = args["context"] as? String
    request.force = try boolArgument(args["force"], name: "force") ?? false
    request.title = args["title"] as? String
    request.group = args["group"] as? String
    request.sourceURL = args["sourceURL"] as? String
    request.externalID = args["externalID"] as? String
    return try request.validated()
}

let toolNames = ["get_agent_setup", "doctor", "list_recordings", "search_recordings", "get_recording", "get_transcript", "get_recording_outline",
                 "get_audio_files", "get_changes", "get_recording_status", "get_command_result", "list_jobs", "wait_for_recording",
                 "wait_for_recordings", "control_recording", "cancel_job", "retry_job", "import_media", "organize_library",
                 "list_hotwords", "manage_hotwords", "clip_recording", "deliver_recording"]
struct ToolDefinition {
    let description: String
    let properties: [String: Any]
    let required: [String]
    let readOnly: Bool
    let idempotent: Bool
}
func toolDefinition(_ name: String) -> ToolDefinition {
    switch name {
    case "get_agent_setup":
        return ToolDefinition(description: "只读获取 TalkTuck Skill 完整文件、当前连接路径和安装验证说明。不安装、不录音。", properties: [:], required: [], readOnly: true, idempotent: true)
    case "doctor":
        return ToolDefinition(description: "只读运行前体检：App 是否运行、语音模型与引擎、资料库、磁盘空间和任务队列。ok=false 时先处理 checks 中的 action。", properties: [:], required: [], readOnly: true, idempotent: true)
    case "get_recording_status":
        return ToolDefinition(description: "读取实际采集状态；available=false时不能宣称录音状态已确认。", properties: [:], required: [], readOnly: true, idempotent: true)
    case "get_command_result":
        return ToolDefinition(description: "读取命令回执；accepted仅代表请求已接受，录音状态须另查。", properties: ["commandId": ["type": "string", "format": "uuid"]], required: ["commandId"], readOnly: true, idempotent: true)
    case "control_recording":
        return ToolDefinition(description: "明确要求时控制录音；可用launch=true冷启动。排队成功不是录音成功。", properties: ["action": ["type": "string", "enum": TalkTuckControlQueue.actions], "launch": ["type": "boolean", "default": false]], required: ["action"], readOnly: false, idempotent: false)
    case "get_changes":
        return ToolDefinition(description: "只读变更游标；resyncRequired时重新list", properties: ["since": ["type": "integer", "minimum": 0]], required: ["since"], readOnly: true, idempotent: true)
    case "list_recordings":
        return ToolDefinition(description: "只读列出本机录音与任务阶段，可按文本或分组筛选。", properties: ["query": ["type": "string"], "groupId": ["type": "string", "format": "uuid"], "ungrouped": ["type": "boolean"]], required: [], readOnly: true, idempotent: true)
    case "search_recordings":
        return ToolDefinition(description: "只读搜索本机录音：返回命中片段、段落ID、发言人和音频时间位置，支持日期、发言人、分组和阶段过滤。", properties: [
            "query": ["type": "string"], "from": ["type": "string"], "to": ["type": "string"], "speaker": ["type": "string"],
            "groupId": ["type": "string", "format": "uuid"], "ungrouped": ["type": "boolean"], "stage": ["type": "string"],
            "limit": ["type": "integer", "minimum": 1, "maximum": 200, "default": 50], "offset": ["type": "integer", "minimum": 0, "default": 0]
        ], required: ["query"], readOnly: true, idempotent: true)
    case "get_audio_files":
        return ToolDefinition(description: "只读返回录音的本地音频文件引用；读取前重新确认文件存在。", properties: ["id": ["type": "string", "format": "uuid"]], required: ["id"], readOnly: true, idempotent: true)
    case "get_transcript":
        return ToolDefinition(description: "只读返回最终转写正文与分段；默认不返回未定稿预览。可用 offset/limit/maxChars 只取一段，避免长录音撑爆上下文。", properties: [
            "id": ["type": "string", "format": "uuid"], "includePreview": ["type": "boolean", "default": false],
            "offset": ["type": "integer", "minimum": 0], "limit": ["type": "integer", "minimum": 1, "maximum": 500], "maxChars": ["type": "integer", "minimum": 1]
        ], required: ["id"], readOnly: true, idempotent: true)
    case "get_recording_outline":
        return ToolDefinition(description: "只读返回录音的时间轴目录：发言人轮次、段落范围、起止时间与预览。长录音先看目录，再用 get_transcript 的 offset/limit 读原文。", properties: ["id": ["type": "string", "format": "uuid"]], required: ["id"], readOnly: true, idempotent: true)
    case "list_jobs":
        return ToolDefinition(description: "只读列出待处理、处理中、失败或中断的任务，以及排队中的控制命令。", properties: ["includeAll": ["type": "boolean", "default": false]], required: [], readOnly: true, idempotent: true)
    case "wait_for_recordings":
        return ToolDefinition(description: "等待多条录音进入终态并返回最新快照；超时返回当前状态并把 timedOut 设为 true。", properties: ["ids": ["type": "array", "items": ["type": "string", "format": "uuid"], "minItems": 1, "maxItems": 50], "timeoutSeconds": ["type": "integer", "minimum": 1, "maximum": 600, "default": 60]], required: ["ids"], readOnly: true, idempotent: true)
    case "import_media":
        return ToolDefinition(description: "把本机音频或视频交给 TalkTuck 导入并排队转写（ASR、个人热词、分人、声纹命名）。会复制文件到录音库并写入新记录，不修改源文件；同一内容指纹或 externalID 已存在时返回原录音，除非force=true。可带 title/group/sourceURL/externalID 归档。需要 TalkTuck 正在运行；wait=true 会阻塞等待转写与分人结束。", properties: [
            "paths": ["type": "array", "items": ["type": "string"], "minItems": 1, "maxItems": TalkTuckImportRequest.maxPaths],
            "language": ["type": "string", "enum": TalkTuckImportRequest.supportedLanguages],
            "hotwords": ["type": "array", "items": ["type": "string"], "maxItems": TalkTuckImportRequest.maxHotwords],
            "context": ["type": "string"], "title": ["type": "string"], "group": ["type": "string"], "sourceURL": ["type": "string"], "externalID": ["type": "string"],
            "force": ["type": "boolean", "default": false], "launch": ["type": "boolean", "default": false],
            "wait": ["type": "boolean", "default": false], "timeoutSeconds": ["type": "integer", "minimum": 1]
        ], required: ["paths"], readOnly: false, idempotent: true)
    case "wait_for_recording":
        return ToolDefinition(description: "等待录音进入终态（completed/partial/failed/interrupted/not_requested）并返回最新快照；超时返回当前快照并把timedOut设为true。读快照，不启动模型。", properties: ["id": ["type": "string", "format": "uuid"], "timeoutSeconds": ["type": "integer", "minimum": 1, "maximum": 600, "default": 60]], required: ["id"], readOnly: true, idempotent: true)
    case "cancel_job":
        return ToolDefinition(description: "取消尚未开始转写的排队任务；正在录音或转写的任务不会被中止。", properties: ["id": ["type": "string", "format": "uuid"]], required: ["id"], readOnly: false, idempotent: true)
    case "retry_job":
        return ToolDefinition(description: "把失败、中断或尚未开始的录音重新加入转写队列。", properties: ["id": ["type": "string", "format": "uuid"]], required: ["id"], readOnly: false, idempotent: false)
    case "organize_library":
        return ToolDefinition(description: "整理本机录音库：创建/重命名/删除分组、移动录音、改标题、重命名或合并单条录音里的发言人。只应在用户明确要求整理时调用。", properties: [
            "operation": ["type": "string", "enum": TalkTuckOrganizeRequest.operations], "recordingId": ["type": "string", "format": "uuid"],
            "recordingIds": ["type": "array", "items": ["type": "string", "format": "uuid"], "minItems": 1, "maxItems": 100],
            "groupId": ["type": "string", "format": "uuid"], "ungrouped": ["type": "boolean"], "name": ["type": "string"], "title": ["type": "string"],
            "speakerId": ["type": "string"], "targetSpeakerId": ["type": "string"]
        ], required: ["operation"], readOnly: false, idempotent: false)
    case "list_hotwords":
        return ToolDefinition(description: "只读列出当前账号的个人热词。", properties: [:], required: [], readOnly: true, idempotent: true)
    case "manage_hotwords":
        return ToolDefinition(description: "管理个人热词：add 显式添加，remove 删除；修改前应先向用户确认要写入词库。", properties: [
            "operation": ["type": "string", "enum": TalkTuckHotwordsRequest.operations],
            "words": ["type": "array", "items": ["type": "string"], "maxItems": 100]
        ], required: ["operation"], readOnly: false, idempotent: false)
    case "clip_recording":
        return ToolDefinition(description: "按段落 ID 或 audioPart+本地起止秒数，把录音的一部分导出为新的 M4A 文件。输出文件必须不存在；不修改原录音。", properties: [
            "id": ["type": "string", "format": "uuid"], "paragraphId": ["type": "string", "format": "uuid"],
            "part": ["type": "integer", "minimum": 1], "start": ["type": "number", "minimum": 0], "end": ["type": "number", "minimum": 0],
            "outputPath": ["type": "string"], "timeoutSeconds": ["type": "integer", "minimum": 1]
        ], required: ["id", "outputPath"], readOnly: false, idempotent: false)
    case "deliver_recording":
        return ToolDefinition(description: "将已定稿录音交付到用户已连接的外部服务（飞书妙记、飞书文档、钉钉文档、Notion）。仅在用户明确要求交付时调用；wait=false 立即返回 commandId，之后用 get_command_result 查询结果。", properties: [
            "id": ["type": "string", "format": "uuid"], "target": ["type": "string", "enum": TalkTuckDeliverRequest.targets],
            "wait": ["type": "boolean", "default": false], "timeoutSeconds": ["type": "integer", "minimum": 1]
        ], required: ["id", "target"], readOnly: false, idempotent: false)
    default:
        return ToolDefinition(description: "只读本机录音与转录。默认不返回未定稿预览。", properties: ["id": ["type": "string", "format": "uuid"], "includePreview": ["type": "boolean", "default": false]], required: ["id"], readOnly: true, idempotent: true)
    }
}

func mcpOrganizeRequest(_ args: [String: Any]) throws -> TalkTuckOrganizeRequest {
    let allowed: Set<String> = ["operation", "recordingId", "recordingIds", "groupId", "ungrouped", "name", "title", "speakerId", "targetSpeakerId"]
    guard Set(args.keys).isSubset(of: allowed), let operation = args["operation"] as? String else { throw CLIError.message("organize_library 参数无效。") }
    var request = TalkTuckOrganizeRequest(operation: operation)
    request.recordingID = try (args["recordingId"] as? String).map { try uuid($0) }
    if let raw = args["recordingIds"] {
        guard let values = raw as? [String] else { throw CLIError.message("recordingIds 必须是字符串数组。") }
        request.recordingIDs = try values.map { try uuid($0) }
    }
    request.groupID = try (args["groupId"] as? String).map { try uuid($0) }
    request.ungrouped = try boolArgument(args["ungrouped"], name: "ungrouped")
    request.name = args["name"] as? String
    request.title = args["title"] as? String
    request.speakerID = args["speakerId"] as? String
    request.targetSpeakerID = args["targetSpeakerId"] as? String
    return try request.validated()
}

func mcpHotwordsRequest(_ args: [String: Any]) throws -> TalkTuckHotwordsRequest {
    let allowed: Set<String> = ["operation", "words"]
    guard Set(args.keys).isSubset(of: allowed), let operation = args["operation"] as? String else { throw CLIError.message("manage_hotwords 参数无效。") }
    var request = TalkTuckHotwordsRequest(operation: operation)
    request.words = try stringArrayArgument(args["words"], name: "words")
    return try request.validated()
}

func mcp(_ store: AgentReadStore) {
    while let line = readLine() {
        var requestID: Any = NSNull()
        do {
            guard let request = try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any], request["jsonrpc"] as? String == "2.0", let method = request["method"] as? String else {
                try output(["jsonrpc": "2.0", "id": NSNull(), "error": ["code": -32600, "message": "Invalid Request"]]); continue
            }
            guard let id = request["id"] else { continue }; requestID = id
            let params = request["params"] as? [String: Any] ?? [:]
            let result: Any
            switch method {
            case "initialize":
                let supported = ["2024-11-05", "2025-03-26", "2025-06-18"]
                let requested = params["protocolVersion"] as? String ?? ""
                result = ["protocolVersion": supported.contains(requested) ? requested : "2025-03-26", "capabilities": ["tools": [:], "resources": [:]], "serverInfo": ["name": "talktuck", "version": setup(store.root).version]]
            case "ping": result = [:] as [String: String]
            case "tools/list":
                result = ["tools": toolNames.map { name -> [String: Any] in
                    let definition = toolDefinition(name)
                    return ["name": name, "description": definition.description,
                            "inputSchema": ["type": "object", "properties": definition.properties, "required": definition.required, "additionalProperties": false],
                            "annotations": ["readOnlyHint": definition.readOnly, "destructiveHint": false, "idempotentHint": definition.idempotent, "openWorldHint": false]]
                }]
            case "tools/call":
                do {
                    let name = params["name"] as? String ?? ""
                    guard toolNames.contains(name) else { throw CLIError.message("未知工具。") }
                    let args = params["arguments"] as? [String: Any] ?? [:]
                    let value: Any
                    switch name {
                    case "get_agent_setup": value = try setup(store.root).descriptor()
                    case "doctor": value = try doctorReport(root: store.root)
                    case "get_recording_status": value = try runtime(store.root)
                    case "get_command_result":
                        let commandID = try uuid(args["commandId"] as? String)
                        guard var object = try JSONSerialization.jsonObject(with: TalkTuckControlQueue.result(commandID, root: store.root)) as? [String: Any] else { throw CLIError.message("命令回执格式无效。") }
                        object["commandId"] = commandID.uuidString
                        object["accepted"] = (object["status"] as? String) == "accepted"
                        value = object
                    case "list_recordings":
                        guard Set(args.keys).isSubset(of: ["query", "groupId", "ungrouped"]),
                              args["query"] == nil || args["query"] is String,
                              args["groupId"] == nil || args["groupId"] is String,
                              args["ungrouped"] == nil || args["ungrouped"] is Bool else { throw CLIError.message("录音筛选参数类型无效。") }
                        let group = try (args["groupId"] as? String).map { try uuid($0) }
                        value = try summaries(store, query: args["query"] as? String ?? "", groupID: group, ungrouped: args["ungrouped"] as? Bool ?? false)
                    case "search_recordings":
                        let allowed: Set<String> = ["query", "from", "to", "speaker", "groupId", "ungrouped", "stage", "limit", "offset"]
                        guard Set(args.keys).isSubset(of: allowed), let query = args["query"] as? String else { throw CLIError.message("search_recordings 需要 query。") }
                        var options = SearchOptions(query: query)
                        if let raw = args["from"] as? String { options.from = try parsedDate(raw) }
                        if let raw = args["to"] as? String { options.to = try parsedDate(raw, endOfDay: true) }
                        if let raw = args["speaker"], !(raw is String) { throw CLIError.message("speaker 必须是字符串。") }
                        options.speaker = args["speaker"] as? String
                        if let raw = args["groupId"], !(raw is String) { throw CLIError.message("groupId 必须是字符串。") }
                        options.groupID = try (args["groupId"] as? String).map { try uuid($0) }
                        options.ungrouped = try boolArgument(args["ungrouped"], name: "ungrouped") ?? false
                        if let raw = args["stage"], !(raw is String) { throw CLIError.message("stage 必须是字符串。") }
                        options.stage = args["stage"] as? String
                        options.limit = try intArgument(args["limit"], name: "limit") ?? 50
                        options.offset = try intArgument(args["offset"], name: "offset") ?? 0
                        value = try searchRecordings(store, options)
                    case "get_recording_outline":
                        guard Set(args.keys).isSubset(of: ["id"]) else { throw CLIError.message("outline 只接受 id。") }
                        value = try outlineRecord(store.read(uuid(args["id"] as? String)))
                    case "get_recording", "get_transcript":
                        let allowed: Set<String> = ["id", "includePreview", "offset", "limit", "maxChars"]
                        guard Set(args.keys).isSubset(of: allowed) else { throw CLIError.message("\(name) 包含不支持的参数。") }
                        let record = try store.read(uuid(args["id"] as? String), includePreview: args["includePreview"] as? Bool ?? false)
                        if name == "get_transcript" {
                            let offset = try intArgument(args["offset"], name: "offset")
                            let limit = try intArgument(args["limit"], name: "limit")
                            let maxChars = try intArgument(args["maxChars"], name: "maxChars")
                            if offset != nil || limit != nil || maxChars != nil {
                                value = try recordPage(record, offset: offset ?? 0, limit: limit, maxChars: maxChars)
                            } else {
                                var transcript: [String: Any] = ["id": record.id.uuidString, "revision": record.revision, "finalText": record.finalText, "paragraphs": try jsonValue(record.paragraphs), "transcriptionReady": record.transcriptionReady, "ready": record.ready]
                                if let processing = record.processing { transcript["processing"] = try jsonValue(processing) }
                                if let readiness = record.readiness { transcript["readiness"] = try jsonValue(readiness) }
                                if let preview = record.livePreview { transcript["livePreview"] = preview; transcript["previewIsFinal"] = false }
                                value = transcript
                            }
                        } else { value = try jsonValue(record) }
                    case "get_audio_files":
                        guard Set(args.keys).isSubset(of: ["id"]) else { throw CLIError.message("get_audio_files 只接受 id。") }
                        value = try jsonValue(store.read(uuid(args["id"] as? String)).audioFiles)
                    case "list_jobs":
                        guard Set(args.keys).isSubset(of: ["includeAll"]) else { throw CLIError.message("list_jobs 只接受 includeAll。") }
                        value = try jobsResult(store: store, root: store.root, includeAll: try boolArgument(args["includeAll"], name: "includeAll") ?? false)
                    case "wait_for_recordings":
                        guard Set(args.keys).isSubset(of: ["ids", "timeoutSeconds"]), let raw = args["ids"] as? [String], !raw.isEmpty, raw.count <= 50 else { throw CLIError.message("wait_for_recordings 需要 1–50 个 ids。") }
                        let ids = try raw.map { try uuid($0) }
                        let seconds = try intArgument(args["timeoutSeconds"], name: "timeoutSeconds") ?? 60
                        guard seconds > 0 else { throw CLIError.message("timeoutSeconds 必须大于 0。") }
                        value = waitManyResult(store: store, ids: ids, timeout: TimeInterval(min(seconds, 600)))
                    case "control_recording":
                        guard let action = args["action"] as? String else { throw CLIError.message("control_recording需要action") }
                        guard TalkTuckControlQueue.actions.contains(action) else { throw CLIError.message("不支持的录音控制动作。") }
                        if let launch = args["launch"], !(launch is Bool) { throw CLIError.message("launch必须是布尔值。") }
                        try launchIfRequested(args["launch"] as? Bool ?? false, action: action, root: store.root)
                        let command = try TalkTuckControlQueue.enqueue(action: action, root: store.root)
                        value = ["accepted": true, "commandId": command.id.uuidString, "action": action]
                    case "import_media":
                        let allowed: Set<String> = ["paths", "language", "hotwords", "context", "force", "launch", "wait", "timeoutSeconds", "title", "group", "sourceURL", "externalID"]
                        guard Set(args.keys).isSubset(of: allowed) else { throw CLIError.message("import_media 包含不支持的参数。") }
                        let request = try parseImportRequest(args)
                        let launch = try boolArgument(args["launch"], name: "launch") ?? false
                        let wait = try boolArgument(args["wait"], name: "wait") ?? false
                        let requestedTimeout = try intArgument(args["timeoutSeconds"], name: "timeoutSeconds")
                        let budget = requestedTimeout ?? (wait ? 300 : 120)
                        guard budget > 0 else { throw CLIError.message("timeoutSeconds 必须大于 0。") }
                        let capped = min(budget, wait ? 1800 : 600)
                        let deadline = Date().addingTimeInterval(TimeInterval(capped))
                        var imported = try runImport(request, root: store.root, launch: launch, deadline: deadline)
                        if wait { try attachRecordings(&imported, store: store, deadline: deadline) }
                        value = imported
                    case "wait_for_recording":
                        guard Set(args.keys).isSubset(of: ["id", "timeoutSeconds"]) else { throw CLIError.message("wait_for_recording 包含不支持的参数。") }
                        let recordingID = try uuid(args["id"] as? String)
                        let seconds = try intArgument(args["timeoutSeconds"], name: "timeoutSeconds") ?? 60
                        guard seconds > 0 else { throw CLIError.message("timeoutSeconds 必须大于 0。") }
                        let deadline = Date().addingTimeInterval(TimeInterval(min(seconds, 600)))
                        let outcome = waitForRecord(store, id: recordingID, deadline: deadline)
                        guard let record = outcome.record else { throw CLIError.message("找不到录音或快照尚未生成。") }
                        guard var object = try jsonValue(record) as? [String: Any] else { throw CLIError.message("录音快照无法序列化。") }
                        object["timedOut"] = outcome.timedOut
                        value = object
                    case "cancel_job", "retry_job":
                        guard Set(args.keys).isSubset(of: ["id"]) else { throw CLIError.message("\(name) 只接受 id。") }
                        let request = try TalkTuckJobRequest(operation: name == "cancel_job" ? "cancel" : "retry", recordingID: uuid(args["id"] as? String)).validated()
                        value = try enqueueAgentAndWait(action: TalkTuckControlQueue.jobAction, root: store.root, timeout: 15) { command in command.jobRequest = request }
                    case "organize_library":
                        let request = try mcpOrganizeRequest(args)
                        value = try enqueueAgentAndWait(action: TalkTuckControlQueue.organizeAction, root: store.root, timeout: 15) { command in command.organizeRequest = request }
                    case "list_hotwords":
                        guard args.isEmpty else { throw CLIError.message("list_hotwords 不接受参数。") }
                        value = try enqueueAgentAndWait(action: TalkTuckControlQueue.hotwordsAction, root: store.root, timeout: 15) { command in command.hotwordsRequest = TalkTuckHotwordsRequest(operation: "list") }
                    case "manage_hotwords":
                        let request = try mcpHotwordsRequest(args)
                        value = try enqueueAgentAndWait(action: TalkTuckControlQueue.hotwordsAction, root: store.root, timeout: 15) { command in command.hotwordsRequest = request }
                    case "clip_recording":
                        let allowed: Set<String> = ["id", "paragraphId", "part", "start", "end", "outputPath", "timeoutSeconds"]
                        guard Set(args.keys).isSubset(of: allowed), let outputPath = args["outputPath"] as? String else { throw CLIError.message("clip_recording 需要 id 与 outputPath。") }
                        var request = TalkTuckClipRequest(recordingID: try uuid(args["id"] as? String), outputPath: outputPath)
                        request.paragraphID = try (args["paragraphId"] as? String).map { try uuid($0) }
                        request.audioPart = try intArgument(args["part"], name: "part")
                        request.start = try doubleArgument(args["start"], name: "start")
                        request.end = try doubleArgument(args["end"], name: "end")
                        let validated = try request.validated()
                        let seconds = try intArgument(args["timeoutSeconds"], name: "timeoutSeconds") ?? 120
                        guard seconds > 0 else { throw CLIError.message("timeoutSeconds 必须大于 0。") }
                        value = try enqueueAgentAndWait(action: TalkTuckControlQueue.clipAction, root: store.root, timeout: TimeInterval(min(seconds, 600))) { command in command.clipRequest = validated }
                    case "deliver_recording":
                        let allowed: Set<String> = ["id", "target", "wait", "timeoutSeconds"]
                        guard Set(args.keys).isSubset(of: allowed), let target = args["target"] as? String else { throw CLIError.message("deliver_recording 需要 id 与 target。") }
                        let request = try TalkTuckDeliverRequest(recordingID: uuid(args["id"] as? String), target: target).validated()
                        let wait = try boolArgument(args["wait"], name: "wait") ?? false
                        let seconds = try intArgument(args["timeoutSeconds"], name: "timeoutSeconds") ?? 300
                        guard seconds > 0 else { throw CLIError.message("timeoutSeconds 必须大于 0。") }
                        if wait {
                            value = try enqueueAgentAndWait(action: TalkTuckControlQueue.deliverAction, root: store.root, timeout: TimeInterval(min(seconds, 1800))) { command in command.deliverRequest = request }
                        } else {
                            value = try enqueueAgentOnly(action: TalkTuckControlQueue.deliverAction, root: store.root) { command in command.deliverRequest = request }
                        }
                    case "get_changes":
                        guard let since = args["since"] as? Int, since >= 0 else { throw CLIError.message("since必须是非负整数。") }
                        value = try jsonValue(store.changes(since: since))
                    default:
                        throw CLIError.message("未知工具。")
                    }
                    let data = try JSONSerialization.data(withJSONObject: value, options: [.sortedKeys, .fragmentsAllowed, .withoutEscapingSlashes])
                    result = ["content": [["type": "text", "text": String(decoding: data, as: UTF8.self)]], "isError": false]
                } catch { result = ["content": [["type": "text", "text": error.localizedDescription]], "isError": true] }
            case "resources/list":
                result = ["resources": [["uri": "talktuck://setup", "name": "TalkTuck 安装说明与 Skill", "mimeType": "application/json"]] + (try store.list().map { ["uri": "talktuck://recordings/\($0.id.uuidString)", "name": $0.title, "mimeType": "application/json"] })]
            case "resources/read":
                let uri = params["uri"] as? String ?? ""
                if uri == "talktuck://setup" {
                    let data = try JSONSerialization.data(withJSONObject: setup(store.root).descriptor(), options: [.sortedKeys, .withoutEscapingSlashes])
                    result = ["contents": [["uri": uri, "mimeType": "application/json", "text": String(decoding: data, as: UTF8.self)]]]
                    break
                }
                let prefix = "talktuck://recordings/"
                guard uri.hasPrefix(prefix) else { throw CLIError.message("未知录音资源。") }
                let record = try store.read(uuid(String(uri.dropFirst(prefix.count))))
                result = ["contents": [["uri": uri, "mimeType": "application/json", "text": String(decoding: try AgentCodec.encoder().encode(record), as: UTF8.self)]]]
            default:
                try output(["jsonrpc": "2.0", "id": requestID, "error": ["code": -32601, "message": "Method not found"]]); continue
            }
            try output(["jsonrpc": "2.0", "id": requestID, "result": result])
        } catch {
            try? output(["jsonrpc": "2.0", "id": requestID, "error": ["code": -32602, "message": error.localizedDescription]])
        }
    }
}

func outputAgentResult(_ value: [String: Any]) throws {
    try output(value)
    if (value["accepted"] as? Bool) != true { exit(1) }
}

var arguments = Array(CommandLine.arguments.dropFirst())
var root = defaultAgentRoot
if let index = arguments.firstIndex(of: "--root") {
    guard arguments.indices.contains(index + 1) else { fputs("--root需要发布目录\n", stderr); exit(2) }
    root = URL(fileURLWithPath: arguments[index + 1]); arguments.removeSubrange(index...index+1)
}
let store = AgentReadStore(root: root)
do {
    switch arguments.first ?? "help" {
    case "setup":
        if arguments.contains("--json") { try output(setup(root).descriptor()) }
        else { print(setup(root).guide) }
    case "doctor":
        let report = try doctorReport(root: root)
        if arguments.contains("--human") {
            print("TalkTuck \(report["appVersion"] ?? "") · \(report["ok"] as? Bool == true ? "可转写" : "需处理")")
            for check in report["checks"] as? [[String: Any]] ?? [] {
                let state = (check["status"] as? String) == "ok" ? "OK" : ((check["status"] as? String) == "warn" ? "WARN" : "FAIL")
                let line = "[\(state)] \(check["id"] ?? ""): \(check["detail"] ?? "")"
                if let action = check["action"] as? String, !action.isEmpty { print(line + " → " + action) } else { print(line) }
            }
        } else { try output(report) }
    case "status": try output(runtime(root))
    case "result":
        let commandID = try uuid(arguments.count > 1 ? arguments[1] : nil)
        guard var object = try JSONSerialization.jsonObject(with: TalkTuckControlQueue.result(commandID, root: root)) as? [String: Any] else { throw CLIError.message("命令回执格式无效。") }
        object["commandId"] = commandID.uuidString
        object["accepted"] = (object["status"] as? String) == "accepted"
        try output(object)
    case "list":
        var query = "", group: UUID?, ungrouped = false
        var index = 1
        while index < arguments.count {
            let flag = arguments[index]
            if flag == "--ungrouped" { ungrouped = true; index += 1; continue }
            guard ["--query", "--group"].contains(flag), arguments.indices.contains(index + 1), !arguments[index + 1].hasPrefix("--") else { throw CLIError.message("不支持的筛选参数或缺少值：\(flag)") }
            if flag == "--query" { query = arguments[index + 1] } else { group = try uuid(arguments[index + 1]) }
            index += 2
        }
        guard !ungrouped || group == nil else { throw CLIError.message("分组和未分组筛选不能同时指定。") }
        try output(summaries(store, query: query, groupID: group, ungrouped: ungrouped))
    case "search":
        var query = ""
        var options = SearchOptions(query: "")
        var index = 1
        while index < arguments.count {
            let flag = arguments[index]
            if flag == "--ungrouped" { options.ungrouped = true; index += 1; continue }
            if !flag.hasPrefix("--"), query.isEmpty { query = flag; index += 1; continue }
            guard flag.hasPrefix("--"), arguments.indices.contains(index + 1) else { throw CLIError.message("search 不支持的参数或缺少值：\(flag)") }
            let value = arguments[index + 1]
            switch flag {
            case "--query": query = value
            case "--from": options.from = try parsedDate(value)
            case "--to": options.to = try parsedDate(value, endOfDay: true)
            case "--speaker": options.speaker = value
            case "--group": options.groupID = try uuid(value)
            case "--stage": options.stage = value
            case "--limit": guard let number = Int(value), number > 0 else { throw CLIError.message("--limit 需要正整数。") }; options.limit = number
            case "--offset": guard let number = Int(value), number >= 0 else { throw CLIError.message("--offset 需要非负整数。") }; options.offset = number
            default: throw CLIError.message("search 不支持的参数：\(flag)")
            }
            index += 2
        }
        guard index == arguments.count else { throw CLIError.message("search 包含多余参数：\(arguments[index])") }
        options.query = query
        try output(try searchRecordings(store, options))
    case "outline":
        let id = try uuid(arguments.count > 1 ? arguments[1] : nil)
        try output(try outlineRecord(try store.read(id, includePreview: arguments.contains("--include-preview"))))
    case "control":
        guard arguments.count > 1 else { throw CLIError.message("control需要动作名") }
        guard TalkTuckControlQueue.actions.contains(arguments[1]) else { throw CLIError.message("不支持的录音控制动作。") }
        try launchIfRequested(arguments.contains("--launch"), action: arguments[1], root: root)
        let command = try TalkTuckControlQueue.enqueue(action: arguments[1], root: root)
        try output(["accepted": true, "commandId": command.id.uuidString, "action": command.action])
    case "import":
        var request = TalkTuckImportRequest(paths: [])
        var launch = false, wait = false
        var timeout: TimeInterval?
        var index = 1
        while index < arguments.count {
            let flag = arguments[index]
            switch flag {
            case "--language", "--hotwords", "--context", "--timeout", "--title", "--group", "--source-url", "--external-id":
                guard arguments.indices.contains(index + 1) else { throw CLIError.message("\(flag) 缺少值。") }
                let value = arguments[index + 1]
                if flag == "--language" { request.language = value }
                else if flag == "--hotwords" { request.hotwords = value.split(whereSeparator: { ",，、".contains($0) }).map(String.init) }
                else if flag == "--context" { request.context = value }
                else if flag == "--title" { request.title = value }
                else if flag == "--group" { request.group = value }
                else if flag == "--source-url" { request.sourceURL = value }
                else if flag == "--external-id" { request.externalID = value }
                else {
                    guard let seconds = TimeInterval(value), seconds > 0 else { throw CLIError.message("--timeout 需要正数秒。") }
                    timeout = seconds
                }
                index += 2
            case "--force": request.force = true; index += 1
            case "--launch": launch = true; index += 1
            case "--wait": wait = true; index += 1
            default:
                guard !flag.hasPrefix("--") else { throw CLIError.message("import 不支持的参数：\(flag)") }
                request.paths.append(flag); index += 1
            }
        }
        let validated = try request.validated()
        let budget = timeout ?? (wait ? 1800 : 120)
        let deadline = Date().addingTimeInterval(budget)
        var result = try runImport(validated, root: root, launch: launch, deadline: deadline)
        if wait { try attachRecordings(&result, store: store, deadline: deadline) }
        try output(result)
        if (result["accepted"] as? Bool) != true { exit(1) }
    case "jobs":
        let subcommand = (arguments.count > 1 && arguments[1] != "--all") ? arguments[1] : "list"
        switch subcommand {
        case "wait":
            var ids: [UUID] = []
            var timeout: TimeInterval = 1800
            var index = 2
            while index < arguments.count {
                if arguments[index] == "--timeout" {
                    guard arguments.indices.contains(index + 1), let value = TimeInterval(arguments[index + 1]), value > 0 else { throw CLIError.message("--timeout 需要正数秒。") }
                    timeout = value; index += 2
                } else { ids.append(try uuid(arguments[index])); index += 1 }
            }
            guard !ids.isEmpty, ids.count <= 50 else { throw CLIError.message("jobs wait 需要 1–50 个录音 UUID。") }
            try output(waitManyResult(store: store, ids: ids, timeout: timeout))
        case "cancel", "retry":
            let id = try uuid(arguments.count > 2 ? arguments[2] : nil)
            let request = try TalkTuckJobRequest(operation: subcommand, recordingID: id).validated()
            let value = try enqueueAgentAndWait(action: TalkTuckControlQueue.jobAction, root: root, timeout: 15) { command in command.jobRequest = request }
            try outputAgentResult(value)
        case "list":
            let includeAll = arguments.contains("--all")
            guard arguments.dropFirst(2).allSatisfy({ $0 == "--all" }) else { throw CLIError.message("jobs 只支持 list [--all]、wait、cancel、retry。") }
            try output(try jobsResult(store: store, root: root, includeAll: includeAll))
        default: throw CLIError.message("jobs 只支持 list [--all]、wait、cancel、retry。")
        }
    case "group":
        guard arguments.count > 1 else { throw CLIError.message("group 支持 create NAME、rename ID NAME、delete ID。") }
        let subcommand = arguments[1]
        var request: TalkTuckOrganizeRequest
        switch subcommand {
        case "create":
            guard arguments.count == 3 else { throw CLIError.message("group create 需要分组名。") }
            request = TalkTuckOrganizeRequest(operation: "group_create", name: arguments[2])
        case "rename":
            guard arguments.count >= 4 else { throw CLIError.message("group rename 需要分组 UUID 和新名称。") }
            request = TalkTuckOrganizeRequest(operation: "group_rename", groupID: try uuid(arguments[2]), name: arguments[3...].joined(separator: " "))
        case "delete":
            guard arguments.count == 3 else { throw CLIError.message("group delete 需要分组 UUID。") }
            request = TalkTuckOrganizeRequest(operation: "group_delete", groupID: try uuid(arguments[2]))
        default: throw CLIError.message("group 支持 create NAME、rename ID NAME、delete ID。")
        }
        let validated = try request.validated()
        let value = try enqueueAgentAndWait(action: TalkTuckControlQueue.organizeAction, root: root, timeout: 15) { command in command.organizeRequest = validated }
        try outputAgentResult(value)
    case "move":
        var group: UUID?, ungrouped = false
        var ids: [UUID] = []
        var index = 1
        while index < arguments.count {
            let flag = arguments[index]
            if flag == "--group" { guard arguments.indices.contains(index + 1) else { throw CLIError.message("--group 缺少分组 UUID。") }; group = try uuid(arguments[index + 1]); index += 2 }
            else if flag == "--ungrouped" { ungrouped = true; index += 1 }
            else { ids.append(try uuid(flag)); index += 1 }
        }
        let validated = try TalkTuckOrganizeRequest(operation: "move", recordingIDs: ids, groupID: group, ungrouped: ungrouped ? true : nil).validated()
        let value = try enqueueAgentAndWait(action: TalkTuckControlQueue.organizeAction, root: root, timeout: 15) { command in command.organizeRequest = validated }
        try outputAgentResult(value)
    case "rename":
        guard arguments.count >= 3 else { throw CLIError.message("rename 需要录音 UUID 和新标题。") }
        let validated = try TalkTuckOrganizeRequest(operation: "rename", recordingID: try uuid(arguments[1]), title: arguments[2...].joined(separator: " ")).validated()
        let value = try enqueueAgentAndWait(action: TalkTuckControlQueue.organizeAction, root: root, timeout: 15) { command in command.organizeRequest = validated }
        try outputAgentResult(value)
    case "speaker":
        guard arguments.count >= 2 else { throw CLIError.message("speaker 支持 rename ID SPEAKER_ID NAME [--merge-into TARGET] 与 merge ID SOURCE TARGET。") }
        let subcommand = arguments[1]
        var request: TalkTuckOrganizeRequest
        if subcommand == "rename" {
            var parts = Array(arguments.dropFirst(2)); var mergeInto: String?
            if let index = parts.firstIndex(of: "--merge-into") {
                guard parts.indices.contains(index + 1) else { throw CLIError.message("--merge-into 缺少目标发言人。") }
                mergeInto = parts[index + 1]; parts.removeSubrange(index...index+1)
            }
            guard parts.count >= 3 else { throw CLIError.message("speaker rename 需要录音 UUID、发言人 ID 和新姓名。") }
            request = TalkTuckOrganizeRequest(operation: "speaker_rename", recordingID: try uuid(parts[0]), name: parts[2...].joined(separator: " "), speakerID: parts[1], targetSpeakerID: mergeInto)
        } else if subcommand == "merge" {
            guard arguments.count == 5 else { throw CLIError.message("speaker merge 需要录音 UUID、源发言人 ID 和目标任务人 ID。") }
            request = TalkTuckOrganizeRequest(operation: "speaker_merge", recordingID: try uuid(arguments[2]), speakerID: arguments[3], targetSpeakerID: arguments[4])
        } else { throw CLIError.message("speaker 支持 rename 与 merge。") }
        let validated = try request.validated()
        let value = try enqueueAgentAndWait(action: TalkTuckControlQueue.organizeAction, root: root, timeout: 15) { command in command.organizeRequest = validated }
        try outputAgentResult(value)
    case "hotwords":
        guard arguments.count > 1 else { throw CLIError.message("hotwords 支持 list、add WORD...、remove WORD。") }
        let operation = arguments[1]
        var words: [String]? = nil
        if operation == "add" {
            let raw = arguments.dropFirst(2).flatMap { $0.split(whereSeparator: { ",，、".contains($0) }).map(String.init) }
            guard !raw.isEmpty else { throw CLIError.message("hotwords add 需要至少一个热词。") }
            words = raw
        } else if operation == "remove" {
            guard arguments.count == 3 else { throw CLIError.message("hotwords remove 需要一个热词。") }
            words = [arguments[2]]
        } else if operation != "list" { throw CLIError.message("hotwords 支持 list、add WORD...、remove WORD。") }
        let request = try TalkTuckHotwordsRequest(operation: operation, words: words).validated()
        let value = try enqueueAgentAndWait(action: TalkTuckControlQueue.hotwordsAction, root: root, timeout: 15) { command in command.hotwordsRequest = request }
        try outputAgentResult(value)
    case "clip":
        var request = TalkTuckClipRequest(recordingID: try uuid(arguments.count > 1 ? arguments[1] : nil), outputPath: "")
        var timeout: TimeInterval = 120
        var index = 2
        var outputPath: String?
        while index < arguments.count {
            let flag = arguments[index]
            guard arguments.indices.contains(index + 1) else { throw CLIError.message("\(flag) 缺少值。") }
            let value = arguments[index + 1]
            switch flag {
            case "--paragraph": request.paragraphID = try uuid(value)
            case "--part": guard let number = Int(value) else { throw CLIError.message("--part 需要整数。") }; request.audioPart = number
            case "--start": guard let number = Double(value), number >= 0 else { throw CLIError.message("--start 需要非负秒数。") }; request.start = number
            case "--end": guard let number = Double(value), number > 0 else { throw CLIError.message("--end 需要正数秒。") }; request.end = number
            case "--output": outputPath = value
            case "--timeout": guard let seconds = TimeInterval(value), seconds > 0 else { throw CLIError.message("--timeout 需要正数秒。") }; timeout = seconds
            default: throw CLIError.message("clip 不支持的参数：\(flag)")
            }
            index += 2
        }
        guard let outputPath else { throw CLIError.message("clip 需要 --output /绝对路径/片段.m4a。") }
        request.outputPath = outputPath
        let validated = try request.validated()
        let value = try enqueueAgentAndWait(action: TalkTuckControlQueue.clipAction, root: root, timeout: timeout) { command in command.clipRequest = validated }
        try outputAgentResult(value)
    case "deliver":
        let recordingID = try uuid(arguments.count > 1 ? arguments[1] : nil)
        var target = ""
        var wait = false
        var timeout: TimeInterval = 300
        var index = 2
        while index < arguments.count {
            let flag = arguments[index]
            if flag == "--wait" { wait = true; index += 1; continue }
            guard arguments.indices.contains(index + 1) else { throw CLIError.message("\(flag) 缺少值。") }
            let value = arguments[index + 1]
            switch flag {
            case "--to": target = value
            case "--timeout": guard let seconds = TimeInterval(value), seconds > 0 else { throw CLIError.message("--timeout 需要正数秒。") }; timeout = seconds
            default: throw CLIError.message("deliver 不支持的参数：\(flag)")
            }
            index += 2
        }
        guard !target.isEmpty else { throw CLIError.message("deliver 需要 --to \(TalkTuckDeliverRequest.targets.joined(separator: "|"))。") }
        let validated = try TalkTuckDeliverRequest(recordingID: recordingID, target: target).validated()
        let value: [String: Any]
        if wait {
            value = try enqueueAgentAndWait(action: TalkTuckControlQueue.deliverAction, root: root, timeout: timeout) { command in command.deliverRequest = validated }
        } else {
            value = try enqueueAgentOnly(action: TalkTuckControlQueue.deliverAction, root: root) { command in command.deliverRequest = validated }
        }
        try outputAgentResult(value)
    case "wait":
        guard arguments.count > 1 else { throw CLIError.message("wait需要录音UUID。") }
        let recordingID = try uuid(arguments[1])
        var timeout: TimeInterval = 1800
        if let index = arguments.firstIndex(of: "--timeout") {
            guard arguments.indices.contains(index + 1), let value = TimeInterval(arguments[index + 1]), value > 0 else { throw CLIError.message("--timeout 需要正数秒。") }
            timeout = value
        }
        let deadline = Date().addingTimeInterval(timeout)
        let outcome = waitForRecord(store, id: recordingID, deadline: deadline)
        guard let record = outcome.record else { throw CLIError.message("找不到录音或快照尚未生成。") }
        if outcome.timedOut, !runtimeReady(root: root) { throw CLIError.message("等待超时且 TalkTuck 未运行：任务不会推进，请先打开 TalkTuck。") }
        try output(jsonValue(record))
    case "read", "audio":
        let id = try uuid(arguments.count > 1 ? arguments[1] : nil)
        if arguments[0] == "audio" {
            try output(jsonValue(try store.read(id).audioFiles)); break
        }
        var offset: Int?
        var limit: Int?
        var maxChars: Int?
        var paragraphsRange: String?
        var index = 2
        while index < arguments.count {
            let flag = arguments[index]
            if ["--include-preview", "--format"].contains(flag) {
                if flag == "--format" {
                    guard arguments.indices.contains(index + 1) else { throw CLIError.message("--format 缺少值。") }
                    index += 2
                } else { index += 1 }
                continue
            }
            guard ["--offset", "--limit", "--max-chars", "--paragraphs"].contains(flag), arguments.indices.contains(index + 1) else {
                throw CLIError.message("read 不支持的参数：\(flag)")
            }
            let value = arguments[index + 1]
            switch flag {
            case "--offset": guard let number = Int(value), number >= 0 else { throw CLIError.message("--offset 需要非负整数。") }; offset = number
            case "--limit": guard let number = Int(value), number > 0 else { throw CLIError.message("--limit 需要正整数。") }; limit = number
            case "--max-chars": guard let number = Int(value), number > 0 else { throw CLIError.message("--max-chars 需要正整数。") }; maxChars = number
            case "--paragraphs": paragraphsRange = value
            default: break
            }
            index += 2
        }
        if let range = paragraphsRange {
            let parts = range.split(separator: "-").compactMap { Int($0) }
            guard parts.count == 1 || parts.count == 2 else { throw CLIError.message("--paragraphs 格式应为 START-END（从 0 开始，包含两端）。") }
            let start = parts[0], end = parts.count == 2 ? parts[1] : start
            guard start >= 0, end >= start else { throw CLIError.message("--paragraphs 范围无效。") }
            offset = start; limit = end - start + 1
        }
        if offset != nil || limit != nil || maxChars != nil {
            let formatIndex = arguments.firstIndex(of: "--format")
            let format = formatIndex.flatMap { arguments.indices.contains($0 + 1) ? arguments[$0 + 1] : nil } ?? "json"
            guard format == "json" else { throw CLIError.message("分页读取只支持 json。") }
            let record = try store.read(id, includePreview: arguments.contains("--include-preview"))
            try output(try recordPage(record, offset: offset ?? 0, limit: limit, maxChars: maxChars))
            break
        }
        let record = try store.read(id, includePreview: arguments.contains("--include-preview"))
        let formatIndex = arguments.firstIndex(of: "--format")
        let format = formatIndex.flatMap { arguments.indices.contains($0 + 1) ? arguments[$0 + 1] : nil } ?? "json"
        if format == "json" { try output(jsonValue(record)) }
        else {
            let content: String
            switch format { case "md": content = record.markdown; case "txt": content = record.finalText; case "srt": content = record.originalSubtitles
            default: throw CLIError.message("format必须为json、md、txt或srt。") }
            FileHandle.standardOutput.write(Data(content.utf8))
        }
    case "changes":
        guard let index = arguments.firstIndex(of: "--since"), arguments.indices.contains(index + 1), let cursor = Int(arguments[index + 1]), cursor >= 0 else { throw CLIError.message("changes需要--since非负整数。") }
        try output(jsonValue(store.changes(since: cursor)))
    case "mcp": mcp(store)
    case "help", "--help":
        print("""
        talktuck [--root 目录] 命令：
          setup [--json] | doctor [--json|--human] | status | result COMMAND_UUID
          list [--query 文本] [--group UUID|--ungrouped]
          search 文本 [--from 日期] [--to 日期] [--speaker 文本] [--group UUID|--ungrouped] [--stage 阶段] [--limit N] [--offset N]
          outline UUID [--include-preview]
          read UUID [--format json|md|txt|srt] [--include-preview] [--offset N] [--limit N] [--max-chars N] [--paragraphs START-END]
          audio UUID | changes --since N | wait UUID [--timeout 秒]
          import PATH... [--language zh|yue|en|auto] [--hotwords 词1,词2] [--context 说明] [--title 标题] [--group 分组名或UUID] [--source-url URL] [--external-id ID] [--force] [--launch] [--wait] [--timeout 秒]
          jobs [--all] | jobs wait UUID... [--timeout 秒] | jobs cancel UUID | jobs retry UUID
          group create 名称 | group rename UUID 名称 | group delete UUID
          move UUID... --group UUID|--ungrouped | rename UUID 标题
          speaker rename UUID SPEAKER_ID 姓名 [--merge-into TARGET] | speaker merge UUID SOURCE TARGET
          hotwords list | hotwords add 词1 词2... | hotwords remove 词
          clip UUID [--paragraph UUID | --part N --start 秒 --end 秒] --output /绝对路径/片段.m4a [--timeout 秒]
          deliver UUID --to feishu_minutes|feishu_doc|dingtalk_doc|wecom_doc|notion_doc [--wait] [--timeout 秒]
          control ACTION [--launch] | mcp
        可选 --root 指定 AgentData 目录。--launch 仅用于 start_recording 和 import，且只支持本 App 默认资料目录。
        """)
    default: throw CLIError.message("未知命令，请使用--help。")
    }
} catch { fputs("读取失败：\(error.localizedDescription)\n", stderr); exit(1) }

import Foundation

func jsonValue<T: Encodable>(_ value: T) throws -> Any { try JSONSerialization.jsonObject(with: AgentCodec.encoder().encode(value), options: [.fragmentsAllowed]) }
func output(_ value: Any) throws {
    let data = try JSONSerialization.data(withJSONObject: value, options: [.sortedKeys, .fragmentsAllowed, .withoutEscapingSlashes])
    FileHandle.standardOutput.write(data); FileHandle.standardOutput.write(Data("\n".utf8))
}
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
func boolArgument(_ value: Any?, name: String) throws -> Bool? {
    guard let value else { return nil }
    guard let flag = value as? Bool else { throw CLIError.message("\(name) 必须是布尔值。") }
    return flag
}
func intArgument(_ value: Any?, name: String) throws -> Int? {
    guard let value else { return nil }
    guard let number = value as? Int, !(value is Bool) else { throw CLIError.message("\(name) 必须是整数。") }
    return number
}

let toolNames = ["get_agent_setup", "list_recordings", "get_recording", "get_transcript", "get_audio_files", "get_changes", "get_recording_status", "get_command_result", "control_recording", "import_media", "wait_for_recording"]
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
    case "get_recording_status":
        return ToolDefinition(description: "读取实际采集状态；available=false时不能宣称录音状态已确认。", properties: [:], required: [], readOnly: true, idempotent: true)
    case "get_command_result":
        return ToolDefinition(description: "读取控制命令回执；accepted仅代表请求已接受，录音状态须另查。", properties: ["commandId": ["type": "string", "format": "uuid"]], required: ["commandId"], readOnly: true, idempotent: true)
    case "control_recording":
        return ToolDefinition(description: "明确要求时控制录音；可用launch=true冷启动。排队成功不是录音成功。", properties: ["action": ["type": "string", "enum": TalkTuckControlQueue.actions], "launch": ["type": "boolean", "default": false]], required: ["action"], readOnly: false, idempotent: false)
    case "get_changes":
        return ToolDefinition(description: "只读变更游标；resyncRequired时重新list", properties: ["since": ["type": "integer", "minimum": 0]], required: ["since"], readOnly: true, idempotent: true)
    case "list_recordings":
        return ToolDefinition(description: "只读列出本机录音与任务阶段，可按文本或分组筛选。", properties: ["query": ["type": "string"], "groupId": ["type": "string", "format": "uuid"], "ungrouped": ["type": "boolean"]], required: [], readOnly: true, idempotent: true)
    case "get_audio_files":
        return ToolDefinition(description: "只读返回录音的本地音频文件引用；读取前重新确认文件存在。", properties: ["id": ["type": "string", "format": "uuid"]], required: ["id"], readOnly: true, idempotent: true)
    case "get_transcript":
        return ToolDefinition(description: "只读返回最终转写正文与分段；默认不返回未定稿预览。", properties: ["id": ["type": "string", "format": "uuid"], "includePreview": ["type": "boolean", "default": false]], required: ["id"], readOnly: true, idempotent: true)
    case "import_media":
        return ToolDefinition(description: "把本机音频或视频交给 TalkTuck 导入并排队转写（ASR、个人热词、分人、声纹命名）。会复制文件到录音库并写入新记录，不修改源文件；同一内容指纹已存在时返回原录音，除非force=true。需要 TalkTuck 正在运行；wait=true 会阻塞等待转写与分人结束（建议配合轮询 get_recording）。", properties: [
            "paths": ["type": "array", "items": ["type": "string"], "minItems": 1, "maxItems": TalkTuckImportRequest.maxPaths],
            "language": ["type": "string", "enum": TalkTuckImportRequest.supportedLanguages],
            "hotwords": ["type": "array", "items": ["type": "string"], "maxItems": TalkTuckImportRequest.maxHotwords],
            "context": ["type": "string"],
            "force": ["type": "boolean", "default": false],
            "launch": ["type": "boolean", "default": false],
            "wait": ["type": "boolean", "default": false],
            "timeoutSeconds": ["type": "integer", "minimum": 1]
        ], required: ["paths"], readOnly: false, idempotent: true)
    case "wait_for_recording":
        return ToolDefinition(description: "等待录音进入终态（completed/partial/failed/interrupted/not_requested）并返回最新快照；超时返回当前快照并把timedOut设为true。读快照，不启动模型。", properties: ["id": ["type": "string", "format": "uuid"], "timeoutSeconds": ["type": "integer", "minimum": 1, "maximum": 600, "default": 60]], required: ["id"], readOnly: true, idempotent: true)
    default:
        return ToolDefinition(description: "只读本机录音与转录。默认不返回未定稿预览。", properties: ["id": ["type": "string", "format": "uuid"], "includePreview": ["type": "boolean", "default": false]], required: ["id"], readOnly: true, idempotent: true)
    }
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
                    case "get_recording_status": value = try runtime(store.root)
                    case "get_command_result": value = try JSONSerialization.jsonObject(with: TalkTuckControlQueue.result(uuid(args["commandId"] as? String), root: store.root))
                    case "list_recordings":
                        guard Set(args.keys).isSubset(of: ["query", "groupId", "ungrouped"]),
                              args["query"] == nil || args["query"] is String,
                              args["groupId"] == nil || args["groupId"] is String,
                              args["ungrouped"] == nil || args["ungrouped"] is Bool else { throw CLIError.message("录音筛选参数类型无效。") }
                        let group = try (args["groupId"] as? String).map { try uuid($0) }
                        value = try summaries(store, query: args["query"] as? String ?? "", groupID: group, ungrouped: args["ungrouped"] as? Bool ?? false)
                    case "control_recording":
                        guard let action = args["action"] as? String else { throw CLIError.message("control_recording需要action") }
                        guard TalkTuckControlQueue.actions.contains(action) else { throw CLIError.message("不支持的录音控制动作。") }
                        if let launch = args["launch"], !(launch is Bool) { throw CLIError.message("launch必须是布尔值。") }
                        try launchIfRequested(args["launch"] as? Bool ?? false, action: action, root: store.root)
                        let command = try TalkTuckControlQueue.enqueue(action: action, root: store.root)
                        value = ["accepted": true, "commandId": command.id.uuidString, "action": action]
                    case "import_media":
                        let allowed: Set<String> = ["paths", "language", "hotwords", "context", "force", "launch", "wait", "timeoutSeconds"]
                        guard Set(args.keys).isSubset(of: allowed) else { throw CLIError.message("import_media 包含不支持的参数。") }
                        guard let paths = args["paths"] as? [String] else { throw CLIError.message("import_media 需要 paths 字符串数组。") }
                        if let language = args["language"], !(language is String) { throw CLIError.message("language 必须是字符串。") }
                        if let context = args["context"], !(context is String) { throw CLIError.message("context 必须是字符串。") }
                        var request = TalkTuckImportRequest(paths: paths)
                        request.language = args["language"] as? String
                        request.hotwords = try stringArrayArgument(args["hotwords"], name: "hotwords")
                        request.context = args["context"] as? String
                        request.force = try boolArgument(args["force"], name: "force") ?? false
                        let launch = try boolArgument(args["launch"], name: "launch") ?? false
                        let wait = try boolArgument(args["wait"], name: "wait") ?? false
                        let requestedTimeout = try intArgument(args["timeoutSeconds"], name: "timeoutSeconds")
                        let budget = requestedTimeout ?? (wait ? 300 : 120)
                        guard budget > 0 else { throw CLIError.message("timeoutSeconds 必须大于 0。") }
                        let capped = min(budget, wait ? 1800 : 600)
                        let deadline = Date().addingTimeInterval(TimeInterval(capped))
                        var imported = try runImport(try request.validated(), root: store.root, launch: launch, deadline: deadline)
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
                    case "get_changes":
                        guard let since = args["since"] as? Int, since >= 0 else { throw CLIError.message("since必须是非负整数。") }
                        value = try jsonValue(store.changes(since: since))
                    default:
                        let record = try store.read(uuid(args["id"] as? String), includePreview: args["includePreview"] as? Bool ?? false)
                        if name == "get_audio_files" { value = try jsonValue(record.audioFiles) }
                        else if name == "get_transcript" {
                            var transcript: [String: Any] = ["id": record.id.uuidString, "revision": record.revision, "finalText": record.finalText, "paragraphs": try jsonValue(record.paragraphs), "transcriptionReady": record.transcriptionReady, "ready": record.ready]
                            if let processing = record.processing { transcript["processing"] = try jsonValue(processing) }
                            if let readiness = record.readiness { transcript["readiness"] = try jsonValue(readiness) }
                            if let preview = record.livePreview { transcript["livePreview"] = preview; transcript["previewIsFinal"] = false }
                            value = transcript
                        } else { value = try jsonValue(record) }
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
    case "status": try output(runtime(root))
    case "result": try output(JSONSerialization.jsonObject(with: TalkTuckControlQueue.result(uuid(arguments.count > 1 ? arguments[1] : nil), root: root)))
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
            case "--language", "--hotwords", "--context", "--timeout":
                guard arguments.indices.contains(index + 1) else { throw CLIError.message("\(flag) 缺少值。") }
                let value = arguments[index + 1]
                if flag == "--language" { request.language = value }
                else if flag == "--hotwords" { request.hotwords = value.split(whereSeparator: { ",，、".contains($0) }).map(String.init) }
                else if flag == "--context" { request.context = value }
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
        let record = try store.read(uuid(arguments.count > 1 ? arguments[1] : nil), includePreview: arguments.contains("--include-preview"))
        if arguments[0] == "audio" { try output(jsonValue(record.audioFiles)); break }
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
    case "help", "--help": print("talktuck setup [--json] | list | read UUID [--format json|md|txt|srt] [--include-preview] | audio UUID | changes --since N | status | result COMMAND_UUID | control ACTION [--launch] | import PATH... [--language zh|yue|en|auto] [--hotwords 词1,词2] [--context 说明] [--force] [--launch] [--wait] [--timeout 秒] | wait UUID [--timeout 秒] | mcp\n可选 --root 指定AgentData目录。--launch仅用于start_recording和import，且只支持本App默认资料目录。")
    default: throw CLIError.message("未知命令，请使用--help。")
    }
} catch { fputs("读取失败：\(error.localizedDescription)\n", stderr); exit(1) }
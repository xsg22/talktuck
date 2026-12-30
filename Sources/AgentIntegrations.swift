import Foundation

/// TalkTuck 在「连接器 → AI 访问」里直接安装到的本机 Agent 目录。
/// 每个 Agent 使用其原生发现机制：Codex / Claude Code / WorkBuddy 的 Skill 目录，Gemini CLI 的扩展目录，豆包的连接器 shim。
enum AgentIntegrationID: String, CaseIterable, Identifiable {
    case doubao
    case workbuddy
    case codex
    case claudeCode = "claude-code"
    case geminiCLI = "gemini-cli"

    var id: String { rawValue }
}

struct AgentIntegrationStatus: Equatable {
    enum Phase: Equatable {
        case notInstalled
        case installed
        case updateAvailable
        /// 豆包连接器 shim 已安装，但还没有检测到启用的 TalkTuck 转写插件。
        case connectorInstalled
        /// 豆包已启用 TalkTuck 转写插件。
        case pluginEnabled
    }
    var phase: Phase
    var location: URL?
}

enum AgentIntegrationError: LocalizedError, Equatable {
    case conflictingDirectory(String)
    case invalidRelativePath(String)
    case unsupportedTarget(String)
    case missingBundledPlugin
    case exportFailed(String)

    var errorDescription: String? {
        switch self {
        case .conflictingDirectory(let path):
            return "目标目录已有同名的非 TalkTuck 技能，未做覆盖：\(path)"
        case .invalidRelativePath(let path):
            return "安装文件路径不安全：\(path)"
        case .unsupportedTarget(let id):
            return "当前不支持安装到该目标：\(id)"
        case .missingBundledPlugin:
            return "App 内缺少豆包插件包，请重新构建或安装完整版本。"
        case .exportFailed(let reason):
            return "导出插件包失败：\(reason)"
        }
    }
}

enum AgentIntegrationInstaller {
    private static var fm: FileManager { FileManager.default }
    static var defaultHome: URL { FileManager.default.homeDirectoryForCurrentUser }

    // MARK: 路径

    /// 技能型 Agent 的个人技能目录；豆包和 Gemini CLI 不使用这个返回值。
    static func skillDirectory(for id: AgentIntegrationID, home: URL = defaultHome) -> URL? {
        switch id {
        case .codex: return home.appendingPathComponent(".agents/skills/talktuck")
        case .claudeCode: return home.appendingPathComponent(".claude/skills/talktuck")
        case .workbuddy: return home.appendingPathComponent(".workbuddy/skills/talktuck")
        case .geminiCLI, .doubao: return nil
        }
    }

    static func geminiExtensionDirectory(home: URL = defaultHome) -> URL {
        home.appendingPathComponent(".gemini/extensions/talktuck")
    }

    // MARK: 状态

    static func status(for id: AgentIntegrationID, setup: AgentSetup, home: URL = defaultHome) -> AgentIntegrationStatus {
        switch id {
        case .codex, .claudeCode, .workbuddy:
            guard let directory = skillDirectory(for: id, home: home) else { return .init(phase: .notInstalled) }
            if let files = try? setup.skillFiles(),
               let assets = try? setup.skillAssetFiles(),
               filesMatch(files, binaryFiles: assets, in: directory) {
                return .init(phase: .installed, location: directory)
            }
            if directoryIsManagedSkill(directory) { return .init(phase: .updateAvailable, location: directory) }
            return .init(phase: .notInstalled, location: directory)
        case .geminiCLI:
            let directory = geminiExtensionDirectory(home: home)
            if let files = try? geminiExtensionFiles(setup), filesMatch(files, in: directory) {
                return .init(phase: .installed, location: directory)
            }
            let manifest = directory.appendingPathComponent("gemini-extension.json")
            if let data = try? Data(contentsOf: manifest),
               let text = String(data: data, encoding: .utf8), text.contains("\"talktuck\"") {
                return .init(phase: .updateAvailable, location: directory)
            }
            return .init(phase: .notInstalled, location: directory)
        case .doubao:
            if let enabled = doubaoEnabledSkillURL(home: home) {
                return .init(phase: .pluginEnabled, location: enabled)
            }
            if let shim = doubaoConnectorShimURLs(home: home).first(where: { fm.fileExists(atPath: $0.path) }) {
                return .init(phase: .connectorInstalled, location: shim)
            }
            return .init(phase: .notInstalled, location: home.appendingPathComponent("Library/Application Support/Doubao"))
        }
    }

    // MARK: 安装

    /// 安装到对应 Agent 的原生发现目录。只写 TalkTuck 自己的文件，不覆盖同名的非自有技能。
    @discardableResult
    static func install(_ id: AgentIntegrationID, setup: AgentSetup, home: URL = defaultHome) throws -> [URL] {
        switch id {
        case .codex, .claudeCode, .workbuddy:
            guard let directory = skillDirectory(for: id, home: home) else { throw AgentIntegrationError.unsupportedTarget(id.rawValue) }
            let files = try setup.skillFiles()
            let assets = try setup.skillAssetFiles()
            try writeSkillFiles(files, binaryFiles: assets, to: directory, isManaged: { directoryIsManagedSkill(directory) })
            return [directory]
        case .geminiCLI:
            let directory = geminiExtensionDirectory(home: home)
            let files = try geminiExtensionFiles(setup)
            let managed = { () -> Bool in
                guard let data = try? Data(contentsOf: directory.appendingPathComponent("gemini-extension.json")),
                      let text = String(data: data, encoding: .utf8) else { return false }
                return text.contains("\"talktuck\"")
            }
            try writeSkillFiles(files, to: directory, isManaged: managed)
            return [directory]
        case .doubao:
            let urls = try installDoubaoConnector(home: home)
            return urls
        }
    }

    /// Gemini CLI 的本地扩展：manifest 内注册 TalkTuck MCP，GEMINI.md 提供完整使用边界，skills/talktuck 提供原生 Skill。
    static func geminiExtensionFiles(_ setup: AgentSetup) throws -> [String: String] {
        let manifest: [String: Any] = [
            "name": "talktuck",
            "version": setup.version,
            "description": "Transcribe local audio or video with TalkTuck on this Mac and read structured transcripts.",
            "mcpServers": ["talktuck": setup.mcpConfiguration],
            "contextFileName": "GEMINI.md"
        ]
        let json = (try? JSONSerialization.data(withJSONObject: manifest, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]))
            .map { String(decoding: $0, as: UTF8.self) } ?? "{}"
        var files: [String: String] = [:]
        for (relative, content) in try setup.skillFiles() {
            files["skills/talktuck/" + relative] = content
        }
        files["gemini-extension.json"] = json
        let skill = files["skills/talktuck/SKILL.md"] ?? ""
        files["GEMINI.md"] = "# TalkTuck\n\n" + stripFrontMatter(skill)
        return files
    }

    private static func writeSkillFiles(_ files: [String: String], binaryFiles: [String: Data] = [:], to directory: URL, isManaged: () -> Bool) throws {
        if fm.fileExists(atPath: directory.path) {
            let existing = (try? fm.contentsOfDirectory(atPath: directory.path)) ?? []
            if !existing.isEmpty && !isManaged() {
                throw AgentIntegrationError.conflictingDirectory(directory.path)
            }
            var isDirectory: ObjCBool = false
            if !fm.fileExists(atPath: directory.path, isDirectory: &isDirectory) || !isDirectory.boolValue {
                throw AgentIntegrationError.conflictingDirectory(directory.path)
            }
        }
        for (relative, content) in files.sorted(by: { $0.key < $1.key }) {
            let url = try skillFileURL(relative, in: directory)
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(content.utf8).write(to: url, options: .atomic)
        }
        for (relative, content) in binaryFiles.sorted(by: { $0.key < $1.key }) {
            let url = try skillFileURL(relative, in: directory)
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try content.write(to: url, options: .atomic)
        }
    }

    private static func skillFileURL(_ relative: String, in directory: URL) throws -> URL {
        let components = relative.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard !relative.hasPrefix("/"), !components.contains(".."), !components.contains(""), !components.contains(".") else {
            throw AgentIntegrationError.invalidRelativePath(relative)
        }
        return directory.appendingPathComponent(relative)
    }

    private static func filesMatch(_ files: [String: String], binaryFiles: [String: Data] = [:], in directory: URL) -> Bool {
        for (relative, content) in files {
            guard let data = try? Data(contentsOf: directory.appendingPathComponent(relative)),
                  data == Data(content.utf8) else { return false }
        }
        for (relative, content) in binaryFiles {
            guard let data = try? Data(contentsOf: directory.appendingPathComponent(relative)),
                  data == content else { return false }
        }
        return true
    }

    private static func directoryIsManagedSkill(_ directory: URL) -> Bool {
        guard fm.fileExists(atPath: directory.path) else { return false }
        if fm.fileExists(atPath: directory.appendingPathComponent("references/connection.json").path) { return true }
        guard let data = try? Data(contentsOf: directory.appendingPathComponent("SKILL.md")),
              let text = String(data: data, encoding: .utf8) else { return false }
        return text.contains("name: talktuck")
    }

    private static func stripFrontMatter(_ markdown: String) -> String {
        guard markdown.hasPrefix("---\n"), let end = markdown.range(of: "\n---\n", range: markdown.dropFirst(4).startIndex..<markdown.endIndex) else {
            return markdown
        }
        let body = String(markdown[end.upperBound...])
        return String(body.drop(while: { $0 == "\n" || $0 == "\r" }))
    }

    // MARK: 豆包

    static let doubaoPluginPageURL = URL(string: "https://www.doubao.com/chat/skills?view=manage&tab=plugin")!

    /// 豆包插件「TalkTuck 转写」通过连接器调用本机 `talktuck`。与 com.doubao/cli.json 的安装脚本保持同一份 shim。
    static let doubaoCliShim = #"""
#!/bin/sh
if [ -n "${TALKTUCK_CLI:-}" ] && [ -x "$TALKTUCK_CLI" ]; then exec "$TALKTUCK_CLI" "$@"; fi
for p in "/Applications/TalkTuck.app/Contents/MacOS/talktuck" "$HOME/Applications/TalkTuck.app/Contents/MacOS/talktuck"; do
  if [ -x "$p" ]; then exec "$p" "$@"; fi
done
app="$(/usr/bin/osascript -e 'POSIX path of (path to application id "com.xsg.talktuck")' 2>/dev/null || true)"
if [ -n "$app" ] && [ -x "${app%/}/Contents/MacOS/talktuck" ]; then exec "${app%/}/Contents/MacOS/talktuck" "$@"; fi
echo "未找到 TalkTuck Mac 应用：请先安装并打开 https://talktuck.tech 提供的 TalkTuck。" >&2
exit 127
"""#

    static func doubaoConnectorShimURLs(home: URL = defaultHome) -> [URL] {
        var dirs: [URL] = []
        let doubaoRoot = home.appendingPathComponent("Library/Application Support/Doubao")
        if let profiles = try? fm.contentsOfDirectory(at: doubaoRoot, includingPropertiesForKeys: [.isDirectoryKey]) {
            for profile in profiles.sorted(by: { $0.path < $1.path }) {
                dirs.append(profile.appendingPathComponent("connector_runtime/shims"))
                dirs.append(profile.appendingPathComponent("connector_runtime/tool_prefix/bin"))
            }
        }
        dirs.append(home.appendingPathComponent(".local/bin"))
        if home.standardizedFileURL.path == defaultHome.standardizedFileURL.path {
            dirs.append(URL(fileURLWithPath: "/opt/homebrew/bin"))
            dirs.append(URL(fileURLWithPath: "/usr/local/bin"))
        }
        return dirs.filter { fm.fileExists(atPath: $0.path) && fm.isWritableFile(atPath: $0.path) }
            .map { $0.appendingPathComponent("talktuck") }
    }

    static func doubaoEnabledSkillURL(home: URL = defaultHome) -> URL? {
        let doubaoRoot = home.appendingPathComponent("Library/Application Support/Doubao")
        guard let profiles = try? fm.contentsOfDirectory(at: doubaoRoot, includingPropertiesForKeys: nil) else { return nil }
        for profile in profiles.sorted(by: { $0.path < $1.path }) {
            let skill = profile.appendingPathComponent(".doubao/agent_mode/workspace/.user_skills/talktuck/SKILL.md")
            if fm.fileExists(atPath: skill.path) { return skill }
        }
        return nil
    }

    @discardableResult
    static func installDoubaoConnector(home: URL = defaultHome) throws -> [URL] {
        let localBin = home.appendingPathComponent(".local/bin")
        try fm.createDirectory(at: localBin, withIntermediateDirectories: true)
        // 目录集合在补建 ~/.local/bin 之后重新计算，保证新目录也会写入。
        var urls = doubaoConnectorShimURLs(home: home)
        if !urls.contains(where: { $0 == localBin.appendingPathComponent("talktuck") }) {
            urls.append(localBin.appendingPathComponent("talktuck"))
        }
        guard !urls.isEmpty else { throw AgentIntegrationError.exportFailed("没有可写的连接器目录") }
        var written: [URL] = []
        for url in urls {
            if fm.fileExists(atPath: url.path) {
                // 已存在但不是 TalkTuck 连接器时保留原文件，避免覆盖其他命令。
                if let text = try? String(contentsOf: url, encoding: .utf8), !text.contains("TalkTuck") { continue }
            }
            do {
                try Data(doubaoCliShim.utf8).write(to: url, options: .atomic)
                try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
                written.append(url)
            } catch {
                // 其他目录失败不阻止已写入的目录；至少一个可用目录才算成功。
                continue
            }
        }
        guard !written.isEmpty else { throw AgentIntegrationError.exportFailed("没有可写的连接器目录") }
        return written
    }

    // MARK: 导出

    /// 导出任意技能型 Agent 的本地技能包 ZIP（顶层目录 talktuck/），用于 WorkBuddy「上传技能」等包导入入口。
    static func exportSkillPackage(_ id: AgentIntegrationID, setup: AgentSetup, to destination: URL) throws {
        guard [.codex, .claudeCode, .workbuddy].contains(id) else { throw AgentIntegrationError.unsupportedTarget(id.rawValue) }
        let files = try setup.skillFiles()
        let assets = try setup.skillAssetFiles()
        try export(files: files, binaryFiles: assets, to: destination)
    }

    /// 导出豆包标准协议插件包（plugin.json + com.doubao + skills），用于豆包插件上传或分享。
    static func exportDoubaoPlugin(setup: AgentSetup, to destination: URL) throws {
        let source = setup.doubaoPluginURL
        guard fm.fileExists(atPath: source.appendingPathComponent("plugin.json").path),
              fm.fileExists(atPath: source.appendingPathComponent("skills/talktuck/SKILL.md").path) else {
            throw AgentIntegrationError.missingBundledPlugin
        }
        let staging = fm.temporaryDirectory.appendingPathComponent("talktuck-doubao-export-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: staging) }
        let package = staging.appendingPathComponent("talktuck")
        try fm.createDirectory(at: staging, withIntermediateDirectories: true)
        try fm.copyItem(at: source, to: package)
        try zip(package, to: destination)
    }

    private static func export(files: [String: String], binaryFiles: [String: Data] = [:], to destination: URL) throws {
        let staging = fm.temporaryDirectory.appendingPathComponent("talktuck-skill-export-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: staging) }
        let package = staging.appendingPathComponent("talktuck")
        for (relative, content) in files {
            let url = try skillFileURL(relative, in: package)
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(content.utf8).write(to: url, options: .atomic)
        }
        for (relative, content) in binaryFiles {
            let url = try skillFileURL(relative, in: package)
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try content.write(to: url, options: .atomic)
        }
        try zip(package, to: destination)
    }

    private static func zip(_ source: URL, to destination: URL) throws {
        try fm.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        if fm.fileExists(atPath: destination.path) { try fm.removeItem(at: destination) }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        process.arguments = ["-c", "-k", "--keepParent", source.path, destination.path]
        let errorPipe = Pipe()
        process.standardError = errorPipe
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            let data = errorPipe.fileHandleForReading.readDataToEndOfFile()
            let message = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            throw AgentIntegrationError.exportFailed(message.isEmpty ? "ditto 退出码 \(process.terminationStatus)" : message)
        }
    }
}
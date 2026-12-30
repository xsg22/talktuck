import Foundation

@main struct AgentIntegrationSmoke {
    static func check(_ condition: Bool, _ message: String = "") {
        if !condition { fatalError("AgentIntegrationSmoke failed: \(message)") }
    }

    static func main() throws {
        let fm = FileManager.default
        let repo = URL(fileURLWithPath: fm.currentDirectoryPath)
        let root = fm.temporaryDirectory.appendingPathComponent("talktuck-agent-integrations-" + UUID().uuidString)
        defer { try? fm.removeItem(at: root) }

        let app = root.appendingPathComponent("TalkTuck Test.app")
        let resources = app.appendingPathComponent("Contents/Resources")
        try fm.createDirectory(at: app.appendingPathComponent("Contents/MacOS"), withIntermediateDirectories: true)
        try fm.createDirectory(at: resources, withIntermediateDirectories: true)
        try fm.copyItem(at: repo.appendingPathComponent("Resources/AgentSkill"), to: resources.appendingPathComponent("AgentSkill"))
        try fm.copyItem(at: repo.appendingPathComponent("Resources/Info.plist"), to: app.appendingPathComponent("Contents/Info.plist"))
        let pluginSource = repo.appendingPathComponent("Integrations/Doubao/talktuck")
        let pluginDestination = resources.appendingPathComponent("AgentIntegrations/doubao-plugin")
        try fm.createDirectory(at: pluginDestination, withIntermediateDirectories: true)
        for name in ["plugin.json", "README.md"] {
            try fm.copyItem(at: pluginSource.appendingPathComponent(name), to: pluginDestination.appendingPathComponent(name))
        }
        for name in ["com.doubao", "skills"] {
            try fm.copyItem(at: pluginSource.appendingPathComponent(name), to: pluginDestination.appendingPathComponent(name))
        }
        let setup = AgentSetup(appURL: app, dataRoot: root.appendingPathComponent("AgentData"))
        let home = root.appendingPathComponent("home")
        let doubaoProfile = home.appendingPathComponent("Library/Application Support/Doubao/Default")
        try fm.createDirectory(at: doubaoProfile.appendingPathComponent("connector_runtime/shims"), withIntermediateDirectories: true)
        try fm.createDirectory(at: doubaoProfile.appendingPathComponent("connector_runtime/tool_prefix/bin"), withIntermediateDirectories: true)

        // 初始状态：全部未安装。
        for id in AgentIntegrationID.allCases {
            check(AgentIntegrationInstaller.status(for: id, setup: setup, home: home).phase == .notInstalled, "initial \(id)")
        }

        // 技能型 Agent：写入各自原生目录，内容与 setup 输出一致，重复安装幂等。
        let expected = try setup.skillFiles()
        let expectedAssets = try setup.skillAssetFiles()
        check(expected["SKILL.md"] == (try String(contentsOf: repo.appendingPathComponent("Resources/AgentSkill/talktuck/SKILL.md"), encoding: .utf8)))
        check(expected["SKILL.md"]?.contains("display_name: TalkTuck 转写") == true)
        check(expected["SKILL.md"]?.contains("description_zh:") == true)
        check(expected["references/connection.json"] != nil)
        check(expectedAssets["_icon.png"] != nil, "skill icon asset")
        for id in [AgentIntegrationID.codex, .claudeCode, .workbuddy] {
            let written = try AgentIntegrationInstaller.install(id, setup: setup, home: home)
            let directory = AgentIntegrationInstaller.skillDirectory(for: id, home: home)!
            check(written.count == 1 && written[0].standardizedFileURL.path == directory.standardizedFileURL.path, "written dir \(id)")
            for (relative, content) in expected {
                check(try String(contentsOf: directory.appendingPathComponent(relative), encoding: .utf8) == content, "content \(id) \(relative)")
            }
            for (relative, content) in expectedAssets {
                check(try Data(contentsOf: directory.appendingPathComponent(relative)) == content, "asset \(id) \(relative)")
            }
            check(AgentIntegrationInstaller.status(for: id, setup: setup, home: home).phase == .installed, "installed \(id)")
            _ = try AgentIntegrationInstaller.install(id, setup: setup, home: home)
            check(AgentIntegrationInstaller.status(for: id, setup: setup, home: home).phase == .installed, "idempotent \(id)")
        }

        // 旧文件内容不一致 -> 可更新；更新后恢复已安装。
        let codexDirectory = AgentIntegrationInstaller.skillDirectory(for: .codex, home: home)!
        try Data("old".utf8).write(to: codexDirectory.appendingPathComponent("SKILL.md"), options: .atomic)
        check(AgentIntegrationInstaller.status(for: .codex, setup: setup, home: home).phase == .updateAvailable)
        _ = try AgentIntegrationInstaller.install(.codex, setup: setup, home: home)
        check(AgentIntegrationInstaller.status(for: .codex, setup: setup, home: home).phase == .installed)

        // 图标资源变化同样应触发可更新。
        let workbuddyDirectory = AgentIntegrationInstaller.skillDirectory(for: .workbuddy, home: home)!
        try Data("stale".utf8).write(to: workbuddyDirectory.appendingPathComponent("_icon.png"), options: .atomic)
        check(AgentIntegrationInstaller.status(for: .workbuddy, setup: setup, home: home).phase == .updateAvailable)
        _ = try AgentIntegrationInstaller.install(.workbuddy, setup: setup, home: home)
        check(AgentIntegrationInstaller.status(for: .workbuddy, setup: setup, home: home).phase == .installed)

        // 非自有同名技能目录：拒绝覆盖，原文件保持不变。
        let foreignHome = root.appendingPathComponent("foreign-home")
        let foreignDirectory = AgentIntegrationInstaller.skillDirectory(for: .claudeCode, home: foreignHome)!
        try fm.createDirectory(at: foreignDirectory, withIntermediateDirectories: true)
        let foreignMarker = foreignDirectory.appendingPathComponent("SKILL.md")
        try Data("name: someone-else\n".utf8).write(to: foreignMarker)
        do {
            _ = try AgentIntegrationInstaller.install(.claudeCode, setup: setup, home: foreignHome)
            fatalError("foreign skill was overwritten")
        } catch let error as AgentIntegrationError {
            check(error == .conflictingDirectory(foreignDirectory.path))
        }
        check(try String(contentsOf: foreignMarker, encoding: .utf8) == "name: someone-else\n")

        // Gemini CLI 原生扩展：manifest 注册 MCP，GEMINI.md 含完整使用边界，并附原生 Skill 目录。
        _ = try AgentIntegrationInstaller.install(.geminiCLI, setup: setup, home: home)
        let gemini = AgentIntegrationInstaller.geminiExtensionDirectory(home: home)
        let manifestData = try Data(contentsOf: gemini.appendingPathComponent("gemini-extension.json"))
        let manifest = try JSONSerialization.jsonObject(with: manifestData) as! [String: Any]
        check(manifest["name"] as? String == "talktuck" && manifest["version"] as? String == setup.version)
        check(manifest["contextFileName"] as? String == "GEMINI.md")
        let mcp = manifest["mcpServers"] as? [String: [String: Any]]
        let server = mcp?["talktuck"]
        check(server?["command"] as? String == setup.cliURL.path)
        check(server?["args"] as? [String] == ["--root", setup.dataRoot.path, "mcp"])
        let geminiContext = try String(contentsOf: gemini.appendingPathComponent("GEMINI.md"), encoding: .utf8)
        check(geminiContext.hasPrefix("# TalkTuck\n\nRead `references/connection.json`"), "gemini context strips front matter")
        check(geminiContext.contains("## Import and transcribe a local file"))
        check(try String(contentsOf: gemini.appendingPathComponent("skills/talktuck/SKILL.md"), encoding: .utf8) == expected["SKILL.md"])
        check(try String(contentsOf: gemini.appendingPathComponent("skills/talktuck/references/connection.json"), encoding: .utf8) == expected["references/connection.json"])
        check(AgentIntegrationInstaller.status(for: .geminiCLI, setup: setup, home: home).phase == .installed)
        try Data("{\"name\":\"talktuck\",\"version\":\"0\"}".utf8).write(to: gemini.appendingPathComponent("gemini-extension.json"))
        check(AgentIntegrationInstaller.status(for: .geminiCLI, setup: setup, home: home).phase == .updateAvailable)
        _ = try AgentIntegrationInstaller.install(.geminiCLI, setup: setup, home: home)
        check(AgentIntegrationInstaller.status(for: .geminiCLI, setup: setup, home: home).phase == .installed)

        // 豆包：连接器 shim 写入已有 profile；启用插件后状态升级为已启用。
        _ = try AgentIntegrationInstaller.install(.doubao, setup: setup, home: home)
        let shim = home.appendingPathComponent(".local/bin/talktuck")
        let profileShim = doubaoProfile.appendingPathComponent("connector_runtime/shims/talktuck")
        let toolPrefixShim = doubaoProfile.appendingPathComponent("connector_runtime/tool_prefix/bin/talktuck")
        for url in [shim, profileShim, toolPrefixShim] {
            check(fm.fileExists(atPath: url.path), "doubao shim \(url.path)")
            let attrs = try fm.attributesOfItem(atPath: url.path)
            let permissions = (attrs[.posixPermissions] as? NSNumber)?.intValue ?? 0
            check(permissions & 0o111 != 0, "shim executable")
            check(try String(contentsOf: url, encoding: .utf8).contains("TALKTUCK_CLI"))
        }
        check(AgentIntegrationInstaller.status(for: .doubao, setup: setup, home: home).phase == .connectorInstalled)
        let enabled = doubaoProfile.appendingPathComponent(".doubao/agent_mode/workspace/.user_skills/talktuck/SKILL.md")
        try fm.createDirectory(at: enabled.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("name: talktuck\n".utf8).write(to: enabled)
        check(AgentIntegrationInstaller.status(for: .doubao, setup: setup, home: home).phase == .pluginEnabled)

        // 导出技能包与豆包插件包均为顶层 talktuck/ 的可解压 ZIP。
        let exports = root.appendingPathComponent("exports")
        try fm.createDirectory(at: exports, withIntermediateDirectories: true)
        let skillZip = exports.appendingPathComponent("talktuck-skill.zip")
        try AgentIntegrationInstaller.exportSkillPackage(.workbuddy, setup: setup, to: skillZip)
        let skillUnzip = root.appendingPathComponent("skill-unzip")
        try unzip(skillZip, to: skillUnzip)
        check(fm.fileExists(atPath: skillUnzip.appendingPathComponent("talktuck/SKILL.md").path))
        check(fm.fileExists(atPath: skillUnzip.appendingPathComponent("talktuck/references/connection.json").path))
        check(try Data(contentsOf: skillUnzip.appendingPathComponent("talktuck/_icon.png")) == expectedAssets["_icon.png"])

        let pluginZip = exports.appendingPathComponent("talktuck-doubao-plugin.zip")
        try AgentIntegrationInstaller.exportDoubaoPlugin(setup: setup, to: pluginZip)
        let pluginUnzip = root.appendingPathComponent("plugin-unzip")
        try unzip(pluginZip, to: pluginUnzip)
        check(fm.fileExists(atPath: pluginUnzip.appendingPathComponent("talktuck/plugin.json").path))
        check(fm.fileExists(atPath: pluginUnzip.appendingPathComponent("talktuck/com.doubao/cli.json").path))
        check(fm.fileExists(atPath: pluginUnzip.appendingPathComponent("talktuck/skills/talktuck/SKILL.md").path))

        print("PASS: 各助手原生目录安装、状态检测、幂等更新、拒绝覆盖非自有技能、Gemini 扩展 manifest/MCP、豆包 shim/插件状态、技能包与豆包插件包导出")
    }

    private static func unzip(_ archive: URL, to destination: URL) throws {
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        process.arguments = ["-x", "-k", archive.path, destination.path]
        try process.run()
        process.waitUntilExit()
        check(process.terminationStatus == 0, "unzip \(archive.lastPathComponent)")
    }
}
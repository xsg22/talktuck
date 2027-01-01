import Darwin
import Foundation

enum AccountCommandFailure: Error {
    case notConfigured
    case missingScope(scopes: [String], consoleURL: URL?)
    case quotaExceeded
}

/// 内置官方CLI仅通过结构化参数执行；不启动shell、不输出凭证或完整服务地址。
actor AccountCommandRunner {
    static func run(executable: URL, arguments: [String], input: Data? = nil, directory: URL? = nil, timeout: TimeInterval = 300) async throws -> [String: Any] {
        let raw = try await execute(executable: executable, arguments: arguments, input: input, directory: directory, timeout: timeout)
        if raw.status != 0 {
            for data in [raw.stdout, raw.stderr] {
                guard let result = rawObject(data), let error = result["error"] as? [String: Any] else { continue }
                if error["type"] as? String == "config", error["subtype"] as? String == "not_configured" {
                    throw AccountCommandFailure.notConfigured
                }
                if error["subtype"] as? String == "quota_exceeded" || (error["code"] as? NSNumber)?.intValue == 2091008 {
                    throw AccountCommandFailure.quotaExceeded
                }
                if error["subtype"] as? String == "missing_scope" || error["missing_scopes"] != nil {
                    let scopes = error["missing_scopes"] as? [String] ?? []
                    let console = (error["console_url"] as? String).flatMap(FeishuJSON.officialConsoleURL)
                    throw AccountCommandFailure.missingScope(scopes: scopes, consoleURL: console)
                }
            }
            throw MCPError.message("账号服务操作未完成（\(raw.status)）。请检查登录授权与文档权限后重试；不会自动重复发送。")
        }
        guard raw.stdout.count < 16 * 1024 * 1024 else { throw MCPError.message("账号服务响应过大。") }
        return try parse(raw.stdout)
    }

    /// 读取只输出纯文本的官方 CLI 命令（例如企业微信 `auth show --status`）。
    static func runText(executable: URL, arguments: [String], directory: URL? = nil, timeout: TimeInterval = 30) async throws -> (status: Int32, stdout: String, stderr: String) {
        let raw = try await execute(executable: executable, arguments: arguments, input: nil, directory: directory, timeout: timeout)
        guard raw.stdout.count < 16 * 1024 * 1024, raw.stderr.count < 2 * 1024 * 1024 else {
            throw MCPError.message("账号服务响应过大。")
        }
        return (raw.status, String(decoding: raw.stdout, as: UTF8.self), String(decoding: raw.stderr, as: UTF8.self))
    }

    /// 只读校验（如 `auth check`）在 scope 缺失时会以非零状态退出但返回完整 JSON；保留结果供调用方判断。
    static func runAllowingFailure(executable: URL, arguments: [String], timeout: TimeInterval = 30) async throws -> (status: Int32, json: [String: Any]?) {
        let raw = try await execute(executable: executable, arguments: arguments, input: nil, directory: nil, timeout: timeout)
        guard raw.stdout.count < 16 * 1024 * 1024 else { throw MCPError.message("账号服务响应过大。") }
        return (raw.status, rawObject(raw.stdout))
    }

    private static func execute(executable: URL, arguments: [String], input: Data?, directory: URL?, timeout: TimeInterval) async throws -> (status: Int32, stdout: Data, stderr: Data) {
        try await Task.detached(priority: .userInitiated) {
            let root = FileManager.default.temporaryDirectory.appendingPathComponent("TalkTuck-account-" + UUID().uuidString)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            defer { try? FileManager.default.removeItem(at: root) }
            let stdoutURL = root.appendingPathComponent("output"), stderrURL = root.appendingPathComponent("error")
            FileManager.default.createFile(atPath: stdoutURL.path, contents: nil, attributes: [.posixPermissions: 0o600])
            FileManager.default.createFile(atPath: stderrURL.path, contents: nil, attributes: [.posixPermissions: 0o600])
            let stdout = try FileHandle(forWritingTo: stdoutURL), stderr = try FileHandle(forWritingTo: stderrURL)
            defer { try? stdout.close(); try? stderr.close() }
            let process = Process()
            process.executableURL = executable; process.arguments = arguments; process.currentDirectoryURL = directory
            process.standardOutput = stdout; process.standardError = stderr
            let inputURL = root.appendingPathComponent("input")
            try (input ?? Data()).write(to: inputURL, options: .atomic)
            let stdin = try FileHandle(forReadingFrom: inputURL)
            defer { try? stdin.close() }
            process.standardInput = stdin
            try process.run()
            // 浏览器授权允许用户完成；超时只终止本次辅助进程，不清理其他客户端授权。
            // 企业微信官方 CLI 会忽略 SIGTERM/SIGINT，SIGTERM 后仍未退出时补 SIGKILL。
            let deadline = DispatchWorkItem {
                guard process.isRunning else { return }
                let pid = process.processIdentifier
                process.terminate()
                DispatchQueue.global().asyncAfter(deadline: .now() + 0.5) {
                    if process.isRunning { kill(pid, SIGKILL) }
                }
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: deadline)
            process.waitUntilExit(); deadline.cancel()
            let stdoutSize = (try? stdoutURL.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            guard stdoutSize < 16 * 1024 * 1024 else { throw MCPError.message("账号服务响应过大。") }
            let stderrSize = (try? stderrURL.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            let out = (try? Data(contentsOf: stdoutURL)) ?? Data()
            let err = stderrSize < 2 * 1024 * 1024 ? ((try? Data(contentsOf: stderrURL)) ?? Data()) : Data()
            return (process.terminationStatus, out, err)
        }.value
    }

    static func rawObject(_ data: Data) -> [String: Any]? {
        if let result = try? JSONSerialization.jsonObject(with: data) as? [String: Any] { return result }
        let text = String(decoding: data, as: UTF8.self)
        for index in text.indices where text[index] == "{" {
            if let result = try? JSONSerialization.jsonObject(with: Data(text[index...].utf8)) as? [String: Any] { return result }
        }
        return nil
    }

    static func parse(_ data: Data) throws -> [String: Any] {
        if let result = rawObject(data) { return try validated(result) }
        throw MCPError.message("账号服务没有返回有效结果。")
    }
    private static func validated(_ result: [String: Any]) throws -> [String: Any] {
        guard result["ok"] as? Bool != false, result["success"] as? Bool != false, result["error"] == nil,
              result["status"] as? String != "failed" else { throw MCPError.message("账号服务返回失败，请检查登录与权限。") }
        return result
    }
}

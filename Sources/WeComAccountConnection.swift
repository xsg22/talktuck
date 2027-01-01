import AppKit
import Darwin
import Foundation
import SwiftUI

/// 企业微信官方 CLI 管理自己的加密凭据，客户端只读取授权状态，不读取或存储 Bot Secret / token。
@MainActor
final class WeComAccountConnection: ObservableObject {
    @Published private(set) var connected = false
    @Published private(set) var busy = false
    @Published private(set) var status = "连接企业微信后，可保存到个人企业微信文档"
    @Published var error: String?
    /// 企业微信授权没有可展示的个人姓名；保留空值，由界面显示“我的文档”兜底。
    @Published private(set) var accountDisplay = ""
    @Published private(set) var qrCodeURL: URL?
    var onProgress: ((String) -> Void)?

    private let defaults: UserDefaults
    private let executable: URL?
    /// 官方 CLI 对文件路径有可访问范围限制：/private/tmp 始终允许，系统临时目录不保证允许。
    static let workingTempRoot = URL(fileURLWithPath: "/private/tmp", isDirectory: true)
    private let detachedKey = "personalWeCom.detached"
    private var loginProcess: Process?
    private var loginDirectory: URL?
    private var loginCancelled = false

    init(defaults: UserDefaults = .standard,
         executable: URL? = Bundle.main.url(forResource: "wecom-cli", withExtension: nil, subdirectory: "Integrations")) {
        self.defaults = defaults
        self.executable = executable
    }

    /// 只读检查；解除关联后不主动恢复，避免把用户在官方 CLI 的登录悄悄重新接入。
    func restore() async {
        guard !busy, !defaults.bool(forKey: detachedKey) else { return }
        await refreshAuthorization(showFailure: false)
    }

    /// 用户明确点击连接：已有官方 CLI 授权则直接复用，否则展示企业微信扫码授权。
    func connect() async {
        guard !busy else { return }
        guard let executable else { error = "安装包缺少企业微信连接组件，请安装完整版本。"; return }
        defaults.set(false, forKey: detachedKey)
        error = nil
        busy = true
        defer {
            if let process = loginProcess, process.isRunning { stopProcess(process) }
            cleanupLogin()
            busy = false
        }
        do {
            if try await queryAuthorized(executable: executable) {
                markConnected()
                return
            }
        } catch {
            self.error = (error as? MCPError)?.localizedDescription ?? "无法读取企业微信授权状态，请稍后再试。"
            status = "无法确认企业微信授权状态"
            return
        }
        await runQRLogin(executable: executable)
    }

    /// 手动配置兜底：企业微信扫码创建机器人失败时，使用工作台「智能机器人」里的 Bot ID 和 Secret。
    func connectManually(botID: String, secret: String) async {
        guard !busy else { return }
        guard let executable else { error = "安装包缺少企业微信连接组件，请安装完整版本。"; return }
        let bot = botID.trimmingCharacters(in: .whitespacesAndNewlines)
        let key = secret.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !bot.isEmpty, !key.isEmpty else {
            error = "请填写 Bot ID 和 Secret。"
            return
        }
        defaults.set(false, forKey: detachedKey)
        error = nil
        busy = true
        status = "正在验证企业微信机器人凭证…"
        defer { busy = false }
        do {
            let result = try await AccountCommandRunner.runText(executable: executable,
                arguments: ["auth", "init", "--bot-id", bot, "--secret", key], timeout: 45)
            if result.status == 0, (try? await queryAuthorized(executable: executable)) == true {
                markConnected()
                return
            }
            let output = result.stdout + "\n" + result.stderr
            error = WeComJSON.manualFailureMessage(output) ?? "企业微信机器人凭证验证失败，请重新确认 Bot ID 和 Secret，并确认机器人已开启 API 模式（长连接）。"
            status = "企业微信授权未完成"
        } catch {
            self.error = (error as? MCPError)?.localizedDescription ?? "无法验证企业微信机器人凭证，请稍后再试。"
            status = "企业微信授权未完成"
        }
    }

    /// 只读检查当前授权是否仍然有效；不发起新授权。
    func checkAuthorization() async {
        guard !busy else { return }
        busy = true
        error = nil
        defer { busy = false }
        await refreshAuthorization(showFailure: true)
    }

    func cancelLogin() {
        guard busy else { return }
        loginCancelled = true
        if let process = loginProcess, process.isRunning { stopProcess(process) }
        qrCodeURL = nil
        status = "已取消扫码授权，可重新连接"
        error = nil
    }

    /// 只解除 TalkTuck 与本机企业微信 CLI 授权的关联，不删除官方 CLI 的凭据。
    func disconnect() {
        guard !busy else { return }
        defaults.set(true, forKey: detachedKey)
        connected = false
        accountDisplay = ""
        status = "已解除本软件账号关联"
        qrCodeURL = nil
        error = nil
    }

    private func refreshAuthorization(showFailure: Bool) async {
        guard let executable else {
            connected = false
            status = "安装包缺少企业微信连接组件"
            if showFailure { error = "安装包缺少企业微信连接组件，请安装完整版本。" }
            return
        }
        do {
            if try await queryAuthorized(executable: executable) {
                markConnected()
            } else {
                connected = false
                status = defaults.bool(forKey: detachedKey) ? "已解除本软件账号关联" : "尚未连接企业微信，可点击连接开始扫码授权"
            }
        } catch {
            if !connected { status = "暂时无法读取企业微信授权状态，请稍后检查" }
            if showFailure {
                self.error = (error as? MCPError)?.localizedDescription ?? "无法读取企业微信授权状态，请稍后再试。"
            }
        }
    }

    private func queryAuthorized(executable: URL) async throws -> Bool {
        let result: (status: Int32, stdout: String, stderr: String)
        do {
            result = try await AccountCommandRunner.runText(executable: executable,
                arguments: ["auth", "show", "--status"], timeout: 15)
        } catch {
            throw MCPError.message("无法读取企业微信授权状态，请稍后再试。")
        }
        let value = result.stdout.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard result.status == 0, value == "authorized" || value == "unauthorized" else {
            throw MCPError.message("无法读取企业微信授权状态，请稍后再试。")
        }
        return value == "authorized"
    }

    private func markConnected() {
        connected = true
        accountDisplay = ""
        status = "已连接 · 可保存到个人企业微信文档"
        defaults.set(false, forKey: detachedKey)
    }

    private func cleanupLogin() {
        loginProcess = nil
        if let directory = loginDirectory { try? FileManager.default.removeItem(at: directory) }
        loginDirectory = nil
        qrCodeURL = nil
        loginCancelled = false
    }

    /// 官方 CLI 忽略 SIGTERM/SIGINT；退出或取消扫码时必须强制结束，避免授权进程残留。
    private func stopProcess(_ process: Process) {
        guard process.isRunning else { return }
        process.terminate()
        if process.isRunning { kill(process.processIdentifier, SIGKILL) }
    }

    private func loginOutput(stdoutURL: URL, stderrURL: URL) -> String {
        let stdout = (try? String(contentsOf: stdoutURL, encoding: .utf8)) ?? ""
        let stderr = (try? String(contentsOf: stderrURL, encoding: .utf8)) ?? ""
        return stdout + "\n" + stderr
    }

    /// 扫码授权：使用官方 `auth init` 生成 PNG 二维码，在 App 内展示并等待官方 CLI 完成授权。
    /// 官方 CLI 创建二维码遇到瞬时网络失败会直接退出，不自动重试；这里最多尝试 3 次。
    private func runQRLogin(executable: URL) async {
        let fm = FileManager.default
        let maxAttempts = 3
        let qrWaitSeconds: TimeInterval = 20
        var lastFailure = "未能生成企业微信授权二维码，请检查网络后重试。"
        loginCancelled = false
        qrCodeURL = nil
        for attempt in 1...maxAttempts {
            if loginCancelled { return }
            if let previous = loginProcess, previous.isRunning { stopProcess(previous) }
            cleanupLogin()
            if attempt > 1 {
                status = "网络连接未完成，正在重试获取授权二维码…"
                try? await Task.sleep(nanoseconds: UInt64(attempt - 1) * 1_500_000_000)
                if loginCancelled { return }
            } else {
                status = "正在获取企业微信授权二维码…"
            }
            let directory = WeComAccountConnection.workingTempRoot.appendingPathComponent("TalkTuck-wecom-login-" + UUID().uuidString, isDirectory: true)
            let qrURL = directory.appendingPathComponent("qrcode.png")
            let stdoutURL = directory.appendingPathComponent("stdout.txt")
            let stderrURL = directory.appendingPathComponent("stderr.txt")
            do {
                try fm.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
                fm.createFile(atPath: stdoutURL.path, contents: nil, attributes: [.posixPermissions: 0o600])
                fm.createFile(atPath: stderrURL.path, contents: nil, attributes: [.posixPermissions: 0o600])
                let stdout = try FileHandle(forWritingTo: stdoutURL)
                let stderr = try FileHandle(forWritingTo: stderrURL)
                let process = Process()
                process.executableURL = executable
                process.arguments = ["auth", "init", "--noninteractive", "--no-browser", "--output-qrcode", qrURL.path]
                process.standardInput = FileHandle.nullDevice
                process.standardOutput = stdout
                process.standardError = stderr
                let completion = WeComProcessCompletion()
                process.terminationHandler = { _ in completion.markDone() }
                try process.run()
                try? stdout.close()
                try? stderr.close()
                loginProcess = process
                loginDirectory = directory

                let qrDeadline = Date().addingTimeInterval(qrWaitSeconds)
                while !loginCancelled && Date() < qrDeadline {
                    if let data = try? Data(contentsOf: qrURL), !data.isEmpty,
                       let image = NSImage(data: data), image.isValid, image.size.width > 0, image.size.height > 0 {
                        qrCodeURL = qrURL
                        status = "请用企业微信扫描二维码并确认授权"
                        break
                    }
                    if completion.isDone { break }
                    try? await Task.sleep(nanoseconds: 120_000_000)
                }
                if loginCancelled { return }
                if qrCodeURL == nil {
                    let finishedEarly = completion.isDone
                    if process.isRunning { stopProcess(process) }
                    await completion.wait()
                    let output = loginOutput(stdoutURL: stdoutURL, stderrURL: stderrURL)
                    if finishedEarly {
                        lastFailure = WeComJSON.loginFailureMessage(output) ?? "未能生成企业微信授权二维码，请检查网络后重试。"
                        if !WeComJSON.isNetworkLoginFailure(output) {
                            error = lastFailure
                            status = "企业微信授权未完成"
                            return
                        }
                    } else {
                        lastFailure = "获取企业微信授权二维码超时，请检查网络后重试。"
                    }
                    continue
                }

                await completion.wait()
                if loginCancelled { return }
                if process.terminationStatus == 0 {
                    if (try? await queryAuthorized(executable: executable)) == true {
                        markConnected()
                    } else {
                        status = "等待确认企业微信授权"
                        error = "授权完成后尚未确认连接，请点击“检查授权状态”。"
                    }
                } else {
                    let output = loginOutput(stdoutURL: stdoutURL, stderrURL: stderrURL)
                    error = WeComJSON.loginFailureMessage(output) ?? "企业微信授权未完成，请重新扫码。"
                    status = "企业微信授权未完成"
                }
                return
            } catch {
                if !loginCancelled {
                    lastFailure = "无法启动企业微信授权，请稍后重试。"
                }
                break
            }
        }
        if !loginCancelled {
            error = lastFailure
            status = "企业微信授权未完成"
        }
    }

    /// 把定稿文字导入为个人企业微信智能文档，并回读页面确认正文可读取。
    func sync(title: String, text: String) async throws -> MCPSyncReceipt {
        guard !busy, connected, let executable else { throw MCPError.message("请先连接企业微信账号。") }
        busy = true
        error = nil
        defer { busy = false }
        let fm = FileManager.default
        // 官方 CLI 会拒绝把二维码和导入文件写到系统临时目录（/var/folders）；/private/tmp 始终在其允许范围内。
        let workDirectory = WeComAccountConnection.workingTempRoot.appendingPathComponent("TalkTuck-wecom-sync-" + UUID().uuidString, isDirectory: true)
        status = "正在保存到个人企业微信文档"
        onProgress?("正在保存到个人企业微信文档…")
        do {
            try fm.createDirectory(at: workDirectory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            defer { try? fm.removeItem(at: workDirectory) }
            let contentURL = workDirectory.appendingPathComponent("talktuck.md")
            try Data(text.utf8).write(to: contentURL, options: .atomic)

            let created = try await runService(executable: executable,
                arguments: ["smartpage", "import", "--name", WeComExport.safeTitle(title), "--file-path", contentURL.path],
                timeout: 120)
            guard let document = WeComJSON.createdSmartPage(created) else {
                throw MCPError.message("企业微信未确认文档已创建，结果尚未确认，请勿重复同步。")
            }

            var warning: String?
            if document.url == nil {
                warning = "文档已创建，但企业微信未返回文档链接；请到企业微信文档中查看，勿重复同步。"
            }
            onProgress?("企业微信文档已创建，正在确认内容…")

            do {
                let listing = try await runService(executable: executable,
                    arguments: ["smartpage", "pages", "get", "--docid", document.id], timeout: 45)
                guard let pageID = WeComJSON.firstPageID(listing) else {
                    throw MCPError.message("未能读取企业微信文档页面。")
                }
                let content = try await runService(executable: executable,
                    arguments: ["smartpage", "pages", "get", "--docid", document.id, "--page-id", pageID,
                                "--content-type", "markdown", "--output-dir", workDirectory.path],
                    directory: workDirectory, timeout: 45)
                let visible = WeComJSON.pageText(content, directory: workDirectory)
                let expected = WeComExport.verificationFragment(from: text)
                guard expected.isEmpty || WeComExport.normalized(visible).contains(expected) else {
                    throw MCPError.message("回读内容与本次同步正文尚未确认一致。")
                }
                if warning == nil { status = "已保存到企业微信，并确认文档可读取" }
                onProgress?(warning == nil ? "已保存到企业微信，并确认文档可读取" : "文档已创建，待核对内容")
                return MCPSyncReceipt(tool: "wecom-cli smartpage import/pages get",
                    result: warning == nil ? "个人企业微信文档已创建并回读验证。" : "个人企业微信文档已创建，回读暂未确认。",
                    remoteURL: document.url, warning: warning)
            } catch {
                let readWarning = connected
                    ? "文档已创建，但暂未完成回读验证；请打开文档确认，勿重复同步。"
                    : "文档已创建，但企业微信授权已失效，暂未完成回读验证；请重新连接后再检查文档，勿重复同步。"
                warning = warning.map { $0 + " " + readWarning } ?? readWarning
                status = "文档已创建，回读暂未完成"
                onProgress?("文档已创建，待核对内容")
                return MCPSyncReceipt(tool: "wecom-cli smartpage import",
                    result: "个人企业微信文档已创建，回读暂未确认。", remoteURL: document.url, warning: warning)
            }
        } catch let failure as MCPError {
            status = connected ? "同步未完成" : "企业微信授权已失效，请重新连接"
            throw failure
        } catch {
            status = "同步未完成"
            throw MCPError.message("企业微信文档服务未完成本次操作，请稍后重试；不会自动重复创建。")
        }
    }

    private func runService(executable: URL, arguments: [String], directory: URL? = nil, timeout: TimeInterval) async throws -> [String: Any] {
        let result: (status: Int32, stdout: String, stderr: String)
        do {
            result = try await AccountCommandRunner.runText(executable: executable, arguments: arguments, directory: directory, timeout: timeout)
        } catch {
            throw MCPError.message("企业微信服务暂时无法启动，请稍后重试。")
        }
        let parsed = AccountCommandRunner.rawObject(Data(result.stdout.utf8))
        let info = WeComJSON.serviceError(result.stdout)
        if result.status != 0 || parsed?["error"] != nil {
            if WeComJSON.isAuthFailure(info) {
                connected = false
                status = "企业微信授权已失效，请重新连接"
                throw MCPError.message("企业微信授权已失效，请重新连接后再导出。")
            }
            if WeComJSON.isNetworkFailure(info) {
                throw MCPError.message("无法连接企业微信服务，请检查网络或代理后重试。")
            }
            throw MCPError.message("企业微信文档服务未完成本次操作，请稍后重试；不会自动重复创建。")
        }
        guard let json = parsed else { throw MCPError.message("企业微信返回了无法识别的结果。") }
        if let code = json["errcode"] as? NSNumber, code.intValue != 0 {
            throw MCPError.message("企业微信文档服务未完成本次操作，请稍后重试；不会自动重复创建。")
        }
        return json
    }
}

enum WeComExport {
    /// 企业微信智能文档标题同时作为导入文件名，先移除路径与特殊字符，避免文件名导致创建失败。
    static func safeTitle(_ raw: String) -> String {
        var value = raw.components(separatedBy: .newlines).joined(separator: " ")
        let invalid = CharacterSet(charactersIn: "/\\:*?\"<>|")
        value = value.components(separatedBy: invalid).joined(separator: "-")
        value = value.trimmingCharacters(in: .whitespacesAndNewlines)
        value = value.replacingOccurrences(of: #"^[-\s]+"#, with: "", options: .regularExpression)
        if value.count > 120 { value = String(value.prefix(120)) }
        value = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? "TalkTuck 录音" : value
    }

    static func normalized(_ value: String) -> String {
        let ignored = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "#*`>_~"))
        return String(value.unicodeScalars.filter { !ignored.contains($0) })
    }

    /// 取最后一段正文的纯文字片段做回读核对，容忍智能文档对 Markdown 格式的轻微规范化。
    static func verificationFragment(from markdown: String) -> String {
        for line in markdown.split(whereSeparator: \.isNewline).reversed() {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty else { continue }
            let stripped = trimmed.replacingOccurrences(of: #"^[#>*\-\s]+"#, with: "", options: .regularExpression)
            let fragment = String(normalized(stripped).prefix(20))
            if !fragment.isEmpty { return fragment }
        }
        return ""
    }
}

enum WeComJSON {
    static func officialDocumentURL(_ raw: String) -> URL? {
        guard let url = URL(string: raw), url.scheme == "https", url.user == nil, url.password == nil,
              let host = url.host, host == "doc.weixin.qq.com" || host == "page.weixin.qq.com" else { return nil }
        return url
    }

    static func createdSmartPage(_ json: [String: Any]) -> (id: String, url: URL?)? {
        guard let id = firstString(in: json, keys: ["docid", "doc_id"]), !id.isEmpty else { return nil }
        let rawURL = firstString(in: json, keys: ["url"])
        return (id, rawURL.flatMap(officialDocumentURL))
    }

    static func firstPageID(_ json: [String: Any]) -> String? {
        if let pages = json["pages"] as? [[String: Any]] {
            for page in pages {
                if let id = page["page_id"] as? String, !id.isEmpty { return id }
            }
        }
        if let data = json["data"] as? [String: Any] { return firstPageID(data) }
        return nil
    }

    /// 读取回包的页面正文：短内容在 JSON 里，长内容由 CLI 转存到 `file_path`。
    static func pageText(_ json: [String: Any], directory: URL) -> String {
        var parts: [String] = []
        collectStrings(in: json, keys: ["content_file_inner", "markdown_content", "text"], into: &parts)
        var paths: [String] = []
        collectStrings(in: json, keys: ["file_path"], into: &paths)
        for path in paths {
            let url = path.hasPrefix("/") ? URL(fileURLWithPath: path) : directory.appendingPathComponent(path)
            if let text = try? String(contentsOf: url, encoding: .utf8), !text.isEmpty { parts.append(text) }
        }
        return parts.joined(separator: "\n")
    }

    struct ServiceErrorInfo: Equatable {
        let type: String
        let code: Int
        let message: String
    }

    static func serviceError(_ stdout: String) -> ServiceErrorInfo {
        guard let json = AccountCommandRunner.rawObject(Data(stdout.utf8)),
              let error = json["error"] as? [String: Any] else { return ServiceErrorInfo(type: "", code: 0, message: "") }
        return ServiceErrorInfo(type: error["type"] as? String ?? "",
            code: (error["code"] as? NSNumber)?.intValue ?? 0,
            message: error["message"] as? String ?? "")
    }

    /// 官方 CLI 会把鉴权失败包在 `UnknownError (893999); message: "AuthError: … [code=893201]"` 里，
    /// 不能只按顶层 type 判断。
    static func isAuthFailure(_ info: ServiceErrorInfo) -> Bool {
        info.type == "AuthError" || info.code == 893201 || info.code == 853004
            || info.message.contains("AuthError") || info.message.contains("code=893201")
            || info.message.contains("code=853004") || info.message.contains("需要授权")
            || info.message.contains("auth init")
    }

    static func isNetworkFailure(_ info: ServiceErrorInfo) -> Bool {
        if info.type == "NetworkError" || info.message.contains("NetworkError") { return true }
        if info.type != "UnknownError", info.code >= 893100 && info.code <= 893199 { return true }
        return info.message.contains("error sending request") || info.message.contains("operation timed out")
    }

    private static func loginError(_ output: String) -> ServiceErrorInfo? {
        guard let json = AccountCommandRunner.rawObject(Data(output.utf8)),
              let error = json["error"] as? [String: Any] else { return nil }
        return ServiceErrorInfo(type: error["type"] as? String ?? "",
            code: (error["code"] as? NSNumber)?.intValue ?? 0,
            message: error["message"] as? String ?? "")
    }

    /// 仅网络类失败（获取二维码阶段）值得自动重试；配置或授权错误重试没有意义。
    static func isNetworkLoginFailure(_ output: String) -> Bool {
        guard let info = loginError(output) else { return false }
        if info.type == "QrTimeout" || info.code == 893202 || info.message.contains("QrTimeout") { return false }
        return isNetworkFailure(info)
    }

    static func loginFailureMessage(_ stdout: String) -> String? {
        guard let info = loginError(stdout) else { return nil }
        if info.type == "QrTimeout" || info.code == 893202 || info.message.contains("QrTimeout") { return "二维码已过期，请重新连接。" }
        if isNetworkFailure(info) { return "无法连接企业微信服务，请检查网络或代理后重试。" }
        return "企业微信授权未完成，请重新连接。"
    }

    /// 手动配置时官方 CLI 会直接输出顶层 `errcode` / `errmsg`，如 `853000 invalid bot_id or secret`。
    static func manualFailureMessage(_ output: String) -> String? {
        guard let json = AccountCommandRunner.rawObject(Data(output.utf8)) else { return nil }
        if let errcode = (json["errcode"] as? NSNumber)?.intValue, errcode != 0 {
            if errcode == 853000 { return "Bot ID 或 Secret 不正确，请重新复制后重试。" }
            if errcode == 853001 { return "当前企业微信账号暂不支持此机器人，请确认企业已开通智能机器人权限。" }
            return "企业微信机器人凭证验证失败，请重新确认 Bot ID 和 Secret，并确认机器人已开启 API 模式（长连接）。"
        }
        return loginFailureMessage(output)
    }

    private static func firstString(in value: Any, keys: [String]) -> String? {
        if let dictionary = value as? [String: Any] {
            for key in keys {
                if let string = dictionary[key] as? String, !string.isEmpty { return string }
            }
        }
        if let dictionary = value as? [String: Any], let data = dictionary["data"] as? [String: Any] {
            return firstString(in: data, keys: keys)
        }
        return nil
    }

    private static func collectStrings(in value: Any, keys: [String], into output: inout [String]) {
        if let dictionary = value as? [String: Any] {
            for key in keys {
                if let string = dictionary[key] as? String, !string.isEmpty { output.append(string) }
            }
            for child in dictionary.values { collectStrings(in: child, keys: keys, into: &output) }
        } else if let array = value as? [Any] {
            for child in array { collectStrings(in: child, keys: keys, into: &output) }
        }
    }
}

private final class WeComProcessCompletion: @unchecked Sendable {
    private let lock = NSLock()
    private var completed = false
    private var continuation: CheckedContinuation<Void, Never>?

    var isDone: Bool {
        lock.lock()
        defer { lock.unlock() }
        return completed
    }

    func markDone() {
        lock.lock()
        completed = true
        let waiter = continuation
        continuation = nil
        lock.unlock()
        waiter?.resume()
    }

    func wait() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            lock.lock()
            if completed {
                lock.unlock()
                continuation.resume()
            } else {
                self.continuation = continuation
                lock.unlock()
            }
        }
    }
}

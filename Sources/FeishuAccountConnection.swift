import AppKit
import Foundation
import SwiftUI

/// 官方 CLI 管理自己的钥匙串凭据，客户端不读取或存储 App Secret / 用户 token。
@MainActor
final class FeishuAccountConnection: ObservableObject {
    @Published private(set) var connected = false
    @Published private(set) var busy = false
    @Published private(set) var status = "连接飞书账号后，可保存到个人飞书文档"
    @Published private(set) var accountDisplay = ""
    @Published var error: String?
    /// 妙记导出需要额外授权：先上传原音到云空间，再提交生成妙记。
    @Published private(set) var minutesReady = false
    @Published private(set) var minutesPending = false
    @Published private(set) var minutesPendingExpired = false
    @Published private(set) var minutesSetupURL: URL?
    /// 直达飞书应用「版本管理与发布」页；仅申请权限而不发布版本不会生效。
    @Published private(set) var minutesPublishURL: URL?
    /// 分步检查：应用级权限是否已开通（nil 表示尚未检查/暂时无法读取），以及缺失项。
    @Published private(set) var minutesAppScopesReady: Bool?
    @Published private(set) var minutesAppMissingScopes: [String] = []
    @Published private(set) var minutesAppCheckFailed = false
    private var appId: String?
    private var brand: String?
    private let executable: URL?
    private let profile = "talktuck-meetings"
    private var identity: String?
    private let pendingAccount: String
    private let readPendingCredential: () throws -> MCPCredential?
    private let pendingMinutesAccount: String
    private let readPendingMinutesCredential: () throws -> MCPCredential?
    private let openURL: (URL) -> Bool
    @Published private(set) var hasPendingAuthorization = false
    @Published private(set) var pendingAuthorizationExpired = false
    static let minutesScopeArgument = FeishuJSON.minutesScopes.joined(separator: " ")

    init(executable: URL? = Bundle.main.url(forResource: "lark-cli", withExtension: nil, subdirectory: "Integrations"),
         pendingAccount: String = "feishu-device-authorization.talktuck-meetings",
         pendingCredentialReader: (() throws -> MCPCredential?)? = nil,
         pendingMinutesAccount: String? = nil,
         pendingMinutesCredentialReader: (() throws -> MCPCredential?)? = nil,
         openURL: ((URL) -> Bool)? = nil) {
        self.executable = executable
        self.pendingAccount = pendingAccount
        self.readPendingCredential = pendingCredentialReader ?? { try MCPKeychain.read(account: pendingAccount) }
        let minutesAccount = pendingMinutesAccount ?? (pendingAccount + "-minutes")
        self.pendingMinutesAccount = minutesAccount
        self.readPendingMinutesCredential = pendingMinutesCredentialReader ?? { try MCPKeychain.read(account: minutesAccount) }
        self.openURL = openURL ?? { NSWorkspace.shared.open($0) }
        hasPendingAuthorization = false // 打开授权页后再读取，不在App初始化时阻塞钥匙串。
    }

    func restore() async {
        guard !busy else { return }
        await checkAuthorization()
    }

    /// 只读状态，不发起授权、不打开浏览器，也不把查询错误当作“未配置”。
    func checkAuthorization() async {
        guard !busy else { return }
        busy = true; error = nil
        defer { busy = false }
        do {
            _ = try await queryStatus()
            if connected {
                clearPending()
                if let executable {
                    await refreshMinutesPermission(executable: executable)
                    if !minutesReady { await refreshMinutesAppScopes(executable: executable) }
                }
            } else {
                minutesReady = false; minutesSetupURL = nil; minutesPublishURL = nil
                minutesAppScopesReady = nil; minutesAppMissingScopes = []; minutesAppCheckFailed = false
                let pending = try readPendingCredential()
                applyPendingState(pending)
                loadPendingMinutesState()
                status = pendingAuthorizationExpired ? "上次申请已过期，请先检查已有授权，需要时重新申请" : hasPendingAuthorization ? "已有授权申请，请完成浏览器授权后继续检查" : "尚未完成个人授权，可连接飞书账号"
            }
        } catch AccountCommandFailure.notConfigured {
            connected = false; minutesReady = false
            minutesSetupURL = nil; minutesPublishURL = nil; minutesAppScopesReady = nil; minutesAppMissingScopes = []; minutesAppCheckFailed = false
            do { applyPendingState(try readPendingCredential()) } catch { /* Preserve the last known pending state if Keychain is unavailable. */ }
            loadPendingMinutesState()
            status = hasPendingAuthorization ? "已有授权申请，但本机应用配置不可用；请先检查，勿重复申请" : "尚未连接飞书，可点击连接开始官方引导"
        } catch {
            status = "授权状态查询暂未完成；没有发起新申请，请稍后再检查"
        }
    }

    private func queryStatus() async throws -> Bool {
        guard let executable else { throw MCPError.message("安装包缺少飞书连接组件。") }
        let result = try await AccountCommandRunner.run(executable: executable,
            arguments: ["--profile", profile, "auth", "status", "--json"], timeout: 30)
        applyStatus(result)
        return (FeishuJSON.body(result)["appId"] as? String)?.isEmpty == false
    }

    /// 优先采用已有授权，然后继续同一次device flow；只有明确未配置才初始化应用。
    func connect() async {
        guard !busy else { return }
        guard let executable else { error = "安装包缺少飞书连接组件，请安装完整版本。"; return }
        busy = true; error = nil
        defer { busy = false }
        do {
            let hasApp: Bool
            do { hasApp = try await queryStatus() }
            catch AccountCommandFailure.notConfigured { hasApp = false }
            // 网络/CLI错误直接退出，不能推断为无应用并创建新申请。
            if connected {
                clearPending()
                await refreshMinutesPermission(executable: executable)
                if !minutesReady { await refreshMinutesAppScopes(executable: executable) }
                return
            }
            let pending = try readPendingCredential()
            applyPendingState(pending)
            if let pending {
                guard !pendingAuthorizationExpired else {
                    status = "上次申请已过期；需要重新授权时请明确点击重新申请"
                    error = "上次授权申请已过期。先检查已有授权；若仍未授权，再选择重新申请。"
                    return
                }
                guard hasApp else {
                    status = "已有授权申请，但本机应用配置不可用"
                    error = "请先检查应用配置和已有授权；需要重新开始时，再明确选择重新申请。"
                    return
                }
                status = "正在继续获取上一次授权结果，不会创建新申请…"
                try await poll(code: pending.accessToken, executable: executable)
                return
            }
            if !hasApp {
                status = "第 1 步：请在浏览器完成飞书应用授权；组织可能要求管理员批准"
                try await FeishuBrowserSetup.run(executable: executable,
                    arguments: ["config", "init", "--new", "--brand", "feishu", "--lang", "zh", "--name", profile])
                _ = try await queryStatus()
                if connected {
                    clearPending()
                    await refreshMinutesPermission(executable: executable)
                    if !minutesReady { await refreshMinutesAppScopes(executable: executable) }
                    return
                }
            }
            status = "第 2 步：请在浏览器授权个人云文档访问"
            let started = try await AccountCommandRunner.run(executable: executable,
                arguments: ["--profile", profile, "auth", "login", "--domain", "docs", "--no-wait", "--json"])
            let authorization = try FeishuJSON.authorization(started)
            let expires = FeishuJSON.body(started)["expires_in"] as? Double ?? 600
            try MCPKeychain.save(MCPCredential(accessToken: authorization.code,
                expiresAt: Date().addingTimeInterval(expires)), account: pendingAccount)
            hasPendingAuthorization = true
            pendingAuthorizationExpired = false
            guard openURL(authorization.url) else { throw MCPError.message("无法打开浏览器。申请已保存，可继续检查。") }
            try await poll(code: authorization.code, executable: executable)
        } catch {
            // 命令超时之后仍可能已落盘，先检查状态，不要求用户重复授权。
            if (try? await queryStatus()) != nil, connected {
                clearPending()
                await refreshMinutesPermission(executable: executable)
                if !minutesReady { await refreshMinutesAppScopes(executable: executable) }
                return
            }
            self.error = "授权结果暂未确认。请先点“检查授权状态”；已有申请会保留，不会自动创建新申请。"
            status = "等待确认已有授权，录音仍保存在本机"
        }
    }

    private func poll(code: String, executable: URL) async throws {
        _ = try await AccountCommandRunner.run(executable: executable,
            arguments: ["--profile", profile, "auth", "login", "--device-code", code, "--json"], timeout: 660)
        _ = try await queryStatus()
        guard connected else { throw MCPError.message("授权结果暂未确认。") }
        clearPending()
        await refreshMinutesPermission(executable: executable)
        if !minutesReady { await refreshMinutesAppScopes(executable: executable) }
    }

    /// 只有用户明确要求重新申请才删除待处理code；有效身份仍优先复用。
    func requestNewAuthorization() async {
        guard !busy else { return }
        await checkAuthorization()
        if connected { return }
        clearPending()
        await connect()
    }
    private func clearPending() {
        do { try MCPKeychain.delete(account: pendingAccount); hasPendingAuthorization = false; pendingAuthorizationExpired = false }
        catch { /* 旧code仍留在钥匙串，已有有效身份优先使用，不会重复申请。 */ }
    }

    private func applyPendingState(_ credential: MCPCredential?) {
        hasPendingAuthorization = credential != nil
        pendingAuthorizationExpired = credential.map { $0.expiresAt.map { $0 <= Date() } ?? true } ?? false
    }

    private func applyPendingMinutesState(_ credential: MCPCredential?) {
        minutesPending = credential != nil
        minutesPendingExpired = credential.map { $0.expiresAt.map { $0 <= Date() } ?? true } ?? false
    }

    private func loadPendingMinutesState() {
        do { applyPendingMinutesState(try readPendingMinutesCredential()) } catch { }
    }

    private func clearPendingMinutes() {
        do { try MCPKeychain.delete(account: pendingMinutesAccount); minutesPending = false; minutesPendingExpired = false }
        catch { }
    }

    /// 只读检查当前登录是否已包含妙记导出所需 scope，不在后台发起授权。
    private func refreshMinutesPermission(executable: URL) async {
        guard connected else { minutesReady = false; loadPendingMinutesState(); return }
        do {
            let result = try await AccountCommandRunner.runAllowingFailure(executable: executable,
                arguments: ["--profile", profile, "auth", "check", "--scope", Self.minutesScopeArgument, "--json"], timeout: 30)
            let check = result.json.flatMap(FeishuJSON.scopeCheck)
            minutesReady = result.status == 0 && (check?.missing.isEmpty ?? true)
        } catch {
            minutesReady = false
        }
        if minutesReady {
            minutesAppScopesReady = true
            minutesAppMissingScopes = []
            minutesAppCheckFailed = false
            minutesSetupURL = nil
            minutesPublishURL = nil
        }
        loadPendingMinutesState()
    }

    /// 只读检查飞书应用是否已开通并发布妙记权限（`auth scopes`），不发起授权。
    @discardableResult
    private func refreshMinutesAppScopes(executable: URL) async -> Bool? {
        do {
            let result = try await AccountCommandRunner.run(executable: executable,
                arguments: ["--profile", profile, "auth", "scopes", "--json"], timeout: 30)
            guard let info = FeishuJSON.appScopes(result) else {
                minutesAppCheckFailed = true
                return nil
            }
            if let id = info.appId, !id.isEmpty { appId = id }
            if let value = info.brand, !value.isEmpty { brand = value }
            let missing = FeishuJSON.minutesScopes.filter { !info.scopes.contains($0) }
            minutesAppScopesReady = missing.isEmpty
            minutesAppMissingScopes = missing
            minutesAppCheckFailed = false
            if missing.isEmpty {
                minutesSetupURL = nil
                minutesPublishURL = nil
            } else {
                minutesSetupURL = appId.flatMap { FeishuJSON.minutesConsoleURL(appId: $0, brand: brand, scopes: missing) }
                minutesPublishURL = appId.flatMap { FeishuJSON.minutesPublishURL(appId: $0, brand: brand) }
            }
            return minutesAppScopesReady
        } catch {
            minutesAppCheckFailed = true
            return nil
        }
    }

    /// 检查妙记导出的每一步：登录、应用权限与用户授权均为只读检查，不发起新申请。
    func checkMinutesSetup() async {
        guard !busy else { return }
        guard let executable else { error = "安装包缺少飞书连接组件，请安装完整版本。"; return }
        busy = true; error = nil
        defer { busy = false }
        do {
            _ = try await queryStatus()
        } catch AccountCommandFailure.notConfigured {
            connected = false; minutesReady = false
            minutesSetupURL = nil; minutesPublishURL = nil; minutesAppScopesReady = nil; minutesAppMissingScopes = []; minutesAppCheckFailed = false
            loadPendingMinutesState()
            status = "尚未连接飞书，可点击连接开始官方引导"
            return
        } catch {
            status = "授权状态查询暂未完成；没有发起新申请，请稍后再检查"
            return
        }
        guard connected else { status = "尚未完成个人授权，可连接飞书账号"; return }
        _ = await refreshMinutesAppScopes(executable: executable)
        await refreshMinutesPermission(executable: executable)
    }

    func checkMinutesPermission() async {
        guard !busy else { return }
        await checkMinutesSetup()
    }

    /// 增量授权妙记导出所需的最小 scope；复用同一个 CLI 应用与登录身份，不读取或保存 token。
    func authorizeMinutes() async {
        guard !busy else { return }
        guard let executable else { error = "安装包缺少飞书连接组件，请安装完整版本。"; return }
        busy = true; error = nil; minutesSetupURL = nil; minutesPublishURL = nil
        defer { busy = false }
        do {
            guard connected else { throw MCPError.message("请先完成第 1 步，连接飞书账号，再授权妙记导出。") }
            let appReady = await refreshMinutesAppScopes(executable: executable)
            if appReady == false {
                let list = minutesAppMissingScopes.isEmpty ? FeishuJSON.minutesScopes : minutesAppMissingScopes
                throw MCPError.message("飞书应用尚未开通妙记导出所需的用户身份权限（\(list.joined(separator: "、"))）。请在飞书开放平台「权限管理 → 用户身份权限」中开通并发布新版本，再回来重新授权。")
            }
            guard appReady == true else {
                throw MCPError.message("暂时无法确认飞书应用是否已开通妙记权限，请稍后重新检查。")
            }
            await refreshMinutesPermission(executable: executable)
            if minutesReady { clearPendingMinutes(); return }
            if let pending = try readPendingMinutesCredential() {
                if pending.expiresAt.map({ $0 <= Date() }) ?? true {
                    clearPendingMinutes()
                } else {
                    applyPendingMinutesState(pending)
                    status = "正在继续上次妙记授权…"
                    try await pollMinutes(code: pending.accessToken, executable: executable)
                    return
                }
            }
            status = "正在请求妙记导出权限…"
            let started: [String: Any]
            do {
                started = try await AccountCommandRunner.run(executable: executable,
                    arguments: ["--profile", profile, "auth", "login", "--scope", Self.minutesScopeArgument, "--no-wait", "--json"])
            } catch let failure as AccountCommandFailure {
                throw failure
            } catch {
                throw MCPError.message("妙记授权申请未发起。请检查网络与飞书应用配置后重试。")
            }
            let authorization = try FeishuJSON.authorization(started)
            let expires = FeishuJSON.body(started)["expires_in"] as? Double ?? 600
            let credential = MCPCredential(accessToken: authorization.code, expiresAt: Date().addingTimeInterval(expires))
            try MCPKeychain.save(credential, account: pendingMinutesAccount)
            applyPendingMinutesState(credential)
            guard openURL(authorization.url) else { throw MCPError.message("无法打开浏览器。申请已保存，可继续妙记授权。") }
            try await pollMinutes(code: authorization.code, executable: executable)
        } catch AccountCommandFailure.missingScope(let scopes, let consoleURL) {
            let list = scopes.isEmpty ? FeishuJSON.minutesScopes : scopes
            minutesAppScopesReady = false
            minutesAppMissingScopes = list
            minutesSetupURL = appId.flatMap { FeishuJSON.minutesConsoleURL(appId: $0, brand: brand, scopes: list) } ?? consoleURL
            minutesPublishURL = appId.flatMap { FeishuJSON.minutesPublishURL(appId: $0, brand: brand) }
            clearPendingMinutes()
            error = "飞书应用尚未开通妙记导出所需的用户身份权限（\(list.joined(separator: "、"))）。请在飞书开放平台「权限管理 → 用户身份权限」中开通并发布新版本，再回来重新授权。"
            status = "需要先在飞书开放平台开通妙记导出权限"
        } catch AccountCommandFailure.notConfigured {
            error = "本机飞书应用配置不可用。请先连接飞书账号并完成应用初始化。"
            loadPendingMinutesState()
        } catch let failure as MCPError {
            error = failure.localizedDescription
            loadPendingMinutesState()
            if minutesPending && !minutesPendingExpired { status = "等待确认妙记导出授权" }
        } catch {
            self.error = "妙记授权未完成，请稍后重试。"
            loadPendingMinutesState()
        }
    }

    private func pollMinutes(code: String, executable: URL) async throws {
        do {
            _ = try await AccountCommandRunner.run(executable: executable,
                arguments: ["--profile", profile, "auth", "login", "--device-code", code, "--json"], timeout: 660)
        } catch let failure as AccountCommandFailure {
            throw failure
        } catch {
            throw MCPError.message("妙记授权结果暂未确认。已有申请会保留，可稍后继续妙记授权。")
        }
        clearPendingMinutes()
        let statusResult: [String: Any]
        do {
            statusResult = try await AccountCommandRunner.run(executable: executable,
                arguments: ["--profile", profile, "auth", "status", "--json"], timeout: 30)
        } catch {
            throw MCPError.message("妙记授权已完成，但暂时无法确认登录状态，请点击“检查妙记权限”。")
        }
        applyStatus(statusResult)
        guard connected else { throw MCPError.message("妙记授权结果暂未确认，请稍后检查。") }
        await refreshMinutesPermission(executable: executable)
        guard minutesReady else {
            throw MCPError.message("授权已完成，但未包含妙记导出所需权限。请重新授权并确认勾选云空间上传和妙记创建权限。")
        }
        minutesAppScopesReady = true
        minutesAppMissingScopes = []
        minutesAppCheckFailed = false
        minutesSetupURL = nil
        minutesPublishURL = nil
        status = "已连接 \(accountDisplay)"
    }

    private func verifiedIdentity(executable: URL) async throws {
        let before: [String: Any]
        do {
            before = try await AccountCommandRunner.run(executable: executable,
                arguments: ["--profile", profile, "auth", "status", "--json"], timeout: 30)
        } catch {
            throw MCPError.message("无法确认飞书登录状态，请重新连接飞书后再试。")
        }
        guard FeishuJSON.identity(before) == identity else {
            connected = false; minutesReady = false
            throw MCPError.message("飞书账号发生变化，请重新连接确认后再导出。")
        }
    }

    func sync(title: String, text: String) async throws -> MCPSyncReceipt {
        guard !busy, connected, let executable, let identity else { throw MCPError.message("请先连接飞书个人账号。") }
        busy = true; error = nil
        defer { busy = false }
        let before = try await AccountCommandRunner.run(executable: executable,
            arguments: ["--profile", profile, "auth", "status", "--json"])
        guard FeishuJSON.identity(before) == identity else {
            connected = false
            throw MCPError.message("飞书账号发生变化，请重新连接确认后再同步。")
        }
        status = "正在保存到个人飞书文档"
        let created = try await AccountCommandRunner.run(executable: executable,
            arguments: ["--profile", profile, "docs", "+create", "--as", "user", "--doc-format", "markdown",
                        "--title", title, "--parent-position", "my_library", "--content", "-", "--format", "json"],
            input: Data(text.utf8))
        let document = try FeishuJSON.createdDocument(created)
        do {
            let fetched = try await AccountCommandRunner.run(executable: executable,
                arguments: ["--profile", profile, "docs", "+fetch", "--as", "user", "--doc", document.id,
                            "--doc-format", "markdown", "--format", "json"])
            guard let content = FeishuJSON.fetchedContent(fetched),
                  !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw MCPError.message("未返回文档内容")
            }
            let expected = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard expected.isEmpty || content.contains(expected) else {
                throw MCPError.message("回读内容与本次同步正文尚未确认一致")
            }
            status = "已保存到飞书，并确认文档可读取"
            return MCPSyncReceipt(tool: "lark-cli docs +create/+fetch", result: "个人文档已创建并回读验证。", remoteURL: document.url)
        } catch {
            status = "文档已创建，回读暂未完成"
            // 返回真实创建结果，避免用户重试造成重复文档，明确不假称完整验收。
            return MCPSyncReceipt(tool: "lark-cli docs +create", result: "文档已创建，但暂未完成回读验证，请打开文档确认，勿重复同步。", remoteURL: document.url)
        }
    }

    /// 把准备好的单文件音频上传到飞书云空间，返回 file_token。调用方负责清理本地临时音频。
    func uploadMinutesAudio(_ audioURL: URL, displayName: String) async throws -> String {
        guard !busy, connected, let executable else { throw MCPError.message("请先连接飞书个人账号。") }
        busy = true; error = nil
        defer { busy = false }
        try await verifiedIdentity(executable: executable)
        await refreshMinutesPermission(executable: executable)
        guard minutesReady else { throw MCPError.message("尚未授权妙记导出，请先在「连接器 → 导出」中完成授权。") }
        status = "正在上传原始录音到飞书云空间…"
        let name = Self.minutesUploadName(displayName, fallback: audioURL.deletingPathExtension().lastPathComponent, fileExtension: audioURL.pathExtension)
        let result: [String: Any]
        do {
            result = try await AccountCommandRunner.run(executable: executable,
                arguments: ["--profile", profile, "drive", "+upload", "--file", audioURL.lastPathComponent,
                            "--name", name, "--as", "user", "--format", "json"],
                directory: audioURL.deletingLastPathComponent(), timeout: 900)
        } catch {
            throw MCPError.message("上传到飞书云空间未完成。请检查网络与飞书授权后重试；不会自动重复上传。")
        }
        guard let token = FeishuJSON.uploadedFileToken(result) else {
            throw MCPError.message("飞书未返回上传文件标识，结果尚未确认，请勿重复上传。")
        }
        status = "原始录音已上传到飞书云空间"
        return token
    }

    /// 用已上传的 file_token 提交生成妙记。成功仅代表异步创建请求已提交，不宣称逐字稿已生成。
    func submitMinutes(fileToken: String) async throws -> MCPSyncReceipt {
        guard !busy, connected, let executable else { throw MCPError.message("请先连接飞书个人账号。") }
        busy = true; error = nil
        defer { busy = false }
        try await verifiedIdentity(executable: executable)
        status = "正在提交生成飞书妙记…"
        let result: [String: Any]
        do {
            result = try await AccountCommandRunner.run(executable: executable,
                arguments: ["--profile", profile, "minutes", "+upload", "--file-token", fileToken, "--as", "user", "--format", "json"],
                timeout: 180)
        } catch AccountCommandFailure.quotaExceeded {
            throw MCPError.message("飞书妙记转写额度已用尽，本次未创建妙记。请到飞书妙记查看额度。")
        } catch AccountCommandFailure.missingScope(let scopes, _) {
            minutesReady = false
            let list = scopes.isEmpty ? FeishuJSON.minutesScopes : scopes
            throw MCPError.message("飞书妙记缺少所需权限（\(list.joined(separator: "、"))）。请在飞书开放平台开通后重新授权。")
        } catch {
            throw MCPError.message("飞书妙记创建请求未完成。录音已上传；再次点击会继续提交，不会重复上传。")
        }
        guard let url = FeishuJSON.minuteURL(result) else {
            throw MCPError.message("飞书未返回妙记链接，结果尚未确认；请勿重复提交。")
        }
        status = "已提交到飞书妙记"
        return MCPSyncReceipt(tool: "lark-cli minutes +upload",
            result: "已上传录音并提交生成妙记。逐字稿和 AI 纪要由飞书在后台生成，请稍后打开妙记查看。",
            remoteURL: url)
    }

    private static func minutesUploadName(_ title: String, fallback: String, fileExtension: String) -> String {
        var cleaned = title.components(separatedBy: .newlines).joined(separator: " ")
        cleaned = cleaned.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.isEmpty { cleaned = fallback }
        cleaned = String(cleaned.prefix(80))
        let suffix = "." + (fileExtension.isEmpty ? "m4a" : fileExtension.lowercased())
        return cleaned.lowercased().hasSuffix(suffix) ? cleaned : cleaned + suffix
    }

    private func applyStatus(_ result: [String: Any]) {
        identity = FeishuJSON.identity(result)
        connected = identity != nil
        if !connected { minutesReady = false }
        let body = FeishuJSON.body(result)
        if let value = body["appId"] as? String, !value.isEmpty { appId = value }
        if let value = (body["brand"] as? String) ?? (result["brand"] as? String), !value.isEmpty { brand = value }
        let identities = body["identities"] as? [String: Any]
        let user = identities?["user"] as? [String: Any]
        accountDisplay = user?["userName"] as? String ?? "飞书个人账号"
        status = connected ? "已连接 \(accountDisplay)" : "尚未连接飞书账号"
    }
}

/// auth/config 输出是裸 JSON；业务命令则采用 {ok, identity, data} envelope。
enum FeishuJSON {
    /// 与 CLI 预检保持一致的三个用户身份 scope：云空间上传、文件元数据读取、妙记创建。
    static let minutesScopes = ["drive:file:upload", "drive:drive.metadata:readonly", "minutes:minutes.upload:write"]
    struct ScopeCheck: Equatable { let granted: Set<String>; let missing: Set<String>; let ok: Bool }
    struct AppScopeInfo: Equatable { let appId: String?; let brand: String?; let scopes: Set<String> }

    static func body(_ json: [String: Any]) -> [String: Any] { json["data"] as? [String: Any] ?? json }
    static func appScopes(_ json: [String: Any]) -> AppScopeInfo? {
        let value = body(json)
        guard value.keys.contains("scopes") || value.keys.contains("userScopes") || value["count"] != nil else { return nil }
        let raw = value["scopes"] ?? value["userScopes"]
        return AppScopeInfo(appId: value["appId"] as? String, brand: value["brand"] as? String, scopes: Set(stringArray(raw)))
    }
    /// 打开应用「权限管理」并自动弹出开通权限抽屉：`q` 预填缺失的 scope，`token_type=user` 定位用户身份权限。
    /// `/page/scope-apply` 只处理应用身份权限，不能用于这里的用户身份权限。
    static func minutesConsoleURL(appId: String, brand: String?, scopes: [String]) -> URL? {
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789_-")
        guard !appId.isEmpty, appId.unicodeScalars.allSatisfy({ allowed.contains($0) }) else { return nil }
        let base = brand == "lark" ? "https://open.larksuite.com" : "https://open.feishu.cn"
        var components = URLComponents(string: base + "/app/" + appId + "/auth")
        if !scopes.isEmpty {
            components?.queryItems = [URLQueryItem(name: "q", value: scopes.joined(separator: ",")),
                                      URLQueryItem(name: "type", value: "scope"),
                                      URLQueryItem(name: "token_type", value: "user")]
        }
        return components?.url.flatMap { officialConsoleURL($0.absoluteString) }
    }
    static func minutesPublishURL(appId: String, brand: String?) -> URL? {
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789_-")
        guard !appId.isEmpty, appId.unicodeScalars.allSatisfy({ allowed.contains($0) }) else { return nil }
        let base = brand == "lark" ? "https://open.larksuite.com" : "https://open.feishu.cn"
        return officialConsoleURL(base + "/app/" + appId + "/version")
    }
    static func identity(_ json: [String: Any]) -> String? {
        let value = body(json)
        guard let app = value["appId"] as? String, !app.isEmpty,
              let identities = value["identities"] as? [String: Any],
              let user = identities["user"] as? [String: Any],
              user["available"] as? Bool == true,
              let open = user["openId"] as? String, !open.isEmpty else { return nil }
        return app + ":" + open
    }
    static func authorization(_ json: [String: Any]) throws -> (url: URL, code: String) {
        let value = body(json)
        guard let raw = value["verification_url"] as? String, let url = officialURL(raw),
              let code = value["device_code"] as? String, !code.isEmpty else {
            throw MCPError.message("飞书授权响应无效。")
        }
        return (url, code)
    }
    static func officialURL(_ value: String) -> URL? {
        guard let url = URL(string: value), url.scheme == "https", url.host != nil, url.user == nil, url.password == nil,
              let host = url.host,
              host == "feishu.cn" || host.hasSuffix(".feishu.cn") || host == "larksuite.com" || host.hasSuffix(".larksuite.com") else { return nil }
        return url
    }
    static func officialConsoleURL(_ value: String) -> URL? {
        guard let url = officialURL(value), let host = url.host,
              host == "open.feishu.cn" || host == "open.larksuite.com" else { return nil }
        return url
    }
    static func scopeCheck(_ json: [String: Any]) -> ScopeCheck? {
        let value = body(json)
        let error = json["error"] as? [String: Any]
        let rawGranted = value["granted"] ?? error?["granted"]
        let rawMissing = value["missing"] ?? value["missing_scopes"] ?? error?["missing"] ?? error?["missing_scopes"]
        guard rawGranted != nil || rawMissing != nil else { return nil }
        let ok = (value["ok"] as? Bool) ?? (json["ok"] as? Bool) ?? false
        return ScopeCheck(granted: Set(stringArray(rawGranted)), missing: Set(stringArray(rawMissing)), ok: ok)
    }
    private static func stringArray(_ value: Any?) -> [String] {
        if let values = value as? [String] { return values }
        if let value = value as? String {
            return value.split(whereSeparator: { $0 == " " || $0 == "," || $0 == "\n" }).map(String.init)
        }
        return []
    }
    static func uploadedFileToken(_ json: [String: Any]) -> String? {
        guard json["ok"] as? Bool == true else { return nil }
        if let identity = json["identity"] as? String, identity != "user" { return nil }
        let value = body(json)
        let candidates: [Any?] = [value["file_token"], (value["file"] as? [String: Any])?["file_token"], json["file_token"]]
        for candidate in candidates {
            if let token = candidate as? String, !token.isEmpty { return token }
        }
        return nil
    }
    static func minuteURL(_ json: [String: Any]) -> URL? {
        guard json["ok"] as? Bool == true else { return nil }
        if let identity = json["identity"] as? String, identity != "user" { return nil }
        let value = body(json)
        guard let raw = (value["minute_url"] as? String) ?? (value["url"] as? String) ?? (json["minute_url"] as? String),
              let url = officialURL(raw) else { return nil }
        let parts = url.pathComponents.filter { $0 != "/" }
        guard parts.count >= 2, parts[0] == "minutes" else { return nil }
        return url
    }
    static func createdDocument(_ json: [String: Any]) throws -> (id: String, url: URL?) {
        guard json["ok"] as? Bool == true, json["identity"] as? String == "user",
              let document = body(json)["document"] as? [String: Any],
              let id = document["document_id"] as? String, !id.isEmpty else {
            throw MCPError.message("飞书未确认个人文档已创建。")
        }
        return (id, (document["url"] as? String).flatMap(officialURL))
    }
    static func fetchedContent(_ json: [String: Any]) -> String? {
        guard json["ok"] as? Bool == true, json["identity"] as? String == "user",
              let document = body(json)["document"] as? [String: Any] else { return nil }
        return document["content"] as? String
    }
}

/// config init 尚无 JSON no-wait 模式：实时从 stderr 提取官方授权 URL，避免等待结束才显示链接。
private enum FeishuBrowserSetup {
    static func run(executable: URL, arguments: [String]) async throws {
        try await Task.detached(priority: .userInitiated) {
            let process = Process()
            process.executableURL = executable
            process.arguments = arguments
            process.standardInput = FileHandle.nullDevice
            let errors = Pipe()
            process.standardError = errors
            process.standardOutput = FileHandle.nullDevice
            let collector = FeishuURLCollector()
            errors.fileHandleForReading.readabilityHandler = { handle in
                if let url = collector.consume(handle.availableData) {
                    DispatchQueue.main.async { _ = NSWorkspace.shared.open(url) }
                }
            }
            defer { errors.fileHandleForReading.readabilityHandler = nil }
            try process.run()
            defer { if process.isRunning { process.terminate() } }
            let deadline = Date().addingTimeInterval(600)
            while process.isRunning {
                if Task.isCancelled || Date() > deadline {
                    process.terminate()
                    throw MCPError.message("飞书浏览器授权已超时，请重试。")
                }
                try await Task.sleep(nanoseconds: 200_000_000)
            }
            guard process.terminationStatus == 0 else { throw MCPError.message("飞书应用授权未完成。") }
        }.value
    }
}

/// Handler 可能跨线程调用，用锁保护有限缓冲；从不输出原始 stderr。
private final class FeishuURLCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var buffer = Data()
    private var opened = false
    func consume(_ chunk: Data) -> URL? {
        lock.lock()
        defer { lock.unlock() }
        guard !chunk.isEmpty, !opened else { return nil }
        buffer.append(chunk)
        if buffer.count > 65536 { buffer = Data(buffer.suffix(65536)) }
        let content = String(decoding: buffer, as: UTF8.self)
        // 要求 URL 后跟空白，避免 stderr 分段时打开被截断的授权链接。
        let expression = try? NSRegularExpression(pattern: "https://[^\\s\\u001B]+(?=\\s)")
        let matches = expression?.matches(in: content, range: NSRange(content.startIndex..., in: content)) ?? []
        for match in matches {
            if let range = Range(match.range, in: content), let url = FeishuJSON.officialURL(String(content[range])) {
                opened = true
                return url
            }
        }
        return nil
    }
}

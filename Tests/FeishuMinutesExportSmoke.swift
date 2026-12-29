import AVFoundation
import Foundation

@main struct FeishuMinutesExportSmoke {
    @MainActor static func main() async throws {
        let root = URL(fileURLWithPath: ProcessInfo.processInfo.environment["TMPDIR"] ?? NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("feishu-minutes-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let fixture = root.appendingPathComponent("lark-cli-fixture")
        let calls = root.appendingPathComponent("calls")
        let granted = root.appendingPathComponent("granted")
        let quota = root.appendingPathComponent("quota")
        let appScope = root.appendingPathComponent("appscope")
        let loginScope = root.appendingPathComponent("loginscope")
        let pendingKey = "feishu-minutes-test-main-" + UUID().uuidString
        let pendingMinutesKey = "feishu-minutes-test-pending-" + UUID().uuidString
        let pendingKey2 = "feishu-minutes-test-main2-" + UUID().uuidString
        let pendingMinutesKey2 = "feishu-minutes-test-pending2-" + UUID().uuidString
        defer {
            for key in [pendingKey, pendingMinutesKey, pendingKey2, pendingMinutesKey2] { try? MCPKeychain.delete(account: key) }
        }
        let success = #"{"appId":"test-app","identities":{"user":{"available":true,"openId":"self","userName":"测试用户"}}}"#
        func writeFixture() throws {
            let script = """
            #!/bin/sh
            printf '%s\\n' "$*" >> '\(calls.path)'
            if [ -f '\(appScope.path)' ] && [ "$3" = "auth" ] && [ "$4" = "login" ] && [ "$7" = "--no-wait" ]; then
              printf '%s\\n' '{"ok":false,"error":{"type":"authorization","subtype":"missing_scope","missing_scopes":["drive:file:upload","drive:drive.metadata:readonly","minutes:minutes.upload:write"],"console_url":"https://open.feishu.cn/app/cli_test/auth"}}'
              exit 1
            fi
            if [ -f '\(loginScope.path)' ] && [ "$3" = "auth" ] && [ "$4" = "login" ] && [ "$7" = "--no-wait" ]; then
              printf '%s\\n' '{"ok":false,"error":{"type":"authorization","subtype":"missing_scope","missing_scopes":["drive:file:upload","drive:drive.metadata:readonly","minutes:minutes.upload:write"],"console_url":"https://open.feishu.cn/app/cli_test/auth"}}'
              exit 1
            fi
            if [ "$3" = "auth" ] && [ "$4" = "status" ]; then
              printf '%s\\n' '\(success)'
            elif [ "$3" = "auth" ] && [ "$4" = "scopes" ]; then
              if [ -f '\(appScope.path)' ]; then
                printf '%s\\n' '{"appId":"test-app","brand":"feishu","count":0,"tokenType":"user","userScopes":null}'
              else
                printf '%s\\n' '{"appId":"test-app","brand":"feishu","count":3,"tokenType":"user","userScopes":["drive:file:upload","drive:drive.metadata:readonly","minutes:minutes.upload:write"]}'
              fi
            elif [ "$3" = "auth" ] && [ "$4" = "check" ]; then
              if [ -f '\(granted.path)' ]; then
                printf '%s\\n' '{"ok":true,"granted":["drive:file:upload","drive:drive.metadata:readonly","minutes:minutes.upload:write"],"missing":null}'
              else
                printf '%s\\n' '{"ok":false,"granted":[],"missing":["drive:file:upload","drive:drive.metadata:readonly","minutes:minutes.upload:write"]}'
                exit 1
              fi
            elif [ "$3" = "auth" ] && [ "$4" = "login" ] && [ "$5" = "--scope" ] && [ "$7" = "--no-wait" ]; then
              printf '%s\\n' '{"verification_url":"https://accounts.feishu.cn/auth?code=minute","device_code":"minute-code","expires_in":600}'
            elif [ "$3" = "auth" ] && [ "$4" = "login" ] && [ "$5" = "--device-code" ] && [ "$6" = "minute-code" ]; then
              touch '\(granted.path)'
              printf '%s\\n' '{"ok":true}'
            elif [ "$3" = "drive" ] && [ "$4" = "+upload" ]; then
              printf 'DRIVE|pwd=%s|args=%s\\n' "$(pwd -P)" "$*" >> '\(calls.path)'
              printf '%s\\n' '{"ok":true,"identity":"user","data":{"file_token":"boxcn_test_token"}}'
            elif [ "$3" = "minutes" ] && [ "$4" = "+upload" ]; then
              if [ -f '\(quota.path)' ]; then
                printf '%s\\n' '{"ok":false,"error":{"type":"api","subtype":"quota_exceeded","code":2091008}}'
                exit 1
              fi
              printf '%s\\n' '{"ok":true,"identity":"user","data":{"minute_url":"https://acme.feishu.cn/minutes/obcn_test"}}'
            else
              exit 2
            fi
            """
            try script.write(to: fixture, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: fixture.path)
        }
        try writeFixture()
        var opened: [URL] = []
        let account = FeishuAccountConnection(executable: fixture, pendingAccount: pendingKey,
            pendingMinutesAccount: pendingMinutesKey, openURL: { opened.append($0); return true })
        await account.checkAuthorization()
        precondition(account.connected && !account.minutesReady, "没有妙记 scope 不能视为已授权")
        precondition(account.minutesAppScopesReady == true && account.minutesAppMissingScopes.isEmpty, "应用权限检查应确认三项 scope 已开通")
        precondition(account.minutesSetupURL == nil, "应用已开通权限时不应出现开放平台配置链接")

        await account.authorizeMinutes()
        precondition(account.minutesReady, "完成增量授权后应可导出妙记")
        precondition(opened.count == 1 && opened[0].host == "accounts.feishu.cn")
        precondition(!account.minutesPending)
        let authLog = try String(contentsOf: calls, encoding: .utf8)
        precondition(authLog.contains("--scope drive:file:upload drive:drive.metadata:readonly minutes:minutes.upload:write"), "必须只请求三项最小 scope")
        precondition(!authLog.contains("config init"), "增量授权不能重建应用")
        let remainingPending = try MCPKeychain.read(account: pendingMinutesKey)
        precondition(remainingPending == nil, "授权完成应清理 device code")

        let audioDir = root.appendingPathComponent("audio", isDirectory: true)
        try FileManager.default.createDirectory(at: audioDir, withIntermediateDirectories: true)
        let audioFile = audioDir.appendingPathComponent("voice note.m4a")
        try Data([0, 1, 2]).write(to: audioFile)
        let token = try await account.uploadMinutesAudio(audioFile, displayName: "周会/纪要: 第1次\n测试")
        precondition(token == "boxcn_test_token")
        let driveLog = try String(contentsOf: calls, encoding: .utf8)
        let resolvedAudioDir = audioDir.resolvingSymlinksInPath().path
        let driveLine = driveLog.split(separator: "\n").map(String.init).last(where: { $0.hasPrefix("DRIVE|") }) ?? ""
        let loggedPwd = driveLine.components(separatedBy: "|pwd=").last?.components(separatedBy: "|args=").first ?? ""
        precondition(URL(fileURLWithPath: loggedPwd).resolvingSymlinksInPath().path == resolvedAudioDir, "上传必须以音频目录为工作目录：\(driveLine) vs \(resolvedAudioDir)")
        precondition(driveLog.contains("--file voice note.m4a "), "--file 只能传相对文件名")
        precondition(!driveLog.contains(resolvedAudioDir + "/voice"), "不能把绝对路径传给 --file")
        precondition(driveLog.contains("--name 周会-纪要- 第1次 测试.m4a"), "上传名称需清理路径分隔符与换行")
        precondition(driveLog.contains("--as user"))

        let receipt = try await account.submitMinutes(fileToken: token)
        precondition(receipt.remoteURL?.absoluteString == "https://acme.feishu.cn/minutes/obcn_test")
        precondition(receipt.result.contains("后台生成"))
        let minutesLog = try String(contentsOf: calls, encoding: .utf8)
        precondition(minutesLog.contains("minutes +upload --file-token boxcn_test_token --as user --format json"))

        try Data().write(to: quota)
        do {
            _ = try await account.submitMinutes(fileToken: token)
            fatalError("额度不足时应报错")
        } catch {
            precondition(error.localizedDescription.contains("额度已用尽"))
        }
        try FileManager.default.removeItem(at: quota)

        try Data().write(to: appScope)
        try FileManager.default.removeItem(at: granted)
        var opened2: [URL] = []
        let blocked = FeishuAccountConnection(executable: fixture, pendingAccount: pendingKey2,
            pendingMinutesAccount: pendingMinutesKey2, openURL: { opened2.append($0); return true })
        await blocked.checkAuthorization()
        precondition(blocked.minutesAppScopesReady == false && blocked.minutesAppMissingScopes == FeishuJSON.minutesScopes, "应准确指出应用缺少的三项权限")
        let setupURL = blocked.minutesSetupURL
        let setupQuery = setupURL.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false)?.queryItems }
        precondition(setupURL?.host == "open.feishu.cn" && setupURL?.path == "/app/test-app/auth", "应用缺用户身份权限时应直达应用权限管理页，不能使用只处理应用身份的 scope-apply 页")
        precondition(setupQuery?.first(where: { $0.name == "q" })?.value == "drive:file:upload,drive:drive.metadata:readonly,minutes:minutes.upload:write", "应预填缺失的 scope")
        precondition(setupQuery?.first(where: { $0.name == "type" })?.value == "scope" && setupQuery?.first(where: { $0.name == "token_type" })?.value == "user", "应自动打开用户身份权限并带入缺失项")
        let publishURL = blocked.minutesPublishURL
        precondition(publishURL?.host == "open.feishu.cn" && publishURL?.path == "/app/test-app/version", "应用缺权限时应提供直达版本发布的链接")
        try? Data().write(to: calls)
        await blocked.authorizeMinutes()
        let blockedLog = try String(contentsOf: calls, encoding: .utf8)
        precondition(!blockedLog.contains("auth login --scope"), "应用未开通权限时不应发起无效的用户授权")
        precondition(blocked.error?.contains("飞书开放平台") == true)
        precondition(!blocked.minutesPending && opened2.isEmpty, "应用未开通 scope 时不能打开无效授权页或留下待处理申请")
        try FileManager.default.removeItem(at: appScope)

        // 若应用权限检查已通过但登录接口仍返回 missing_scope，也应对准应用权限管理页，不打开无效授权页。
        try Data().write(to: loginScope)
        try? Data().write(to: calls)
        await blocked.authorizeMinutes()
        let loginScopeURL = blocked.minutesSetupURL
        let loginScopeQuery = loginScopeURL.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false)?.queryItems }
        precondition(loginScopeURL?.host == "open.feishu.cn" && loginScopeURL?.path == "/app/test-app/auth")
        precondition(loginScopeQuery?.first(where: { $0.name == "token_type" })?.value == "user")
        precondition(blocked.error?.contains("飞书开放平台") == true)
        precondition(!blocked.minutesPending && opened2.isEmpty)
        try FileManager.default.removeItem(at: loginScope)

        // 本地音频准备：单文件直接校验；多段按顺序合并为一个 m4a。
        let singleDir = root.appendingPathComponent("single-audio", isDirectory: true)
        try FileManager.default.createDirectory(at: singleDir, withIntermediateDirectories: true)
        let wav = singleDir.appendingPathComponent("01-tone.wav")
        try writeTone(to: wav, seconds: 0.4)
        let single = try await FeishuMinutesAudio.preparedFile(in: singleDir)
        precondition(single.lastPathComponent == "01-tone.wav")

        let mergedDir = root.appendingPathComponent("merged-audio", isDirectory: true)
        try FileManager.default.createDirectory(at: mergedDir, withIntermediateDirectories: true)
        try writeTone(to: mergedDir.appendingPathComponent("01-first.wav"), seconds: 0.4)
        try writeTone(to: mergedDir.appendingPathComponent("02-second.wav"), seconds: 0.3)
        let merged = try await FeishuMinutesAudio.preparedFile(in: mergedDir)
        precondition(merged.lastPathComponent == "recording.m4a")
        let seconds = try await AVURLAsset(url: merged).load(.duration).seconds
        precondition(seconds > 0.5 && seconds < 1.0, "合并后的时长应接近两段之和，实际 \(seconds)")

        // 上传前预检：时长、单文件直传大小；格式不兼容时可转码，不按原文件大小误拦截。
        precondition(FeishuMinutesAudio.preflightIssue(duration: 3600, directUploadFile: (fileExtension: "wav", bytes: 100)) == nil)
        precondition(FeishuMinutesAudio.preflightIssue(duration: FeishuMinutesAudio.maxDuration + 1, directUploadFile: (fileExtension: "wav", bytes: 100))?.contains("6 小时") == true)
        precondition(FeishuMinutesAudio.preflightIssue(duration: 3600, directUploadFile: (fileExtension: "m4a", bytes: FeishuMinutesAudio.maxBytes + 1))?.contains("6 GB") == true)
        precondition(FeishuMinutesAudio.preflightIssue(duration: 3600, directUploadFile: (fileExtension: "aiff", bytes: FeishuMinutesAudio.maxBytes + 1)) == nil, "会转码的格式不能按原文件大小提前拦截")
        precondition(FeishuMinutesAudio.preflightIssue(audioURLs: [wav], duration: 7 * 3600)?.contains("6 小时") == true)

        // 不支持的原始格式（AIFF）会自动转为 M4A 再通过校验。
        let convertedDir = root.appendingPathComponent("converted-audio", isDirectory: true)
        try FileManager.default.createDirectory(at: convertedDir, withIntermediateDirectories: true)
        try writeTone(to: convertedDir.appendingPathComponent("legacy.aiff"), seconds: 0.2)
        let converted = try await FeishuMinutesAudio.preparedFile(in: convertedDir)
        precondition(converted.lastPathComponent == "recording.m4a")
        print("PASS: 飞书妙记 scope 校验、增量授权、相对路径上传、妙记提交、额度不足不误导、应用缺权限提示、单文件与多段合并、格式转换与 6 小时/6 GB 预检。无真实登录。")
    }

    private static func writeTone(to url: URL, seconds: Double) throws {
        let format = AVAudioFormat(standardFormatWithSampleRate: 16000, channels: 1)!
        let file = try AVAudioFile(forWriting: url, settings: format.settings)
        let frames = AVAudioFrameCount(16000 * seconds)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames) else { throw MCPError.message("无法创建测试音频。") }
        buffer.frameLength = frames
        try file.write(from: buffer)
    }
}

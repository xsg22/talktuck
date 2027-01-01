import Foundation
import AppKit
import Darwin

@main struct WeComExportSmoke {
    @MainActor static func main() async throws {
        // 纯解析与安全边界
        precondition(WeComExport.safeTitle("  周会/复盘: Q1?  ") == "周会-复盘- Q1-")
        precondition(WeComExport.safeTitle("\n\n") == "TalkTuck 录音")
        precondition(WeComExport.safeTitle("- 标题").hasPrefix("标题"))
        precondition(WeComExport.safeTitle(String(repeating: "长", count: 200)).count == 120)
        precondition(WeComExport.verificationFragment(from: "## 会议纪要\n\n**结论**：最后一行正文。") == "结论：最后一行正文。")
        precondition(WeComExport.normalized("**结论**：\n最后一行") == WeComExport.normalized("结论：最后一行"))

        precondition(WeComJSON.officialDocumentURL("https://doc.weixin.qq.com/smartpage/a1?scode=x")?.host == "doc.weixin.qq.com")
        precondition(WeComJSON.officialDocumentURL("https://page.weixin.qq.com/a1")?.host == "page.weixin.qq.com")
        precondition(WeComJSON.officialDocumentURL("http://doc.weixin.qq.com/smartpage/a1") == nil)
        precondition(WeComJSON.officialDocumentURL("https://doc.weixin.qq.com.evil.test/smartpage/a1") == nil)
        precondition(WeComJSON.officialDocumentURL("https://evil.test/smartpage/a1") == nil)

        let created = WeComJSON.createdSmartPage(["docid": "d1", "url": "https://doc.weixin.qq.com/smartpage/d1"])
        precondition(created?.id == "d1" && created?.url?.host == "doc.weixin.qq.com")
        let nested = WeComJSON.createdSmartPage(["data": ["doc_id": "d2", "url": "https://evil.test/x"]])
        precondition(nested?.id == "d2" && nested?.url == nil)
        precondition(WeComJSON.createdSmartPage(["url": "https://doc.weixin.qq.com/smartpage/no-id"]) == nil)
        precondition(WeComJSON.firstPageID(["pages": [["page_id": "p1"], ["page_id": "p2"]]]) == "p1")
        precondition(WeComJSON.firstPageID(["data": ["pages": [["page_id": "p3"]]]]) == "p3")
        precondition(WeComJSON.firstPageID(["pages": []]) == nil)

        let temp = FileManager.default.temporaryDirectory.appendingPathComponent("TalkTuck-wecom-smoke-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temp) }
        try "**结论**：正文内容\n".write(to: temp.appendingPathComponent("page.md"), atomically: true, encoding: .utf8)
        let text = WeComJSON.pageText(["pages": [["content": ["file_path": "page.md"]]]], directory: temp)
        precondition(WeComExport.normalized(text).contains(WeComExport.verificationFragment(from: "结论\n**结论**：正文内容")))
        let inline = WeComJSON.pageText(["pages": [["content": ["content_file_inner": "内联正文"]]]], directory: temp)
        precondition(inline == "内联正文")

        // 真实官方 CLI 未授权时的错误形态：鉴权失败被包在 UnknownError (893999) 的 message 里。
        let authPayload = #"{"error":{"type":"UnknownError","code":893999,"message":"AuthError: 该请求需要授权，请先运行 `wecom-cli auth init` 登录 [code=893201]"}}"#
        let authInfo = WeComJSON.serviceError(authPayload)
        precondition(authInfo.type == "UnknownError" && authInfo.code == 893999)
        precondition(WeComJSON.isAuthFailure(authInfo))
        precondition(!WeComJSON.isNetworkFailure(authInfo))
        precondition(WeComJSON.serviceError(#"{"error":{"type":"AuthError","code":893201,"message":"need login"}}"#).type == "AuthError")
        precondition(WeComJSON.isAuthFailure(WeComJSON.serviceError(#"{"error":{"type":"AuthError","code":893201,"message":"need login"}}"#)))
        precondition(WeComJSON.loginFailureMessage(#"{"error":{"type":"QrTimeout","code":893202,"message":"扫码超时（5 分钟），请重试"}}"#) == "二维码已过期，请重新连接。")
        precondition(WeComJSON.loginFailureMessage(#"{"error":{"type":"NetworkError","code":893101,"message":"error sending request"}}"#) == "无法连接企业微信服务，请检查网络或代理后重试。")
        precondition(WeComJSON.isNetworkLoginFailure(#"{"error":{"type":"NetworkError","code":893101,"message":"error sending request"}}"#))
        precondition(!WeComJSON.isNetworkLoginFailure(#"{"error":{"type":"QrTimeout","code":893202,"message":"扫码超时"}}"#))
        precondition(!WeComJSON.isNetworkLoginFailure(#"{"error":{"type":"UnknownError","code":893999,"message":"AuthError: need login"}}"#))
        precondition(WeComJSON.loginFailureMessage("not json") == nil)
        precondition(WeComJSON.manualFailureMessage(#"{"errcode":853000,"errmsg":"invalid bot_id or secret"}"#) == "Bot ID 或 Secret 不正确，请重新复制后重试。")
        precondition(WeComJSON.manualFailureMessage("not json") == nil)

        try await interactiveFlow(temp: temp)
        print("WeCom export smoke passed（本地桩 CLI，无真实授权和远程写入）")
    }

    @MainActor private static func interactiveFlow(temp: URL) async throws {
        let state = temp.appendingPathComponent("state", isDirectory: true)
        try FileManager.default.createDirectory(at: state, withIntermediateDirectories: true)
        let stub = temp.appendingPathComponent("wecom-cli")
        let png = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent("Resources/AppIcon.png").path
        let script = """
        #!/usr/bin/env python3
        import json, os, shutil, sys, time
        state = os.environ["WECOM_STUB_STATE"]
        args = sys.argv[1:]
        def flag(name):
            return args[args.index(name) + 1] if name in args else None
        if args[:2] == ["auth", "show"]:
            print("authorized" if os.path.exists(os.path.join(state, "authorized")) else "unauthorized")
            sys.exit(0)
        if args[:2] == ["auth", "init"]:
            bot = flag("--bot-id")
            secret = flag("--secret")
            if bot is not None or secret is not None:
                if bot == "good-bot" and secret == "good-secret":
                    open(os.path.join(state, "authorized"), "w").write("1")
                    print("授权成功", flush=True)
                    sys.exit(0)
                print(json.dumps({"errcode": 853000, "errmsg": "invalid bot_id or secret"}), flush=True)
                sys.exit(1)
            if os.environ.get("WECOM_STUB_FLAKY") == "1":
                marker = os.path.join(state, "failed_once")
                if not os.path.exists(marker):
                    open(marker, "w").write("1")
                    print(json.dumps({"error": {"type": "NetworkError", "code": 893101, "message": "error sending request"}}), flush=True)
                    sys.exit(1)
            qr = flag("--output-qrcode")
            if qr:
                shutil.copyfile(os.environ["WECOM_STUB_PNG"], qr)
            print("page_url\\nhttps://work.weixin.qq.com/ai/qc/gen?code=stub", flush=True)
            if os.environ.get("WECOM_STUB_HANG") == "1":
                import signal
                signal.signal(signal.SIGTERM, signal.SIG_IGN)
                signal.signal(signal.SIGINT, signal.SIG_IGN)
                time.sleep(30)
                sys.exit(0)
            time.sleep(0.5)
            open(os.path.join(state, "authorized"), "w").write("1")
            print("授权成功", flush=True)
            sys.exit(0)
        if args[:2] == ["smartpage", "import"]:
            if not os.path.exists(os.path.join(state, "authorized")):
                print(json.dumps({"error": {"type": "UnknownError", "code": 893999, "message": "AuthError: 该请求需要授权，请先运行 `wecom-cli auth init` 登录 [code=893201]"}}, ensure_ascii=False))
                sys.exit(1)
            open(os.path.join(state, "name"), "w").write(flag("--name") or "")
            shutil.copyfile(flag("--file-path"), os.path.join(state, "body.md"))
            print(json.dumps({"docid": "doc123", "url": "https://doc.weixin.qq.com/smartpage/doc123?scode=test"}))
            sys.exit(0)
        if args[:3] == ["smartpage", "pages", "get"]:
            if flag("--page-id") is None:
                print(json.dumps({"doc_title": "T", "pages": [{"page_id": "p1"}]}))
                sys.exit(0)
            out = flag("--output-dir") or "."
            shutil.copyfile(os.path.join(state, "body.md"), os.path.join(out, "page.md"))
            print(json.dumps({"page_id": "p1", "content": {"file_path": "page.md"}}))
            sys.exit(0)
        print(json.dumps({"error": {"type": "UnknownError", "code": 893999, "message": "unexpected"}}), file=sys.stdout)
        sys.exit(2)
        """
        try script.write(to: stub, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: stub.path)
        setenv("WECOM_STUB_STATE", state.path, 1)
        setenv("WECOM_STUB_PNG", png, 1)
        setenv("WECOM_STUB_FLAKY", "1", 1)
        defer { unsetenv("WECOM_STUB_STATE"); unsetenv("WECOM_STUB_PNG"); unsetenv("WECOM_STUB_FLAKY"); unsetenv("WECOM_STUB_HANG") }

        let suite = "talktuck.wecom.smoke." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let account = WeComAccountConnection(defaults: defaults, executable: stub)
        precondition(account.connected == false && account.busy == false)
        await account.restore()
        precondition(account.connected == false)

        // 连接：首次网络失败会自动重试，随后展示二维码并自动确认连接。
        let connectTask = Task { await account.connect() }
        var sawQR = false
        for _ in 0..<100 {
            if account.qrCodeURL != nil { sawQR = true; break }
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        await connectTask.value
        precondition(FileManager.default.fileExists(atPath: state.appendingPathComponent("failed_once").path), "网络失败后应自动重试二维码")
        precondition(sawQR, "连接过程中应展示授权二维码")
        precondition(account.connected && !account.busy)
        precondition(account.qrCodeURL == nil)
        unsetenv("WECOM_STUB_FLAKY")

        // 同步：标题安全化、Markdown 文件导入、页面回读与链接校验。
        let receipt = try await account.sync(title: "周会/复盘: Q1", text: "## 周会\n\n**结论**：最后一行正文内容。")
        precondition(receipt.remoteURL?.absoluteString == "https://doc.weixin.qq.com/smartpage/doc123?scode=test")
        precondition(receipt.warning == nil)
        precondition(account.connected && !account.busy)
        let capturedName = try String(contentsOf: state.appendingPathComponent("name"), encoding: .utf8)
        precondition(capturedName == "周会-复盘- Q1")
        let capturedBody = try String(contentsOf: state.appendingPathComponent("body.md"), encoding: .utf8)
        precondition(capturedBody.contains("最后一行正文内容"))

        // 授权失效：同步应失败并退出已连接状态。
        try FileManager.default.removeItem(at: state.appendingPathComponent("authorized"))
        do {
            _ = try await account.sync(title: "第二次", text: "正文")
            fatalError("未授权的同步不应成功")
        } catch let error as MCPError {
            precondition(error.localizedDescription.contains("授权已失效"))
        }
        precondition(account.connected == false)
        precondition(account.status.contains("失效"))

        // 解除关联后 restore 不自动重连；用户再次点击连接可复用官方 CLI 已有授权。
        try Data("1".utf8).write(to: state.appendingPathComponent("authorized"))
        await account.checkAuthorization()
        precondition(account.connected)
        account.disconnect()
        precondition(!account.connected)
        await account.restore()
        precondition(!account.connected)
        await account.connect()
        precondition(account.connected)

        // 手动填写 Bot ID / Secret 兜底：空值拦截、错误凭证提示、正确凭证连接。
        let manualState = temp.appendingPathComponent("manual-state", isDirectory: true)
        try FileManager.default.createDirectory(at: manualState, withIntermediateDirectories: true)
        setenv("WECOM_STUB_STATE", manualState.path, 1)
        let manualSuite = "talktuck.wecom.manual." + UUID().uuidString
        let manualDefaults = UserDefaults(suiteName: manualSuite)!
        defer { manualDefaults.removePersistentDomain(forName: manualSuite) }
        let manualAccount = WeComAccountConnection(defaults: manualDefaults, executable: stub)
        await manualAccount.connectManually(botID: " ", secret: "")
        precondition(!manualAccount.connected && manualAccount.error != nil)
        await manualAccount.connectManually(botID: "wrong-bot", secret: "wrong-secret")
        precondition(!manualAccount.connected && !manualAccount.busy)
        precondition(manualAccount.error?.contains("Bot ID 或 Secret") == true)
        await manualAccount.connectManually(botID: " good-bot ", secret: " good-secret ")
        precondition(manualAccount.connected && !manualAccount.busy && manualAccount.error == nil)

        // 取消扫码：官方 CLI 忽略 SIGTERM/SIGINT，也必须强制结束并让连接按钮恢复可用。
        let cancelState = temp.appendingPathComponent("cancel-state", isDirectory: true)
        try FileManager.default.createDirectory(at: cancelState, withIntermediateDirectories: true)
        setenv("WECOM_STUB_STATE", cancelState.path, 1)
        setenv("WECOM_STUB_HANG", "1", 1)
        let cancelSuite = "talktuck.wecom.cancel." + UUID().uuidString
        let cancelDefaults = UserDefaults(suiteName: cancelSuite)!
        defer { cancelDefaults.removePersistentDomain(forName: cancelSuite) }
        let cancelAccount = WeComAccountConnection(defaults: cancelDefaults, executable: stub)
        let cancelTask = Task { await cancelAccount.connect() }
        var sawCancelQR = false
        for _ in 0..<60 {
            if cancelAccount.qrCodeURL != nil { sawCancelQR = true; break }
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        precondition(sawCancelQR, "取消测试应先生成二维码")
        cancelAccount.cancelLogin()
        for _ in 0..<60 where cancelAccount.busy {
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        await cancelTask.value
        precondition(!cancelAccount.busy && !cancelAccount.connected && cancelAccount.qrCodeURL == nil)
        precondition(cancelAccount.status.contains("已取消"))
    }
}

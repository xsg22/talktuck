import Foundation
@main struct FeishuJSONSmoke {
 static func main() throws {
  let status: [String: Any] = ["appId":"app-a", "identities":["user":["available":true,"openId":"user-a","userName":"测试用户"]]]
  precondition(FeishuJSON.identity(status) == "app-a:user-a")
  precondition(FeishuJSON.identity(["appId":"app-a", "identity":"bot"]) == nil)
  let auth = try FeishuJSON.authorization(["verification_url":"https://accounts.feishu.cn/auth?code=example", "device_code":"example"])
  precondition(auth.url.host == "accounts.feishu.cn")
  precondition(FeishuJSON.officialURL("https://feishu.cn.evil.test/auth") == nil)
  precondition(FeishuJSON.officialURL("http://accounts.feishu.cn/auth") == nil)
  let result: [String:Any] = ["ok":true,"identity":"user","data":["document":["document_id":"doc-a","url":"https://example.feishu.cn/docx/doc-a"]]]
  let created = try FeishuJSON.createdDocument(result)
  precondition(created.id == "doc-a")
  precondition(FeishuJSON.fetchedContent(["ok":true,"identity":"user","data":["document":["content":"中文会议"]]]) == "中文会议")
  var bot = result; bot["identity"] = "bot"
  do { _ = try FeishuJSON.createdDocument(bot); fatalError("不能用机器人冒充个人") } catch { }
  precondition(FeishuJSON.scopeCheck(["granted":["drive:file:upload"],"missing":["minutes:minutes.upload:write"],"ok":false])?.missing == ["minutes:minutes.upload:write"])
  precondition(FeishuJSON.scopeCheck(["granted":["drive:file:upload","minutes:minutes.upload:write"],"missing":NSNull(),"ok":true])?.missing.isEmpty == true)
  precondition(FeishuJSON.scopeCheck(["unrelated":true]) == nil)
  precondition(FeishuJSON.uploadedFileToken(["ok":true,"identity":"user","data":["file_token":"boxcn_a"]]) == "boxcn_a")
  precondition(FeishuJSON.uploadedFileToken(["ok":true,"identity":"bot","data":["file_token":"boxcn_a"]]) == nil)
  precondition(FeishuJSON.minuteURL(["ok":true,"identity":"user","data":["minute_url":"https://acme.feishu.cn/minutes/obcn_a"]])?.path == "/minutes/obcn_a")
  precondition(FeishuJSON.minuteURL(["ok":true,"identity":"user","data":["minute_url":"https://acme.feishu.cn/docx/obcn_a"]]) == nil)
  precondition(FeishuJSON.minuteURL(["ok":true,"identity":"user","data":["minute_url":"https://acme.feishu.cn.evil.test/minutes/obcn_a"]]) == nil)
  precondition(FeishuJSON.officialConsoleURL("https://open.feishu.cn/app/cli_a/auth")?.host == "open.feishu.cn")
  precondition(FeishuJSON.officialConsoleURL("https://open.feishu.cn.evil.test/app/cli_a") == nil)
  precondition(FeishuJSON.officialConsoleURL("http://open.feishu.cn/app/cli_a") == nil)
  let enabled = FeishuJSON.appScopes(["appId":"test-app","brand":"feishu","count":2,"tokenType":"user","userScopes":["drive:file:upload","drive:drive.metadata:readonly","minutes:minutes.upload:write"]])
  precondition(enabled?.appId == "test-app" && enabled?.brand == "feishu" && enabled?.scopes.count == 3)
  precondition(FeishuJSON.appScopes(["appId":"test-app","brand":"feishu","count":0,"tokenType":"user","userScopes":NSNull()])?.scopes.isEmpty == true)
  precondition(FeishuJSON.appScopes(["unrelated":true]) == nil)
  let console = FeishuJSON.minutesConsoleURL(appId: "cli_test", brand: "feishu", scopes: FeishuJSON.minutesScopes)
  let consoleQuery = console.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false)?.queryItems }
  precondition(console?.host == "open.feishu.cn" && console?.path == "/app/cli_test/auth", "用户身份权限必须打开应用权限管理页，而不是只处理应用身份的 scope-apply 页")
  precondition(consoleQuery?.first(where: { $0.name == "q" })?.value == "drive:file:upload,drive:drive.metadata:readonly,minutes:minutes.upload:write")
  precondition(consoleQuery?.first(where: { $0.name == "type" })?.value == "scope")
  precondition(consoleQuery?.first(where: { $0.name == "token_type" })?.value == "user")
  precondition(FeishuJSON.minutesConsoleURL(appId: "../evil&x=1", brand: "feishu", scopes: FeishuJSON.minutesScopes) == nil)
  precondition(FeishuJSON.minutesConsoleURL(appId: "cli_test", brand: "lark", scopes: FeishuJSON.minutesScopes)?.host == "open.larksuite.com")
  precondition(FeishuJSON.minutesConsoleURL(appId: "cli_test", brand: "feishu", scopes: [])?.path == "/app/cli_test/auth")
  let publish = FeishuJSON.minutesPublishURL(appId: "cli_test", brand: "feishu")
  precondition(publish?.host == "open.feishu.cn" && publish?.path == "/app/cli_test/version")
  precondition(FeishuJSON.minutesPublishURL(appId: "cli_test", brand: "lark")?.host == "open.larksuite.com")
  precondition(FeishuJSON.minutesPublishURL(appId: "../evil", brand: "feishu") == nil)
  print("Feishu JSON smoke passed（无登录和远程写入）")
 }
}

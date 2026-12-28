# Mac App Store 本地打包

此流程生成签名候选包并检查已知拒审符号，不安装、不上传、不提交审核。使用前核对商店版本、构建号、证书、发行区域、加密声明和当前版本的功能验收。构建成功不等于产品验收或 Apple 审核通过。

## 从当前提交构建

需要已挂载且可写的外接卷（卷内有 `Codex` 目录）、至少 8 GiB 空间、Apple Distribution 与 Mac Installer Distribution 证书、Xcode，以及 Python 3.12。首运行会下载固定依赖并建立独立缓存，可能需要较长时间。证书名称也可通过 `TALKTUCK_MAS_APP_IDENTITY` 和 `TALKTUCK_MAS_INSTALLER_IDENTITY` 环境变量提供。签名身份可通过钥匙串访问确认；私钥不会写入日志。

```sh
python3 Scripts/mac-appstore-package.py \
  --version 1.0 --build 3 \
  --python /path/to/python3.12 \
  --output-root '/Volumes/<Volume>/Codex/mas-build-1.0-3' \
  --app-identity 'Apple Distribution: TEAM NAME (TEAMID)' \
  --installer-identity '3rd Party Mac Developer Installer: TEAM NAME (TEAMID)'
```

版本和构建号须自行确认 App Store Connect 尚未使用；输出目录必须是外接盘 `Codex` 下尚不存在的目录，不覆盖旧包。源码采用当前 Git 提交的快照，已跟踪文件有未提交改动时停止；未跟踪文件不会打进构建。如需在工作区存在其他任务的未提交改动时明确只构建 HEAD，可加 `--use-committed-head`；这些改动不会进入包，清单与摘要会记录排除情况。依赖缓存默认位于外接盘的 `Codex/talktuck/mas-dependency-cache/`，可用 `--cache-root` 指定专用外接盘目录。脚本对缓存加锁，同一缓存的并发打包会安全退出。Qwen 运行时按输入摘要复用；依赖有变化时重新构建。Swift 编译子进程因外接盘临时目录不兼容使用系统临时目录，其余可指定的构建和缓存仍使用外接盘。

描述文件默认从本机已安装的 Mac App Store 描述文件中自动选择：要求 `Platform` 包含 `OSX`、Team 与签名证书一致、`com.apple.application-identifier` 为 `<TEAMID>.com.talktuck.app`、无设备白名单且未过期。也可用 `--provisioning-profile <path>` 显式指定。找不到合格描述文件时脚本会在创建输出目录前停止；描述文件本身不应提交到仓库。

控制台只显示摘要；完整日志、来源和 SHA-256 在任务目录的 `evidence/`，安装包及校验文件在 `deliverables/`。成功后自动清理本次 `build/`、`tmp/` 并记录路径；`--keep-build` 可保留中间文件用于排查。失败时保留现场供检查。日志、交付包及依赖缓存保留；其他历史包按项目约定单独核对。

## 以现有 App 生成候选

使用 `--from-app /path/to/App.app` 可跳过源码构建，检查和签名已存在的 App。此模式无法证明 App 与当前源码的对应关系，清单会标记 `verified_against_source: false`。发布前须另行绑定实际源码和验收证据，不能把它当作源码构建。

## 上传与限制

通过 Transporter 手动选择生成的 `.pkg`；账户登录、出口合规、地区、版本资料和最终提审由有权限的人在 App Store Connect 核对。脚本会把 Mac App Store 描述文件嵌入 `TalkTuck.app/Contents/embedded.provisionprofile`，在主应用签名权限中加入 `com.apple.application-identifier` 与 `com.apple.developer.team-identifier`，并在签名后和 PKG 解包后校验描述文件、权限和签名，`evidence/manifest.json` 记录 `profile_embedded: true` 与 `testflight_eligible: true`。这解决上传后缺少描述文件导致的 ITMS-90889；上传后仍需在 App Store Connect 确认构建处理完成并可用于 TestFlight。签名包含沙盒、麦克风、网络客户端、网络服务端和用户选择文件读写权限。`com.apple.security.network.server` 不能删：沙盒版通过 MultipeerConnectivity（UDP）接收已配对 iPhone 的局域网同步需要它（同时需要 `network.client`），内置的本地 Gemma 引擎也会在 `127.0.0.1` 的随机端口监听本机请求；实际局域网接收仍需在最终沙盒版本中验收。上线前需对最终版本做功能和沙盒验证，并核对模型许可及商店声明。

也可在已有 App Store Connect API 密钥时使用命令行上传，避免操作 Transporter：

```sh
export ASC_API_KEY_ID='KEY_ID'
export ASC_API_ISSUER_ID='ISSUER_UUID'
export API_PRIVATE_KEYS_DIR='/path/to/private_keys'
python3 Scripts/mac-appstore-upload.py '/Volumes/<Volume>/Codex/mas-build-1.0-3/deliverables/TalkTuck-MacAppStore-1.0-3.pkg'
```

将 Apple 签发的 `AuthKey_KEY_ID.p8` 放在该私钥目录，限制目录及文件访问；不要把密钥放进源码仓库或聊天。脚本验证包和 SHA-256，然后调用 Apple `altool`，仅在显式执行时上传，日志放在该任务的 `evidence/`。上传成功不等于处理完成或已提交审核；需要在 App Store Connect 完成剩余流程。尚未配置 API 密钥时可继续使用 Transporter，此脚本不会创建密钥。

## 提审问询：com.apple.security.network.server

Mac App Store 1.0 (5) 收到过一次自动化拒绝：审核消息指签名包含 `com.apple.security.network.server` 但“未发现匹配的功能”，要求要么移除，要么回复说明用途并写入 App Store Connect 的 App Review Information。这是自动化检查没有识别出 MultipeerConnectivity 的 UDP 接收和内置本地模型的回环监听，不是权限配置错误。**不要为了过审删除该权限**——删除后沙盒版「iPhone 同步」无法广播、也接不上已配对的 iPhone（Apple DTS 在 Developer Forums thread 836723 确认，沙盒 Mac 应用使用 MultipeerConnectivity 需要同时保留 `network.server` 与 `network.client`）。

处理步骤：

1. 在该条被拒消息下点「回复 App 审核」，提交英文说明（模板见下）。
2. 在 App Store Connect 该版本的「App Review Information」备注里写入同样内容；有条件时附上一段 iPhone 与 Mac 在同一 Wi-Fi 下配对并接收录音的录屏。
3. 如果 Apple 仍要求移除权限，再评估是接受沙盒版失去 Wi-Fi 同步接收，还是把局域网接收迁移到 Network framework 的 `NWListener`（仍需要 `network.server`，但属于可被静态检查识别的监听 API；MultipeerConnectivity 在 Xcode 27 beta 已弃用）。

回复英文模板：

```text
Hello App Review Team,

TalkTuck does need com.apple.security.network.server for two user-facing features:

1. iPhone sync over local Wi-Fi (sidebar > "iPhone sync")
The sandboxed Mac app receives recordings, transcripts, summaries, daily reviews and the voiceprint library from the iPhone companion app (TalkTuck, App Store ID 6833743118) on the same Wi-Fi network. The Mac app is the receiving side: it advertises the Bonjour service _tt-lansync._tcp / _tt-lansync._udp (declared under NSBonjourServices, with NSLocalNetworkUsageDescription in Info.plist) and uses Apple's MultipeerConnectivity framework (MCNearbyServiceAdvertiser + MCSession) to accept invitations from the iPhone and receive the transfer. MultipeerConnectivity is UDP-based; under App Sandbox, accepting these incoming local network connections requires com.apple.security.network.server (along with com.apple.security.network.client), as noted in the entitlement documentation for UDP apps. Apple Developer Technical Support confirmed this for sandboxed Mac apps using MultipeerConnectivity (Developer Forums thread 836723).
The app does not run a web, FTP or public server. It only accepts an iPhone that the user paired by confirming a 6-digit code shown on both devices, and the user can pause receiving or unpair on the same page at any time.

2. On-device AI summaries with the bundled local model (sidebar > "Local models")
The app bundles a llama.cpp-based engine (Contents/Resources/Engine/Gemma/llama-server). When a local model is enabled, the app launches it as a child process; it listens only on a random 127.0.0.1 loopback port with a per-launch random API key and stops when idle. This loopback listener also requires com.apple.security.network.server.

How to verify:
- iPhone sync: with the iPhone companion app installed on the same Wi-Fi, open TalkTuck on iPhone > Settings > "Sync to Mac" > choose this Mac, compare the 6-digit code on both devices and confirm. Recordings from the iPhone then appear under "iPhone sync" on the Mac. [A screen recording of this flow is attached / can be provided on request.]
- Local model: open "Local models" in the Mac app, accept the model license, download a local model, and generate a summary for a recording; the bundled engine serves it on 127.0.0.1.

Please let us know if you need any additional information.

Best regards,
TalkTuck
```

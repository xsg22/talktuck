# TalkTuck 转写（豆包标准协议插件）

把本机音频或视频交给 Mac 上的 TalkTuck 完成导入、语音识别、热词、分人、声纹命名，并读取结构化转写结果继续处理。适用于「豆包工作」模式里需要处理本地录音/视频的场景。

## 目录结构

- `plugin.json`：插件名称、中英文显示名与图标。
- `com.doubao/cli.json`：CLI 连接器声明与 macOS shim 安装命令。
- `skills/talktuck/SKILL.md`：业务 Skill，约定 Agent 何时调用、如何等待、如何读取结果与错误处理。
- `com.doubao/assets/icon.png`：插件图标（由 TalkTuck App 图标缩放生成）。

## 工作方式

插件本身不内置转写引擎，而是通过本机 `talktuck` 命令调用已安装的 TalkTuck Mac 应用：

1. `talktuck import <绝对路径>` 把音频/视频复制进 TalkTuck 录音库并排队处理（视频先抽取音轨，按内容 SHA-256 去重）。
2. `talktuck wait <recordingId>` 等待转写与分人完成。
3. `talktuck result <recordingId>` 读取转写全文、段落、时间戳、发言人、声纹命名与导入元数据。

除豆包外，支持 Shell 或 MCP 的 Agent（Codex、Antigravity、Claude Code 等）也可以复用同一个 `talktuck` CLI / `talktuck mcp` 与 `Resources/AgentSkill/talktuck/SKILL.md`。

## 开发与上传

```sh
dbx status
dbx upload --source personal
```

上传为个人版资源，不会自动提审，也不会改变下次上传的默认选项。上传前确认 `plugin.json`、`com.doubao/cli.json` 与 `skills/talktuck/SKILL.md` 已同步，并在豆包里实测至少一条新音频和一个视频。

## 注意事项

- 仅支持 macOS，且本机需安装 `/Applications/TalkTuck.app`；首次使用需在 App 内下载语音模型。
- `com.doubao/cli.json` 的 `install.darwin` 是单行命令（平台不接受换行控制字符），把连接器 shim 安装到 `~/.local/bin`、`/opt/homebrew/bin` 等目录；`install.default` 仅为通过平台 Linux 校验的 fallback，目前未发布 npm 包。
- 测试完成后清理导入到 `~/Library/Application Support/TalkTuck` 的测试录音记录，不动用户原有录音、模型、声纹与热词。
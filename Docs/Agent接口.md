# TalkTuck Agent 接口与接入验证

以下描述当前源码的接口；已发布包与新命名接口的区别见[统一命名迁移](统一命名迁移.md)。用户入口为首次非空定稿的引导卡、“设置 → Agent 与数据”和交付页的“复制接入提示词”。无需在 App 中选择 Agent。

## 取得 Skill

复制的提示词使用 App 与数据的真实位置。例如安装在默认目录时：

```sh
'/Applications/TalkTuck.app/Contents/MacOS/talktuck' setup --json
```

可加 `--root '/实际资料目录/AgentData'`。返回 `schemaVersion`、`appVersion`、`connection`、`installation`、`skill.files`、`verification` 和 `capabilities`。`skill.files` 是相对路径到 UTF-8 内容的映射：

- `SKILL.md`：运行前体检、查询/搜索/分页阅读、导入转写、任务队列、录音整理、热词、片段导出、交付与显式录音控制流程。
- `references/connection.json`：实际 CLI/App/数据目录与可选 stdio MCP 配置。
- `agents/openai.yaml`：可选 Codex 展示信息。

由当前 Agent 确认其版本、安装范围、受支持目录或导入方式后安装。不要求先注册 MCP；能运行 CLI 即可查询。已有同名非自有技能不覆盖。无法访问本机的云端会话需要说明限制。

同一份信息也由只读 MCP 工具 `get_agent_setup`、资源 `talktuck://setup` 提供。App 发布的 `AgentData/SETUP.md` 包含 CLI 入口、Skill 的本机文件位置与连接 JSON，供只能读文件的 Agent 使用。读取安装说明不创建数据目录、不启动 App、不安装 Skill、不开始录音。

## 查询、运行前检查与任务队列

| CLI | MCP | 行为 |
| --- | --- | --- |
| `doctor [--human]` | `doctor` | 只读体检：App 运行状态、语音模型/云端语音、引擎检查、资料库、磁盘、队列；`ok=false` 时看 `checks[].action` |
| `list [--query 文本] [--group UUID] [--ungrouped]` | `list_recordings` | 列出录音与阶段，可按标题/正文/分组筛选 |
| `search 文本 [...]` | `search_recordings` | 搜索标题、分组名和定稿段落，返回命中片段、段落 ID、发言人、时间位置；支持日期、发言人、分组、阶段和分页 |
| `outline UUID` | `get_recording_outline` | 时间轴目录：把连续同发言人段落合并为 `turns`，含段落范围、起止时间、字数和预览 |
| `read UUID [--offset N --limit M --max-chars N --paragraphs START-END]` | `get_transcript`（可带分页参数） | 读取快照；分页模式只返回元数据、`page` 与对应段落，不返回 `finalText` |
| `read UUID --format txt\|md\|json\|srt` | `get_recording` | 完整定稿、段落、发言人及就绪状态 |
| `audio UUID` | `get_audio_files` | 音频引用，不上传音频 |
| `changes --since N` | `get_changes` | 增量事件；需要重同步时重新列出 |
| `wait UUID --timeout N` | `wait_for_recording` | 等待单条录音进入终态或超时 |
| `jobs [--all]` / `jobs wait ID...` | `list_jobs` / `wait_for_recordings` | 列出活跃、失败任务与排队命令；批量等待最多 50 条录音 |
| `jobs cancel UUID` / `jobs retry UUID` | `cancel_job` / `retry_job` | 取消仅限 queued；重试 failed/interrupted 或尚无正文的 recorded 录音 |
| `status` | `get_recording_status` | 实际采集状态，必须检查 `available` |
| `result COMMAND_UUID` | `get_command_result`（`commandId`） | 读取 accepted/rejected 回执；不等于实际采集成功 |
| `control ACTION` | `control_recording` | 异步控制录音；`--launch` 仅支持开始动作和默认资料目录 |

`read` 可选 `--format json|txt|md|srt`。只有明确需要实时草稿时才使用 `--include-preview` / `includePreview`。`transcriptionReady` 表示正文已保存；分人仍在进行时 `ready` 可以为 false。部分分析失败不隐藏已有定稿。

### 分页与搜索

`search` 只搜索标题、分组名和定稿段落（不搜索私有笔记、AI 总结或凭据）。返回的 `hits[]` 含 `recordingId`、`title`、`createdAt`、`stage`、`match`（`title`/`group`/`transcript`）、`snippet`；段落命中还带 `paragraphId`、`paragraphIndex`、`speakers`、`start`/`end`、`audioPart`、`localStart`。按标题、分组、正文排序，同分按时间倒序；`limit` 1–200，默认 50；`offset` 支持翻页；响应含 `total`、`returned`、`hasMore`。

`outline` 返回时长、语言、`processing`/`readiness`、`speakers`、`paragraphCount`、`charCount` 与 `turns[]`：连续段落若说话人集合相同、合并后不超过 12 段且不超过 1200 字则合为一轮；字段为 `paragraphStart`、`paragraphEnd`、`start`/`end`（可用时）、`speakers`、`charCount`、`preview`。没有段落时给 `textPreview`。

`read --offset/--limit/--max-chars/--paragraphs` 为 0-based 段落分页，`--limit` 是段落数，`--paragraphs START-END` 包含两端；`page` 字段：`totalParagraphs`、`offset`、`limit`、`returned`、`charCount`、`hasMore`、`nextOffset`（末页为 `null`）。MCP `get_transcript` 传 `offset`/`limit`/`maxChars` 时返回同样分页对象；不传时返回完整定稿 + 段落。长录音建议先 `outline`，再按 `nextOffset` 逐页读取。

### 导入元数据与任务

`import` / `import_media` 新增可选 `title`（≤200）、`group`（分组名或 UUID，≤40）、`sourceURL`（http/https）、`externalID`（≤200）。`title` 决定新录音标题；`group` 复用同名分组或新建；前两者与内容指纹写入 `importInfo`（`sourceURL`、`externalID` 可选）。未指定 `force` 时，先按 `externalID` 查重，再按 `contentHash` 查重；命中返回 `existing` 与原 `recordingId`。分组创建失败返回 `group_failed` 并清理已复制文件。

`jobs` 列出未完成任务、失败/中断任务与排队命令；`jobs wait` / `wait_for_recordings` 等待至终态或超时，返回 `recordings`、`missing`、`timedOut`。`cancel` 只清除 `queuedTranscriptionAt != nil` 且不在 transcribing/recording 的任务；`retry` 只接受 failed/interrupted，或没有正文且未排队的 recorded 录音，重置排队时间并触发调度。写操作通过 Control/queue 执行，App 拒绝过期命令（`command_expired`）、忙碌冲突（`app_busy`）或非法参数（`invalid_request`）。

### 整理、热词、片段导出与外部交付

| CLI | MCP | 行为 |
| --- | --- | --- |
| `group create NAME` / `group rename ID NAME` / `group delete ID` | `organize_library`（`group_create`/`group_rename`/`group_delete`） | 管理分组；删除分组只解除录音关联 |
| `move ID... --group UUID` / `--ungrouped` | `organize_library`（`move`） | 最多 100 条录音移动/移出分组 |
| `rename ID TITLE` | `organize_library`（`rename`） | 修改录音标题 |
| `speaker rename ID SPEAKER_ID NAME [--merge-into TARGET]` / `speaker merge ID SOURCE TARGET` | `organize_library`（`speaker_rename`/`speaker_merge`） | 重命名单条录音的发言人，可选合并；需使用快照中的说话人 ID |
| `hotwords list` | `list_hotwords` | 列出个人热词 |
| `hotwords add WORD...` / `remove WORD` | `manage_hotwords`（`add`/`remove`） | 整批校验、去重并写入个人词库；单个 2–40 字符，单次最多 100 个，总容量 1000 |
| `clip UUID (--paragraph P \| --part N --start S --end E) --output /abs/x.m4a` | `clip_recording` | 导出新的 M4A 片段；输出必须不存在，不改原录音 |
| `deliver UUID --to feishu_minutes\|feishu_doc\|dingtalk_doc\|wecom_doc\|notion_doc [--wait]` | `deliver_recording` | 交付已定稿录音到已连接服务；`wait` 省略返回 `commandId` |

所有整理/热词/任务命令通过 `TalkTuckControlQueue.enqueueAgent` 入队，CLI/MCP 等待对应 `Control/results/<commandId>.json`；`clip` 与 `deliver` 为异步长任务，先在 App 端 claim 再执行，完成时写入结果文件。`organize` 校验锁定状态（`locked`）、录音不存在（`not_found`）、账号不匹配、重复分组名等；`speaker_merge` 会合并说话人 ID、姓名与别名。删除分组走 `removeCollection`，录音变为未分组。

`clip` 两种来源：`paragraphId` 使用 `TranscriptPlaybackRange(paragraph:record:)` 解析该段落的音频分段与本地起止；或显式 `part`（从 1 开始）+ `start`/`end`（本地秒数）。输出父目录必须存在且目标文件不存在；若源为 `final.manifest.json` 先经 `CanonicalAudioExport.prepare` 转成可播放 M4A，再用 `AVAssetExportSession` 导出片段。结果写回 `recordingId,outputPath,audioPart,start,end,duration,bytes`，段落模式附带 `paragraphId,audioPartDuration`。

`deliver` 四个目标：

- `feishu_minutes`：复用 `MeetingAudioExport.prepare` → `FeishuMinutesAudio` → `uploadMinutesAudio` → `submitMinutes`，要求账号已连接且 `minutesReady`，返回回执/链接或错误。
- `feishu_doc`、`dingtalk_doc`、`wecom_doc`、`notion_doc`：调用各自账号连接的 `sync(title:text:)`，正文用 `AgentDataPublisher.presentationMarkdown(record)`，返回 `tool,receipt,remoteURL?,warning?,notificationStatus?`。

写接口不会删除本地录音、修改音频源文件或上传未授权账号的数据；交付仅发往用户在 TalkTuck 中已连接的目标。

正式客户端在应用启动时恢复已登录账号并发布对应的本机索引，不依赖主窗口显示或获得焦点。已验证的未过期账号缓存可在离线时恢复；若登录钥匙串尚未解锁，客户端在后台重试。登出、过期凭据和切换账号仍按账号隔离，不为后台查询开放其他账号的录音。只读查询不主动打开窗口或开始录音。

启动身份尚未确定时保留上次有效快照，恢复后统一发布最终账号范围，避免短暂空列表和错误的删除事件。云同步队列损坏会暂停网络同步，但不遮挡已验证账号的本地转录。

只有用户明确要求时才开始录音：

```sh
'/Applications/TalkTuck.app/Contents/MacOS/talktuck' control start_recording --launch
```

`--launch` 仅允许开始动作、当前真实安装包和默认资料目录；自定义测试目录会被拒绝，避免唤起其他实例。MCP 使用 `action=start_recording, launch=true`。首次 macOS 采集授权需要用户完成。

支持的动作还有 `pause_recording`、`resume_recording`、`stop_recording`、`retry_transcription`。先读取命令回执，再检查新鲜状态：`available=true` 且实际 `recording`/`paused` 与请求匹配，才可以报告完成。停止时等待 `recording=false, preparing=false`；最终转录另行等待。状态超过 5 秒或进程已不存在则不可用；队列中超过 30 秒的未执行命令拒绝执行，Agent 应在查询状态后再决定是否重试。

## 验证

```sh
python3 Scripts/test-recording-entry.py
python3 Scripts/test-ui-contracts.py
python3 Scripts/test-agent-setup.py
zsh Scripts/preview-ui.zsh --build-only
```

新增协议测试实际编译一个临时 App 包内的 CLI，复制正式 Skill 资源，执行 CLI/MCP 安装说明、工具、资源、转录查询及错误分支，再在隔离的 Agent 目录写入返回文件并查询转录。不访问个人技能配置，不启动真实录音。首次引导的失败/草稿排除、忙碌延迟、持久化、稍后/重开由 AppState 回归覆盖。

历史原生 UI 与剪贴板记录已按摘要校验归档到仓库外。当前验证须按[UI 验收](UI验收.md)重新绑定；隔离接口测试不代表真实各品牌 Agent 加载、硬件录音、系统权限或全页面验收通过。

## 资料管理查询

`list` 增加 `--query TEXT`、`--group UUID` 与 `--ungrouped`。MCP `list_recordings` 对应可选的 `query`、`groupId`、`ungrouped`。搜索覆盖标题、正文和分组名。

`read.organization` 为兼容旧版本的可选字段，包含 `group` 与独立 `revision`。整理改动发布 `kind=metadata` 事件和 `metadataRevision`，正文 `revision` 与 `contentDigest` 不变；内容变化仍发布 updated。客户端收到 metadata 时刷新分组，不必重新生成相同正文的分析。

移除分组只解除关联，原音与正文保留。查询接口仍只读，不包含历史 AI 总结、笔记或凭据，也不启动采集。已发布版本与当前源码应分别查询各自的 `setup --json`，以该版本的能力声明为准。

标签功能已从当前开发范围移除；旧开发参数 `--tag` / `tagIds` 会被拒绝，公开快照不再返回 tags 字段。旧数据读取时忽略多余字段，原音、分组、正文保留。

时间点功能也已撤回；当前公开快照不再返回 bookmarks 字段，也不检索时间点名称或备注。旧字段只作兼容忽略，正文自带时间戳和音轨引用不变。

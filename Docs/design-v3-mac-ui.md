# macOS 端 UI 改版（design-v3）：Auday 的窗口骨架 + TalkTuck iOS 首页的叙事语法

> 基线：`origin/main` @ `97138cc`（0.19.0）。分支 `codex/mac-ui-v3-20261224`。
> 截图见 `Docs/design-v3/`。

## 1. 参考与取舍

| 来源 | 借什么 | 不照搬什么 |
| --- | --- | --- |
| Auday Desktop（auday.cn/desktop） | 深炭黑窗口 + 内嵌圆角面板；侧栏 rail 分组（文字小标 + 图标行 + 底部服务卡）；衬线字标与大号衬线数字；胶囊控件 | 周日历条、24 小时柱、渐变「Daily reflection」主卡；紫粉渐变与紫色主色；纯暗色界面 |
| TalkTuck iOS（iPhone 端） | 首页语法：日期头 + 右侧柱状图入口 →「今日回顾」卡（一句提炼 + 像素风景）→「今天的足迹」时间线 →「录音 ›」；纸白 `#fff` / 墨黑 `#171614` / 浅灰 `#f4f3ef`；胶囊黑色主按钮；空态文案「开始录音，记录今天值得留住的时刻。」 | 手机单列纵向信息流（桌面端把「使用概览」与「模型与同步」并排到右列）；纯黑白单调色 |

所以：**外壳是 Auday 的（rail + 内嵌圆角面板 + 衬线），内容是 TalkTuck iOS 首页的（日期、今日回顾、像素风景、足迹时间线）**；明色 = 纸白墨黑，暗色 = 炭黑薄荷，跨端一致。

## 2. 窗口结构

```
┌ rail (226pt, 纸灰渐变 / 炭黑) ┐┌ 内嵌圆角面板（white / #111213，圆角 15，描边） ─────┐
│ ◉◉◉ 拖拽条                    ││ 概览页 或 录音库页（列表列 + 分隔线 + 阅读区）       │
│ [icon] TalkTuck (衬线字标)    ││                                                    │
│ 资料库                        ││                                                    │
│  概览 / 录音 / 收藏 / 回收站  ││                                                    │
│ ─────────────                 ││                                                    │
│ 模型与连接                    ││                                                    │
│  文本模型 / 语音模型           ││                                                    │
│  连接器                        ││                                                    │
│  iPhone 同步                   ││                                                    │
│ ─────────────                 ││                                                    │
│ 意见反馈 / 设置（底部固定）     ││                                                    │
└───────────────────────────────┘└────────────────────────────────────────────────────┘
```

- WindowGroup 改为 `.windowStyle(.hiddenTitleBar)`；rail 顶部 24pt `TalkTuckWindowDragArea` 负责圆角窗口拖拽。
- rail 底部固定「意见反馈 / 设置」两项（v3.5 起从「模型与连接」分组移到底部，上方用分隔线隔开）；v3.5 同时去掉了 rail 底部的「本地录音」服务卡（开始新录音入口保留在概览页右上角与录音库）。
- 原 `.toolbar` 里的「意见反馈」按钮移到 rail；「模型与连接」分组下所有菜单都在右侧面板内嵌显示，不再弹窗（见 3.3 / 3.4）。

## 3. 概览页（OverviewView.swift）—— TalkTuck iOS 首页的桌面版

1. **日期头**：衬线大号日期（Iowan Old Style 42pt，`M月d日`）+ 星期 + `‹ ›` 步进 + 「今天」胶囊（回到今天）；第二行是已录制统计（「今日已录制 20 分钟」/「当日已录制 …」/「今天还没有录音」）。右侧：搜索（⌘F，切到录音库并聚焦搜索框）、导入音频、开始新录音（胶囊主按钮）；v3.4 起去掉了日期旁的柱状图按钮，右列「使用概览」常驻显示。
2. **今日回顾卡**（`quiet` 底、22pt 圆角）：`sparkles` +「今日回顾」/「当日回顾」+ 右上 `arrow.up.right`；大号提炼标题（当天最新摘要的第一段纯文本，HTML 摘要先转纯文本；无摘要时「今天记录了 N 段声音」；空态「今天的足迹还没开始」/「这一天没有痕迹」）；「共 N 段录音 · 总时长 …」；整卡点击进入**每日回顾页**（第 3.5 节）；空态给「开始录音」主按钮。
   - 卡底是与 iPhone 同款的像素场景 `DailySceneView`（156pt 高、按卡片宽度裁切、2:1 画格不拉伸像素），场景由当天录音小时段按 iPhone `LittleTDailyScene.resolved` 确定性推导；与 iPhone 首页卡同一策略：不显影，只播放云、鸟、行人、水面等动态（减少动态 / 低电量 / 窗口不在前台时停帧）。空态叠「正在等待今天的第一段声音」胶囊。v3.3 起原来的自绘 `PixelHorizon` 已删除。
3. **今天的足迹**（当日为「当日足迹」）：标题 + 「共 N 段」+ 右侧「录音 ›」；时间线（9pt 墨点 + 竖直 connector + `HH:mm`、标题、摘要首句 / 正文首行≤80 字、时长、星标），点击打开该录音。当天没有记录时显示「开始录音，记录今天值得留住的时刻。」，并附「最近的足迹」（最近 5 条，带日期）。
4. **右列（338pt）**：
   - **使用概览**（近 7 天）：7 根圆头柱（今天用 `primaryFill`，其余有记录用 `accent` 55%，无记录用 `barIdle`），下方星期首字与汇总「近 7 天 · N 段录音 · 总时长」，空态「近 7 天 · 还没有录音」。
   - **模型与配置**（v3.4 信息面板，标题右侧「本机状态」）：5 行可点条目，每行 = 图标块 + 标题 + 单行状态说明 + 状态胶囊（绿=就绪/已启用/已配对，棕=进行中，橙=未配置/未下载）+ 右箭头，悬停浅底 + 指针：
     - 文本模型：云端已启用显示「服务商 · 模型」，本机已启用显示「本地 · Gemma 3 4B」等，否则「未配置 / 选择要用的文本模型」→ 文本模型页；
     - 转写模型：云端已启用显示「云端 · 百炼 API」等，本机显示「本地 · Qwen3-ASR」+ 已就绪 / 下载中 N% / 未下载 → 语音模型页；
     - 声纹配置：说明「识别不同说话人 · 仅本机」，状态跟随本地转写模型是否就绪 → 语音模型页；
     - 热词配置：已确认热词/替换条数（「N 个热词 · M 条替换」）或「未配置 / 识别时优先套用个人热词」→ 设置 · 个人热词；
     - iPhone 同步：已配对设备名（多台「X 等 N 台」）或「未配对 / 配对后自动同步」→ 侧栏 · iPhone 同步。
5. **默认日期**：今天有录音选今天；今天没有则选最近有录音的一天；点「今天」回今天。

### 3.1 侧栏每个菜单进去是什么

| 菜单 | 打开的内容 | 截图 |
| --- | --- | --- |
| 概览 | 本页（日期头 + 今日回顾 + 今天的足迹 + 右列） | `overview-light/dark.png` |
| 录音 | 录音库页：左列按天分组列表 + 右侧阅读区 | `library-light/dark.png` |
| 收藏 | 同录音库页，列表过滤为收藏 | `menus/favorites-light.png` |
| 回收站 | 全宽回收站：恢复录音 / 永久删除 | `menus/trash-light.png` |
| 文本模型 | 右侧内嵌，标题下三段胶囊 **本地模型 / 云端 API / 云端订阅**：本地为 Gemma 3 4B·12B 下载/启用/移除；云端 API 为 11 家按量计费服务商 Key 行（可展开选模型、存钥匙串、设当前文本模型）；云端订阅为 TalkTuck 账号/会员 + 8 个订阅套餐 Key 行 | `menus/text-model-local-light.png`、`text-model-api-light.png`、`text-model-api-expanded-light.png`、`text-model-subscription-light.png`、`text-model-local-dark.png` |
| 语音模型 | 右侧内嵌，同样三段胶囊：本地为 4 个语音组件（Paraformer / Qwen3-ASR / Silero VAD / Sortformer）；云端 API 为 百炼 API、Deepgram；云端订阅为 TalkTuck 账号/会员 + 百炼 Token Plan、小米 MiMo Token Plan、MiniMax M Plan | `menus/speech-model-local-light.png`、`speech-model-api-light.png`、`speech-model-subscription-light.png` |
| 连接器 | 右侧内嵌「连接器」：胶囊分节 **AI 访问 / 导出**。AI 访问 = 原「Agent 接入」（复制接入提示词、本机数据目录、打开数据目录 / 重新发布快照与数据边界说明）；导出 = 钉钉 / 飞书 / Notion 同步目标与连接卡（原「第三方账号」页） | `menus/connector-access-light.png`、`menus/connector-export-light.png` |
| iPhone 同步 | 右侧内嵌「iPhone 同步」：顶部设备卡（设备名、连接状态、暂停/开始接收与解除配对、已验证码内联、已同步录音 / 每日回顾 / 最近收到统计条）；下方左侧「同步内容」卡（录音与转写 / 声纹 / AI 总结 / 重点与照片 / 每日回顾五行开关卡片），右侧「配对 iPhone」卡（App Store 二维码与下载说明 + 三步配对）；两栏用 `Grid` 等高对齐，卡片底部齐平；有记录时才显示最近从 iPhone 同步的录音 | `menus/iphone-sync-light.png`、`iphone-sync-dark.png` |
| 意见反馈（侧栏底部） | 右侧内嵌「意见反馈」：问题描述 + 截图 + 日志开关，打开邮件 | `menus/feedback-light.png`、`feedback-dark.png` |
| 设置（侧栏底部） | 右侧内嵌设置：顶部横向分节胶囊（录音与转录 / 个人热词 / 本机资料 / 关于），与侧栏重复的「本地模型」「连接器」「iPhone 同步」已移除 | `menus/settings-light.png`、`settings-data-light.png`、`settings-dark.png` |

### 3.2 轻量优化（上一轮）

- 使用概览的 7 根柱子可点击：点某天直接切换左侧日期；hover 显示「M月d日 · 共 N 段 · 时长」；选中日加深。
- 今天的足迹行 hover 出浅灰圆角底 + 手型光标，可点感更明确。
- 今日回顾卡 hover 出细描边 + 手型光标，提示整卡可点。

### 3.3 第三轮迭代：改名、内嵌页与夜景

- **改名**：侧栏分组「录音」→「资料库」，条目「全部录音」→「录音」，「星标」→「收藏」；概览脚印右侧「全部录音 ›」→「录音 ›」；详情页星标按钮文案改为「收藏 / 取消收藏」；空态「暂无收藏录音」。英文对应 Library / Recordings·Recording / Favorites / Remove from favorites / No favorites yet / Show recordings。
- **模型与连接 4 个菜单内嵌**：`MainView` 增加 `UtilityPage`（models / accounts / feedback / settings），点击 rail 项在右侧圆角面板里直接渲染，移除原来的 3 个 `.sheet`（模型下载、账号、意见反馈）；rail 选中态与键盘焦点环统一走主题色 `.tint(TalkTuckTheme.accent)` 并关闭系统默认蓝色焦点环（`.focusEffectDisabled()`）。
- **内嵌设置**：`RecordingAppConfigurationView(embedded: true)`，去掉独立窗口的左侧栏与 920×632 固定尺寸，改为「设置」标题 + 横向分节胶囊 + 内容区（最大 860pt）；`查看语音模型` 也在内容区内联展开（`ASRModelSetupView(close:)`），不再弹 sheet。独立设置窗口（⌘,）仍保留原形态。
- **内嵌意见反馈**：`FeedbackMailView(embedded: true)`，去掉「关闭」按钮与 540pt 固定宽，输入框改为 14pt 圆角浅灰 `TextEditor`（隐藏系统白底），底部按钮使用主题胶囊样式。
- **视觉统一**：复选框、开关、下拉、焦点环在 `pageSurface` 与设置/反馈页统一 `.tint(TalkTuckTheme.accent)`，暗色下不再出现系统蓝。
- **暗色 PixelHorizon 夜景**：`colorScheme == .dark` 时画布切到夜景——深墨蓝天空 + 稀疏 16 颗星（随 tick 轻微闪烁）、薄荷色弯月 + 月晕、压暗的远/中/近山与条纹草地、两棵剪影松树、草地三粒萤火；空态仍为灰度铅笔稿。
- **概览右列吸顶**：概览页改为「固定日期头 + 左列滚动（今日回顾 / 今天的足迹）+ 右列独立滚动（使用概览 / 模型与同步）」，足迹再多，右列两张卡也不会被滚出视野。

## 4. 录音库页

- 左列 292pt（窄窗 254）：`全部录音 N` + 「选择」批量 + 状态筛选菜单（全部/已完成/待处理）；胶囊搜索框；分组筛选（控制尺寸收为 regular）+ 管理分组；「返回正在录音」胶囊（录音中查看其它内容时）；按天分组的 clip-link 列表（`RecordingLibraryRow` 重写：圆角图标块 + 标题 + 时间/时长 + 分组胶囊 + 匹配高亮 + 星标；选中=白卡描边；hover 浅底）。
- 回收站：隐藏列表列，整幅展示 `RecordingTrashView`。
- 阅读区保留 main 的全部能力：更新横幅、标题/元信息/星标、Agent onboarding 卡、录音 notices/进度、播放器与实时波形、摘要 DisclosureGroup、转写时间线、状态行、导出/更多菜单。

## 5. 主题 token（DesignSystem.swift）

| token | 明色 | 暗色 |
| --- | --- | --- |
| window | `#ffffff` | `#111213` |
| sidebarTop / Bottom | `#f7f6f2` / `#f1efe9` | `#202122` / `#191b1a` |
| surface | `#ffffff` | `#1d1f1e` |
| quiet / tabs | `#f4f3ef` / `#f1efe9` | `#171918` / `#161817` |
| ink / muted | `#171614` / `#71706b` | `#f4f4f1` / `#afb5b1` |
| border | `#e7e4de` | `#2e3230` |
| accent（强调/选中图标） | `#171614` | `#b8d8c4` |
| primaryFill / onPrimary | `#171614` / `#ffffff` | `#f4f3ef` / `#111213` |
| selection / highlight | `#e9e7e1` / `#e8f0ea` | `#2e322f` / `#26332e` |
| highlightInk / positive | `#2a5a41` | `#b8d8c4` |
| recording | `#bd2637` | `#ee8b8f` |

组件：`TalkTuckWordmark`、`TalkTuckWindowDragArea`、胶囊化 `TalkTuckPrimaryButtonStyle` / `TalkTuckSecondaryButtonStyle`、17pt 圆角 `TalkTuckCard`、胶囊 `TalkTuckSegmentedPicker`、`TalkTuckPageHeader` / `TalkTuckSettingRow` / `TalkTuckInfo` / `TalkTuckChoicePicker`（保留原名，设置与弹窗自动跟随新配色）。`AppTypography` 新增 `wordmark` / `displayNumber` / `displayTitle` / `displaySmall`（衬线用 Iowan Old Style，中文回退系统字体）。

## 6. 预览与验收

- `Tests/UIPreview.swift` 新增环境变量：`TALKTUCK_PREVIEW_PAGE=<1…46>`、`TALKTUCK_PREVIEW_APPEARANCE=light|dark`、`TALKTUCK_PREVIEW_SECTION=概览|全部|收藏|回收站`、`TALKTUCK_PREVIEW_UTILITY=models|accounts|feedback|settings`（在右侧内嵌对应菜单页）、`TALKTUCK_PREVIEW_SETTINGS_SECTION=recording|models|hotwords|lan|accounts|data|about`、`TALKTUCK_PREVIEW_WARM_OVERVIEW=1`（01 页用已种入演示录音的状态，看有数据的概览/夜景）、`TALKTUCK_PREVIEW_DETAIL_TAB=summary`（02 页直接打开 AI 总结）、`TALKTUCK_PREVIEW_VISUAL_TAB=mindmap`（AI 总结卡片默认显示脑图）、`TALKTUCK_PREVIEW_RECORD=audio-removed`（02 页选中演示录音「用户访谈复盘」，查看音频已删除样式）、`TALKTUCK_PREVIEW_LIST_COLLAPSED=1`（02 页初始收起录音列表）、`TALKTUCK_PREVIEW_SPEAKERS=1`（02 页初始打开查看说话人浮层）、`TALKTUCK_PREVIEW_IMAGE=poster|mindmap|photo`（02 页初始打开对应全窗口图片层）。
- 预览隔离：演示录音的日期相对「今天」生成（今天 10:00），这样概览页的今日回顾、今天的足迹与近 7 天柱状图在任意一天验收都有内容；预览的 `LANSyncChannel` 使用内存态 `LANSyncTrustStore`（并种入一台已配对 iPhone），不访问登录钥匙串。
- 构建：`zsh Scripts/preview-ui.zsh --build-only`；启动：`open -n --env TALKTUCK_PREVIEW_PAGE=2 --env TALKTUCK_PREVIEW_APPEARANCE=dark .build/TalkTuckAgentPreview.app`。
- 已验证页面：1 概览·首次使用、2 概览/录音库详情（含 AI 总结 / 信息图 / 脑图浮层 / 紧凑播放条 / 重点标记 / 照片 / 音频已删除样式）、3 星标、5 回收站、6/7 录音中、9 无麦克风、11 分析中、39 窄窗 1040；明/暗各一套。本次入库截图：`overview-light.png`、`overview-dark.png`、`overview-first-run-light.png`、`library-light.png`、`library-dark.png`、`recording-dark.png`，以及 3.21 的 `recording-summary-*.png` / `recording-transcript-*.png` / `recording-poster-sheet-*.png` / `recording-mindmap-sheet-*.png` 与 3.22 的 `recording-transcript-events-*.png` / `recording-transcript-photo-sheet.png` / `recording-marker-sheet.png` / `recording-transcript-removed-*.png` / `recording-removed-marker-sheet.png`。
- `python3 Scripts/check-localization.py`：PASS（含 AI 总结可视化与转写重点/照片 1370 literals / 1674 English entries）。

### 3.4 第四轮迭代：自适应宽度、模型页对齐 iPhone、设置去重

- **自适应宽度**：文本模型 / 语音模型 / 连接器 / 意见反馈 / 设置五个内嵌页都去掉了固定 `maxWidth`（原 760 / 720 / 640 / 860），标题、胶囊分节、卡片和分隔线一律按右侧面板宽度铺满，只保留 34pt 左右边距；窗口拉宽或进入全屏时内容跟着拉伸。
- **侧栏「模型与连接」**：入口变为 文本模型 / 语音模型 / 连接器 / 意见反馈 / 设置；文本模型与语音模型各带状态点（本机模型已就绪或已启用云端模型时不显示点）。
- **文本模型页**（`Sources/ModelSettingsView.swift` + `Sources/CloudModelCatalog.swift`）：
  - 本地模型：接入 `OptionalModelStore` 的真实下载（Gemma 3 4B / 12B，Hugging Face → ModelScope 回退、逐文件校验、进度与取消、启用/停用/移除、打开模型目录、Gemma 许可勾选）。
  - 云端 API：移植 iPhone 端 BYOK 清单的 11 家按量计费服务商（DeepSeek、阿里云百炼、智谱 GLM、MiniMax、Kimi、豆包、小米 MiMo、OpenAI、Anthropic、Meta、Gemini），每行可展开：模型下拉、API Key 输入（存到这台的登录钥匙串，身份与 iPhone `BYOKKey` 一致）、Key 前缀校验提示、设为当前文本模型 / 停用、前往服务商获取 Key。
  - 云端订阅：TalkTuck 账号/会员卡片（未登录先手机号登录，登录后显示会员状态、AI 点数、点数明细、月度/年度会员与点数包购买、恢复购买）+ 8 个订阅套餐专属 Key（百炼 Coding Plan / Token Plan、智谱 Coding Plan、MiniMax M Plan、Kimi Code、火山方舟 Coding Plan、小米 MiMo Token Plan、OpenCode Go）。
- **语音模型页**：同样三段胶囊。本地模型保留原 4 个组件的下载面板；云端 API 为百炼 API、Deepgram；云端订阅为 TalkTuck 账号/会员 + 百炼 Token Plan、小米 MiMo Token Plan、MiniMax M Plan（Key 存在 `com.xsg.talktuck.cloud-asr.<provider>`，与 iPhone `CloudASRCredentials` 同一身份，并按 iPhone 的前缀规则校验）。
- **云端订阅基础设施**：从 `codex/talktuck-membership-mac-20261116` 引入 `TalkTuckCloudClient`、`TalkTuckMembershipTransport`、`TalkTuckPurchaseClient`（StoreKit 2），并按 v3 主题重写 `TalkTuckMembershipPanel`。
- **设置去重**：内嵌设置只保留 录音与转录 / 个人热词 / iPhone 同步 / 本机资料 / 关于；「本地模型」由语音模型页的本地分节替代，「连接器」（AI 访问 + 导出）由侧栏同页替代。独立设置窗口（⌘,）同步使用这 5 个分节。
- **预览环境变量**：新增 `TALKTUCK_PREVIEW_UTILITY=textModels|speechModels|connectors|feedback|settings`、`TALKTUCK_PREVIEW_CONNECTOR_TAB=access|export`、`TALKTUCK_PREVIEW_MODEL_TAB=local|api|subscription`、`TALKTUCK_PREVIEW_EXPAND_PROVIDER=<provider id>`；预览进程里钥匙串读写自动切到内存存储，不会触发系统授权弹窗。

### 3.5 第五轮迭代（v3.3）：每日回顾页与 iPhone 同款像素场景

- **入口**：概览页「今日回顾 / 当日回顾」卡整卡点击 → `MainView.reviewDay` → 右侧面板铺满 `DailyReviewPage`（`Sources/DailyReviewView.swift`）；顶栏左侧「‹ 概览」胶囊返回（Esc 也可返回），中间「每日回顾」。侧栏切到其它资料库入口或从回顾页点来源跳转会清掉 `reviewDay`。
- **场景**：`Sources/DailySceneRenderer.swift` 从 iPhone `SceneRenderer / DailyLandscapes / SceneMotion / LittleTDailyScene` 原样移植（224×112 画格、9 级灰、抖动曝光、24 种场景、昼/暮/夜三色调、晴/雨）；`Sources/DailySceneView.swift` 是 `PixelSceneView` 的 macOS 版：详情页进入按 120ms 一步 0→8 级曝光显影（每天一次，`DailyReviewRitual` 存 `talktuck.daily.review.ritual.develop`，最多 90 天），显影完成后 125ms 一帧持续播放动态；`accessibilityReduceMotion`、低电量模式（`NSProcessInfoPowerStateDidChange`）、窗口 `scenePhase != .active`、滚出视野时停帧；去掉 iPhone 的 VoiceOver 判定、`onGeometryChange` 与触感反馈。
- **内容结构（与 iPhone `LittleTDailyReportView` 对齐，数据由当日 `MeetingRecord` 推导）**：像素场景（16pt 圆角，2.4 裁切）→ 衬线大号日期 + 星期 → epigraph「录制 X 分钟 · N 条录音 · N 项重点」（tracking 0.6）→ 总览标题（最新摘要的首段纯文本）+ 左侧 1pt 竖线导语（该摘要其余段落）→「待办」（当日录音里未完成的 `actionItems`：标题、负责人 · 截止日期、右侧「波形 + 时间」来源按钮）→ 提示（有未走完处理流程的录音时）→ 分章节要点：「重要事项」（带摘要的其余录音，标题 = 首段首句，正文 = 其余段落，不显示章节头）与「其他值得记住」（只有逐字稿的录音，标题 = 录音标题，正文 = 节选 96 字）；每项底部「波形 时间 查看录音 ›」来源按钮 → 跳转到录音库并选中该录音；暂无内容时「这次回顾暂无重点内容。」。
- **页脚「合上今天」**：分隔线 + 衬线「今天到这里。」+「明天继续。」+ 76pt 印章（日期 `MM.dd` +「已收好」、双线描边、旋转 -6°）；滚到视口内（`dailyReviewScroll` 坐标系，`minY < 视口高 - 120`）时首次落下：spring(0.36, 0.58) 从 1.42 倍 / -16° / 透明 → 1 / -6° / 0.92，每天一次（`talktuck.daily.review.ritual.seal`），减少动态时用 easeOut 0.2；盖印时给触控板 `.generic` 触感反馈；已看过的日子直接显示已盖印状态。
- **窗口 / 全屏适配**：回顾页铺满右侧面板，阅读列 `maxWidth 920` 居中、左右 34pt 边距；窄窗 1040 时场景随宽度等比缩放、日期标题用 `ViewThatFits` 换行；宽屏 / 全屏时阅读列居中不拉伸，顶栏始终吸顶。
- **数据整理**：`ReviewText`（`Sources/DailyReviewView.swift`）统一把库里保存的 HTML 摘要转成段落（`</p> / </h2> / </li> / <br>` 视为换行，去标签、解实体）并按 `。！？!?` 断句；概览卡标题与足迹摘要也改用同一套纯文本，修掉了用户真实数据里概览直接显示 `<h2>…` 标签的问题。
- **预览**：新增 `TALKTUCK_PREVIEW_REVIEW=1`（01 页直接打开今日回顾，并给演示数据补两条当天录音：带 HTML 摘要的「用户访谈复盘」与无摘要的「语音备忘」，共 3 条录音 / 4 项待办）、`TALKTUCK_PREVIEW_SIZE=WxH`（验收窄窗 / 宽屏）。演示录音「产品周会」的摘要改为 HTML 富文本，用来验证纯文本提取。
- **本地化**：新增 17 条英文（每日回顾、返回概览、待办、重要事项、其他值得记住、合上今天、今天到这里。、明天继续。、已收好等）。

### 3.6 第六轮迭代（v3.4）：使用概览常驻 +「模型与配置」信息面板

- 去掉日期头右侧的柱状图圆形按钮（与 `UsageBarsIcon`），`OverviewView` 不再有 `showingUsage` 状态，右列「使用概览」常驻。
- 「模型与同步」卡片改为「模型与配置」信息面板（`OverviewView.serviceCard / serviceRow`），数据来源：`CloudModelSettings.shared`、`SharedModelStores.optionalModels`、`state.speechModels`、`state.hotwords`（words/corrections）、`state.lanSyncChannel.trustedDevices`；`OverviewView` 回调由 `showModels / showSyncSettings` 变为 `showTextModels / showSpeechModels / showHotwords / showSyncSettings`，主窗口对应 `utility = .textModels / .speechModels` 与 `settingsSection = "hotwords" / "lan"`。
- 本地化新增 13 条英文；`python3 Scripts/check-localization.py` PASS（1330 literals / 1570 English entries）。

### 3.7 第七轮迭代（v3.5）：侧栏底部收纳意见反馈 / 设置，去掉「本地录音」服务卡

- `sidebarRail`：可滚动区只保留「资料库」（概览 / 录音 / 收藏 / 回收站）与「模型与连接」（文本模型 / 语音模型 / 连接器）；「意见反馈」「设置」移到 rail 底部固定区（分隔线之下），不在滚动区里。
- 去掉 rail 底部的 `recordServiceCard`（原「本地录音 · 就绪 · 开始新录音 / 正在录音 / 返回正在录音」卡片）；开始新录音仍可从概览页右上角「开始新录音」以及录音库页的「开始新录音」进入；录音进行中主窗口仍显示悬浮录音条 `MiniRecordingView(inline: true)`。

### 3.8 第八轮迭代（v3.6）：回顾标题 HTML 清洗加固与整卡点击

- `ReviewText`（`Sources/DailyReviewView.swift`）：支持二次转义摘要（`&lt;h2&gt;…`，解码后再清洗标签）、十进制/十六进制数字实体（`&#8217;` / `&#x2019;`）；标签正则只匹配真正的标签（`</?tag …>`、注释、DOCTYPE），不会误删「a < b 且 b > c」这类正文里的比较符号。概览回顾卡标题、足迹摘要、每日回顾页总览与章节共用同一套清洗。
- 概览「今日回顾」卡整卡点击：透明覆盖 `Button` 的 `Color.clear` 标签与按钮本身都加 `RoundedRectangle(cornerRadius: 22)` 的 `contentShape`，`onHover` 加状态去重避免 `NSCursor` push/pop 失衡；点卡片内容与场景区域都能进入 `DailyReviewPage`。
- `Tests/UIPreview.swift`：演示录音「用户访谈复盘」摘要改为二次转义 HTML，`TALKTUCK_PREVIEW_REVIEW=1` 回归验证标题与正文不露标签。
- `python3 Scripts/check-localization.py`：PASS（1327 canonical literals / 1570 English entries）。

### 3.9 第九轮迭代（v3.7）：先移除 TalkTuck 登录入口

- 文本模型 / 语音模型的「云端订阅」分节不再显示 TalkTuck 账号登录卡（手机号 + 验证码 + 隐私政策）与会员面板，直接以「订阅套餐专属 Key」列表开头；各订阅套餐仍按各家专属 Key 使用。
- 删除 `Sources/TalkTuckAccountPanel.swift`（登录表单视图）与 `Sources/TalkTuckMembershipPanel.swift`（会员 / 点数购买视图），以及 `ModelSettingsView.swift` 里的 `TalkTuckCloudAccountSection` 容器。
- 账号存储 `TalkTuckAccountStore`、恢复会话、录音库归属与热词同步等后台逻辑保持不变，方便后续需要时再接入界面。

### 3.10 第十轮迭代（v3.8）：回顾卡完整画面、整卡可点与保留所选日期

- **像素场景完整显示**：概览「今日/当日回顾」卡不再把 2:1 的像素画格压进固定 156pt 高度再按宽高比竖向裁切（此前宽卡片会把天空/地面裁掉一半，热气球、房屋等元素被切）；现在按 2:1 完整展示整幅场景，随左列宽度自适应（1440 窗约 752×376，窄窗约 500×250）。
- **整卡点击**：有内容时把整张卡作为 `Button`（内容本身就是 label），不再用透明覆盖按钮；点标题、摘要、场景任意位置都能进入 `DailyReviewPage`，保留 hover 描边与手型光标。
- **保留所选日期**：`OverviewView.selectedDay` 改为 `@Binding`，由 `MainView.overviewDay` 持有；从某一天的「每日回顾」返回概览仍停在那一天，不会跳回今天（首次进入或当天无记录时才自动选最近有记录的一天）。
- `python3 Scripts/check-localization.py`：PASS（1278 canonical literals / 1570 English entries）。

### 3.11 第十一轮迭代（v3.9）：限制概览回顾卡场景最大尺寸

- 场景最大显示尺寸限制为 520×260（2:1 不变形）；卡片宽度继续铺满左列，但窗口拉大/全屏时图片居中显示、两侧与底部保留卡片底色内边距（16pt），并加 16pt 圆角，不再随卡片宽度无限放大。
- 窄窗下仍随卡片宽度等比缩小（≈468×234），完整展示整幅像素场景。

### 3.12 第十二轮迭代（v3.10）：回顾卡场景全幅铺满，整体高度封顶 300

- 放弃居中 520×260 留边距的做法（图片与卡片底色分离显得奇怪）：像素场景重新铺满卡片整宽，紧贴左右与底边，随卡片圆角裁切，标题区与场景连成一张卡。
- 改用整体高度封顶：场景高度上限 300pt（卡片整高约 420pt）。左列宽于 600pt 时以等比取景比例控制高度（约 2.5:1，接近回顾详情页 2.4 的取景），窄窗仍保持 2:1 完整画面。
- 场景宽度保持弹性测量（不写死宽度），1164 窄窗下左列收窄时场景等比缩到约 493×246、整页不被撑宽裁切；1440 宽窗下约 752×300。

### 3.13 第十三轮迭代（v3.11）：回顾卡整卡限宽 600，图片与卡片同比例缩放

- 场景恢复严格 2:1 原始比例、完整展示不裁切（去掉宽窗 cropRatio 取景与高度测量逻辑）。
- 改为限制整张回顾卡最大宽度 600pt：图片与卡片背景始终同宽、同比例放大缩小，紧贴左右与底边；卡片整体高度随之封顶（宽窗约 420pt，窄窗随列宽等比缩小，1164 窗约 493×246 场景）。

### 3.14 第十四轮迭代（v3.12）：回顾卡整卡等比缩放，图片占比恒定

- 回顾卡改为「等比缩放的海报」：以 520pt 宽为基准设计，实际卡宽 = min(左列宽, 440pt)，标题字号、行距、内边距、圆角与 2:1 场景全部乘以同一缩放系数。
- 任何窗口宽度下，场景占卡片高度约 70%（与 iPhone 首页卡一致），不再出现「卡片缩小但标题字号不变、图片占比失衡」的问题；整卡高度封顶约 310pt。
- 场景仍为完整 2:1 不裁切，紧贴卡片左右与底边；左列宽度用 background GeometryReader 弹性测量，窄窗整卡等比缩小、不撑宽页面。

### 3.15 第十五轮迭代（v3.13）：回顾卡改为与足迹同宽的桌面横幅

- 用户反馈：限宽后的回顾卡右缘与「今天的足迹」对不齐，卡片右侧出现空白。
- 回顾卡改为铺满左列（与足迹同宽）的横幅式布局：左侧「今日回顾」标签 + 标题 + 录音统计，右侧 2:1 像素场景紧贴卡片右缘与上下边，不裁切、不悬浮。
- 整卡仍按同一系数等比缩放（基准 760pt 宽、场景 400×200）：宽窗整卡高约 200pt 封顶，窄窗等比缩小；标题字号、内边距、圆角随系数缩放。

### 3.16 第十六轮迭代（v3.14）：恢复上下布局，足迹与回顾卡同宽对齐

- 撤回 v3.13 的左右横幅尝试（用户要保持 iPhone 式「标题在上、场景在下」）。
- 回顾卡恢复 v3.12 的上下等比缩放布局（基准 520、上限 440、高约 310）。
- 「今天的足迹」同样限制最大宽度 440pt，与回顾卡左右缘完全对齐，消除回顾卡右侧的空白错位；窄窗两者同随左列宽度收缩。

### 3.17 第十七轮迭代（v3.15）：放大窗口时回顾场景横向拉伸铺满

- 回顾卡与足迹恢复铺满左列（同宽对齐），保持上下布局。
- 场景高度固定 240pt、保持 2:1 完整画面不裁切；宽度随左列宽度横向拉伸（scaleEffect x），放大窗口时图片横向变宽铺满卡片，不再停在固定 440 宽。
- 整卡高度恒定约 350pt，不随窗口拉高；窄窗拉伸系数趋近 1（接近原始 2:1）。

### 3.18 第十八轮迭代（v3.16）：修复放大后窗口无法缩小（场景宽度改为 GeometryReader 弹性）

- v3.15 用 @State 记录列宽再给场景写死 `frame(width:)`，导致左列最小宽度被撑大；窗口放大后再缩小时布局卡在旧宽度、整页被裁切（用户反馈「放大后无法缩小」）。
- 改为在 240pt 高的 GeometryReader 内按实际可用宽度横向拉伸场景（scaleEffect x），场景不保留固定布局宽度；放大/缩小自由，宽窗拉伸铺满、窄窗自动收窄，整卡与足迹始终同宽对齐。

### 3.19 第十九轮迭代（v3.17）：回顾场景按「标准尺寸 + 缩小等比 / 放大横向拉伸」规则响应窗口

- 定义标准尺寸 480×240（2:1，恰好对齐最窄窗口时左列宽度）。
- 可用宽度 < 480：整张场景按同一系数等比缩小（宽高同比、保持 2:1，不变形）。
- 可用宽度 >= 480：高度固定 240pt，宽度随卡片横向拉伸铺满（放大窗口图片只变宽、不变高）。
- 用 maxWidth 弹性容器 + background GeometryReader 测量宽度，不写死 frame 宽度，窗口放大/缩小都自由；整卡始终与「今天的足迹」同宽。

### 3.20 第二十轮迭代（v3.18）：修复「窗口缩小时图片没有等比缩小」

- 根因：`ReviewSceneBanner` 把 480×240 的像素场景直接放进 VStack 布局，固定 480 的 frame 产生最小宽度，把左列/卡片顶在至少约 480 宽，窗口缩小时 `availableWidth` 永远到不了 480 以下，等比缩小分支从未触发。
- 修复：外层改用无固有宽度的 `Color.clear`（`maxWidth: .infinity` + 计算高度）占位，像素场景放到 `.overlay` 里再 `scaleEffect`，不再参与宽度布局；宽度仍由 background GeometryReader 测量。
- 实测：1040 最小窗左列约 374 → 场景 374×187（2:1 等比缩小）；1164 窗约 500 → 500×240；1440 窗约 755 → 755×240 横向拉伸；1440→1040→1440 往返正常。

### 3.21 录音详情改成 iPhone 交互（转写 / AI 总结 + 信息图 / 脑图 + 紧凑播放条）

- **详情页结构**（`Sources/MeetingReadingView.swift` 重写）：普通录音详情页顶部是居中的双段胶囊「转写 [本机/云端] | AI 总结」（`result-tabs` / `result-tab-0` / `result-tab-2`，转写带来源角标：云端转写 = 绿，本机转写 = 灰）；正文在「逐字稿 / 转写（`RecordingCanvasView`）」与「AI 总结（`SummaryReadingView`）」间切换，底部固定 iPhone 风格的 `CompactPlaybackBar`。`state.isViewingRecording`（正在查看刚录完的录音）仍保留原来的 `RecordingTransportView + RecordingCanvasView`；切换选中录音、开始录制会回到「转写」。
- **AI 总结页**（`SummaryReadingView`）：有 `visualSummary` 时显示与 iPhone 同构的可视化面板 —— 标题「`<模型>` 总结」/「本机模型总结」+ 来源行（云端转写 / 正式逐字稿 / 本地预览）、只读模板胶囊（`template-chip`）、信息图 / 脑图切换卡片（`visual-tab-picture` / `visual-tab-mindmap`，`summary-visual-card`）、数字/结论/行动项/卡片/提示 5 种 section 的结构化正文与「本内容由 AI 生成，仅供参考。」；只有旧版同步摘要时用 `LegacySummaryReaderMac` 把 HTML / Markdown 解析成标题、圆点与段落；都没有时显示空状态 `summary-empty-state`（「暂无 AI 总结」+「转写完成后可生成 AI 总结」+ 在 iPhone 上生成后会同步到这里的说明）。Mac 端只读，不提供模板重选与重新生成。
- **信息图 / 脑图浮层**：点信息图封面 → `PosterSheetMac`（540×760 sheet，与 iPhone 海报同宽的 460pt 白纸海报，顶部悬浮关闭按钮、「信息图」胶囊和渐隐遮罩）；点脑图预览 → `ImageMindSheet`（880×640 sheet，`ImageMindLayout` 按 iPhone 的 NSFont 测量布局、Canvas 绘制曲线与节点，拖拽平移、捏合与 −/+ 按钮缩放 100%–300%、「全图」复位）；两个浮层 Esc 可关。
- **紧凑播放条**（`Sources/CompactPlaybackBar.swift`）：26pt 细声波可点拖 seek（`player-waveform`）；四个等宽控制：倍速循环 1× → 1.25× → 1.5× → 1.75× → 2× → 0.75×（`player-rate`）、后退 15 秒（`player-back-15`）、52pt 黑色圆形播放/暂停 + 下方当前时间（`player-toggle` / `player-position`）、前进 15 秒（`player-forward-15`）；多段录音时条上方出现分段 Picker。删除 `RecordingTransportView.swift` 的 `NativePlaybackBar` 与 `RecordingCanvasView` 里旧的摘要 DisclosureGroup。
- **模型与配色**：`Sources/VisualSummaryModels.swift` 移植 iPhone `VisualSummary` / `VisualTemplate`（22 个模板、未知值回退「一页纪要」）/ `ImageMind` / `RecordingMindMap`；`VisualSummaryView.swift`、`ImageMindView.swift` 为 Mac 视图。深色模式下模板 accent 向白色提亮 42%（`posterAccent(for:)`）保证正文标签/图标对比度；信息图海报固定白纸黑字（`PosterPaper`），不随窗口明暗变化。
- **LAN 同步扩展**（`LANSyncContract.swift` 两端同一份文件）：`LANSyncRecord` 新增可选 `summaryInfo`（`model` / `source` / `format`）、`visualSummary`、`mindMap`；`validate()` 要求信息图与脑图编码后各 ≤ 2MB，`summaryInfo` 的 model ≤128 字节 / source、format ≤64 字节；不带这些字段的旧客户端记录仍按原规则通过。iPhone `IPhoneLANSyncSnapshot` 把 `byokSummary`、`visualSummary`、`mindMap` 写入快照；Mac `MacLANSyncImporter.project` 落到 `MeetingRecord.visualSummary / mindMap / summaryModel / summarySource / summaryFormat`，`updateExisting` 只在 Mac 本地字段仍等于上次同步值时跟随手机更新（Mac 端只读）。iPhone 自动 LAN 同步在录音库变化后重发 metadata，Mac 直接合并新字段，不需要重传音频。
- **iPhone 工程**：`app/project.yml` 的 VoiceNotesWatch target 从 `Shared` 排除 `LANSyncContract.swift`、`LANSyncRPC.swift`、`LANSyncStaging.swift`、`LANSyncTransfer.swift`（手表不使用手机↔Mac 互传，且 `LANSyncContract` 现在引用 iOS 侧的 `VisualSummary` / `RecordingMindMap`），重新 `xcodegen generate`。
- **预览**：`TALKTUCK_PREVIEW_DETAIL_TAB=summary`（详情页直接打开 AI 总结）、`TALKTUCK_PREVIEW_VISUAL_TAB=mindmap`（卡片默认显示脑图）。演示录音「产品周会」补上 `summaryModel = deepseek-flash`、`summarySource = direct`、`transcriptOrigin = .remote` 和完整 `visualSummary`（3 个数字、3 组封面要点、5 个 section、4 个分支的脑图），并调用 `dismissAgentOnboarding()` 让预览不显示接入卡片。
- **验证**：预览 1440×900 明/暗与 1040×792 窄窗截图；实测切换「转写 / AI 总结」、切换「图片 / 脑图」、点开信息图并滚动、点开脑图并放大 / 全图 / 拖拽平移 / 关闭；`Scripts/test-mac-regressions.py`：52/55 通过，`lan-import` 含新增断言并 PASS（summaryInfo / visualSummary / mindMap 同步、手机更新后合并、超 2MB 拒绝、旧记录校验）；另 3 项既有 flake（`canonical-capture` / `progressive` / `seam-recovery`）整批并行时偶发失败，在全新 fixture 目录单独重跑均通过；`python3 Scripts/check-localization.py` PASS（1452 literals / 1747 English entries）。截图：`recording-summary-light.png`、`recording-summary-dark.png`、`recording-summary-mindmap-light.png`、`recording-summary-mindmap-dark.png`、`recording-transcript-light.png`、`recording-poster-sheet-light.png`、`recording-poster-sheet-scrolled-light.png`、`recording-mindmap-sheet-light.png`、`recording-mindmap-sheet-dark.png`、`recording-summary-narrow-dark.png`、`recording-transcript-narrow-dark.png`。

### 3.22 转写页加入重点标记与照片、音频已删除样式

- **移除「原始字幕与时间戳」**（`TranscriptTimelineView`）：详情页不再展示 SRT 原文；字幕仍可在「导出 → 字幕」中获得。
- **重点标记与照片**：`MeetingRecord` 新增 `recordingEvents: [MeetingRecordingEvent]`（`kind` 为 `highlight` / `photo`，`timeMs`；照片文件名固定为 `id.uuidString + ".jpg"`，存放在会议目录 `Photos/`）。`TranscriptEvents.grouped` 按时间把事件归到最近段落，`TranscriptEventsStrip` 在段落文字下方显示重点胶囊（`bookmark.fill` + 时间，点击 `state.seek` 跳到该时间播放）与 88pt 照片缩略图（`transcript-photo-<id>`，点击打开 `TranscriptPhotoSheetMac` 720×560 黑底大图浮层，Esc/关闭可关）；合并分组行把组内事件按时间合并展示，无分段正文时在全文下方兜底展示。
- **播放条重点列表**：`CompactPlaybackBar` 新增第 5 个等宽按钮「重点列表」（`player-marker-list`，右上角角标显示重点数量），打开 `RecordingHighlightsSheetMac`（`player-marker-sheet`，340 宽自适应高度；每行「重点 N」+ 时间，点击 seek 并关闭）。
- **音频已删除样式**：记录带 `audioRemoved = true`（iPhone 删除原音后同步来的文字记录）时，底部不再显示播放条，而是居中红色「音频已删除」（`TranscriptAudioRemovedFooter` / `audio-removed-footer`）；转写页右下角出现圆形重点列表浮动按钮（`removed-highlights-button`，带数量角标，仅有重点且存在分段时显示）。浮层里 `audioRemoved` 为真时顶部显示「音频已删除，仅定位文字」，点击某条重点滚动到最近段落并高亮 1.8 秒（`TranscriptEvents.nearestParagraphID` + `locateParagraph`），不再 seek；段落时间与段落文字按钮处于不可播放的静默状态。
- **LAN 同步协议**：`LANSyncRecord` 增加可选 `events: [LANSyncEvent]`（`id` / `kind` / `timeMs` / `photo?`）与 `audioRemoved: Bool?`；`transferFiles = audio + 照片事件` 作为统一收发顺序。照片作为 `LANSyncFile` 校验（单张 ≤ 16MB、最多 500 张、禁止带 timeline 字段、文件名不得与音频重复），事件最多 4000 个且 id 不重复；`audioRemoved == true` 时要求 `audio` 与 `entryPoint` 为空；不带新字段的旧记录仍按原规则通过。`LANSyncStaging` 与 `LANSyncTransfer` 改为按 `transferFiles` 分片/校验/发送。
- **iPhone 快照**：`IPhoneLANSyncSnapshot.syncableIDs` 不再排除 `audioRemovedAt != nil` 的录音；删除原音的录音快照不带任何音频（`audioRemoved = true`，`entryPoint = []`），只带文字、总结、重点与照片。`recordingEvents` 按时间排序写入 `events`；可用照片（`<eventID>.jpg`、普通文件、非符号链接、≤16MB）摘要后追加在音频文件之后；缺失或超限的照片事件直接跳过，不让整条记录同步失败。
- **Mac 导入器**：`prepare` 校验照片并落到 `Photos/<eventID>.jpg`（首次建档也支持 `audio` 为空、仅带照片或纯文字的 `audioRemoved` 记录）；`updateExisting` 接受照片文件（先校验、再补写缺失/哈希不一致的照片），并像其它字段一样只在本地仍等于上次同步值时合并 `recordingEvents` 与 `audioRemoved`；`canReuseAudio` 额外校验手机快照里的照片均已存在于 Mac 且哈希一致（新增照片会让复用返回 false，从而整包重发）；`verifyExisting` 在手机 `audio` 为空时跳过音频校验；手机后来删掉原音时允许从「有音频」合并为纯文字更新，但 Mac 保留自己的音频（`audioRemoved` 仍为 false，不报冲突）。
- **预览**：演示录音「产品周会」带 4 个重点（00:32 / 00:44 / 01:35 / 02:50）和 2 张照片（01:28 白板、02:40 便签，预览运行时用 `NSImage` 画成 JPEG 写入 `Photos/`）；新增演示录音「用户访谈复盘」（时长 06:42、`audioRemoved = true`、3 个重点 00:18 / 01:28 / 07:00 + 1 张照片）。`TALKTUCK_PREVIEW_RECORD=audio-removed` 时 02 页选中该录音，可直接预览音频已删除样式。
- **验证**：预览明/暗 1440×900 与 1040×792 窄窗实测通过——点重点胶囊 seek 到 00:32、重点列表点「重点 3」seek 到 01:35、照片浮层打开/关闭、音频已删除底栏与右下角浮动按钮、浮层点「重点 3」定位到第 3 段并高亮均正常；`python3 Scripts/check-localization.py` PASS（clean 树 1370 literals / 1674 English entries）；`Scripts/test-mac-regressions.py` 的 `lan-import` 新增断言：重点/照片首次同步、metadata-only 合并新重点、新增照片不能复用音频需重发、音频已删除记录首次建档、手机后来删音频保留 Mac 音频、非法合同拒绝（空音频无 `audioRemoved` / 照片缺文件 / 超 16MB / 重复事件 id）、旧记录兼容；全量回归 51 项一次通过，其余 4 项（修复后的 `lan-import` 与 `canonical-capture` / `progressive` / `seam-recovery` 三个既有偶发项）单独重跑均 PASS；iPhone `TalkTuckCommunity` generic iOS 构建通过。
- **截图**：`recording-transcript-events-light.png`、`recording-transcript-events-dark.png`、`recording-transcript-photo-sheet.png`、`recording-marker-sheet.png`、`recording-transcript-removed-light.png`、`recording-transcript-removed-dark.png`、`recording-transcript-removed-narrow.png`、`recording-removed-marker-sheet.png`。

### 3.23 录音详情工具栏收拢、列表可收起、「…」对齐 iPhone 与播放条再压矮

- **收起录音列表**（`Sources/TalkTuckApp.swift`）：`MainView` 新增 `libraryCollapsed`；`libraryPage` 收起时隐藏中间录音列表列与分隔线，详情阅读区自动铺满右侧整个面板。标题行最左侧新增 `sidebar.left` 按钮（`detail-toggle-library`，tooltip / 无障碍文案「收起录音列表 / 展开录音列表」，收起后图标用强调色）；没有选中录音、空筛选或缺麦克风时在详情顶部保留展开按钮（同一按钮），不会被困在收起态。
- **移除「继续录音」并合并标题栏**：`meetingToolbar` 重排为标题行 + 元数据行：`listToggleButton`、可编辑标题、铅笔、星标在左，`导出` 与 `…` 紧靠右上、与标题同一行；元数据与分组菜单另起一行、窄窗自动换行。删除原来的「继续录音」主按钮；仅在正文为空 / 状态失败 / 有待续音频时保留「开始转录 / 重新转录 / 继续转录」主按钮，忙时保留「开始新录音」。极窄窗口或超长标题下仍用 `ViewThatFits` 退回上下两行，操作仍靠右。原来单独占一行的操作按钮收进标题行，竖向高度直接让给转写正文。
- **「…」菜单按 iPhone `detailMenu` 分组重排**：`转写`（编辑全文 / 完成全文编辑、重新转写（本机）（正文为空显示「开始转录」、有待续音频显示「继续转录」）、转写版本 1（可恢复上一版时显示，打开已有的 `TranscriptComparison`）、进行中显示「取消分析 / 取消转录」）；`说话人`（有已识别的分段发言人时显示「查看说话人」）；`录音信息`（重命名标题、删除录音，destructive）；`录音`（保留 Mac 入口：开始新录音、恢复中断录音…）。移除旧菜单里与「导出」交付页重复的复制 / 导出 Markdown、TXT、SRT，以及导入音频、录音设置。iPhone 的「重新生成 AI 总结」「重新转写（云端）」「重新识别说话人」依赖 iPhone 的 summaryCenter、云端转写执行路径与声纹库，Mac 端暂无对应能力，暂不放入菜单。
- **查看说话人浮层**（新增 `Sources/SpeakerSummarySheetMac.swift`）：360 宽自适应高度的 sheet，列出当前录音每位发言人的名称与句数（「本录音共有 {0} 位发言人」「{0} 句」）；每行铅笔打开「修改名称」alert，调用 `AppState.renameSpeaker`（只影响本录音标签，空名称禁用保存）；标识符 `speaker-summary-sheet` / `speaker-summary-count` / `speaker-row-<id>` / `speaker-rename-<id>` / `speaker-sheet-close`。
- **紧凑播放条再压矮**（`Sources/CompactPlaybackBar.swift`）：声波 26 → 20pt；控制图标区高 40 → 30pt、图标 20 → 17pt；播放圆钮 52 → 42pt（图标 19 → 16pt、时间 12.5 → 11.5pt）；文字 10.5 → 10pt；纵向间距 5 → 3pt；条顶 padding 12 → 6、控制行顶 padding 10 → 4；`MeetingReadingView` 给播放条顶部留白 10 → 6（音频已删除底栏 10 → 8）。五个按钮（`player-rate` / `player-back-15` / `player-toggle` / `player-forward-15` / `player-marker-list`）、重点角标、`player-waveform` 与 `compact-player` 标识保持不变；整条高度约减少 33pt。
- **本地化**：`Resources/Localization/en.json` 新增「收起录音列表」「展开录音列表」「重新转写（本机）」「转写版本 1」「说话人」「查看说话人」「录音信息」「重命名标题」「删除录音」「本录音共有 {0} 位发言人」「{0} 句」「修改只影响这条录音的发言人标签。」「暂无已识别的说话人」；`python3 Scripts/check-localization.py` PASS（1580 canonical literals / 1902 English entries）。
- **预览**：新增 `TALKTUCK_PREVIEW_LIST_COLLAPSED=1`（02 页初始收起录音列表）与 `TALKTUCK_PREVIEW_SPEAKERS=1`（02 页初始打开查看说话人浮层）。
- **验证**：预览 1440×900 浅色 / 深色、1040×792 窄窗（列表展开与收起）截图；实测点击左上按钮收起与展开录音列表、展开「…」菜单核对分组与「查看说话人」、打开「查看说话人」浮层并点击铅笔弹出「修改名称」alert；`TALTTUCK_APP_ONLY=1 zsh Scripts/build.zsh` 构建成功；`Scripts/test-mac-regressions.py` 全量 52/55 通过，其余 3 项既有 flake（`canonical-capture` / `progressive` / `seam-recovery`）在全新 fixture 目录单独重跑均 PASS。截图：`recording-detail-toolbar-light.png`、`recording-detail-toolbar-dark.png`、`recording-detail-collapsed-light.png`、`recording-detail-collapsed-narrow.png`、`recording-speakers-sheet.png`。

### 3.24 悬浮播放条、图片查看层与更多菜单精简

- **播放条固定宽度悬浮**（`Sources/MeetingReadingView.swift`、`Sources/CompactPlaybackBar.swift`）：播放条从详情底部整行改为覆盖在内容上的底部居中浮层——`.overlay(alignment: .bottom)` 内 `maxWidth: 560`，两侧 20pt、距底 14pt；`CompactPlaybackBar` 去掉整行 `surface` 底，改为 `RoundedRectangle(cornerRadius: 22)` 卡片（`surface` 底 + 0.75pt `border` 描边 + 阴影），内容改为卡内顶部 10 / 底部 10 留白。宽窗固定 560pt，窄窗自动收窄到可用宽度；转写与 AI 总结滚动内容分别在底部预留 96pt / 112pt，滚动到底不被播放条遮挡。多段 Picker、声波与五个控制按钮的标识和行为保持不变。
- **统一全窗口图片查看层**（新增 `Sources/ImageLightbox.swift`）：`ImageLightboxCenter`（`@Published item`）+ `ImageLightboxOverlay` 覆盖整个主窗口，只显示 `Color.black.opacity(0.55)` 遮罩与图片内容，点击遮罩关闭，不显示外框、标题栏与关闭按钮，点击图片本身不关闭；通过 `.environmentObject` 注入主窗口，`SummaryVisualPanelMac` 与 `TranscriptTimelineView` 不再使用 `.sheet` 弹图片。
  - **信息图**（`PosterLightboxView`，`Sources/VisualSummaryView.swift`）：去掉灰色背景、顶部渐隐、关闭按钮与「信息图」胶囊，只保留 460pt 宽的 `PosterPageMac` 信息图本身（圆角白纸 + 阴影，可按窗口高度滚动）。
  - **脑图**（`ImageMindLightboxView` + `ImageMindSheet`，`Sources/ImageMindView.swift`）：去掉标题栏与关闭按钮，只保留 `TalkTuckTheme.surface` 圆角 18 的脑图画布（最大 920×640，随窗口收缩）与底部缩放/全图悬浮控件，拖拽平移、捏合/按钮缩放不变。
  - **照片**（`TranscriptPhotoLightboxView`，`Sources/TranscriptEventsView.swift`）：去掉黑色 720×560 窗口、顶部时间栏与关闭按钮，只显示按窗口自适应缩放的照片本身（圆角 10 + 阴影）；照片缺失时显示「照片文件不可用」。
- **「…」菜单精简**（`Sources/TalkTuckApp.swift`）：删除「录音信息」里的「重命名标题」，删除整个「录音」分组（「开始新录音」「恢复中断录音…」）；「录音信息」只剩 destructive 的「删除录音」。标题旁的铅笔重命名与转录中/空正文时的顶部主按钮不受影响。
- **预览**：新增 `TALKTUCK_PREVIEW_IMAGE=poster|mindmap|photo`（02 页 0.25s 后打开对应图片层；`poster` 建议配合 `TALKTUCK_PREVIEW_DETAIL_TAB=summary`，`mindmap` 建议再配合 `TALKTUCK_PREVIEW_VISUAL_TAB=mindmap`）。
- **验证**：预览 1440×900 浅色、1040×792 窄窗（列表展开）实测悬浮播放条居中且不溢出；预览 `poster` / `mindmap` / `photo` 浅色、poster / mindmap 深色截图核对；实测点击图片本身不关闭、点击遮罩关闭；点击 AI 总结卡片真实打开信息图、切到脑图后点击打开脑图、点击转写照片缩略图真实打开照片；展开「…」菜单只剩「转写 / 说话人 / 录音信息（删除录音）」分组；`python3 Scripts/check-localization.py` PASS（1593 canonical literals / 1919 English entries）；`TALTTUCK_APP_ONLY=1 zsh Scripts/build.zsh` 构建成功；`Scripts/test-mac-regressions.py` 全量 52/55 通过，其余 3 项既有 flake（`canonical-capture` / `progressive` / `seam-recovery`）在全新 fixture 目录单独重跑均 PASS。截图：`recording-detail-floating-player-light.png`、`recording-detail-floating-player-collapsed.png`、`recording-detail-floating-player-narrow.png`、`image-lightbox-poster-light.png`、`image-lightbox-mindmap-light.png`、`image-lightbox-photo-light.png`。

### 3.25 悬浮播放条再收窄、图片预览支持右键复制与存储

- **悬浮播放条再收窄**（`Sources/MeetingReadingView.swift`）：播放条最大宽度由 560 收窄到 460pt，仍保持底部居中悬浮、圆角卡片 + 描边 + 阴影与两侧 20pt 间距；宽窗固定 460pt，窄窗继续按可用宽度自动收缩，转写与 AI 总结底部预留的滚动留白不变。
- **图片预览右键操作**（`Sources/ImageLightbox.swift`）：新增 `.imagePreviewContextMenu` 与 `ImageLightboxExport`，右键菜单只在图片内容区域触发（点遮罩仍关闭）：
  - **复制图片**：写入 `NSPasteboard.general`。信息图通过 `ImageRenderer` 以 2x 渲染 460pt 宽的 `PosterPageMac`（加白色矩形底，导出 920×1472）；脑图按 `ImageMindLayout.bounds` 外加 32pt 留白紧凑裁切后以 2x 渲染（`ImageMindCanvas` + `TalkTuckTheme.surface` 圆角卡底 + 描边，遵循当前浅/深色外观，不包含缩放/全图控件）；照片直接复制原始 `NSImage`。
  - **存储图片…**：打开 `NSSavePanel` 并默认定位到「下载」目录；信息图 / 脑图保存 PNG（默认文件名「信息图.png」/「脑图.png」），照片按原文件格式与字节复制（默认「照片.jpg」，保留原扩展名），写入失败时用 `NSAlert` 提示「保存失败」；取消无副作用。
- **本地化**：`Resources/Localization/en.json` 新增「复制图片」「存储图片…」「照片」；`python3 Scripts/check-localization.py` PASS（1597 canonical literals / 1922 English entries）。
- **验证**：预览 1440×900 浅色 / 1040×792 窄窗（列表收起）核对 460pt 悬浮播放条居中且不溢出；预览 `poster` / `mindmap` / `photo` 右键菜单并实测复制：信息图 920×1472、脑图 992×764（浅色与深色均核对）、照片 640×480；实测「存储图片…」保存 `~/Downloads/信息图.png`（920×1472 PNG）与 `~/Downloads/照片.jpg`（640×480 原 JPEG）；`TALTTUCK_APP_ONLY` 隔离构建与打包（dmg / pkg）成功；`Scripts/test-mac-regressions.py` 全量 51/55，3 项既有偶发（`seam-recovery` / `progressive` / `canonical-capture`）在全新 fixture 目录单独重跑均 PASS，`agent-setup` 因隔离源目录位于 `/tmp` 符号链接导致路径断言失败、移到非符号链接目录单独重跑 PASS。截图：`recording-detail-floating-player-compact.png`、`image-lightbox-context-menu.png`。

### 3.29 每日回顾详情封面限高

- 每日回顾详情顶部的像素场景不再固定 2.4:1：在宽阅读列（最大 920pt 内容列，内宽约 852pt）下原来约 355pt 高，压住正文。
- 改为按可用宽度动态计算 `cropRatio = max(2.4, contentWidth / 260)`，封面高度最高 260pt；1440 宽窗约 852×260、1040 窄窗约 742×260，窄列仍保持不低于 2.4:1。仍是完整铺满宽度、按比例裁切取景，不拉伸像素。

### 3.30 概览今日回顾场景高度再压缩

- 回顾卡像素场景标准由 480×240 改为 **400×200**：宽于 400pt 时高度固定 200pt、宽度横向拉伸铺满（1440 窗约 755×200，1284 窗约 555×200）；窄于 400pt（1040 最小窗约 374）仍按 2:1 等比缩小到约 374×187。
- 整卡高度随之从约 350pt 降到约 310pt，「今天的足迹」露出更多首屏内容。

### 3.31 回顾卡标题与内边距收紧

- 概览「今日回顾」标题字号 26 → 22pt，与下方「今天的足迹」20pt 更协调；标题区纵向间距 8 → 6、上内边距 16 → 14、下内边距 14 → 12。
- 配合 200pt 场景，整卡高度约 298pt，比早期约 350pt 明显更低，首屏能露出更多足迹内容。

### 3.32 侧栏「第三方账号」改为「连接器」：AI 访问 + 导出

- **统一页签规范（`TalkTuckPageTabs`）**：`Sources/DesignSystem.swift` 新增页面级页签组件——等宽铺满面板、`tabs` 浅底 + 1pt 描边、选中项为墨黑（暗色骨白）实心胶囊 + 反白文字 + 轻微投影，未选中墨色 72% 透明、hover 加深；支持绿色状态徽标（「已启用」「已连接」）。`ModelSettingsPage`（文本模型 / 语音模型）与 `ConnectorsView` 共用，取代原来的小号浅底胶囊行。规范见 `Docs/mac-ui-guidelines.md`（AGENTS.md 已链接）；卡片内二级选择（钉钉 / 飞书 / Notion）仍用 `TalkTuckSegmentedPicker`。
- **信息架构**：侧栏「模型与连接」第三项由「第三方账号」改名「连接器」（symbol 仍为 `puzzlepiece.extension`，`UtilityPage.connectors`）。右侧内嵌页 `ConnectorsView`（新增 `Sources/ConnectorsView.swift`）沿用模型页外壳：标题 + 副标题 + `TalkTuckPageTabs` + 分隔线 + 滚动内容，内容占满面板宽度；分节为 **AI 访问**（原 Agent 接入）与 **导出**（原第三方账号同步），`MainView.connectorTab` 记住上次停留的分节。
- **AI 访问**：主卡「连接你的 AI 助手」= `sparkles` 图标块 + 说明 + 主按钮「复制接入提示词」（已复制状态与 `agentSetupIssue` 提示随行）；「本机数据目录」卡 = 路径等宽框 +「打开数据目录 / 重新发布快照」+ 读取范围说明 + `agentPublicationError`；底部 `TalkTuckInfo` 说明只读接入、不会自动录音、文字交给外部助手处理、原始音频保留在本机。
- **导出**：「同步到个人工作区」quiet 卡 = 说明 + 钉钉 / 飞书 / Notion 分段（`state.syncDestination`，限宽 360 左对齐）；下方沿用 `AccountConnectionPanel` 连接卡与「只在你点击同步后发送选定文字」说明。页头副标题统一为「把 TalkTuck 接到你的 AI 助手和常用工具，按需读取或导出文字内容。」；任一目标已连接时「导出」页签显示绿色「已连接」徽标。
- **设置去重**：设置页「Agent 与数据」改名「本机资料」，只保留「原始资料」目录卡，并给一行指引「让 AI 助手读取文字或把转录同步到钉钉、飞书、Notion，请在侧栏打开『连接器』」；原 Agent 提示词与数据目录卡移入连接器页，`RecordingAppConfigurationView` 不再引用 `AgentConnectionView`（录音详情的 onboarding 卡仍保留）。
- **弹窗兼容**：`ConnectionsView` 去掉 `embedded` 分支，仅保留给同步复核弹窗（`SyncReviewView`）与预览页使用；同步说明文案抽成 `ConnectionsView.infoText(for:)` 供连接器页复用。
- **预览与验证**：新增 `TALKTUCK_PREVIEW_CONNECTOR_TAB=access|export`；`TALKTUCK_PREVIEW_UTILITY=connectors` 直达连接器页。预览 1440×900 明/暗、1040×792 窄窗截图核对 AI 访问与导出两个分节。截图：`menus/connector-access-light.png`、`menus/connector-export-light.png`。

### 3.33 侧栏新增「iPhone 同步」：配对指引、同步状态与同步内容

- **信息架构**：侧栏「模型与连接」在「连接器」之后新增「iPhone 同步」（`UtilityPage.sync`，symbol `iphone`）；设置页去掉「iPhone 同步」分节（内嵌设置与独立设置窗口都只留 录音与转录 / 个人热词 / 本机资料 / 关于）。概览「模型与配置」的 iPhone 同步行与配对引导不再跳设置，直接打开侧栏同步页；该页最近同步录音点击后切回录音库打开详情。
- **版式**：页面只保留三块内容，避免首版信息堆叠：顶部一张设备卡（左 iPhone 图标 + 设备名/状态点，右「暂停接收 / 开始接收」与「解除配对」；验证码内联在卡内；底部细分隔线后是「已同步录音 / 每日回顾 / 最近收到」三等宽统计条）；下方双栏，左「同步内容」卡（录音与转写 / 声纹 / AI 总结 / 重点与照片 / 每日回顾五行等宽开关，底部小注钉在卡片底边），右「配对 iPhone」卡（App Store 二维码 + 下载说明 + 三步配对）；两栏用 `Grid` 放在同一行并让卡片在行内向下撑满（`SyncPanel`），左右卡片等高、底边对齐，不再出现左卡提前结束的空档；最近从 iPhone 同步仅在有记录时出现。窄窗（1040）由 `ViewThatFits` 退化为上下排列。
- **同步状态**：接收开关持久化到 `LANSyncPreferences.receiveEnabled`，暂停时停止查找与广播且重启 App 后仍保持；连接状态与当前提示（查找设备 / 连接中断 / 请核对两端验证码 / 已安全连接）、配对验证码与「验证码相同」确认；收到同步数据时设备卡统一显示小进度环 +「正在同步…」，约 2 秒无同步活动后再显示「录音已保存到本机。」等最终文案，避免多条录音连续提交时文字闪动。最近收到时间来自持久化的 `AppState.lanLastReceivedAt`。多台已配对设备时「解除配对」变为菜单逐个解除。
- **配对与下载**：配对卡现说明 iPhone 端如何获取 App：`CoreImage` 现场生成 App Store 页面（`https://apps.apple.com/cn/app/talktuck/id6833743118`）二维码，配「在 App Store 查看」链接与「用 iPhone 相机扫码，或在 App Store 搜索 TalkTuck」说明；下方三步：iPhone 打开 TalkTuck → 设置 → 同步到 Mac、两台设备连同一个 Wi-Fi 选择这台 Mac、核对 6 位验证码并点「验证码相同」。二维码在浅色/深色下均为白底圆角块，用 Vision 从截图解码验证得到正确 App Store 链接。
- **同步内容**（`Sources/LANSyncPreferences.swift`）：录音与转写、声纹、AI 总结、重点与照片、每日回顾五项都带开关。关闭「录音与转写」时接收端在 `canReuseAudio` 直接复用、跳过整条录音并移除本机此前的局域网同步副本，iPhone 端不会反复重传原音。接收写入前按选项裁剪 `LANSyncRecord` 与照片文件（`AppState.makeLANSyncReceiver`），关闭照片时 `canReuseAudio` 按裁剪后的记录核对，不会因照片未落盘反复重传原音；关闭每日回顾会清掉已同步来的回顾并跳过后续批次；关闭的内容在下次同步时从本机移除，重新开启再同步即可补齐。
- **最近从 iPhone 同步**：有记录时列出最近 5 条 `source == .iphone` 的录音（标题、日期、音频已删除 / 手机转录状态），点击打开详情；空态不再占一张卡片，由顶部统计条「0 条」承担。
- **本地化与验证**：`Resources/Localization/en.json` 补齐本页英文翻译；`python3 Scripts/check-localization.py` PASS；`Tests/LANImportSmoke.swift` 增加同步内容裁剪、关闭照片后的原音复用、重新开启后的补回与偏好重载断言并通过；预览 1440×900 浅色/深色与 1040×792 窄窗核对版式与二维码可解码，截图见 `menus/iphone-sync-light.png`、`menus/iphone-sync-dark.png`。

### 3.34 详情页标题完整显示、不再被截断

- **原因**：`Sources/TalkTuckApp.swift` 的 `meetingTitleFields` 一直使用单行 `TextField`，并给标题宽度硬限制在 `min(360, max(110, measured + 6))`；中文长标题超过约 360pt 后就被裁掉，右侧明明还有空白。
- **修复**：非编辑态改为可换行的 `Text`（`lineLimit(nil)` + `fixedSize(horizontal: false, vertical: true)`），长标题完整显示并自动换行；点击标题或铅笔进入编辑，编辑态 `TextField` 的宽度按实际显示字体（`Iowan Old Style 26`）测量并放宽，不再截断。标题行改为顶部对齐并给收起列表、铅笔和星标增加少量顶部内边距，换行时图标与首行对齐；空间不足时「导出 / …」由 `ViewThatFits` 自动落到下一行。切换录音时自动退出标题编辑态。
- **验证**：主仓实际预览构建（含 3.33 侧栏 iPhone 同步页）在 1440×900 浅色 / 深色、1040×800 窄窗下用长标题「技术经理岗面试与能源业务交流复盘总结」核对：1440 单行完整显示，1040 自动换成两行完整显示，无截断；实测点击标题与铅笔均可进入编辑并自动聚焦、输入中文、回车提交并同步更新左侧列表，切换其他录音后退出编辑。`zsh Scripts/preview-ui.zsh --build-only` 与 `python3 Scripts/check-localization.py` PASS。截图：`recording-detail-title-light.png`、`recording-detail-title-dark.png`、`recording-detail-title-narrow.png`。

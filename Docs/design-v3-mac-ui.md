# macOS 端 UI 改版（design-v3）：Auday Desktop 的骨架 + TalkTuck iOS 的语气

> 基线：`origin/main` @ `97138cc`（0.19.0）。分支 `codex/mac-ui-v3-20261224`。
> 截图见 `Docs/design-v3/`。

## 1. 参考与取舍

| 来源 | 借什么 | 不照搬什么 |
| --- | --- | --- |
| Auday Desktop（auday.cn/desktop） | 深炭黑窗口 + 内嵌圆角面板；侧栏 rail 分组（文字小标 + 图标行 + 底部服务卡）；衬线大号日期 + 一周日期条 + 24 小时柱；渐变「Daily reflection」主卡；胶囊控件 | 紫粉渐变与紫色主色；纯暗色界面 |
| TalkTuck iOS（recordai） | 纸白 `#fff` / 墨黑 `#171614` / 浅灰 `#f4f3ef`；胶囊黑色主按钮；像素插画（PixelBloom 五瓣花）；「今日回顾」叙事；大号日期 | 纯黑白单调色（暗色用薄荷 `#b8d8c4` 做强调） |

所以：**明色 = TalkTuck iOS 的纸白墨黑（跨端联动），暗色 = Auday 的炭黑薄荷**。两套共用同一套语义 token，随系统外观切换。

## 2. 窗口结构

```
┌ rail (226pt, 纸灰渐变 / 炭黑) ┐┌ 内嵌圆角面板（white / #111213，圆角 15，描边） ─────┐
│ ◉◉◉ 拖拽条                    ││ 概览页 或 录音库页（列表列 + 分隔线 + 阅读区）       │
│ [icon] TalkTuck (衬线字标)    ││                                                    │
│ 录音                          ││                                                    │
│  概览 / 全部录音 / 星标 / 回收站││                                                    │
│ ─────────────                 ││                                                    │
│ 模型与连接                    ││                                                    │
│  语音模型 / 第三方账号         ││                                                    │
│  意见反馈 / 设置               ││                                                    │
│ ┌ 本地录音 · 就绪 ─────────┐ ││                                                    │
│ │ ◉ 开始新录音              │ ││                                                    │
│ └──────────────────────────┘ ││                                                    │
└───────────────────────────────┘└────────────────────────────────────────────────────┘
```

- WindowGroup 改为 `.windowStyle(.hiddenTitleBar)`；rail 顶部 24pt `TalkTuckWindowDragArea` 负责圆角窗口拖拽。
- rail 底部「本地录音」服务卡对应 Auday 的 service status card：空闲时「开始新录音」；录音中其他页面查看时变「返回正在录音」；录音页内显示「正在录音」+ 计时（禁用）。
- 原 `.toolbar` 里的「意见反馈」按钮移到 rail 的「模型与连接」分组（`FeedbackMailView` sheet 不变）。

## 3. 概览页（OverviewView.swift）

1. **日期头**：衬线大号日期数字（Iowan Old Style 62pt）+ `2026年11月` + 星期 + 当天录音数 /「今天」；右侧搜索（⌘F，切到录音库并聚焦搜索框）、导入、开始新录音（胶囊主按钮）。
2. **一周日期条**：`< 五 18 … 四 24 >` 7 个圆角日期块，选中 = 墨黑/白块，有录音的日子带小圆点；默认选中今天（今天没有录音则选最近有录音的一天，并翻到所在周）；左右箭头按周翻页。
3. **24 小时柱**：当天每小时录音时长（8pt 圆头柱），0/6/12/18 刻度；空闲柱用 `barIdle`。
4. **回顾主卡**：渐变底（`heroStart → heroEnd`）+ 像素五瓣花 `PixelBloom`（Canvas + Bayer 4×4 抖动）；标题取当天最新摘要的首句，无摘要时「记录了 N 段录音」，空态「把重要的事，留在今天。」；按钮「查看回顾」「全部录音」。
5. **最近录音**（4 条，点击打开）+ **模型与同步**（语音识别 Qwen3-ASR 状态：已就绪 / 下载中 N% / 未下载；iPhone 同步：已配对 / 未配对，点击进设置）。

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

- `Tests/UIPreview.swift` 新增环境变量：`TALKTUCK_PREVIEW_PAGE=<1…45>`、`TALKTUCK_PREVIEW_APPEARANCE=light|dark`、`TALKTUCK_PREVIEW_SECTION=概览|全部|星标|回收站`。
- 构建：`zsh Scripts/preview-ui.zsh --build-only`；启动：`open -n --env TALKTUCK_PREVIEW_PAGE=2 --env TALKTUCK_PREVIEW_APPEARANCE=dark .build/TalkTuckAgentPreview.app`。
- 已验证页面：1 首次使用、2 详情、3 星标、5 回收站、6/7 录音中、9 无麦克风、11 分析中、39 窄窗 1040；明/暗各一套。
- `python3 Scripts/check-localization.py`：PASS（1205 literals / 1420 entries，新增 33 条英文）。
# TalkTuck macOS UI 规范

改 macOS 页面、布局、分节、按钮或弹窗前先读这份；视觉 token 与各轮改版细节见 `Docs/design-v3-mac-ui.md`，iPhone 端见 `recordai/Docs/ios-ui-guidelines.md`。

## 1. 视觉语言

- **明色**：纸白 / 墨黑 / 浅灰；**暗色**：石墨灰（不是纯黑）+ 薄荷强调色。
- 所有颜色走 `TalkTuckTheme`，字号/字重走 `AppTypography`，不要再写死新的十六进制色值。
- 强调与主操作统一用墨黑（暗色骨白）实心胶囊；成功 / 已启用用高饱和绿色 `activeBadge`，不能只靠颜色区分，必须同时有文字。

## 2. 内嵌页骨架

侧栏页面都渲染在右侧圆角面板内，统一结构：

1. 标题（23pt semibold）+ 一句说明（`AppTypography.secondary`、`muted` 色）；
2. **页面级页签**（如有多个分节）；
3. 1pt `border` 分隔线；
4. 可滚动内容：左右 34pt 边距、顶部 22pt、底部 34pt，卡片占满面板宽度（不要写死 `maxWidth`），窗口拉宽或全屏时跟着拉伸。

参考实现：`ModelSettingsPage`（`Sources/ModelSettingsView.swift`）、`ConnectorsView`（`Sources/ConnectorsView.swift`）。

## 3. 页面级页签（`TalkTuckPageTabs`）

用于同一页面内的顶层分节（文本模型 / 语音模型的「本地模型 · 云端 API · 云端订阅」、连接器的「AI 访问 · 导出」）：

- **等宽铺满**：每个页签 `maxWidth: .infinity`，外层浅灰 `tabs` 底 + 15pt 圆角 + 1pt `border`，内边距 4pt，页签间距 4pt。
- **选中态必须一眼可见**：整段实心 `primaryFill` 胶囊（明色墨黑、暗色骨白），文字与图标反色（`onPrimary`），14pt semibold，带轻微投影；未选中态用墨色 72% 透明度，hover 时加深并出浅底。
- 每个页签带 13pt 图标，图标 + 标题 + 可选状态徽标横排居中。
- **状态徽标**（「已启用」「已连接」等）：`activeBadge` 实心绿色胶囊 + 10pt bold 文字，挂在对应页签标题旁；不得只在卡片里写状态。
- 无障碍：选中项加 `.isSelected`，`accessibilityLabel` 拼上徽标文案，标识符沿用 `model-tab-<rawValue>` / `connector-tab-<rawValue>`。
- 禁止再用「小号浅底胶囊 + 左对齐」的临时 tab 行；新页面直接复用 `TalkTuckPageTabs`。

## 4. 卡片内二级选择（`TalkTuckSegmentedPicker`）

用于卡片内部的少数固定选项切换（例如导出目标「钉钉 / 飞书 / Notion」）：

- 浅灰 `tabs` 胶囊底，选中片用 `raised` 白/亮底 + 阴影，文字 semibold；
- 视觉重量低于页面级页签，宽度按内容限宽（约 360pt）左对齐，不铺满整页；
- 不要拿它替代页面级页签，也不要反过来用 `TalkTuckPageTabs` 做卡片里的表单选项。

## 5. 卡片、状态与操作

- 卡片：`TalkTuckCard`（17pt 圆角、`surface` 底、1pt `border`；`quiet: true` 用于说明块/分组引导），内边距 20pt、默认间距 16pt。
- 主操作每个可见区域最多一个，用 `TalkTuckPrimaryButtonStyle`；次级操作用 `TalkTuckSecondaryButtonStyle`；破坏性操作用红色文字 + 红调描边。
- 提示条统一用 `TalkTuckInfo`（普通 / `warning` / `success`），说明文字放 `muted` 色，不要另起一套提示样式。
- 图标块：44×44、12pt 圆角、强调色 8% 底 + 强调色图标，用于页面主卡标题。

## 6. 双语与验收

- 所有新增中文文案都必须补 `Resources/Localization/en.json`，跑 `python3 Scripts/check-localization.py` 必须 PASS。
- 布局改动用预览 App 截图核对：`zsh Scripts/preview-ui.zsh --build-only`，通过 `TALKTUCK_PREVIEW_UTILITY`、`TALKTUCK_PREVIEW_MODEL_TAB`、`TALKTUCK_PREVIEW_CONNECTOR_TAB` 等环境变量直达对应页面；至少看 1440×900 明/暗两套与 1040 窄窗。
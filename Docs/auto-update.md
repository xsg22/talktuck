# 应用内更新（全量 / 增量）

macOS 桌面端的「立即更新」在应用内完成下载、校验、替换与重启。日常版本优先走**增量更新**（只下载相对上一版变化的文件），遇到基准不匹配、增量包缺失或体积过大时自动退回**全量更新**（下载完整 DMG）。

## 整体流程

1. 客户端从 `https://talktuck.tech/version.json`（`https://xueshengguo.com/apps/talktuck/version.json` 同内容）读取可用版本。
2. 若 `delta.fromBuild` 等于当前构建号，且 `delta.size < full.size`，选择增量；否则选择全量。
3. 下载到临时目录，按 feed 中的 SHA-256 校验；失败不触碰现有应用。
4. 在当前 App 同目录克隆一份（APFS `cp -cR`，失败时退回 `ditto`），增量包逐个覆盖/删除文件，全量包挂载 DMG 后复制 App。
5. 校验新包版本号（`CFBundleShortVersionString` / `CFBundleVersion`）后重签：`codesign --force --sign -`，再用 `codesign --verify --deep --strict` 校验。
6. 拉起独立 shell helper，等当前进程退出后把旧包改名为 `<同目录>/.TalkTuck-<旧构建号>-replaced.app`，换入新包并 `open` 重启。
7. 任何一步失败：保留原应用，写 `~/Library/Application Support/TalkTuck/Update/last-result.json`，下次启动提示「更新未完成」。

更新日志：`~/Library/Application Support/TalkTuck/Update/last-update.log`。

## version.json 字段

旧字段 `version`、`build`、`tag`、`page`、`download` 保持不变；新增字段全部可选，旧客户端忽略：

```json
{
  "version": "2.6.0",
  "build": 2146,
  "tag": "v2.6.0-preview.2146",
  "page": "…",
  "download": "…/TalkTuck-2.6.0-arm64.pkg",
  "manifest": "…/TalkTuck-2.6.0-manifest.json",
  "delta": {
    "fromBuild": 2145,
    "url": "…/TalkTuck-2.6.0-delta-2145.zip",
    "size": 12345678,
    "sha256": "<64 位 hex>"
  },
  "full": {
    "url": "…/TalkTuck-2.6.0-arm64.dmg",
    "size": 194070780,
    "sha256": "<64 位 hex>"
  }
}
```

- `manifest`：当前版本的应用清单，下一版生成增量包时的输入。
- `delta`：仅当存在以线上上一版构建号为基准的增量包时出现；`fromBuild` 必须小于当前 `build`。
- `full`：完整 DMG 的地址、大小与 SHA-256，供全量更新与增量回退使用，均来自 GitHub Release 资产及其 `digest`。
- `download`、`manifest`、`delta.url`、`full.url` 全部指向 GitHub Release 直链；`version.json` 不写 `sources`，官网也不注入地区选路脚本。
- 这些字段每次部署都由 Release 资产重新推导，不沿用旧值；旧字段齐全但新增字段缺失的 feed 仍可用（客户端退回打开下载页或全量）。
- 客户端要求下载地址必须是 `https://`，且 `size > 0`、`sha256` 为 64 位 hex（比较时统一转小写）。

## 生成与发布

- `build.zsh` 在准备交付目录后生成 `dist/TalkTuck-<版本>-manifest.json`；`verify-release.zsh` 会用该清单核对 App 与清单一致（`TALKTUCK_SKIP_MANIFEST_VERIFY=1` 仅作为手动排障的跳过开关，正常发布与发布后核验不跳过）。
- `Scripts/prepare-update-delta.zsh --app <TalkTuck.app> --dist dist`：
  - 读取线上 `version.json` 得到上一版版本/构建号/标签和 `manifest` 地址；
  - 正常情况下只下载上一版 manifest 资产（约 0.7 MB）并校验其版本/构建号，不下载上一版 190 MB DMG；
  - 本地演练可传 `--previous-dmg <上一版 DMG>`、`--previous-app <上一版 TalkTuck.app>` 或 `TALKTUCK_PREVIOUS_DMG`：从真实上一版包现算基准清单，并在副本上额外完成应用 → 重签前核对清单 → 重签 → 校验（用于验证发布脚本与新客户端改动）；
  - 生成增量包（含 `fromTag`）和 `.sha256` 到临时目录，发布前验证：
    1. `update-delta.py verify-delta`：独立核对增量包的条目、删除列表和 zip 内容与新旧清单逐项一致，按增量重建的新清单必须等于当前应用清单；
    2. 提供真实上一版应用时：复制上一版真实 App 并应用增量包 → `update-delta.py verify` 按新清单逐项核对（必须在重签前：`codesign` 会重写主程序 Mach-O 的签名段，使 `TalkTuckApp` 字节与构建清单不同）→ `codesign --force --sign -` 重签 → `codesign --verify --deep --strict` → 校验构建号；
  - 增量包体积超过全量 DMG 的 50% 时丢弃增量包，本次只发全量更新；
  - 线上版本没有 `manifest` 资产（即引入更新器之前发布的旧版，客户端本身没有应用内更新入口）时直接按全量发布；下一次发布起 feed 带 `manifest`，自动生成增量包；
  - 无上一版、网络失败、清单不一致、重签或核对失败时打印原因并退出 0（不阻塞发布，按全量更新发布，绝不发布未经验证的增量包）。
- 预览版：`publish-preview-release.zsh` 先把 manifest 随四个基础资产一起创建 Release，再运行准备脚本并把通过验证的增量包及 `.sha256` 通过 `gh release upload` 追加，最后校验 Release 中增量包的 size/digest 与本地一致。
- CI（functional 通道）：build job 在 `build.zsh` 之后、`verify-release.zsh` 之前运行准备脚本，artifact 增加 manifest 与增量包（glob）；publish job 在 `nullglob` 下把实际存在的增量包加入 `gh release create`。
- 官网部署脚本 `deploy-talktuck-site.zsh` 从 Release JSON 的资产 `digest`/`size`/`url` 生成 `manifest`、`delta`、`full`，强制要求 Release 带 manifest 与全量 DMG 资产；首页下载链接与 `version.json` 顶层字段统一写 GitHub Release 直链（不写 `sources`），并在部署时清理首页历史遗留的 `data-talktuck-download-region` 地区选路脚本，最后从公网读回并断言校验。

## 阈值与回退

- 增量包 > 全量 DMG 的 50%：不发布增量，feed 无 `delta`，全部客户端走全量。
- 客户端拿到的 `delta.fromBuild` 与当前构建号不一致（跨版本、手动安装旧版）→ 全量。
- `delta.size >= full.size` → 全量。
- 下载校验失败、应用增量失败、重签失败 → 保留旧包，下次启动提示失败原因。
- 重签后 `--verify --deep --strict` 失败同样回退，不会让损坏的包替换正在使用的应用。

## 发布后核验

`Scripts/download-release-assets.py <tag> --destination <目录> --report <report.json>`：

- 四个基础资产 + `TalkTuck-<版本>-manifest.json` 必须存在，逐个校验 GitHub 资产 `digest`/`size` 与 `.sha256` sidecar；
- 若 Release 带 `TalkTuck-<版本>-delta-<fromBuild>.zip`，同时下载增量包与 sidecar，校验 zip 的 `delta.json`（`fromTag`、构建号、版本），再按 `fromTag` 拉取上一版 Release 元数据并下载上一版 DMG 到 `<目录>/previous/`，同样按 GitHub digest 校验；报告记录 `delta` 与 `previousRelease`。
- 无 manifest 或 delta 缺 `fromTag` 时直接失败（不静默跳过）。

`Scripts/verify-published-release.zsh <下载目录> <context.json> <fixture目录> <证据目录>`：

- 把下载到的 manifest 一并放入 `dist`，`verify-release.zsh` 正常执行清单校验（不再设置 `TALKTUCK_SKIP_MANIFEST_VERIFY`）；
- 若下载目录含增量包：把上一版 DMG 里的真实 App 复制出来，应用增量包，先按新 manifest 逐项核对（重签前），再 ad-hoc 重签并 `--deep --strict` 校验，确认版本/构建号，结果写入 `delta-verification.json` 并汇总进 `result.json` 的 `deltaVerification`；缺上一版 DMG、校验失败或不匹配时直接失败；
- 无增量包的发布记录 `present: false` 并跳过。

## 测试

- `python3 Scripts/test-update-delta.py`：清单/增量/`verify-delta`/路径安全/apply 单测。
- `Tests/AppUpdaterSmoke.swift`：通过 `Scripts/test-mac-regressions.py` 的 `app-updater` 项独立编译运行（Swift 侧选择策略、文件操作、结果读写）。
- `prepare-update-delta.zsh` 发布时用线上上一版 manifest 做清单级验证；本地演练传 `--previous-app`/`--previous-dmg` 会额外在真实上一版 App 上演练增量、重签与清单核对。

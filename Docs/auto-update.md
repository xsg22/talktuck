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
- 三个字段每次部署都由 Release 资产重新推导，不沿用旧值；旧字段齐全但新增字段缺失的 feed 仍可用（客户端退回打开下载页或全量）。
- 客户端要求 http(s) 之外一律拒绝，且 `size > 0`、`sha256` 为 64 位小写 hex。

### 国内 / 海外双来源 `sources`

配置了七牛后，`version.json` 顶层字段保持兼容（指向国内 CDN），同时增加 `sources`：

```json
{
  "download": "https://dl.talktuck.tech/releases/…/TalkTuck-2.7.0-arm64.pkg",
  "manifest": "https://dl.talktuck.tech/releases/…/TalkTuck-2.7.0-manifest.json",
  "delta": {"fromBuild": 2146, "url": "https://dl.talktuck.tech/…delta…", "size": 1, "sha256": "…"},
  "full": {"url": "https://dl.talktuck.tech/…dmg", "size": 1, "sha256": "…"},
  "sources": {
    "cn": {
      "download": "https://dl.talktuck.tech/…/TalkTuck-2.7.0-arm64.pkg",
      "manifest": "https://dl.talktuck.tech/…/TalkTuck-2.7.0-manifest.json",
      "delta": {"fromBuild": 2146, "url": "https://dl.talktuck.tech/…delta…", "size": 1, "sha256": "…"},
      "full": {"url": "https://dl.talktuck.tech/…dmg", "size": 1, "sha256": "…"}
    },
    "global": {
      "download": "https://github.com/xsg22/talktuck/releases/download/<tag>/TalkTuck-2.7.0-arm64.pkg",
      "manifest": "https://github.com/xsg22/talktuck/releases/download/<tag>/TalkTuck-2.7.0-manifest.json",
      "delta": {"fromBuild": 2146, "url": "https://github.com/…delta…", "size": 1, "sha256": "…"},
      "full": {"url": "https://github.com/…dmg", "size": 1, "sha256": "…"}
    }
  }
}
```

- `cn` 是七牛国内 CDN 地址，`global` 是 GitHub Release 地址；两边文件名、大小与 SHA-256 必须完全一致，部署脚本逐项校验。
- 不配置七牛（没有七牛映射）时不写 `sources`，保持旧版单一 GitHub 地址行为。
- **桌面端增量和全量更新如何区分**：不依赖 IP 库或 HEAD 延迟。客户端按系统地区与时区（大陆/港澳台优先 `cn`，其他优先 `global`）排列候选地址；下载时先试首选来源，若 HTTP 状态异常、下载失败、大小或 SHA-256 校验失败，清理半成品后自动回退另一来源。不用 HEAD 首包延迟抢快，因为海外源 HEAD 可能更快但大文件吞吐远低于国内 CDN。旧客户端仍只读顶层兼容字段（国内 CDN）。
- **官网下载如何区分**：首页 HTML 的 Mac `.pkg` 链接默认写国内 CDN 地址；部署脚本在每个语言首页注入 `data-talktuck-download-region` 小脚本。脚本读取同源 `/version.json` 的 `sources.cn.download` 与 `sources.global.download`，用不下载正文的 HEAD 请求（2 秒超时）只判断两个来源是否可达，再按浏览器时区选择：大陆/港澳台时区优先国内 CDN，其他时区优先海外源；首选不可达时回退另一个可达来源，脚本被禁用或两边都失败时保留默认国内地址。不比较 HEAD 延迟。无七牛配置时不注入该脚本。

## 清单（manifest）格式

由 `Scripts/update-delta.py manifest` 生成，随每个 Release 作为资产上传：

```json
{
  "schema": 1,
  "version": "2.6.0",
  "build": 2146,
  "files": [
    {"type": "file", "path": "Contents/Info.plist", "size": 1234, "sha256": "…", "mode": 420},
    {"type": "symlink", "path": "Contents/Resources/Engine/ASR/_internal/libmlx.dylib", "target": "mlx/lib/libmlx.dylib"}
  ]
}
```

- 排除 `Contents/_CodeSignature`（重签后必然变化）和 `.DS_Store`。
- `mode` 为权限位十进制值；`symlink` 记录目标路径，不跟随链接。
- 路径安全校验：拒绝 `..`、绝对路径、反斜杠、NUL 和 `_CodeSignature`。

## 增量包（delta）格式

`Scripts/update-delta.py delta` 对比线上上一版清单与当前 App 生成：

```
TalkTuck-<版本>-delta-<fromBuild>.zip
  delta.json
  files/<被修改或新增的文件相对路径>
```

`delta.json`：

```json
{
  "schema": 1,
  "fromVersion": "2.5.0",
  "fromBuild": 2145,
  "fromTag": "v2.5.0-preview.2145",
  "toVersion": "2.6.0",
  "toBuild": 2146,
  "files": [{"path": "…", "type": "file", "size": 1, "sha256": "…", "mode": 420}],
  "removed": ["…"]
}
```

- `fromTag` 是基准版本对应的 Git Release 标签，供发布后核验下载上一版 DMG 并实机演练增量包；客户端忽略该字段。
- 客户端应用增量包时只允许写入上述清单内的路径，逐文件校验大小、SHA-256 与权限；删除列表仅删除新清单中确实不存在的旧文件。
- 仅覆盖文件内容不足以让签名失效的处理：应用完文件后统一重签并 `--deep --strict` 校验。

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
- 官网部署脚本 `deploy-talktuck-site.zsh` 从 Release JSON 的资产 `digest`/`size`/`url` 生成 `manifest`、`delta`、`full`，强制要求 Release 带 manifest 与全量 DMG 资产，并对公网 `version.json` 做断言校验。
- 配了 `~/.config/talktuck/qiniu.env` 时，`deploy-talktuck-site.zsh` 在修改线上页面前会调用 `Scripts/qiniu-release.py upload`：把该 Release 的全部资产（DMG/PKG/manifest/增量包及 `.sha256`）按 `releases/<tag>/<文件名>` 上传到七牛云 Kodo 并逐个验证公网 HTTPS 可下载。随后官网首页写入国内 CDN 下载地址并注入地区选路脚本；`version.json` 顶层 `download`、`manifest`、`full.url`、`delta.url` 指向 `https://dl.talktuck.tech/...`，同时写入 `sources.cn`（国内 CDN）与 `sources.global`（GitHub Release）两套完整地址；`tag`、`page` 仍指向 GitHub Release，大小与 SHA-256 仍以 GitHub Release 资产摘要为准。部署后会从公网读回并断言 `sources` 两边地址、大小、SHA-256 全部一致。CDN 已有同字节对象时会跳过重复上传（有本地文件时按大小与七牛 ETag 校验，本地缺少资产时从 GitHub Release 下载到临时目录核验 SHA-256）；任何上传或校验失败都会在改线上页面前中止，不会把 feed 指到空对象。没有七牛配置时保持原来的 GitHub 直链逻辑（不写 `sources`、不注入官网脚本）。
- `prepare-update-delta.zsh` 读取线上 `version.json` 时，优先使用 `sources.global.manifest`（GitHub Release），失败后再按顶层 `manifest`、`sources.cn.manifest` 回退；避免 GitHub Actions 海外构建机无法稳定访问国内 CDN 时跳过增量包生成。
  - 七牛配置字段：`TALKTUCK_QINIU_ACCESS_KEY`、`TALKTUCK_QINIU_SECRET_KEY`、`TALKTUCK_QINIU_BUCKET=talktuck-releases`、`TALKTUCK_QINIU_CDN_BASE=https://dl.talktuck.tech`、`TALKTUCK_QINIU_UPLOAD_URL=https://up.qiniup.com`、`TALKTUCK_QINIU_PREFIX=releases`。凭据文件权限应为 `600`，不要入库。
  - `Scripts/qiniu-release.py plan --tag <tag> --release-json <release.json>` 只计算 CDN 地址映射，供 `deploy-talktuck-site.zsh --dry-run` 使用，不上传。
  - GitHub Actions 的 `publish` job 在创建 Release 后会尝试把同一批资产镜像到七牛（需要仓库 secrets `TALKTUCK_QINIU_ACCESS_KEY`、`TALKTUCK_QINIU_SECRET_KEY`；未配置时跳过）。该步骤失败不阻塞 GitHub Release；之后 `deploy-talktuck-site.zsh` 仍会强制上传或复用 CDN 上已校验通过的同字节对象，校验失败不会切换官网 feed。
  - 自定义域名 `dl.talktuck.tech` 已绑定七牛 CDN 并启用 HTTPS。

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

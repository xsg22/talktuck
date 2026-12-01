# AGENTS.md

给在本仓库动手的 Agent 读：构建环境、发布流程、以及踩过的坑。改代码前先看「构建环境」，发版前先看「发一个版本包括什么」。

## 项目速览

- macOS 客户端 TalkTuck：Swift 源码在 `Sources/`，打包脚本在 `Scripts/`，本地语音引擎是 PyInstaller 冻结的 Python 进程（`Native/QwenRuntime`）+ C++ 分词器（`Native/paraformer-live.cpp`）。
- 产物：`dist/TalkTuck-<version>-arm64.dmg` / `.pkg` 及对应 `.sha256`；App 内引擎在 `Contents/Resources/Engine/ASR`。
- `.vendor`、`.tools`、`.models`、`.build`、`dist` 不入库；新 checkout 需要重新准备或链接。

## 构建环境（硬约束）

1. **ASR 底座 Python 必须是独立发行版**（python.org / uv），且 `minos ≤ 14.0`。
   - Homebrew 的 `python@3.12` 按构建机系统编译（2026-12 实测 `minos 27.0 / sdk 27.0`，且引用 macOS 27 才导出的 `_dup3`）。PyInstaller 会把它的 `libpython` 原样打进 App，装到 macOS 27 以下就 `dlopen` 失败、worker 退出 255，用户看到「Qwen 语音定稿失败（代码 255）」。
   - 解析顺序：`ASR_BUILD_PYTHON` → `uv python find 3.12` → `python3.12`。`Scripts/build-qwen-runtime.py` 会拒绝 Homebrew 底座和越界 minos，直接中止构建。
2. **每个 App 产物都要过最低系统版本校验**：`/bin/zsh Scripts/check-minimum-system-version.zsh <TalkTuck.app>`。它会扫描 bundle 内全部 Mach-O（可执行、`.dylib`、`.so`），任何组件高于 `Info.plist` 的 `LSMinimumSystemVersion` 即失败。该检查已接进 `build.zsh` 和 `verify-release.zsh`，不要绕过。
3. Swift 统一按 `arm64-apple-macosx14.0` 编译；引擎侧 `mlx` 的 wheel 本身就是 `macosx_14_0_arm64`，14.0 是整条链路的硬地板。

## 发一个版本包括什么

按顺序做，任一步失败就停下修，不要带着失败产物往下走。

1. **定版本号**：改 `Resources/Info.plist`
   - `CFBundleShortVersionString`（如 `0.18.0`）
   - `CFBundleVersion`（构建号，逐次递增，如 `2134 → 2135`；历史 tag 的 `-preview.<构建号>` 用的就是这个数）
2. **准备依赖资产**：`.vendor/dws`、`.vendor/lark-cli`（脚本会校验 SHA256）、`.vendor/sherpa-runtime`、`.tools`；模型不打包，首次使用时由 App 下载。
3. **本地候选包**（不发布）：
   ```zsh
   zsh Scripts/release.zsh --candidate
   ```
   依次跑本地化检查、录音入口、UI 契约、Agent setup、服务命名空间、库管理回归，然后 `TALKTUCK_STAGE_ONLY=1` 构建、签名、出 DMG/PKG，最后 `Scripts/verify-release.zsh` 校验：签名（`codesign --deep --strict`）、arm64、内置 Python 与引擎存在、minos ≤ 14.0、DMG 校验和、DMG/PKG 与源 App 内容一致。
4. **正式发布前置**（会额外跑 UI 验收）：
   ```zsh
   zsh Scripts/release.zsh
   ```
   它比 `--candidate` 多了 `Scripts/check-ui-acceptance.py`，要求 45 个页面每个都有绑定当前源码与设计版本的截图与交互记录。
5. **实测包内引擎**：安装装好的包，用 App 真实导入音频跑一次；同时用包内 `qwen-asr` + 用户模型跑一次命令行推理。只在本机 `.build` 里跑通不算数，必须是**包内**引擎。
6. **验收证据**（functional 通道必需）：
   - 绑定文件 `Docs/design-v2/validation/functional-release-binding.json`（`evidenceRoot`、`runtimeInputs`、`embeddedAsrSha256`）
   - 证据 JSON：`import-e2e/result`、`data-regression`、`ui-contracts`、`candidate-package`、`bilingual-acceptance`
   - 附件：真实导入/分人/回放/校正/导出的截图、AX 记录、Markdown、SRT
   - 判定脚本 `python3 Scripts/check-functional-acceptance.py`；证据必须绑定**当前** `Sources` + `Resources` 摘要、运行时输入摘要、包内引擎 SHA、版本号。历史归档不能复用。
   - 当前状态：未更新证据时该门禁会直接失败（源码/运行时/版本/中英文四条不符），UI 门禁 0/45。发正式版前必须重跑。
7. **提交（发版提交分两笔，历史一直这么走）**：
   - `chore(release): bump Mac build to <版本> (<构建号>)`：`Resources/Info.plist` + 新建的发布说明
   - `docs: update Mac download to <版本> (<构建号>)`：README 顶部下载链接

   提交前按上层 `../AGENTS.md` 的脱敏约定过一遍 diff、新增文件和 commit 信息。
8. **写发布说明**（跟 bump 同一笔提交，不要等 tag 之后再补）：
   - 新建 `Docs/releases/<版本>-preview-<构建号>.md`：这次改了什么、验证到什么边界、签名状态。样例见 `0.18.0-preview-2134.md`、`0.17.3-preview-2120.md`。
   - 覆盖 `Docs/releases/functional-preview.md`：tag 推送通道的 CI 直接拿它当 GitHub Release 正文。这个文件现在标题还停在 0.17.3（2115），发版前必须改成本次版本和内容，否则线上发布说明是错的。
9. **更新下载入口（三处，漏一处就有人下到旧版）**：
   - **README 顶部第 9 行**：`下载 <版本>（<构建号>）功能验证版` 指向 release tag 页，后面跟 PKG 直链和 `.sha256` 直链。历史提交 `1320a45` 就是只动这一行。
   - **官网产品页** `https://xueshengguo.com/apps/talktuck/`：下载按钮和版本号文案。站点在阿里云 ECS，线上根目录 `/opt/xueshengguo/site-staging`，改动方式见 `~/.codex/skills/personal-site-ops`（本机目前没有站点源码 checkout，动手前先确认线上实际文件，别凭记忆改）。
   - 链接里的 tag 必须和实际发布出去的 tag 一致。当前发布脚本和 CI 只认 `v<版本>-functional.N`，历史 `v0.18.0-preview.<构建号>` 是旧通道的产物，照抄格式会推不出 release。
   - 链接指向的 tag 在 CI 跑完前会是 404，属正常，别以为写错了；CI 出包后再点一遍确认。
   - 顺带核对页面上的「macOS 14+」与 `LSMinimumSystemVersion` 一致。
10. **打标签并推送**：
    ```zsh
    zsh Scripts/publish-functional-release.zsh v0.18.0-functional.N
    ```
    脚本要求：工作区干净、标签匹配 `v<当前版本>-functional.<正整数>`（`N` 人工递增、不复用）、`check-functional-acceptance.py` 通过、同名标签必须指向同一提交。推送后由 CI 发布。
11. **GitHub 发布（两条通道，别混用）**：
    - **functional 通道** `v<版本>-functional.N`：由 CI 执行。`.github/workflows/build-release-assets.yml`，`runs-on: xcode-27`，tag 推送触发。流程：功能门禁 → 22 组回归 → `TALKTUCK_STAGE_ONLY=1` 构建 → `verify-release.zsh` → 上传 artifact → 下载后 `sha256sum -c` → `gh release create --prerelease`。`workflow_dispatch` + `publish_release=true` 是另一条手动通道，走 UI 门禁。
    - **preview 通道** `v<版本>-preview.<构建号>`：工作流只匹配 `*-functional.*`，所以这条不触发 CI，也不要求功能证据。既有做法（2129–2134 都是这样发的）是本地候选包 + 手动 `gh release create --prerelease`，正文用 `Docs/releases/<版本>-preview-<构建号>.md`。**这条通道只能标成预览，不能宣称通过功能验收。**
    - 两条通道的资产都是四个：`TalkTuck-<版本>-arm64.dmg`、`.dmg.sha256`、`.pkg`、`.pkg.sha256`。
    - 发布说明来源：functional 推送通道用 `Docs/releases/functional-preview.md`；preview 通道用对应的 `<版本>-preview-<构建号>.md`。
    - 不要用本地 `gh release create` 去冒充 functional 通道：会缺 CI 构建、回归和包校验证据。
12. **发布后核验（用真实下载的字节，不能拿本地包冒充）**：
    ```zsh
    python3 Scripts/download-release-assets.py v0.18.0-functional.N \
      --destination <下载目录> --report <report.json>
    zsh Scripts/verify-published-release.zsh <下载目录> <context.json> <fixture目录> <evidence目录>
    ```
    - 前者断言：tag 对应的 release 存在且非 draft、四个资产齐全、下载字节的大小和 `digest: sha256:` 与 GitHub 元数据一致。
    - 后者挂载下载来的 DMG 取 App，跑 `verify-release.zsh`、本地化测试，再用包内 `qwen-asr` 实跑英文与中英混合。
    - 最后人工点一遍 README 和官网的下载按钮，确认下到的是新包；确认完再对外说「可下载」。
13. **清理**：删过期的本地候选包；`/Applications` 里自动更新残留的 `.TalkTuck-<号>-replaced.app`（隐藏目录）可清；保留当前交付与一个回滚包。不要动用户的录音、模型和依赖缓存。

## 只给测试机、不发布

- 用第 3 步的候选包即可，产物在 `dist/`，App 在 `TALKTUCK_BUILD_APP_PATH` 指定处（默认 `.build/release-<version 去点>/TalkTuck.app`）。
- 当前签名是 ad-hoc、未公证。跨机器传输（AirDrop/浏览器）会带 quarantine，打开前需右键「打开」，或：
  ```zsh
  xattr -dr com.apple.quarantine /Applications/TalkTuck.app
  ```
- 装到别的机器前确认：Apple Silicon、macOS ≥ 14.0、包内引擎 minos 达标；首次使用要下模型（约 3.9 GB）。

## 已知坑

- **Homebrew Python 事故**：见上；`Scripts/build-qwen-runtime.py` 已加拦截，`Scripts/check-minimum-system-version.zsh` 兜底。
- **PyInstaller 布局会变**：独立发行版打出来是 `_internal/libpython3.12.dylib`，Homebrew 是 `Python.framework`。`verify-release.zsh` 已兼容两种布局，别再写死 framework 路径。
- **stamp 复用会掩盖换底座**：`build-qwen-runtime.py` 的 stamp 已纳入底座路径与 minos；换底座时若还复用旧产物，先删 `.build/qwen-runtime`。
- **`.build` 不存在时日志重定向失败**：`> .build/xxx.log` 之前先 `mkdir -p .build`。
- **`/Applications` 里的 `.TalkTuck-*-replaced.app`**：App 自动更新留下的隐藏副本，会让按名字查找应用的脚本出现歧义，必要时清理。
- **打包前工作区必须干净**：`publish-functional-release.zsh` 会检查 `git status --porcelain`。
- **别复用标签**：同名 tag 指向不同提交直接拒绝。
- **`Docs/releases/functional-preview.md` 是 CI 的 Release 正文**，容易忘：内容停在旧版本时，线上 Release 会写着上一个版本的功能。
- **README 与官网是两条下载入口**，只改一处会出现「仓库说新版本、官网还是旧包」的分裂状态。

## 不要做

- 不要用 Homebrew 的 Python 构建 sidecar，也不要在 `minos` 越界时「先发出去再说」。
- 不要把模型权重、依赖二进制、`.tools` / `.vendor` 提交进仓库。
- 不要在未校验的包上传/发布；不要用历史证据冒充当前版本验收。
- 不要用本地 `gh release create` 绕过 CI 发布，缺 CI 的构建与校验证据。
- 不要等 tag 推完再补发布说明和下载链接，Release 正文和用户看到的入口那一刻就定型了。
- 不要覆盖用户的录音数据；安装与测试不改 `~/Library/Application Support/TalkTuck` 里的既有内容（导入测试会产生新记录，测完自行删除）。

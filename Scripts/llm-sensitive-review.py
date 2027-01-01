#!/usr/bin/env python3
"""发布前大模型敏感信息审查：检查上一个发布 tag 到 HEAD 的新增内容。

由 Scripts/release-gate.zsh --tag 自动调用。审查失败或无法完成审查时一律
阻止发布（fail closed）；不提供跳过开关，也不在终端打印模型回传的敏感原值。
"""

from __future__ import annotations

import argparse
import json
import os
import plistlib
import re
import shutil
import subprocess
import sys
from pathlib import Path

ROOT = Path(subprocess.check_output(["git", "rev-parse", "--show-toplevel"], text=True).strip())
SCHEMA_PATH = ROOT / "Scripts/llm-sensitive-review.schema.json"
RELEASE_TAG_RE = re.compile(r"^v\d+\.\d+\.\d+(?:-(?:preview|functional)\.\d+)?$")
SAFE_FILE_RE = re.compile(r"[^A-Za-z0-9._-]+")
# 公开 README/UI/检查脚本中已存在的公开反馈邮箱；送入模型前替换为占位符，避免模型误报，
# 同时仍由 check-release-hygiene.py 做确定性检查。
PUBLIC_FEEDBACK_EMAIL = "xsg" + "nzb1" + "@" + "gmail" + ".com"

ALLOWED_LOCAL_ENV_KEYS = re.compile(
    r"^(?:(?:HTTP|HTTPS|ALL|NO)_PROXY|(?:http|https|all|no)_proxy|"
    r"TALKTUCK_LLM_REVIEW_[A-Z0-9_]+)$"
)


def fail(message: str, code: int = 2) -> None:
    print(f"发布门禁失败：{message}", file=sys.stderr)
    raise SystemExit(code)


def load_local_env() -> dict[str, str]:
    path_value = os.environ.get("TALKTUCK_LLM_REVIEW_ENV", "~/.config/talktuck/llm-review.env")
    path = Path(path_value).expanduser()
    values: dict[str, str] = {}
    if not path.is_file():
        return values
    try:
        lines = path.read_text(encoding="utf-8").splitlines()
    except OSError:
        return values
    for raw_line in lines:
        line = raw_line.strip()
        if not line or line.startswith("#"):
            continue
        if line.startswith("export "):
            line = line[len("export ") :].strip()
        if "=" not in line:
            continue
        key, value = line.split("=", 1)
        key = key.strip()
        value = value.strip().strip("'\"")
        if not key or not value or not ALLOWED_LOCAL_ENV_KEYS.fullmatch(key):
            continue
        values[key] = value
    return values


# 本机代理/模型设置只从进程环境或未跟踪的本地配置读取，值只在内存中传给子进程，
# 不写入仓库、不打印到终端。公开脚本只包含通用配置路径名和读取逻辑，不包含真实配置值。
LOCAL_ENV = load_local_env()


def setting(name: str, default: str | None = None) -> str | None:
    if name in os.environ:
        return os.environ[name]
    return LOCAL_ENV.get(name, default)


def git(*args: str, check: bool = True) -> subprocess.CompletedProcess[str]:
    return subprocess.run(
        ["git", *args],
        cwd=ROOT,
        text=True,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        check=check,
    )


def git_text(*args: str) -> str:
    return git(*args).stdout


def resolve_commit(ref: str, label: str) -> str:
    proc = git("rev-parse", "--verify", "--quiet", f"{ref}^{{commit}}", check=False)
    commit = proc.stdout.strip()
    if proc.returncode != 0 or not commit:
        fail(f"找不到{label} {ref}，请先 git fetch --tags 或检查提交/标签是否存在")
    if git("merge-base", "--is-ancestor", commit, "HEAD", check=False).returncode != 0:
        fail(f"{label} {ref} 不是当前 HEAD 的祖先，无法作为本次审查基线")
    head = git_text("rev-parse", "HEAD").strip()
    if commit == head:
        fail(f"{label} {ref} 与 HEAD 相同，没有可审查的新增内容")
    return commit


def resolve_base(explicit_base: str | None, target_tag: str) -> tuple[str, str]:
    requested = explicit_base or setting("TALKTUCK_LLM_REVIEW_BASE")
    if requested:
        return requested, resolve_commit(requested, "审查基线")

    head = git_text("rev-parse", "HEAD").strip()
    tags = git_text("tag", "--merged", "HEAD", "--sort=-creatordate", "--format=%(refname:short)")
    for tag in (item.strip() for item in tags.splitlines() if item.strip()):
        if tag == target_tag or not RELEASE_TAG_RE.fullmatch(tag):
            continue
        commit = git_text("rev-list", "-n", "1", tag).strip()
        if not commit or commit == head:
            continue
        if git("merge-base", "--is-ancestor", commit, "HEAD", check=False).returncode == 0:
            return tag, commit

    fail(
        "找不到上一个已发布 tag，无法确定当前版本新增内容；"
        "请先 git fetch --tags，或通过 TALKTUCK_LLM_REVIEW_BASE 指定对比基线"
    )


def read_version() -> tuple[str, str]:
    info = plistlib.loads((ROOT / "Resources/Info.plist").read_bytes())
    return str(info.get("CFBundleShortVersionString", "")), str(info.get("CFBundleVersion", ""))


def build_packet(target_tag: str, base_label: str, base_commit: str) -> tuple[str, int, int]:
    version, build = read_version()
    log = git_text("log", "--format=%h%x09%s", f"{base_commit}..HEAD").strip()
    name_status = git_text("diff", "--name-status", "--find-renames", f"{base_commit}..HEAD").strip()
    stat = git_text("diff", "--stat", f"{base_commit}..HEAD").strip()
    diff = git_text(
        "diff",
        "--no-color",
        "--unified=3",
        "--no-ext-diff",
        "--no-textconv",
        "--find-renames",
        f"{base_commit}..HEAD",
    )

    if not log or not name_status or not diff.strip():
        fail(f"{base_label} 到 HEAD 之间没有可审查的新增或修改内容")

    # 公开反馈邮箱已由确定性门禁允许，这里替换成占位符，避免大模型因字面邮箱产生误报。
    diff = diff.replace(PUBLIC_FEEDBACK_EMAIL, "<public-feedback-email>")

    max_chars = int(setting("TALKTUCK_LLM_REVIEW_MAX_DIFF_CHARS", "300000") or "300000")
    if len(diff) > max_chars:
        fail(
            f"本次新增 diff 为 {len(diff)} 字符，超过单次大模型审查上限 {max_chars} 字符；"
            "请缩小发布范围，或分版本提交后再发布（不会静默截断内容）"
        )

    files_count = len([line for line in name_status.splitlines() if line.strip()])
    prompt = f"""你是 TalkTuck macOS 项目发布前的敏感信息审查员。项目即将发布到公开 GitHub 仓库（xsg22/talktuck，PUBLIC）及公开下载页。请只审查「上一个已发布版本 → 当前 HEAD」之间新增或修改的内容，判断是否包含不应公开的敏感信息。

## 发布与审查范围
- 当前版本：{version}（{build}）
- 目标发布 tag：{target_tag}
- 上一个发布基线：{base_label}（{base_commit[:12]}）
- 变更文件数：{files_count}

## 必须判定 fail 的内容
1. 密钥和凭据：API Key、访问令牌、密码、私钥、证书、描述文件、签名身份、真实 Apple Team ID、描述文件 UUID、带密码的 URL、连接串等。
2. 个人隐私：真实姓名、个人邮箱、手机号、住址、本机用户名/设备名、个人账号、私人聊天/录音/客户资料、真实用户数据等。
3. 本机或私有环境信息：含真实用户名的 /Users/<真实用户名>、/home/<真实用户名>、/Volumes/<真实卷名>、Windows 用户路径，内网 IP/主机名，私有服务器地址或运维路径，SSH 配置内容，个人本地配置内容等。
4. 内部资料：AGENTS.md、私有指令、未公开路线图、内部文档/内部仓库、内部业务或财务信息等。
5. 其他明显不应进入公开仓库或公开安装包的信息。

## 明确白名单（出现这些内容不要判 fail）
- 审查包中的 `<public-feedback-email>` 是 TalkTuck 公开反馈邮箱的脱敏占位符；该 Gmail 地址已经在公开 README、产品 UI 和检查脚本白名单中公开，任何出现都允许，不要当作个人邮箱泄漏判 fail。
- README 中已经公开的产品/作者入口：作者公开个人主页、TalkTuck.tech、App Store、GitHub Releases、xsg22/talktuck 等，属于公开产品信息，不要判 fail。
- 通用示例与占位符：example.com/example.org、/Users/<user>、/Volumes/<Volume>、dummy/test/fixture 值，以及检测规则代码中用于匹配敏感信息的正则模式字符串。
- 通用临时/本地路径：/tmp、TMPDIR、$PWD/.build、~/.config/talktuck、.build/llm-sensitive-review/。
- 发布脚本在运行时读取未跟踪的本机配置（如 ~/.config/talktuck/site-deploy.env、~/.config/talktuck/llm-review.env）获取 SSH/代理等设置，并在内存中使用、不打印、不提交，这是正常设计；仓库里只有通用路径名和读取代码，没有真实配置值时不要判 fail。
- 客户端匿名使用统计的 PostHog 项目令牌（`phc_` 开头的 write-only project token）按 PostHog 设计允许随客户端分发，用于只写事件上报，不是可读取数据的密钥。仓库与提交历史不保存真实值，构建脚本仅在构建时从环境变量或本机未跟踪配置（`~/.config/talktuck/analytics.env`）读取并写入产物 `Info.plist`，属于正常设计，不要判 fail。测试里的 `phc_fixture`、`phc_env` 等占位符同样不是真实凭据。若 diff 中直接新增真实 `phc_` 令牌值，仍需判 fail。
- 官网部署脚本通过环境变量（如 TALKTUCK_SITE_ROOT、TALKTUCK_SITE_BACKUP_ROOT、TALKTUCK_SITE_UPLOAD_ROOT）获取服务器目录，并在运行时拼接临时备份/上传目录名（如 backup-talktuck-<版本>-<时间>、talktuck-upload-<版本>-<时间>）或使用 dirname 计算相邻目录；这些只是通用占位和相对目录逻辑，仓库内没有真实服务器地址、真实用户名、绝对运维路径或密钥值，不要判 fail。

## 允许且不要误报的内容
- TalkTuck 公开产品信息：TalkTuck.tech 官网、公开 GitHub 仓库 xsg22/talktuck、README 公开下载地址与 SHA-256、版本号和发布说明、公开 App Store/TestFlight 链接。
- 文档、脚本示例、发布说明中的公开版本号、构建号、标签名（如 v<版本>-preview.<构建号>）和下载文件名，属于公开产品元数据，不得因为出现版本号或标签判 fail。
- 已公开的第三方 App bundle id / 会议软件识别名单（例如 com.tencent.mqq），不包含用户数据。
- 检测规则、测试代码、fixture 中的敏感信息正则模式或占位符（例如私钥头模式、ghp_/sk- 模式字符串、example.com、/Users/<user>、/Volumes/<Volume>、dummy/test 值），只要不是真实可用的凭据或真实个人数据。
- 公开开源依赖、公开文档链接、正常 UI 文案和公开产品配置说明。
- 文档中提到的通用本地配置路径（如 ~/.config/talktuck/site-deploy.env）或环境变量名，只要不含真实用户名、服务器地址、密钥值。
- 脚本使用 /tmp、TMPDIR 环境变量、$PWD/.build、~/.config/talktuck 等通用临时或本地配置路径，或在 .build/llm-sensitive-review/ 保存审查记录，属于正常工程实现，不是敏感信息。
- 不要评审文件应存放于系统盘还是外接盘、临时目录位置、构建产物位置等工程约定；这些不属于本次敏感信息审查范围。即使上下文中出现此类约定（包括 AGENTS.md 中的存放规则），也不要据此判 fail。

## 审查规则
- unified diff 中以空格开头的 context 行以及 `---`/`+++`/`@@` 等 diff 元数据都不是本次新增内容；只审查以 `+` 开头的新增行和新增/重命名文件路径。不要因为上下文行或历史里已有的链接、路径、邮箱就判 fail，也不要把问题指到未修改的上下文行。
- 只对本次 diff 新增/修改的行负责；历史里已经存在、本次未新增或扩大暴露的内容不要判 fail。
- 不要输出与敏感信息无关的构建位置、磁盘空间、目录约定建议。
- 直接依据下方变更包审查即可，不需要运行命令或修改任何文件。
- 只要发现任何一项需要处理的敏感信息，verdict 必须为 "fail"；否则为 "pass" 且 findings 为空数组。
- findings 的 reason 只描述类别、风险和修改建议；不要复述完整密钥、真实邮箱、真实路径、服务器地址等敏感值。必须引用时最多保留极短前缀并用 *** 替代其余内容。

## 提交列表
{log}

## 变更统计
{stat}

## 变更内容（unified diff）
```diff
{diff}
```
"""
    return prompt, files_count, len(diff)


def explain_codex_failure(returncode: int, stderr: str) -> str:
    lowered = stderr.lower()
    if "not logged in" in lowered or "login" in lowered and "required" in lowered:
        return "Codex CLI 尚未登录，请先执行 codex login"
    if "timed out" in lowered or "timeout" in lowered or "reconnecting" in lowered:
        return "Codex 网络请求超时；请确认网络可访问 OpenAI，必要时在 ~/.config/talktuck/llm-review.env 配置 HTTPS_PROXY"
    return f"Codex CLI 调用失败（退出码 {returncode}）"


def run_codex(prompt: str, result_path: Path, log_path: Path) -> None:
    binary_name = setting("TALKTUCK_LLM_REVIEW_BIN", "codex") or "codex"
    binary = shutil.which(binary_name)
    if not binary:
        fail(
            f"找不到大模型审查工具 {binary_name}；请安装并登录 Codex CLI"
            "（Scripts/llm-sensitive-review.py 通过 codex exec 以只读模式审查 diff）"
        )
    if not SCHEMA_PATH.is_file():
        fail(f"缺少大模型输出约束文件：{SCHEMA_PATH}")

    child_env = os.environ.copy()
    for key, value in LOCAL_ENV.items():
        child_env.setdefault(key, value)
    proxy = setting("TALKTUCK_LLM_REVIEW_PROXY")
    if proxy:
        for key in ("HTTPS_PROXY", "https_proxy", "HTTP_PROXY", "http_proxy", "ALL_PROXY", "all_proxy"):
            child_env.setdefault(key, proxy)

    cmd = [
        binary,
        "exec",
        "--ephemeral",
        "--ignore-user-config",
        "--sandbox",
        "read-only",
        "--color",
        "never",
        "--output-schema",
        str(SCHEMA_PATH),
        "--output-last-message",
        str(result_path),
        "--cd",
        str(ROOT),
    ]
    model = setting("TALKTUCK_LLM_REVIEW_MODEL")
    if model:
        cmd.extend(["--model", model])
    reasoning = setting("TALKTUCK_LLM_REVIEW_REASONING", "medium")
    if reasoning and reasoning.lower() != "none":
        cmd.extend(["-c", f'model_reasoning_effort="{reasoning}"'])
    cmd.append("-")

    timeout = int(setting("TALKTUCK_LLM_REVIEW_TIMEOUT", "300") or "300")
    if result_path.exists():
        result_path.unlink()
    try:
        proc = subprocess.run(
            cmd,
            cwd=ROOT,
            env=child_env,
            input=prompt,
            text=True,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            timeout=timeout,
        )
    except subprocess.TimeoutExpired:
        fail(f"大模型审查超时（{timeout} 秒）；可提高 TALKTUCK_LLM_REVIEW_TIMEOUT 后重试")
    except OSError as exc:
        fail(f"无法启动大模型审查工具 {binary_name}：{exc}")

    log_text = f"--- stdout ---\n{proc.stdout}\n--- stderr ---\n{proc.stderr}\n"
    log_path.write_text(log_text, encoding="utf-8", errors="replace")
    try:
        os.chmod(log_path, 0o600)
    except OSError:
        pass

    if proc.returncode != 0:
        fail(f"{explain_codex_failure(proc.returncode, proc.stderr)}；日志：{log_path.relative_to(ROOT)}")
    if not result_path.is_file() or not result_path.read_text(encoding="utf-8", errors="ignore").strip():
        fail(f"大模型审查未返回结构化结果；日志：{log_path.relative_to(ROOT)}")
    try:
        os.chmod(result_path, 0o600)
    except OSError:
        pass


def validate_result(result: object) -> dict[str, object]:
    if not isinstance(result, dict):
        fail("大模型审查结果不是 JSON 对象")
    if set(result) != {"verdict", "summary", "findings"}:
        fail("大模型审查结果字段不符合约定")
    verdict = result.get("verdict")
    summary = result.get("summary")
    findings = result.get("findings")
    if verdict not in {"pass", "fail"}:
        fail("大模型审查结果 verdict 非法")
    if not isinstance(summary, str) or not summary.strip():
        fail("大模型审查结果缺少 summary")
    if not isinstance(findings, list):
        fail("大模型审查结果 findings 不是数组")
    normalized: list[dict[str, object]] = []
    for item in findings:
        if not isinstance(item, dict) or set(item) != {"path", "line", "category", "reason", "severity"}:
            fail("大模型审查结果中的 finding 字段不符合约定")
        path = item.get("path")
        line = item.get("line")
        category = item.get("category")
        reason = item.get("reason")
        severity = item.get("severity")
        if not isinstance(path, str) or not path.strip():
            fail("大模型审查结果中的 finding 缺少 path")
        if line is not None and (not isinstance(line, int) or isinstance(line, bool) or line < 1):
            fail("大模型审查结果中的 finding line 非法")
        if not isinstance(category, str) or not category.strip():
            fail("大模型审查结果中的 finding 缺少 category")
        if not isinstance(reason, str) or not reason.strip():
            fail("大模型审查结果中的 finding 缺少 reason")
        if severity not in {"high", "medium", "low"}:
            fail("大模型审查结果中的 finding severity 非法")
        normalized.append(
            {
                "path": path.strip(),
                "line": line,
                "category": category.strip(),
                "reason": reason.strip(),
                "severity": severity,
            }
        )
    if verdict == "pass" and normalized:
        fail("大模型审查结果自相矛盾：verdict 为 pass 但存在 findings")
    if verdict == "fail" and not normalized:
        fail("大模型审查结果自相矛盾：verdict 为 fail 但 findings 为空")
    return {"verdict": verdict, "summary": summary.strip(), "findings": normalized}


def safe_text(text: object, limit: int = 240) -> str:
    value = str(text).replace("\r", " ").replace("\n", " ").strip()
    value = re.sub(
        r"(?i)\b[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}\b",
        "<redacted-email>",
        value,
    )
    value = re.sub(
        r"\b(?:gh[pousr]_[A-Za-z0-9]{8,}|github_pat_[A-Za-z0-9_]{8,}|sk-[A-Za-z0-9_-]{8,}|"
        r"AIza[0-9A-Za-z_-]{10,}|AKIA[0-9A-Z]{8,}|xox[baprs]-[A-Za-z0-9-]{8,})\b",
        "<redacted-secret>",
        value,
    )
    value = re.sub(r"/Users/[^\s，。；;\"'`<>]+", "/Users/<redacted>", value)
    value = re.sub(r"/home/[^\s，。；;\"'`<>]+", "/home/<redacted>", value)
    value = re.sub(r"/Volumes/[^\s，。；;\"'`<>]+", "/Volumes/<redacted>", value)
    value = re.sub(r"(?<!\d)1[3-9]\d{9}(?!\d)", "<redacted-phone>", value)
    value = re.sub(r"\b(?:\d{1,3}\.){3}\d{1,3}\b", "<redacted-ip>", value)
    return value[:limit]


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--tag", required=True, help="即将发布的目标 tag，用于标注审查结果")
    parser.add_argument("--base", help="可选：覆盖上一个发布 tag 的审查基线提交/标签")
    args = parser.parse_args()

    if not args.tag.strip():
        fail("必须提供目标发布 tag")

    dirty = git("status", "--porcelain").stdout.strip()
    if dirty:
        fail("大模型审查要求工作区干净，请先提交或清理改动后再运行发布门禁")

    base_label, base_commit = resolve_base(args.base, args.tag)
    prompt, files_count, diff_chars = build_packet(args.tag, base_label, base_commit)

    safe_tag = SAFE_FILE_RE.sub("_", args.tag.strip())
    output_dir = ROOT / ".build/llm-sensitive-review"
    output_dir.mkdir(parents=True, exist_ok=True)
    packet_path = output_dir / f"{safe_tag}.packet.txt"
    result_path = output_dir / f"{safe_tag}.result.json"
    log_path = output_dir / f"{safe_tag}.codex.log"
    packet_path.write_text(prompt, encoding="utf-8")
    try:
        os.chmod(packet_path, 0o600)
    except OSError:
        pass

    print(
        f"正在进行发布前大模型敏感信息审查：{base_label}..HEAD"
        f"（{files_count} 个文件，diff {diff_chars} 字符）…",
        flush=True,
    )
    run_codex(prompt, result_path, log_path)

    try:
        raw_result = json.loads(result_path.read_text(encoding="utf-8"))
    except (OSError, json.JSONDecodeError):
        fail(f"大模型审查结果无法解析为 JSON；请查看 {result_path.relative_to(ROOT)} 与日志")
    result = validate_result(raw_result)

    if result["verdict"] == "pass":
        print(
            f"大模型审查通过：{args.tag}（审查范围 {base_label}..HEAD，{files_count} 个文件；"
            f"未发现本次新增内容包含敏感信息）"
        )
        print(f"结果摘要：{safe_text(result['summary'], 200)}")
        print(f"审查记录：{result_path.relative_to(ROOT)}")
        return 0

    findings = result["findings"]
    print(
        f"发布门禁失败：大模型审查发现 {len(findings)} 项疑似敏感信息"
        f"（审查范围 {base_label}..HEAD）",
        file=sys.stderr,
    )
    for item in findings:
        location = safe_text(item["path"], 120)
        if item["line"] is not None:
            location += f":{item['line']}"
        print(
            f"- {location} [{safe_text(item['category'], 60)}/{item['severity']}] "
            f"{safe_text(item['reason'])}",
            file=sys.stderr,
        )
    print(
        f"请修复后重新提交并重跑发布门禁；审查记录：{result_path.relative_to(ROOT)}",
        file=sys.stderr,
    )
    return 1


if __name__ == "__main__":
    raise SystemExit(main())
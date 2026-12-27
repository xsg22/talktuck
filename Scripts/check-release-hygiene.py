#!/usr/bin/env python3
"""TalkTuck release gate: scan sensitive data and validate release metadata.

Modes:
  default / --tree             Scan tracked + untracked (non-ignored) working files.
  --staged                     Scan staged file contents (used by pre-commit hook).
  --range BASE..HEAD           Scan commit messages and added lines in a range.
  --message-file PATH          Scan a commit message file (used by commit-msg hook).
  --tag TAG                    Validate tag against Info.plist, release notes and README.
"""

from __future__ import annotations

import argparse
import plistlib
import re
import subprocess
import sys
from dataclasses import dataclass
from pathlib import Path

ROOT = Path(subprocess.check_output(["git", "rev-parse", "--show-toplevel"], text=True).strip())

# The public feedback address intentionally shipped in the product UI / README.
PUBLIC_CONTACT_EMAILS = {"xsgnzb1@gmail.com"}
PUBLIC_EMAILS = {"git@github.com", "noreply@github.com"}
PLACEHOLDER_EMAIL_DOMAINS = {"example.com", "example.org", "example.net", "test.com", "localhost"}
PLACEHOLDER_USERS = {"Shared", "you", "yourname", "user", "example", "runner"}

FORBIDDEN_BASENAMES = {"agents.md", ".env", "id_rsa", "id_dsa", "id_ecdsa", "id_ed25519"}
FORBIDDEN_SUFFIXES = {
    ".mobileprovision",
    ".provisionprofile",
    ".p12",
    ".pfx",
    ".cer",
    ".key",
    ".pem",
    ".keystore",
    ".jks",
}

UUID_RE = re.compile(
    r"\b[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}\b"
)
EMAIL_RE = re.compile(r"(?<![\w.+-])([A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,})(?![\w.-])")
USER_PATH_RE = re.compile(r"/Users/([A-Za-z0-9._-]+)(/[^\s\"'`<>]*)")
HOME_PATH_RE = re.compile(r"/home/([A-Za-z0-9._-]+)(/[^\s\"'`<>]*)")
VOLUME_PATH_RE = re.compile(r"/Volumes/([^\s/\"'`<>()\[\]{}|\\]+)(/[^\s\"'`<>]*)")
WIN_USER_RE = re.compile(r"[A-Za-z]:\\Users\\([^\\\s\"'`<>]+)\\")
APPLE_IDENTITY_RE = re.compile(
    r"\b(?:Apple Distribution|3rd Party Mac Developer (?:Installer|Application)|"
    r"Mac Developer|Developer ID (?:Application|Installer)):\s*([^\n()]{2,}?)\s*\(([A-Z0-9]{10})\)"
)
TEAM_ID_ASSIGN_RE = re.compile(
    r"(?:TeamIdentifier|com\.apple\.developer\.team-identifier)[\"']?\s*[:=]\s*"
    r"\[?\s*[\"']([A-Z0-9]{10})[\"']"
)

SECRET_PATTERNS: list[tuple[str, re.Pattern[str]]] = [
    ("私钥内容", re.compile(r"-----BEGIN (?:[A-Z0-9 ]+ )?PRIVATE KEY-----")),
    (
        "GitHub Token",
        re.compile(r"\b(?:gh[pousr]_[A-Za-z0-9]{20,}|github_pat_[A-Za-z0-9_]{20,})\b"),
    ),
    ("API 密钥", re.compile(r"\b(?:sk-(?:proj-|ant-)?[A-Za-z0-9_-]{20,}|AIza[0-9A-Za-z_-]{35})\b")),
    ("云服务 Access Key", re.compile(r"\b(?:AKIA|ASIA)[0-9A-Z]{16}\b")),
    ("Slack Token", re.compile(r"\bxox[baprs]-[A-Za-z0-9-]{10,}\b")),
    ("带密码的 URL", re.compile(r"https?://[^/\s:@]+:[^/\s@]+@[^/\s]+")),
    ("Bearer Token", re.compile(r"(?i)\bBearer\s+[A-Za-z0-9._~+/=-]{24,}")),
    (
        "明文密钥赋值",
        re.compile(
            r"""(?ix)\b(?:api[_-]?key|secret(?:[_-]?key)?|access[_-]?token|refresh[_-]?token|client[_-]?secret|password)\b\s*[:=]\s*["'][A-Za-z0-9_./+=-]{20,}["']"""
        ),
    ),
]


@dataclass(frozen=True)
class Finding:
    location: str
    reason: str


def git_bytes(*args: str, check: bool = True) -> bytes:
    return subprocess.run(
        ["git", *args],
        cwd=ROOT,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        check=check,
    ).stdout


def is_forbidden_name(path: str) -> str | None:
    name = path.rstrip("/").rsplit("/", 1)[-1].lower()
    if name in FORBIDDEN_BASENAMES:
        return "禁止提交本机/Agent 配置或私钥文件"
    if name.startswith(".env.") and name not in {".env.example", ".env.sample"}:
        return "禁止提交环境变量文件"
    if any(name.endswith(suffix) for suffix in FORBIDDEN_SUFFIXES):
        return "禁止提交描述文件、证书或私钥"
    return None


def read_text_file(path: Path) -> str | None:
    try:
        if path.is_symlink() or not path.is_file():
            return None
        with path.open("rb") as handle:
            head = handle.read(8192)
        if b"\x00" in head:
            return None
        data = path.read_bytes()
        if b"\x00" in data[:8192]:
            return None
        return data.decode("utf-8", errors="ignore")
    except OSError:
        return None


def read_staged_blob(path: str) -> str | None:
    data = git_bytes("show", f":{path}")
    if b"\x00" in data[:8192]:
        return None
    return data.decode("utf-8", errors="ignore")


def scan_text(label: str, start_line: int, text: str) -> list[Finding]:
    findings: list[Finding] = []
    for offset, line in enumerate(text.splitlines()):
        line_no = start_line + offset
        location = f"{label}:{line_no}" if start_line > 0 else label
        reasons: list[str] = []

        for name, pattern in SECRET_PATTERNS:
            match = pattern.search(line)
            if not match:
                continue
            if name == "明文密钥赋值" and re.search(
                r"(?i)(test|fixture|example|mock|dummy|fake|placeholder|isolated)", match.group(0)
            ):
                continue
            reasons.append(f"疑似{name}")

        if APPLE_IDENTITY_RE.search(line):
            reasons.append("Apple 签名身份包含真实 Team ID")
        if TEAM_ID_ASSIGN_RE.search(line):
            reasons.append("配置包含真实 Team ID")
        if UUID_RE.search(line) and re.search(r"(?i)provision", line):
            reasons.append("包含描述文件 UUID")

        for match in EMAIL_RE.finditer(line):
            address = match.group(1).lower()
            domain = address.rsplit("@", 1)[-1]
            if (
                address in PUBLIC_CONTACT_EMAILS
                or address in PUBLIC_EMAILS
                or domain in PLACEHOLDER_EMAIL_DOMAINS
                or domain.endswith(".example")
                or domain.endswith(".invalid")
            ):
                continue
            reasons.append("包含个人邮箱地址")

        for pattern, label_name in (
            (USER_PATH_RE, "macOS 本机用户路径"),
            (HOME_PATH_RE, "Linux 本机用户路径"),
            (VOLUME_PATH_RE, "本机外接卷路径"),
            (WIN_USER_RE, "Windows 本机用户路径"),
        ):
            for match in pattern.finditer(line):
                if match.group(1) in PLACEHOLDER_USERS or match.group(1).startswith("<"):
                    continue
                reasons.append(f"包含{label_name}")

        for reason in dict.fromkeys(reasons):
            findings.append(Finding(location, reason))
    return findings


def scan_file_name(path: str, findings: list[Finding]) -> None:
    reason = is_forbidden_name(path)
    if reason:
        findings.append(Finding(path, reason))


def scan_tree() -> tuple[list[Finding], int]:
    findings: list[Finding] = []
    raw = git_bytes("ls-files", "-z", "--cached", "--others", "--exclude-standard")
    paths = sorted(
        {item.decode("utf-8", "surrogateescape") for item in raw.split(b"\x00") if item}
    )
    scanned = 0
    for rel in paths:
        scan_file_name(rel, findings)
        path = ROOT / rel
        if not path.exists():
            continue
        text = read_text_file(path)
        if text is None:
            continue
        scanned += 1
        findings.extend(scan_text(rel, 1, text))
    return findings, scanned


def scan_staged() -> tuple[list[Finding], int]:
    findings: list[Finding] = []
    raw = git_bytes("diff", "--cached", "--name-only", "--diff-filter=ACMR", "-z")
    paths = sorted({item.decode("utf-8", "surrogateescape") for item in raw.split(b"\x00") if item})
    scanned = 0
    for rel in paths:
        scan_file_name(rel, findings)
        text = read_staged_blob(rel)
        if text is None:
            continue
        scanned += 1
        findings.extend(scan_text(rel, 1, text))
    return findings, scanned


def scan_commit_range(rev_range: str) -> tuple[list[Finding], int]:
    findings: list[Finding] = []
    revs = [
        line.strip()
        for line in git_bytes("rev-list", "--reverse", rev_range).decode().splitlines()
        if line.strip()
    ]
    scanned = 0
    for sha in revs:
        message = git_bytes("show", "-s", "--format=%B", sha).decode("utf-8", "ignore")
        scanned += 1
        findings.extend(scan_text(f"commit {sha[:10]} message", 1, message))
        patch = git_bytes(
            "show",
            "--format=",
            "--no-color",
            "--unified=0",
            "--no-ext-diff",
            "--no-textconv",
            sha,
        ).decode("utf-8", "ignore")
        current_path: str | None = None
        new_line = 0
        for line in patch.splitlines():
            if line.startswith("+++ "):
                target = line[4:].strip()
                if target.startswith('"') and target.endswith('"'):
                    target = target[1:-1]
                if target.startswith("b/"):
                    target = target[2:]
                current_path = None if target == "/dev/null" else target
                new_line = 0
                if current_path:
                    scan_file_name(current_path, findings)
            elif line.startswith("@@ "):
                match = re.search(r"\+(\d+)(?:,\d+)?", line)
                new_line = int(match.group(1)) if match else 0
            elif current_path and line.startswith("+") and not line.startswith("+++"):
                findings.extend(
                    scan_text(f"{current_path} (commit {sha[:10]})", new_line, line[1:])
                )
                new_line += 1
            elif current_path and line.startswith(" "):
                new_line += 1
    return findings, scanned


def validate_release_tag(tag: str, allow_dirty: bool) -> list[Finding]:
    findings: list[Finding] = []
    info = plistlib.loads((ROOT / "Resources/Info.plist").read_bytes())
    version = str(info.get("CFBundleShortVersionString", ""))
    build = str(info.get("CFBundleVersion", ""))
    preview_tag = f"v{version}-preview.{build}"
    functional_re = re.compile(rf"^v{re.escape(version)}-functional\.[1-9][0-9]*$")
    plain_tag = f"v{version}"

    if tag == preview_tag:
        notes = ROOT / "Docs/releases" / f"{version}-preview-{build}.md"
        if not notes.is_file() or not notes.read_text(encoding="utf-8").strip():
            findings.append(Finding(str(notes.relative_to(ROOT)), "缺少或空的预览版发布说明"))
    elif functional_re.fullmatch(tag):
        notes_path = ROOT / "Docs/releases/functional-preview.md"
        notes = notes_path.read_text(encoding="utf-8") if notes_path.is_file() else ""
        if version not in notes or build not in notes:
            findings.append(Finding("Docs/releases/functional-preview.md", "未更新为当前版本和构建号"))
    elif tag == plain_tag:
        pass
    else:
        findings.append(
            Finding(
                "tag",
                f"标签 {tag} 与当前版本不匹配（允许 {preview_tag}、v{version}-functional.N 或 {plain_tag}）",
            )
        )

    readme_path = ROOT / "README.md"
    readme = readme_path.read_text(encoding="utf-8") if readme_path.is_file() else ""
    if tag not in readme:
        findings.append(Finding("README.md", f"下载入口未指向发布 tag {tag}"))
    if f"TalkTuck-{version}-arm64.pkg" not in readme:
        findings.append(Finding("README.md", f"下载入口未指向 TalkTuck-{version}-arm64.pkg"))

    if not allow_dirty:
        dirty = git_bytes("status", "--porcelain")
        if dirty.strip():
            findings.append(Finding("git status", "发布前工作区必须干净，请先提交或清理改动"))
    return findings


def print_findings(findings: list[Finding]) -> None:
    for finding in findings:
        print(f"- {finding.location}: {finding.reason}", file=sys.stderr)


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--tree", action="store_true", help="扫描工作区 tracked + 未忽略的未跟踪文件")
    parser.add_argument("--staged", action="store_true", help="只扫描暂存区文件")
    parser.add_argument("--range", dest="rev_range", help="扫描某个提交范围的提交说明和新增行")
    parser.add_argument("--message-file", help="扫描提交说明文件")
    parser.add_argument("--tag", help="按发布 tag 校验版本、发布说明、README 和工作区状态")
    parser.add_argument("--allow-dirty", action="store_true", help="与 --tag 连用时跳过干净工作区检查")
    args = parser.parse_args()

    if not any((args.tree, args.staged, args.rev_range, args.message_file)):
        args.tree = True

    findings: list[Finding] = []
    checked_parts: list[str] = []

    if args.tree:
        tree_findings, scanned = scan_tree()
        findings.extend(tree_findings)
        checked_parts.append(f"工作区 {scanned} 个文本文件")
    if args.staged:
        staged_findings, scanned = scan_staged()
        findings.extend(staged_findings)
        checked_parts.append(f"暂存区 {scanned} 个文本文件")
    if args.rev_range:
        try:
            range_findings, scanned = scan_commit_range(args.rev_range)
        except subprocess.CalledProcessError as exc:
            stderr = exc.stderr.decode("utf-8", "ignore").strip()
            print(f"无法扫描提交范围 {args.rev_range}: {stderr}", file=sys.stderr)
            return 2
        findings.extend(range_findings)
        checked_parts.append(f"提交范围 {scanned} 个提交")
    if args.message_file:
        message_path = Path(args.message_file)
        if not message_path.is_file():
            print(f"找不到提交说明文件：{message_path}", file=sys.stderr)
            return 2
        findings.extend(scan_text("commit message", 1, message_path.read_text(encoding="utf-8", errors="ignore")))
        checked_parts.append("提交说明")
    if args.tag:
        tag_findings = validate_release_tag(args.tag, args.allow_dirty)
        findings.extend(tag_findings)
        checked_parts.append(f"发布元数据 {args.tag}")

    if findings:
        print_findings(findings)
        print(
            f"发布门禁失败：发现 {len(findings)} 项问题（{', '.join(checked_parts)}）。请移除敏感信息或修正发布元数据后重试。",
            file=sys.stderr,
        )
        return 1

    print(f"发布门禁通过：{', '.join(checked_parts)}；未发现敏感信息或禁止发布的文件。")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
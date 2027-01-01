#!/usr/bin/env python3
"""把 TalkTuck GitHub Release 的安装包/清单/增量包镜像到七牛云 Kodo 并验证 CDN 可下载。

用法：
  python3 Scripts/qiniu-release.py upload --tag v2.7.0-preview.2147 --dist dist \
      --release-json release.json --out qiniu-urls.json

配置从 ~/.config/talktuck/qiniu.env（可用 --config 或 TALKTUCK_QINIU_CONFIG 覆盖）读取：
  TALKTUCK_QINIU_ACCESS_KEY / TALKTUCK_QINIU_SECRET_KEY / TALKTUCK_QINIU_BUCKET
  TALKTUCK_QINIU_CDN_BASE（默认 https://dl.talktuck.tech）
  TALKTUCK_QINIU_UPLOAD_URL（默认 https://up.qiniup.com）
  TALKTUCK_QINIU_PREFIX（默认 releases）

对象键：<prefix>/<tag>/<release asset name>
"""
from __future__ import annotations

import argparse
import base64
import hashlib
import hmac
import json
import os
import re
import subprocess
import sys
import tempfile
import time
import urllib.parse
from pathlib import Path

DEFAULT_CONFIG = "~/.config/talktuck/qiniu.env"
DEFAULT_REPO = "xsg22/talktuck"
TAG_RE = re.compile(r"^v[0-9]+\.[0-9]+\.[0-9]+(?:-(?:preview|functional)\.[0-9]+)?$")
DIGEST_RE = re.compile(r"^sha256:([0-9a-f]{64})$")


class PublishError(RuntimeError):
    pass


def parse_env_file(path: Path) -> dict[str, str]:
    values: dict[str, str] = {}
    if not path.is_file():
        return values
    for raw in path.read_text().splitlines():
        line = raw.strip()
        if not line or line.startswith("#"):
            continue
        if line.startswith("export "):
            line = line[len("export "):].strip()
        if "=" not in line:
            continue
        key, value = line.split("=", 1)
        key = key.strip()
        value = value.strip()
        if len(value) >= 2 and value[0] == value[-1] and value[0] in "\"'":
            value = value[1:-1]
        values[key] = value
    return values


def load_config(path_arg: str | None) -> dict[str, str]:
    path = Path(os.path.expanduser(path_arg or os.environ.get("TALKTUCK_QINIU_CONFIG", DEFAULT_CONFIG)))
    values = parse_env_file(path)
    for key in list(values) + [
        "TALKTUCK_QINIU_ACCESS_KEY", "TALKTUCK_QINIU_SECRET_KEY", "TALKTUCK_QINIU_BUCKET",
        "TALKTUCK_QINIU_CDN_BASE", "TALKTUCK_QINIU_UPLOAD_URL", "TALKTUCK_QINIU_PREFIX",
    ]:
        if key in os.environ:
            values[key] = os.environ[key]
    values.setdefault("TALKTUCK_QINIU_CDN_BASE", "https://dl.talktuck.tech")
    values.setdefault("TALKTUCK_QINIU_UPLOAD_URL", "https://up.qiniup.com")
    values.setdefault("TALKTUCK_QINIU_PREFIX", "releases")
    required = ["TALKTUCK_QINIU_ACCESS_KEY", "TALKTUCK_QINIU_SECRET_KEY", "TALKTUCK_QINIU_BUCKET"]
    missing = [key for key in required if not values.get(key)]
    if missing:
        raise PublishError(f"缺少七牛配置 {', '.join(missing)}（{path}）")
    if not values["TALKTUCK_QINIU_CDN_BASE"].startswith("https://"):
        raise PublishError("TALKTUCK_QINIU_CDN_BASE 必须是 https:// 地址")
    if not values["TALKTUCK_QINIU_UPLOAD_URL"].startswith("https://"):
        raise PublishError("TALKTUCK_QINIU_UPLOAD_URL 必须是 https:// 地址")
    return values


def b64u(data: bytes) -> str:
    return base64.urlsafe_b64encode(data).rstrip(b"=").decode()


def qetag(path: Path) -> str:
    size = path.stat().st_size
    block = 4 * 1024 * 1024
    if size <= block:
        return b64u(b"\x16" + hashlib.sha1(path.read_bytes()).digest())
    digests: list[bytes] = []
    with path.open("rb") as handle:
        while True:
            chunk = handle.read(block)
            if not chunk:
                break
            digests.append(hashlib.sha1(chunk).digest())
    return b64u(b"\x96" + hashlib.sha1(b"".join(digests)).digest())


def sha256_file(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as handle:
        for chunk in iter(lambda: handle.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def upload_token(cfg: dict[str, str], key: str, deadline: int | None = None) -> str:
    policy = {
        "scope": f"{cfg['TALKTUCK_QINIU_BUCKET']}:{key}",
        "deadline": int(deadline if deadline is not None else time.time() + 6 * 3600),
    }
    # 七牛上传凭证要求标准 URL-safe Base64（保留尾部 = 填充）。
    encoded = base64.urlsafe_b64encode(json.dumps(policy, separators=(",", ":")).encode()).decode()
    sign = base64.urlsafe_b64encode(hmac.new(cfg["TALKTUCK_QINIU_SECRET_KEY"].encode(), encoded.encode(), hashlib.sha1).digest()).decode()
    return f"{cfg['TALKTUCK_QINIU_ACCESS_KEY']}:{sign}:{encoded}"


def run_curl(args: list[str], timeout: int = 1800) -> subprocess.CompletedProcess[str]:
    return subprocess.run(["curl", "-sS", *args], text=True, capture_output=True, timeout=timeout)


def upload_one(cfg: dict[str, str], path: Path, key: str) -> str:
    token = upload_token(cfg, key)
    endpoints = [cfg["TALKTUCK_QINIU_UPLOAD_URL"]]
    # 华东（z0）备用上传入口；本机网络偶尔在 TLS 握手阶段抖动，换入口重试更稳。
    if "up.qiniup.com" in endpoints[0]:
        endpoints.append("https://up-z0.qiniup.com")
    last_error = ""
    for endpoint in endpoints:
        result = run_curl([
            "--fail-with-body", "--retry", "5", "--retry-delay", "3", "--retry-all-errors",
            "--connect-timeout", "20", "--max-time", "7200", "--speed-limit", "1024", "--speed-time", "120",
            "-H", "Expect:",
            "-F", f"token={token}",
            "-F", f"key={key}",
            "-F", f"file=@{path};filename={path.name}",
            endpoint,
        ], timeout=7500)
        if result.returncode == 0:
            break
        last_error = f"curl {result.returncode}：{(result.stderr or result.stdout).strip()[:500]}"
    else:
        raise PublishError(f"上传 {path.name} 失败（{last_error}）")
    try:
        payload = json.loads(result.stdout)
    except Exception as error:
        raise PublishError(f"上传 {path.name} 返回非 JSON：{result.stdout[:300]}") from error
    if payload.get("key") != key:
        raise PublishError(f"上传 {path.name} 返回的 key 不匹配：{payload}")
    expected_hash = qetag(path)
    if payload.get("hash") != expected_hash:
        raise PublishError(f"上传 {path.name} 后七牛校验值不一致：返回 {payload.get('hash')}，本地 {expected_hash}")
    return payload["hash"]


def verify_public(url: str, expected_size: int, expected_hash: str | None = None) -> None:
    last = ""
    for attempt in range(1, 5):
        result = run_curl(["--max-time", "60", "--retry", "2", "--retry-delay", "2", "-I", url], timeout=90)
        headers = result.stdout
        status = ""
        if result.stderr.strip():
            last = result.stderr.strip()[:300]
        if result.returncode == 0:
            for line in headers.splitlines():
                if line.startswith("HTTP/"):
                    status = line.split()[1] if len(line.split()) > 1 else ""
            if status == "200":
                length = None
                etag = None
                for line in headers.splitlines():
                    if ":" not in line:
                        continue
                    name, value = line.split(":", 1)
                    name, value = name.strip().lower(), value.strip()
                    if name == "content-length":
                        length = int(value)
                    elif name == "etag":
                        etag = value.strip('"')
                if length != expected_size:
                    last = f"CDN 返回 content-length {length}，期望 {expected_size}"
                elif expected_hash and etag and etag != expected_hash:
                    last = f"CDN 返回 etag {etag}，期望 {expected_hash}"
                else:
                    return
            else:
                last = f"CDN 返回 HTTP {status or '?'}"
        time.sleep(2 * attempt)
    raise PublishError(f"公网校验失败：{url}（{last or '未知错误'}）")


def load_release(tag: str, repo: str, release_json: str | None) -> dict:
    if release_json:
        data = json.loads(Path(release_json).read_text())
    else:
        result = subprocess.run(
            ["gh", "release", "view", tag, "--repo", repo, "--json", "tagName,isDraft,assets"],
            capture_output=True, text=True,
        )
        if result.returncode != 0:
            raise PublishError(f"读取 GitHub Release {tag} 失败：{result.stderr.strip()[:400]}")
        data = json.loads(result.stdout)
    if data.get("tagName") != tag:
        raise PublishError(f"Release tag 不匹配：{data.get('tagName')} != {tag}")
    if data.get("isDraft"):
        raise PublishError(f"Release {tag} 仍是 draft")
    assets = data.get("assets") or []
    if not assets:
        raise PublishError(f"Release {tag} 没有可上传的资产")
    seen = set()
    for asset in assets:
        name = asset.get("name") or ""
        if not name or "/" in name or "\\" in name or name in (".", "..") or name in seen:
            raise PublishError(f"Release 资产名不合法或重复：{name!r}")
        seen.add(name)
        digest = asset.get("digest") or ""
        if not DIGEST_RE.fullmatch(digest):
            raise PublishError(f"Release 资产缺少 SHA-256 摘要：{name}")
        if not isinstance(asset.get("size"), int) or asset["size"] <= 0:
            raise PublishError(f"Release 资产大小不合法：{name}")
    return data


def local_asset(tag: str, asset: dict, dist: Path, fallback_dir: Path | None, repo: str) -> Path:
    path = dist / asset["name"]
    if not path.is_file() and fallback_dir is not None:
        fallback_dir.mkdir(parents=True, exist_ok=True)
        result = subprocess.run(
            ["gh", "release", "download", tag, "--repo", repo, "--pattern", asset["name"],
             "--dir", str(fallback_dir), "--clobber"],
            capture_output=True, text=True,
        )
        if result.returncode != 0:
            raise PublishError(f"本地缺少 {path}，且从 GitHub Release 下载失败：{result.stderr.strip()[:400]}")
        path = fallback_dir / asset["name"]
    if not path.is_file():
        raise PublishError(f"缺少本地发布资产：{path}")
    if path.stat().st_size != asset["size"]:
        raise PublishError(f"本地文件大小与 Release 不一致：{path.name}（{path.stat().st_size} != {asset['size']}）")
    actual_sha = sha256_file(path)
    expected_sha = DIGEST_RE.fullmatch(asset["digest"]).group(1)
    if actual_sha != expected_sha:
        raise PublishError(f"本地文件 SHA-256 与 Release 不一致：{path.name}")
    return path


def build_url_map(cfg: dict[str, str], tag: str, release: dict) -> dict[str, object]:
    prefix = cfg["TALKTUCK_QINIU_PREFIX"].strip("/")
    cdn_base = cfg["TALKTUCK_QINIU_CDN_BASE"].rstrip("/")
    result: dict[str, object] = {"tag": tag, "cdnBase": cdn_base, "prefix": prefix, "assets": {}}
    for asset in release["assets"]:
        name = asset["name"]
        key = f"{prefix}/{tag}/{name}" if prefix else f"{tag}/{name}"
        result["assets"][name] = {
            "url": f"{cdn_base}/{urllib.parse.quote(key, safe='/')}",
            "key": key,
            "size": asset["size"],
            "sha256": DIGEST_RE.fullmatch(asset["digest"]).group(1),
        }
    return result


def cmd_plan(args: argparse.Namespace) -> int:
    if not TAG_RE.fullmatch(args.tag):
        raise PublishError(f"无效 tag：{args.tag}")
    cfg = load_config(args.config)
    release = load_release(args.tag, args.repo, args.release_json)
    result = build_url_map(cfg, args.tag, release)
    if args.out:
        out = Path(args.out)
        out.parent.mkdir(parents=True, exist_ok=True)
        out.write_text(json.dumps(result, ensure_ascii=False, indent=2) + "\n")
    else:
        print(json.dumps(result, ensure_ascii=False, indent=2))
    return 0


def remote_head_matches(url: str, expected_size: int, expected_qetag: str) -> bool:
    """用 HEAD 检查 CDN 是否已有同大小、同七牛 ETag 的对象，避免重复上传大文件。"""
    result = run_curl(["-sS", "-I", "-L", "--connect-timeout", "10", "--max-time", "30", url], timeout=45)
    if result.returncode != 0:
        return False
    status = None
    length = None
    etag = None
    for line in result.stdout.splitlines():
        if line.startswith("HTTP/"):
            parts = line.split()
            status = int(parts[1]) if len(parts) > 1 and parts[1].isdigit() else None
            length = None
            etag = None
            continue
        if ":" not in line:
            continue
        name, value = line.split(":", 1)
        name, value = name.strip().lower(), value.strip()
        if name == "content-length":
            try:
                length = int(value)
            except ValueError:
                length = None
        elif name == "etag":
            etag = value.strip('"')
    return status == 200 and length == expected_size and etag == expected_qetag


def remote_asset_matches(url: str, expected_size: int, expected_sha: str) -> bool:
    """CDN 上已有同字节对象时返回 True；下载到临时文件后按 SHA-256 核验，避免只信 HEAD。"""
    tmp_path = None
    try:
        with tempfile.NamedTemporaryFile(prefix="qiniu-verify-", delete=False) as handle:
            tmp_path = Path(handle.name)
        result = run_curl([
            "-f", "-L", "--retry", "2", "--retry-delay", "2", "--max-time", "3600",
            "-o", str(tmp_path), url,
        ], timeout=3700)
        return result.returncode == 0 and tmp_path.stat().st_size == expected_size and sha256_file(tmp_path) == expected_sha
    except Exception:
        return False
    finally:
        if tmp_path is not None:
            tmp_path.unlink(missing_ok=True)


def cmd_upload(args: argparse.Namespace) -> int:
    if not TAG_RE.fullmatch(args.tag):
        raise PublishError(f"无效 tag：{args.tag}")
    cfg = load_config(args.config)
    release = load_release(args.tag, args.repo, args.release_json)
    dist = Path(args.dist)
    fallback = Path(args.fallback_dir) if args.fallback_dir else None
    result = build_url_map(cfg, args.tag, release)
    total = len(release["assets"])
    for index, asset in enumerate(release["assets"], 1):
        name = asset["name"]
        entry = result["assets"][name]
        local_path = dist / name
        if args.reuse_remote:
            if local_path.is_file():
                if remote_head_matches(entry["url"], asset["size"], qetag(local_path)):
                    print(f"[{index}/{total}] CDN 已有同字节对象，跳过上传：{entry['url']}", flush=True)
                    continue
            else:
                print(f"[{index}/{total}] 检查 CDN 已有对象 {name}…", flush=True)
                if remote_asset_matches(entry["url"], asset["size"], entry["sha256"]):
                    print(f"  已存在且校验通过，跳过上传：{entry['url']}", flush=True)
                    continue
        path = local_asset(args.tag, asset, dist, fallback, args.repo)
        print(f"[{index}/{total}] 上传 {name}（{asset['size']} 字节）…", flush=True)
        uploaded_hash = upload_one(cfg, path, entry["key"])
        verify_public(entry["url"], asset["size"], uploaded_hash)
        print(f"  已验证：{entry['url']}", flush=True)
    if args.out:
        out = Path(args.out)
        out.parent.mkdir(parents=True, exist_ok=True)
        out.write_text(json.dumps(result, ensure_ascii=False, indent=2) + "\n")
    return 0


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = parser.add_subparsers(dest="command", required=True)
    upload = sub.add_parser("upload", help="上传 GitHub Release 资产到七牛并验证 CDN")
    upload.add_argument("--tag", required=True)
    upload.add_argument("--dist", default="dist", help="本地发布产物目录（文件名需与 Release 资产一致）")
    upload.add_argument("--release-json", help="已保存的 gh release view JSON；不传则调用 gh 获取")
    upload.add_argument("--fallback-dir", help="本地缺少资产时用 gh release download 下载到的目录")
    upload.add_argument("--reuse-remote", action=argparse.BooleanOptionalAction, default=True,
                        help="CDN 已有同字节对象时跳过上传（默认开启，按大小与七牛 ETag/下载内容校验）")
    upload.add_argument("--repo", default=os.environ.get("TALKTUCK_GITHUB_REPO", DEFAULT_REPO))
    upload.add_argument("--config", help="七牛配置文件（默认 ~/.config/talktuck/qiniu.env）")
    upload.add_argument("--out", help="写出资产名 → CDN URL/大小/SHA-256 的 JSON")
    upload.set_defaults(func=cmd_upload)
    plan = sub.add_parser("plan", help="只按 Release 资产计算 CDN URL 映射，不上传")
    plan.add_argument("--tag", required=True)
    plan.add_argument("--release-json", required=True)
    plan.add_argument("--repo", default=os.environ.get("TALKTUCK_GITHUB_REPO", DEFAULT_REPO))
    plan.add_argument("--config", help="七牛配置文件（默认 ~/.config/talktuck/qiniu.env）")
    plan.add_argument("--out", help="写出映射 JSON")
    plan.set_defaults(func=cmd_plan)
    args = parser.parse_args()
    try:
        return args.func(args)
    except PublishError as error:
        print(f"七牛发布失败：{error}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    raise SystemExit(main())

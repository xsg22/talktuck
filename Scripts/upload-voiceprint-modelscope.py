#!/usr/bin/env python3
"""把 TalkTuck 声纹 Core ML 模型镜像上传到自建 ModelScope 仓库。

用法:
    TALKTUCK_VOICEPRINT_ASSETS=/path/to/VoiceprintAssets \
      MODELSCOPE_API_TOKEN=ms-xxxxxx python3 Scripts/upload-voiceprint-modelscope.py

说明:
- 本地源文件目录通过环境变量 `TALKTUCK_VOICEPRINT_ASSETS` 传入，不在代码中写死本机路径。
- 以 macOS 清单 `Resources/VoiceprintModels.json` 为准，逐个校验本地文件字节数与 SHA-256。
- 仓库不存在时创建公开模型仓库；上传后回读远端文件的 Revision 与哈希，全部一致后才更新清单。
- 清单中每个文件追加 `chinaURL`（ModelScope 国内源， pinned commit）。
"""
import hashlib
import json
import os
import pathlib
import shutil
import sys
import tempfile
import urllib.request

ROOT = pathlib.Path(__file__).resolve().parent.parent
MANIFEST = ROOT / "Resources" / "VoiceprintModels.json"
REPO_ID = "modelscope_mp_268983798/talktuck-voiceprint-coreml"
ENDPOINT = "https://www.modelscope.cn"
README = """# TalkTuck Voiceprint Core ML

Mirror of the speaker embedding (CAM++ v2) and overlap detection (Pyannote Segmentation 3.0)
Core ML assets used by TalkTuck on-device voiceprint recognition.

These files are runtime downloads, not bundled into the app. File paths, sizes and SHA-256
digests are pinned in the macOS client manifest (`VoiceprintModels.json`); do not edit files
in this repository without updating that manifest and re-verifying hashes.

## Provenance

- CAM++ v2: 3D-Speaker CAM++, Apache-2.0, converted upstream from
  https://huggingface.co/FluidInference/campplus-coreml (revision f316edbc70d9023a94aaf8965538aba4330dc28e)
- Pyannote Segmentation 3.0: MIT, converted upstream from
  https://huggingface.co/FluidInference/speaker-diarization-coreml (revision 7eab74f3463c736418d0eb10296261ae581146c9)
"""


def sha256(path: pathlib.Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as f:
        for chunk in iter(lambda: f.read(1024 * 1024), b""):
            h.update(chunk)
    return h.hexdigest()


def resolve_assets() -> pathlib.Path:
    env = os.environ.get("TALKTUCK_VOICEPRINT_ASSETS", "").strip()
    if not env:
        sys.exit("请通过环境变量 TALKTUCK_VOICEPRINT_ASSETS 指定本地 VoiceprintAssets 目录")
    assets = pathlib.Path(env).expanduser().resolve()
    if not assets.is_dir():
        sys.exit("找不到 TALKTUCK_VOICEPRINT_ASSETS 指向的本地声纹模型目录")
    return assets


def verify_local(manifest: dict, assets: pathlib.Path) -> None:
    bad = 0
    for f in manifest["files"]:
        p = assets / f["path"]
        if not p.exists():
            print(f"MISSING {f['path']}", flush=True)
            bad += 1
            continue
        if p.stat().st_size != f["bytes"]:
            print(f"SIZE MISMATCH {f['path']} local={p.stat().st_size} manifest={f['bytes']}", flush=True)
            bad += 1
            continue
        if sha256(p) != f["sha256"]:
            print(f"SHA256 MISMATCH {f['path']}", flush=True)
            bad += 1
    if bad:
        sys.exit(f"本地校验未通过，共 {bad} 个文件有问题，停止上传。")
    print(f"本地 {len(manifest['files'])} 个文件哈希与大小全部校验通过。", flush=True)


def stage(manifest: dict, assets: pathlib.Path, tmp: pathlib.Path) -> None:
    for f in manifest["files"]:
        src = assets / f["path"]
        dst = tmp / f["path"]
        dst.parent.mkdir(parents=True, exist_ok=True)
        shutil.copy2(src, dst)
    (tmp / "README.md").write_text(README, encoding="utf-8")


def modelscope_url(revision: str, path: str) -> str:
    return f"{ENDPOINT}/models/{REPO_ID}/resolve/{revision}/{path}"


def remote_files(revision: str) -> dict[str, dict]:
    url = f"{ENDPOINT}/api/v1/models/{REPO_ID}/repo/files?Revision={revision}&Recursive=true"
    req = urllib.request.Request(url)
    with urllib.request.urlopen(req, timeout=20) as resp:
        data = json.loads(resp.read().decode("utf-8"))
    return {item["Path"]: item for item in data["Data"]["Files"]}


def main() -> None:
    token = os.environ.get("MODELSCOPE_API_TOKEN", "").strip()
    if not token:
        sys.exit("缺少 MODELSCOPE_API_TOKEN 环境变量（ModelScope 个人访问令牌）。")

    manifest = json.loads(MANIFEST.read_text(encoding="utf-8"))
    assets = resolve_assets()
    verify_local(manifest, assets)

    try:
        from modelscope_hub.api import HubApi
    except ImportError:
        sys.exit("缺少 modelscope SDK：用 python3.12 建 venv 后 `pip install modelscope`（国内用 -i https://mirrors.aliyun.com/pypi/simple/）。")
    api = HubApi(token=token, endpoint=ENDPOINT)

    # 仓库已存在则复用；不存在再创建。
    try:
        existing = api.get_model(REPO_ID)
        print(f"仓库已存在: {REPO_ID}", flush=True)
    except Exception:
        api.create_repo(
            REPO_ID,
            repo_type="model",
            visibility="public",
            chinese_name="TalkTuck 声纹 Core ML",
            description="TalkTuck on-device voiceprint Core ML assets (CAM++ v2 + Pyannote Segmentation 3.0).",
        )
        print(f"已创建仓库: {REPO_ID}", flush=True)

    with tempfile.TemporaryDirectory(prefix="voiceprint-ms-") as raw:
        tmp = pathlib.Path(raw)
        stage(manifest, assets, tmp)
        api.upload_folder(
            REPO_ID,
            repo_type="model",
            folder_path=tmp,
            commit_message="Mirror TalkTuck voiceprint Core ML assets",
            disable_tqdm=False,
        )

    # 回读远端文件，取得 pinned commit 并核对哈希、大小。
    files = remote_files("master")
    # 目录条目不返回 Revision，只从 blob 条目取本次提交的 commit。
    revisions = {
        item["Revision"]
        for item in files.values()
        if item.get("Type") == "blob" and item.get("Revision")
    }
    if len(revisions) != 1:
        sys.exit(f"远端 Revision 不唯一或缺失（{sorted(revisions)}），无法固定国内下载地址。")
    revision = revisions.pop()
    bad = 0
    for f in manifest["files"]:
        item = files.get(f["path"])
        if item is None:
            print(f"远端缺少 {f['path']}", flush=True)
            bad += 1
            continue
        if item.get("Size") != f["bytes"] or item.get("Sha256") != f["sha256"]:
            print(f"远端不一致 {f['path']} size={item.get('Size')} sha={item.get('Sha256')}", flush=True)
            bad += 1
    if bad:
        sys.exit(f"远端核对未通过，共 {bad} 个文件有问题，未更新清单。")
    print(f"远端 {len(manifest['files'])} 个文件全部核对通过，commit={revision}。", flush=True)

    # 更新本地清单：为每个文件追加/覆盖 chinaURL。
    for f in manifest["files"]:
        f["chinaURL"] = modelscope_url(revision, f["path"])
    MANIFEST.write_text(
        json.dumps(manifest, ensure_ascii=False, indent=2) + "\n",
        encoding="utf-8",
    )
    print(f"已更新清单 {MANIFEST}", flush=True)
    print(json.dumps({"repo": REPO_ID, "revision": revision, "files": len(manifest["files"])}, ensure_ascii=False))


if __name__ == "__main__":
    main()

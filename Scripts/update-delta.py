#!/usr/bin/env python3
"""Create, verify and apply TalkTuck macOS incremental update payloads.

The manifest is a complete listing of an app bundle (path, size, SHA-256,
permission bits and symlink targets), excluding `Contents/_CodeSignature`
because the client re-signs the patched bundle on its own Mac.

A delta archive contains `delta.json` plus `files/<path>` entries for the files
that changed between the previous manifest and the new app bundle. Applying a
delta is only valid for the exact base build named in `delta.json`.
"""
from __future__ import annotations

import argparse
import hashlib
import json
import os
from pathlib import Path, PurePosixPath
import shutil
import stat
import sys
import zipfile

SCHEMA = 1
MANIFEST_SKIP_NAMES = {".DS_Store"}
ZIP_DATE_TIME = (2024, 1, 1, 0, 0, 0)
CHUNK_SIZE = 1024 * 1024


def sha256_file(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as handle:
        while True:
            chunk = handle.read(CHUNK_SIZE)
            if not chunk:
                break
            digest.update(chunk)
    return digest.hexdigest()


def sha256_bytes(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def bundle_metadata(app: Path, version: str | None, build: int | None) -> tuple[str, int]:
    """Read and cross-check version/build from Contents/Info.plist when available."""
    plist_path = app / "Contents" / "Info.plist"
    if not plist_path.is_file():
        raise SystemExit(f"缺少 Info.plist：{plist_path}")
    import plistlib

    with plist_path.open("rb") as handle:
        info = plistlib.load(handle)
    plist_version = info.get("CFBundleShortVersionString")
    plist_build = int(info.get("CFBundleVersion", "0"))
    if version is not None and str(version) != str(plist_version):
        raise SystemExit(f"版本不一致：参数 {version}，Info.plist {plist_version}")
    if build is not None and int(build) != plist_build:
        raise SystemExit(f"构建号不一致：参数 {build}，Info.plist {plist_build}")
    return str(version if version is not None else plist_version), int(build if build is not None else plist_build)


def build_manifest(app: Path, version: str | None = None, build: int | None = None) -> dict:
    if not app.is_dir():
        raise SystemExit(f"应用包不存在：{app}")
    version, build = bundle_metadata(app, version, build)
    entries: list[dict] = []
    for root, dirs, files in os.walk(app, followlinks=False):
        root_path = Path(root)
        rel_root = root_path.relative_to(app).as_posix()
        # 跳过会自动重建的代码签名目录与系统杂项文件，并保证遍历顺序确定。
        if rel_root == "Contents":
            dirs[:] = [d for d in dirs if d != "_CodeSignature"]
        dirs[:] = sorted(d for d in dirs if d not in MANIFEST_SKIP_NAMES)
        for name in list(dirs):
            path = root_path / name
            if path.is_symlink():
                entries.append({"type": "symlink", "path": path.relative_to(app).as_posix(), "target": os.readlink(path)})
                dirs.remove(name)
        for name in sorted(files):
            if name in MANIFEST_SKIP_NAMES:
                continue
            path = root_path / name
            rel = path.relative_to(app).as_posix()
            if rel.startswith("Contents/_CodeSignature/"):
                continue
            if path.is_symlink():
                entries.append({"type": "symlink", "path": rel, "target": os.readlink(path)})
            elif path.is_file():
                info = path.stat()
                entries.append({
                    "type": "file",
                    "path": rel,
                    "size": info.st_size,
                    "sha256": sha256_file(path),
                    "mode": stat.S_IMODE(info.st_mode),
                })
    # os.walk 顺序为父目录优先；按路径排序保证清单稳定，客户端和脚本都依赖这一点。
    entries.sort(key=lambda item: item["path"])
    paths = {item["path"] for item in entries}
    if "Contents/Info.plist" not in paths:
        raise SystemExit("应用包缺少 Contents/Info.plist")
    return {"schema": SCHEMA, "version": version, "build": build, "files": entries}


def write_manifest(app: Path, version: str, build: int, out: Path) -> None:
    manifest = build_manifest(app, version, build)
    out.parent.mkdir(parents=True, exist_ok=True)
    tmp = out.with_name(out.name + ".tmp")
    tmp.write_text(json.dumps(manifest, ensure_ascii=False, separators=(",", ":"), sort_keys=True) + "\n", encoding="utf-8")
    os.replace(tmp, out)


def load_manifest(path: Path) -> dict:
    manifest = json.loads(path.read_text(encoding="utf-8"))
    if manifest.get("schema") != SCHEMA or not isinstance(manifest.get("files"), list):
        raise SystemExit(f"清单格式不受支持：{path}")
    if manifest.get("version") is None or manifest.get("build") is None:
        raise SystemExit(f"清单缺少 version/build：{path}")
    return manifest


def entries_by_path(manifest: dict) -> dict[str, dict]:
    return {item["path"]: item for item in manifest["files"]}


def zip_info(name: str, mode: int | None = None) -> zipfile.ZipInfo:
    info = zipfile.ZipInfo(name, date_time=ZIP_DATE_TIME)
    info.compress_type = zipfile.ZIP_DEFLATED
    info.create_system = 3
    if mode is not None:
        info.external_attr = ((stat.S_IFREG | mode) & 0xFFFF) << 16
    else:
        info.external_attr = (stat.S_IFREG | 0o644) << 16
    return info


def build_delta(app: Path, old_manifest_path: Path, version: str, build: int, out_zip: Path, out_meta: Path, from_tag: str | None = None) -> None:
    new = build_manifest(app, version, build)
    old = load_manifest(old_manifest_path)
    if int(old["build"]) == int(build):
        raise SystemExit("基准清单与目标构建号相同，无需生成增量包")
    old_map = entries_by_path(old)
    new_map = entries_by_path(new)
    changed = [item for item in new["files"] if old_map.get(item["path"]) != item]
    removed = sorted(set(old_map) - set(new_map))

    delta = {
        "schema": SCHEMA,
        "fromVersion": str(old["version"]),
        "fromBuild": int(old["build"]),
        "toVersion": str(version),
        "toBuild": int(build),
        "files": changed,
        "removed": removed,
    }
    if from_tag:
        delta["fromTag"] = str(from_tag)
    out_zip.parent.mkdir(parents=True, exist_ok=True)
    tmp_zip = out_zip.with_name(out_zip.name + ".tmp")
    with zipfile.ZipFile(tmp_zip, "w", compression=zipfile.ZIP_DEFLATED, compresslevel=6) as archive:
        archive.writestr(zip_info("delta.json"), json.dumps(delta, ensure_ascii=False, separators=(",", ":"), sort_keys=True).encode("utf-8"))
        for item in changed:
            if item["type"] != "file":
                continue
            source = app / item["path"]
            info = zip_info("files/" + item["path"], int(item["mode"]))
            with source.open("rb") as src, archive.open(info, "w") as dst:
                shutil.copyfileobj(src, dst, CHUNK_SIZE)
    os.replace(tmp_zip, out_zip)

    meta = {
        "schema": SCHEMA,
        "fromVersion": delta["fromVersion"],
        "fromBuild": delta["fromBuild"],
        "toVersion": delta["toVersion"],
        "toBuild": delta["toBuild"],
        "archive": out_zip.name,
        "size": out_zip.stat().st_size,
        "sha256": sha256_file(out_zip),
        "changed": len(changed),
        "removed": len(removed),
    }
    if from_tag:
        meta["fromTag"] = str(from_tag)
    out_meta.parent.mkdir(parents=True, exist_ok=True)
    out_meta.write_text(json.dumps(meta, ensure_ascii=False, separators=(",", ":"), sort_keys=True) + "\n", encoding="utf-8")


def validate_relative(rel: str) -> None:
    if not isinstance(rel, str) or not rel or rel.startswith("/") or "\\" in rel or "\x00" in rel:
        raise SystemExit(f"不安全的相对路径：{rel!r}")
    parts = PurePosixPath(rel).parts
    if not parts or any(part in ("", ".", "..") for part in parts):
        raise SystemExit(f"不安全的相对路径：{rel!r}")
    if parts[:2] == ("Contents", "_CodeSignature") or parts[0] == "_CodeSignature":
        raise SystemExit(f"不允许修改代码签名目录：{rel!r}")


def safe_join(app: Path, rel: str) -> Path:
    validate_relative(rel)
    return app.joinpath(*PurePosixPath(rel).parts)


def verify_delta(old_manifest_path: Path, new_manifest_path: Path, delta_zip_path: Path, expected_sha256: str | None = None) -> dict:
    """Independently prove that applying `delta_zip` to any app matching `old_manifest`
    produces exactly `new_manifest`. Mirrors what the client performs, without needing the old app bytes."""
    if expected_sha256 is not None and sha256_file(delta_zip_path) != expected_sha256:
        raise SystemExit("增量包 SHA-256 不匹配")
    old = load_manifest(old_manifest_path)
    new = load_manifest(new_manifest_path)
    if int(old["build"]) == int(new["build"]):
        raise SystemExit("新旧清单构建号相同，无法校验增量包")
    old_map, new_map = entries_by_path(old), entries_by_path(new)
    with zipfile.ZipFile(delta_zip_path) as archive:
        delta = read_delta_manifest(archive)
        if str(delta.get("fromVersion")) != str(old["version"]) or int(delta["fromBuild"]) != int(old["build"]):
            raise SystemExit("增量包基准与旧清单不一致")
        if str(delta.get("toVersion")) != str(new["version"]) or int(delta["toBuild"]) != int(new["build"]):
            raise SystemExit("增量包目标与新清单不一致")
        delta_map: dict[str, dict] = {}
        for item in delta["files"]:
            path = item.get("path") if isinstance(item, dict) else None
            validate_relative(path)
            if path in delta_map:
                raise SystemExit(f"增量包条目重复：{path}")
            if path not in new_map:
                raise SystemExit(f"增量包包含新清单中不存在的条目：{path}")
            if item != new_map[path]:
                raise SystemExit(f"增量包条目与新清单不一致：{path}")
            if old_map.get(path) == new_map[path]:
                raise SystemExit(f"未变化的文件不应出现在增量包中：{path}")
            if item.get("type") == "symlink":
                if not isinstance(item.get("target"), str) or not item["target"]:
                    raise SystemExit(f"符号链接缺少目标：{path}")
            elif item.get("type") != "file":
                raise SystemExit(f"增量包条目类型不受支持：{path}")
            delta_map[path] = item
        expected_changed = {path for path, item in new_map.items() if old_map.get(path) != item}
        if set(delta_map) != expected_changed:
            missing = sorted(expected_changed - set(delta_map))
            extra = sorted(set(delta_map) - expected_changed)
            raise SystemExit(f"增量包变更集合不完整：缺少 {missing[:5]}，多出 {extra[:5]}")
        removed = delta["removed"]
        if len(set(removed)) != len(removed):
            raise SystemExit("增量包删除列表存在重复项")
        for path in removed:
            validate_relative(path)
        expected_removed = set(old_map) - set(new_map)
        if set(removed) != expected_removed:
            raise SystemExit(f"增量包删除列表不完整：缺少 {sorted(expected_removed - set(removed))[:5]}")
        names = archive.namelist()
        if len(names) != len(set(names)):
            raise SystemExit("增量包内含重复文件条目")
        file_paths = {path for path, item in delta_map.items() if item.get("type") == "file"}
        expected_names = {"delta.json"} | {"files/" + path for path in file_paths}
        if set(names) != expected_names:
            raise SystemExit(f"增量包文件集合不符：缺少 {sorted(expected_names - set(names))[:5]}，多出 {sorted(set(names) - expected_names)[:5]}")
        for path in file_paths:
            item = delta_map[path]
            digest = hashlib.sha256()
            size = 0
            with archive.open("files/" + path) as handle:
                while True:
                    chunk = handle.read(CHUNK_SIZE)
                    if not chunk:
                        break
                    digest.update(chunk)
                    size += len(chunk)
            if size != int(item["size"]) or digest.hexdigest() != item["sha256"]:
                raise SystemExit(f"增量包内文件内容与清单不符：{path}")
    reconstructed = dict(old_map)
    for path in removed:
        reconstructed.pop(path, None)
    reconstructed.update(delta_map)
    if reconstructed != new_map:
        raise SystemExit("按增量包重建的清单与新清单不一致")
    return delta


def read_delta_manifest(archive: zipfile.ZipFile) -> dict:
    try:
        data = archive.read("delta.json")
    except KeyError:
        raise SystemExit("增量包缺少 delta.json")
    delta = json.loads(data)
    if delta.get("schema") != SCHEMA or delta.get("fromBuild") is None or delta.get("toBuild") is None:
        raise SystemExit("增量包格式不受支持")
    if not isinstance(delta.get("files", []), list) or not isinstance(delta.get("removed", []), list):
        raise SystemExit("增量包文件列表格式不受支持")
    return delta


def apply_delta(app: Path, archive_path: Path, expected_sha256: str | None = None, expected_build: int | None = None) -> dict:
    """Reference implementation of the client-side delta application (without re-signing)."""
    if not app.is_dir():
        raise SystemExit(f"应用包不存在：{app}")
    if expected_sha256 is not None:
        actual = sha256_file(archive_path)
        if actual != expected_sha256:
            raise SystemExit(f"增量包 SHA-256 不匹配：{actual} != {expected_sha256}")
    with zipfile.ZipFile(archive_path) as archive:
        delta = read_delta_manifest(archive)
        if expected_build is not None and int(delta["toBuild"]) != int(expected_build):
            raise SystemExit(f"增量包目标构建号不一致：{delta['toBuild']} != {expected_build}")
        current_build = int(delta["fromBuild"])
        _, plist_build = bundle_metadata(app, None, None)
        if plist_build != current_build:
            raise SystemExit(f"当前应用构建号 {plist_build} 与增量包基准 {current_build} 不一致")
        names = set(archive.namelist())
        for item in delta["files"]:
            path = safe_join(app, item["path"])
            if item.get("type") == "symlink":
                target = item.get("target")
                if not isinstance(target, str) or not target:
                    raise SystemExit(f"符号链接缺少目标：{item['path']}")
                path.parent.mkdir(parents=True, exist_ok=True)
                if path.is_symlink() or path.exists():
                    if path.is_dir() and not path.is_symlink():
                        raise SystemExit(f"目标位置是目录，无法替换为符号链接：{item['path']}")
                    path.unlink()
                os.symlink(target, path)
                continue
            if item.get("type") != "file":
                raise SystemExit(f"未知条目类型：{item.get('type')!r}")
            arcname = "files/" + item["path"]
            if arcname not in names:
                raise SystemExit(f"增量包缺少文件：{arcname}")
            path.parent.mkdir(parents=True, exist_ok=True)
            if path.is_dir() and not path.is_symlink():
                raise SystemExit(f"目标位置是目录，无法替换为文件：{item['path']}")
            tmp = path.with_name(path.name + ".update-tmp")
            digest = hashlib.sha256()
            size = 0
            with archive.open(arcname) as src, tmp.open("wb") as dst:
                while True:
                    chunk = src.read(CHUNK_SIZE)
                    if not chunk:
                        break
                    digest.update(chunk)
                    size += len(chunk)
                    dst.write(chunk)
            if size != int(item["size"]) or digest.hexdigest() != item["sha256"]:
                tmp.unlink(missing_ok=True)
                raise SystemExit(f"文件校验失败：{item['path']}")
            os.chmod(tmp, int(item.get("mode", 0o644)) & 0o777)
            if path.is_symlink() or path.exists():
                path.unlink()
            os.replace(tmp, path)
        for rel in delta["removed"]:
            path = safe_join(app, rel)
            if path.is_symlink() or path.is_file():
                path.unlink()
        return delta


def verify_manifest(app: Path, manifest_path: Path) -> None:
    expected = load_manifest(manifest_path)
    actual = build_manifest(app, str(expected["version"]), int(expected["build"]))
    expected_map = entries_by_path(expected)
    actual_map = entries_by_path(actual)
    problems: list[str] = []
    for path in sorted(set(expected_map) | set(actual_map)):
        if expected_map.get(path) != actual_map.get(path):
            problems.append(path)
    if problems:
        sample = "\n".join(problems[:10])
        raise SystemExit(f"应用包与清单不一致（{len(problems)} 项）：\n{sample}")
    print(f"PASS: 应用包与清单一致（{len(actual_map)} 个条目）")


def main(argv: list[str]) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    sub = parser.add_subparsers(dest="command", required=True)

    p_manifest = sub.add_parser("manifest", help="为一个应用包生成更新清单")
    p_manifest.add_argument("--app", type=Path, required=True)
    p_manifest.add_argument("--version", required=True)
    p_manifest.add_argument("--build", type=int, required=True)
    p_manifest.add_argument("--out", type=Path, required=True)

    p_delta = sub.add_parser("delta", help="基于上一版清单生成差分包")
    p_delta.add_argument("--app", type=Path, required=True)
    p_delta.add_argument("--old-manifest", type=Path, required=True)
    p_delta.add_argument("--version", required=True)
    p_delta.add_argument("--build", type=int, required=True)
    p_delta.add_argument("--out-zip", type=Path, required=True)
    p_delta.add_argument("--out-meta", type=Path, required=True)
    p_delta.add_argument("--from-tag", help="上一版发布的 Git 标签，写入 delta.json 供发布核验回溯上一版安装包")

    p_verify_delta = sub.add_parser("verify-delta", help="不依赖旧应用包，校验增量包与新旧清单完全一致")
    p_verify_delta.add_argument("--old-manifest", type=Path, required=True)
    p_verify_delta.add_argument("--new-manifest", type=Path, required=True)
    p_verify_delta.add_argument("--delta-zip", type=Path, required=True)
    p_verify_delta.add_argument("--sha256")

    p_verify = sub.add_parser("verify", help="校验应用包与清单完全一致")
    p_verify.add_argument("--app", type=Path, required=True)
    p_verify.add_argument("--manifest", type=Path, required=True)

    p_apply = sub.add_parser("apply", help="把增量包应用到应用包（参考实现，不重签）")
    p_apply.add_argument("--app", type=Path, required=True)
    p_apply.add_argument("--delta-zip", type=Path, required=True)
    p_apply.add_argument("--sha256")
    p_apply.add_argument("--to-build", type=int)

    args = parser.parse_args(argv)
    if args.command == "manifest":
        write_manifest(args.app, args.version, args.build, args.out)
        print(f"清单已生成：{args.out}")
    elif args.command == "delta":
        build_delta(args.app, args.old_manifest, args.version, args.build, args.out_zip, args.out_meta, args.from_tag)
        meta = json.loads(args.out_meta.read_text(encoding="utf-8"))
        print(f"增量包已生成：{args.out_zip}（{meta['size']} 字节，变更 {meta['changed']} 个，删除 {meta['removed']} 个）")
    elif args.command == "verify-delta":
        delta = verify_delta(args.old_manifest, args.new_manifest, args.delta_zip, args.sha256)
        print(f"PASS: 增量包与新旧清单一致（变更 {len(delta['files'])} 个，删除 {len(delta['removed'])} 个）")
    elif args.command == "verify":
        verify_manifest(args.app, args.manifest)
    elif args.command == "apply":
        delta = apply_delta(args.app, args.delta_zip, args.sha256, args.to_build)
        print(f"已应用增量包：{len(delta['files'])} 个文件，删除 {len(delta['removed'])} 个")
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main(sys.argv[1:]))
    except SystemExit:
        raise
    except Exception as exc:  # noqa: BLE001 - CLI 顶层错误输出
        print(f"更新包处理失败：{exc}", file=sys.stderr)
        sys.exit(1)

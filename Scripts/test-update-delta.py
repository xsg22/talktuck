#!/usr/bin/env python3
"""Exercise manifest, delta creation, reference apply, verification and rejection paths."""
import json
import os
from pathlib import Path
import plistlib
import shutil
import subprocess
import sys
import tempfile
import zipfile

ROOT = Path(__file__).resolve().parents[1]
TOOL = ROOT / "Scripts" / "update-delta.py"


def run(*args, ok=True):
    result = subprocess.run([sys.executable, str(TOOL), *map(str, args)], text=True, capture_output=True)
    if (result.returncode == 0) != ok:
        raise AssertionError((args, result.returncode, result.stdout, result.stderr))
    return result


def make_app(root: Path, version: str, build: int, files: dict[str, bytes], *, modes=None, links=None):
    app = root / f"TalkTuck-{build}.app"
    info = app / "Contents" / "Info.plist"
    info.parent.mkdir(parents=True)
    info.write_bytes(plistlib.dumps({
        "CFBundleShortVersionString": version,
        "CFBundleVersion": str(build),
        "CFBundleExecutable": "TalkTuckApp",
    }))
    files = {"Contents/Info.plist": info.read_bytes(), **files}
    for rel, content in files.items():
        path = app / rel
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_bytes(content)
        path.chmod((modes or {}).get(rel, 0o644))
    for rel, target in (links or {}).items():
        path = app / rel
        path.parent.mkdir(parents=True, exist_ok=True)
        os.symlink(target, path)
    # 必须被清单忽略的签名目录与 .DS_Store。
    signed = app / "Contents" / "_CodeSignature" / "CodeResources"
    signed.parent.mkdir(parents=True)
    signed.write_bytes(b"signature")
    (app / ".DS_Store").write_bytes(b"junk")
    return app


def main():
    with tempfile.TemporaryDirectory(prefix="talktuck-delta-test-") as tmp:
        tmp = Path(tmp)
        old_files = {
            "Contents/MacOS/TalkTuckApp": b"old-main-binary",
            "Contents/MacOS/talktuck": b"old-cli",
            "Contents/Resources/unchanged.json": b"same",
            "Contents/Resources/removed.txt": b"remove-me",
            "Contents/Resources/sub/data.bin": bytes(range(256)) * 64,
        }
        new_files = {
            "Contents/MacOS/TalkTuckApp": b"new-main-binary",
            "Contents/MacOS/talktuck": b"old-cli",
            "Contents/Resources/unchanged.json": b"same",
            "Contents/Resources/sub/data.bin": bytes(range(256)) * 64,
            "Contents/Resources/added.txt": b"added",
            "Contents/Resources/Engine/libtarget-2.dylib": b"target-bytes",
        }
        old_app = make_app(tmp / "old", "2.6.0", 2146, old_files,
                           modes={"Contents/MacOS/TalkTuckApp": 0o755, "Contents/MacOS/talktuck": 0o755},
                           links={"Contents/Resources/Engine/liblinks.dylib": "libmlx.dylib"})
        new_app = make_app(tmp / "new", "2.6.1", 2147, new_files,
                           modes={"Contents/MacOS/TalkTuckApp": 0o755, "Contents/MacOS/talktuck": 0o755},
                           links={"Contents/Resources/Engine/liblinks.dylib": "libtarget-2.dylib"})

        old_manifest = tmp / "old-manifest.json"
        new_manifest = tmp / "new-manifest.json"
        run("manifest", "--app", old_app, "--version", "2.6.0", "--build", "2146", "--out", old_manifest)
        run("manifest", "--app", new_app, "--version", "2.6.1", "--build", "2147", "--out", new_manifest)
        first = old_manifest.read_bytes()
        run("manifest", "--app", old_app, "--version", "2.6.0", "--build", "2146", "--out", old_manifest)
        assert old_manifest.read_bytes() == first, "清单必须确定可复现"
        manifest = json.loads(first)
        paths = {item["path"] for item in manifest["files"]}
        assert "Contents/_CodeSignature/CodeResources" not in paths
        assert ".DS_Store" not in paths
        entry = next(item for item in manifest["files"] if item["path"] == "Contents/MacOS/TalkTuckApp")
        assert entry["mode"] == 0o755 and entry["type"] == "file"
        link = next(item for item in manifest["files"] if item["path"] == "Contents/Resources/Engine/liblinks.dylib")
        assert link == {"type": "symlink", "path": "Contents/Resources/Engine/liblinks.dylib", "target": "libmlx.dylib"}
        run("manifest", "--app", old_app, "--version", "2.6.9", "--build", "2146", "--out", tmp / "bad.json", ok=False)

        delta_zip = tmp / "delta.zip"
        meta_path = tmp / "delta-meta.json"
        run("delta", "--app", new_app, "--old-manifest", old_manifest, "--version", "2.6.1", "--build", "2147",
            "--from-tag", "v2.6.0-preview.2146", "--out-zip", delta_zip, "--out-meta", meta_path)
        meta = json.loads(meta_path.read_text())
        assert meta["fromBuild"] == 2146 and meta["toBuild"] == 2147 and meta["sha256"]
        assert meta["fromTag"] == "v2.6.0-preview.2146"
        # 清单级独立校验：不依赖旧应用包也能证明应用增量包后与新清单一致。
        run("verify-delta", "--old-manifest", old_manifest, "--new-manifest", new_manifest,
            "--delta-zip", delta_zip, "--sha256", meta["sha256"])
        run("verify-delta", "--old-manifest", old_manifest, "--new-manifest", new_manifest,
            "--delta-zip", delta_zip, "--sha256", "0" * 64, ok=False)
        expected_changed = {
            "Contents/Info.plist",
            "Contents/MacOS/TalkTuckApp",
            "Contents/Resources/added.txt",
            "Contents/Resources/Engine/libtarget-2.dylib",
            "Contents/Resources/Engine/liblinks.dylib",
        }
        assert meta["removed"] == 1, meta
        with zipfile.ZipFile(delta_zip) as archive:
            names = set(archive.namelist())
            assert "delta.json" in names
            assert "files/Contents/MacOS/TalkTuckApp" in names
            assert "files/Contents/Resources/added.txt" in names
            assert "files/Contents/Resources/Engine/libtarget-2.dylib" in names
            assert not any(name.endswith("unchanged.json") for name in names), "未变化的文件不应进入增量包"
            assert not any("removed.txt" in name for name in names)
            delta = json.loads(archive.read("delta.json"))
        assert meta["changed"] == len(expected_changed), meta
        assert {item["path"] for item in delta["files"]} == expected_changed
        assert delta["removed"] == ["Contents/Resources/removed.txt"]
        assert delta["fromTag"] == "v2.6.0-preview.2146"

        # 在旧包副本上应用参考实现，结果必须与新包清单完全一致（忽略 _CodeSignature）。
        patched = tmp / "patched.app"
        shutil.copytree(old_app, patched, symlinks=True)
        run("apply", "--app", patched, "--delta-zip", delta_zip, "--sha256", meta["sha256"], "--to-build", 2147)
        run("verify", "--app", patched, "--manifest", new_manifest)
        assert (patched / "Contents/MacOS/TalkTuckApp").stat().st_mode & 0o777 == 0o755
        assert os.readlink(patched / "Contents/Resources/Engine/liblinks.dylib") == "libtarget-2.dylib"
        assert not (patched / "Contents/Resources/removed.txt").exists()
        # 重复应用同一增量包必须被拒绝（基准构建号已变化）。
        run("apply", "--app", patched, "--delta-zip", delta_zip, ok=False)
        # SHA-256 不匹配必须被拒绝。
        bad_copy = tmp / "bad.app"
        shutil.copytree(old_app, bad_copy, symlinks=True)
        run("apply", "--app", bad_copy, "--delta-zip", delta_zip, "--sha256", "0" * 64, ok=False)

        # 篡改 delta.json 路径越界：拒绝且不得写出应用包之外的任何文件。
        evil_zip = tmp / "evil.zip"
        with zipfile.ZipFile(delta_zip) as source, zipfile.ZipFile(evil_zip, "w") as evil:
            for name in source.namelist():
                if name != "delta.json":
                    evil.writestr(name, source.read(name))
            malicious = json.loads(source.read("delta.json"))
            malicious["files"] = [{
                "type": "file", "path": "../escaped.txt", "size": 4, "sha256": "00", "mode": 0o644,
            }]
            evil.writestr("files/../escaped.txt", b"evil")
            evil.writestr("delta.json", json.dumps(malicious))
        escape_target = tmp / "escaped.txt"
        fail_app = tmp / "fail.app"
        shutil.copytree(old_app, fail_app, symlinks=True)
        run("apply", "--app", fail_app, "--delta-zip", evil_zip, ok=False)
        assert not escape_target.exists()
        # 内容校验失败时不得留下替换后的目标文件。
        bad_hash_zip = tmp / "bad-hash.zip"
        with zipfile.ZipFile(delta_zip) as source, zipfile.ZipFile(bad_hash_zip, "w") as bad:
            for name in source.namelist():
                if name == "files/Contents/MacOS/TalkTuckApp":
                    bad.writestr(name, b"tampered-binary")
                else:
                    bad.writestr(name, source.read(name))
        corrupt_app = tmp / "corrupt.app"
        shutil.copytree(old_app, corrupt_app, symlinks=True)
        run("apply", "--app", corrupt_app, "--delta-zip", bad_hash_zip, ok=False)
        assert (corrupt_app / "Contents/MacOS/TalkTuckApp").read_bytes() == b"old-main-binary"
        # 被篡改的增量包同样无法通过清单级校验。
        run("verify-delta", "--old-manifest", old_manifest, "--new-manifest", new_manifest, "--delta-zip", bad_hash_zip, ok=False)

        # 缺少变更文件或漏掉删除项的增量包必须被 verify-delta 拒绝。
        for mutated_name, mutate in [
            ("missing-file", lambda d, src: d["files"].remove(next(item for item in d["files"] if item["path"] == "Contents/Resources/added.txt"))),
            ("missing-removed", lambda d, src: d.__setitem__("removed", [])),
        ]:
            mutated_zip = tmp / (mutated_name + ".zip")
            with zipfile.ZipFile(delta_zip) as source, zipfile.ZipFile(mutated_zip, "w") as out:
                mutated = json.loads(source.read("delta.json"))
                mutate(mutated, source)
                out.writestr("delta.json", json.dumps(mutated))
                for name in source.namelist():
                    if name != "delta.json":
                        out.writestr(name, source.read(name))
            run("verify-delta", "--old-manifest", old_manifest, "--new-manifest", new_manifest,
                "--delta-zip", mutated_zip, ok=False)

        # 清单校验能发现被改动的文件。
        (patched / "Contents/Resources/unchanged.json").write_bytes(b"changed")
        run("verify", "--app", patched, "--manifest", new_manifest, ok=False)

        # 相同构建号拒绝生成增量包。
        run("delta", "--app", old_app, "--old-manifest", old_manifest, "--version", "2.6.0", "--build", "2146",
            "--out-zip", tmp / "same.zip", "--out-meta", tmp / "same.json", ok=False)

        print("PASS: 更新清单、增量包生成、应用、校验与路径安全")


if __name__ == "__main__":
    main()

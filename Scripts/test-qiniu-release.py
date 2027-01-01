#!/usr/bin/env python3
"""Unit tests for Qiniu release mirroring and site feed URL rewriting."""
import hashlib
import importlib.util
import json
import subprocess
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]


def load_module():
    spec = importlib.util.spec_from_file_location("qiniu_release", ROOT / "Scripts" / "qiniu-release.py")
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def test_qetag_and_token(q):
    with tempfile.TemporaryDirectory() as tmp:
        small = Path(tmp) / "small.txt"
        small.write_bytes(b"qiniu-upload-ok\n")
        assert q.qetag(small) == "FsZz_MINeLz4ANee7w2Ty3DiFGTo"
        large = Path(tmp) / "large.bin"
        large.write_bytes(bytes(range(256)) * (4 * 1024 * 1024 // 256) + b"tail")
        assert q.qetag(large) != q.qetag(small)

    cfg = {
        "TALKTUCK_QINIU_ACCESS_KEY": "ak-test",
        "TALKTUCK_QINIU_SECRET_KEY": "sk-test",
        "TALKTUCK_QINIU_BUCKET": "talktuck-releases",
    }
    token = q.upload_token(cfg, "releases/v1.0.0/a.dmg", 2000000000)
    parts = token.split(":")
    assert len(parts) == 3 and parts[0] == "ak-test"
    import base64
    policy = json.loads(base64.urlsafe_b64decode(parts[2]))
    assert policy["scope"] == "talktuck-releases:releases/v1.0.0/a.dmg"
    assert policy["deadline"] == 2000000000
    expected = base64.urlsafe_b64encode(
        __import__("hmac").new(b"sk-test", parts[2].encode(), hashlib.sha1).digest()
    ).decode()
    assert parts[1] == expected


def test_url_map(q):
    cfg = {
        "TALKTUCK_QINIU_CDN_BASE": "https://dl.talktuck.tech/",
        "TALKTUCK_QINIU_PREFIX": "releases",
    }
    release = {
        "assets": [
            {"name": "TalkTuck-1.0.0-arm64.dmg", "size": 123, "digest": "sha256:" + "a" * 64},
            {"name": "TalkTuck-1.0.0-manifest.json", "size": 45, "digest": "sha256:" + "b" * 64},
        ]
    }
    mapping = q.build_url_map(cfg, "v1.0.0-preview.1", release)
    assert mapping["cdnBase"] == "https://dl.talktuck.tech"
    assert mapping["assets"]["TalkTuck-1.0.0-arm64.dmg"]["url"] == (
        "https://dl.talktuck.tech/releases/v1.0.0-preview.1/TalkTuck-1.0.0-arm64.dmg"
    )
    assert mapping["assets"]["TalkTuck-1.0.0-manifest.json"]["sha256"] == "b" * 64


def test_site_rewrite(q):
    text = (ROOT / "Scripts" / "deploy-talktuck-site.zsh").read_text()
    start = text.index('changed="$(python3 - ')
    start = text.index("<<'PY'\n", start) + len("<<'PY'\n")
    end = text.index('\nPY\n)"', start)
    block = text[start:end]

    with tempfile.TemporaryDirectory() as tmp:
        root = Path(tmp)
        live, new = root / "live", root / "new"
        for base in (live, new):
            for sub in ("", "en", "ja", "ko"):
                (base / sub).mkdir(parents=True, exist_ok=True)
        old_tag, old_version = "v2.6.0-preview.2146", "2.6.0"
        tag, version, build = "v2.7.0-preview.2200", "2.7.0", 2200
        old = {
            "version": old_version, "build": 2146, "tag": old_tag,
            "page": f"https://github.com/xsg22/talktuck/releases/tag/{old_tag}",
            "download": f"https://github.com/xsg22/talktuck/releases/download/{old_tag}/TalkTuck-{old_version}-arm64.pkg",
        }
        (live / "version.json").write_text(json.dumps(old))
        html = (
            f'<html><body>'
            f'<a href="https://github.com/xsg22/talktuck/releases/download/{old_tag}/TalkTuck-{old_version}-arm64.pkg">dl</a>'
            f'<a href="https://github.com/xsg22/talktuck/releases/tag/{old_tag}">notes</a>'
            f'</body></html>'
        )
        for rel in ("index.html", "en/index.html", "ja/index.html", "ko/index.html"):
            (live / rel).write_text(html)

        names = {
            f"TalkTuck-{version}-arm64.dmg": b"dmg-data",
            f"TalkTuck-{version}-arm64.pkg": b"pkg-data",
            f"TalkTuck-{version}-manifest.json": b"{}\n",
            f"TalkTuck-{version}-delta-2146.zip": b"delta-data",
            f"TalkTuck-{version}-arm64.dmg.sha256": b"dmg-sha",
            f"TalkTuck-{version}-arm64.pkg.sha256": b"pkg-sha",
            f"TalkTuck-{version}-delta-2146.zip.sha256": b"delta-sha",
        }
        assets = []
        for name, content in names.items():
            assets.append({
                "name": name, "size": len(content),
                "url": f"https://github.com/xsg22/talktuck/releases/download/{tag}/{name}",
                "digest": "sha256:" + hashlib.sha256(content).hexdigest(),
            })
        release = {"tagName": tag, "isDraft": False, "assets": assets}
        release_path = root / "release.json"
        release_path.write_text(json.dumps(release))
        mapping = q.build_url_map(
            {"TALKTUCK_QINIU_CDN_BASE": "https://dl.talktuck.tech", "TALKTUCK_QINIU_PREFIX": "releases"},
            tag, release,
        )
        mapping_path = root / "qiniu-urls.json"
        mapping_path.write_text(json.dumps(mapping))

        def run(cdn, mapping_arg):
            return subprocess.run(
                [sys.executable, "-", str(live), str(new), tag, version, str(build), str(release_path), cdn, mapping_arg],
                input=block, text=True, capture_output=True,
            )

        result = run("https://dl.talktuck.tech", str(mapping_path))
        assert result.returncode == 0, result.stderr
        assert result.stdout.strip() == "5", result.stdout
        feed = json.loads((new / "version.json").read_text())
        base = f"https://dl.talktuck.tech/releases/{tag}"
        assert feed["download"] == f"{base}/TalkTuck-{version}-arm64.pkg"
        assert feed["manifest"] == f"{base}/TalkTuck-{version}-manifest.json"
        assert feed["full"]["url"] == f"{base}/TalkTuck-{version}-arm64.dmg"
        assert feed["delta"]["url"] == f"{base}/TalkTuck-{version}-delta-2146.zip"
        gh_base = f"https://github.com/xsg22/talktuck/releases/download/{tag}"
        sources = feed["sources"]
        assert set(sources) == {"cn", "global"}
        assert sources["cn"]["download"] == f"{base}/TalkTuck-{version}-arm64.pkg"
        assert sources["cn"]["manifest"] == f"{base}/TalkTuck-{version}-manifest.json"
        assert sources["cn"]["full"] == feed["full"]
        assert sources["cn"]["delta"] == feed["delta"]
        assert sources["global"]["download"] == f"{gh_base}/TalkTuck-{version}-arm64.pkg"
        assert sources["global"]["manifest"] == f"{gh_base}/TalkTuck-{version}-manifest.json"
        assert sources["global"]["full"]["url"] == f"{gh_base}/TalkTuck-{version}-arm64.dmg"
        assert sources["global"]["delta"]["url"] == f"{gh_base}/TalkTuck-{version}-delta-2146.zip"
        assert sources["global"]["full"]["size"] == feed["full"]["size"]
        assert sources["global"]["delta"]["sha256"] == feed["delta"]["sha256"]
        page = (new / "index.html").read_text()
        assert f"{base}/TalkTuck-{version}-arm64.pkg" in page
        assert f"releases/tag/{tag}" in page
        assert old_tag not in page
        assert page.count("data-talktuck-download-region") == 1
        assert page.index("data-talktuck-download-region") < page.index("</body>")
        assert "/version.json" in page and "sources.cn.download" in page
        assert "Shanghai" in page and "prefersChina" in page

        # 没有七牛映射时保持 GitHub 直链。
        new2 = root / "new2"
        for sub in ("", "en", "ja", "ko"):
            (new2 / sub).mkdir(parents=True, exist_ok=True)
        result = subprocess.run(
            [sys.executable, "-", str(live), str(new2), tag, version, str(build), str(release_path), "", str(root / "missing.json")],
            input=block, text=True, capture_output=True,
        )
        assert result.returncode == 0, result.stderr
        feed2 = json.loads((new2 / "version.json").read_text())
        gh_base = f"https://github.com/xsg22/talktuck/releases/download/{tag}"
        assert feed2["download"] == f"{gh_base}/TalkTuck-{version}-arm64.pkg"
        assert feed2["full"]["url"] == f"{gh_base}/TalkTuck-{version}-arm64.dmg"
        assert "sources" not in feed2
        assert "data-talktuck-download-region" not in (new2 / "index.html").read_text()


def main():
    q = load_module()
    test_qetag_and_token(q)
    test_url_map(q)
    test_site_rewrite(q)
    print("PASS: 七牛上传映射、上传凭证与官网 CDN 改写")


if __name__ == "__main__":
    main()

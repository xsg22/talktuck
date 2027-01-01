#!/usr/bin/env python3
"""Download public TalkTuck release assets with resumable ranges and independent GitHub SHA256 checks.

Besides the four base packages (DMG/PKG + checksums), this also fetches the update manifest and,
when the release carries an incremental update archive, its delta zip + checksum and the previous
release's DMG that the delta is based on, so verify-published-release.zsh can prove the published
delta applies to the real previous app.
"""
import argparse
import concurrent.futures
import datetime
import hashlib
import json
from pathlib import Path
import re
import urllib.request
import zipfile

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument('tag')
parser.add_argument('--destination', type=Path, required=True)
parser.add_argument('--report', type=Path, required=True)
parser.add_argument('--metadata', type=Path, help='Release JSON read through an authenticated GitHub connection; avoids anonymous API limits')
args = parser.parse_args()
match = re.fullmatch(r'v(\d+\.\d+\.\d+)(?:-(?:functional|preview)\.[1-9][0-9]*)?', args.tag)
if not match:
    parser.error('Expected a TalkTuck version, preview or functional release tag')
version = match[1]
dest = args.destination.resolve()
dest.mkdir(parents=True, exist_ok=True)
api = 'https://api.github.com/repos/xsg22/talktuck/releases/tags/'
direct = urllib.request.build_opener(urllib.request.ProxyHandler({}))
standard = urllib.request.build_opener()


def request(url, headers=None, alternate=False):
    # A configured system proxy and direct HTTPS can have different reachability on this Mac.
    # Keep TLS verification enabled on both routes; never modify the user's proxy settings.
    routes = (direct, standard) if alternate else (standard, direct)
    for index, opener in enumerate(routes):
        try:
            return opener.open(urllib.request.Request(url, headers={
                'User-Agent': 'TalkTuck-release-verification', **(headers or {})}), timeout=25)
        except (OSError, TimeoutError):
            if index == len(routes) - 1:
                raise


def release_metadata(tag):
    if tag == args.tag:
        return release
    with request(api + tag, alternate=True) as response:
        return json.load(response)


def sha256_file(path):
    digest = hashlib.sha256()
    with path.open('rb') as handle:
        while True:
            chunk = handle.read(1024 * 1024)
            if not chunk:
                break
            digest.update(chunk)
    return digest.hexdigest()


def asset_digest(meta):
    value = meta.get('digest') or ''
    assert re.fullmatch(r'sha256:[0-9a-f]{64}', value), f"Missing GitHub SHA-256 digest: {meta.get('name')}"
    return value.split(':', 1)[1]


def check_url(meta, tag):
    name = meta['name']
    assert meta['browser_download_url'] == f'https://github.com/xsg22/talktuck/releases/download/{tag}/{name}', f'Unexpected asset URL: {name}'


def verify_file(path, meta):
    assert meta['size'] == path.stat().st_size, f'Size differs from GitHub metadata: {path.name}'
    assert meta['digest'] == 'sha256:' + sha256_file(path), f'Downloaded bytes differ from GitHub asset digest: {path.name}'


def http_bytes(url):
    with request(url) as response:
        return response.read()


def ranged_download(meta, directory, tag):
    check_url(meta, tag)
    name = meta['name']
    expected = asset_digest(meta)
    total = meta['size']
    assert total > 0, f'Empty asset: {name}'
    directory.mkdir(parents=True, exist_ok=True)
    final = directory / name
    if final.is_file() and final.stat().st_size == total and sha256_file(final) == expected:
        verify_file(final, meta)
        return final
    chunks = directory / (name + '.chunks')
    chunks.mkdir(exist_ok=True)
    tasks = [(start, min(start + 4 * 1024 * 1024 - 1, total - 1)) for start in range(0, total, 4 * 1024 * 1024)]

    def chunk(bounds):
        start, end = bounds
        path = chunks / str(start)
        if path.is_file() and path.stat().st_size == end - start + 1:
            return
        for attempt in range(4):
            try:
                with request(meta['browser_download_url'], {'Range': f'bytes={start}-{end}'}, alternate=bool(attempt % 2)) as response:
                    assert response.status == 206 and response.headers['Content-Range'] == f'bytes {start}-{end}/{total}'
                    data = response.read()
                assert len(data) == end - start + 1
                path.write_bytes(data)
                return
            except Exception:
                if attempt == 3:
                    raise

    with concurrent.futures.ThreadPoolExecutor(max_workers=6) as pool:
        list(pool.map(chunk, tasks))
    partial = final.with_name(final.name + '.partial')
    with partial.open('wb') as stream:
        for start, _ in tasks:
            assert stream.tell() == start
            stream.write((chunks / str(start)).read_bytes())
    assert partial.stat().st_size == total and sha256_file(partial) == expected
    partial.replace(final)
    verify_file(final, meta)
    for start, _ in tasks:
        (chunks / str(start)).unlink()
    chunks.rmdir()
    print('Verified', name, total, flush=True)
    return final


def fetch_with_sidecar(name, directory):
    meta = assets[name]
    check_url(meta, args.tag)
    side_name = name + '.sha256'
    assert side_name in assets, f'Missing checksum asset: {side_name}'
    side_meta = assets[side_name]
    check_url(side_meta, args.tag)
    final = ranged_download(meta, directory, args.tag)
    checksum = http_bytes(side_meta['browser_download_url'])
    side_path = directory / side_name
    side_path.write_bytes(checksum)
    verify_file(side_path, side_meta)
    expected, filename = checksum.decode().split()
    assert filename == name and re.fullmatch('[0-9a-f]{64}', expected), f'Invalid checksum file: {side_name}'
    assert meta['digest'] == 'sha256:' + expected, f'Checksum file disagrees with GitHub digest: {name}'
    return final, expected


if args.metadata:
    release = json.loads(args.metadata.read_text(encoding='utf-8'))
else:
    with request(api + args.tag, alternate=True) as response:
        release = json.load(response)
assert release['tag_name'] == args.tag and not release['draft']
assert release['html_url'] == 'https://github.com/xsg22/talktuck/releases/tag/' + args.tag
assets = {asset['name']: asset for asset in release['assets']}
prefix = 'TalkTuck'
names = [f'{prefix}-{version}-arm64.{ext}' for ext in ['dmg', 'dmg.sha256', 'pkg', 'pkg.sha256']]
manifest_name = f'{prefix}-{version}-manifest.json'
assert all(name in assets for name in names), 'Missing release assets'
assert manifest_name in assets, 'Missing update manifest asset'
for name in names + [manifest_name]:
    check_url(assets[name], args.tag)

# Manifest: small JSON, verified against the release asset digest.
manifest_meta = assets[manifest_name]
manifest_path = dest / manifest_name
if not (manifest_path.is_file() and manifest_path.stat().st_size == manifest_meta['size']
        and sha256_file(manifest_path) == asset_digest(manifest_meta)):
    data = http_bytes(manifest_meta['browser_download_url'])
    assert len(data) == manifest_meta['size']
    manifest_path.write_bytes(data)
verify_file(manifest_path, manifest_meta)
manifest = json.loads(manifest_path.read_text(encoding='utf-8'))
assert manifest.get('schema') == 1 and str(manifest.get('version')) == version and isinstance(manifest.get('build'), int)
print('Verified', manifest_name, manifest_path.stat().st_size, flush=True)

with concurrent.futures.ThreadPoolExecutor(max_workers=2) as pool:
    list(pool.map(lambda extension: fetch_with_sidecar(f'{prefix}-{version}-arm64.{extension}', dest), ['dmg', 'pkg']))

delta_pattern = re.compile(re.escape(f'{prefix}-{version}-delta-') + r'([1-9][0-9]*)\.zip')
delta_names = [name for name in assets if delta_pattern.fullmatch(name)]
assert len(delta_names) <= 1, f'Multiple delta archives in one release: {sorted(delta_names)}'
delta_report = None
previous_report = None
report_names = names + [manifest_name]
if delta_names:
    delta_name = delta_names[0]
    from_build = int(delta_pattern.fullmatch(delta_name).group(1))
    assert f'{delta_name}.sha256' in assets, f'Missing checksum asset: {delta_name}.sha256'
    delta_meta = assets[delta_name]
    check_url(delta_meta, args.tag)
    assert delta_meta['size'] > 0
    delta_path, delta_sha = fetch_with_sidecar(delta_name, dest)
    with zipfile.ZipFile(delta_path) as archive:
        delta = json.loads(archive.read('delta.json'))
    assert delta.get('schema') == 1, 'Unsupported delta schema'
    assert int(delta['fromBuild']) == from_build and int(delta['toBuild']) == manifest['build'], 'Delta build numbers do not match archive name / manifest'
    assert str(delta.get('toVersion')) == version and delta.get('fromVersion'), 'Delta version metadata mismatch'
    from_tag = delta.get('fromTag')
    assert isinstance(from_tag, str) and from_tag.startswith('v') and re.fullmatch(r'[A-Za-z0-9._-]+', from_tag), 'Delta is missing the previous release tag (fromTag)'
    from_version = str(delta['fromVersion'])
    previous = release_metadata(from_tag)
    assert previous['tag_name'] == from_tag and not previous['draft'], f'Previous release not usable: {from_tag}'
    assert previous['html_url'] == 'https://github.com/xsg22/talktuck/releases/tag/' + from_tag
    previous_assets = {asset['name']: asset for asset in previous['assets']}
    previous_dmg_name = f'{prefix}-{from_version}-arm64.dmg'
    assert previous_dmg_name in previous_assets, f'Previous release {from_tag} lacks {previous_dmg_name}'
    previous_dmg_meta = previous_assets[previous_dmg_name]
    check_url(previous_dmg_meta, from_tag)
    previous_dir = dest / 'previous'
    previous_dmg = ranged_download(previous_dmg_meta, previous_dir, from_tag)
    delta_report = dict(name=delta_name, bytes=delta_path.stat().st_size, sha256=delta_sha,
                        fromBuild=from_build, fromVersion=from_version, fromTag=from_tag,
                        toBuild=manifest['build'], changed=len(delta['files']), removed=len(delta['removed']))
    previous_report = dict(tag=from_tag, url=previous['html_url'], dmg=previous_dmg_name,
                           bytes=previous_dmg.stat().st_size, sha256=asset_digest(previous_dmg_meta))
    report_names += [delta_name, delta_name + '.sha256']

report = dict(recorded_at=datetime.datetime.now(datetime.timezone.utc).isoformat(), releaseTag=args.tag,
              releaseURL=release['html_url'], allFourDownloaded=True, checksumFilesMatchPackages=True,
              allFourMatchGitHubDigest=True, manifestDownloaded=True, manifestMatchesGitHubDigest=True,
              deltaDownloaded=bool(delta_report), delta=delta_report, previousRelease=previous_report,
              assets=[dict(name=name, bytes=(dest / name).stat().st_size,
                           sha256=sha256_file(dest / name), url=assets[name]['browser_download_url']) for name in report_names])
args.report.parent.mkdir(parents=True, exist_ok=True)
args.report.write_text(json.dumps(report, indent=2) + '\n', encoding='utf-8')
extra = ', delta + previous release DMG' if delta_report else ''
print(f'PASS: actual GitHub asset downloads (DMG/PKG/manifest{extra}), package checksums and independent GitHub digests')

#!/bin/zsh
# Build and prove the incremental update archive for the current release.
#
# Reads the live version feed to find the previous published build. The previous manifest is taken
# from the live release's manifest asset (fast, normal path for every release published with the
# update pipeline). For a local rehearsal, --previous-app or --previous-dmg (or
# TALKTUCK_PREVIOUS_DMG) points at the real previous build; the archive is then also applied to a
# copy of that app, re-signed and checked. A release that predates the manifest asset has no
# in-app updater, so it is skipped unless a local previous build is supplied explicitly.
#
# Always verified before publishing:
#   1. verify-delta: applying the archive to the previous manifest yields the new manifest exactly;
#   2. when a real previous app is available: apply it, ad-hoc re-sign, `codesign --verify --deep --strict`,
#      and verify the patched bundle matches the new manifest entry for entry.
# When the delta is larger than the configured share of the full DMG, or any proof fails, the
# delta is discarded (exit 0) and the release falls back to full updates.
set -euo pipefail
cd "${0:A:h:h}"

usage() {
    cat <<'EOF'
用法：zsh Scripts/prepare-update-delta.zsh --app <TalkTuck.app> [--dist dist] [--feed-url URL] [--max-ratio 0.5]
      [--previous-app <上一版 TalkTuck.app>] [--previous-dmg <上一版 DMG>]

默认从线上 feed 的 manifest 地址读取上一版清单；提供 --previous-app 或 --previous-dmg 时改为从本地
真实上一版包生成清单并额外在副本上应用、重签、校验。成功生成并通过验证的增量包留在
dist/TalkTuck-<版本>-delta-<fromBuild>.zip(.sha256)；无需或不宜生成时退出 0，但不留下增量文件。
EOF
}

app=""
dist="dist"
feed_url="${TALKTUCK_UPDATE_FEED_URL:-https://talktuck.tech/version.json}"
max_ratio="0.5"
previous_app=""
previous_dmg="${TALKTUCK_PREVIOUS_DMG:-}"
while (( $# )); do
    case "$1" in
        --app) app="${2:-}"; shift 2 ;;
        --dist) dist="${2:-}"; shift 2 ;;
        --feed-url) feed_url="${2:-}"; shift 2 ;;
        --max-ratio) max_ratio="${2:-}"; shift 2 ;;
        --previous-app) previous_app="${2:-}"; shift 2 ;;
        --previous-dmg) previous_dmg="${2:-}"; shift 2 ;;
        -h|--help) usage; exit 0 ;;
        *) print -u2 "未知参数：$1"; usage >&2; exit 2 ;;
    esac
done
[[ -n "$app" && -d "$app" ]] || { print -u2 "缺少有效应用包：--app <TalkTuck.app>"; exit 2; }
app="${app:A}"

version="$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' Resources/Info.plist)"
build="$(/usr/libexec/PlistBuddy -c 'Print CFBundleVersion' Resources/Info.plist)"
dmg="$dist/TalkTuck-${version}-arm64.dmg"
[[ -f "$dmg" ]] || { print -u2 "缺少全量安装包：$dmg"; exit 1; }
# 清掉同一版本可能残留的旧增量包，避免本次跳过（或基准变化）时被发布脚本误上传。
/usr/bin/find "$dist" -maxdepth 1 -type f \( -name "TalkTuck-${version}-delta-*.zip" -o -name "TalkTuck-${version}-delta-*.zip.sha256" \) -delete

tmp="$(mktemp -d "${TMPDIR:-/tmp}/talktuck-delta.XXXXXX")"
mounted=0
cleanup() {
    if (( mounted )); then
        hdiutil detach "$tmp/prev-mnt" >/dev/null 2>&1 || true
    fi
    /bin/rm -rf "$tmp"
}
trap cleanup EXIT

skip() {
    print "跳过增量包：$*；将按全量更新发布。"
    exit 0
}

live_json="$(curl --noproxy '*' --retry 3 --retry-delay 2 --connect-timeout 8 --max-time 30 -fsSL "$feed_url" 2>/dev/null)" \
    || skip "无法读取线上 version.json"
print -r -- "$live_json" > "$tmp/live.json"

# 解析线上版本信息（版本、构建号、tag）与上一版清单候选地址。
info="$(python3 - "$tmp/live.json" <<'PY'
import json, sys
value = json.load(open(sys.argv[1]))
version = value.get('version')
build = value.get('build')
tag = value.get('tag')
if not version or not isinstance(build, int) or not isinstance(tag, str) or not tag:
    raise SystemExit(1)
print(version)
print(build)
print(tag)
PY
)" || skip "线上 version.json 格式不符合预期"
live_lines=("${(@f)info}")
prev_version="${live_lines[1]:-}"
prev_build="${live_lines[2]:-}"
prev_tag="${live_lines[3]:-}"
[[ "$prev_build" == <-> ]] || skip "线上构建号无效"
if (( prev_build >= build )); then
    skip "线上构建号 ${prev_build} 不低于当前构建号 ${build}"
fi
manifest_candidates="$(python3 - "$tmp/live.json" <<'PY'
import json, sys
value = json.load(open(sys.argv[1]))
sources = value.get('sources') or {}
def manifest_of(container):
    manifest = (container or {}).get('manifest') if isinstance(container, dict) else None
    if isinstance(manifest, dict):
        manifest = manifest.get('url')
    return manifest if isinstance(manifest, str) else ''
urls = []
for candidate in (
    manifest_of(sources.get('global')) if isinstance(sources, dict) else '',
    manifest_of(value),
    manifest_of(sources.get('cn')) if isinstance(sources, dict) else '',
):
    if candidate.startswith(('http://', 'https://')) and candidate not in urls:
        urls.append(candidate)
print('\n'.join(urls))
PY
)" || skip "线上 version.json 格式不符合预期"
prev_manifest_urls=("${(@f)manifest_candidates}")

new_manifest="$tmp/new-manifest.json"
python3 Scripts/update-delta.py manifest --app "$app" --version "$version" --build "$build" --out "$new_manifest" >/dev/null \
    || skip "无法从当前应用生成清单"

# 可选：本地真实上一版应用（直接目录，或 DMG 挂载），用于额外的应用/重签/校验演练。
prev_app=""
if [[ -n "$previous_dmg" ]]; then
    [[ -f "$previous_dmg" ]] || skip "指定的上一版 DMG 不存在：$previous_dmg"
    mkdir -p "$tmp/prev-mnt"
    hdiutil attach -readonly -nobrowse -noautoopen -mountpoint "$tmp/prev-mnt" "$previous_dmg" >/dev/null \
        || skip "无法挂载指定的上一版 DMG"
    mounted=1
    prev_app="$tmp/prev-mnt/TalkTuck.app"
    [[ -d "$prev_app" ]] || skip "指定的上一版 DMG 内缺少 TalkTuck.app"
elif [[ -n "$previous_app" ]]; then
    [[ -d "$previous_app" ]] || skip "指定的上一版应用不存在：$previous_app"
    prev_app="$previous_app"
fi

apply_proof=0
old_manifest="$tmp/old-manifest.json"
if [[ -n "$prev_app" ]]; then
    actual_version="$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' "$prev_app/Contents/Info.plist" 2>/dev/null || true)"
    actual_build="$(/usr/libexec/PlistBuddy -c 'Print CFBundleVersion' "$prev_app/Contents/Info.plist" 2>/dev/null || true)"
    [[ "$actual_version" == "$prev_version" && "$actual_build" == "$prev_build" ]] \
        || skip "指定的上一版应用是 ${actual_version:-未知}（${actual_build:-未知}），与线上 ${prev_version}（${prev_build}）不一致"
    python3 Scripts/update-delta.py manifest --app "$prev_app" --version "$prev_version" --build "$prev_build" --out "$old_manifest" >/dev/null \
        || skip "无法从上一版应用生成清单"
    apply_proof=1
elif (( ${#prev_manifest_urls} )); then
    manifest_ok=0
    for manifest_url in "${prev_manifest_urls[@]}"; do
        [[ "$manifest_url" == http://* || "$manifest_url" == https://* ]] || continue
        host="${${manifest_url#*://}%%/*}"
        print "下载上一版 ${prev_version}（${prev_build}）的更新清单（${host}）…"
        if curl --retry 2 --retry-delay 2 --connect-timeout 10 --max-time 180 -fsSL "$manifest_url" -o "$old_manifest" \
            && python3 - "$old_manifest" "$prev_version" "$prev_build" <<'PY'
import json, sys
path, version, build = sys.argv[1:4]
try:
    value = json.load(open(path))
except Exception as error:
    raise SystemExit(f'清单不是有效 JSON：{error}')
if value.get('schema') != 1 or not isinstance(value.get('files'), list):
    raise SystemExit('清单结构不符合预期')
if value.get('version') != version or value.get('build') != int(build):
    raise SystemExit(f"清单版本 {value.get('version')}（{value.get('build')}）与线上 {version}（{build}）不一致")
PY
        then
            manifest_ok=1
            break
        fi
        print "该来源不可用，尝试下一个清单地址…"
    done
    (( manifest_ok )) || skip "无法下载上一版清单"
else
    print "跳过增量包：线上版本 ${prev_version}（${prev_build}）的 feed 尚无更新清单；该版本客户端不含应用内更新器，本次按全量更新发布（如做本地演练可用 --previous-dmg 指定上一版 DMG）。"
    exit 0
fi

delta_zip="$tmp/delta.zip"
meta="$tmp/delta-meta.json"
python3 Scripts/update-delta.py delta --app "$app" --old-manifest "$old_manifest" --version "$version" --build "$build" \
    --from-tag "$prev_tag" --out-zip "$delta_zip" --out-meta "$meta" >/dev/null \
    || skip "增量包生成失败"
delta_sha="$(shasum -a 256 "$delta_zip" | cut -d' ' -f1)"

# 1) 清单级校验：按增量包重建的新清单必须与当前应用清单逐项一致。
print "验证增量包内容与新旧清单一致…"
python3 Scripts/update-delta.py verify-delta --old-manifest "$old_manifest" --new-manifest "$new_manifest" \
    --delta-zip "$delta_zip" --sha256 "$delta_sha" \
    || skip "增量包与新旧清单不一致"

# 2) 体积阈值：增量包不超过全量 DMG 的指定比例，否则本次只发全量更新。
if ! python3 - "$delta_zip" "$dmg" "$max_ratio" <<'PY'
import os, sys
pair, limit = sys.argv[1:3], float(sys.argv[3])
delta, full = os.path.getsize(pair[0]), os.path.getsize(pair[1])
ratio = delta / full if full else 1.0
print(f"增量包大小：{delta} 字节，全量 DMG：{full} 字节（{ratio:.1%}）")
sys.exit(0 if ratio <= limit else 1)
PY
then
    skip "增量包超过全量安装包的 $(python3 -c 'import sys; print(f"{float(sys.argv[1]):.0%}")' "$max_ratio")"
fi

# 3) 有真实上一版应用时，演练复制 → 应用 → 重签前核对清单 → 重签 → deep strict 校验。
if (( apply_proof )); then
    print "在上一版真实应用上演练增量更新、重签并核对清单…"
    mkdir -p "$tmp/apply"
    ditto "$prev_app" "$tmp/apply/TalkTuck.app" || skip "无法复制上一版应用用于验证"
    patched="$tmp/apply/TalkTuck.app"
    python3 Scripts/update-delta.py apply --app "$patched" --delta-zip "$delta_zip" --sha256 "$delta_sha" --to-build "$build" \
        || skip "增量包无法应用到上一版应用"
    # codesign 会重写主程序 Mach-O 的签名段（TalkTuckApp 字节随之变化），清单核对必须在重签前完成。
    python3 Scripts/update-delta.py verify --app "$patched" --manifest "$new_manifest" \
        || skip "增量更新后的应用与新清单不一致"
    codesign --force --sign - "$patched" >/dev/null 2>&1 || skip "增量更新后的应用重签失败"
    codesign --verify --deep --strict "$patched" >/dev/null 2>&1 || skip "增量更新后的应用签名校验失败"
    [[ "$(/usr/libexec/PlistBuddy -c 'Print CFBundleVersion' "$patched/Contents/Info.plist")" == "$build" ]] \
        || skip "增量更新后的构建号不匹配"
    /bin/rm -rf "$tmp/apply"
else
    print "上一版清单来自线上 Release 资产，清单级校验已通过；真实上一版应用上的应用演练由发布后 verify-published-release 完成。"
fi

delta_name="TalkTuck-${version}-delta-${prev_build}.zip"
delta_out="$dist/${delta_name}"
cp "$delta_zip" "$delta_out"
(cd "$dist" && shasum -a 256 "$delta_name" > "${delta_name}.sha256")
print "增量包已生成并通过验证：${delta_out}（基准构建 ${prev_build}，基准标签 ${prev_tag}）"

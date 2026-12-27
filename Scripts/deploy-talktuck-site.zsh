#!/bin/zsh
# 更新 TalkTuck.tech 四语言首页与 version.json，并在发布前/后校验。
# 服务器连接信息不写入仓库：从环境变量或未跟踪的本地配置读取。
set -euo pipefail
cd "${0:A:h:h}"

usage() {
    cat <<'EOF'
用法：zsh Scripts/deploy-talktuck-site.zsh <tag> [--dry-run]

tag 示例：v2.1.1-preview.2139
需要环境变量（可写入未跟踪的本地配置文件，默认 ~/.config/talktuck/site-deploy.env）：
  TALKTUCK_SITE_HOST         SSH 目标，如 root@example.com
  TALKTUCK_SITE_ROOT         服务器上的站点根目录
  TALKTUCK_SITE_KEY          SSH 私钥路径
  TALKTUCK_SITE_BACKUP_ROOT  可选，线上文件备份目录（默认站点父目录）
  TALKTUCK_SITE_UPLOAD_ROOT  可选，临时上传目录（默认同备份目录）
  TALKTUCK_SITE_CONFIG       可选，配置文件路径

脚本会先确认对应 GitHub Release 与四个资产存在，再备份线上文件、上传到临时目录、
校验哈希、原子替换四语言首页与 version.json，最后从公网读回验证。
--dry-run 只拉取线上文件并计算差异，不写入服务器。
EOF
}

fail() {
    print -u2 "官网发布失败：$*"
    exit 1
}

tag=""
dry_run=0
while (( $# )); do
    case "$1" in
        --dry-run) dry_run=1; shift ;;
        -h|--help) usage; exit 0 ;;
        -*) print -u2 "未知参数：$1"; usage >&2; exit 2 ;;
        *)
            [[ -z "$tag" ]] || { print -u2 '只能指定一个 tag'; exit 2; }
            tag="$1"; shift ;;
    esac
done
[[ -n "$tag" ]] || { usage >&2; exit 2; }
if [[ ! "$tag" =~ '^v([0-9]+\.[0-9]+\.[0-9]+)(-(preview|functional)\.[0-9]+)?$' ]]; then
    fail "无效 tag：${tag}"
fi
version="${match[1]}"
build=""
if [[ "$tag" == *-preview.* ]]; then
    build="${tag##*.}"
    [[ "$build" =~ '^[0-9]+$' ]] || fail "预览标签缺少构建号：${tag}"
else
    local_version="$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' Resources/Info.plist)"
    local_build="$(/usr/libexec/PlistBuddy -c 'Print CFBundleVersion' Resources/Info.plist)"
    [[ "$local_version" == "$version" ]] || fail "非 preview 标签需要本地 Info.plist 版本与 tag 一致（当前 ${local_version}，tag ${version}）"
    build="$local_build"
fi

config="${TALKTUCK_SITE_CONFIG:-${XDG_CONFIG_HOME:-$HOME/.config}/talktuck/site-deploy.env}"
if [[ -f "$config" ]]; then
    # shellcheck disable=SC1090
    source "$config"
fi
[[ -n "${TALKTUCK_SITE_HOST:-}" ]] || fail "缺少 TALKTUCK_SITE_HOST（可写入 ${config}）"
[[ -n "${TALKTUCK_SITE_ROOT:-}" ]] || fail "缺少 TALKTUCK_SITE_ROOT（可写入 ${config}）"
[[ -n "${TALKTUCK_SITE_KEY:-}" ]] || fail "缺少 TALKTUCK_SITE_KEY（可写入 ${config}）"
[[ -r "$TALKTUCK_SITE_KEY" ]] || fail "SSH 私钥不可读：${TALKTUCK_SITE_KEY}"
command -v ssh >/dev/null && command -v scp >/dev/null && command -v curl >/dev/null || fail '缺少 ssh/scp/curl'
command -v gh >/dev/null || fail '找不到 gh CLI，无法确认 GitHub Release'
gh auth status >/dev/null 2>&1 || fail 'gh 尚未登录，无法确认 GitHub Release'

pkg="TalkTuck-${version}-arm64.pkg"
dmg="TalkTuck-${version}-arm64.dmg"
tmp="$(mktemp -d "${TMPDIR:-/tmp}/talktuck-site-deploy.XXXXXX")"
trap 'rm -rf "$tmp"' EXIT
mkdir -p "$tmp/live/en" "$tmp/live/ja" "$tmp/live/ko" "$tmp/new/en" "$tmp/new/ja" "$tmp/new/ko"

# 1. 门禁：先确认 GitHub Release 和四个资产真实存在，避免官网指向空包。
gh release view "$tag" --repo xsg22/talktuck --json tagName,isDraft,isPrerelease,url,assets > "$tmp/release.json" \
    || fail "GitHub Release ${tag} 不存在"
python3 - "$tmp/release.json" "$tag" "$dmg" "$pkg" <<'PY'
import json, sys
report = json.load(open(sys.argv[1]))
tag, dmg, pkg = sys.argv[2:5]
assert report['tagName'] == tag and not report['isDraft'], 'Release 状态不符'
names = {item['name'] for item in report['assets']}
expected = {dmg, dmg + '.sha256', pkg, pkg + '.sha256'}
missing = sorted(expected - names)
assert not missing, f'Release 缺少资产：{missing}'
print(f"GitHub Release 已确认：{report['url']}（{len(expected)} 个资产）")
PY

SSH_OPTIONS=(-i "$TALKTUCK_SITE_KEY" -o IdentitiesOnly=yes -o BatchMode=yes -o StrictHostKeyChecking=yes -o ConnectTimeout=10)

ssh_retry() {
    local payload="$1" attempt output
    for attempt in 1 2 3; do
        if output=$(ssh "${SSH_OPTIONS[@]}" "$TALKTUCK_SITE_HOST" "$payload" 2>&1); then
            print -r -- "$output"
            return 0
        fi
        print -u2 "SSH 第 ${attempt} 次失败：${output}"
        sleep 2
    done
    return 1
}

scp_download() {
    local remote="$1" local_file="$2" attempt output
    for attempt in 1 2 3; do
        if output=$(scp "${SSH_OPTIONS[@]}" "${TALKTUCK_SITE_HOST}:${remote}" "$local_file" 2>&1); then
            return 0
        fi
        print -u2 "SCP 下载第 ${attempt} 次失败：${output}"
        sleep 2
    done
    return 1
}

scp_upload() {
    local local_file="$1" remote="$2" attempt output
    for attempt in 1 2 3; do
        if output=$(scp "${SSH_OPTIONS[@]}" "$local_file" "${TALKTUCK_SITE_HOST}:${remote}" 2>&1); then
            return 0
        fi
        print -u2 "SCP 上传第 ${attempt} 次失败：${output}"
        sleep 2
    done
    return 1
}

# 2. 拉取线上当前五个文件，按线上实际 tag/version 做替换，不信任本地旧副本。
for rel in index.html version.json en/index.html ja/index.html ko/index.html; do
    scp_download "${TALKTUCK_SITE_ROOT}/${rel}" "$tmp/live/${rel}" \
        || fail "无法从服务器读取 ${rel}"
done

old_tag="$(python3 - "$tmp/live/version.json" <<'PY'
import json, sys
value = json.load(open(sys.argv[1]))
assert value.get('version') and value.get('tag'), '线上 version.json 缺少 version/tag'
print(value['tag'])
PY
)" || fail '线上 version.json 格式异常'
old_version="$(python3 - "$tmp/live/version.json" <<'PY'
import json, sys
print(json.load(open(sys.argv[1]))['version'])
PY
)"

changed="$(python3 - "$tmp/live" "$tmp/new" "$tag" "$version" "$build" <<'PY'
import json, sys
from pathlib import Path
live, new = Path(sys.argv[1]), Path(sys.argv[2])
tag, version, build = sys.argv[3:6]
old = json.loads((live / 'version.json').read_text())
old_tag, old_version = old['tag'], old['version']
old_pkg = f'TalkTuck-{old_version}-arm64'
new_pkg = f'TalkTuck-{version}-arm64'
download = f'https://github.com/xsg22/talktuck/releases/download/{tag}/{new_pkg}.pkg'
page = f'https://github.com/xsg22/talktuck/releases/tag/{tag}'
changed = 0
for rel in ['index.html', 'en/index.html', 'ja/index.html', 'ko/index.html']:
    before = (live / rel).read_text()
    after = before
    if old_tag != tag:
        if old_tag in after:
            after = after.replace(old_tag, tag)
        elif tag not in after:
            raise SystemExit(f'{rel}: 找不到线上 tag {old_tag}，拒绝盲目替换')
    if old_pkg != new_pkg and old_pkg in after:
        after = after.replace(old_pkg, new_pkg)
    if tag not in after or new_pkg not in after:
        raise SystemExit(f'{rel}: 更新后缺少 {tag} 或 {new_pkg} 链接')
    if old_tag != tag and old_tag in after:
        raise SystemExit(f'{rel}: 仍残留旧 tag {old_tag}')
    if before != after:
        changed += 1
    (new / rel).write_text(after)
new_json = dict(old)
new_json.update({
    'version': version,
    'build': int(build),
    'tag': tag,
    'page': page,
    'download': download,
})
if old != new_json:
    changed += 1
(new / 'version.json').write_text(json.dumps(new_json, separators=(',', ':')) + '\n')
print(changed)
PY
)" || fail '线上页面结构与预期不符，未做任何修改'

if [[ "$changed" == 0 ]]; then
    print "官网已是目标版本 ${tag}，无需更新。"
    exit 0
fi

if (( dry_run )); then
    print "dry-run：将更新 ${changed} 个文件到 ${tag}（未写入服务器）。"
    exit 0
fi

# 3. 备份线上五个文件，上传到非公开临时目录，校验哈希后原子替换。
stamp="$(ssh_retry 'date +%Y%m%d-%H%M')" || fail '无法获取服务器时间'
backup_root="${TALKTUCK_SITE_BACKUP_ROOT:-$(dirname "$TALKTUCK_SITE_ROOT")}"
upload_root="${TALKTUCK_SITE_UPLOAD_ROOT:-$backup_root}"
backup="${backup_root}/backup-talktuck-${version//./}-${stamp}"
upload="${upload_root}/talktuck-upload-${version//./}-${stamp}"

ssh_retry "set -e
mkdir -p '$backup/en' '$backup/ja' '$backup/ko' '$upload/en' '$upload/ja' '$upload/ko'
cp -a '$TALKTUCK_SITE_ROOT/index.html' '$TALKTUCK_SITE_ROOT/version.json' '$backup/'
for lang in en ja ko; do cp -a '$TALKTUCK_SITE_ROOT'/\$lang/index.html '$backup'/\$lang/index.html; done
find '$backup' -type f | wc -l" >/dev/null \
    || fail "备份线上文件失败；未修改线上页面"

(cd "$tmp/new" && shasum -a 256 index.html version.json en/index.html ja/index.html ko/index.html > manifest.sha256)
for rel in index.html version.json en/index.html ja/index.html ko/index.html manifest.sha256; do
    scp_upload "$tmp/new/${rel}" "${upload}/${rel}" || fail "上传临时文件失败：${rel}"
done
ssh_retry "cd '$upload' && sha256sum -c manifest.sha256" >/dev/null \
    || fail "临时上传文件哈希校验失败；线上文件未改动，备份位于 ${backup}"

deploy_log="$tmp/deploy.log"
ssh_retry "set -e
cd '$upload'
sha256sum -c manifest.sha256 >/dev/null
for rel in index.html version.json en/index.html ja/index.html ko/index.html; do
    install -m 644 '$upload'/\$rel '$TALKTUCK_SITE_ROOT'/\$rel.new
    mv -f '$TALKTUCK_SITE_ROOT'/\$rel.new '$TALKTUCK_SITE_ROOT'/\$rel
done
cd '$TALKTUCK_SITE_ROOT'
sha256sum -c '$upload/manifest.sha256' >/dev/null
cat version.json
rm -rf '$upload'
if command -v systemctl >/dev/null 2>&1; then systemctl is-active caddy; fi" > "$deploy_log" \
    || fail "服务器替换或校验失败；请检查日志并用备份回退：${backup}"
cat "$deploy_log"
[[ "$(tail -n 1 "$deploy_log")" == "active" || "$(grep -c 'active' "$deploy_log")" -ge 1 ]] \
    || print -u2 "提示：未确认 caddy 状态，请检查服务器服务。"

# 4. 从公网读回验证 version.json 与四语言页面。
verify_base="https://talktuck.tech"
version_json="$(curl --noproxy '*' --retry 4 --retry-delay 2 --connect-timeout 8 --max-time 30 -fsSL "${verify_base}/version.json")" \
    || fail "公网无法读取 ${verify_base}/version.json；备份位于 ${backup}"
python3 - "$version_json" "$tag" "$version" "$build" <<'PY' || fail "公网 version.json 内容不符合预期；备份位于 ${backup}"
import json, sys
value = json.loads(sys.argv[1])
tag, version, build = sys.argv[2:5]
assert value['version'] == version and value['build'] == int(build)
assert value['tag'] == tag and value['page'].endswith('/' + tag)
assert value['download'].endswith(f'/releases/download/{tag}/TalkTuck-{version}-arm64.pkg')
PY
for route in / /en/ /ja/ /ko/; do
    page_file="$tmp/public-$(echo "$route" | tr '/' '_').html"
    curl --noproxy '*' --retry 4 --retry-delay 2 --connect-timeout 8 --max-time 30 -fsSL \
        "${verify_base}${route}" -o "$page_file" || fail "公网无法读取 ${verify_base}${route}；备份位于 ${backup}"
    grep -Fq "https://github.com/xsg22/talktuck/releases/download/${tag}/${pkg}" "$page_file" \
        || fail "公网 ${route} 未包含新的下载链接；备份位于 ${backup}"
    if [[ "$old_tag" != "$tag" ]]; then
        if grep -Eq "${old_tag}|TalkTuck-${old_version}-arm64" "$page_file"; then
            fail "公网 ${route} 仍包含旧版本链接；备份位于 ${backup}"
        fi
    fi
done

print "官网已更新：${tag}"
print "  下载地址：https://github.com/xsg22/talktuck/releases/download/${tag}/${pkg}"
print "  线上备份：${backup}"
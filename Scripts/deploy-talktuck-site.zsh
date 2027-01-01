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

脚本会先确认对应 GitHub Release 与四个资产存在；若本机配置了
~/.config/talktuck/qiniu.env（或 TALKTUCK_QINIU_CONFIG），会先把 Release 全部资产镜像到
七牛云 CDN（dl.talktuck.tech）并逐个验证 HTTPS 可下载，再让首页默认链接与 version.json 顶层字段
指向国内 CDN，同时写入 sources.cn（七牛）与 sources.global（GitHub）两套地址，并在首页注入
地区选路脚本（大陆/港澳台优先国内 CDN，其他地区优先海外源，不可达时自动回退）。
随后备份线上文件、上传到临时目录、校验哈希、原子替换四语言首页与 version.json，最后从公网读回验证。
--dry-run 只拉取线上文件并计算差异，不写入服务器也不上传 CDN。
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
qiniu_enabled=0
qiniu_config="${TALKTUCK_QINIU_CONFIG:-${XDG_CONFIG_HOME:-$HOME/.config}/talktuck/qiniu.env}"
if [[ -f "$qiniu_config" ]]; then
    # shellcheck disable=SC1090
    source "$qiniu_config"
    if [[ -n "${TALKTUCK_QINIU_ACCESS_KEY:-}" && -n "${TALKTUCK_QINIU_SECRET_KEY:-}" && -n "${TALKTUCK_QINIU_CDN_BASE:-}" ]]; then
        qiniu_enabled=1
    fi
fi
cdn_base="${TALKTUCK_QINIU_CDN_BASE:-}"
cdn_base="${cdn_base%/}"
if (( qiniu_enabled )); then
    [[ "$cdn_base" == https://* ]] || fail "TALKTUCK_QINIU_CDN_BASE 必须是 https:// 地址"
    command -v curl >/dev/null || fail '缺少 curl，无法上传七牛 CDN'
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

# 1b. 配了七牛云时，先把 Release 资产镜像到国内 CDN 并逐个验证公网 HTTPS 可下载；
# 任何上传或校验失败都在修改线上页面之前中止。
if (( qiniu_enabled )); then
    if (( dry_run )); then
        python3 Scripts/qiniu-release.py plan --tag "$tag" --release-json "$tmp/release.json" \
            --config "$qiniu_config" --out "$tmp/qiniu-urls.json" \
            || fail '计算七牛 CDN 地址失败'
    else
        print "同步 Release 资产到国内 CDN（${cdn_base}）…"
        python3 Scripts/qiniu-release.py upload --tag "$tag" --dist dist --release-json "$tmp/release.json" \
            --fallback-dir "$tmp/qiniu-download" --config "$qiniu_config" --out "$tmp/qiniu-urls.json" \
            || fail '七牛 CDN 上传或校验失败；未修改线上页面'
    fi
fi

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

changed="$(python3 - "$tmp/live" "$tmp/new" "$tag" "$version" "$build" "$tmp/release.json" "$cdn_base" "$tmp/qiniu-urls.json" <<'PY'
import json, re, sys
from pathlib import Path
live, new = Path(sys.argv[1]), Path(sys.argv[2])
tag, version, build = sys.argv[3:6]
release = json.load(open(sys.argv[6]))
cdn_base = (sys.argv[7] if len(sys.argv) > 7 else '').rstrip('/')
qiniu_path = Path(sys.argv[8]) if len(sys.argv) > 8 else None
qiniu = json.loads(qiniu_path.read_text()) if qiniu_path and qiniu_path.is_file() else None
old = json.loads((live / 'version.json').read_text())
old_tag, old_version = old['tag'], old['version']
old_pkg = f'TalkTuck-{old_version}-arm64'
new_pkg = f'TalkTuck-{version}-arm64'
page = f'https://github.com/xsg22/talktuck/releases/tag/{tag}'
github_base = f'https://github.com/xsg22/talktuck/releases/download/{tag}'
assets = {item['name']: item for item in release['assets']}
def asset_sha256(asset):
    digest = asset.get('digest') or ''
    assert re.fullmatch(r'sha256:[0-9a-f]{64}', digest), f"资产缺少 GitHub SHA-256 摘要：{asset['name']}"
    return digest.split(':', 1)[1]
if qiniu is not None:
    assert qiniu.get('tag') == tag, '七牛映射的 tag 与本次发布不一致'
    assert qiniu.get('cdnBase', '').rstrip('/') == cdn_base, '七牛映射的 CDN 地址与配置不一致'
def github_asset_url(name):
    assert name in assets, f'Release 缺少资产：{name}'
    return f'{github_base}/{name}'
def cdn_asset_url(name):
    assert qiniu is not None and name in assets, f'缺少七牛映射或 Release 资产：{name}'
    entry = (qiniu.get('assets') or {}).get(name)
    assert entry and entry.get('url'), f'七牛映射缺少资产：{name}'
    assert entry['url'].startswith(cdn_base + '/'), f'七牛资产 URL 不在 CDN 域名下：{entry["url"]}'
    assert int(entry.get('size')) == int(assets[name]['size']), f'七牛映射大小与 Release 不一致：{name}'
    assert entry.get('sha256') == asset_sha256(assets[name]), f'七牛映射 SHA-256 与 Release 不一致：{name}'
    return entry['url']
def primary_asset_url(name):
    return cdn_asset_url(name) if qiniu is not None else github_asset_url(name)

pkg_name = f'TalkTuck-{version}-arm64.pkg'
dmg_name = f'TalkTuck-{version}-arm64.dmg'
manifest_name = f'TalkTuck-{version}-manifest.json'
assert manifest_name in assets, f'Release 缺少应用清单资产：{manifest_name}'
assert dmg_name in assets, f'Release 缺少全量 DMG 资产：{dmg_name}'
download = primary_asset_url(pkg_name)
changed = 0

# 官网默认给出国内地址（或没有七牛时的 GitHub 地址）；拿到 version.json 后由页面脚本用
# HEAD 只判断两个来源是否可达，再按系统时区选择：大陆/港澳台优先国内 CDN，其他地区优先海外源。
# 不比较 HEAD 延迟——首包快不代表安装包下载快，实测海外源 HEAD 更快但吞吐远低于七牛。
# 首选不可达时回退另一个可达来源；脚本被禁用或两边都失败时保留服务端写入的默认地址。
REGION_SCRIPT = r"""<script data-talktuck-download-region>
(function () {
  var links = Array.prototype.slice.call(document.querySelectorAll('a[href*="TalkTuck-"][href$=".pkg"]'));
  if (!links.length || !window.fetch || !window.AbortController) return;
  fetch('/version.json', { cache: 'no-store' }).then(function (response) {
    return response.ok ? response.json() : null;
  }).then(function (feed) {
    var sources = feed && feed.sources;
    if (!sources || !sources.cn || !sources.global) return;
    var cn = sources.cn.download;
    var globalURL = sources.global.download;
    if (typeof cn !== 'string' || typeof globalURL !== 'string') return;
    if (!/^https:\/\//.test(cn) || !/^https:\/\//.test(globalURL) || cn === globalURL) return;
    function probe(url) {
      return new Promise(function (resolve) {
        var controller = new AbortController();
        var timer = setTimeout(function () { controller.abort(); resolve(false); }, 2000);
        fetch(url, { method: 'HEAD', mode: 'no-cors', cache: 'no-store', redirect: 'follow', signal: controller.signal })
          .then(function () { clearTimeout(timer); resolve(true); })
          .catch(function () { clearTimeout(timer); resolve(false); });
      });
    }
    function prefersChina() {
      try {
        var zone = Intl.DateTimeFormat().resolvedOptions().timeZone || '';
        if (zone) return /^Asia\/(Shanghai|Chongqing|Harbin|Urumqi|Kashgar|Hong_Kong|Macau|Taipei)$/i.test(zone);
      } catch (error) {}
      return /^zh-(CN|Hans)/i.test(navigator.language || '');
    }
    Promise.all([probe(cn), probe(globalURL)]).then(function (reachable) {
      var chosen = null;
      if (reachable[0] && reachable[1]) chosen = prefersChina() ? cn : globalURL;
      else if (reachable[0]) chosen = cn;
      else if (reachable[1]) chosen = globalURL;
      if (!chosen) return;
      links.forEach(function (link) { link.setAttribute('href', chosen); });
    });
  }).catch(function () {});
})();
</script>"""
def inject_region_script(html):
    html = re.sub(r'<script data-talktuck-download-region>.*?</script>\s*', '', html, flags=re.S)
    if '</body>' in html:
        head, tail = html.rsplit('</body>', 1)
        return head + REGION_SCRIPT + '\n</body>' + tail
    return html + REGION_SCRIPT

pkg_pattern = re.compile(r'https?://[^"\'\s<>]*/TalkTuck-' + re.escape(old_version) + r'-arm64\.pkg')
for rel in ['index.html', 'en/index.html', 'ja/index.html', 'ko/index.html']:
    before = (live / rel).read_text()
    after = pkg_pattern.sub(download, before)
    if old_tag != tag:
        if old_tag in after:
            after = after.replace(old_tag, tag)
        elif tag not in after:
            raise SystemExit(f'{rel}: 找不到线上 tag {old_tag}，拒绝盲目替换')
    if old_pkg != new_pkg and old_pkg in after:
        after = after.replace(old_pkg, new_pkg)
    if qiniu is not None:
        after = inject_region_script(after)
    if download not in after:
        raise SystemExit(f'{rel}: 更新后缺少新的下载链接 {download}')
    if tag not in after or new_pkg not in after:
        raise SystemExit(f'{rel}: 更新后缺少 {tag} 或 {new_pkg} 链接')
    if old_tag != tag and old_tag in after:
        raise SystemExit(f'{rel}: 仍残留旧 tag {old_tag}')
    if old_tag != tag and old_version != version and old_pkg in after:
        raise SystemExit(f'{rel}: 仍残留旧安装包名 {old_pkg}')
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
# 应用内增量/完整更新信息全部从该 Release 的资产与 GitHub 摘要推导；每次部署都重建，
# 避免上一版的 manifest/delta/full/sources 残留在新版本 feed 里。
# 顶层兼容字段 = 国内 CDN（没有七牛时 = GitHub）；sources 同时给出 cn 与 global 两套同字节地址，
# 新客户端按系统地区/时区选路并在下载失败时回退，旧客户端仍读顶层字段。
for key in ('manifest', 'delta', 'full', 'sources'):
    new_json.pop(key, None)
new_json['manifest'] = primary_asset_url(manifest_name)
delta_pattern = re.compile(re.escape(f'TalkTuck-{version}-delta-') + r'([1-9][0-9]*)\.zip')
delta_names = [name for name in assets if delta_pattern.fullmatch(name)]
if len(delta_names) > 1:
    raise SystemExit(f'同一版本出现多个增量包：{sorted(delta_names)}')
delta_name = None
delta_from_build = None
if delta_names:
    delta_name = delta_names[0]
    delta_from_build = int(delta_pattern.fullmatch(delta_name).group(1))
    if delta_from_build >= int(build):
        raise SystemExit(f'增量包基准构建号不合法：{delta_from_build} >= {build}')
    asset = assets[delta_name]
    new_json['delta'] = {
        'fromBuild': delta_from_build,
        'url': primary_asset_url(delta_name),
        'size': int(asset['size']),
        'sha256': asset_sha256(asset),
    }
asset = assets[dmg_name]
new_json['full'] = {
    'url': primary_asset_url(dmg_name),
    'size': int(asset['size']),
    'sha256': asset_sha256(asset),
}
if qiniu is not None:
    def build_source(asset_url):
        source = {
            'download': asset_url(pkg_name),
            'manifest': asset_url(manifest_name),
            'full': {
                'url': asset_url(dmg_name),
                'size': int(assets[dmg_name]['size']),
                'sha256': asset_sha256(assets[dmg_name]),
            },
        }
        if delta_name is not None:
            source['delta'] = {
                'fromBuild': delta_from_build,
                'url': asset_url(delta_name),
                'size': int(assets[delta_name]['size']),
                'sha256': asset_sha256(assets[delta_name]),
            }
        return source
    new_json['sources'] = {
        'cn': build_source(cdn_asset_url),
        'global': build_source(github_asset_url),
    }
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
if (( qiniu_enabled )); then
    download_url="$(python3 - "$tmp/qiniu-urls.json" "$pkg" <<'PY'
import json, sys
mapping = json.load(open(sys.argv[1]))
entry = mapping['assets'].get(sys.argv[2])
assert entry and entry.get('url'), f'缺失 CDN 映射：{sys.argv[2]}'
print(entry['url'])
PY
)" || fail '读取七牛 CDN 映射失败'
else
    download_url="https://github.com/xsg22/talktuck/releases/download/${tag}/${pkg}"
fi
version_json="$(curl --noproxy '*' --retry 4 --retry-delay 2 --connect-timeout 8 --max-time 30 -fsSL "${verify_base}/version.json")" \
    || fail "公网无法读取 ${verify_base}/version.json；备份位于 ${backup}"
python3 - "$version_json" "$tag" "$version" "$build" "$download_url" "$tmp/qiniu-urls.json" "$tmp/release.json" <<'PY' || fail "公网 version.json 内容不符合预期；备份位于 ${backup}"
import json, re, sys
from pathlib import Path
value = json.loads(sys.argv[1])
tag, version, build, download_url, qiniu_path, release_path = sys.argv[2:8]
assert value['version'] == version and value['build'] == int(build)
assert value['tag'] == tag and value['page'].endswith('/' + tag)
assert value['download'] == download_url
mapping = json.loads(Path(qiniu_path).read_text()) if Path(qiniu_path).is_file() else None
release_assets = {asset['name']: asset for asset in json.loads(Path(release_path).read_text())['assets']}
def release_sha(name):
    return release_assets[name]['digest'].split(':', 1)[1]
if mapping is not None:
    assets = mapping['assets']
    base = mapping['cdnBase'].rstrip('/')
    def assert_cdn(name, actual_url, actual_size, actual_sha):
        entry = assets.get(name)
        expected = release_assets.get(name)
        assert entry and entry.get('url') == actual_url, f'{name} 的 URL 不是七牛 CDN 地址'
        assert actual_url.startswith(base + '/'), f'{name} 不在 CDN 域名下：{actual_url}'
        assert expected and int(entry['size']) == int(expected['size']) == int(actual_size), f'{name} 大小不一致'
        assert entry['sha256'] == release_sha(name) == actual_sha, f'{name} SHA-256 不一致'
    pkg_name = f'TalkTuck-{version}-arm64.pkg'
    assert_cdn(pkg_name, value['download'], release_assets[pkg_name]['size'], release_sha(pkg_name))
    manifest_name = f'TalkTuck-{version}-manifest.json'
    manifest = assets.get(manifest_name)
    assert manifest and value.get('manifest') == manifest['url'], 'manifest 地址不是七牛 CDN 地址'
    full = value.get('full') or {}
    dmg_name = f'TalkTuck-{version}-arm64.dmg'
    assert_cdn(dmg_name, full.get('url'), full.get('size', 0), full.get('sha256', ''))
    if 'delta' in value:
        delta = value['delta']
        assert isinstance(delta['fromBuild'], int) and 0 < delta['fromBuild'] < int(build)
        delta_name = f'TalkTuck-{version}-delta-{delta["fromBuild"]}.zip'
        assert_cdn(delta_name, delta.get('url'), delta.get('size', 0), delta.get('sha256', ''))
    sources = value.get('sources')
    assert isinstance(sources, dict) and set(sources) == {'cn', 'global'}, '缺少国内/海外双来源映射'
    cn, global_source = sources['cn'], sources['global']
    assert cn.get('download') == value['download'] and cn.get('manifest') == value.get('manifest'), 'cn 来源与顶层字段不一致'
    assert cn.get('full') == value.get('full') and cn.get('delta') == value.get('delta'), 'cn 更新包与顶层字段不一致'
    github_base = f'https://github.com/xsg22/talktuck/releases/download/{tag}'
    assert global_source.get('download') == f'{github_base}/{pkg_name}', 'global 下载地址不是 GitHub Release 地址'
    assert global_source.get('manifest') == f'{github_base}/{manifest_name}', 'global manifest 地址不是 GitHub Release 地址'
    global_full = global_source.get('full') or {}
    assert global_full.get('url') == f'{github_base}/{dmg_name}', 'global full 地址不是 GitHub Release 地址'
    assert global_full.get('size') == value['full']['size'] and global_full.get('sha256') == value['full']['sha256'], 'global full 元数据不一致'
    if 'delta' in value:
        global_delta = global_source.get('delta') or {}
        assert global_delta.get('fromBuild') == value['delta']['fromBuild'], 'global delta 基准构建号不一致'
        assert global_delta.get('url') == f'{github_base}/{delta_name}', 'global delta 地址不是 GitHub Release 地址'
        assert global_delta.get('size') == value['delta']['size'] and global_delta.get('sha256') == value['delta']['sha256'], 'global delta 元数据不一致'
else:
    base = f'https://github.com/xsg22/talktuck/releases/download/{tag}'
    assert value['download'] == f'{base}/TalkTuck-{version}-arm64.pkg'
    assert value.get('manifest') == f'{base}/TalkTuck-{version}-manifest.json'
    assert value.get('sources') is None, '未启用七牛时不应写入区域来源'
    full = value.get('full') or {}
    assert full.get('url') == f'{base}/TalkTuck-{version}-arm64.dmg'
    assert full.get('size', 0) > 0 and re.fullmatch(r'[0-9a-f]{64}', full.get('sha256', ''))
    if 'delta' in value:
        delta = value['delta']
        assert isinstance(delta['fromBuild'], int) and 0 < delta['fromBuild'] < int(build)
        assert delta['url'] == f'{base}/TalkTuck-{version}-delta-{delta["fromBuild"]}.zip'
        assert delta['size'] > 0 and re.fullmatch(r'[0-9a-f]{64}', delta['sha256'])
PY
for route in / /en/ /ja/ /ko/; do
    page_file="$tmp/public-$(echo "$route" | tr '/' '_').html"
    curl --noproxy '*' --retry 4 --retry-delay 2 --connect-timeout 8 --max-time 30 -fsSL \
        "${verify_base}${route}" -o "$page_file" || fail "公网无法读取 ${verify_base}${route}；备份位于 ${backup}"
    grep -Fq "$download_url" "$page_file" \
        || fail "公网 ${route} 未包含新的下载链接；备份位于 ${backup}"
    if (( qiniu_enabled )); then
        grep -Fq 'data-talktuck-download-region' "$page_file" \
            || fail "公网 ${route} 缺少国内/海外地区选路脚本；备份位于 ${backup}"
    fi
    if [[ "$old_tag" != "$tag" ]]; then
        if grep -Fq "$old_tag" "$page_file"; then
            fail "公网 ${route} 仍包含旧 tag ${old_tag}；备份位于 ${backup}"
        fi
        if [[ "$old_version" != "$version" ]] && grep -Fq "TalkTuck-${old_version}-arm64" "$page_file"; then
            fail "公网 ${route} 仍包含旧版本链接；备份位于 ${backup}"
        fi
    fi
done

print "官网已更新：${tag}"
print "  下载地址：${download_url}"
print "  线上备份：${backup}"
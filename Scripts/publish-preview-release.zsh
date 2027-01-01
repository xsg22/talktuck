#!/bin/zsh
set -euo pipefail
cd "${0:A:h:h}"

usage() {
    cat <<'EOF'
用法：zsh Scripts/publish-preview-release.zsh [--dry-run] [--site]

从干净的 main 发布当前版本的 preview 预发布包：
1. 发布门禁（敏感信息、大模型新增内容审查、禁止文件、版本/tag/发布说明/README、提交范围）
2. 本地回归、构建、签名与包校验（Scripts/release.zsh --candidate）
3. 推送 main、创建并推送 v<版本>-preview.<构建号> 标签
4. 创建 GitHub prerelease，上传 DMG/PKG 和 SHA-256 四个资产
5. 可选 --site：发布后执行 Scripts/deploy-talktuck-site.zsh 更新 TalkTuck.tech

--dry-run 只运行门禁与前置检查，不构建、不推送、不发布。
EOF
}

dry_run=0
with_site=0
while (( $# )); do
    case "$1" in
        --dry-run) dry_run=1; shift ;;
        --site) with_site=1; shift ;;
        -h|--help) usage; exit 0 ;;
        *) print -u2 "未知参数：$1"; usage >&2; exit 2 ;;
    esac
done

fail() {
    print -u2 "发布失败：$*"
    exit 1
}

repo="${TALKTUCK_GITHUB_REPO:-xsg22/talktuck}"
release_exists() {
    local output
    if output=$(gh api "repos/${repo}/releases/tags/${tag}" 2>&1); then
        return 0
    fi
    if [[ "$output" == *'"status":"404"'* || "$output" == *'HTTP 404'* ]]; then
        return 1
    fi
    fail "无法确认 GitHub Release ${tag} 状态：${output}"
}

version="$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' Resources/Info.plist)"
build="$(/usr/libexec/PlistBuddy -c 'Print CFBundleVersion' Resources/Info.plist)"
tag="v${version}-preview.${build}"
notes="Docs/releases/${version}-preview-${build}.md"
pkg="TalkTuck-${version}-arm64.pkg"
dmg="TalkTuck-${version}-arm64.dmg"
manifest="TalkTuck-${version}-manifest.json"

command -v gh >/dev/null || fail '找不到 gh CLI，无法发布 GitHub Release'
gh auth status >/dev/null 2>&1 || fail 'gh 尚未登录，请先完成 GitHub 认证'
command -v uv >/dev/null 2>&1 || true
py312="${ASR_BUILD_PYTHON:-}"
if [[ -z "$py312" ]] && command -v uv >/dev/null 2>&1; then
    py312="$(uv python find 3.12 2>/dev/null || true)"
fi
[[ -n "$py312" ]] || py312="$(command -v python3.12 2>/dev/null || true)"
[[ -x "$py312" ]] || fail '找不到 Python 3.12（可用 uv python install 3.12 或设置 ASR_BUILD_PYTHON）'
export PATH="${py312:h}:$PATH"
export ASR_BUILD_PYTHON="$py312"

branch="$(git branch --show-current)"
[[ "$branch" == "main" ]] || fail "发布必须从 main 分支进行，当前分支：${branch:-detached HEAD}"
[[ -z "$(git status --porcelain)" ]] || fail '工作区不干净：请先提交或清理改动，发布必须从干净提交构建'
git fetch origin main --tags >/dev/null 2>&1 || fail '无法获取 origin main/tags；请检查网络或 GitHub 认证'
git merge-base --is-ancestor origin/main HEAD || fail "本地 main 落后或分叉于 origin/main；请先同步后再发布"
[[ -f "$notes" ]] || fail "缺少发布说明：$notes"
[[ "$(head -n 1 "$notes")" == *"${version}（${build}）"* ]] || fail "发布说明标题与 ${version}（${build}）不一致：$notes"

zsh Scripts/release-gate.zsh --tag "$tag" --base origin/main
if release_exists; then
    fail "GitHub Release $tag 已存在，拒绝覆盖；如需重发请使用新构建号"
fi

if (( dry_run )); then
    print "dry-run 通过：${tag}"
    print "将运行：zsh Scripts/release.zsh --candidate"
    print "将推送：origin main 与标签 ${tag}"
    print "将发布：GitHub prerelease（${dmg}、${pkg} 及校验文件）"
    (( with_site )) && print "将更新官网：$tag"
    exit 0
fi

# release.zsh 要求 python3 为 3.12；上面的 PATH 已切到独立 3.12。
zsh Scripts/release.zsh --candidate

for artifact in "dist/${dmg}" "dist/${dmg}.sha256" "dist/${pkg}" "dist/${pkg}.sha256" "dist/${manifest}"; do
    [[ -s "$artifact" ]] || fail "构建产物缺失：$artifact"
done
(cd dist && shasum -a 256 -c "${dmg}.sha256" && shasum -a 256 -c "${pkg}.sha256") || fail '安装包校验文件不匹配'
[[ -z "$(git status --porcelain)" ]] || fail '构建后工作区出现改动，拒绝继续推送发布'
if release_exists; then
    fail "GitHub Release $tag 已存在，拒绝覆盖"
fi

if [[ "$(git rev-parse HEAD)" != "$(git rev-parse origin/main)" ]]; then
    git push origin main || fail '推送 main 失败'
fi

if git rev-parse --verify --quiet "${tag}^{commit}" >/dev/null 2>&1; then
    [[ "$(git rev-parse "${tag}^{commit}")" == "$(git rev-parse HEAD)" ]] || fail "本地标签 ${tag} 指向其他提交"
else
    git tag -a "$tag" -m "TalkTuck ${version} (${build}) preview" || fail '创建标签失败'
fi
if git ls-remote --exit-code --tags origin "refs/tags/${tag}" >/dev/null 2>&1; then
    remote_refs="$(git ls-remote --tags origin "refs/tags/${tag}" "refs/tags/${tag}^{}")" || fail '无法查询远端标签'
    remote_commit="$(print -r -- "$remote_refs" | awk -v ref="refs/tags/${tag}^{}" '$2 == ref { print $1 }')"
    [[ -n "$remote_commit" ]] || remote_commit="$(print -r -- "$remote_refs" | awk -v ref="refs/tags/${tag}" '$2 == ref { print $1 }')"
    [[ "$remote_commit" == "$(git rev-parse HEAD)" ]] || fail "远端标签 ${tag} 指向其他提交"
else
    git push origin "refs/tags/${tag}" || fail '推送标签失败'
fi

gh release create "$tag" \
    "dist/${dmg}" "dist/${dmg}.sha256" \
    "dist/${pkg}" "dist/${pkg}.sha256" \
    "dist/${manifest}" \
    --repo "$repo" \
    --title "TalkTuck ${version}（${build}）Mac 预览版" \
    --notes-file "$notes" \
    --prerelease \
    --verify-tag || fail '创建 GitHub Release 失败'

gh release view "$tag" --repo "$repo" --json tagName,isDraft,isPrerelease,url,assets > /tmp/talktuck-release-preview.$$.json
python3 - /tmp/talktuck-release-preview.$$.json "$tag" "$dmg" "$pkg" <<'PY'
import json, sys
report = json.load(open(sys.argv[1]))
tag, dmg, pkg = sys.argv[2:5]
assert report['tagName'] == tag and not report['isDraft'] and report['isPrerelease']
names = {item['name'] for item in report['assets']}
expected = {dmg, dmg + '.sha256', pkg, pkg + '.sha256'}
assert expected <= names, f'missing assets: {sorted(expected - names)}'
print(f"GitHub Release 已发布：{report['url']}")
print('资产：' + '、'.join(sorted(expected)))
PY
rm -f /tmp/talktuck-release-preview.$$.json

# 增量更新包以线上当前版本为基准；没有上一版、体积过大或生成失败时只发布全量资产。
app="${TALKTUCK_BUILD_APP_PATH:-$PWD/.build/release-${version//./}/TalkTuck.app}"
zsh Scripts/prepare-update-delta.zsh --app "$app" --dist dist || fail '准备增量更新包失败'
delta_count=0
for delta in dist/TalkTuck-${version}-delta-*.zip(N); do
    [[ -f "$delta" ]] || continue
    delta_file="${delta:t}"
    gh release upload "$tag" "$delta" "${delta}.sha256" --repo "$repo" || fail "上传增量更新包失败：${delta_file}"
    delta_count=$((delta_count + 1))
done
if (( delta_count > 0 )); then
    gh release view "$tag" --repo "$repo" --json assets > /tmp/talktuck-release-preview.$$.json
    python3 - /tmp/talktuck-release-preview.$$.json "$version" <<'PY'
import hashlib, json, os, sys
report = json.load(open(sys.argv[1]))
version = sys.argv[2]
assets = {item['name']: item for item in report['assets']}
prefix = f'TalkTuck-{version}-delta-'
found = 0
for name, asset in assets.items():
    if name.startswith(prefix) and name.endswith('.zip'):
        sha_name = name + '.sha256'
        assert sha_name in assets, f'missing {sha_name}'
        local = os.path.join('dist', name)
        digest = hashlib.sha256(open(local, 'rb').read()).hexdigest()
        assert asset['size'] == os.path.getsize(local), f'size mismatch: {name}'
        assert asset.get('digest') == 'sha256:' + digest, f'digest mismatch: {name}'
        found += 1
        print(f'增量包已上传：{name}（{asset["size"]} 字节）')
assert found > 0, 'delta archive missing from release assets'
PY
    rm -f /tmp/talktuck-release-preview.$$.json
fi

print "预览版发布完成：${tag}"
print "  DMG SHA-256: $(cut -d' ' -f1 "dist/${dmg}.sha256")"
print "  PKG SHA-256: $(cut -d' ' -f1 "dist/${pkg}.sha256")"

if (( with_site )); then
    zsh Scripts/deploy-talktuck-site.zsh "$tag"
fi
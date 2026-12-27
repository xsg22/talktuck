#!/bin/zsh
set -euo pipefail
cd "${0:A:h:h}"

usage() {
    cat <<'EOF'
用法：
  zsh Scripts/release-gate.zsh --candidate
  zsh Scripts/release-gate.zsh --ci
  zsh Scripts/release-gate.zsh --tag <v2.1.1-preview.2139|v2.1.1-functional.1>
    [--base <origin/main>]

候选模式：检查敏感信息、禁止文件与当前工作区，不要求干净或标签。
CI 模式：检查敏感信息与禁止文件，不检查分支/工作区。
发布模式：额外要求 main 分支、干净工作区、版本/tag/发布说明/README 一致，
          扫描基线提交到 HEAD 的所有新增内容，并调用大模型审查上一个发布
          tag 到 HEAD 的新增内容是否包含敏感信息（需本机已登录 codex CLI）。
EOF
}

tag=""
base=""
candidate=0
ci=0
while (( $# )); do
    case "$1" in
        --candidate) candidate=1; shift ;;
        --ci) ci=1; shift ;;
        --tag)
            (( $# >= 2 )) || { usage >&2; exit 2; }
            tag="$2"; shift 2 ;;
        --base)
            (( $# >= 2 )) || { usage >&2; exit 2; }
            base="$2"; shift 2 ;;
        -h|--help) usage; exit 0 ;;
        *) print -u2 "未知参数：$1"; usage >&2; exit 2 ;;
    esac
done

if (( candidate && ci )); then
    print -u2 '--candidate 与 --ci 不能同时使用'
    exit 2
fi
if (( candidate )) && [[ -n "$tag" ]]; then
    print -u2 '--candidate 不能与 --tag 同时使用；发布校验请去掉 --candidate'
    exit 2
fi

if (( ci )); then
    python3 Scripts/check-release-hygiene.py --tree
    print '发布门禁通过（CI）：敏感信息与禁止文件检查通过。'
    exit 0
fi

if (( candidate )); then
    python3 Scripts/check-release-hygiene.py --tree
    print '发布门禁通过（候选构建）：敏感信息与禁止文件检查通过。'
    exit 0
fi

[[ -n "$tag" ]] || { usage >&2; exit 2; }
branch="$(git branch --show-current)"
[[ "$branch" == "main" ]] || {
    print -u2 "发布门禁失败：发布必须从 main 分支进行，当前分支：${branch:-detached HEAD}"
    exit 1
}

if [[ -n "$base" ]]; then
    git rev-parse --verify --quiet "${base}^{commit}" >/dev/null || {
        print -u2 "发布门禁失败：找不到基线提交 ${base}，请先 git fetch origin main"
        exit 1
    }
    git merge-base --is-ancestor "$base" HEAD || {
        print -u2 "发布门禁失败：${base} 不是 HEAD 的祖先，请先同步 main"
        exit 1
    }
    python3 Scripts/check-release-hygiene.py --tree --tag "$tag" --range "$base..HEAD"
elif git rev-parse --verify --quiet origin/main^{commit} >/dev/null 2>&1 \
    && git merge-base --is-ancestor origin/main HEAD; then
    python3 Scripts/check-release-hygiene.py --tree --tag "$tag" --range origin/main..HEAD
else
    print -u2 '提示：未找到可用的 origin/main 基线，仅扫描当前工作区，不扫描未推送提交历史。'
    python3 Scripts/check-release-hygiene.py --tree --tag "$tag"
fi

python3 Scripts/llm-sensitive-review.py --tag "$tag"

print "发布门禁通过：${tag}（敏感信息、大模型新增内容审查、禁止文件、版本/发布说明/README、干净工作区）。"
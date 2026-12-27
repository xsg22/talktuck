#!/bin/zsh
set -euo pipefail
cd "${0:A:h:h}"

usage() {
    cat <<'EOF'
用法：
  zsh Scripts/publish-release.zsh preview [--dry-run] [--site]
  zsh Scripts/publish-release.zsh functional v<版本>-functional.<N>

preview：本地门禁（含大模型新增内容敏感信息审查）→ 回归/构建/校验 → 推送 main 与标签 → GitHub prerelease（可选更新官网）。
functional：功能门禁（含大模型新增内容敏感信息审查）→ 推送 functional 标签，由 GitHub Actions 重新构建、回归、校验并发布。
EOF
}

[[ $# -ge 1 ]] || { usage >&2; exit 2; }
channel="$1"
shift
case "$channel" in
    preview)
        exec zsh Scripts/publish-preview-release.zsh "$@" ;;
    functional)
        exec zsh Scripts/publish-functional-release.zsh "$@" ;;
    -h|--help)
        usage; exit 0 ;;
    *)
        print -u2 "未知发布通道：${channel}"
        usage >&2
        exit 2 ;;
esac
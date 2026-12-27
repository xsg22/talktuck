#!/bin/zsh
# 安装本地 git hooks：提交前扫描暂存区与提交说明中的敏感信息。
set -euo pipefail
root="${0:A:h:h}"
cd "$root"

git_dir="$(git rev-parse --git-common-dir)"
hooks_dir="$git_dir/hooks"
mkdir -p "$hooks_dir"

cat > "$hooks_dir/pre-commit" <<'EOF'
#!/bin/sh
root="$(git rev-parse --show-toplevel)" || exit 1
exec python3 "$root/Scripts/check-release-hygiene.py" --staged
EOF

cat > "$hooks_dir/commit-msg" <<'EOF'
#!/bin/sh
root="$(git rev-parse --show-toplevel)" || exit 1
exec python3 "$root/Scripts/check-release-hygiene.py" --message-file "$1"
EOF

chmod +x "$hooks_dir/pre-commit" "$hooks_dir/commit-msg"
print "已安装提交门禁 hooks：${hooks_dir}/pre-commit、commit-msg"
print '提交前会运行 Scripts/check-release-hygiene.py；发布前仍会由 release-gate 再检查一次。'
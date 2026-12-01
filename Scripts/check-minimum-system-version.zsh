#!/bin/zsh
# 校验 App 内所有 Mach-O 组件的最低系统版本不高于 Info.plist 声明的 LSMinimumSystemVersion。
# 背景：PyInstaller 会把构建底座的 libpython 原样打进 App。Homebrew 的 python@3.12 按构建机
# 系统编译（2026-12 实测 minos 27.0，且引用 macOS 27 才导出的 `_dup3`），分发到更低版本会
# dlopen 失败、worker 以 255 退出，用户侧表现为“Qwen 语音定稿失败（代码 255）”。
set -euo pipefail
bundle="${1:-}"
[[ -d "$bundle" ]] || { print -u2 "需要传入 App 路径：check-minimum-system-version.zsh <TalkTuck.app>"; exit 1 }
ceiling="$(/usr/libexec/PlistBuddy -c 'Print LSMinimumSystemVersion' "$bundle/Contents/Info.plist" 2>/dev/null || true)"
[[ -n "$ceiling" ]] || { print -u2 "读不到 $bundle/Contents/Info.plist 的 LSMinimumSystemVersion"; exit 1 }

offenders=()
scanned=0
while IFS= read -r -d '' path; do
    minos="$(/usr/bin/vtool -show-build "$path" 2>/dev/null | /usr/bin/awk '/minos/{print $2; exit}')"
    [[ -n "$minos" ]] || continue
    (( scanned += 1 ))
    if [[ "$(/usr/bin/printf '%s\n%s\n' "$ceiling" "$minos" | /usr/bin/sort -Vr | /usr/bin/head -n 1)" != "$ceiling" ]]; then
        offenders+=("${path#$bundle/} → 需要 macOS $minos")
    fi
done < <(/usr/bin/find "$bundle" -type f \( -perm -u+x -o -name '*.dylib' -o -name '*.so' \) -print0)

if (( ${#offenders} )); then
    print -u2 "内置组件的最低系统版本高于 App 声明的 macOS $ceiling："
    for item in "${offenders[@]}"; do print -u2 -- "$item"; done
    print -u2 '请换用不高于该版本构建的 Python 底座（python.org / uv 独立版）重建，勿用 Homebrew 的 python@3.12。'
    exit 1
fi
print "最低系统版本一致：已校验 $scanned 个 Mach-O 组件，全部 ≤ macOS $ceiling"

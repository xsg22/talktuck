#!/bin/zsh
set -euo pipefail
cd "${0:A:h:h}"

releaseVersion="$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' Resources/Info.plist)"
appBundle="${TALKTUCK_BUILD_APP_PATH:-$PWD/.build/release-${releaseVersion//./}/TalkTuck.app}"
imagePath="$PWD/dist/TalkTuck-${releaseVersion}-arm64.dmg"
packagePath="$PWD/dist/TalkTuck-${releaseVersion}-arm64.pkg"
verificationRoot="$(mktemp -d "${TMPDIR:-/tmp}/talktuck-package-verify.XXXXXX")"
mountPath="$verificationRoot/image"
mountAttached=0
cleanup() {
    if (( mountAttached )); then
        if ! hdiutil detach "$mountPath" >/dev/null; then
            print -u2 "校验卷未能卸载，保留临时目录：$verificationRoot"
            return
        fi
    fi
    /bin/rm -rf "$verificationRoot"
}
trap cleanup EXIT

verify_app() {
    local bundle="$1"
    codesign --verify --deep --strict "$bundle"
    [[ "$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' "$bundle/Contents/Info.plist")" == "$releaseVersion" ]]
    [[ "$(lipo -archs "$bundle/Contents/MacOS/TalkTuckApp")" == arm64 ]]
    [[ -x "$bundle/Contents/MacOS/talktuck" ]]
    [[ -f "$bundle/Contents/Resources/AppIcon.icns" ]]
    [[ -f "$bundle/Contents/Resources/Assets.car" ]]
    [[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIconFile' "$bundle/Contents/Info.plist")" == AppIcon ]]
    [[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIconName' "$bundle/Contents/Info.plist")" == AppIcon ]]
    cmp Resources/AppIcon.png "$bundle/Contents/Resources/AppIcon.png"
    cmp Resources/MenuBarIconTemplate.png "$bundle/Contents/Resources/MenuBarIconTemplate.png"
    cmp Resources/MenuBarIconRecordingTemplate.png "$bundle/Contents/Resources/MenuBarIconRecordingTemplate.png"
    cmp Resources/MenuBarIconPausedTemplate.png "$bundle/Contents/Resources/MenuBarIconPausedTemplate.png"
    [[ -f "$bundle/Contents/Resources/AgentSkill/talktuck/SKILL.md" ]]
    cmp Resources/AgentSkill/talktuck/SKILL.md "$bundle/Contents/Resources/AgentSkill/talktuck/SKILL.md"
    [[ -f "$bundle/Contents/Resources/AgentIntegrations/doubao-plugin/plugin.json" ]]
    [[ -f "$bundle/Contents/Resources/AgentIntegrations/doubao-plugin/com.doubao/cli.json" ]]
    [[ -f "$bundle/Contents/Resources/AgentIntegrations/doubao-plugin/skills/talktuck/SKILL.md" ]]
    cmp Integrations/Doubao/talktuck/plugin.json "$bundle/Contents/Resources/AgentIntegrations/doubao-plugin/plugin.json"
    "$bundle/Contents/MacOS/talktuck" setup --json > "$verificationRoot/agent-setup.json"
    python3 - "$verificationRoot/agent-setup.json" "$releaseVersion" <<'PY'
import json, sys
value = json.load(open(sys.argv[1]))
assert value['schemaVersion'] == 1 and value['appVersion'] == sys.argv[2]
assert value['skill']['files']['SKILL.md'] and json.loads(value['skill']['files']['references/connection.json'])['cliPath']
PY
    [[ -x "$bundle/Contents/Resources/Integrations/wecom-cli" ]]
    [[ -f "$bundle/Contents/Resources/Licenses/wecom-cli.txt" ]]
    [[ -x "$bundle/Contents/Resources/Engine/ASR/qwen-asr" ]]
    [[ -x "$bundle/Contents/Resources/Engine/ASR/paraformer-live" ]]
    # PyInstaller 的内置 Python 可能是 framework，也可能是独立的 libpython3.12.dylib；
    # 两种布局都接受，但必须存在，且最终要过最低系统版本校验。
    [[ -n "$(find "$bundle/Contents/Resources/Engine/ASR/_internal" -type f \
        \( -name 'libpython3.12.dylib' -o \( -name Python -path '*Python.framework/Versions/3.12/Python' \) \) \
        -print -quit 2>/dev/null)" ]]
    [[ -f "$bundle/Contents/Resources/ASRModels.json" ]]
    [[ -f "$bundle/Contents/Resources/VoiceprintModels.json" ]]
    [[ -f "$bundle/Contents/Resources/Localization/en.json" ]]
    cmp Resources/Localization/en.json "$bundle/Contents/Resources/Localization/en.json"
    /bin/zsh Scripts/check-minimum-system-version.zsh "$bundle"
}

verify_app "$appBundle"
if [[ "${TALKTUCK_SKIP_MANIFEST_VERIFY:-0}" != 1 ]]; then
    manifestPath="$PWD/dist/TalkTuck-${releaseVersion}-manifest.json"
    [[ -f "$manifestPath" ]] || { print -u2 "缺少更新清单：$manifestPath"; exit 1; }
    python3 Scripts/update-delta.py verify --app "$appBundle" --manifest "$manifestPath"
fi
(cd dist && shasum -c "TalkTuck-${releaseVersion}-arm64.dmg.sha256" && shasum -c "TalkTuck-${releaseVersion}-arm64.pkg.sha256")
hdiutil verify "$imagePath"
mkdir "$mountPath"
hdiutil attach -readonly -nobrowse -mountpoint "$mountPath" "$imagePath" >/dev/null
mountAttached=1
verify_app "$mountPath/TalkTuck.app"
cmp "$appBundle/Contents/MacOS/TalkTuckApp" "$mountPath/TalkTuck.app/Contents/MacOS/TalkTuckApp"
cmp "$appBundle/Contents/MacOS/talktuck" "$mountPath/TalkTuck.app/Contents/MacOS/talktuck"
pkgutil --expand-full "$packagePath" "$verificationRoot/package"
packagedApp="$verificationRoot/package/Payload/TalkTuck.app"
verify_app "$packagedApp"
cmp "$appBundle/Contents/MacOS/TalkTuckApp" "$packagedApp/Contents/MacOS/TalkTuckApp"
cmp "$appBundle/Contents/MacOS/talktuck" "$packagedApp/Contents/MacOS/talktuck"
cmp "$appBundle/Contents/Resources/Engine/ASR/qwen-asr" "$packagedApp/Contents/Resources/Engine/ASR/qwen-asr"
print "PASS: $releaseVersion 的签名、架构、内置 Python 3.12 与语音引擎、DMG/PKG 内容和校验值。"

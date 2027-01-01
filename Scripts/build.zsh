#!/bin/zsh
set -euo pipefail
cd "${0:A:h:h}"
root="$PWD"
/bin/zsh Scripts/sync-recording-audio.zsh --check
version="$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' Resources/Info.plist)"
build="$(/usr/libexec/PlistBuddy -c 'Print CFBundleVersion' Resources/Info.plist)"
mkdir -p .vendor .models .build dist
[[ -x .vendor/dws/dws && -x .vendor/lark-cli/lark-cli && -x .vendor/wecom-cli/wecom-cli ]] || { print -u2 '缺少固定版本的官方账号组件：.vendor/dws/dws、.vendor/lark-cli/lark-cli 或 .vendor/wecom-cli/wecom-cli'; exit 1; }
[[ "$(shasum -a 256 .vendor/dws/dws | cut -d ' ' -f 1)" == '41eef2e626b4fe95104ad6a638536b45b51052b9754696904c6a5e159deb5ad4' ]] || { print -u2 'DWS组件校验失败'; exit 1; }
[[ "$(shasum -a 256 .vendor/lark-cli/lark-cli | cut -d ' ' -f 1)" == '558a4b3db4beb63ab71f2d2dbc42506846535bc1276f707764ff94809e8441a0' ]] || { print -u2 '飞书组件校验失败'; exit 1; }
[[ "$(shasum -a 256 .vendor/wecom-cli/wecom-cli | cut -d ' ' -f 1)" == '9cf61b1cae96dc4eb27d83321bcdad7c02fa56f94dc22b1789dbdddfe33f6d86' ]] || { print -u2 '企业微信组件校验失败'; exit 1; }

/bin/zsh Scripts/prepare-asr.zsh
app="${TALKTUCK_BUILD_APP_PATH:-$root/.build/release/TalkTuck.app}"
[[ ! -d "$app" ]] || /bin/rm -rf "$app"
mkdir -p "$app/Contents/"{MacOS,Resources/Engine,Resources/Licenses}
mkdir -p "$app/Contents/Resources/"{Accounts,Integrations}
cp .vendor/dws/dws "$app/Contents/Resources/Accounts/dws"
cp .vendor/lark-cli/lark-cli "$app/Contents/Resources/Integrations/lark-cli"
cp .vendor/wecom-cli/wecom-cli "$app/Contents/Resources/Integrations/wecom-cli"
cp Resources/DWS-LICENSE.txt "$app/Contents/Resources/Licenses/dws.txt"
cp .vendor/lark-cli/LICENSE "$app/Contents/Resources/Licenses/lark-cli.txt"
cp .vendor/wecom-cli/LICENSE "$app/Contents/Resources/Licenses/wecom-cli.txt"
compile_swift() {
    if [[ "${TALKTUCK_SWIFT_SYSTEM_TMP:-0}" == 1 ]]; then
        env -u TMPDIR xcrun swiftc "$@"
    else
        xcrun swiftc "$@"
    fi
}
compile_swift -O -swift-version 5 -parse-as-library -target arm64-apple-macosx14.0 \
    -o "$app/Contents/MacOS/TalkTuckApp" Sources/*.swift
compile_swift -O -swift-version 5 -target arm64-apple-macosx14.0 \
    Sources/AgentSchema.swift Sources/TalkTuckControl.swift Sources/AgentSetup.swift Native/AgentCLI/main.swift -o "$app/Contents/MacOS/talktuck"
ditto Resources/AgentSkill "$app/Contents/Resources/AgentSkill"
doubao_plugin_src="$root/Integrations/Doubao/talktuck"
doubao_plugin_dst="$app/Contents/Resources/AgentIntegrations/doubao-plugin"
/bin/rm -rf "$doubao_plugin_dst"
mkdir -p "$doubao_plugin_dst"
cp "$doubao_plugin_src/plugin.json" "$doubao_plugin_dst/plugin.json"
cp "$doubao_plugin_src/README.md" "$doubao_plugin_dst/README.md"
ditto "$doubao_plugin_src/com.doubao" "$doubao_plugin_dst/com.doubao"
ditto "$doubao_plugin_src/skills" "$doubao_plugin_dst/skills"
ditto Resources/Localization "$app/Contents/Resources/Localization"
ditto Resources/ProviderLogos "$app/Contents/Resources/ProviderLogos"
ditto Resources/AgentIcons "$app/Contents/Resources/AgentIcons"
cp Resources/Info.plist "$app/Contents/Info.plist"
# 匿名使用统计的项目令牌不进入仓库：发布构建从环境变量或本机私有配置读取后写入产物 Info.plist。
analytics_token="${TALKTUCK_POSTHOG_TOKEN:-}"
if [[ -z "$analytics_token" ]]; then
    analytics_config="${TALKTUCK_ANALYTICS_CONFIG:-${XDG_CONFIG_HOME:-$HOME/.config}/talktuck/analytics.env}"
    if [[ -f "$analytics_config" ]]; then
        source "$analytics_config"
        analytics_token="${TALKTUCK_POSTHOG_TOKEN:-}"
    fi
fi
if [[ -n "$analytics_token" ]]; then
    TALKTUCK_BUILD_ANALYTICS_TOKEN="$analytics_token" python3 - "$app/Contents/Info.plist" <<'PY'
import os, plistlib, sys
path = sys.argv[1]
token = os.environ.get("TALKTUCK_BUILD_ANALYTICS_TOKEN", "").strip()
if token:
    with open(path, "rb") as f:
        info = plistlib.load(f)
    info["TalkTuckPostHogToken"] = token
    with open(path, "wb") as f:
        plistlib.dump(info, f, sort_keys=False)
PY
    print "匿名统计令牌：已注入构建产物"
else
    print "匿名统计令牌：未配置（构建产物不发送匿名统计）"
fi
cp Resources/AppIcon.png "$app/Contents/Resources/AppIcon.png"
cp Resources/MenuBarIconTemplate.png "$app/Contents/Resources/MenuBarIconTemplate.png"
cp Resources/MenuBarIconRecordingTemplate.png "$app/Contents/Resources/MenuBarIconRecordingTemplate.png"
cp Resources/MenuBarIconPausedTemplate.png "$app/Contents/Resources/MenuBarIconPausedTemplate.png"
mkdir -p "$app/Contents/Resources/Engine/ASR"
ditto .build/qwen-runtime/qwen-asr "$app/Contents/Resources/Engine/ASR"
cp .build/paraformer-live "$app/Contents/Resources/Engine/ASR/"
cp .vendor/sherpa-runtime/sherpa_onnx/lib/{libsherpa-onnx-c-api.dylib,libonnxruntime.dylib} "$app/Contents/Resources/Engine/ASR/"
# 本地文本模型（Gemma）推理引擎：随 App 打包，运行时由 GemmaRuntime 指定 GGML_BACKEND_PATH。
/bin/zsh Scripts/prepare-gemma-runtime.zsh
mkdir -p "$app/Contents/Resources/Engine/Gemma"
ditto .vendor/llama-runtime "$app/Contents/Resources/Engine/Gemma"
cp Resources/llama.cpp-LICENSE.txt "$app/Contents/Resources/Licenses/llama.cpp.txt"
cp Resources/SentenceRules.json "$app/Contents/Resources/"
cp Resources/ASRModels.json "$app/Contents/Resources/"
cp Resources/VoiceprintModels.json "$app/Contents/Resources/"
cp Resources/ASRTestSpeech.m4a "$app/Contents/Resources/"
ditto .build/asr-licenses "$app/Contents/Resources/Licenses/ASR"
/bin/zsh Scripts/export-icon.zsh "$app" "$root/.build/app-icon"
# 本地开发构建默认用固定的 Apple Development 证书签名：ad-hoc 签名的 designated requirement 是每次编译都会变的
# cdhash，会让钥匙串把每一次构建都当成新 App、反复弹出授权。发布打包路径（release.zsh / CI / App Store）继续用 ad-hoc。
if [[ -n "${SIGN_IDENTITY:-}" ]]; then
    identity="$SIGN_IDENTITY"
elif [[ "${TALKTUCK_STAGE_ONLY:-0}" == 1 || "${TALKTUCK_APP_ONLY:-0}" == 1 || "${TALKTUCK_ADHOC_SIGN:-0}" == 1 ]]; then
    identity="-"
else
    identities=("${(@f)$(security find-identity -v -p codesigning 2>/dev/null | sed -nE 's/^[[:space:]]*[0-9]+\) [0-9A-F]+ "(.*)"$/\1/p')}")
    release_team="$(print -l -- $identities | sed -nE 's/^Apple Distribution: .*\(([A-Z0-9]+)\)$/\1/p' | head -n 1)"
    identity=""
    for candidate in $identities; do
        [[ "$candidate" == "Apple Development:"* ]] || continue
        if [[ -n "$release_team" ]]; then
            subject="$(security find-certificate -c "$candidate" -p 2>/dev/null | openssl x509 -noout -subject 2>/dev/null || true)"
            [[ "$subject" == *"/OU=$release_team/"* ]] || continue
        fi
        identity="$candidate"
        break
    done
    if [[ -z "$identity" ]]; then
        identity="$(print -l -- $identities | sed -nE 's/^(Apple Development: .*)$/\1/p' | head -n 1)"
    fi
    [[ -n "$identity" ]] || identity="-"
fi
print "签名身份：$identity"
codesign --force --sign "$identity" "$app/Contents/Resources/Engine/ASR/libsherpa-onnx-c-api.dylib"
codesign --force --sign "$identity" "$app/Contents/Resources/Engine/ASR/libonnxruntime.dylib"
codesign --force --sign "$identity" "$app/Contents/Resources/Engine/ASR/paraformer-live"
for file in "$app"/Contents/Resources/Engine/Gemma/llama-server "$app"/Contents/Resources/Engine/Gemma/*.dylib "$app"/Contents/Resources/Engine/Gemma/*.so; do
    [[ -f "$file" ]] || continue
    codesign --force --sign "$identity" "$file"
done
codesign --force --sign "$identity" "$app/Contents/Resources/Accounts/dws"
codesign --force --sign "$identity" "$app/Contents/Resources/Integrations/lark-cli"
codesign --force --sign "$identity" "$app/Contents/Resources/Integrations/wecom-cli"
codesign --force --sign "$identity" "$app/Contents/MacOS/talktuck"
codesign --force --sign "$identity" "$app"
codesign --verify --deep --strict "$app"
otool -L "$app/Contents/Resources/Engine/ASR/paraformer-live" | tail -n +2 > .build/engine-linkage.txt
otool -L "$app/Contents/Resources/Engine/ASR/libsherpa-onnx-c-api.dylib" | tail -n +2 >> .build/engine-linkage.txt
otool -L "$app/Contents/Resources/Engine/ASR/qwen-asr" | tail -n +2 >> .build/engine-linkage.txt
otool -L "$app/Contents/Resources/Accounts/dws" | tail -n +2 >> .build/engine-linkage.txt
otool -L "$app/Contents/Resources/Integrations/lark-cli" | tail -n +2 >> .build/engine-linkage.txt
otool -L "$app/Contents/Resources/Integrations/wecom-cli" | tail -n +2 >> .build/engine-linkage.txt
for file in "$app"/Contents/Resources/Engine/Gemma/llama-server "$app"/Contents/Resources/Engine/Gemma/*.dylib "$app"/Contents/Resources/Engine/Gemma/*.so; do
    [[ -f "$file" ]] || continue
    otool -L "$file" | tail -n +2 >> .build/engine-linkage.txt
done
if rg '/opt/homebrew|/Users/' .build/engine-linkage.txt; then
    print -u2 '推理引擎依赖本机第三方动态库，不能独立分发'; exit 1
fi
# 内置 Python 的 minos 决定 App 能装到哪些系统；越界必须在打包阶段拦下，不能等到发版。
/bin/zsh Scripts/check-minimum-system-version.zsh "$app"
if [[ "${TALKTUCK_APP_ONLY:-0}" == 1 ]]; then
    print "App 构建完成：$app"
    exit 0
fi
# 全部构建和签名成功后才替换交付目录，失败不覆盖可用旧版。
if [[ "${TALKTUCK_STAGE_ONLY:-0}" != "1" ]]; then
    ditto "$app" "$root/dist/TalkTuck.app.new"
    [[ ! -d "$root/dist/TalkTuck.app" ]] || mv "$root/dist/TalkTuck.app" "$root/.build/previous-talktuck-$(date +%s).app"
    mv "$root/dist/TalkTuck.app.new" "$root/dist/TalkTuck.app"
    app="$root/dist/TalkTuck.app"
fi
# 更新清单用于下一版生成增量包，也用于发布前核对应用包与清单一致。
python3 Scripts/update-delta.py manifest --app "$app" --version "$version" --build "$build" \
    --out "$root/dist/TalkTuck-${version}-manifest.json"
stage="$root/.build/dmg-${version}"
mkdir -p "$stage"
ditto "$app" "$stage/TalkTuck.app"
ln -sfn /Applications "$stage/Applications"
cp Resources/安装说明.txt "$stage/安装说明.txt"
image="$root/dist/TalkTuck-${version}-arm64.dmg"
[[ ! -f "$image" ]] || mv "$image" "$root/.build/previous.dmg"
/bin/zsh Scripts/create-dmg.zsh "$stage" "$image" TalkTuck
image_name="${image:t}"
(cd "$root/dist" && shasum -a 256 "$image_name" > "$image_name.sha256")
pkg="$root/dist/TalkTuck-${version}-arm64.pkg"
pkgbuild --component "$app" --install-location /Applications \
    --identifier com.xsg.talktuck --version "$version" "$pkg"
pkg_name="${pkg:t}"
(cd "$root/dist" && shasum -a 256 "$pkg_name" > "$pkg_name.sha256")
print "安装包：$image"
print "安装向导：$pkg"

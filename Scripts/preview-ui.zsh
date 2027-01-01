#!/bin/zsh
set -euo pipefail
cd "${0:A:h:h}"
mkdir -p .build/TalkTuckAgentPreview.app/Contents/MacOS
mkdir -p .build/TalkTuckAgentPreview.app/Contents/Resources
cp Resources/ASRModels.json .build/TalkTuckAgentPreview.app/Contents/Resources/
cp Resources/VoiceprintModels.json .build/TalkTuckAgentPreview.app/Contents/Resources/
cp Resources/ASRTestSpeech.m4a .build/TalkTuckAgentPreview.app/Contents/Resources/
cp Resources/AppIcon.png .build/TalkTuckAgentPreview.app/Contents/Resources/
cp Docs/design-v2/manifest.json .build/TalkTuckAgentPreview.app/Contents/Resources/UIPages.json
ditto Resources/AgentSkill .build/TalkTuckAgentPreview.app/Contents/Resources/AgentSkill
mkdir -p .build/TalkTuckAgentPreview.app/Contents/Resources/AgentIntegrations/doubao-plugin
cp Integrations/Doubao/talktuck/plugin.json Integrations/Doubao/talktuck/README.md .build/TalkTuckAgentPreview.app/Contents/Resources/AgentIntegrations/doubao-plugin/
ditto Integrations/Doubao/talktuck/com.doubao .build/TalkTuckAgentPreview.app/Contents/Resources/AgentIntegrations/doubao-plugin/com.doubao
ditto Integrations/Doubao/talktuck/skills .build/TalkTuckAgentPreview.app/Contents/Resources/AgentIntegrations/doubao-plugin/skills
ditto Resources/Localization .build/TalkTuckAgentPreview.app/Contents/Resources/Localization
ditto Resources/ProviderLogos .build/TalkTuckAgentPreview.app/Contents/Resources/ProviderLogos
ditto Resources/AgentIcons .build/TalkTuckAgentPreview.app/Contents/Resources/AgentIcons
xcrun swiftc -swift-version 5 -target arm64-apple-macosx14.0 Sources/AgentSchema.swift Sources/TalkTuckControl.swift Sources/AgentSetup.swift Native/AgentCLI/main.swift -o .build/TalkTuckAgentPreview.app/Contents/MacOS/talktuck
python3 - <<'PY'
from pathlib import Path
source = Path('Sources/TalkTuckApp.swift').read_text().replace('@main\n', '')
Path('.build/UIPreviewTypes.swift').write_text(source)
PY
sources=(Sources/*.swift)
sources=(${sources:#Sources/TalkTuckApp.swift})
xcrun swiftc -swift-version 5 -parse-as-library -target arm64-apple-macosx14.0 \
    $sources .build/UIPreviewTypes.swift Tests/UIPreview.swift \
    -o .build/TalkTuckAgentPreview.app/Contents/MacOS/TalkTuckPreview
cat > .build/TalkTuckAgentPreview.app/Contents/Info.plist <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>com.talktuck.preview.agentsetup</string>
<key>CFBundleExecutable</key><string>TalkTuckPreview</string>
<key>CFBundleName</key><string>TalkTuck Agent 接入预览</string>
<key>CFBundleIconFile</key><string>AppIcon</string>
</dict></plist>
PLIST
/bin/zsh Scripts/export-icon.zsh .build/TalkTuckAgentPreview.app .build/ui-preview-icon
if [[ "${1:-}" == "--build-only" ]]; then
    print '界面预览已编译：.build/TalkTuckAgentPreview.app'
else
    open .build/TalkTuckAgentPreview.app
    print '若预览已在运行，请退出后重新打开，以载入本次构建。'
fi

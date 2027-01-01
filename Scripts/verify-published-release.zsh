#!/bin/zsh
# Run after download-release-assets.py. Uses actual downloaded packages, no installation or recording.
set -euo pipefail
cd "${0:A:h:h}"
[[ $# == 4 ]] || { print -u2 'Usage: verify-published-release.zsh assetDirectory contextJSON syntheticFixtureDirectory evidenceDirectory'; exit 2; }
assetDirectory="${1:A}"
acceptanceContext="${2:A}"
fixtureDirectory="${3:A}"
evidenceDirectory="${4:A}"
version="$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' Resources/Info.plist)"
app="$PWD/.build/published-${version//./}/TalkTuck.app"
mkdir -p "$evidenceDirectory" "${app:h}"
python3 - "$assetDirectory" "$acceptanceContext" "$version" <<'PY'
from pathlib import Path
import hashlib,json,shutil,sys
assets,context,version=Path(sys.argv[1]),Path(sys.argv[2]),sys.argv[3]
backup=context.parent/'local-candidate-assets';backup.mkdir(exist_ok=True)
sha=lambda path:hashlib.sha256(path.read_bytes()).hexdigest()
sources=[]
for extension in ['dmg','pkg']:
    source=assets/f'TalkTuck-{version}-arm64.{extension}'
    expected,filename=source.with_name(source.name+'.sha256').read_text().split()
    assert filename==source.name and sha(source)==expected
    sources += [source,source.with_name(source.name+'.sha256')]
manifest_source=assets/f'TalkTuck-{version}-manifest.json'
assert manifest_source.is_file(),'Missing downloaded update manifest'
manifest=json.loads(manifest_source.read_text())
assert manifest.get('schema')==1 and str(manifest.get('version'))==version
sources.append(manifest_source)
for path in sources:
    target=Path('dist')/path.name
    if target.exists() and sha(target)!=sha(path):
        assert not (backup/path.name).exists(),'Preserve prior candidate backup'
        target.rename(backup/path.name)
    if not target.exists():shutil.copyfile(path,target)
PY
verificationTemp="$(mktemp -d "${TMPDIR:-/tmp}/talktuck-published-verify.XXXXXX")"
attached=0
cleanup() {
    if (( attached )); then
        if ! hdiutil detach "$verificationTemp/image" >/dev/null; then
            print -u2 "Could not detach verification volume; keeping $verificationTemp"
            return
        fi
    fi
    /bin/rm -rf "$verificationTemp"
}
trap cleanup EXIT
mkdir "$verificationTemp/image"
hdiutil attach -readonly -nobrowse -mountpoint "$verificationTemp/image" "dist/TalkTuck-${version}-arm64.dmg" >/dev/null
attached=1
ditto "$verificationTemp/image/TalkTuck.app" "$app"
hdiutil detach "$verificationTemp/image" >/dev/null
attached=0
TALKTUCK_BUILD_APP_PATH="$app" zsh Scripts/verify-release.zsh > "$evidenceDirectory/package-verification.log" 2>&1

# 发布含增量包时，用下载到的上一版 DMG 中的真实 App 应用增量包、重签并按新清单核对，
# 证明线上增量包对真实上一版可用；没有增量包时记录 present=false。
delta_files=("$assetDirectory"/TalkTuck-${version}-delta-*.zip(N))
if (( ${#delta_files} == 0 )); then
    printf '{"present":false}\n' > "$evidenceDirectory/delta-verification.json"
    print "本次发布不含增量包，跳过增量包实机核验。" > "$evidenceDirectory/delta-verification.log"
else
    (( ${#delta_files} == 1 )) || { print -u2 "发布目录中出现多个增量包：${delta_files[*]}"; exit 1; }
    deltaZip="${delta_files[1]}"
    deltaName="${deltaZip:t}"
    deltaLog="$evidenceDirectory/delta-verification.log"
    : > "$deltaLog"
    [[ -s "${deltaZip}.sha256" ]] || { print -u2 "缺少增量包校验文件：${deltaName}.sha256"; exit 1; }
    expectedDeltaSha="$(cut -d' ' -f1 "${deltaZip}.sha256")"
    actualDeltaSha="$(shasum -a 256 "$deltaZip" | cut -d' ' -f1)"
    [[ "$expectedDeltaSha" == "$actualDeltaSha" ]] || { print -u2 "增量包校验文件不匹配：${deltaName}"; exit 1; }
    deltaInfo="$(python3 - "$deltaZip" "$deltaName" "$version" <<'PY'
import json,re,sys,zipfile
zip_path,name,version=sys.argv[1:4]
with zipfile.ZipFile(zip_path) as archive:
    delta=json.loads(archive.read('delta.json'))
m=re.fullmatch(r'TalkTuck-'+re.escape(version)+r'-delta-([1-9][0-9]*)\.zip',name)
assert m and int(delta['fromBuild'])==int(m.group(1)),'delta name/fromBuild mismatch'
assert str(delta.get('toVersion'))==version and delta.get('fromVersion')
assert isinstance(delta.get('fromTag'),str) and delta['fromTag'].startswith('v'),'delta missing fromTag'
print(delta['fromTag'])
print(delta['fromBuild'])
print(delta['toBuild'])
print(delta['fromVersion'])
print(len(delta['files']))
print(len(delta['removed']))
PY
)" || { print -u2 "增量包元数据不符合预期：${deltaName}"; exit 1; }
    deltaMeta=("${(@f)deltaInfo}")
    fromTag="${deltaMeta[1]}"
    fromBuild="${deltaMeta[2]}"
    toBuild="${deltaMeta[3]}"
    fromVersion="${deltaMeta[4]}"
    changedCount="${deltaMeta[5]}"
    removedCount="${deltaMeta[6]}"
    manifestBuild="$(python3 - "dist/TalkTuck-${version}-manifest.json" <<'PY'
import json,sys
print(int(json.load(open(sys.argv[1]))['build']))
PY
)"
    [[ "$toBuild" == "$manifestBuild" ]] || { print -u2 "增量包目标构建号 ${toBuild} 与清单 ${manifestBuild} 不一致"; exit 1; }
    previousDmg="$assetDirectory/previous/TalkTuck-${fromVersion}-arm64.dmg"
    [[ -f "$previousDmg" ]] || { print -u2 "缺少上一版安装包，无法验证增量包：$previousDmg（应由 download-release-assets.py 下载）"; exit 1; }
    mkdir -p "$verificationTemp/previous"
    hdiutil attach -readonly -nobrowse -mountpoint "$verificationTemp/image" "$previousDmg" >/dev/null
    attached=1
    ditto "$verificationTemp/image/TalkTuck.app" "$verificationTemp/previous/TalkTuck.app"
    hdiutil detach "$verificationTemp/image" >/dev/null
    attached=0
    patchedApp="$verificationTemp/previous/TalkTuck.app"
    print "增量包核验：${deltaName}（基准 ${fromVersion} ${fromBuild} / ${fromTag} → ${version} ${toBuild}）" >> "$deltaLog"
    python3 Scripts/update-delta.py apply --app "$patchedApp" --delta-zip "$deltaZip" --sha256 "$actualDeltaSha" --to-build "$toBuild" >> "$deltaLog" 2>&1
    # 重签会重写主程序 Mach-O 的签名段（TalkTuckApp 字节随之变化），按新清单逐项核对必须在重签前完成；重签后以 codesign 校验保证完整。
    python3 Scripts/update-delta.py verify --app "$patchedApp" --manifest "dist/TalkTuck-${version}-manifest.json" >> "$deltaLog" 2>&1
    codesign --force --sign - "$patchedApp" >> "$deltaLog" 2>&1
    codesign --verify --deep --strict --verbose=2 "$patchedApp" >> "$deltaLog" 2>&1
    patchedVersion="$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' "$patchedApp/Contents/Info.plist")"
    patchedBuild="$(/usr/libexec/PlistBuddy -c 'Print CFBundleVersion' "$patchedApp/Contents/Info.plist")"
    [[ "$patchedVersion" == "$version" && "$patchedBuild" == "$toBuild" ]] || { print -u2 "增量更新后的版本号不符：${patchedVersion}（${patchedBuild}）"; exit 1; }
    python3 - "$evidenceDirectory/delta-verification.json" "$deltaName" "$actualDeltaSha" "$fromTag" "$fromVersion" "$fromBuild" "$version" "$toBuild" "$changedCount" "$removedCount" <<'PY'
import json,sys
out,name,sha,from_tag,from_version,from_build,to_version,to_build,changed,removed=sys.argv[1:11]
data=dict(present=True,status='ok',name=name,sha256=sha,fromTag=from_tag,fromVersion=from_version,fromBuild=int(from_build),
          toVersion=to_version,toBuild=int(to_build),changed=int(changed),removed=int(removed),
          appliedToPreviousDMG=True,resignedAndVerified=True,manifestVerified=True)
open(out,'w').write(json.dumps(data,indent=2)+'\n')
PY
    /bin/rm -rf "$verificationTemp/previous"
fi

zsh Scripts/test-localization.zsh > "$evidenceDirectory/localization.log" 2>&1
modelRoot="$(python3 - "$acceptanceContext" <<'PY'
import json,sys
from pathlib import Path
print(Path(json.load(open(sys.argv[1]))['library'])/'Models/ASR')
PY
)"
runner="$PWD/.build/LocalizationTests.app/Contents/MacOS/test"
engine="$app/Contents/Resources/Engine/ASR/qwen-asr"
"$runner" "$engine" "$modelRoot/Qwen3ASR" "$fixtureDirectory/english.wav" en "$evidenceDirectory/english" > "$evidenceDirectory/engine.log" 2>&1
"$runner" "$engine" "$modelRoot/Qwen3ASR" "$fixtureDirectory/mixed.wav" auto "$evidenceDirectory/mixed" >> "$evidenceDirectory/engine.log" 2>&1
python3 - "$app" "$acceptanceContext" "$evidenceDirectory" "$version" <<'PY'
from pathlib import Path
import hashlib,json,subprocess,sys
app,context,out,version=Path(sys.argv[1]),json.load(open(sys.argv[2])),Path(sys.argv[3]),sys.argv[4]
base=[str(app/'Contents/MacOS/talktuck'),'--root',str(Path(context['library'])/'AgentData')]
setup=json.loads(subprocess.check_output(base+['setup','--json'],text=True));assert setup['appVersion']==version
record=json.loads(Path(context['meetingPath']).read_text())
queried=json.loads(subprocess.check_output(base+['read',record['id']],text=True));assert queried['finalText']==record['text']
requests=[dict(jsonrpc='2.0',id=1,method='initialize',params={'protocolVersion':'2025-03-26'}),
          dict(jsonrpc='2.0',id=2,method='tools/call',params={'name':'get_recording','arguments':{'id':record['id']}})]
responses=[json.loads(line) for line in subprocess.check_output(base+['mcp'],input='\n'.join(map(json.dumps,requests))+'\n',text=True).splitlines()]
assert json.loads(responses[1]['result']['content'][0]['text'])['finalText']==record['text']
for name in ['english','mixed']:
    report=json.loads((out/name/'report.json').read_text());assert report['realModelInference'] and report['textPreserved']
delta_check=json.loads((out/'delta-verification.json').read_text())
result=dict(version=version,packageContentsVerified=True,englishAndMixedTranscriptionAndAlignment=True,
            cliAndMcpQueryEqual=True,noHardwareCapture=True,packagedSetupVersion=setup['appVersion'],
            packagedEngineSHA256=hashlib.sha256((app/'Contents/Resources/Engine/ASR/qwen-asr').read_bytes()).hexdigest(),
            deltaVerification=delta_check)
(out/'result.json').write_text(json.dumps(result,indent=2)+'\n')
if delta_check.get('present'):
    print('PASS: actual published DMG/PKG/manifest/delta, previous-app delta apply + re-sign + manifest check, bundled Python/engine, English/mixed inference, alignment and CLI/MCP query')
else:
    print('PASS: actual published DMG/PKG/manifest, bundled Python/engine, English/mixed inference, alignment and CLI/MCP query')
PY

#!/bin/zsh
# RECORD_AI_TEST_ROOT must be an existing writable directory on the test disk.
set -euo pipefail
projectRoot="${0:A:h:h}"
testRoot="${RECORD_AI_TEST_ROOT:?Set RECORD_AI_TEST_ROOT to an existing writable test directory}"
[[ -d "$testRoot" && -w "$testRoot" ]] || { print -u2 'RECORD_AI_TEST_ROOT must already exist and be writable'; exit 1; }
runDir="$(mktemp -d "${testRoot%/}/canonical-asr-test.XXXXXX")"
mkdir -p "$runDir/tmp" "$runDir/cache" "$runDir/fixtures"
source "$projectRoot/Scripts/transcription-test-sources.zsh"
cd "$runDir"
xcrun swiftc -module-cache-path cache -swift-version 5 -parse-as-library \
  $common "$projectRoot/Sources/"{ResilientRecordingJournal,MacSegmentedTrackWriter,MacSegmentedManifest}.swift "$projectRoot/Tests/CanonicalTranscriptionSmoke.swift" -o canonical-asr-smoke
./canonical-asr-smoke fixtures "$projectRoot/Tests/CanonicalASRWorkerFake.py"
print "Evidence directory: $runDir"

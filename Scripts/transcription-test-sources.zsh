# Sourced by the isolated Swift transcription tests after creating runDir.
export TMPDIR="$runDir/tmp/" PYTHONDONTWRITEBYTECODE=1
python3 - "$projectRoot/Sources" "$runDir" <<'PY'
from pathlib import Path
import sys

src, out = map(Path, sys.argv[1:])
text = (src / "TranscriptDocument.swift").read_text()
(out / "Paragraph.swift").write_text(text[:text.index("struct LiveUtterance")] +
                                     text[text.index("struct TranscriptReadingGroup"):])
# Keep test diagnostics outside the installed app's library.
support = "FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]"
diagnostics = (src / "FeedbackDiagnostics.swift").read_text()
if diagnostics.count(support) != 2:
    raise SystemExit("Check the test diagnostics paths before running")
(out / "FeedbackDiagnostics.swift").write_text(diagnostics.replace(support, "FileManager.default.temporaryDirectory"))
PY
common=(
  "$projectRoot/Sources/"{BalancedWatchSync,CanonicalAudioReader,CanonicalAudioInput}.swift
  "$projectRoot/Sources/"{ASRWindowPolicy,TranscriptionEngine,RecordingASRWorker,InferenceGate}.swift
  "$projectRoot/Sources/"{WorkerLogCapture,OfflineRecognitionProgress,Localization,SentencePolicy}.swift
  "$runDir/Paragraph.swift" "$runDir/FeedbackDiagnostics.swift"
)

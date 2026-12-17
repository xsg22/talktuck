"""Synthetic PCM only. Run with the Qwen runtime's pinned dependencies."""
import importlib
import json
from pathlib import Path
import sys
from unittest.mock import patch

import numpy as np

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "Native/QwenRuntime"))
from recording_stream import distinct_text, independent_activity, recognize_tracks
import worker


def speech(seed):
    rng = np.random.default_rng(seed)
    gain = rng.choice([0, .03, .06, .10, .13], 100)
    return np.repeat(gain, 1600).astype("f") * rng.standard_normal(160000).astype("f")


mic, system = speech(11), speech(12)
assert independent_activity(mic, system)
assert not independent_activity(mic, np.zeros_like(mic))
assert not independent_activity(mic, np.roll(mic, 1600) * .2)
assert not independent_activity(np.roll(system, 3200) * .3, system)
assert not independent_activity(mic[:500], system[:500])
assert not distinct_text("预算，四万八千。", "预算四万八千")
assert not distinct_text("项目延期至下周三", "项目延期至下周四")
assert not distinct_text("好的", "周三交付")


def decode(texts):
    replies = iter(texts)
    return recognize_tracks(mic, system, lambda x, at: dict(text=next(replies), start=at, end=at+len(x)/16000))


assert {s["source"] for s in decode(["讨论交付日期", "今天要去清河站"])} == {"microphone", "system"}
for a, b in [("同一段话", "同一段话"), ("", "另一段话"), ("讨论交付日期", "交付日期")]:
    fallback = decode([a, b, "混音重试"])
    assert len(fallback) == 1 and fallback[0]["text"] == "混音重试" and "source" not in fallback[0]


def test_alignment():
    # Channel-specific aligners must see their own samples and never a lookahead
    # from the other source. Speaker identities from the mix are not transferable.
    import tempfile
    packets = []
    for i, source in enumerate(("microphone", "system")):
        clip = dict(text="甲乙"[i], start=0, end=1, frames=16000, language="zh",
                    source=source, separator="\n" if i else "")
        packets.append((clip, np.full(16000, .25+i*.25, dtype="f").tobytes()))

    def align(model, audio, text, language, clip):
        assert np.all(audio == (.25 if text == "甲" else .50))
        return [dict(text=text, start=0, end=.8)]

    with tempfile.TemporaryDirectory() as directory:
        turns = Path(directory)/"voice.json"
        out = Path(directory)/"out.json"
        turns.write_text('{"turns":[]}')
        with patch.object(worker, 'stream_clips', return_value=iter(packets)), \
             patch.object(worker, 'align_words_with_context', side_effect=align), \
             patch.object(worker, 'configure_memory'), \
             patch.object(importlib.import_module('mlx_audio.stt'), 'load'):
            worker.align_stream(directory, turns, out)
        result = json.loads(out.read_text())
        assert [p["source"] for p in result["paragraphs"]] == ["microphone","system"]
        assert all(not p["speakerIDs"] for p in result["paragraphs"])
        assert "".join(w["separator"]+w["text"] for w in result["alignedWords"]) == "甲\n乙"


test_alignment()
print("PASS independent speech, silence, delayed echo, duplicate fallback, source alignment")

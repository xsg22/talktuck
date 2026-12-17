"""One recording, one ASR model. No audio, prompts or decoder state cross requests."""
import json
import select
import struct
import sys


def independent_activity(mic, system):
    """Conservative 20 ms energy gate. Correlated delayed envelopes suggest speaker bleed."""
    import numpy as np

    def envelope(x):
        blocks = x[:len(x) // 320 * 320].reshape(-1, 320)
        return np.sqrt(np.mean(blocks ** 2, axis=1))

    if min(len(mic), len(system)) < 16000:
        return False
    left, right = envelope(mic), envelope(system)
    def active(x):
        return x > max(0.003, float(np.percentile(x, 95)) * 0.065,
                       float(np.percentile(x, 10)) * 2)
    both = active(left) & active(right)
    if np.count_nonzero(both) < 35:
        return False
    # Compare only near active speech so a shared long silence isn't itself
    # classified as echo. A flat envelope isn't enough evidence to split.
    for lag in range(-20, 21):
        a = left[max(0, lag):len(left) + min(0, lag)]
        b = right[max(0, -lag):len(right) - max(0, lag)]
        mask = np.maximum(a, b) > .003
        if np.count_nonzero(mask) < 20:
            continue
        a, b = a[mask], b[mask]
        a, b = a - a.mean(), b - b.mean()
        denom = float(np.linalg.norm(a) * np.linalg.norm(b))
        if denom <= 1e-9 or float(a @ b) > .76 * denom:
            return False
    return True


def distinct_text(a, b):
    from difflib import SequenceMatcher
    def normalize(text):
        return ''.join(c for c in text.casefold() if c.isalnum())
    a, b = normalize(a), normalize(b)
    if min(len(a), len(b)) < 3 or a in b or b in a:
        return False
    return SequenceMatcher(None, a, b, autojunk=False).ratio() < .76


def recognize_tracks(mic, system, recognize):
    import numpy as np
    if system is None:
        return [recognize(mic, 0)]
    if independent_activity(mic, system):
        segments = []
        for source, samples in [('microphone', mic), ('system', system)]:
            # Trim digital silence only. Keep a safety margin around speech.
            active = np.flatnonzero(np.abs(samples) > 2 / 32768)
            start = max(0, int(active[0]) - 4800)
            stop = int(active[-1]) + 4801
            segment = recognize(samples[start:stop], start / 16000)
            segment['source'] = source
            segments.append(segment)
        if distinct_text(segments[0]['text'], segments[1]['text']):
            return sorted(segments, key=lambda s: s['start'])
    # The same gain as CanonicalAudioReader, including when one source is silent.
    return [recognize(mic * np.float32(.45) + system * np.float32(.45), 0)]


def serve(model_path, language, clips, select_hotwords, recognized_segment):
    from inference_lock import exclusive
    from inference_policy import configure_memory
    from language_policy import recognition_language
    import pathlib
    reply = sys.stdout.buffer
    sys.stdout = sys.stderr
    import numpy as np
    import mlx.core as mx
    from mlx_audio.stt import load

    configure_memory(mx)
    model = None
    selected_language = recognition_language(language)
    # Swift waits for the reply before sending the next request. Idle time
    # never holds the inter-process inference lock or a file from a capture.
    while select.select([sys.stdin.buffer], [], [], 55)[0]:
        packet = next(clips, None)
        if packet is None:
            return
        header, data = packet
        if header['start'] != 0:
            raise ValueError('Invalid recording window')
        mic = np.frombuffer(data, dtype='<f4')
        system = None
        if header.get('dual') is True:
            other, pcm = next(clips)
            if other['start'] != 0 or other['frames'] != header['frames']:
                raise ValueError('Unpaired input')
            system = np.frombuffer(pcm, dtype='<f4')
        words, context = header['words'], header['context']
        if (not isinstance(context, str) or len(context) > 2000 or not isinstance(words, list)
                or len(words) > 1000 or any(not isinstance(w, str) or not 2 <= len(w) <= 40
                                            or '\n' in w or '\r' in w for w in words)):
            raise ValueError('Invalid recording hints')
        hints = select_hotwords(words, context) or None

        def recognize(audio, start):
            nonlocal model
            end = start + len(audio) / 16000
            if not np.isfinite(audio).all():
                raise ValueError('Invalid audio')
            if np.max(np.abs(audio)) <= 2 / 32768:
                return dict(text='', start=start, end=end)
            if model is None:
                model = load(pathlib.Path(model_path).resolve(strict=True))
            return recognized_segment(model, audio, start=start, end=end,
                                      language=selected_language, hotwords=hints)

        with exclusive():
            segments = recognize_tracks(mic, system, recognize)
            mx.clear_cache()
        encoded = json.dumps({'segments': segments}, ensure_ascii=False, allow_nan=False).encode()
        reply.write(struct.pack('<I', len(encoded)) + encoded)
        reply.flush()
        del packet, mic, data, system, segments, encoded, recognize
        if header.get('dual') is True:
            del pcm

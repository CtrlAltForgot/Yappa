"""Yappa's Piper speech worker.

Started by tts-piper.js and kept running while people are using TTS, so a
voice is loaded once instead of for every message. It reads one JSON request
per line on stdin and answers on stdout with one JSON line, followed by the
WAV bytes when the request succeeded:

    {"id": "1", "model": "/path/voice.onnx", "text": "hello", "speaker": 0}
    {"id": "1", "ok": true, "bytes": 12345}<12345 bytes of WAV>

Nothing is written to disk and no text is logged.
"""
import io
import json
import os
import sys
import wave
from collections import OrderedDict
from pathlib import Path

MAX_LOADED = max(1, int(os.environ.get("YAPPA_TTS_LOADED_VOICES", "3")))
THREADS = max(1, int(os.environ.get("YAPPA_TTS_THREADS", "2")))
MAX_TEXT = 600

voices = OrderedDict()


def load_voice(model_path):
    voice = voices.get(model_path)
    if voice is not None:
        voices.move_to_end(model_path)
        return voice

    import onnxruntime
    from piper import PiperVoice
    from piper.config import PiperConfig

    with open(f"{model_path}.json", "r", encoding="utf-8") as config_file:
        config = PiperConfig.from_dict(json.load(config_file))
    options = onnxruntime.SessionOptions()
    # A home server is usually doing other things; never take every core.
    options.intra_op_num_threads = THREADS
    options.inter_op_num_threads = 1
    session = onnxruntime.InferenceSession(
        str(model_path), sess_options=options, providers=["CPUExecutionProvider"]
    )
    voice = PiperVoice(
        session=session, config=config, download_dir=Path(model_path).parent
    )
    voices[model_path] = voice
    while len(voices) > MAX_LOADED:
        voices.popitem(last=False)
    return voice


def synthesize(request):
    from piper.config import SynthesisConfig

    text = request.get("text")
    model_path = request.get("model")
    if not isinstance(text, str) or not 0 < len(text) <= MAX_TEXT:
        raise ValueError("bad text")
    if not isinstance(model_path, str) or not model_path.endswith(".onnx"):
        raise ValueError("bad model")
    voice = load_voice(model_path)

    options = {}
    speaker = request.get("speaker")
    if isinstance(speaker, int) and not isinstance(speaker, bool):
        if 0 <= speaker < max(1, voice.config.num_speakers):
            options["speaker_id"] = speaker
    speed = request.get("speed")
    if isinstance(speed, (int, float)) and not isinstance(speed, bool):
        if 0.5 <= speed <= 2.0:
            options["length_scale"] = voice.config.length_scale / speed

    out = io.BytesIO()
    with wave.open(out, "wb") as wav_file:
        voice.synthesize_wav(text, wav_file, syn_config=SynthesisConfig(**options))
    return out.getvalue()


def main():
    stdin = sys.stdin.buffer
    stdout = sys.stdout.buffer
    # Anything a library prints must not corrupt the reply stream.
    sys.stdout = sys.stderr
    while True:
        line = stdin.readline()
        if not line:
            return
        request_id = None
        try:
            request = json.loads(line)
            request_id = request.get("id")
            if request.get("op") == "ping":
                import piper  # noqa: F401  (proves the tools are installed)

                reply, audio = {"id": request_id, "ok": True, "bytes": 0}, b""
            else:
                audio = synthesize(request)
                reply = {"id": request_id, "ok": True, "bytes": len(audio)}
        except Exception as error:  # pylint: disable=broad-except
            reply = {"id": request_id, "ok": False, "error": type(error).__name__}
            audio = b""
        stdout.write(json.dumps(reply).encode("utf-8") + b"\n")
        stdout.write(audio)
        stdout.flush()


if __name__ == "__main__":
    main()

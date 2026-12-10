# Yappa's voice cloning worker (custom text to speech voices).
# Built and started by setup.sh; see docs/internal/TTS.md.
FROM python:3.11-slim-bookworm
RUN apt-get update && apt-get install -y --no-install-recommends ffmpeg libsndfile1 git ca-certificates && rm -rf /var/lib/apt/lists/*
RUN pip install --no-cache-dir 'chatterbox-tts @ git+https://github.com/resemble-ai/chatterbox.git@5de7a54aa4e5e2baadb0182dde554908b48b85c2'
ENV HF_HOME=/models HF_HUB_DISABLE_TELEMETRY=1 HF_HUB_DISABLE_XET=1 OMP_NUM_THREADS=4
COPY server.py voice_cache.py activity.py speech_settings.py /app/
CMD ["python","/app/server.py"]

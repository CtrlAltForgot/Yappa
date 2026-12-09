FROM node:22-bookworm-slim AS dependencies

WORKDIR /app

RUN apt-get update \
  && apt-get install -y --no-install-recommends python3 make g++ \
  && rm -rf /var/lib/apt/lists/*

COPY package*.json ./
RUN npm ci --omit=dev

FROM node:22-bookworm-slim AS runtime

ENV NODE_ENV=production
WORKDIR /app

# DJ app tools: FFmpeg prepares 320 kbps MP3s, yt-dlp fetches YouTube and
# SoundCloud audio (using this image's Node as its JavaScript runtime), and
# ytmusicapi reads YouTube Music's catalog for song matching. Versions are
# pinned; bump yt-dlp when YouTube changes break fetching.
RUN apt-get update \
  && apt-get install -y --no-install-recommends ffmpeg python3 python3-venv ca-certificates \
  && rm -rf /var/lib/apt/lists/* \
  && python3 -m venv /opt/dj-tools \
  && /opt/dj-tools/bin/pip install --no-cache-dir 'yt-dlp[default]==2026.12.6' 'ytmusicapi==1.12.4' \
  && /opt/dj-tools/bin/yt-dlp --version
ENV PATH="/opt/dj-tools/bin:${PATH}" \
  PYTHONDONTWRITEBYTECODE=1

# Text to speech: Piper (the engine the Synopti bot uses) in its own venv,
# with one English voice built in so TTS works with no setup. More voices are
# added from Server Admin > TTS and live in the data volume. The voice
# download is allowed to fail so a Hugging Face outage cannot block a server
# update; the TTS page then offers the same voice from its list.
RUN python3 -m venv /opt/tts-tools \
  && /opt/tts-tools/bin/pip install --no-cache-dir 'piper-tts==1.8.0' \
  && /opt/tts-tools/bin/python -c "import piper, onnxruntime" \
  && mkdir -p /opt/tts-voices \
  && (cd /opt/tts-voices \
    && /opt/tts-tools/bin/python -m piper.download_voices en_US-lessac-medium \
    || echo "warning: built-in TTS voice not downloaded") \
  && rm -f /opt/tts-voices/*.part \
  && chmod -R a+rX /opt/tts-voices

COPY --from=dependencies --chown=node:node /app/node_modules ./node_modules
COPY --chown=node:node package*.json ./
COPY --chown=node:node src ./src

USER node
EXPOSE 4100

HEALTHCHECK --interval=30s --timeout=5s --start-period=10s --retries=3 \
  CMD ["node", "-e", "fetch('http://127.0.0.1:4100/health').then(r=>{if(!r.ok)process.exit(1)}).catch(()=>process.exit(1))"]

CMD ["node", "src/server.js"]

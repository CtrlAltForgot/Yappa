#!/usr/bin/env bash
# Sets up Yappa's voice cloning worker, which makes custom text to speech
# voices possible. Run it once, as root, on the machine that runs Yappa's
# backend:
#
#   bash src/voice-worker/setup.sh                 set up or refresh
#   bash src/voice-worker/setup.sh --models DIR    use model files in DIR
#   bash src/voice-worker/setup.sh --full-build    do not reuse another image
#   bash src/voice-worker/setup.sh --remove        take it out again
#
# It builds the worker image, writes docker-compose.override.yml beside
# docker-compose.yml (Docker Compose reads that file by itself, and Yappa's
# updater leaves it alone), creates an access token, and points the backend
# at the worker through two lines in .env. The worker has no published
# port: only Yappa's own containers can reach it.
#
# It needs an NVIDIA GPU that Docker can use, and the Chatterbox
# Multilingual V3 model files in a folder with "v3" and "v3-pkuseg" inside.
set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
DEPLOY_DIR="${YAPPA_DEPLOY_DIR:-$(cd -- "$SCRIPT_DIR/../.." && pwd)}"
MODELS_DIR="${YAPPA_VOICE_MODELS:-/mnt/cache/appdata/synoptibot-v3-models}"
REUSE_IMAGE="${YAPPA_VOICE_BASE_IMAGE:-synoptibot-worker:v3-candidate}"
IMAGE="yappa-voice-worker:local"
OVERRIDE="docker-compose.override.yml"
MARKER="# Managed by src/voice-worker/setup.sh"
TOKEN_FILE="voice-worker-token.txt"
FULL_BUILD=0
REMOVE=0

say() { printf '\n==> %s\n' "$*"; }
die() { printf '\nStopped: %s\n' "$*" >&2; exit 1; }

while (($# > 0)); do
  case "$1" in
    --models) MODELS_DIR="${2:-}"; shift 2 ;;
    --full-build) FULL_BUILD=1; shift ;;
    --remove) REMOVE=1; shift ;;
    *) die "unknown option $1" ;;
  esac
done

cd "$DEPLOY_DIR"
[[ -f docker-compose.yml && -f .env ]] || die "$DEPLOY_DIR is not a Yappa server folder."
command -v docker >/dev/null 2>&1 || die "Docker is not installed."
if docker compose version >/dev/null 2>&1; then
  compose() { docker compose "$@"; }
elif command -v docker-compose >/dev/null 2>&1; then
  compose() { docker-compose "$@"; }
else
  die "Docker Compose is not installed."
fi

set_env() {
  local key="$1" value="$2" tmp
  tmp="$(mktemp .env.XXXXXX)"
  grep -v "^${key}=" .env > "$tmp" || true
  if [[ -n "$value" ]]; then printf '%s=%s\n' "$key" "$value" >> "$tmp"; fi
  chown --reference=.env "$tmp" 2>/dev/null || true
  chmod --reference=.env "$tmp" 2>/dev/null || true
  mv "$tmp" .env
}

restart_backend() {
  compose up -d --remove-orphans
  if docker inspect yappa-proxy >/dev/null 2>&1; then
    docker restart yappa-proxy >/dev/null 2>&1 || true
  fi
}

if ((REMOVE)); then
  if [[ -f "$OVERRIDE" ]]; then
    grep -qF "$MARKER" "$OVERRIDE" || die "$OVERRIDE was not written by this script. Remove the yappa-voice service from it by hand."
    rm -f -- "$OVERRIDE"
  fi
  set_env YAPPA_TTS_CLONE_URL ""
  set_env YAPPA_TTS_CLONE_TOKEN ""
  rm -f -- "$TOKEN_FILE"
  restart_backend
  say "The voice cloning worker is removed. Custom voices fall back to the built-in voices."
  exit 0
fi

if [[ -f "$OVERRIDE" ]] && ! grep -qF "$MARKER" "$OVERRIDE"; then
  die "$OVERRIDE already exists and was not written by this script. Move it away or add the yappa-voice service to it by hand."
fi
[[ -d "$MODELS_DIR/v3" ]] || die "no model files found in $MODELS_DIR (expected a \"v3\" folder). Pass --models DIR."
docker info 2>/dev/null | grep -qi 'nvidia' \
  || die "Docker has no NVIDIA runtime. Install the NVIDIA driver and container toolkit first (on Unraid: the Nvidia-Driver plugin)."

RUNTIME_UID="$(stat -c '%u' data 2>/dev/null || echo 1000)"
RUNTIME_GID="$(stat -c '%g' data 2>/dev/null || echo 1000)"
if [[ "$RUNTIME_UID" == "0" ]]; then RUNTIME_UID=1000; RUNTIME_GID=1000; fi

say "Building the voice worker image"
if ((FULL_BUILD == 0)) && docker image inspect "$REUSE_IMAGE" >/dev/null 2>&1; then
  echo "Reusing the speech libraries from $REUSE_IMAGE."
  docker build -f "$SCRIPT_DIR/Dockerfile.reuse" --build-arg "BASE_IMAGE=$REUSE_IMAGE" -t "$IMAGE" "$SCRIPT_DIR"
else
  echo "This downloads several gigabytes the first time."
  docker build -f "$SCRIPT_DIR/Dockerfile" -t "$IMAGE" "$SCRIPT_DIR"
fi

if [[ ! -s "$TOKEN_FILE" ]]; then
  (umask 077; head -c 32 /dev/urandom | od -An -tx1 | tr -d ' \n' > "$TOKEN_FILE")
fi
chown "$RUNTIME_UID:$RUNTIME_GID" "$TOKEN_FILE"
chmod 600 "$TOKEN_FILE"

say "Writing $OVERRIDE"
cat > "$OVERRIDE" <<YAML
$MARKER (Yappa custom voices).
# Run that script again to change it, or with --remove to take it out.
services:
  yappa-voice:
    image: $IMAGE
    container_name: yappa-voice
    user: "$RUNTIME_UID:$RUNTIME_GID"
    runtime: nvidia
    environment:
      NVIDIA_VISIBLE_DEVICES: all
      NVIDIA_DRIVER_CAPABILITIES: compute,utility
      VOICE_DEVICE: cuda
      VOICE_ENGINE: v3
      VOICE_MODEL_DIR: /models/v3
      PKUSEG_HOME: /models/v3-pkuseg
      NUMBA_CACHE_DIR: /tmp/numba
      XDG_CACHE_HOME: /tmp/cache
      VOICE_BIND: 0.0.0.0
      VOICE_PORT: '8799'
      MAX_GPU_UTIL: '45'
      IDLE_SECONDS: '1800'
      VOICE_CACHE_SIZE: '8'
    volumes:
      - $MODELS_DIR:/models
      - ./$TOKEN_FILE:/run/secrets/worker-token:ro
    read_only: true
    cap_drop: [ALL]
    security_opt: [no-new-privileges:true]
    tmpfs: ["/tmp:size=512m"]
    mem_limit: 10g
    cpus: 4
    logging: {driver: json-file, options: {max-size: 5m, max-file: '2'}}
    restart: unless-stopped
YAML

set_env YAPPA_TTS_CLONE_URL "http://yappa-voice:8799"
set_env YAPPA_TTS_CLONE_TOKEN "$(cat "$TOKEN_FILE")"

say "Starting the worker and restarting the backend"
restart_backend

sleep 5
if [[ "$(docker inspect --format '{{.State.Running}}' yappa-voice 2>/dev/null || true)" != "true" ]]; then
  docker logs --tail 30 yappa-voice 2>&1 || true
  die "the worker did not stay running. Its last log lines are above."
fi
say "The voice cloning worker is running."
echo "Switch on custom voices in Yappa: Server Admin > TTS > Custom voices."

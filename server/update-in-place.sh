#!/usr/bin/env bash
# Updates the backend code of an in-place Docker Compose deployment of Yappa,
# such as the project's Unraid host, to a revision of the GitHub repository.
#
# Run as the deployment's administrator on the server itself:
#
#   curl -fsSL https://raw.githubusercontent.com/CtrlAltForgot/Yappa/main/server/update-in-place.sh | bash
#
# To install a specific revision instead of main, end the line with
# "| bash -s -- REVISION". The Server Updates button in the client uses the
# same script through backend-updater.sh, which passes it a verified release.
#
# It replaces only src/, package.json, package-lock.json and the Dockerfile
# (the backend image recipe, which carries tools such as the DJ app's FFmpeg
# and yt-dlp). It never touches .env, data/, docker-compose.yml or the
# Caddyfile. livekit.yaml is rebuilt from .env with the release's
# livekit-config.sh; if that changes it, LiveKit is restarted and the
# previous file is put back unless LiveKit then stays up.
# The new image is built before the running backend is stopped, the data
# folder is copied while the backend is stopped, and the previous code and
# data are put back automatically if the new backend does not become healthy.
#
#   YAPPA_DEPLOY_DIR   deployment folder (default /mnt/user/appdata/yappa)
set -euo pipefail
umask 077
export LC_ALL=C

# Everything runs inside main so that a piped copy of this script is read in
# full before the first command starts, and no command can swallow the rest.
main() {
  local REF="${1:-main}"
  DEPLOY_DIR="${YAPPA_DEPLOY_DIR:-/mnt/user/appdata/yappa}"
  REPOSITORY="CtrlAltForgot/Yappa"
  BACKEND_CONTAINER="newchat-node"
  PROXY_CONTAINER="yappa-proxy"
  LIVEKIT_CONTAINER="yappa-livekit"
  LIVEKIT_SETTLE_SECONDS="${YAPPA_UPDATE_LIVEKIT_SETTLE_SECONDS:-15}"
  SOURCE_URL="${YAPPA_UPDATE_SOURCE_URL:-https://codeload.github.com/$REPOSITORY/tar.gz/$REF}"
  HEALTH_ATTEMPTS="${YAPPA_UPDATE_HEALTH_ATTEMPTS:-60}"
  HEALTH_DELAY="${YAPPA_UPDATE_HEALTH_DELAY:-3}"

  say() { printf '\n==> %s\n' "$*"; }
  die() { printf '\nYappa update stopped: %s\n' "$*" >&2; exit 1; }

  [[ "$REF" =~ ^[A-Za-z0-9._/-]+$ ]] || die "the revision name is not valid."
  [[ "$HEALTH_ATTEMPTS" =~ ^[1-9][0-9]{0,3}$ && "$HEALTH_DELAY" =~ ^[0-9]{1,3}$ \
    && "$LIVEKIT_SETTLE_SECONDS" =~ ^[0-9]{1,3}$ ]] \
    || die "the health check settings are not valid."
  for tool in curl tar docker diff cmp cp mv du df mktemp date; do
    command -v "$tool" >/dev/null 2>&1 || die "this server has no '$tool' command."
  done
  if docker compose version >/dev/null 2>&1; then
    compose() { docker compose "$@"; }
  elif command -v docker-compose >/dev/null 2>&1; then
    compose() { docker-compose "$@"; }
  else
    die "Docker Compose is not installed."
  fi

  [[ -d "$DEPLOY_DIR" ]] || die "$DEPLOY_DIR does not exist."
  cd "$DEPLOY_DIR"
  for required in docker-compose.yml Dockerfile package.json package-lock.json .env; do
    [[ -f "$required" ]] || die "$DEPLOY_DIR/$required is missing; this is not the expected Yappa deployment."
  done
  for required in src data; do
    [[ -d "$required" ]] || die "$DEPLOY_DIR/$required is missing; this is not the expected Yappa deployment."
  done
  [[ -f src/server.js ]] || die "$DEPLOY_DIR/src/server.js is missing."

  WORK="$(mktemp -d)"
  trap 'rm -rf -- "$WORK"' EXIT

  say "Downloading Yappa ($REF)"
  curl -fsSL --retry 2 "$SOURCE_URL" -o "$WORK/source.tar.gz" \
    || die "the download from GitHub failed. Nothing was changed."
  mkdir "$WORK/source"
  tar -xzf "$WORK/source.tar.gz" -C "$WORK/source" \
    || die "the download could not be unpacked. Nothing was changed."
  NEW=""
  for candidate in "$WORK"/source/*/server; do
    [[ -d "$candidate" ]] && NEW="$candidate"
  done
  [[ -n "$NEW" && -f "$NEW/src/server.js" && -f "$NEW/package.json" \
    && -f "$NEW/package-lock.json" ]] \
    || die "the download does not contain the Yappa backend. Nothing was changed."

  # Never install code older than what runs: an older backend refuses the
  # newer database and the update would only roll back. The running backend
  # records its database version in data/backend-info.json.
  target_schema=""
  if [[ -f "$NEW/install-manifest.json" ]]; then
    target_schema="$(sed -n 's/^[[:space:]]*"databaseSchemaVersion":[[:space:]]*\([0-9][0-9]*\).*/\1/p' \
      "$NEW/install-manifest.json" | head -n 1)"
  fi
  current_schema=""
  if [[ -f data/backend-info.json && ! -L data/backend-info.json ]]; then
    current_schema="$(head -c 4096 data/backend-info.json \
      | grep -oE '"schemaVersion": *[0-9]{1,6}' | grep -oE '[0-9]+$' | head -n 1 || true)"
  fi
  if [[ "$target_schema" =~ ^[0-9]+$ && "$current_schema" =~ ^[0-9]+$ ]] \
    && (( target_schema < current_schema )); then
    die "this version is older than the one the server runs (database version $target_schema, the server is on $current_schema). Nothing was changed."
  fi

  # LiveKit restarted with the new file and did not restart again within
  # the settle time ("address already in use" fails within a second).
  livekit_steady() {
    local state restarts now waited
    state="$(docker inspect --format '{{.State.Running}} {{.RestartCount}}' \
      "$LIVEKIT_CONTAINER" 2>/dev/null || true)"
    [[ "$state" == "true "* ]] || return 1
    restarts="${state#true }"
    for ((waited = 0; waited < LIVEKIT_SETTLE_SECONDS; waited++)); do
      sleep 1
      now="$(docker inspect --format '{{.State.Running}} {{.RestartCount}}' \
        "$LIVEKIT_CONTAINER" 2>/dev/null || true)"
      [[ "$now" == "true $restarts" ]] || return 1
    done
    return 0
  }

  # livekit.yaml is built only from .env, so the release's generator can
  # rebuild it. This is how a LiveKit configuration fix reaches a server that
  # only presses the Server Updates button. A problem here never stops the
  # backend update.
  refresh_livekit_config() {
    local generator="$NEW/livekit-config.sh" current="$DEPLOY_DIR/livekit.yaml"
    [[ -f "$generator" && -f "$current" && ! -L "$current" ]] || return 0
    if ! bash "$generator" "$DEPLOY_DIR/.env" > "$WORK/livekit.yaml" 2> "$WORK/livekit-config.err"; then
      echo "Note: LiveKit's configuration was left as it is: $(head -n 1 "$WORK/livekit-config.err")"
      return 0
    fi
    cmp -s "$WORK/livekit.yaml" "$current" && return 0
    say "Updating LiveKit's configuration"
    cp -p "$current" "$DEPLOY_DIR/livekit.yaml.previous"
    # Written in place, so the file keeps its owner and mode.
    cat "$WORK/livekit.yaml" > "$current"
    docker restart "$LIVEKIT_CONTAINER" >/dev/null 2>&1 || true
    if livekit_steady; then
      echo "LiveKit restarted with the new configuration; the previous one is in livekit.yaml.previous."
      return 0
    fi
    cat "$DEPLOY_DIR/livekit.yaml.previous" > "$current"
    docker restart "$LIVEKIT_CONTAINER" >/dev/null 2>&1 || true
    echo "Note: LiveKit did not stay up with the new configuration, so the previous one was put back."
    docker logs --tail 5 "$LIVEKIT_CONTAINER" 2>&1 | grep -vi key || true
  }

  refresh_livekit_config

  if diff -rq "$NEW/src" src >/dev/null 2>&1 \
    && cmp -s "$NEW/package.json" package.json \
    && cmp -s "$NEW/package-lock.json" package-lock.json \
    && { [[ ! -f "$NEW/Dockerfile" ]] || cmp -s "$NEW/Dockerfile" Dockerfile; }; then
    say "The backend code is already up to date. Nothing was changed."
    exit 0
  fi

  for unmanaged in docker-compose.yml Caddyfile; do
    if [[ -f "$NEW/$unmanaged" && -f "$unmanaged" ]] \
      && ! cmp -s "$NEW/$unmanaged" "$unmanaged"; then
      echo "Note: $unmanaged here differs from the repository and is left as it is."
    fi
  done

  STAMP="$(date +%Y%m%d-%H%M%S)"
  BACKUP="$(dirname -- "$DEPLOY_DIR")/$(basename -- "$DEPLOY_DIR")-update-backups/$STAMP"
  data_kb="$(du -sk data | cut -f1)"
  free_kb="$(df -Pk "$(dirname -- "$DEPLOY_DIR")" | tail -n 1 | tr -s ' ' | cut -d ' ' -f4)"
  if [[ "$free_kb" =~ ^[0-9]+$ ]] && (( free_kb < data_kb * 2 + 1048576 )); then
    die "there is not enough free disk space to back up the data folder first."
  fi
  mkdir -p "$BACKUP/code"
  cp -a src package.json package-lock.json Dockerfile "$BACKUP/code/"

  install_code() {
    local from="$1"
    rm -rf -- "$DEPLOY_DIR/src.incoming"
    cp -a "$from/src" "$DEPLOY_DIR/src.incoming"
    rm -rf -- "$DEPLOY_DIR/src.replaced"
    mv "$DEPLOY_DIR/src" "$DEPLOY_DIR/src.replaced"
    mv "$DEPLOY_DIR/src.incoming" "$DEPLOY_DIR/src"
    rm -rf -- "$DEPLOY_DIR/src.replaced"
    cp "$from/package.json" "$DEPLOY_DIR/package.json"
    cp "$from/package-lock.json" "$DEPLOY_DIR/package-lock.json"
    if [[ -f "$from/Dockerfile" ]]; then
      cp "$from/Dockerfile" "$DEPLOY_DIR/Dockerfile"
    fi
    chown -R --reference="$DEPLOY_DIR/docker-compose.yml" \
      "$DEPLOY_DIR/src" "$DEPLOY_DIR/package.json" \
      "$DEPLOY_DIR/package-lock.json" "$DEPLOY_DIR/Dockerfile" 2>/dev/null || true
    chmod -R u+rwX,go+rX "$DEPLOY_DIR/src" 2>/dev/null || true
  }

  backend_healthy() {
    local attempt status
    for attempt in $(seq 1 "$HEALTH_ATTEMPTS"); do
      status="$(docker inspect --format '{{if .State.Health}}{{.State.Health.Status}}{{else}}{{.State.Status}}{{end}}' \
        "$BACKEND_CONTAINER" 2>/dev/null || true)"
      if [[ "$status" == "healthy" || "$status" == "running" ]]; then
        return 0
      fi
      sleep "$HEALTH_DELAY"
    done
    return 1
  }

  # Recreating the backend container can leave the proxy unable to resolve
  # its name ("lookup newchat-node: no such host") until the proxy restarts,
  # which was seen on Unraid on 2026-12-09. Restart it after every swap.
  refresh_proxy() {
    if docker inspect "$PROXY_CONTAINER" >/dev/null 2>&1; then
      docker restart "$PROXY_CONTAINER" >/dev/null 2>&1 \
        || echo "Note: restarting $PROXY_CONTAINER failed; run 'docker restart $PROXY_CONTAINER'."
    fi
  }

  # A manual run changes the code without telling the client updater which
  # release this is, so its record would go stale.
  forget_release_record() {
    if [[ "${YAPPA_UPDATE_CALLER:-}" != "backend-updater" ]]; then
      rm -f -- "$DEPLOY_DIR/backend-updater/installed-release" 2>/dev/null || true
    fi
  }

  say "Building the new backend (the current one keeps running)"
  install_code "$NEW"
  if ! compose build; then
    install_code "$BACKUP/code"
    die "the new backend did not build. The previous code was put back and the server was never stopped."
  fi

  say "Stopping the backend and copying its data to $BACKUP/data"
  compose stop "$BACKEND_CONTAINER"
  if ! cp -a data "$BACKUP/data"; then
    install_code "$BACKUP/code"
    compose up -d || true
    refresh_proxy
    die "the data folder could not be backed up. The previous backend was started again."
  fi

  # Prints the IANA time zone of this host (for example America/Chicago), or
  # nothing if it cannot be told. The backend runs in a UTC container, so the
  # server calendar learns the host's zone from the file this feeds.
  host_time_zone() {
    local zone="" target="" file="" root=/usr/share/zoneinfo
    if command -v timedatectl >/dev/null 2>&1; then
      zone="$(timedatectl show -p Timezone --value 2>/dev/null || true)"
    fi
    if [[ -z "$zone" && -L /etc/localtime ]]; then
      target="$(readlink -f /etc/localtime 2>/dev/null || true)"
      [[ "$target" == */zoneinfo/* ]] && zone="${target#*/zoneinfo/}"
      zone="${zone#posix/}"
      zone="${zone#right/}"
    fi
    if [[ -z "$zone" && -f /etc/timezone ]]; then
      zone="$(head -n 1 /etc/timezone 2>/dev/null | tr -d '[:space:]' || true)"
    fi
    # Unraid keeps the zone picked in Settings > Date and Time here.
    if [[ -z "$zone" && -f /boot/config/ident.cfg ]]; then
      zone="$(sed -n 's/^timeZone="\{0,1\}\([^"]*\)"\{0,1\}[[:space:]]*$/\1/p' \
        /boot/config/ident.cfg 2>/dev/null | head -n 1 || true)"
    fi
    # Last resort: /etc/localtime is a copy of one of the zone files.
    if [[ -z "$zone" && -f /etc/localtime && -d "$root" ]]; then
      while IFS= read -r file; do
        if cmp -s -- "$file" /etc/localtime; then
          zone="${file#"$root"/}"
          break
        fi
      done < <(find "$root" -type f ! -path "$root/posix/*" ! -path "$root/right/*" \
        -path "$root/*/*" 2>/dev/null | LC_ALL=C sort)
    fi
    [[ "$zone" == "Etc/UTC" || "$zone" == "Etc/Universal" || "$zone" == "Universal" || "$zone" == "Zulu" ]] && zone="UTC"
    if (( ${#zone} <= 64 )) && [[ "$zone" =~ ^[A-Za-z0-9_+-]+(/[A-Za-z0-9_+-]+)*$ ]]; then
      printf '%s\n' "$zone"
    fi
  }

  # Records the host's time zone for the server calendar. Written through a
  # rename from the deployment folder so nothing in data/ is written through.
  write_host_time_zone() {
    local zone tmp
    [[ -d data && ! -L data ]] || return 0
    [[ "$(stat -c %d .)" == "$(stat -c %d data)" ]] || return 0
    zone="$(host_time_zone)"
    [[ -n "$zone" ]] || return 0
    tmp="$(mktemp "$DEPLOY_DIR/.host-timezone.XXXXXXXX")" || return 0
    printf '%s\n' "$zone" > "$tmp"
    chmod 644 "$tmp"
    mv -fT -- "$tmp" data/host-timezone 2>/dev/null || rm -f -- "$tmp"
  }
  write_host_time_zone || true

  say "Starting the updated backend"
  if compose up -d && backend_healthy; then
    refresh_proxy
    forget_release_record
    say "Yappa's backend is updated to $REF and healthy."
    echo "The previous code and data are kept in $BACKUP"
    compose ps || true
    exit 0
  fi

  say "The updated backend did not become healthy. Putting the previous version back."
  docker logs --tail 40 "$BACKEND_CONTAINER" 2>&1 || true
  compose stop "$BACKEND_CONTAINER" || true
  install_code "$BACKUP/code"
  mv data "data.failed-update-$STAMP"
  cp -a "$BACKUP/data" data
  compose build || true
  compose up -d || true
  if backend_healthy; then
    refresh_proxy
    die "the update failed and the previous backend is running again. The data from the failed attempt is in $DEPLOY_DIR/data.failed-update-$STAMP."
  fi
  refresh_proxy
  die "the update failed and the previous backend did not come back either. Code and data backups are in $BACKUP."
}

main "$@" </dev/null

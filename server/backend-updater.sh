#!/usr/bin/env bash
# Host-side helper that lets a Yappa server owner update the backend from the
# Yappa client (Server Admin > Server Updates), by hand or automatically.
#
# The backend container never gets Docker access or any way to run commands on
# the host. It can only drop a request file into its own data folder. This
# helper, run by the host's cron as root once a minute, notices that file and
# then decides everything itself:
#
#   * it only ever installs the newest published release of the official
#     repository, resolved from GitHub by this helper (the request carries no
#     version, URL or command);
#   * it checks that the release's tag points at the exact commit the release
#     names, and downloads the source of that exact commit over HTTPS;
#   * it hands the download to update-in-place.sh, which builds first, backs up
#     the code and the stopped data folder, and puts both back if the new
#     backend does not become healthy;
#   * it writes progress to data/backend-update-status.json for the backend to
#     show to the owner, replacing that file with an atomic rename so nothing
#     the container controls is ever written through.
#
# One-time setup on the server (Unraid: in the web terminal, as root):
#
#   curl -fsSL https://raw.githubusercontent.com/CtrlAltForgot/Yappa/main/server/backend-updater.sh | bash -s -- install
#
# Commands: install, run (what cron calls), status, uninstall.
#
#   YAPPA_DEPLOY_DIR   deployment folder (default /mnt/user/appdata/yappa)
set -euo pipefail
umask 022
export LC_ALL=C
export PATH="${PATH:+$PATH:}/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"

HELPER_VERSION=5
REPOSITORY="${YAPPA_UPDATE_REPOSITORY:-CtrlAltForgot/Yappa}"
GITHUB_API="${YAPPA_UPDATE_GITHUB_API:-https://api.github.com}"
CODELOAD="${YAPPA_UPDATE_CODELOAD:-https://codeload.github.com}"
RAW_BASE="${YAPPA_UPDATE_RAW_BASE:-https://raw.githubusercontent.com}"
DEPLOY_DIR="${YAPPA_DEPLOY_DIR:-/mnt/user/appdata/yappa}"
HELPER_DIR="$DEPLOY_DIR/backend-updater"
DATA_DIR="$DEPLOY_DIR/data"
REQUEST_FILE="$DATA_DIR/backend-update-request.json"
STATUS_FILE="$DATA_DIR/backend-update-status.json"
INSTALLED_FILE="$HELPER_DIR/installed-release"
LOG_FILE="$HELPER_DIR/last-update.log"
UNRAID_CRON="/boot/config/plugins/dynamix/yappa-backend-updater.cron"
CRON_D="/etc/cron.d/yappa-backend-updater"

TAG_PATTERN='^v[0-9]+\.[0-9]+\.[0-9]+(-dev\.[0-9]{8}(\.[0-9]+)?)?$'
COMMIT_PATTERN='^[a-f0-9]{40}$'

die() { printf 'Yappa backend updater: %s\n' "$*" >&2; exit 1; }
now() { date -u +%Y-%m-%dT%H:%M:%SZ; }

# Newer coreutils can refuse outright instead of copying across file systems.
MV_NO_COPY=()
if mv --help 2>/dev/null | grep -q -- '--no-copy'; then
  MV_NO_COPY=(--no-copy)
fi

# Keeps only characters that are safe inside a JSON string and in a log line.
clean() {
  printf '%s' "$1" | tr -cd 'A-Za-z0-9 ._:/()+,=@-' | cut -c 1-240
}

# State shared with write_status.
STATE="idle"
PHASE=""
ERROR=""
REQUEST_ID=""
REQUEST_MODE=""
STARTED_AT=""
FINISHED_AT=""
TARGET_TAG=""
TARGET_COMMIT=""
INSTALLED_TAG=""
INSTALLED_COMMIT=""
INSTALLED_AT=""

json_string_or_null() {
  if [[ -z "$1" ]]; then printf 'null'; else printf '"%s"' "$(clean "$1")"; fi
}

load_installed() {
  INSTALLED_TAG=""
  INSTALLED_COMMIT=""
  INSTALLED_AT=""
  [[ -f "$INSTALLED_FILE" && ! -L "$INSTALLED_FILE" ]] || return 0
  local tag commit at
  read -r tag commit at < "$INSTALLED_FILE" || true
  if [[ "$tag" =~ $TAG_PATTERN && "$commit" =~ $COMMIT_PATTERN ]]; then
    INSTALLED_TAG="$tag"
    INSTALLED_COMMIT="$commit"
    INSTALLED_AT="$(clean "${at:-}")"
  fi
}

# Restores the last finished state so a heartbeat does not erase the result of
# the previous update.
load_previous_status() {
  [[ -f "$HELPER_DIR/status.json" && ! -L "$HELPER_DIR/status.json" ]] || return 0
  local text
  text="$(head -c 8192 "$HELPER_DIR/status.json")"
  field() {
    printf '%s' "$text" | grep -oE "\"$1\": *\"[^\"]*\"" | head -n 1 \
      | sed -E 's/^"[^"]*": *"//; s/"$//' || true
  }
  STATE="$(field state)"
  case "$STATE" in
    succeeded|failed|rolled_back|up_to_date|idle) ;;
    # A run that died mid-update (host reboot) is reported as interrupted.
    updating) STATE="failed"; ERROR="The previous update was interrupted before it finished." ;;
    *) STATE="idle" ;;
  esac
  PHASE="$(field phase)"
  [[ -n "$ERROR" ]] || ERROR="$(field error)"
  REQUEST_ID="$(field requestId)"
  REQUEST_MODE="$(field requestMode)"
  STARTED_AT="$(field startedAt)"
  FINISHED_AT="$(field finishedAt)"
  TARGET_TAG="$(field targetTag)"
  TARGET_COMMIT="$(field targetCommit)"
}

write_status() {
  local tmp
  load_installed
  tmp="$(mktemp "$HELPER_DIR/.status.XXXXXXXX")"
  {
    printf '{\n'
    printf '  "schema": 1,\n'
    printf '  "helperVersion": %d,\n' "$HELPER_VERSION"
    printf '  "heartbeatAt": "%s",\n' "$(now)"
    printf '  "state": "%s",\n' "$(clean "$STATE")"
    printf '  "phase": %s,\n' "$(json_string_or_null "$PHASE")"
    printf '  "error": %s,\n' "$(json_string_or_null "$ERROR")"
    printf '  "requestId": %s,\n' "$(json_string_or_null "$REQUEST_ID")"
    printf '  "requestMode": %s,\n' "$(json_string_or_null "$REQUEST_MODE")"
    printf '  "startedAt": %s,\n' "$(json_string_or_null "$STARTED_AT")"
    printf '  "finishedAt": %s,\n' "$(json_string_or_null "$FINISHED_AT")"
    printf '  "targetTag": %s,\n' "$(json_string_or_null "$TARGET_TAG")"
    printf '  "targetCommit": %s,\n' "$(json_string_or_null "$TARGET_COMMIT")"
    printf '  "installedTag": %s,\n' "$(json_string_or_null "$INSTALLED_TAG")"
    printf '  "installedCommit": %s,\n' "$(json_string_or_null "$INSTALLED_COMMIT")"
    printf '  "installedAt": %s\n' "$(json_string_or_null "$INSTALLED_AT")"
    printf '}\n'
  } > "$tmp"
  chmod 644 "$tmp"
  cp -f -- "$tmp" "$HELPER_DIR/status.json.new"
  mv -f -- "$HELPER_DIR/status.json.new" "$HELPER_DIR/status.json"
  # rename(2) replaces whatever entry the container left at the status path,
  # including a symbolic link, without ever writing through it. The helper
  # folder and the data folder are checked to be on one file system first, so
  # mv can never fall back to a copy that would open the destination.
  if [[ -d "$DATA_DIR" && ! -L "$DATA_DIR" ]]; then
    mv -fT "${MV_NO_COPY[@]}" -- "$tmp" "$STATUS_FILE" 2>/dev/null || rm -f -- "$tmp"
  else
    rm -f -- "$tmp"
  fi
}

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

# Keeps data/host-timezone current (the backend follows it for the server
# calendar). Written through a rename from the root-owned helper folder, like
# the status file, so nothing the container controls is written through.
write_host_time_zone() {
  local zone tmp
  [[ -d "$DATA_DIR" && ! -L "$DATA_DIR" ]] || return 0
  zone="$(host_time_zone)"
  [[ -n "$zone" ]] || return 0
  tmp="$(mktemp "$HELPER_DIR/.host-timezone.XXXXXXXX")" || return 0
  printf '%s\n' "$zone" > "$tmp"
  chmod 644 "$tmp"
  mv -fT "${MV_NO_COPY[@]}" -- "$tmp" "$DATA_DIR/host-timezone" 2>/dev/null \
    || rm -f -- "$tmp"
}

# The automated tests run the helper against a stand-in deployment without
# root; nothing else should set this.
require_root() {
  [[ "$(id -u)" == "0" || "${YAPPA_UPDATER_TEST_NON_ROOT:-}" == "1" ]] \
    || die "run this as root."
}

check_layout() {
  require_root
  [[ -d "$DEPLOY_DIR" && ! -L "$DEPLOY_DIR" ]] || die "$DEPLOY_DIR does not exist."
  [[ -d "$DATA_DIR" && ! -L "$DATA_DIR" ]] || die "$DATA_DIR is missing or is a link."
  [[ -d "$HELPER_DIR" && ! -L "$HELPER_DIR" ]] || die "the helper is not installed; run it with 'install' first."
  [[ "$(stat -c %u "$HELPER_DIR")" == "$(id -u)" ]] || die "$HELPER_DIR must belong to root."
  [[ -x "$HELPER_DIR/update-in-place.sh" ]] || die "$HELPER_DIR/update-in-place.sh is missing."
  if [[ "$(stat -c %d "$HELPER_DIR")" != "$(stat -c %d "$DATA_DIR")" ]]; then
    die "$HELPER_DIR and $DATA_DIR must be on the same file system."
  fi
}

# Reads the backend's request. Only an id and the words manual/auto are taken
# from it; nothing else in the file can influence what happens.
take_request() {
  [[ -e "$REQUEST_FILE" || -L "$REQUEST_FILE" ]] || return 1
  local text=""
  if [[ -f "$REQUEST_FILE" && ! -L "$REQUEST_FILE" ]]; then
    text="$(head -c 512 -- "$REQUEST_FILE" 2>/dev/null || true)"
  fi
  rm -f -- "$REQUEST_FILE" 2>/dev/null || true
  REQUEST_ID="$(printf '%s' "$text" \
    | grep -oE '"requestId": *"[A-Za-z0-9_-]{8,64}"' | head -n 1 \
    | sed -E 's/^"requestId": *"//; s/"$//' || true)"
  if printf '%s' "$text" | grep -qE '"mode": *"auto"'; then
    REQUEST_MODE="auto"
  else
    REQUEST_MODE="manual"
  fi
  [[ -n "$REQUEST_ID" ]] || REQUEST_ID="unlabelled"
  return 0
}

github_get() {
  curl -fsSL --proto '=https' --tlsv1.2 --max-time 30 --retry 2 \
    -H 'Accept: application/vnd.github+json' \
    -H 'User-Agent: yappa-backend-updater' "$1"
}

# Sets TARGET_TAG and TARGET_COMMIT to the newest published release, after
# confirming that the release's tag points at the commit the release names.
# GitHub's release list is not in release order (".9" comes before ".10"), so
# the newest is chosen by version-sorting the tags.
resolve_latest_release() {
  local releases release ref_json object_type object_sha
  releases="$(github_get "$GITHUB_API/repos/$REPOSITORY/releases?per_page=100")" \
    || { ERROR="GitHub could not be reached to look up the newest release."; return 1; }
  TARGET_TAG="$(printf '%s' "$releases" | grep -oE '"tag_name": *"[^"]*"' \
    | sed -E 's/^"tag_name": *"//; s/"$//' | grep -E "$TAG_PATTERN" \
    | awk '{ key = $0; if (key !~ /-dev\./) key = key "-dev.99999999"; print key "\t" $0 }' \
    | sort -V -k1,1 | tail -n 1 | cut -f 2 || true)"
  if [[ ! "$TARGET_TAG" =~ $TAG_PATTERN ]]; then
    ERROR="No published release with a valid tag was found."
    TARGET_TAG=""
    return 1
  fi
  release="$(github_get "$GITHUB_API/repos/$REPOSITORY/releases/tags/$TARGET_TAG")" \
    || { ERROR="The newest release could not be read."; return 1; }
  if printf '%s' "$release" | grep -qE '"draft": *true'; then
    ERROR="The newest release is still a draft."
    return 1
  fi
  TARGET_COMMIT="$(printf '%s' "$release" \
    | grep -oE 'Exact source commit: `[a-f0-9]{40}`' | head -n 1 \
    | grep -oE '[a-f0-9]{40}' || true)"
  if [[ ! "$TARGET_COMMIT" =~ $COMMIT_PATTERN ]]; then
    ERROR="The newest release does not name its exact source commit."
    TARGET_COMMIT=""
    return 1
  fi
  ref_json="$(github_get "$GITHUB_API/repos/$REPOSITORY/git/ref/tags/$TARGET_TAG")" \
    || { ERROR="The newest release's tag could not be checked."; return 1; }
  object_type="$(printf '%s' "$ref_json" | grep -oE '"type": *"[a-z]+"' | head -n 1 \
    | sed -E 's/^"type": *"//; s/"$//' || true)"
  object_sha="$(printf '%s' "$ref_json" | grep -oE '"sha": *"[a-f0-9]{40}"' | head -n 1 \
    | grep -oE '[a-f0-9]{40}' || true)"
  if [[ "$object_type" == "tag" ]]; then
    ref_json="$(github_get "$GITHUB_API/repos/$REPOSITORY/git/tags/$object_sha")" \
      || { ERROR="The newest release's tag could not be checked."; return 1; }
    object_sha="$(printf '%s' "$ref_json" | grep -oE '"sha": *"[a-f0-9]{40}"' \
      | grep -oE '[a-f0-9]{40}' | grep -v "^$object_sha\$" | head -n 1 || true)"
  fi
  if [[ "$object_sha" != "$TARGET_COMMIT" ]]; then
    ERROR="The newest release's tag does not point at the commit the release names."
    return 1
  fi
  return 0
}

install_helper_scripts_from() {
  local from="$1" name
  for name in backend-updater.sh update-in-place.sh; do
    [[ -f "$from/$name" ]] || continue
    install -m 700 -- "$from/$name" "$HELPER_DIR/.$name.new"
    mv -f -- "$HELPER_DIR/.$name.new" "$HELPER_DIR/$name"
  done
}

run_update() {
  local work source_dir status line
  STATE="updating"
  STARTED_AT="$(now)"
  FINISHED_AT=""
  ERROR=""
  TARGET_TAG=""
  TARGET_COMMIT=""
  PHASE="Looking up the newest release"
  write_status

  finish() {
    STATE="$1"
    FINISHED_AT="$(now)"
    write_status
  }

  if ! resolve_latest_release; then
    PHASE=""
    finish failed
    return 0
  fi

  load_installed
  if [[ "$INSTALLED_COMMIT" == "$TARGET_COMMIT" ]]; then
    PHASE="Already running $TARGET_TAG"
    finish up_to_date
    return 0
  fi

  work="$(mktemp -d)"
  PHASE="Downloading $TARGET_TAG"
  write_status
  if ! curl -fsSL --proto '=https' --tlsv1.2 --max-time 600 --retry 2 \
    "$CODELOAD/$REPOSITORY/tar.gz/$TARGET_COMMIT" -o "$work/source.tar.gz"; then
    rm -rf -- "$work"
    ERROR="The release could not be downloaded. Nothing was changed."
    PHASE=""
    finish failed
    return 0
  fi
  mkdir "$work/source"
  if ! tar -xzf "$work/source.tar.gz" -C "$work/source" --no-same-owner; then
    rm -rf -- "$work"
    ERROR="The download could not be unpacked. Nothing was changed."
    PHASE=""
    finish failed
    return 0
  fi
  source_dir=""
  for candidate in "$work"/source/*/server; do
    [[ -d "$candidate" ]] && source_dir="$candidate"
  done

  PHASE="Building and installing $TARGET_TAG"
  write_status
  : > "$LOG_FILE"
  chmod 600 "$LOG_FILE"
  set +e
  YAPPA_DEPLOY_DIR="$DEPLOY_DIR" \
    YAPPA_UPDATE_CALLER="backend-updater" \
    YAPPA_UPDATE_SOURCE_URL="file://$work/source.tar.gz" \
    "$HELPER_DIR/update-in-place.sh" "$TARGET_COMMIT" 2>&1 \
    | while IFS= read -r line; do
        printf '%s\n' "$line" >> "$LOG_FILE"
        if [[ "$line" == "==> "* ]]; then
          PHASE="${line#==> }"
          write_status
        elif [[ "$line" == "Yappa update stopped: "* ]]; then
          printf '%s\n' "${line#Yappa update stopped: }" > "$work/error"
        fi
      done
  status="${PIPESTATUS[0]}"
  set -e

  if [[ "$status" == "0" ]]; then
    printf '%s %s %s\n' "$TARGET_TAG" "$TARGET_COMMIT" "$(now)" > "$INSTALLED_FILE.new"
    chmod 644 "$INSTALLED_FILE.new"
    mv -f -- "$INSTALLED_FILE.new" "$INSTALLED_FILE"
    # The helper scripts come from the same verified commit as the backend.
    [[ -n "$source_dir" ]] && install_helper_scripts_from "$source_dir"
    rm -rf -- "$work"
    PHASE="Running $TARGET_TAG"
    finish succeeded
    return 0
  fi

  ERROR="$(head -c 400 "$work/error" 2>/dev/null || true)"
  [[ -n "$ERROR" ]] || ERROR="The update failed. See $LOG_FILE on the server."
  rm -rf -- "$work"
  PHASE=""
  if [[ "$ERROR" == *"previous backend is running again"* \
    || "$ERROR" == *"previous code was put back"* \
    || "$ERROR" == *"previous backend was started again"* ]]; then
    finish rolled_back
  else
    finish failed
  fi
}

cmd_run() {
  check_layout
  exec 9> "$HELPER_DIR/.lock"
  # Another run is still updating; it keeps the status current itself.
  flock -n 9 || exit 0
  load_previous_status
  write_host_time_zone || true
  if take_request; then
    run_update
  else
    write_status
  fi
  ensure_voice_worker || true
}

# Custom TTS voices need a GPU worker container beside the backend. Its
# setup script, run in --auto mode, sets it up when this machine has an
# NVIDIA GPU in Docker and the model files, rebuilds it when an update
# changed it, and otherwise returns at once; it never fails the run.
ensure_voice_worker() {
  local setup="$DEPLOY_DIR/src/voice-worker/setup.sh"
  [[ -f "$setup" && ! -L "$setup" ]] || return 0
  grep -q -- '--auto' "$setup" 2>/dev/null || return 0
  YAPPA_DEPLOY_DIR="$DEPLOY_DIR" bash "$setup" --auto >> "$HELPER_DIR/voice-worker.log" 2>&1 || true
  # Keep the log small.
  if [[ -f "$HELPER_DIR/voice-worker.log" ]] \
    && (( $(stat -c %s "$HELPER_DIR/voice-worker.log") > 1048576 )); then
    tail -c 262144 "$HELPER_DIR/voice-worker.log" > "$HELPER_DIR/voice-worker.log.new" \
      && mv -f -- "$HELPER_DIR/voice-worker.log.new" "$HELPER_DIR/voice-worker.log"
  fi
}

cmd_status() {
  [[ -f "$HELPER_DIR/status.json" ]] || die "no status yet."
  cat "$HELPER_DIR/status.json"
}

cron_line() {
  printf '* * * * * YAPPA_DEPLOY_DIR=%s %s run >/dev/null 2>&1\n' \
    "$DEPLOY_DIR" "$HELPER_DIR/backend-updater.sh"
}

cmd_install() {
  local ref="${1:-main}" work
  require_root
  [[ "$ref" =~ ^[A-Za-z0-9._/-]+$ ]] || die "the revision name is not valid."
  [[ -d "$DEPLOY_DIR" && -f "$DEPLOY_DIR/docker-compose.yml" && -d "$DATA_DIR" ]] \
    || die "$DEPLOY_DIR is not a Yappa Compose deployment (set YAPPA_DEPLOY_DIR)."
  for tool in curl tar docker flock stat install mktemp grep sed; do
    command -v "$tool" >/dev/null 2>&1 || die "this server has no '$tool' command."
  done
  mkdir -p "$HELPER_DIR"
  chown root:root "$HELPER_DIR"
  chmod 755 "$HELPER_DIR"
  if [[ "$(stat -c %d "$HELPER_DIR")" != "$(stat -c %d "$DATA_DIR")" ]]; then
    die "$HELPER_DIR and $DATA_DIR must be on the same file system."
  fi
  work="$(mktemp -d)"
  for name in backend-updater.sh update-in-place.sh; do
    curl -fsSL --proto '=https' "$RAW_BASE/$REPOSITORY/$ref/server/$name" \
      -o "$work/$name" || { rm -rf -- "$work"; die "could not download $name."; }
  done
  install_helper_scripts_from "$work"
  rm -rf -- "$work"

  if [[ -x /usr/local/sbin/update_cron && -d /boot/config/plugins/dynamix ]]; then
    cron_line > "$UNRAID_CRON"
    /usr/local/sbin/update_cron
    echo "Scheduled with Unraid's cron ($UNRAID_CRON); it survives reboots."
  elif [[ -d /etc/cron.d ]]; then
    { printf 'SHELL=/bin/bash\n'; cron_line | sed 's/^\(\* \* \* \* \*\) /\1 root /'; } > "$CRON_D"
    chmod 644 "$CRON_D"
    echo "Scheduled in $CRON_D."
  else
    echo "No cron folder was found. Add this line to root's crontab:"
    cron_line
  fi
  YAPPA_DEPLOY_DIR="$DEPLOY_DIR" "$HELPER_DIR/backend-updater.sh" run || true
  echo
  echo "The Yappa backend updater is installed in $HELPER_DIR."
  echo "Server owners can now update the backend from Server Admin > Server Updates."
}

cmd_uninstall() {
  require_root
  if [[ -f "$UNRAID_CRON" ]]; then
    rm -f -- "$UNRAID_CRON"
    [[ -x /usr/local/sbin/update_cron ]] && /usr/local/sbin/update_cron
  fi
  rm -f -- "$CRON_D" "$STATUS_FILE"
  echo "The schedule was removed. $HELPER_DIR is kept; delete it by hand if you like."
}

main() {
  local command="${1:-run}"
  shift || true
  case "$command" in
    run) cmd_run ;;
    status) cmd_status ;;
    install) cmd_install "$@" ;;
    uninstall) cmd_uninstall ;;
    *) die "unknown command '$command' (use install, run, status or uninstall)." ;;
  esac
}

main "$@" </dev/null

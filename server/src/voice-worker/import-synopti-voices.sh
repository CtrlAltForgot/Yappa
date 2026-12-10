#!/usr/bin/env bash
# Copies the custom voices of the Synopti bot's Voice Studio into Yappa.
# Run it as root on the machine that runs both, in Yappa's server folder,
# after custom voices have been set up:
#
#   bash src/voice-worker/import-synopti-voices.sh [SYNOPTI_PANEL_DATA]
#
# SYNOPTI_PANEL_DATA is the folder holding Synopti's state.json and voices/
# (default /mnt/user/appdata/synoptibot/data/panel). Synopti's files are
# only read. The voices appear in Yappa as shared voices owned by the
# server owner; running this again adds only voices that are not there yet.
set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
DEPLOY_DIR="${YAPPA_DEPLOY_DIR:-$(cd -- "$SCRIPT_DIR/../.." && pwd)}"
SOURCE="${1:-/mnt/user/appdata/synoptibot/data/panel}"

die() { printf '\nStopped: %s\n' "$*" >&2; exit 1; }

cd "$DEPLOY_DIR"
[[ -d data ]] || die "$DEPLOY_DIR is not a Yappa server folder."
[[ -f "$SOURCE/state.json" && -d "$SOURCE/voices" ]] \
  || die "no Synopti voices found in $SOURCE (expected state.json and voices/). Pass the right folder."

TARGET="$(find data -type d -path '*/tts/custom/import' 2>/dev/null | head -n 1)"
[[ -n "$TARGET" ]] || die "Yappa's import folder does not exist yet. Update the server in Server Admin > Server Updates first."

count=0
for clip in "$SOURCE"/voices/*.wav; do
  [[ -f "$clip" ]] || continue
  name="$(basename -- "$clip")"
  # Synopti keeps half-written files under names that start with a dot.
  [[ "$name" == .* ]] && continue
  cp -- "$clip" "$TARGET/$name"
  count=$((count + 1))
done
((count > 0)) || die "Synopti has no voice recordings in $SOURCE/voices."
# The list goes last: Yappa starts importing when it sees it.
cp -- "$SOURCE/state.json" "$TARGET/synopti.json.part"
chown -R --reference="$(dirname -- "$TARGET")" "$TARGET" 2>/dev/null || true
chmod -R u+rwX "$TARGET"
mv -- "$TARGET/synopti.json.part" "$TARGET/synopti.json"

printf '\nCopied %s voice recordings.\n' "$count"
echo "Open Server Admin > TTS or the Voices tab in Yappa: the voices are added the moment you look."

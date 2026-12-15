#!/usr/bin/env bash
set -euo pipefail
umask 077

SCRIPT_DIR="$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)"
MLS_ROOT="$(CDPATH= cd -- "$SCRIPT_DIR/.." && pwd)"
OPENMLS_TAG="openmls-v0.10.0-rc.2"
# The exact commit the tag pointed to when Yappa pinned it. A moved tag fails.
OPENMLS_COMMIT="eb8d07c83e76deee2b629261c4184f60ef755bf8"
VECTOR_LOCK="$SCRIPT_DIR/$OPENMLS_TAG-rustcrypto.Cargo.lock"

if [[ ! -f "$VECTOR_LOCK" ]]; then
  echo "Pinned OpenMLS vector lockfile is missing." >&2
  exit 1
fi

WORK_ROOT="$(mktemp -d "${TMPDIR:-/tmp}/yappa-openmls-vectors.XXXXXX")"
trap 'rm -rf -- "$WORK_ROOT"' EXIT
SOURCE_ROOT="$WORK_ROOT/openmls"

# core.autocrlf=false: Windows runners default to CRLF checkouts, and the
# workspace edits below match LF line endings. Without it the members stay in
# the workspace and the pinned lockfile no longer matches (Windows build,
# 2026-12-15).
git -c advice.detachedHead=false -c core.autocrlf=false clone --quiet --depth 1 \
  --branch "$OPENMLS_TAG" https://github.com/openmls/openmls.git "$SOURCE_ROOT"
ACTUAL_COMMIT="$(git -C "$SOURCE_ROOT" rev-parse HEAD)"
if [[ "$ACTUAL_COMMIT" != "$OPENMLS_COMMIT" ]]; then
  echo "OpenMLS tag $OPENMLS_TAG resolved to $ACTUAL_COMMIT, expected $OPENMLS_COMMIT." >&2
  exit 1
fi

# Yappa uses only the RustCrypto provider. Drop workspace members whose
# separate dependency graphs (SQLite, fuzzing, interop gRPC, wasm) are not
# needed to read the RFC 9420 test vectors.
perl -0pi -e '
  s/    "sqlite_storage",\n//;
  s/    "fuzz",\n//;
  s/    "interop_client",\n//;
  s/    "openmls-wasm",\n//;
' "$SOURCE_ROOT/Cargo.toml"
cp "$VECTOR_LOCK" "$SOURCE_ROOT/Cargo.lock"

# The vectors must exercise the same crypto crates that Yappa ships.
for crate in hpke-rs hpke-rs-rust-crypto openmls_rust_crypto curve25519-dalek \
  ed25519-dalek x25519-dalek p256 crypto-bigint; do
  vector_version="$(grep -A1 "^name = \"$crate\"\$" "$SOURCE_ROOT/Cargo.lock" | sed -n 's/^version = "\(.*\)"$/\1/p')"
  yappa_version="$(grep -A1 "^name = \"$crate\"\$" "$MLS_ROOT/Cargo.lock" | sed -n 's/^version = "\(.*\)"$/\1/p')"
  if [[ -z "$yappa_version" || "$vector_version" != "$yappa_version" ]]; then
    echo "OpenMLS vectors resolve $crate '$vector_version', Yappa ships '$yappa_version'." >&2
    exit 1
  fi
done

TREE_OUTPUT="$(
  cargo tree \
    --manifest-path "$SOURCE_ROOT/openmls/Cargo.toml" \
    --locked \
    --features test-utils \
    -i openmls_rust_crypto
)"
printf '%s\n' "$TREE_OUTPUT"
if cargo tree \
  --manifest-path "$SOURCE_ROOT/openmls/Cargo.toml" \
  --locked \
  --features test-utils \
  -i openmls_libcrux_crypto >/dev/null 2>&1; then
  echo "OpenMLS vectors unexpectedly enabled the libcrux provider." >&2
  exit 1
fi

cargo test \
  --quiet \
  --manifest-path "$SOURCE_ROOT/openmls/Cargo.toml" \
  --locked \
  --features test-utils \
  --lib \
  read_test_vectors \
  -- \
  --nocapture

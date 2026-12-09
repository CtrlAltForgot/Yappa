#!/usr/bin/env bash
set -euo pipefail

repository_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"

cargo build \
  --locked \
  --manifest-path "$repository_root/client/native/yappa_mls/Cargo.toml"
cargo test \
  --locked \
  --manifest-path "$repository_root/client/native/yappa_mls/Cargo.toml"
"$repository_root/client/native/yappa_mls/scripts/test_openmls_vectors.sh"

# The microphone noise suppressor: its dev profile is optimized, because the
# model is far too slow for its own tests otherwise.
cargo test \
  --locked \
  --manifest-path "$repository_root/client/native/yappa_denoise/Cargo.toml"

cd "$repository_root/client"
flutter pub get --enforce-lockfile
flutter analyze
flutter test

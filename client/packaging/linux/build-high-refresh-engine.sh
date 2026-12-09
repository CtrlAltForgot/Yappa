#!/usr/bin/env bash
set -euo pipefail

script_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
engine_checkout="${1:?usage: build-high-refresh-engine.sh ENGINE_CHECKOUT BUNDLE_DIR}"
bundle_dir="${2:?usage: build-high-refresh-engine.sh ENGINE_CHECKOUT BUNDLE_DIR}"
expected_revision=69c8c61792f04cc809dfef0c910414fb9afc06cd
patch_file="$script_dir/flutter-3.44.7-high-refresh.patch"
engine_output="$engine_checkout/engine/src/out/host_release"
ninja_bin="${YAPPA_NINJA_BIN:-ninja}"
jobs="${YAPPA_ENGINE_JOBS:-12}"

if [[ "$(git -C "$engine_checkout" rev-parse HEAD)" != "$expected_revision" ]]; then
  echo "The engine checkout must be Flutter 3.44.7 engine $expected_revision." >&2
  exit 1
fi

if git -C "$engine_checkout" apply --reverse --check "$patch_file"; then
  echo "Yappa high-refresh engine patch is already applied."
elif git -C "$engine_checkout" apply --check "$patch_file"; then
  git -C "$engine_checkout" apply "$patch_file"
else
  echo "Engine sources differ from the expected clean or patched revision." >&2
  exit 1
fi

if [[ ! -f "$engine_output/build.ninja" ]]; then
  (cd "$engine_checkout" &&
    engine/src/flutter/tools/gn --runtime-mode=release --no-lto --no-goma)
fi

"$ninja_bin" -C "$engine_output" -j "$jobs" --quiet \
  flutter_linux_gtk flutter_linux_unittests
"$engine_output/flutter_linux_unittests" \
  --gtest_filter='FlEngineTest.Vsync*:FlDisplayMonitorTest.*'

test -x "$bundle_dir/Yappa"
test -f "$bundle_dir/lib/libflutter_linux_gtk.so"
install -m 644 "$engine_output/libflutter_linux_gtk.so" \
  "$bundle_dir/lib/libflutter_linux_gtk.so"
sha256sum "$bundle_dir/lib/libflutter_linux_gtk.so"

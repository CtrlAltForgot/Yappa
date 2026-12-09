#!/usr/bin/env bash
# Puts a minimal `unzip` on PATH for later steps when the Windows runner image
# lacks one. subosito/flutter-action only calls `unzip -q -o ARCHIVE -d DIR`,
# which Windows' bundled bsdtar (tar.exe) handles natively and quickly.
set -euo pipefail

if command -v unzip >/dev/null 2>&1; then
  echo "unzip is already available: $(command -v unzip)"
  exit 0
fi

: "${RUNNER_TEMP:?RUNNER_TEMP is required}"
: "${GITHUB_PATH:?GITHUB_PATH is required}"
windows_tar="$(cygpath -u "${SYSTEMROOT:-C:\\Windows}")/System32/tar.exe"
[[ -x "$windows_tar" ]] || { echo "Windows tar.exe not found at $windows_tar" >&2; exit 1; }

shim_dir="$RUNNER_TEMP/yappa-unzip-shim"
mkdir -p "$shim_dir"
cat >"$shim_dir/unzip" <<SHIM
#!/usr/bin/env bash
set -euo pipefail
destination=.
archive=
while [[ \$# -gt 0 ]]; do
  case "\$1" in
    -d) destination="\$2"; shift 2 ;;
    -*) shift ;;
    *) archive="\$1"; shift ;;
  esac
done
[[ -n "\$archive" ]] || { echo "unzip shim: no archive given" >&2; exit 2; }
mkdir -p "\$destination"
exec "$windows_tar" -xf "\$archive" -C "\$destination"
SHIM
chmod +x "$shim_dir/unzip"
echo "$shim_dir" >>"$GITHUB_PATH"
echo "Added an unzip shim backed by $windows_tar."

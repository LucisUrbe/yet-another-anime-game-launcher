#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"

sophon_pkg="vendor/SophonClientv3"
sophon_build_dir="$sophon_pkg/.build"
sophon_dist="$PWD/sidecar/sophon"
stamp_file="$sophon_dist/.build-stamp"
max_cache_mb="${SOPHON_MAX_CACHE_MB:-1024}"

swift_version="$(swift --version 2>&1 | sed -n '1p')"
sdk_version="$(xcrun --show-sdk-version 2>/dev/null || echo unknown)"
pkg_rev="$(git -C "$sophon_pkg" rev-parse HEAD 2>/dev/null || echo unknown)"
pkg_dirty="$(git -C "$sophon_pkg" status --porcelain --untracked-files=no 2>/dev/null || true)"
if [ -n "$pkg_dirty" ]; then
  pkg_diff_hash="$(git -C "$sophon_pkg" diff HEAD | shasum -a 256 | awk '{print $1}')"
else
  pkg_diff_hash="clean"
fi
script_hash="$(shasum -a 256 "$PWD/$(basename "$0")" | awk '{print $1}')"

fingerprint="$(
  printf '%s\n' \
    "arch=arm64" \
    "config=release" \
    "swift=$swift_version" \
    "sdk=$sdk_version" \
    "rev=$pkg_rev" \
    "diff=$pkg_diff_hash" \
    "script=$script_hash" \
  | shasum -a 256 | awk '{print $1}'
)"

if [ "${SOPHON_FORCE_REBUILD:-0}" != "1" ] \
  && [ -x "$sophon_dist/SophonCLI" ] \
  && [ -f "$stamp_file" ] \
  && [ "$(cat "$stamp_file")" = "$fingerprint" ]; then
  echo "SophonCLI is up to date (fingerprint: ${fingerprint:0:12}), skipping build."
  exit 0
fi

# Clean stale build artifacts before building if cache exceeds limit.
if [ -d "$sophon_build_dir" ]; then
  cache_mb="$(du -sm "$sophon_build_dir" | awk '{print $1}')"
  if [ "$cache_mb" -gt "$max_cache_mb" ]; then
    echo "Sophon build cache is ${cache_mb}MB (> ${max_cache_mb}MB); cleaning..."
    swift package --package-path "$sophon_pkg" clean
    if [ -d "$sophon_build_dir" ]; then
      cache_mb="$(du -sm "$sophon_build_dir" | awk '{print $1}')"
    else
      cache_mb=0
    fi
    if [ "$cache_mb" -gt "$max_cache_mb" ]; then
      echo "Sophon build cache still ${cache_mb}MB (> ${max_cache_mb}MB); resetting package cache..."
      swift package --package-path "$sophon_pkg" reset
    fi
  fi
fi

sophon_build=(--package-path "$sophon_pkg" -c release --product SophonCLI --arch arm64)
swift build "${sophon_build[@]}"
sophon_bin="$(swift build "${sophon_build[@]}" --show-bin-path)"

rm -rf "$sophon_dist"
mkdir -p "$sophon_dist"
cp "$sophon_bin/SophonCLI" "$sophon_dist/SophonCLI"
xcrun swift-stdlib-tool --copy --scan-executable "$sophon_dist/SophonCLI" \
  --destination "$sophon_dist" --platform macosx --sign -
rm -f "$sophon_dist"/*.dylib.original
install_name_tool -add_rpath '@executable_path' "$sophon_dist/SophonCLI"
codesign --force --sign - "$sophon_dist/SophonCLI"
printf '%s\n' "$fingerprint" > "$stamp_file"

# Drop intermediates, module caches, and dSYMs while keeping checkouts/repositories.
if [ "${SOPHON_KEEP_BUILD_CACHE:-0}" != "1" ]; then
  swift package --package-path "$sophon_pkg" clean
fi

#!/usr/bin/env bash
# Build a netty target as a Nintendo 3DS .3dsx.
#
#   scripts/build_3ds.sh [path/to/target.nim]
#
# Defaults to the 3DS client converse exerciser. Compiles via devkitARM +
# libctru and packages with 3dsxtool. If the toolchain is absent the script
# is a graceful no-op (exit 0) so it is safe to run in CI on a bare host.
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$REPO_ROOT"

export DEVKITPRO="${DEVKITPRO:-/opt/devkitpro}"
export DEVKITARM="${DEVKITARM:-$DEVKITPRO/devkitARM}"
export PATH="$DEVKITPRO/tools/bin:$DEVKITARM/bin:$PATH"

GCC="$DEVKITARM/bin/arm-none-eabi-gcc"
AR="$DEVKITARM/bin/arm-none-eabi-ar"

SRC="${1:-examples/client_3ds.nim}"
NAME="$(basename "${SRC%.nim}")"
OUT_ELF="$REPO_ROOT/$NAME"
OUT_3DSX="$REPO_ROOT/$NAME.3dsx"

if [[ ! -x "$GCC" ]] || ! command -v 3dsxtool >/dev/null 2>&1; then
  echo "[build_3ds] devkitARM / 3dsxtool not found — skipping (PASS for scope)"
  exit 0
fi

LOCK_DIR="$REPO_ROOT/.console-build.lock"
while ! mkdir "$LOCK_DIR" 2>/dev/null; do
  sleep 1
done

# Nim's --os:linux injects -ldl and -lrt; the 3DS has neither. Empty archives
# satisfy the linker (netty never calls dlopen; clock_* come from libctru).
"$AR" rcs "$REPO_ROOT/libdl.a"
"$AR" rcs "$REPO_ROOT/librt.a"
cleanup() {
  rm -f "$REPO_ROOT/libdl.a" "$REPO_ROOT/librt.a"
  rmdir "$LOCK_DIR" 2>/dev/null || true
}
trap cleanup EXIT

# cpu/os/mm/passC/passL come from nim.cfg's @if ds3 block.
# --opt:none is deliberate: -d:release implies --opt:speed, but -Os/-O2 have
# been observed to miscompile on this toolchain; --opt:none after wins.
nim c -d:ds3 -d:release --opt:none --out:"$OUT_ELF" "$SRC"

# Optional SMDH (icon/title) — purely cosmetic, gated on tool + icon presence so
# the no-SMDH build keeps working everywhere. Generated fresh from the committed
# source icon (assets/netty_icon.png); never required for a build to succeed.
SMDH_ARG=()
ICON="$REPO_ROOT/assets/netty_icon.png"
if command -v smdhtool >/dev/null 2>&1 && [[ -f "$ICON" ]]; then
  SMDH="$REPO_ROOT/netty.smdh"
  if smdhtool --create "netty" "netty 3DS reliable-UDP" "netty" "$ICON" "$SMDH" >/dev/null 2>&1; then
    SMDH_ARG=(--smdh="$SMDH")
  fi
fi

# Package to .3dsx (no --romfs: netty has no assets).
3dsxtool "$OUT_ELF" "$OUT_3DSX" "${SMDH_ARG[@]}"
rm -f "$REPO_ROOT/netty.smdh"

echo "[build_3ds] built $OUT_3DSX${SMDH_ARG:+ (with SMDH icon)}"

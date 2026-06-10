#!/usr/bin/env bash
# Build a netty target as a Sony PS Vita .vpk.
#
#   scripts/build_vita.sh [path/to/target.nim]
#
# Defaults to the Vita client converse exerciser. Compiles via VitaSDK
# (arm-vita-eabi-gcc + sceNet) and packages with vita-elf-create / vita-make-fself
# / vita-mksfoex into a .vpk. If the toolchain is absent the script is a graceful
# no-op (exit 0) so it is safe to run in CI on a bare host.
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$REPO_ROOT"

export VITASDK="${VITASDK:-/usr/local/vitasdk}"
export PATH="$VITASDK/bin:$PATH"

GCC="$VITASDK/bin/arm-vita-eabi-gcc"
AR="$VITASDK/bin/arm-vita-eabi-ar"

SRC="${1:-examples/client_vita.nim}"
NAME="$(basename "${SRC%.nim}")"
SRC_DIR="$(cd "$(dirname "$SRC")" && pwd)"
OUT_ELF="$SRC_DIR/$NAME"            # nim writes the ELF next to the source
TITLE_ID="${TITLE_ID:-NETY00001}"
APP_NAME="${APP_NAME:-netty Vita client}"

if [[ ! -x "$GCC" ]] || ! command -v vita-make-fself >/dev/null 2>&1; then
  echo "[build_vita] VitaSDK / vita-* tools not found — skipping (PASS for scope)"
  echo "[build_vita]   install vitasdk and: export VITASDK=/usr/local/vitasdk"
  exit 0
fi

LOCK_DIR="$REPO_ROOT/.console-build.lock"
while ! mkdir "$LOCK_DIR" 2>/dev/null; do
  sleep 1
done

# Nim's --os:linux injects -lrt; VitaSDK has no librt.a (it DOES ship a real
# libdl.a, so -ldl needs no stub — opposite of the 3DS build). An empty archive
# satisfies the injected -lrt; clock_* come from the real newlib/Sce impls, so the
# stub must stay empty and not shadow them. The stub lives at repo root because
# the cross linker resolves Nim's injected -lrt via nim.cfg's later -L.
"$AR" rcs "$REPO_ROOT/librt.a"
cleanup() {
  rm -f "$REPO_ROOT/librt.a" "$OUT_ELF" "$SRC_DIR/$NAME.velf" \
        "$REPO_ROOT/eboot.bin" "$REPO_ROOT/param.sfo"
  rm -rf "$REPO_ROOT/vpk_stage"
  rmdir "$LOCK_DIR" 2>/dev/null || true
}
trap cleanup EXIT

# cpu/os/mm/passC/passL come from nim.cfg's @if vita block. Use -d:release (NOT
# the 3DS build's --opt:none, which is a devkitARM miscompile workaround that does
# not apply to VitaSDK).
nim c -d:vita -d:release --out:"$OUT_ELF" "$SRC"

# vita-elf-create is the meaningful gate: it consumes the -Wl,-q relocations and
# errors here if they are missing, rather than letting the module data-abort on
# hardware. A successful .velf is the strongest non-hardware signal.
vita-elf-create "$OUT_ELF" "$SRC_DIR/$NAME.velf"
vita-make-fself "$SRC_DIR/$NAME.velf" "$REPO_ROOT/eboot.bin"
vita-mksfoex -s TITLE_ID="$TITLE_ID" "$APP_NAME" "$REPO_ROOT/param.sfo"

# Stage and zip the .vpk (param.sfo MUST be under sce_sys/, not the vpk root).
STAGE="$REPO_ROOT/vpk_stage"
rm -rf "$STAGE"
mkdir -p "$STAGE/sce_sys"
cp "$REPO_ROOT/eboot.bin" "$STAGE/"
cp "$REPO_ROOT/param.sfo" "$STAGE/sce_sys/"
OUT_VPK="$SRC_DIR/$NAME.vpk"
rm -f "$OUT_VPK"
( cd "$STAGE" && zip -qr "$OUT_VPK" . )

echo "[build_vita] built $OUT_VPK (TITLE_ID=$TITLE_ID)"

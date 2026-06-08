# §05 — Build script: `scripts/build_3ds.sh`

Model it on configy's minimal 64-line script: env setup → graceful no-op if the
toolchain is absent → stubs → `nim c -d:ds3` → `3dsxtool` packaging. Because we
chose configy's single committed `nim.cfg` with `@if ds3:` (§04), the script does
**not** copy/clean a separate cfg — one less moving part than boxy/raylib.

## Responsibilities

1. Resolve `DEVKITPRO`/`DEVKITARM` (default `/opt/devkitpro`), prepend tool dirs
   to `PATH`.
2. **Graceful no-op gate** — if `arm-none-eabi-gcc` or `3dsxtool` is missing,
   print a skip notice and `exit 0` (so CI on a bare host passes). On *this*
   machine both exist, so it runs for real.
3. Create the libc stub archives (`libdl.a` **and** `librt.a` — both required;
   `-ldl` and `-lrt` are injected via `--os:linux` + `os`/`times`) in the build
   CWD via `arm-none-eabi-ar rcs`.
4. Compile the target (default the 3DS client example, §06) to an ELF with
   `-d:ds3 -d:release`. `--cpu`/`--os`/mem flags come from `nim.cfg`'s `@if ds3:`
   block — do **not** repeat them here.
5. Package ELF → `.3dsx` with `3dsxtool`. Add `--smdh=` only if we make an icon;
   no RomFS needed (netty has no assets).
6. Clean up the stub archives on `EXIT` (trap) so they don't pollute the tree.

## Sketch

```bash
#!/usr/bin/env bash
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

# libc stubs Nim's --os:linux expects but the 3DS lacks.
"$AR" rcs "$REPO_ROOT/libdl.a"
"$AR" rcs "$REPO_ROOT/librt.a"   # required: -lrt injected via os/times
cleanup() { rm -f "$REPO_ROOT/libdl.a" "$REPO_ROOT/librt.a"; }
trap cleanup EXIT

# Compile (cpu/os/mm come from nim.cfg @if ds3:).
# --opt:none is deliberate: -d:release implies --opt:speed, but -Os/-O2 miscompile
# on this toolchain (raylib port hit this); --opt:none after -d:release wins.
nim c -d:ds3 -d:release --opt:none --out:"$OUT_ELF" "$SRC"

# Package to .3dsx (no romfs; netty has no assets).
3dsxtool "$OUT_ELF" "$OUT_3DSX"

echo "[build_3ds] built $OUT_3DSX"
```

## Notes / decisions

- **`--opt:none` is the default, not a fallback.** raylib-nim-multiplatform's
  build script already ships `--opt:none` because `-Os`/`-O2` miscompiled on this
  toolchain — so the script sets it up front (it overrides both `-d:release`'s
  implied `--opt:speed` and the `nim.cfg` `--opt:size`). Only experiment with
  higher opt levels *after* the hardware round-trip passes at `--opt:none`.
- **librt.a stub is required** (alongside libdl.a) — `-lrt` is injected via
  `os`/`times`. Both are created above and trap-cleaned.
- **Server is host-native, not built here.** The validation server runs on *this*
  machine with the normal desktop toolchain (`nim c examples/server_lan.nim`);
  this script only builds the 3DS client. Keep that separation clear in §06.
- **3dslink convenience:** `3dslink $NAME.3dsx` (over the network, with the
  homebrew "Receive 3dsx" loader, or via `nim c -r`-style) can push the build to a
  3DS without an SD card shuffle. Mention as an optional dev-loop aid in the
  verify README (§06), not a hard dependency.
- Keep the script idempotent and quiet on the happy path; loud only on skip/fail.

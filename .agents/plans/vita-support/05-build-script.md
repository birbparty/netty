# §05 — Build script (`scripts/build_vita.sh`)

A single script that builds the Vita client `.vpk`, modelled on the **graceful
no-op** style of netty's `scripts/build_3ds.sh` (skip cleanly when the toolchain is
absent, so the repo stays CI-friendly) combined with the **packaging chain** from
raylib-nim-multiplatform's `scripts/build_vita.sh` (the proven `vita-elf-create` →
`vita-make-fself` → `vita-mksfoex` → `.vpk` sequence).

## Behaviour

1. **Locate VitaSDK gracefully.** If `vita-make-fself` (or `arm-vita-eabi-gcc`) is
   not on `PATH` and `$VITASDK/bin` doesn't have it, print the install hint and
   `exit 0` — a missing toolchain is not a build failure (matches the 3DS script's
   skip-clean behaviour, so `nimble`/CI on a machine without VitaSDK stays green).
2. **No cfg copy.** Unlike raylib-nim-multiplatform (which `cp nim_vita.cfg nim.cfg`
   because it juggles 3 console cfgs in one file slot), netty keeps a **single**
   `nim.cfg` with an `@if vita:` block (§04), so just pass `-d:vita`. This matches
   how `build_3ds.sh` relies on the `@if ds3:` block rather than copying a cfg.
3. **librt stub, conditionally.** Only if §01/§04 determined `-lrt` is injected:
   `"$VITASDK/bin/arm-vita-eabi-ar" rcs librt.a` (empty archive). Trap-clean it on
   exit. **No libdl stub** — the SDK ships a real one.
4. **Compile** `nim c -d:vita -d:release` (the example target). **Not `--opt:none`**
   — that was the 3DS devkitARM workaround (§04).
5. **Package**: `vita-elf-create` (the strongest non-hardware `-Wl,-q` signal — if
   relocations are missing it errors here) → `vita-make-fself` → `vita-mksfoex`
   (with a `TITLE_ID`, e.g. `NETY00001`) → stage `eboot.bin` + `sce_sys/param.sfo`
   → zip to `examples/client_vita.vpk`.

## Sketch

```bash
#!/usr/bin/env bash
# Sony PS Vita build: nim c -> .velf -> fself -> sfo -> .vpk
# Graceful no-op when VitaSDK is absent. See .agents/plans/vita-support/05.
set -euo pipefail
cd "$(dirname "$0")/.."

export VITASDK="${VITASDK:-/usr/local/vitasdk}"
export PATH="$VITASDK/bin:$PATH"

if ! command -v vita-make-fself &>/dev/null; then
  echo "VitaSDK not found; skipping Vita build (set VITASDK / install vitasdk)." >&2
  echo "  export VITASDK=/usr/local/vitasdk; export PATH=\$VITASDK/bin:\$PATH" >&2
  exit 0      # not a failure — keeps CI green on machines without the toolchain
fi

TARGET="${1:-examples/client_vita.nim}"
NAME="$(basename "${TARGET%.nim}")"

cleanup() { rm -f librt.a "$NAME.velf" eboot.bin param.sfo; rm -rf vpk_stage; }
trap cleanup EXIT

# Empty librt.a ONLY if the build injects -lrt (see §04). Harmless if unused.
"$VITASDK/bin/arm-vita-eabi-ar" rcs librt.a

echo "Compiling $TARGET for PS Vita..."
nim c -d:vita -d:release "$TARGET"

echo "Packaging .vpk..."
vita-elf-create "${TARGET%.nim}" "$NAME.velf"
vita-make-fself "$NAME.velf" eboot.bin
vita-mksfoex -s TITLE_ID=NETY00001 "netty Vita client" param.sfo

mkdir -p vpk_stage/sce_sys
cp eboot.bin vpk_stage/
cp param.sfo vpk_stage/sce_sys/
( cd vpk_stage && zip -r "../${NAME}.vpk" . )

echo "Done. Output: ${NAME}.vpk"
```

## Notes

- Run the package steps as **separate, individually-checked** commands (the `set
  -euo pipefail` at the top enforces this) so a mid-chain failure can't be masked —
  the same shell hygiene the 3DS plan used.
- The `vita-elf-create` step is the meaningful gate: it is where a missing `-Wl,-q`
  (§04) surfaces as an error rather than as a silent on-hardware data-abort. A
  successful `.velf` is the strongest signal short of running on a device.
- TITLE_ID `NETY00001` is a placeholder; pick a unique one and keep it stable so
  the FTP hot-swap workflow (§07) can overwrite `eboot.bin` in an installed app dir.
- For the fast hot-swap loop (no `.vpk` repackage), the script can take an
  `eboot`-only mode later; the vita-debugging journal documents that pattern. Not
  required for the first cut.

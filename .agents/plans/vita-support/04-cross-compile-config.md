# §04 — Cross-compile config (`nim.cfg` `@if vita:` block)

netty already has a root `nim.cfg` with `--path:"src"` (for LSP) and an `@if ds3:`
block. Add a parallel `@if vita:` block beside it. Inert unless `-d:vita` is passed,
so desktop and 3DS builds are unaffected — the same containment the `@if ds3:` block
provides today.

## The block to add

Model it on raylib-nim-multiplatform's `nim_vita.cfg` (the proven toolchain config),
trimmed to what netty's **core + example** actually need — netty has no graphics, so
drop vitaGL/SDL/raylib and most `Sce*` graphics stubs. Finalize the `--passL` stub
set from the §01 spike output.

```ini
# --- Sony PS Vita (VitaSDK + sceNet), built via scripts/build_vita.sh ----------
# Inert unless -d:vita is passed, so desktop and 3DS builds are unaffected.
@if vita:
  --cc:gcc
  --cpu:arm
  --os:linux
  --threads:off
  --mm:arc
  --define:useMalloc
  --define:nimAllocPagesViaMalloc
  --define:noSignalHandler
  --opt:size

  arm.linux.gcc.path      = "/usr/local/vitasdk/bin"
  arm.linux.gcc.exe       = "arm-vita-eabi-gcc"
  arm.linux.gcc.linkerexe = "arm-vita-eabi-gcc"

  --passC:"-I/usr/local/vitasdk/arm-vita-eabi/include"
  # (Any spike-discovered compile fixups — the Vita analogue of 3DS's -DAF_UNIX=1 —
  #  go here, from verify/vita/SPIKE-RESULTS.md.)

  # -Wl,-q (--emit-relocs) is MANDATORY on Vita: vita-elf-create consumes the
  # retained relocations to emit SCE relocations into the .velf. Without it,
  # movw/movt absolute addresses (e.g. __init_array_start) keep their link-time
  # values and DATA-ABORT when the module loads at a non-link base — which is what
  # real hardware does (Vita3K loads at the link base, hiding the bug). This is
  # THE 3DS-equivalent of nothing — there is no 3DS analogue; it is Vita-specific
  # and non-negotiable. (raylib-nim-multiplatform / vita-debugging journal finding.)
  --passL:"-Wl,-q"

  --passL:"-L/usr/local/vitasdk/arm-vita-eabi/lib"
  # libc/libm BEFORE the Sce* stubs (GNU ld is single-pass); a group makes the
  # order robust. Trim/extend this set from the spike's authoritative --passL list.
  --passL:"-Wl,--start-group -lc -lm -lSceNet_stub -lSceNetCtl_stub -lSceSysmodule_stub -lSceLibKernel_stub -lSceKernelThreadMgr_stub -Wl,--end-group"
  --passL:"-L."   # for the empty librt.a stub IF the spike shows -lrt is injected
@end
```

## Opt level: `-d:release`, **not** 3DS's `--opt:none`

The 3DS `nim.cfg` carries a note that `scripts/build_3ds.sh` overrides `--opt:size`
with `--opt:none` because `-Os`/`-O2` **miscompiled** on that devkitARM toolchain.
That is a devkitARM-specific workaround and **does not apply to VitaSDK** — the
working Vita builds in raylib-nim-multiplatform use `nim c -d:vita -d:release`. Do
**not** copy the `--opt:none` override. Keep `--opt:size` in the cfg (matches the
console size-optimised convention) and let `build_vita.sh` add `-d:release`.

## libdl vs librt — the opposite of 3DS (verified on disk)

- **libdl:** Nim emits `-ldl` for `--os:linux`. devkitARM has no libdl, so the 3DS
  build ships an empty `libdl.a` stub. **VitaSDK ships a real `libdl.a`**
  (`arm-vita-eabi/lib/libdl.a`, confirmed present), so `-ldl` resolves against the
  `-L.../lib` path — **no libdl stub needed.**
- **librt:** **VitaSDK has no `librt.a`** (confirmed absent). If the import chain
  pulls `-lrt` (`std/os` → `times`), build an empty `librt.a` stub exactly like the
  3DS one. The §01 spike must confirm whether `-lrt` actually fires; if netty's
  Vita path avoids the triggering `times` codegen, no stub is needed. The `-L.`
  line above is the hook for it.

> **librt shadowing hazard (carry from 3DS §02).** If a `librt.a` stub is added, it
> must contain **no** symbols beyond satisfying the linker's `-lrt` — an empty
> archive (`ar rcs librt.a`). It must not define a `clock_gettime` that shadows the
> real newlib/Sce implementation, or `epochTime()`/`getMonoTime()` would stop
> advancing and netty's ACK/resend timers would break silently. This is a
> runtime-gated check (§07).

## LSP / editor note

The existing `--path:"src"` at the top of `nim.cfg` already serves the LSP for the
whole repo (per the user's Nim convention: a root config gives the language server
the same `src/` search path nimble's `srcDir` gives the build). The `@if vita:`
block adds nothing for the LSP — desktop `nim check` continues to drive editor
type-checking; the Vita branch is exercised only under `-d:vita`.

## Acceptance for this step

- `nim check src/netty.nim` still exits 0 (desktop unaffected).
- `nimble test` still green (desktop unaffected).
- 3DS build path unaffected (the `@if ds3:` block is untouched).
- `nim c -d:vita -d:release examples/client_vita.nim` reaches the linker (full
  link success is gated by §06's example existing).

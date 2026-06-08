# §04 — Cross-compile config + libc stubs

This is the well-trodden part — copy configy's pattern. The only netty-specific
adjustment is whatever extra `-l` libraries the §01 spike proved necessary for
sockets (configy needed none because it never linked the socket layer).

## `nim.cfg` at the repo root (new file)

netty currently has **no** `nim.cfg`. Add one. It serves two purposes:
1. The `@if ds3:` block for cross-compilation (configy's unified style).
2. `--path:"src"` so the editor LSP resolves `import netty/timeseries` etc.
   (per the Nim project convention — nimble's `srcDir = "src"` isn't seen by the LSP).

```nim
--path:"src"

@if ds3:
  --cc:gcc
  --cpu:arm
  --os:linux
  --threads:off
  --mm:arc
  --define:useMalloc
  --define:nimAllocPagesViaMalloc
  --define:noSignalHandler
  --opt:size

  arm.linux.gcc.path      = "/opt/devkitpro/devkitARM/bin"
  arm.linux.gcc.exe       = "arm-none-eabi-gcc"
  arm.linux.gcc.linkerexe = "arm-none-eabi-gcc"

  --passC:"-specs=3dsx.specs"
  --passC:"-march=armv6k -mtune=mpcore -mfloat-abi=hard -mtp=soft"
  --passC:"-D__3DS__ -DARM11"
  --passC:"-I/opt/devkitpro/libctru/include"

  --passL:"-specs=3dsx.specs -march=armv6k -mtune=mpcore -mfloat-abi=hard"
  --passL:"-L/opt/devkitpro/libctru/lib -lctru"
  --passL:"-lm"
  --passL:"-L."   # for libdl.a / librt.a stubs (see below)
@end
```

> **Library list is provisional.** The §01 spike produces the authoritative
> `--passL` ordering. libctru is a single archive that bundles the SOC service, so
> `-lctru` should cover sockets — but if the spike surfaces extra undefined
> symbols (e.g. a separate socket lib, or `-lc`/`-lsysbase` ordering), update this
> block to match what actually linked. Do not finalise this file before §01.

### Why each setting (all confirmed against the reference repos)

- `--cpu:arm --os:linux` + `-d:ds3` — devkitARM is a Linux ARM-ELF newlib
  toolchain; there is no Nim `--os` for 3DS. `-d:ds3` is the source-level switch.
- `--mm:arc` — ARC avoids `mmap`; refc's allocator doesn't fit the 3DS.
- `-d:useMalloc -d:nimAllocPagesViaMalloc` — back Nim allocation with newlib malloc.
- `-d:noSignalHandler` — no Unix signals on 3DS.
- `--threads:off` — no pthreads; netty is single-threaded anyway (no threads/async
  in `src/netty.nim`), so this costs nothing.
- `--opt:size` here is the desktop-inert default, but **for the real 3DS build,
  default to `--opt:none`**: raylib-nim-multiplatform ships `--opt:none` in its
  build script precisely because `-Os` miscompiled netty-adjacent code on this
  toolchain. The build script (§05) passes `--opt:none` explicitly, which
  overrides this line — see the `-d:release` interaction note in §05. Treat
  `-Os`/`-O2` as opt-in only after the round-trip works at `--opt:none`.
- `-specs=3dsx.specs` — supplies the ARM11 MPCore crt0/entry point + `_3DS` linker
  glue. Required at both compile and link.

## libc stubs

Nim's `--os:linux` injects **both** `-ldl` and `-lrt`; the 3DS has neither lib.
netty imports `os` and `times` (`src/netty.nim:1-2`), and `std/os`→`times` pulls
in `-lrt`, so **both stubs are required** (not conditional). Create empty archives
so the linker is satisfied:

```bash
arm-none-eabi-ar rcs libdl.a
arm-none-eabi-ar rcs librt.a   # REQUIRED: -lrt is injected via os/times
```

`--passL:"-L."` lets the linker find them in the build CWD. **Caveat:** a stub
satisfies the *linker*, not the *runtime*. The empty `librt.a` only needs to
satisfy the injected `-lrt` flag — the real `clock_gettime`/`gettimeofday` come
from **libctru's `syscalls.c`** (verified), so ensure link order lets those real
symbols win over the empty stub (they do, since the stub defines nothing).
`dlopen` is never called by netty, so the empty `libdl.a` is purely flag-satisfying.

## Socket creation is fixed in source, not here

The `SOCK_CLOEXEC` compile error and the `IPPROTO_UDP`→`0` runtime rejection are
**not** solved by cfg flags — they are handled by the direct-`socket()` FFI in §02.
(`--passC:"-DSOCK_CLOEXEC=0"` would silence the compile error but not the protocol
rejection, so it is not the chosen fix.)

## nim.cfg vs. nim_3ds.cfg — which style

configy uses a **single committed `nim.cfg`** with `@if ds3:` guards; boxy and
raylib use a separate `nim_3ds.cfg` copied to `nim.cfg` by the build script.
**Use configy's single-file style** — netty needs a committed `nim.cfg` anyway for
the LSP `--path:"src"`, and a guarded block keeps desktop builds identical (the
`@if ds3:` block is inert unless `-d:ds3` is passed). This avoids the
copy/cleanup dance in the build script.

## Verify desktop build is unaffected

After adding `nim.cfg`, confirm the normal build/test still pass with no `-d:ds3`:

```bash
nimble test          # tests/tests.nim must stay green
nim check --hints:off src/netty.nim   # LSP-equivalent, exit 0
```

The `@if ds3:` block must not alter desktop behaviour — `--path:"src"` is the only
unconditional line and it only adds a search path.

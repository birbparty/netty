# §06 — Verify gate + example

Two artifacts prove the port: the **server** (reused unchanged from the 3DS work)
and a new **Vita client** that converses with it. Plus a `verify/vita/` gate that
mirrors `verify/ds3/`.

## The server: reuse `examples/server_lan.nim` (no change)

The 3DS work already added `examples/server_lan.nim` — a netty server bound to
`0.0.0.0:1999` that echoes `"you said:" & data` and logs `GOT: <msg> from <ip>`.
A Vita on WiFi reaches it identically to a 3DS. **Do not fork it.** The server is
platform-agnostic desktop netty; the only requirement is binding the LAN IP /
`0.0.0.0` (never `127.0.0.1`, unreachable from the handheld).

## The client: `examples/client_vita.nim` (new)

The direct analogue of `examples/client_3ds.nim`, retargeted to Vita's on-screen
and exit primitives. Structure:

- `when not defined(vita): {.error: "examples/client_vita.nim is Vita-only; build with -d:vita.".}`
- A `PRIMARY ACCEPTANCE` doc-comment header (mirror the 3DS example): *"On Vita3K
  and a physical PS Vita: the app connects to `ServerIp:1999`, sends `hi`, and the
  screen shows `REPLY: you said:hi`; the server logs `GOT: hi from <vita-ip>`.
  Press START to exit."*
- `import netty` (which, under `-d:vita`, pulls in `netty/vitanet` and takes the
  `when defined(vita)` socket branches). `newReactor()` (ephemeral client port 0 —
  no bind, §03), `connect(ServerIp, 1999)`, `send "hi"`, then a frame loop calling
  `reactor.tick()` and printing any reply.
- **On-screen output via `psvDebugScreen`**, vendored from the SDK samples exactly
  as inputty's Vita plan specifies (the pinned recipe avoids the double-include
  duplicate-symbol trap):
  - Copy `debugScreen.h`, `debugScreen.c`, `debugScreenFont.c`,
    `debugScreen_custom.h` from
    `$VITASDK/share/gcc-arm-vita-eabi/samples/common/` into `examples/`.
  - Add a one-line shim `examples/vita_debugscreen.c` whose entire body is
    `#include "debugScreen.h"`, pulled in via `{.compile: "vita_debugscreen.c".}` —
    forcing the implementation into exactly **one** translation unit.
  - Declare `psvDebugScreenInit`/`psvDebugScreenPrintf` as **bare `{.importc.}`
    with NO `header:`** (so Nim emits no include and doesn't duplicate the impl);
    mark the variadic one `{.importc, varargs.}`.
- **Frame pacing + exit** (Vita has no `aptMainLoop` analogue):
  - `sceDisplayWaitVblankStart()` (`psp2/display.h`) each frame.
  - Read START to quit via `sceCtrlPeekBufferPositive` + `SCE_CTRL_START` (the
    inputty plan grounds these), then `sceKernelExitProcess(0)`
    (`psp2/kernel/processmgr.h`).
  - These display/ctrl/exit FFIs are **example-local** — they live in
    `client_vita.nim`, NOT in netty core, exactly as `client_3ds.nim` keeps
    `gfxInitDefault`/`consoleInit` local and netty core stays headless. A
    server-only Vita user must not be forced to init the screen.
- **Optional off-device evidence:** also append the reply (or a timeout marker) to
  `ux0:data/netty_vita_smoke.txt` via raw `sceIo*`, so an unattended run leaves a
  pullable artifact (mirrors the vita-debugging journal's `clicky_dbg.txt`). This
  is corroboration, not the primary acceptance.
- Must `nim check -d:vita` clean **without** requiring the link step (all SDK access
  via `importc`/`header`/`{.compile.}`, resolved at C-compile, not check time) —
  exactly how `client_3ds.nim` checks without devkitARM.

The example's extra link stubs (`-lSceDisplay_stub -lSceCtrl_stub
-lSceProcessmgr_stub -lSceIofilemgr_stub`) belong in a per-example
`examples/client_vita.nim.cfg` (auto-read by Nim) — keeping the **core** `@if vita:`
block in `nim.cfg` (§04) free of example-only graphics/input stubs. This matches
inputty's per-example `.cfg` precedent.

## The verify gate: `verify/vita/` (new, mirrors `verify/ds3/`)

- `verify/vita/spike.nim` — the §01 spike source (Path A + Path B probes).
- `verify/vita/SPIKE-RESULTS.md` — the spike's authoritative output (A/B verdict,
  compile fixups, `--passL` list, stub set).
- `verify/vita/README.md` — how to install VitaSDK, run the server, build/run the
  client on Vita3K and hardware, firewall/LAN notes, and the PASS criteria.

**Gate definition:** `scripts/build_vita.sh examples/client_vita.nim` exits 0 and
produces `client_vita.vpk` (and `vita-elf-create` succeeded → relocations present).
This is the CI-able bar — it proves compile + link + packaging, **not** the
converse (which is §07, on Vita3K/hardware).

## `.gitignore`

Add a Vita artifacts block beside the existing 3DS one:
`examples/*.velf`, `examples/eboot.bin`, `examples/param.sfo`, `examples/*.vpk`,
and a reserved `librt.a` line. (No `libdl.a` line — Vita uses the SDK's real one.)

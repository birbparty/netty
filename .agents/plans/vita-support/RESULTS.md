# Vita support — RESULTS

Tracks what has actually executed. Updated as bars are run.

## Bar 1 — compile + link gate: **PASS** (2026-06-08)

netty cross-compiles for the PS Vita via VitaSDK (`arm-vita-eabi-gcc 15.2.0`) using
**Path B** (direct `sceNet` FFI), and packages into a loadable `.vpk`.

- `nim c -d:vita -d:release verify/vita/spike_scenet.nim` → links, `vita-elf-create`
  succeeds (396 KB `.velf`).
- `scripts/build_vita.sh examples/client_vita.nim` → builds `client_vita.vpk`
  (`eboot.bin` + `sce_sys/param.sfo`, TITLE_ID `NETY00001`); `vita-elf-create`
  consumed the mandatory `-Wl,-q` relocations without complaint.
- **No regressions:** desktop `nimble test` passes; 3DS `scripts/build_3ds.sh
  verify/ds3/spike.nim` still builds a `.3dsx` (shared socket sites are 3-way
  `when ds3 / vita / else`).

### Path A vs Path B — decided: **Path B**

- Path A (`import netty` under `-d:vita`, desktop `std/net` path) **fails to
  compile**: `nativesockets`' `createNativeSocket`/`toInt` reference `SOCK_CLOEXEC`,
  `IPPROTO_RAW`, `IPPROTO_ICMPV6`, none defined in VitaSDK newlib.
- A direct BSD-symbol probe showed `socket`/`bind`/`sendto`/`recvfrom`/`getaddrinfo`
  *do* link, so Path A's blocker is purely the `createNativeSocket` compile surface
  — but the BSD wrappers still need `sceNetInit`, and the runtime reliability of
  Vita's newlib BSD layer is the historically-incomplete surface to avoid.
- Path B is self-contained, scene-standard, and mirrors `src/netty/ctru3ds.nim`
  1:1. Decision is unambiguous. Full record in `verify/vita/SPIKE-RESULTS.md`.

### Link facts that landed in `nim.cfg` (beyond the plan's predictions)

- `--passC:"-DSOCK_CLOEXEC=0 -DIPPROTO_RAW=255 -DIPPROTO_ICMPV6=58"` — the Vita
  analogue of the 3DS `-DAF_UNIX=1` (netty imports `nativesockets` unconditionally).
- `-lpthread` **required**: `std/exitprocs` (the `addExitProc` teardown hook)
  references `pthread_mutex_*` even under `--threads:off`. VitaSDK ships a real
  `libpthread.a`.
- `-lrt` **fires** (via `std/os`→`times`); VitaSDK has no `librt.a`, so
  `scripts/build_vita.sh` creates an empty one (must not shadow `clock_gettime`).
- `-ldl` resolves against the SDK's real `libdl.a` — **no stub** (opposite of 3DS).

### Implementation note — `psvDebugScreen` vendoring deviation

The §06 plan (following the inputty recipe) assumed `debugScreen.h` unconditionally
`#include`s `debugScreen.c`. This VitaSDK's version only does so under
`DEBUG_SCREEN_CODE_INCLUDE`; otherwise the header is prototypes-only. The shim
`examples/vita_debugscreen.c` therefore `#include`s `debugScreen.c` **directly**
(it pulls its own header + `debugScreenFont.c`), plus a leading `#include <stdint.h>`
(the headers use `uint32_t` without including it). Single-TU, no duplicate symbols.

## Bar 2 — Vita3K emulator converse: **NOT RUN**

Pending. Vita3K has a network stack (unlike the 3DS's Azahar), so the converse may
run in-emulator as a pre-check — but it loads at the link base (hides the `-Wl,-q`
reloc bug) and its host-LAN `sceNet` bridging is unproven. Corroboration only.

## Bar 3 — physical PS Vita converse: **NOT RUN** (definition of done)

Pending hardware. Procedure + first on-device checks in `verify/vita/README.md`
and §07. PASS = Vita screen shows `REPLY: you said:hi` while the host server logs
`GOT: hi from <vita-ip>`. The highest-risk unproven runtime facts: `sceNetInit`
success + WiFi link-up, `SO_NBIO` non-blocking recv, the clock advancing (librt
stub not shadowing `clock_gettime`), and `-Wl,-q` relocations on a real loader.

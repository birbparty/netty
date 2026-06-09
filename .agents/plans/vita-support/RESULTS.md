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

## Bar 3 — physical PS Vita converse: **PASS** (2026-06-09) — definition of done

A `.vpk` built by `scripts/build_vita.sh`, copied to the memory card
(`ux0:/client_vita.vpk` + `ux0:data/netty_server.txt` → `10.0.0.135:1999`),
installed via VitaShell, and launched on a **physical PS Vita** completed the full
netty round-trip over real WiFi.

Evidence — host `examples/server_lan.nim` (bound `0.0.0.0:1999`, firewall off) log:

```
[new] 10.0.0.220:57361
GOT: hi from 10.0.0.220:57361
[dead] 10.0.0.220:57361
```

- `10.0.0.220` is the Vita (distinct from this host at `10.0.0.135`).
- **Inbound** confirmed server-side: `GOT: hi from 10.0.0.220` — the Vita's
  `sceNet` UDP reached the host.
- **Outbound** confirmed on-device: the Vita screen showed `REPLY: you said:hi`
  (operator-observed).
- `[dead]` shows a clean disconnect.

This empirically retires the runtime risks the link gate could not: `sceNetInit`
+ WiFi link-up succeed, `SO_NBIO` non-blocking recv drains correctly, the clock
advances (the empty `librt.a` stub did **not** shadow `clock_gettime` — no
spurious ~10 s timeout), and the `-Wl,-q` relocations load correctly on a real
(non-link-base) loader. The host half was independently validated first by a
host-to-host netty converse against `10.0.0.135:1999` (`CLIENT GOT REPLY: you
said:hi`), isolating the test to the Vita client path.

Scope of this PASS: the **basic converse** (connect + send + reply). Robustness
follow-ups (large/fragmented message, sustained ping-pong, idle/timing) transfer
from `.agents/plans/3ds-robustness` and are a separate effort (§07).

## Bar 2 — Vita3K emulator converse: **NOT CONFIRMED** (superseded by Bar 3)

The app was installed into Vita3K (`ux0:/app/NETY00001`) and booted
(`Vita3K -r NETY00001`), but no inbound packet reached the host server within the
observation window, and Vita3K's GUI/console state was not capturable from the
automation context. Vita3K's host-LAN `sceNet` bridging is the known-unproven
factor (§07), and it loads at the link base so it could not test `-Wl,-q` anyway.
Left inconclusive — **Bar 3 on real hardware is the stronger gate and passed**, so
Bar 2 is not on the critical path. Revisit only if an emulator-only CI signal is
wanted later.
